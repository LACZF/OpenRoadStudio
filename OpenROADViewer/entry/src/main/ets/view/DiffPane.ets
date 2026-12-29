import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { GitApi } from '../common/GitProtocol';
import { encodeUtf8 } from '../common/HostProtocol';
import { LocalError, LocalRead, joinPath, listDir, LocalEntry, pathKind, readFile, writeFile } from '../common/LocalFs';
import { EntryKind } from '../common/HostProtocol';

const TAG: string = 'ORStudio';
const MAX_SIDE: number = 2 * 1024 * 1024;

function decode(bytes: Uint8Array): string {
  if (bytes.byteLength === 0) {
    return '';
  }
  const dec: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  return dec.decodeToString(bytes);
}

function modeFor(path: string): string {
  const dot: number = path.lastIndexOf('.');
  const ext: string = dot >= 0 ? path.substring(dot + 1).toLowerCase() : '';
  switch (ext) {
    case 'c': case 'h': case 'cc': case 'cpp': case 'cxx': case 'hpp':
      return 'text/x-c++src';
    case 'js': case 'ts': case 'json':
      return 'text/javascript';
    case 'py':
      return 'text/x-python';
    case 'tcl':
      return 'text/x-tcl';
    case 'v': case 'sv': case 'svh':
      return 'text/x-verilog';
    case 'sh': case 'bash': case 'zsh':
      return 'text/x-sh';
    case 'yaml': case 'yml':
      return 'text/x-yaml';
    case 'xml': case 'html': case 'htm':
      return 'text/html';
    case 'md': case 'markdown':
      return 'text/x-markdown';
    default:
      return 'text/plain';
  }
}

class DiffSides {
  left: string = '';
  right: string = '';
  leftLabel: string = '';
  rightLabel: string = '';
  canEditRight: boolean = false;
}

class DiffBridge {
  ready: () => void = () => {};
  sync: (text: string, changedRight: boolean) => void
    = (text: string, changedRight: boolean) => {};
  stats: (total: number, index: number) => void
    = (total: number, index: number) => {};

  onReady(): void {
    this.ready();
  }

  onSync(text: string, changedRight: boolean): void {
    this.sync(text, changedRight);
  }

  onStats(total: number, index: number): void {
    this.stats(total, index);
  }
}

@Component
export struct DiffPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @StorageLink('saveTick') @Watch('onSaveTick') saveTick: number = 0;
  @StorageLink('diffActionTick') @Watch('onDiffAction') diffActionTick: number = 0;
  @Prop @Watch('onChanged') repo: string = '';
  @Prop @Watch('onChanged') commit: string = '';
  @Prop @Watch('onChanged') file: string = '';
  @Prop title: string = 'Diff';
  onSaved: (path: string) => void = (path: string) => {};
  onDirty: (dirty: boolean) => void = (dirty: boolean) => {};

  @State sidesReady: boolean = false;
  @State webReady: boolean = false;
  @State problem: string = '';
  @State state: string = '';
  @State savedHint: string = '';
  @State dirty: boolean = false;
  @State editable: boolean = false;
  @State changeCount: number = 0;
  @State changeIndex: number = 0;

  private leftText: string = '';
  private rightText: string = '';
  private fileMode: string = 'text/plain';
  private gen: number = 0;
  private hintTimer: number = -1;
  private bridge: DiffBridge = new DiffBridge();
  private controller: webview.WebviewController = new webview.WebviewController();

  aboutToAppear(): void {
    this.bridge.ready = () => {
      this.webReady = true;
    };
    this.bridge.sync = (text: string, changedRight: boolean) => {
      this.handleSync(text, changedRight);
    };
    this.bridge.stats = (total: number, index: number) => {
      this.changeCount = total;
      this.changeIndex = index;
      AppStorage.setOrCreate('diffStats', total > 0 ? (index + 1).toString() + '/' + total.toString() : '');
    };
    this.load();
  }

  aboutToDisappear(): void {
    if (this.hintTimer >= 0) {
      clearTimeout(this.hintTimer);
      this.hintTimer = -1;
    }
    AppStorage.setOrCreate('diffStats', '');
  }

  onChanged(): void {
    this.load();
  }

  private clearDirty(): void {
    if (this.dirty) {
      this.dirty = false;
      this.onDirty(false);
    }
  }

  private setDirty(dirty: boolean): void {
    if (this.dirty !== dirty) {
      this.dirty = dirty;
      this.onDirty(dirty);
    }
  }

  private readWorking(): string {
    try {
      const r: LocalRead = readFile(joinPath(this.repo, this.file), MAX_SIDE);
      return decode(r.data);
    } catch (e) {
      return '';
    }
  }

  private directoryListing(fullPath: string): string {
    const lines: string[] = [];
    try {
      const entries: LocalEntry[] = listDir(fullPath);
      for (const e of entries) {
        if (e.name === '.git') {
          continue;
        }
        lines.push(e.name + (e.kind === EntryKind.DIR ? '/' : ''));
        if (lines.length >= 2000) {
          break;
        }
      }
    } catch (e) {
      // no listing
    }
    lines.sort();
    return lines.join('\n');
  }

  private async resolveSides(): Promise<DiffSides> {
    const s: DiffSides = new DiffSides();
    if (this.commit === GitApi.INDEX) {
      s.leftLabel = 'HEAD';
      s.rightLabel = 'Index';
      s.canEditRight = false;
      s.left = await GitApi.showFile(this.repo, 'HEAD', this.file);
      s.right = await GitApi.showIndexFile(this.repo, this.file);
      if (s.right.length === 0) {
        s.right = this.readWorking();
      }
      if (s.left.length === 0) {
        s.leftLabel = 'Empty';
      }
    } else if (this.commit === GitApi.WORKTREE) {
      s.leftLabel = 'Index';
      s.rightLabel = 'Working Tree';
      s.canEditRight = true;
      s.left = await GitApi.showIndexFile(this.repo, this.file);
      if (s.left.length === 0) {
        s.left = await GitApi.showFile(this.repo, 'HEAD', this.file);
      }
      s.right = this.readWorking();
      if (s.left.length === 0) {
        s.leftLabel = 'Empty';
      }
    } else if (this.commit === GitApi.UNTRACKED) {
      s.leftLabel = 'Empty';
      s.rightLabel = 'Working Tree';
      const fullPath: string = joinPath(this.repo, this.file);
      const kind: number = pathKind(fullPath);
      if (kind === EntryKind.DIR || this.file.endsWith('/')) {
        // An untracked nested repository is reported by git as a directory
        // entry.  Show its contents instead of an empty "No changes" diff.
        s.canEditRight = false;
        s.left = '';
        s.right = this.directoryListing(fullPath);
      } else {
        s.canEditRight = true;
        s.left = '';
        s.right = this.readWorking();
      }
    } else {
      const parent: string = await GitApi.parentOf(this.repo, this.commit);
      s.leftLabel = parent.length > 0 ? parent.substring(0, 8) : 'Empty';
      s.rightLabel = this.commit.substring(0, 8);
      s.canEditRight = false;
      s.left = parent.length > 0 ? await GitApi.showFile(this.repo, parent, this.file) : '';
      s.right = await GitApi.showFile(this.repo, this.commit, this.file);
      if (s.left.length === 0) {
        s.leftLabel = 'Empty';
      }
      if (s.right.length === 0 && parent.length === 0) {
        s.right = this.readWorking();
      }
    }
    return s;
  }

  private load(): void {
    const gen: number = this.gen + 1;
    this.gen = gen;
    this.sidesReady = false;
    this.problem = '';
    this.state = 'loading diff...';
    this.savedHint = '';
    AppStorage.setOrCreate('diffStats', '');
    this.clearDirty();
    this.changeCount = 0;
    this.changeIndex = 0;
    if (this.repo.length === 0 || this.commit.length === 0 || this.file.length === 0) {
      this.state = '';
      this.problem = 'no diff to show';
      return;
    }
    this.resolveSides().then((sides: DiffSides) => {
      if (gen !== this.gen) {
        return;
      }
      this.leftText = sides.left;
      this.rightText = sides.right;
      this.editable = sides.canEditRight;
      this.fileMode = modeFor(this.file);
      this.sidesReady = true;
      this.state = '';
      this.pushDiff();
    }).catch((e: Object) => {
      if (gen !== this.gen) {
        return;
      }
      const err: Error = e as Error;
      this.state = '';
      this.problem = err.message;
    });
  }

  private pushDiff(): void {
    if (!this.webReady || !this.sidesReady) {
      return;
    }
    this.clearDirty();
    const script: string = 'setDiff('
      + JSON.stringify(this.leftText) + ','
      + JSON.stringify(this.rightText) + ','
      + JSON.stringify(this.fileMode) + ','
      + JSON.stringify('') + ','
      + JSON.stringify('') + ','
      + JSON.stringify(this.file) + ','
      + (this.editable ? 'true' : 'false') + ')';
    try {
      this.controller.runJavaScript(script, (err: BusinessError, result: string) => {
        if (err !== undefined) {
          hilog.warn(0x0000, TAG, 'diff setDiff failed');
        }
      });
    } catch (e) {
      hilog.warn(0x0000, TAG, 'diff setDiff failed');
    }
  }

  private handleSync(text: string, changedRight: boolean): void {
    if (!changedRight) {
      return;
    }
    this.rightText = text;
    if (this.editable) {
      this.setDirty(true);
    }
  }

  private showHint(text: string): void {
    this.savedHint = text;
    if (this.hintTimer >= 0) {
      clearTimeout(this.hintTimer);
    }
    this.hintTimer = setTimeout(() => {
      this.savedHint = '';
      this.hintTimer = -1;
    }, 1600);
  }

  private saveDirty(): boolean {
    if (!this.editable) {
      return true;
    }
    try {
      writeFile(joinPath(this.repo, this.file), 0, encodeUtf8(this.rightText));
      this.clearDirty();
      this.showHint('Saved');
      this.onSaved(this.file);
      return true;
    } catch (e) {
      const err: LocalError = e as LocalError;
      this.problem = 'save failed: ' + err.message;
      return false;
    }
  }

  private onSaveTick(): void {
    if (!this.sidesReady || this.problem.length > 0) {
      return;
    }
    if (this.editable && this.dirty) {
      this.saveDirty();
    }
  }

  private reloadAfterGit(): void {
    this.load();
  }

  private stageCurrent(): void {
    if (!this.saveDirty()) {
      return;
    }
    GitApi.stage(this.repo, this.file).then(() => {
      this.showHint('Staged');
      this.onSaved(this.file);
      this.reloadAfterGit();
    }).catch((e: Object) => {
      const err: Error = e as Error;
      this.problem = err.message.length > 0 ? err.message : 'stage failed';
    });
  }

  private unstageCurrent(): void {
    GitApi.unstage(this.repo, this.file).then(() => {
      this.showHint('Unstaged');
      this.onSaved(this.file);
      this.reloadAfterGit();
    }).catch((e: Object) => {
      const err: Error = e as Error;
      this.problem = err.message.length > 0 ? err.message : 'unstage failed';
    });
  }

  private discardCurrent(): void {
    AlertDialog.show({
      title: this.commit === GitApi.UNTRACKED ? 'Delete File' : 'Discard Changes',
      message: this.commit === GitApi.UNTRACKED
        ? "Are you sure you want to delete '" + this.file + "'?"
        : "Are you sure you want to discard changes in '" + this.file + "'?",
      primaryButton: {
        value: this.commit === GitApi.UNTRACKED ? 'Delete' : 'Discard Changes',
        action: () => {
          GitApi.discard(this.repo, this.file, this.commit === GitApi.UNTRACKED).then(() => {
            this.showHint('Discarded');
            this.onSaved(this.file);
            this.reloadAfterGit();
          }).catch((e: Object) => {
            const err: Error = e as Error;
            this.problem = err.message.length > 0 ? err.message : 'discard failed';
          });
        }
      },
      secondaryButton: {
        value: 'Cancel',
        action: () => {}
      }
    });
  }

  private runJs(script: string): void {
    if (!this.webReady) {
      return;
    }
    try {
      this.controller.runJavaScript(script).catch(() => {});
    } catch (e) {
      hilog.warn(0x0000, TAG, 'diff script failed');
    }
  }

  private onDiffAction(): void {
    const action: string | undefined = AppStorage.get<string>('diffAction');
    if (action === undefined || action.length === 0) {
      return;
    }
    if (action === 'save') {
      if (this.sidesReady && this.problem.length === 0) {
        this.saveDirty();
      }
    } else if (action === 'prev') {
      this.runJs('diffNav(-1)');
    } else if (action === 'next') {
      this.runJs('diffNav(1)');
    } else if (action === 'stage') {
      if (this.commit === GitApi.WORKTREE || this.commit === GitApi.UNTRACKED) {
        this.stageCurrent();
      }
    } else if (action === 'unstage') {
      if (this.commit === GitApi.INDEX) {
        this.unstageCurrent();
      }
    } else if (action === 'discard') {
      if (this.commit === GitApi.WORKTREE || this.commit === GitApi.UNTRACKED) {
        this.discardCurrent();
      }
    }
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Web({ src: $rawfile('editor/diff.html'), controller: this.controller })
        .javaScriptProxy({
          object: this.bridge,
          name: 'orfsDiff',
          methodList: ['onReady', 'onSync', 'onStats'],
          controller: this.controller
        })
        .width('100%')
        .height('100%')
        .backgroundColor('#1E1E1E')
        .onPageEnd(() => {
          this.webReady = true;
          this.pushDiff();
        })

      if (this.problem.length > 0) {
        Column() {
          Text(this.problem).fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#FF8080')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#1E1E1E')
      } else if (!this.sidesReady && this.state.length > 0) {
        Column() {
          Text(this.state).fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#909090')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#1E1E1E')
      }

      if (this.savedHint.length > 0) {
        Text(this.savedHint).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#FFFFFF')
          .backgroundColor('#0E639C')
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(3)
          .margin({ right: 14, bottom: 14 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#1E1E1E')
  }
}
