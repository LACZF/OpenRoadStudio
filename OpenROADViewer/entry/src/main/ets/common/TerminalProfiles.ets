import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'ORStudio';
const STORE: string = 'orfs_terminal_profiles';
const KEY: string = 'profiles';
export const TERMINAL_PROFILES_KEY: string = 'terminalProfiles';

let prefsInst: preferences.Preferences | undefined = undefined;

export class TerminalProfile {
  name: string = '';
  command: string = '';
}

export function ensureTerminalProfiles(): void {
  if (AppStorage.get<string>(TERMINAL_PROFILES_KEY) === undefined) {
    AppStorage.setOrCreate(TERMINAL_PROFILES_KEY, '');
  }
}

export async function loadTerminalProfiles(ctx: common.Context): Promise<void> {
  try {
    const p: preferences.Preferences = await preferences.getPreferences(ctx, STORE);
    prefsInst = p;
    const raw: preferences.ValueType = p.getSync(KEY, '');
    if (typeof raw === 'string') {
      AppStorage.setOrCreate(TERMINAL_PROFILES_KEY, raw);
    }
  } catch (e) {
    hilog.warn(0x0000, TAG, 'terminal profiles load failed');
  }
}

export function parseTerminalProfiles(text: string): TerminalProfile[] {
  const out: TerminalProfile[] = [];
  for (const line of text.split('\n')) {
    if (line.length === 0) {
      continue;
    }
    const tab: number = line.indexOf('\t');
    const prof: TerminalProfile = new TerminalProfile();
    if (tab >= 0) {
      prof.name = line.substring(0, tab).trim();
      prof.command = line.substring(tab + 1).trim();
    } else {
      prof.name = line.trim();
    }
    if (prof.name.length > 0 && prof.command.length > 0) {
      out.push(prof);
    }
  }
  return out;
}

export function serializeTerminalProfiles(list: TerminalProfile[]): string {
  const lines: string[] = [];
  for (const p of list) {
    const name: string = p.name.replace(/[\t\r\n]/g, ' ').trim();
    const cmd: string = p.command.replace(/[\r\n]/g, ' ').trim();
    if (name.length > 0 && cmd.length > 0) {
      lines.push(name + '\t' + cmd);
    }
  }
  return lines.join('\n');
}

export function saveTerminalProfiles(): void {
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
      const cur: string | undefined =
        AppStorage.get<string>(TERMINAL_PROFILES_KEY);
      p.putSync(KEY, cur === undefined ? '' : cur);
      await p.flush();
    } catch (e) {
      hilog.warn(0x0000, TAG, 'terminal profiles save failed');
    }
  };
  writeAll();
}
