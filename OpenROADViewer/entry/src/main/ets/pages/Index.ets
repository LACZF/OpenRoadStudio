import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { common, Want } from '@kit.AbilityKit';
import { pointer, KeyCode } from '@kit.InputKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { VIEWER_DEFAULT_PORT } from '../common/ViewerProtocol';
import { HistEntry, HistKind, HistoryStore } from '../common/HistoryStore';
import {
  activateUris, baseName, canList, createEmpty, exists, joinPath, localErrorText, localPathOf,
  makeDir, parentOf, pickFiles, pickFolder, persistUri, workspaceDir
} from '../common/LocalFs';
import { SessionManager } from '../model/SessionManager';
import { TabItem, TabKind } from '../model/TabItem';
import { ShortcutStore } from '../common/Shortcuts';
import {
  QuickItem, QuickSymbol, buildSymbolIndex, fuzzyMatchScore, listAllFiles,
  rankQuickFiles, searchSymbols
} from '../common/LocalSearch';
import { CodeEditorPane } from '../view/CodeEditorPane';
import { TerminalPane, TerminalKeyProxy } from '../view/TerminalPane';
import { SettingsPane } from '../view/SettingsPane';
import { ShortcutsPane } from '../view/ShortcutsPane';
import { FileTreePane } from '../view/FileTreePane';
import { SearchPane } from '../view/SearchPane';
import { ScmPane } from '../view/ScmPane';
import { GitPane } from '../view/GitPane';
import { DiffPane } from '../view/DiffPane';
import { TabChip } from '../view/TabChip';
import { ViewerPane } from '../view/ViewerPane';
import { FlowPane } from '../view/FlowPane';
import { HelpDocPane } from '../view/HelpDocPane';
import { OutputPane } from '../view/OutputPane';
import { SchematicPane } from '../view/SchematicPane';
import {
  ensureAll, ensureHelp, ensureRuntime, ensurePdks, orfsHelpRoot, orfsRuntimeRoot, orfsPdkRoot
} from '../common/OrfsAssets';
import {
  ProjectInfo, loadCurrentProject, loadProjectAt, saveCurrentProject, bindExternalPdk,
  importExternalPdk, addExternalRtl, importRtl, setExternalSdc, openExampleProject,
  createProjectFromExample, openExternalProject
} from '../common/ProjectService';
import { FlowRunner } from '../common/FlowRunner';
import { TerminalProfile, parseTerminalProfiles } from '../common/TerminalProfiles';

const TAG: string = 'ORStudio';
const PANEL_FILES: number = 0;
const PANEL_HISTORY: number = 1;
const PANEL_SEARCH: number = 2;
const PANEL_GIT: number = 3;
const PANEL_FLOW: number = 4;
const OUTPUT_TAB_ID: string = '__output__';

const C_ACTIVITY: string = '#333333';
const C_SIDEBAR: string = '#252526';
const C_EDITOR: string = '#1E1E1E';
const C_STATUS: string = '#007ACC';
const C_BORDER: string = '#2B2B2B';
const C_TEXT: string = '#CCCCCC';
const C_MUTED: string = '#858585';
const C_ACCENT: string = '#0097FB';
const C_ICON: string = '#858585';
const C_ICON_ON: string = '#FFFFFF';

class PaletteCommand {
  id: string = '';
  label: string = '';
  hint: string = '';
  keywords: string = '';
  action: () => void = () => {};
}

function timeText(ms: number): string {
  if (ms <= 0) {
    return '';
  }
  const d: Date = new Date(ms);
  const hh: string = d.getHours().toString().padStart(2, '0');
  const mm: string = d.getMinutes().toString().padStart(2, '0');
  return (d.getMonth() + 1).toString() + '/' + d.getDate().toString() + ' '
    + hh + ':' + mm;
}

// The workbench, laid out like VS Code.  Everything runs inside the app: the
// explorer shows the sandbox workspace or a folder chosen in the system
// picker, the editor reads and writes through LocalFs, and a GUI tab appears
// when `openroad -gui` connects.  There is no background service to start.
@Component
struct ActivityBarIcon {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop glyph: string = '';
  @Prop active: boolean = false;
  onTap: () => void = () => {};
  onNewWindow: () => void = () => {};
  @State menuOpen: boolean = false;

  @Builder DockMenu() {
    Column() {
      Row() {
        Text('New Window').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#DCDCDC')
          .layoutWeight(1)
      }
      .width('100%')
      .height(28)
      .padding({ left: 12, right: 10 })
      .onClick(() => {
        this.menuOpen = false;
        this.onNewWindow();
      })
    }
    .width(150)
    .padding({ top: 4, bottom: 4 })
    .backgroundColor('#252526')
    .border({ width: 1, color: '#454545' })
    .borderRadius(6)
    .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
  }

  build() {
    Column() {
      Text(this.glyph).fontFamily(this.uiFontFamily)
        .fontSize(this.glyph === '\u2315' ? 27 : 20)
        .fontColor(this.active ? '#FFFFFF' : '#8A8A8A')
        .height('100%')
        .textAlign(TextAlign.Center)
    }
    .width(48)
    .height(48)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.active ? '#37373D' : '#00000000')
    .border({
      width: { left: 3 },
      color: this.active ? '#0097FB' : '#00000000'
    })
    .onMouse((e: MouseEvent) => {
      if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
        e.stopPropagation();
        this.menuOpen = true;
      }
    })
    .bindPopup(this.menuOpen, {
      builder: this.DockMenu,
      placement: Placement.Right,
      enableArrow: false,
      popupColor: '#252526',
      radius: 6,
      backgroundBlurStyle: BlurStyle.NONE,
      onStateChange: (e) => {
        if (!e.isVisible) {
          this.menuOpen = false;
        }
      }
    })
    .onClick(() => {
      this.onTap();
    })
  }
}

@Component
struct FlowBarIcon {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop active: boolean = false;
  onTap: () => void = () => {};
  onNewWindow: () => void = () => {};
  @State menuOpen: boolean = false;

  @Builder DockMenu() {
    Column() {
      Row() {
        Text('New Window').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#DCDCDC')
          .layoutWeight(1)
      }
      .width('100%')
      .height(28)
      .padding({ left: 12, right: 10 })
      .onClick(() => {
        this.menuOpen = false;
        this.onNewWindow();
      })
    }
    .width(150)
    .padding({ top: 4, bottom: 4 })
    .backgroundColor('#252526')
    .border({ width: 1, color: '#454545' })
    .borderRadius(6)
    .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
  }

  build() {
    Column() {
      Image($r('app.media.ic_flow'))
        .width(20)
        .height(20)
        .objectFit(ImageFit.Contain)
        .opacity(this.active ? 1 : 0.55)
    }
    .width(48)
    .height(48)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.active ? '#37373D' : '#00000000')
    .border({
      width: { left: 3 },
      color: this.active ? '#0097FB' : '#00000000'
    })
    .onMouse((e: MouseEvent) => {
      if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
        e.stopPropagation();
        this.menuOpen = true;
      }
    })
    .bindPopup(this.menuOpen, {
      builder: this.DockMenu,
      placement: Placement.Right,
      enableArrow: false,
      popupColor: '#252526',
      radius: 6,
      backgroundBlurStyle: BlurStyle.NONE,
      onStateChange: (e) => {
        if (!e.isVisible) {
          this.menuOpen = false;
        }
      }
    })
    .onClick(() => {
      this.onTap();
    })
  }
}

@Component
struct GitBarIcon {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop active: boolean = false;
  @Prop count: number = 0;
  onTap: () => void = () => {};
  onNewWindow: () => void = () => {};
  @State menuOpen: boolean = false;

  @Builder DockMenu() {
    Column() {
      Row() {
        Text('New Window').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#DCDCDC')
          .layoutWeight(1)
      }
      .width('100%')
      .height(28)
      .padding({ left: 12, right: 10 })
      .onClick(() => {
        this.menuOpen = false;
        this.onNewWindow();
      })
    }
    .width(150)
    .padding({ top: 4, bottom: 4 })
    .backgroundColor('#252526')
    .border({ width: 1, color: '#454545' })
    .borderRadius(6)
    .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Text('\u2387').fontFamily(this.uiFontFamily)
        .fontSize(22)
        .fontColor(this.active ? '#FFFFFF' : '#8A8A8A')
        .height('100%')
        .textAlign(TextAlign.Center)
      if (this.count > 0) {
        Text(this.count > 99 ? '99+' : this.count.toString()).fontFamily(this.uiFontFamily)
          .fontSize(8)
          .fontColor('#FFFFFF')
          .backgroundColor('#007ACC')
          .borderRadius(8)
          .padding({ left: 4, right: 4, top: 1, bottom: 1 })
          .position({ x: 26, y: 2 })
      }
    }
    .width(48)
    .height(48)
    .backgroundColor(this.active ? '#37373D' : '#00000000')
    .border({
      width: { left: 3 },
      color: this.active ? '#0097FB' : '#00000000'
    })
    .onMouse((e: MouseEvent) => {
      if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
        e.stopPropagation();
        this.menuOpen = true;
      }
    })
    .bindPopup(this.menuOpen, {
      builder: this.DockMenu,
      placement: Placement.Right,
      enableArrow: false,
      popupColor: '#252526',
      radius: 6,
      backgroundBlurStyle: BlurStyle.NONE,
      onStateChange: (e) => {
        if (!e.isVisible) {
          this.menuOpen = false;
        }
      }
    })
    .onClick(() => {
      this.onTap();
    })
  }
}

@Entry
@Component
struct Index {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @StorageLink('viewerPort') viewerPort: number = VIEWER_DEFAULT_PORT;
  @StorageLink('hostPort') hostPort: number = 46000;
  @StorageLink('winW') winW: number = 0;
  @StorageLink('winH') winH: number = 0;
  @StorageLink('autoSave') autoSave: boolean = false;
  @State gearMenu: boolean = false;
  @State hoverGear: string = '';
  @State explorerHover: string = '';
  @State tabMenuOpen: boolean = false;
  @State tabMenuId: string = '';
  @State tabMenuX: number = 0;
  @State tabMenuY: number = 0;
  @State hoverTabMenu: string = '';
  @StorageLink('editorCursorLine') cursorLine: number = 1;
  @StorageLink('editorCursorCol') cursorCol: number = 1;
  @State quickOpen: boolean = false;
  @State quickQuery: string = '';
  @State quickResults: QuickItem[] = [];
  @State quickIndex: number = 0;
  private quickAllFiles: string[] = [];
  private quickCacheRoot: string = '';
  private quickSymbols: QuickSymbol[] = [];
  private quickSymbolRoot: string = '';
  private quickSymbolsLoaded: boolean = false;
  @State promptOpen: boolean = false;
  @State promptTitle: string = '';
  @State promptValue: string = '';
  private promptMode: string = '';
  @State termMenuOpen: boolean = false;
  @StorageLink('terminalProfiles') terminalProfilesText: string = '';
  @State menuName: string = '';
  @State subName: string = '';
  @State menuPopupX: number = 0;
  @State subY: number = 0;
  @State hoverRow: string = '';
  private subHideTimer: number = -1;
  private labelXs: number[] = [0, 0, 0, 0, 0, 0, 0, 0];
  @StorageLink('startupPath') startupPath: string = '';
  @StorageLink('diffStats') diffStats: string = '';

  @State tabs: TabItem[] = [];
  @State editorId: string = '';
  @State sideVisible: boolean = true;
  @State sideWidth: number = 260;
  @State panel: number = PANEL_FILES;
  @State gitRepoRoot: string = '';
  @State gitBranch: string = '';
  @State gitChangeCount: number = 0;
  @State rootPath: string = '';
  @State recentFiles: HistEntry[] = [];
  @State recentDirs: HistEntry[] = [];
  @State consoles: TabItem[] = [];
  @State hostUp: boolean = false;
  @State consoleId: string = '';
  @State consoleOpen: boolean = false;
  @State consoleHeight: number = 220;
  @State maximized: boolean = false;

  private mgr: SessionManager = SessionManager.instance();
  private history: HistoryStore = HistoryStore.instance();
  private started: boolean = false;
  private workspace: string = '';
  @State homePath: string = '';
  private consoleStart: number = 0;
  private syncing: boolean = false;
  private sideStart: number = 0;
  private monitor: InputEventMonitor | undefined = undefined;
  private termKeys: TerminalKeyProxy = new TerminalKeyProxy();
  private ctrlDown: boolean = false;
  private shiftDown: boolean = false;
  private altDown: boolean = false;
  private windowClass: window.Window | undefined = AppStorage.get<window.Window>('mainWindow');
  private winToken: string = 'w' + Date.now().toString() + '-' + Math.floor(Math.random() * 100000).toString();
  private flowRunner: FlowRunner = new FlowRunner();
  private flowProjectKey: string = '';

  aboutToAppear(): void {
    this.flowProjectKey = 'flowProjectRoot_' + this.winToken;
    AppStorage.setOrCreate(this.flowProjectKey, '');
    this.mgr.onHost = (up: boolean) => {
      this.hostUp = up;
    };
    this.mgr.onGuiWindow = (port: number) => {
      this.openGuiWindow(port);
    };
    try {
      this.monitor = this.getUIContext().addLocalInputEventMonitor(
        InputEventSubTypeMask.KEY_DOWN | InputEventSubTypeMask.KEY_UP
          | InputEventSubTypeMask.LEFT_MOUSE_DOWN,
        (wrapper: RawInputEventWrapper): InputEventInterceptResult => {
          return this.onRawInput(wrapper);
        });
    } catch (e) {
      hilog.warn(0x0000, TAG, 'input monitor unavailable');
    }
    this.mgr.start(this.hostPort);
    this.mgr.onChanged = () => {
      this.sync();
    };
    this.boot();
    const pendingEx: string | undefined = AppStorage.get<string>('pendingNewWindowExample');
    if (pendingEx !== undefined && pendingEx.length > 0) {
      AppStorage.setOrCreate('pendingNewWindowExample', '');
      setTimeout(() => {
        this.flowOpenExample(pendingEx);
      }, 300);
    }
  }

  private async boot(): Promise<void> {
    try {
      await this.history.init();
    } catch (e) {
      // Preferences unavailable: start with an empty history.
    }
    try {
      await ShortcutStore.instance().init();
    } catch (e) {
      // Built-in defaults remain.
    }
    await activateUris(this.historyRefs());
    this.afterHistory();
    this.restoreHome();
  }

  // The terminal's HOME (zsh reads ~/.zshrc from here).  A picker grant is
  // required; ask once at startup when the home folder was never granted.
  private restoreHome(): void {
    const uri: string = this.history.homeUri();
    if (uri.length > 0 && canList(uri)) {
      this.homePath = this.homeFor(localPathOf(uri));
      AppStorage.setOrCreate('shellHome', this.homePath);
      return;
    }
    setTimeout(() => {
      this.askForHome();
    }, 600);
  }

  // HOME for the shell: a full-disk grant still logs in at the user's home so
  // ~/.zshrc is found.
  private homeFor(root: string): string {
    if (root === '/' || root === '/storage' || root === '/storage/Users') {
      return '/storage/Users/currentUser';
    }
    return root;
  }

  private askForHome(): void {
    AlertDialog.show({
      title: 'Allow home folder access',
      message: 'OpenRoad Studio reads ~/.zshrc from your home folder to load your '
        + 'tool paths and to open your projects.\n\n'
        + 'Choose your home folder once to grant access.',
      primaryButton: {
        value: 'Choose home folder',
        action: () => {
          this.chooseHome();
        }
      },
      secondaryButton: {
        value: 'Later',
        action: () => {}
      }
    });
  }

  private chooseHome(): void {
    pickFolder().then((uri: string) => {
      if (uri.length === 0) {
        return;
      }
      persistUri(uri).then(() => {}).catch(() => {});
      activateUris([uri]).then(() => {}).catch(() => {});
      this.history.setHomeUri(uri);
      this.history.record(HistKind.DIR, uri);
      this.refreshHistory();
      this.homePath = this.homeFor(localPathOf(uri));
      AppStorage.setOrCreate('shellHome', this.homePath);
      AlertDialog.show({
        title: 'Home folder',
        message: 'Access granted:\n' + this.homePath
          + '\n\nNew terminals read ~/.zshrc from this folder.',
        primaryButton: {
          value: 'OK',
          action: () => {}
        }
      });
    }).catch((e: Object) => {
      this.report('Home folder', e);
    });
  }

  // Picker grants are not active after a restart until the persisted policies
  // are activated; do that for the recent list and the saved tab set first.
  private historyRefs(): string[] {
    const out: string[] = [];
    const home: string = this.history.homeUri();
    if (home.length > 0) {
      out.push(home);
    }
    const kinds: number[] = [HistKind.FILE, HistKind.DIR];
    for (const kind of kinds) {
      for (const e of this.history.list(kind)) {
        if (e.path.indexOf('://') >= 0) {
          out.push(e.path);
        }
      }
    }
    for (const line of this.history.lastSession().split('\n')) {
      const at: number = line.indexOf('\t');
      if (at > 0) {
        const path: string = line.substring(at + 1);
        if (path.indexOf('://') >= 0) {
          out.push(path);
        }
      }
    }
    return out;
  }

  aboutToDisappear(): void {
    this.saveSession();
    const wcount: number | undefined = AppStorage.get<number>('windowCount');
    if (wcount === undefined || wcount <= 1) {
      this.mgr.disposeAll();
    }
    if (this.monitor !== undefined) {
      try {
        this.getUIContext().removeLocalInputEventMonitor(this.monitor);
      } catch (e) {
        // Best effort.
      }
      this.monitor = undefined;
    }
    this.history.flush().then(() => {}).catch(() => {});
  }

  private afterHistory(): void {
    if (this.started) {
      return;
    }
    this.started = true;
    this.workspace = workspaceDir();
    this.refreshHistory();
    const dirs: HistEntry[] = this.history.list(HistKind.DIR);
    if (dirs.length > 0 && this.usablePath(dirs[0].path)
        && canList(dirs[0].path)) {
      this.rootPath = dirs[0].path;
    }
    if (this.rootPath.length === 0) {
      this.rootPath = this.workspace;
    }
    this.bindFlowProject(this.rootPath, true);
    this.restoreSession();
    // Listen on the launch port: when openroad connects, its GUI becomes a
    // tab.  Nothing else has to be running for the workbench to open.
    this.mgr.listenGui(this.viewerPort);
    if (this.startupPath.length > 0 && this.usablePath(this.startupPath)
        && exists(this.startupPath)) {
      this.openStartupFile(this.startupPath);
    }
  }

  private sync(): void {
    if (this.syncing) {
      return;
    }
    this.syncing = true;
    this.tabs = this.mgr.tabs.slice();
    const act: TabItem | undefined = this.mgr.byId(this.mgr.activeId);
    if (act !== undefined && act.kind === TabKind.TERM) {
      this.consoleId = act.id;
      this.consoleOpen = true;
      if (this.editorId.length === 0 || this.mgr.byId(this.editorId) === undefined
          || this.kindOf(this.editorId) === TabKind.TERM) {
        this.editorId = this.lastEditorId();
      }
      if (this.editorId.length > 0 && this.editorId !== this.mgr.activeId) {
        this.mgr.activate(this.editorId);
      }
    } else if (act !== undefined) {
      this.editorId = act.id;
    }
    if (this.consoleId.length > 0 && this.consoleId !== OUTPUT_TAB_ID
        && this.mgr.byId(this.consoleId) === undefined) {
      this.consoleId = this.lastTermId();
      if (this.consoleId.length === 0) {
        this.consoleOpen = false;
      }
    }
    this.consoles = this.termTabs();
    this.syncing = false;
  }

  private kindOf(id: string): string {
    const t: TabItem | undefined = this.mgr.byId(id);
    return t === undefined ? '' : t.kind;
  }

  private lastEditorId(): string {
    let id: string = '';
    for (const t of this.tabs) {
      if (t.kind !== TabKind.TERM) {
        id = t.id;
      }
    }
    return id;
  }

  private lastTermId(): string {
    let id: string = '';
    for (const t of this.tabs) {
      if (t.kind === TabKind.TERM) {
        id = t.id;
      }
    }
    return id;
  }

  private termTabs(): TabItem[] {
    const out: TabItem[] = [];
    for (const t of this.tabs) {
      if (t.kind === TabKind.TERM) {
        out.push(t);
      }
    }
    return out;
  }

  private editorTabs(): TabItem[] {
    const out: TabItem[] = [];
    for (const t of this.tabs) {
      if (t.kind !== TabKind.TERM) {
        out.push(t);
      }
    }
    return out;
  }

  // History can still hold paths from the old host-daemon build.  Only the
  // sandbox, a picker URI or a typed sandbox path can be opened locally.
  private usablePath(path: string): boolean {
    if (path.indexOf('://') >= 0) {
      return true;
    }
    if (this.workspace.length > 0 && path.startsWith(this.workspace)) {
      return true;
    }
    return path.startsWith('/data/storage/');
  }

  private refreshHistory(): void {
    this.recentFiles = this.usableRecent(HistKind.FILE);
    this.recentDirs = this.usableRecent(HistKind.DIR);
  }

  // Entries written by the old daemon build point at the host home directory,
  // which this app cannot open: keep the list to what the local modes can use.
  private usableRecent(kind: number): HistEntry[] {
    const out: HistEntry[] = [];
    for (const e of this.history.list(kind)) {
      if (this.usablePath(e.path)) {
        out.push(e);
      }
    }
    return out;
  }

  private saveSession(): void {
    const items: string[] = [];
    for (const t of this.tabs) {
      if (t.kind === TabKind.EDITOR) {
        items.push(t.kind + '\t' + t.path);
      }
    }
    this.history.setLastSession(items.join('\n'));
  }

  private restoreSession(): void {
    const raw: string = this.history.lastSession();
    if (raw.length === 0) {
      return;
    }
    let opened: number = 0;
    for (const line of raw.split('\n')) {
      const tabAt: number = line.indexOf('\t');
      if (tabAt <= 0 || opened >= 12) {
        continue;
      }
      const kind: string = line.substring(0, tabAt);
      const path: string = line.substring(tabAt + 1);
      if (path.length === 0) {
        continue;
      }
      if (kind === TabKind.EDITOR) {
        if (!this.usablePath(path) || !exists(path)) {
          continue;
        }
        this.mgr.openFile(path);
        opened += 1;
      }
    }
    this.sync();
  }

  private editorTab(): TabItem | undefined {
    return this.mgr.byId(this.editorId);
  }

  private editorKind(): string {
    const t: TabItem | undefined = this.editorTab();
    return t === undefined ? '' : t.kind;
  }

  private guiMode(): boolean {
    return this.editorKind() === TabKind.GUI;
  }

  private showSide(): boolean {
    return this.sideVisible && !this.guiMode();
  }

  private toggleSide(): void {
    this.sideVisible = !this.sideVisible;
  }

  private openFile(path: string): void {
    this.mgr.openFile(path);
    this.history.record(HistKind.FILE, path);
    this.refreshHistory();
    this.sync();
  }

  // Opening from the Explorer tree should not pollute the Open Recent list.
  private openFileFromTree(path: string): void {
    this.mgr.openFile(path);
    this.sync();
  }

  private openStartupFile(path: string): void {
    hilog.info(0x0000, TAG, 'open file %{public}s', path);
    this.openFile(path);
  }

  private openPicked(uri: string): void {
    persistUri(uri).then(() => {}).catch(() => {});
    this.openFile(uri);
  }

  private openSchematic(): void {
    let p: ProjectInfo | undefined = loadCurrentProject();
    if (p === undefined && this.rootPath.length > 0 && this.usablePath(this.rootPath)) {
      p = loadProjectAt(this.rootPath);
    }
    let root: string = '';
    let design: string = '';
    if (p !== undefined) {
      root = p.root;
      design = p.designName;
    } else if (this.rootPath.length > 0 && this.rootPath.indexOf('://') < 0) {
      root = this.rootPath;
      const slash: number = root.lastIndexOf('/');
      design = slash >= 0 ? root.substring(slash + 1) : root;
    }
    if (root.length === 0) {
      this.showNotice('Circuit Diagram', 'Open an RTL project or example first.');
      return;
    }
    const title: string = design.length > 0 ? 'Schematic · ' + design : 'Schematic';
    this.mgr.openSchematic(root, title);
    this.sync();
  }

  private openSchematicFor(moduleName: string, filePath: string): void {
    let p: ProjectInfo | undefined = loadCurrentProject();
    if (p === undefined && this.rootPath.length > 0 && this.usablePath(this.rootPath)) {
      p = loadProjectAt(this.rootPath);
    }
    let root: string = '';
    let design: string = moduleName;
    if (p !== undefined) {
      root = p.root;
      if (design.length === 0) {
        design = p.designName;
      }
    } else if (filePath.length > 0) {
      const slash: number = filePath.lastIndexOf('/');
      root = slash > 0 ? filePath.substring(0, slash) : this.rootPath;
      if (root.indexOf('/rtl') > 0 && root.endsWith('/rtl')) {
        root = root.substring(0, root.length - 4);
      }
    } else if (this.rootPath.length > 0) {
      root = this.rootPath;
    }
    if (root.length === 0) {
      this.showNotice('Circuit Diagram', 'Open a Verilog file or project first.');
      return;
    }
    const title: string = design.length > 0 ? 'Schematic · ' + design : 'Schematic';
    this.mgr.openSchematic(root, title, moduleName, filePath);
    this.sync();
  }

  private openHelpDoc(title: string, rel: string): void {
    ensureHelp().then((ok: boolean) => {
      if (!ok) {
        this.helpError('Help documentation failed to extract');
        return;
      }
      const root: string = orfsHelpRoot();
      const path: string = root + '/' + rel;
      if (!exists(path)) {
        this.helpError('Help page is missing: ' + rel);
        return;
      }
      this.mgr.openHelp(title, path);
      this.sync();
    }).catch((e: Object) => {
      this.helpError('Help documentation unavailable');
    });
  }

  private helpError(msg: string): void {
    AlertDialog.show({
      title: 'Help',
      message: msg,
      primaryButton: {
        value: 'OK',
        action: () => {}
      }
    });
  }

  private pickFile(): void {
    pickFiles(4).then((uris: string[]) => {
      for (const uri of uris) {
        if (uri.length > 0) {
          this.openPicked(uri);
        }
      }
    }).catch((e: Object) => {
      hilog.warn(0x0000, TAG, 'file picker failed');
      this.report('Open file', e);
    });
  }

  private pickFolder(): void {
    pickFolder().then((uri: string) => {
      if (uri.length === 0) {
        return;
      }
      persistUri(uri).then(() => {}).catch(() => {});
      this.changeRoot(uri);
    }).catch((e: Object) => {
      hilog.warn(0x0000, TAG, 'folder picker failed');
      this.report('Open folder', e);
    });
  }

  private report(title: string, e: Object): void {
    AlertDialog.show({
      title: title,
      message: localErrorText(e),
      primaryButton: {
        value: 'OK',
        action: () => {}
      }
    });
  }

  private showNotice(title: string, message: string): void {
    AlertDialog.show({
      title: title,
      message: message,
      primaryButton: {
        value: 'OK',
        action: () => {}
      }
    });
  }

  private refreshFlowProject(): void {
    const cur: number | undefined = AppStorage.get<number>('flowProjectTick');
    AppStorage.setOrCreate('flowProjectTick', (cur === undefined ? 0 : cur) + 1);
  }

  private setWindowProject(root: string): void {
    if (root.length > 0 && this.flowProjectKey.length > 0) {
      AppStorage.setOrCreate(this.flowProjectKey, root);
    }
  }

  // Keep the Flow panel tied to the folder the workbench has open.  Opening
  // a plain directory must not keep showing the previously used project.
  private bindFlowProject(path: string, quiet: boolean = false): void {
    if (this.flowProjectKey.length === 0) {
      return;
    }
    const p: ProjectInfo | undefined =
      path.length > 0 && path.indexOf('://') < 0 ? loadProjectAt(path) : undefined;
    if (p !== undefined) {
      AppStorage.setOrCreate(this.flowProjectKey, p.root);
      saveCurrentProject(p.root);
    } else if (path.indexOf('://') >= 0) {
      const local: string = path.substring(path.indexOf('://') + 3);
      const lp: ProjectInfo | undefined = loadProjectAt(local);
      if (lp !== undefined) {
        AppStorage.setOrCreate(this.flowProjectKey, lp.root);
        saveCurrentProject(lp.root);
      } else {
        AppStorage.setOrCreate(this.flowProjectKey, '');
      }
    } else {
      AppStorage.setOrCreate(this.flowProjectKey, '');
    }
    if (!quiet) {
      this.refreshFlowProject();
    }
  }

  private windowProject(): ProjectInfo | undefined {
    if (this.flowProjectKey.length > 0) {
      const root: string | undefined = AppStorage.get<string>(this.flowProjectKey);
      if (root !== undefined && root.length > 0) {
        const p: ProjectInfo | undefined = loadProjectAt(root);
        if (p !== undefined) {
          return p;
        }
      }
    }
    return loadCurrentProject();
  }

  private requireProject(title: string): ProjectInfo | undefined {
    const p: ProjectInfo | undefined = this.windowProject();
    if (p === undefined) {
      this.showNotice(title, 'Open or create a project in the Flow panel first.');
    }
    return p;
  }

  private flowExternalPdk(): void {
    const p: ProjectInfo | undefined = this.requireProject('External PDK');
    if (p === undefined) {
      return;
    }
    pickFolder().then((uri: string) => {
      if (uri.length === 0) {
        return;
      }
      persistUri(uri).then(() => {}).catch(() => {});
      bindExternalPdk(p, uri).then((err: string) => {
        if (err.length > 0) {
          this.showNotice('External PDK', err);
          return;
        }
        this.refreshFlowProject();
      }).catch((e: Object) => {
        this.showNotice('External PDK', 'PDK validation failed');
      });
    }).catch((e: Object) => {
      this.showNotice('External PDK', 'PDK folder picker failed');
    });
  }

  private flowImportPdk(): void {
    const p: ProjectInfo | undefined = this.requireProject('Import PDK');
    if (p === undefined) {
      return;
    }
    pickFolder().then((uri: string) => {
      if (uri.length === 0) {
        return;
      }
      persistUri(uri).then(() => {}).catch(() => {});
      importExternalPdk(p, uri).then((err: string) => {
        if (err.length > 0) {
          this.showNotice('Import PDK', err);
          return;
        }
        this.refreshFlowProject();
      }).catch((e: Object) => {
        this.showNotice('Import PDK', 'PDK import failed');
      });
    }).catch((e: Object) => {
      this.showNotice('Import PDK', 'PDK folder picker failed');
    });
  }

  private flowAddExternalRtl(): void {
    const p: ProjectInfo | undefined = this.requireProject('Add External RTL');
    if (p === undefined) {
      return;
    }
    pickFiles(8).then((uris: string[]) => {
      let added: boolean = false;
      for (const uri of uris) {
        if (uri.length === 0) {
          continue;
        }
        persistUri(uri).then(() => {}).catch(() => {});
        addExternalRtl(p, uri);
        added = true;
      }
      if (added) {
        this.refreshFlowProject();
      }
    }).catch((e: Object) => {
      this.showNotice('Add External RTL', 'RTL picker failed');
    });
  }

  private flowImportRtl(): void {
    const p: ProjectInfo | undefined = this.requireProject('Import RTL');
    if (p === undefined) {
      return;
    }
    pickFiles(8).then(async (uris: string[]) => {
      let last: string = '';
      let imported: boolean = false;
      for (const uri of uris) {
        if (uri.length === 0) {
          continue;
        }
        persistUri(uri).then(() => {}).catch(() => {});
        const err: string = await importRtl(p, uri);
        imported = true;
        if (err.length > 0) {
          last = err;
        }
      }
      if (last.length > 0) {
        this.showNotice('Import RTL', last);
      }
      if (imported) {
        this.refreshFlowProject();
      }
    }).catch((e: Object) => {
      this.showNotice('Import RTL', 'RTL picker failed');
    });
  }

  private flowSelectSdc(): void {
    const p: ProjectInfo | undefined = this.requireProject('External SDC');
    if (p === undefined) {
      return;
    }
    pickFiles(1).then((uris: string[]) => {
      if (uris.length === 0 || uris[0].length === 0) {
        return;
      }
      persistUri(uris[0]).then(() => {}).catch(() => {});
      setExternalSdc(p, uris[0]);
      this.refreshFlowProject();
    }).catch((e: Object) => {
      this.showNotice('External SDC', 'SDC picker failed');
    });
  }

  private async openBundledFlowDir(): Promise<void> {
    try {
      const ok: boolean = await ensureRuntime();
      if (!ok) {
        this.showNotice('Open Flow Directory', 'Runtime assets failed to extract.');
        return;
      }
      const dir: string = orfsRuntimeRoot() + '/flow';
      if (!exists(dir)) {
        this.showNotice('Open Flow Directory', 'Flow directory not found: ' + dir);
        return;
      }
      this.changeRoot(dir);
      this.panel = PANEL_FILES;
      this.sideVisible = true;
    } catch (e) {
      this.showNotice('Open Flow Directory', localErrorText(e));
    }
  }

  private async openBundledPdkDir(): Promise<void> {
    try {
      const ok: boolean = await ensurePdks();
      if (!ok) {
        this.showNotice('Open PDK Directory', 'PDK assets failed to extract.');
        return;
      }
      const dir: string = orfsPdkRoot();
      if (!exists(dir)) {
        this.showNotice('Open PDK Directory', 'PDK directory not found: ' + dir);
        return;
      }
      this.changeRoot(dir);
      this.panel = PANEL_FILES;
      this.sideVisible = true;
    } catch (e) {
      this.showNotice('Open PDK Directory', localErrorText(e));
    }
  }

  private flowOpenProject(): void {
    this.flowOpenFolder();
  }

  private promptOpenExample(exampleId: string): void {
    const label: string = exampleId.indexOf('ibex') >= 0
      ? 'sky130hd/ibex (complex)' : 'sky130hd/gcd (starter)';
    AlertDialog.show({
      title: 'Open Example Project',
      message: 'Open ' + label + ' in the current window or in a new window?',
      primaryButton: {
        value: 'Current Window',
        action: () => {
          this.flowOpenExample(exampleId);
        }
      },
      secondaryButton: {
        value: 'New Window',
        action: () => {
          this.openExampleInNewWindow(exampleId);
        }
      }
    });
  }

  private openNewWindow(): void {
    const host: common.UIAbilityContext | undefined =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (host === undefined) {
      this.showNotice('New Window', 'Ability context is unavailable.');
      return;
    }
    const want: Want = {
      bundleName: host.abilityInfo.bundleName,
      abilityName: 'WorkbenchAbility'
    };
    host.startAbility(want).catch((e: Object) => {
      this.showNotice('New Window', 'Could not create a new window.');
    });
  }

  private openExampleInNewWindow(exampleId: string): void {
    const host: common.UIAbilityContext | undefined =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (host === undefined) {
      this.showNotice('New Window', 'Ability context is unavailable; opening in this window.');
      this.flowOpenExample(exampleId);
      return;
    }
    const want: Want = {
      bundleName: host.abilityInfo.bundleName,
      abilityName: 'WorkbenchAbility',
      parameters: { openExample: exampleId }
    };
    host.startAbility(want).catch((e: Object) => {
      AppStorage.setOrCreate('pendingNewWindowExample', '');
      this.showNotice('New Window', 'Could not create a new window.');
    });
  }

  private async flowOpenExample(exampleId: string): Promise<void> {
    this.panel = PANEL_FLOW;
    this.sideVisible = true;
    try {
      const ok: boolean = await ensureAll();
      if (!ok) {
        this.showNotice('Open Example Project', 'Runtime or example assets failed to extract.');
        return;
      }
      const p: ProjectInfo | undefined = await openExampleProject(exampleId);
      if (p === undefined) {
        this.showNotice('Open Example Project', 'Example project is missing: ' + exampleId);
        return;
      }
      this.setWindowProject(p.root);
      this.setWindowProject(p.root);
      this.changeRoot(p.root);
      this.refreshFlowProject();
    } catch (e) {
      this.showNotice('Open Example Project', localErrorText(e));
    }
  }

  private async flowNewExample(exampleId: string): Promise<void> {
    try {
      const ok: boolean = await ensureAll();
      if (!ok) {
        this.showNotice('New Project from Example', 'Runtime or example assets failed to extract.');
        return;
      }
      const uri: string = await pickFolder();
      if (uri.length === 0) {
        return;
      }
      persistUri(uri).then(() => {}).catch(() => {});
      const p: ProjectInfo | undefined = await createProjectFromExample(exampleId, uri);
      if (p === undefined) {
        this.showNotice('New Project from Example', 'Could not create project.');
        return;
      }
      this.setWindowProject(p.root);
      this.setWindowProject(p.root);
      this.changeRoot(p.root);
      this.refreshFlowProject();
      this.panel = PANEL_FLOW;
      this.sideVisible = true;
    } catch (e) {
      this.showNotice('New Project from Example', localErrorText(e));
    }
  }

  private flowOpenFolder(): void {
    pickFolder().then((uri: string) => {
      if (uri.length === 0) {
        return;
      }
      persistUri(uri).then(() => {}).catch(() => {});
      const p: ProjectInfo | undefined = openExternalProject(uri);
      if (p === undefined) {
        this.showNotice('Open Project Folder', 'Folder has no config.mk / project.json.');
        return;
      }
      this.setWindowProject(p.root);
      this.setWindowProject(p.root);
      this.changeRoot(p.root);
      this.refreshFlowProject();
      this.panel = PANEL_FLOW;
      this.sideVisible = true;
    }).catch((e: Object) => {
      this.showNotice('Open Project Folder', 'Folder picker failed');
    });
  }

  private openGuiWindow(port: number): void {
    const ctx: common.UIAbilityContext | undefined =
      AppStorage.get<common.UIAbilityContext>('abilityContext');
    if (ctx === undefined || port <= 0) {
      return;
    }
    const want: Want = {
      bundleName: 'com.example.OpenRoad.Studio',
      abilityName: 'GuiAbility',
      parameters: { port: port }
    };
    ctx.startAbility(want).catch((e: Object) => {
      hilog.warn(0x0000, TAG, 'start GuiAbility failed');
    });
  }

  private newTerminal(): void {
    this.launchTerminal('zsh', 'Terminal', '');
  }

  private launchTerminal(type: string, title: string, command: string): void {
    const root: string = this.rootPath.length > 0 && this.usablePath(this.rootPath)
      ? this.rootPath : this.workspace;
    // The daemon runs on the host, so it needs a host path, not a URI or a
    // sandbox path.
    let cwd: string = localPathOf(root);
    if (!cwd.startsWith('/storage/')) {
      cwd = this.homePath.length > 0 && this.homePath.startsWith('/storage/')
        ? this.homePath : '/storage/Users/currentUser';
    }
    this.consoleOpen = true;
    const home: string = this.homePath.length > 0 ? this.homePath : '/storage/Users/currentUser';
    this.mgr.newTerminal(cwd, home, type, title, command).then(() => {
      this.sync();
    }).catch(() => {
      this.sync();
    });
  }

  private openTermMenu(): void {
    this.closeMenus();
    this.gearMenu = false;
    this.consoleOpen = true;
    this.termMenuOpen = true;
  }

  private shellQuote(s: string): string {
    return "'" + s.split("'").join("'\\''") + "'";
  }

  private promptSsh(): void {
    this.openPrompt('SSH target (user@host or user@host:port)', '', 'ssh');
  }

  private launchSsh(v: string): void {
    const target: string = v.trim();
    if (target.length === 0) {
      return;
    }
    let host: string = target;
    let port: string = '22';
    const colon: number = target.lastIndexOf(':');
    if (colon > 0) {
      const maybePort: string = target.substring(colon + 1);
      if (/^\d+$/.test(maybePort)) {
        port = maybePort;
        host = target.substring(0, colon);
      }
    }
    if (host.length === 0) {
      return;
    }
    const command: string = 'exec ssh -p ' + port + ' ' + this.shellQuote(host);
    this.launchTerminal('ssh', 'SSH ' + host, command);
  }

  private launchDaemonTerminal(): void {
    if (!this.mgr.isHostUp()) {
      this.showNotice('Background daemon is not running',
        'Start orfs-hostd from the ORFS repository:\n\n'
        + 'cd ohos/host\n'
        + 'cargo build --release\n'
        + 'target/release/orfs-hostd --port 46000 --plugin-dir target/release\n\n'
        + 'or run "make ohos-host-run" in the repository root. '
        + 'Then open this terminal again.');
      return;
    }
    this.launchTerminal('daemon', 'Daemon', '');
  }

  private launchCustomTerminal(p: TerminalProfile): void {
    this.launchTerminal('custom', p.name, p.command);
  }

  private closeConsole(id: string): void {
    this.mgr.closeTab(id);
    this.sync();
  }

  private toggleConsole(): void {
    if (this.consoleOpen) {
      this.consoleOpen = false;
      return;
    }
    if (this.consoles.length === 0) {
      this.newTerminal();
      return;
    }
    if (this.consoleId === OUTPUT_TAB_ID
        || (this.consoleId.length > 0 && this.mgr.byId(this.consoleId) !== undefined)) {
      this.consoleOpen = true;
      return;
    }
    this.consoleId = this.consoles[this.consoles.length - 1].id;
    this.consoleOpen = true;
  }

  private minimizeWindow(): void {
    const w: window.Window | undefined = this.windowClass;
    if (w !== undefined) {
      w.minimize().catch(() => {});
    }
  }

  private toggleMaximize(): void {
    const w: window.Window | undefined = this.windowClass;
    if (w === undefined) {
      return;
    }
    if (this.maximized) {
      // A decorless maximized window cannot be restored directly on this
      // platform; show the decor for the restore call and hide it again.
      try {
        w.setWindowDecorVisible(true);
      } catch (e) {
        // Keep the current decor state.
      }
      w.restore().then(() => {
        this.maximized = false;
        try {
          w.setWindowDecorVisible(false);
        } catch (e) {
          // Decor stays visible; the workbench still works.
        }
      }).catch((e: Object) => {
        hilog.warn(0x0000, TAG, 'restore failed');
      });
    } else {
      w.maximize(window.MaximizePresentation.EXIT_IMMERSIVE).then(() => {
        this.maximized = true;
      }).catch((e: Object) => {
        hilog.warn(0x0000, TAG, 'maximize failed');
      });
    }
  }

  private closeWindow(): void {
    const host: common.UIAbilityContext | undefined =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (host !== undefined) {
      host.terminateSelf().catch((e: Object) => {
        hilog.warn(0x0000, TAG, 'terminateSelf failed');
      });
      return;
    }
    const w: window.Window | undefined = this.windowClass;
    if (w !== undefined) {
      w.destroyWindow().catch((e: Object) => {
        hilog.warn(0x0000, TAG, 'destroyWindow failed');
      });
    }
  }

  private openGitGraph(): void {
    let repo: string = this.gitRepoRoot;
    if (repo.length === 0 && this.rootPath.length > 0) {
      repo = localPathOf(this.rootPath);
    }
    if (repo.length === 0) {
      return;
    }
    this.mgr.openRepo(repo);
    this.sync();
  }

  private openShortcuts(): void {
    this.mgr.openShortcuts();
    this.sync();
    this.sideVisible = true;
  }

  private openSettings(): void {
    this.mgr.openSettings();
    this.sync();
    this.sideVisible = true;
  }

  private saveCurrent(): void {
    const t: TabItem | undefined = this.editorTab();
    if (t === undefined) {
      return;
    }
    if (t.kind === TabKind.EDITOR && !t.dirty) {
      return;
    }
    if (t.kind !== TabKind.EDITOR && t.kind !== TabKind.DIFF) {
      return;
    }
    const cur: number | undefined = AppStorage.get<number>('saveTick');
    AppStorage.setOrCreate('saveTick', (cur === undefined ? 0 : cur) + 1);
  }

  private diffAction(name: string): void {
    AppStorage.setOrCreate('diffAction', name);
    const cur: number | undefined = AppStorage.get<number>('diffActionTick');
    AppStorage.setOrCreate('diffActionTick', (cur === undefined ? 0 : cur) + 1);
  }

  private openActiveDiffFile(): void {
    const t: TabItem | undefined = this.editorTab();
    if (t === undefined || t.kind !== TabKind.DIFF) {
      return;
    }
    this.openFile(t.path + '/' + t.file);
  }

  @Builder DiffTabActions() {
    Row() {
      if (this.diffStats.length > 0) {
        Text(this.diffStats).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#C8C8C8')
          .padding({ left: 6, right: 6 })
      }
      Text('\u2191').fontFamily(this.uiFontFamily)
        .fontSize(14)
        .fontColor('#C8C8C8')
        .width(26)
        .height(28)
        .textAlign(TextAlign.Center)
        .borderRadius(3)
        .onClick(() => {
          this.diffAction('prev');
        })
      Text('\u2193').fontFamily(this.uiFontFamily)
        .fontSize(14)
        .fontColor('#C8C8C8')
        .width(26)
        .height(28)
        .textAlign(TextAlign.Center)
        .borderRadius(3)
        .onClick(() => {
          this.diffAction('next');
        })
      Text('\u2197').fontFamily(this.uiFontFamily)
        .fontSize(14)
        .fontColor('#C8C8C8')
        .width(26)
        .height(28)
        .textAlign(TextAlign.Center)
        .borderRadius(3)
        .onClick(() => {
          this.openActiveDiffFile();
        })
      if (this.editorTab() !== undefined) {
        if (this.editorTab()!.commit === '\u005f\u005fworktree'
            || this.editorTab()!.commit === '\u005f\u005funtracked') {
          Text('Stage Changes').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#D0D0D0')
            .height(26)
            .padding({ left: 8, right: 8 })
            .borderRadius(3)
            .backgroundColor('#2A2D2E')
            .margin({ left: 4 })
            .onClick(() => {
              this.diffAction('stage');
            })
          Text('Discard Changes').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#D0D0D0')
            .height(26)
            .padding({ left: 8, right: 8 })
            .borderRadius(3)
            .backgroundColor('#2A2D2E')
            .margin({ left: 4 })
            .onClick(() => {
              this.diffAction('discard');
            })
        } else if (this.editorTab()!.commit === '\u005f\u005findex') {
          Text('Unstage Changes').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#D0D0D0')
            .height(26)
            .padding({ left: 8, right: 8 })
            .borderRadius(3)
            .backgroundColor('#2A2D2E')
            .margin({ left: 4 })
            .onClick(() => {
              this.diffAction('unstage');
            })
        }
      }
    }
    .height('100%')
    .padding({ left: 4, right: 8 })
    .alignItems(VerticalAlign.Center)
  }

  private editorCommand(name: string): void {
    AppStorage.setOrCreate('editorCmdName', name);
    const cur: number | undefined = AppStorage.get<number>('editorCmdTick');
    AppStorage.setOrCreate('editorCmdTick', (cur === undefined ? 0 : cur) + 1);
  }

  private openSearch(focus: string): void {
    this.panel = PANEL_SEARCH;
    this.sideVisible = true;
    AppStorage.setOrCreate('searchFocusWhat', focus);
    const cur: number | undefined = AppStorage.get<number>('searchFocusTick');
    AppStorage.setOrCreate('searchFocusTick', (cur === undefined ? 0 : cur) + 1);
    setTimeout(() => {
      const c: number | undefined = AppStorage.get<number>('searchFocusTick');
      AppStorage.setOrCreate('searchFocusTick', (c === undefined ? 0 : c) + 1);
    }, 180);
  }

  private revealInExplorer(path: string): void {
    this.panel = PANEL_FILES;
    this.sideVisible = true;
    AppStorage.setOrCreate('explorerRevealPath', path);
    const cur: number | undefined = AppStorage.get<number>('explorerRevealTick');
    AppStorage.setOrCreate('explorerRevealTick', (cur === undefined ? 0 : cur) + 1);
  }

  private onFilesReplaced(): void {
    const cur: number | undefined = AppStorage.get<number>('reloadTick');
    AppStorage.setOrCreate('reloadTick', (cur === undefined ? 0 : cur) + 1);
  }

  private keyModDown(code: number, down: boolean): boolean {
    if (code === KeyCode.KEYCODE_SHIFT_LEFT || code === KeyCode.KEYCODE_SHIFT_RIGHT) {
      this.shiftDown = down;
      return true;
    }
    if (code === KeyCode.KEYCODE_CTRL_LEFT || code === KeyCode.KEYCODE_CTRL_RIGHT) {
      this.ctrlDown = down;
      return true;
    }
    if (code === KeyCode.KEYCODE_ALT_LEFT || code === KeyCode.KEYCODE_ALT_RIGHT) {
      this.altDown = down;
      return true;
    }
    return false;
  }

  private pointInTerminal(x: number, y: number): boolean {
    const raw: string | undefined = AppStorage.get<string>('terminalBounds');
    if (raw === undefined || raw.length === 0) {
      return false;
    }
    const p: string[] = raw.split(',');
    if (p.length !== 4) {
      return false;
    }
    const bx: number = Number(p[0]);
    const by: number = Number(p[1]);
    const bw: number = Number(p[2]);
    const bh: number = Number(p[3]);
    if (Number.isNaN(bx) || Number.isNaN(by) || Number.isNaN(bw) || Number.isNaN(bh)) {
      return false;
    }
    return x >= bx && x <= bx + bw && y >= by && y <= by + bh;
  }

  private onRawInput(wrapper: RawInputEventWrapper): InputEventInterceptResult {
    const pass: InputEventInterceptResult = { action: InputEventInterceptAction.CONTINUE };
    if (wrapper.isMouseEvent()) {
      const me: MouseEvent | null = wrapper.asMouseEvent();
      if (me !== null && me.action === MouseAction.Press
          && AppStorage.get<boolean>('terminalFocused') === true
          && !this.pointInTerminal(me.windowX, me.windowY)) {
        AppStorage.setOrCreate('terminalFocused', false);
      }
      return pass;
    }
    if (!wrapper.isKeyEvent()) {
      return pass;
    }
    const e: KeyEvent | null = wrapper.asKeyEvent();
    if (e === null) {
      return pass;
    }
    const down: boolean = e.type === KeyType.Down;
    const mod: boolean = this.keyModDown(e.keyCode, down);
    if (down && !mod && e.keyCode === KeyCode.KEYCODE_ESCAPE
        && AppStorage.get<boolean>('scmCheckoutOpen') === true) {
      const tick: number | undefined = AppStorage.get<number>('scmCheckoutCloseTick');
      AppStorage.setOrCreate('scmCheckoutCloseTick', (tick === undefined ? 0 : tick) + 1);
      AppStorage.setOrCreate('scmCheckoutOpen', false);
      return { action: InputEventInterceptAction.BLOCK };
    }
    const handler: ((e: KeyEvent) => void) | undefined = this.termKeys.handler;
    if (AppStorage.get<boolean>('terminalFocused') === true && handler !== undefined) {
      if (!mod && down && AppStorage.get<boolean>('shortcutCapture') !== true) {
        const store: ShortcutStore = ShortcutStore.instance();
        if (store.matches(e, 'toggleTerminal', this.ctrlDown, this.shiftDown, this.altDown)) {
          this.toggleConsole();
          return { action: InputEventInterceptAction.BLOCK };
        }
      }
      handler(e);
      return { action: InputEventInterceptAction.BLOCK };
    }
    if (mod) {
      return pass;
    }
    if (!down) {
      return pass;
    }
    const capturing: boolean | undefined = AppStorage.get<boolean>('shortcutCapture');
    if (capturing === true) {
      return pass;
    }
    if (this.runShortcut(e, this.ctrlDown, this.shiftDown, this.altDown)) {
      return { action: InputEventInterceptAction.BLOCK };
    }
    return pass;
  }

  private runShortcut(e: KeyEvent, ctrl: boolean, shift: boolean, alt: boolean): boolean {
    const store: ShortcutStore = ShortcutStore.instance();
    if (AppStorage.get<boolean>('terminalFocused') === true) {
      if (store.matches(e, 'toggleTerminal', ctrl, shift, alt)) {
        this.toggleConsole();
        return true;
      }
      return false;
    }
    if (ctrl && !shift && !alt && e.keyCode === KeyCode.KEYCODE_ENTER
        && this.sideVisible && this.panel === PANEL_GIT
        && AppStorage.get<boolean>('scmInputFocused') === true) {
      const cur: number | undefined = AppStorage.get<number>('scmCommitTick');
      AppStorage.setOrCreate('scmCommitTick', (cur === undefined ? 0 : cur) + 1);
      return true;
    }
    if (store.matches(e, 'commandPalette', ctrl, shift, alt)) {
      this.openQuickOpen('>');
    } else if (store.matches(e, 'symbolSearch', ctrl, shift, alt)) {
      this.openQuickOpen('#');
    } else if (store.matches(e, 'quickOpen', ctrl, shift, alt)) {
      this.openQuickOpen('');
    } else if (store.matches(e, 'newFile', ctrl, shift, alt)) {
      this.openPrompt('New File', '', 'newfile');
    } else if (store.matches(e, 'newWindow', ctrl, shift, alt)) {
      this.openNewWindow();
    } else if (store.matches(e, 'newTerminal', ctrl, shift, alt)) {
      this.newTerminal();
    } else if (store.matches(e, 'closeTab', ctrl, shift, alt)) {
      this.closeTab(this.editorId);
    } else if (store.matches(e, 'closeFolder', ctrl, shift, alt)) {
      this.closeFolder();
    } else if (store.matches(e, 'save', ctrl, shift, alt)) {
      this.saveCurrent();
    } else if (store.matches(e, 'saveAs', ctrl, shift, alt)) {
      this.saveAsPrompt();
    } else if (store.matches(e, 'saveAll', ctrl, shift, alt)) {
      this.saveAll();
    } else if (store.matches(e, 'revertFile', ctrl, shift, alt)) {
      this.revertFile();
    } else if (store.matches(e, 'openShortcuts', ctrl, shift, alt)) {
      this.openShortcuts();
    } else if (store.matches(e, 'goBack', ctrl, shift, alt)) {
      this.editorCommand('goBack');
    } else if (store.matches(e, 'goForward', ctrl, shift, alt)) {
      this.editorCommand('goForward');
    } else if (store.matches(e, 'uppercase', ctrl, shift, alt)) {
      this.editorCommand('uppercase');
    } else if (store.matches(e, 'lowercase', ctrl, shift, alt)) {
      this.editorCommand('lowercase');
    } else if (store.matches(e, 'titleCase', ctrl, shift, alt)) {
      this.editorCommand('titleCase');
    } else if (store.matches(e, 'duplicateLine', ctrl, shift, alt)) {
      this.editorCommand('duplicateLine');
    } else if (store.matches(e, 'deleteLine', ctrl, shift, alt)) {
      this.editorCommand('deleteLine');
    } else if (store.matches(e, 'moveLineUp', ctrl, shift, alt)) {
      this.editorCommand('moveLineUp');
    } else if (store.matches(e, 'moveLineDown', ctrl, shift, alt)) {
      this.editorCommand('moveLineDown');
    } else if (store.matches(e, 'toggleComment', ctrl, shift, alt)) {
      this.editorCommand('toggleComment');
    } else if (store.matches(e, 'find', ctrl, shift, alt)) {
      if (this.editorKind() === TabKind.EDITOR) {
        this.editorCommand('find');
      } else {
        this.openSearch('query');
      }
    } else if (store.matches(e, 'replace', ctrl, shift, alt)) {
      this.openSearch('replace');
    } else if (store.matches(e, 'goToLine', ctrl, shift, alt)) {
      this.openPrompt('Go to Line', '', 'goto');
    } else if (store.matches(e, 'nextEditor', ctrl, shift, alt)) {
      this.cycleEditor(1);
    } else if (store.matches(e, 'prevEditor', ctrl, shift, alt)) {
      this.cycleEditor(-1);
    } else if (store.matches(e, 'openFile', ctrl, shift, alt)) {
      this.pickFile();
    } else if (store.matches(e, 'openFolder', ctrl, shift, alt)) {
      this.pickFolder();
    } else if (store.matches(e, 'settings', ctrl, shift, alt)) {
      this.openSettings();
    } else if (store.matches(e, 'toggleSidebar', ctrl, shift, alt)) {
      this.toggleSide();
    } else if (store.matches(e, 'toggleTerminal', ctrl, shift, alt)) {
      this.toggleConsole();
    } else if (store.matches(e, 'explorer', ctrl, shift, alt)) {
      this.showExplorer(false);
    } else if (store.matches(e, 'search', ctrl, shift, alt)) {
      this.panel = PANEL_SEARCH;
      this.sideVisible = true;
    } else {
      return false;
    }
    return true;
  }

  private handleShortcut(e: KeyEvent): void {
    if (e.type !== KeyType.Down) {
      return;
    }
    if (AppStorage.get<boolean>('terminalFocused') === true) {
      return;
    }
    const store: ShortcutStore = ShortcutStore.instance();
    if (this.quickOpen && e.keyCode === KeyCode.KEYCODE_ESCAPE) {
      e.stopPropagation();
      this.closeQuickOpen();
      return;
    }
    if (this.termMenuOpen && e.keyCode === KeyCode.KEYCODE_ESCAPE) {
      e.stopPropagation();
      this.termMenuOpen = false;
      return;
    }
    if (e.keyCode === KeyCode.KEYCODE_ENTER && this.ctrlDown && !this.shiftDown && !this.altDown
        && this.sideVisible && this.panel === PANEL_GIT
        && AppStorage.get<boolean>('scmInputFocused') === true) {
      e.stopPropagation();
      const cur: number | undefined = AppStorage.get<number>('scmCommitTick');
      AppStorage.setOrCreate('scmCommitTick', (cur === undefined ? 0 : cur) + 1);
      return;
    }
    if (store.match(e, 'commandPalette')) {
      e.stopPropagation();
      this.openQuickOpen('>');
    } else if (store.match(e, 'symbolSearch')) {
      e.stopPropagation();
      this.openQuickOpen('#');
    } else if (store.match(e, 'quickOpen')) {
      e.stopPropagation();
      this.openQuickOpen('');
    } else if (store.match(e, 'newFile')) {
      e.stopPropagation();
      this.openPrompt('New File', '', 'newfile');
    } else if (store.match(e, 'newWindow')) {
      e.stopPropagation();
      this.openNewWindow();
    } else if (store.match(e, 'newTerminal')) {
      e.stopPropagation();
      this.newTerminal();
    } else if (store.match(e, 'closeTab')) {
      e.stopPropagation();
      this.closeTab(this.editorId);
    } else if (store.match(e, 'closeFolder')) {
      e.stopPropagation();
      this.closeFolder();
    } else if (store.match(e, 'save')) {
      e.stopPropagation();
      this.saveCurrent();
    } else if (store.match(e, 'saveAs')) {
      e.stopPropagation();
      this.saveAsPrompt();
    } else if (store.match(e, 'saveAll')) {
      e.stopPropagation();
      this.saveAll();
    } else if (store.match(e, 'revertFile')) {
      e.stopPropagation();
      this.revertFile();
    } else if (store.match(e, 'openShortcuts')) {
      e.stopPropagation();
      this.openShortcuts();
    } else if (store.match(e, 'goBack')) {
      e.stopPropagation();
      this.editorCommand('goBack');
    } else if (store.match(e, 'goForward')) {
      e.stopPropagation();
      this.editorCommand('goForward');
    } else if (store.match(e, 'uppercase')) {
      e.stopPropagation();
      this.editorCommand('uppercase');
    } else if (store.match(e, 'lowercase')) {
      e.stopPropagation();
      this.editorCommand('lowercase');
    } else if (store.match(e, 'titleCase')) {
      e.stopPropagation();
      this.editorCommand('titleCase');
    } else if (store.match(e, 'duplicateLine')) {
      e.stopPropagation();
      this.editorCommand('duplicateLine');
    } else if (store.match(e, 'deleteLine')) {
      e.stopPropagation();
      this.editorCommand('deleteLine');
    } else if (store.match(e, 'moveLineUp')) {
      e.stopPropagation();
      this.editorCommand('moveLineUp');
    } else if (store.match(e, 'moveLineDown')) {
      e.stopPropagation();
      this.editorCommand('moveLineDown');
    } else if (store.match(e, 'toggleComment')) {
      e.stopPropagation();
      this.editorCommand('toggleComment');
    } else if (store.match(e, 'find')) {
      e.stopPropagation();
      if (this.editorKind() === TabKind.EDITOR) {
        this.editorCommand('find');
      } else {
        this.openSearch('query');
      }
    } else if (store.match(e, 'replace')) {
      e.stopPropagation();
      this.openSearch('replace');
    } else if (store.match(e, 'goToLine')) {
      e.stopPropagation();
      this.openPrompt('Go to Line', '', 'goto');
    } else if (store.match(e, 'nextEditor')) {
      e.stopPropagation();
      this.cycleEditor(1);
    } else if (store.match(e, 'prevEditor')) {
      e.stopPropagation();
      this.cycleEditor(-1);
    } else if (store.match(e, 'openFile')) {
      e.stopPropagation();
      this.pickFile();
    } else if (store.match(e, 'openFolder')) {
      e.stopPropagation();
      this.pickFolder();
    } else if (store.match(e, 'settings')) {
      e.stopPropagation();
      this.openSettings();
    } else if (store.match(e, 'toggleSidebar')) {
      e.stopPropagation();
      this.toggleSide();
    } else if (store.match(e, 'toggleTerminal')) {
      e.stopPropagation();
      this.toggleConsole();
    } else if (store.match(e, 'explorer')) {
      e.stopPropagation();
      this.showExplorer(false);
    } else if (store.match(e, 'search')) {
      e.stopPropagation();
      this.panel = PANEL_SEARCH;
      this.sideVisible = true;
    }
  }

  private clearHistory(): void {
    this.history.clear();
    this.refreshHistory();
  }

  private closeActiveTerminal(): void {
    if (this.consoleId === OUTPUT_TAB_ID) {
      this.consoleOpen = false;
      return;
    }
    if (this.consoleId.length > 0) {
      this.closeConsole(this.consoleId);
    }
  }

  private showExplorer(search: boolean): void {
    this.panel = search ? PANEL_SEARCH : PANEL_FILES;
    this.sideVisible = true;
  }

  // Browsing the tree: change the directory without touching the history.
  private navigate(path: string): void {
    this.rootPath = path;
  }

  private closeRootFiles(): void {
    const ids: string[] = [];
    for (const t of this.tabs) {
      if (t.kind === TabKind.EDITOR || t.kind === TabKind.DIFF) {
        ids.push(t.id);
      }
    }
    for (const id of ids) {
      this.mgr.closeTab(id);
    }
  }

  // An explicit open (typed path, picker, recent entry): remember it.
  private changeRoot(path: string): void {
    const changed: boolean = this.rootPath !== path;
    this.rootPath = path;
    if (changed) {
      this.closeRootFiles();
    }
    this.bindFlowProject(path);
    this.history.record(HistKind.DIR, path);
    this.refreshHistory();
    this.sync();
  }

  private closeTab(id: string): void {
    const t: TabItem | undefined = this.mgr.byId(id);
    if (t === undefined) {
      return;
    }
    if (t.kind === TabKind.EDITOR && t.dirty) {
      AlertDialog.show({
        title: 'Discard changes?',
        message: t.title + ' has unsaved changes.',
        primaryButton: {
          value: 'Discard',
          action: () => {
            this.mgr.closeTab(id);
            this.sync();
          }
        },
        secondaryButton: {
          value: 'Cancel',
          action: () => {}
        }
      });
      return;
    }
    this.mgr.closeTab(id);
    this.sync();
  }

  private closeTabMenu(): void {
    this.tabMenuOpen = false;
    this.tabMenuId = '';
    this.hoverTabMenu = '';
  }

  private openTabMenu(id: string, x: number, y: number): void {
    this.menuName = '';
    this.subName = '';
    this.gearMenu = false;
    this.tabMenuId = id;
    this.tabMenuOpen = true;
    const w: number = this.winW > 0 ? this.winW : 900;
    const h: number = this.winH > 0 ? this.winH : 600;
    let px: number = x;
    let py: number = y;
    if (px > w - 196) {
      px = w - 196;
    }
    if (px < 4) {
      px = 4;
    }
    if (py > h - 318) {
      py = h - 318;
    }
    if (py < 34) {
      py = 34;
    }
    this.tabMenuX = px;
    this.tabMenuY = py;
  }

  private tabMenuFile(): TabItem | undefined {
    const t: TabItem | undefined = this.mgr.byId(this.tabMenuId);
    if (t === undefined || t.kind !== TabKind.EDITOR || t.path.length === 0) {
      return undefined;
    }
    return t;
  }

  private copyToClipboard(text: string): void {
    if (text.length === 0) {
      return;
    }
    try {
      const data: pasteboard.PasteData =
        pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).catch(() => {});
    } catch (e) {
      // Clipboard is a convenience.
    }
  }

  private tabRelativePath(path: string): string {
    let rel: string = path;
    const scheme: number = rel.indexOf('://');
    if (scheme >= 0) {
      rel = rel.substring(scheme + 3);
    }
    const root: string = this.rootPath;
    if (root.length > 0) {
      let norm: string = root;
      if (norm.endsWith('/')) {
        norm = norm.substring(0, norm.length - 1);
      }
      if (rel === norm) {
        return baseName(rel);
      }
      if (rel.startsWith(norm + '/')) {
        return rel.substring(norm.length + 1);
      }
    }
    return rel;
  }

  private tabCopy(kind: string): void {
    const t: TabItem | undefined = this.tabMenuFile();
    this.closeTabMenu();
    if (t === undefined) {
      return;
    }
    if (kind === 'path') {
      this.copyToClipboard(t.path);
    } else if (kind === 'rel') {
      this.copyToClipboard(this.tabRelativePath(t.path));
    } else if (kind === 'name') {
      this.copyToClipboard(baseName(t.path));
    } else if (kind === 'dir') {
      this.copyToClipboard(parentOf(t.path));
    }
  }

  private tabMenuTargets(which: string, targetId: string): string[] {
    const list: TabItem[] = this.editorTabs();
    let idx: number = -1;
    for (let i: number = 0; i < list.length; i++) {
      if (list[i].id === targetId) {
        idx = i;
        break;
      }
    }
    const out: string[] = [];
    if (idx < 0) {
      return out;
    }
    for (let i: number = 0; i < list.length; i++) {
      if (which === 'current' && i === idx) {
        out.push(list[i].id);
      } else if (which === 'left' && i < idx) {
        out.push(list[i].id);
      } else if (which === 'right' && i > idx) {
        out.push(list[i].id);
      } else if (which === 'others' && i !== idx) {
        out.push(list[i].id);
      } else if (which === 'all') {
        out.push(list[i].id);
      }
    }
    return out;
  }

  private closeTabsBatch(ids: string[]): void {
    if (ids.length === 0) {
      return;
    }
    const dirty: TabItem[] = [];
    for (const id of ids) {
      const t: TabItem | undefined = this.mgr.byId(id);
      if (t !== undefined && t.kind === TabKind.EDITOR && t.dirty) {
        dirty.push(t);
      }
    }
    const doClose = (): void => {
      for (const id of ids) {
        if (this.mgr.byId(id) !== undefined) {
          this.mgr.closeTab(id);
        }
      }
      this.sync();
    };
    if (dirty.length > 0) {
      const names: string[] = [];
      for (const t of dirty) {
        names.push(t.title);
      }
      AlertDialog.show({
        title: 'Discard changes?',
        message: names.join(', ') + ' has unsaved changes.',
        primaryButton: {
          value: 'Discard',
          action: doClose
        },
        secondaryButton: {
          value: 'Cancel',
          action: () => {}
        }
      });
      return;
    }
    doClose();
  }

  private closeTabsByMenu(which: string): void {
    const targetId: string = this.tabMenuId;
    this.closeTabMenu();
    this.closeTabsBatch(this.tabMenuTargets(which, targetId));
  }

  private crumbs(): string[] {
    const t: TabItem | undefined = this.editorTab();
    if (t === undefined) {
      return [];
    }
    if (t.kind === TabKind.GUI) {
      return ['GUI', '127.0.0.1:' + t.port.toString()];
    }
    if (t.kind === TabKind.SCHEMATIC) {
      return ['Schematic', t.title];
    }
    let p: string = t.kind === TabKind.DIFF ? t.path + '/' + t.file : t.path;
    const scheme: number = p.indexOf('://');
    if (scheme >= 0) {
      p = p.substring(scheme + 3);
    }
    const out: string[] = [];
    for (const seg of p.split('/')) {
      if (seg.length > 0) {
        let text: string = seg;
        try {
          text = decodeURIComponent(seg);
        } catch (e) {
          // Show the raw segment when it is not valid percent-encoding.
        }
        out.push(text);
      }
    }
    if (out.length === 0) {
      out.push(t.title);
    }
    return out;
  }

  @Builder MenuRow(key: string, label: string, action: () => void) {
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
    .padding({ left: 12, right: 10 })
    .backgroundColor(this.hoverRow === key ? '#094771' : '#00000000')
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.hoverRow = key;
        if (this.isSubItem(key) || this.isSubRow(key)) {
          this.cancelSubHide();
        } else {
          this.scheduleSubHide();
        }
      } else if (this.hoverRow === key) {
        this.hoverRow = '';
      }
    })
    .onClick(() => {
      this.closeMenus();
      action();
    })
  }

  @Builder MenuRow4(key: string, label: string, shortcut: string, action: () => void) {
    Row() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#DCDCDC')
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (shortcut.length > 0) {
        Text(shortcut).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#8A8A8A')
          .margin({ left: 18 })
      }
    }
    .width('100%')
    .height(26)
    .padding({ left: 12, right: 10 })
    .backgroundColor(this.hoverRow === key ? '#094771' : '#00000000')
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.hoverRow = key;
        if (this.isSubItem(key) || this.isSubRow(key)) {
          this.cancelSubHide();
        } else {
          this.scheduleSubHide();
        }
      } else if (this.hoverRow === key) {
        this.hoverRow = '';
      }
    })
    .onClick(() => {
      this.closeMenus();
      action();
    })
  }

  @Builder MenuCheckRow(key: string, label: string, checked: boolean, action: () => void) {
    Row() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#DCDCDC')
        .layoutWeight(1)
      Text(checked ? '\u2713' : '').fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#FFFFFF')
        .width(18)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .height(26)
    .padding({ left: 12, right: 10 })
    .backgroundColor(this.hoverRow === key ? '#094771' : '#00000000')
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.hoverRow = key;
        if (this.isSubItem(key) || this.isSubRow(key)) {
          this.cancelSubHide();
        } else {
          this.scheduleSubHide();
        }
      } else if (this.hoverRow === key) {
        this.hoverRow = '';
      }
    })
    .onClick(() => {
      action();
    })
  }

  @Builder MenuSep() {
    Divider()
      .strokeWidth(1)
      .color('#3F3F46')
      .margin({ top: 4, bottom: 4 })
  }

  @Builder DisabledRow(label: string) {
    Row() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#7A7A7A')
        .layoutWeight(1)
    }
    .width('100%')
    .height(26)
    .padding({ left: 12, right: 10 })
  }

  @Builder SubMenuRow(key: string, label: string, sub: string, rowY: number) {
    Row() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#DCDCDC')
        .layoutWeight(1)
      Text(this.subName === sub ? '\u25BE' : '\u25B8').fontFamily(this.uiFontFamily)
        .fontSize(15)
        .fontColor(this.subName === sub ? '#FFFFFF' : '#B8B8B8')
        .width(24)
        .height('100%')
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .height(26)
    .padding({ left: 12, right: 4 })
    .backgroundColor(this.hoverRow === key ? '#094771'
      : (this.subName === sub ? '#303032' : '#00000000'))
    .onClick(() => {
      if (this.subName === sub) {
        this.subName = '';
      } else {
        this.subName = sub;
        this.subY = rowY;
      }
    })
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.cancelSubHide();
        this.hoverRow = key;
        if (this.subName !== sub) {
          this.subName = sub;
          this.subY = rowY;
        }
      } else if (this.hoverRow === key) {
        this.hoverRow = '';
        this.scheduleSubHide();
      }
    })
  }

  @Builder MenuItems() {
      if (this.menuName === 'file') {
      this.MenuRow4('file:newtext', 'New Text File', 'Ctrl+N', () => { this.newTextFile(); });
      this.MenuRow4('file:newfile', 'New File...', '', () => {
      this.openPrompt('New File', 'untitled.txt', 'newfile');
      });
      this.MenuRow4('file:newwindow', 'New Window', 'Ctrl+Shift+N', () => {
        this.openNewWindow();
      });
      this.DisabledRow('New Window with Profile');
      this.MenuSep();
      this.MenuRow4('file:openfile', 'Open File...', 'Ctrl+O', () => { this.pickFile(); });
      this.MenuRow4('file:openfolder', 'Open Folder...', 'Ctrl+K Ctrl+O', () => { this.pickFolder(); });
      this.DisabledRow('Open Workspace from File...');
      this.SubMenuRow('file:recent', 'Open Recent', 'recent', 195);
      this.MenuSep();
      this.DisabledRow('Add Folder to Workspace...');
      this.DisabledRow('Save Workspace As...');
      this.DisabledRow('Duplicate Workspace');
      this.MenuSep();
      this.MenuRow4('file:save', 'Save', 'Ctrl+S', () => { this.saveCurrent(); });
      this.MenuRow4('file:saveas', 'Save As...', 'Ctrl+Shift+S', () => { this.saveAsPrompt(); });
      this.MenuRow('file:saveall', 'Save All', () => { this.saveAll(); });
      this.MenuSep();
      this.DisabledRow('Share');
      this.MenuSep();
      this.MenuCheckRow('file:autosave', 'Auto Save', this.autoSave, () => { this.toggleAutoSave(); });
      this.SubMenuRow('file:prefs', 'Preferences', 'settings', 465);
      this.MenuSep();
      this.MenuRow('file:revert', 'Revert File', () => { this.revertFile(); });
      this.MenuRow4('file:closeeditor', 'Close Editor', 'Ctrl+W', () => { this.closeTab(this.editorId); });
      this.MenuRow('file:closefolder', 'Close Folder', () => { this.closeFolder(); });
      this.MenuRow4('file:closewindow', 'Close Window', 'Alt+F4', () => { this.closeWindow(); });
      this.MenuSep();
      this.MenuRow4('file:exit', 'Exit', 'Ctrl+Q', () => { this.closeWindow(); });
      }
      else if (this.menuName === 'edit') {
      this.MenuRow('edit:undo', 'Undo', () => { this.editorCommand('undo'); });
      this.MenuRow('edit:redo', 'Redo', () => { this.editorCommand('redo'); });
      this.MenuRow('edit:cut', 'Cut', () => { this.editorCommand('cut'); });
      this.MenuRow('edit:copy', 'Copy', () => { this.editorCommand('copy'); });
      this.MenuRow('edit:paste', 'Paste', () => { this.editorCommand('paste'); });
      this.MenuRow('edit:selectall', 'Select All', () => { this.editorCommand('selectAll'); });
      this.MenuRow('edit:find', 'Find', () => {
        if (this.editorKind() === TabKind.EDITOR) {
          this.editorCommand('find');
        } else {
          this.openSearch('query');
        }
      });
      this.MenuRow('edit:replace', 'Replace', () => { this.openSearch('replace'); });
      }
      else if (this.menuName === 'selection') {
      this.MenuRow('sel:all', 'Select All', () => { this.editorCommand('selectAll'); });
      this.MenuRow('sel:line', 'Select Line', () => { this.editorCommand('selectLine'); });
      }
      else if (this.menuName === 'view') {
      this.MenuRow('view:explorer', 'Explorer', () => { this.showExplorer(false); });
      this.MenuRow('view:search', 'Search', () => { this.openSearch('query'); });
      this.SubMenuRow('view:appearance', 'Appearance', 'appearance', 56);
      this.MenuRow('view:sidebar', 'Toggle sidebar', () => { this.toggleSide(); });
      this.MenuRow('view:terminal', 'Toggle terminal', () => { this.toggleConsole(); });
      }
      else if (this.menuName === 'go') {
      this.MenuRow4('go:quick', 'Go to File...', 'Ctrl+P', () => { this.openQuickOpen(''); });
      this.MenuRow4('go:symbol', 'Go to Symbol in Workspace...', 'Ctrl+T', () => { this.openQuickOpen('#'); });
      this.MenuRow4('go:palette', 'Command Palette...', 'Ctrl+Shift+P', () => { this.openQuickOpen('>'); });
      this.MenuRow('go:openfile', 'Open file...', () => { this.pickFile(); });
      this.MenuRow('go:openfolder', 'Open folder...', () => { this.pickFolder(); });
      this.MenuRow('go:search', 'Search', () => { this.openSearch('query'); });
      this.MenuRow('go:explorer', 'Explorer', () => { this.showExplorer(false); });
      }
      else if (this.menuName === 'terminal') {
      this.MenuRow('term:new', 'New terminal...', () => { this.openTermMenu(); });
      this.MenuRow('term:toggle', 'Toggle terminal', () => { this.toggleConsole(); });
      this.MenuRow('term:close', 'Close terminal', () => { this.closeActiveTerminal(); });
      }
      else if (this.menuName === 'flow') {
      this.MenuRow('flow:schematic', 'Circuit Diagram (SVG)...', () => { this.openSchematic(); });
      this.MenuSep();
      this.MenuRow('flow:extpdk', 'External PDK...', () => { this.flowExternalPdk(); });
      this.MenuRow('flow:imppdk', 'Import PDK...', () => { this.flowImportPdk(); });
      this.MenuSep();
      this.MenuRow('flow:extrtl', 'Add External RTL...', () => { this.flowAddExternalRtl(); });
      this.MenuRow('flow:imprtl', 'Import RTL...', () => { this.flowImportRtl(); });
      this.MenuSep();
      this.MenuRow('flow:extsdc', 'External SDC...', () => { this.flowSelectSdc(); });
      this.MenuSep();
      this.MenuRow('flow:open', 'Open Project', () => { this.flowOpenProject(); });
      this.MenuSep();
      this.SubMenuRow('flow:example', 'Open Example Project', 'examplesOpen', 196);
      this.SubMenuRow('flow:newexample', 'New Project from Example', 'examplesNew', 222);
      this.MenuRow('flow:openfolder', 'Open Project Folder...', () => { this.flowOpenFolder(); });
      this.MenuSep();
      this.MenuRow('flow:opendir', 'Open Bundled Flow Directory', () => { this.openBundledFlowDir(); });
      this.MenuRow('flow:openpdk', 'Open Bundled PDK Directory', () => { this.openBundledPdkDir(); });
      }
      else if (this.menuName === 'help') {
      this.MenuRow('help:example', 'Example Project Guide', () => {
      this.openHelpDoc('Example Project Guide', 'studio/example-guide.html');
      });
      this.MenuRow('help:orfs', 'OpenROAD-flow-scripts Documentation', () => {
      this.openHelpDoc('OpenROAD-flow-scripts Documentation', 'orfs/index.html');
      });
      this.MenuRow('help:openroad', 'OpenROAD Documentation', () => {
      this.openHelpDoc('OpenROAD Documentation', 'openroad/index.html');
      });
      this.MenuRow('help:opensta', 'OpenSTA Documentation', () => {
      this.openHelpDoc('OpenSTA Documentation', 'opensta/index.html');
      });
      this.MenuRow('help:yosys', 'Yosys Documentation', () => {
      this.openHelpDoc('Yosys Documentation', 'yosys/index.html');
      });
      this.MenuSep();
      this.MenuRow('help:home', 'Allow home folder access...', () => { this.chooseHome(); });
      this.SubMenuRow('help:settings', 'Settings', 'settings', 30);
      this.MenuRow('help:keys', 'Keyboard shortcuts', () => { this.openShortcuts(); });
      this.MenuRow('help:about', 'About OpenRoad Studio', () => { this.openSettings(); });
      }
  }

  @Builder SubItems() {
    if (this.subName === 'recent') {
      if (this.recentFiles.length === 0 && this.recentDirs.length === 0) {
        this.DisabledRow('No recent items')
      }
      ForEach(this.recentFiles.slice(0, 6), (e: HistEntry) => {
        this.MenuRow('recent:f:' + e.path, baseName(e.path) + '  ·  ' + e.path, () => { this.openFile(e.path); })
      }, (e: HistEntry) => 'f' + e.path)
      ForEach(this.recentDirs.slice(0, 6), (e: HistEntry) => {
        this.MenuRow('recent:d:' + e.path, baseName(e.path) + '/  ·  ' + e.path, () => {
          this.changeRoot(e.path);
          this.showExplorer(false);
        })
      }, (e: HistEntry) => 'd' + e.path)
      if (this.recentFiles.length > 0 || this.recentDirs.length > 0) {
        this.MenuRow('recent:clear', 'Clear Recent', () => { this.clearHistory(); })
      }
    } else if (this.subName === 'settings') {
      this.MenuRow('settings:open', 'Settings', () => { this.openSettings(); })
      this.MenuRow('settings:keys', 'Keyboard shortcuts', () => { this.openShortcuts(); })
    } else if (this.subName === 'appearance') {
      this.MenuRow('appear:explorer', 'Explorer', () => { this.showExplorer(false); })
      this.MenuRow('appear:search', 'Search', () => { this.openSearch('query'); })
      this.MenuRow('appear:sidebar', 'Toggle sidebar', () => { this.toggleSide(); })
      this.MenuRow('appear:terminal', 'Toggle terminal', () => { this.toggleConsole(); })
    } else if (this.subName === 'examplesOpen') {
      this.MenuRow('exopen:gcd', 'sky130hd/gcd (starter)', () => {
        this.promptOpenExample('sky130hd-gcd');
      })
      this.MenuRow('exopen:ibex', 'sky130hd/ibex (complex)', () => {
        this.promptOpenExample('sky130hd-ibex');
      })
    } else if (this.subName === 'examplesNew') {
      this.MenuRow('exnew:gcd', 'sky130hd/gcd (starter)', () => {
        this.flowNewExample('sky130hd-gcd');
      })
      this.MenuRow('exnew:ibex', 'sky130hd/ibex (complex)', () => {
        this.flowNewExample('sky130hd-ibex');
      })
    }
  }

  @Builder MenuLabel(name: string, key: string, index: number) {
    Text(name).fontFamily(this.uiFontFamily)
      .fontSize(12)
      .fontColor(this.menuName === key ? '#FFFFFF' : '#CCCCCC')
      .height('100%')
      .padding({ left: 9, right: 9 })
      .backgroundColor(this.menuName === key ? '#505050' : '#00000000')
      .onAreaChange((oldValue: Area, newValue: Area) => {
        const px = newValue.position.x;
        if (typeof px === 'number') {
          this.labelXs[index] = px;
        }
      })
      .onHover((isHover: boolean) => {
        if (isHover && this.menuName !== key) {
          this.toggleMenu(key, index);
        }
      })
      .onClick(() => {
        this.toggleMenu(key, index);
      })
  }

  @Builder MenuBar() {
    Row() {
      Text('OpenRoad Studio').fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor('#9D9D9D')
        .margin({ left: 12, right: 10 })
      this.MenuLabel('File', 'file', 0)
      this.MenuLabel('Edit', 'edit', 1)
      this.MenuLabel('Selection', 'selection', 2)
      this.MenuLabel('View', 'view', 3)
      this.MenuLabel('Go', 'go', 4)
      this.MenuLabel('Terminal', 'terminal', 5)
      this.MenuLabel('Flow', 'flow', 6)
      this.MenuLabel('Help', 'help', 7)
      Blank()
      this.WindowButton('\u2212', () => {
        this.minimizeWindow();
      })
      this.WindowButton('\u25A1', () => {
        this.toggleMaximize();
      })
      this.WindowButton('\u2715', () => {
        this.closeWindow();
      })
    }
    .width('100%')
    .height(30)
    .backgroundColor('#3C3C3C')
    .border({ width: { bottom: 1 }, color: '#2B2B2B' })
  }

  @Builder ActivityBar() {
    Column() {
      ActivityBarIcon({
        glyph: '\u2630',
        active: this.sideVisible && this.panel === PANEL_FILES,
        onTap: () => {
          if (this.sideVisible && this.panel === PANEL_FILES) {
            this.toggleSide();
          } else {
            this.panel = PANEL_FILES;
            this.sideVisible = true;
          }
        },
        onNewWindow: () => {
          this.openNewWindow();
        }
      })
      ActivityBarIcon({
        glyph: '\u2315',
        active: this.sideVisible && this.panel === PANEL_SEARCH,
        onTap: () => {
          if (this.sideVisible && this.panel === PANEL_SEARCH) {
            this.toggleSide();
          } else {
            this.panel = PANEL_SEARCH;
            this.sideVisible = true;
          }
        },
        onNewWindow: () => {
          this.openNewWindow();
        }
      })
      FlowBarIcon({
        active: this.sideVisible && this.panel === PANEL_FLOW,
        onTap: () => {
          if (this.sideVisible && this.panel === PANEL_FLOW) {
            this.toggleSide();
          } else {
            this.panel = PANEL_FLOW;
            this.sideVisible = true;
          }
        },
        onNewWindow: () => {
          this.openNewWindow();
        }
      })
      GitBarIcon({
        active: this.sideVisible && this.panel === PANEL_GIT,
        count: this.gitChangeCount,
        onTap: () => {
          if (this.sideVisible && this.panel === PANEL_GIT) {
            this.toggleSide();
          } else {
            this.panel = PANEL_GIT;
            this.sideVisible = true;
          }
        },
        onNewWindow: () => {
          this.openNewWindow();
        }
      })
      Blank()
      ActivityBarIcon({
        glyph: '\u2699',
        active: this.gearMenu || this.editorKind() === TabKind.SETTINGS
          || this.editorKind() === TabKind.SHORTCUTS,
        onTap: () => {
          this.closeTabMenu();
          this.gearMenu = !this.gearMenu;
        },
        onNewWindow: () => {
          this.openNewWindow();
        }
      })
    }
    .width(48)
    .height('100%')
    .backgroundColor(C_ACTIVITY)
  }

  @Builder TermMenuRow(label: string, hint: string, action: () => void) {
    Row() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#DCDCDC')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(hint).fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#8A8A8A')
        .margin({ left: 10 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(30)
    .padding({ left: 12, right: 10 })
    .onClick(() => {
      action();
    })
  }

  @Builder TerminalTypeMenu() {
    Column() {
      Text('NEW TERMINAL').fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#8A8A8A')
        .width('100%')
        .padding({ left: 12, right: 10, top: 6, bottom: 4 })
      this.TermMenuRow('zsh (bundled)', 'default', () => {
        this.termMenuOpen = false;
        this.newTerminal();
      })
      this.TermMenuRow('SSH...', 'user@host[:port]', () => {
        this.termMenuOpen = false;
        this.promptSsh();
      })
      this.TermMenuRow('Background daemon', this.hostUp ? 'orfs-hostd connected' : 'orfs-hostd not running', () => {
        this.termMenuOpen = false;
        this.launchDaemonTerminal();
      })
      if (this.terminalProfiles().length > 0) {
        Divider()
          .strokeWidth(1)
          .color('#3F3F46')
          .margin({ top: 4, bottom: 4 })
        ForEach(this.terminalProfiles(), (p: TerminalProfile) => {
          this.TermMenuRow(p.name, p.command, () => {
            this.termMenuOpen = false;
            this.launchCustomTerminal(p);
          })
        }, (p: TerminalProfile) => p.name + ':' + p.command)
      }
      Divider()
        .strokeWidth(1)
        .color('#3F3F46')
        .margin({ top: 4, bottom: 4 })
      this.TermMenuRow('Add custom terminal...', 'in Settings', () => {
        this.termMenuOpen = false;
        this.openSettings();
      })
    }
    .width(280)
  }

  private terminalProfiles(): TerminalProfile[] {
    return parseTerminalProfiles(this.terminalProfilesText);
  }

  private cancelSubHide(): void {
    if (this.subHideTimer >= 0) {
      clearTimeout(this.subHideTimer);
      this.subHideTimer = -1;
    }
  }

  private scheduleSubHide(): void {
    this.cancelSubHide();
    this.subHideTimer = setTimeout(() => {
      this.subHideTimer = -1;
      this.subName = '';
    }, 350);
  }

  private closeMenus(): void {
    this.cancelSubHide();
    this.menuName = '';
    this.subName = '';
    this.hoverRow = '';
  }

  private toggleMenu(key: string, index: number): void {
    this.cancelSubHide();
    if (this.menuName === key) {
      this.closeMenus();
      return;
    }
    const right: number = this.winW > 0 ? this.winW : 900;
    let x: number = this.labelXs[index];
    if (x > right - 240) {
      x = right - 240;
    }
    if (x < 4) {
      x = 4;
    }
    this.menuName = key;
    this.subName = '';
    this.hoverRow = '';
    this.menuPopupX = x;
  }

  private subPanelWidth(): number {
    if (this.subName === 'recent') {
      return 320;
    }
    if (this.subName === 'examplesOpen' || this.subName === 'examplesNew') {
      return 250;
    }
    return 220;
  }

  private subPanelX(): number {
    const right: number = this.winW > 0 ? this.winW : 900;
    const w: number = this.subPanelWidth();
    let x: number = this.menuPopupX + 218;
    if (x + w > right - 4) {
      x = this.menuPopupX - w + 2;
    }
    if (x < 4) {
      x = 4;
    }
    return x;
  }

  private isSubItem(key: string): boolean {
    return key === 'file:recent' || key === 'file:prefs'
      || key === 'view:appearance' || key === 'help:settings'
      || key === 'flow:example' || key === 'flow:newexample';
  }

  private isSubRow(key: string): boolean {
    return key.startsWith('recent:') || key.startsWith('settings:')
      || key.startsWith('appear:') || key.startsWith('exopen:')
      || key.startsWith('exnew:');
  }

  private openPrompt(title: string, value: string, mode: string): void {
    this.promptTitle = title;
    this.promptValue = value;
    this.promptMode = mode;
    this.promptOpen = true;
    setTimeout(() => {
      try {
        focusControl.requestFocus('prompt-input');
      } catch (e) {
        // Focus can fail while the dialog is still being attached.
      }
    }, 60);
  }

  private submitPrompt(): void {
    const v: string = this.promptValue.trim();
    if (v.length === 0) {
      return;
    }
    const mode: string = this.promptMode;
    this.promptOpen = false;
    if (mode === 'newfile') {
      this.createNewFile(v);
    } else if (mode === 'saveas') {
      this.saveAsTo(v);
    } else if (mode === 'ssh') {
      this.launchSsh(v);
    } else if (mode === 'goto') {
      const line: number = Number.parseInt(v, 10);
      if (!Number.isNaN(line) && line > 0) {
        AppStorage.setOrCreate('editorGotoLine', line);
        const cur: number | undefined = AppStorage.get<number>('editorGotoTick');
        AppStorage.setOrCreate('editorGotoTick', (cur === undefined ? 0 : cur) + 1);
      }
    }
  }

  private cycleEditor(delta: number): void {
    const list: TabItem[] = this.editorTabs();
    if (list.length < 2) {
      return;
    }
    let idx: number = -1;
    for (let i: number = 0; i < list.length; i++) {
      if (list[i].id === this.editorId) {
        idx = i;
        break;
      }
    }
    if (idx < 0) {
      idx = 0;
    }
    let next: number = idx + delta;
    if (next < 0) {
      next = list.length - 1;
    }
    if (next >= list.length) {
      next = 0;
    }
    this.editorId = list[next].id;
    this.mgr.activate(list[next].id);
    this.sync();
  }

  private createNewFile(name: string): void {
    const base: string = this.rootPath.length > 0 ? this.rootPath : workspaceDir();
    let path: string = name;
    if (name.indexOf('://') < 0 && !name.startsWith('/')) {
      path = joinPath(base, name);
    }
    try {
      if (!exists(path)) {
        createEmpty(path);
      }
    } catch (e) {
      this.report('New File', e);
      return;
    }
    this.openFile(path);
  }

  private newTextFile(): void {
    const base: string = this.rootPath.length > 0 ? this.rootPath : workspaceDir();
    let name: string = '';
    for (let i: number = 1; i < 1000; i++) {
      const cand: string = 'Untitled-' + i.toString() + '.txt';
      if (!exists(joinPath(base, cand))) {
        name = cand;
        break;
      }
    }
    if (name.length === 0) {
      name = 'Untitled.txt';
    }
    this.createNewFile(name);
  }

  private saveAsPrompt(): void {
    const t: TabItem | undefined = this.editorTab();
    if (t === undefined || t.kind !== TabKind.EDITOR) {
      return;
    }
    const base: string = parentOf(t.path);
    this.openPrompt('Save As', joinPath(base, baseName(t.path)), 'saveas');
  }

  private saveAsTo(path: string): void {
    const t: TabItem | undefined = this.editorTab();
    if (t === undefined || t.kind !== TabKind.EDITOR) {
      return;
    }
    let target: string = path;
    if (path.indexOf('://') < 0 && !path.startsWith('/')) {
      let base: string = parentOf(t.path);
      if (base.length === 0) {
        base = this.rootPath.length > 0 ? this.rootPath : workspaceDir();
      }
      target = joinPath(base, path);
    }
    AppStorage.setOrCreate('saveAsPath', target);
    const cur: number | undefined = AppStorage.get<number>('saveAsTick');
    AppStorage.setOrCreate('saveAsTick', (cur === undefined ? 0 : cur) + 1);
  }

  private saveAll(): void {
    this.saveCurrent();
  }

  private toggleAutoSave(): void {
    this.autoSave = !this.autoSave;
    AppStorage.setOrCreate('autoSave', this.autoSave);
  }

  private revertFile(): void {
    const t: TabItem | undefined = this.editorTab();
    if (t === undefined || t.kind !== TabKind.EDITOR) {
      return;
    }
    this.mgr.setDirty(t.id, false);
    this.onFilesReplaced();
  }

  private closeFolder(): void {
    this.rootPath = this.workspace;
    this.panel = PANEL_FILES;
    this.closeRootFiles();
    this.bindFlowProject(this.rootPath);
    this.sync();
  }

  private quickWidth(): number {
    const w: number = this.winW > 0 ? this.winW : 900;
    return Math.min(620, Math.max(340, Math.floor(w * 0.55)));
  }

  private openQuickOpen(prefix: string = ''): void {
    this.closeMenus();
    this.quickQuery = prefix;
    this.quickIndex = 0;
    this.quickOpen = true;
    this.refreshQuickResults(prefix);
    setTimeout(() => {
      try {
        focusControl.requestFocus('quick-input');
      } catch (e) {
        // Focus after the overlay is attached.
      }
    }, 60);
  }

  private closeQuickOpen(): void {
    this.quickOpen = false;
    this.quickResults = [];
    this.quickIndex = 0;
  }

  private quickPlaceholder(): string {
    const q: string = this.quickQuery.trim();
    if (q.startsWith('>')) {
      return 'Type the name of a command to run';
    }
    if (q.startsWith('#')) {
      return 'Type the name of a symbol to go to';
    }
    return 'Search files by name (fuzzy)';
  }

  private quickEmptyText(): string {
    const q: string = this.quickQuery.trim();
    if (q.startsWith('>')) {
      return 'No matching commands';
    }
    if (q.startsWith('#')) {
      return 'No matching symbols';
    }
    return 'No matching files';
  }

  private mkCmd(id: string, label: string, hint: string, keywords: string,
                action: () => void): PaletteCommand {
    const c: PaletteCommand = new PaletteCommand();
    c.id = id;
    c.label = label;
    c.hint = hint;
    c.keywords = keywords;
    c.action = action;
    return c;
  }

  private paletteCommands(): PaletteCommand[] {
    const store: ShortcutStore = ShortcutStore.instance();
    const out: PaletteCommand[] = [];
    out.push(this.mkCmd('trimLeading', 'Delete Leading Whitespace', '',
      'trim leading whitespace 删除行首空格 去掉行首空格 删除前导空格',
      () => { this.editorCommand('trimLeading'); }));
    out.push(this.mkCmd('trimTrailing', 'Delete Trailing Whitespace', '',
      'trim trailing whitespace 删除行尾空格 去掉行尾空格 删除尾随空格',
      () => { this.editorCommand('trimTrailing'); }));
    out.push(this.mkCmd('undo', 'Undo', '', 'undo 撤销',
      () => { this.editorCommand('undo'); }));
    out.push(this.mkCmd('redo', 'Redo', '', 'redo 重做',
      () => { this.editorCommand('redo'); }));
    out.push(this.mkCmd('cut', 'Cut', '', 'cut 剪切',
      () => { this.editorCommand('cut'); }));
    out.push(this.mkCmd('copy', 'Copy', '', 'copy 复制',
      () => { this.editorCommand('copy'); }));
    out.push(this.mkCmd('paste', 'Paste', '', 'paste 粘贴',
      () => { this.editorCommand('paste'); }));
    out.push(this.mkCmd('selectAll', 'Select All', '', 'select all 全选',
      () => { this.editorCommand('selectAll'); }));
    out.push(this.mkCmd('selectLine', 'Select Line', '', 'select line 选中行',
      () => { this.editorCommand('selectLine'); }));
    out.push(this.mkCmd('goBack', 'Go Back', store.comboOf('goBack'), 'go back navigate 向前 跳转',
      () => { this.editorCommand('goBack'); }));
    out.push(this.mkCmd('goForward', 'Go Forward', store.comboOf('goForward'), 'go forward navigate 向后 跳转',
      () => { this.editorCommand('goForward'); }));
    out.push(this.mkCmd('uppercase', 'Transform to Uppercase', store.comboOf('uppercase'),
      'uppercase upper case 大写 大小写转换', () => { this.editorCommand('uppercase'); }));
    out.push(this.mkCmd('lowercase', 'Transform to Lowercase', store.comboOf('lowercase'),
      'lowercase lower case 小写 大小写转换', () => { this.editorCommand('lowercase'); }));
    out.push(this.mkCmd('titleCase', 'Transform to Title Case', store.comboOf('titleCase'),
      'title case 首字母大写 大小写转换', () => { this.editorCommand('titleCase'); }));
    out.push(this.mkCmd('duplicateLine', 'Duplicate Line', store.comboOf('duplicateLine'),
      'duplicate line 复制行', () => { this.editorCommand('duplicateLine'); }));
    out.push(this.mkCmd('deleteLine', 'Delete Line', store.comboOf('deleteLine'),
      'delete line 删除行', () => { this.editorCommand('deleteLine'); }));
    out.push(this.mkCmd('moveLineUp', 'Move Line Up', store.comboOf('moveLineUp'),
      'move line up 上移行', () => { this.editorCommand('moveLineUp'); }));
    out.push(this.mkCmd('moveLineDown', 'Move Line Down', store.comboOf('moveLineDown'),
      'move line down 下移行', () => { this.editorCommand('moveLineDown'); }));
    out.push(this.mkCmd('toggleComment', 'Toggle Line Comment', store.comboOf('toggleComment'),
      'toggle line comment 注释 取消注释', () => { this.editorCommand('toggleComment'); }));
    out.push(this.mkCmd('find', 'Find', store.comboOf('find'), 'find search 查找',
      () => {
        if (this.editorKind() === TabKind.EDITOR) {
          this.editorCommand('find');
        } else {
          this.openSearch('query');
        }
      }));
    out.push(this.mkCmd('replace', 'Replace', store.comboOf('replace'), 'replace 替换',
      () => { this.openSearch('replace'); }));
    out.push(this.mkCmd('goToLine', 'Go to Line...', store.comboOf('goToLine'), 'go to line 跳转行',
      () => { this.openPrompt('Go to Line', '', 'goto'); }));
    out.push(this.mkCmd('nextEditor', 'Next Editor', store.comboOf('nextEditor'), 'next editor tab 下一个编辑器',
      () => { this.cycleEditor(1); }));
    out.push(this.mkCmd('prevEditor', 'Previous Editor', store.comboOf('prevEditor'), 'previous editor tab 上一个编辑器',
      () => { this.cycleEditor(-1); }));
    out.push(this.mkCmd('save', 'Save File', store.comboOf('save'), 'save file 保存',
      () => { this.saveCurrent(); }));
    out.push(this.mkCmd('saveAll', 'Save All', '', 'save all 全部保存',
      () => { this.saveAll(); }));
    out.push(this.mkCmd('saveAs', 'Save As...', '', 'save as 另存为',
      () => { this.saveAsPrompt(); }));
    out.push(this.mkCmd('revert', 'Revert File', '', 'revert reload 还原 刷新',
      () => { this.revertFile(); }));
    out.push(this.mkCmd('newFile', 'New File...', '', 'new file create 新建文件',
      () => { this.openPrompt('New File', '', 'newfile'); }));
    out.push(this.mkCmd('newWindow', 'New Window', store.comboOf('newWindow'),
      'new window 新建窗口', () => { this.openNewWindow(); }));
    out.push(this.mkCmd('newTextFile', 'New Text File', '', 'new text file 新建文本文件',
      () => { this.newTextFile(); }));
    out.push(this.mkCmd('openFile', 'Open File...', store.comboOf('openFile'), 'open file 打开文件',
      () => { this.pickFile(); }));
    out.push(this.mkCmd('openFolder', 'Open Folder...', store.comboOf('openFolder'),
      'open folder 打开文件夹', () => { this.pickFolder(); }));
    out.push(this.mkCmd('openFlowDir', 'Open Bundled Flow Directory', '',
      'open flow directory 打开flow目录', () => { this.openBundledFlowDir(); }));
    out.push(this.mkCmd('openPdkDir', 'Open Bundled PDK Directory', '',
      'open pdk directory 打开pdk目录', () => { this.openBundledPdkDir(); }));
    out.push(this.mkCmd('closeFolder', 'Close Folder', '', 'close folder 关闭文件夹',
      () => { this.closeFolder(); }));
    out.push(this.mkCmd('goFile', 'Go to File...', store.comboOf('quickOpen'),
      'go to file quick open 转到文件 快速打开', () => { this.openQuickOpen(''); }));
    out.push(this.mkCmd('goSymbol', 'Go to Symbol in Workspace...', store.comboOf('symbolSearch'),
      'go to symbol workspace 转到符号 搜索符号', () => { this.openQuickOpen('#'); }));
    out.push(this.mkCmd('commandPalette', 'Show All Commands', store.comboOf('commandPalette'),
      'show all commands command palette 命令面板', () => { this.openQuickOpen('>'); }));
    out.push(this.mkCmd('newTerminal', 'New Terminal', '', 'new terminal shell 新建终端',
      () => { this.newTerminal(); }));
    out.push(this.mkCmd('toggleTerminal', 'Toggle Terminal', store.comboOf('toggleTerminal'),
      'toggle terminal panel 切换终端', () => { this.toggleConsole(); }));
    out.push(this.mkCmd('toggleSidebar', 'Toggle Sidebar', store.comboOf('toggleSidebar'),
      'toggle sidebar 切换侧边栏', () => { this.toggleSide(); }));
    out.push(this.mkCmd('explorer', 'Show Explorer', store.comboOf('explorer'),
      'show explorer files 资源管理器', () => { this.showExplorer(false); }));
    out.push(this.mkCmd('search', 'Show Search', store.comboOf('search'),
      'show search find 搜索', () => { this.openSearch('query'); }));
    out.push(this.mkCmd('settings', 'Open Settings', store.comboOf('settings'),
      'open settings preferences 设置', () => { this.openSettings(); }));
    out.push(this.mkCmd('shortcuts', 'Open Keyboard Shortcuts', '',
      'keyboard shortcuts keybindings 快捷键', () => { this.openShortcuts(); }));
    out.push(this.mkCmd('closeEditor', 'Close Editor', store.comboOf('closeTab'),
      'close editor tab 关闭编辑器 关闭标签', () => { this.closeTab(this.editorId); }));
    out.push(this.mkCmd('clearHistory', 'Clear History', '', 'clear history 清空历史',
      () => { this.clearHistory(); }));
    out.push(this.mkCmd('schematic', 'Show Circuit Diagram (SVG)', '',
      'circuit schematic diagram netlist rtl svg module hierarchy 电路图 原理图 网表 模块',
      () => { this.openSchematic(); }));
    return out;
  }

  private rankPaletteCommands(query: string): QuickItem[] {
    const q: string = query.trim();
    const lowQ: string = q.toLowerCase();
    const cmds: PaletteCommand[] = this.paletteCommands();
    const scored: QuickItem[] = [];
    for (const c of cmds) {
      let score: number = 0;
      if (q.length > 0) {
        score = fuzzyMatchScore(c.label, q);
        if (score < 0) {
          score = fuzzyMatchScore(c.keywords, q);
        }
        if (score < 0 && c.label.toLowerCase().indexOf(lowQ) >= 0) {
          score = 1;
        }
        if (score < 0) {
          continue;
        }
      }
      const it: QuickItem = new QuickItem();
      it.kind = 'command';
      it.title = c.label;
      it.subtitle = '';
      it.detail = c.hint;
      it.command = c.id;
      it.score = score;
      scored.push(it);
    }
    scored.sort((a: QuickItem, b: QuickItem): number => {
      if (b.score !== a.score) {
        return b.score - a.score;
      }
      if (a.title < b.title) {
        return -1;
      }
      return a.title > b.title ? 1 : 0;
    });
    return scored.slice(0, 200);
  }

  private runPaletteCommand(id: string): void {
    for (const c of this.paletteCommands()) {
      if (c.id === id) {
        c.action();
        return;
      }
    }
  }

  private ensureQuickSymbols(root: string): void {
    if (this.quickSymbolsLoaded && this.quickSymbolRoot === root) {
      return;
    }
    this.quickSymbols = buildSymbolIndex(this.quickAllFiles, root, 6000);
    this.quickSymbolRoot = root;
    this.quickSymbolsLoaded = true;
  }

  private refreshQuickResults(query: string): void {
    const root: string = this.rootPath.length > 0 && this.usablePath(this.rootPath)
      ? this.rootPath : this.workspace;
    if (root !== this.quickCacheRoot) {
      this.quickAllFiles = listAllFiles(root, 5000);
      this.quickCacheRoot = root;
      this.quickSymbols = [];
      this.quickSymbolRoot = '';
      this.quickSymbolsLoaded = false;
    }
    const q: string = query.trim();
    if (q.startsWith('>')) {
      this.quickResults = this.rankPaletteCommands(q.substring(1).trim());
    } else if (q.startsWith('#')) {
      this.ensureQuickSymbols(root);
      this.quickResults = searchSymbols(this.quickSymbols, q.substring(1).trim(), 200);
    } else {
      this.quickResults = rankQuickFiles(this.quickAllFiles, root, q, 200);
    }
    this.quickIndex = 0;
  }

  private moveQuick(delta: number): void {
    if (this.quickResults.length === 0) {
      return;
    }
    let next: number = this.quickIndex + delta;
    if (next < 0) {
      next = this.quickResults.length - 1;
    }
    if (next >= this.quickResults.length) {
      next = 0;
    }
    this.quickIndex = next;
  }

  private pickQuick(index: number): void {
    if (index < 0 || index >= this.quickResults.length) {
      return;
    }
    const item: QuickItem = this.quickResults[index];
    this.closeQuickOpen();
    if (item.kind === 'command') {
      this.runPaletteCommand(item.command);
    } else if (item.kind === 'symbol') {
      this.openFileAtLine(item.path, item.line);
    } else {
      this.openFile(item.path);
    }
  }

  private openFileAtLine(path: string, line: number): void {
    this.openFile(path);
    AppStorage.setOrCreate('editorGotoLine', line);
    setTimeout(() => {
      const cur: number | undefined = AppStorage.get<number>('editorGotoTick');
      AppStorage.setOrCreate('editorGotoTick', (cur === undefined ? 0 : cur) + 1);
    }, 150);
  }

  @Builder GearRow(glyph: string, label: string, hint: string, key: string, action: () => void) {
    Row() {
      Text(glyph).fontFamily(this.uiFontFamily)
        .fontSize(14)
        .fontColor('#C8C8C8')
        .width(24)
        .textAlign(TextAlign.Center)
      Column() {
        Text(label).fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#E0E0E0')
          .width('100%')
        if (hint.length > 0) {
          Text(hint).fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor('#808080')
            .width('100%')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 4 })
    }
    .width('100%')
    .height(36)
    .padding({ left: 8, right: 8 })
    .backgroundColor(this.hoverGear === key ? '#094771' : '#00000000')
    .onHover((isHover: boolean) => {
      this.hoverGear = isHover ? key : (this.hoverGear === key ? '' : this.hoverGear);
    })
    .onClick(action)
  }

  @Builder GearMenuPanel() {
    Column() {
      this.GearRow('\u2699', 'Settings', 'Terminal, workspace, history', 'settings', () => {
        this.gearMenu = false;
        this.openSettings();
      })
      this.GearRow('\u2328', 'Keyboard shortcuts', 'Key mapping and commands', 'keys', () => {
        this.gearMenu = false;
        this.openShortcuts();
      })
      Divider().strokeWidth(1).color('#3F3F46').margin({ top: 4, bottom: 4 })
      this.GearRow('\u23FB', 'Choose home folder', 'For ~/.zshrc and terminal', 'home', () => {
        this.gearMenu = false;
        this.chooseHome();
      })
    }
    .width(230)
    .padding({ top: 5, bottom: 5 })
    .backgroundColor('#252526')
    .border({ width: 1, color: '#454545' })
    .borderRadius(6)
    .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
  }

  @Builder WindowButton(glyph: string, action: () => void) {
    Text(glyph).fontFamily(this.uiFontFamily)
      .fontSize(13)
      .fontColor('#B0B0B0')
      .width(34)
      .height('100%')
      .textAlign(TextAlign.Center)
      .onClick(action)
  }

  @Builder TabMenuRow(key: string, label: string, action: () => void) {
    Row() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#DCDCDC')
        .layoutWeight(1)
        .maxLines(1)
    }
    .width('100%')
    .height(26)
    .padding({ left: 12, right: 10 })
    .backgroundColor(this.hoverTabMenu === key ? '#094771' : '#00000000')
    .onHover((isHover: boolean) => {
      this.hoverTabMenu = isHover ? key : (this.hoverTabMenu === key ? '' : this.hoverTabMenu);
    })
    .onClick(action)
  }

  @Builder EditorTabStrip() {
    Row() {
      Scroll() {
        Row() {
          ForEach(this.editorTabs(), (t: TabItem) => {
            TabChip({
              item: t,
              active: t.id === this.editorId,
              onPick: (id: string) => {
                this.mgr.activate(id);
              },
              onClose: (id: string) => {
                this.closeTab(id);
              },
              onContext: (id: string, x: number, y: number) => {
                this.openTabMenu(id, x, y);
              }
            })
          }, (t: TabItem) => t.id)
        }
        .height('100%')
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .layoutWeight(1)
      .height('100%')
      .align(Alignment.Start)
      if (this.editorKind() === TabKind.DIFF) {
        this.DiffTabActions()
      }
    }
    .width('100%')
    .height(35)
    .backgroundColor(C_EDITOR)
    .border({ width: { bottom: 1 }, color: C_BORDER })
  }

  @Builder Breadcrumbs() {
    Scroll() {
      Row() {
        ForEach(this.crumbs(), (c: string, index: number) => {
          Text(c).fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor(C_MUTED)
            .maxLines(1)
          if (index < this.crumbs().length - 1) {
            Text('\u203A').fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor('#5A5A5A')
              .margin({ left: 4, right: 4 })
          }
        }, (c: string, index: number) => index.toString() + c)
      }
      .height('100%')
      .padding({ left: 10, right: 10 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(24)
    .align(Alignment.Start)
    .backgroundColor(C_EDITOR)
  }

  @Builder SideViewTabs() {
    Row() {
      Text('FILES').fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor(this.panel === PANEL_FILES ? '#FFFFFF' : C_MUTED)
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .border({
          width: { bottom: 1 },
          color: this.panel === PANEL_FILES ? C_ACCENT : '#00000000'
        })
        .onClick(() => {
          this.panel = PANEL_FILES;
        })
      Text('SEARCH').fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor(this.panel === PANEL_SEARCH ? '#FFFFFF' : C_MUTED)
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .border({
          width: { bottom: 1 },
          color: this.panel === PANEL_SEARCH ? C_ACCENT : '#00000000'
        })
        .onClick(() => {
          this.panel = PANEL_SEARCH;
        })
      Text('HISTORY').fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor(this.panel === PANEL_HISTORY ? '#FFFFFF' : C_MUTED)
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .border({
          width: { bottom: 1 },
          color: this.panel === PANEL_HISTORY ? C_ACCENT : '#00000000'
        })
        .onClick(() => {
          this.panel = PANEL_HISTORY;
          this.refreshHistory();
        })
      Blank()
      Text('\u22EF').fontFamily(this.uiFontFamily)
        .fontSize(14)
        .fontColor(C_MUTED)
        .padding({ left: 6, right: 6, top: 4, bottom: 4 })
    }
    .width('100%')
    .backgroundColor(C_SIDEBAR)
  }

  @Builder SideTitle() {
    Text(this.panel === PANEL_SEARCH ? 'SEARCH' : 'EXPLORER').fontFamily(this.uiFontFamily)
      .fontSize(11)
      .fontColor(C_TEXT)
      .layoutWeight(1)
      .maxLines(1)
  }

  @Builder HistoryRow(e: HistEntry) {
    Row() {
      Text(e.kind === HistKind.DIR ? '\u25B8' : '\u00B7').fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor(C_MUTED)
        .width(12)
      Column() {
        Text(e.path).fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor(C_TEXT)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(timeText(e.time)).fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#6F6F6F')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 8, right: 8, top: 5, bottom: 5 })
    .onClick(() => {
      if (e.kind === HistKind.DIR) {
        if (this.usablePath(e.path)) {
          this.changeRoot(e.path);
        } else {
          this.reportUnavailable(e.path);
        }
      } else if (this.usablePath(e.path) && exists(e.path)) {
        this.openFile(e.path);
      } else {
        this.reportUnavailable(e.path);
      }
    })
  }

  private reportUnavailable(path: string): void {
    AlertDialog.show({
      title: 'File unavailable',
      message: path + '\n\nOpen it again with the system picker.',
      primaryButton: {
        value: 'Open file...',
        action: () => {
          this.pickFile();
        }
      },
      secondaryButton: {
        value: 'Cancel',
        action: () => {}
      }
    });
  }

  @Builder HistoryList() {
    List() {
      if (this.recentFiles.length > 0) {
        ListItem() {
          Text('FILES').fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor(C_MUTED)
            .padding({ left: 8, top: 6, bottom: 2 })
        }
      }
      ForEach(this.recentFiles, (e: HistEntry) => {
        ListItem() {
          this.HistoryRow(e)
        }
      }, (e: HistEntry) => e.path)
      if (this.recentDirs.length > 0) {
        ListItem() {
          Text('DIRECTORIES').fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor(C_MUTED)
            .padding({ left: 8, top: 6, bottom: 2 })
        }
      }
      ForEach(this.recentDirs, (e: HistEntry) => {
        ListItem() {
          this.HistoryRow(e)
        }
      }, (e: HistEntry) => e.path)
    }
    .layoutWeight(1)
    .width('100%')
  }

  private treeAction(name: string): void {
    AppStorage.setOrCreate('treeActionName', name);
    const cur: number | undefined = AppStorage.get<number>('treeActionTick');
    AppStorage.setOrCreate('treeActionTick', (cur === undefined ? 0 : cur) + 1);
  }

  @Builder ExplorerHeaderButton(kind: string, action: () => void) {
    Row() {
      if (kind === 'file') {
        Stack() {
          Row()
            .width(11)
            .height(13)
            .border({ width: 1, color: this.explorerHover === kind ? '#FFFFFF' : '#C5C5C5' })
            .borderRadius(1)
            .position({ x: 2, y: 3 })
          Text('\u002B').fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor(this.explorerHover === kind ? '#FFFFFF' : '#C5C5C5')
            .position({ x: 8, y: 5 })
        }
        .width(18)
        .height(18)
      } else if (kind === 'folder') {
        Stack() {
          Row()
            .width(7)
            .height(3)
            .backgroundColor(this.explorerHover === kind ? '#FFFFFF' : '#C5C5C5')
            .borderRadius(1)
            .position({ x: 1, y: 3 })
          Row()
            .width(14)
            .height(11)
            .border({ width: 1, color: this.explorerHover === kind ? '#FFFFFF' : '#C5C5C5' })
            .borderRadius(1)
            .position({ x: 1, y: 5 })
          Text('\u002B').fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor(this.explorerHover === kind ? '#FFFFFF' : '#C5C5C5')
            .position({ x: 8, y: 6 })
        }
        .width(18)
        .height(18)
      } else if (kind === 'refresh') {
        Text('\u21BB').fontFamily(this.uiFontFamily)
          .fontSize(14)
          .fontColor(this.explorerHover === kind ? '#FFFFFF' : '#C5C5C5')
      } else {
        Text('\u21E1').fontFamily(this.uiFontFamily)
          .fontSize(14)
          .fontColor(this.explorerHover === kind ? '#FFFFFF' : '#C5C5C5')
      }
    }
    .width(24)
    .height(24)
    .justifyContent(FlexAlign.Center)
    .borderRadius(3)
    .backgroundColor(this.explorerHover === kind ? '#3C3C3C' : '#00000000')
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.explorerHover = kind;
      } else if (this.explorerHover === kind) {
        this.explorerHover = '';
      }
    })
    .onClick(action)
  }

  @Builder SidePanel() {
    Column() {
      if (this.panel === PANEL_FILES) {
        Row() {
          this.SideTitle()
          this.ExplorerHeaderButton('file', () => {
            this.treeAction('newFile');
          })
          this.ExplorerHeaderButton('folder', () => {
            this.treeAction('newFolder');
          })
          this.ExplorerHeaderButton('refresh', () => {
            this.treeAction('refresh');
          })
          this.ExplorerHeaderButton('collapse', () => {
            this.treeAction('collapse');
          })
        }
        .width('100%')
        .height(35)
        .padding({ left: 14, right: 8 })
        .backgroundColor(C_SIDEBAR)
        .border({ width: { bottom: 1 }, color: C_BORDER })
        FileTreePane({
          root: this.rootPath,
          onOpenFile: (path: string) => {
            this.openFileFromTree(path);
          },
          onNavigate: (path: string) => {
            this.changeRoot(path);
          },
          onOpenRoot: (path: string) => {
            this.changeRoot(path);
          }
        })
      } else if (this.panel === PANEL_SEARCH) {
        SearchPane({
          root: this.rootPath,
          onOpenFile: (path: string, line: number) => {
            this.openFileAtLine(path, line);
          },
          onReplaced: () => {
            this.onFilesReplaced();
          }
        })
      } else if (this.panel === PANEL_HISTORY) {
        Row() {
          Text('HISTORY').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor(C_TEXT)
            .layoutWeight(1)
        }
        .width('100%')
        .height(35)
        .padding({ left: 14, right: 8 })
        .backgroundColor(C_SIDEBAR)
        .border({ width: { bottom: 1 }, color: C_BORDER })
        this.HistoryList()
      } else if (this.panel === PANEL_GIT) {
        ScmPane({
          root: this.rootPath,
          onOpenDiff: (repo: string, commit: string, file: string, staged: boolean,
                      untracked: boolean) => {
            this.mgr.openDiff(repo, commit, file);
            this.sync();
          },
          onOpenFile: (path: string) => {
            this.openFile(path);
          },
          onReveal: (path: string) => {
            this.revealInExplorer(path);
          },
          onOpenHistory: (repo: string) => {
            this.mgr.openRepo(repo);
            this.sync();
          },
          onState: (repo: string, branch: string, count: number) => {
            this.gitRepoRoot = repo;
            this.gitBranch = branch;
            this.gitChangeCount = count;
          }
        })
      } else {
        FlowPane({
          windowKey: this.winToken,
          runner: this.flowRunner,
          onOpenFile: (path: string) => {
            this.openFile(path);
          },
          onRevealFolder: (path: string) => {
            if (path.length > 0 && exists(path)) {
              this.changeRoot(path);
            }
          },
          onShowOutput: () => {
            this.consoleId = OUTPUT_TAB_ID;
            this.consoleOpen = true;
          },
          onOpenSchematic: () => {
            this.openSchematic();
          }
        })
      }
    }
    .width(this.sideWidth)
    .height('100%')
    .backgroundColor(C_SIDEBAR)
    .border({ width: { right: 1 }, color: C_BORDER })
  }

  @Builder EmptyView() {
    Column() {
      Text('\u25A3').fontFamily(this.uiFontFamily)
        .fontSize(44)
        .fontColor('#3A3A3A')
      Text('OpenROAD Studio').fontFamily(this.uiFontFamily)
        .fontSize(22)
        .fontColor('#5A5A5A')
        .margin({ top: 10 })
      Text('Open a file to edit it here. The OpenROAD GUI appears as a tab').fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#5A5A5A')
        .margin({ top: 8 })
      Text('when `openroad -gui` connects to this device.').fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#5A5A5A')
        .margin({ top: 2 })
      Row() {
        Text('Open file...').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#D0D0D0')
          .padding({ left: 14, right: 14, top: 7, bottom: 7 })
          .backgroundColor('#0E639C')
          .borderRadius(2)
          .onClick(() => {
            this.pickFile();
          })
        Text('Open folder...').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#D0D0D0')
          .padding({ left: 14, right: 14, top: 7, bottom: 7 })
          .backgroundColor('#3A3D41')
          .borderRadius(2)
          .margin({ left: 10 })
          .onClick(() => {
            this.pickFolder();
          })
        Text('New terminal').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#D0D0D0')
          .padding({ left: 14, right: 14, top: 7, bottom: 7 })
          .backgroundColor('#3A3D41')
          .borderRadius(2)
          .margin({ left: 10 })
          .onClick(() => {
            this.newTerminal();
          })
      }
      .margin({ top: 18 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(C_EDITOR)
  }

  @Builder Content() {
    Column() {
      if (this.editorTab() === undefined) {
        this.EmptyView()
      } else if (this.editorKind() === TabKind.GUI) {
        ViewerPane({ port: this.editorTab()!.port })
      } else if (this.editorKind() === TabKind.SHORTCUTS) {
        ShortcutsPane({
          onOpenFile: (path: string) => {
            this.openFile(path);
          }
        })
      } else if (this.editorKind() === TabKind.SETTINGS) {
        SettingsPane({
          rootPath: this.rootPath,
          homePath: this.homePath,
          onChooseHome: () => {
            this.chooseHome();
          },
          onOpenFolder: () => {
            this.pickFolder();
          },
          onNewTerminal: () => {
            this.openTermMenu();
          },
          onToggleTerminal: () => {
            this.toggleConsole();
          },
          onToggleSidebar: () => {
            this.toggleSide();
          },
          onClearHistory: () => {
            this.clearHistory();
          },
          onOpenShortcuts: () => {
            this.openShortcuts();
          },
          onOpenFile: (path: string) => {
            this.openFile(path);
          }
        })
      } else if (this.editorKind() === TabKind.EDITOR) {
        CodeEditorPane({
          tabId: this.editorId,
          path: this.editorTab()!.path,
          onOpenSchematic: (moduleName: string, filePath: string) => {
            this.openSchematicFor(moduleName, filePath);
          }
        })
      } else if (this.editorKind() === TabKind.GIT) {
        GitPane({
          repo: this.editorTab()!.path,
          scanRoot: this.rootPath,
          onOpenDiff: (repo: string, commit: string, path: string) => {
            this.mgr.openDiff(repo, commit, path);
            this.sync();
          }
        })
      } else if (this.editorKind() === TabKind.DIFF) {
        DiffPane({
          repo: this.editorTab()!.path,
          commit: this.editorTab()!.commit,
          file: this.editorTab()!.file,
          title: this.editorTab()!.title,
          onSaved: (path: string) => {
            this.onFilesReplaced();
          },
          onDirty: (dirty: boolean) => {
            this.mgr.setDirty(this.editorId, dirty);
            this.sync();
          }
        })
      } else if (this.editorKind() === TabKind.HELP) {
        HelpDocPane({
          path: this.editorTab()!.path,
          title: this.editorTab()!.title
        })
      } else if (this.editorKind() === TabKind.SCHEMATIC) {
        SchematicPane({
          root: this.editorTab()!.path,
          title: this.editorTab()!.title,
          targetModule: this.editorTab()!.moduleName,
          sourceFile: this.editorTab()!.file
        })
      } else {
        this.EmptyView()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(C_EDITOR)
  }

  @Builder ConsoleChip(s: TabItem) {
    Row() {
      Text(s.title).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor(s.id === this.consoleId ? '#FFFFFF' : '#969696')
        .maxLines(1)
      Text('\u2715').fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor('#7A7A7A')
        .margin({ left: 8 })
        .padding({ left: 4, right: 4 })
        .onClick(() => {
          this.closeConsole(s.id);
        })
    }
    .height('100%')
    .padding({ left: 10, right: 6 })
    .backgroundColor(s.id === this.consoleId ? '#1E1E1E' : '#2D2D2D')
    .border({
      width: { top: 1, right: 1 },
      color: { top: s.id === this.consoleId ? '#0097FB' : '#252526', right: '#252526' }
    })
    .onClick(() => {
      this.consoleId = s.id;
      this.consoleOpen = true;
    })
  }

  @Builder ConsoleTabStrip() {
    Row() {
      Text('TERMINAL').fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor(C_TEXT)
        .padding({ left: 14, right: 10 })
      Row() {
        Text('OUTPUT').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor(this.consoleId === OUTPUT_TAB_ID ? '#FFFFFF' : '#969696')
          .maxLines(1)
      }
      .height('100%')
      .padding({ left: 10, right: 10 })
      .backgroundColor(this.consoleId === OUTPUT_TAB_ID ? '#1E1E1E' : '#2D2D2D')
      .border({
        width: { top: 1, right: 1 },
        color: { top: this.consoleId === OUTPUT_TAB_ID ? '#0097FB' : '#252526', right: '#252526' }
      })
      .onClick(() => {
        this.consoleId = OUTPUT_TAB_ID;
        this.consoleOpen = true;
      })
      Scroll() {
        Row() {
          ForEach(this.consoles, (s: TabItem) => {
            this.ConsoleChip(s)
          }, (s: TabItem) => s.id)
        }
        .height('100%')
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .layoutWeight(1)
      .height('100%')
      .align(Alignment.Start)
      Text('\u002B').fontFamily(this.uiFontFamily)
        .fontSize(15)
        .fontColor(C_MUTED)
        .width(28)
        .height('100%')
        .textAlign(TextAlign.Center)
        .onTouch((e: TouchEvent) => {
          e.stopPropagation();
        })
        .onClick(() => {
          this.openTermMenu();
        })
        .bindPopup(this.termMenuOpen, {
          builder: this.TerminalTypeMenu,
          placement: Placement.Top,
          enableArrow: true,
          popupColor: '#252526',
          radius: 6,
          backgroundBlurStyle: BlurStyle.NONE,
          onStateChange: (e) => {
            if (!e.isVisible) {
              this.termMenuOpen = false;
            }
          }
        })
      Text('\u2715').fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor(C_MUTED)
        .width(28)
        .height('100%')
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.consoleOpen = false;
        })
    }
    .width('100%')
    .height(30)
    .backgroundColor(C_SIDEBAR)
    .border({ width: { bottom: 1 }, color: C_BORDER })
  }

  @Builder BottomPanel() {
    Column() {
      this.ConsoleTabStrip()
      if (this.consoleId === OUTPUT_TAB_ID) {
        OutputPane({ runner: this.flowRunner })
          .layoutWeight(1)
          .width('100%')
      } else if (this.consoleId.length > 0 && this.mgr.byId(this.consoleId) !== undefined) {
        Column() {
          TerminalPane({
            tabId: this.consoleId,
            title: this.mgr.byId(this.consoleId) === undefined
              ? 'Terminal' : this.mgr.byId(this.consoleId)!.title,
            keyProxy: this.termKeys
          })
        }
        .layoutWeight(1)
        .width('100%')
      } else {
        Row() {
          Text('No terminal open.').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor(C_MUTED)
          Text('New terminal').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#4EA1E0')
            .margin({ left: 8 })
            .onClick(() => {
              this.openTermMenu();
            })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height(this.consoleHeight)
    .backgroundColor('#1E1E1E')
    .border({ width: { top: 1 }, color: C_BORDER })
  }

  @Builder SideResizer() {
    Row()
      .width(5)
      .height('100%')
      .backgroundColor(C_BORDER)
      .gesture(
        PanGesture({ direction: PanDirection.Horizontal })
          .onActionStart(() => {
            this.sideStart = this.sideWidth;
          })
          .onActionUpdate((event: GestureEvent) => {
            const maxW: number = this.winW > 0 ? this.winW * 0.5 : 600;
            let next: number = this.sideStart + event.offsetX;
            if (next < 160) {
              next = 160;
            }
            if (next > maxW) {
              next = maxW;
            }
            this.sideWidth = next;
          })
      )
      .onHover((isHover: boolean) => {
        try {
          const c = this.getUIContext().getCursorController();
          if (isHover) {
            c.setCursor(pointer.PointerStyle.RESIZE_LEFT_RIGHT);
          } else {
            c.restoreDefault();
          }
        } catch (e) {
          // Older runtimes may not expose cursor control.
        }
      })
  }

  @Builder PanelResizer() {
    Row()
      .width('100%')
      .height(6)
      .backgroundColor(C_BORDER)
      .gesture(
        PanGesture({ direction: PanDirection.Vertical })
          .onActionStart(() => {
            this.consoleStart = this.consoleHeight;
          })
          .onActionUpdate((event: GestureEvent) => {
            const maxH: number = this.winH > 0 ? this.winH * 0.65 : 520;
            let next: number = this.consoleStart - event.offsetY;
            if (next < 100) {
              next = 100;
            }
            if (next > maxH) {
              next = maxH;
            }
            this.consoleHeight = next;
          })
      )
      .onHover((isHover: boolean) => {
        try {
          const c = this.getUIContext().getCursorController();
          if (isHover) {
            c.setCursor(pointer.PointerStyle.RESIZE_UP_DOWN);
          } else {
            c.restoreDefault();
          }
        } catch (e) {
          // Older runtimes may not expose cursor control.
        }
      })
  }

  @Builder StatusBar() {
    Row() {
      Text('\u25CF').fontFamily(this.uiFontFamily)
        .fontSize(9)
        .fontColor('#7FE08A')
      Text(this.hostUp ? 'host ' + this.hostPort.toString() : 'local').fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#FFFFFF')
        .margin({ left: 5 })
      Text(this.rootPath).fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#FFFFFF')
        .margin({ left: 12 })
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.gitBranch.length > 0) {
        Text('\u2387 ' + this.gitBranch + (this.gitChangeCount > 0
          ? ' ' + this.gitChangeCount.toString() : '')).fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#FFFFFF')
          .padding({ left: 6, right: 6 })
          .onClick(() => {
            this.panel = PANEL_GIT;
            this.sideVisible = true;
          })
      }
      Text('Git Graph').fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#E8F2FB')
        .padding({ left: 6, right: 6 })
        .onClick(() => {
          this.openGitGraph();
        })
      Text('GUI :' + this.viewerPort.toString()).fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#E8F2FB')
        .padding({ left: 6, right: 6 })
      Text('TERMINAL').fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor(this.consoleOpen ? '#FFFFFF' : '#E8F2FB')
        .padding({ left: 6, right: 6 })
        .onClick(() => {
          this.toggleConsole();
        })
      Text(this.editorTabs().length.toString() + ' tabs').fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#E8F2FB')
      if (this.editorKind() === TabKind.EDITOR) {
        Text('Ln ' + this.cursorLine.toString() + ', Col ' + this.cursorCol.toString()).fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#FFFFFF')
          .padding({ left: 8, right: 2 })
      }
    }
    .width('100%')
    .height(22)
    .padding({ left: 8, right: 8 })
    .backgroundColor(C_STATUS)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
      this.MenuBar()
      Row() {
        if (!this.guiMode()) {
          this.ActivityBar()
          if (this.showSide()) {
            this.SidePanel()
            this.SideResizer()
          }
        }
        Column() {
          this.EditorTabStrip()
          if (!this.guiMode()) {
            this.Breadcrumbs()
          }
          Column() {
            this.Content()
          }
          .layoutWeight(1)
          .width('100%')
          if (this.consoleOpen && !this.guiMode()) {
            this.PanelResizer()
            this.BottomPanel()
          }
        }
        .layoutWeight(1)
        .height('100%')
      }
      .layoutWeight(1)
      .width('100%')
      .alignItems(VerticalAlign.Top)
      this.StatusBar()
      }
      .width('100%')
      .height('100%')
      .backgroundColor(C_EDITOR)
      .onKeyEvent((e: KeyEvent) => {
        this.handleShortcut(e);
      })
      if (this.menuName.length > 0) {
        Row()
          .position({ x: 0, y: 30 })
          .width('100%')
          .height(this.winH > 30 ? this.winH - 30 : 600)
          .backgroundColor('#01000000')
          .onMouse((e: MouseEvent) => {
            if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
              e.stopPropagation();
              this.closeMenus();
            }
          })
          .onClick(() => {
            this.closeMenus();
          })
        Column() {
          this.MenuItems()
        }
        .width(220)
        .padding({ top: 4, bottom: 4 })
        .backgroundColor('#252526')
        .border({ width: 1, color: '#454545' })
        .borderRadius(6)
        .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
        .position({ x: this.menuPopupX, y: 30 })
        if (this.subName.length > 0) {
          Column() {
            this.SubItems()
          }
          .width(this.subPanelWidth())
          .padding({ top: 4, bottom: 4 })
          .onHover((isHover: boolean) => {
            if (isHover) {
              this.cancelSubHide();
            } else {
              this.scheduleSubHide();
            }
          })
          .backgroundColor('#252526')
          .border({ width: 1, color: '#454545' })
          .borderRadius(6)
          .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
          .position({ x: this.subPanelX(), y: 30 + this.subY })
        }
      }
      if (this.gearMenu) {
        Row()
          .width('100%')
          .height('100%')
          .backgroundColor('#01000000')
          .onMouse((e: MouseEvent) => {
            if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
              e.stopPropagation();
              this.gearMenu = false;
            }
          })
          .onClick(() => {
            this.gearMenu = false;
          })
        Column() {
          this.GearMenuPanel()
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 44, bottom: 28 })
        .hitTestBehavior(HitTestMode.Transparent)
      }
      if (this.tabMenuOpen) {
        Row()
          .width('100%')
          .height('100%')
          .backgroundColor('#01000000')
          .onMouse((e: MouseEvent) => {
            if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
              e.stopPropagation();
              this.closeTabMenu();
            }
          })
          .onClick(() => {
            this.closeTabMenu();
          })
        Column() {
          if (this.tabMenuFile() !== undefined) {
            this.TabMenuRow('copypath', 'Copy Path', () => {
              this.tabCopy('path');
            })
            this.TabMenuRow('copyrel', 'Copy Relative Path', () => {
              this.tabCopy('rel');
            })
            this.TabMenuRow('copyname', 'Copy File Name', () => {
              this.tabCopy('name');
            })
            this.TabMenuRow('copydir', 'Copy Directory', () => {
              this.tabCopy('dir');
            })
            Divider()
              .strokeWidth(1)
              .color('#3F3F46')
              .margin({ top: 4, bottom: 4 })
          }
          this.TabMenuRow('current', 'Close Current', () => {
            this.closeTabsByMenu('current');
          })
          this.TabMenuRow('left', 'Close to the Left', () => {
            this.closeTabsByMenu('left');
          })
          this.TabMenuRow('right', 'Close to the Right', () => {
            this.closeTabsByMenu('right');
          })
          this.TabMenuRow('others', 'Close Others', () => {
            this.closeTabsByMenu('others');
          })
          Divider()
            .strokeWidth(1)
            .color('#3F3F46')
            .margin({ top: 4, bottom: 4 })
          this.TabMenuRow('all', 'Close All', () => {
            this.closeTabsByMenu('all');
          })
        }
        .width(190)
        .padding({ top: 4, bottom: 4 })
        .backgroundColor('#252526')
        .border({ width: 1, color: '#454545' })
        .borderRadius(6)
        .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
        .position({ x: this.tabMenuX, y: this.tabMenuY })
      }
      if (this.quickOpen) {
        Row()
          .width('100%')
          .height('100%')
          .backgroundColor('#01000000')
          .onClick(() => {
            this.closeQuickOpen();
          })
        Row() {
        Column() {
          TextInput({ text: this.quickQuery, placeholder: this.quickPlaceholder() }).fontFamily(this.uiFontFamily)
            .id('quick-input')
            .fontSize(13)
            .fontColor('#E8E8E8')
            .placeholderColor('#8A8A8A')
            .backgroundColor('#00000000')
            .height(40)
            .width('100%')
            .padding({ left: 12, right: 12, top: 0, bottom: 0 })
            .onChange((v: string) => {
              this.quickQuery = v;
              this.refreshQuickResults(v);
            })
            .onSubmit(() => {
              this.pickQuick(this.quickIndex);
            })
            .onKeyEvent((e: KeyEvent) => {
              if (e.type !== KeyType.Down) {
                return;
              }
              if (e.keyCode === KeyCode.KEYCODE_DPAD_DOWN) {
                e.stopPropagation();
                this.moveQuick(1);
              } else if (e.keyCode === KeyCode.KEYCODE_DPAD_UP) {
                e.stopPropagation();
                this.moveQuick(-1);
              } else if (e.keyCode === KeyCode.KEYCODE_ESCAPE) {
                e.stopPropagation();
                this.closeQuickOpen();
              }
            })
          Divider()
            .strokeWidth(1)
            .color('#3F3F46')
          if (this.quickResults.length === 0) {
            Text(this.quickEmptyText()).fontFamily(this.uiFontFamily)
              .fontSize(12)
              .fontColor('#8A8A8A')
              .width('100%')
              .padding({ left: 14, top: 12, bottom: 12 })
          } else {
            List() {
              ForEach(this.quickResults, (q: QuickItem, index: number) => {
                ListItem() {
                  Row() {
                    Text(q.title).fontFamily(this.uiFontFamily)
                      .fontSize(12)
                      .fontColor(index === this.quickIndex ? '#FFFFFF' : '#D0D0D0')
                      .maxLines(1)
                    Text(q.subtitle).fontFamily(this.uiFontFamily)
                      .fontSize(11)
                      .fontColor(index === this.quickIndex ? '#D8E4EE' : '#808080')
                      .layoutWeight(1)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .margin({ left: 10 })
                    if (q.detail.length > 0) {
                      Text(q.detail).fontFamily(this.uiFontFamily)
                        .fontSize(11)
                        .fontColor(index === this.quickIndex ? '#D8E4EE' : '#808080')
                        .maxLines(1)
                        .margin({ left: 10 })
                    }
                  }
                  .width('100%')
                  .height(28)
                  .padding({ left: 12, right: 12 })
                  .backgroundColor(index === this.quickIndex ? '#094771' : '#00000000')
                  .onClick(() => {
                    this.pickQuick(index);
                  })
                }
              }, (q: QuickItem, index: number) => q.kind + ':' + q.path + ':' + q.command
                + ':' + q.title + ':' + index.toString())
            }
            .width('100%')
            .height(300)
            .scrollBar(BarState.Auto)
          }
        }
        .width(this.quickWidth())
        .backgroundColor('#252526')
        .border({ width: 1, color: '#454545' })
        .borderRadius(6)
        .shadow({ radius: 18, color: '#90000000', offsetX: 0, offsetY: 6 })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .position({ x: 0, y: 44 })
        .hitTestBehavior(HitTestMode.Transparent)
      }
      if (this.promptOpen) {
        Column() {
          Column() {
            Text(this.promptTitle).fontFamily(this.uiFontFamily)
              .fontSize(14)
              .fontColor('#E8E8E8')
              .width('100%')
              .margin({ bottom: 10 })
            TextInput({ text: this.promptValue, placeholder: 'file name or path' }).fontFamily(this.uiFontFamily)
              .id('prompt-input')
              .fontSize(13)
              .fontColor('#E0E0E0')
              .placeholderColor('#7A7A7A')
              .backgroundColor('#3C3C3C')
              .height(34)
              .width('100%')
              .onChange((v: string) => {
                this.promptValue = v;
              })
              .onSubmit(() => {
                this.submitPrompt();
              })
            Row() {
              Blank()
              Button('Cancel').fontFamily(this.uiFontFamily)
                .fontSize(12)
                .fontColor('#D0D0D0')
                .backgroundColor('#3C3C3C')
                .height(30)
                .margin({ right: 8 })
                .onClick(() => {
                  this.promptOpen = false;
                })
              Button('OK').fontFamily(this.uiFontFamily)
                .fontSize(12)
                .fontColor('#FFFFFF')
                .backgroundColor('#0E639C')
                .height(30)
                .onClick(() => {
                  this.submitPrompt();
                })
            }
            .width('100%')
            .margin({ top: 12 })
          }
          .width(430)
          .padding(16)
          .backgroundColor('#2D2D30')
          .border({ width: 1, color: '#454545' })
          .borderRadius(8)
          .shadow({ radius: 18, color: '#90000000', offsetX: 0, offsetY: 6 })
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
  }
}
