import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  GitApi, GitChange, GitStatusInfo, gitErrorText, scanGitRoots
} from '../common/GitProtocol';
import { baseName, localPathOf } from '../common/LocalFs';
import { HistoryStore } from '../common/HistoryStore';

const TAG: string = 'ORStudio';

function statusColor(ch: string): string {
  if (ch === 'M') {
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
  ahead: number = 0;
  behind: number = 0;
  changes: GitChange[] = [];
  loaded: boolean = false;
  problem: string = '';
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
  change: GitChange = new GitChange();
}

@Component
export struct ScmPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop @Watch('onRootChanged') root: string = '';
  onOpenDiff: (repo: string, commit: string, file: string, staged: boolean,
               untracked: boolean) => void
    = (repo: string, commit: string, file: string, staged: boolean, untracked: boolean) => {};
  onOpenHistory: (repo: string) => void = (repo: string) => {};
  onState: (repo: string, branch: string, count: number) => void
    = (repo: string, branch: string, count: number) => {};

  @State repos: ScmRepo[] = [];
  @State activeRepoRoot: string = '';
  @State hiddenRepos: string[] = [];
  @State collapsedRepos: string[] = [];
  @State stagedClosed: string[] = [];
  @State changesClosed: string[] = [];
  @State collapsedDirs: string[] = [];
  @State treeView: boolean = AppStorage.get<boolean>('scmTreeView') === true;
  @State message: string = '';
  @State busy: boolean = false;
  @State loaded: boolean = false;
  @State scanning: boolean = false;
  @State problem: string = '';
  @State notRepo: boolean = false;
  @State hoverKey: string = '';
  @State hoverSection: string = '';
  @State hoverRepo: string = '';

  private reloadGen: number = 0;
  private localRoot: string = '';

  aboutToAppear(): void {
    this.hiddenRepos = HistoryStore.instance().scmHiddenRepos();
    this.reload();
  }

  onRootChanged(): void {
    this.message = '';
    this.reload();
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

  private isHidden(path: string): boolean {
    return this.has(this.hiddenRepos, path);
  }

  private isCollapsed(path: string): boolean {
    return this.has(this.collapsedRepos, path);
  }

  private isStagedOpen(path: string): boolean {
    return !this.has(this.stagedClosed, path);
  }

  private isChangesOpen(path: string): boolean {
    return !this.has(this.changesClosed, path);
  }

  private toggleCollapsed(path: string): void {
    if (this.isCollapsed(path)) {
      this.collapsedRepos = this.without(this.collapsedRepos, path);
    } else {
      this.collapsedRepos = this.append(this.collapsedRepos, path);
    }
  }

  private toggleStaged(path: string): void {
    if (this.isStagedOpen(path)) {
      this.stagedClosed = this.append(this.stagedClosed, path);
    } else {
      this.stagedClosed = this.without(this.stagedClosed, path);
    }
  }

  private toggleChanges(path: string): void {
    if (this.isChangesOpen(path)) {
      this.changesClosed = this.append(this.changesClosed, path);
    } else {
      this.changesClosed = this.without(this.changesClosed, path);
    }
  }

  private copyList(list: string[]): string[] {
    const out: string[] = [];
    for (const s of list) {
      out.push(s);
    }
    return out;
  }

  private dirKey(repoRoot: string, staged: boolean, path: string): string {
    return repoRoot + '|' + (staged ? 's:' : 'u:') + path;
  }

  private isDirCollapsed(repoRoot: string, staged: boolean, path: string): boolean {
    return this.has(this.collapsedDirs, this.dirKey(repoRoot, staged, path));
  }

  private toggleDir(repoRoot: string, staged: boolean, path: string): void {
    const key: string = this.dirKey(repoRoot, staged, path);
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

  private buildTree(changes: GitChange[]): ScmTreeNode[] {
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
    this.sortTree(roots);
    return roots;
  }

  private sortTree(nodes: ScmTreeNode[]): void {
    nodes.sort((a: ScmTreeNode, b: ScmTreeNode) => {
      if (a.isDir !== b.isDir) {
        return a.isDir ? -1 : 1;
      }
      return a.name.localeCompare(b.name);
    });
    for (const n of nodes) {
      if (n.isDir) {
        this.sortTree(n.children);
      }
    }
  }

  private flattenTree(nodes: ScmTreeNode[], repoRoot: string, staged: boolean,
                      depth: number, out: ScmRow[]): void {
    for (const n of nodes) {
      const row: ScmRow = new ScmRow();
      row.isDir = n.isDir;
      row.path = n.path;
      row.name = n.name;
      row.count = n.count;
      row.depth = depth;
      row.change = n.change;
      out.push(row);
      if (n.isDir && !this.isDirCollapsed(repoRoot, staged, n.path)) {
        this.flattenTree(n.children, repoRoot, staged, depth + 1, out);
      }
    }
  }

  private sectionRows(repo: ScmRepo, staged: boolean): ScmRow[] {
    const changes: GitChange[] = staged ? this.stagedChanges(repo) : this.unstagedChanges(repo);
    const out: ScmRow[] = [];
    if (!this.treeView) {
      for (const c of changes) {
        const row: ScmRow = new ScmRow();
        row.isDir = false;
        row.path = c.path;
        row.name = fileBase(c.path);
        row.depth = 0;
        row.change = c;
        out.push(row);
      }
      return out;
    }
    this.flattenTree(this.buildTree(changes), repo.root, staged, 0, out);
    return out;
  }

  private collectDirKeys(repoRoot: string, staged: boolean, changes: GitChange[],
                         out: string[]): void {
    for (const c of changes) {
      const parts: string[] = c.path.split('/');
      let prefix: string = '';
      for (let i: number = 0; i < parts.length - 1; i++) {
        prefix = prefix.length > 0 ? prefix + '/' + parts[i] : parts[i];
        const key: string = this.dirKey(repoRoot, staged, prefix);
        if (!this.has(out, key)) {
          out.push(key);
        }
      }
    }
  }

  private collapseAll(): void {
    const roots: string[] = [];
    for (const r of this.repos) {
      if (!this.isHidden(r.root)) {
        roots.push(r.root);
      }
    }
    const dirs: string[] = [];
    for (const r of this.repos) {
      if (!this.isHidden(r.root)) {
        this.collectDirKeys(r.root, true, this.stagedChanges(r), dirs);
        this.collectDirKeys(r.root, false, this.unstagedChanges(r), dirs);
      }
    }
    this.collapsedRepos = this.copyList(roots);
    this.stagedClosed = this.copyList(roots);
    this.changesClosed = this.copyList(roots);
    this.collapsedDirs = dirs;
  }

  private expandAll(): void {
    this.collapsedRepos = [];
    this.stagedClosed = [];
    this.changesClosed = [];
    this.collapsedDirs = [];
  }

  private rowKey(repo: ScmRepo, staged: boolean, row: ScmRow): string {
    if (row.isDir) {
      const open: string = this.isDirCollapsed(repo.root, staged, row.path) ? 'c' : 'o';
      return 'd:' + repo.root + '|' + (staged ? 's:' : 'u:') + row.path + '|' + open;
    }
    return 'f:' + repo.root + '|' + (staged ? 's:' : 'u:') + row.path + '|'
      + row.change.x + row.change.y;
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
    let n: number = 0;
    for (const r of this.repos) {
      if (!this.isHidden(r.root)) {
        n += 1;
      }
    }
    return n;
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
      const old: string = this.activeRepoRoot;
      this.activeRepoRoot = vis.length > 0 ? vis[0].root : '';
      if (old !== this.activeRepoRoot) {
        this.message = '';
      }
    }
  }

  private selectRepo(root: string): void {
    if (this.activeRepoRoot !== root) {
      this.activeRepoRoot = root;
      this.message = '';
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
      active !== undefined ? active.branch : '', total);
  }

  private reload(): void {
    const gen: number = this.reloadGen + 1;
    this.reloadGen = gen;
    const raw: string = this.root;
    this.message = '';
    this.problem = '';
    this.busy = false;
    this.notRepo = false;
    this.hoverKey = '';
    this.hoverSection = '';
    this.hoverRepo = '';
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
    this.activeRepoRoot = '';
    this.loaded = false;
    this.scanning = true;
    this.notifyState();
    this.loadRepos(gen, local);
  }

  private async loadRepos(gen: number, local: string): Promise<void> {
    let found: string[] = [];
    try {
      found = scanGitRoots(local);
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

    for (let i: number = 0; i < candidates.length; i++) {
      if (gen !== this.reloadGen) {
        return;
      }
      if (i > 0) {
        await yieldUi();
        if (gen !== this.reloadGen) {
          return;
        }
      }
      const c: string = candidates[i];
      if (this.isHidden(c)) {
        continue;
      }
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

  private refreshRepo(root: string): void {
    if (root.length === 0) {
      return;
    }
    const gen: number = this.reloadGen;
    GitApi.statusProject(root).then((info: GitStatusInfo) => {
      if (gen !== this.reloadGen) {
        return;
      }
      this.applyStatus(root, info);
    }).catch((e: Object) => {
      if (gen !== this.reloadGen) {
        return;
      }
      this.problem = gitErrorText(e);
    });
  }

  private hideRepo(repo: ScmRepo): void {
    if (this.isHidden(repo.root)) {
      return;
    }
    const next: string[] = this.append(this.hiddenRepos, repo.root);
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

  private placeholderText(): string {
    const r: ScmRepo | undefined = this.activeRepo();
    const b: string = r !== undefined && r.branch.length > 0 ? r.branch : 'HEAD';
    return "Message (Ctrl+Enter to commit on '" + b + "')";
  }

  private activeLabel(): string {
    const r: ScmRepo | undefined = this.activeRepo();
    if (r === undefined) {
      return '';
    }
    return r.rel + (r.branch.length > 0 ? '  \u2387 ' + r.branch : '');
  }

  private canEditMessage(): boolean {
    const r: ScmRepo | undefined = this.activeRepo();
    return r !== undefined && r.loaded && r.problem.length === 0 && !this.busy;
  }

  private stagedChanges(repo: ScmRepo): GitChange[] {
    return repo.changes.filter((c: GitChange) => c.isStaged());
  }

  private unstagedChanges(repo: ScmRepo): GitChange[] {
    return repo.changes.filter((c: GitChange) => c.hasWorktree());
  }

  private activeStaged(): GitChange[] {
    const r: ScmRepo | undefined = this.activeRepo();
    return r !== undefined ? this.stagedChanges(r) : [];
  }

  private canCommit(): boolean {
    const r: ScmRepo | undefined = this.activeRepo();
    return r !== undefined && r.loaded && r.problem.length === 0 && !this.busy
      && this.message.trim().length > 0 && this.activeStaged().length > 0;
  }

  private fail(e: Object): void {
    this.busy = false;
    this.problem = gitErrorText(e);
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
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.problem = '';
    GitApi.stage(repo.root, c.path).then(() => {
      this.busy = false;
      this.refreshRepo(repo.root);
    }).catch((e: Object) => {
      this.fail(e);
    });
  }

  private unstage(repo: ScmRepo, c: GitChange): void {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.problem = '';
    GitApi.unstage(repo.root, c.path).then(() => {
      this.busy = false;
      this.refreshRepo(repo.root);
    }).catch((e: Object) => {
      this.fail(e);
    });
  }

  private stageAll(repo: ScmRepo): void {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.problem = '';
    GitApi.stageAll(repo.root).then(() => {
      this.busy = false;
      this.refreshRepo(repo.root);
    }).catch((e: Object) => {
      this.fail(e);
    });
  }

  private unstageAll(repo: ScmRepo): void {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.problem = '';
    GitApi.unstageAll(repo.root).then(() => {
      this.busy = false;
      this.refreshRepo(repo.root);
    }).catch((e: Object) => {
      this.fail(e);
    });
  }

  private discard(repo: ScmRepo, c: GitChange): void {
    if (this.busy) {
      return;
    }
    AlertDialog.show({
      title: 'Discard Changes',
      message: "Are you sure you want to discard changes in '" + c.path + "'?",
      primaryButton: {
        value: 'Discard Changes',
        action: () => {
          this.busy = true;
          this.problem = '';
          GitApi.discard(repo.root, c.path, c.isUntracked()).then(() => {
            this.busy = false;
            this.refreshRepo(repo.root);
          }).catch((e: Object) => {
            this.fail(e);
          });
        }
      },
      secondaryButton: {
        value: 'Cancel',
        action: () => {}
      }
    });
  }

  private commit(): void {
    if (this.busy) {
      return;
    }
    const repo: ScmRepo | undefined = this.activeRepo();
    if (repo === undefined) {
      return;
    }
    const msg: string = this.message.trim();
    if (msg.length === 0) {
      this.problem = 'Enter a commit message';
      return;
    }
    if (this.stagedChanges(repo).length === 0) {
      this.problem = 'Stage changes before committing';
      return;
    }
    this.busy = true;
    this.problem = '';
    GitApi.commit(repo.root, msg).then(() => {
      this.busy = false;
      this.message = '';
      this.refreshRepo(repo.root);
    }).catch((e: Object) => {
      this.fail(e);
    });
  }

  private openDiff(repo: ScmRepo, c: GitChange, staged: boolean): void {
    if (repo.root.length === 0) {
      return;
    }
    this.selectRepo(repo.root);
    if (staged) {
      this.onOpenDiff(repo.root, GitApi.INDEX, c.path, true, false);
    } else if (c.isUntracked()) {
      this.onOpenDiff(repo.root, GitApi.UNTRACKED, c.path, false, true);
    } else {
      this.onOpenDiff(repo.root, GitApi.WORKTREE, c.path, false, false);
    }
  }

  private hoverRowKey(repo: ScmRepo, staged: boolean, c: GitChange): string {
    return repo.root + '|' + (staged ? 's:' : 'u:') + c.path;
  }

  private sectionKey(repo: ScmRepo, key: string): string {
    return repo.root + '|' + key;
  }

  private changeKey(repo: ScmRepo, c: GitChange, staged: boolean): string {
    return repo.root + '|' + (staged ? 's:' : 'u:') + c.path + '|' + c.x + c.y;
  }

  private repoKey(repo: ScmRepo): string {
    const staged: number = this.stagedChanges(repo).length;
    return repo.root + '|' + (repo.loaded ? '1' : '0') + '|' + repo.branch + '|'
      + repo.changes.length.toString() + '|' + staged.toString() + '|'
      + (this.isCollapsed(repo.root) ? 'c' : 'e') + '|'
      + (this.isStagedOpen(repo.root) ? 'o' : 'x') + '|'
      + (this.isChangesOpen(repo.root) ? 'o' : 'x') + '|'
      + (this.treeView ? 't' : 'l') + '|' + this.collapsedDirs.length.toString()
      + '|' + repo.problem;
  }

  @Builder TitleMenu() {
    Menu() {
      MenuItem({ content: this.treeView ? 'View as List' : 'View as Tree' })
        .onClick(() => {
          this.toggleTreeView();
        })
      MenuItem({ content: 'Collapse All' })
        .onClick(() => {
          this.collapseAll();
        })
      MenuItem({ content: 'Expand All' })
        .onClick(() => {
          this.expandAll();
        })
      MenuItem({ content: 'Git History' })
        .onClick(() => {
          const r: ScmRepo | undefined = this.activeRepo();
          if (r !== undefined) {
            this.onOpenHistory(r.root);
          }
        })
      if (this.activeRepo() !== undefined) {
        MenuItem({ content: 'Hide Repository' })
          .onClick(() => {
            const r: ScmRepo | undefined = this.activeRepo();
            if (r !== undefined) {
              this.hideRepo(r);
            }
          })
      }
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

  @Builder SectionHeader(repo: ScmRepo, key: string, title: string, actionLabel: string,
                         action: () => void) {
    Row() {
      Row() {
        Text((key === 'staged' ? this.isStagedOpen(repo.root) : this.isChangesOpen(repo.root))
          ? '\u25BE' : '\u25B8').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#C5C5C5')
          .width(16)
          .textAlign(TextAlign.Center)
        Text(title).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor('#CCCCCC')
          .layoutWeight(1)
        Text((key === 'staged' ? this.stagedChanges(repo).length : this.unstagedChanges(repo).length)
          .toString()).fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#C5C5C5')
          .padding({ left: 5, right: 5, top: 1, bottom: 1 })
          .backgroundColor('#4D4D4D')
          .borderRadius(9)
      }
      .layoutWeight(1)
      .height('100%')
      .onClick(() => {
        this.selectRepo(repo.root);
        if (key === 'staged') {
          this.toggleStaged(repo.root);
        } else {
          this.toggleChanges(repo.root);
        }
      })
      if (this.hoverSection === this.sectionKey(repo, key) && actionLabel.length > 0
        && (key === 'staged' ? this.stagedChanges(repo).length : this.unstagedChanges(repo).length) > 0) {
        Text(actionLabel).fontFamily(this.uiFontFamily)
          .fontSize(14)
          .fontColor('#C5C5C5')
          .width(20)
          .height(20)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            action();
          })
      }
    }
    .width('100%')
    .height(22)
    .padding({ left: 8, right: 6 })
    .onHover((isHover: boolean) => {
      const sk: string = this.sectionKey(repo, key);
      if (isHover) {
        this.hoverSection = sk;
      } else if (this.hoverSection === sk) {
        this.hoverSection = '';
      }
    })
  }

  private dirHoverKey(repo: ScmRepo, staged: boolean, path: string): string {
    return repo.root + '|' + (staged ? 's:' : 'u:') + 'd:' + path;
  }

  @Builder FileRow(repo: ScmRepo, c: GitChange, staged: boolean, depth: number) {
    Row() {
      Row() {
        Text(c.statusChar()).fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor(statusColor(c.statusChar()))
          .width(18)
        Text(fileBase(c.path)).fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#D0D0D0')
          .maxLines(1)
        if (!this.treeView && fileDir(c.path).length > 0) {
          Text(fileDir(c.path)).fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#858585')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .margin({ left: 8 })
        } else {
          Text('').fontFamily(this.uiFontFamily)
            .layoutWeight(1)
        }
      }
      .layoutWeight(1)
      .height('100%')
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.openDiff(repo, c, staged);
      })

      if (this.hoverKey === this.hoverRowKey(repo, staged, c)) {
        if (staged) {
          Text('\u2212').fontFamily(this.uiFontFamily)
            .fontSize(13)
            .fontColor('#C5C5C5')
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.unstage(repo, c);
            })
        } else {
          if (c.y === 'M' || c.y === 'D' || c.isUntracked()) {
            Text('\u21BA').fontFamily(this.uiFontFamily)
              .fontSize(12)
              .fontColor('#C5C5C5')
              .width(22)
              .height(22)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                this.discard(repo, c);
              })
          }
          Text('+').fontFamily(this.uiFontFamily)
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
    }
    .width('100%')
    .height(22)
    .padding({ left: 8 + depth * 12, right: 4 })
    .backgroundColor(this.hoverKey === this.hoverRowKey(repo, staged, c) ? '#2A2D2E' : '#00000000')
    .onHover((isHover: boolean) => {
      const hk: string = this.hoverRowKey(repo, staged, c);
      if (isHover) {
        this.hoverKey = hk;
      } else if (this.hoverKey === hk) {
        this.hoverKey = '';
      }
    })
  }

  @Builder DirRow(repo: ScmRepo, staged: boolean, row: ScmRow) {
    Row() {
      Text(this.isDirCollapsed(repo.root, staged, row.path) ? '\u25B8' : '\u25BE').fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#C5C5C5')
        .width(16)
        .textAlign(TextAlign.Center)
      Text(row.name).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#C8C8C8')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Text(row.count.toString()).fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#8A8A8A')
    }
    .width('100%')
    .height(22)
    .padding({ left: 8 + row.depth * 12, right: 8 })
    .backgroundColor(this.hoverKey === this.dirHoverKey(repo, staged, row.path)
      ? '#2A2D2E' : '#00000000')
    .onClick(() => {
      this.selectRepo(repo.root);
      this.toggleDir(repo.root, staged, row.path);
    })
    .onHover((isHover: boolean) => {
      const hk: string = this.dirHoverKey(repo, staged, row.path);
      if (isHover) {
        this.hoverKey = hk;
      } else if (this.hoverKey === hk) {
        this.hoverKey = '';
      }
    })
  }

  @Builder ScmRowView(repo: ScmRepo, staged: boolean, row: ScmRow) {
    if (row.isDir) {
      this.DirRow(repo, staged, row)
    } else {
      this.FileRow(repo, row.change, staged, row.depth)
    }
  }

  @Builder RepoContextMenu(repo: ScmRepo) {
    Menu() {
      MenuItem({ content: 'Open History' })
        .onClick(() => {
          this.selectRepo(repo.root);
          this.onOpenHistory(repo.root);
        })
    }
  }

  @Builder RepoHeader(repo: ScmRepo) {
    Row() {
      Row() {
        Text(this.isCollapsed(repo.root) ? '\u25B8' : '\u25BE').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#C5C5C5')
          .width(16)
          .textAlign(TextAlign.Center)
        Text(repo.rel).fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.activeRepoRoot === repo.root ? '#FFFFFF' : '#D0D0D0')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (repo.branch.length > 0) {
          Text(repo.branch).fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor('#8A8A8A')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ left: 6 })
        }
        if (!repo.loaded) {
          Text('\u2026').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#8A8A8A')
            .margin({ left: 6 })
        } else if (repo.changes.length > 0) {
          Text(repo.changes.length.toString()).fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor('#FFFFFF')
            .backgroundColor('#007ACC')
            .borderRadius(9)
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .margin({ left: 6 })
        }
        Blank()
        Text('\u2298').fontFamily(this.uiFontFamily)
          .fontSize(13)
          .fontColor(this.hoverRepo === repo.root ? '#FFFFFF' : '#9A9A9A')
          .width(22)
          .height(22)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.hideRepo(repo);
          })
      }
      .layoutWeight(1)
      .height('100%')
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.selectRepo(repo.root);
        this.toggleCollapsed(repo.root);
      })
    }
    .width('100%')
    .height(24)
    .padding({ left: 4, right: 4 })
    .backgroundColor(this.activeRepoRoot === repo.root ? '#2A2D2E' : '#00000000')
    .border({
      width: { left: this.activeRepoRoot === repo.root ? 2 : 0 },
      color: '#0097FB'
    })
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.hoverRepo = repo.root;
      } else if (this.hoverRepo === repo.root) {
        this.hoverRepo = '';
      }
    })
    .bindContextMenu(this.RepoContextMenu(repo), ResponseType.RightClick | ResponseType.LongPress)
  }

  @Builder RepoBody(repo: ScmRepo) {
    if (!repo.loaded) {
      Row() {
        Text(repo.problem.length > 0 ? repo.problem : 'Loading...').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#8F8F8F')
          .padding({ left: 14, top: 2, bottom: 4 })
      }
      .width('100%')
    } else if (repo.problem.length > 0) {
      Text(repo.problem).fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor('#FF8080')
        .width('100%')
        .padding({ left: 14, right: 8, top: 2, bottom: 4 })
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    } else {
      if (this.stagedChanges(repo).length > 0) {
        this.SectionHeader(repo, 'staged', 'Staged Changes', '\u2212', () => {
          this.unstageAll(repo);
        })
        if (this.isStagedOpen(repo.root)) {
          ForEach(this.sectionRows(repo, true), (row: ScmRow) => {
            this.ScmRowView(repo, true, row)
          }, (row: ScmRow) => this.rowKey(repo, true, row))
        }
      }
      this.SectionHeader(repo, 'changes', 'Changes', '+', () => {
        this.stageAll(repo);
      })
      if (this.isChangesOpen(repo.root)) {
        if (this.unstagedChanges(repo).length === 0) {
          Text('No changes').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#8F8F8F')
            .width('100%')
            .padding({ left: 14, top: 2, bottom: 4 })
        }
        ForEach(this.sectionRows(repo, false), (row: ScmRow) => {
          this.ScmRowView(repo, false, row)
        }, (row: ScmRow) => this.rowKey(repo, false, row))
      }
    }
  }

  @Builder SingleRepoList(repo: ScmRepo) {
    List() {
      if (!repo.loaded) {
        ListItem() {
          Row() {
            Text(repo.problem.length > 0 ? repo.problem : 'Loading...').fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor('#8F8F8F')
              .padding({ left: 14, top: 2, bottom: 4 })
          }
          .width('100%')
        }
      } else if (repo.problem.length > 0) {
        ListItem() {
          Text(repo.problem).fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#FF8080')
            .width('100%')
            .padding({ left: 14, right: 8, top: 2, bottom: 4 })
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      } else {
        if (this.stagedChanges(repo).length > 0) {
          ListItem() {
            this.SectionHeader(repo, 'staged', 'Staged Changes', '\u2212', () => {
              this.unstageAll(repo);
            })
          }
          if (this.isStagedOpen(repo.root)) {
            ForEach(this.sectionRows(repo, true), (row: ScmRow) => {
              ListItem() {
                this.ScmRowView(repo, true, row)
              }
            }, (row: ScmRow) => this.rowKey(repo, true, row))
          }
        }
        ListItem() {
          this.SectionHeader(repo, 'changes', 'Changes', '+', () => {
            this.stageAll(repo);
          })
        }
        if (this.isChangesOpen(repo.root)) {
          if (this.unstagedChanges(repo).length === 0) {
            ListItem() {
              Text('No changes').fontFamily(this.uiFontFamily)
                .fontSize(11)
                .fontColor('#8F8F8F')
                .padding({ left: 14, top: 2, bottom: 4 })
            }
          }
          ForEach(this.sectionRows(repo, false), (row: ScmRow) => {
            ListItem() {
              this.ScmRowView(repo, false, row)
            }
          }, (row: ScmRow) => this.rowKey(repo, false, row))
        }
      }
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Auto)
  }

  @Builder MultiRepoList() {
    List() {
      ForEach(this.visibleRepos(), (repo: ScmRepo) => {
        ListItem() {
          Column() {
            this.RepoHeader(repo)
            if (!this.isCollapsed(repo.root)) {
              this.RepoBody(repo)
            }
          }
          .width('100%')
        }
      }, (repo: ScmRepo) => this.repoKey(repo))
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Auto)
  }

  build() {
    Column() {
      Row() {
        Text('SOURCE CONTROL').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#CCCCCC')
          .layoutWeight(1)
        Text('\u229F').fontFamily(this.uiFontFamily)
          .fontSize(15)
          .fontColor('#C5C5C5')
          .width(24)
          .height(24)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.collapseAll();
          })
        Text('\u229E').fontFamily(this.uiFontFamily)
          .fontSize(15)
          .fontColor('#C5C5C5')
          .width(24)
          .height(24)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.expandAll();
          })
        Text('\u22EF').fontFamily(this.uiFontFamily)
          .fontSize(15)
          .fontColor('#C5C5C5')
          .width(24)
          .height(24)
          .textAlign(TextAlign.Center)
          .bindMenu(this.TitleMenu())
        Text('\u21BB').fontFamily(this.uiFontFamily)
          .fontSize(15)
          .fontColor('#C5C5C5')
          .width(24)
          .height(24)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.reload();
          })
      }
      .width('100%')
      .height(35)
      .padding({ left: 12, right: 6 })
      .backgroundColor('#252526')
      .border({ width: { bottom: 1 }, color: '#2B2B2B' })

      Column() {
        if (this.visibleCount() > 1) {
          Text(this.activeLabel()).fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor('#8A8A8A')
            .width('100%')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ bottom: 4 })
        }
        TextArea({ text: this.message, placeholder: this.placeholderText() })
          .id('git-commit-message')
          .fontSize('11vp')
          .fontColor('#D0D0D0')
          .placeholderColor('#7A7A7A')
          .backgroundColor('#3C3C3C')
          .width('100%')
          .height(48)
          .padding({ left: 8, right: 8, top: 5, bottom: 5 })
          .borderRadius(2)
          .enabled(this.canEditMessage())
          .onChange((v: string) => {
            this.message = v;
          })
        Text('\u2713 Commit').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor(this.canCommit() ? '#FFFFFF' : '#9D9D9D')
          .width('100%')
          .height(28)
          .textAlign(TextAlign.Center)
          .backgroundColor(this.canCommit() ? '#0E639C' : '#3A3D41')
          .borderRadius(2)
          .margin({ top: 4 })
          .onClick(() => {
            this.commit();
          })
      }
      .width('100%')
      .padding({ left: 8, right: 8, top: 8, bottom: 6 })

      if (this.problem.length > 0) {
        Text(this.problem).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#FF8080')
          .width('100%')
          .padding({ left: 10, right: 8, bottom: 4 })
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }

      if (this.scanning) {
        Row() {
          Text('Scanning repositories...').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#8F8F8F')
            .padding({ left: 14, top: 4 })
        }
        .width('100%')
      } else if (this.visibleCount() === 0 && this.loaded) {
        if (this.hiddenRepos.length > 0 && this.repos.length > 0) {
          Column() {
            Text('All repositories are hidden.').fontFamily(this.uiFontFamily)
              .fontSize(12)
              .fontColor('#8F8F8F')
              .width('100%')
              .textAlign(TextAlign.Center)
            Text('Show Hidden Repositories').fontFamily(this.uiFontFamily)
              .fontSize(12)
              .fontColor('#FFFFFF')
              .padding({ left: 14, right: 14, top: 6, bottom: 6 })
              .backgroundColor('#0E639C')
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
              .fontColor('#8F8F8F')
              .width('100%')
              .textAlign(TextAlign.Center)
            Text('Initialize Repository').fontFamily(this.uiFontFamily)
              .fontSize(12)
              .fontColor('#FFFFFF')
              .padding({ left: 14, right: 14, top: 6, bottom: 6 })
              .backgroundColor('#0E639C')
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
      } else if (this.visibleCount() === 1) {
        this.SingleRepoList(this.visibleRepos()[0])
      } else if (this.visibleCount() > 1) {
        this.MultiRepoList()
      } else {
        Blank()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#252526')
  }
}
