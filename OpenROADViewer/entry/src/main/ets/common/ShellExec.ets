import { hilog } from '@kit.PerformanceAnalysisKit';
import orpty from 'liborpty.so';
import { ensureTermAssets } from './TermAssets';
import { sandboxHome } from './LocalFs';

const TAG: string = 'ORStudio';

function decodeBytes(bytes: Uint8Array): string {
  let s: string = '';
  for (let i: number = 0; i < bytes.byteLength; i++) {
    s += String.fromCharCode(bytes[i]);
  }
  return s;
}

function shellQuote(s: string): string {
  return "'" + s.replace(/'/g, "'\\''") + "'";
}

export function quoteArg(s: string): string {
  return shellQuote(s);
}

// Runs one command in a hidden login zsh (the bundled term runtime) and
// resolves with its exit code.  Used for tar extraction, chmod and copying
// outside the UI hot path.
export async function execShell(command: string, cwd: string,
                                timeoutMs: number = 180000): Promise<number> {
  const termRoot: string = await ensureTermAssets();
  if (termRoot.length === 0) {
    throw new Error('terminal runtime unavailable');
  }
  const home: string | undefined = AppStorage.get<string>('shellHome');
  const homeDir: string = home !== undefined && home.length > 0 ? home : sandboxHome();
  const handle: number = orpty.open(120, 40, cwd, homeDir, 0, termRoot);
  if (handle < 0) {
    throw new Error('cannot open helper shell');
  }
  const marker: string = '__ORFS_DONE__';
  let buf: string = '';
  let finished: boolean = false;
  let code: number = -1;
  return new Promise<number>((resolve: (v: number) => void,
                              reject: (e: Error) => void) => {
    const started: number = Date.now();
    let sent: boolean = false;
    const finish = (ok: boolean, msg: string): void => {
      if (finished) {
        return;
      }
      finished = true;
      clearInterval(timer);
      try {
        orpty.close(handle);
      } catch (e) {
        // best effort
      }
      if (ok) {
        resolve(code);
      } else {
        reject(new Error(msg));
      }
    };
    const timer: number = setInterval(() => {
      if (!sent && Date.now() - started >= 120) {
        sent = true;
        const line: string = command + " 2>&1; echo " + marker + "$?\n";
        const bytes: Uint8Array = new Uint8Array(line.length);
        for (let i: number = 0; i < line.length; i++) {
          bytes[i] = line.charCodeAt(i);
        }
        const ab: ArrayBuffer = new ArrayBuffer(bytes.byteLength);
        new Uint8Array(ab).set(bytes);
        orpty.write(handle, ab);
      }
      let chunk: ArrayBuffer | null = orpty.read(handle);
      while (chunk !== null) {
        buf += decodeBytes(new Uint8Array(chunk));
        if (buf.length > 65536) {
          buf = buf.substring(buf.length - 32768);
        }
        chunk = orpty.read(handle);
      }
      let pos: number = buf.indexOf(marker);
      while (pos >= 0) {
        const after: string = buf.substring(pos + marker.length);
        const m: RegExpMatchArray | null = after.match(/^(\d+)/);
        if (m !== null) {
          code = Number.parseInt(m[1], 10);
          finish(true, '');
          return;
        }
        pos = buf.indexOf(marker, pos + 1);
      }
      const ex: number = orpty.exited(handle);
      if (ex >= 0 && sent) {
        code = ex;
        finish(true, '');
        return;
      }
      if (Date.now() - started > timeoutMs) {
        finish(false, 'helper shell timeout');
      }
    }, 80);
  });
}

export function runTarExtract(archive: string, dest: string): Promise<number> {
  const cmd: string = "/bin/mkdir -p " + shellQuote(dest)
    + " && /bin/tar -xzf " + shellQuote(archive) + " -C " + shellQuote(dest);
  return execShell(cmd, dest, 300000);
}

export function runShellCopy(src: string, destParent: string): Promise<number> {
  const cmd: string = "/bin/mkdir -p " + shellQuote(destParent)
    + " && /bin/cp -rf " + shellQuote(src) + " " + shellQuote(destParent)
    + " && /bin/chmod -R u+rwX,go+rX " + shellQuote(destParent);
  return execShell(cmd, destParent, 300000);
}
