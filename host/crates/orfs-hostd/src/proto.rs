//! Frame transport: `[u8 opcode][u32 LE length][payload]`.
//!
//! A reader waits for whole frames, so a handler never has to deal with a
//! message split across TCP segments.  The length cap keeps a corrupt header
//! from turning into a huge allocation.

use std::io::{self, Read, Write};

use orfs_plugin_api::{OP_ERROR, MAX_FRAME};

pub fn write_frame<W: Write>(w: &mut W, opcode: u8, payload: &[u8]) -> io::Result<()> {
    let mut head = [0u8; 5];
    head[0] = opcode;
    head[1..].copy_from_slice(&(payload.len() as u32).to_le_bytes());
    w.write_all(&head)?;
    w.write_all(payload)?;
    w.flush()
}

/// `Ok(None)` is a clean end of stream.
pub fn read_frame<R: Read>(r: &mut R) -> io::Result<Option<(u8, Vec<u8>)>> {
    let mut head = [0u8; 5];
    let mut got = 0;
    while got < head.len() {
        match r.read(&mut head[got..]) {
            Ok(0) if got == 0 => return Ok(None),
            Ok(0) => {
                return Err(io::Error::new(
                    io::ErrorKind::UnexpectedEof,
                    "truncated frame header",
                ))
            }
            Ok(n) => got += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        }
    }
    let len = u32::from_le_bytes([head[1], head[2], head[3], head[4]]);
    if len > MAX_FRAME {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "frame too large"));
    }
    let mut payload = vec![0u8; len as usize];
    if let Err(e) = r.read_exact(&mut payload) {
        return Err(io::Error::new(
            io::ErrorKind::UnexpectedEof,
            format!("truncated frame payload: {e}"),
        ));
    }
    Ok(Some((head[0], payload)))
}

/// Build an `ERROR` payload.
pub fn error_payload(req_id: u32, code: i32, msg: &str) -> Vec<u8> {
    let mut b = orfs_plugin_api::Buf::new();
    b.u32(req_id).i32(code).str(msg);
    b.into_frame(OP_ERROR)[5..].to_vec()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frames_round_trip_through_a_pipe() {
        let mut wire: Vec<u8> = Vec::new();
        write_frame(&mut wire, 0x10, b"hello").unwrap();
        write_frame(&mut wire, 0x11, b"").unwrap();
        let mut cur = io::Cursor::new(wire);
        let (op, p) = read_frame(&mut cur).unwrap().unwrap();
        assert_eq!(op, 0x10);
        assert_eq!(p, b"hello");
        let (op, p) = read_frame(&mut cur).unwrap().unwrap();
        assert_eq!(op, 0x11);
        assert!(p.is_empty());
        assert!(read_frame(&mut cur).unwrap().is_none());
    }

    #[test]
    fn a_short_header_is_an_error_and_a_clean_close_is_none() {
        let mut cur = io::Cursor::new(vec![0x10, 0x01]);
        assert!(read_frame(&mut cur).is_err());
        let mut empty = io::Cursor::new(Vec::new());
        assert!(read_frame(&mut empty).unwrap().is_none());
    }

    #[test]
    fn an_oversized_length_is_rejected_before_allocating() {
        let mut head = vec![0x10u8];
        head.extend_from_slice(&(MAX_FRAME + 1).to_le_bytes());
        let mut cur = io::Cursor::new(head);
        assert!(read_frame(&mut cur).is_err());
    }
}
