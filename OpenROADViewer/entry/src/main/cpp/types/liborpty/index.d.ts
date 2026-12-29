// In-app pty shell.  open() forks an interactive shell on a new pty; the
// caller polls read() for output, writes keystrokes with write(), and calls
// exited() to reap it.  Handles are small integers owned by the module.
export const open: (cols: number, rows: number, cwd: string, home: string,
  viewerPort: number, binRoot?: string, command?: string, runtimeRoot?: string) => number;
export const chmod: (path: string, mode: number) => number;
export const run: (cwd: string, argsBlob: string, binRoot: string, home: string,
  timeoutMs: number) => ArrayBuffer | null;
export const runAsync: (cwd: string, argsBlob: string, binRoot: string, home: string,
  timeoutMs: number) => Promise<ArrayBuffer | null>;
export const read: (handle: number) => ArrayBuffer | null;
export const write: (handle: number, data: ArrayBuffer) => number;
export const resize: (handle: number, cols: number, rows: number) => void;
export const exited: (handle: number) => number;
export const close: (handle: number) => void;
