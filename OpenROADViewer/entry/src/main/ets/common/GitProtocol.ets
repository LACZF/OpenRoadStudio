import { util } from '@kit.ArkTS';
import orpty from 'liborpty.so';
import { ensureTermAssets } from './TermAssets';
import { EntryKind } from './HostProtocol';
import { listDir, LocalEntry } from './LocalFs';

const DIFF_CAP: number = 60000;

export class GitCommit {
  hash: string = '';
  parent: string = '';
  time: number = 0;
  author: string = '';
  subject: string = '';
  refs: string = '';

  short(): string {
    return this.hash.substring(0, 8);
  }
}

export class GitFileChange {
  status: string = '';
  path: string = '';
}

export class GitDiff {
  patch: string = '';
  truncated: boolean = false;
}

export class GitDetail {
  body: string = '';
  files: GitFileChange[] = [];
}

export class GitChange {
  x: string = '.';
  y: string = '.';
  path: string = '';
  origPath: string = '';

  isUntracked(): boolean {
    return this.x === '?';
  }

  isStaged(): boolean {
    return this.x !== '.' && this.x !== '?' && this.x !== '!';
  }

  hasWorktree(): boolean {
    if (this.isUntracked()) {
      return true;
    }
    return this.y !== '.' && this.y !== '!';
  }

  statusChar(): string {
    if (this.isUntracked()) {
      return 'U';
    }
    if (this.x !== '.' && this.x !== '?' && this.x !== '!') {
      return this.x;
    }
    return this.y === '.' ? '?' : this.y;
  }
}

export class GitStatusInfo {
  toplevel: string = '';
  branch: string = '';
  ahead: number = 0;
  behind: number = 0;
  changes: GitChange[] = [];
}

class GitRunResult {
  code: number = 0;
  out: string = '';
  err: string = '';
}

const DECODER: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });

function decode(bytes: Uint8Array): string {
  if (bytes.byteLength === 0) {
    return '';
  }
  return DECODER.decodeToString(bytes);
}

function termHome(): string {
  const home: string | undefined = AppStorage.get<string>('shellHome');
  return home !== undefined && home.length > 0 ? home : '/storage/Users/currentUser';
}

let binCache: string = '';

async function binRoot(): Promise<string> {
  if (binCache.length > 0) {
    return binCache;
  }
  const root: string = await ensureTermAssets();
  if (root.length === 0) {
    throw new Error('bundled git runtime is unavailable');
  }
  binCache = root;
  return root;
}

async function runArgs(repo: string, args: string[], allow: number[]): Promise<GitRunResult> {
  const bin: string = await binRoot();
  const buf: ArrayBuffer | null = orpty.run(repo, args.join('\n'), bin, termHome(), 20000);
  if (buf === null) {
    throw new Error('cannot start bundled git');
  }
  const dv: DataView = new DataView(buf);
  const result: GitRunResult = new GitRunResult();
  result.code = dv.getInt32(0, true);
  const outLen: number = dv.getUint32(4, true);
  const errLen: number = dv.getUint32(8, true);
  result.out = decode(new Uint8Array(buf, 12, outLen));
  result.err = decode(new Uint8Array(buf, 12 + outLen, errLen));
  if (allow.indexOf(result.code) < 0) {
    const msg: string = result.err.trim();
    throw new Error(msg.length > 0 ? msg : 'git exited with code ' + result.code.toString());
  }
  return result;
}

async function git(repo: string, args: string[]): Promise<string> {
  return (await runArgs(repo, args, [0])).out;
}

function parseStatus(raw: string): GitStatusInfo {
  const info: GitStatusInfo = new GitStatusInfo();
  const tokens: string[] = raw.split('\u0000');
  let i: number = 0;
  while (i < tokens.length) {
    const tok: string = tokens[i];
    i += 1;
    if (tok.length === 0) {
      continue;
    }
    if (tok.startsWith('# branch.head ')) {
      info.branch = tok.substring('# branch.head '.length).trim();
      if (info.branch === '(detached)') {
        info.branch = 'detached HEAD';
      }
      continue;
    }
    if (tok.startsWith('# branch.ab ')) {
      const parts: string[] = tok.substring('# branch.ab '.length).split(' ');
      for (const p of parts) {
        if (p.startsWith('+')) {
          info.ahead = Number.parseInt(p.substring(1), 10);
        } else if (p.startsWith('-')) {
          info.behind = Number.parseInt(p.substring(1), 10);
        }
      }
      continue;
    }
    if (tok.startsWith('# ')) {
      continue;
    }
    if (tok.startsWith('? ')) {
      const c: GitChange = new GitChange();
      c.x = '?';
      c.y = '?';
      c.path = tok.substring(2);
      info.changes.push(c);
      continue;
    }
    if (tok.startsWith('1 ') || tok.startsWith('u ')) {
      const fields: string[] = tok.split(' ');
      if (fields.length >= 9) {
        const xy: string = fields[1];
        const c: GitChange = new GitChange();
        c.x = xy.length > 0 ? xy.charAt(0) : '.';
        c.y = xy.length > 1 ? xy.charAt(1) : '.';
        c.path = fields.slice(8).join(' ');
        info.changes.push(c);
      }
      continue;
    }
    if (tok.startsWith('2 ')) {
      const fields: string[] = tok.split(' ');
      if (fields.length >= 10) {
        const xy: string = fields[1];
        const c: GitChange = new GitChange();
        c.x = xy.length > 0 ? xy.charAt(0) : '.';
        c.y = xy.length > 1 ? xy.charAt(1) : '.';
        c.path = fields.slice(9).join(' ');
        if (i < tokens.length) {
          c.origPath = tokens[i];
          i += 1;
        }
        info.changes.push(c);
      }
      continue;
    }
  }
  return info;
}


const SCAN_SKIP_DIRS: string[] = [
  '.git', 'node_modules', 'oh_modules', 'build', '.hvigor', '.deveco', '.bitfun',
  '.harmonybrew', '.ccache', '__pycache__', 'target', 'out', 'obj', '.idea', '.cache'
];
const SCAN_MAX_DEPTH: number = 8;
const SCAN_MAX_DIRS: number = 4000;
const SCAN_MAX_REPOS: number = 64;

class ScanTask {
  path: string = '';
  depth: number = 0;

  constructor(path: string, depth: number) {
    this.path = path;
    this.depth = depth;
  }
}

function scanSkipDir(name: string): boolean {
  for (const s of SCAN_SKIP_DIRS) {
    if (name === s) {
      return true;
    }
  }
  return false;
}

// Breadth-first walk of the opened folder.  Any directory carrying a .git
// entry (a normal clone, a worktree, or a submodule pointer file) is a
// repository root; nested repositories inside it are still visited.
export function scanGitRoots(root: string): string[] {
  const found: string[] = [];
  if (root.length === 0) {
    return found;
  }
  const queue: ScanTask[] = [new ScanTask(root, 0)];
  let head: number = 0;
  let visited: number = 0;
  while (head < queue.length && visited < SCAN_MAX_DIRS && found.length < SCAN_MAX_REPOS) {
    const task: ScanTask = queue[head];
    head += 1;
    visited += 1;
    let entries: LocalEntry[] = [];
    try {
      entries = listDir(task.path);
    } catch (e) {
      continue;
    }
    let isRepo: boolean = false;
    for (const entry of entries) {
      if (entry.name === '.git') {
        isRepo = true;
      }
    }
    if (isRepo) {
      found.push(task.path);
      if (found.length >= SCAN_MAX_REPOS) {
        break;
      }
    }
    if (task.depth >= SCAN_MAX_DEPTH) {
      continue;
    }
    for (const entry of entries) {
      if (entry.kind !== EntryKind.DIR || scanSkipDir(entry.name)) {
        continue;
      }
      const path: string = task.path.endsWith('/')
        ? task.path + entry.name : task.path + '/' + entry.name;
      queue.push(new ScanTask(path, task.depth + 1));
    }
  }
  return found;
}

export class GitApi {
  static readonly WORKTREE: string = '__worktree';
  static readonly INDEX: string = '__index';
  static readonly UNTRACKED: string = '__untracked';

  static async log(repo: string, skip: number, limit: number, rev: string = ''): Promise<GitCommit[]> {
    const args: string[] = [
      '--no-pager', 'log', '--date=unix',
      '--format=%H%x1f%P%x1f%at%x1f%an%x1f%D%x1f%s%x1e',
      '--skip', skip.toString(), '-n', limit.toString()
    ];
    if (rev.length > 0) {
      args.push(rev);
    }
    args.push('--');
    const raw: string = await git(repo, args);
    const out: GitCommit[] = [];
    for (const rec of raw.split('\u001e')) {
      const trimmed: string = rec.replace(/^\n+|\n+$/g, '');
      if (trimmed.length === 0) {
        continue;
      }
      const fields: string[] = trimmed.split('\u001f');
      if (fields.length < 6) {
        continue;
      }
      const c: GitCommit = new GitCommit();
      c.hash = fields[0];
      const parents: string[] = fields[1].split(' ').filter((p: string) => p.length > 0);
      c.parent = parents.length > 0 ? parents[0] : '';
      const t: number = Number.parseInt(fields[2], 10);
      c.time = Number.isNaN(t) ? 0 : t;
      c.author = fields[3];
      c.refs = fields[4];
      c.subject = fields[5];
      out.push(c);
    }
    return out;
  }

  static async diff(repo: string, hash: string, path: string): Promise<GitDiff> {
    const raw: string = await git(repo, [
      '--no-pager', 'show', '--no-color', '--no-ext-diff', '--format=', '-U3',
      hash, '--', path
    ]);
    const d: GitDiff = new GitDiff();
    if (raw.length > DIFF_CAP) {
      d.patch = raw.substring(0, DIFF_CAP);
      d.truncated = true;
    } else {
      d.patch = raw;
    }
    return d;
  }

  static async diffWorking(repo: string, path: string, staged: boolean): Promise<GitDiff> {
    const args: string[] = ['--no-pager', 'diff', '--no-color'];
    if (staged) {
      args.push('--cached');
    }
    args.push('--', path);
    const raw: string = await git(repo, args);
    const d: GitDiff = new GitDiff();
    if (raw.length > DIFF_CAP) {
      d.patch = raw.substring(0, DIFF_CAP);
      d.truncated = true;
    } else {
      d.patch = raw;
    }
    return d;
  }

  static async diffUntracked(repo: string, path: string): Promise<GitDiff> {
    const res: GitRunResult = await runArgs(repo,
      ['--no-pager', 'diff', '--no-color', '--no-index', '--', '/dev/null', path], [0, 1]);
    const d: GitDiff = new GitDiff();
    if (res.out.length > DIFF_CAP) {
      d.patch = res.out.substring(0, DIFF_CAP);
      d.truncated = true;
    } else {
      d.patch = res.out;
    }
    return d;
  }

  static async detail(repo: string, hash: string): Promise<GitDetail> {
    const body: string = await git(repo, ['--no-pager', 'show', '-s', '--format=%B', hash]);
    const names: string = await git(repo,
      ['--no-pager', 'show', '--name-status', '--format=', '-z', hash]);
    const d: GitDetail = new GitDetail();
    d.body = body.trim();
    const tokens: string[] = names.split('\u0000');
    let i: number = 0;
    while (i < tokens.length) {
      const status: string = tokens[i];
      i += 1;
      if (status.length === 0) {
        continue;
      }
      const first: string = status.charAt(0);
      if (first === 'R' || first === 'C') {
        i += 1;
        if (i < tokens.length) {
          const f: GitFileChange = new GitFileChange();
          f.status = first;
          f.path = tokens[i];
          i += 1;
          d.files.push(f);
        }
      } else if (i < tokens.length) {
        const f: GitFileChange = new GitFileChange();
        f.status = first;
        f.path = tokens[i];
        i += 1;
        d.files.push(f);
      }
    }
    return d;
  }

  static async statusProject(root: string): Promise<GitStatusInfo> {
    const topRaw: string = await git(root, ['rev-parse', '--show-toplevel']);
    const top: string = topRaw.trim();
    const raw: string = await git(top, [
      '--no-pager', 'status', '--porcelain=v2', '--branch', '-z', '--untracked-files=all'
    ]);
    const info: GitStatusInfo = parseStatus(raw);
    info.toplevel = top;
    return info;
  }

  static async showFile(repo: string, rev: string, path: string): Promise<string> {
    try {
      return await git(repo, ['--no-pager', 'show', rev + ':' + path]);
    } catch (e) {
      return '';
    }
  }

  static async showIndexFile(repo: string, path: string): Promise<string> {
    try {
      return await git(repo, ['--no-pager', 'show', ':' + path]);
    } catch (e) {
      return '';
    }
  }

  static async parentOf(repo: string, hash: string): Promise<string> {
    try {
      const out: string = await git(repo, ['--no-pager', 'show', '-s', '--format=%P', hash]);
      const parts: string[] = out.trim().split(' ').filter((p: string) => p.length > 0);
      return parts.length > 0 ? parts[0] : '';
    } catch (e) {
      return '';
    }
  }

  static async init(repo: string): Promise<void> {
    await git(repo, ['init', '-q']);
  }

  static async stage(repo: string, path: string): Promise<void> {
    await git(repo, ['add', '--', path]);
  }

  static async stageAll(repo: string): Promise<void> {
    await git(repo, ['add', '-A']);
  }

  static async unstage(repo: string, path: string): Promise<void> {
    try {
      await git(repo, ['reset', '-q', 'HEAD', '--', path]);
    } catch (e) {
      await git(repo, ['rm', '--cached', '-q', '--', path]);
    }
  }

  static async unstageAll(repo: string): Promise<void> {
    try {
      await git(repo, ['reset', '-q', 'HEAD']);
    } catch (e) {
      await git(repo, ['rm', '--cached', '-r', '-q', '--', '.']);
    }
  }

  static async discard(repo: string, path: string, untracked: boolean): Promise<void> {
    if (untracked) {
      await git(repo, ['clean', '-f', '--', path]);
    } else {
      await git(repo, ['checkout', '--', path]);
    }
  }

  static async commit(repo: string, message: string): Promise<void> {
    await git(repo, ['commit', '-m', message]);
  }
}

export function gitErrorText(e: Object): string {
  const err: Error = e as Error;
  const msg: string | undefined = err.message;
  if (msg !== undefined && msg.length > 0) {
    return msg;
  }
  const s: string = e.toString();
  return s.length > 0 ? s : 'git request failed';
}
