//! Git plugin: `log`, `detail` and `status`, parsed from the `git` client.
//!
//! Running the client instead of linking libgit2 keeps the plugin small and
//! means it agrees with what the user sees in a terminal, including worktrees,
//! submodules and `insteadOf` remotes.  The parsing and the binary encoding of
//! the answer stay here so the app never sees text it has to re-split.

use std::ffi::{c_char, CStr};
use std::io::Read;
use std::panic::catch_unwind;
use std::process::{Command, Stdio};
use std::sync::OnceLock;

use orfs_plugin_api::{free_ffi, into_ffi, Buf, PluginInfo, Reader, PLUGIN_ABI};

const NAME: &[u8] = b"git\0";
const VERSION: &[u8] = b"1.0.0\0";

static INFO: OnceLock<PluginInfo> = OnceLock::new();

#[no_mangle]
pub extern "C" fn orfs_plugin_info() -> *const PluginInfo {
    INFO.get_or_init(|| PluginInfo {
        abi: PLUGIN_ABI,
        name: NAME.as_ptr() as *const c_char,
        version: VERSION.as_ptr() as *const c_char,
    })
}

#[no_mangle]
pub unsafe extern "C" fn orfs_plugin_free(ptr: *mut u8, len: u32) {
    free_ffi(ptr, len)
}

type Fail = (i32, String);

fn fail(msg: impl Into<String>) -> Fail {
    (1, msg.into())
}

fn run_git(repo: &str, args: &[&str]) -> Result<Vec<u8>, Fail> {
    let mut cmd = Command::new("git");
    cmd.arg("--no-pager").arg("-C").arg(repo);
    cmd.args(args);
    // Keep the output stable across user configuration.
    cmd.env("GIT_TERMINAL_PROMPT", "0");
    cmd.env("LC_ALL", "C");
    let out = match cmd.output() {
        Ok(o) => o,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            return Err(fail("git is not installed or not in PATH"))
        }
        Err(e) => return Err(fail(format!("cannot run git: {e}"))),
    };
    if !out.status.success() {
        return Err(fail(
            String::from_utf8_lossy(&out.stderr).trim().to_string(),
        ));
    }
    Ok(out.stdout)
}

/// A patch larger than this is cut: the payload is carried in a `u16` string
/// and the pane is not a code review tool.  A cut patch is flagged.
const DIFF_CAP: usize = 60000;

/// Run git and keep at most `cap` bytes of stdout.
fn run_git_capped(repo: &str, args: &[&str], cap: usize) -> Result<(Vec<u8>, bool), Fail> {
    let mut cmd = Command::new("git");
    cmd.arg("--no-pager").arg("-C").arg(repo);
    cmd.args(args);
    cmd.env("GIT_TERMINAL_PROMPT", "0");
    cmd.env("LC_ALL", "C");
    cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            return Err(fail("git is not installed or not in PATH"))
        }
        Err(e) => return Err(fail(format!("cannot run git: {e}"))),
    };
    let mut out: Vec<u8> = Vec::new();
    if let Some(stdout) = child.stdout.take() {
        let _ = stdout.take(cap as u64 + 1).read_to_end(&mut out);
    }
    let truncated = out.len() > cap;
    if truncated {
        out.truncate(cap);
        let _ = child.kill();
    }
    let status = child.wait();
    if !truncated {
        match status {
            Ok(s) if s.success() => {}
            Ok(_) => {
                let mut err = String::new();
                if let Some(mut se) = child.stderr.take() {
                    let _ = se.read_to_string(&mut err);
                }
                return Err(fail(err.trim().to_string()));
            }
            Err(e) => return Err(fail(format!("git: {e}"))),
        }
    }
    Ok((out, truncated))
}

fn text(b: &[u8]) -> String {
    // Commit messages are arbitrary bytes; a control character would collide
    // with the field separators in the log format.
    String::from_utf8_lossy(b)
        .chars()
        .map(|c| if (c as u32) < 0x20 && c != '\n' && c != '\t' { ' ' } else { c })
        .collect::<String>()
        .trim()
        .to_string()
}

fn hex_hash(s: &str) -> Option<[u8; 20]> {
    if s.len() < 40 {
        return None;
    }
    let mut out = [0u8; 20];
    for (i, slot) in out.iter_mut().enumerate() {
        *slot = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).ok()?;
    }
    Some(out)
}

pub fn log(repo: &str, rev: &str, skip: u32, limit: u32) -> Result<Vec<u8>, Fail> {
    if repo.is_empty() {
        return Err(fail("no repository path"));
    }
    let skip_s = skip.to_string();
    let limit_s = limit.clamp(1, 500).to_string();
    let mut args: Vec<&str> = vec![
        "log",
        "--date=unix",
        "--format=%H%x1f%P%x1f%at%x1f%an%x1f%D%x1f%s%x1e",
        "--skip",
        &skip_s,
        "-n",
        &limit_s,
    ];
    if !rev.is_empty() {
        args.push(rev);
    }
    args.push("--");
    let raw = run_git(repo, &args)?;

    let mut b = Buf::new();
    let records: Vec<&[u8]> = raw.split(|c| *c == 0x1e).collect();
    let mut parsed: Vec<Buf> = Vec::new();
    for rec in records {
        let rec = String::from_utf8_lossy(rec);
        let rec = rec.trim_matches('\n');
        if rec.is_empty() {
            continue;
        }
        let fields: Vec<&str> = rec.split('\u{1f}').collect();
        if fields.len() < 6 {
            continue;
        }
        let Some(hash) = hex_hash(fields[0]) else {
            continue;
        };
        let mut parent = [0u8; 20];
        if let Some(p) = fields[1].split_whitespace().next() {
            if let Some(h) = hex_hash(p) {
                parent = h;
            }
        }
        let time: i64 = fields[2].trim().parse().unwrap_or(0);
        let mut item = Buf::new();
        item.bytes(&hash)
            .bytes(&parent)
            .i64(time)
            .str(&text(fields[3].as_bytes()))
            .str(&text(fields[5].as_bytes()))
            .str(&text(fields[4].as_bytes()));
        parsed.push(item);
    }
    b.u32(parsed.len() as u32);
    for item in parsed {
        b.bytes(item.as_slice());
    }
    Ok(b.into_vec())
}

/// Full message plus the files the commit touched.
pub fn detail(repo: &str, hash_hex: &str) -> Result<Vec<u8>, Fail> {
    let body = run_git(repo, &["show", "-s", "--format=%B", hash_hex])?;
    let names = run_git(repo, &["show", "--name-status", "--format=", "-z", hash_hex])?;

    let mut files: Vec<(u8, String)> = Vec::new();
    let mut tokens = names.split(|c| *c == 0).filter(|t| !t.is_empty());
    while let Some(status) = tokens.next() {
        let s = String::from_utf8_lossy(status);
        let first = s.chars().next().unwrap_or('M');
        if first == 'R' || first == 'C' {
            let _old = tokens.next();
            if let Some(newp) = tokens.next() {
                files.push((first as u8, text(newp)));
            }
        } else if let Some(path) = tokens.next() {
            files.push((first as u8, text(path)));
        }
    }

    let mut b = Buf::new();
    b.str(&String::from_utf8_lossy(&body).trim().to_string());
    b.u32(files.len() as u32);
    for (status, path) in files {
        b.u8(status).str(&path);
    }
    Ok(b.into_vec())
}

/// The patch a commit made to one file, as unified diff text.
pub fn diff(repo: &str, hash: &str, path: &str) -> Result<Vec<u8>, Fail> {
    if repo.is_empty() || hash.is_empty() || path.is_empty() {
        return Err(fail("bad diff request"));
    }
    let (raw, truncated) = run_git_capped(
        repo,
        &[
            "show",
            "--no-color",
            "--no-ext-diff",
            "--format=",
            "-U3",
            hash,
            "--",
            path,
        ],
        DIFF_CAP,
    )?;
    let body = String::from_utf8_lossy(&raw).to_string();
    let mut b = Buf::new();
    b.str(&body).u8(if truncated { 1 } else { 0 });
    Ok(b.into_vec())
}

pub fn status(repo: &str) -> Result<Vec<u8>, Fail> {
    let raw = run_git(
        repo,
        &["status", "--porcelain=v2", "-z", "--untracked-files=all"],
    )?;
    let mut out: Vec<(u8, u8, String)> = Vec::new();
    let mut tokens = raw.split(|c| *c == 0).filter(|t| !t.is_empty()).peekable();
    while let Some(tok) = tokens.next() {
        let s = String::from_utf8_lossy(tok);
        let s = s.trim_end_matches('\n');
        let fields: Vec<&str> = s.split(' ').collect();
        let kind = fields.first().copied().unwrap_or("");
        match kind {
            "1" | "u" => {
                let xy = fields.get(1).copied().unwrap_or("..");
                let path = fields.get(8).copied().unwrap_or("");
                let (hi, lo) = xy_pair(xy);
                out.push((hi, lo, text(path.as_bytes())));
            }
            "2" => {
                let xy = fields.get(1).copied().unwrap_or("..");
                let path = fields.get(9).copied().unwrap_or("");
                let (hi, lo) = xy_pair(xy);
                out.push((hi, lo, text(path.as_bytes())));
                // The original path follows as its own NUL terminated token.
                let _ = tokens.next();
            }
            "?" => {
                let path = s.get(2..).unwrap_or("");
                out.push((b'?', b'?', text(path.as_bytes())));
            }
            "!" => {
                let path = s.get(2..).unwrap_or("");
                out.push((b'!', b'!', text(path.as_bytes())));
            }
            _ => {}
        }
    }
    let mut b = Buf::new();
    b.u32(out.len() as u32);
    for (hi, lo, path) in out {
        b.u8(hi).u8(lo).str(&path);
    }
    Ok(b.into_vec())
}

fn xy_pair(xy: &str) -> (u8, u8) {
    let mut it = xy.bytes();
    (it.next().unwrap_or(b'.'), it.next().unwrap_or(b'.'))
}

fn dispatch(method: &str, input: &[u8]) -> Result<Vec<u8>, Fail> {
    match method {
        "log" => {
            let mut r = Reader::new(input);
            let repo = r.string().map_err(|_| fail("bad log request"))?;
            let skip = r.u32().map_err(|_| fail("bad log request"))?;
            let limit = r.u32().map_err(|_| fail("bad log request"))?;
            let rev = r.string().unwrap_or_default();
            log(&repo, &rev, skip, limit)
        }
        "detail" => {
            let mut r = Reader::new(input);
            let repo = r.string().map_err(|_| fail("bad detail request"))?;
            let hash = r.string().map_err(|_| fail("bad detail request"))?;
            detail(&repo, &hash)
        }
        "diff" => {
            let mut r = Reader::new(input);
            let repo = r.string().map_err(|_| fail("bad diff request"))?;
            let hash = r.string().map_err(|_| fail("bad diff request"))?;
            let path = r.string().map_err(|_| fail("bad diff request"))?;
            diff(&repo, &hash, &path)
        }
        "status" => {
            let mut r = Reader::new(input);
            let repo = r.string().map_err(|_| fail("bad status request"))?;
            status(&repo)
        }
        other => Err(fail(format!("unknown method {other}"))),
    }
}

#[no_mangle]
pub unsafe extern "C" fn orfs_plugin_call(
    method: *const c_char,
    input: *const u8,
    input_len: u32,
    out: *mut *mut u8,
    out_len: *mut u32,
) -> i32 {
    if out.is_null() || out_len.is_null() {
        return 2;
    }
    *out = std::ptr::null_mut();
    *out_len = 0;
    let method = if method.is_null() {
        String::new()
    } else {
        CStr::from_ptr(method).to_string_lossy().into_owned()
    };
    let input: &[u8] = if input.is_null() || input_len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(input, input_len as usize)
    };

    let result = catch_unwind(|| dispatch(&method, input));
    let (status, payload) = match result {
        Ok(Ok(v)) => (0, v),
        Ok(Err((code, msg))) => (code, msg.into_bytes()),
        Err(_) => (3, b"git plugin panicked".to_vec()),
    };
    let (ptr, len) = into_ffi(payload);
    *out = ptr;
    *out_len = len;
    status
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;
    use std::process::Command as Cmd;

    fn have_git() -> bool {
        Cmd::new("git").arg("--version").output().is_ok()
    }

    struct Repo {
        dir: PathBuf,
    }

    impl Drop for Repo {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }

    fn repo(tag: &str) -> Option<Repo> {
        if !have_git() {
            eprintln!("skipping: git not available");
            return None;
        }
        let dir = std::env::temp_dir().join(format!("orfs-git-{}-{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let run = |args: &[&str]| {
            let st = Cmd::new("git")
                .arg("-C")
                .arg(&dir)
                .args(args)
                .env("GIT_AUTHOR_NAME", "T")
                .env("GIT_AUTHOR_EMAIL", "t@example.com")
                .env("GIT_COMMITTER_NAME", "T")
                .env("GIT_COMMITTER_EMAIL", "t@example.com")
                .output()
                .unwrap();
            assert!(st.status.success(), "{:?}: {}", args, String::from_utf8_lossy(&st.stderr));
        };
        run(&["init", "-q", "-b", "main"]);
        std::fs::write(dir.join("a.txt"), b"one\n").unwrap();
        run(&["add", "a.txt"]);
        run(&["commit", "-q", "-m", "first commit"]);
        std::fs::write(dir.join("a.txt"), b"two\n").unwrap();
        std::fs::write(dir.join("b.txt"), b"new\n").unwrap();
        run(&["add", "."]);
        run(&["commit", "-q", "-m", "second commit"]);
        Some(Repo { dir })
    }

    #[test]
    fn log_returns_newest_first_with_decoded_fields() {
        let Some(r) = repo("log") else { return };
        let data = log(r.dir.to_str().unwrap(), "", 0, 10).unwrap();
        let mut rd = Reader::new(&data);
        assert_eq!(rd.u32().unwrap(), 2);
        let hash = rd.bytes(20).unwrap();
        assert_eq!(hash.len(), 20);
        let parent = rd.bytes(20).unwrap();
        assert!(parent.iter().any(|b| *b != 0));
        let _time = rd.i64().unwrap();
        assert_eq!(rd.string().unwrap(), "T");
        assert_eq!(rd.string().unwrap(), "second commit");
        // refs decoration names the current branch
        let refs = rd.string().unwrap();
        assert!(refs.is_empty() || refs.contains("main"));
    }

    #[test]
    fn log_pages_with_skip_and_limit() {
        let Some(r) = repo("page") else { return };
        let data = log(r.dir.to_str().unwrap(), "", 1, 1).unwrap();
        let mut rd = Reader::new(&data);
        assert_eq!(rd.u32().unwrap(), 1);
        let _ = rd.bytes(20).unwrap();
        let _ = rd.bytes(20).unwrap();
        let _ = rd.i64().unwrap();
        let _ = rd.string().unwrap();
        assert_eq!(rd.string().unwrap(), "first commit");
    }

    #[test]
    fn detail_lists_changed_files() {
        let Some(r) = repo("detail") else { return };
        let log_data = log(r.dir.to_str().unwrap(), "", 0, 1).unwrap();
        let mut rd = Reader::new(&log_data);
        let _ = rd.u32().unwrap();
        let hash = rd.bytes(20).unwrap();
        let hex: String = hash.iter().map(|b| format!("{b:02x}")).collect();
        let data = detail(r.dir.to_str().unwrap(), &hex).unwrap();
        let mut rd = Reader::new(&data);
        assert_eq!(rd.string().unwrap(), "second commit");
        assert_eq!(rd.u32().unwrap(), 2);
        let mut seen = Vec::new();
        for _ in 0..2 {
            let status = rd.u8().unwrap();
            seen.push((status as char, rd.string().unwrap()));
        }
        seen.sort_by(|a, b| a.1.cmp(&b.1));
        assert_eq!(
            seen,
            vec![('M', "a.txt".to_string()), ('A', "b.txt".to_string())]
        );
    }

    #[test]
    fn status_reports_modified_and_untracked() {
        let Some(r) = repo("status") else { return };
        std::fs::write(r.dir.join("a.txt"), b"three\n").unwrap();
        std::fs::write(r.dir.join("c.txt"), b"c\n").unwrap();
        let data = status(r.dir.to_str().unwrap()).unwrap();
        let mut rd = Reader::new(&data);
        let n = rd.u32().unwrap();
        assert_eq!(n, 2);
        let mut seen = Vec::new();
        for _ in 0..n {
            let hi = rd.u8().unwrap();
            let lo = rd.u8().unwrap();
            seen.push((hi as char, lo as char, rd.string().unwrap()));
        }
        assert!(seen.iter().any(|(_, _, p)| p == "a.txt"));
        assert!(seen.iter().any(|(h, _, p)| *h == '?' && p == "c.txt"));
    }

    #[test]
    fn diff_shows_the_change_for_one_file() {
        let Some(r) = repo("diff") else { return };
        let log_data = log(r.dir.to_str().unwrap(), "", 0, 1).unwrap();
        let mut rd = Reader::new(&log_data);
        let _ = rd.u32().unwrap();
        let hash = rd.bytes(20).unwrap();
        let hex: String = hash.iter().map(|b| format!("{b:02x}")).collect();
        let data = diff(r.dir.to_str().unwrap(), &hex, "a.txt").unwrap();
        let mut rd = Reader::new(&data);
        let patch = rd.string().unwrap();
        assert_eq!(rd.u8().unwrap(), 0);
        assert!(patch.contains("@@"), "{patch}");
        assert!(patch.contains("+two"), "{patch}");
        assert!(patch.contains("-one"), "{patch}");
        // Another file in the same commit has its own patch; a file that the
        // commit did not touch has none.
        let other = diff(r.dir.to_str().unwrap(), &hex, "b.txt").unwrap();
        let mut rd = Reader::new(&other);
        assert!(rd.string().unwrap().contains("+new"));
        let none = diff(r.dir.to_str().unwrap(), &hex, "missing.txt").unwrap();
        let mut rd = Reader::new(&none);
        assert!(rd.string().unwrap().is_empty());
    }

    #[test]
    fn a_bad_request_is_an_error_not_a_crash() {
        let mut r = Reader::new(b"");
        assert!(dispatch("log", &[]).is_err());
        assert!(dispatch("nope", &[]).is_err());
        assert!(r.u32().is_err());
    }

    #[test]
    fn hash_parsing_rejects_garbage() {
        assert!(hex_hash("zz").is_none());
        assert!(hex_hash(&"a".repeat(40)).is_some());
    }
}
