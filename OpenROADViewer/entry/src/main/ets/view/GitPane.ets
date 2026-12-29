import { hilog } from '@kit.PerformanceAnalysisKit';
import { pasteboard } from '@kit.BasicServicesKit';
import {
  GitApi, GitCommit, GitDetail, GitFileChange, GitRefsInfo, GitBranchInfo,
  GitTagInfo, GitStatusInfo, GitChange, gitErrorText, scanGitRootsAsync
} from '../common/GitProtocol';
import { localPathOf } from '../common/LocalFs';

const PAGE: number = 50;
const UNCOMMITTED: string = '__uncommitted__';
const LANE_W: number = 14;
const GRAPH_PAD: number = 8;
const ROW_H: number = 26;
const LANE_COLORS: string[] = [
  '#0085d9', '#d9008f', '#00d90a', '#d98500',
  '#a300d9', '#ff0000', '#00d9d5', '#d9d900'
];

function laneColor(x: number): string {
  const n: number = LANE_COLORS.length;
  return LANE_COLORS[((x % n) + n) % n];
}

function baseNameOf(path: string): string {
  const s: number = path.lastIndexOf('/');
  return s >= 0 ? path.substring(s + 1) : path;
}

function formatDate(ts: number): string {
  if (ts <= 0) {
    return '';
  }
  const d: Date = new Date(ts * 1000);
  const pad = (n: number): string => n < 10 ? '0' + n.toString() : n.toString();
  return d.getFullYear().toString() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate())
    + ' ' + pad(d.getHours()) + ':' + pad(d.getMinutes());
}

function fileStatusColor(st: string): string {
  if (st === 'A' || st === 'U' || st === '?') {
    return '#73C991';
  }
  if (st === 'M') {
    return '#E2C08D';
  }
  if (st === 'D') {
    return '#F14C4C';
  }
  if (st === 'R' || st === 'C') {
    return '#4FC1FF';
  }
  return '#C8C8C8';
}

class RefBadge {
  kind: string = 'branch'; // head | branch | remote | tag | stash
  name: string = '';
  raw: string = '';
}

class GraphSegment {
  laneX1: number = 0;
  laneX2: number = 0;
  y1: number = 0; // 0 top, 1 middle (node), 2 bottom
  y2: number = 0;
  color: string = '#0085d9';
}

class GraphCell {
  key: string = '';
  segments: GraphSegment[] = [];
  nodeLane: number = 0;
  nodeColor: string = '#0085d9';
  current: boolean = false;
  uncommitted: boolean = false;
  bottomLanes: number[] = [];
  width: number = 70;
  height: number = ROW_H;
}

class GraphResult {
  cells: GraphCell[] = [];
  width: number = 70;
}

function addSegment(out: GraphSegment[], x1: number, x2: number, y1: number, y2: number,
                    color: string): void {
  const s: GraphSegment = new GraphSegment();
  s.laneX1 = x1;
  s.laneX2 = x2;
  s.y1 = y1;
  s.y2 = y2;
  s.color = color;
  out.push(s);
}

function buildGraph(commits: GitCommit[], headHash: string): GraphResult {
  const res: GraphResult = new GraphResult();
  const lanes: string[] = [];
  let maxLanes: number = 1;
  for (let ci: number = 0; ci < commits.length; ci++) {
    const c: GitCommit = commits[ci];
    const hash: string = c.hash;
    let nodeX: number = -1;
    for (let x: number = 0; x < lanes.length; x++) {
      if (lanes[x] === hash && hash.length > 0) {
        nodeX = x;
        break;
      }
    }
    if (nodeX < 0) {
      for (let x: number = 0; x < lanes.length; x++) {
        if (lanes[x].length === 0) {
          nodeX = x;
          break;
        }
      }
      if (nodeX < 0) {
        nodeX = lanes.length;
        lanes.push('');
      }
    }
    const topLen: number = lanes.length;
    const topHashes: string[] = lanes.slice();
    const topIn: boolean = hash.length > 0 && topHashes[nodeX] === hash;
    const mergedLanes: number[] = [];
    if (hash.length > 0) {
      for (let x: number = 0; x < topLen; x++) {
        if (x !== nodeX && topHashes[x] === hash) {
          mergedLanes.push(x);
          lanes[x] = '';
        }
      }
    }
    const parents: string[] = c.parents;
    const firstParent: string = parents.length > 0 ? parents[0] : '';
    lanes[nodeX] = firstParent;
    const extraLanes: number[] = [];
    for (let pi: number = 1; pi < parents.length; pi++) {
      const p: string = parents[pi];
      if (p.length === 0) {
        continue;
      }
      let found: number = -1;
      for (let x: number = 0; x < lanes.length; x++) {
        if (x !== nodeX && lanes[x] === p) {
          found = x;
          break;
        }
      }
      if (found >= 0) {
        extraLanes.push(found);
      } else {
        let free: number = -1;
        for (let x: number = 0; x < lanes.length; x++) {
          if (x !== nodeX && lanes[x].length === 0) {
            free = x;
            break;
          }
        }
        if (free < 0) {
          free = lanes.length;
          lanes.push(p);
        } else {
          lanes[free] = p;
        }
        extraLanes.push(free);
      }
    }
    const bottomLen: number = lanes.length;
    const maxLen: number = Math.max(topLen, bottomLen);
    const segs: GraphSegment[] = [];
    for (let x: number = 0; x < maxLen; x++) {
      const th: string = x < topLen ? topHashes[x] : '';
      const bh: string = x < bottomLen ? lanes[x] : '';
      const topOn: boolean = th.length > 0;
      const botOn: boolean = bh.length > 0;
      if (x === nodeX) {
        if (topIn) {
          addSegment(segs, x, x, 0, 1, laneColor(x));
        }
        if (botOn) {
          addSegment(segs, x, x, 1, 2, laneColor(x));
        }
      } else if (mergedLanes.indexOf(x) >= 0) {
        addSegment(segs, x, nodeX, 0, 1, laneColor(x));
        if (botOn) {
          addSegment(segs, x, x, 1, 2, laneColor(x));
        }
      } else if (extraLanes.indexOf(x) >= 0) {
        if (topOn) {
          addSegment(segs, x, x, 0, 2, laneColor(x));
        }
        addSegment(segs, nodeX, x, 1, 2, laneColor(x));
      } else if (topOn && botOn) {
        addSegment(segs, x, x, 0, 2, laneColor(x));
      } else if (topOn && !botOn) {
        // The lane's expected commit was dropped (e.g. a filtered ancestor).
        addSegment(segs, x, nodeX, 0, 1, laneColor(x));
      }
    }
    const cell: GraphCell = new GraphCell();
    cell.key = hash + ':' + ci.toString();
    cell.segments = segs;
    cell.nodeLane = nodeX;
    cell.nodeColor = laneColor(nodeX);
    cell.current = hash.length > 0 && hash === headHash;
    cell.uncommitted = hash === UNCOMMITTED;
    const bottoms: number[] = [];
    for (let x: number = 0; x < lanes.length; x++) {
      if (lanes[x].length > 0) {
        bottoms.push(x);
      }
    }
    cell.bottomLanes = bottoms;
    res.cells.push(cell);
    if (lanes.length > maxLanes) {
      maxLanes = lanes.length;
    }
  }
  res.width = Math.max(62, GRAPH_PAD * 2 + maxLanes * LANE_W);
  for (const c of res.cells) {
    c.width = res.width;
  }
  return res;
}

@Component
struct GitGraphCellView {
  @Prop @Watch('redraw') cell: GraphCell = new GraphCell();
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private ready: boolean = false;

  redraw(): void {
    if (this.ready) {
      this.draw();
    }
  }

  private draw(): void {
    const ctx: CanvasRenderingContext2D = this.context;
    const w: number = this.cell.width;
    const h: number = ROW_H;
    ctx.clearRect(0, 0, w, h);
    const ys: number[] = [0, h / 2, h];
    ctx.lineWidth = 2;
    ctx.lineCap = 'round';
    for (const seg of this.cell.segments) {
      const x1: number = GRAPH_PAD + seg.laneX1 * LANE_W + LANE_W / 2;
      const x2: number = GRAPH_PAD + seg.laneX2 * LANE_W + LANE_W / 2;
      const y1: number = ys[seg.y1];
      const y2: number = ys[seg.y2];
      ctx.beginPath();
      ctx.strokeStyle = seg.color;
      ctx.moveTo(x1, y1);
      if (seg.laneX1 === seg.laneX2) {
        ctx.lineTo(x2, y2);
      } else {
        const my: number = (y1 + y2) / 2;
        ctx.bezierCurveTo(x1, my, x2, my, x2, y2);
      }
      ctx.stroke();
    }
    const nx: number = GRAPH_PAD + this.cell.nodeLane * LANE_W + LANE_W / 2;
    const ny: number = h / 2;
    ctx.beginPath();
    ctx.arc(nx, ny, 5, 0, 2 * Math.PI);
    if (this.cell.current) {
      ctx.fillStyle = '#1E1E1E';
      ctx.fill();
      ctx.lineWidth = 2;
      ctx.strokeStyle = this.cell.nodeColor;
      ctx.stroke();
    } else {
      ctx.fillStyle = this.cell.uncommitted ? '#808080' : this.cell.nodeColor;
      ctx.fill();
      ctx.lineWidth = 1;
      ctx.strokeStyle = '#1E1E1E';
      ctx.stroke();
    }
  }

  build() {
    Canvas(this.context)
      .width(this.cell.width)
      .height(ROW_H)
      .onReady(() => {
        this.ready = true;
        this.draw();
      })
  }
}

@Component
struct GitGraphContinuation {
  @Prop lanes: number[] = [];
  @Prop graphWidth: number = 70;
  @Prop panelHeight: number = 220;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private ready: boolean = false;

  private draw(): void {
    const ctx: CanvasRenderingContext2D = this.context;
    ctx.clearRect(0, 0, this.graphWidth, this.panelHeight);
    ctx.lineWidth = 2;
    for (const lane of this.lanes) {
      const x: number = GRAPH_PAD + lane * LANE_W + LANE_W / 2;
      ctx.beginPath();
      ctx.strokeStyle = laneColor(lane);
      ctx.moveTo(x, 0);
      ctx.lineTo(x, this.panelHeight);
      ctx.stroke();
    }
  }

  build() {
    Canvas(this.context)
      .width(this.graphWidth)
      .height(this.panelHeight)
      .onReady(() => {
        this.ready = true;
        this.draw();
      })
  }
}

class GitFileTreeNode {
  name: string = '';
  path: string = '';
  isDir: boolean = false;
  children: GitFileTreeNode[] = [];
  change: GitFileChange = new GitFileChange();
}

class GitFileRowData {
  depth: number = 0;
  isDir: boolean = false;
  name: string = '';
  path: string = '';
  change: GitFileChange = new GitFileChange();
}

class GitRowData {
  commit: GitCommit = new GitCommit();
  uncommitted: boolean = false;
  isHead: boolean = false;
  badges: RefBadge[] = [];
  cell: GraphCell = new GraphCell();
  files: GitFileChange[] = [];
  statusSummary: string = '';
  key: string = '';
}

class GitPaneSnapshot {
  activeRepo: string = '';
  branchFilter: string = '';
  showRemote: boolean = true;
  showUncommitted: boolean = true;
  showDate: boolean = true;
  showAuthor: boolean = true;
  showCommit: boolean = true;
  rows: GitRowData[] = [];
  commits: GitCommit[] = [];
  refs: GitRefsInfo = new GitRefsInfo();
  status: GitStatusInfo = new GitStatusInfo();
  headHash: string = '';
  currentBranch: string = '';
  hasMore: boolean = true;
  graphWidth: number = 70;
  graphVersion: number = 0;
  selected: number = -1;
  detail: GitDetail = new GitDetail();
  collapsedDirs: string[] = [];
}

let gitGraphCache: Map<string, GitPaneSnapshot> = new Map<string, GitPaneSnapshot>();

@Component
export struct GitPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop @Watch('onRepoChanged') repo: string = '';
  scanRoot: string = '';
  onOpenDiff: (repo: string, commit: string, path: string) => void
    = (repo: string, commit: string, path: string) => {};

  @State rows: GitRowData[] = [];
  @State loading: boolean = false;
  @State loadingMore: boolean = false;
  @State problem: string = '';
  @State status: string = '';
  @State hasMore: boolean = true;
  @State selected: number = -1;
  @State detail: GitDetail = new GitDetail();
  @State detailLoading: boolean = false;
  @State fileTreeView: boolean = true;
  @State collapsedDirs: string[] = [];
  @State collapsedBranches: string[] = [];
  @State graphWidth: number = 70;
  @State graphVersion: number = 0;
  @State refsInfo: GitRefsInfo = new GitRefsInfo();
  @State headHash: string = '';
  @State currentBranch: string = '';
  @State branchFilter: string = '';
  @State showDate: boolean = true;
  @State showAuthor: boolean = true;
  @State showCommit: boolean = true;
  @State showRemote: boolean = true;
  @State showUncommitted: boolean = true;
  @State settingsOpen: boolean = false;
  @State findOpen: boolean = false;
  @State findText: string = '';
  @State findCase: boolean = false;
  @State findRegex: boolean = false;
  @State findMatches: number[] = [];
  @State findPos: number = -1;
  @State dialogOpen: boolean = false;
  @State dialogKind: string = '';
  @State dialogTitle: string = '';
  @State dialogValue: string = '';
  @State dialogPlaceholder: string = '';
  @State dialogTarget: string = '';
  @State hoverRow: number = -1;
  @State busy: boolean = false;
  @State statusInfo: GitStatusInfo = new GitStatusInfo();
  @State repos: string[] = [];
  @State activeRepo: string = '';

  private scroller: Scroller = new Scroller();
  private scanGen: number = 0;
  private scanBasePath: string = '';
  private loadedCommits: GitCommit[] = [];
  private selectedRow: GitRowData | undefined = undefined;

  aboutToAppear(): void {
    const cached: GitPaneSnapshot | undefined = gitGraphCache.get(this.repo);
    if (cached !== undefined && cached.activeRepo.length > 0) {
      this.activeRepo = cached.activeRepo;
    } else if (this.activeRepo.length === 0) {
      this.activeRepo = this.repo;
    }
    this.scanRepos();
    if (!this.restoreSnapshot()) {
      this.reload();
    }
  }

  aboutToDisappear(): void {
    this.saveSnapshot();
  }

  onRepoChanged(): void {
    const next: string = this.repo;
    this.activeRepo = next;
    this.scanRepos();
    if (!this.restoreSnapshot()) {
      this.reload();
    }
  }

  private saveSnapshot(): void {
    if (this.repo.length === 0 || this.loading || this.problem.length > 0) {
      return;
    }
    const snap: GitPaneSnapshot = new GitPaneSnapshot();
    snap.activeRepo = this.activeRepo.length > 0 ? this.activeRepo : this.repo;
    snap.branchFilter = this.branchFilter;
    snap.showRemote = this.showRemote;
    snap.showUncommitted = this.showUncommitted;
    snap.showDate = this.showDate;
    snap.showAuthor = this.showAuthor;
    snap.showCommit = this.showCommit;
    snap.rows = this.rows;
    snap.commits = this.loadedCommits;
    snap.refs = this.refsInfo;
    snap.status = this.statusInfo;
    snap.headHash = this.headHash;
    snap.currentBranch = this.currentBranch;
    snap.hasMore = this.hasMore;
    snap.graphWidth = this.graphWidth;
    snap.graphVersion = this.graphVersion;
    snap.selected = this.selected;
    snap.detail = this.detail;
    snap.collapsedDirs = this.collapsedDirs;
    gitGraphCache.set(this.repo, snap);
  }

  private restoreSnapshot(): boolean {
    const snap: GitPaneSnapshot | undefined = gitGraphCache.get(this.repo);
    if (snap === undefined || snap.rows.length === 0 && snap.commits.length === 0) {
      return false;
    }
    this.activeRepo = snap.activeRepo;
    this.branchFilter = snap.branchFilter;
    this.showRemote = snap.showRemote;
    this.showUncommitted = snap.showUncommitted;
    this.showDate = snap.showDate;
    this.showAuthor = snap.showAuthor;
    this.showCommit = snap.showCommit;
    this.rows = snap.rows;
    this.loadedCommits = snap.commits;
    this.refsInfo = snap.refs;
    this.statusInfo = snap.status;
    this.headHash = snap.headHash;
    this.currentBranch = snap.currentBranch;
    this.hasMore = snap.hasMore;
    this.graphWidth = snap.graphWidth;
    this.graphVersion = snap.graphVersion;
    this.selected = snap.selected;
    this.detail = snap.detail;
    this.collapsedDirs = snap.collapsedDirs;
    this.loadedCommits = snap.commits.slice();
    this.selectedRow = this.selected >= 0 && this.selected < this.rows.length
      ? this.rows[this.selected] : undefined;
    this.loading = false;
    this.loadingMore = false;
    this.detailLoading = false;
    this.problem = '';
    this.status = '';
    this.findMatches = [];
    this.findPos = -1;
    return true;
  }

  private repoPath(): string {
    return this.activeRepo.length > 0 ? this.activeRepo : this.repo;
  }

  private toLocalPath(path: string): string {
    return path.indexOf('://') >= 0 ? localPathOf(path) : path;
  }

  private scanRepos(): void {
    const gen: number = this.scanGen + 1;
    this.scanGen = gen;
    const current: string = this.repoPath();
    const rawBase: string = this.scanRoot.length > 0 ? this.scanRoot : current;
    const base: string = this.toLocalPath(rawBase);
    this.scanBasePath = base;
    if (base.length === 0) {
      this.repos = current.length > 0 ? [current] : [];
      return;
    }
    scanGitRootsAsync(base, (): boolean => gen !== this.scanGen).then((roots: string[]) => {
      if (gen !== this.scanGen) {
        return;
      }
      const list: string[] = roots.slice();
      if (current.length > 0 && list.indexOf(current) < 0) {
        if (list.length === 0) {
          list.push(current);
        } else if (base === current || current.length === 0) {
          // The opened folder is a container of repositories: start with one
          // of the discovered sub-repositories instead of an invalid root.
          this.activeRepo = list[0];
          this.branchFilter = '';
          this.repos = list.slice();
          this.reload();
          return;
        } else {
          list.unshift(current);
        }
      }
      list.sort();
      this.repos = list;
      if (this.activeRepo.length === 0 && list.length > 0) {
        this.activeRepo = list[0];
        this.reload();
      }
    }).catch((): void => {
      if (gen === this.scanGen) {
        this.repos = current.length > 0 ? [current] : [];
      }
    });
  }

  private repoDisplay(path: string): string {
    const base: string = this.scanBasePath.length > 0 ? this.scanBasePath : this.toLocalPath(this.scanRoot);
    if (base.length > 0 && path.startsWith(base)) {
      let rel: string = path.substring(base.length);
      if (rel.startsWith('/')) {
        rel = rel.substring(1);
      }
      if (rel.length > 0) {
        return rel;
      }
    }
    return baseNameOf(path);
  }

  private selectRepo(path: string): void {
    if (path === this.repoPath()) {
      return;
    }
    this.activeRepo = path;
    this.branchFilter = '';
    this.reload();
  }

  private clear(): void {
    this.rows = [];
    this.loadedCommits = [];
    this.hasMore = true;
    this.selected = -1;
    this.selectedRow = undefined;
    this.detail = new GitDetail();
    this.problem = '';
    this.status = '';
    this.findMatches = [];
    this.findPos = -1;
    this.headHash = '';
    this.currentBranch = '';
  }

  private reload(): void {
    if (this.repoPath().length === 0) {
      this.clear();
      return;
    }
    this.clear();
    this.loading = true;
    const repo: string = this.repoPath();
    const filter: string = this.branchFilter;
    const includeRemotes: boolean = this.showRemote;
    const run = async (): Promise<void> => {
      try {
        const page: GitCommit[] = await GitApi.log(repo, 0, PAGE, filter, includeRemotes);
        const refs: GitRefsInfo = await GitApi.refs(repo);
        const st: GitStatusInfo = await GitApi.statusProject(repo)
          .catch((): GitStatusInfo => new GitStatusInfo());
        const headRaw: string = await GitApi.execAction(repo, ['rev-parse', 'HEAD'])
          .catch((): string => '');
        const head: string = headRaw.trim();
        this.refsInfo = refs;
        this.statusInfo = st;
        let cur: GitBranchInfo | undefined = undefined;
        for (const b of refs.branches) {
          if (b.current) {
            cur = b;
            break;
          }
        }
        if (head.length > 0) {
          this.headHash = head;
        } else if (cur !== undefined) {
          this.headHash = cur.hash;
        } else {
          this.headHash = '';
        }
        this.currentBranch = cur !== undefined ? cur.name : '';
        this.loadedCommits = page.slice();
        this.hasMore = page.length === PAGE;
        this.loading = false;
        this.rebuildRows();
      } catch (e) {
        this.loading = false;
        this.problem = gitErrorText(e);
      }
    };
    run();
  }

  private loadMore(): void {
    if (this.loading || this.loadingMore || !this.hasMore || this.repoPath().length === 0) {
      return;
    }
    this.loadingMore = true;
    const repo: string = this.repoPath();
    GitApi.log(repo, this.loadedCommits.length, PAGE, this.branchFilter, this.showRemote)
      .then((page: GitCommit[]) => {
        for (const c of page) {
          this.loadedCommits.push(c);
        }
        this.hasMore = page.length === PAGE;
        this.loadingMore = false;
        this.rebuildRows();
      }).catch((e: Object) => {
        this.loadingMore = false;
        this.problem = gitErrorText(e);
      });
  }

  private branchBadges(commit: GitCommit): RefBadge[] {
    const out: RefBadge[] = [];
    const refs: GitRefsInfo = this.refsInfo;
    for (const b of refs.branches) {
      if (b.hash === commit.hash) {
        const badge: RefBadge = new RefBadge();
        badge.name = b.name;
        badge.raw = b.fullRef;
        if (b.current) {
          badge.kind = 'head';
        } else if (b.remote) {
          badge.kind = 'remote';
        } else {
          badge.kind = 'branch';
        }
        out.push(badge);
      }
    }
    for (const t of refs.tags) {
      if (t.hash === commit.hash) {
        const badge: RefBadge = new RefBadge();
        badge.kind = 'tag';
        badge.name = t.name;
        badge.raw = t.name;
        out.push(badge);
      }
    }
    const raw: string = commit.refs.trim();
    if (raw.length > 0) {
      for (const part of raw.split(',')) {
        const p: string = part.trim();
        if (p.indexOf('stash') >= 0) {
          const badge: RefBadge = new RefBadge();
          badge.kind = 'stash';
          badge.name = p.startsWith('refs/') ? p.substring(5) : p;
          badge.raw = p;
          out.push(badge);
        }
      }
      if (raw.indexOf('HEAD') >= 0 && out.find(
        (b: RefBadge): boolean => b.kind === 'head') === undefined && commit.hash === this.headHash) {
        const badge: RefBadge = new RefBadge();
        badge.kind = 'head';
        badge.name = 'HEAD';
        badge.raw = 'HEAD';
        out.push(badge);
      }
    }
    if (commit.hash === this.headHash && out.find(
      (b: RefBadge): boolean => b.kind === 'head') === undefined) {
      const badge: RefBadge = new RefBadge();
      badge.kind = 'head';
      badge.name = this.currentBranch.length > 0 ? this.currentBranch : 'HEAD';
      badge.raw = badge.name;
      out.push(badge);
    }
    return out;
  }

  private uncommittedFiles(): GitFileChange[] {
    const out: GitFileChange[] = [];
    for (const c of this.statusInfo.changes) {
      const f: GitFileChange = new GitFileChange();
      f.path = c.path;
      f.oldPath = c.origPath;
      if (c.isUntracked()) {
        f.status = 'U';
      } else if (c.isStaged()) {
        f.status = c.x;
      } else {
        f.status = c.y === '.' ? 'M' : c.y;
      }
      out.push(f);
    }
    return out;
  }

  private rebuildRows(): void {
    const display: GitCommit[] = [];
    const rowMeta: GitRowData[] = [];
    const stCount: number = this.statusInfo.changes.length;
    if (this.showUncommitted && stCount > 0 && this.branchFilter.length === 0) {
      const uc: GitCommit = new GitCommit();
      uc.hash = UNCOMMITTED;
      uc.parents = this.headHash.length > 0 ? [this.headHash] : [];
      uc.parent = this.headHash;
      uc.subject = 'Uncommitted Changes (' + stCount.toString() + ')';
      uc.author = '';
      uc.time = Math.floor(Date.now() / 1000);
      const ur: GitRowData = new GitRowData();
      ur.uncommitted = true;
      ur.statusSummary = stCount.toString() + ' file change(s)';
      ur.files = this.uncommittedFiles();
      display.push(uc);
      rowMeta.push(ur);
    }
    for (const c of this.loadedCommits) {
      display.push(c);
      const r: GitRowData = new GitRowData();
      r.commit = c;
      r.isHead = c.hash === this.headHash;
      r.badges = this.branchBadges(c);
      rowMeta.push(r);
    }
    const graph: GraphResult = buildGraph(display, this.headHash);
    const rows: GitRowData[] = [];
    for (let i: number = 0; i < rowMeta.length && i < graph.cells.length; i++) {
      const r: GitRowData = rowMeta[i];
      r.cell = graph.cells[i];
      r.commit = display[i];
      r.key = display[i].hash + ':' + i.toString() + ':' + this.graphVersion.toString();
      rows.push(r);
    }
    this.graphWidth = graph.width;
    this.graphVersion += 1;
    this.rows = rows;
    if (this.selected >= this.rows.length) {
      this.selected = -1;
      this.selectedRow = undefined;
      this.detail = new GitDetail();
    }
    this.saveSnapshot();
  }

  private showRow(index: number): void {
    if (index < 0 || index >= this.rows.length) {
      return;
    }
    if (this.selected === index) {
      this.selected = -1;
      this.selectedRow = undefined;
      this.detail = new GitDetail();
      return;
    }
    this.selected = index;
    const row: GitRowData = this.rows[index];
    this.selectedRow = row;
    this.detailLoading = true;
    this.collapsedDirs = [];
    if (row.uncommitted) {
      const d: GitDetail = new GitDetail();
      d.body = 'Uncommitted changes';
      d.files = this.uncommittedFiles();
      this.detail = d;
      this.detailLoading = false;
      return;
    }
    GitApi.detail(this.repoPath(), row.commit.hash).then((d: GitDetail) => {
      if (this.selected >= 0 && this.rows[this.selected].commit.hash === d.hash
          || (this.selected >= 0 && this.rows[this.selected].uncommitted
              && d.hash.length === 0)) {
        this.detail = d;
      } else if (this.selectedRow !== undefined && this.selectedRow.commit.hash === row.commit.hash) {
        this.detail = d;
      }
      this.detailLoading = false;
    }).catch((e: Object) => {
      this.detailLoading = false;
      this.problem = gitErrorText(e);
    });
  }

  private copy(text: string): void {
    if (text.length === 0) {
      return;
    }
    try {
      const data: pasteboard.PasteData =
        pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then(() => {}).catch(() => {});
    } catch (e) {
      // Clipboard is optional.
    }
  }

  private runAction(label: string, action: Promise<void>): void {
    this.busy = true;
    this.status = label + '...';
    this.problem = '';
    action.then(() => {
      this.busy = false;
      this.status = label + ' done';
      this.reload();
    }).catch((e: Object) => {
      this.busy = false;
      this.status = '';
      this.problem = gitErrorText(e);
    });
  }

  private openDialog(kind: string, title: string, value: string, placeholder: string,
                     target: string): void {
    this.dialogKind = kind;
    this.dialogTitle = title;
    this.dialogValue = value;
    this.dialogPlaceholder = placeholder;
    this.dialogTarget = target;
    this.dialogOpen = true;
  }

  private closeDialog(): void {
    this.dialogOpen = false;
    this.dialogKind = '';
    this.dialogTarget = '';
    this.dialogValue = '';
  }

  private submitDialog(): void {
    const value: string = this.dialogValue.trim();
    if (value.length === 0) {
      return;
    }
    const kind: string = this.dialogKind;
    const target: string = this.dialogTarget;
    this.closeDialog();
    if (kind === 'branch') {
      this.runAction('Creating branch', GitApi.createBranch(this.repoPath(), value, target, false));
    } else if (kind === 'tag') {
      this.runAction('Creating tag', GitApi.createTag(this.repoPath(), value, target, false, ''));
    } else if (kind === 'renameBranch') {
      this.runAction('Renaming branch', GitApi.renameBranch(this.repoPath(), target, value));
    } else if (kind === 'stash') {
      this.runAction('Stashing changes', GitApi.stash(this.repoPath(), value));
    }
  }

  private confirm(title: string, message: string, action: () => void): void {
    AlertDialog.show({
      title: title,
      message: message,
      primaryButton: {
        value: 'OK',
        action: action
      },
      secondaryButton: {
        value: 'Cancel',
        action: () => {}
      }
    });
  }

  private checkoutRef(ref: string): void {
    this.runAction('Checking out ' + ref, GitApi.checkout(this.repoPath(), ref));
  }

  private deleteBranch(name: string, force: boolean): void {
    this.confirm('Delete Branch', "Delete branch '" + name + "'?", () => {
      this.runAction('Deleting branch', GitApi.deleteBranch(this.repoPath(), name, force));
    });
  }

  private deleteTag(name: string): void {
    this.confirm('Delete Tag', "Delete tag '" + name + "'?", () => {
      this.runAction('Deleting tag', GitApi.deleteTag(this.repoPath(), name));
    });
  }

  private discardAll(): void {
    this.confirm('Discard All Changes', 'Discard all uncommitted changes including untracked files?', () => {
      this.runAction('Discarding changes', GitApi.discardAll(this.repoPath(), true));
    });
  }

  private openCommitFile(row: GitRowData, f: GitFileChange): void {
    if (row.uncommitted) {
      let commit: string = GitApi.WORKTREE;
      for (const c of this.statusInfo.changes) {
        if (c.path === f.path) {
          if (c.isUntracked()) {
            commit = GitApi.UNTRACKED;
          } else if (c.isStaged()) {
            commit = GitApi.INDEX;
          } else {
            commit = GitApi.WORKTREE;
          }
          break;
        }
      }
      this.onOpenDiff(this.repoPath(), commit, f.path);
    } else {
      this.onOpenDiff(this.repoPath(), row.commit.hash, f.path);
    }
  }

  private buildFileTree(files: GitFileChange[]): GitFileTreeNode[] {
    const roots: GitFileTreeNode[] = [];
    for (const f of files) {
      const parts: string[] = f.path.split('/');
      let level: GitFileTreeNode[] = roots;
      let prefix: string = '';
      for (let i: number = 0; i < parts.length; i++) {
        const part: string = parts[i];
        const isFile: boolean = i === parts.length - 1;
        prefix = prefix.length > 0 ? prefix + '/' + part : part;
        let node: GitFileTreeNode | undefined = undefined;
        for (const n of level) {
          if (n.name === part && n.isDir === !isFile) {
            node = n;
            break;
          }
        }
        if (node === undefined) {
          const created: GitFileTreeNode = new GitFileTreeNode();
          created.name = part;
          created.path = prefix;
          created.isDir = !isFile;
          created.change = f;
          level.push(created);
          node = created;
        }
        if (!isFile) {
          level = node.children;
        } else {
          node.change = f;
        }
      }
    }
    const sortNode = (arr: GitFileTreeNode[]): void => {
      arr.sort((a: GitFileTreeNode, b: GitFileTreeNode): number => {
        if (a.isDir !== b.isDir) {
          return a.isDir ? -1 : 1;
        }
        if (a.name < b.name) return -1;
        return a.name > b.name ? 1 : 0;
      });
      for (const n of arr) {
        sortNode(n.children);
      }
    };
    sortNode(roots);
    return roots;
  }

  private flattenFileTree(nodes: GitFileTreeNode[], depth: number, out: GitFileRowData[]): void {
    for (const n of nodes) {
      const r: GitFileRowData = new GitFileRowData();
      r.depth = depth;
      r.isDir = n.isDir;
      r.name = n.name;
      r.path = n.path;
      r.change = n.change;
      out.push(r);
      if (n.isDir && this.collapsedDirs.indexOf(n.path) < 0) {
        this.flattenFileTree(n.children, depth + 1, out);
      }
    }
  }

  private detailFileRows(): GitFileRowData[] {
    const out: GitFileRowData[] = [];
    if (this.fileTreeView) {
      this.flattenFileTree(this.buildFileTree(this.detail.files), 0, out);
      return out;
    }
    for (const f of this.detail.files) {
      const r: GitFileRowData = new GitFileRowData();
      r.path = f.path;
      r.name = f.path;
      r.isDir = false;
      r.change = f;
      out.push(r);
    }
    return out;
  }

  private toggleDir(path: string): void {
    const out: string[] = [];
    let found: boolean = false;
    for (const p of this.collapsedDirs) {
      if (p === path) {
        found = true;
      } else {
        out.push(p);
      }
    }
    if (!found) {
      out.push(path);
    }
    this.collapsedDirs = out;
  }

  private branchOptions(): GitBranchInfo[] {
    const out: GitBranchInfo[] = [];
    for (const b of this.refsInfo.branches) {
      out.push(b);
    }
    out.sort((a: GitBranchInfo, b: GitBranchInfo): number => {
      if (a.current !== b.current) {
        return a.current ? -1 : 1;
      }
      if (a.remote !== b.remote) {
        return a.remote ? 1 : -1;
      }
      if (a.name < b.name) return -1;
      return a.name > b.name ? 1 : 0;
    });
    return out;
  }

  private branchFilterLabel(): string {
    if (this.branchFilter.length === 0) {
      return 'All Branches';
    }
    return this.branchFilter;
  }

  private parentsText(): string {
    let ps: string = '';
    for (const p of this.detail.parents) {
      ps += (ps.length > 0 ? ', ' : '') + p.substring(0, 7);
    }
    return ps;
  }

  private setBranchFilter(name: string): void {
    this.branchFilter = name;
    this.reload();
  }

  private runFind(): void {
    const q: string = this.findText;
    this.findMatches = [];
    this.findPos = -1;
    if (q.length === 0) {
      return;
    }
    let re: RegExp | null = null;
    if (this.findRegex) {
      try {
        re = new RegExp(q, this.findCase ? '' : 'i');
      } catch (e) {
        re = null;
      }
    }
    const needle: string = this.findCase ? q : q.toLowerCase();
    for (let i: number = 0; i < this.rows.length; i++) {
      const r: GitRowData = this.rows[i];
      let hay: string = r.commit.hash + ' ' + r.commit.subject + ' ' + r.commit.author
        + ' ' + formatDate(r.commit.time);
      for (const b of r.badges) {
        hay += ' ' + b.name;
      }
      let hit: boolean = false;
      if (re !== null) {
        hit = re.test(hay);
      } else {
        hit = (this.findCase ? hay : hay.toLowerCase()).indexOf(needle) >= 0;
      }
      if (hit) {
        this.findMatches.push(i);
      }
    }
    if (this.findMatches.length > 0) {
      this.findPos = 0;
      this.scrollToRow(this.findMatches[0]);
    }
  }

  private findMove(delta: number): void {
    if (this.findMatches.length === 0) {
      return;
    }
    let pos: number = this.findPos + delta;
    if (pos < 0) {
      pos = this.findMatches.length - 1;
    }
    if (pos >= this.findMatches.length) {
      pos = 0;
    }
    this.findPos = pos;
    this.scrollToRow(this.findMatches[pos]);
  }

  private scrollToRow(index: number): void {
    try {
      this.scroller.scrollToIndex(index, true, ScrollAlign.START);
    } catch (e) {
      // The list may not be attached yet.
    }
  }

  private findPositionText(): string {
    if (this.findText.length === 0) {
      return '';
    }
    if (this.findMatches.length === 0) {
      return 'No Results';
    }
    return (this.findPos + 1).toString() + '/' + this.findMatches.length.toString();
  }

  private badgeColors(badge: RefBadge): string[] {
    if (badge.kind === 'head') {
      return ['#0E639C', '#FFFFFF', '#4EA1E0'];
    }
    if (badge.kind === 'tag') {
      return ['#6A5320', '#F0D080', '#B08A38'];
    }
    if (badge.kind === 'remote') {
      return ['#3A4A6A', '#C8D4F0', '#5A6F9A'];
    }
    if (badge.kind === 'stash') {
      return ['#5A3A6A', '#E8D0F0', '#8A5AA0'];
    }
    return ['#2D5A3D', '#C8F0D4', '#4A8A62'];
  }

  private badgeGlyph(badge: RefBadge): string {
    if (badge.kind === 'tag') return '\u2691';
    if (badge.kind === 'remote') return '\u2601';
    if (badge.kind === 'stash') return '\u2690';
    if (badge.kind === 'head') return '\u25C6';
    return '\u2387';
  }

  private rowIsMatch(index: number): boolean {
    return this.findMatches.indexOf(index) >= 0;
  }

  private rowIsCurrentFind(index: number): boolean {
    return this.findPos >= 0 && this.findPos < this.findMatches.length
      && this.findMatches[this.findPos] === index;
  }

  @Builder CheckboxRow(label: string, checked: boolean, onToggle: () => void) {
    Row() {
      Stack() {
        if (checked) {
          Text('\u2713').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#FFFFFF')
        }
      }
      .width(15)
      .height(15)
      .backgroundColor(checked ? '#007ACC' : '#3C3C3C')
      .border({ width: 1, color: checked ? '#007ACC' : '#5A5A5A' })
      .borderRadius(2)
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#E0E0E0')
        .margin({ left: 8 })
        .layoutWeight(1)
    }
    .width('100%')
    .height(26)
    .padding({ left: 8, right: 8 })
    .onClick(() => {
      onToggle();
    })
  }

  @Builder BranchFilterMenu() {
    Menu() {
      MenuItem({ content: (this.branchFilter.length === 0 ? '\u2713 ' : '   ') + 'All Branches' })
        .onClick(() => {
          this.setBranchFilter('');
        })
      ForEach(this.branchOptions(), (b: GitBranchInfo) => {
        MenuItem({ content: (this.branchFilter === b.name ? '\u2713 ' : '   ') + b.name })
          .onClick(() => {
            this.setBranchFilter(b.name);
          })
      }, (b: GitBranchInfo) => b.fullRef)
      ForEach(this.refsInfo.tags, (t: GitTagInfo) => {
        MenuItem({ content: (this.branchFilter === t.name ? '\u2713 ' : '   ') + t.name })
          .onClick(() => {
            this.setBranchFilter(t.name);
          })
      }, (t: GitTagInfo) => 'tag:' + t.name)
    }
  }

  @Builder RepoMenu() {
    Menu() {
      if (this.repos.length > 0) {
        ForEach(this.repos, (r: string) => {
          MenuItem({ content: (this.repoPath() === r ? '\u2713 ' : '   ') + this.repoDisplay(r) })
            .onClick(() => {
              this.selectRepo(r);
            })
        }, (r: string) => r)
      } else {
        MenuItem({ content: '\u2713 ' + baseNameOf(this.repoPath()) })
          .onClick(() => {})
      }
    }
  }

  @Builder SettingsWidget() {
    Column() {
      Text('Git Graph Settings').fontFamily(this.uiFontFamily)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor('#E0E0E0')
        .width('100%')
        .padding({ left: 10, right: 10, top: 8, bottom: 6 })
      Divider().strokeWidth(1).color('#3A3A3A')
      Column() {
        Text('Commit Details View').fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#8A8A8A')
          .width('100%')
          .padding({ left: 8, top: 6, bottom: 2 })
        this.CheckboxRow('File Tree View', this.fileTreeView, () => {
          this.fileTreeView = !this.fileTreeView;
        })
        Text('Columns').fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#8A8A8A')
          .width('100%')
          .padding({ left: 8, top: 6, bottom: 2 })
        this.CheckboxRow('Date', this.showDate, () => {
          this.showDate = !this.showDate;
        })
        this.CheckboxRow('Author', this.showAuthor, () => {
          this.showAuthor = !this.showAuthor;
        })
        this.CheckboxRow('Commit', this.showCommit, () => {
          this.showCommit = !this.showCommit;
        })
        Text('Repository').fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#8A8A8A')
          .width('100%')
          .padding({ left: 8, top: 6, bottom: 2 })
        this.CheckboxRow('Show Remote Branches', this.showRemote, () => {
          this.showRemote = !this.showRemote;
          this.reload();
        })
        this.CheckboxRow('Show Uncommitted Changes', this.showUncommitted, () => {
          this.showUncommitted = !this.showUncommitted;
          this.rebuildRows();
        })
        Row() {
          Row()
            .width('100%')
            .height(26)
        }
        .height(4)
      }
      .padding({ bottom: 6 })
    }
    .width(230)
    .backgroundColor('#252526')
    .border({ width: 1, color: '#454545' })
    .borderRadius(6)
    .shadow({ radius: 12, color: '#90000000', offsetX: 0, offsetY: 4 })
  }

  @Builder BadgeView(badge: RefBadge) {
    Row() {
      Text(this.badgeGlyph(badge)).fontFamily(this.uiFontFamily)
        .fontSize(9)
        .fontColor(this.badgeColors(badge)[1])
        .margin({ right: 3 })
      Text(badge.name).fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor(this.badgeColors(badge)[1])
        .maxLines(1)
    }
    .height(18)
    .padding({ left: 5, right: 5 })
    .backgroundColor(this.badgeColors(badge)[0])
    .border({ width: 1, color: this.badgeColors(badge)[2] })
    .borderRadius(3)
    .margin({ left: 4 })
    .bindContextMenu(this.BadgeMenu(badge), ResponseType.RightClick | ResponseType.LongPress)
  }

  @Builder BadgeMenu(badge: RefBadge) {
    Menu() {
      if (badge.kind === 'head' || badge.kind === 'branch' || badge.kind === 'remote') {
        if (badge.kind !== 'head') {
          MenuItem({ content: 'Checkout Branch' })
            .onClick(() => {
              this.checkoutRef(badge.name);
            })
        }
        MenuItem({ content: 'Merge into Current Branch' })
          .onClick(() => {
            this.runAction('Merging', GitApi.merge(this.repoPath(), badge.name));
          })
        MenuItem({ content: 'Rebase Current Branch onto Branch' })
          .onClick(() => {
            this.runAction('Rebasing', GitApi.rebase(this.repoPath(), badge.name));
          })
        if (badge.kind === 'branch') {
          MenuItem({ content: 'Rename Branch...' })
            .onClick(() => {
              this.openDialog('renameBranch', 'Rename Branch', badge.name, 'New branch name',
                badge.name);
            })
          MenuItem({ content: 'Delete Branch' })
            .onClick(() => {
              this.deleteBranch(badge.name, false);
            })
        }
        MenuItem({ content: 'Copy Branch Name' })
          .onClick(() => {
            this.copy(badge.name);
          })
      } else if (badge.kind === 'tag') {
        MenuItem({ content: 'Delete Tag' })
          .onClick(() => {
            this.deleteTag(badge.name);
          })
        MenuItem({ content: 'Copy Tag Name' })
          .onClick(() => {
            this.copy(badge.name);
          })
      } else if (badge.kind === 'stash') {
        MenuItem({ content: 'Apply Stash' })
          .onClick(() => {
            this.runAction('Applying stash', GitApi.stashApply(this.repoPath(), badge.name, false));
          })
        MenuItem({ content: 'Pop Stash' })
          .onClick(() => {
            this.runAction('Popping stash', GitApi.stashApply(this.repoPath(), badge.name, true));
          })
        MenuItem({ content: 'Drop Stash' })
          .onClick(() => {
            this.runAction('Dropping stash', GitApi.stashDrop(this.repoPath(), badge.name));
          })
      }
    }
  }

  @Builder CommitMenu(row: GitRowData) {
    Menu() {
      if (row.uncommitted) {
        MenuItem({ content: 'Stash Changes...' })
          .onClick(() => {
            this.openDialog('stash', 'Stash Uncommitted Changes', '', 'Stash message', '');
          })
        MenuItem({ content: 'Unstage All' })
          .onClick(() => {
            this.runAction('Unstaging all', GitApi.unstageAllWorktree(this.repoPath()));
          })
        MenuItem({ content: 'Discard All Changes' })
          .onClick(() => {
            this.discardAll();
          })
      } else {
        MenuItem({ content: 'Checkout Commit' })
          .onClick(() => {
            this.checkoutRef(row.commit.hash);
          })
        MenuItem({ content: 'Create Branch...' })
          .onClick(() => {
            this.openDialog('branch', 'Create Branch', '', 'Branch name', row.commit.hash);
          })
        MenuItem({ content: 'Create Tag...' })
          .onClick(() => {
            this.openDialog('tag', 'Create Tag', '', 'Tag name', row.commit.hash);
          })
        MenuItem({ content: 'Merge into Current Branch' })
          .onClick(() => {
            this.runAction('Merging', GitApi.merge(this.repoPath(), row.commit.hash));
          })
        MenuItem({ content: 'Rebase Current Branch on Commit' })
          .onClick(() => {
            this.runAction('Rebasing', GitApi.rebase(this.repoPath(), row.commit.hash));
          })
        MenuItem({ content: 'Cherry Pick Commit' })
          .onClick(() => {
            this.runAction('Cherry picking', GitApi.cherryPick(this.repoPath(), row.commit.hash));
          })
        MenuItem({ content: 'Revert Commit' })
          .onClick(() => {
            this.runAction('Reverting', GitApi.revert(this.repoPath(), row.commit.hash));
          })
        MenuItem({ content: 'Reset to Commit (Mixed)' })
          .onClick(() => {
            this.runAction('Resetting', GitApi.reset(this.repoPath(), row.commit.hash, 'mixed'));
          })
        MenuItem({ content: 'Reset to Commit (Hard)' })
          .onClick(() => {
            this.confirm('Reset to Commit', 'Discard all changes and reset to '
              + row.commit.short() + '?', () => {
              this.runAction('Resetting', GitApi.reset(this.repoPath(), row.commit.hash, 'hard'));
            });
          })
        MenuItem({ content: 'Copy Commit Hash' })
          .onClick(() => {
            this.copy(row.commit.hash);
          })
        MenuItem({ content: 'Copy Commit Subject' })
          .onClick(() => {
            this.copy(row.commit.subject);
          })
      }
    }
  }

  @Builder SummaryRow(label: string, value: string) {
    Row() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#9A9A9A')
        .width(122)
        .padding({ top: 1, bottom: 1 })
      Text(value).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#E0E0E0')
        .layoutWeight(1)
        .padding({ top: 1, bottom: 1 })
        .maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  @Builder DetailsInline(row: GitRowData) {
    Row() {
      GitGraphContinuation({
        lanes: row.cell.bottomLanes,
        graphWidth: this.graphWidth,
        panelHeight: 236
      })
      Row() {
        Column() {
          if (this.detailLoading) {
            Text('Loading commit details...').fontFamily(this.uiFontFamily)
              .fontSize(12)
              .fontColor('#8A8A8A')
              .padding(10)
          } else {
            if (!row.uncommitted) {
              Row() {
                Text('Commit').fontFamily(this.uiFontFamily)
                  .fontSize(12)
                  .fontColor('#9A9A9A')
                  .width(122)
                Text(this.detail.hash.length > 0 ? this.detail.hash : row.commit.hash)
                  .fontFamily('monospace')
                  .fontSize(11)
                  .fontColor('#E0E0E0')
                  .layoutWeight(1)
                Text('Copy').fontFamily(this.uiFontFamily)
                  .fontSize(11)
                  .fontColor('#4EA1E0')
                  .onClick(() => {
                    this.copy(this.detail.hash.length > 0 ? this.detail.hash
                      : row.commit.hash);
                  })
              }
              .width('100%')
              .margin({ bottom: 1 })
            }
            this.SummaryRow('Author', this.detail.author.length > 0
              ? this.detail.author + ' <' + this.detail.authorEmail + '>'
              : row.commit.author + (row.commit.email.length > 0
                ? ' <' + row.commit.email + '>' : ''))
            this.SummaryRow('Date', formatDate(this.detail.authorDate > 0
              ? this.detail.authorDate : row.commit.time))
            if (!row.uncommitted) {
              this.SummaryRow('Committer', this.detail.committer + ' <'
                + this.detail.committerEmail + '>')
              this.SummaryRow('Status', '')
            }
            if (this.detail.parents.length > 0) {
              this.SummaryRow('Parents', this.parentsText())
            }
            if (this.detail.body.length > 0) {
              this.SummaryRow('Message', this.detail.body)
            }
          }
        }
        .width('50%')
        .height('100%')
        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        .alignItems(HorizontalAlign.Start)
        .border({ width: { right: 1 }, color: '#3A3A3A' })

        Column() {
          Row() {
            Text(row.uncommitted ? 'Changes (' + this.detail.files.length.toString() + ')'
              : 'Files (' + this.detail.files.length.toString() + ')')
              .fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor('#C8C8C8')
              .layoutWeight(1)
            Text('\u25BE').fontFamily(this.uiFontFamily)
              .fontSize(12)
              .fontColor(this.fileTreeView ? '#FFFFFF' : '#6A6A6A')
              .width(24)
              .height(22)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                this.fileTreeView = true;
              })
            Text('\u2630').fontFamily(this.uiFontFamily)
              .fontSize(12)
              .fontColor(!this.fileTreeView ? '#FFFFFF' : '#6A6A6A')
              .width(24)
              .height(22)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                this.fileTreeView = false;
              })
            Text('\u2715').fontFamily(this.uiFontFamily)
              .fontSize(12)
              .fontColor('#A0A0A0')
              .width(24)
              .height(22)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                this.selected = -1;
                this.selectedRow = undefined;
              })
          }
          .width('100%')
          .padding({ left: 8, right: 4, top: 4, bottom: 2 })
          List() {
            ForEach(this.detailFileRows(), (fr: GitFileRowData) => {
              ListItem() {
                Row() {
                  if (fr.isDir) {
                    Text(this.collapsedDirs.indexOf(fr.path) >= 0 ? '\u25B8' : '\u25BE')
                      .fontFamily(this.uiFontFamily)
                      .fontSize(11)
                      .fontColor('#9A9A9A')
                      .width(16)
                      .textAlign(TextAlign.Center)
                    Text(fr.name).fontFamily(this.uiFontFamily)
                      .fontSize(12)
                      .fontColor('#D0D0D0')
                      .layoutWeight(1)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  } else {
                    Text(fr.change.status).fontFamily(this.uiFontFamily)
                      .fontSize(11)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(fileStatusColor(fr.change.status))
                      .width(18)
                      .textAlign(TextAlign.Center)
                    Text(fr.name).fontFamily(this.uiFontFamily)
                      .fontSize(12)
                      .fontColor('#D0D0D0')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Blank()
                    if (fr.change.additions >= 0 && fr.change.deletions >= 0) {
                      Text('+' + fr.change.additions.toString()).fontFamily('monospace')
                        .fontSize(10)
                        .fontColor('#73C991')
                      Text('-' + fr.change.deletions.toString()).fontFamily('monospace')
                        .fontSize(10)
                        .fontColor('#F14C4C')
                        .margin({ left: 4 })
                    }
                  }
                }
                .width('100%')
                .height(22)
                .padding({ left: 8 + fr.depth * 14, right: 6 })
                .onClick(() => {
                  if (fr.isDir) {
                    this.toggleDir(fr.path);
                  } else {
                    this.openCommitFile(row, fr.change);
                  }
                })
              }
            }, (fr: GitFileRowData) => fr.path + ':' + fr.depth.toString()
              + (this.collapsedDirs.indexOf(fr.path) >= 0 ? ':c' : ':e'))
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Auto)
        }
        .layoutWeight(1)
        .height('100%')
      }
      .layoutWeight(1)
      .height('100%')
      .backgroundColor('#252526')
    }
    .width('100%')
    .height(236)
    .backgroundColor('#252526')
    .border({ width: { bottom: 1 }, color: '#2B2B2B' })
  }

  @Builder BadgeList(row: GitRowData) {
    Row() {
      ForEach(row.badges, (b: RefBadge) => {
        this.BadgeView(b)
      }, (b: RefBadge) => b.kind + ':' + b.name)
    }
  }

  @Builder CommitRow(row: GitRowData, index: number) {
    Row() {
      GitGraphCellView({ cell: row.cell })
      Row() {
        if (row.badges.length > 0) {
          this.BadgeList(row)
          Text(row.commit.subject).fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#E0E0E0')
            .fontWeight(row.isHead ? FontWeight.Bold : FontWeight.Normal)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ left: 6 })
        } else {
          Text(row.commit.subject).fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor(row.uncommitted ? '#8AB4F8' : '#D0D0D0')
            .fontWeight(row.isHead ? FontWeight.Bold : FontWeight.Normal)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .height('100%')
      .padding({ left: 4, right: 4 })
      .alignItems(VerticalAlign.Center)
      if (row.uncommitted) {
        if (this.showDate) {
          Text(formatDate(row.commit.time)).fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#8A8A8A')
            .width(132)
            .maxLines(1)
        }
        if (this.showAuthor) {
          Text('').fontFamily(this.uiFontFamily).width(120)
        }
        if (this.showCommit) {
          Text('').fontFamily('monospace').width(78)
        }
      } else {
        if (this.showDate) {
          Text(formatDate(row.commit.time)).fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#9A9A9A')
            .width(132)
            .maxLines(1)
        }
        if (this.showAuthor) {
          Text(row.commit.author).fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#9A9A9A')
            .width(120)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.showCommit) {
          Text(row.commit.short()).fontFamily('monospace')
            .fontSize(11)
            .fontColor('#7A8A9A')
            .width(78)
        }
      }
    }
    .width('100%')
    .height(ROW_H)
    .backgroundColor(this.selected === index ? '#2A2D2E'
      : (this.rowIsCurrentFind(index) ? '#3A3A1A'
        : (this.hoverRow === index ? '#23272A' : '#1E1E1E')))
    .border({
      width: { left: this.selected === index ? 2 : 0 },
      color: '#0097FB'
    })
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.hoverRow = index;
      } else if (this.hoverRow === index) {
        this.hoverRow = -1;
      }
    })
    .onClick(() => {
      this.showRow(index);
    })
    .bindContextMenu(this.CommitMenu(row), ResponseType.RightClick | ResponseType.LongPress)
  }

  private repoLabel(): string {
    return this.repoPath().length > 0 ? this.repoDisplay(this.repoPath()) : '(no repository)';
  }

  @Builder TopControls() {
    Row() {
      Row() {
        Text('Repo: ').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#8A8A8A')
        Text(this.repoLabel()).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#E0E0E0')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 250 })
        Text(' \u25BE').fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#9A9A9A')
      }
      .height(24)
      .padding({ left: 8, right: 8 })
      .backgroundColor('#3C3C3C')
      .border({ width: 1, color: '#555555' })
      .borderRadius(3)
      .bindMenu(this.RepoMenu())

      Row() {
        Text('Branches: ').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#8A8A8A')
        Text(this.branchFilterLabel()).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#E0E0E0')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 180 })
        Text(' \u25BE').fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#9A9A9A')
      }
      .height(24)
      .padding({ left: 8, right: 8 })
      .backgroundColor('#3C3C3C')
      .border({ width: 1, color: '#555555' })
      .borderRadius(3)
      .margin({ left: 8 })
      .bindMenu(this.BranchFilterMenu())

      Row() {
        Text(this.showRemote ? '\u2611' : '\u2610').fontFamily(this.uiFontFamily)
          .fontSize(13)
          .fontColor(this.showRemote ? '#4EA1E0' : '#8A8A8A')
          .width(18)
        Text('Show Remote Branches').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#D0D0D0')
      }
      .height(24)
      .padding({ left: 6, right: 8 })
      .margin({ left: 10 })
      .onClick(() => {
        this.showRemote = !this.showRemote;
        this.reload();
      })

      Blank()

      Text('\u2315').fontFamily(this.uiFontFamily)
        .fontSize(15)
        .fontColor('#C8C8C8')
        .width(26)
        .height(24)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.findOpen = true;
        })
      Text('\u2699').fontFamily(this.uiFontFamily)
        .fontSize(15)
        .fontColor(this.settingsOpen ? '#FFFFFF' : '#C8C8C8')
        .width(26)
        .height(24)
        .textAlign(TextAlign.Center)
        .margin({ left: 2 })
        .bindPopup(this.settingsOpen, {
          builder: this.SettingsWidget,
          placement: Placement.BottomRight,
          popupColor: '#252526',
          radius: 6,
          backgroundBlurStyle: BlurStyle.NONE,
          onStateChange: (e) => {
            if (!e.isVisible) {
              this.settingsOpen = false;
            }
          }
        })
        .onClick(() => {
          this.settingsOpen = !this.settingsOpen;
        })
      Text('\u21E9').fontFamily(this.uiFontFamily)
        .fontSize(15)
        .fontColor('#C8C8C8')
        .width(26)
        .height(24)
        .textAlign(TextAlign.Center)
        .margin({ left: 2 })
        .onClick(() => {
          this.runAction('Fetching from remote(s)', GitApi.fetch(this.repoPath(), false));
        })
      Text(this.loading ? '\u22EF' : '\u21BB').fontFamily(this.uiFontFamily)
        .fontSize(15)
        .fontColor('#C8C8C8')
        .width(26)
        .height(24)
        .textAlign(TextAlign.Center)
        .margin({ left: 2 })
        .onClick(() => {
          if (!this.loading) {
            this.reload();
          }
        })
    }
    .width('100%')
    .height(36)
    .padding({ left: 10, right: 10 })
    .backgroundColor('#252526')
    .border({ width: { bottom: 1 }, color: '#2B2B2B' })
  }

  @Builder FindWidget() {
    Row() {
      TextInput({ text: this.findText, placeholder: 'Find' })
        .fontFamily(this.uiFontFamily)
        .fontSize('11vp')
        .fontColor('#E0E0E0')
        .placeholderColor('#7A7A7A')
        .backgroundColor('#3C3C3C')
        .height(26)
        .width(190)
        .padding({ left: 6, right: 6, top: 0, bottom: 0 })
        .border({ width: 1, color: '#4A4A4A' })
        .onChange((v: string) => {
          this.findText = v;
          this.runFind();
        })
        .onSubmit(() => {
          this.findMove(1);
        })
      Text('Aa').fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontWeight(this.findCase ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.findCase ? '#FFFFFF' : '#B0B0B0')
        .backgroundColor(this.findCase ? '#0E639C' : '#00000000')
        .width(24)
        .height(24)
        .textAlign(TextAlign.Center)
        .borderRadius(2)
        .margin({ left: 3 })
        .onClick(() => {
          this.findCase = !this.findCase;
          this.runFind();
        })
      Text('.*').fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontWeight(this.findRegex ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.findRegex ? '#FFFFFF' : '#B0B0B0')
        .backgroundColor(this.findRegex ? '#0E639C' : '#00000000')
        .width(24)
        .height(24)
        .textAlign(TextAlign.Center)
        .borderRadius(2)
        .margin({ left: 2 })
        .onClick(() => {
          this.findRegex = !this.findRegex;
          this.runFind();
        })
      Text(this.findPositionText()).fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#B0B0B0')
        .margin({ left: 6, right: 4 })
        .constraintSize({ minWidth: 42 })
        .textAlign(TextAlign.Center)
      Text('\u2191').fontFamily(this.uiFontFamily)
        .fontSize(13)
        .fontColor('#C8C8C8')
        .width(22)
        .height(24)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.findMove(-1);
        })
      Text('\u2193').fontFamily(this.uiFontFamily)
        .fontSize(13)
        .fontColor('#C8C8C8')
        .width(22)
        .height(24)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.findMove(1);
        })
      Text('\u2715').fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#C8C8C8')
        .width(22)
        .height(24)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.findOpen = false;
          this.findText = '';
          this.findMatches = [];
          this.findPos = -1;
        })
    }
    .padding({ left: 6, right: 6, top: 4, bottom: 4 })
    .backgroundColor('#252526')
    .border({ width: 1, color: '#454545' })
    .borderRadius(4)
    .shadow({ radius: 8, color: '#90000000', offsetX: 0, offsetY: 3 })
  }

  @Builder DialogOverlay() {
    Row() {
      Column() {
        Text(this.dialogTitle).fontFamily(this.uiFontFamily)
          .fontSize(14)
          .fontColor('#E0E0E0')
          .width('100%')
          .margin({ bottom: 8 })
        TextInput({ text: this.dialogValue, placeholder: this.dialogPlaceholder })
          .fontFamily(this.uiFontFamily)
          .fontSize('12vp')
          .fontColor('#E0E0E0')
          .placeholderColor('#7A7A7A')
          .backgroundColor('#3C3C3C')
          .height(30)
          .width('100%')
          .padding({ left: 8, right: 8, top: 0, bottom: 0 })
          .border({ width: 1, color: '#4A4A4A' })
          .onChange((v: string) => {
            this.dialogValue = v;
          })
          .onSubmit(() => {
            this.submitDialog();
          })
        Row() {
          Blank()
          Text('Cancel').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#E0E0E0')
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .backgroundColor('#3C3C3C')
            .borderRadius(2)
            .margin({ right: 8 })
            .onClick(() => {
              this.closeDialog();
            })
          Text('OK').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .padding({ left: 14, right: 14, top: 5, bottom: 5 })
            .backgroundColor('#0E639C')
            .borderRadius(2)
            .onClick(() => {
              this.submitDialog();
            })
        }
        .width('100%')
        .margin({ top: 12 })
      }
      .width(340)
      .padding(14)
      .backgroundColor('#252526')
      .border({ width: 1, color: '#454545' })
      .borderRadius(6)
      .shadow({ radius: 16, color: '#90000000', offsetX: 0, offsetY: 5 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('#66000000')
    .onClick(() => {
      this.closeDialog();
    })
  }

  build() {
    Stack() {
      Column() {
        this.TopControls()
        if (this.problem.length > 0 || this.status.length > 0) {
          Row() {
            Text(this.problem.length > 0 ? this.problem : this.status)
              .fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor(this.problem.length > 0 ? '#FF8080' : '#8AB4F8')
              .layoutWeight(1)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.busy) {
              Text('\u22EF').fontFamily(this.uiFontFamily)
                .fontSize(13)
                .fontColor('#8AB4F8')
            }
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .backgroundColor('#252526')
        }
        Row() {
          Row() {
            Text('Graph').fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor('#B8B8B8')
          }
          .width(this.graphWidth)
          .height(26)
          .padding({ left: 8 })
          .border({ width: { right: 1 }, color: '#333333' })
          Text('Description').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#B8B8B8')
            .layoutWeight(1)
            .height(26)
            .padding({ left: 6 })
            .border({ width: { right: 1 }, color: '#333333' })
          if (this.showDate) {
            Text('Date').fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor('#B8B8B8')
              .width(132)
              .height(26)
              .padding({ left: 6 })
              .border({ width: { right: 1 }, color: '#333333' })
          }
          if (this.showAuthor) {
            Text('Author').fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor('#B8B8B8')
              .width(120)
              .height(26)
              .padding({ left: 6 })
              .border({ width: { right: 1 }, color: '#333333' })
          }
          if (this.showCommit) {
            Text('Commit').fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor('#B8B8B8')
              .width(78)
              .height(26)
              .padding({ left: 6 })
          }
        }
        .width('100%')
        .height(26)
        .backgroundColor('#252526')
        .border({ width: { bottom: 1 }, color: '#3A3A3A' })

        Stack({ alignContent: Alignment.TopEnd }) {
          if (this.rows.length === 0 && !this.loading) {
            Column() {
              Text(this.problem.length > 0 ? this.problem : 'No commits found')
                .fontFamily(this.uiFontFamily)
                .fontSize(12)
                .fontColor('#8A8A8A')
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
          } else {
            List({ scroller: this.scroller }) {
              ForEach(this.rows, (row: GitRowData, index: number) => {
                ListItem() {
                  Column() {
                    this.CommitRow(row, index)
                    if (this.selected === index) {
                      this.DetailsInline(row)
                    }
                  }
                  .width('100%')
                }
              }, (row: GitRowData) => row.key)
              if (this.hasMore) {
                ListItem() {
                  Row() {
                    Text(this.loadingMore ? 'Loading...' : 'Load More Commits')
                      .fontFamily(this.uiFontFamily)
                      .fontSize(12)
                      .fontColor('#4EA1E0')
                      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                      .onClick(() => {
                        this.loadMore();
                      })
                  }
                  .width('100%')
                  .height(34)
                  .justifyContent(FlexAlign.Center)
                  .backgroundColor('#252526')
                }
              }
            }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Auto)
            .onReachEnd(() => {
              // Load more on demand through the footer button.
            })
          }
          if (this.findOpen) {
            Column() {
              this.FindWidget()
            }
            .margin({ top: 8, right: 12 })
          }
        }
        .layoutWeight(1)
        .width('100%')

        Row() {
          Text(this.loading ? 'Loading commits...' : '')
            .fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor('#7A7A7A')
            .layoutWeight(1)
            .padding({ left: 10 })
          Text(this.loadedCommits.length.toString() + ' commits')
            .fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor('#7A7A7A')
            .padding({ right: 10 })
        }
        .width('100%')
        .height(20)
        .backgroundColor('#1E1E1E')
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#1E1E1E')

      if (this.dialogOpen) {
        this.DialogOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#1E1E1E')
  }
}
