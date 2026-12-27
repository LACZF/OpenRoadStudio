export const VIEWER_DEFAULT_PORT: number = 45678;

export class MsgType {
  static readonly HELLO: number = 0x48;
  static readonly FRAME: number = 0x46;
  static readonly MOUSE_MOVE: number = 0x4D;
  static readonly MOUSE_BUTTON: number = 0x42;
  static readonly MOUSE_WHEEL: number = 0x57;
  static readonly GESTURE: number = 0x47;
  static readonly KEY: number = 0x4B;
  static readonly CLOSE: number = 0x43;
  // Hidden tab: stop composing and sending frames.
  static readonly PAUSE: number = 0x50;
  // Tab shown again: forget what the viewer has and send a full frame.
  static readonly REPAINT: number = 0x52;
}

export class RectInfo {
  x: number = 0;
  y: number = 0;
  w: number = 0;
  h: number = 0;
  fullW: number = 0;
  fullH: number = 0;
}

export class Bytes {
  static envelope(type: number, payload: ArrayBuffer): ArrayBuffer {
    const buf: ArrayBuffer = new ArrayBuffer(5 + payload.byteLength);
    const dv: DataView = new DataView(buf);
    dv.setUint8(0, type);
    dv.setUint32(1, payload.byteLength, true);
    new Uint8Array(buf, 5).set(new Uint8Array(payload));
    return buf;
  }

  static hello(pxW: number, pxH: number, vpW: number, vpH: number): ArrayBuffer {
    const p: ArrayBuffer = new ArrayBuffer(16);
    const dv: DataView = new DataView(p);
    dv.setUint32(0, pxW, true);
    dv.setUint32(4, pxH, true);
    dv.setUint32(8, vpW, true);
    dv.setUint32(12, vpH, true);
    return Bytes.envelope(MsgType.HELLO, p);
  }

  static mouseMove(xVp: number, yVp: number): ArrayBuffer {
    const p: ArrayBuffer = new ArrayBuffer(4);
    const dv: DataView = new DataView(p);
    dv.setInt16(0, xVp, true);
    dv.setInt16(2, yVp, true);
    return Bytes.envelope(MsgType.MOUSE_MOVE, p);
  }

  static mouseButton(button: number, pressed: boolean, xVp: number, yVp: number): ArrayBuffer {
    const p: ArrayBuffer = new ArrayBuffer(6);
    const dv: DataView = new DataView(p);
    dv.setUint8(0, button);
    dv.setUint8(1, pressed ? 1 : 0);
    dv.setInt16(2, xVp, true);
    dv.setInt16(4, yVp, true);
    return Bytes.envelope(MsgType.MOUSE_BUTTON, p);
  }

  static wheel(dx: number, dy: number): ArrayBuffer {
    const p: ArrayBuffer = new ArrayBuffer(4);
    const dv: DataView = new DataView(p);
    dv.setInt16(0, dx, true);
    dv.setInt16(2, dy, true);
    return Bytes.envelope(MsgType.MOUSE_WHEEL, p);
  }

  static key(keyCode: number, pressed: boolean, mods: number, codepoint: number): ArrayBuffer {
    const p: ArrayBuffer = new ArrayBuffer(8);
    const dv: DataView = new DataView(p);
    dv.setUint16(0, keyCode, true);
    dv.setUint8(2, pressed ? 1 : 0);
    dv.setUint8(3, mods);
    dv.setUint32(4, codepoint, true);
    return Bytes.envelope(MsgType.KEY, p);
  }

  // Pinch/zoom gesture: phase 0 = begin, 1 = update, 2 = end.  'scale' is the
  // ratio since the previous event (1 = no change).
  static gesture(phase: number, xVp: number, yVp: number, scale: number): ArrayBuffer {
    const p: ArrayBuffer = new ArrayBuffer(9);
    const dv: DataView = new DataView(p);
    dv.setUint8(0, phase);
    dv.setInt16(1, xVp, true);
    dv.setInt16(3, yVp, true);
    dv.setFloat32(5, scale, true);
    return Bytes.envelope(MsgType.GESTURE, p);
  }

  static close(): ArrayBuffer {
    return Bytes.envelope(MsgType.CLOSE, new ArrayBuffer(0));
  }

  static pause(): ArrayBuffer {
    return Bytes.envelope(MsgType.PAUSE, new ArrayBuffer(0));
  }

  static repaint(): ArrayBuffer {
    return Bytes.envelope(MsgType.REPAINT, new ArrayBuffer(0));
  }
}
