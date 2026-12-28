import { KeyCode } from '@kit.InputKit';
import { ShortcutDef, ShortcutStore, comboFromEvent } from '../common/Shortcuts';

function comboParts(combo: string): string[] {
  const out: string[] = [];
  if (combo.length === 0) {
    return out;
  }
  for (const part of combo.split('+')) {
    const t: string = part.trim();
    if (t.length > 0) {
      out.push(t);
    }
  }
  return out;
}

// VS Code / MKCode style keyboard shortcut editor: search at the top, a table
// with Command / Keybinding / When columns, inline key capture and JSON access.
@Component
export struct ShortcutsPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @StorageLink('shortcutsReloadTick') @Watch('onReloadTick') shortcutsReloadTick: number = 0;
  onOpenFile: (path: string) => void = (path: string) => {};

  @State defs: ShortcutDef[] = [];
  @State filter: string = '';
  @State capturing: string = '';
  @State capturingLabel: string = '';
  @State status: string = '';
  @State hoverAction: string = '';

  private allDefs: ShortcutDef[] = [];
  private ctrlDown: boolean = false;
  private shiftDown: boolean = false;
  private altDown: boolean = false;
  private rootId: string = 'shortcuts-root';

  aboutToAppear(): void {
    this.reload();
  }

  aboutToDisappear(): void {
    AppStorage.setOrCreate('shortcutCapture', false);
  }

  onReloadTick(): void {
    this.reload();
  }

  private reload(): void {
    this.allDefs = ShortcutStore.instance().defs();
    this.applyFilter();
  }

  private applyFilter(): void {
    const q: string = this.filter.trim().toLowerCase();
    const out: ShortcutDef[] = [];
    for (const d of this.allDefs) {
      if (q.length === 0
          || d.label.toLowerCase().indexOf(q) >= 0
          || d.action.toLowerCase().indexOf(q) >= 0
          || d.combo.toLowerCase().indexOf(q) >= 0) {
        out.push(d);
      }
    }
    out.sort((a: ShortcutDef, b: ShortcutDef): number => {
      if (a.label < b.label) return -1;
      if (a.label > b.label) return 1;
      if (a.action < b.action) return -1;
      return a.action > b.action ? 1 : 0;
    });
    this.defs = out;
  }

  private openKeybindingsJson(): void {
    const path: string = ShortcutStore.instance().prepareJsonFile();
    if (path.length > 0) {
      this.onOpenFile(path);
    }
  }

  private beginCapture(action: string, label: string): void {
    this.capturing = action;
    this.capturingLabel = label;
    this.status = '';
    AppStorage.setOrCreate('shortcutCapture', true);
    try {
      this.getUIContext().getFocusController().requestFocus(this.rootId);
    } catch (e) {
      // Tapping the page tries again.
    }
  }

  private cancelCapture(): void {
    this.capturing = '';
    this.capturingLabel = '';
    AppStorage.setOrCreate('shortcutCapture', false);
  }

  private onKey(e: KeyEvent): void {
    const code: number = e.keyCode;
    const down: boolean = e.type === KeyType.Down;
    if (code === KeyCode.KEYCODE_CTRL_LEFT || code === KeyCode.KEYCODE_CTRL_RIGHT) {
      this.ctrlDown = down;
      return;
    }
    if (code === KeyCode.KEYCODE_SHIFT_LEFT || code === KeyCode.KEYCODE_SHIFT_RIGHT) {
      this.shiftDown = down;
      return;
    }
    if (code === KeyCode.KEYCODE_ALT_LEFT || code === KeyCode.KEYCODE_ALT_RIGHT) {
      this.altDown = down;
      return;
    }
    if (!down || this.capturing.length === 0) {
      return;
    }
    e.stopPropagation();
    if (code === KeyCode.KEYCODE_ESCAPE) {
      this.cancelCapture();
      return;
    }
    const combo: string = comboFromEvent(this.ctrlDown, this.shiftDown, this.altDown, code);
    ShortcutStore.instance().setCombo(this.capturing, combo);
    this.status = this.capturingLabel + ' = ' + combo;
    this.cancelCapture();
    this.reload();
  }

  @Builder Kbd(part: string) {
    Text(part).fontFamily('monospace')
      .fontSize(11)
      .fontColor('#E7E7E7')
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      .backgroundColor('#33373B')
      .border({ width: 1, color: '#555B62' })
      .borderRadius(2)
      .margin({ right: 4 })
  }

  @Builder CommandRow(d: ShortcutDef) {
    Row() {
      Column() {
        Text(d.label).fontFamily(this.uiFontFamily)
          .fontSize(13)
          .fontColor('#E7E7E7')
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(d.action).fontFamily('monospace')
          .fontSize(10)
          .fontColor('#7A7A7A')
          .width('100%')
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .padding({ right: 12 })

      Row() {
        if (this.capturing === d.action) {
          Text('Press keys...').fontFamily('monospace')
            .fontSize(11)
            .fontColor('#E0A040')
            .padding({ left: 7, right: 7, top: 3, bottom: 3 })
            .backgroundColor('#2A2315')
            .border({ width: 1, color: '#E0A040' })
            .borderRadius(2)
        } else if (d.combo.length > 0) {
          ForEach(comboParts(d.combo), (part: string) => {
            this.Kbd(part)
          }, (part: string, index: number) => d.action + ':' + part + ':' + index.toString())
        } else {
          Text('—').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#6F6F6F')
        }
      }
      .width(210)

      Text('—').fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#6F6F6F')
        .width(82)

      Row() {
        if (this.capturing === d.action) {
          Text('Cancel').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#E7E7E7')
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .backgroundColor('#3C3C3C')
            .borderRadius(2)
            .onClick(() => {
              this.cancelCapture();
            })
        } else {
          Text('Change').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#4EA1E0')
            .padding({ left: 6, right: 6, top: 3, bottom: 3 })
            .onClick(() => {
              this.beginCapture(d.action, d.label);
            })
          if (d.combo.length > 0) {
            Text('\u2715').fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor(this.hoverAction === d.action ? '#D0D0D0' : '#5F5F5F')
              .padding({ left: 6, right: 6, top: 3, bottom: 3 })
              .margin({ left: 2 })
              .onClick(() => {
                ShortcutStore.instance().clearCombo(d.action);
                this.status = d.label + ' binding removed';
                this.reload();
              })
          }
        }
      }
      .width(118)
      .justifyContent(FlexAlign.End)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 8, bottom: 8 })
    .backgroundColor(this.hoverAction === d.action || this.capturing === d.action
      ? '#2A2D2E' : '#1E1E1E')
    .border({ width: { bottom: 1 }, color: '#2B2B2B' })
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.hoverAction = d.action;
      } else if (this.hoverAction === d.action) {
        this.hoverAction = '';
      }
    })
  }

  build() {
    Column() {
      Row() {
        TextInput({ text: this.filter, placeholder: 'Search keybindings' })
          .fontFamily(this.uiFontFamily)
          .fontSize('13vp')
          .fontColor('#E7E7E7')
          .placeholderColor('#8A8A8A')
          .backgroundColor('#3C3C3C')
          .height(28)
          .layoutWeight(1)
          .padding({ left: 10, right: 10, top: 0, bottom: 0 })
          .border({ width: 1, color: '#4A4A4A' })
          .borderRadius(2)
          .onChange((v: string) => {
            this.filter = v;
            this.applyFilter();
          })
        Text('{}').fontFamily('monospace')
          .fontSize(14)
          .fontColor('#C8C8C8')
          .width(28)
          .height(28)
          .textAlign(TextAlign.Center)
          .margin({ left: 8 })
          .backgroundColor('#2F2F2F')
          .border({ width: 1, color: '#454545' })
          .borderRadius(2)
          .onClick(() => {
            this.openKeybindingsJson();
          })
        Text('\u21BB').fontFamily(this.uiFontFamily)
          .fontSize(15)
          .fontColor('#C8C8C8')
          .width(28)
          .height(28)
          .textAlign(TextAlign.Center)
          .margin({ left: 6 })
          .backgroundColor('#2F2F2F')
          .border({ width: 1, color: '#454545' })
          .borderRadius(2)
          .onClick(() => {
            ShortcutStore.instance().resetDefaults();
            this.status = 'Defaults restored';
            this.cancelCapture();
            this.reload();
          })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
      .backgroundColor('#252526')
      .border({ width: { bottom: 1 }, color: '#2B2B2B' })

      if (this.capturing.length > 0) {
        Text('Press the new shortcut for "' + this.capturingLabel + '" (Esc cancels)')
          .fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#E0A040')
          .width('100%')
          .padding({ left: 14, right: 14, top: 6, bottom: 6 })
          .backgroundColor('#2A2315')
      }
      if (this.status.length > 0) {
        Text(this.status).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#9A9A9A')
          .width('100%')
          .padding({ left: 14, right: 14, top: 5, bottom: 5 })
          .backgroundColor('#252526')
      }

      Row() {
        Text('COMMAND').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#8A8A8A')
          .layoutWeight(1)
        Text('KEYBINDING').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#8A8A8A')
          .width(210)
        Text('WHEN').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#8A8A8A')
          .width(82)
        Text('').width(118)
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
      .backgroundColor('#252526')
      .border({ width: { bottom: 1 }, color: '#3A3A3A' })

      if (this.defs.length === 0) {
        Text('No commands found').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#8A8A8A')
          .width('100%')
          .padding({ left: 14, top: 14, bottom: 14 })
      } else {
        List() {
          ForEach(this.defs, (d: ShortcutDef) => {
            ListItem() {
              this.CommandRow(d)
            }
          }, (d: ShortcutDef) => d.action + ':' + d.combo + ':' + this.capturing)
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
      }
    }
    .id(this.rootId)
    .width('100%')
    .height('100%')
    .backgroundColor('#1E1E1E')
    .focusable(true)
    .defaultFocus(true)
    .onKeyEvent((e: KeyEvent) => {
      this.onKey(e);
    })
  }
}
