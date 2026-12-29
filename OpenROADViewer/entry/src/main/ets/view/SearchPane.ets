import { KeyCode } from '@kit.InputKit';
import { LocalError } from '../common/LocalFs';
import { HistoryStore } from '../common/HistoryStore';
import { HighlightSegment, ReplaceResult, SearchHit, SearchOptions, SearchResult, highlightLine, replaceTree, searchTreeAsync } from '../common/LocalSearch';

class DisplayHit {
  path: string = '';
  line: number = 0;
  parts: HighlightSegment[] = [];
}

class HitGroup {
  path: string = '';
  name: string = '';
  dir: string = '';
  hits: DisplayHit[] = [];
}

class DirNode {
  path: string = '';
  name: string = '';
  dirs: DirNode[] = [];
  files: HitGroup[] = [];
}

class ResultRow {
  type: string = 'hit';
  key: string = '';
  groupPath: string = '';
  path: string = '';
  name: string = '';
  dir: string = '';
  line: number = 0;
  count: number = 0;
  depth: number = 0;
  parts: HighlightSegment[] = [];
}

function makeGroups(hits: SearchHit[], root: string, opts: SearchOptions): HitGroup[] {
  const out: HitGroup[] = [];
  for (const hit of hits) {
    let g: HitGroup | undefined = undefined;
    for (const item of out) {
      if (item.path === hit.path) {
        g = item;
        break;
      }
    }
    if (g === undefined) {
      g = new HitGroup();
      g.path = hit.path;
      let rel: string = hit.path;
      if (root.length > 0 && rel.startsWith(root)) {
        rel = rel.substring(root.length);
        while (rel.startsWith('/')) {
          rel = rel.substring(1);
        }
      }
      const slash: number = rel.lastIndexOf('/');
      g.name = slash >= 0 ? rel.substring(slash + 1) : rel;
      g.dir = slash > 0 ? rel.substring(0, slash) : '';
      out.push(g);
    }
    const dh: DisplayHit = new DisplayHit();
    dh.path = hit.path;
    dh.line = hit.line;
    dh.parts = highlightLine(hit.text.length > 0 ? hit.text : ' ', opts);
    g.hits.push(dh);
  }
  return out;
}

function buildDirTree(groups: HitGroup[]): DirNode {
  const root: DirNode = new DirNode();
  for (const g of groups) {
    let node: DirNode = root;
    if (g.dir.length > 0) {
      const parts: string[] = g.dir.split('/');
      let acc: string = '';
      for (const part of parts) {
        if (part.length === 0) {
          continue;
        }
        acc = acc.length > 0 ? acc + '/' + part : part;
        let next: DirNode | undefined = undefined;
        for (const d of node.dirs) {
          if (d.path === acc) {
            next = d;
            break;
          }
        }
        if (next === undefined) {
          next = new DirNode();
          next.path = acc;
          next.name = part;
          node.dirs.push(next);
        }
        node = next;
      }
    }
    node.files.push(g);
  }
  sortDirTree(root);
  return root;
}

function sortDirTree(node: DirNode): void {
  node.dirs.sort((a: DirNode, b: DirNode): number => {
    if (a.name < b.name) {
      return -1;
    }
    return a.name > b.name ? 1 : 0;
  });
  node.files.sort((a: HitGroup, b: HitGroup): number => {
    if (a.name < b.name) {
      return -1;
    }
    return a.name > b.name ? 1 : 0;
  });
  for (const d of node.dirs) {
    sortDirTree(d);
  }
}

function countDir(node: DirNode): number {
  let n: number = 0;
  for (const g of node.files) {
    n += g.hits.length;
  }
  for (const d of node.dirs) {
    n += countDir(d);
  }
  return n;
}

function collectDirPaths(node: DirNode, out: string[]): void {
  for (const d of node.dirs) {
    out.push(d.path);
    collectDirPaths(d, out);
  }
}

function fileExt(name: string): string {
  const dot: number = name.lastIndexOf('.');
  if (dot <= 0 || dot >= name.length - 1) {
    return '';
  }
  return name.substring(dot + 1).toLowerCase();
}

function fileGlyph(name: string): string {
  const ext: string = fileExt(name);
  switch (ext) {
    case 'ets': return 'E';
    case 'ts': case 'tsx': return 'TS';
    case 'js': case 'jsx': return 'JS';
    case 'json': return '{}';
    case 'md': return 'M';
    case 'c': case 'h': return 'C';
    case 'cc': case 'cpp': case 'cxx': case 'hpp': return 'C+';
    case 'py': return 'PY';
    case 'v': case 'sv': case 'svh': return 'V';
    case 'sh': case 'zsh': return 'SH';
    case 'makefile': case 'mk': return 'MK';
    case 'html': case 'xml': return '<>';
    case 'css': return 'CS';
    default: return ext.length > 0 ? ext.substring(0, 2).toUpperCase() : '-';
  }
}

function fileGlyphColor(name: string): string {
  const ext: string = fileExt(name);
  switch (ext) {
    case 'ets': return '#4EC9B0';
    case 'ts': case 'tsx': return '#3178C6';
    case 'js': case 'jsx': return '#E8C547';
    case 'json': return '#CBCB41';
    case 'md': return '#4EA1E0';
    case 'c': case 'h': case 'cc': case 'cpp': case 'cxx': case 'hpp': return '#6295CB';
    case 'py': return '#4B8BBE';
    case 'v': case 'sv': case 'svh': return '#22AD85';
    case 'sh': case 'zsh': return '#89E051';
    case 'makefile': case 'mk': return '#6A9955';
    case 'html': case 'xml': case 'css': return '#E34C26';
    default: return '#9A9A9A';
  }
}

function hasKey(list: string[], key: string): boolean {
  for (const item of list) {
    if (item === key) {
      return true;
    }
  }
  return false;
}

// Explorer-side search modelled after MKCode/VS Code: search input with
// embedded case/word/regex toggles, collapsible replace row, details filters
// and results shown by file or as a directory tree.
@Component
export struct SearchPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop @Watch('onRootChanged') root: string = '';
  onOpenFile: (path: string, line: number) => void = (path: string, line: number) => {};
  onReplaced: () => void = () => {};

  @State query: string = '';
  @State replaceText: string = '';
  @State include: string = '';
  @State exclude: string = '';
  @State subdir: string = '';
  @State caseSensitive: boolean = false;
  @State wholeWord: boolean = false;
  @State useRegex: boolean = false;
  @State preserveCase: boolean = false;
  @State fileMode: boolean = false;
  @State useExcludeSettings: boolean = true;
  @State showReplace: boolean = true;
  @State showDetails: boolean = false;
  @State treeView: boolean = false;
  @State hits: SearchHit[] = [];
  @State groups: HitGroup[] = [];
  @State rows: ResultRow[] = [];
  @State collapsedPaths: string[] = [];
  @State collapsedDirs: string[] = [];
  @State state: string = '';
  @State searching: boolean = false;
  @State hoverIcon: string = '';
  @State selectedKey: string = '';
  @State history: string[] = [];
  @State historyIndex: number = -1;

  @StorageLink('searchFocusTick') @Watch('onFocusTick') searchFocusTick: number = 0;
  @StorageLink('searchFocusWhat') searchFocusWhat: string = 'query';

  private timer: number = -1;
  private searchGen: number = 0;
  private historyDraft: string = '';
  private skipRecord: boolean = false;

  aboutToAppear(): void {
    HistoryStore.instance().init().then(() => {
      this.refreshHistory();
    }).catch(() => {
      this.refreshHistory();
    });
  }

  aboutToDisappear(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  onRootChanged(): void {
    this.clearResults();
  }

  private refreshHistory(): void {
    this.history = HistoryStore.instance().searchQueries().slice(0, 12);
  }

  private recordQuery(q: string): void {
    HistoryStore.instance().recordSearch(q);
    this.refreshHistory();
    this.historyIndex = -1;
  }

  private pickHistory(index: number): void {
    if (index < 0 || index >= this.history.length) {
      return;
    }
    this.historyIndex = index;
    this.query = this.history[index];
    this.skipRecord = true;
    this.schedule();
  }

  private moveHistory(delta: number): void {
    if (this.history.length === 0) {
      return;
    }
    if (this.historyIndex < 0) {
      this.historyDraft = this.query;
    }
    let next: number = this.historyIndex;
    if (delta < 0) {
      if (this.historyIndex < 0) {
        next = 0;
      } else if (this.historyIndex < this.history.length - 1) {
        next = this.historyIndex + 1;
      }
    } else {
      next = this.historyIndex - 1;
    }
    if (next < 0) {
      this.historyIndex = -1;
      this.query = this.historyDraft;
      this.skipRecord = true;
      this.schedule();
      return;
    }
    this.pickHistory(next);
  }

  onFocusTick(): void {
    this.refreshHistory();
    const id: string = this.searchFocusWhat === 'replace' ? 'search-replace' : 'search-query';
    if (this.searchFocusWhat === 'replace') {
      this.showReplace = true;
    }
    setTimeout(() => {
      focusControl.requestFocus(id);
    }, 40);
  }

  private options(): SearchOptions {
    const o: SearchOptions = new SearchOptions();
    o.query = this.query.trim();
    o.mode = this.fileMode ? 'files' : 'content';
    o.caseSensitive = this.caseSensitive;
    o.wholeWord = this.wholeWord;
    o.regex = this.useRegex;
    o.preserveCase = this.preserveCase;
    o.include = this.include;
    o.exclude = this.exclude;
    o.subdir = this.subdir;
    o.useExcludeSettings = this.useExcludeSettings;
    return o;
  }

  private resultSummary(): string {
    if (this.searching) {
      return 'Searching...';
    }
    if (this.state.length > 0) {
      return this.state;
    }
    if (this.hits.length === 0) {
      return '';
    }
    const files: number = this.groups.length;
    const results: number = this.hits.length;
    return results.toString() + (results === 1 ? ' result in ' : ' results in ')
      + files.toString() + (files === 1 ? ' file' : ' files');
  }

  private clearResults(): void {
    this.searchGen += 1;
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
    this.hits = [];
    this.groups = [];
    this.rows = [];
    this.collapsedPaths = [];
    this.collapsedDirs = [];
    this.selectedKey = '';
    this.state = '';
    this.searching = false;
  }

  private schedule(): void {
    this.searchGen += 1;
    if (this.timer >= 0) {
      clearTimeout(this.timer);
    }
    this.timer = setTimeout(() => {
      this.timer = -1;
      this.run();
    }, 200);
  }

  private run(): void {
    const q: string = this.query.trim();
    if (q.length === 0 || this.root.length === 0) {
      this.clearResults();
      return;
    }
    if (this.skipRecord) {
      this.skipRecord = false;
    } else {
      this.recordQuery(q);
    }
    this.searchGen += 1;
    const gen: number = this.searchGen;
    this.searching = true;
    this.state = 'Searching...';
    const opts: SearchOptions = this.options();
    const root: string = this.root;
    searchTreeAsync(root, opts, () => gen !== this.searchGen, (dir: string) => {}).then((res: SearchResult) => {
      if (gen !== this.searchGen) {
        return;
      }
      if (res.error.length > 0) {
        this.state = res.error;
        this.hits = [];
        this.groups = [];
        this.rows = [];
      } else {
        this.hits = res.hits;
        this.groups = makeGroups(res.hits, root, opts);
        this.collapsedPaths = [];
        this.collapsedDirs = [];
        this.selectedKey = '';
        this.rows = this.buildRows();
        this.state = res.hits.length === 0 ? 'No results found' : '';
      }
      this.searching = false;
    }).catch((e: Object) => {
      if (gen !== this.searchGen) {
        return;
      }
      const err: LocalError = e as LocalError;
      this.state = err.message.length > 0 ? err.message : 'Search failed';
      this.searching = false;
    });
  }

  private replaceAll(): void {
    const q: string = this.query.trim();
    if (q.length === 0 || this.root.length === 0 || this.fileMode) {
      return;
    }
    this.searching = true;
    this.state = 'Replacing...';
    const opts: SearchOptions = this.options();
    const replacement: string = this.replaceText;
    setTimeout(() => {
      try {
        const res: ReplaceResult = replaceTree(this.root, opts, replacement, (dir: string) => {});
        if (res.error.length > 0) {
          this.state = res.error;
        } else if (res.replacements === 0) {
          this.state = 'Nothing replaced';
        } else {
          this.state = 'Replaced ' + res.replacements.toString() + ' in '
            + res.files.toString() + ' file(s)';
          this.hits = [];
          this.groups = [];
          this.rows = [];
          this.collapsedPaths = [];
          this.collapsedDirs = [];
          this.onReplaced();
        }
      } catch (e) {
        const err: LocalError = e as LocalError;
        this.state = err.message.length > 0 ? err.message : 'Replace failed';
      }
      this.searching = false;
    }, 40);
  }

  private isCollapsed(path: string): boolean {
    return hasKey(this.collapsedPaths, path);
  }

  private isDirCollapsed(path: string): boolean {
    return hasKey(this.collapsedDirs, path);
  }

  private allCollapsed(): boolean {
    if (this.groups.length === 0) {
      return false;
    }
    if (this.treeView) {
      const root: DirNode = buildDirTree(this.groups);
      const dirs: string[] = [];
      collectDirPaths(root, dirs);
      for (const d of dirs) {
        if (!this.isDirCollapsed(d)) {
          return false;
        }
      }
    }
    for (const g of this.groups) {
      if (!this.isCollapsed(g.path)) {
        return false;
      }
    }
    return true;
  }

  private toggleGroup(path: string): void {
    const out: string[] = [];
    let found: boolean = false;
    for (const p of this.collapsedPaths) {
      if (p === path) {
        found = true;
      } else {
        out.push(p);
      }
    }
    if (!found) {
      out.push(path);
    }
    this.collapsedPaths = out;
    this.rows = this.buildRows();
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
    this.rows = this.buildRows();
  }

  private toggleAllGroups(): void {
    if (this.allCollapsed()) {
      this.collapsedPaths = [];
      this.collapsedDirs = [];
    } else {
      const out: string[] = [];
      for (const g of this.groups) {
        out.push(g.path);
      }
      this.collapsedPaths = out;
      if (this.treeView) {
        const root: DirNode = buildDirTree(this.groups);
        const dirs: string[] = [];
        collectDirPaths(root, dirs);
        this.collapsedDirs = dirs;
      } else {
        this.collapsedDirs = [];
      }
    }
    this.rows = this.buildRows();
  }

  private setTreeView(value: boolean): void {
    if (this.treeView === value) {
      return;
    }
    this.treeView = value;
    this.rows = this.buildRows();
  }

  private fileRow(g: HitGroup, depth: number): ResultRow {
    const r: ResultRow = new ResultRow();
    r.type = 'file';
    r.key = 'f:' + g.path;
    r.groupPath = g.path;
    r.path = g.path;
    r.name = g.name;
    r.dir = g.dir;
    r.depth = depth;
    r.count = g.hits.length;
    return r;
  }

  private hitRow(g: HitGroup, hit: DisplayHit, index: number, depth: number): ResultRow {
    const r: ResultRow = new ResultRow();
    r.type = 'hit';
    r.key = 'h:' + g.path + ':' + hit.line.toString() + ':' + index.toString();
    r.groupPath = g.path;
    r.path = hit.path;
    r.line = hit.line;
    r.parts = hit.parts;
    r.depth = depth;
    return r;
  }

  private dirRow(d: DirNode, depth: number): ResultRow {
    const r: ResultRow = new ResultRow();
    r.type = 'dir';
    r.key = 'd:' + d.path;
    r.path = d.path;
    r.name = d.name;
    r.depth = depth;
    r.count = countDir(d);
    return r;
  }

  private flattenDir(node: DirNode, depth: number, tree: boolean, cp: string[],
                     cd: string[], out: ResultRow[]): void {
    for (const d of node.dirs) {
      out.push(this.dirRow(d, depth));
      if (!hasKey(cd, d.path)) {
        this.flattenDir(d, depth + 1, tree, cp, cd, out);
      }
    }
    for (const g of node.files) {
      out.push(this.fileRow(g, depth));
      if (!hasKey(cp, g.path)) {
        for (let i: number = 0; i < g.hits.length; i++) {
          out.push(this.hitRow(g, g.hits[i], i, depth + 1));
        }
      }
    }
  }

  private buildRows(): ResultRow[] {
    const out: ResultRow[] = [];
    if (!this.treeView) {
      for (const g of this.groups) {
        out.push(this.fileRow(g, 0));
        if (!this.isCollapsed(g.path)) {
          for (let i: number = 0; i < g.hits.length; i++) {
            out.push(this.hitRow(g, g.hits[i], i, 1));
          }
        }
      }
      return out;
    }
    const rootNode: DirNode = buildDirTree(this.groups);
    this.flattenDir(rootNode, 0, true, this.collapsedPaths, this.collapsedDirs, out);
    return out;
  }

  private rowKey(row: ResultRow): string {
    if (row.type === 'file') {
      return row.key + (this.isCollapsed(row.groupPath) ? ':c' : ':e');
    }
    if (row.type === 'dir') {
      return row.key + (this.isDirCollapsed(row.path) ? ':c' : ':e');
    }
    return row.key;
  }

  private toggleOn(which: string): boolean {
    if (which === 'case') {
      return this.caseSensitive;
    }
    if (which === 'word') {
      return this.wholeWord;
    }
    return this.useRegex;
  }

  private toggleLabel(which: string): string {
    if (which === 'case') {
      return 'Aa';
    }
    if (which === 'word') {
      return 'ab';
    }
    return '.*';
  }

  private flipToggle(which: string): void {
    if (which === 'case') {
      this.caseSensitive = !this.caseSensitive;
    } else if (which === 'word') {
      this.wholeWord = !this.wholeWord;
    } else {
      this.useRegex = !this.useRegex;
    }
    this.schedule();
  }

  @Builder IconButton(glyph: string, tip: string, action: () => void) {
    Text(glyph).fontFamily(this.uiFontFamily)
      .fontSize(15)
      .fontColor('#C8C8C8')
      .width(24)
      .height(24)
      .textAlign(TextAlign.Center)
      .borderRadius(3)
      .backgroundColor(this.hoverIcon === tip ? '#3C3C3C' : '#00000000')
      .onHover((isHover: boolean) => {
        this.hoverIcon = isHover ? tip : (this.hoverIcon === tip ? '' : this.hoverIcon);
      })
      .onClick(action)
  }

  @Builder CollapseButton() {
    Text(this.allCollapsed() ? '\u21E3' : '\u21E1').fontFamily(this.uiFontFamily)
      .fontSize(17)
      .fontColor('#D0D0D0')
      .width(24)
      .height(24)
      .textAlign(TextAlign.Center)
      .borderRadius(3)
      .backgroundColor(this.hoverIcon === 'collapse' ? '#3C3C3C' : '#00000000')
      .onHover((isHover: boolean) => {
        this.hoverIcon = isHover ? 'collapse' : (this.hoverIcon === 'collapse' ? '' : this.hoverIcon);
      })
      .onClick(() => {
        this.toggleAllGroups();
      })
  }

  @Builder SearchToggle(which: string) {
    Text(this.toggleLabel(which)).fontFamily(this.uiFontFamily)
      .fontSize(10)
      .fontWeight(this.toggleOn(which) ? FontWeight.Bold : FontWeight.Normal)
      .fontColor(this.toggleOn(which) ? '#FFFFFF' : '#B0B0B0')
      .backgroundColor(this.toggleOn(which) ? '#0E639C' : '#00000000')
      .border({
        width: this.toggleOn(which) ? 1 : 0,
        color: '#4EA1E0'
      })
      .width(27)
      .height('100%')
      .textAlign(TextAlign.Center)
      .borderRadius(2)
      .onClick(() => {
        this.flipToggle(which);
      })
  }

  @Builder ViewIconButton(glyph: string, active: boolean, tip: string, action: () => void) {
    Text(glyph).fontFamily(this.uiFontFamily)
      .fontSize(15)
      .fontColor(active ? '#FFFFFF' : '#A0A0A0')
      .width(24)
      .height(22)
      .textAlign(TextAlign.Center)
      .borderRadius(3)
      .backgroundColor(this.hoverIcon === tip ? '#3C3C3C' : '#00000000')
      .margin({ left: 2 })
      .onHover((isHover: boolean) => {
        this.hoverIcon = isHover ? tip : (this.hoverIcon === tip ? '' : this.hoverIcon);
      })
      .onClick(action)
  }

  @Builder FilterInput(placeholder: string, value: string, onInput: (v: string) => void) {
    TextInput({ text: value, placeholder: placeholder }).fontFamily(this.uiFontFamily)
      .fontSize('10vp')
      .fontColor('#D0D0D0')
      .placeholderColor('#7A7A7A')
      .backgroundColor('#3C3C3C')
      .height(30)
      .width('100%')
      .padding({ left: 8, right: 8, top: 0, bottom: 0 })
      .borderRadius(2)
      .margin({ left: 6, right: 6, bottom: 4 })
      .onChange(onInput)
  }

  build() {
    Column() {
      Row() {
        Text('SEARCH').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#CCCCCC')
          .layoutWeight(1)
        this.IconButton('\u21BB', 'refresh', () => {
          this.run();
        })
        this.IconButton('\u2715', 'clear', () => {
          this.query = '';
          this.clearResults();
        })
        this.CollapseButton()
      }
      .width('100%')
      .height(35)
      .padding({ left: 12, right: 6 })
      .backgroundColor('#252526')
      .border({ width: { bottom: 1 }, color: '#2B2B2B' })

      Row() {
        Text(this.showReplace ? '\u25BE' : '\u25B8').fontFamily(this.uiFontFamily)
          .fontSize(16)
          .fontColor('#C0C0C0')
          .width(24)
          .height(this.showReplace ? 72 : 34)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.showReplace = !this.showReplace;
          })

        Column() {
          Row() {
            TextInput({ text: this.query, placeholder: 'Search' }).fontFamily(this.uiFontFamily)
              .id('search-query')
              .fontSize('11vp')
              .fontColor('#D0D0D0')
              .placeholderColor('#7A7A7A')
              .backgroundColor('#00000000')
              .layoutWeight(1)
              .height(30)
              .padding({ left: 8, right: 4, top: 0, bottom: 0 })
              .onChange((v: string) => {
                if (v === this.query) {
                  return;
                }
                this.query = v;
                this.historyIndex = -1;
                this.skipRecord = false;
                this.schedule();
              })
              .onSubmit(() => {
                this.skipRecord = false;
                this.run();
              })
              .onFocus(() => {
                this.refreshHistory();
              })
              .onBlur(() => {
                this.historyIndex = -1;
              })
              .onKeyEvent((e: KeyEvent) => {
                if (e.type !== KeyType.Down) {
                  return;
                }
                if (e.keyCode === KeyCode.KEYCODE_DPAD_UP) {
                  e.stopPropagation();
                  this.refreshHistory();
                  this.moveHistory(-1);
                } else if (e.keyCode === KeyCode.KEYCODE_DPAD_DOWN) {
                  e.stopPropagation();
                  this.moveHistory(1);
                } else if (e.keyCode === KeyCode.KEYCODE_ESCAPE) {
                  e.stopPropagation();
                  this.historyIndex = -1;
                }
              })
            this.SearchToggle('case')
            this.SearchToggle('word')
            this.SearchToggle('regex')
          }
          .width('100%')
          .height(34)
          .backgroundColor('#3C3C3C')
          .borderRadius(2)

          if (this.historyIndex >= 0 && this.history.length > 0) {
            Column() {
              List() {
                ForEach(this.history, (item: string, index: number) => {
                  ListItem() {
                    Row() {
                      Text('\u21BB').fontFamily(this.uiFontFamily)
                        .fontSize(10)
                        .fontColor(index === this.historyIndex ? '#FFFFFF' : '#8A8A8A')
                        .margin({ right: 6 })
                      Text(item).fontFamily(this.uiFontFamily)
                        .fontSize(12)
                        .fontColor(index === this.historyIndex ? '#FFFFFF' : '#D0D0D0')
                        .layoutWeight(1)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .width('100%')
                    .height(26)
                    .padding({ left: 8, right: 8 })
                    .backgroundColor(index === this.historyIndex ? '#094771' : '#00000000')
                    .onClick(() => {
                      this.pickHistory(index);
                    })
                  }
                }, (item: string, index: number) => item + ':' + index.toString())
              }
              .width('100%')
              .height(this.history.length > 5 ? 140 : this.history.length * 26)
              .scrollBar(BarState.Auto)
            }
            .width('100%')
            .backgroundColor('#2D2D30')
            .border({ width: 1, color: '#454545' })
            .borderRadius(2)
            .margin({ top: 2 })
          }

          if (this.showReplace) {
            Row() {
              Row() {
                TextInput({ text: this.replaceText, placeholder: 'Replace' }).fontFamily(this.uiFontFamily)
                  .id('search-replace')
                  .fontSize('11vp')
                  .fontColor('#D0D0D0')
                  .placeholderColor('#7A7A7A')
                  .backgroundColor('#00000000')
                  .layoutWeight(1)
                  .height(30)
                  .padding({ left: 8, right: 4, top: 0, bottom: 0 })
                  .enabled(!this.fileMode)
                  .onChange((v: string) => {
                    this.replaceText = v;
                  })
                Text('aA').fontFamily(this.uiFontFamily)
                  .fontSize(10)
                  .fontWeight(this.preserveCase ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.preserveCase ? '#FFFFFF' : '#B0B0B0')
                  .backgroundColor(this.preserveCase ? '#0E639C' : '#00000000')
                  .border({ width: this.preserveCase ? 1 : 0, color: '#4EA1E0' })
                  .width(27)
                  .height('100%')
                  .textAlign(TextAlign.Center)
                  .borderRadius(2)
                  .onClick(() => {
                    this.preserveCase = !this.preserveCase;
                  })
              }
              .layoutWeight(1)
              .height(34)
              .backgroundColor('#3C3C3C')
              .borderRadius(2)

              Text('\u21C6').fontFamily(this.uiFontFamily)
                .id('search-replace-all')
                .fontSize(14)
                .fontColor('#FFFFFF')
                .width(28)
                .height(34)
                .textAlign(TextAlign.Center)
                .backgroundColor(this.query.trim().length > 0 && !this.fileMode && !this.searching
                  ? '#0E639C' : '#3C3C3C')
                .borderRadius(2)
                .margin({ left: 4 })
                .onClick(() => {
                  this.replaceAll();
                })
            }
            .width('100%')
            .margin({ top: 4 })
          }
        }
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 6, right: 8, top: 6 })

      Row() {
        Blank()
        Text('\u2261').fontFamily(this.uiFontFamily)
          .fontSize(17)
          .fontColor(this.showDetails ? '#FFFFFF' : '#A0A0A0')
          .width(24)
          .height(22)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.showDetails = !this.showDetails;
          })
      }
      .width('100%')
      .padding({ left: 6, right: 8, top: 2, bottom: 2 })

      if (this.showDetails) {
        this.FilterInput('e.g. *.ts, src/**/include', this.include, (v: string) => {
          this.include = v;
          this.schedule();
        })
        this.FilterInput('e.g. *.ts, src/**/exclude', this.exclude, (v: string) => {
          this.exclude = v;
          this.schedule();
        })
        Row() {
          Stack() {
            if (this.useExcludeSettings) {
              Text('\u2713').fontFamily(this.uiFontFamily)
                .fontSize(11)
                .fontColor('#FFFFFF')
            }
          }
          .width(15)
          .height(15)
          .backgroundColor(this.useExcludeSettings ? '#007ACC' : '#3C3C3C')
          .border({ width: 1, color: this.useExcludeSettings ? '#007ACC' : '#5A5A5A' })
          .borderRadius(2)
          Text('Use Exclude Settings and Ignore Files').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#D0D0D0')
            .margin({ left: 7 })
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 6, right: 8, top: 2, bottom: 5 })
        .onClick(() => {
          this.useExcludeSettings = !this.useExcludeSettings;
          this.schedule();
        })
      }

      Row() {
        Text(this.resultSummary()).fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#8A8A8A')
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        this.ViewIconButton('\u2630', !this.treeView, 'listview', () => {
          this.setTreeView(false);
        })
        this.ViewIconButton('\u2637', this.treeView, 'treeview', () => {
          this.setTreeView(true);
        })
      }
      .width('100%')
      .padding({ left: 10, right: 6, top: 1, bottom: 3 })

      List() {
        ForEach(this.rows, (row: ResultRow) => {
          ListItem() {
            if (row.type === 'dir') {
              Row() {
                Text(this.isDirCollapsed(row.path) ? '\u25B8' : '\u25BE').fontFamily(this.uiFontFamily)
                  .fontSize(15)
                  .fontColor('#A8A8A8')
                  .width(20)
                  .textAlign(TextAlign.Center)
                Text(row.name).fontFamily(this.uiFontFamily)
                  .fontSize(12)
                  .fontColor('#D8D8D8')
                  .fontWeight(FontWeight.Medium)
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(row.count.toString()).fontFamily(this.uiFontFamily)
                  .fontSize(10)
                  .fontColor('#E0E0E0')
                  .backgroundColor('#4D4D4D')
                  .borderRadius(8)
                  .padding({ left: 5, right: 5, top: 1, bottom: 1 })
              }
              .width('100%')
              .height(24)
              .padding({ left: 2 + row.depth * 14, right: 8 })
              .onClick(() => {
                this.toggleDir(row.path);
              })
            } else if (row.type === 'file') {
              Row() {
                Text(this.isCollapsed(row.groupPath) ? '\u25B8' : '\u25BE').fontFamily(this.uiFontFamily)
                  .fontSize(15)
                  .fontColor('#A8A8A8')
                  .width(18)
                  .textAlign(TextAlign.Center)
                Text(fileGlyph(row.name)).fontFamily('monospace')
                  .fontSize(8)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(fileGlyphColor(row.name))
                  .width(18)
                  .textAlign(TextAlign.Center)
                Text(row.name).fontFamily(this.uiFontFamily)
                  .fontSize(12)
                  .fontColor('#D0D0D0')
                  .maxLines(1)
                if (!this.treeView && row.dir.length > 0) {
                  Text(row.dir).fontFamily(this.uiFontFamily)
                    .fontSize(10)
                    .fontColor('#808080')
                    .layoutWeight(1)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .margin({ left: 6 })
                } else {
                  Blank()
                }
                Text(row.count.toString()).fontFamily(this.uiFontFamily)
                  .fontSize(10)
                  .fontColor('#E0E0E0')
                  .backgroundColor('#4D4D4D')
                  .borderRadius(8)
                  .padding({ left: 5, right: 5, top: 1, bottom: 1 })
              }
              .width('100%')
              .height(24)
              .padding({ left: 2 + row.depth * 14, right: 8 })
              .onClick(() => {
                this.toggleGroup(row.groupPath);
              })
            } else {
              Row() {
                if (row.line > 0) {
                  Text(row.line.toString()).fontFamily(this.uiFontFamily)
                    .fontSize(10)
                    .fontColor('#6A8CAF')
                    .width(30)
                    .textAlign(TextAlign.End)
                    .margin({ right: 6 })
                }
                Text() {
                  ForEach(row.parts, (seg: HighlightSegment, si: number) => {
                    Span(seg.text)
                      .fontColor(seg.hit ? '#FFD54A' : '#C8C8C8')
                      .fontWeight(seg.hit ? FontWeight.Bold : FontWeight.Normal)
                  }, (seg: HighlightSegment, si: number) => si.toString() + seg.text)
                }
                .fontSize(11)
                .fontFamily('monospace')
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .width('100%')
              .height(21)
              .padding({ left: 22 + row.depth * 12, right: 8 })
              .backgroundColor(this.selectedKey === row.key ? '#264F78' : '#00000000')
              .border({
                width: { left: this.selectedKey === row.key ? 2 : 0 },
                color: '#0097FB'
              })
              .onClick(() => {
                this.selectedKey = row.key;
                this.onOpenFile(row.path, row.line);
              })
            }
          }
        }, (row: ResultRow) => this.rowKey(row))
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#252526')
  }
}
