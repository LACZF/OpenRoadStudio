//! Filesystem service.  The daemon runs as the logged in user and is reachable
//! only over loopback, so these calls are exactly the file access that user
//! already has from a shell: no extra privileges, no sandbox escape.
//!
//! Writes are atomic (temporary file in the same directory, then rename) and
//! optionally guarded by the modification time the app read the file with, so
//! an editor cannot silently overwrite a change made elsewhere.

use std::fs::{self, File, Metadata};
use std::io::{Read, Seek, SeekFrom, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::UNIX_EPOCH;

use orfs_plugin_api::{Buf, KIND_DIR, KIND_FILE, KIND_LINK, KIND_OTHER};


/// Milliseconds since the epoch, 0 when the platform cannot tell.
static TMP_COUNTER: AtomicU64 = AtomicU64::new(0);

pub fn mtime_ms(md: &Metadata) -> i64 {
    md.modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub fn kind_of(md: &Metadata) -> u8 {
    let ft = md.file_type();
    if ft.is_dir() {
        KIND_DIR
    } else if ft.is_symlink() {
        KIND_LINK
    } else if ft.is_file() {
        KIND_FILE
    } else {
        KIND_OTHER
    }
}

fn errno(e: &std::io::Error) -> i32 {
    -(e.raw_os_error().unwrap_or(1))
}

struct Entry {
    kind: u8,
    size: u64,
    mtime: i64,
    name: String,
}

/// A directory page.  Entries are sorted directories first, then by name, so
/// the tree looks the same everywhere and a page boundary is stable.
pub fn list(path: &str, offset: u32, limit: u16) -> Result<Vec<u8>, i32> {
    let md = fs::metadata(path).map_err(|e| errno(&e))?;
    if !md.is_dir() {
        return Err(-libc::ENOTDIR);
    }
    let mut entries: Vec<Entry> = Vec::new();
    let dir = fs::read_dir(path).map_err(|e| errno(&e))?;
    for item in dir {
        let item = match item {
            Ok(i) => i,
            Err(_) => continue,
        };
        let name = item.file_name().to_string_lossy().into_owned();
        if name == "." || name == ".." {
            continue;
        }
        let md = match item.metadata() {
            Ok(m) => m,
            Err(_) => continue,
        };
        entries.push(Entry {
            kind: kind_of(&md),
            size: if md.is_file() { md.len() } else { 0 },
            mtime: mtime_ms(&md),
            name,
        });
    }
    entries.sort_by(|a, b| {
        let ad = a.kind == KIND_DIR;
        let bd = b.kind == KIND_DIR;
        bd.cmp(&ad).then_with(|| a.name.cmp(&b.name))
    });

    let total = entries.len() as u32;
    let start = (offset as usize).min(entries.len());
    let end = (start + limit as usize).min(entries.len());
    let mut b = Buf::with_capacity(8 + (end - start) * 40);
    b.u32(total);
    for e in &entries[start..end] {
        b.u8(e.kind).u8(0).u64(e.size).i64(e.mtime).str(&e.name);
    }
    Ok(b.into_vec())
}

pub fn read(path: &str, max_bytes: u32) -> Result<Vec<u8>, i32> {
    let md = fs::metadata(path).map_err(|e| errno(&e))?;
    if md.is_dir() {
        return Err(-libc::EISDIR);
    }
    let mut f = File::open(path).map_err(|e| errno(&e))?;
    let mut data = Vec::with_capacity((md.len() as usize).min(max_bytes as usize));
    let mut take = (&mut f).take(max_bytes as u64);
    take.read_to_end(&mut data).map_err(|e| errno(&e))?;
    let truncated = md.len() > data.len() as u64;
    let mut b = Buf::with_capacity(data.len() + 16);
    b.u8(if truncated { 1 } else { 0 })
        .i64(mtime_ms(&md))
        .u32(data.len() as u32)
        .bytes(&data);
    Ok(b.into_vec())
}

/// Read a small window of a file, for the read-only large file view.
pub fn read_at(path: &str, offset: u64, max_bytes: u32) -> Result<Vec<u8>, i32> {
    let mut f = File::open(path).map_err(|e| errno(&e))?;
    f.seek(SeekFrom::Start(offset)).map_err(|e| errno(&e))?;
    let mut data = Vec::new();
    let mut take = f.take(max_bytes as u64);
    take.read_to_end(&mut data).map_err(|e| errno(&e))?;
    let mut b = Buf::with_capacity(data.len() + 8);
    b.u64(offset).u32(data.len() as u32).bytes(&data);
    Ok(b.into_vec())
}

pub fn write(path: &str, if_mtime: i64, data: &[u8]) -> Result<Vec<u8>, i32> {
    let target = Path::new(path);
    let existing = fs::metadata(target).ok();
    if if_mtime != 0 {
        match &existing {
            // The file appeared or changed under us: let the app ask.
            Some(md) if mtime_ms(md) != if_mtime => return Err(-libc::EEXIST),
            None => return Err(-libc::ENOENT),
            _ => {}
        }
    }
    let dir = target.parent().unwrap_or_else(|| Path::new("."));
    if !dir.exists() {
        return Err(-libc::ENOENT);
    }
    let name = target
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "file".into());
    let tmp: PathBuf = dir.join(format!(
        ".orfs-tmp-{}-{}-{name}",
        std::process::id(),
        TMP_COUNTER.fetch_add(1, Ordering::Relaxed)
    ));

    let result = (|| -> std::io::Result<()> {
        let mut f = File::create(&tmp)?;
        f.write_all(data)?;
        f.sync_all()?;
        if let Some(md) = &existing {
            let _ = f.set_permissions(fs::Permissions::from_mode(md.permissions().mode()));
        }
        drop(f);
        fs::rename(&tmp, target)
    })();
    if let Err(e) = result {
        let _ = fs::remove_file(&tmp);
        return Err(errno(&e));
    }
    let mtime = fs::metadata(target).map(|md| mtime_ms(&md)).unwrap_or(0);
    let mut b = Buf::new();
    b.i64(mtime);
    Ok(b.into_vec())
}

pub fn stat(path: &str) -> Result<Vec<u8>, i32> {
    let md = fs::symlink_metadata(path).map_err(|e| errno(&e))?;
    let mut b = Buf::new();
    b.u8(kind_of(&md))
        .u8(0)
        .u64(if md.is_file() { md.len() } else { 0 })
        .i64(mtime_ms(&md));
    Ok(b.into_vec())
}

pub fn mkdir(path: &str) -> Result<Vec<u8>, i32> {
    fs::create_dir_all(path).map_err(|e| errno(&e))?;
    Ok(Vec::new())
}

pub fn rename(from: &str, to: &str) -> Result<Vec<u8>, i32> {
    fs::rename(from, to).map_err(|e| errno(&e))?;
    Ok(Vec::new())
}

pub fn delete(path: &str, recursive: bool) -> Result<Vec<u8>, i32> {
    let md = fs::symlink_metadata(path).map_err(|e| errno(&e))?;
    if md.is_dir() {
        if recursive {
            fs::remove_dir_all(path).map_err(|e| errno(&e))?;
        } else {
            fs::remove_dir(path).map_err(|e| errno(&e))?;
        }
    } else {
        fs::remove_file(path).map_err(|e| errno(&e))?;
    }
    Ok(Vec::new())
}

pub fn home() -> String {
    std::env::var("HOME").unwrap_or_else(|_| "/".to_string())
}

/// Decode a `PTY_OPEN` style `KEY=VAL\n` blob.  Malformed lines are skipped:
/// the shell is better off with a missing variable than with a dead terminal.
pub fn parse_env(blob: &[u8]) -> Vec<(String, String)> {
    let mut out = Vec::new();
    for line in blob.split(|b| *b == b'\n') {
        let Ok(s) = std::str::from_utf8(line) else {
            continue;
        };
        let s = s.trim();
        if s.is_empty() {
            continue;
        }
        if let Some((k, v)) = s.split_once('=') {
            if !k.is_empty() {
                out.push((k.to_string(), v.to_string()));
            }
        }
    }
    out
}

/// Decode a NUL separated argument blob.
pub fn parse_argv(blob: &[u8]) -> Vec<String> {
    blob.split(|b| *b == 0)
        .filter(|s| !s.is_empty())
        .map(|s| String::from_utf8_lossy(s).into_owned())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use orfs_plugin_api::Reader;

    fn tmpdir(tag: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!("orfs-fsx-{}-{tag}", std::process::id()));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        p
    }

    #[test]
    fn list_and_read_round_trip() {
        let dir = tmpdir("list");
        fs::write(dir.join("b.txt"), b"hello").unwrap();
        fs::create_dir(dir.join("sub")).unwrap();
        let page = list(dir.to_str().unwrap(), 0, 10).unwrap();
        let mut r = Reader::new(&page);
        let total = r.u32().unwrap();
        assert_eq!(total, 2);
        let kind = r.u8().unwrap();
        let _flags = r.u8().unwrap();
        let _size = r.u64().unwrap();
        let _mt = r.i64().unwrap();
        // Directories sort first.
        assert_eq!(kind, KIND_DIR);
        assert_eq!(r.string().unwrap(), "sub");
        let _kind = r.u8().unwrap();
        let _flags = r.u8().unwrap();
        let _size = r.u64().unwrap();
        let _mt = r.i64().unwrap();
        assert_eq!(r.string().unwrap(), "b.txt");

        let data = read(dir.join("b.txt").to_str().unwrap(), 1024).unwrap();
        let mut r = Reader::new(&data);
        assert_eq!(r.u8().unwrap(), 0);
        let _mt = r.i64().unwrap();
        let n = r.u32().unwrap();
        assert_eq!(r.bytes(n as usize).unwrap(), b"hello");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn read_reports_truncation() {
        let dir = tmpdir("trunc");
        fs::write(dir.join("big"), vec![b'x'; 100]).unwrap();
        let data = read(dir.join("big").to_str().unwrap(), 10).unwrap();
        let mut r = Reader::new(&data);
        assert_eq!(r.u8().unwrap(), 1);
        let _mt = r.i64().unwrap();
        assert_eq!(r.u32().unwrap(), 10);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_stale_mtime_refuses_the_write() {
        let dir = tmpdir("conflict");
        let f = dir.join("a.txt");
        fs::write(&f, b"one").unwrap();
        let mt = mtime_ms(&fs::metadata(&f).unwrap());
        assert!(write(f.to_str().unwrap(), mt + 1234, b"two").is_err());
        assert_eq!(fs::read(&f).unwrap(), b"one");
        // mtime 0 means force.
        assert!(write(f.to_str().unwrap(), 0, b"three").is_ok());
        assert_eq!(fs::read(&f).unwrap(), b"three");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn writes_are_atomic_and_leave_no_temp_files() {
        let dir = tmpdir("atomic");
        let f = dir.join("a.txt");
        write(f.to_str().unwrap(), 0, b"body").unwrap();
        let names: Vec<String> = fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .collect();
        assert_eq!(names, vec!["a.txt".to_string()]);
        assert_eq!(fs::read(&f).unwrap(), b"body");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn deleting_a_directory_needs_recursive() {
        let dir = tmpdir("delete");
        let sub = dir.join("sub");
        fs::create_dir(&sub).unwrap();
        fs::write(sub.join("x"), b"x").unwrap();
        assert_eq!(delete(sub.to_str().unwrap(), false), Err(-libc::ENOTEMPTY));
        assert!(delete(sub.to_str().unwrap(), true).is_ok());
        assert!(!sub.exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn env_and_argv_blobs_are_forgiving() {
        let env = parse_env(b"A=1\nB=two=2\n\nbad\n");
        assert_eq!(
            env,
            vec![
                ("A".to_string(), "1".to_string()),
                ("B".to_string(), "two=2".to_string())
            ]
        );
        let argv = parse_argv(b"sh\0-c\0echo hi\0");
        assert_eq!(argv, vec!["sh", "-c", "echo hi"]);
    }

    #[test]
    fn missing_paths_report_errno() {
        assert_eq!(read("/nonexistent/orfs", 10), Err(-libc::ENOENT));
        assert_eq!(read_at("/nonexistent/orfs", 0, 10), Err(-libc::ENOENT));
        assert_eq!(stat("/nonexistent/orfs"), Err(-libc::ENOENT));
        assert_eq!(delete("/nonexistent/orfs", true), Err(-libc::ENOENT));
    }
}
