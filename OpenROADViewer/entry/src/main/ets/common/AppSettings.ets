import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { encodeUtf8 } from './HostProtocol';
import { exists, makeDir, readFile, writeFile } from './LocalFs';
import {
  JsonValue, jsonArr, jsonBool, jsonNum, jsonObj, jsonStr, parseJsonValue,
  stringifyJson
} from './JsonUtil';
import {
  EDITOR_FONT_FAMILY, EDITOR_FONT_SIZE, EDITOR_LINE_HEIGHT,
  TERMINAL_FONT_FAMILY, TERMINAL_FONT_SIZE, TERMINAL_LINE_HEIGHT,
  GUI_FONT_FAMILY, GUI_FONT_SIZE, UI_FONT_FAMILY, UI_FONT_SIZE,
  FLOW_AUTO_GUI, FLOW_SELECTED_STAGES, DEFAULT_ALL_STAGES,
  DEFAULT_MONO_FAMILY, DEFAULT_GUI_FAMILY, DEFAULT_UI_FAMILY,
  BASE_UI_FONT_SIZE, applyUiFontScale, saveFontSettings
} from './FontSettings';
import {
  TERMINAL_PROFILES_KEY, TerminalProfile, parseTerminalProfiles,
  serializeTerminalProfiles, saveTerminalProfiles
} from './TerminalProfiles';
import { loadCurrentProject } from './ProjectService';

const TAG: string = 'ORStudio';
export const AUTO_SAVE_KEY: string = 'autoSave';

export const SK_EDITOR_FONT_FAMILY: string = 'editor.fontFamily';
export const SK_EDITOR_FONT_SIZE: string = 'editor.fontSize';
export const SK_EDITOR_LINE_HEIGHT: string = 'editor.lineHeight';
export const SK_AUTO_SAVE: string = 'files.autoSave';
export const SK_TERMINAL_FONT_FAMILY: string = 'terminal.integrated.fontFamily';
export const SK_TERMINAL_FONT_SIZE: string = 'terminal.integrated.fontSize';
export const SK_TERMINAL_LINE_HEIGHT: string = 'terminal.integrated.lineHeight';
export const SK_TERMINAL_PROFILES: string = 'terminal.integrated.profiles';
export const SK_UI_FONT_FAMILY: string = 'window.uiFontFamily';
export const SK_UI_FONT_SIZE: string = 'window.uiFontSize';
export const SK_FLOW_AUTO_GUI: string = 'openroad.flow.openResultInGui';
export const SK_FLOW_STAGES: string = 'openroad.flow.stages';
export const SK_GUI_FONT_FAMILY: string = 'openroad.gui.fontFamily';
export const SK_GUI_FONT_SIZE: string = 'openroad.gui.fontSize';
export const SK_SCM_REFRESH_INTERVAL: string = 'git.statusRefreshInterval';
export const SCM_REFRESH_DEFAULT_MS: number = 3000;

const KNOWN_KEYS: string[] = [
  SK_EDITOR_FONT_FAMILY, SK_EDITOR_FONT_SIZE, SK_EDITOR_LINE_HEIGHT, SK_AUTO_SAVE,
  SK_TERMINAL_FONT_FAMILY, SK_TERMINAL_FONT_SIZE, SK_TERMINAL_LINE_HEIGHT,
  SK_TERMINAL_PROFILES, SK_UI_FONT_FAMILY, SK_UI_FONT_SIZE,
  SK_FLOW_AUTO_GUI, SK_FLOW_STAGES, SK_GUI_FONT_FAMILY, SK_GUI_FONT_SIZE,
  SK_SCM_REFRESH_INTERVAL
];

function decodeText(bytes: Uint8Array): string {
  if (bytes.byteLength === 0) {
    return '';
  }
  const dec: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  return dec.decodeToString(bytes);
}

export function userSettingsPath(): string {
  const ctx: common.UIAbilityContext | undefined =
    AppStorage.get<common.UIAbilityContext>('abilityContext');
  const dir: string = ctx === undefined ? '' : ctx.filesDir;
  return dir.length > 0 ? dir + '/settings.json' : '';
}

export function workspaceSettingsPath(rootPath: string): string {
  return rootPath.length > 0 ? rootPath + '/.vscode/settings.json' : '';
}

export function settingsFilePath(scope: string, rootPath: string): string {
  if (scope === 'workspace') {
    const wp: string = workspaceSettingsPath(rootPath);
    if (wp.length > 0) {
      return wp;
    }
  }
  return userSettingsPath();
}

function readJsonMap(path: string): Map<string, JsonValue> | null {
  if (path.length === 0 || !exists(path)) {
    return null;
  }
  try {
    const text: string = decodeText(readFile(path, 2 * 1024 * 1024).data);
    const parsed: JsonValue | null = parseJsonValue(text);
    if (parsed === null || parsed.kind !== 'obj') {
      return null;
    }
    return parsed.obj;
  } catch (e) {
    return null;
  }
}

function writeJsonMap(path: string, map: Map<string, JsonValue>): void {
  if (path.length === 0) {
    return;
  }
  try {
    const slash: number = path.lastIndexOf('/');
    if (slash > 0) {
      makeDir(path.substring(0, slash));
    }
    writeFile(path, 0, encodeUtf8(stringifyJson(jsonObj(map))));
  } catch (e) {
    hilog.warn(0x0000, TAG, 'settings json write failed');
  }
}

function strOf(v: JsonValue | undefined): string {
  if (v === undefined) {
    return '';
  }
  if (v.kind === 'str') return v.strValue;
  if (v.kind === 'num') return v.numValue.toString();
  if (v.kind === 'bool') return v.boolValue ? 'true' : 'false';
  return '';
}

function numOf(v: JsonValue | undefined): number {
  if (v === undefined) {
    return 0;
  }
  if (v.kind === 'num') {
    return v.numValue;
  }
  if (v.kind === 'str') {
    const n: number = Number(v.strValue.trim());
    return Number.isNaN(n) ? 0 : n;
  }
  return 0;
}

function boolOf(v: JsonValue | undefined): boolean | undefined {
  if (v === undefined) {
    return undefined;
  }
  if (v.kind === 'bool') {
    return v.boolValue;
  }
  if (v.kind === 'str') {
    const low: string = v.strValue.trim().toLowerCase();
    if (low === 'true' || low === 'on' || low === 'afterdelay' || low === 'onfocuschange'
        || low === 'onwindowchange') {
      return true;
    }
    if (low === 'false' || low === 'off') {
      return false;
    }
  }
  return undefined;
}

function profilesFromJson(v: JsonValue | undefined): string {
  if (v === undefined) {
    return '';
  }
  const list: TerminalProfile[] = [];
  if (v.kind === 'arr') {
    for (const item of v.arr) {
      if (item.kind !== 'obj') {
        continue;
      }
      const p: TerminalProfile = new TerminalProfile();
      p.name = strOf(item.obj.get('name'));
      let cmd: string = strOf(item.obj.get('command'));
      if (cmd.length === 0) {
        cmd = strOf(item.obj.get('path'));
        const args: JsonValue | undefined = item.obj.get('args');
        if (args !== undefined && args.kind === 'arr') {
          for (const a of args.arr) {
            const s: string = strOf(a);
            if (s.length > 0) {
              cmd += (cmd.length > 0 ? ' ' : '') + s;
            }
          }
        }
      }
      p.command = cmd;
      if (p.name.length > 0 && p.command.length > 0) {
        list.push(p);
      }
    }
  } else if (v.kind === 'obj') {
    for (const key of v.obj.keys()) {
      const item: JsonValue | undefined = v.obj.get(key);
      if (item === undefined) {
        continue;
      }
      const p: TerminalProfile = new TerminalProfile();
      p.name = key;
      if (item.kind === 'str') {
        p.command = item.strValue;
      } else if (item.kind === 'obj') {
        let cmd: string = strOf(item.obj.get('command'));
        if (cmd.length === 0) {
          cmd = strOf(item.obj.get('path'));
          const args: JsonValue | undefined = item.obj.get('args');
          if (args !== undefined && args.kind === 'arr') {
            for (const a of args.arr) {
              const s: string = strOf(a);
              if (s.length > 0) {
                cmd += (cmd.length > 0 ? ' ' : '') + s;
              }
            }
          }
        }
        p.command = cmd;
      }
      if (p.name.length > 0 && p.command.length > 0) {
        list.push(p);
      }
    }
  } else if (v.kind === 'str') {
    return v.strValue;
  }
  return serializeTerminalProfiles(list);
}

function profilesToJson(text: string): JsonValue {
  const list: TerminalProfile[] = parseTerminalProfiles(text);
  const arr: JsonValue[] = [];
  for (const p of list) {
    const m: Map<string, JsonValue> = new Map<string, JsonValue>();
    m.set('name', jsonStr(p.name));
    m.set('command', jsonStr(p.command));
    arr.push(jsonObj(m));
  }
  return jsonArr(arr);
}

function stagesFromJson(v: JsonValue | undefined): string {
  if (v === undefined) {
    return DEFAULT_ALL_STAGES;
  }
  if (v.kind === 'str') {
    return v.strValue;
  }
  if (v.kind === 'arr') {
    const parts: string[] = [];
    for (const item of v.arr) {
      const s: string = strOf(item);
      if (s.length > 0) {
        parts.push(s);
      }
    }
    return parts.length > 0 ? parts.join(',') : DEFAULT_ALL_STAGES;
  }
  return DEFAULT_ALL_STAGES;
}

function stagesToJson(text: string): JsonValue {
  const parts: string[] = [];
  for (const raw of text.split(',')) {
    const t: string = raw.trim();
    if (t.length > 0) {
      parts.push(t);
    }
  }
  const arr: JsonValue[] = [];
  for (const p of parts) {
    arr.push(jsonStr(p));
  }
  return jsonArr(arr);
}

export function applySettingsMap(map: Map<string, JsonValue>): void {
  let v: JsonValue | undefined = map.get(SK_EDITOR_FONT_FAMILY);
  if (v !== undefined && strOf(v).length > 0) {
    AppStorage.setOrCreate(EDITOR_FONT_FAMILY, strOf(v));
  }
  v = map.get(SK_EDITOR_FONT_SIZE);
  if (v !== undefined && numOf(v) > 0) {
    AppStorage.setOrCreate(EDITOR_FONT_SIZE, Math.round(numOf(v)));
  }
  v = map.get(SK_EDITOR_LINE_HEIGHT);
  if (v !== undefined && numOf(v) > 0) {
    AppStorage.setOrCreate(EDITOR_LINE_HEIGHT, Math.round(numOf(v)));
  }
  v = map.get(SK_AUTO_SAVE);
  if (v !== undefined) {
    const b: boolean | undefined = boolOf(v);
    if (b !== undefined) {
      AppStorage.setOrCreate(AUTO_SAVE_KEY, b);
    }
  }
  v = map.get(SK_TERMINAL_FONT_FAMILY);
  if (v !== undefined && strOf(v).length > 0) {
    AppStorage.setOrCreate(TERMINAL_FONT_FAMILY, strOf(v));
  }
  v = map.get(SK_TERMINAL_FONT_SIZE);
  if (v !== undefined && numOf(v) > 0) {
    AppStorage.setOrCreate(TERMINAL_FONT_SIZE, Math.round(numOf(v)));
  }
  v = map.get(SK_TERMINAL_LINE_HEIGHT);
  if (v !== undefined && numOf(v) > 0) {
    AppStorage.setOrCreate(TERMINAL_LINE_HEIGHT, Math.round(numOf(v)));
  }
  v = map.get(SK_TERMINAL_PROFILES);
  if (v !== undefined) {
    AppStorage.setOrCreate(TERMINAL_PROFILES_KEY, profilesFromJson(v));
  }
  v = map.get(SK_UI_FONT_FAMILY);
  if (v !== undefined && strOf(v).length > 0) {
    AppStorage.setOrCreate(UI_FONT_FAMILY, strOf(v));
  }
  v = map.get(SK_UI_FONT_SIZE);
  if (v !== undefined && numOf(v) > 0) {
    AppStorage.setOrCreate(UI_FONT_SIZE, Math.round(numOf(v)));
  }
  v = map.get(SK_FLOW_AUTO_GUI);
  if (v !== undefined) {
    const b: boolean | undefined = boolOf(v);
    if (b !== undefined) {
      AppStorage.setOrCreate(FLOW_AUTO_GUI, b);
    }
  }
  v = map.get(SK_FLOW_STAGES);
  if (v !== undefined) {
    AppStorage.setOrCreate(FLOW_SELECTED_STAGES, stagesFromJson(v));
  }
  v = map.get(SK_GUI_FONT_FAMILY);
  if (v !== undefined && strOf(v).length > 0) {
    AppStorage.setOrCreate(GUI_FONT_FAMILY, strOf(v));
  }
  v = map.get(SK_GUI_FONT_SIZE);
  if (v !== undefined && numOf(v) > 0) {
    AppStorage.setOrCreate(GUI_FONT_SIZE, Math.round(numOf(v)));
  }
  v = map.get(SK_SCM_REFRESH_INTERVAL);
  if (v !== undefined) {
    const n: number = numOf(v);
    if (!Number.isNaN(n)) {
      AppStorage.setOrCreate('gitStatusRefreshMs', n <= 0 ? 0 : Math.max(500, Math.round(n)));
    }
  }
}

function stringSetting(key: string, fallback: string): string {
  const v: string | undefined = AppStorage.get<string>(key);
  return v !== undefined && v.length > 0 ? v : fallback;
}

function numberSetting(key: string, fallback: number): number {
  const v: number | undefined = AppStorage.get<number>(key);
  return v !== undefined && !Number.isNaN(v) && v > 0 ? v : fallback;
}

function boolSetting(key: string, fallback: boolean): boolean {
  const v: boolean | undefined = AppStorage.get<boolean>(key);
  return v !== undefined ? v : fallback;
}

export function currentSettingsMap(): Map<string, JsonValue> {
  const m: Map<string, JsonValue> = new Map<string, JsonValue>();
  m.set(SK_EDITOR_FONT_FAMILY, jsonStr(stringSetting(EDITOR_FONT_FAMILY, DEFAULT_MONO_FAMILY)));
  m.set(SK_EDITOR_FONT_SIZE, jsonNum(numberSetting(EDITOR_FONT_SIZE, 13)));
  m.set(SK_EDITOR_LINE_HEIGHT, jsonNum(numberSetting(EDITOR_LINE_HEIGHT, 20)));
  m.set(SK_AUTO_SAVE, jsonStr(boolSetting(AUTO_SAVE_KEY, false) ? 'afterDelay' : 'off'));
  m.set(SK_TERMINAL_FONT_FAMILY,
    jsonStr(stringSetting(TERMINAL_FONT_FAMILY, DEFAULT_MONO_FAMILY)));
  m.set(SK_TERMINAL_FONT_SIZE, jsonNum(numberSetting(TERMINAL_FONT_SIZE, 13)));
  m.set(SK_TERMINAL_LINE_HEIGHT, jsonNum(numberSetting(TERMINAL_LINE_HEIGHT, 18)));
  m.set(SK_TERMINAL_PROFILES,
    profilesToJson(AppStorage.get<string>(TERMINAL_PROFILES_KEY) ?? ''));
  m.set(SK_UI_FONT_FAMILY, jsonStr(stringSetting(UI_FONT_FAMILY, DEFAULT_UI_FAMILY)));
  m.set(SK_UI_FONT_SIZE, jsonNum(numberSetting(UI_FONT_SIZE, BASE_UI_FONT_SIZE)));
  m.set(SK_FLOW_AUTO_GUI, jsonBool(boolSetting(FLOW_AUTO_GUI, false)));
  m.set(SK_FLOW_STAGES,
    stagesToJson(AppStorage.get<string>(FLOW_SELECTED_STAGES) ?? DEFAULT_ALL_STAGES));
  m.set(SK_GUI_FONT_FAMILY, jsonStr(stringSetting(GUI_FONT_FAMILY, DEFAULT_GUI_FAMILY)));
  m.set(SK_GUI_FONT_SIZE, jsonNum(numberSetting(GUI_FONT_SIZE, 12)));
  const rawRefresh: number | undefined = AppStorage.get<number>('gitStatusRefreshMs');
  const refreshMs: number = rawRefresh === undefined || Number.isNaN(rawRefresh)
    ? SCM_REFRESH_DEFAULT_MS : rawRefresh;
  m.set(SK_SCM_REFRESH_INTERVAL, jsonNum(refreshMs));
  return m;
}

export function saveSettingsSnapshot(scope: string, rootPath: string): void {
  const path: string = settingsFilePath(scope, rootPath);
  if (path.length === 0) {
    return;
  }
  const existing: Map<string, JsonValue> | null = readJsonMap(path);
  const map: Map<string, JsonValue> = existing === null
    ? new Map<string, JsonValue>() : existing;
  const cur: Map<string, JsonValue> = currentSettingsMap();
  for (const key of KNOWN_KEYS) {
    const v: JsonValue | undefined = cur.get(key);
    if (v !== undefined) {
      map.set(key, v);
    }
  }
  writeJsonMap(path, map);
}

export function prepareSettingsJson(scope: string, rootPath: string): string {
  const path: string = settingsFilePath(scope, rootPath);
  if (path.length > 0 && !exists(path)) {
    saveSettingsSnapshot(scope, rootPath);
  }
  return path;
}

export function loadAppSettings(): void {
  if (AppStorage.get<number>('gitStatusRefreshMs') === undefined) {
    AppStorage.setOrCreate('gitStatusRefreshMs', SCM_REFRESH_DEFAULT_MS);
  }
  const ctx: common.UIAbilityContext | undefined =
    AppStorage.get<common.UIAbilityContext>('abilityContext');
  const userPath: string = userSettingsPath();
  if (userPath.length > 0) {
    if (!exists(userPath)) {
      saveSettingsSnapshot('user', '');
    } else {
      const map: Map<string, JsonValue> | null = readJsonMap(userPath);
      if (map !== null) {
        applySettingsMap(map);
      }
    }
  }
  const project = loadCurrentProject();
  if (project !== undefined) {
    const wsPath: string = workspaceSettingsPath(project.root);
    if (wsPath.length > 0 && exists(wsPath)) {
      const map: Map<string, JsonValue> | null = readJsonMap(wsPath);
      if (map !== null) {
        applySettingsMap(map);
      }
    }
  }
  applyUiFontScale();
  saveFontSettings();
  saveTerminalProfiles();
}

export function applySettingsFileIfNeeded(path: string): boolean {
  if (path.length === 0) {
    return false;
  }
  let isSettings: boolean = false;
  const user: string = userSettingsPath();
  if (user.length > 0 && path === user) {
    isSettings = true;
  }
  if (path.endsWith('/settings.json')) {
    isSettings = true;
  }
  if (!isSettings) {
    return false;
  }
  const map: Map<string, JsonValue> | null = readJsonMap(path);
  if (map === null) {
    return true;
  }
  applySettingsMap(map);
  applyUiFontScale();
  saveFontSettings();
  saveTerminalProfiles();
  const tick: number | undefined = AppStorage.get<number>('settingsJsonTick');
  AppStorage.setOrCreate('settingsJsonTick', (tick === undefined ? 0 : tick) + 1);
  return true;
}

export function settingsJsonValueFor(key: string): string {
  const cur: Map<string, JsonValue> = currentSettingsMap();
  const v: JsonValue | undefined = cur.get(key);
  if (v === undefined) {
    return '';
  }
  if (v.kind === 'str') return v.strValue;
  if (v.kind === 'num') return v.numValue.toString();
  if (v.kind === 'bool') return v.boolValue ? 'true' : 'false';
  if (v.kind === 'arr') {
    const parts: string[] = [];
    for (const item of v.arr) {
      parts.push(item.kind === 'str' ? item.strValue : '');
    }
    return parts.join(',');
  }
  return '';
}
