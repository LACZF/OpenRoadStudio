import { util } from '@kit.ArkTS';
import orsterm from 'liborsterm.so';

// Attributes, matching ohos/native/orsterm/src/term.rs.
export class TermAttr {
  static readonly BOLD: number = 1;
  static readonly DIM: number = 2;
  static readonly ITALIC: number = 4;
  static readonly UNDERLINE: number = 8;
  static readonly REVERSE: number = 16;
}

export class TermRun {
  text: string = '';
  fg: number = 0xD0D0D0;
  bg: number = 0x121212;
  attr: number = 0;
}

function hexColor(v: number): string {
  const r: number = (v >> 16) & 0xff;
  const g: number = (v >> 8) & 0xff;
  const b: number = v & 0xff;
  return '#' + r.toString(16).padStart(2, '0') + g.toString(16).padStart(2, '0')
    + b.toString(16).padStart(2, '0');
}

export function colorOf(v: number): string {
  return hexColor(v);
}

// Wrapper around the Rust screen model.  One NAPI call per chunk of shell
// output and one per visible line: the parser, the 1000 line scrollback and
// the ANSI state all stay outside the ArkTS heap.
export class TerminalModel {
  private handle: number = -1;
  private dec: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  private rows: number = 40;

  static create(cols: number, rows: number, scrollback: number): TerminalModel {
    const m: TerminalModel = new TerminalModel();
    m.handle = orsterm.termCreate(cols, rows, scrollback);
    m.rows = rows;
    return m;
  }

  ok(): boolean {
    return this.handle >= 0;
  }

  close(): void {
    if (this.handle >= 0) {
      orsterm.termDestroy(this.handle);
      this.handle = -1;
    }
  }

  feed(data: Uint8Array): void {
    if (this.handle < 0 || data.byteLength === 0) {
      return;
    }
    // The NAPI call reads the whole buffer, so hand it a view that starts at
    // zero even when the socket buffer slice it came from did not.
    const copy: Uint8Array = new Uint8Array(data.byteLength);
    copy.set(data, 0);
    orsterm.termFeed(this.handle, copy.buffer as ArrayBuffer);
  }

  resize(cols: number, rows: number): void {
    if (this.handle < 0) {
      return;
    }
    this.rows = rows;
    orsterm.termResize(this.handle, cols, rows);
  }

  lineCount(): number {
    return this.handle < 0 ? 0 : orsterm.termLineCount(this.handle);
  }

  // Absolute line of the cursor, or -1 when it is hidden.
  cursorLine(): number {
    if (this.handle < 0) {
      return -1;
    }
    const c: number = orsterm.termCursor(this.handle);
    if (c < 0) {
      return -1;
    }
    const row: number = (c >> 16) & 0xffff;
    return this.lineCount() - this.rows + row;
  }

  cursorCol(): number {
    if (this.handle < 0) {
      return -1;
    }
    const c: number = orsterm.termCursor(this.handle);
    return c < 0 ? -1 : c & 0xffff;
  }

  // All visible lines in one NAPI call: one packed buffer instead of one
  // call per row.  Used by the terminal pane for its scrollback view.
  screenText(first: number, count: number): string {
    if (this.handle < 0 || count <= 0) {
      return '';
    }
    const buf: ArrayBuffer = orsterm.termLines(this.handle, first, count);
    if (buf.byteLength < 4) {
      return '';
    }
    const dv: DataView = new DataView(buf);
    const lines: string[] = [];
    let at: number = 0;
    for (let n: number = 0; n < count; n++) {
      if (at + 4 > buf.byteLength) {
        break;
      }
      const runCount: number = dv.getUint16(at, true);
      at += 4;
      let line: string = '';
      for (let i: number = 0; i < runCount; i++) {
        if (at + 14 > buf.byteLength) {
          break;
        }
        const len: number = dv.getUint16(at + 12, true);
        at += 14;
        if (at + len > buf.byteLength) {
          break;
        }
        if (len > 0) {
          line += this.dec.decodeToString(new Uint8Array(buf, at, len));
        }
        at += len;
      }
      lines.push(line);
    }
    return lines.join('\n');
  }

  line(index: number): TermRun[] {
    const runs: TermRun[] = [];
    if (this.handle < 0) {
      return runs;
    }
    const buf: ArrayBuffer = orsterm.termLines(this.handle, index, 1);
    if (buf.byteLength < 4) {
      return runs;
    }
    const dv: DataView = new DataView(buf);
    const runCount: number = dv.getUint16(0, true);
    const cellCount: number = dv.getUint16(2, true);
    let at: number = 4;
    for (let i: number = 0; i < runCount; i++) {
      if (at + 14 > buf.byteLength) {
        break;
      }
      const cells: number = dv.getUint16(at, true);
      const fg: number = dv.getUint32(at + 2, true);
      const bg: number = dv.getUint32(at + 6, true);
      const attr: number = dv.getUint16(at + 10, true);
      const len: number = dv.getUint16(at + 12, true);
      at += 14;
      if (at + len > buf.byteLength) {
        break;
      }
      const r: TermRun = new TermRun();
      if (len > 0) {
        r.text = this.dec.decodeToString(new Uint8Array(buf, at, len));
      }
      r.fg = fg;
      r.bg = bg;
      r.attr = attr;
      runs.push(r);
      at += len;
      // 'cells' is implicit in the run order; keep the field read so a
      // truncated payload is detected above.
      if (cells === 0) {
        break;
      }
    }
    if (cellCount === 0) {
      const empty: TermRun = new TermRun();
      empty.text = '';
      runs.push(empty);
    }
    return runs;
  }
}
