//! Wire format and plugin ABI shared by `orfs-hostd` and its plugins.
//!
//! Every message on the daemon socket is `[u8 opcode][u32 LE length][payload]`.
//! Strings are `u16 length` followed by UTF-8 bytes, integers are little
//! endian, and nothing is JSON: a terminal and a file browser move far more
//! bytes than they do requests, so the encoding is about being cheap to write
//! and impossible to misread, not about being self describing.

use std::mem;
use std::os::raw::c_char;

/// Bumped when a frame or payload layout changes incompatibly.
pub const PROTO_VERSION: u16 = 1;
/// Largest payload either side accepts, so a corrupt length cannot make the
/// peer allocate gigabytes.
pub const MAX_FRAME: u32 = 64 << 20;

// Daemon opcodes.  The values are part of the protocol; never renumber them.
pub const OP_HELLO: u8 = 0x01;
pub const OP_HELLO_OK: u8 = 0x02;
pub const OP_ERROR: u8 = 0x03;

pub const OP_PTY_OPEN: u8 = 0x10;
pub const OP_PTY_DATA: u8 = 0x11;
pub const OP_PTY_RESIZE: u8 = 0x12;
pub const OP_PTY_EXIT: u8 = 0x13;
pub const OP_PTY_CLOSE: u8 = 0x14;
pub const OP_PTY_OPENED: u8 = 0x18;

pub const OP_FS_LIST: u8 = 0x20;
pub const OP_FS_LIST_OK: u8 = 0x21;
pub const OP_FS_READ: u8 = 0x22;
pub const OP_FS_READ_OK: u8 = 0x23;
pub const OP_FS_WRITE: u8 = 0x24;
pub const OP_FS_WRITE_OK: u8 = 0x25;
pub const OP_FS_STAT: u8 = 0x26;
pub const OP_FS_STAT_OK: u8 = 0x27;
pub const OP_FS_MKDIR: u8 = 0x28;
pub const OP_FS_MKDIR_OK: u8 = 0x29;
pub const OP_FS_RENAME: u8 = 0x2A;
pub const OP_FS_RENAME_OK: u8 = 0x2B;
pub const OP_FS_DELETE: u8 = 0x2C;
pub const OP_FS_DELETE_OK: u8 = 0x2D;
pub const OP_FS_HOME: u8 = 0x2E;
pub const OP_FS_HOME_OK: u8 = 0x2F;

pub const OP_PLUGIN_LIST: u8 = 0x30;
pub const OP_PLUGIN_LIST_OK: u8 = 0x31;
pub const OP_PLUGIN_CALL: u8 = 0x32;
pub const OP_PLUGIN_CALL_OK: u8 = 0x33;

pub const OP_PING: u8 = 0x40;
pub const OP_PONG: u8 = 0x41;

// Error codes.  Filesystem replies use the (negative) system errno so the app
// can tell "no such file" from "permission denied"; these cover the rest.
pub const ERR_PROTO: i32 = -102;
pub const ERR_NO_PLUGIN: i32 = -100;
pub const ERR_PLUGIN: i32 = -101;
pub const ERR_BAD_PATH: i32 = -103;
pub const ERR_TOO_LARGE: i32 = -104;

/// Entry kind reported by `FS_LIST` and `FS_STAT`.
pub const KIND_FILE: u8 = 0;
pub const KIND_DIR: u8 = 1;
pub const KIND_LINK: u8 = 2;
pub const KIND_OTHER: u8 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReadError {
    /// The payload ended in the middle of a field.
    Short,
    /// A string field was not valid UTF-8.
    Utf8,
    /// A length field exceeded the bytes that are actually there.
    Length,
}

/// Append-only little endian writer.
pub struct Buf {
    v: Vec<u8>,
}

impl Default for Buf {
    fn default() -> Self {
        Self::new()
    }
}

impl Buf {
    pub fn new() -> Self {
        Buf { v: Vec::new() }
    }

    pub fn with_capacity(n: usize) -> Self {
        Buf { v: Vec::with_capacity(n) }
    }

    pub fn u8(&mut self, x: u8) -> &mut Self {
        self.v.push(x);
        self
    }

    pub fn u16(&mut self, x: u16) -> &mut Self {
        self.v.extend_from_slice(&x.to_le_bytes());
        self
    }

    pub fn u32(&mut self, x: u32) -> &mut Self {
        self.v.extend_from_slice(&x.to_le_bytes());
        self
    }

    pub fn i32(&mut self, x: i32) -> &mut Self {
        self.v.extend_from_slice(&x.to_le_bytes());
        self
    }

    pub fn u64(&mut self, x: u64) -> &mut Self {
        self.v.extend_from_slice(&x.to_le_bytes());
        self
    }

    pub fn i64(&mut self, x: i64) -> &mut Self {
        self.v.extend_from_slice(&x.to_le_bytes());
        self
    }

    /// `u16` length followed by the bytes.  Strings longer than 64 KiB are
    /// truncated on a char boundary: no field in this protocol is that long,
    /// and silently writing a wrapped length would corrupt the stream.
    pub fn str(&mut self, s: &str) -> &mut Self {
        let mut end = s.len().min(u16::MAX as usize);
        while !s.is_char_boundary(end) {
            end -= 1;
        }
        let bytes = &s.as_bytes()[..end];
        self.u16(bytes.len() as u16);
        self.v.extend_from_slice(bytes);
        self
    }

    pub fn bytes(&mut self, b: &[u8]) -> &mut Self {
        self.v.extend_from_slice(b);
        self
    }

    pub fn raw_u32(&mut self, x: u32) -> &mut Self {
        self.v.extend_from_slice(&x.to_le_bytes());
        self
    }

    pub fn len(&self) -> usize {
        self.v.len()
    }

    pub fn as_slice(&self) -> &[u8] {
        &self.v
    }

    pub fn is_empty(&self) -> bool {
        self.v.is_empty()
    }

    /// The complete frame, header included.
    pub fn into_frame(self, opcode: u8) -> Vec<u8> {
        let mut out = Vec::with_capacity(self.v.len() + 5);
        out.push(opcode);
        out.extend_from_slice(&(self.v.len() as u32).to_le_bytes());
        out.extend_from_slice(&self.v);
        out
    }

    /// The payload alone, for nested plugin requests.
    pub fn into_vec(self) -> Vec<u8> {
        self.v
    }
}

/// Bounds checked reader over a payload.
pub struct Reader<'a> {
    b: &'a [u8],
    p: usize,
}

impl<'a> Reader<'a> {
    pub fn new(b: &'a [u8]) -> Self {
        Reader { b, p: 0 }
    }

    pub fn remaining(&self) -> usize {
        self.b.len() - self.p
    }

    pub fn rest(&mut self) -> &'a [u8] {
        let r = &self.b[self.p..];
        self.p = self.b.len();
        r
    }

    fn take(&mut self, n: usize) -> Result<&'a [u8], ReadError> {
        if self.remaining() < n {
            return Err(ReadError::Short);
        }
        let r = &self.b[self.p..self.p + n];
        self.p += n;
        Ok(r)
    }

    pub fn u8(&mut self) -> Result<u8, ReadError> {
        Ok(self.take(1)?[0])
    }

    pub fn u16(&mut self) -> Result<u16, ReadError> {
        let b = self.take(2)?;
        Ok(u16::from_le_bytes([b[0], b[1]]))
    }

    pub fn u32(&mut self) -> Result<u32, ReadError> {
        let b = self.take(4)?;
        Ok(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }

    pub fn i32(&mut self) -> Result<i32, ReadError> {
        Ok(self.u32()? as i32)
    }

    pub fn u64(&mut self) -> Result<u64, ReadError> {
        let b = self.take(8)?;
        let mut a = [0u8; 8];
        a.copy_from_slice(b);
        Ok(u64::from_le_bytes(a))
    }

    pub fn i64(&mut self) -> Result<i64, ReadError> {
        Ok(self.u64()? as i64)
    }

    pub fn string(&mut self) -> Result<String, ReadError> {
        let n = self.u16()? as usize;
        let b = self.take(n)?;
        std::str::from_utf8(b)
            .map(|s| s.to_owned())
            .map_err(|_| ReadError::Utf8)
    }

    /// `n` raw bytes, returned as a copy so the caller can keep them after the
    /// payload buffer is reused.
    pub fn bytes(&mut self, n: usize) -> Result<Vec<u8>, ReadError> {
        Ok(self.take(n)?.to_vec())
    }

    /// A four byte length followed by that many bytes.
    pub fn blob32(&mut self) -> Result<Vec<u8>, ReadError> {
        let n = self.u32()? as usize;
        self.bytes(n)
    }
}

// ---------------------------------------------------------------------------
// Plugin ABI
// ---------------------------------------------------------------------------

/// Bumped when `PluginInfo` or the call signature changes.
pub const PLUGIN_ABI: u32 = 1;

pub const SYM_INFO: &[u8] = b"orfs_plugin_info\0";
pub const SYM_CALL: &[u8] = b"orfs_plugin_call\0";
pub const SYM_FREE: &[u8] = b"orfs_plugin_free\0";

/// What a plugin advertises.  `name` and `version` are NUL terminated UTF-8
/// with static storage duration.
#[repr(C)]
pub struct PluginInfo {
    pub abi: u32,
    pub name: *const c_char,
    pub version: *const c_char,
}

// The pointers are to static, immutable strings inside the plugin, so sharing
// the descriptor across threads is safe.
unsafe impl Send for PluginInfo {}
unsafe impl Sync for PluginInfo {}

/// `status == 0` means `*out` holds `*out_len` bytes, freed with
/// `orfs_plugin_free`.  A negative status is an error and `*out` may still
/// hold a human readable message.
pub type PluginCallFn = unsafe extern "C" fn(
    method: *const c_char,
    input: *const u8,
    input_len: u32,
    out: *mut *mut u8,
    out_len: *mut u32,
) -> i32;

pub type PluginFreeFn = unsafe extern "C" fn(ptr: *mut u8, len: u32);

/// Hand a `Vec<u8>` to C.  The plugin frees it with `orfs_plugin_free`, which
/// walks the same boxed slice back.
pub fn into_ffi(mut v: Vec<u8>) -> (*mut u8, u32) {
    let len = v.len() as u32;
    v.shrink_to_fit();
    let ptr = v.as_mut_ptr();
    mem::forget(v);
    (ptr, len)
}

/// Rebuild and drop a slice previously produced by [`into_ffi`].
///
/// # Safety
/// `ptr` must come from [`into_ffi`] with the same `len`.
pub unsafe fn free_ffi(ptr: *mut u8, len: u32) {
    if ptr.is_null() || len == 0 {
        return;
    }
    drop(Vec::from_raw_parts(ptr, len as usize, len as usize));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip_scalars_and_strings() {
        let mut b = Buf::new();
        b.u8(7).u16(1024).u32(0xdead_beef).i32(-5).u64(1 << 40).i64(-9)
            .str("héllo");
        let frame = b.into_frame(OP_HELLO);
        assert_eq!(frame[0], OP_HELLO);
        let len = u32::from_le_bytes([frame[1], frame[2], frame[3], frame[4]]) as usize;
        assert_eq!(len, frame.len() - 5);

        let mut r = Reader::new(&frame[5..]);
        assert_eq!(r.u8().unwrap(), 7);
        assert_eq!(r.u16().unwrap(), 1024);
        assert_eq!(r.u32().unwrap(), 0xdead_beef);
        assert_eq!(r.i32().unwrap(), -5);
        assert_eq!(r.u64().unwrap(), 1 << 40);
        assert_eq!(r.i64().unwrap(), -9);
        assert_eq!(r.string().unwrap(), "héllo");
        assert_eq!(r.remaining(), 0);
    }

    #[test]
    fn reader_never_reads_past_the_end() {
        let mut r = Reader::new(&[1, 2]);
        assert_eq!(r.u16().unwrap(), 0x0201);
        assert_eq!(r.u32(), Err(ReadError::Short));
        assert_eq!(r.string(), Err(ReadError::Short));
    }

    #[test]
    fn a_bogus_string_length_is_an_error_not_a_panic() {
        let data = [0xff, 0xff, b'a'];
        let mut r = Reader::new(&data);
        assert_eq!(r.string(), Err(ReadError::Short));
    }

    #[test]
    fn overlong_strings_are_truncated_on_a_char_boundary() {
        let long = "x".repeat(u16::MAX as usize + 10);
        let mut b = Buf::new();
        b.str(&long);
        let v = b.into_vec();
        let n = u16::from_le_bytes([v[0], v[1]]) as usize;
        // The length written must match the bytes actually emitted, and the
        // truncated text must still be valid UTF-8.
        assert!(n <= u16::MAX as usize);
        assert_eq!(v.len() - 2, n);
        assert!(std::str::from_utf8(&v[2..]).is_ok());
    }

    #[test]
    fn ffi_round_trip_frees() {
        let data = vec![1u8, 2, 3, 4];
        let (ptr, len) = into_ffi(data.clone());
        unsafe {
            assert_eq!(std::slice::from_raw_parts(ptr, len as usize), &data[..]);
            free_ffi(ptr, len);
        }
    }
}
