import { util } from '@kit.ArkTS';
import { EntryKind } from './HostProtocol';
import { encodeUtf8 } from './HostProtocol';
import { listDir, LocalEntry, readFile, LocalRead, writeFile } from './LocalFs';

const MAX_FILES: number = 5000;
const MAX_DEPTH: number = 10;
const MAX_BYTES: number = 2 * 1024 * 1024;
const MAX_HITS: number = 500;

class DirTask {
  path: string = '';
  depth: number = 0;

  constructor(path: string, depth: number) {
    this.path = path;
    this.depth = depth;
  }
}

export class SearchHit {
  path: string = '';
  line: number = 0;
  text: string = '';
}

export class SearchOptions {
  query: string = '';
  mode: string = 'content'; // 'content' or 'files'
  caseSensitive: boolean = false;
  wholeWord: boolean = false;
  regex: boolean = false;
  preserveCase: boolean = false;
  include: string = '';
  exclude: string = '';
  subdir: string = '';
}

export class SearchResult {
  hits: SearchHit[] = [];
  error: string = '';
  filesScanned: number = 0;
}

export class ReplaceResult {
  replacements: number = 0;
  files: number = 0;
  error: string = '';
}

const SKIP_DIRS: string[] = [
  '.git', 'node_modules', 'oh_modules', 'build', '.hvigor', '.deveco', '.bitfun',
  '.harmonybrew', '.ccache', '__pycache__', 'target', 'out', 'obj', '.idea'
];

function skipDir(name: string): boolean {
  for (const s of SKIP_DIRS) {
    if (name === s) {
      return true;
    }
  }
  return false;
}

function binaryLike(text: string): boolean {
  const n: number = Math.min(text.length, 4096);
  for (let i: number = 0; i < n; i++) {
    if (text.charCodeAt(i) === 0) {
      return true;
    }
  }
  return false;
}

function preview(line: string): string {
  const t: string = line.trim();
  return t.length > 180 ? t.substring(0, 180) + '...' : t;
}

function escapeRegExp(s: string): string {
  let out: string = '';
  for (let i: number = 0; i < s.length; i++) {
    const c: string = s.charAt(i);
    const special: string = '\\^$.*+?()[]{}|';
    if (special.indexOf(c) >= 0) {
      out += '\\';
    }
    out += c;
  }
  return out;
}

function compile(opts: SearchOptions): RegExp | null {
  if (opts.query.length === 0) {
    return null;
  }
  let source: string = opts.regex ? opts.query : escapeRegExp(opts.query);
  if (opts.wholeWord) {
    source = '\\b(?:' + source + ')\\b';
  }
  const flags: string = 'g' + (opts.caseSensitive ? '' : 'i');
  try {
    return new RegExp(source, flags);
  } catch (e) {
    return null;
  }
}

export class HighlightSegment {
  text: string = '';
  hit: boolean = false;
}

export function highlightLine(text: string, opts: SearchOptions): HighlightSegment[] {
  const out: HighlightSegment[] = [];
  const re: RegExp | null = compile(opts);
  if (re === null || text.length === 0) {
    if (text.length > 0) {
      const seg: HighlightSegment = new HighlightSegment();
      seg.text = text;
      out.push(seg);
    }
    return out;
  }
  re.lastIndex = 0;
  let last: number = 0;
  let guard: number = 0;
  let m: RegExpExecArray | null = re.exec(text);
  while (m !== null && guard < 200) {
    guard += 1;
    if (m[0].length === 0) {
      re.lastIndex = m.index + 1;
      m = re.exec(text);
      continue;
    }
    if (m.index > last) {
      const before: HighlightSegment = new HighlightSegment();
      before.text = text.substring(last, m.index);
      out.push(before);
    }
    const hit: HighlightSegment = new HighlightSegment();
    hit.text = m[0];
    hit.hit = true;
    out.push(hit);
    last = m.index + m[0].length;
    m = re.exec(text);
  }
  if (last < text.length) {
    const tail: HighlightSegment = new HighlightSegment();
    tail.text = text.substring(last);
    out.push(tail);
  }
  if (out.length === 0) {
    const plain: HighlightSegment = new HighlightSegment();
    plain.text = text;
    out.push(plain);
  }
  return out;
}

export class QuickFile {
  path: string = '';
  rel: string = '';
  name: string = '';
  dir: string = '';
  score: number = 0;
}

function relToRoot(root: string, path: string): string {
  if (root.length > 0 && path.startsWith(root)) {
    let rel: string = path.substring(root.length);
    while (rel.startsWith('/')) {
      rel = rel.substring(1);
    }
    return rel;
  }
  return path;
}

export function listAllFiles(root: string, limit: number): string[] {
  const out: string[] = [];
  if (root.length === 0) {
    return out;
  }
  const queue: DirTask[] = [new DirTask(root, 0)];
  let head: number = 0;
  while (head < queue.length && out.length < limit) {
    const task: DirTask = queue[head];
    head += 1;
    let entries: LocalEntry[] = [];
    try {
      entries = listDir(task.path);
    } catch (e) {
      continue;
    }
    for (const entry of entries) {
      if (out.length >= limit) {
        break;
      }
      const path: string = task.path.endsWith('/')
        ? task.path + entry.name : task.path + '/' + entry.name;
      if (entry.kind === EntryKind.DIR) {
        if (task.depth < MAX_DEPTH && !skipDir(entry.name) && !entry.name.startsWith('.')) {
          queue.push(new DirTask(path, task.depth + 1));
        }
        continue;
      }
      out.push(path);
    }
  }
  return out;
}

function fuzzyScore(rel: string, query: string): number {
  if (query.length === 0) {
    return 0;
  }
  const lowRel: string = rel.toLowerCase();
  const lowQ: string = query.toLowerCase();
  let qi: number = 0;
  let prev: number = -2;
  let score: number = 0;
  for (let i: number = 0; i < lowRel.length && qi < lowQ.length; i++) {
    if (lowRel.charAt(i) === lowQ.charAt(qi)) {
      let add: number = 1;
      if (i === prev + 1) {
        add += 6;
      }
      if (i === 0) {
        add += 5;
      } else {
        const pc: string = lowRel.charAt(i - 1);
        if (pc === '/' || pc === '_' || pc === '-' || pc === '.') {
          add += 5;
        }
      }
      score += add;
      prev = i;
      qi += 1;
    }
  }
  if (qi < lowQ.length) {
    return -1;
  }
  const base: string = baseName(lowRel);
  if (base === lowQ) {
    score += 100;
  } else if (base.startsWith(lowQ)) {
    score += 40;
  } else if (base.indexOf(lowQ) >= 0) {
    score += 25;
  }
  score -= rel.length * 0.02;
  return score;
}

export function rankFiles(files: string[], root: string, query: string, limit: number): QuickFile[] {
  const out: QuickFile[] = [];
  for (const full of files) {
    const rel: string = relToRoot(root, full);
    const score: number = fuzzyScore(rel, query);
    if (score < 0) {
      continue;
    }
    const q: QuickFile = new QuickFile();
    q.path = full;
    q.rel = rel;
    const slash: number = rel.lastIndexOf('/');
    q.name = slash >= 0 ? rel.substring(slash + 1) : rel;
    q.dir = slash > 0 ? rel.substring(0, slash) : '';
    q.score = score;
    out.push(q);
  }
  out.sort((a: QuickFile, b: QuickFile): number => {
    if (b.score !== a.score) {
      return b.score - a.score;
    }
    if (a.rel.length !== b.rel.length) {
      return a.rel.length - b.rel.length;
    }
    if (a.rel < b.rel) {
      return -1;
    }
    return a.rel > b.rel ? 1 : 0;
  });
  return out.slice(0, limit);
}

function splitPatterns(s: string): string[] {
  const out: string[] = [];
  const parts: string[] = s.split(',');
  for (const p of parts) {
    const t: string = p.trim();
    if (t.length > 0) {
      out.push(t);
    }
  }
  return out;
}

function globMatch(pattern: string, text: string): boolean {
  let re: string = '';
  for (let i: number = 0; i < pattern.length; i++) {
    const c: string = pattern.charAt(i);
    if (c === '*') {
      if (i + 1 < pattern.length && pattern.charAt(i + 1) === '*') {
        re += '.*';
        i += 1;
      } else {
        re += '[^/]*';
      }
    } else if (c === '?') {
      re += '[^/]';
    } else if ('\\^$.*+?()[]{}|'.indexOf(c) >= 0) {
      re += '\\' + c;
    } else {
      re += c;
    }
  }
  try {
    return new RegExp('^' + re + '$').test(text);
  } catch (e) {
    return false;
  }
}

function baseName(path: string): string {
  const at: number = path.lastIndexOf('/');
  return at >= 0 ? path.substring(at + 1) : path;
}

function matchesOne(rel: string, pattern: string): boolean {
  let pat: string = pattern;
  if (pat.endsWith('/')) {
    pat += '**';
  }
  if (pat.indexOf('/') < 0) {
    return globMatch(pat, baseName(rel)) || globMatch(pat + '/**', rel);
  }
  return globMatch(pat, rel) || globMatch(pat + '/**', rel);
}

function allowed(rel: string, opts: SearchOptions): boolean {
  const inc: string[] = splitPatterns(opts.include);
  let positive: boolean = false;
  let matched: boolean = false;
  for (const raw of inc) {
    if (raw.startsWith('!')) {
      const pat: string = raw.substring(1).trim();
      if (pat.length > 0 && matchesOne(rel, pat)) {
        return false;
      }
    } else {
      positive = true;
      if (matchesOne(rel, raw)) {
        matched = true;
      }
    }
  }
  if (positive && !matched) {
    return false;
  }
  for (const raw of splitPatterns(opts.exclude)) {
    if (matchesOne(rel, raw)) {
      return false;
    }
  }
  return true;
}

function startRoot(root: string, opts: SearchOptions): string {
  let base: string = root;
  if (base.endsWith('/')) {
    base = base.substring(0, base.length - 1);
  }
  const sub: string = opts.subdir.trim();
  if (sub.length === 0) {
    return base;
  }
  let clean: string = sub;
  while (clean.startsWith('/')) {
    clean = clean.substring(1);
  }
  while (clean.endsWith('/')) {
    clean = clean.substring(0, clean.length - 1);
  }
  return clean.length > 0 ? base + '/' + clean : base;
}

function relativeTo(root: string, path: string): string {
  const base: string = root.endsWith('/') ? root : root + '/';
  return path.startsWith(base) ? path.substring(base.length) : path;
}

// A bounded text/file-name search over the explorer root.  Supports regex,
// case, whole-word, text vs file-name mode and include/exclude globs, and
// limits the walk so a home-directory search cannot bury the UI.
export function searchTree(root: string, opts: SearchOptions,
  onProgress: (dir: string) => void): SearchResult {
  const res: SearchResult = new SearchResult();
  if (root.length === 0 || opts.query.length === 0) {
    return res;
  }
  const re: RegExp | null = compile(opts);
  if (re === null) {
    res.error = 'Invalid regular expression';
    return res;
  }
  const searchRoot: string = startRoot(root, opts);
  const queue: DirTask[] = [new DirTask(searchRoot, 0)];
  let head: number = 0;
  let files: number = 0;
  while (head < queue.length && files < MAX_FILES && res.hits.length < MAX_HITS) {
    const task: DirTask = queue[head];
    head += 1;
    onProgress(task.path);
    let entries: LocalEntry[] = [];
    try {
      entries = listDir(task.path);
    } catch (e) {
      continue;
    }
    for (const entry of entries) {
      const path: string = task.path.endsWith('/')
        ? task.path + entry.name : task.path + '/' + entry.name;
      if (entry.kind === EntryKind.DIR) {
        if (task.depth < MAX_DEPTH && !skipDir(entry.name) && !entry.name.startsWith('.')) {
          queue.push(new DirTask(path, task.depth + 1));
        }
        continue;
      }
      if (files >= MAX_FILES || res.hits.length >= MAX_HITS) {
        break;
      }
      const rel: string = relativeTo(root, path);
      if (!allowed(rel, opts)) {
        continue;
      }
      files += 1;
      res.filesScanned = files;
      if (opts.mode === 'files') {
        re.lastIndex = 0;
        if (re.test(entry.name) || re.test(rel)) {
          const hit: SearchHit = new SearchHit();
          hit.path = path;
          hit.line = 0;
          hit.text = rel;
          res.hits.push(hit);
        }
        continue;
      }
      let r: LocalRead;
      try {
        r = readFile(path, MAX_BYTES);
      } catch (e) {
        continue;
      }
      let text: string = '';
      try {
        text = util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(r.data);
      } catch (e) {
        continue;
      }
      if (binaryLike(text)) {
        continue;
      }
      const lines: string[] = text.split('\n');
      let perFile: number = 0;
      for (let i: number = 0; i < lines.length; i++) {
        re.lastIndex = 0;
        if (re.test(lines[i])) {
          const hit: SearchHit = new SearchHit();
          hit.path = path;
          hit.line = i + 1;
          hit.text = preview(lines[i]);
          res.hits.push(hit);
          perFile += 1;
          if (perFile >= 20 || res.hits.length >= MAX_HITS) {
            break;
          }
        }
      }
    }
  }
  return res;
}

function yieldUi(): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(() => {
      resolve();
    }, 0);
  });
}

// Chunked variant of searchTree that yields to the UI thread periodically so
// toggling options never freezes the page.  isCancelled lets a newer search
// abort an in-flight walk.
export async function searchTreeAsync(root: string, opts: SearchOptions,
  isCancelled: () => boolean, onProgress: (dir: string) => void): Promise<SearchResult> {
  const res: SearchResult = new SearchResult();
  if (root.length === 0 || opts.query.length === 0) {
    return res;
  }
  const re: RegExp | null = compile(opts);
  if (re === null) {
    res.error = 'Invalid regular expression';
    return res;
  }
  const searchRoot: string = startRoot(root, opts);
  const queue: DirTask[] = [new DirTask(searchRoot, 0)];
  let head: number = 0;
  let files: number = 0;
  let lastYield: number = Date.now();
  while (head < queue.length && files < MAX_FILES && res.hits.length < MAX_HITS) {
    if (isCancelled()) {
      return res;
    }
    const task: DirTask = queue[head];
    head += 1;
    onProgress(task.path);
    let entries: LocalEntry[] = [];
    try {
      entries = listDir(task.path);
    } catch (e) {
      continue;
    }
    for (const entry of entries) {
      if (isCancelled()) {
        return res;
      }
      const path: string = task.path.endsWith('/')
        ? task.path + entry.name : task.path + '/' + entry.name;
      if (entry.kind === EntryKind.DIR) {
        if (task.depth < MAX_DEPTH && !skipDir(entry.name) && !entry.name.startsWith('.')) {
          queue.push(new DirTask(path, task.depth + 1));
        }
        continue;
      }
      if (files >= MAX_FILES || res.hits.length >= MAX_HITS) {
        break;
      }
      const rel: string = relativeTo(root, path);
      if (!allowed(rel, opts)) {
        continue;
      }
      files += 1;
      res.filesScanned = files;
      if (opts.mode === 'files') {
        re.lastIndex = 0;
        if (re.test(entry.name) || re.test(rel)) {
          const hit: SearchHit = new SearchHit();
          hit.path = path;
          hit.line = 0;
          hit.text = rel;
          res.hits.push(hit);
        }
      } else {
        let r: LocalRead;
        try {
          r = readFile(path, MAX_BYTES);
        } catch (e) {
          continue;
        }
        let text: string = '';
        try {
          text = util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(r.data);
        } catch (e) {
          continue;
        }
        if (!binaryLike(text)) {
          if (!opts.regex) {
            const needle: string = opts.caseSensitive ? opts.query : opts.query.toLowerCase();
            const hay: string = opts.caseSensitive ? text : text.toLowerCase();
            if (hay.indexOf(needle) < 0) {
              if (Date.now() - lastYield >= 20) {
                await yieldUi();
                lastYield = Date.now();
                if (isCancelled()) {
                  return res;
                }
              }
              continue;
            }
          }
          const lines: string[] = text.split('\n');
          let perFile: number = 0;
          for (let i: number = 0; i < lines.length; i++) {
            re.lastIndex = 0;
            if (re.test(lines[i])) {
              const hit: SearchHit = new SearchHit();
              hit.path = path;
              hit.line = i + 1;
              hit.text = preview(lines[i]);
              res.hits.push(hit);
              perFile += 1;
              if (perFile >= 20 || res.hits.length >= MAX_HITS) {
                break;
              }
            }
          }
        }
      }
      if (Date.now() - lastYield >= 20) {
        await yieldUi();
        lastYield = Date.now();
        if (isCancelled()) {
          return res;
        }
      }
    }
  }
  return res;
}

function replacementText(replacement: string, regex: boolean): string {
  if (regex) {
    return replacement;
  }
  return replacement.split('$').join('$$');
}

function preserveReplacement(matched: string, replacement: string): string {
  if (matched.length === 0 || replacement.length === 0) {
    return replacement;
  }
  const upper: string = matched.toUpperCase();
  const lower: string = matched.toLowerCase();
  if (matched === upper && matched !== lower) {
    return replacement.toUpperCase();
  }
  if (matched === lower && matched !== upper) {
    return replacement.toLowerCase();
  }
  if (matched.length > 1 && matched.charAt(0) === upper.charAt(0)
      && matched.substring(1) === lower.substring(1)) {
    return replacement.charAt(0).toUpperCase() + replacement.substring(1).toLowerCase();
  }
  return replacement;
}

// Replace every match under the same filters as searchTree.  Files are
// rewritten in place through LocalFs (atomic write).
export function replaceTree(root: string, opts: SearchOptions,
  replacement: string, onProgress: (dir: string) => void): ReplaceResult {
  const res: ReplaceResult = new ReplaceResult();
  if (root.length === 0 || opts.query.length === 0 || opts.mode === 'files') {
    return res;
  }
  const re: RegExp | null = compile(opts);
  if (re === null) {
    res.error = 'Invalid regular expression';
    return res;
  }
  const rep: string = replacementText(replacement, opts.regex);
  const searchRoot: string = startRoot(root, opts);
  const queue: DirTask[] = [new DirTask(searchRoot, 0)];
  let head: number = 0;
  let files: number = 0;
  while (head < queue.length && files < MAX_FILES) {
    const task: DirTask = queue[head];
    head += 1;
    onProgress(task.path);
    let entries: LocalEntry[] = [];
    try {
      entries = listDir(task.path);
    } catch (e) {
      continue;
    }
    for (const entry of entries) {
      const path: string = task.path.endsWith('/')
        ? task.path + entry.name : task.path + '/' + entry.name;
      if (entry.kind === EntryKind.DIR) {
        if (task.depth < MAX_DEPTH && !skipDir(entry.name) && !entry.name.startsWith('.')) {
          queue.push(new DirTask(path, task.depth + 1));
        }
        continue;
      }
      if (files >= MAX_FILES) {
        break;
      }
      const rel: string = relativeTo(root, path);
      if (!allowed(rel, opts)) {
        continue;
      }
      files += 1;
      let r: LocalRead;
      try {
        r = readFile(path, MAX_BYTES);
      } catch (e) {
        continue;
      }
      let text: string = '';
      try {
        text = util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(r.data);
      } catch (e) {
        continue;
      }
      if (binaryLike(text)) {
        continue;
      }
      re.lastIndex = 0;
      const found: RegExpMatchArray | null = text.match(re);
      const count: number = found === null ? 0 : found.length;
      let updated: string = text;
      if (count > 0) {
        if (opts.preserveCase) {
          updated = text.replace(re, (m: string): string => preserveReplacement(m, replacement));
        } else {
          updated = text.replace(re, rep);
        }
      }
      if (count > 0 && updated !== text) {
        try {
          writeFile(path, 0, encodeUtf8(updated));
          res.files += 1;
          res.replacements += count;
        } catch (e) {
          // Unwritable file: keep going.
        }
      }
    }
  }
  return res;
}
