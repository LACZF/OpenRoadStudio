//! PTY service: one thread per terminal.
//!
//! The thread owns the master side and talks to the connection thread through a
//! channel.  It is the only writer of `PTY_DATA`, so the terminal stream stays
//! in order even though the daemon is multithreaded.  It polls the master for
//! both directions instead of using two threads, which halves the per terminal
//! cost and makes closing a session a single decision.

use std::ffi::CString;
use std::fs::File;
use std::os::fd::{AsRawFd, FromRawFd, RawFd};
use std::os::raw::c_char;
use std::sync::mpsc::{self, Receiver, Sender, TryRecvError};
use std::sync::Arc;
use std::thread;

use orfs_plugin_api::{Buf, OP_PTY_DATA, OP_PTY_EXIT};

use crate::{log_info, log_warn};

/// Where frames produced by the terminal thread go.
pub type Sink = Arc<dyn Fn(u8, &[u8]) + Send + Sync>;

pub enum Ctrl {
    Data(Vec<u8>),
    Resize(u16, u16),
    Close,
}

pub struct Handle {
    pub pid: i32,
    tx: Sender<Ctrl>,
}

impl Handle {
    pub fn send(&self, cmd: Ctrl) {
        let _ = self.tx.send(cmd);
    }
}

fn errno() -> i32 {
    std::io::Error::last_os_error()
        .raw_os_error()
        .unwrap_or(libc::EIO)
}

fn resolve_exe(name: &str) -> Option<CString> {
    if name.contains('/') {
        return CString::new(name).ok();
    }
    let path = std::env::var("PATH").unwrap_or_else(|_| "/bin:/usr/bin".to_string());
    for dir in path.split(':') {
        if dir.is_empty() {
            continue;
        }
        let p = std::path::Path::new(dir).join(name);
        if p.is_file() {
            return CString::new(p.to_string_lossy().as_bytes()).ok();
        }
    }
    None
}

fn build_envp(overrides: &[(String, String)]) -> Vec<CString> {
    let mine: std::collections::HashMap<&str, &str> = overrides
        .iter()
        .map(|(k, v)| (k.as_str(), v.as_str()))
        .collect();
    let mut out: Vec<CString> = Vec::new();
    for (k, v) in std::env::vars() {
        if mine.contains_key(k.as_str()) {
            continue;
        }
        if let Ok(s) = CString::new(format!("{k}={v}")) {
            out.push(s);
        }
    }
    for (k, v) in overrides {
        if let Ok(s) = CString::new(format!("{k}={v}")) {
            out.push(s);
        }
    }
    out
}

fn set_winsize(fd: RawFd, cols: u16, rows: u16) {
    let ws = libc::winsize {
        ws_row: rows,
        ws_col: cols,
        ws_xpixel: 0,
        ws_ypixel: 0,
    };
    unsafe {
        libc::ioctl(fd, libc::TIOCSWINSZ as _, &ws);
    }
}

/// Spawn `argv[0]` (default: `$SHELL`) on a fresh pty.  Returns once exec has
/// either succeeded or reported its errno through the handshake pipe.
pub fn spawn(
    chan: u32,
    cols: u16,
    rows: u16,
    cwd: &str,
    env: &[(String, String)],
    argv: &[String],
    sink: Sink,
) -> Result<Handle, i32> {
    let shell = std::env::var("SHELL").unwrap_or_else(|_| "/bin/sh".to_string());
    let argv: Vec<String> = if argv.is_empty() {
        vec![shell]
    } else {
        argv.to_vec()
    };
    let exe = resolve_exe(&argv[0]).ok_or(libc::ENOENT)?;

    let c_argv: Vec<CString> = argv
        .iter()
        .map(|a| CString::new(a.as_bytes()).unwrap_or_else(|_| CString::new("x").unwrap()))
        .collect();
    let mut argv_ptrs: Vec<*const c_char> = c_argv.iter().map(|c| c.as_ptr()).collect();
    argv_ptrs.push(std::ptr::null());

    let envp = build_envp(env);
    let mut env_ptrs: Vec<*const c_char> = envp.iter().map(|c| c.as_ptr()).collect();
    env_ptrs.push(std::ptr::null());

    let c_cwd = CString::new(cwd.as_bytes()).unwrap_or_else(|_| CString::new("/").unwrap());

    let master = unsafe { libc::posix_openpt(libc::O_RDWR | libc::O_NOCTTY) };
    if master < 0 {
        return Err(errno());
    }
    if unsafe { libc::grantpt(master) } != 0 || unsafe { libc::unlockpt(master) } != 0 {
        let e = errno();
        unsafe { libc::close(master) };
        return Err(e);
    }
    let mut name = [0 as c_char; 256];
    if unsafe { libc::ptsname_r(master, name.as_mut_ptr(), name.len() as libc::size_t) } != 0 {
        let e = errno();
        unsafe { libc::close(master) };
        return Err(e);
    }
    let slave_path = unsafe { std::ffi::CStr::from_ptr(name.as_ptr()) }.to_owned();

    let mut pipe = [0 as libc::c_int; 2];
    if unsafe { libc::pipe2(pipe.as_mut_ptr(), libc::O_CLOEXEC) } != 0 {
        let e = errno();
        unsafe { libc::close(master) };
        return Err(e);
    }

    let pid = unsafe { libc::fork() };
    if pid < 0 {
        let e = errno();
        unsafe {
            libc::close(master);
            libc::close(pipe[0]);
            libc::close(pipe[1]);
        }
        return Err(e);
    }

    if pid == 0 {
        // Child.  No allocation, no locking, only async-signal-safe calls:
        // everything is prebuilt above because the daemon has other threads.
        unsafe {
            libc::close(pipe[0]);
            libc::setsid();
            let slave = libc::open(slave_path.as_ptr(), libc::O_RDWR);
            if slave < 0 {
                let e = *libc::__errno_location();
                libc::write(pipe[1], &e as *const i32 as *const libc::c_void, 4);
                libc::_exit(127);
            }
            libc::ioctl(slave, libc::TIOCSCTTY as _, 0);
            libc::dup2(slave, 0);
            libc::dup2(slave, 1);
            libc::dup2(slave, 2);
            if slave > 2 {
                libc::close(slave);
            }
            libc::close(master);
            libc::chdir(c_cwd.as_ptr());
            libc::execve(exe.as_ptr(), argv_ptrs.as_ptr(), env_ptrs.as_ptr());
            let e = *libc::__errno_location();
            libc::write(pipe[1], &e as *const i32 as *const libc::c_void, 4);
            libc::_exit(127);
        }
    }

    // Parent: wait for exec (pipe closes) or for the child's errno.
    unsafe {
        libc::close(pipe[1]);
    }
    let mut err_buf = [0u8; 4];
    let mut got = 0usize;
    while got < 4 {
        let n = unsafe {
            libc::read(
                pipe[0],
                err_buf[got..].as_mut_ptr() as *mut libc::c_void,
                4 - got,
            )
        };
        if n < 0 {
            if errno() == libc::EINTR {
                continue;
            }
            break;
        }
        if n == 0 {
            break;
        }
        got += n as usize;
    }
    unsafe {
        libc::close(pipe[0]);
    }
    if got == 4 {
        let e = i32::from_ne_bytes(err_buf);
        log_warn!("pty {chan}: exec {:?} failed: errno {e}", argv[0]);
        unsafe {
            libc::kill(pid, libc::SIGKILL);
            let mut st = 0;
            libc::waitpid(pid, &mut st, 0);
            libc::close(master);
        }
        return Err(if e > 0 { e } else { libc::EIO });
    }

    // Non-blocking so the terminal thread can serve both directions with one
    // poll(); winsize has to be set before the shell reads it.
    unsafe {
        let flags = libc::fcntl(master, libc::F_GETFL);
        libc::fcntl(master, libc::F_SETFL, flags | libc::O_NONBLOCK);
    }
    set_winsize(master, cols, rows);

    let file = unsafe { File::from_raw_fd(master) };
    let (tx, rx) = mpsc::channel();
    log_info!("pty {chan}: pid {pid} {}x{}", cols, rows);
    thread::Builder::new()
        .name(format!("pty-{chan}"))
        .spawn(move || run(file, pid, chan, rx, sink))
        .map_err(|_| {
            unsafe {
                libc::kill(pid, libc::SIGKILL);
            }
            libc::EIO
        })?;
    Ok(Handle { pid, tx })
}

fn terminate(pid: i32) {
    unsafe {
        libc::kill(pid, libc::SIGHUP);
        libc::kill(pid, libc::SIGCONT);
    }
    for _ in 0..20 {
        let mut st = 0;
        let r = unsafe { libc::waitpid(pid, &mut st, libc::WNOHANG) };
        if r == pid || r < 0 {
            return;
        }
        thread::sleep(std::time::Duration::from_millis(10));
    }
    unsafe {
        libc::kill(pid, libc::SIGKILL);
        let mut st = 0;
        libc::waitpid(pid, &mut st, 0);
    }
}

fn exit_status(pid: i32) -> i32 {
    for _ in 0..100 {
        let mut st = 0;
        let r = unsafe { libc::waitpid(pid, &mut st, libc::WNOHANG) };
        if r == pid {
            return if libc::WIFEXITED(st) {
                libc::WEXITSTATUS(st)
            } else if libc::WIFSIGNALED(st) {
                128 + libc::WTERMSIG(st)
            } else {
                0
            };
        }
        if r < 0 {
            return -1;
        }
        thread::sleep(std::time::Duration::from_millis(5));
    }
    -1
}

fn run(master: File, pid: i32, chan: u32, rx: Receiver<Ctrl>, sink: Sink) {
    let fd = master.as_raw_fd();
    let mut outq: Vec<u8> = Vec::new();
    let mut want_close = false;
    let mut buf = vec![0u8; 64 * 1024];
    let mut eof = false;

    let data_frame = |chan: u32, bytes: &[u8]| {
        let mut b = Buf::with_capacity(bytes.len() + 4);
        b.u32(chan).bytes(bytes);
        b
    };
    let exit_frame = |chan: u32, code: i32| {
        let mut b = Buf::new();
        b.u32(chan).i32(code);
        b
    };

    while !eof {
        loop {
            match rx.try_recv() {
                Ok(Ctrl::Data(d)) => outq.extend_from_slice(&d),
                Ok(Ctrl::Resize(c, r)) => set_winsize(fd, c, r),
                Ok(Ctrl::Close) => want_close = true,
                Err(TryRecvError::Empty) => break,
                Err(TryRecvError::Disconnected) => want_close = true,
            }
        }
        if want_close {
            terminate(pid);
            break;
        }

        let mut pfd = libc::pollfd {
            fd,
            events: libc::POLLIN
                | if outq.is_empty() { 0 } else { libc::POLLOUT },
            revents: 0,
        };
        let r = unsafe { libc::poll(&mut pfd, 1, 100) };
        if r < 0 {
            if errno() == libc::EINTR {
                continue;
            }
            break;
        }

        if pfd.revents & libc::POLLIN != 0 {
            let n = unsafe {
                libc::read(
                    fd,
                    buf.as_mut_ptr() as *mut libc::c_void,
                    buf.len(),
                )
            };
            if n > 0 {
                let f = data_frame(chan, &buf[..n as usize]);
                sink(OP_PTY_DATA, f.as_slice());
            } else if n == 0 {
                eof = true;
            } else {
                let e = errno();
                if e != libc::EAGAIN && e != libc::EINTR {
                    eof = true;
                }
            }
        }

        if pfd.revents & libc::POLLOUT != 0 && !outq.is_empty() {
            let n = unsafe {
                libc::write(
                    fd,
                    outq.as_ptr() as *const libc::c_void,
                    outq.len(),
                )
            };
            if n > 0 {
                outq.drain(..n as usize);
            } else if n < 0 {
                let e = errno();
                if e != libc::EAGAIN && e != libc::EINTR {
                    eof = true;
                }
            }
        }

        if pfd.revents & (libc::POLLHUP | libc::POLLNVAL) != 0 && outq.is_empty() {
            // Drain whatever is still queued before declaring the shell gone.
            let n = unsafe {
                libc::read(
                    fd,
                    buf.as_mut_ptr() as *mut libc::c_void,
                    buf.len(),
                )
            };
            if n > 0 {
                let f = data_frame(chan, &buf[..n as usize]);
                sink(OP_PTY_DATA, f.as_slice());
            } else {
                eof = true;
            }
        }
    }

    let code = if want_close {
        -1
    } else {
        exit_status(pid)
    };
    let f = exit_frame(chan, code);
    sink(OP_PTY_EXIT, f.as_slice());
    log_info!("pty {chan}: exited {code}");
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc::channel as std_channel;
    use std::time::Duration;

    fn collect_sink() -> (Sink, std::sync::mpsc::Receiver<(u8, Vec<u8>)>) {
        let (tx, rx) = std_channel();
        let sink: Sink = Arc::new(move |op: u8, payload: &[u8]| {
            let _ = tx.send((op, payload.to_vec()));
        });
        (sink, rx)
    }

    #[test]
    fn a_shell_echoes_and_reports_its_exit_code() {
        let (sink, rx) = collect_sink();
        let argv = vec![
            "/bin/sh".to_string(),
            "-c".to_string(),
            "printf pty-ok; exit 3".to_string(),
        ];
        let h = spawn(7, 80, 24, "/", &[], &argv, sink).expect("spawn");
        let mut out = Vec::new();
        let mut code = None;
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while std::time::Instant::now() < deadline {
            match rx.recv_timeout(Duration::from_millis(200)) {
                Ok((op, payload)) => {
                    if op == OP_PTY_DATA {
                        out.extend_from_slice(&payload[4..]);
                    } else if op == OP_PTY_EXIT {
                        code = Some(i32::from_le_bytes([
                            payload[4],
                            payload[5],
                            payload[6],
                            payload[7],
                        ]));
                        break;
                    }
                }
                Err(_) => continue,
            }
        }
        assert!(String::from_utf8_lossy(&out).contains("pty-ok"), "no output");
        assert_eq!(code, Some(3));
        drop(h);
    }

    #[test]
    fn data_written_to_the_master_reaches_the_shell() {
        let (sink, rx) = collect_sink();
        let argv = vec![
            "/bin/sh".to_string(),
            "-c".to_string(),
            "read line; printf 'got:%s' \"$line\"".to_string(),
        ];
        let h = spawn(9, 80, 24, "/", &[], &argv, sink).expect("spawn");
        h.send(Ctrl::Data(b"typed\n".to_vec()));
        let mut out = Vec::new();
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while std::time::Instant::now() < deadline {
            if let Ok((op, payload)) = rx.recv_timeout(Duration::from_millis(200)) {
                if op == OP_PTY_DATA {
                    out.extend_from_slice(&payload[4..]);
                    if String::from_utf8_lossy(&out).contains("got:typed") {
                        break;
                    }
                }
            }
        }
        assert!(String::from_utf8_lossy(&out).contains("got:typed"));
        h.send(Ctrl::Close);
    }

    #[test]
    fn a_missing_program_reports_errno() {
        let (sink, _rx) = collect_sink();
        let argv = vec!["/nonexistent/orfs-shell".to_string()];
        assert_eq!(spawn(1, 80, 24, "/", &[], &argv, sink).err(), Some(libc::ENOENT));
    }

    #[test]
    fn env_overrides_win() {
        std::env::set_var("ORFS_PTY_TEST", "old");
        let env = build_envp(&[("ORFS_PTY_TEST".to_string(), "new".to_string())]);
        let all: Vec<String> = env.iter().map(|c| c.to_string_lossy().into_owned()).collect();
        assert!(all.contains(&"ORFS_PTY_TEST=new".to_string()));
        assert!(!all.contains(&"ORFS_PTY_TEST=old".to_string()));
    }
}
