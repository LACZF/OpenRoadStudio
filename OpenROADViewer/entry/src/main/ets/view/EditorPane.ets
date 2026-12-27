import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { KeyCode } from '@kit.InputKit';
import { encodeUtf8 } from '../common/HostProtocol';
import { LocalError, LocalRead, readFile, writeFile } from '../common/LocalFs';
import { SessionManager } from '../model/SessionManager';

const TAG: string = 'ORStudio';
// Above this the TextArea gets slow; above the second one the file is only
// shown, never edited, so an accidental tap cannot rewrite a 100 MB log.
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

@Component
export struct EditorPane {
  @Prop @Watch('onTabChanged') tabId: string = '';
  @Prop @Watch('onTabChanged') path: string = '';
  // The File > Save menu bumps this counter.
  @StorageLink('saveTick') @Watch('onSaveTick') saveTick: number = 0;
  @StorageLink('editorFontFamily') editorFontFamily: string = 'monospace';
  @StorageLink('editorFontSize') editorFontSize: number = 13;
  @StorageLink('editorLineHeight') editorLineHeight: number = 20;

  @State loaded: boolean = false;
  @State readOnly: boolean = false;
  @State preview: string = '';
  @State status: string = '';
  @State lines: number = 0;
  // The TextArea takes its content from a state variable: a plain field read
  // once at creation left the file looking empty.
  @State docText: string = '';

  private draft: string = '';
  private mtime: number = 0;
  private mgr: SessionManager = SessionManager.instance();

  aboutToAppear(): void {
    this.load();
  }

  onSaveTick(): void {
    this.save(false);
  }

  // Switching between two editors reuses this component: reload instead of
  // showing the previous file.
  onTabChanged(): void {    this.loaded = false;
    this.readOnly = false;
    this.preview = '';
    this.draft = '';
    this.docText = '';
    this.mtime = 0;
    this.lines = 0;
    this.status = '';
    this.load();
  }

  private load(): void {
    if (this.path.length === 0) {
      return;
    }
    this.status = 'opening...';
    try {
      const r: LocalRead = readFile(this.path, MAX_READ);
      const text: string = decode(r.data);
      hilog.info(0x0000, TAG, 'opened %{public}s (%{public}d bytes)',
        this.path, r.data.byteLength);
      this.mtime = r.mtime;
      this.loaded = true;
      this.lines = countLines(text);
      const tooBig: boolean = r.truncated || r.data.byteLength > MAX_EDIT;
      if (tooBig) {
        this.readOnly = true;
        this.preview = this.firstLines(text);
        this.status = r.truncated ? 'large file: read only (truncated)' : 'large file: read only';
      } else {
        this.draft = text;
        this.docText = text;
        this.status = this.lines.toString() + ' lines';
      }
      this.mgr.setDirty(this.tabId, false);
    } catch (e) {
      const err: LocalError = e as LocalError;
      this.loaded = true;
      this.readOnly = true;
      this.status = 'cannot open: ' + err.message;
      hilog.warn(0x0000, TAG, 'open failed %{public}s', this.path);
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

  private save(force: boolean): void {
    if (!this.loaded || this.readOnly) {
      return;
    }
    const ifMtime: number = force ? 0 : this.mtime;
    try {
      const mt: number = writeFile(this.path, ifMtime, encodeUtf8(this.draft));
      this.mtime = mt;
      this.mgr.setDirty(this.tabId, false);
      this.status = 'saved';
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

  private markDirty(): void {
    this.mgr.setDirty(this.tabId, true);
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
        Button('Save')
          .fontSize(11)
          .fontColor('#FFFFFF')
          .height(22)
          .borderRadius(2)
          .backgroundColor('#0E639C')
          .enabled(this.loaded && !this.readOnly)
          .onClick(() => {
            this.save(false);
          })
      }
      .width('100%')
      .padding({ left: 10, right: 6, top: 4, bottom: 4 })
      .backgroundColor('#1E1E1E')

      if (this.readOnly) {
        Scroll() {
          Text(this.preview)
            .fontSize(this.editorFontSize.toString() + 'vp')
            .fontFamily(this.editorFontFamily.length > 0 ? this.editorFontFamily : 'monospace')
            .lineHeight(this.editorLineHeight.toString() + 'vp')
            .fontColor('#D0D0D0')
            .textAlign(TextAlign.Start)
            .width('100%')
            .padding(10)
        }
        .layoutWeight(1)
        .align(Alignment.TopStart)
      } else {
        TextArea({ text: this.docText, placeholder: 'Empty file' })
          .fontSize(this.editorFontSize.toString() + 'vp')
          .fontFamily(this.editorFontFamily.length > 0 ? this.editorFontFamily : 'monospace')
          .fontColor('#D0D0D0')
          .backgroundColor('#1E1E1E')
          .placeholderColor('#606060')
          .layoutWeight(1)
          .width('100%')
          .padding(10)
          .onChange((v: string) => {
            this.draft = v;
            this.lines = countLines(v);
            // Filling the field with the file fires onChange too; only a
            // change away from the file on disk makes the tab dirty.
            if (v !== this.docText) {
              this.markDirty();
            }
          })
          .onKeyEvent((e: KeyEvent) => {
            if (e.type !== KeyType.Down || e.keyCode !== KeyCode.KEYCODE_S) {
              return;
            }
            const mod: ((keys: Array<string>) => boolean) | undefined =
              e.getModifierKeyState;
            if (mod !== undefined && mod(['ctrl'])) {
              e.stopPropagation();
              this.save(false);
            }
          })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#1E1E1E')
  }
}
