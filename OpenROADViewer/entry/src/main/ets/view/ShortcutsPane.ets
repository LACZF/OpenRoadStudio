import { KeyCode } from '@kit.InputKit';
import { ShortcutDef, ShortcutStore, comboFromEvent } from '../common/Shortcuts';

// MKCode/VSCode style keyboard shortcut editor: one row per command, and a
// "Change" button that captures the next key combination.
@Component
export struct ShortcutsPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @State defs: ShortcutDef[] = [];
  @State capturing: string = '';
  @State capturingLabel: string = '';
  @State status: string = '';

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

  private reload(): void {
    this.defs = ShortcutStore.instance().defs();
  }

  private beginCapture(action: string, label: string): void {
    this.capturing = action;
    this.capturingLabel = label;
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

  private isMod(code: number): boolean {
    return code === KeyCode.KEYCODE_CTRL_LEFT || code === KeyCode.KEYCODE_CTRL_RIGHT
      || code === KeyCode.KEYCODE_SHIFT_LEFT || code === KeyCode.KEYCODE_SHIFT_RIGHT
      || code === KeyCode.KEYCODE_ALT_LEFT || code === KeyCode.KEYCODE_ALT_RIGHT;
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

  @Builder Row(def: ShortcutDef) {
    Row() {
      Column() {
        Text(def.label).fontFamily(this.uiFontFamily)
          .fontSize(13)
          .fontColor('#E0E0E0')
          .width('100%')
        Text(def.action).fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#707070')
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text(this.capturing === def.action ? 'Press keys...' : def.combo)
        .fontSize(12)
        .fontFamily('monospace')
        .fontColor(this.capturing === def.action ? '#E0A040' : '#9CC7F0')
        .margin({ left: 10, right: 12 })
      Text(this.capturing === def.action ? 'Cancel' : 'Change').fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#4EA1E0')
        .padding({ left: 8, right: 8, top: 5, bottom: 5 })
        .onClick(() => {
          if (this.capturing === def.action) {
            this.cancelCapture();
          } else {
            this.beginCapture(def.action, def.label);
          }
        })
    }
    .width('100%')
    .padding({ left: 16, right: 12, top: 8, bottom: 8 })
  }

  build() {
    Column() {
      Row() {
        Text('\u2328').fontFamily(this.uiFontFamily)
          .fontSize(18)
          .fontColor('#CCCCCC')
          .margin({ right: 8 })
        Text('Keyboard Shortcuts').fontFamily(this.uiFontFamily)
          .fontSize(18)
          .fontColor('#E0E0E0')
          .layoutWeight(1)
        Text('Reset defaults').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#4EA1E0')
          .padding(8)
          .onClick(() => {
            ShortcutStore.instance().resetDefaults();
            this.status = 'Defaults restored';
            this.cancelCapture();
            this.reload();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 12, top: 14, bottom: 8 })

      if (this.capturing.length > 0) {
        Text('Press the new shortcut for "' + this.capturingLabel + '" (Esc cancels)').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#E0A040')
          .width('100%')
          .padding({ left: 16, right: 16, top: 6, bottom: 6 })
          .backgroundColor('#2A2315')
      }
      if (this.status.length > 0) {
        Text(this.status).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#858585')
          .width('100%')
          .padding({ left: 16, right: 16, top: 4, bottom: 4 })
      }

      List() {
        ForEach(this.defs, (d: ShortcutDef) => {
          ListItem() {
            this.Row(d)
          }
        }, (d: ShortcutDef) => d.action)
      }
      .layoutWeight(1)
      .width('100%')
      .divider({ strokeWidth: 1, color: '#2B2B2B' })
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
