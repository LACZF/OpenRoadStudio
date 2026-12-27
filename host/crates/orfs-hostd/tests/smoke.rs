//! End to end test of the daemon: it is started the way the app starts it,
//! then driven over a real TCP socket with the real framing.

use std::io::BufReader;
use std::net::{TcpListener, TcpStream};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

use orfs_hostd::proto::{read_frame, write_frame};
use orfs_plugin_api::{
    Buf, Reader, OP_FS_HOME, OP_FS_HOME_OK, OP_HELLO, OP_HELLO_OK, OP_PING, OP_PLUGIN_CALL,
    OP_PLUGIN_CALL_OK, OP_PLUGIN_LIST, OP_PLUGIN_LIST_OK, OP_PONG, OP_PTY_DATA, OP_PTY_EXIT,
    OP_PTY_OPEN, OP_PTY_OPENED,
};

struct Daemon {
    child: Child,
    port: u16,
}

impl Drop for Daemon {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn free_port() -> u16 {
    let l = TcpListener::bind(("127.0.0.1", 0)).unwrap();
    l.local_addr().unwrap().port()
}

fn start(plugin_dir: Option<&str>) -> Daemon {
    let port = free_port();
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_orfs-hostd"));
    cmd.arg("--port")
        .arg(port.to_string())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    if let Some(d) = plugin_dir {
        cmd.arg("--plugin-dir").arg(d);
    }
    let child = cmd.spawn().expect("spawn daemon");
    let deadline = Instant::now() + Duration::from_secs(5);
    while Instant::now() < deadline {
        if TcpStream::connect(("127.0.0.1", port)).is_ok() {
            return Daemon { child, port };
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    panic!("daemon did not listen on {port}");
}

fn connect(port: u16) -> BufReader<TcpStream> {
    let s = TcpStream::connect(("127.0.0.1", port)).unwrap();
    s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    let mut r = BufReader::new(s);
    let mut b = Buf::new();
    b.u8(1).u16(1).str("");
    write_frame(r.get_mut(), OP_HELLO, b.as_slice()).unwrap();
    let (op, payload) = read_frame(&mut r).unwrap().unwrap();
    assert_eq!(op, OP_HELLO_OK);
    let mut rd = Reader::new(&payload);
    let _proto = rd.u8().unwrap();
    assert_eq!(rd.u16().unwrap(), 1);
    r
}

fn plugin_dir() -> Option<String> {
    // target/debug/deps/smoke-xxx -> target/debug
    let exe = std::env::current_exe().ok()?;
    let debug = exe.parent()?.parent()?.to_path_buf();
    if debug.join("liborfs_git.so").exists() {
        Some(debug.to_string_lossy().into_owned())
    } else {
        None
    }
}

#[test]
fn hello_ping_and_home() {
    let d = start(None);
    let mut r = connect(d.port);

    let mut b = Buf::new();
    b.u32(42);
    write_frame(r.get_mut(), OP_PING, b.as_slice()).unwrap();
    let (op, payload) = read_frame(&mut r).unwrap().unwrap();
    assert_eq!(op, OP_PONG);
    assert_eq!(Reader::new(&payload).u32().unwrap(), 42);

    let mut b = Buf::new();
    b.u32(7);
    write_frame(r.get_mut(), OP_FS_HOME, b.as_slice()).unwrap();
    let (op, payload) = read_frame(&mut r).unwrap().unwrap();
    assert_eq!(op, OP_FS_HOME_OK);
    let mut rd = Reader::new(&payload);
    assert_eq!(rd.u32().unwrap(), 7);
    assert_eq!(rd.i32().unwrap(), 0);
    assert!(!rd.string().unwrap().is_empty());
}

#[test]
fn a_terminal_runs_and_reports_its_output() {
    let d = start(None);
    let mut r = connect(d.port);

    let mut b = Buf::new();
    let mut argv = Vec::new();
    for a in ["/bin/sh", "-c", "printf terminal-ok; exit 4"] {
        argv.extend_from_slice(a.as_bytes());
        argv.push(0);
    }
    b.u32(3)
        .u16(80)
        .u16(24)
        .str("/")
        .u16(0)
        .u16(argv.len() as u16)
        .bytes(&argv);
    write_frame(r.get_mut(), OP_PTY_OPEN, b.as_slice()).unwrap();

    let mut output = Vec::new();
    let mut code = None;
    let deadline = Instant::now() + Duration::from_secs(10);
    while Instant::now() < deadline {
        let (op, payload) = match read_frame(&mut r) {
            Ok(Some(f)) => f,
            _ => break,
        };
        match op {
            OP_PTY_OPENED => {
                let mut rd = Reader::new(&payload);
                assert_eq!(rd.u32().unwrap(), 3);
                assert_eq!(rd.i32().unwrap(), 0);
                assert!(rd.i32().unwrap() > 0);
            }
            OP_PTY_DATA => {
                output.extend_from_slice(&payload[4..]);
            }
            OP_PTY_EXIT => {
                code = Some(i32::from_le_bytes([
                    payload[4], payload[5], payload[6], payload[7],
                ]));
                break;
            }
            _ => {}
        }
    }
    assert!(
        String::from_utf8_lossy(&output).contains("terminal-ok"),
        "output was {:?}",
        String::from_utf8_lossy(&output)
    );
    assert_eq!(code, Some(4));
}

#[test]
fn the_git_plugin_answers_a_log_request() {
    let Some(dir) = plugin_dir() else {
        eprintln!("skipping: liborfs_git.so not built");
        return;
    };
    if Command::new("git").arg("--version").output().is_err() {
        eprintln!("skipping: git not available");
        return;
    }
    let repo = std::env::temp_dir().join(format!("orfs-smoke-git-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&repo);
    std::fs::create_dir_all(&repo).unwrap();
    let git = |args: &[&str]| {
        let st = Command::new("git")
            .arg("-C")
            .arg(&repo)
            .args(args)
            .env("GIT_AUTHOR_NAME", "T")
            .env("GIT_AUTHOR_EMAIL", "t@example.com")
            .env("GIT_COMMITTER_NAME", "T")
            .env("GIT_COMMITTER_EMAIL", "t@example.com")
            .output()
            .unwrap();
        assert!(st.status.success(), "{}", String::from_utf8_lossy(&st.stderr));
    };
    git(&["init", "-q", "-b", "main"]);
    std::fs::write(repo.join("a.txt"), b"a\n").unwrap();
    git(&["add", "."]);
    git(&["commit", "-q", "-m", "smoke commit"]);

    let d = start(Some(&dir));
    let mut r = connect(d.port);

    let mut b = Buf::new();
    b.u32(1);
    write_frame(r.get_mut(), OP_PLUGIN_LIST, b.as_slice()).unwrap();
    let (op, payload) = read_frame(&mut r).unwrap().unwrap();
    assert_eq!(op, OP_PLUGIN_LIST_OK);
    assert_eq!(op, OP_PLUGIN_LIST_OK);
    let mut rd = Reader::new(&payload);
    assert_eq!(rd.u32().unwrap(), 1);
    assert_eq!(rd.i32().unwrap(), 0);
    let n = rd.u32().unwrap();
    assert!(n >= 1);
    assert_eq!(rd.string().unwrap(), "git");

    let mut inner = Buf::new();
    inner
        .str(repo.to_str().unwrap())
        .u32(0)
        .u32(10)
        .str("");
    let inner = inner.into_vec();
    let mut b = Buf::new();
    b.u32(2)
        .str("git")
        .str("log")
        .u32(inner.len() as u32)
        .bytes(&inner);
    write_frame(r.get_mut(), OP_PLUGIN_CALL, b.as_slice()).unwrap();
    let (op, payload) = read_frame(&mut r).unwrap().unwrap();
    assert_eq!(op, OP_PLUGIN_CALL_OK);
    let mut rd = Reader::new(&payload);
    assert_eq!(rd.u32().unwrap(), 2);
    assert_eq!(rd.i32().unwrap(), 0);
    let len = rd.u32().unwrap();
    let out = rd.bytes(len as usize).unwrap();
    let mut rd = Reader::new(&out);
    assert_eq!(rd.u32().unwrap(), 1);
    let hash = rd.bytes(20).unwrap();
    let _parent = rd.bytes(20).unwrap();
    let _time = rd.i64().unwrap();
    assert_eq!(rd.string().unwrap(), "T");
    assert_eq!(rd.string().unwrap(), "smoke commit");

    // detail takes the hash as a string, exactly what the app sends when a
    // commit is tapped; this path used to reach git as 40 binary bytes.
    let hex: String = hash.iter().map(|b| format!("{b:02x}")).collect();
    let mut inner = Buf::new();
    inner.str(repo.to_str().unwrap()).str(&hex);
    let inner = inner.into_vec();
    let mut b = Buf::new();
    b.u32(3)
        .str("git")
        .str("detail")
        .u32(inner.len() as u32)
        .bytes(&inner);
    write_frame(r.get_mut(), OP_PLUGIN_CALL, b.as_slice()).unwrap();
    let (op, payload) = read_frame(&mut r).unwrap().unwrap();
    assert_eq!(op, OP_PLUGIN_CALL_OK);
    let mut rd = Reader::new(&payload);
    assert_eq!(rd.u32().unwrap(), 3);
    let status = rd.i32().unwrap();
    let len = rd.u32().unwrap();
    let out = rd.bytes(len as usize).unwrap();
    assert_eq!(status, 0, "{}", String::from_utf8_lossy(&out));
    let mut rd = Reader::new(&out);
    assert_eq!(rd.string().unwrap(), "smoke commit");
    assert_eq!(rd.u32().unwrap(), 1);
    assert_eq!(rd.u8().unwrap(), b'A');
    assert_eq!(rd.string().unwrap(), "a.txt");

    let _ = std::fs::remove_dir_all(&repo);
}

#[test]
fn a_bad_hello_is_refused() {
    let d = start(None);
    let s = TcpStream::connect(("127.0.0.1", d.port)).unwrap();
    s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    let mut r = BufReader::new(s);
    let mut b = Buf::new();
    b.u8(9).u16(1).str("");
    write_frame(r.get_mut(), OP_HELLO, b.as_slice()).unwrap();
    let (op, _payload) = read_frame(&mut r).unwrap().unwrap();
    assert_ne!(op, OP_HELLO_OK);
}
