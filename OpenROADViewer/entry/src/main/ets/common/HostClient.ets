import { socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  encodeUtf8, EntryKind, HostBuf, HostErr, HostOp, HostReader
} from './HostProtocol';

const TAG: string = 'ORStudio';

export class HostError extends Error {
  code: number = 0;

  constructor(code: number) {
    super(HostErr.text(code));
    this.code = code;
  }
}

// A host request can reject with a HostError, a plain string (timeouts and a
// dropped socket), or something a socket layer threw.  Callers only want a
// printable line, never an undefined message.
export function hostErrorText(e: Object): string {
  const err: Error = e as Error;
  const msg: string | undefined = err.message;
  if (msg !== undefined && msg.length > 0) {
    return msg;
  }
  const s: string = e.toString();
  return s.length > 0 ? s : 'host request failed';
}

export class FsEntry {
  name: string = '';
  kind: number = EntryKind.OTHER;
  size: number = 0;
  mtime: number = 0;
}

export class FsListPage {
  total: number = 0;
  entries: FsEntry[] = [];
}

export class FsRead {
  truncated: boolean = false;
  mtime: number = 0;
  data: Uint8Array = new Uint8Array(0);
}

export class FsStat {
  kind: number = -1;
  size: number = 0;
  mtime: number = 0;
}

export class PtyOpened {
  ok: boolean = false;
  pid: number = 0;
  err: number = 0;
}

export class PluginInfoEntry {
  name: string = '';
  version: string = '';
}

class Pending {
  resolve: (r: HostReader) => void = (r: HostReader) => {};
  reject: (msg: string) => void = (msg: string) => {};
  timer: number = -1;
  // The encoded frame is kept until the connection is up: requests are made
  // while the app is still starting, long before the socket is connected.
  frame: ArrayBuffer = new ArrayBuffer(0);
  key: number = 0;
  pty: boolean = false;
}

// One TCP connection to orfs-hostd, multiplexing requests (by id) and terminal
// channels (by chan).  Reconnects on its own, with a backoff that stops growing
// once the daemon answers: an idle app costs one socket and no timer.
export class HostClient {
  private static shared: HostClient | undefined = undefined;

  private tcp: socket.TCPSocket | undefined = undefined;
  private port: number = 46000;
  private state: number = 0; // 0 down, 1 connecting, 2 connected
  private retryMs: number = 1000;
  private retryTimer: number = -1;

  private buf: Uint8Array = new Uint8Array(1 << 16);
  private head: number = 0;
  private tail: number = 0;

  private nextId: number = 1;
  private pending: Map<number, Pending> = new Map<number, Pending>();
  private openWaiters: Map<number, Pending> = new Map<number, Pending>();
  // Frames waiting for the socket; flushed right after the hello.
  private queued: Pending[] = [];

  onState: (up: boolean) => void = (up: boolean) => {};
  onPtyData: (chan: number, data: Uint8Array) => void = () => {};
  onPtyExit: (chan: number, code: number) => void = () => {};

  static instance(): HostClient {
    if (HostClient.shared === undefined) {
      HostClient.shared = new HostClient();
    }
    return HostClient.shared;
  }

  isUp(): boolean {
    return this.state === 2;
  }

  start(port: number): void {
    this.port = port;
    if (this.state === 0) {
      this.connect();
    }
  }

  private connect(): void {
    this.state = 1;
    if (this.retryTimer >= 0) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
    const tcp: socket.TCPSocket = socket.constructTCPSocketInstance();
    this.tcp = tcp;
    tcp.on('message', (info: socket.SocketMessageInfo) => {
      this.onData(info.message);
    });
    tcp.on('close', () => {
      this.down();
    });
    tcp.on('error', (e: BusinessError) => {
      hilog.warn(0x0000, TAG, 'host socket error %{public}d', e.code);
      this.down();
    });
    const opts: socket.TCPConnectOptions = {
      address: { address: '127.0.0.1', port: this.port, family: 1 },
      timeout: 3000
    };
    tcp.connect(opts).then(() => {
      this.up();
    }).catch((e: BusinessError) => {
      hilog.info(0x0000, TAG, 'host connect failed code=%{public}s msg=%{public}s retry=%{public}d',
        String(e.code), String(e.message), this.retryMs);
      this.down();
    });
  }

  private up(): void {
    this.state = 2;
    this.retryMs = 1000;
    this.head = 0;
    this.tail = 0;
    const hello: HostBuf = new HostBuf();
    hello.u8(1).u16(1).str('');
    this.rawSend(hello.frame(HostOp.HELLO));
    hilog.info(0x0000, TAG, 'host connected on %{public}d', this.port);
    this.onState(true);
    // Everything the UI asked for before the socket existed goes out now, in
    // order, after the hello.
    const q: Pending[] = this.queued;
    this.queued = [];
    for (const p of q) {
      if (p.frame.byteLength > 0) {
        this.rawSend(p.frame);
      }
    }
  }

  private down(): void {
    const was: number = this.state;
    this.state = 0;
    const tcp: socket.TCPSocket | undefined = this.tcp;
    this.tcp = undefined;
    if (tcp !== undefined) {
      tcp.off('message');
      tcp.off('close');
      tcp.off('error');
      tcp.close().then(() => {}).catch((e: BusinessError) => {});
    }
    this.head = 0;
    this.tail = 0;
    if (was === 2) {
      // Only in-flight requests die with the connection.  Requests made while
      // the app is still trying to connect stay queued for the next attempt.
      const all: Pending[] = [];
      this.pending.forEach((p: Pending) => {
        all.push(p);
      });
      this.openWaiters.forEach((p: Pending) => {
        all.push(p);
      });
      this.pending.clear();
      this.openWaiters.clear();
      this.queued = [];
      for (const p of all) {
        if (p.timer >= 0) {
          clearTimeout(p.timer);
        }
        p.reject('host disconnected');
      }
    }
    if (was === 2) {
      this.onState(false);
    }
    if (this.retryTimer < 0) {
      this.retryTimer = setTimeout(() => {
        this.retryTimer = -1;
        if (this.state === 0) {
          this.connect();
        }
      }, this.retryMs);
      this.retryMs = Math.min(this.retryMs * 2, 10000);
    }
  }

  private rawSend(frame: ArrayBuffer): void {
    const tcp: socket.TCPSocket | undefined = this.tcp;
    if (tcp === undefined) {
      return;
    }
    const opts: socket.TCPSendOptions = { data: frame };
    tcp.send(opts).catch((e: BusinessError) => {
      hilog.warn(0x0000, TAG, 'host send failed %{public}d', e.code);
    });
  }

  send(op: number, b: HostBuf): void {
    this.rawSend(b.frame(op));
  }

  nextRequestId(): number {
    const id: number = this.nextId;
    this.nextId = this.nextId + 1;
    if (this.nextId > 2000000000) {
      this.nextId = 1;
    }
    return id;
  }

  request(op: number, id: number, b: HostBuf): Promise<HostReader> {
    return new Promise<HostReader>((resolve: (r: HostReader) => void,
                                     reject: (msg: string) => void) => {
      const p: Pending = new Pending();
      p.resolve = resolve;
      p.reject = reject;
      p.key = id;
      p.frame = b.frame(op);
      p.timer = setTimeout(() => {
        this.removeFromQueue(p);
        if (this.pending.delete(id)) {
          reject('host request timed out');
        }
      }, 15000);
      this.pending.set(id, p);
      if (this.state === 2) {
        this.rawSend(p.frame);
      } else {
        this.queued.push(p);
      }
    });
  }

  private removeFromQueue(p: Pending): void {
    const kept: Pending[] = [];
    for (const q of this.queued) {
      if (q !== p) {
        kept.push(q);
      }
    }
    this.queued = kept;
  }

  private ensureCapacity(extra: number): void {
    const used: number = this.tail - this.head;
    if (this.tail + extra <= this.buf.byteLength) {
      return;
    }
    if (used + extra <= this.buf.byteLength) {
      this.buf.copyWithin(0, this.head, this.tail);
      this.head = 0;
      this.tail = used;
      return;
    }
    let cap: number = this.buf.byteLength * 2;
    while (cap < used + extra) {
      cap = cap * 2;
    }
    const grown: Uint8Array = new Uint8Array(cap);
    grown.set(this.buf.subarray(this.head, this.tail), 0);
    this.buf = grown;
    this.head = 0;
    this.tail = used;
  }

  private onData(chunk: ArrayBuffer): void {
    const incoming: Uint8Array = new Uint8Array(chunk);
    this.ensureCapacity(incoming.byteLength);
    this.buf.set(incoming, this.tail);
    this.tail += incoming.byteLength;

    while (this.tail - this.head >= 5) {
      const base: number = this.buf.byteOffset + this.head;
      const avail: number = this.tail - this.head;
      const dv: DataView = new DataView(this.buf.buffer, base, avail);
      const op: number = dv.getUint8(0);
      const len: number = dv.getUint32(1, true);
      if (avail < 5 + len) {
        break;
      }
      const payloadStart: number = base + 5;
      this.dispatch(op, this.buf.buffer as ArrayBuffer, payloadStart, len);
      this.head += 5 + len;
    }
    if (this.head === this.tail) {
      this.head = 0;
      this.tail = 0;
    } else if (this.head > (8 << 20)) {
      const used: number = this.tail - this.head;
      this.buf.copyWithin(0, this.head, this.tail);
      this.head = 0;
      this.tail = used;
    }
  }

  private dispatch(op: number, buf: ArrayBuffer, offset: number, len: number): void {
    if (op === HostOp.PTY_DATA) {
      const r: HostReader = new HostReader(buf, offset, len);
      const chan: number = r.u32();
      this.onPtyData(chan, r.rest());
      return;
    }
    if (op === HostOp.PTY_EXIT) {
      const r: HostReader = new HostReader(buf, offset, len);
      const chan: number = r.u32();
      this.onPtyExit(chan, r.i32());
      return;
    }
    if (op === HostOp.PTY_OPENED) {
      const r: HostReader = new HostReader(buf, offset, len);
      const chan: number = r.u32();
      const p: Pending | undefined = this.openWaiters.get(chan);
      if (p !== undefined) {
        this.openWaiters.delete(chan);
        if (p.timer >= 0) {
          clearTimeout(p.timer);
        }
        p.resolve(r.sub());
      }
      return;
    }
    if (op === HostOp.HELLO_OK) {
      return;
    }
    if (op === HostOp.ERROR) {
      const r: HostReader = new HostReader(buf, offset, len);
      const id: number = r.u32();
      const code: number = r.i32();
      const msg: string = r.str();
      const p: Pending | undefined = this.pending.get(id);
      if (p !== undefined) {
        this.pending.delete(id);
        if (p.timer >= 0) {
          clearTimeout(p.timer);
        }
        p.reject(msg + ' (' + code.toString() + ')');
      }
      return;
    }
    const r: HostReader = new HostReader(buf, offset, len);
    const id: number = r.u32();
    const p: Pending | undefined = this.pending.get(id);
    if (p !== undefined) {
      this.pending.delete(id);
      if (p.timer >= 0) {
        clearTimeout(p.timer);
      }
      p.resolve(r.sub());
    }
  }

  // --- filesystem ---------------------------------------------------------

  async fsHome(): Promise<string> {
    const id: number = this.nextRequestId();
    const b: HostBuf = new HostBuf();
    b.u32(id);
    const r: HostReader = await this.request(HostOp.FS_HOME, id, b);
    const err: number = r.i32();
    if (err !== 0) {
      throw new HostError(err);
    }
    return r.str();
  }

  async fsList(path: string, offset: number, limit: number): Promise<FsListPage> {
    const id: number = this.nextRequestId();
    const b: HostBuf = new HostBuf();
    b.u32(id).str(path).u32(offset).u16(limit);
    const r: HostReader = await this.request(HostOp.FS_LIST, id, b);
    const err: number = r.i32();
    if (err !== 0) {
      throw new HostError(err);
    }
    const page: FsListPage = new FsListPage();
    page.total = r.u32();
    while (r.remaining() > 0) {
      const e: FsEntry = new FsEntry();
      e.kind = r.u8();
      r.u8();
      e.size = r.i64();
      e.mtime = r.i64();
      e.name = r.str();
      page.entries.push(e);
    }
    return page;
  }

  async fsRead(path: string, maxBytes: number): Promise<FsRead> {
    const id: number = this.nextRequestId();
    const b: HostBuf = new HostBuf();
    b.u32(id).str(path).u32(maxBytes);
    const r: HostReader = await this.request(HostOp.FS_READ, id, b);
    const err: number = r.i32();
    if (err !== 0) {
      throw new HostError(err);
    }
    const out: FsRead = new FsRead();
    out.truncated = r.u8() !== 0;
    out.mtime = r.i64();
    const n: number = r.u32();
    // Copy: the reader points into the receive buffer, which is reused.
    out.data = new Uint8Array(n);
    out.data.set(r.bytes(n), 0);
    return out;
  }

  async fsWrite(path: string, ifMtime: number, data: Uint8Array): Promise<number> {
    const id: number = this.nextRequestId();
    const b: HostBuf = new HostBuf();
    b.u32(id).str(path).i64(ifMtime).blob(data);
    const r: HostReader = await this.request(HostOp.FS_WRITE, id, b);
    const err: number = r.i32();
    if (err !== 0) {
      throw new HostError(err);
    }
    return r.i64();
  }

  async fsStat(path: string): Promise<FsStat> {
    const id: number = this.nextRequestId();
    const b: HostBuf = new HostBuf();
    b.u32(id).str(path);
    const r: HostReader = await this.request(HostOp.FS_STAT, id, b);
    const err: number = r.i32();
    if (err !== 0) {
      throw new HostError(err);
    }
    const s: FsStat = new FsStat();
    s.kind = r.u8();
    r.u8();
    s.size = r.i64();
    s.mtime = r.i64();
    return s;
  }

  async fsMkdir(path: string): Promise<void> {
    const id: number = this.nextRequestId();
    const b: HostBuf = new HostBuf();
    b.u32(id).str(path);
    const r: HostReader = await this.request(HostOp.FS_MKDIR, id, b);
    const err: number = r.i32();
    if (err !== 0) {
      throw new HostError(err);
    }
  }

  // --- terminals ----------------------------------------------------------

  ptyOpen(chan: number, cols: number, rows: number, cwd: string,
          env: string, argv: string[]): Promise<PtyOpened> {
    // env is a KEY=VAL\n blob, argv a list of NUL separated arguments.
    const envData: Uint8Array = encodeUtf8(env);
    const argvData: Uint8Array = argvToBytes(argv);
    const b: HostBuf = new HostBuf();
    b.u32(chan).u16(cols).u16(rows).str(cwd)
      .u16(envData.byteLength).bytes(envData)
      .u16(argvData.byteLength).bytes(argvData);
    return new Promise<PtyOpened>((resolve: (p: PtyOpened) => void,
                                   reject: (msg: string) => void) => {
      const p: Pending = new Pending();
      p.key = chan;
      p.pty = true;
      p.frame = b.frame(HostOp.PTY_OPEN);
      p.timer = setTimeout(() => {
        this.removeFromQueue(p);
        if (this.openWaiters.delete(chan)) {
          reject('terminal open timed out');
        }
      }, 15000);
      p.resolve = (r: HostReader) => {
        const out: PtyOpened = new PtyOpened();
        out.ok = r.i32() === 0;
        out.err = out.ok ? 0 : -1;
        out.pid = r.i32();
        resolve(out);
      };
      p.reject = reject;
      this.openWaiters.set(chan, p);
      if (this.state === 2) {
        this.rawSend(p.frame);
      } else {
        this.queued.push(p);
      }
    });
  }

  ptyData(chan: number, data: Uint8Array): void {
    if (data.byteLength === 0) {
      return;
    }
    const b: HostBuf = new HostBuf();
    b.u32(chan).bytes(data);
    this.send(HostOp.PTY_DATA, b);
  }

  ptyResize(chan: number, cols: number, rows: number): void {
    const b: HostBuf = new HostBuf();
    b.u32(chan).u16(cols).u16(rows);
    this.send(HostOp.PTY_RESIZE, b);
  }

  ptyClose(chan: number): void {
    const b: HostBuf = new HostBuf();
    b.u32(chan);
    this.send(HostOp.PTY_CLOSE, b);
  }

  // --- plugins ------------------------------------------------------------

  async pluginList(): Promise<PluginInfoEntry[]> {
    const id: number = this.nextRequestId();
    const b: HostBuf = new HostBuf();
    b.u32(id);
    const r: HostReader = await this.request(HostOp.PLUGIN_LIST, id, b);
    const err: number = r.i32();
    if (err !== 0) {
      throw new HostError(err);
    }
    const n: number = r.u32();
    const out: PluginInfoEntry[] = [];
    for (let i: number = 0; i < n; i++) {
      const e: PluginInfoEntry = new PluginInfoEntry();
      e.name = r.str();
      e.version = r.str();
      out.push(e);
    }
    return out;
  }

  async pluginCall(plugin: string, method: string, input: Uint8Array): Promise<HostReader> {
    const id: number = this.nextRequestId();
    const b: HostBuf = new HostBuf();
    b.u32(id).str(plugin).str(method).blob(input);
    const r: HostReader = await this.request(HostOp.PLUGIN_CALL, id, b);
    const status: number = r.i32();
    const n: number = r.u32();
    const payload: Uint8Array = new Uint8Array(n);
    payload.set(r.bytes(n), 0);
    if (status !== 0) {
      // The plugin puts a human readable reason in the payload; losing it made
      // every failure read as "operation not permitted" (status 1).
      if (n > 0) {
        const dec: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
        throw new Error(dec.decodeToString(payload));
      }
      throw new HostError(status);
    }
    return new HostReader(payload.buffer as ArrayBuffer, 0, payload.byteLength);
  }
}

function argvToBytes(argv: string[]): Uint8Array {
  const parts: Uint8Array[] = [];
  let total: number = 0;
  for (const a of argv) {
    const b: Uint8Array = encodeUtf8(a);
    parts.push(b);
    total += b.byteLength + 1;
  }
  const out: Uint8Array = new Uint8Array(total);
  let at: number = 0;
  for (const b of parts) {
    out.set(b, at);
    at += b.byteLength;
    out[at] = 0;
    at += 1;
  }
  return out;
}
