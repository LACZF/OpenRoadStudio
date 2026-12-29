import { hilog } from '@kit.PerformanceAnalysisKit';
import orpty from 'liborpty.so';
import { FrameServer, LinkListener } from '../common/FrameServer';
import { HostClient, PtyOpened } from '../common/HostClient';
import { sandboxHome } from '../common/LocalFs';
import { ensureTermAssets } from '../common/TermAssets';
import { ensureRuntime, orfsRuntimeRoot } from '../common/OrfsAssets';
import { TerminalModel } from '../common/TerminalModel';
import { TabItem, TabKind } from './TabItem';
import { TermSession } from './TermSession';

const TAG: string = 'ORStudio';
const FIRST_SESSION_PORT: number = 46010;
const LAST_SESSION_PORT: number = 46999;

// The tab set and everything that outlives a tab's widgets: listening ports,
// PTYs and their buffers.  The page owns the @State copy of the tab list; this
// keeps the networking and says "something changed" through onChanged.
export class SessionManager {
  private static shared: SessionManager | undefined = undefined;

  host: HostClient = HostClient.instance();
  tabs: TabItem[] = [];
  activeId: string = '';

  onChanged: () => void = () => {};
  onHost: (up: boolean) => void = () => {};
  // A GUI connection is shown in its own window, not as a workbench tab.
  onGuiWindow: (port: number) => void = (port: number) => {};
  onPtyNotice: (tabId: string, note: string) => void = () => {};

  private servers: Map<number, FrameServer> = new Map<number, FrameServer>();
  private guiTabByPort: Map<number, string> = new Map<number, string>();
  private usedPorts: Set<number> = new Set<number>();
  private chanTab: Map<number, string> = new Map<number, string>();
  private terms: Map<string, TermSession> = new Map<string, TermSession>();
  private dataHandlers: Map<number, (chan: number, data: Uint8Array) => void>
      = new Map<number, (chan: number, data: Uint8Array) => void>();
  private exitHandlers: Map<number, (chan: number, code: number) => void>
      = new Map<number, (chan: number, code: number) => void>();
  private guiWindows: Set<number> = new Set<number>();
  private localHandles: Map<number, number> = new Map<number, number>();
  private pollTimer: number = -1;
  private tabSeq: number = 1;
  private chanSeq: number = 1;
  private started: boolean = false;

  // Exactly one window may own a GUI port.  A second ability for the same
  // port would otherwise overlay the first one, which looks like duplicated
  // docks in the GUI.
  claimGuiWindow(port: number): boolean {
    if (this.guiWindows.has(port)) {
      return false;
    }
    this.guiWindows.add(port);
    return true;
  }

  releaseGuiWindow(port: number): void {
    this.guiWindows.delete(port);
  }

  static instance(): SessionManager {
    if (SessionManager.shared === undefined) {
      SessionManager.shared = new SessionManager();
    }
    return SessionManager.shared;
  }

  start(hostPort: number): void {
    if (this.started) {
      return;
    }
    this.started = true;
    this.host.onState = (up: boolean) => {
      this.onHost(up);
    };
    this.host.onPtyData = (chan: number, data: Uint8Array) => {
      const h: ((chan: number, data: Uint8Array) => void) | undefined =
        this.dataHandlers.get(chan);
      if (h !== undefined) {
        h(chan, data);
      }
    };
    this.host.onPtyExit = (chan: number, code: number) => {
      this.handlePtyExit(chan, code);
    };
    this.host.start(hostPort);
  }

  private handlePtyExit(chan: number, code: number): void {
    const tabId: string | undefined = this.chanTab.get(chan);
    const h: ((chan: number, code: number) => void) | undefined =
      this.exitHandlers.get(chan);
    if (h !== undefined) {
      h(chan, code);
    }
    this.chanTab.delete(chan);
    if (tabId !== undefined) {
      const t: TabItem | undefined = this.byId(tabId);
      if (t !== undefined) {
        t.connected = false;
        t.note = 'exited ' + code.toString();
      }
      this.onChanged();
    }
  }

  private startLocalPoll(): void {
    if (this.pollTimer >= 0) {
      return;
    }
    this.pollTimer = setInterval(() => {
      this.pollLocal();
    }, 16);
  }

  private stopLocalPoll(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private pollLocal(): void {
    if (this.localHandles.size === 0) {
      this.stopLocalPoll();
      return;
    }
    const entries: number[] = [];
    this.localHandles.forEach((handle: number, chan: number) => {
      entries.push(chan);
    });
    for (const chan of entries) {
      const handle: number | undefined = this.localHandles.get(chan);
      if (handle === undefined) {
        continue;
      }
      try {
        let buf: ArrayBuffer | null = orpty.read(handle);
        let rounds: number = 0;
        while (buf !== null && buf.byteLength > 0 && rounds < 16) {
          rounds += 1;
          const h: ((chan: number, data: Uint8Array) => void) | undefined =
            this.dataHandlers.get(chan);
          if (h !== undefined) {
            h(chan, new Uint8Array(buf));
          }
          buf = orpty.read(handle);
        }
        const code: number = orpty.exited(handle);
        if (code >= 0) {
          this.localHandles.delete(chan);
          orpty.close(handle);
          this.handlePtyExit(chan, code);
        }
      } catch (e) {
        hilog.warn(0x0000, TAG, 'local shell poll failed chan=%{public}d', chan);
        this.localHandles.delete(chan);
        orpty.close(handle);
        this.handlePtyExit(chan, -1);
      }
    }
    if (this.localHandles.size === 0) {
      this.stopLocalPoll();
    }
  }

  isHostUp(): boolean {
    return this.host.isUp();
  }

  byId(id: string): TabItem | undefined {
    for (const t of this.tabs) {
      if (t.id === id) {
        return t;
      }
    }
    return undefined;
  }

  active(): TabItem | undefined {
    return this.byId(this.activeId);
  }

  tabByPort(port: number): TabItem | undefined {
    const id: string | undefined = this.guiTabByPort.get(port);
    if (id === undefined) {
      return undefined;
    }
    return this.byId(id);
  }

  private newTab(kind: string, title: string, path: string): TabItem {
    const id: string = 't' + this.tabSeq.toString();
    this.tabSeq = this.tabSeq + 1;
    const t: TabItem = new TabItem(id, kind, title);
    t.path = path;
    this.tabs.push(t);
    return t;
  }

  activate(id: string): void {
    this.activeId = id;
    this.onChanged();
  }

  serverFor(port: number): FrameServer {
    let srv: FrameServer | undefined = this.servers.get(port);
    if (srv === undefined) {
      srv = new FrameServer(port);
      srv.addLinkListener(() => {
        this.onGuiLink(port, true);
      }, () => {
        this.onGuiLink(port, false);
      });
      this.servers.set(port, srv);
    }
    return srv;
  }

  private onGuiLink(port: number, up: boolean): void {
    hilog.info(0x0000, TAG, 'gui link port %{public}d up=%{public}s', port, up.toString());
    if (!up) {
      return;
    }
    // The GUI lives in a dedicated window that contains only the OpenROAD
    // frame; the workbench keeps its editor window.
    this.onGuiWindow(port);
  }

  // The GUI window closed: tell the plugin and keep the port listening for the
  // next `openroad -gui`.
  closeGuiPort(port: number): void {
    const srv: FrameServer | undefined = this.servers.get(port);
    if (srv !== undefined) {
      srv.sendClose();
      srv.close();
      this.servers.delete(port);
    }
    if (port > 0 && this.usedPorts.has(port)) {
      this.serverFor(port).start().catch((e: Object) => {
        hilog.warn(0x0000, TAG, 'rearm gui port %{public}d failed', port);
      });
    }
  }

  // Listen on the launch port without creating a tab.  The workbench opens on
  // an editor; a GUI tab appears only when openroad actually connects, which
  // the port's link listener turns into a tab.
  listenGui(port: number): void {
    if (port <= 0) {
      return;
    }
    this.usedPorts.add(port);
    const srv: FrameServer = this.serverFor(port);
    srv.start().then(() => {
      hilog.info(0x0000, TAG, 'listening for openroad on %{public}d', port);
    }).catch((e: Object) => {
      hilog.warn(0x0000, TAG, 'gui listen %{public}d failed', port);
    });
  }

  // A terminal gets a port of its own so `openroad -gui` typed in it lands in
  // a new tab instead of reusing the launch session.
  async allocateViewerPort(): Promise<number> {
    return this.reservePort();
  }

  private reservePort(): number {
    for (let p: number = FIRST_SESSION_PORT; p <= LAST_SESSION_PORT; p++) {
      if (this.usedPorts.has(p)) {
        continue;
      }
      this.usedPorts.add(p);
      const srv: FrameServer = this.serverFor(p);
      srv.start().catch((e: Object) => {
        hilog.warn(0x0000, TAG, 'session port %{public}d listen failed', p);
      });
      return p;
    }
    throw new Error('no free viewer port');
  }

  // A terminal gets its own viewer port, so `openroad -gui` typed in it lands
  // in a new tab instead of taking over someone else's session.
  //
  // The session (and therefore the tab's screen model) exists before the tab
  // is shown: the pane asks for it in aboutToAppear, which runs as soon as the
  // tab is activated.
  async newTerminal(cwd: string, home: string, type: string = 'zsh',
                    titleOverride: string = '', command: string = ''): Promise<TabItem> {
    const title: string = titleOverride.length > 0 ? titleOverride : 'Terminal';
    const tab: TabItem = this.newTab(TabKind.TERM, title, cwd);
    const chan: number = this.chanSeq;
    this.chanSeq = this.chanSeq + 1;
    const sess: TermSession = new TermSession();
    sess.tabId = tab.id;
    sess.chan = chan;
    sess.cols = 120;
    sess.rows = 40;
    sess.model = TerminalModel.create(120, 40, 1000);
    tab.chan = chan;
    this.chanTab.set(chan, tab.id);
    this.terms.set(tab.id, sess);
    let fed: number = 0;
    this.registerTerminal(chan, (c: number, data: Uint8Array) => {
      sess.feed(data);
      if (fed < 4) {
        fed += 1;
        hilog.info(0x0000, TAG, 'pty %{public}d data %{public}d bytes', chan, data.byteLength);
      }
    }, (c: number, code: number) => {
      sess.note = 'exited ' + code.toString();
      sess.onUpdate();
    });
    this.activeId = tab.id;
    this.onChanged();

    let port: number = 0;
    try {
      port = this.reservePort();
    } catch (e) {
      tab.note = 'no free port';
      this.onChanged();
      return tab;
    }
    tab.port = port;
    let binRoot: string = '';
    try {
      binRoot = await ensureTermAssets();
    } catch (e) {
      tab.note = 'terminal runtime unpack failed';
      this.onChanged();
      return tab;
    }
    const homeDir: string = home.length > 0 ? home : sandboxHome();
    if (type === 'daemon') {
      const env: string = 'HOME=' + homeDir + '\n'
        + 'TERM=xterm-256color\nCOLORTERM=truecolor\nLANG=C.UTF-8\n'
        + 'OPENROAD_VIEWER_PORT=' + port.toString() + '\n'
        + 'OPENROAD_USE_VIEWER=1\n';
      try {
        const opened: PtyOpened = await this.host.ptyOpen(chan, 120, 40, cwd, env, []);
        if (!opened.ok) {
          tab.note = 'daemon shell failed (errno ' + opened.err.toString() + ')';
        } else {
          tab.connected = true;
        }
      } catch (e) {
        tab.note = 'daemon not running';
      }
    } else {
      try {
        const runtimeRoot: string = orfsRuntimeRoot();
        // The shell does not need the extracted runtime to show a prompt;
        // only openroad/flow commands do.  Keep extraction in the background
        // so opening a terminal is immediate.
        ensureRuntime().catch(() => false);
        const handle: number = orpty.open(120, 40, cwd, homeDir, port, binRoot, command, runtimeRoot);
        if (handle < 0) {
          tab.note = 'shell failed';
        } else {
          this.localHandles.set(chan, handle);
          tab.connected = true;
          this.startLocalPoll();
        }
      } catch (e) {
        tab.note = 'shell failed';
      }
    }
    hilog.info(0x0000, TAG, 'terminal %{public}s chan %{public}d port %{public}d model=%{public}s',
      tab.id, chan, port, sess.model.ok().toString());
    this.onChanged();
    return tab;
  }

  termFor(tabId: string): TermSession | undefined {
    return this.terms.get(tabId);
  }

  writeTerminal(chan: number, data: Uint8Array): void {
    const handle: number | undefined = this.localHandles.get(chan);
    if (handle !== undefined) {
      if (data.byteLength === 0) {
        return;
      }
      const buf: ArrayBuffer = new ArrayBuffer(data.byteLength);
      new Uint8Array(buf).set(data);
      orpty.write(handle, buf);
      return;
    }
    this.host.ptyData(chan, data);
  }

  resizeTerminal(chan: number, cols: number, rows: number): void {
    const handle: number | undefined = this.localHandles.get(chan);
    if (handle !== undefined) {
      orpty.resize(handle, cols, rows);
      return;
    }
    this.host.ptyResize(chan, cols, rows);
  }

  closeTerminal(chan: number): void {
    const handle: number | undefined = this.localHandles.get(chan);
    if (handle !== undefined) {
      this.localHandles.delete(chan);
      orpty.close(handle);
      if (this.localHandles.size === 0) {
        this.stopLocalPoll();
      }
      return;
    }
    this.host.ptyClose(chan);
  }

  registerTerminal(chan: number,
                   onData: (chan: number, data: Uint8Array) => void,
                   onExit: (chan: number, code: number) => void): void {
    this.dataHandlers.set(chan, onData);
    this.exitHandlers.set(chan, onExit);
  }

  unregisterTerminal(chan: number): void {
    this.dataHandlers.delete(chan);
    this.exitHandlers.delete(chan);
  }

  openSettings(): TabItem {
    for (const t of this.tabs) {
      if (t.kind === TabKind.SETTINGS) {
        this.activeId = t.id;
        this.onChanged();
        return t;
      }
    }
    const tab: TabItem = this.newTab(TabKind.SETTINGS, 'Settings', '');
    this.activeId = tab.id;
    this.onChanged();
    return tab;
  }

  openShortcuts(): TabItem {
    for (const t of this.tabs) {
      if (t.kind === TabKind.SHORTCUTS) {
        this.activeId = t.id;
        this.onChanged();
        return t;
      }
    }
    const tab: TabItem = this.newTab(TabKind.SHORTCUTS, 'Keyboard Shortcuts', '');
    this.activeId = tab.id;
    this.onChanged();
    return tab;
  }

  openSchematic(root: string, title: string, moduleName: string = '',
                sourceFile: string = ''): TabItem {
    for (const t of this.tabs) {
      if (t.kind === TabKind.SCHEMATIC && t.path === root) {
        t.moduleName = moduleName;
        t.file = sourceFile;
        if (title.length > 0) {
          t.title = title;
        }
        this.activeId = t.id;
        this.onChanged();
        return t;
      }
    }
    const tab: TabItem = this.newTab(TabKind.SCHEMATIC,
      title.length > 0 ? title : 'Schematic', root);
    tab.moduleName = moduleName;
    tab.file = sourceFile;
    this.activeId = tab.id;
    this.onChanged();
    return tab;
  }

  openHelp(title: string, path: string): TabItem {
    for (const t of this.tabs) {
      if (t.kind === TabKind.HELP && t.path === path) {
        this.activeId = t.id;
        this.onChanged();
        return t;
      }
    }
    const tab: TabItem = this.newTab(TabKind.HELP, title.length > 0 ? title : 'Help', path);
    this.activeId = tab.id;
    this.onChanged();
    return tab;
  }

  openFile(path: string): TabItem {
    for (const t of this.tabs) {
      if (t.kind === TabKind.EDITOR && t.path === path) {
        this.activeId = t.id;
        this.onChanged();
        return t;
      }
    }
    const name: string = path.substring(path.lastIndexOf('/') + 1);
    const tab: TabItem = this.newTab(TabKind.EDITOR, name.length > 0 ? name : path, path);
    this.activeId = tab.id;
    this.onChanged();
    return tab;
  }

  openRepo(path: string): TabItem {
    for (const t of this.tabs) {
      if (t.kind === TabKind.GIT && t.path === path) {
        this.activeId = t.id;
        this.onChanged();
        return t;
      }
    }
    const name: string = path.substring(path.lastIndexOf('/') + 1);
    const tab: TabItem = this.newTab(TabKind.GIT,
      'Git ' + (name.length > 0 ? name : path), path);
    this.activeId = tab.id;
    this.onChanged();
    return tab;
  }

  // A diff is a view of one file in one commit, opened from the Git tab.
  openDiff(repo: string, commit: string, file: string): TabItem {
    for (const t of this.tabs) {
      if (t.kind === TabKind.DIFF && t.path === repo && t.commit === commit
          && t.file === file) {
        this.activeId = t.id;
        this.onChanged();
        return t;
      }
    }
    const name: string = file.substring(file.lastIndexOf('/') + 1);
    const short: string = commit.substring(0, 8);
    let title: string = name + ' (' + short + ')';
    if (commit === '__index') {
      title = name + ' (Index)';
    } else if (commit === '__worktree') {
      title = name + ' (Working Tree)';
    } else if (commit === '__untracked') {
      title = name + ' (Working Tree)';
    }
    const tab: TabItem = this.newTab(TabKind.DIFF, title, repo);
    tab.commit = commit;
    tab.file = file;
    this.activeId = tab.id;
    this.onChanged();
    return tab;
  }

  changeFilePath(tabId: string, newPath: string): void {
    const t: TabItem | undefined = this.byId(tabId);
    if (t === undefined) {
      return;
    }
    t.path = newPath;
    const slash: number = newPath.lastIndexOf('/');
    const name: string = slash >= 0 ? newPath.substring(slash + 1) : newPath;
    t.title = name.length > 0 ? name : newPath;
    t.dirty = false;
    this.onChanged();
  }

  setDirty(tabId: string, dirty: boolean): void {
    const t: TabItem | undefined = this.byId(tabId);
    if (t !== undefined) {
      t.dirty = dirty;
    }
  }

  closeTab(id: string): void {
    const tab: TabItem | undefined = this.byId(id);
    if (tab === undefined) {
      return;
    }
    if (tab.kind === TabKind.TERM) {
      this.closeTerminal(tab.chan);
      this.unregisterTerminal(tab.chan);
      this.chanTab.delete(tab.chan);
      const sess: TermSession | undefined = this.terms.get(id);
      if (sess !== undefined) {
        sess.model.close();
        this.terms.delete(id);
      }
      this.datasetPortIdle(tab.port);
    } else if (tab.kind === TabKind.GUI) {
      const srv: FrameServer | undefined = this.servers.get(tab.port);
      if (srv !== undefined) {
        srv.sendClose();
        srv.close();
        this.servers.delete(tab.port);
      }
      this.guiTabByPort.delete(tab.port);
      this.rearmPort(tab.port);
    }
    const kept: TabItem[] = [];
    for (const t of this.tabs) {
      if (t.id !== id) {
        kept.push(t);
      }
    }
    this.tabs = kept;
    if (this.activeId === id) {
      this.activeId = kept.length > 0 ? kept[kept.length - 1].id : '';
    }
    this.onChanged();
  }

  // A terminal may still hold the port after its GUI tab is closed; keep
  // listening so the next `openroad -gui` in that terminal gets a tab again.
  private rearmPort(port: number): void {
    if (port === 0) {
      return;
    }
    let stillUsed: boolean = false;
    for (const t of this.tabs) {
      if (t.kind === TabKind.TERM && t.port === port) {
        stillUsed = true;
      }
    }
    if (!stillUsed) {
      this.usedPorts.delete(port);
      return;
    }
    const srv: FrameServer = this.serverFor(port);
    srv.start().then(() => {}).catch((e: Object) => {
      hilog.warn(0x0000, TAG, 'rearm port %{public}d failed', port);
    });
  }

  private datasetPortIdle(port: number): void {
    if (port === 0) {
      return;
    }
    if (this.guiTabByPort.has(port)) {
      return;
    }
    const srv: FrameServer | undefined = this.servers.get(port);
    if (srv !== undefined) {
      srv.close();
      this.servers.delete(port);
    }
    this.usedPorts.delete(port);
  }

  disposeAll(): void {
    for (const t of this.tabs) {
      if (t.kind === TabKind.GUI) {
        const srv: FrameServer | undefined = this.servers.get(t.port);
        if (srv !== undefined) {
          srv.sendClose();
          srv.close();
        }
      } else if (t.kind === TabKind.TERM) {
        this.closeTerminal(t.chan);
      }
    }
    for (const s of this.terms.values()) {
      s.model.close();
    }
    this.terms.clear();
    this.servers.clear();
    this.usedPorts.clear();
    // The tab list goes with them: a page that is created again must not show
    // tabs whose shell and port were just closed.
    this.tabs = [];
    this.activeId = '';
    this.guiTabByPort.clear();
    this.chanTab.clear();
  }
}
