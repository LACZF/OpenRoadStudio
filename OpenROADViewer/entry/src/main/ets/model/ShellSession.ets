import orpty from 'liborpty.so';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { encodeUtf8 } from '../common/HostProtocol';
import { baseName, sandboxHome } from '../common/LocalFs';
import { TerminalModel } from '../common/TerminalModel';

const POLL_MS: number = 25;

// One interactive shell on a pty.  The pty master is owned by liborpty; this
// class polls it and feeds the Rust screen model, so ANSI parsing and the
// scrollback stay out of the ArkTS heap.
export class ShellSession {
  id: string = '';
  title: string = 'Terminal';
  cwd: string = '';
  handle: number = -1;
  cols: number = 120;
  rows: number = 40;
  model: TerminalModel = new TerminalModel();
  note: string = '';
  exitCode: number = -1;
  running: boolean = false;
  timer: number = -1;
  onUpdate: () => void = () => {};

  feed(bytes: Uint8Array): void {
    this.model.feed(bytes);
    this.onUpdate();
  }
}

export class ShellManager {
  private static shared: ShellManager | undefined = undefined;

  private sessions: ShellSession[] = [];
  private seq: number = 1;

  static instance(): ShellManager {
    if (ShellManager.shared === undefined) {
      ShellManager.shared = new ShellManager();
    }
    return ShellManager.shared;
  }

  list(): ShellSession[] {
    return this.sessions.slice();
  }

  byId(id: string): ShellSession | undefined {
    for (const s of this.sessions) {
      if (s.id === id) {
        return s;
      }
    }
    return undefined;
  }

  create(cwd: string, cols: number, rows: number, viewerPort: number,
         home: string): ShellSession {
    const s: ShellSession = new ShellSession();
    s.id = 's' + this.seq.toString();
    s.title = 'Terminal ' + this.seq.toString();
    this.seq = this.seq + 1;
    s.cwd = cwd.length > 0 ? cwd : sandboxHome();
    s.cols = cols;
    s.rows = rows;
    s.model = TerminalModel.create(cols, rows, 2000);
    const homeDir: string = home.length > 0 ? home : sandboxHome();
    s.handle = orpty.open(cols, rows, s.cwd, homeDir, viewerPort);
    s.running = s.handle >= 0;
    if (!s.running) {
      s.note = 'failed to start a shell';
    }
    s.timer = setInterval(() => {
      this.pump(s);
    }, POLL_MS);
    this.sessions.push(s);
    return s;
  }

  private pump(s: ShellSession): void {
    if (!s.running || s.handle < 0) {
      return;
    }
    try {
      const buf: ArrayBuffer | null = orpty.read(s.handle);
      if (buf !== null && buf.byteLength > 0) {
        s.feed(new Uint8Array(buf));
      }
      const code: number = orpty.exited(s.handle);
      if (code >= 0) {
        s.running = false;
        s.exitCode = code;
        s.note = 'exited ' + code.toString();
        s.onUpdate();
        this.stopTimer(s);
      }
    } catch (e) {
      hilog.error(0x0000, 'ORStudio', 'shell pump failed: %{public}s', JSON.stringify(e));
      s.running = false;
      s.note = 'shell read failed';
      s.onUpdate();
      this.stopTimer(s);
    }
  }

  private stopTimer(s: ShellSession): void {
    if (s.timer >= 0) {
      clearInterval(s.timer);
      s.timer = -1;
    }
  }

  write(s: ShellSession, text: string): void {
    if (!s.running || s.handle < 0 || text.length === 0) {
      return;
    }
    const bytes: Uint8Array = encodeUtf8(text);
    const buf: ArrayBuffer = new ArrayBuffer(bytes.byteLength);
    new Uint8Array(buf).set(bytes);
    orpty.write(s.handle, buf);
  }

  resize(s: ShellSession, cols: number, rows: number): void {
    if (!s.running || s.handle < 0) {
      return;
    }
    s.cols = cols;
    s.rows = rows;
    s.model.resize(cols, rows);
    orpty.resize(s.handle, cols, rows);
  }

  close(id: string): void {
    const kept: ShellSession[] = [];
    for (const s of this.sessions) {
      if (s.id === id) {
        this.stopTimer(s);
        if (s.handle >= 0) {
          orpty.close(s.handle);
          s.handle = -1;
        }
        s.model.close();
      } else {
        kept.push(s);
      }
    }
    this.sessions = kept;
  }

  disposeAll(): void {
    for (const s of this.sessions) {
      this.stopTimer(s);
      if (s.handle >= 0) {
        orpty.close(s.handle);
      }
      s.model.close();
    }
    this.sessions = [];
  }

  static cwdLabel(cwd: string): string {
    const name: string = baseName(cwd);
    return name.length > 0 ? name : cwd;
  }
}
