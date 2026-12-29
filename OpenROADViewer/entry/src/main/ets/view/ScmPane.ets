import { hilog } from '@kit.PerformanceAnalysisKit';
import { pasteboard } from '@kit.BasicServicesKit';
import {
  GitApi, GitChange, GitStatusInfo, GitRefsInfo, gitErrorText, scanGitRootsAsync
} from '../common/GitProtocol';
import { baseName, localPathOf } from '../common/LocalFs';
import { HistoryStore } from '../common/HistoryStore';

const TAG: string = 'ORStudio';
const C_SIDEBAR: string = '#252526';
const C_BORDER: string = '#2B2B2B';
const C_TEXT: string = '#CCCCCC';
const C_MUTED: string = '#8A8A8A';
const C_HOVER: string = '#2A2D2E';
const C_SELECTED: string = '#37373D';
const C_BLUE: string = '#007ACC';
const C_PRIMARY: string = '#0E639C';
const C_PRIMARY_OFF: string = '#1E4E61';
const C_MENU_HOVER: string = '#094771';

function statusColor(ch: string): string {
  if (ch === 'M' || ch === 'T') {
    return '#E2C08D';
  }
  if (ch === 'A' || ch === 'U' || ch === '?') {
    return '#73C991';
  }
  if (ch === 'D') {
    return '#F14C4C';
  }
  if (ch === 'R' || ch === 'C') {
    return '#4FC1FF';
  }
  if (ch === '!') {
    return '#FF8080';
  }
  return '#C8C8C8';
}


function fileBase(path: string): string {
  const slash: number = path.lastIndexOf('/');
  return slash >= 0 ? path.substring(slash + 1) : path;
}

function fileDir(path: string): string {
  const slash: number = path.lastIndexOf('/');
  return slash > 0 ? path.substring(0, slash) : '';
}

function fileExt(path: string): string {
  const base: string = fileBase(path).toLowerCase();
  const dot: number = base.lastIndexOf('.');
  return dot > 0 ? base.substring(dot + 1) : '';
}

function fileGlyph(path: string): string {
  const ext: string = fileExt(path);
  if (ext === 'html' || ext === 'htm' || ext === 'xml' || ext === 'svg') {
    return '<>';
  }
  if (ext === 'json' || ext === 'json5') {
    return '{}';
  }
  if (ext === 'ts' || ext === 'tsx' || ext === 'ets') {
    return 'TS';
  }
  if (ext === 'js' || ext === 'jsx') {
    return 'JS';
  }
  if (ext === 'py') {
    return 'PY';
  }
  if (ext === 'c' || ext === 'h' || ext === 'cc' || ext === 'cpp' || ext === 'hpp') {
    return 'C';
  }
  if (ext === 'md' || ext === 'markdown') {
    return 'M';
  }
  return '\u2261';
}

function fileGlyphColor(path: string): string {
  const ext: string = fileExt(path);
  if (ext === 'html' || ext === 'htm' || ext === 'xml' || ext === 'svg') {
    return '#E44D26';
  }
  if (ext === 'json' || ext === 'json5') {
    return '#CBCB41';
  }
  if (ext === 'ts' || ext === 'tsx' || ext === 'ets') {
    return '#3178C6';
  }
  if (ext === 'js' || ext === 'jsx') {
    return '#E8C547';
  }
  if (ext === 'py') {
    return '#4B8BBE';
  }
  if (ext === 'md' || ext === 'markdown') {
    return '#4EA1E0';
  }
  return '#C5C5C5';
}

function yieldUi(): Promise<void> {
  return new Promise<void>((resolve: (value: void | PromiseLike<void>) => void) => {
    setTimeout(() => {
      resolve();
    }, 0);
  });
}

class ScmRepo {
  root: string = '';
  rel: string = '';
  branch: string = '';
  oid: string = '';
  upstream: string = '';
  ahead: number = 0;
  behind: number = 0;
  changes: GitChange[] = [];
  loaded: boolean = false;
  problem: string = '';
}

let scmCacheRoot: string = '';
let scmCacheRepos: ScmRepo[] = [];
let scmCacheActive: string = '';

function cloneScmRepo(src: ScmRepo): ScmRepo {
  const m: ScmRepo = new ScmRepo();
  m.root = src.root;
  m.rel = src.rel;
  m.branch = src.branch;
  m.oid = src.oid;
  m.upstream = src.upstream;
  m.ahead = src.ahead;
  m.behind = src.behind;
  m.changes = src.changes.slice();
  m.loaded = src.loaded;
  m.problem = src.problem;
  return m;
}

function cloneScmRepos(list: ScmRepo[]): ScmRepo[] {
  const out: ScmRepo[] = [];
  for (const r of list) {
    out.push(cloneScmRepo(r));
  }
  return out;
}

class ScmTreeNode {
  name: string = '';
  path: string = '';
  isDir: boolean = true;
  count: number = 0;
  change: GitChange = new GitChange();
  children: ScmTreeNode[] = [];
}

class ScmRow {
  isDir: boolean = false;
  path: string = '';
  name: string = '';
  count: number = 0;
  depth: number = 0;
  group: string = '';
  change: GitChange = new GitChange();
}

class RepoTreeRow {
  repo: ScmRepo = new ScmRepo();
  depth: number = 0;
  hasChildren: boolean = false;
}

class CheckoutItem {
  name: string = '';
  kind: string = 'branch';
  target: string = '';
  remote: boolean = false;
  current: boolean = false;
}

@Component
struct ScmInputBox {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop repoRoot: string = '';
  @Prop branch: string = '';
  @Prop initial: string = '';
  @Prop clearRoot: string = '';
  @Prop @Watch('onClearChanged') clearNonce: number = 0;
  @Prop inputEnabled: boolean = true;
  onChange: (root: string, text: string) => void = (root: string, text: string) => {};
  onCommit: (root: string) => void = (root: string) => {};
  onFocusChanged: (root: string, focused: boolean) => void
    = (root: string, focused: boolean) => {};

  @State text: string = '';
  @State focused: boolean = false;

  aboutToAppear(): void {
    this.text = this.initial;
  }

  private onClearChanged(): void {
    if (this.clearRoot === this.repoRoot) {
      this.text = '';
      this.onChange(this.repoRoot, '');
    }
  }

  private lineCount(): number {
    if (this.text.length === 0) {
      return 1;
    }
    const raw: number = this.text.split('\n').length;
    return raw < 1 ? 1 : (raw > 10 ? 10 : raw);
  }

  private boxHeight(): number {
    return 26 + (this.lineCount() - 1) * 18;
  }

  private placeholder(): string {
    if (this.branch.length > 0) {
      return 'Message (Ctrl+Enter to commit on "' + this.branch + '")';
    }
    return 'Message (Ctrl+Enter to commit)';
  }

  build() {
    Row() {
      TextArea({ text: this.text, placeholder: this.placeholder() })
        .id('scm-commit-input-' + this.repoRoot)
        .fontFamily(this.uiFontFamily)
        .fontSize('13vp')
        .fontColor(C_TEXT)
        .placeholderColor('#8C8C8C')
        .backgroundColor('#3C3C3C')
        .width('100%')
        .height(this.boxHeight())
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .borderRadius(4)
        .border({
          width: 1,
          color: this.focused ? C_BLUE : '#3C3C3C'
        })
        .enabled(this.inputEnabled)
        .onChange((value: string) => {
          this.text = value;
          this.onChange(this.repoRoot, value);
        })
        .onFocus(() => {
          this.focused = true;
          this.onFocusChanged(this.repoRoot, true);
        })
        .onBlur(() => {
          this.focused = false;
          this.onFocusChanged(this.repoRoot, false);
        })
    }
    .width('100%')
    .padding({ left: 27, right: 12, top: 5, bottom: 5 })
  }
}

@Component
export struct ScmPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop @Watch('onRootChanged') root: string = '';
  @StorageLink('scmCommitTick') @Watch('onCommitTick') scmCommitTick: number = 0;
  @StorageLink('gitStatusRefreshMs') @Watch('onRefreshMsChanged') gitStatusRefreshMs: number = 3000;
  onOpenDiff: (repo: string, commit: string, file: string, staged: boolean,
               untracked: boolean) => void
    = (repo: string, commit: string, file: string, staged: boolean, untracked: boolean) => {};
  onOpenFile: (path: string) => void = (path: string) => {};
  onReveal: (path: string) => void = (path: string) => {};
  onOpenHistory: (repo: string) => void = (repo: string) => {};
  onState: (repo: string, branch: string, count: number) => void
    = (repo: string, branch: string, count: number) => {};

  @State repos: ScmRepo[] = [];
  @State activeRepoRoot: string = '';
  @State hiddenRepos: string[] = [];
  @State collapsedRepos: string[] = [];
  @State mergeClosed: string[] = [];
  @State stagedClosed: string[] = [];
  @State changesClosed: string[] = [];
  @State collapsedDirs: string[] = [];
  @State collapsedRepoTree: string[] = [];
  @State treeView: boolean = AppStorage.get<boolean>('scmTreeView') === true;
  @State sortKey: string = AppStorage.get<string>('scmSortKey') ?? 'path';
  @State loaded: boolean = false;
  @State scanning: boolean = false;
  @State busy: boolean = false;
  @State problem: string = '';
  @State problemRepo: string = '';
  @State notRepo: boolean = false;
  @State hoverKey: string = '';
  @State selectedKey: string = '';
  @State repoSectionOpen: boolean = true;
  @State allFolded: boolean = false;
  @State changesSectionOpen: boolean = true;
  @State graphOpen: boolean = false;
  @State clearRoot: string = '';
  @State clearNonce: number = 0;
  @State inputFocused: boolean = false;
  @State menuKind: string = '';
  @State menuRepoRoot: string = '';
  @State menuPath: string = '';
  @State menuStaged: boolean = false;
  @State menuDir: boolean = false;
  @State menuGroup: string = '';
  @State menuY: number = 40;
  @State menuHover: string = '';
  @State panelW: number = 280;
  @State panelH: number = 800;
  @State promptOpen: boolean = false;
  @State promptTitle: string = '';
  @State promptValue: string = '';
  @State promptPlaceholder: string = '';
  @State promptKind: string = '';
  @State promptRepoRoot: string = '';
  @State promptExtra: string = '';
  @State checkoutOpenRoot: string = '';
  @State checkoutAnchorKey: string = '';
  @StorageLink('scmCheckoutCloseTick') @Watch('onCheckoutCloseTick') checkoutCloseTick: number = 0;
  @State checkoutRepoRoot: string = '';
  @State checkoutItems: CheckoutItem[] = [];
  @State checkoutFilter: string = '';
  @State checkoutLoading: boolean = false;
  @State checkoutProblem: string = '';

  private reloadGen: number = 0;
  private localRoot: string = '';
  private panelTopY: number = 0;
  private messages: string[] = [];
  private checkoutLocalNames: string[] = [];
  private autoTimer: number = -1;
  private autoRefreshing: boolean = false;

  aboutToAppear(): void {
    this.hiddenRepos = HistoryStore.instance().scmHiddenRepos();
    this.enter();
    this.restartAutoTimer();
  }

  aboutToDisappear(): void {
    AppStorage.setOrCreate('scmInputFocused', false);
    this.stopAutoTimer();
    this.saveCache();
  }

  onRootChanged(): void {
    this.problem = '';
    this.problemRepo = '';
    this.enter();
  }

  onRefreshMsChanged(): void {
    this.restartAutoTimer();
  }

  private refreshIntervalMs(): number {
    const raw: number | undefined = AppStorage.get<number>('gitStatusRefreshMs');
    if (raw === undefined || Number.isNaN(raw)) {
      return 3000;
    }
    if (raw <= 0) {
      return 0;
    }
    return Math.max(500, Math.round(raw));
  }

  private stopAutoTimer(): void {
    if (this.autoTimer >= 0) {
      clearInterval(this.autoTimer);
      this.autoTimer = -1;
    }
  }

  private restartAutoTimer(): void {
    this.stopAutoTimer();
    const ms: number = this.refreshIntervalMs();
    if (ms <= 0) {
      return;
    }
    this.autoTimer = setInterval(() => {
      this.refreshStatuses();
    }, ms);
  }

  private saveCache(): void {
    if (this.localRoot.length > 0 && this.repos.length > 0) {
      scmCacheRoot = this.localRoot;
      scmCacheRepos = cloneScmRepos(this.repos);
      scmCacheActive = this.activeRepoRoot;
    }
  }

  private enter(): void {
    this.problem = '';
    this.problemRepo = '';
    const raw: string = this.root;
    if (raw.length === 0) {
      this.reload();
      return;
    }
    const local: string = localPathOf(raw);
    if (scmCacheRoot === local && scmCacheRepos.length > 0) {
      this.localRoot = local;
      this.repos = cloneScmRepos(scmCacheRepos);
      this.activeRepoRoot = scmCacheActive;
      this.loaded = true;
      this.scanning = false;
      this.notRepo = false;
      this.allFolded = false;
      this.ensureActive();
      this.notifyState();
      this.refreshStatuses();
      return;
    }
    this.reload();
  }

  private refreshStatuses(): void {
    if (this.autoRefreshing || this.busy || this.root.length === 0 || this.repos.length === 0) {
      return;
    }
    const gen: number = this.reloadGen;
    const roots: string[] = [];
    for (const r of this.repos) {
      if (!this.isHidden(r.root)) {
        roots.push(r.root);
      }
    }
    if (roots.length === 0) {
      return;
    }
    this.autoRefreshing = true;
    const tasks: Promise<void>[] = [];
    for (const c of roots) {
      tasks.push(this.loadRepoStatus(gen, c));
    }
    Promise.all(tasks).then((): void => {
      this.autoRefreshing = false;
    }).catch((): void => {
      this.autoRefreshing = false;
    });
  }

  onCommitTick(): void {
    if (this.busy || !this.inputFocused) {
      return;
    }
    const r: ScmRepo | undefined = this.activeRepo();
    if (r !== undefined) {
      this.commit(r, false, false, false);
    }
  }

  private has(list: string[], value: string): boolean {
    for (const s of list) {
      if (s === value) {
        return true;
      }
    }
    return false;
  }

  private append(list: string[], value: string): string[] {
    const out: string[] = [];
    for (const s of list) {
      out.push(s);
    }
    out.push(value);
    return out;
  }

  private without(list: string[], value: string): string[] {
    const out: string[] = [];
    for (const s of list) {
      if (s !== value) {
        out.push(s);
      }
    }
    return out;
  }

  private copyList(list: string[]): string[] {
    const out: string[] = [];
    for (const s of list) {
      out.push(s);
    }
    return out;
  }

  private messageOf(root: string): string {
    for (let i: number = 0; i < this.messages.length; i += 2) {
      if (this.messages[i] === root) {
        return this.messages[i + 1];
      }
    }
    return '';
  }

  private setMessage(root: string, text: string): void {
    for (let i: number = 0; i < this.messages.length; i += 2) {
      if (this.messages[i] === root) {
        this.messages[i + 1] = text;
        return;
      }
    }
    this.messages.push(root);
    this.messages.push(text);
  }

  private isHidden(path: string): boolean {
    return this.has(this.hiddenRepos, path);
  }

  private isCollapsed(path: string): boolean {
    return this.has(this.collapsedRepos, path);
  }

  private toggleCollapsed(path: string): void {
    if (this.isCollapsed(path)) {
      this.collapsedRepos = this.without(this.collapsedRepos, path);
    } else {
      this.collapsedRepos = this.append(this.collapsedRepos, path);
    }
  }

  private isGroupClosed(repoRoot: string, group: string): boolean {
    if (group === 'merge') {
      return this.has(this.mergeClosed, repoRoot);
    }
    if (group === 'index') {
      return this.has(this.stagedClosed, repoRoot);
    }
    return this.has(this.changesClosed, repoRoot);
  }

  private isGroupOpen(repoRoot: string, group: string): boolean {
    return !this.isGroupClosed(repoRoot, group);
  }

  private toggleGroup(repoRoot: string, group: string): void {
    if (group === 'merge') {
      if (this.has(this.mergeClosed, repoRoot)) {
        this.mergeClosed = this.without(this.mergeClosed, repoRoot);
      } else {
        this.mergeClosed = this.append(this.mergeClosed, repoRoot);
      }
    } else if (group === 'index') {
      if (this.has(this.stagedClosed, repoRoot)) {
        this.stagedClosed = this.without(this.stagedClosed, repoRoot);
      } else {
        this.stagedClosed = this.append(this.stagedClosed, repoRoot);
      }
    } else {
      if (this.has(this.changesClosed, repoRoot)) {
        this.changesClosed = this.without(this.changesClosed, repoRoot);
      } else {
        this.changesClosed = this.append(this.changesClosed, repoRoot);
      }
    }
  }

  private dirKey(repoRoot: string, group: string, path: string): string {
    return repoRoot + '|' + group + '|' + path;
  }

  private isDirCollapsed(repoRoot: string, group: string, path: string): boolean {
    return this.has(this.collapsedDirs, this.dirKey(repoRoot, group, path));
  }

  private toggleDir(repoRoot: string, group: string, path: string): void {
    const key: string = this.dirKey(repoRoot, group, path);
    if (this.has(this.collapsedDirs, key)) {
      this.collapsedDirs = this.without(this.collapsedDirs, key);
    } else {
      this.collapsedDirs = this.append(this.collapsedDirs, key);
    }
  }

  private toggleTreeView(): void {
    this.treeView = !this.treeView;
    AppStorage.setOrCreate('scmTreeView', this.treeView);
  }

  private setSortKey(key: string): void {
    this.sortKey = key;
    AppStorage.setOrCreate('scmSortKey', key);
  }

  private mergeChanges(repo: ScmRepo): GitChange[] {
    return repo.changes.filter((c: GitChange): boolean => c.unmerged);
  }

  private stagedChanges(repo: ScmRepo): GitChange[] {
    return repo.changes.filter((c: GitChange): boolean => !c.unmerged && c.isStaged());
  }

  private unstagedChanges(repo: ScmRepo): GitChange[] {
    return repo.changes.filter((c: GitChange): boolean => !c.unmerged && c.hasWorktree());
  }

  private groupBadge(repo: ScmRepo, group: string): number {
    if (group === 'merge') {
      return this.mergeChanges(repo).length;
    }
    if (group === 'index') {
      return this.stagedChanges(repo).length;
    }
    return this.unstagedChanges(repo).length;
  }

  private groupChanges(repo: ScmRepo, group: string): GitChange[] {
    let list: GitChange[] = [];
    if (group === 'merge') {
      list = this.mergeChanges(repo);
    } else if (group === 'index') {
      list = this.stagedChanges(repo);
    } else {
      list = this.unstagedChanges(repo);
    }
    return this.sortChanges(list, group);
  }

  private statusFor(c: GitChange, group: string): string {
    if (group === 'index') {
      return c.x === '.' ? 'M' : c.x;
    }
    if (group === 'merge') {
      if (c.y !== '.' && c.y !== '!') {
        return c.y;
      }
      return c.x === '.' ? 'U' : c.x;
    }
    if (c.isUntracked()) {
      return 'U';
    }
    return c.y === '.' ? c.x : c.y;
  }

  private sortChanges(list: GitChange[], group: string): GitChange[] {
    const arr: GitChange[] = list.slice();
    const key: string = this.sortKey;
    arr.sort((a: GitChange, b: GitChange) => {
      if (key === 'name') {
        const an: string = fileBase(a.path).toLowerCase();
        const bn: string = fileBase(b.path).toLowerCase();
        if (an !== bn) {
          return an < bn ? -1 : 1;
        }
        if (a.path !== b.path) {
          return a.path < b.path ? -1 : 1;
        }
        return 0;
      }
      if (key === 'status') {
        const as: string = this.statusFor(a, group);
        const bs: string = this.statusFor(b, group);
        if (as !== bs) {
          return as < bs ? -1 : 1;
        }
      }
      if (a.path !== b.path) {
        return a.path < b.path ? -1 : 1;
      }
      return 0;
    });
    return arr;
  }

  private buildTree(changes: GitChange[], group: string): ScmTreeNode[] {
    const roots: ScmTreeNode[] = [];
    for (const c of changes) {
      const parts: string[] = c.path.split('/');
      let level: ScmTreeNode[] = roots;
      let prefix: string = '';
      for (let i: number = 0; i < parts.length; i++) {
        const part: string = parts[i];
        prefix = prefix.length > 0 ? prefix + '/' + part : part;
        const isFile: boolean = i === parts.length - 1;
        let node: ScmTreeNode | undefined = undefined;
        for (const n of level) {
          if (n.name === part && n.isDir === !isFile) {
            node = n;
            break;
          }
        }
        if (node === undefined) {
          const created: ScmTreeNode = new ScmTreeNode();
          created.name = part;
          created.path = prefix;
          created.isDir = !isFile;
          created.change = c;
          level.push(created);
          node = created;
        }
        node.count += 1;
        if (!isFile) {
          level = node.children;
        }
      }
    }
    return this.compressAndSort(roots);
  }

  private compressAndSort(nodes: ScmTreeNode[]): ScmTreeNode[] {
    for (const n of nodes) {
      if (n.isDir) {
        while (n.children.length === 1 && n.children[0].isDir) {
          const child: ScmTreeNode = n.children[0];
          n.name = n.name + '/' + child.name;
          n.path = child.path;
          n.count = child.count;
          n.children = child.children;
        }
        n.children = this.compressAndSort(n.children);
      }
    }
    nodes.sort((a: ScmTreeNode, b: ScmTreeNode) => {
      if (a.isDir !== b.isDir) {
        return a.isDir ? -1 : 1;
      }
      const an: string = a.name.toLowerCase();
      const bn: string = b.name.toLowerCase();
      if (an !== bn) {
        return an < bn ? -1 : 1;
      }
      return 0;
    });
    return nodes;
  }

  private flattenTree(nodes: ScmTreeNode[], repoRoot: string, group: string,
                      depth: number, out: ScmRow[]): void {
    for (const n of nodes) {
      const row: ScmRow = new ScmRow();
      row.isDir = n.isDir;
      row.path = n.path;
      row.name = n.name;
      row.count = n.count;
      row.depth = depth;
      row.group = group;
      row.change = n.change;
      out.push(row);
      if (n.isDir && !this.isDirCollapsed(repoRoot, group, n.path)) {
        this.flattenTree(n.children, repoRoot, group, depth + 1, out);
      }
    }
  }

  private sectionRows(repo: ScmRepo, group: string): ScmRow[] {
    const changes: GitChange[] = this.groupChanges(repo, group);
    const out: ScmRow[] = [];
    if (!this.treeView) {
      for (const c of changes) {
        const row: ScmRow = new ScmRow();
        row.isDir = false;
        row.path = c.path;
        row.name = fileBase(c.path);
        row.depth = 0;
        row.group = group;
        row.change = c;
        out.push(row);
      }
      return out;
    }
    this.flattenTree(this.buildTree(changes, group), repo.root, group, 0, out);
    return out;
  }

  private collectDirKeys(repoRoot: string, group: string, changes: GitChange[],
                         out: string[]): void {
    for (const c of changes) {
      const parts: string[] = c.path.split('/');
      let prefix: string = '';
      for (let i: number = 0; i < parts.length - 1; i++) {
        prefix = prefix.length > 0 ? prefix + '/' + parts[i] : parts[i];
        const key: string = this.dirKey(repoRoot, group, prefix);
        if (!this.has(out, key)) {
          out.push(key);
        }
      }
    }
  }

  private allCollapsed(): boolean {
    const vis: ScmRepo[] = this.visibleRepos();
    if (vis.length === 0) {
      return false;
    }
    for (const r of vis) {
      if (vis.length > 1 && !this.isCollapsed(r.root)) {
        return false;
      }
      if (this.mergeChanges(r).length > 0 && this.isGroupOpen(r.root, 'merge')) {
        return false;
      }
      if (this.stagedChanges(r).length > 0 && this.isGroupOpen(r.root, 'index')) {
        return false;
      }
      if (this.unstagedChanges(r).length > 0 && this.isGroupOpen(r.root, 'working')) {
        return false;
      }
      if (this.treeView) {
        const dirs: string[] = [];
        this.collectDirKeys(r.root, 'merge', this.mergeChanges(r), dirs);
        this.collectDirKeys(r.root, 'index', this.stagedChanges(r), dirs);
        this.collectDirKeys(r.root, 'working', this.unstagedChanges(r), dirs);
        for (const key of dirs) {
          if (!this.has(this.collapsedDirs, key)) {
            return false;
          }
        }
      }
    }
    return true;
  }

  private collapseAll(): void {
    const roots: string[] = [];
    const dirs: string[] = [];
    for (const r of this.repos) {
      if (!this.isHidden(r.root)) {
        roots.push(r.root);
        this.collectDirKeys(r.root, 'merge', this.mergeChanges(r), dirs);
        this.collectDirKeys(r.root, 'index', this.stagedChanges(r), dirs);
        this.collectDirKeys(r.root, 'working', this.unstagedChanges(r), dirs);
      }
    }
    this.collapsedRepos = this.copyList(roots);
    this.mergeClosed = this.copyList(roots);
    this.stagedClosed = this.copyList(roots);
    this.changesClosed = this.copyList(roots);
    this.collapsedDirs = dirs;
    this.allFolded = true;
  }

  private expandAll(): void {
    this.collapsedRepos = [];
    this.mergeClosed = [];
    this.stagedClosed = [];
    this.changesClosed = [];
    this.collapsedDirs = [];
    this.allFolded = false;
  }

  private toggleAllCollapsed(): void {
    if (this.allFolded) {
      this.expandAll();
    } else {
      this.collapseAll();
    }
  }

  private repoLabel(full: string): string {
    const base: string = this.localRoot;
    if (base.length > 0 && full.startsWith(base + '/')) {
      return full.substring(base.length + 1);
    }
    if (base.length > 0 && full === base) {
      return baseName(base);
    }
    return baseName(full);
  }

  private visibleRepos(): ScmRepo[] {
    const out: ScmRepo[] = [];
    for (const r of this.repos) {
      if (!this.isHidden(r.root)) {
        out.push(r);
      }
    }
    return out;
  }

  private visibleCount(): number {
    return this.visibleRepos().length;
  }

  private activeRepo(): ScmRepo | undefined {
    for (const r of this.repos) {
      if (r.root === this.activeRepoRoot && !this.isHidden(r.root)) {
        return r;
      }
    }
    return undefined;
  }

  private ensureActive(): void {
    const vis: ScmRepo[] = this.visibleRepos();
    let found: boolean = false;
    for (const r of vis) {
      if (r.root === this.activeRepoRoot) {
        found = true;
      }
    }
    if (!found) {
      this.activeRepoRoot = vis.length > 0 ? vis[0].root : '';
    }
  }

  private selectRepo(root: string): void {
    if (this.activeRepoRoot !== root) {
      this.activeRepoRoot = root;
      this.notifyState();
    }
  }

  private notifyState(): void {
    const active: ScmRepo | undefined = this.activeRepo();
    let total: number = 0;
    for (const r of this.repos) {
      if (!this.isHidden(r.root)) {
        total += r.changes.length;
      }
    }
    this.onState(active !== undefined ? active.root : '',
      active !== undefined ? this.headLabel(active, false) : '', total);
    this.saveCache();
  }

  private reload(): void {
    const gen: number = this.reloadGen + 1;
    this.reloadGen = gen;
    const raw: string = this.root;
    this.problem = '';
    this.problemRepo = '';
    this.busy = false;
    this.autoRefreshing = false;
    this.allFolded = false;
    this.notRepo = false;
    this.hoverKey = '';
    this.menuKind = '';
    if (raw.length === 0) {
      this.localRoot = '';
      this.repos = [];
      this.activeRepoRoot = '';
      this.loaded = true;
      this.scanning = false;
      this.problem = 'No folder open';
      this.notifyState();
      return;
    }
    const local: string = localPathOf(raw);
    this.localRoot = local;
    this.repos = [];
    this.loaded = false;
    this.scanning = true;
    this.notifyState();
    this.loadRepos(gen, local);
  }

  private async loadRepos(gen: number, local: string): Promise<void> {
    let found: string[] = [];
    try {
      found = await scanGitRootsAsync(local, () => gen !== this.reloadGen);
    } catch (e) {
      found = [];
    }
    if (gen !== this.reloadGen) {
      return;
    }
    const candidates: string[] = [local];
    for (const f of found) {
      if (f !== local) {
        candidates.push(f);
      }
    }
    const models: ScmRepo[] = [];
    for (const c of candidates) {
      const m: ScmRepo = new ScmRepo();
      m.root = c;
      m.rel = this.repoLabel(c);
      models.push(m);
    }
    this.repos = models;
    this.scanning = false;
    this.loaded = true;
    this.ensureActive();
    this.notifyState();

    const tasks: Promise<void>[] = [];
    for (const c of candidates) {
      if (this.isHidden(c)) {
        continue;
      }
      tasks.push(this.loadRepoStatus(gen, c));
    }
    await Promise.all(tasks);
    if (gen !== this.reloadGen) {
      return;
    }
    this.scanning = false;
    this.loaded = true;
    this.ensureActive();
    this.notRepo = this.repos.length === 0 && this.hiddenRepos.length === 0;
    this.notifyState();
    hilog.info(0x0000, TAG, 'scm loaded repos=%{public}d visible=%{public}d hidden=%{public}d',
      this.repos.length, this.visibleCount(), this.hiddenRepos.length);
  }

  private async loadRepoStatus(gen: number, c: string): Promise<void> {
    try {
      const info: GitStatusInfo = await GitApi.statusProject(c);
      if (gen !== this.reloadGen) {
        return;
      }
      this.applyStatus(c, info);
    } catch (e) {
      if (gen !== this.reloadGen) {
        return;
      }
      const msg: string = gitErrorText(e);
      if (msg.toLowerCase().indexOf('not a git repository') >= 0) {
        this.removeRepo(c);
      } else {
        this.markProblem(c, msg);
      }
    }
  }

  private applyStatus(candidate: string, info: GitStatusInfo): void {
    const top: string = info.toplevel.length > 0 ? info.toplevel : candidate;
    let duplicate: boolean = false;
    for (const r of this.repos) {
      if (r.root === top && r.root !== candidate && r.loaded && r.problem.length === 0) {
        duplicate = true;
      }
    }
    const next: ScmRepo[] = [];
    for (const r of this.repos) {
      if (r.root === candidate) {
        if (!duplicate) {
          const m: ScmRepo = new ScmRepo();
          m.root = top;
          m.rel = this.repoLabel(top);
          m.branch = info.branch;
          m.oid = info.oid;
          m.upstream = info.upstream;
          m.ahead = info.ahead;
          m.behind = info.behind;
          m.changes = info.changes;
          m.loaded = true;
          next.push(m);
        }
      } else if (r.root === top && r.root !== candidate) {
        if (r.loaded) {
          next.push(r);
        } else if (duplicate) {
          next.push(r);
        }
      } else {
        next.push(r);
      }
    }
    this.repos = next;
    this.ensureActive();
    this.notifyState();
  }

  private removeRepo(candidate: string): void {
    const next: ScmRepo[] = [];
    for (const r of this.repos) {
      if (r.root !== candidate) {
        next.push(r);
      }
    }
    this.repos = next;
    this.ensureActive();
    this.notifyState();
  }

  private markProblem(candidate: string, msg: string): void {
    const next: ScmRepo[] = [];
    for (const r of this.repos) {
      if (r.root === candidate) {
        const m: ScmRepo = new ScmRepo();
        m.root = r.root;
        m.rel = r.rel;
        m.loaded = true;
        m.problem = msg;
        next.push(m);
      } else {
        next.push(r);
      }
    }
    this.repos = next;
    this.ensureActive();
    this.notifyState();
  }

  private refreshRepo(root: string, done?: () => void): void {
    if (root.length === 0) {
      if (done !== undefined) {
        done();
      }
      return;
    }
    const gen: number = this.reloadGen;
    GitApi.statusProject(root).then((info: GitStatusInfo) => {
      if (gen !== this.reloadGen) {
        if (done !== undefined) {
          done();
        }
        return;
      }
      this.applyStatus(root, info);
      if (done !== undefined) {
        done();
      }
    }).catch((e: Object) => {
      if (gen === this.reloadGen) {
        this.markProblem(root, gitErrorText(e));
      }
      if (done !== undefined) {
        done();
      }
    });
  }

  private hideRepo(repo: ScmRepo): void {
    const next: string[] = this.copyList(this.hiddenRepos);
    if (!this.has(next, repo.root)) {
      next.push(repo.root);
    }
    this.hiddenRepos = next;
    HistoryStore.instance().setScmHiddenRepos(next);
    this.ensureActive();
    this.notifyState();
  }

  private showHiddenRepos(): void {
    this.hiddenRepos = [];
    HistoryStore.instance().setScmHiddenRepos([]);
    this.reload();
  }

  private canEditMessage(): boolean {
    return !this.busy;
  }

  private hasChanges(repo: ScmRepo): boolean {
    return repo.loaded && repo.problem.length === 0 && repo.changes.length > 0;
  }

  private branchDisplay(repo: ScmRepo): string {
    if (repo.branch.length > 0) {
      return repo.branch;
    }
    if (repo.oid.length > 0) {
      return repo.oid.substring(0, 8);
    }
    return '';
  }

  private headLabel(repo: ScmRepo, withMarks: boolean): string {
    let label: string = this.branchDisplay(repo);
    if (!withMarks) {
      return label;
    }
    let dirty: boolean = false;
    for (const c of repo.changes) {
      if (c.hasWorktree()) {
        dirty = true;
      }
    }
    let staged: boolean = false;
    for (const c of repo.changes) {
      if (c.isStaged()) {
        staged = true;
      }
    }
    let merging: boolean = false;
    for (const c of repo.changes) {
      if (c.unmerged) {
        merging = true;
      }
    }
    if (dirty) {
      label += '*';
    }
    if (staged) {
      label += '+';
    }
    if (merging) {
      label += '!';
    }
    return label;
  }

  private fail(e: Object): void {
    this.busy = false;
    this.problem = gitErrorText(e);
    this.problemRepo = this.activeRepoRoot;
  }

  private runOp(repoRoot: string, task: Promise<void | string>): void {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.problem = '';
    this.problemRepo = '';
    task.then(() => {
      this.busy = false;
      this.refreshRepo(repoRoot);
    }).catch((e: Object) => {
      this.failRepo(repoRoot, e);
    });
  }

  private failRepo(repoRoot: string, e: Object): void {
    this.busy = false;
    this.problem = gitErrorText(e);
    this.problemRepo = repoRoot;
  }

  private initRepo(): void {
    if (this.busy || this.root.length === 0) {
      return;
    }
    this.busy = true;
    this.problem = '';
    GitApi.init(localPathOf(this.root)).then(() => {
      this.busy = false;
      this.reload();
    }).catch((e: Object) => {
      this.fail(e);
    });
  }

  private stage(repo: ScmRepo, c: GitChange): void {
    this.runOp(repo.root, GitApi.stage(repo.root, c.path));
  }

  private stageRange(repo: ScmRepo, paths: string[]): void {
    if (paths.length === 0) {
      return;
    }
    this.runOp(repo.root, GitApi.stagePaths(repo.root, paths));
  }

  private unstage(repo: ScmRepo, c: GitChange): void {
    this.runOp(repo.root, GitApi.unstage(repo.root, c.path));
  }

  private unstageRange(repo: ScmRepo, paths: string[]): void {
    if (paths.length === 0) {
      return;
    }
    this.runOp(repo.root, GitApi.unstagePaths(repo.root, paths));
  }

  private stageAll(repo: ScmRepo): void {
    this.runOp(repo.root, GitApi.stageAll(repo.root));
  }

  private unstageAll(repo: ScmRepo): void {
    this.runOp(repo.root, GitApi.unstageAll(repo.root));
  }

  private discard(repo: ScmRepo, c: GitChange): void {
    if (this.busy) {
      return;
    }
    const untracked: boolean = c.isUntracked();
    AlertDialog.show({
      title: untracked ? 'Delete File' : 'Discard Changes',
      message: untracked
        ? "Are you sure you want to delete '" + c.path + "'?"
        : "Are you sure you want to discard changes in '" + c.path + "'?",
      primaryButton: {
        value: untracked ? 'Delete' : 'Discard Changes',
        action: () => {
          this.runOp(repo.root, GitApi.discard(repo.root, c.path, untracked));
        }
      },
      secondaryButton: {
        value: 'Cancel',
        action: () => {}
      }
    });
  }

  private discardAll(repo: ScmRepo): void {
    if (this.busy || repo.changes.length === 0) {
      return;
    }
    AlertDialog.show({
      title: 'Discard All Changes',
      message: 'Are you sure you want to discard all changes in ' + baseName(repo.root) + '?',
      primaryButton: {
        value: 'Discard All Changes',
        action: () => {
          this.runOp(repo.root, GitApi.discardAll(repo.root, true));
        }
      },
      secondaryButton: {
        value: 'Cancel',
        action: () => {}
      }
    });
  }

  private discardGroup(repo: ScmRepo, group: string): void {
    if (this.busy) {
      return;
    }
    const changes: GitChange[] = this.groupChanges(repo, group);
    const tracked: string[] = [];
    const untracked: string[] = [];
    for (const c of changes) {
      if (c.isUntracked()) {
        untracked.push(c.path);
      } else {
        tracked.push(c.path);
      }
    }
    const label: string = group === 'index' ? 'Staged Changes' : 'Changes';
    AlertDialog.show({
      title: 'Discard Changes',
      message: 'Are you sure you want to discard all ' + label + ' in ' + baseName(repo.root) + '?',
      primaryButton: {
        value: 'Discard Changes',
        action: () => {
          if (group === 'index') {
            this.runOp(repo.root, GitApi.unstageAll(repo.root));
          } else {
            this.runOp(repo.root, GitApi.discardPaths(repo.root, tracked, untracked));
          }
        }
      },
      secondaryButton: {
        value: 'Cancel',
        action: () => {}
      }
    });
  }

  private commit(repo: ScmRepo, amend: boolean, signoff: boolean, noVerify: boolean): void {
    if (this.busy) {
      return;
    }
    if (!repo.loaded || repo.problem.length > 0) {
      return;
    }
    const msg: string = this.messageOf(repo.root).trim();
    if (msg.length === 0 && !amend) {
      this.problem = 'Please provide a commit message.';
      this.problemRepo = repo.root;
      return;
    }
    if (this.mergeChanges(repo).length > 0) {
      this.problem = 'Please resolve merge conflicts before committing.';
      this.problemRepo = repo.root;
      return;
    }
    const staged: number = this.stagedChanges(repo).length;
    const working: number = this.unstagedChanges(repo).length;
    if (staged === 0 && working > 0) {
      AlertDialog.show({
        title: 'There are no staged changes to commit.',
        message: 'Would you like to stage all your changes and commit them directly?',
        primaryButton: {
          value: 'Yes',
          action: () => {
            this.stageAndCommit(repo, msg, amend, signoff, noVerify);
          }
        },
        secondaryButton: {
          value: 'Cancel',
          action: () => {}
        }
      });
      return;
    }
    if (staged === 0 && working === 0 && !amend) {
      this.problem = 'There are no changes to commit.';
      this.problemRepo = repo.root;
      return;
    }
    this.doCommit(repo, msg, amend, signoff, noVerify);
  }

  private stageAndCommit(repo: ScmRepo, msg: string, amend: boolean,
                         signoff: boolean, noVerify: boolean): void {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.problem = '';
    this.problemRepo = '';
    GitApi.stageAll(repo.root).then(() => {
      return GitApi.commit(repo.root, msg, amend, signoff, noVerify);
    }).then(() => {
      this.busy = false;
      this.clearMessage(repo.root);
      this.refreshRepo(repo.root);
    }).catch((e: Object) => {
      this.failRepo(repo.root, e);
    });
  }

  private doCommit(repo: ScmRepo, msg: string, amend: boolean,
                   signoff: boolean, noVerify: boolean): void {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.problem = '';
    this.problemRepo = '';
    GitApi.commit(repo.root, msg, amend, signoff, noVerify).then(() => {
      this.busy = false;
      this.clearMessage(repo.root);
      this.refreshRepo(repo.root);
    }).catch((e: Object) => {
      this.failRepo(repo.root, e);
    });
  }

  private clearMessage(root: string): void {
    this.setMessage(root, '');
    this.clearRoot = root;
    this.clearNonce = this.clearNonce + 1;
  }

  private undoCommit(repo: ScmRepo): void {
    AlertDialog.show({
      title: 'Undo Last Commit',
      message: 'Are you sure you want to undo the last commit in ' + baseName(repo.root) + '?',
      primaryButton: {
        value: 'Undo Last Commit',
        action: () => {
          this.runOp(repo.root, GitApi.undoCommit(repo.root));
        }
      },
      secondaryButton: {
        value: 'Cancel',
        action: () => {}
      }
    });
  }

  private syncRepo(repo: ScmRepo): void {
    this.runOp(repo.root, GitApi.sync(repo.root));
  }

  private pullRepo(repo: ScmRepo): void {
    this.runOp(repo.root, GitApi.pull(repo.root));
  }

  private pushRepo(repo: ScmRepo): void {
    this.runOp(repo.root, GitApi.push(repo.root));
  }

  private fetchRepo(repo: ScmRepo, prune: boolean): void {
    this.runOp(repo.root, GitApi.fetch(repo.root, prune));
  }

  private stashPop(repo: ScmRepo, drop: boolean): void {
    this.runOp(repo.root, GitApi.stashApply(repo.root, 'stash@{0}', drop));
  }

  private stashDropLatest(repo: ScmRepo): void {
    AlertDialog.show({
      title: 'Drop Stash',
      message: 'Are you sure you want to drop the latest stash in ' + baseName(repo.root) + '?',
      primaryButton: {
        value: 'Drop Stash',
        action: () => {
          this.runOp(repo.root, GitApi.stashDrop(repo.root, 'stash@{0}'));
        }
      },
      secondaryButton: {
        value: 'Cancel',
        action: () => {}
      }
    });
  }

  private checkoutRef(repo: ScmRepo, anchor: string = ''): void {
    this.openCheckout(repo, anchor);
  }

  private openCheckout(repo: ScmRepo, anchor: string = ''): void {
    const root: string = repo.root;
    let key: string = anchor;
    if (key.length === 0) {
      if (this.repoSectionOpen) {
        key = 'repo';
      } else if (this.visibleCount() > 1) {
        key = 'changes';
      } else {
        key = 'fallback';
      }
    }
    this.checkoutAnchorKey = root + '|' + key;
    this.checkoutRepoRoot = root;
    this.checkoutFilter = '';
    this.checkoutItems = [];
    this.checkoutProblem = '';
    this.checkoutLoading = true;
    this.checkoutOpenRoot = root;
    AppStorage.setOrCreate('scmCheckoutOpen', true);
    this.checkoutLocalNames = [];
    GitApi.refs(root).then((info: GitRefsInfo) => {
      if (this.checkoutOpenRoot !== root) {
        return;
      }
      const locals: string[] = [];
      const localItems: CheckoutItem[] = [];
      const remoteItems: CheckoutItem[] = [];
      const tagItems: CheckoutItem[] = [];
      for (const b of info.branches) {
        if (!b.remote) {
          locals.push(b.name);
          const it: CheckoutItem = new CheckoutItem();
          it.name = b.name;
          it.kind = 'branch';
          it.target = b.name;
          it.current = b.current;
          localItems.push(it);
        } else {
          const slash: number = b.name.indexOf('/');
          const shortName: string = slash >= 0 ? b.name.substring(slash + 1) : b.name;
          if (shortName === 'HEAD' || b.name.endsWith('/HEAD')) {
            continue;
          }
          const it: CheckoutItem = new CheckoutItem();
          it.name = b.name;
          it.kind = 'remote';
          it.target = b.name;
          it.remote = true;
          remoteItems.push(it);
        }
      }
      for (const t of info.tags) {
        const it: CheckoutItem = new CheckoutItem();
        it.name = t.name;
        it.kind = 'tag';
        it.target = t.name;
        tagItems.push(it);
      }
      localItems.sort((a: CheckoutItem, b: CheckoutItem): number => {
        if (a.current !== b.current) {
          return a.current ? -1 : 1;
        }
        return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0);
      });
      remoteItems.sort((a: CheckoutItem, b: CheckoutItem): number => a.name < b.name ? -1 : 1);
      tagItems.sort((a: CheckoutItem, b: CheckoutItem): number => a.name < b.name ? -1 : 1);
      this.checkoutLocalNames = locals;
      this.checkoutItems = localItems.concat(remoteItems).concat(tagItems);
      this.checkoutLoading = false;
      setTimeout(() => {
        try {
          this.getUIContext().getFocusController().requestFocus('scm-checkout-filter');
        } catch (e) {
          // optional focus
        }
      }, 100);
    }).catch((e: Object) => {
      if (this.checkoutOpenRoot === root) {
        this.checkoutLoading = false;
        this.checkoutProblem = gitErrorText(e);
      }
    });
  }

  private closeCheckout(): void {
    this.checkoutOpenRoot = '';
    this.checkoutAnchorKey = '';
    this.checkoutFilter = '';
    this.checkoutProblem = '';
    AppStorage.setOrCreate('scmCheckoutOpen', false);
  }

  private onCheckoutCloseTick(): void {
    if (this.checkoutOpenRoot.length > 0) {
      this.closeCheckout();
    }
  }

  private filteredCheckoutItems(): CheckoutItem[] {
    const q: string = this.checkoutFilter.trim().toLowerCase();
    if (q.length === 0) {
      return this.checkoutItems;
    }
    const out: CheckoutItem[] = [];
    for (const it of this.checkoutItems) {
      if (it.name.toLowerCase().indexOf(q) >= 0) {
        out.push(it);
      }
    }
    return out;
  }

  private checkoutListHeight(): number {
    const n: number = this.filteredCheckoutItems().length;
    const rows: number = n > 8 ? 8 : n;
    return rows * 26 + 8;
  }

  private checkoutGlyph(kind: string): string {
    if (kind === 'tag') {
      return '\u25C6';
    }
    if (kind === 'remote') {
      return '\u2387';
    }
    return '\u2387';
  }

  private checkoutSelect(item: CheckoutItem): void {
    const root: string = this.checkoutRepoRoot;
    const locals: string[] = this.checkoutLocalNames.slice();
    this.closeCheckout();
    if (root.length === 0) {
      return;
    }
    if (item.kind === 'remote') {
      const slash: number = item.name.indexOf('/');
      const localName: string = slash >= 0 ? item.name.substring(slash + 1) : item.name;
      if (locals.indexOf(localName) >= 0) {
        this.runOp(root, GitApi.checkout(root, localName));
      } else {
        this.runOp(root, GitApi.execAction(root,
          ['checkout', '-b', localName, '--track', item.target]).then((): void => {}));
      }
    } else {
      this.runOp(root, GitApi.checkout(root, item.target));
    }
  }

  private createBranch(repo: ScmRepo): void {
    this.openPrompt('createBranch', repo.root, 'Create Branch...', '', 'New branch name', '');
  }

  private renameBranch(repo: ScmRepo): void {
    const oldName: string = repo.branch.length > 0 ? repo.branch : this.branchDisplay(repo);
    this.openPrompt('renameBranch', repo.root, 'Rename Branch...', oldName, 'New branch name', oldName);
  }

  private createTag(repo: ScmRepo): void {
    this.openPrompt('createTag', repo.root, 'Create Tag...', '', 'Tag name', '');
  }

  private stashPrompt(repo: ScmRepo, includeUntracked: boolean, stagedOnly: boolean): void {
    const kind: string = stagedOnly ? 'stashStaged'
      : (includeUntracked ? 'stashIncludeUntracked' : 'stash');
    const title: string = stagedOnly ? 'Stash Staged Changes'
      : (includeUntracked ? 'Stash (Include Untracked)' : 'Stash Changes');
    this.openPrompt(kind, repo.root, title, '', 'Stash message (optional)', '');
  }

  private openPrompt(kind: string, repoRoot: string, title: string, value: string,
                     placeholder: string, extra: string): void {
    this.promptKind = kind;
    this.promptRepoRoot = repoRoot;
    this.promptTitle = title;
    this.promptValue = value;
    this.promptPlaceholder = placeholder;
    this.promptExtra = extra;
    this.promptOpen = true;
  }

  private closePrompt(): void {
    this.promptOpen = false;
    this.promptKind = '';
    this.promptValue = '';
  }

  private submitPrompt(): void {
    const kind: string = this.promptKind;
    const value: string = this.promptValue.trim();
    const repoRoot: string = this.promptRepoRoot;
    const extra: string = this.promptExtra;
    this.closePrompt();
    if (repoRoot.length === 0) {
      return;
    }
    if ((kind === 'createBranch' || kind === 'checkout' || kind === 'createTag'
        || kind === 'renameBranch') && value.length === 0) {
      this.problem = 'Please provide a name.';
      this.problemRepo = repoRoot;
      return;
    }
    if (kind === 'createBranch') {
      this.runOp(repoRoot, GitApi.createBranch(repoRoot, value, '', true));
    } else if (kind === 'checkout') {
      this.runOp(repoRoot, GitApi.checkout(repoRoot, value));
    } else if (kind === 'renameBranch') {
      this.runOp(repoRoot, GitApi.renameBranch(repoRoot, extra, value));
    } else if (kind === 'createTag') {
      this.runOp(repoRoot, GitApi.createTag(repoRoot, value, '', false, ''));
    } else if (kind === 'stash') {
      this.runOp(repoRoot, GitApi.stashPush(repoRoot, value, false, false));
    } else if (kind === 'stashIncludeUntracked') {
      this.runOp(repoRoot, GitApi.stashPush(repoRoot, value, true, false));
    } else if (kind === 'stashStaged') {
      this.runOp(repoRoot, GitApi.stashPush(repoRoot, value, false, true));
    }
  }

  private openDiff(repo: ScmRepo, c: GitChange, group: string): void {
    if (repo.root.length === 0) {
      return;
    }
    this.selectRepo(repo.root);
    this.selectedKey = this.fileKey(repo.root, group, c.path);
    if (group === 'index') {
      this.onOpenDiff(repo.root, GitApi.INDEX, c.path, true, false);
    } else if (group === 'merge') {
      this.onOpenDiff(repo.root, GitApi.WORKTREE, c.path, false, false);
    } else if (c.isUntracked()) {
      this.onOpenDiff(repo.root, GitApi.UNTRACKED, c.path, false, true);
    } else {
      this.onOpenDiff(repo.root, GitApi.WORKTREE, c.path, false, false);
    }
  }

  private openFile(repoRoot: string, path: string): void {
    const full: string = repoRoot + '/' + path;
    this.onOpenFile(full);
  }

  private openGroupChanges(repo: ScmRepo, group: string): void {
    const changes: GitChange[] = this.groupChanges(repo, group);
    if (changes.length > 0) {
      this.openDiff(repo, changes[0], group);
    }
  }

  private pathsInFolder(repo: ScmRepo, group: string, dir: string): string[] {
    const prefix: string = dir + '/';
    const out: string[] = [];
    for (const c of this.groupChanges(repo, group)) {
      if (c.path === dir || c.path.startsWith(prefix)) {
        out.push(c.path);
      }
    }
    return out;
  }

  private stageFolder(repo: ScmRepo, dir: string): void {
    this.stageRange(repo, this.pathsInFolder(repo, 'working', dir));
  }

  private unstageFolder(repo: ScmRepo, dir: string): void {
    this.unstageRange(repo, this.pathsInFolder(repo, 'index', dir));
  }

  private discardFolder(repo: ScmRepo, dir: string): void {
    if (this.busy) {
      return;
    }
    const changes: GitChange[] = this.groupChanges(repo, 'working').filter((c: GitChange): boolean =>
      c.path === dir || c.path.startsWith(dir + '/'));
    const tracked: string[] = [];
    const untracked: string[] = [];
    for (const c of changes) {
      if (c.isUntracked()) {
        untracked.push(c.path);
      } else {
        tracked.push(c.path);
      }
    }
    AlertDialog.show({
      title: 'Discard Changes',
      message: "Are you sure you want to discard changes in '" + dir + "'?",
      primaryButton: {
        value: 'Discard Changes',
        action: () => {
          this.runOp(repo.root, GitApi.discardPaths(repo.root, tracked, untracked));
        }
      },
      secondaryButton: {
        value: 'Cancel',
        action: () => {}
      }
    });
  }

  private copyText(text: string): void {
    const pasteboardTab: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(pasteboardTab).catch(() => {});
  }



  private fileKey(repoRoot: string, group: string, path: string): string {
    return repoRoot + '|' + group + '|f|' + path;
  }

  private dirRowKey(repoRoot: string, group: string, path: string): string {
    return repoRoot + '|' + group + '|d|' + path;
  }

  private groupHoverKey(repoRoot: string, group: string): string {
    return repoRoot + '|g|' + group;
  }

  private repoHoverKey(repoRoot: string): string {
    return repoRoot + '|r';
  }

  private changeKey(repo: ScmRepo, group: string, row: ScmRow): string {
    if (row.isDir) {
      const open: string = this.isDirCollapsed(repo.root, group, row.path) ? 'c' : 'o';
      return 'd|' + repo.root + '|' + group + '|' + row.path + '|' + open;
    }
    return 'f|' + repo.root + '|' + group + '|' + row.path + '|' + row.change.x
      + row.change.y + row.change.unmerged + '|' + this.treeView + '|' + this.sortKey;
  }

  private repoKey(repo: ScmRepo): string {
    const staged: number = this.stagedChanges(repo).length;
    return repo.root + '|' + (repo.loaded ? '1' : '0') + '|' + repo.branch + '|'
      + repo.oid + '|' + repo.changes.length.toString() + '|' + staged.toString() + '|'
      + (this.isCollapsed(repo.root) ? 'c' : 'e') + '|'
      + (this.isGroupOpen(repo.root, 'merge') ? 'o' : 'x') + '|'
      + (this.isGroupOpen(repo.root, 'index') ? 'o' : 'x') + '|'
      + (this.isGroupOpen(repo.root, 'working') ? 'o' : 'x') + '|'
      + (this.treeView ? 't' : 'l') + '|' + this.collapsedDirs.length.toString()
      + '|' + this.sortKey + '|' + repo.problem;
  }

  private repoParent(repo: ScmRepo): ScmRepo | undefined {
    let best: ScmRepo | undefined = undefined;
    for (const r of this.visibleRepos()) {
      if (r.root === repo.root) {
        continue;
      }
      if (repo.root.startsWith(r.root + '/')) {
        if (best === undefined || r.root.length > best.root.length) {
          best = r;
        }
      }
    }
    return best;
  }

  private repoChildren(repo: ScmRepo): ScmRepo[] {
    const out: ScmRepo[] = [];
    for (const r of this.visibleRepos()) {
      if (r.root !== repo.root && r.root.startsWith(repo.root + '/')) {
        const p: ScmRepo | undefined = this.repoParent(r);
        if (p !== undefined && p.root === repo.root) {
          out.push(r);
        }
      }
    }
    out.sort((a: ScmRepo, b: ScmRepo) => a.root < b.root ? -1 : (a.root > b.root ? 1 : 0));
    return out;
  }

  private repoTreeRows(): RepoTreeRow[] {
    const rows: RepoTreeRow[] = [];
    const roots: ScmRepo[] = [];
    for (const r of this.visibleRepos()) {
      if (this.repoParent(r) === undefined) {
        roots.push(r);
      }
    }
    roots.sort((a: ScmRepo, b: ScmRepo) => a.root < b.root ? -1 : (a.root > b.root ? 1 : 0));
    for (const r of roots) {
      this.appendRepoTree(r, 0, rows);
    }
    return rows;
  }

  private appendRepoTree(repo: ScmRepo, depth: number, out: RepoTreeRow[]): void {
    const children: ScmRepo[] = this.repoChildren(repo);
    const row: RepoTreeRow = new RepoTreeRow();
    row.repo = repo;
    row.depth = depth;
    row.hasChildren = children.length > 0;
    out.push(row);
    if (!this.has(this.collapsedRepoTree, repo.root)) {
      for (const c of children) {
        this.appendRepoTree(c, depth + 1, out);
      }
    }
  }

  private toggleRepoTree(repoRoot: string): void {
    if (this.has(this.collapsedRepoTree, repoRoot)) {
      this.collapsedRepoTree = this.without(this.collapsedRepoTree, repoRoot);
    } else {
      this.collapsedRepoTree = this.append(this.collapsedRepoTree, repoRoot);
    }
  }

  private repoTreeKey(row: RepoTreeRow): string {
    return row.repo.root + '|' + row.depth.toString() + '|'
      + (this.has(this.collapsedRepoTree, row.repo.root) ? 'c' : 'e') + '|'
      + (this.activeRepoRoot === row.repo.root ? 'a' : '-') + '|'
      + row.repo.changes.length.toString() + '|' + this.headLabel(row.repo, true);
  }

  private repoChevron(repo: ScmRepo, expandable: boolean): string {
    if (!expandable) {
      return '';
    }
    return this.has(this.collapsedRepoTree, repo.root) ? '\u25B8' : '\u25BE';
  }

  private repoDisplayName(repo: ScmRepo): string {
    const base: string = baseName(repo.root);
    return base.length > 0 ? base : repo.rel;
  }

  private openRepoContext(kind: string, repo: ScmRepo, path: string, staged: boolean,
                          dir: boolean, group: string, windowY: number): void {
    this.menuKind = kind;
    this.menuRepoRoot = repo.root;
    this.menuPath = path;
    this.menuStaged = staged;
    this.menuDir = dir;
    this.menuGroup = group;
    this.menuHover = '';
    this.menuY = Math.min(Math.max(4, windowY - this.panelTopY), Math.max(4, this.panelH - 200));
  }

  private closeMenu(): void {
    this.menuKind = '';
    this.menuHover = '';
  }



  private onInputChange(root: string, text: string): void {
    this.setMessage(root, text);
  }

  private onInputFocus(root: string, focused: boolean): void {
    if (focused) {
      this.inputFocused = true;
      this.selectRepo(root);
      AppStorage.setOrCreate('scmInputFocused', true);
    } else {
      this.inputFocused = false;
      AppStorage.setOrCreate('scmInputFocused', false);
    }
  }

  private branchStatusIcon(repo: ScmRepo): string {
    if (repo.branch.length > 0) {
      return '\u2387';
    }
    return '\u2299';
  }

  private syncText(repo: ScmRepo): string {
    if (repo.behind > 0 || repo.ahead > 0) {
      return repo.behind.toString() + '\u2193 ' + repo.ahead.toString() + '\u2191';
    }
    return '';
  }

  @Builder RepoIcon(selected: boolean) {
    Stack() {
      Row()
        .width(11)
        .height(2)
        .backgroundColor(selected ? '#C5C5C5' : '#A0A0A0')
        .borderRadius(1)
        .position({ x: 2, y: 2 })
      Row()
        .width(13)
        .height(10)
        .border({ width: 1, color: selected ? '#D0D0D0' : '#A0A0A0' })
        .borderRadius(1)
        .position({ x: 1, y: 4 })
      if (selected) {
        Text('\u2713').fontFamily(this.uiFontFamily)
          .fontSize(8)
          .fontColor('#FFFFFF')
          .position({ x: 4, y: 4 })
      }
    }
    .width(16)
    .height(16)
  }

  @Builder FolderIcon() {
    Stack() {
      Row()
        .width(8)
        .height(2)
        .backgroundColor('#A0A0A0')
        .position({ x: 2, y: 3 })
      Row()
        .width(12)
        .height(9)
        .border({ width: 1, color: '#A0A0A0' })
        .borderRadius(1)
        .position({ x: 1, y: 5 })
    }
    .width(16)
    .height(16)
  }

  @Builder HeaderButton(glyph: string, key: string, action: () => void) {
    Text(glyph).fontFamily(this.uiFontFamily)
      .fontSize(15)
      .fontColor('#C5C5C5')
      .width(24)
      .height(24)
      .textAlign(TextAlign.Center)
      .borderRadius(3)
      .backgroundColor(this.hoverKey === key ? '#3C3C3C' : '#00000000')
      .onHover((isHover: boolean) => {
        if (isHover) {
          this.hoverKey = key;
        } else if (this.hoverKey === key) {
          this.hoverKey = '';
        }
      })
      .onClick(action)
  }

  @Builder TitleMenu() {
    Menu() {
      MenuItem({ content: (!this.treeView ? '\u2713 ' : '    ') + 'View as List' })
        .onClick(() => {
          if (this.treeView) {
            this.toggleTreeView();
          }
        })
      MenuItem({ content: (this.treeView ? '\u2713 ' : '    ') + 'View as Tree' })
        .onClick(() => {
          if (!this.treeView) {
            this.toggleTreeView();
          }
        })
      MenuItem({ content: (this.sortKey === 'name' ? '\u2713 ' : '    ') + 'Sort Changes by Name' })
        .onClick(() => {
          this.setSortKey('name');
        })
      MenuItem({ content: (this.sortKey === 'path' ? '\u2713 ' : '    ') + 'Sort Changes by Path' })
        .onClick(() => {
          this.setSortKey('path');
        })
      MenuItem({ content: (this.sortKey === 'status' ? '\u2713 ' : '    ') + 'Sort Changes by Status' })
        .onClick(() => {
          this.setSortKey('status');
        })
      MenuItem({ content: 'Collapse All' })
        .onClick(() => {
          this.collapseAll();
        })
      MenuItem({ content: 'Expand All' })
        .onClick(() => {
          this.expandAll();
        })
      MenuItem({ content: 'Commit' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.commit(r, false, false, false);
          }
        })
      MenuItem({ content: 'Commit (Amend)' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.commit(r, true, false, false);
          }
        })
      MenuItem({ content: 'Commit (Signed Off)' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.commit(r, false, true, false);
          }
        })
      MenuItem({ content: 'Undo Last Commit' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.undoCommit(r);
          }
        })
      MenuItem({ content: 'Stage All Changes' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.stageAll(r);
          }
        })
      MenuItem({ content: 'Unstage All Changes' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.unstageAll(r);
          }
        })
      MenuItem({ content: 'Discard All Changes' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.discardAll(r);
          }
        })
      MenuItem({ content: 'Stash Changes' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.stashPrompt(r, false, false);
          }
        })
      MenuItem({ content: 'Stash (Include Untracked)' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.stashPrompt(r, true, false);
          }
        })
      MenuItem({ content: 'Stash Staged Changes' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.stashPrompt(r, false, true);
          }
        })
      MenuItem({ content: 'Pop Latest Stash' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.stashPop(r, true);
          }
        })
      MenuItem({ content: 'Apply Latest Stash' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.stashPop(r, false);
          }
        })
      MenuItem({ content: 'Drop Latest Stash' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.stashDropLatest(r);
          }
        })
      MenuItem({ content: 'Pull' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.pullRepo(r);
          }
        })
      MenuItem({ content: 'Push' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.pushRepo(r);
          }
        })
      MenuItem({ content: 'Fetch' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.fetchRepo(r, false);
          }
        })
      MenuItem({ content: 'Fetch (Prune)' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.fetchRepo(r, true);
          }
        })
      MenuItem({ content: 'Create Branch...' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.createBranch(r);
          }
        })
      MenuItem({ content: 'Checkout to...' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.checkoutRef(r);
          }
        })
      MenuItem({ content: 'Rename Branch...' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.renameBranch(r);
          }
        })
      MenuItem({ content: 'Create Tag...' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.createTag(r);
          }
        })
      MenuItem({ content: 'Git History' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.onOpenHistory(r.root);
          }
        })
      MenuItem({ content: 'Hide Repository' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.hideRepo(r);
          }
        })
      if (this.hiddenRepos.length > 0) {
        MenuItem({ content: 'Show Hidden Repositories (' + this.hiddenRepos.length.toString() + ')' })
          .onClick(() => {
            this.showHiddenRepos();
          })
      }
      MenuItem({ content: 'Refresh' })
        .onClick(() => {
          this.reload();
        })
    }
  }

  @Builder RepoMenu(repo: ScmRepo) {
    Menu() {
      MenuItem({ content: 'Commit' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.commit(repo, false, false, false);
        })
      MenuItem({ content: 'Commit (Amend)' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.commit(repo, true, false, false);
        })
      MenuItem({ content: 'Commit (Signed Off)' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.commit(repo, false, true, false);
        })
      MenuItem({ content: 'Undo Last Commit' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.undoCommit(repo);
        })
      MenuItem({ content: 'Stage All Changes' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.stageAll(repo);
        })
      MenuItem({ content: 'Unstage All Changes' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.unstageAll(repo);
        })
      MenuItem({ content: 'Discard All Changes' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.discardAll(repo);
        })
      MenuItem({ content: 'Stash Changes' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.stashPrompt(repo, false, false);
        })
      MenuItem({ content: 'Stash (Include Untracked)' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.stashPrompt(repo, true, false);
        })
      MenuItem({ content: 'Stash Staged Changes' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.stashPrompt(repo, false, true);
        })
      MenuItem({ content: 'Pop Latest Stash' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.stashPop(repo, true);
        })
      MenuItem({ content: 'Apply Latest Stash' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.stashPop(repo, false);
        })
      MenuItem({ content: 'Drop Latest Stash' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.stashDropLatest(repo);
        })
      MenuItem({ content: 'Pull' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.pullRepo(repo);
        })
      MenuItem({ content: 'Push' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.pushRepo(repo);
        })
      MenuItem({ content: 'Fetch' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.fetchRepo(repo, false);
        })
      MenuItem({ content: 'Fetch (Prune)' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.fetchRepo(repo, true);
        })
      MenuItem({ content: 'Create Branch...' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.createBranch(repo);
        })
      MenuItem({ content: 'Checkout to...' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.checkoutRef(repo);
        })
      MenuItem({ content: 'Rename Branch...' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.renameBranch(repo);
        })
      MenuItem({ content: 'Create Tag...' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.createTag(repo);
        })
      MenuItem({ content: 'Git History' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.onOpenHistory(repo.root);
        })
      MenuItem({ content: 'Copy Path' })
        .onClick(() => {
          this.copyText(repo.root);
        })
      MenuItem({ content: 'Hide Repository' })
        .onClick(() => {
          this.hideRepo(repo);
        })
      MenuItem({ content: 'Refresh' })
        .onClick(() => {
          this.refreshRepo(repo.root);
        })
    }
  }

  @Builder CommitButtonMenu(repo: ScmRepo) {
    Menu() {
      MenuItem({ content: 'Commit' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.commit(repo, false, false, false);
        })
      MenuItem({ content: 'Commit (Amend)' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.commit(repo, true, false, false);
        })
      MenuItem({ content: 'Commit (Signed Off)' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.commit(repo, false, true, false);
        })
    }
  }

  @Builder RepoGraphGlyph() {
    Stack() {
      Row()
        .width(1)
        .height(14)
        .backgroundColor('#C5C5C5')
        .position({ x: 7, y: 3 })
      Row()
        .width(6)
        .height(1)
        .backgroundColor('#C5C5C5')
        .position({ x: 8, y: 9 })
      Row()
        .width(5)
        .height(5)
        .borderRadius(3)
        .backgroundColor('#C5C5C5')
        .position({ x: 5, y: 2 })
      Row()
        .width(5)
        .height(5)
        .borderRadius(3)
        .backgroundColor('#C5C5C5')
        .position({ x: 5, y: 13 })
      Row()
        .width(5)
        .height(5)
        .borderRadius(3)
        .backgroundColor('#C5C5C5')
        .position({ x: 14, y: 7 })
    }
    .width(20)
    .height(20)
  }

  @Builder RepoStatusActions(repo: ScmRepo, full: boolean) {
    Row() {
      Row() {
        Text(this.branchStatusIcon(repo)).fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#C5C5C5')
        Text(this.headLabel(repo, true)).fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#CCCCCC')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 120 })
          .margin({ left: 3 })
      }
      .height(20)
      .padding({ left: 3, right: 4 })
      .borderRadius(3)
      .backgroundColor(this.hoverKey === repo.root + '|bh' ? '#3C3C3C' : '#00000000')
      .onHover((isHover: boolean) => {
        const k: string = repo.root + '|bh';
        if (isHover) {
          this.hoverKey = k;
        } else if (this.hoverKey === k) {
          this.hoverKey = '';
        }
      })
      .bindTips('Checkout / Switch Branch')
      .bindPopup(this.checkoutAnchorKey === (repo.root + (full ? '|changes' : '|repo')), {
        builder: this.CheckoutDropdown,
        placement: Placement.BottomLeft,
        enableArrow: true,
        popupColor: C_SIDEBAR,
        radius: 6,
        mask: false,
        autoCancel: true,
        backgroundBlurStyle: BlurStyle.NONE,
        onStateChange: (e) => {
          if (!e.isVisible && this.checkoutAnchorKey === (repo.root + (full ? '|changes' : '|repo'))) {
            this.closeCheckout();
          }
        }
      })
      .onClick(() => {
        this.selectRepo(repo.root);
        this.checkoutRef(repo, full ? 'changes' : 'repo');
      })

      if (this.syncText(repo).length > 0) {
        Text(this.syncText(repo)).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#CCCCCC')
          .margin({ left: 4 })
      }

      Text('\u27F3').fontFamily(this.uiFontFamily)
        .fontSize(14)
        .fontColor('#C5C5C5')
        .width(22)
        .height(22)
        .textAlign(TextAlign.Center)
        .borderRadius(3)
        .backgroundColor(this.hoverKey === repo.root + '|sync' ? '#3C3C3C' : '#00000000')
        .onHover((isHover: boolean) => {
          const k: string = repo.root + '|sync';
          if (isHover) {
            this.hoverKey = k;
          } else if (this.hoverKey === k) {
            this.hoverKey = '';
          }
        })
        .bindTips('Sync (Pull & Push)')
        .onClick(() => {
          this.selectRepo(repo.root);
          this.syncRepo(repo);
        })

      Row() {
        this.RepoGraphGlyph()
      }
      .width(22)
      .height(22)
      .justifyContent(FlexAlign.Center)
      .borderRadius(3)
      .backgroundColor(this.hoverKey === repo.root + '|graph' ? '#3C3C3C' : '#00000000')
      .onHover((isHover: boolean) => {
        const k: string = repo.root + '|graph';
        if (isHover) {
          this.hoverKey = k;
        } else if (this.hoverKey === k) {
          this.hoverKey = '';
        }
      })
      .bindTips('Git Graph')
      .onClick(() => {
        this.selectRepo(repo.root);
        this.onOpenHistory(repo.root);
      })

      if (full) {
        Text('\u2713').fontFamily(this.uiFontFamily)
          .fontSize(14)
          .fontColor(this.hasChanges(repo) ? '#C5C5C5' : '#5A5A5A')
          .width(22)
          .height(22)
          .textAlign(TextAlign.Center)
          .borderRadius(3)
          .backgroundColor(this.hoverKey === repo.root + '|commit' ? '#3C3C3C' : '#00000000')
          .onHover((isHover: boolean) => {
            const k: string = repo.root + '|commit';
            if (isHover) {
              this.hoverKey = k;
            } else if (this.hoverKey === k) {
              this.hoverKey = '';
            }
          })
          .bindTips('Commit')
          .onClick(() => {
            this.selectRepo(repo.root);
            this.commit(repo, false, false, false);
          })

        Text('\u21BB').fontFamily(this.uiFontFamily)
          .fontSize(14)
          .fontColor('#C5C5C5')
          .width(22)
          .height(22)
          .textAlign(TextAlign.Center)
          .borderRadius(3)
          .backgroundColor(this.hoverKey === repo.root + '|refresh' ? '#3C3C3C' : '#00000000')
          .onHover((isHover: boolean) => {
            const k: string = repo.root + '|refresh';
            if (isHover) {
              this.hoverKey = k;
            } else if (this.hoverKey === k) {
              this.hoverKey = '';
            }
          })
          .bindTips('Refresh Status')
          .onClick(() => {
            this.selectRepo(repo.root);
            this.refreshRepo(repo.root);
          })
      }

      Text('\u22EF').fontFamily(this.uiFontFamily)
        .fontSize(14)
        .fontColor('#C5C5C5')
        .width(22)
        .height(22)
        .textAlign(TextAlign.Center)
        .borderRadius(3)
        .backgroundColor(this.hoverKey === repo.root + '|more' ? '#3C3C3C' : '#00000000')
        .onHover((isHover: boolean) => {
          const k: string = repo.root + '|more';
          if (isHover) {
            this.hoverKey = k;
          } else if (this.hoverKey === k) {
            this.hoverKey = '';
          }
        })
        .bindTips('More Actions')
        .bindMenu(this.RepoMenu(repo))
    }
    .height(22)
  }

  @Builder RepoTreeRowView(row: RepoTreeRow) {
    Row() {
      if (row.depth > 0) {
        Row()
          .width(row.depth * 14)
          .height('100%')
          .border({ width: { left: 1 }, color: '#333333' })
      }
      Text(this.repoChevron(row.repo, row.hasChildren)).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#C5C5C5')
        .width(16)
        .textAlign(TextAlign.Center)
        .onClick((e: ClickEvent) => {
          if (row.hasChildren) {
            this.toggleRepoTree(row.repo.root);
          }
        })
      this.RepoIcon(this.activeRepoRoot === row.repo.root)
      Text(this.repoDisplayName(row.repo)).fontFamily(this.uiFontFamily)
        .fontSize(13)
        .fontWeight(this.activeRepoRoot === row.repo.root ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.activeRepoRoot === row.repo.root ? '#FFFFFF' : '#D0D0D0')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ left: 6 })
        .layoutWeight(1)
      this.RepoStatusActions(row.repo, false)
    }
    .width('100%')
    .height(22)
    .padding({ left: 8 + row.depth * 0, right: 12 })
    .backgroundColor(this.activeRepoRoot === row.repo.root ? C_SELECTED : '#00000000')
    .onClick(() => {
      this.selectRepo(row.repo.root);
    })
  }

  @Builder RepositoriesSection() {
    Column() {
      Row() {
        Text(this.repoSectionOpen ? '\u25BE' : '\u25B8').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#C5C5C5')
          .width(16)
          .textAlign(TextAlign.Center)
        Text('REPOSITORIES').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(C_TEXT)
          .layoutWeight(1)
      }
      .width('100%')
      .height(22)
      .padding({ left: 12, right: 12 })
      .onClick(() => {
        this.repoSectionOpen = !this.repoSectionOpen;
      })

      if (this.repoSectionOpen) {
        ForEach(this.repoTreeRows(), (row: RepoTreeRow) => {
          this.RepoTreeRowView(row)
        }, (row: RepoTreeRow) => this.repoTreeKey(row))
      }
    }
    .width('100%')
  }

  @Builder GroupHeader(repo: ScmRepo, group: string, title: string) {
    Row() {
      Row() {
        Text(this.isGroupOpen(repo.root, group) ? '\u25BE' : '\u25B8').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#C5C5C5')
          .width(16)
          .textAlign(TextAlign.Center)
        Text(title).fontFamily(this.uiFontFamily)
          .fontSize(13)
          .fontColor(C_TEXT)
          .layoutWeight(1)
      }
      .layoutWeight(1)
      .height('100%')
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.selectRepo(repo.root);
        this.toggleGroup(repo.root, group);
      })

      if (this.hoverKey === this.groupHoverKey(repo.root, group)) {
        if (group !== 'merge') {
          Text('\u21C4').fontFamily(this.uiFontFamily)
            .fontSize(13)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.openGroupChanges(repo, group);
            })
        }
        if (group === 'working') {
          Text('\u21BA').fontFamily(this.uiFontFamily)
            .fontSize(13)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.discardGroup(repo, group);
            })
          Text('\u002B').fontFamily(this.uiFontFamily)
            .fontSize(14)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.stageAll(repo);
            })
        } else if (group === 'index') {
          Text('\u2212').fontFamily(this.uiFontFamily)
            .fontSize(14)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.unstageAll(repo);
            })
        } else if (group === 'merge') {
          Text('\u002B').fontFamily(this.uiFontFamily)
            .fontSize(14)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.stageAll(repo);
            })
        }
      }

      Text(this.groupBadge(repo, group).toString()).fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
        .backgroundColor(C_BLUE)
        .borderRadius(9)
        .padding({ left: 6, right: 6, top: 1, bottom: 1 })
        .margin({ left: 4 })
    }
    .width('100%')
    .height(22)
    .padding({ left: 24, right: 12 })
    .onHover((isHover: boolean) => {
      const k: string = this.groupHoverKey(repo.root, group);
      if (isHover) {
        this.hoverKey = k;
      } else if (this.hoverKey === k) {
        this.hoverKey = '';
      }
    })
  }

  @Builder FileRowView(repo: ScmRepo, group: string, c: GitChange) {
    Row() {
      Text(fileGlyph(c.path)).fontFamily(this.uiFontFamily)
        .fontSize(fileGlyph(c.path).length > 2 || fileGlyph(c.path) === '<>' ? 10 : 11)
        .fontWeight(FontWeight.Medium)
        .fontColor(fileGlyphColor(c.path))
        .width(18)
        .textAlign(TextAlign.Center)
      Text(fileBase(c.path)).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#CCCCCC')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (!this.treeView && fileDir(c.path).length > 0) {
        Text(fileDir(c.path)).fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor(C_MUTED)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 6 })
          .layoutWeight(1)
      } else {
        Blank()
      }

      if (this.hoverKey === this.fileKey(repo.root, group, c.path)) {
        if (group !== 'merge') {
          Text('\u2192').fontFamily(this.uiFontFamily)
            .fontSize(13)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.openFile(repo.root, c.path);
            })
        }
        if (group === 'index') {
          Text('\u2212').fontFamily(this.uiFontFamily)
            .fontSize(14)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.unstage(repo, c);
            })
        } else if (group === 'merge') {
          Text('\u002B').fontFamily(this.uiFontFamily)
            .fontSize(14)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.stage(repo, c);
            })
        } else {
          Text('\u21BA').fontFamily(this.uiFontFamily)
            .fontSize(13)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.discard(repo, c);
            })
          Text('\u002B').fontFamily(this.uiFontFamily)
            .fontSize(14)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.stage(repo, c);
            })
        }
      }

      Text(this.statusFor(c, group)).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor(statusColor(this.statusFor(c, group)))
        .width(20)
        .textAlign(TextAlign.End)
        .margin({ left: 2 })
    }
    .width('100%')
    .height(22)
    .padding({ left: 27, right: 12 })
    .backgroundColor(this.selectedKey === this.fileKey(repo.root, group, c.path)
      ? C_SELECTED
      : (this.hoverKey === this.fileKey(repo.root, group, c.path) ? C_HOVER : '#00000000'))
    .onHover((isHover: boolean) => {
      const k: string = this.fileKey(repo.root, group, c.path);
      if (isHover) {
        this.hoverKey = k;
      } else if (this.hoverKey === k) {
        this.hoverKey = '';
      }
    })
    .onMouse((e: MouseEvent) => {
      if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
        e.stopPropagation();
        this.openRepoContext('file', repo, c.path, group === 'index', false, group, e.windowY);
      }
    })
    .onClick(() => {
      this.openDiff(repo, c, group);
    })
  }

  @Builder DirRowView(repo: ScmRepo, group: string, row: ScmRow) {
    Row() {
      Text(this.isDirCollapsed(repo.root, group, row.path) ? '\u25B8' : '\u25BE').fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor('#C5C5C5')
        .width(14)
        .textAlign(TextAlign.Center)
      this.FolderIcon()
      Text(row.name).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#CCCCCC')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ left: 4 })
        .layoutWeight(1)
      if (this.hoverKey === this.dirRowKey(repo.root, group, row.path)) {
        if (group === 'index') {
          Text('\u2212').fontFamily(this.uiFontFamily)
            .fontSize(14)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.unstageFolder(repo, row.path);
            })
        } else if (group === 'merge') {
          Text('\u002B').fontFamily(this.uiFontFamily)
            .fontSize(14)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.stageFolder(repo, row.path);
            })
        } else {
          Text('\u21BA').fontFamily(this.uiFontFamily)
            .fontSize(13)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.discardFolder(repo, row.path);
            })
          Text('\u002B').fontFamily(this.uiFontFamily)
            .fontSize(14)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.stageFolder(repo, row.path);
            })
        }
      }
      Text(row.count.toString()).fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor(C_MUTED)
    }
    .width('100%')
    .height(22)
    .padding({ left: 27 + row.depth * 12, right: 12 })
    .backgroundColor(this.hoverKey === this.dirRowKey(repo.root, group, row.path) ? C_HOVER : '#00000000')
    .onClick(() => {
      this.selectRepo(repo.root);
      this.toggleDir(repo.root, group, row.path);
    })
    .onHover((isHover: boolean) => {
      const k: string = this.dirRowKey(repo.root, group, row.path);
      if (isHover) {
        this.hoverKey = k;
      } else if (this.hoverKey === k) {
        this.hoverKey = '';
      }
    })
    .onMouse((e: MouseEvent) => {
      if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
        e.stopPropagation();
        this.openRepoContext('folder', repo, row.path, group === 'index', true, group, e.windowY);
      }
    })
  }

  @Builder RowView(repo: ScmRepo, group: string, row: ScmRow) {
    if (row.isDir) {
      this.DirRowView(repo, group, row)
    } else {
      this.FileRowView(repo, group, row.change)
    }
  }

  @Builder GroupSection(repo: ScmRepo, group: string, title: string) {
    Column() {
      this.GroupHeader(repo, group, title)
      if (this.isGroupOpen(repo.root, group)) {
        ForEach(this.sectionRows(repo, group), (row: ScmRow) => {
          this.RowView(repo, group, row)
        }, (row: ScmRow) => this.changeKey(repo, group, row))
      }
    }
    .width('100%')
  }

  @Builder CommitButton(repo: ScmRepo) {
    Row() {
      Row() {
        Text('\u2713 Commit').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor(this.hasChanges(repo) && !this.busy ? '#FFFFFF' : '#8A9AA0')
      }
      .layoutWeight(1)
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.selectRepo(repo.root);
        this.commit(repo, false, false, false);
      })

      Row()
        .width(1)
        .height(14)
        .backgroundColor('#FFFFFF33')

      Stack({ alignContent: Alignment.Center }) {
        Text('\u25BE').fontFamily(this.uiFontFamily)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.hasChanges(repo) && !this.busy ? '#FFFFFF' : '#8A9AA0')
      }
      .width(28)
      .height('100%')
      .bindMenu(this.CommitButtonMenu(repo))
    }
    .width('100%')
    .height(28)
    .backgroundColor(this.hasChanges(repo) && !this.busy ? C_PRIMARY : C_PRIMARY_OFF)
    .borderRadius(2)
  }

  @Builder ValidationBox(repoRoot: string) {
    if (this.problem.length > 0 && this.problemRepo === repoRoot) {
      Row() {
        Text(this.problem).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('\u2715').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#FFFFFF')
          .width(20)
          .height(20)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.problem = '';
            this.problemRepo = '';
          })
      }
      .width('100%')
      .padding({ left: 8, right: 4, top: 5, bottom: 5 })
      .backgroundColor('#5A1D1D')
      .border({ width: 1, color: '#BE1100' })
      .margin({ top: 2 })
    }
  }

  @Builder RepoBody(repo: ScmRepo) {
    if (!repo.loaded) {
      Row() {
        Text(repo.problem.length > 0 ? repo.problem : 'Loading...').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor(C_MUTED)
          .padding({ left: 27, top: 4, bottom: 4 })
      }
      .width('100%')
    } else if (repo.problem.length > 0) {
      Text(repo.problem).fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor('#FF8080')
        .width('100%')
        .padding({ left: 27, right: 12, top: 4, bottom: 4 })
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    } else {
      ScmInputBox({
        repoRoot: repo.root,
        branch: this.branchDisplay(repo),
        initial: this.messageOf(repo.root),
        clearRoot: this.clearRoot,
        clearNonce: this.clearNonce,
        inputEnabled: this.canEditMessage(),
        onChange: (root: string, text: string) => {
          this.onInputChange(root, text);
        },
        onCommit: (root: string) => {
          const r: ScmRepo | undefined = this.repoByRoot(root);
          if (r !== undefined) {
            this.commit(r, false, false, false);
          }
        },
        onFocusChanged: (root: string, focused: boolean) => {
          this.onInputFocus(root, focused);
        }
      })
      Row() {
        this.CommitButton(repo)
      }
      .width('100%')
      .padding({ left: 27, right: 12, top: 4, bottom: 4 })

      Column() {
        this.ValidationBox(repo.root)
      }
      .width('100%')
      .padding({ left: 27, right: 12 })

      if (this.mergeChanges(repo).length > 0) {
        this.GroupSection(repo, 'merge', 'Merge Changes')
      }
      if (this.stagedChanges(repo).length > 0) {
        this.GroupSection(repo, 'index', 'Staged Changes')
      }
      if (this.unstagedChanges(repo).length > 0) {
        this.GroupSection(repo, 'working', 'Changes')
      }
    }
  }

  private repoByRoot(root: string): ScmRepo | undefined {
    for (const r of this.repos) {
      if (r.root === root) {
        return r;
      }
    }
    return undefined;
  }

  @Builder RepoChangesHeader(repo: ScmRepo) {
    Row() {
      Row() {
        Text(this.isCollapsed(repo.root) ? '\u25B8' : '\u25BE').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#C5C5C5')
          .width(16)
          .textAlign(TextAlign.Center)
        this.RepoIcon(this.activeRepoRoot === repo.root)
        Text(this.repoDisplayName(repo)).fontFamily(this.uiFontFamily)
          .fontSize(13)
          .fontWeight(this.activeRepoRoot === repo.root ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.activeRepoRoot === repo.root ? '#FFFFFF' : '#D0D0D0')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 6 })
          .layoutWeight(1)
      }
      .layoutWeight(1)
      .height('100%')
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.selectRepo(repo.root);
        this.toggleCollapsed(repo.root);
      })

      this.RepoStatusActions(repo, true)
    }
    .width('100%')
    .height(22)
    .padding({ left: 12, right: 12 })
    .backgroundColor(this.activeRepoRoot === repo.root ? C_SELECTED : '#00000000')
    .onHover((isHover: boolean) => {
      const k: string = this.repoHoverKey(repo.root);
      if (isHover) {
        this.hoverKey = k;
      } else if (this.hoverKey === k) {
        this.hoverKey = '';
      }
    })
    .onMouse((e: MouseEvent) => {
      if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
        e.stopPropagation();
        this.openRepoContext('repo', repo, '', false, true, '', e.windowY);
      }
    })
  }

  @Builder ChangesSection() {
    Column() {
      Row() {
        Text(this.changesSectionOpen ? '\u25BE' : '\u25B8').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#C5C5C5')
          .width(16)
          .textAlign(TextAlign.Center)
        Text('CHANGES').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(C_TEXT)
          .layoutWeight(1)
      }
      .width('100%')
      .height(22)
      .padding({ left: 12, right: 12 })
      .onClick(() => {
        this.changesSectionOpen = !this.changesSectionOpen;
      })

      if (this.changesSectionOpen) {
        if (this.visibleCount() > 1) {
          ForEach(this.visibleRepos(), (repo: ScmRepo) => {
            Column() {
              this.RepoChangesHeader(repo)
              if (!this.isCollapsed(repo.root)) {
                this.RepoBody(repo)
              }
            }
            .width('100%')
          }, (repo: ScmRepo) => this.repoKey(repo))
        } else if (this.visibleCount() === 1) {
          this.RepoBody(this.visibleRepos()[0])
        }
      }
    }
    .width('100%')
  }

  @Builder GraphSection() {
    Column() {
      Row() {
        Text(this.graphOpen ? '\u25B8' : '\u25B8').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#C5C5C5')
          .width(16)
          .textAlign(TextAlign.Center)
        Text('GRAPH').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(C_TEXT)
          .layoutWeight(1)
      }
      .width('100%')
      .height(24)
      .padding({ left: 12, right: 12 })
      .border({ width: { top: 1 }, color: C_BORDER })
      .onClick(() => {
        const r: ScmRepo | undefined = this.activeRepo();
        if (r !== undefined) {
          this.selectRepo(r.root);
          this.onOpenHistory(r.root);
        }
      })
    }
    .width('100%')
  }

  @Builder MenuItemRow(key: string, label: string, action: () => void) {
    Row() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#DCDCDC')
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(26)
    .padding({ left: 12, right: 12 })
    .backgroundColor(this.menuHover === key ? C_MENU_HOVER : '#00000000')
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.menuHover = key;
      } else if (this.menuHover === key) {
        this.menuHover = '';
      }
    })
    .onClick(() => {
      this.closeMenu();
      action();
    })
  }

  @Builder MenuDivider() {
    Row()
      .width('100%')
      .height(1)
      .backgroundColor('#3F3F46')
      .margin({ top: 4, bottom: 4 })
  }

  @Builder ContextMenuPopup() {
    Column() {
      if (this.menuKind === 'file') {
        this.MenuItemRow('openChange', 'Open Changes', () => {
          const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
          if (r !== undefined) {
            this.openDiff(r, this.findChange(r, this.menuGroup, this.menuPath), this.menuGroup);
          }
        })
        if (!this.menuStaged && this.menuGroup !== 'merge') {
          this.MenuItemRow('openFile', 'Open File', () => {
            this.openFile(this.menuRepoRoot, this.menuPath);
          })
        }
        this.MenuDivider()
        if (this.menuGroup === 'index') {
          this.MenuItemRow('unstage', 'Unstage Changes', () => {
            const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
            if (r !== undefined) {
              this.unstage(r, this.findChange(r, 'index', this.menuPath));
            }
          })
        } else if (this.menuGroup === 'merge') {
          this.MenuItemRow('stage', 'Stage Changes', () => {
            const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
            if (r !== undefined) {
              this.stage(r, this.findChange(r, 'merge', this.menuPath));
            }
          })
        } else {
          this.MenuItemRow('stage', 'Stage Changes', () => {
            const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
            if (r !== undefined) {
              this.stage(r, this.findChange(r, 'working', this.menuPath));
            }
          })
          this.MenuItemRow('discard', 'Discard Changes', () => {
            const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
            if (r !== undefined) {
              this.discard(r, this.findChange(r, 'working', this.menuPath));
            }
          })
        }
        this.MenuDivider()
        this.MenuItemRow('copyPath', 'Copy Path', () => {
          this.copyText(this.menuRepoRoot + '/' + this.menuPath);
        })
        this.MenuItemRow('copyRel', 'Copy Relative Path', () => {
          this.copyText(this.menuPath);
        })
        this.MenuItemRow('reveal', 'Reveal in File Explorer', () => {
          this.onReveal(this.menuRepoRoot + '/' + this.menuPath);
        })
      } else if (this.menuKind === 'folder') {
        if (this.menuGroup === 'index') {
          this.MenuItemRow('unstageFolder', 'Unstage Changes', () => {
            const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
            if (r !== undefined) {
              this.unstageFolder(r, this.menuPath);
            }
          })
        } else if (this.menuGroup === 'merge') {
          this.MenuItemRow('stageFolder', 'Stage Changes', () => {
            const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
            if (r !== undefined) {
              this.stageFolder(r, this.menuPath);
            }
          })
        } else {
          this.MenuItemRow('stageFolder', 'Stage Changes', () => {
            const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
            if (r !== undefined) {
              this.stageFolder(r, this.menuPath);
            }
          })
          this.MenuItemRow('discardFolder', 'Discard Changes', () => {
            const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
            if (r !== undefined) {
              this.discardFolder(r, this.menuPath);
            }
          })
        }
        this.MenuDivider()
        this.MenuItemRow('copyPath', 'Copy Path', () => {
          this.copyText(this.menuRepoRoot + '/' + this.menuPath);
        })
        this.MenuItemRow('copyRel', 'Copy Relative Path', () => {
          this.copyText(this.menuPath);
        })
      } else if (this.menuKind === 'repo') {
        if (this.repoByRoot(this.menuRepoRoot) !== undefined) {
          this.MenuItemRow('repoCommit', 'Commit', () => {
            this.menuCommit(false, false, false);
          })
          this.MenuItemRow('repoAmend', 'Commit (Amend)', () => {
            this.menuCommit(true, false, false);
          })
          this.MenuItemRow('repoStageAll', 'Stage All Changes', () => {
            this.menuStageAll();
          })
          this.MenuItemRow('repoUnstageAll', 'Unstage All Changes', () => {
            this.menuUnstageAll();
          })
          this.MenuItemRow('repoDiscardAll', 'Discard All Changes', () => {
            this.menuDiscardAll();
          })
          this.MenuDivider()
          this.MenuItemRow('repoPull', 'Pull', () => {
            this.menuPull();
          })
          this.MenuItemRow('repoPush', 'Push', () => {
            this.menuPush();
          })
          this.MenuItemRow('repoFetch', 'Fetch', () => {
            this.menuFetch();
          })
          this.MenuItemRow('repoSync', 'Sync', () => {
            this.menuSync();
          })
          this.MenuDivider()
          this.MenuItemRow('repoBranch', 'Create Branch...', () => {
            this.menuCreateBranch();
          })
          this.MenuItemRow('repoHistory', 'Git History', () => {
            this.menuHistory();
          })
          this.MenuItemRow('repoCopy', 'Copy Path', () => {
            this.copyText(this.menuRepoRoot);
          })
          this.MenuItemRow('repoHide', 'Hide Repository', () => {
            this.menuHideRepo();
          })
          this.MenuItemRow('repoRefresh', 'Refresh', () => {
            this.menuRefresh();
          })
        }
      }
    }
    .width(230)
    .padding({ top: 4, bottom: 4 })
    .backgroundColor(C_SIDEBAR)
    .border({ width: 1, color: '#454545' })
    .borderRadius(6)
    .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
    .position({ x: Math.max(4, this.panelW - 234), y: this.menuY })
  }


  private menuCommit(amend: boolean, signoff: boolean, noVerify: boolean): void {
    const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
    if (r !== undefined) {
      this.selectRepo(r.root);
      this.commit(r, amend, signoff, noVerify);
    }
  }

  private menuStageAll(): void {
    const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
    if (r !== undefined) {
      this.selectRepo(r.root);
      this.stageAll(r);
    }
  }

  private menuUnstageAll(): void {
    const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
    if (r !== undefined) {
      this.selectRepo(r.root);
      this.unstageAll(r);
    }
  }

  private menuDiscardAll(): void {
    const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
    if (r !== undefined) {
      this.selectRepo(r.root);
      this.discardAll(r);
    }
  }

  private menuPull(): void {
    const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
    if (r !== undefined) {
      this.selectRepo(r.root);
      this.pullRepo(r);
    }
  }

  private menuPush(): void {
    const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
    if (r !== undefined) {
      this.selectRepo(r.root);
      this.pushRepo(r);
    }
  }

  private menuFetch(): void {
    const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
    if (r !== undefined) {
      this.selectRepo(r.root);
      this.fetchRepo(r, false);
    }
  }

  private menuSync(): void {
    const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
    if (r !== undefined) {
      this.selectRepo(r.root);
      this.syncRepo(r);
    }
  }

  private menuCreateBranch(): void {
    const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
    if (r !== undefined) {
      this.selectRepo(r.root);
      this.createBranch(r);
    }
  }

  private menuHistory(): void {
    const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
    if (r !== undefined) {
      this.selectRepo(r.root);
      this.onOpenHistory(r.root);
    }
  }

  private menuHideRepo(): void {
    const r: ScmRepo | undefined = this.repoByRoot(this.menuRepoRoot);
    if (r !== undefined) {
      this.hideRepo(r);
    }
  }

  private menuRefresh(): void {
    this.refreshRepo(this.menuRepoRoot);
  }

  private findChange(repo: ScmRepo, group: string, path: string): GitChange {
    for (const c of this.groupChanges(repo, group)) {
      if (c.path === path) {
        return c;
      }
    }
    return new GitChange();
  }

  @Builder CheckoutDropdown() {
    Column() {
      Row() {
        Text('Checkout to...').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#E0E0E0')
          .layoutWeight(1)
        Text(baseName(this.checkoutRepoRoot)).fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#8A8A8A')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 120 })
      }
      .width('100%')
      .margin({ bottom: 6 })
      TextInput({ text: this.checkoutFilter, placeholder: 'Filter branches and tags' })
        .id('scm-checkout-filter')
        .fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor('#E0E0E0')
        .placeholderColor('#7A7A7A')
        .backgroundColor('#3C3C3C')
        .height(26)
        .width('100%')
        .padding({ left: 6, right: 6, top: 0, bottom: 0 })
        .borderRadius(3)
        .onChange((v: string) => {
          this.checkoutFilter = v;
        })
        .onSubmit(() => {
          const list: CheckoutItem[] = this.filteredCheckoutItems();
          if (list.length === 1) {
            this.checkoutSelect(list[0]);
          }
        })
      if (this.checkoutLoading) {
        Text('Loading branches...').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#8A8A8A')
          .width('100%')
          .padding({ top: 12, bottom: 12 })
          .textAlign(TextAlign.Center)
      } else if (this.checkoutProblem.length > 0) {
        Text(this.checkoutProblem).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#FF8080')
          .width('100%')
          .padding({ top: 10, bottom: 6 })
          .maxLines(3)
      } else if (this.filteredCheckoutItems().length === 0) {
        Text(this.checkoutItems.length === 0 ? 'No branches or tags found.' : 'No matching refs')
          .fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#8A8A8A')
          .width('100%')
          .padding({ top: 12, bottom: 12 })
          .textAlign(TextAlign.Center)
      } else {
        Scroll() {
          Column() {
            ForEach(this.filteredCheckoutItems(), (it: CheckoutItem) => {
              Row() {
                Text(this.checkoutGlyph(it.kind)).fontFamily(this.uiFontFamily)
                  .fontSize(11)
                  .fontColor(it.kind === 'tag' ? '#E2C08D' : '#4FC1FF')
                  .width(20)
                Text(it.name).fontFamily(this.uiFontFamily)
                  .fontSize(12)
                  .fontColor('#D8D8D8')
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (it.current) {
                  Text('current').fontFamily(this.uiFontFamily)
                    .fontSize(9)
                    .fontColor('#73C991')
                } else if (it.remote) {
                  Text('remote').fontFamily(this.uiFontFamily)
                    .fontSize(9)
                    .fontColor('#8A8A8A')
                }
              }
              .width('100%')
              .height(26)
              .padding({ left: 6, right: 6 })
              .borderRadius(3)
              .onHover((isHover: boolean) => {
                this.menuHover = isHover ? ('checkout:' + it.kind + ':' + it.name) : '';
              })
              .backgroundColor(this.menuHover === ('checkout:' + it.kind + ':' + it.name)
                ? C_MENU_HOVER : '#00000000')
              .onClick(() => {
                this.checkoutSelect(it);
              })
            }, (it: CheckoutItem) => it.kind + ':' + it.name)
          }
          .width('100%')
        }
        .width('100%')
        .height(this.checkoutListHeight())
        .margin({ top: 6 })
        .align(Alignment.TopStart)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.None, { alwaysEnabled: false })
      }
    }
    .width(280)
    .padding({ left: 8, right: 8, top: 8, bottom: 8 })
  }

  @Builder PromptDialog() {
    Row() {
      Column() {
        Text(this.promptTitle).fontFamily(this.uiFontFamily)
          .fontSize(14)
          .fontColor('#E0E0E0')
          .width('100%')
          .margin({ bottom: 8 })
        TextInput({ text: this.promptValue, placeholder: this.promptPlaceholder })
          .id('scm-prompt-input')
          .fontFamily(this.uiFontFamily)
          .fontSize('12vp')
          .fontColor('#E0E0E0')
          .placeholderColor('#7A7A7A')
          .backgroundColor('#3C3C3C')
          .height(30)
          .width('100%')
          .borderRadius(3)
          .onChange((v: string) => {
            this.promptValue = v;
          })
        Row() {
          Text('Cancel').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#E0E0E0')
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .backgroundColor('#3A3D41')
            .borderRadius(2)
            .margin({ right: 8 })
            .onClick(() => {
              this.closePrompt();
            })
          Text('OK').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .backgroundColor(C_PRIMARY)
            .borderRadius(2)
            .onClick(() => {
              this.submitPrompt();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .margin({ top: 12 })
      }
      .width(300)
      .padding(14)
      .backgroundColor(C_SIDEBAR)
      .border({ width: 1, color: '#454545' })
      .borderRadius(6)
      .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('#88000000')
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        Row() {
          Text('SOURCE CONTROL').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor(C_TEXT)
            .layoutWeight(1)
          this.HeaderButton(this.allFolded ? '\u229E' : '\u229F', 'title-collapse', () => {
            this.toggleAllCollapsed();
          })
          Text('\u22EF').fontFamily(this.uiFontFamily)
            .fontSize(15)
            .fontColor('#C5C5C5')
            .width(24)
            .height(24)
            .textAlign(TextAlign.Center)
            .borderRadius(3)
            .backgroundColor(this.hoverKey === 'title-more' ? '#3C3C3C' : '#00000000')
            .onHover((isHover: boolean) => {
              if (isHover) {
                this.hoverKey = 'title-more';
              } else if (this.hoverKey === 'title-more') {
                this.hoverKey = '';
              }
            })
            .bindMenu(this.TitleMenu())
        }
        .width('100%')
        .height(35)
        .padding({ left: 12, right: 6 })
        .backgroundColor(C_SIDEBAR)
        .border({ width: { bottom: 1 }, color: C_BORDER })

        if (this.problem.length > 0 && this.problemRepo.length === 0) {
          Text(this.problem).fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#FF8080')
            .width('100%')
            .padding({ left: 12, right: 12, top: 4, bottom: 4 })
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        if (this.scanning) {
          Row() {
            Text('Scanning repositories...').fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor(C_MUTED)
              .padding({ left: 12, top: 8 })
          }
          .width('100%')
        } else if (this.visibleCount() === 0 && this.loaded) {
          if (this.hiddenRepos.length > 0 && this.repos.length > 0) {
            Column() {
              Text('All repositories are hidden.').fontFamily(this.uiFontFamily)
                .fontSize(12)
                .fontColor(C_MUTED)
                .width('100%')
                .textAlign(TextAlign.Center)
              Text('Show Hidden Repositories').fontFamily(this.uiFontFamily)
                .fontSize(12)
                .fontColor('#FFFFFF')
                .padding({ left: 14, right: 14, top: 6, bottom: 6 })
                .backgroundColor(C_PRIMARY)
                .borderRadius(2)
                .margin({ top: 12 })
                .onClick(() => {
                  this.showHiddenRepos();
                })
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 24 })
            .alignItems(HorizontalAlign.Center)
          } else if (this.notRepo) {
            Column() {
              Text('No source control providers registered.').fontFamily(this.uiFontFamily)
                .fontSize(12)
                .fontColor(C_MUTED)
                .width('100%')
                .textAlign(TextAlign.Center)
              Text('Initialize Repository').fontFamily(this.uiFontFamily)
                .fontSize(12)
                .fontColor('#FFFFFF')
                .padding({ left: 14, right: 14, top: 6, bottom: 6 })
                .backgroundColor(C_PRIMARY)
                .borderRadius(2)
                .margin({ top: 12 })
                .onClick(() => {
                  this.initRepo();
                })
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 24 })
            .alignItems(HorizontalAlign.Center)
          }
        } else if (this.visibleCount() > 0) {
          Scroll() {
            Column() {
              if (this.loaded) {
                this.RepositoriesSection()
              }
              this.ChangesSection()
              this.GraphSection()
            }
            .width('100%')
          }
          .layoutWeight(1)
          .width('100%')
          .align(Alignment.TopStart)
          .scrollBar(BarState.Auto)
          .edgeEffect(EdgeEffect.None, { alwaysEnabled: false })
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(C_SIDEBAR)

      Row()
        .width(1)
        .height(1)
        .position({ x: 4, y: 4 })
        .opacity(0)
        .bindPopup(this.checkoutAnchorKey === (this.checkoutRepoRoot + '|fallback'), {
          builder: this.CheckoutDropdown,
          placement: Placement.BottomLeft,
          enableArrow: false,
          popupColor: C_SIDEBAR,
          radius: 6,
          mask: false,
          autoCancel: true,
          backgroundBlurStyle: BlurStyle.NONE,
          onStateChange: (e) => {
            if (!e.isVisible && this.checkoutAnchorKey === (this.checkoutRepoRoot + '|fallback')) {
              this.closeCheckout();
            }
          }
        })

      if (this.menuKind.length > 0) {
        Row()
          .width('100%')
          .height('100%')
          .backgroundColor('#01000000')
          .onMouse((e: MouseEvent) => {
            if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
              e.stopPropagation();
              this.closeMenu();
            }
          })
          .onClick(() => {
            this.closeMenu();
          })
        this.ContextMenuPopup()
      }

      if (this.promptOpen) {
        this.PromptDialog()
      }


    }
    .width('100%')
    .height('100%')
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.panelW = Number(newValue.width);
      this.panelH = Number(newValue.height);
      this.panelTopY = Number(newValue.globalPosition.y);
    })
  }
}
