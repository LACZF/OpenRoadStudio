// Screen model of one terminal.  The buffer lives in Rust: it survives tab
// switches and never becomes part of the ArkTS heap.
export const termCreate: (cols: number, rows: number, scrollback: number) => number;
export const termDestroy: (handle: number) => void;
export const termFeed: (handle: number, data: ArrayBuffer) => number;
export const termResize: (handle: number, cols: number, rows: number) => void;
export const termVersion: (handle: number) => number;
export const termLineCount: (handle: number) => number;
// (rowInScreen << 16) | col, or -1 when the cursor is hidden.
export const termCursor: (handle: number) => number;
// Packed lines: per line `u16 runCount, u16 cellCount`, then per run
// `u16 cells, u32 fg, u32 bg, u16 attr, u16 byteLen, utf8 bytes`.
export const termLines: (handle: number, first: number, count: number) => ArrayBuffer;
