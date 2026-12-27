import { KeyCode } from '@kit.InputKit';

// Terminal key input.  A shell expects a stream of bytes, not key codes, so
// every special key becomes the sequence an xterm would send.  Ctrl+letter is
// the letter's ASCII code minus 0x40, which is what makes Ctrl+C interrupt.
function isCtrl(e: KeyEvent): boolean {
  const m: ((keys: Array<string>) => boolean) | undefined = e.getModifierKeyState;
  return m !== undefined && m(['ctrl']);
}

function isAlt(e: KeyEvent): boolean {
  const m: ((keys: Array<string>) => boolean) | undefined = e.getModifierKeyState;
  return m !== undefined && m(['alt']);
}

function isShift(e: KeyEvent): boolean {
  const m: ((keys: Array<string>) => boolean) | undefined = e.getModifierKeyState;
  return m !== undefined && m(['shift']);
}

// Physical keyboards on HarmonyOS do not always fill KeyEvent.keyText; the
// letter arrives as a key code only.  Map those codes to the byte a terminal
// would receive.
export function printableKey(e: KeyEvent, manualShift: boolean): string {
  const code: number = e.keyCode;
  const shift: boolean = manualShift || isShift(e);
  if (code >= KeyCode.KEYCODE_A && code <= KeyCode.KEYCODE_Z) {
    const c: string = String.fromCharCode(97 + (code - KeyCode.KEYCODE_A));
    return shift ? c.toUpperCase() : c;
  }
  const digits: string = '0123456789';
  const shifted: string = ')!@#$%^&*(';
  if (code >= KeyCode.KEYCODE_0 && code <= KeyCode.KEYCODE_9) {
    const i: number = code - KeyCode.KEYCODE_0;
    return shift ? shifted.charAt(i) : digits.charAt(i);
  }
  if (code >= KeyCode.KEYCODE_NUMPAD_0 && code <= KeyCode.KEYCODE_NUMPAD_9) {
    return digits.charAt(code - KeyCode.KEYCODE_NUMPAD_0);
  }
  switch (code) {
    case KeyCode.KEYCODE_SPACE:
      return ' ';
    case KeyCode.KEYCODE_COMMA:
      return shift ? '<' : ',';
    case KeyCode.KEYCODE_PERIOD:
      return shift ? '>' : '.';
    case KeyCode.KEYCODE_MINUS:
      return shift ? '_' : '-';
    case KeyCode.KEYCODE_EQUALS:
      return shift ? '+' : '=';
    case KeyCode.KEYCODE_GRAVE:
      return shift ? '~' : '`';
    case KeyCode.KEYCODE_LEFT_BRACKET:
      return shift ? '{' : '[';
    case KeyCode.KEYCODE_RIGHT_BRACKET:
      return shift ? '}' : ']';
    case KeyCode.KEYCODE_BACKSLASH:
      return shift ? '|' : '\\';
    case KeyCode.KEYCODE_SEMICOLON:
      return shift ? ':' : ';';
    case KeyCode.KEYCODE_APOSTROPHE:
      return shift ? '"' : '\'';
    case KeyCode.KEYCODE_SLASH:
      return shift ? '?' : '/';
    case KeyCode.KEYCODE_STAR:
      return '*';
    case KeyCode.KEYCODE_POUND:
      return '#';
    case KeyCode.KEYCODE_NUMPAD_ADD:
      return '+';
    case KeyCode.KEYCODE_NUMPAD_SUBTRACT:
      return '-';
    case KeyCode.KEYCODE_NUMPAD_MULTIPLY:
      return '*';
    case KeyCode.KEYCODE_NUMPAD_DIVIDE:
      return '/';
    case KeyCode.KEYCODE_NUMPAD_DOT:
      return '.';
    default:
      return '';
  }
}

export function keyBytes(e: KeyEvent, manualCtrl: boolean = false,
                          manualAlt: boolean = false): string {
  const code: number = e.keyCode;
  switch (code) {
    case KeyCode.KEYCODE_ENTER:
    case KeyCode.KEYCODE_NUMPAD_ENTER:
      return '\r';
    case KeyCode.KEYCODE_DEL:
      return '\x7f';
    case KeyCode.KEYCODE_FORWARD_DEL:
      return '\x1b[3~';
    case KeyCode.KEYCODE_TAB:
      return '\t';
    case KeyCode.KEYCODE_ESCAPE:
      return '\x1b';
    case KeyCode.KEYCODE_DPAD_UP:
      return '\x1b[A';
    case KeyCode.KEYCODE_DPAD_DOWN:
      return '\x1b[B';
    case KeyCode.KEYCODE_DPAD_RIGHT:
      return '\x1b[C';
    case KeyCode.KEYCODE_DPAD_LEFT:
      return '\x1b[D';
    case KeyCode.KEYCODE_MOVE_HOME:
      return '\x1b[H';
    case KeyCode.KEYCODE_MOVE_END:
      return '\x1b[F';
    case KeyCode.KEYCODE_PAGE_UP:
      return '\x1b[5~';
    case KeyCode.KEYCODE_PAGE_DOWN:
      return '\x1b[6~';
    default:
      break;
  }
  // Ctrl+A..Ctrl+Z, including the ones that matter most: C, D, Z.
  if ((manualCtrl || isCtrl(e)) && code >= KeyCode.KEYCODE_A && code <= KeyCode.KEYCODE_Z) {
    return String.fromCharCode(code - KeyCode.KEYCODE_A + 1);
  }
  if (manualAlt || isAlt(e)) {
    if (e.keyText !== undefined && e.keyText.length === 1) {
      return '\x1b' + e.keyText;
    }
    const p: string = printableKey(e, false);
    if (p.length > 0) {
      return '\x1b' + p;
    }
  }
  return '';
}
