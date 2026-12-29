import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { encodeUtf8 } from '../common/HostProtocol';
import { LocalError, LocalRead, readFile, writeFile } from '../common/LocalFs';
import { SessionManager } from '../model/SessionManager';
import { applySettingsFileIfNeeded } from '../common/AppSettings';
import { ShortcutStore } from '../common/Shortcuts';

const TAG: string = 'ORStudio';
const MAX_EDIT: number = 2 * 1024 * 1024;
const MAX_READ: number = 8 * 1024 * 1024;
const PREVIEW_LINES: number = 5000;

function decode(bytes: Uint8Array): string {
  if (bytes.byteLength === 0) {
    return '';
  }
  const dec: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  return dec.decodeToString(bytes);
}

function countLines(s: string): number {
  let n: number = 1;
  let at: number = s.indexOf('\n');
  while (at >= 0 && n < 1000000) {
    n += 1;
    at = s.indexOf('\n', at + 1);
  }
  return n;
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

class EditorBridge {
  change: (text: string) => void = (text: string) => {};
  save: (text: string) => void = (text: string) => {};
  ready: () => void = () => {};
  cursor: (line: number, col: number) => void = (line: number, col: number) => {};
  context: (x: number, y: number) => void = (x: number, y: number) => {};

  onChange(text: string): void {
    this.change(text);
  }

  onSave(text: string): void {
    this.save(text);
  }

  onReady(): void {
    this.ready();
  }

  onCursor(line: number, col: number): void {
    this.cursor(line, col);
  }

  onContext(x: number, y: number): void {
    this.context(x, y);
  }
}

// A CodeMirror editor hosted in a Web component: syntax highlighting for the
// common HDL/script languages, line numbers and Alt+drag rectangular
// selection.  File I/O and dirty state stay in the workbench.
@Component
export struct CodeEditorPane {
  @Prop @Watch('onTabChanged') tabId: string = '';
  @Prop @Watch('onTabChanged') path: string = '';
  @StorageLink('saveTick') @Watch('onSaveTick') saveTick: number = 0;
  @StorageLink('reloadTick') @Watch('onReloadTick') reloadTick: number = 0;
  @StorageLink('editorCmdTick') @Watch('onEditorCmd') editorCmdTick: number = 0;
  @StorageLink('editorCmdName') editorCmdName: string = '';
  @StorageLink('autoSave') autoSave: boolean = false;
  @StorageLink('saveAsTick') @Watch('onSaveAsTick') saveAsTick: number = 0;
  @StorageLink('saveAsPath') saveAsPath: string = '';
  @StorageLink('editorGotoTick') @Watch('onGotoTick') editorGotoTick: number = 0;
  @StorageLink('editorGotoLine') editorGotoLine: number = 0;
  @StorageLink('editorCursorLine') cursorLine: number = 1;
  @StorageLink('editorCursorCol') cursorCol: number = 1;
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @StorageLink('editorFontFamily') @Watch('onFontChanged') editorFontFamily: string = 'monospace';
  @StorageLink('editorFontSize') @Watch('onFontChanged') editorFontSize: number = 13;
  @StorageLink('editorLineHeight') @Watch('onFontChanged') editorLineHeight: number = 20;
  @StorageLink('editorBlurTick') @Watch('onBlurTick') editorBlurTick: number = 0;
  onOpenSchematic: (moduleName: string, filePath: string) => void =
    (moduleName: string, filePath: string) => {};

  @State loaded: boolean = false;
  @State readOnly: boolean = false;
  @State preview: string = '';
  @State status: string = '';
  @State lines: number = 0;
  @State webReady: boolean = false;
  @State menuOpen: boolean = false;
  @State menuX: number = 0;
  @State menuY: number = 0;
  @State hoverMenu: string = '';

  private text: string = '';
  private originalText: string = '';
  private mtime: number = 0;
  private bridge: EditorBridge = new EditorBridge();
  private controller: webview.WebviewController = new webview.WebviewController();
  private mgr: SessionManager = SessionManager.instance();
  private autoTimer: number = -1;
  private pendingLine: number = -1;
  private paneW: number = 0;
  private paneH: number = 0;
  private pastePermissionRequested: boolean = false;

  aboutToDisappear(): void {
    if (this.autoTimer >= 0) {
      clearTimeout(this.autoTimer);
      this.autoTimer = -1;
    }
  }

  aboutToAppear(): void {
    this.bridge.change = (text: string) => {
      this.text = text;
      const dirty: boolean = text !== this.originalText;
      this.mgr.setDirty(this.tabId, dirty);
      this.status = dirty ? 'modified' : this.lines.toString() + ' lines';
      if (this.autoSave && dirty) {
        if (this.autoTimer >= 0) {
          clearTimeout(this.autoTimer);
        }
        this.autoTimer = setTimeout(() => {
          this.autoTimer = -1;
          this.saveFromEditor(false);
        }, 600);
      }
    };
    this.bridge.save = (text: string) => {
      this.text = text;
      this.save(false);
    };
    this.bridge.ready = () => {
      this.webReady = true;
      this.applyGoto();
    };
    this.bridge.cursor = (line: number, col: number) => {
      this.cursorLine = line;
      this.cursorCol = col;
    };
    this.bridge.context = (x: number, y: number) => {
      const maxX: number = this.paneW > 190 ? this.paneW - 190 : 0;
      const maxY: number = this.paneH > 270 ? this.paneH - 270 : 0;
      this.menuX = Math.max(0, Math.min(maxX, Math.round(x)));
      this.menuY = Math.max(0, Math.min(maxY, Math.round(y)));
      this.menuOpen = true;
    };
    this.load();
  }

  onTabChanged(): void {
    this.loaded = false;
    this.readOnly = false;
    this.preview = '';
    this.status = '';
    this.lines = 0;
    this.text = '';
    this.originalText = '';
    this.mtime = 0;
    this.pendingLine = -1;
    this.cursorLine = 1;
    this.cursorCol = 1;
    this.load();
  }

  onSaveTick(): void {
    this.saveFromEditor(false);
  }

  onFontChanged(): void {
    this.applyFont();
  }

  onBlurTick(): void {
    if (!this.webReady) {
      return;
    }
    try {
      this.controller.runJavaScript('blurEditor()', (err: BusinessError, result: string) => {});
    } catch (e) {
      // The editor page may be gone while switching tabs.
    }
  }

  private effectiveLineHeight(size: number): number {
    const set: number = this.editorLineHeight > 0 ? this.editorLineHeight : 20;
    const floor: number = Math.round((size > 0 ? size : 13) * 1.35);
    return set > floor ? set : floor;
  }

  private applyFont(): void {
    if (!this.webReady) {
      return;
    }
    const family: string = this.editorFontFamily.length > 0
      ? this.editorFontFamily : 'monospace';
    const size: number = this.editorFontSize > 0 ? this.editorFontSize : 13;
    const lineH: number = this.effectiveLineHeight(size);
    const script: string = 'setFont(' + JSON.stringify(family) + ','
      + size.toString() + ',' + lineH.toString() + ')';
    try {
      this.controller.runJavaScript(script, (err: BusinessError, result: string) => {});
    } catch (e) {
      hilog.warn(0x0000, TAG, 'editor font apply failed');
    }
  }

  onReloadTick(): void {
    if (this.loaded && !this.readOnly && this.path.length > 0) {
      this.load();
    }
  }

  onGotoTick(): void {
    if (this.editorGotoLine > 0) {
      this.pendingLine = this.editorGotoLine;
      this.applyGoto();
    }
  }

  private applyGoto(): void {
    if (this.pendingLine <= 0 || !this.loaded || !this.webReady || this.readOnly) {
      return;
    }
    const lineNo: number = this.pendingLine;
    this.pendingLine = -1;
    const script: string = 'var l=' + Math.max(0, lineNo - 1).toString()
      + ';l=Math.max(0,Math.min(cm.lineCount()-1,l));cm.setCursor({line:l,ch:0});'
      + 'cm.scrollIntoView({line:l,ch:0},120);cm.focus();';
    try {
      this.controller.runJavaScript(script, (err: BusinessError, result: string) => {});
    } catch (e) {
      hilog.warn(0x0000, TAG, 'editor goto line failed');
    }
  }

  onSaveAsTick(): void {
    if (!this.loaded || this.readOnly || this.saveAsPath.length === 0) {
      return;
    }
    const target: string = this.saveAsPath;
    const finish = (text: string): void => {
      try {
        writeFile(target, 0, encodeUtf8(text));
        this.mgr.changeFilePath(this.tabId, target);
      } catch (e) {
        const err: LocalError = e as LocalError;
        this.status = 'save as failed: ' + err.message;
      }
    };
    if (!this.webReady) {
      finish(this.text);
      return;
    }
    try {
      this.controller.runJavaScript('orfsGetDoc()', (err: BusinessError, result: string) => {
        if (err === undefined && typeof result === 'string' && result.length > 0) {
          finish(result);
        } else {
          finish(this.text);
        }
      });
    } catch (e) {
      finish(this.text);
    }
  }

  onEditorCmd(): void {
    if (!this.webReady || this.readOnly) {
      return;
    }
    let script: string = '';
    switch (this.editorCmdName) {
      case 'undo':
        script = 'cm.undo()';
        break;
      case 'redo':
        script = 'cm.redo()';
        break;
      case 'cut':
        script = 'cm.execCommand("cut")';
        break;
      case 'copy':
        script = 'cm.execCommand("copy")';
        break;
      case 'paste':
        script = 'cm.execCommand("paste")';
        break;
      case 'selectAll':
        script = 'cm.execCommand("selectAll")';
        break;
      case 'selectLine':
        script = 'var c=cm.getCursor();var l=cm.getLine(c.line);cm.setSelection({line:c.line,ch:0},{line:c.line,ch:l.length})';
        break;
      case 'trimLeading':
        script = '(function(){var d=cm.getDoc();var t=d.getValue();var n=t.replace(/^[ \\t]+/gm,"");'
          + 'if(n!==t){var c=d.getCursor();var s=cm.getScrollInfo();d.setValue(n);d.setCursor(c);cm.scrollTo(s.left,s.top);}})()';
        break;
      case 'trimTrailing':
        script = '(function(){var d=cm.getDoc();var t=d.getValue();var n=t.replace(/[ \\t]+$/gm,"");'
          + 'if(n!==t){var c=d.getCursor();var s=cm.getScrollInfo();d.setValue(n);d.setCursor(c);cm.scrollTo(s.left,s.top);}})()';
        break;
      case 'uppercase':
        script = 'editorTransform("upper")';
        break;
      case 'lowercase':
        script = 'editorTransform("lower")';
        break;
      case 'titleCase':
        script = 'editorTransform("title")';
        break;
      case 'goBack':
        script = 'editorGoBack()';
        break;
      case 'goForward':
        script = 'editorGoForward()';
        break;
      case 'duplicateLine':
        script = 'editorDuplicateLine()';
        break;
      case 'deleteLine':
        script = 'cm.execCommand("deleteLine");cm.focus()';
        break;
      case 'moveLineUp':
        script = 'editorMoveLine(-1)';
        break;
      case 'moveLineDown':
        script = 'editorMoveLine(1)';
        break;
      case 'toggleComment':
        script = 'editorToggleComment()';
        break;
      case 'indentMore':
        script = 'cm.execCommand("indentMore");cm.focus()';
        break;
      case 'indentLess':
        script = 'cm.execCommand("indentLess");cm.focus()';
        break;
      case 'find':
        script = 'editorShowFind()';
        break;
      default:
        script = '';
        break;
    }
    if (script.length > 0) {
      try {
        this.controller.runJavaScript(script, (err: BusinessError, result: string) => {});
      } catch (e) {
        hilog.warn(0x0000, TAG, 'editor command failed');
      }
    }
  }

  private closeEditorMenu(): void {
    this.menuOpen = false;
    this.hoverMenu = '';
  }

  private copyText(text: string): void {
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

  private menuCopy(): void {
    try {
      this.controller.runJavaScript('cm.getSelection()', (err: BusinessError, result: string) => {
        if (err === undefined && typeof result === 'string' && result.length > 0) {
          this.copyText(result);
        }
      });
    } catch (e) {
      // ignore
    }
  }

  private menuCut(): void {
    if (this.readOnly) {
      return;
    }
    try {
      const script: string = 'cm.getSelection()';
      this.controller.runJavaScript(script, (err: BusinessError, result: string) => {
        if (err === undefined && typeof result === 'string' && result.length > 0) {
          this.copyText(result);
          try {
            this.controller.runJavaScript('cm.replaceSelection("");cm.focus();',
              (e2: BusinessError, r2: string) => {});
          } catch (e) {
            // ignore
          }
        }
      });
    } catch (e) {
      // ignore
    }
  }

  private readClipboardAndPaste(): void {
    try {
      pasteboard.getSystemPasteboard().getData().then((data: pasteboard.PasteData) => {
        const text: string = data.getPrimaryText();
        if (text.length === 0) {
          return;
        }
        const script: string = 'cm.replaceSelection(' + JSON.stringify(text)
          + ');cm.focus();';
        try {
          this.controller.runJavaScript(script, (err: BusinessError, result: string) => {});
        } catch (e) {
          // ignore
        }
      }).catch(() => {
        try {
          this.controller.runJavaScript('cm.execCommand("paste");cm.focus();',
            (err: BusinessError, result: string) => {});
        } catch (e) {
          // ignore
        }
      });
    } catch (e) {
      // ignore
    }
  }

  private menuPaste(): void {
    if (this.readOnly) {
      return;
    }
    if (this.pastePermissionRequested) {
      this.readClipboardAndPaste();
      return;
    }
    this.pastePermissionRequested = true;
    const ctx: common.UIAbilityContext | undefined =
      AppStorage.get<common.UIAbilityContext>('abilityContext');
    if (ctx === undefined) {
      this.readClipboardAndPaste();
      return;
    }
    try {
      const perms: Permissions[] = ['ohos.permission.READ_PASTEBOARD'];
      abilityAccessCtrl.createAtManager().requestPermissionsFromUser(ctx, perms).then(() => {
        this.readClipboardAndPaste();
      }).catch(() => {
        this.readClipboardAndPaste();
      });
    } catch (e) {
      this.readClipboardAndPaste();
    }
  }

  private menuSelectAll(): void {
    try {
      this.controller.runJavaScript('cm.execCommand("selectAll");cm.focus();',
        (err: BusinessError, result: string) => {});
    } catch (e) {
      // ignore
    }
  }

  private menuUndo(): void {
    try {
      this.controller.runJavaScript('cm.undo();cm.focus();',
        (err: BusinessError, result: string) => {});
    } catch (e) {
      // ignore
    }
  }

  private menuRedo(): void {
    try {
      this.controller.runJavaScript('cm.redo();cm.focus();',
        (err: BusinessError, result: string) => {});
    } catch (e) {
      // ignore
    }
  }

  private menuOpenSchematic(): void {
    if (!this.webReady) {
      this.onOpenSchematic('', this.path);
      return;
    }
    try {
      this.controller.runJavaScript('orfsFindModule()', (err: BusinessError, result: string) => {
        const name: string = err === undefined && typeof result === 'string'
          ? result.trim() : '';
        this.onOpenSchematic(name, this.path);
      });
    } catch (e) {
      this.onOpenSchematic('', this.path);
    }
  }

  @Builder EditorMenuRow(key: string, label: string, action: () => void) {
    Row() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#DCDCDC')
        .layoutWeight(1)
    }
    .width('100%')
    .height(26)
    .padding({ left: 12, right: 10 })
    .backgroundColor(this.hoverMenu === key ? '#094771' : '#00000000')
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.hoverMenu = key;
      } else if (this.hoverMenu === key) {
        this.hoverMenu = '';
      }
    })
    .onClick(() => {
      this.closeEditorMenu();
      action();
    })
  }

  private load(): void {
    if (this.path.length === 0) {
      return;
    }
    this.status = 'opening...';
    try {
      const r: LocalRead = readFile(this.path, MAX_READ);
      const text: string = decode(r.data);
      this.mtime = r.mtime;
      this.loaded = true;
      this.lines = countLines(text);
      const tooBig: boolean = r.truncated || r.data.byteLength > MAX_EDIT;
      this.text = text;
      this.originalText = text;
      if (tooBig) {
        this.readOnly = true;
        this.preview = this.firstLines(text);
        this.status = r.truncated ? 'large file: read only (truncated)' : 'large file: read only';
      } else {
        this.status = this.lines.toString() + ' lines';
        if (this.webReady) {
          this.pushDoc();
        }
      }
      this.mgr.setDirty(this.tabId, false);
    } catch (e) {
      const err: LocalError = e as LocalError;
      this.loaded = true;
      this.readOnly = true;
      this.status = 'cannot open: ' + err.message;
    }
  }

  private firstLines(s: string): string {
    let at: number = -1;
    for (let i: number = 0; i < PREVIEW_LINES; i++) {
      at = s.indexOf('\n', at + 1);
      if (at < 0) {
        return s;
      }
    }
    return s.substring(0, at);
  }

  private pushDoc(): void {
    const mode: string = modeFor(this.path);
    const script: string = 'setDoc(' + JSON.stringify(this.text) + ','
      + JSON.stringify(mode) + ')';
    try {
      this.controller.runJavaScript(script, (err: BusinessError, result: string) => {});
    } catch (e) {
      hilog.warn(0x0000, TAG, 'CodeMirror setDoc failed');
    }
  }

  private saveFromEditor(force: boolean): void {
    if (!this.loaded || this.readOnly) {
      return;
    }
    if (!this.webReady) {
      this.save(force);
      return;
    }
    try {
      this.controller.runJavaScript('orfsGetDoc()', (err: BusinessError, result: string) => {
        if (err === undefined && typeof result === 'string' && result.length > 0) {
          this.text = result;
        }
        this.save(force);
      });
    } catch (e) {
      this.save(force);
    }
  }

  private save(force: boolean): void {
    if (!this.loaded || this.readOnly) {
      return;
    }
    const ifMtime: number = force ? 0 : this.mtime;
    try {
      const mt: number = writeFile(this.path, ifMtime, encodeUtf8(this.text));
      this.mtime = mt;
      this.originalText = this.text;
      this.mgr.setDirty(this.tabId, false);
      this.status = 'saved';
      applySettingsFileIfNeeded(this.path);
      ShortcutStore.instance().reloadFromFileIfNeeded(this.path);
    } catch (e) {
      const err: LocalError = e as LocalError;
      if (err.code === -17) {
        this.askOverwrite();
        return;
      }
      this.status = 'save failed: ' + err.message;
    }
  }

  private askOverwrite(): void {
    AlertDialog.show({
      title: 'File changed on disk',
      message: 'The file was modified outside the editor. Overwrite it with this version?',
      primaryButton: {
        value: 'Overwrite',
        action: () => {
          this.save(true);
        }
      },
      secondaryButton: {
        value: 'Keep editing',
        action: () => {}
      }
    });
  }

  build() {
    Column() {
      Row() {
        Text(this.path)
          .fontSize(11)
          .fontColor('#9D9D9D')
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.status)
          .fontSize(11)
          .fontColor('#858585')
          .margin({ right: 8 })
      }
      .width('100%')
      .padding({ left: 10, right: 6, top: 4, bottom: 4 })
      .backgroundColor('#1E1E1E')

      if (this.readOnly) {
        Scroll() {
          Text(this.preview)
            .fontSize(this.editorFontSize.toString() + 'vp')
            .fontFamily(this.editorFontFamily.length > 0 ? this.editorFontFamily : 'monospace')
            .lineHeight(this.effectiveLineHeight(this.editorFontSize).toString() + 'vp')
            .fontColor('#D0D0D0')
            .textAlign(TextAlign.Start)
            .width('100%')
            .padding(10)
        }
        .layoutWeight(1)
        .align(Alignment.TopStart)
      } else {
        Stack({ alignContent: Alignment.TopStart }) {
          Web({ src: $rawfile('editor/editor.html'), controller: this.controller })
            .javaScriptProxy({
              object: this.bridge,
              name: 'orfs',
              methodList: ['onChange', 'onSave', 'onReady', 'onCursor', 'onContext'],
              controller: this.controller
            })
            .width('100%')
            .height('100%')
            .backgroundColor('#1E1E1E')
            .onPageEnd(() => {
              this.webReady = true;
              this.applyFont();
              this.pushDoc();
            })
          if (this.menuOpen) {
            Row()
              .width('100%')
              .height('100%')
              .backgroundColor('#00000000')
              .onMouse((e: MouseEvent) => {
                if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
                  e.stopPropagation();
                  this.closeEditorMenu();
                }
              })
              .onClick(() => {
                this.closeEditorMenu();
              })
            Column() {
              this.EditorMenuRow('cut', 'Cut', () => {
                this.menuCut();
              })
              this.EditorMenuRow('copy', 'Copy', () => {
                this.menuCopy();
              })
              this.EditorMenuRow('paste', 'Paste', () => {
                this.menuPaste();
              })
              Divider()
                .strokeWidth(1)
                .color('#3F3F46')
                .margin({ top: 4, bottom: 4 })
              this.EditorMenuRow('selectall', 'Select All', () => {
                this.menuSelectAll();
              })
              Divider()
                .strokeWidth(1)
                .color('#3F3F46')
                .margin({ top: 4, bottom: 4 })
              this.EditorMenuRow('undo', 'Undo', () => {
                this.menuUndo();
              })
              this.EditorMenuRow('redo', 'Redo', () => {
                this.menuRedo();
              })
              Divider()
                .strokeWidth(1)
                .color('#3F3F46')
                .margin({ top: 4, bottom: 4 })
              this.EditorMenuRow('schematic', 'Open Gate Schematic', () => {
                this.menuOpenSchematic();
              })
            }
            .width(170)
            .padding({ top: 4, bottom: 4 })
            .backgroundColor('#252526')
            .border({ width: 1, color: '#454545' })
            .borderRadius(6)
            .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
            .position({ x: this.menuX, y: this.menuY })
          }
        }
        .layoutWeight(1)
        .width('100%')
        .onAreaChange((oldValue: Area, newValue: Area) => {
          this.paneW = Number(newValue.width);
          this.paneH = Number(newValue.height);
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#1E1E1E')
  }
}
