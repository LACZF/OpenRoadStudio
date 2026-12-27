import { hilog } from '@kit.PerformanceAnalysisKit';
import { KeyCode } from '@kit.InputKit';
import { keyBytes, printableKey } from '../common/TerminalKeys';
import { ShellManager, ShellSession } from '../model/ShellSession';

const CHAR_W: number = 8;
const LINE_H: number = 18;

// A real login shell in the bottom panel: liborpty owns the pty, the Rust
// screen model owns the scrollback, and keys go straight to the shell.
@Component
export struct ShellPane {
  @Prop @Watch('onSessionChanged') sessionId: string = '';
  @State @Watch('onTickChanged') tick: number = 0;
  @State note: string = '';
  @State sizeText: string = '';
  @State screen: string = '';
  @State cwdText: string = '';
  @State missing: boolean = false;
  @State cursorOn: boolean = true;

  private session: ShellSession = new ShellSession();
  private scroller: Scroller = new Scroller();
  private mgr: ShellManager = ShellManager.instance();
  private rootId: string = '';
  private ready: boolean = false;
  private blinkTimer: number = -1;
  private shiftDown: boolean = false;

  aboutToAppear(): void {
    this.attach();
  }

  aboutToDisappear(): void {
    this.detach();
  }

  onSessionChanged(): void {
    this.detach();
    this.attach();
  }

  private attach(): void {
    const s: ShellSession | undefined = this.mgr.byId(this.sessionId);
    this.rootId = 'shell-' + this.sessionId;
    this.missing = false;
    this.note = '';
    this.screen = '';
    this.sizeText = '';
    this.cwdText = '';
    if (s === undefined) {
      this.missing = true;
      this.note = 'terminal is gone';
      return;
    }
    this.session = s;
    this.ready = true;
    this.note = s.note;
    this.cwdText = ShellManager.cwdLabel(s.cwd);
    this.sizeText = s.cols.toString() + 'x' + s.rows.toString();
    s.onUpdate = () => {
      this.tick = this.tick + 1;
    };
    this.screen = this.buildScreen();
    hilog.info(0x0000, 'ORStudio', 'shell pane: lines=%{public}d ok=%{public}s',
      s.model.lineCount(), s.model.ok().toString());
    this.startBlink();
    this.focusSoon();
  }

  private startBlink(): void {
    this.stopBlink();
    this.cursorOn = true;
    this.blinkTimer = setInterval(() => {
      this.cursorOn = !this.cursorOn;
      if (this.ready) {
        this.screen = this.buildScreen();
      }
    }, 530);
  }

  private stopBlink(): void {
    if (this.blinkTimer >= 0) {
      clearInterval(this.blinkTimer);
      this.blinkTimer = -1;
    }
  }

  private detach(): void {
    if (this.ready) {
      this.session.onUpdate = () => {};
      this.ready = false;
    }
    this.stopBlink();
    this.session = new ShellSession();
  }

  onTickChanged(): void {
    if (!this.ready) {
      return;
    }
    this.note = this.session.note;
    this.screen = this.buildScreen();
    this.scroller.scrollEdge(Edge.Bottom);
  }

  private buildScreen(): string {
    if (!this.ready) {
      return '';
    }
    const n: number = this.session.model.lineCount();
    const first: number = Math.max(0, n - this.session.rows);
    const lines: string[] = [];
    for (let i: number = first; i < n; i++) {
      let line: string = '';
      for (const r of this.session.model.line(i)) {
        line += r.text;
      }
      lines.push(line);
    }
    // Draw the cursor into the visible text: a block cell is far more
    // reliable than an overlay in a scroll view, and it survives scrolling.
    const cl: number = this.session.model.cursorLine();
    const cc: number = this.session.model.cursorCol();
    if (this.cursorOn && cl >= first && cl < n && cc >= 0) {
      const row: number = cl - first;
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
    return lines.join('\n');
  }

  private focusSoon(): void {
    setTimeout(() => {
      this.focus();
    }, 150);
  }

  private focus(): void {
    try {
      this.getUIContext().getFocusController().requestFocus(this.rootId);
    } catch (e) {
      // Tapping the pane tries again.
    }
  }

  private isShiftCode(code: number): boolean {
    return code === KeyCode.KEYCODE_SHIFT_LEFT || code === KeyCode.KEYCODE_SHIFT_RIGHT;
  }

  private handleKey(e: KeyEvent): void {
    const code: number = e.keyCode;
    // Track Shift ourselves: on this platform getModifierKeyState() is not
    // reliable for hardware Shift, which made uppercase and shifted symbols
    // impossible to type.
    if (this.isShiftCode(code)) {
      this.shiftDown = e.type === KeyType.Down;
      return;
    }
    if (e.type !== KeyType.Down) {
      return;
    }
    const seq: string = keyBytes(e);
    if (seq.length > 0) {
      e.stopPropagation();
      this.send(seq);
      return;
    }
    // Text commits (IME) arrive as keyText; some input paths put the symbolic
    // key name ("KEYCODE_A") there, which must not reach the shell.
    const t: string | undefined = e.keyText;
    if (t !== undefined && t.length > 0 && !t.startsWith('KEYCODE_')) {
      let text: string = t;
      if (this.shiftDown && text.length === 1) {
        const c: number = text.charCodeAt(0);
        if (c >= 0x61 && c <= 0x7a) {
          text = text.toUpperCase();
        }
      }
      e.stopPropagation();
      this.send(text);
      return;
    }
    const printable: string = printableKey(e, this.shiftDown);
    if (printable.length > 0) {
      e.stopPropagation();
      this.send(printable);
    }
  }

  private send(s: string): void {
    if (!this.ready || s.length === 0) {
      return;
    }
    this.mgr.write(this.session, s);
    this.scroller.scrollEdge(Edge.Bottom);
  }

  private onSize(w: number, h: number): void {
    if (!this.ready || w <= 0 || h <= 0) {
      return;
    }
    const cols: number = Math.max(20, Math.floor(w / CHAR_W));
    const rows: number = Math.max(4, Math.floor(h / LINE_H));
    if (cols === this.session.cols && rows === this.session.rows) {
      return;
    }
    this.mgr.resize(this.session, cols, rows);
    this.sizeText = cols.toString() + 'x' + rows.toString();
    this.screen = this.buildScreen();
    this.scroller.scrollEdge(Edge.Bottom);
  }

  build() {
    Column() {
      Row() {
        Text(this.cwdText)
          .fontSize(11)
          .fontColor('#858585')
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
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
      .padding({ left: 10, right: 10, top: 3, bottom: 3 })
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
            .fontSize(13)
            .fontFamily('monospace')
            .lineHeight(LINE_H)
            .fontColor('#CCCCCC')
            .textAlign(TextAlign.Start)
            .width('100%')
            .padding({ left: 6, right: 6, top: 4 })
        }
        .layoutWeight(1)
        .width('100%')
        .align(Alignment.TopStart)
        .scrollBar(BarState.Auto)
        .onAreaChange((oldValue: Area, newValue: Area) => {
          this.onSize(Number(newValue.width), Number(newValue.height));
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
    .onClick(() => {
      this.focus();
    })
    .onKeyEvent((e: KeyEvent) => {
      this.handleKey(e);
    })
    .onBlur(() => {
      this.shiftDown = false;
    })
  }
}
