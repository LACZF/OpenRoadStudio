# orfs-hostd

The workbench daemon: it gives the OpenROADViewer hap the three things a
sandboxed app cannot do itself — a shell on a pty, access to the project tree,
and plugins.  It runs as the logged in user, listens on `127.0.0.1` only, and
serves one framed protocol to the app.

```sh
cargo test --workspace          # run from ohos/host
cargo build --release
target/release/orfs-hostd --port 46000 --plugin-dir target/release
target/release/orfs-hostd --selftest --plugin-dir target/release
```

`make ohos-host` and `make ohos-host-run` in the repository root wrap the same
commands.  The daemon has no runtime configuration beyond its arguments:

| Argument | Meaning |
| -------- | ------- |
| `--port N` | listen port (default `46000`) |
| `--plugin-dir DIR` | load `*.so` plugins from DIR (repeatable; defaults to `plugins/` next to the binary and `$XDG_DATA_HOME/orfs-host/plugins`) |
| `--token T` | require this token in the client hello |
| `--log FILE` | also append log lines to FILE |
| `--selftest` | open a pty, run the plugins, exit 0/1 |

Layout:

```
crates/orfs-plugin-api   wire codec + plugin ABI (shared with plugins)
crates/orfs-hostd        protocol, pty, filesystem, plugin host
plugins/git              git log/detail/status as a plugin
```

Threads: one for `accept`, one per connection, one per terminal.  The terminal
thread owns the pty master and polls both directions, so closing a shell is a
single decision and a slow shell cannot block the request loop.  No async
runtime: idle terminals cost a `poll` timeout and nothing else.

## Protocol

`[u8 opcode][u32 LE length][payload]`; strings are `u16 length + UTF-8`,
integers are little endian, and there is no JSON.  One connection multiplexes
requests (by `reqId`) and terminals (by `chan`).

| Opcode | Direction | Payload |
| ------ | --------- | ------- |
| `0x01` HELLO | app → daemon | `u8 proto, u16 appVersion, str token` |
| `0x02` HELLO_OK | daemon → app | `u8 proto, u16 serverVersion, u32 maxFrame` |
| `0x03` ERROR | daemon → app | `u32 reqId, i32 code, str message` |
| `0x10` PTY_OPEN | app → daemon | `u32 chan, u16 cols, u16 rows, str cwd, u16 envLen + "K=V\n"…, u16 argvLen + "arg\0"…` |
| `0x18` PTY_OPENED | daemon → app | `u32 chan, i32 errno(-), i32 pid` |
| `0x11` PTY_DATA | both | `u32 chan` + bytes |
| `0x12` PTY_RESIZE | app → daemon | `u32 chan, u16 cols, u16 rows` |
| `0x13` PTY_EXIT | daemon → app | `u32 chan, i32 status` |
| `0x14` PTY_CLOSE | app → daemon | `u32 chan` |
| `0x20` FS_LIST | app → daemon | `u32 reqId, str path, u32 offset, u16 limit` |
| `0x21` FS_LIST_OK | daemon → app | `reqId, i32 err, u32 total, {u8 kind, u8 flags, u64 size, i64 mtimeMs, str name}…` |
| `0x22` FS_READ | app → daemon | `reqId, str path, u32 maxBytes` |
| `0x23` FS_READ_OK | daemon → app | `reqId, i32 err, u8 truncated, i64 mtimeMs, u32 len + bytes` |
| `0x24` FS_WRITE | app → daemon | `reqId, str path, i64 ifMtimeMs (0 = force), u32 len + bytes` |
| `0x25` FS_WRITE_OK | daemon → app | `reqId, i32 err, i64 mtimeMs` |
| `0x26`/`0x27` FS_STAT | | `reqId, str path` → `reqId, i32 err, u8 kind, u8 flags, u64 size, i64 mtimeMs` |
| `0x28`/`0x2A`/`0x2C` FS_MKDIR/RENAME/DELETE | | `reqId, str …` → `reqId, i32 err` (delete also takes `u8 recursive`) |
| `0x2E`/`0x2F` FS_HOME | | `reqId` → `reqId, i32 err, str home` |
| `0x30`/`0x31` PLUGIN_LIST | | `reqId` → `reqId, i32 err, u32 count, {str name, str version}…` |
| `0x32`/`0x33` PLUGIN_CALL | | `reqId, str plugin, str method, u32 len + bytes` → `reqId, i32 status, u32 len + bytes` |
| `0x40`/`0x41` PING/PONG | | `u32 reqId` |

Filesystem errors are negative `errno` values, so the app can tell "no such
file" (`-2`) from "permission denied" (`-13`) and "file changed on disk"
(`-17`).  Writes go to a temporary file in the same directory, are `fsync`ed
and renamed, and are refused when the modification time the app read the file
with no longer matches (`-EEXIST`), unless the app asks to force it.

## Plugin ABI

A plugin is a `cdylib` exporting three C symbols:

```c
#define ORFS_PLUGIN_ABI 1
typedef struct { uint32_t abi; const char *name; const char *version; } OrfsPluginInfo;

OrfsPluginInfo *orfs_plugin_info(void);
int32_t orfs_plugin_call(const char *method, const uint8_t *in, uint32_t in_len,
                         uint8_t **out, uint32_t *out_len);  /* 0 = ok */
void orfs_plugin_free(uint8_t *out, uint32_t out_len);
```

`out` is allocated by the plugin and freed with `orfs_plugin_free`; on a
non-zero status it holds an error message.  The host rejects a plugin whose
`abi` is not current, logs it and keeps going, and catches panics so a bad
plugin cannot take the terminals down.

### Git plugin

`plugins/git` (`liborfs_git.so`) runs the `git` client (so worktrees,
submodules and `insteadOf` remotes behave exactly as in a shell) and parses the
output into the binary layouts below:

| Method | Request | Response |
| ------ | ------- | -------- |
| `log` | `str repo, u32 skip, u32 limit, str rev` | `u32 count, {20B hash, 20B firstParent, i64 time, str author, str subject, str refs}…` |
| `detail` | `str repo, 40B hashHex` | `str body, u32 count, {u8 status, str path}…` |
| `diff` | `str repo, str hash, str path` | `str patch, u8 truncated` – the commit's unified diff for one file (capped at 60 KB, flagged when cut) |
| `status` | `str repo` | `u32 count, {u8 x, u8 y, str path}…` |

Use it as the template for a new plugin: copy `plugins/git`, change the name in
`orfs_plugin_info`, implement the methods, and add the crate to the workspace
members.  `cargo build --release` produces a `.so` that the daemon picks up
from `--plugin-dir` on the next start.
