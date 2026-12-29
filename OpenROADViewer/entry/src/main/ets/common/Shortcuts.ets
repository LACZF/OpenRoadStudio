import { common } from '@kit.AbilityKit';
import { KeyCode } from '@kit.InputKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { encodeUtf8 } from './HostProtocol';
import { exists, readFile, writeFile } from './LocalFs';
import {
  JsonValue, jsonArr, jsonObj, jsonStr, parseJsonValue, stringifyJson
} from './JsonUtil';

const TAG: string = 'ORStudio';
const STORE: string = 'orfs_shortcuts';
const KEY_MAP: string = 'map';

export class ShortcutDef {
  action: string = '';
  label: string = '';
  combo: string = '';
}

const DEFAULT_TEXT: string =
  'newFile=Ctrl+N\n'
  + 'newWindow=Ctrl+Shift+N\n'
  + 'newTextFile=\n'
  + 'newTerminal=Ctrl+Shift+`\n'
  + 'closeTab=Ctrl+W\n'
  + 'closeFolder=\n'
  + 'save=Ctrl+S\n'
  + 'saveAs=Ctrl+Shift+S\n'
  + 'saveAll=\n'
  + 'revertFile=\n'
  + 'openFile=Ctrl+O\n'
  + 'openFolder=Ctrl+Shift+O\n'
  + 'settings=Ctrl+,\n'
  + 'openShortcuts=\n'
  + 'toggleSidebar=Ctrl+B\n'
  + 'toggleTerminal=Ctrl+`\n'
  + 'explorer=Ctrl+Shift+E\n'
  + 'search=Ctrl+Shift+F\n'
  + 'quickOpen=Ctrl+P\n'
  + 'commandPalette=Ctrl+Shift+P\n'
  + 'symbolSearch=Ctrl+T\n'
  + 'goBack=Alt+Left\n'
  + 'goForward=Alt+Right\n'
  + 'uppercase=Ctrl+Shift+U\n'
  + 'lowercase=Ctrl+Shift+L\n'
  + 'titleCase=\n'
  + 'duplicateLine=Shift+Alt+Down\n'
  + 'deleteLine=Ctrl+Shift+K\n'
  + 'moveLineUp=Alt+Up\n'
  + 'moveLineDown=Alt+Down\n'
  + 'toggleComment=Ctrl+/\n'
  + 'find=Ctrl+F\n'
  + 'replace=Ctrl+H\n'
  + 'goToLine=Ctrl+G\n'
  + 'nextEditor=Ctrl+PageDown\n'
  + 'prevEditor=Ctrl+PageUp\n';

const LABELS: string[] = [
  'newFile|New File|Ctrl+N',
  'newWindow|New Window|Ctrl+Shift+N',
  'newTextFile|New Text File|',
  'newTerminal|New terminal|Ctrl+Shift+`',
  'closeTab|Close active tab|Ctrl+W',
  'closeFolder|Close folder|',
  'save|Save file|Ctrl+S',
  'saveAs|Save As...|Ctrl+Shift+S',
  'saveAll|Save All|',
  'revertFile|Revert file|',
  'openFile|Open file|Ctrl+O',
  'openFolder|Open folder|Ctrl+Shift+O',
  'settings|Open Settings|Ctrl+,',
  'openShortcuts|Open Keyboard Shortcuts|',
  'toggleSidebar|Toggle sidebar|Ctrl+B',
  'toggleTerminal|Toggle terminal|Ctrl+`',
  'explorer|Show Explorer|Ctrl+Shift+E',
  'search|Show Search|Ctrl+Shift+F',
  'quickOpen|Go to File|Ctrl+P',
  'commandPalette|Command palette|Ctrl+Shift+P',
  'symbolSearch|Go to Symbol|Ctrl+T',
  'goBack|Go Back|Alt+Left',
  'goForward|Go Forward|Alt+Right',
  'uppercase|Transform to Uppercase|Ctrl+Shift+U',
  'lowercase|Transform to Lowercase|Ctrl+Shift+L',
  'titleCase|Transform to Title Case|',
  'duplicateLine|Duplicate Line|Shift+Alt+Down',
  'deleteLine|Delete Line|Ctrl+Shift+K',
  'moveLineUp|Move Line Up|Alt+Up',
  'moveLineDown|Move Line Down|Alt+Down',
  'toggleComment|Toggle Line Comment|Ctrl+/',
  'find|Find|Ctrl+F',
  'replace|Replace|Ctrl+H',
  'goToLine|Go to Line...|Ctrl+G',
  'nextEditor|Next Editor|Ctrl+PageDown',
  'prevEditor|Previous Editor|Ctrl+PageUp'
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
  switch (key.toLowerCase()) {
    case 'tab': return KeyCode.KEYCODE_TAB;
    case 'enter': return KeyCode.KEYCODE_ENTER;
    case 'escape': case 'esc': return KeyCode.KEYCODE_ESCAPE;
    case 'space': return KeyCode.KEYCODE_SPACE;
    case 'left': case 'arrowleft': return KeyCode.KEYCODE_DPAD_LEFT;
    case 'right': case 'arrowright': return KeyCode.KEYCODE_DPAD_RIGHT;
    case 'up': case 'arrowup': return KeyCode.KEYCODE_DPAD_UP;
    case 'down': case 'arrowdown': return KeyCode.KEYCODE_DPAD_DOWN;
    case 'home': return KeyCode.KEYCODE_MOVE_HOME;
    case 'end': return KeyCode.KEYCODE_MOVE_END;
    case 'pageup': case 'pgup': return KeyCode.KEYCODE_PAGE_UP;
    case 'pagedown': case 'pgdn': return KeyCode.KEYCODE_PAGE_DOWN;
    case 'delete': case 'del': return KeyCode.KEYCODE_FORWARD_DEL;
    case 'backspace': return KeyCode.KEYCODE_DEL;
    case 'insert': return KeyCode.KEYCODE_INSERT;
    case 'f1': return KeyCode.KEYCODE_F1;
    case 'f2': return KeyCode.KEYCODE_F2;
    case 'f3': return KeyCode.KEYCODE_F3;
    case 'f4': return KeyCode.KEYCODE_F4;
    case 'f5': return KeyCode.KEYCODE_F5;
    case 'f6': return KeyCode.KEYCODE_F6;
    case 'f7': return KeyCode.KEYCODE_F7;
    case 'f8': return KeyCode.KEYCODE_F8;
    case 'f9': return KeyCode.KEYCODE_F9;
    case 'f10': return KeyCode.KEYCODE_F10;
    case 'f11': return KeyCode.KEYCODE_F11;
    case 'f12': return KeyCode.KEYCODE_F12;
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
    case KeyCode.KEYCODE_DPAD_LEFT: return 'Left';
    case KeyCode.KEYCODE_DPAD_RIGHT: return 'Right';
    case KeyCode.KEYCODE_DPAD_UP: return 'Up';
    case KeyCode.KEYCODE_DPAD_DOWN: return 'Down';
    case KeyCode.KEYCODE_MOVE_HOME: return 'Home';
    case KeyCode.KEYCODE_MOVE_END: return 'End';
    case KeyCode.KEYCODE_PAGE_UP: return 'PageUp';
    case KeyCode.KEYCODE_PAGE_DOWN: return 'PageDown';
    case KeyCode.KEYCODE_DEL: return 'Backspace';
    case KeyCode.KEYCODE_FORWARD_DEL: return 'Delete';
    case KeyCode.KEYCODE_INSERT: return 'Insert';
    case KeyCode.KEYCODE_F1: return 'F1';
    case KeyCode.KEYCODE_F2: return 'F2';
    case KeyCode.KEYCODE_F3: return 'F3';
    case KeyCode.KEYCODE_F4: return 'F4';
    case KeyCode.KEYCODE_F5: return 'F5';
    case KeyCode.KEYCODE_F6: return 'F6';
    case KeyCode.KEYCODE_F7: return 'F7';
    case KeyCode.KEYCODE_F8: return 'F8';
    case KeyCode.KEYCODE_F9: return 'F9';
    case KeyCode.KEYCODE_F10: return 'F10';
    case KeyCode.KEYCODE_F11: return 'F11';
    case KeyCode.KEYCODE_F12: return 'F12';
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
        this.migrateTerminalToggle();
      }
    } catch (e) {
      hilog.warn(0x0000, TAG, 'shortcut preferences unavailable');
    }
    const path: string = this.keybindingsPath();
    if (path.length > 0) {
      if (exists(path)) {
        this.loadKeybindingsJson(path);
      } else {
        this.saveKeybindingsJson();
      }
    }
  }

  keybindingsPath(): string {
    const ctx: common.UIAbilityContext | undefined =
      AppStorage.get<common.UIAbilityContext>('abilityContext');
    const dir: string = ctx === undefined ? '' : ctx.filesDir;
    return dir.length > 0 ? dir + '/keybindings.json' : '';
  }

  prepareJsonFile(): string {
    const path: string = this.keybindingsPath();
    if (path.length > 0 && !exists(path)) {
      this.saveKeybindingsJson();
    }
    return path;
  }

  private normalizeKeyCombo(raw: string): string {
    const parts: string[] = [];
    for (const token of raw.split('+')) {
      const t: string = token.trim();
      if (t.length === 0) {
        continue;
      }
      const low: string = t.toLowerCase();
      if (low === 'ctrl' || low === 'control') {
        parts.push('Ctrl');
      } else if (low === 'shift') {
        parts.push('Shift');
      } else if (low === 'alt' || low === 'option') {
        parts.push('Alt');
      } else if (low === 'space' || low === 'spacebar') {
        parts.push('Space');
      } else if (low === 'enter' || low === 'return') {
        parts.push('Enter');
      } else if (low === 'esc' || low === 'escape') {
        parts.push('Escape');
      } else if (low === 'tab') {
        parts.push('Tab');
      } else if (low === 'backquote' || low === 'grave') {
        parts.push('`');
      } else if (t.length === 1) {
        parts.push(t.toUpperCase());
      } else {
        parts.push(t);
      }
    }
    return parts.join('+');
  }

  private comboToJsonKey(combo: string): string {
    const parts: string[] = [];
    for (const token of combo.split('+')) {
      const t: string = token.trim();
      if (t.length === 0) {
        continue;
      }
      const low: string = t.toLowerCase();
      if (low === 'ctrl') parts.push('ctrl');
      else if (low === 'shift') parts.push('shift');
      else if (low === 'alt') parts.push('alt');
      else if (t.length === 1) parts.push(t.toLowerCase());
      else parts.push(low);
    }
    return parts.join('+');
  }

  private comboMap(): Map<string, string> {
    const map: Map<string, string> = new Map<string, string>();
    for (const line of this.text.split('\n')) {
      const at: number = line.indexOf('=');
      if (at > 0) {
        map.set(line.substring(0, at).trim(), line.substring(at + 1).trim());
      }
    }
    return map;
  }

  private applyComboMap(map: Map<string, string>): void {
    const order: string[] = [];
    for (const line of DEFAULT_TEXT.split('\n')) {
      const at: number = line.indexOf('=');
      if (at > 0 && order.indexOf(line.substring(0, at).trim()) < 0) {
        order.push(line.substring(0, at).trim());
      }
    }
    for (const line of this.text.split('\n')) {
      const at: number = line.indexOf('=');
      if (at > 0 && order.indexOf(line.substring(0, at).trim()) < 0) {
        order.push(line.substring(0, at).trim());
      }
    }
    const lines: string[] = [];
    for (const action of order) {
      const combo: string | undefined = map.get(action);
      lines.push(action + '=' + (combo === undefined ? '' : combo));
    }
    this.text = lines.join('\n');
  }

  loadKeybindingsJson(path: string): boolean {
    try {
      const r = readFile(path, 2 * 1024 * 1024);
      if (r.data.byteLength === 0) {
        return false;
      }
      const dec: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
      const text: string = dec.decodeToString(r.data);
      const root: JsonValue | null = parseJsonValue(text);
      if (root === null || root.kind !== 'arr') {
        return false;
      }
      const base: Map<string, string> = new Map<string, string>();
      for (const line of DEFAULT_TEXT.split('\n')) {
        const at: number = line.indexOf('=');
        if (at > 0) {
          base.set(line.substring(0, at).trim(), line.substring(at + 1).trim());
        }
      }
      const known: Set<string> = new Set<string>();
      for (const k of base.keys()) {
        known.add(k);
      }
      for (const item of root.arr) {
        if (item.kind !== 'obj') {
          continue;
        }
        let command: string = '';
        const cmdVal: JsonValue | undefined = item.obj.get('command');
        if (cmdVal !== undefined && cmdVal.kind === 'str') {
          command = cmdVal.strValue.trim();
        }
        if (command.length === 0) {
          const actVal: JsonValue | undefined = item.obj.get('action');
          if (actVal !== undefined && actVal.kind === 'str') {
            command = actVal.strValue.trim();
          }
        }
        let key: string = '';
        const keyVal: JsonValue | undefined = item.obj.get('key');
        if (keyVal !== undefined && keyVal.kind === 'str') {
          key = keyVal.strValue.trim();
        }
        if (command.length > 0 && known.has(command)) {
          base.set(command, key.length > 0 ? this.normalizeKeyCombo(key) : '');
        }
      }
      this.applyComboMap(base);
      return true;
    } catch (e) {
      return false;
    }
  }

  saveKeybindingsJson(): void {
    const path: string = this.keybindingsPath();
    if (path.length === 0) {
      return;
    }
    try {
      const arr: JsonValue[] = [];
      for (const line of this.text.split('\n')) {
        const at: number = line.indexOf('=');
        if (at <= 0) {
          continue;
        }
        const action: string = line.substring(0, at).trim();
        const combo: string = line.substring(at + 1).trim();
        const m: Map<string, JsonValue> = new Map<string, JsonValue>();
        m.set('key', jsonStr(this.comboToJsonKey(combo)));
        m.set('command', jsonStr(action));
        arr.push(jsonObj(m));
      }
      writeFile(path, 0, encodeUtf8(stringifyJson(jsonArr(arr))));
    } catch (e) {
      hilog.warn(0x0000, TAG, 'keybindings json save failed');
    }
  }

  reloadFromFileIfNeeded(path: string): boolean {
    const kb: string = this.keybindingsPath();
    if (kb.length === 0 || path !== kb) {
      return false;
    }
    this.loadKeybindingsJson(path);
    const cur: number | undefined = AppStorage.get<number>('shortcutsReloadTick');
    AppStorage.setOrCreate('shortcutsReloadTick', (cur === undefined ? 0 : cur) + 1);
    return true;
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

  // Ctrl+` used to create a new terminal.  Existing saved maps get the new
  // toggle binding once, while user-customised bindings are left alone.
  private migrateTerminalToggle(): void {
    const lines: string[] = this.text.split('\n');
    let changed: boolean = false;
    const out: string[] = [];
    for (const line of lines) {
      const at: number = line.indexOf('=');
      if (at > 0) {
        const action: string = line.substring(0, at).trim();
        const combo: string = line.substring(at + 1).trim();
        if (action === 'newTerminal' && combo === 'Ctrl+`') {
          changed = true;
          continue;
        }
        if (action === 'toggleTerminal' && combo === 'Ctrl+J') {
          changed = true;
          out.push('toggleTerminal=Ctrl+`');
          continue;
        }
        if (action === 'quickOpen' && combo === 'Ctrl+T') {
          changed = true;
          out.push('quickOpen=Ctrl+P');
          continue;
        }
      }
      if (line.length > 0) {
        out.push(line);
      }
    }
    if (changed) {
      this.text = out.join('\n');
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
      out.push(d);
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

  clearCombo(action: string): void {
    this.setCombo(action, '');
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
    this.saveKeybindingsJson();
  }
}
