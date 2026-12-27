import { util } from '@kit.ArkTS';

// Opcodes of the orfs-hostd protocol.  The numeric values are part of the wire
// format; keep them in step with ohos/host/crates/orfs-plugin-api/src/lib.rs.
export class HostOp {
  static readonly HELLO: number = 0x01;
  static readonly HELLO_OK: number = 0x02;
  static readonly ERROR: number = 0x03;

  static readonly PTY_OPEN: number = 0x10;
  static readonly PTY_DATA: number = 0x11;
  static readonly PTY_RESIZE: number = 0x12;
  static readonly PTY_EXIT: number = 0x13;
  static readonly PTY_CLOSE: number = 0x14;
  static readonly PTY_OPENED: number = 0x18;

  static readonly FS_LIST: number = 0x20;
  static readonly FS_LIST_OK: number = 0x21;
  static readonly FS_READ: number = 0x22;
  static readonly FS_READ_OK: number = 0x23;
  static readonly FS_WRITE: number = 0x24;
  static readonly FS_WRITE_OK: number = 0x25;
  static readonly FS_STAT: number = 0x26;
  static readonly FS_STAT_OK: number = 0x27;
  static readonly FS_MKDIR: number = 0x28;
  static readonly FS_MKDIR_OK: number = 0x29;
  static readonly FS_RENAME: number = 0x2A;
  static readonly FS_RENAME_OK: number = 0x2B;
  static readonly FS_DELETE: number = 0x2C;
  static readonly FS_DELETE_OK: number = 0x2D;
  static readonly FS_HOME: number = 0x2E;
  static readonly FS_HOME_OK: number = 0x2F;

  static readonly PLUGIN_LIST: number = 0x30;
  static readonly PLUGIN_LIST_OK: number = 0x31;
  static readonly PLUGIN_CALL: number = 0x32;
  static readonly PLUGIN_CALL_OK: number = 0x33;

  static readonly PING: number = 0x40;
  static readonly PONG: number = 0x41;
}

export class EntryKind {
  static readonly FILE: number = 0;
  static readonly DIR: number = 1;
  static readonly LINK: number = 2;
  static readonly OTHER: number = 3;
}

export class HostErr {
  static readonly NO_PLUGIN: number = -100;
  static readonly PLUGIN: number = -101;
  static readonly PROTO: number = -102;
  static readonly BAD_PATH: number = -103;
  static readonly TOO_LARGE: number = -104;

  // The errno values the filesystem service forwards are negative already.
  static text(err: number): string {
    const e: number = err < 0 ? -err : err;
    switch (e) {
      case 1: return 'operation not permitted';
      case 2: return 'no such file or directory';
      case 5: return 'input/output error';
      case 13: return 'permission denied';
      case 17: return 'file changed on disk';
      case 20: return 'not a directory';
      case 21: return 'is a directory';
      case 28: return 'no space left on device';
      case 36: return 'file name too long';
      case 40: return 'too many symbolic links';
      case 100: return 'host has no such plugin';
      case 101: return 'plugin error';
      case 102: return 'protocol error';
      case 103: return 'bad path';
      case 104: return 'too large';
      default: return 'error ' + e.toString();
    }
  }
}

const ENCODER: util.TextEncoder = new util.TextEncoder('utf-8');

function decodeUtf8(bytes: Uint8Array): string {
  if (bytes.byteLength === 0) {
    return '';
  }
  const dec: util.TextDecoder = util.TextDecoder.create('utf-8',
    { ignoreBOM: true });
  return dec.decodeToString(bytes);
}

export function encodeUtf8(s: string): Uint8Array {
  if (s.length === 0) {
    // TextEncoder returns undefined for an empty string on this platform.
    return new Uint8Array(0);
  }
  const out: Uint8Array | undefined = ENCODER.encodeInto(s);
  return out === undefined ? new Uint8Array(0) : out;
}

// Little endian payload writer.  Requests are small, so a growable byte array
// is plenty; the hot direction (frames, terminal output) never comes through
// here.
export class HostBuf {
  private buf: Uint8Array = new Uint8Array(64);
  private len: number = 0;

  private ensure(extra: number): void {
    if (this.len + extra <= this.buf.byteLength) {
      return;
    }
    let cap: number = this.buf.byteLength * 2;
    while (cap < this.len + extra) {
      cap = cap * 2;
    }
    const grown: Uint8Array = new Uint8Array(cap);
    grown.set(this.buf.subarray(0, this.len), 0);
    this.buf = grown;
  }

  u8(v: number): HostBuf {
    this.ensure(1);
    this.buf[this.len] = v & 0xff;
    this.len += 1;
    return this;
  }

  u16(v: number): HostBuf {
    this.ensure(2);
    const dv: DataView = new DataView(this.buf.buffer);
    dv.setUint16(this.len, v & 0xffff, true);
    this.len += 2;
    return this;
  }

  u32(v: number): HostBuf {
    this.ensure(4);
    const dv: DataView = new DataView(this.buf.buffer);
    dv.setUint32(this.len, v >>> 0, true);
    this.len += 4;
    return this;
  }

  i32(v: number): HostBuf {
    return this.u32(v);
  }

  i64(v: number): HostBuf {
    const lo: number = v % 4294967296;
    const hi: number = Math.floor(v / 4294967296);
    this.u32(lo < 0 ? lo + 4294967296 : lo);
    this.i32(hi);
    return this;
  }

  str(s: string): HostBuf {
    const bytes: Uint8Array = encodeUtf8(s);
    let n: number = bytes.byteLength;
    let body: Uint8Array = bytes;
    if (n > 65535) {
      n = 65535;
      body = bytes.subarray(0, n);
    }
    this.u16(n);
    this.bytes(body);
    return this;
  }

  bytes(b: Uint8Array): HostBuf {
    this.ensure(b.byteLength);
    this.buf.set(b, this.len);
    this.len += b.byteLength;
    return this;
  }

  blob(b: Uint8Array): HostBuf {
    this.u32(b.byteLength);
    return this.bytes(b);
  }

  // The payload alone, for a plugin request nested in another frame.
  payload(): Uint8Array {
    const out: Uint8Array = new Uint8Array(this.len);
    out.set(this.buf.subarray(0, this.len), 0);
    return out;
  }

  frame(op: number): ArrayBuffer {
    const out: Uint8Array = new Uint8Array(5 + this.len);
    out[0] = op;
    const dv: DataView = new DataView(out.buffer);
    dv.setUint32(1, this.len, true);
    out.set(this.buf.subarray(0, this.len), 5);
    return out.buffer as ArrayBuffer;
  }
}

// Little endian payload reader.  Every getter is bounds checked and throws
// instead of returning a plausible looking wrong value.
export class HostReader {
  private dv: DataView;
  private p: number = 0;
  private end: number;

  constructor(buf: ArrayBuffer, offset: number = 0, length: number = -1) {
    const n: number = length < 0 ? buf.byteLength - offset : length;
    this.dv = new DataView(buf, offset, n);
    this.end = n;
  }

  remaining(): number {
    return this.end - this.p;
  }

  private need(n: number): void {
    if (this.p + n > this.end) {
      throw new Error('short payload');
    }
  }

  u8(): number {
    this.need(1);
    const v: number = this.dv.getUint8(this.p);
    this.p += 1;
    return v;
  }

  u16(): number {
    this.need(2);
    const v: number = this.dv.getUint16(this.p, true);
    this.p += 2;
    return v;
  }

  u32(): number {
    this.need(4);
    const v: number = this.dv.getUint32(this.p, true);
    this.p += 4;
    return v;
  }

  i32(): number {
    this.need(4);
    const v: number = this.dv.getInt32(this.p, true);
    this.p += 4;
    return v;
  }

  i64(): number {
    const lo: number = this.u32();
    const hi: number = this.i32();
    return hi * 4294967296 + lo;
  }

  str(): string {
    const n: number = this.u16();
    const b: Uint8Array = this.bytes(n);
    return decodeUtf8(b);
  }

  bytes(n: number): Uint8Array {
    this.need(n);
    const out: Uint8Array = new Uint8Array(this.dv.buffer,
      this.dv.byteOffset + this.p, n);
    this.p += n;
    return out;
  }

  rest(): Uint8Array {
    return this.bytes(this.end - this.p);
  }

  // A reader over what is left, so a reply handler can skip the request id
  // without copying the payload.
  sub(): HostReader {
    return new HostReader(this.dv.buffer as ArrayBuffer,
      this.dv.byteOffset + this.p, this.end - this.p);
  }
}

export function hex(bytes: Uint8Array): string {
  let out: string = '';
  for (let i: number = 0; i < bytes.byteLength; i++) {
    const v: number = bytes[i];
    out += (v < 16 ? '0' : '') + v.toString(16);
  }
  return out;
}
