import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { GitApi } from '../common/GitProtocol';
import { encodeUtf8 } from '../common/HostProtocol';
import { LocalError, LocalRead, joinPath, readFile, writeFile } from '../common/LocalFs';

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
  canWriteRight: boolean = false;
}

class DiffBridge {
  ready: () => void = () => {};
  sync: (text: string, changedRight: boolean) => void
    = (text: string, changedRight: boolean) => {};

  onReady(): void {
    this.ready();
  }

  onSync(text: string, changedRight: boolean): void {
    this.sync(text, changedRight);
  }
}

// Side-by-side file comparison.  The two versions are rendered in one aligned
// scroll area so rows and line numbers line up, and each difference block has
// arrow buttons that copy that block to the other side.
@Component
export struct DiffPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop @Watch('onChanged') repo: string = '';
  @Prop @Watch('onChanged') commit: string = '';
  @Prop @Watch('onChanged') file: string = '';
  @Prop title: string = 'Diff';
  onSaved: (path: string) => void = (path: string) => {};

  @State sidesReady: boolean = false;
  @State webReady: boolean = false;
  @State problem: string = '';
  @State state: string = '';
  @State savedHint: string = '';

  private leftText: string = '';
  private rightText: string = '';
  private leftLabel: string = 'Original';
  private rightLabel: string = 'Modified';
  private fileMode: string = 'text/plain';
  private canWriteRight: boolean = false;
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
    this.load();
  }

  aboutToDisappear(): void {
    if (this.hintTimer >= 0) {
      clearTimeout(this.hintTimer);
      this.hintTimer = -1;
    }
  }

  onChanged(): void {
    this.load();
  }

  private readWorking(): string {
    try {
      const r: LocalRead = readFile(joinPath(this.repo, this.file), MAX_SIDE);
      return decode(r.data);
    } catch (e) {
      return '';
    }
  }

  private async resolveSides(): Promise<DiffSides> {
    const s: DiffSides = new DiffSides();
    if (this.commit === GitApi.INDEX) {
      s.leftLabel = 'HEAD';
      s.rightLabel = 'Index';
      s.canWriteRight = true;
      s.left = await GitApi.showFile(this.repo, 'HEAD', this.file);
      s.right = await GitApi.showIndexFile(this.repo, this.file);
    } else if (this.commit === GitApi.WORKTREE) {
      s.leftLabel = 'Index';
      s.rightLabel = 'Working Tree';
      s.canWriteRight = true;
      s.left = await GitApi.showIndexFile(this.repo, this.file);
      if (s.left.length === 0) {
        s.left = await GitApi.showFile(this.repo, 'HEAD', this.file);
      }
      s.right = this.readWorking();
    } else if (this.commit === GitApi.UNTRACKED) {
      s.leftLabel = 'Empty';
      s.rightLabel = 'Working Tree';
      s.canWriteRight = true;
      s.left = '';
      s.right = this.readWorking();
    } else {
      const parent: string = await GitApi.parentOf(this.repo, this.commit);
      s.leftLabel = parent.length > 0 ? parent.substring(0, 8) : 'Empty';
      s.rightLabel = this.commit.substring(0, 8);
      s.canWriteRight = false;
      s.left = parent.length > 0 ? await GitApi.showFile(this.repo, parent, this.file) : '';
      s.right = await GitApi.showFile(this.repo, this.commit, this.file);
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
      this.leftLabel = sides.leftLabel;
      this.rightLabel = sides.rightLabel;
      this.canWriteRight = sides.canWriteRight;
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
    const script: string = 'setDiff('
      + JSON.stringify(this.leftText) + ','
      + JSON.stringify(this.rightText) + ','
      + JSON.stringify(this.fileMode) + ','
      + JSON.stringify(this.leftLabel) + ','
      + JSON.stringify(this.rightLabel) + ','
      + JSON.stringify(this.file) + ')';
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
    if (!this.canWriteRight) {
      return;
    }
    try {
      writeFile(joinPath(this.repo, this.file), 0, encodeUtf8(text));
      if (this.commit === GitApi.INDEX) {
        GitApi.stage(this.repo, this.file).catch((e: Object) => {
          hilog.warn(0x0000, TAG, 'stage after diff sync failed');
        });
      }
      this.savedHint = 'Saved';
      this.onSaved(this.file);
      if (this.hintTimer >= 0) {
        clearTimeout(this.hintTimer);
      }
      this.hintTimer = setTimeout(() => {
        this.savedHint = '';
        this.hintTimer = -1;
      }, 1600);
    } catch (e) {
      const err: LocalError = e as LocalError;
      this.problem = 'save failed: ' + err.message;
    }
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Web({ src: $rawfile('editor/diff.html'), controller: this.controller })
        .javaScriptProxy({
          object: this.bridge,
          name: 'orfsDiff',
          methodList: ['onReady', 'onSync'],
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
