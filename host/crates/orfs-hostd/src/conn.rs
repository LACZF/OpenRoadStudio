//! One thread per client connection: decode a frame, do the work, answer.
//!
//! Terminals are the exception: their output arrives on a separate thread, so
//! the write side of the socket is shared behind a mutex.  That keeps ordering
//! per terminal (only one thread writes a given terminal) without letting a
//! slow shell block the request loop for other frames.

use std::io::{BufReader, Write};
use std::net::TcpStream;
use std::sync::{Arc, Mutex};

use orfs_plugin_api::{
    Buf, Reader, MAX_FRAME, OP_ERROR, OP_FS_DELETE, OP_FS_DELETE_OK, OP_FS_HOME,
    OP_FS_HOME_OK, OP_FS_LIST, OP_FS_LIST_OK, OP_FS_MKDIR, OP_FS_MKDIR_OK, OP_FS_READ,
    OP_FS_READ_OK, OP_FS_RENAME, OP_FS_RENAME_OK, OP_FS_STAT, OP_FS_STAT_OK, OP_FS_WRITE,
    OP_FS_WRITE_OK, OP_HELLO, OP_HELLO_OK, OP_PING, OP_PLUGIN_CALL, OP_PLUGIN_CALL_OK,
    OP_PLUGIN_LIST, OP_PLUGIN_LIST_OK, OP_PONG, OP_PTY_CLOSE, OP_PTY_DATA, OP_PTY_OPEN,
    OP_PTY_OPENED, OP_PTY_RESIZE, PROTO_VERSION,
};

use crate::proto::{read_frame, write_frame};
use crate::{fsx, log_info, log_warn, pty, Plugins};

type Out = Arc<Mutex<TcpStream>>;

pub struct State {
    pub plugins: Plugins,
    pub token: String,
    pub ptys: Mutex<std::collections::HashMap<u32, pty::Handle>>,
}

pub fn reply(out: &Out, opcode: u8, payload: Vec<u8>) {
    if let Ok(mut s) = out.lock() {
        let _ = write_frame(&mut *s, opcode, &payload);
    }
}

fn reply_buf(out: &Out, opcode: u8, b: Buf) {
    if let Ok(mut s) = out.lock() {
        let _ = write_frame(&mut *s, opcode, b.as_slice());
    }
}

fn protocol_error(out: &Out, requester: u32, msg: &str) {
    let mut b = Buf::new();
    b.u32(requester).i32(orfs_plugin_api::ERR_PROTO).str(msg);
    reply_buf(out, OP_ERROR, b);
}

fn fs_reply(out: &Out, opcode: u8, requester: u32, result: Result<Vec<u8>, i32>) {
    let mut b = Buf::new();
    b.u32(requester);
    match result {
        Ok(rest) => {
            b.i32(0).bytes(&rest);
        }
        Err(e) => {
            b.i32(e);
        }
    }
    reply_buf(out, opcode, b);
}

pub fn serve(stream: TcpStream, state: Arc<State>) {
    let _ = stream.set_nodelay(true);
    let Ok(wr) = stream.try_clone() else {
        return;
    };
    let out: Out = Arc::new(Mutex::new(wr));
    let sink: pty::Sink = {
        let out = Arc::clone(&out);
        Arc::new(move |op: u8, payload: &[u8]| {
            if let Ok(mut s) = out.lock() {
                let _ = write_frame(&mut *s, op, payload);
            }
        })
    };

    let mut reader = BufReader::with_capacity(256 * 1024, stream);
    let mut authed = state.token.is_empty();

    loop {
        let frame = match read_frame(&mut reader) {
            Ok(Some(f)) => f,
            Ok(None) => break,
            Err(e) => {
                log_warn!("connection read: {e}");
                break;
            }
        };
        let (opcode, payload) = frame;
        let mut r = Reader::new(&payload);

        if opcode == OP_HELLO {
            let proto = match r.u8() {
                Ok(v) => v,
                Err(_) => {
                    protocol_error(&out, 0, "short hello");
                    break;
                }
            };
            let _client_version = r.u16().unwrap_or(0);
            let token = r.string().unwrap_or_default();
            if !state.token.is_empty() && token != state.token {
                protocol_error(&out, 0, "bad token");
                log_warn!("connection rejected: bad token");
                break;
            }
            if proto != PROTO_VERSION as u8 {
                protocol_error(&out, 0, "unsupported protocol version");
                break;
            }
            authed = true;
            let mut b = Buf::new();
            b.u8(PROTO_VERSION as u8)
                .u16(PROTO_VERSION)
                .u32(MAX_FRAME);
            reply_buf(&out, OP_HELLO_OK, b);
            log_info!("client connected");
            continue;
        }
        if !authed {
            protocol_error(&out, 0, "hello required");
            break;
        }

        match opcode {
            OP_PING => {
                let id = r.u32().unwrap_or(0);
                let mut b = Buf::new();
                b.u32(id);
                reply_buf(&out, OP_PONG, b);
            }
            OP_PTY_OPEN => {
                let (Some(chan), Ok(cols), Ok(rows)) = (r.u32().ok(), r.u16(), r.u16()) else {
                    protocol_error(&out, 0, "short pty open");
                    continue;
                };
                let cwd = r.string().unwrap_or_else(|_| fsx::home());
                let env_blob = match r.u16() {
                    Ok(n) => r.bytes(n as usize).unwrap_or_default(),
                    Err(_) => Vec::new(),
                };
                let argv_blob = match r.u16() {
                    Ok(n) => r.bytes(n as usize).unwrap_or_default(),
                    Err(_) => Vec::new(),
                };
                let env = fsx::parse_env(&env_blob);
                let argv = fsx::parse_argv(&argv_blob);
                let spawned = pty::spawn(chan, cols, rows, &cwd, &env, &argv, Arc::clone(&sink));
                let mut b = Buf::new();
                match spawned {
                    Ok(handle) => {
                        let pid = handle.pid;
                        if let Ok(mut ptys) = state.ptys.lock() {
                            if let Some(old) = ptys.insert(chan, handle) {
                                old.send(pty::Ctrl::Close);
                            }
                        }
                        b.u32(chan).i32(0).i32(pid);
                    }
                    Err(e) => {
                        log_warn!("pty {chan}: spawn failed: {e}");
                        b.u32(chan).i32(-e).i32(0);
                    }
                }
                reply_buf(&out, OP_PTY_OPENED, b);
            }
            OP_PTY_DATA => {
                let Ok(chan) = r.u32() else { continue };
                let data = r.rest().to_vec();
                if let Ok(ptys) = state.ptys.lock() {
                    if let Some(h) = ptys.get(&chan) {
                        h.send(pty::Ctrl::Data(data));
                    }
                }
            }
            OP_PTY_RESIZE => {
                let (Ok(chan), Ok(cols), Ok(rows)) = (r.u32(), r.u16(), r.u16()) else {
                    continue;
                };
                if let Ok(ptys) = state.ptys.lock() {
                    if let Some(h) = ptys.get(&chan) {
                        h.send(pty::Ctrl::Resize(cols, rows));
                    }
                }
            }
            OP_PTY_CLOSE => {
                let Ok(chan) = r.u32() else { continue };
                let handle = state.ptys.lock().ok().and_then(|mut m| m.remove(&chan));
                if let Some(h) = handle {
                    h.send(pty::Ctrl::Close);
                }
            }
            OP_FS_LIST => {
                let Ok(id) = r.u32() else { continue };
                let path = r.string().unwrap_or_default();
                let offset = r.u32().unwrap_or(0);
                let limit = r.u16().unwrap_or(256);
                fs_reply(&out, OP_FS_LIST_OK, id, fsx::list(&path, offset, limit.max(1)));
            }
            OP_FS_READ => {
                let Ok(id) = r.u32() else { continue };
                let path = r.string().unwrap_or_default();
                let max = r.u32().unwrap_or(4 << 20);
                fs_reply(&out, OP_FS_READ_OK, id, fsx::read(&path, max.min(MAX_FRAME)));
            }
            OP_FS_WRITE => {
                let Ok(id) = r.u32() else { continue };
                let path = r.string().unwrap_or_default();
                let if_mtime = r.i64().unwrap_or(0);
                let blob = match r.u32() {
                    Ok(n) => r.bytes(n as usize).unwrap_or_default(),
                    Err(_) => Vec::new(),
                };
                fs_reply(&out, OP_FS_WRITE_OK, id, fsx::write(&path, if_mtime, &blob));
            }
            OP_FS_STAT => {
                let Ok(id) = r.u32() else { continue };
                let path = r.string().unwrap_or_default();
                fs_reply(&out, OP_FS_STAT_OK, id, fsx::stat(&path));
            }
            OP_FS_MKDIR => {
                let Ok(id) = r.u32() else { continue };
                let path = r.string().unwrap_or_default();
                fs_reply(&out, OP_FS_MKDIR_OK, id, fsx::mkdir(&path));
            }
            OP_FS_RENAME => {
                let Ok(id) = r.u32() else { continue };
                let from = r.string().unwrap_or_default();
                let to = r.string().unwrap_or_default();
                fs_reply(&out, OP_FS_RENAME_OK, id, fsx::rename(&from, &to));
            }
            OP_FS_DELETE => {
                let Ok(id) = r.u32() else { continue };
                let path = r.string().unwrap_or_default();
                let recursive = r.u8().unwrap_or(0) != 0;
                fs_reply(&out, OP_FS_DELETE_OK, id, fsx::delete(&path, recursive));
            }
            OP_FS_HOME => {
                let id = r.u32().unwrap_or(0);
                let mut b = Buf::new();
                b.u32(id).i32(0).str(&fsx::home());
                reply_buf(&out, OP_FS_HOME_OK, b);
            }
            OP_PLUGIN_LIST => {
                let id = r.u32().unwrap_or(0);
                let list = state.plugins.names();
                let mut b = Buf::new();
                b.u32(id).i32(0).u32(list.len() as u32);
                for (name, version) in list {
                    b.str(&name).str(&version);
                }
                reply_buf(&out, OP_PLUGIN_LIST_OK, b);
            }
            OP_PLUGIN_CALL => {
                let Ok(id) = r.u32() else { continue };
                let plugin = r.string().unwrap_or_default();
                let method = r.string().unwrap_or_default();
                let input = match r.u32() {
                    Ok(n) => r.bytes(n as usize).unwrap_or_default(),
                    Err(_) => Vec::new(),
                };
                let mut b = Buf::new();
                b.u32(id);
                match state.plugins.call(&plugin, &method, &input) {
                    Ok(data) => {
                        b.i32(0).u32(data.len() as u32).bytes(&data);
                    }
                    Err((status, msg)) => {
                        b.i32(status).u32(msg.len() as u32).bytes(msg.as_bytes());
                    }
                }
                reply_buf(&out, OP_PLUGIN_CALL_OK, b);
            }
            _ => {
                log_warn!("protocol: unknown opcode {opcode:#x}");
                protocol_error(&out, 0, "unknown opcode");
            }
        }
    }

    // The viewer went away: no orphan shells, no forgotten file handles.
    let handles: Vec<pty::Handle> = state
        .ptys
        .lock()
        .map(|mut m| m.drain().map(|(_, h)| h).collect())
        .unwrap_or_default();
    for h in handles {
        h.send(pty::Ctrl::Close);
    }
    drop(reader);
    let _ = out.lock().map(|mut s| s.flush());
    log_info!("client disconnected");
}

/// Open a terminal in-process, for `--selftest` and tests.
pub fn selftest_pty(line: &str) -> Result<String, String> {
    let (tx, rx) = std::sync::mpsc::channel();
    let sink: pty::Sink = Arc::new(move |op: u8, payload: &[u8]| {
        let _ = tx.send((op, payload.to_vec()));
    });
    let argv = vec!["/bin/sh".to_string(), "-c".to_string(), line.to_string()];
    let mut out = Vec::new();
    let _h = pty::spawn(1, 80, 24, "/", &[], &argv, sink).map_err(|e| e.to_string())?;
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
    loop {
        if std::time::Instant::now() > deadline {
            return Err("pty timed out".into());
        }
        match rx.recv_timeout(std::time::Duration::from_millis(100)) {
            Ok((op, payload)) => {
                if op == orfs_plugin_api::OP_PTY_DATA && payload.len() > 4 {
                    out.extend_from_slice(&payload[4..]);
                } else if op == orfs_plugin_api::OP_PTY_EXIT {
                    break;
                }
            }
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => continue,
            Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
        }
    }
    Ok(String::from_utf8_lossy(&out).into_owned())
}
