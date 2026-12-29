import { hilog } from '@kit.PerformanceAnalysisKit';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { encodeUtf8 } from '../common/HostProtocol';
import { keyBytes, printableKey } from '../common/TerminalKeys';
import { KeyCode } from '@kit.InputKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { SessionManager } from '../model/SessionManager';
import { TermSession } from '../model/TermSession';

export class TerminalKeyProxy {
  handler: ((e: KeyEvent) => void) | undefined = undefined;
}

@Component
export struct TerminalPane {
  @Prop @Watch('onTabChanged') tabId: string = '';
  @Prop title: string = 'Terminal';
  keyProxy: TerminalKeyProxy = new TerminalKeyProxy();
  @StorageLink('terminalFontFamily') @Watch('onFontChanged') terminalFontFamily: string = 'monospace';
  @StorageLink('terminalFontSize') @Watch('onFontChanged') terminalFontSize: number = 13;
  @StorageLink('terminalLineHeight') @Watch('onFontChanged') terminalLineHeight: number = 18;

  @State note: string = '';
  @State screen: string = '';
  @State sizeText: string = '';
  @State missing: boolean = false;
  // The visible screen, as one string.  A single Text is the most predictable
  // thing ArkUI can lay out; the scrollback stays in the Rust model.
  @State cursorOn: boolean = true;
  @State selStart: number = -1;
  @State selEnd: number = -1;

  private session: TermSession = new TermSession();
  private scroller: Scroller = new Scroller();
  private mgr: SessionManager = SessionManager.instance();
  // The focused element of the terminal: keys go straight to the shell, with
  // no input field to tap first.
  @State private rootId: string = '';
  private ready: boolean = false;
  private shiftDown: boolean = false;
  private ctrlDown: boolean = false;
  private altDown: boolean = false;
  private pastePermissionRequested: boolean = false;
  private repaintTimer: number = -1;
  private dirty: boolean = false;
  private dataArrived: boolean = false;
  private selectedText: string = '';
  private blinkTicks: number = 0;
  private areaW: number = 0;
  private areaH: number = 0;
  private lastClickMs: number = 0;
  private lastClickX: number = 0;
  private lastClickY: number = 0;
  private customSelectMs: number = 0;

  private charWidth(): number {
    const size: number = this.terminalFontSize > 0 ? this.terminalFontSize : 13;
    return Math.max(4, Math.round(size * 0.6));
  }

  private lineHeightPx(): number {
    const set: number = this.terminalLineHeight > 0 ? this.terminalLineHeight : 18;
    const size: number = this.terminalFontSize > 0 ? this.terminalFontSize : 13;
    const floor: number = Math.round(size * 1.35);
    return set > floor ? set : floor;
  }

  onFontChanged(): void {
    if (!this.ready) {
      return;
    }
    if (this.areaW > 0 && this.areaH > 0) {
      this.onSize(this.areaW, this.areaH);
    }
    this.refreshScreen(true);
  }

  aboutToAppear(): void {
    this.attach();
  }

  aboutToDisappear(): void {
    AppStorage.setOrCreate('terminalFocused', false);
    AppStorage.setOrCreate('terminalBounds', '');
    this.keyProxy.handler = undefined;
    this.detach();
  }

  onTabChanged(): void {
    this.detach();
    this.attach();
  }

  private attach(): void {
    const s: TermSession | undefined = this.mgr.termFor(this.tabId);
    this.rootId = 'term-' + this.tabId;
    this.missing = false;
    this.note = '';
    this.sizeText = '';
    this.selStart = -1;
    this.selEnd = -1;
    this.selectedText = '';
    if (s === undefined) {
      this.missing = true;
      this.note = 'terminal is gone (host restarted?)';
      return;
    }
    this.session = s;
    this.ready = true;
    this.keyProxy.handler = (e: KeyEvent) => {
      this.handleKey(e);
    };
    this.note = s.note;
    this.sizeText = s.cols.toString() + 'x' + s.rows.toString();
    // Output keeps arriving while the tab is hidden; only the visible pane
    // needs to repaint.
    s.onUpdate = () => {
      this.dirty = true;
      this.dataArrived = true;
    };
    this.refreshScreen(true);
    hilog.info(0x0000, 'ORStudio', 'terminal pane: lines=%{public}d ok=%{public}s',
      s.model.lineCount(), s.model.ok().toString());
    this.startRepaint();
    this.focusSoon();
  }

  // Repaint at most once per frame: a shell can deliver many small chunks in
  // a burst, but rebuilding the Text per chunk is what made output crawl.
  private startRepaint(): void {
    this.stopRepaint();
    this.cursorOn = true;
    this.blinkTicks = 0;
    this.repaintTimer = setInterval(() => {
      if (!this.ready) {
        return;
      }
      this.blinkTicks += 1;
      if (this.blinkTicks >= 33) {
        this.blinkTicks = 0;
        if (this.selectedText.length === 0) {
          this.cursorOn = !this.cursorOn;
          this.dirty = true;
        }
      }
      if (!this.dirty) {
        return;
      }
      this.dirty = false;
      this.note = this.session.note;
      this.refreshScreen(false);
    }, 16);
  }

  private stopRepaint(): void {
    if (this.repaintTimer >= 0) {
      clearInterval(this.repaintTimer);
      this.repaintTimer = -1;
    }
  }

  private detach(): void {
    if (this.ready) {
      this.session.onUpdate = () => {};
      this.ready = false;
    }
    this.keyProxy.handler = undefined;
    this.stopRepaint();
    this.dirty = false;
    this.session = new TermSession();
  }

  private lineText(i: number): string {
    let line: string = '';
    for (const r of this.session.model.line(i)) {
      line += r.text;
    }
    const cl: number = this.session.model.cursorLine();
    const cc: number = this.session.model.cursorCol();
    if (this.cursorOn && i === cl && cc >= 0) {
      while (line.length < cc) {
        line += ' ';
      }
      if (line.length === cc) {
        line += '\u2588';
      } else {
        line = line.substring(0, cc) + '\u2588' + line.substring(cc + 1);
      }
    }
    return line;
  }

  // Build the visible scrollback as one string.  screenText() fetches all
  // rows with a single NAPI call, so scrolling does not cost one call per row.
  private buildScreen(): string {
    if (!this.ready) {
      return '';
    }
    const total: number = this.session.model.lineCount();
    const first: number = Math.max(0, total - 500);
    const count: number = total - first;
    const text: string = this.session.model.screenText(first, count);
    const lines: string[] = text.split('\n');
    const cl: number = this.session.model.cursorLine();
    const cc: number = this.session.model.cursorCol();
    if (this.cursorOn && cl >= first && cl < total && cc >= 0) {
      const row: number = cl - first;
      if (row < lines.length) {
        let line: string = lines[row];
        while (line.length < cc) {
          line += ' ';
        }
        if (line.length === cc) {
          line += '\u2588';
        } else {
          line = line.substring(0, cc) + '\u2588' + line.substring(cc + 1);
        }
        lines[row] = line;
      }
    }
    return lines.join('\n');
  }

  private refreshScreen(forceBottom: boolean): void {
    if (!this.ready) {
      return;
    }
    this.screen = this.buildScreen();
    const scroll: boolean = forceBottom || this.dataArrived;
    this.dataArrived = false;
    if (scroll) {
      this.scroller.scrollEdge(Edge.Bottom);
    }
  }

  private focusSoon(): void {
    setTimeout(() => {
      this.focus();
    }, 150);
  }

  private blurEditor(): void {
    const cur: number | undefined = AppStorage.get<number>('editorBlurTick');
    AppStorage.setOrCreate('editorBlurTick', (cur === undefined ? 0 : cur) + 1);
  }

  private focus(): void {
    this.blurEditor();
    AppStorage.setOrCreate('terminalFocused', true);
    try {
      this.getUIContext().getFocusController().requestFocus(this.rootId);
    } catch (e) {
      // Losing focus is not fatal: tapping the input tries again.
    }
  }

  private isShiftCode(code: number): boolean {
    return code === KeyCode.KEYCODE_SHIFT_LEFT || code === KeyCode.KEYCODE_SHIFT_RIGHT;
  }

  private isCtrlCode(code: number): boolean {
    return code === KeyCode.KEYCODE_CTRL_LEFT || code === KeyCode.KEYCODE_CTRL_RIGHT;
  }

  private isAltCode(code: number): boolean {
    return code === KeyCode.KEYCODE_ALT_LEFT || code === KeyCode.KEYCODE_ALT_RIGHT;
  }

  private handleClipboardKey(code: number): boolean {
    if (this.ctrlDown && code === KeyCode.KEYCODE_C) {
      if (this.shiftDown || this.selectedText.length > 0) {
        this.copyText(this.selectedText);
      } else {
        this.send('\x03');
      }
      return true;
    }
    if (this.ctrlDown && code === KeyCode.KEYCODE_X
      && (this.shiftDown || this.selectedText.length > 0)) {
      this.copyText(this.selectedText);
      return true;
    }
    if ((this.ctrlDown && code === KeyCode.KEYCODE_V)
      || (this.shiftDown && code === KeyCode.KEYCODE_INSERT)) {
      this.pasteFromClipboard();
      return true;
    }
    if (this.ctrlDown && code === KeyCode.KEYCODE_INSERT) {
      this.copyText(this.selectedText);
      return true;
    }
    return false;
  }

  private readClipboardAndSend(): void {
    try {
      pasteboard.getSystemPasteboard().getData().then((data: pasteboard.PasteData) => {
        let text: string = data.getPrimaryText();
        if (text.length === 0) {
          return;
        }
        text = text.split('\r\n').join('\r').split('\n').join('\r');
        this.send(text);
      }).catch(() => {});
    } catch (e) {
      // Clipboard is optional.
    }
  }

  private pasteFromClipboard(): void {
    if (this.pastePermissionRequested) {
      this.readClipboardAndSend();
      return;
    }
    this.pastePermissionRequested = true;
    const ctx: common.UIAbilityContext | undefined =
      AppStorage.get<common.UIAbilityContext>('abilityContext');
    if (ctx === undefined) {
      this.readClipboardAndSend();
      return;
    }
    try {
      const perms: Permissions[] = ['ohos.permission.READ_PASTEBOARD'];
      abilityAccessCtrl.createAtManager().requestPermissionsFromUser(ctx, perms).then(() => {
        this.readClipboardAndSend();
      }).catch(() => {
        this.readClipboardAndSend();
      });
    } catch (e) {
      this.readClipboardAndSend();
    }
  }

  private handleKey(e: KeyEvent): void {
    const code: number = e.keyCode;
    if (this.isShiftCode(code)) {
      this.shiftDown = e.type === KeyType.Down;
      e.stopPropagation();
      return;
    }
    if (this.isCtrlCode(code)) {
      this.ctrlDown = e.type === KeyType.Down;
      e.stopPropagation();
      return;
    }
    if (this.isAltCode(code)) {
      this.altDown = e.type === KeyType.Down;
      e.stopPropagation();
      return;
    }
    if (e.type !== KeyType.Down) {
      return;
    }
    e.stopPropagation();
    if (this.handleClipboardKey(code)) {
      return;
    }
    const seq: string = keyBytes(e, this.ctrlDown, this.altDown);
    if (seq.length > 0) {
      this.send(seq);
      return;
    }
    // Ordinary characters come as text; the model takes them as UTF-8.  Some
    // input paths put the symbolic key name in keyText, so fall back to the
    // key-code map (with hardware Shift tracking).
    const t: string | undefined = e.keyText;
    if (t !== undefined && t.length > 0 && !t.startsWith('KEYCODE_')) {
      let text: string = t;
      if (this.shiftDown && text.length === 1) {
        const c: number = text.charCodeAt(0);
        if (c >= 0x61 && c <= 0x7a) {
          text = text.toUpperCase();
        }
      }
      this.send(text);
      return;
    }
    const printable: string = printableKey(e, this.shiftDown);
    if (printable.length > 0) {
      this.send(printable);
    }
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
      // Clipboard is a convenience; never fail the terminal for it.
    }
  }

  private autoCopy(text: string): void {
    this.selectedText = text;
    this.copyText(text);
  }

  private handleMouse(e: MouseEvent): void {
    if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
      e.stopPropagation();
      this.focus();
      this.pasteFromClipboard();
    }
  }

  private isWordSeparator(c: string): boolean {
    switch (c) {
      case ' ': case '\t': case '\r': case '\n':
      case '\'': case '"': case '`':
      case '(': case ')': case '[': case ']': case '{': case '}':
      case '<': case '>': case ';': case '|': case '&': case ',':
        return true;
      default:
        return false;
    }
  }

  private handleTextMouse(e: MouseEvent): void {
    if (e.button === MouseButton.Right) {
      return;
    }
    if (e.button !== MouseButton.Left || e.action !== MouseAction.Press) {
      return;
    }
    this.focus();
    const now: number = Date.now();
    if (now - this.lastClickMs <= 450
        && Math.abs(e.x - this.lastClickX) <= 8
        && Math.abs(e.y - this.lastClickY) <= 8) {
      this.lastClickMs = 0;
      e.stopPropagation();
      this.selectWordAt(e.x, e.y);
      return;
    }
    this.lastClickMs = now;
    this.lastClickX = e.x;
    this.lastClickY = e.y;
  }

  private selectWordAt(x: number, y: number): void {
    if (!this.ready || this.screen.length === 0) {
      return;
    }
    const lines: string[] = this.screen.split('\n');
    if (lines.length === 0) {
      return;
    }
    let row: number = Math.floor((y - 4) / this.lineHeightPx());
    if (row < 0) {
      row = 0;
    }
    if (row >= lines.length) {
      row = lines.length - 1;
    }
    const line: string = lines[row];
    if (line.length === 0) {
      return;
    }
    let col: number = Math.floor((x - 6) / this.charWidth());
    if (col < 0) {
      col = 0;
    }
    if (col >= line.length) {
      col = line.length - 1;
    }
    if (this.isWordSeparator(line.charAt(col))) {
      return;
    }
    let start: number = col;
    let end: number = col;
    while (start > 0 && !this.isWordSeparator(line.charAt(start - 1))) {
      start -= 1;
    }
    while (end + 1 < line.length && !this.isWordSeparator(line.charAt(end + 1))) {
      end += 1;
    }
    let base: number = 0;
    for (let i: number = 0; i < row; i++) {
      base += lines[i].length + 1;
    }
    const text: string = line.substring(start, end + 1);
    if (text.length === 0) {
      return;
    }
    this.customSelectMs = Date.now();
    this.selStart = base + start;
    this.selEnd = base + end + 1;
    this.autoCopy(text);
  }

  private send(s: string): void {
    if (!this.ready || s.length === 0) {
      return;
    }
    this.mgr.writeTerminal(this.session.chan, encodeUtf8(s));
    this.scroller.scrollEdge(Edge.Bottom);
  }

  private onSize(w: number, h: number): void {
    if (w <= 0 || h <= 0) {
      return;
    }
    this.areaW = w;
    this.areaH = h;
    if (!this.ready) {
      return;
    }
    const cols: number = Math.max(20, Math.floor(w / this.charWidth()));
    const rows: number = Math.max(4, Math.floor(h / this.lineHeightPx()));
    if (cols === this.session.cols && rows === this.session.rows) {
      return;
    }
    this.session.cols = cols;
    this.session.rows = rows;
    this.session.model.resize(cols, rows);
    this.mgr.resizeTerminal(this.session.chan, cols, rows);
    this.sizeText = cols.toString() + 'x' + rows.toString();
    this.refreshScreen(true);
  }

  build() {
    Column() {
      Row() {
        Text(this.title)
          .fontSize(11)
          .fontColor('#909090')
          .layoutWeight(1)
        if (this.note.length > 0) {
          Text(this.note)
            .fontSize(11)
            .fontColor('#E0A040')
            .margin({ right: 8 })
        }
        Text(this.sizeText)
          .fontSize(11)
          .fontColor('#707070')
      }
      .width('100%')
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .backgroundColor('#252526')

      if (this.missing) {
        Text(this.note)
          .fontSize(13)
          .fontColor('#C08080')
          .padding(12)
          .layoutWeight(1)
      } else {
        Scroll(this.scroller) {
          Text(this.screen)
            .focusable(false)
            .fontSize(this.terminalFontSize.toString() + 'vp')
            .fontFamily(this.terminalFontFamily.length > 0 ? this.terminalFontFamily : 'monospace')
            .lineHeight(this.lineHeightPx().toString() + 'vp')
            .fontColor('#CCCCCC')
            .textAlign(TextAlign.Start)
            .width('100%')
            .padding({ left: 6, right: 6, top: 0, bottom: 0 })
            .copyOption(CopyOptions.LocalDevice)
            .selection(this.selStart, this.selEnd)
            .onTextSelectionChange((start: number, end: number) => {
              if (this.customSelectMs > 0 && Date.now() - this.customSelectMs < 180) {
                return;
              }
              const all: string = this.screen;
              if (start >= 0 && end > start && end <= all.length) {
                this.selStart = start;
                this.selEnd = end;
                this.autoCopy(all.substring(start, end));
              } else if (start === end || end < 0) {
                this.selStart = -1;
                this.selEnd = -1;
                this.selectedText = '';
              }
            })
            .onMouse((e: MouseEvent) => {
              this.handleTextMouse(e);
            })
        }
        .layoutWeight(1)
        .width('100%')
        .focusable(false)
        .align(Alignment.TopStart)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.None, { alwaysEnabled: false })
        .onScrollFrameBegin((offset: number, state: ScrollState) => {
          const current: number = this.scroller.currentOffset().yOffset;
          let remain: number = offset;
          if (current <= 0 && offset < 0) {
            remain = 0;
          }
          return { offsetRemain: remain };
        })
        .onAreaChange((oldValue: Area, newValue: Area) => {
          this.onSize(Number(newValue.width), Number(newValue.height));
        })
        .onMouse((e: MouseEvent) => {
          this.handleMouse(e);
        })
        .onClick(() => {
          this.focus();
        })
      }
    }
    .id(this.rootId)
    .width('100%')
    .height('100%')
    .backgroundColor('#1E1E1E')
    .focusable(true)
    .defaultFocus(true)
    .focusOnTouch(true)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      const gp: Position = newValue.globalPosition;
      const gx: number = Number(gp.x);
      const gy: number = Number(gp.y);
      const gw: number = Number(newValue.width);
      const gh: number = Number(newValue.height);
      AppStorage.setOrCreate('terminalBounds',
        gx.toString() + ',' + gy.toString() + ',' + gw.toString() + ',' + gh.toString());
    })
    .onMouse((e: MouseEvent) => {
      if (e.action === MouseAction.Press) {
        this.focus();
      }
    })
    .onClick(() => {
      this.focus();
    })
    .onKeyEvent((e: KeyEvent) => {
      this.handleKey(e);
    })
    .onFocus(() => {
      AppStorage.setOrCreate('terminalFocused', true);
    })
    .onBlur(() => {
      this.shiftDown = false;
      this.ctrlDown = false;
      this.altDown = false;
      AppStorage.setOrCreate('terminalFocused', false);
    })
  }
}
