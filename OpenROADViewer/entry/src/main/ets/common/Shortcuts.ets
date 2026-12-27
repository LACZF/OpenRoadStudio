import { common } from '@kit.AbilityKit';
import { KeyCode } from '@kit.InputKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'ORStudio';
const STORE: string = 'orfs_shortcuts';
const KEY_MAP: string = 'map';

export class ShortcutDef {
  action: string = '';
  label: string = '';
  combo: string = '';
}

const DEFAULT_TEXT: string =
  'newTerminal=Ctrl+`\n'
  + 'closeTab=Ctrl+W\n'
  + 'save=Ctrl+S\n'
  + 'openFile=Ctrl+O\n'
  + 'openFolder=Ctrl+Shift+O\n'
  + 'settings=Ctrl+,\n'
  + 'toggleSidebar=Ctrl+B\n'
  + 'toggleTerminal=Ctrl+J\n'
  + 'explorer=Ctrl+Shift+E\n'
  + 'search=Ctrl+Shift+F\n'
  + 'quickOpen=Ctrl+T\n';

const LABELS: string[] = [
  'newTerminal|New terminal|Ctrl+`',
  'closeTab|Close active tab|Ctrl+W',
  'save|Save file|Ctrl+S',
  'openFile|Open file|Ctrl+O',
  'openFolder|Open folder|Ctrl+Shift+O',
  'settings|Open Settings|Ctrl+,',
  'toggleSidebar|Toggle sidebar|Ctrl+B',
  'toggleTerminal|Toggle terminal|Ctrl+J',
  'explorer|Show Explorer|Ctrl+Shift+E',
  'search|Show Search|Ctrl+Shift+F',
  'quickOpen|Quick open file|Ctrl+T'
];

function labelFor(action: string): string {
  for (const row of LABELS) {
    const at: number = row.indexOf('|');
    if (at > 0 && row.substring(0, at) === action) {
      const rest: string = row.substring(at + 1);
      const bar: number = rest.indexOf('|');
      return bar >= 0 ? rest.substring(0, bar) : rest;
    }
  }
  return action;
}

function keyCodeOf(key: string): number {
  if (key.length === 1) {
    const c: string = key.toUpperCase();
    const code: number = c.charCodeAt(0);
    if (code >= 65 && code <= 90) {
      return KeyCode.KEYCODE_A + (code - 65);
    }
    if (code >= 48 && code <= 57) {
      return KeyCode.KEYCODE_0 + (code - 48);
    }
    switch (key) {
      case ',': return KeyCode.KEYCODE_COMMA;
      case '.': return KeyCode.KEYCODE_PERIOD;
      case '`': return KeyCode.KEYCODE_GRAVE;
      case '-': return KeyCode.KEYCODE_MINUS;
      case '=': return KeyCode.KEYCODE_EQUALS;
      case '/': return KeyCode.KEYCODE_SLASH;
      case ';': return KeyCode.KEYCODE_SEMICOLON;
      case '\'': return KeyCode.KEYCODE_APOSTROPHE;
      case '[': return KeyCode.KEYCODE_LEFT_BRACKET;
      case ']': return KeyCode.KEYCODE_RIGHT_BRACKET;
      case '\\': return KeyCode.KEYCODE_BACKSLASH;
      case ' ': return KeyCode.KEYCODE_SPACE;
      default: return -1;
    }
  }
  switch (key) {
    case 'Tab': return KeyCode.KEYCODE_TAB;
    case 'Enter': return KeyCode.KEYCODE_ENTER;
    case 'Escape': return KeyCode.KEYCODE_ESCAPE;
    case 'Space': return KeyCode.KEYCODE_SPACE;
    default: return -1;
  }
}

function matchCombo(e: KeyEvent, combo: string): boolean {
  if (e.type !== KeyType.Down || combo.length === 0) {
    return false;
  }
  let wantCtrl: boolean = false;
  let wantShift: boolean = false;
  let wantAlt: boolean = false;
  let key: string = '';
  for (const raw of combo.split('+')) {
    const part: string = raw.trim();
    if (part.length === 0) {
      continue;
    }
    const low: string = part.toLowerCase();
    if (low === 'ctrl') {
      wantCtrl = true;
    } else if (low === 'shift') {
      wantShift = true;
    } else if (low === 'alt') {
      wantAlt = true;
    } else {
      key = part;
    }
  }
  const mod: ((keys: Array<string>) => boolean) | undefined = e.getModifierKeyState;
  if (mod !== undefined) {
    if (mod(['ctrl']) !== wantCtrl || mod(['shift']) !== wantShift
        || mod(['alt']) !== wantAlt) {
      return false;
    }
  }
  return e.keyCode === keyCodeOf(key);
}

function keyName(code: number): string {
  if (code >= KeyCode.KEYCODE_A && code <= KeyCode.KEYCODE_Z) {
    return String.fromCharCode(65 + (code - KeyCode.KEYCODE_A));
  }
  if (code >= KeyCode.KEYCODE_0 && code <= KeyCode.KEYCODE_9) {
    return String.fromCharCode(48 + (code - KeyCode.KEYCODE_0));
  }
  switch (code) {
    case KeyCode.KEYCODE_COMMA: return ',';
    case KeyCode.KEYCODE_PERIOD: return '.';
    case KeyCode.KEYCODE_GRAVE: return '`';
    case KeyCode.KEYCODE_MINUS: return '-';
    case KeyCode.KEYCODE_EQUALS: return '=';
    case KeyCode.KEYCODE_SLASH: return '/';
    case KeyCode.KEYCODE_SEMICOLON: return ';';
    case KeyCode.KEYCODE_APOSTROPHE: return '\'';
    case KeyCode.KEYCODE_LEFT_BRACKET: return '[';
    case KeyCode.KEYCODE_RIGHT_BRACKET: return ']';
    case KeyCode.KEYCODE_BACKSLASH: return '\\';
    case KeyCode.KEYCODE_SPACE: return 'Space';
    case KeyCode.KEYCODE_TAB: return 'Tab';
    case KeyCode.KEYCODE_ENTER: return 'Enter';
    case KeyCode.KEYCODE_ESCAPE: return 'Escape';
    default: return 'Key' + code.toString();
  }
}

export function comboFromEvent(ctrl: boolean, shift: boolean, alt: boolean, code: number): string {
  const parts: string[] = [];
  if (ctrl) parts.push('Ctrl');
  if (shift) parts.push('Shift');
  if (alt) parts.push('Alt');
  parts.push(keyName(code));
  return parts.join('+');
}

function matchManual(e: KeyEvent, combo: string, ctrl: boolean, shift: boolean,
                     alt: boolean): boolean {
  if (e.type !== KeyType.Down || combo.length === 0) {
    return false;
  }
  let wantCtrl: boolean = false;
  let wantShift: boolean = false;
  let wantAlt: boolean = false;
  let key: string = '';
  for (const raw of combo.split('+')) {
    const part: string = raw.trim();
    if (part.length === 0) continue;
    const low: string = part.toLowerCase();
    if (low === 'ctrl') wantCtrl = true;
    else if (low === 'shift') wantShift = true;
    else if (low === 'alt') wantAlt = true;
    else key = part;
  }
  if (wantCtrl !== ctrl || wantShift !== shift || wantAlt !== alt) {
    return false;
  }
  return e.keyCode === keyCodeOf(key);
}

// Shortcut map stored as one text blob: `action=Combo` per line.  The Settings
// tab edits the same blob, so no extra UI model is needed.
export class ShortcutStore {
  private static shared: ShortcutStore | undefined = undefined;
  private text: string = DEFAULT_TEXT;
  private prefs: preferences.Preferences | undefined = undefined;
  private loaded: boolean = false;

  static instance(): ShortcutStore {
    if (ShortcutStore.shared === undefined) {
      ShortcutStore.shared = new ShortcutStore();
    }
    return ShortcutStore.shared;
  }

  async init(): Promise<void> {
    if (this.loaded) {
      return;
    }
    this.loaded = true;
    const ctx: common.Context | undefined = AppStorage.get<common.Context>('abilityContext');
    if (ctx === undefined) {
      return;
    }
    try {
      this.prefs = await preferences.getPreferences(ctx, STORE);
      const raw: preferences.ValueType = this.prefs.getSync(KEY_MAP, '');
      if (typeof raw === 'string' && raw.length > 0) {
        this.text = raw;
        this.mergeDefaults();
      }
    } catch (e) {
      hilog.warn(0x0000, TAG, 'shortcut preferences unavailable');
    }
  }

  private mergeDefaults(): void {
    const lines: string[] = this.text.split('\n');
    const known: Set<string> = new Set<string>();
    for (const line of lines) {
      const at: number = line.indexOf('=');
      if (at > 0) {
        known.add(line.substring(0, at).trim());
      }
    }
    let changed: boolean = false;
    for (const def of DEFAULT_TEXT.split('\n')) {
      const at: number = def.indexOf('=');
      if (at > 0 && !known.has(def.substring(0, at).trim())) {
        lines.push(def);
        changed = true;
      }
    }
    if (changed) {
      this.text = lines.join('\n');
    }
  }

  getText(): string {
    return this.text;
  }

  defs(): ShortcutDef[] {
    const out: ShortcutDef[] = [];
    for (const line of this.text.split('\n')) {
      const at: number = line.indexOf('=');
      if (at <= 0) {
        continue;
      }
      const d: ShortcutDef = new ShortcutDef();
      d.action = line.substring(0, at).trim();
      d.combo = line.substring(at + 1).trim();
      d.label = labelFor(d.action);
      if (d.combo.length > 0) {
        out.push(d);
      }
    }
    return out;
  }

  match(e: KeyEvent, action: string): boolean {
    for (const d of this.defs()) {
      if (d.action === action && matchCombo(e, d.combo)) {
        return true;
      }
    }
    return false;
  }

  // Global input monitor path: modifiers are tracked by hand because
  // KeyEvent.getModifierKeyState is unavailable before dispatch.
  matches(e: KeyEvent, action: string, ctrl: boolean, shift: boolean,
          alt: boolean): boolean {
    for (const d of this.defs()) {
      if (d.action === action && matchManual(e, d.combo, ctrl, shift, alt)) {
        return true;
      }
    }
    return false;
  }

  comboOf(action: string): string {
    for (const d of this.defs()) {
      if (d.action === action) {
        return d.combo;
      }
    }
    return '';
  }

  setCombo(action: string, combo: string): void {
    const lines: string[] = this.text.split('\n');
    let found: boolean = false;
    const out: string[] = [];
    for (const line of lines) {
      const at: number = line.indexOf('=');
      if (at > 0 && line.substring(0, at).trim() === action) {
        out.push(action + '=' + combo);
        found = true;
      } else if (line.length > 0) {
        out.push(line);
      }
    }
    if (!found) {
      out.push(action + '=' + combo);
    }
    this.setText(out.join('\n'));
  }

  resetDefaults(): void {
    this.setText(DEFAULT_TEXT);
  }

  setText(text: string): void {
    this.text = text;
    const p: preferences.Preferences | undefined = this.prefs;
    if (p !== undefined) {
      try {
        p.putSync(KEY_MAP, text);
        p.flush().catch(() => {});
      } catch (e) {
        hilog.warn(0x0000, TAG, 'shortcut save failed');
      }
    }
  }
}
