import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'ORStudio';
const STORE: string = 'orfs_history';
const KEY_ENTRIES: string = 'entries';
const KEY_SESSION: string = 'session';
const KEY_HOME: string = 'home';
const KEY_SEARCH: string = 'search';
const KEY_SCM_HIDDEN: string = 'scmHidden';
// A workbench keeps the last few places at hand; more than this is a list
// nobody scrolls, and it is rewritten on every open.
const LIMIT: number = 50;
const SEARCH_LIMIT: number = 30;

export class HistKind {
  static readonly FILE: number = 0;
  static readonly DIR: number = 1;
  static readonly REPO: number = 2;
}

export class HistEntry {
  kind: number = HistKind.FILE;
  path: string = '';
  time: number = 0;
}

function parseLines(raw: string): HistEntry[] {
  const out: HistEntry[] = [];
  if (raw.length === 0) {
    return out;
  }
  for (const line of raw.split('\n')) {
    const i: number = line.indexOf('|');
    const j: number = i < 0 ? -1 : line.indexOf('|', i + 1);
    if (i <= 0 || j < 0) {
      continue;
    }
    const e: HistEntry = new HistEntry();
    e.kind = Number.parseInt(line.substring(0, i), 10);
    e.time = Number.parseInt(line.substring(i + 1, j), 10);
    e.path = line.substring(j + 1);
    if (e.path.length > 0 && !Number.isNaN(e.kind) && !Number.isNaN(e.time)) {
      out.push(e);
    }
  }
  return out;
}

function serialize(entries: HistEntry[]): string {
  const lines: string[] = [];
  for (const e of entries) {
    lines.push(e.kind.toString() + '|' + e.time.toString() + '|' + e.path);
  }
  return lines.join('\n');
}

// Recent files, directories and repositories, plus the tab set of the last
// session.  Everything is one small string in preferences: no database, no
// file handles, and the write is debounced so opening ten files costs one
// flush.
export class HistoryStore {
  private static shared: HistoryStore | undefined = undefined;

  private prefs: preferences.Preferences | undefined = undefined;
  private entries: HistEntry[] = [];
  private session: string = '';
  private home: string = '';
  private searches: string[] = [];
  private scmHidden: string = '';
  private timer: number = -1;
  private started: boolean = false;

  static instance(): HistoryStore {
    if (HistoryStore.shared === undefined) {
      HistoryStore.shared = new HistoryStore();
    }
    return HistoryStore.shared;
  }

  async init(): Promise<void> {
    if (this.started) {
      return;
    }
    const ctx: common.Context | undefined = AppStorage.get<common.Context>('abilityContext');
    if (ctx === undefined) {
      hilog.warn(0x0000, TAG, 'history: no ability context yet');
      return;
    }
    this.started = true;
    try {
      this.prefs = await preferences.getPreferences(ctx, STORE);
      const raw: preferences.ValueType = this.prefs.getSync(KEY_ENTRIES, '');
      if (typeof raw === 'string') {
        this.entries = parseLines(raw);
      }
      const s: preferences.ValueType = this.prefs.getSync(KEY_SESSION, '');
      if (typeof s === 'string') {
        this.session = s;
      }
      const h: preferences.ValueType = this.prefs.getSync(KEY_HOME, '');
      if (typeof h === 'string') {
        this.home = h;
      }
      const hraw: preferences.ValueType = this.prefs.getSync(KEY_SCM_HIDDEN, '');
      if (typeof hraw === 'string') {
        this.scmHidden = hraw;
      }
      const sraw: preferences.ValueType = this.prefs.getSync(KEY_SEARCH, '');
      if (typeof sraw === 'string' && sraw.length > 0) {
        for (const line of sraw.split('\n')) {
          const q: string = line.trim();
          if (q.length > 0) {
            this.searches.push(q);
          }
        }
      }
      hilog.info(0x0000, TAG, 'history: %{public}d entries', this.entries.length);
    } catch (e) {
      hilog.warn(0x0000, TAG, 'history: preferences unavailable');
    }
  }

  scmHiddenRepos(): string[] {
    const out: string[] = [];
    if (this.scmHidden.length === 0) {
      return out;
    }
    for (const line of this.scmHidden.split('\n')) {
      const p: string = line.trim();
      if (p.length > 0) {
        out.push(p);
      }
    }
    return out;
  }

  setScmHiddenRepos(paths: string[]): void {
    this.scmHidden = paths.join('\n');
    this.flush().then(() => {}).catch(() => {});
  }

  list(kind: number): HistEntry[] {
    const out: HistEntry[] = [];
    for (const e of this.entries) {
      if (e.kind === kind) {
        out.push(e);
      }
    }
    return out;
  }

  record(kind: number, path: string): void {
    if (path.length === 0) {
      return;
    }
    const now: number = Date.now();
    const kept: HistEntry[] = [];
    for (const e of this.entries) {
      if (e.path !== path || e.kind !== kind) {
        kept.push(e);
      }
    }
    const first: HistEntry = new HistEntry();
    first.kind = kind;
    first.path = path;
    first.time = now;
    kept.unshift(first);
    while (kept.length > LIMIT) {
      kept.pop();
    }
    this.entries = kept;
    this.schedule();
  }

  lastSession(): string {
    return this.session;
  }

  homeUri(): string {
    return this.home;
  }

  searchQueries(): string[] {
    return this.searches;
  }

  recordSearch(query: string): void {
    const q: string = query.trim();
    if (q.length === 0) {
      return;
    }
    const kept: string[] = [];
    for (const item of this.searches) {
      if (item !== q) {
        kept.push(item);
      }
    }
    kept.unshift(q);
    while (kept.length > SEARCH_LIMIT) {
      kept.pop();
    }
    this.searches = kept;
    this.schedule();
  }

  clear(): void {
    this.entries = [];
    this.session = '';
    this.schedule();
  }

  setHomeUri(uri: string): void {
    this.home = uri;
    this.schedule();
  }

  setLastSession(json: string): void {
    this.session = json;
    this.schedule();
  }

  private schedule(): void {
    if (this.timer >= 0) {
      return;
    }
    this.timer = setTimeout(() => {
      this.timer = -1;
      this.flush().then(() => {}).catch(() => {});
    }, 1000);
  }

  async flush(): Promise<void> {
    const p: preferences.Preferences | undefined = this.prefs;
    if (p === undefined) {
      return;
    }
    try {
      p.putSync(KEY_ENTRIES, serialize(this.entries));
      p.putSync(KEY_SESSION, this.session);
      p.putSync(KEY_HOME, this.home);
      p.putSync(KEY_SEARCH, this.searches.join('\n'));
      p.putSync(KEY_SCM_HIDDEN, this.scmHidden);
      await p.flush();
    } catch (e) {
      hilog.warn(0x0000, TAG, 'history: flush failed');
    }
  }
}
