//! Minimal stderr + optional file logger.  No threads, no buffering beyond the
//! File handle: the daemon is quiet unless something goes wrong.

use std::fs::OpenOptions;
use std::io::Write;
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

static SINK: Mutex<Option<std::fs::File>> = Mutex::new(None);

pub fn init(path: Option<&str>) {
    if let Some(p) = path {
        match OpenOptions::new().create(true).append(true).open(p) {
            Ok(f) => {
                if let Ok(mut slot) = SINK.lock() {
                    *slot = Some(f);
                }
            }
            Err(e) => eprintln!("orfs-hostd: cannot open log {p}: {e}"),
        }
    }
}

pub fn line(level: &str, msg: &str) {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let text = format!("{secs} {level} {msg}\n");
    eprint!("{text}");
    if let Ok(mut slot) = SINK.lock() {
        if let Some(f) = slot.as_mut() {
            let _ = f.write_all(text.as_bytes());
        }
    }
}

#[macro_export]
macro_rules! log_info {
    ($($arg:tt)*) => { $crate::log::line("INFO", &format!($($arg)*)) };
}

#[macro_export]
macro_rules! log_warn {
    ($($arg:tt)*) => { $crate::log::line("WARN", &format!($($arg)*)) };
}

#[macro_export]
macro_rules! log_error {
    ($($arg:tt)*) => { $crate::log::line("ERROR", &format!($($arg)*)) };
}
