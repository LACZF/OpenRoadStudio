import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { encodeUtf8 } from './HostProtocol';
import { exists, joinPath, makeDir, readFile, writeFile } from './LocalFs';

const TAG: string = 'ORStudio';
const STORE: string = 'orfs_font_settings';
let prefsInst: preferences.Preferences | undefined = undefined;

export const EDITOR_FONT_FAMILY: string = 'editorFontFamily';
export const EDITOR_FONT_SIZE: string = 'editorFontSize';
export const EDITOR_LINE_HEIGHT: string = 'editorLineHeight';
export const TERMINAL_FONT_FAMILY: string = 'terminalFontFamily';
export const TERMINAL_FONT_SIZE: string = 'terminalFontSize';
export const TERMINAL_LINE_HEIGHT: string = 'terminalLineHeight';
export const GUI_FONT_FAMILY: string = 'guiFontFamily';
export const GUI_FONT_SIZE: string = 'guiFontSize';
export const UI_FONT_FAMILY: string = 'uiFontFamily';
export const UI_FONT_SIZE: string = 'uiFontSize';
export const FLOW_AUTO_GUI: string = 'flowAutoGui';
export const FLOW_SELECTED_STAGES: string = 'flowSelectedStages';
export const DEFAULT_ALL_STAGES: string = 'synth,floorplan,place,cts,route,finish';

export const DEFAULT_MONO_FAMILY: string = 'monospace';
export const DEFAULT_GUI_FAMILY: string = 'HarmonyOS Sans';
export const DEFAULT_UI_FAMILY: string = 'HarmonyOS Sans';
export const BASE_UI_FONT_SIZE: number = 13;

export function ensureFontSettings(): void {
  if (AppStorage.get<string>(EDITOR_FONT_FAMILY) === undefined) {
    AppStorage.setOrCreate(EDITOR_FONT_FAMILY, DEFAULT_MONO_FAMILY);
  }
  if (AppStorage.get<number>(EDITOR_FONT_SIZE) === undefined) {
    AppStorage.setOrCreate(EDITOR_FONT_SIZE, 13);
  }
  if (AppStorage.get<number>(EDITOR_LINE_HEIGHT) === undefined) {
    AppStorage.setOrCreate(EDITOR_LINE_HEIGHT, 20);
  }
  if (AppStorage.get<string>(TERMINAL_FONT_FAMILY) === undefined) {
    AppStorage.setOrCreate(TERMINAL_FONT_FAMILY, DEFAULT_MONO_FAMILY);
  }
  if (AppStorage.get<number>(TERMINAL_FONT_SIZE) === undefined) {
    AppStorage.setOrCreate(TERMINAL_FONT_SIZE, 13);
  }
  if (AppStorage.get<number>(TERMINAL_LINE_HEIGHT) === undefined) {
    AppStorage.setOrCreate(TERMINAL_LINE_HEIGHT, 18);
  }
  if (AppStorage.get<string>(GUI_FONT_FAMILY) === undefined) {
    AppStorage.setOrCreate(GUI_FONT_FAMILY, DEFAULT_GUI_FAMILY);
  }
  if (AppStorage.get<number>(GUI_FONT_SIZE) === undefined) {
    AppStorage.setOrCreate(GUI_FONT_SIZE, 12);
  }
  if (AppStorage.get<string>(UI_FONT_FAMILY) === undefined) {
    AppStorage.setOrCreate(UI_FONT_FAMILY, DEFAULT_UI_FAMILY);
  }
  if (AppStorage.get<number>(UI_FONT_SIZE) === undefined) {
    AppStorage.setOrCreate(UI_FONT_SIZE, BASE_UI_FONT_SIZE);
  }
  if (AppStorage.get<boolean>(FLOW_AUTO_GUI) === undefined) {
    AppStorage.setOrCreate(FLOW_AUTO_GUI, false);
  }
  if (AppStorage.get<string>(FLOW_SELECTED_STAGES) === undefined) {
    AppStorage.setOrCreate(FLOW_SELECTED_STAGES, DEFAULT_ALL_STAGES);
  }
  if (AppStorage.get<number>('editorBlurTick') === undefined) {
    AppStorage.setOrCreate('editorBlurTick', 0);
  }
  if (AppStorage.get<number>('flowProjectTick') === undefined) {
    AppStorage.setOrCreate('flowProjectTick', 0);
  }
}

function restoreBool(p: preferences.Preferences, key: string, fallback: boolean): void {
  const raw: preferences.ValueType = p.getSync(key, fallback);
  if (typeof raw === 'boolean') {
    AppStorage.setOrCreate(key, raw);
  }
}

function restoreString(p: preferences.Preferences, key: string, fallback: string): void {
  const raw: preferences.ValueType = p.getSync(key, fallback);
  if (typeof raw === 'string') {
    AppStorage.setOrCreate(key, raw);
  }
}

function restoreNumber(p: preferences.Preferences, key: string, fallback: number): void {
  const raw: preferences.ValueType = p.getSync(key, fallback);
  if (typeof raw === 'number') {
    AppStorage.setOrCreate(key, raw);
  } else if (typeof raw === 'string') {
    const parsed: number = Number.parseInt(raw, 10);
    if (!Number.isNaN(parsed) && parsed > 0) {
      AppStorage.setOrCreate(key, parsed);
    }
  }
}

export async function loadFontSettings(ctx: common.Context): Promise<void> {
  try {
    const p: preferences.Preferences = await preferences.getPreferences(ctx, STORE);
    prefsInst = p;
    restoreString(p, EDITOR_FONT_FAMILY, DEFAULT_MONO_FAMILY);
    restoreNumber(p, EDITOR_FONT_SIZE, 13);
    restoreNumber(p, EDITOR_LINE_HEIGHT, 20);
    restoreString(p, TERMINAL_FONT_FAMILY, DEFAULT_MONO_FAMILY);
    restoreNumber(p, TERMINAL_FONT_SIZE, 13);
    restoreNumber(p, TERMINAL_LINE_HEIGHT, 18);
    restoreString(p, GUI_FONT_FAMILY, DEFAULT_GUI_FAMILY);
    restoreNumber(p, GUI_FONT_SIZE, 12);
    restoreString(p, UI_FONT_FAMILY, DEFAULT_UI_FAMILY);
    restoreNumber(p, UI_FONT_SIZE, BASE_UI_FONT_SIZE);
    restoreBool(p, FLOW_AUTO_GUI, false);
    restoreString(p, FLOW_SELECTED_STAGES, DEFAULT_ALL_STAGES);
  } catch (e) {
    hilog.warn(0x0000, TAG, 'font settings load failed');
  }
  applyUiFontScale();
}

export function saveFontSettings(): void {
  const ctx: common.Context | undefined = AppStorage.get<common.Context>('abilityContext');
  if (ctx === undefined) {
    return;
  }
  const writeAll = async (): Promise<void> => {
    try {
      let p: preferences.Preferences | undefined = prefsInst;
      if (p === undefined) {
        p = await preferences.getPreferences(ctx, STORE);
        prefsInst = p;
      }
      p.putSync(EDITOR_FONT_FAMILY, settingString(EDITOR_FONT_FAMILY, DEFAULT_MONO_FAMILY));
      p.putSync(EDITOR_FONT_SIZE, settingNumber(EDITOR_FONT_SIZE, 13));
      p.putSync(EDITOR_LINE_HEIGHT, settingNumber(EDITOR_LINE_HEIGHT, 20));
      p.putSync(TERMINAL_FONT_FAMILY, settingString(TERMINAL_FONT_FAMILY, DEFAULT_MONO_FAMILY));
      p.putSync(TERMINAL_FONT_SIZE, settingNumber(TERMINAL_FONT_SIZE, 13));
      p.putSync(TERMINAL_LINE_HEIGHT, settingNumber(TERMINAL_LINE_HEIGHT, 18));
      p.putSync(GUI_FONT_FAMILY, settingString(GUI_FONT_FAMILY, DEFAULT_GUI_FAMILY));
      p.putSync(GUI_FONT_SIZE, settingNumber(GUI_FONT_SIZE, 12));
      p.putSync(UI_FONT_FAMILY, settingString(UI_FONT_FAMILY, DEFAULT_UI_FAMILY));
      p.putSync(UI_FONT_SIZE, settingNumber(UI_FONT_SIZE, BASE_UI_FONT_SIZE));
      const autoGui: boolean | undefined = AppStorage.get<boolean>(FLOW_AUTO_GUI);
      p.putSync(FLOW_AUTO_GUI, autoGui !== undefined && autoGui);
      p.putSync(FLOW_SELECTED_STAGES,
        settingString(FLOW_SELECTED_STAGES, DEFAULT_ALL_STAGES));
      await p.flush();
    } catch (e) {
      hilog.warn(0x0000, TAG, 'font settings save failed');
    }
  };
  writeAll();
}

export function applyUiFontScale(): void {
  const ctx: common.UIAbilityContext | undefined =
    AppStorage.get<common.UIAbilityContext>('abilityContext');
  if (ctx === undefined) {
    return;
  }
  const size: number = settingNumber(UI_FONT_SIZE, BASE_UI_FONT_SIZE);
  let scale: number = size / BASE_UI_FONT_SIZE;
  if (scale < 0.2) {
    scale = 0.2;
  }
  if (scale > 4) {
    scale = 4;
  }
  try {
    ctx.getApplicationContext().setFontSizeScale(scale);
  } catch (e) {
    // Older runtimes may not expose font scaling; families still apply.
  }
}

export function settingString(key: string, fallback: string): string {
  const v: string | undefined = AppStorage.get<string>(key);
  return v !== undefined && v.length > 0 ? v : fallback;
}

export function settingNumber(key: string, fallback: number): number {
  const v: number | undefined = AppStorage.get<number>(key);
  if (v === undefined || Number.isNaN(v) || v <= 0) {
    return fallback;
  }
  return v;
}

function isHexDigit(b: number): boolean {
  return (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66);
}

// Mirrors QSettingsPrivate::iniEscapedString for raw variant bytes.
function escapeVariantBytes(bytes: number[]): string {
  let out: string = '';
  let escapeNextIfDigit: boolean = false;
  for (const b of bytes) {
    if (escapeNextIfDigit && isHexDigit(b)) {
      out += '\\x' + b.toString(16);
      continue;
    }
    escapeNextIfDigit = false;
    if (b === 0) {
      out += '\\0';
      escapeNextIfDigit = true;
    } else if (b === 7) {
      out += '\\a';
    } else if (b === 8) {
      out += '\\b';
    } else if (b === 12) {
      out += '\\f';
    } else if (b === 10) {
      out += '\\n';
    } else if (b === 13) {
      out += '\\r';
    } else if (b === 9) {
      out += '\\t';
    } else if (b === 11) {
      out += '\\v';
    } else if (b === 0x22 || b === 0x5c) {
      out += '\\' + String.fromCharCode(b);
    } else if (b <= 0x1f || b >= 0x7f) {
      out += '\\x' + b.toString(16);
      escapeNextIfDigit = true;
    } else {
      out += String.fromCharCode(b);
    }
  }
  return out;
}

function pushU32(bytes: number[], v: number): void {
  bytes.push((v >>> 24) & 0xff);
  bytes.push((v >>> 16) & 0xff);
  bytes.push((v >>> 8) & 0xff);
  bytes.push(v & 0xff);
}

function pushDouble(bytes: number[], v: number): void {
  const ab: ArrayBuffer = new ArrayBuffer(8);
  new DataView(ab).setFloat64(0, v, false);
  const u: Uint8Array = new Uint8Array(ab);
  for (let i: number = 0; i < u.length; i++) {
    bytes.push(u[i]);
  }
}

// QVariant (QFont, QMetaType type id 64) streamed at QDataStream::Qt_4_0, the
// exact layout QSettings writes for the "font" key of openroad.conf.
function qfontVariant(family: string, pointSize: number): string {
  const bytes: number[] = [];
  pushU32(bytes, 64);
  pushU32(bytes, family.length * 2);
  for (let i: number = 0; i < family.length; i++) {
    const code: number = family.charCodeAt(i);
    bytes.push((code >> 8) & 0xff);
    bytes.push(code & 0xff);
  }
  pushDouble(bytes, pointSize);
  pushU32(bytes, 0xffffffff);
  bytes.push(5);
  bytes.push(1);
  bytes.push(0);
  bytes.push(50);
  bytes.push(0x10);
  return escapeVariantBytes(bytes);
}

const DISPLAY_FONT_KEYS: string[] = [
  'display_controls\\other\\font\\instance_name=',
  'display_controls\\other\\font\\iterm_label=',
  'display_controls\\other\\font\\label=',
  'display_controls\\other\\font\\pin_markers=',
  'display_controls\\other\\font\\ruler='
];

function decodeText(data: Uint8Array): string {
  if (data.byteLength === 0) {
    return '';
  }
  const dec: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  return dec.decodeToString(data);
}

// Writes the selected font into OpenROAD's QSettings file so the Qt GUI opens
// with that application font (the same value its Font... menu stores).
export function applyOpenRoadGuiFont(homeDir: string): void {
  if (homeDir.length === 0) {
    return;
  }
  try {
    const family: string = settingString(GUI_FONT_FAMILY, DEFAULT_GUI_FAMILY);
    const size: number = settingNumber(GUI_FONT_SIZE, 12);
    const variant: string = '@Variant(' + qfontVariant(family, size) + ')';
    const dir: string = joinPath(homeDir, '.config/OpenRoad Project');
    const path: string = joinPath(dir, 'openroad.conf');
    makeDir(dir);
    let text: string = '';
    if (exists(path)) {
      text = decodeText(readFile(path, 4 * 1024 * 1024).data);
    }
    const lines: string[] = text.length > 0 ? text.split('\n') : ['[main]'];
    let hasMain: boolean = false;
    let hasFont: boolean = false;
    const displayFound: boolean[] = [];
    for (let i: number = 0; i < DISPLAY_FONT_KEYS.length; i++) {
      displayFound.push(false);
    }
    const out: string[] = [];
    for (const line of lines) {
      if (line.trim() === '[main]') {
        hasMain = true;
        out.push(line);
        continue;
      }
      if (line.startsWith('font=')) {
        out.push('font=' + variant);
        hasFont = true;
        continue;
      }
      let replaced: boolean = false;
      for (let i: number = 0; i < DISPLAY_FONT_KEYS.length; i++) {
        if (line.startsWith(DISPLAY_FONT_KEYS[i])) {
          out.push(DISPLAY_FONT_KEYS[i] + variant);
          displayFound[i] = true;
          replaced = true;
          break;
        }
      }
      if (!replaced) {
        out.push(line);
      }
    }
    if (!hasMain) {
      out.unshift('[main]');
    }
    if (!hasFont) {
      out.push('font=' + variant);
    }
    for (let i: number = 0; i < DISPLAY_FONT_KEYS.length; i++) {
      if (!displayFound[i]) {
        out.push(DISPLAY_FONT_KEYS[i] + variant);
      }
    }
    let result: string = out.join('\n');
    if (!result.endsWith('\n')) {
      result += '\n';
    }
    writeFile(path, 0, encodeUtf8(result));
  } catch (e) {
    // The GUI falls back to its own default font when the file is unwritable.
  }
}
