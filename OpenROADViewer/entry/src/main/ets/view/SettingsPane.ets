import {
  applyUiFontScale, saveFontSettings, DEFAULT_ALL_STAGES
} from '../common/FontSettings';
import {
  TerminalProfile, parseTerminalProfiles, serializeTerminalProfiles, saveTerminalProfiles
} from '../common/TerminalProfiles';
import {
  SK_EDITOR_FONT_FAMILY, SK_EDITOR_FONT_SIZE, SK_EDITOR_LINE_HEIGHT, SK_AUTO_SAVE,
  SK_TERMINAL_FONT_FAMILY, SK_TERMINAL_FONT_SIZE, SK_TERMINAL_LINE_HEIGHT,
  SK_TERMINAL_PROFILES, SK_UI_FONT_FAMILY, SK_UI_FONT_SIZE, SK_FLOW_AUTO_GUI,
  SK_FLOW_STAGES, SK_GUI_FONT_FAMILY, SK_GUI_FONT_SIZE, prepareSettingsJson,
  saveSettingsSnapshot, settingsFilePath
} from '../common/AppSettings';

const FONT_CHOICES: string[] = [
  'monospace',
  'HarmonyOS Sans',
  'HarmonyOS Sans SC',
  'HarmonyOS Sans TC',
  'HarmonyOS Sans Condensed',
  'Noto Sans CJK SC',
  'DejaVu Math TeX Gyre',
  'FZHeiT-SC-Regular',
  'FZKaiT-SC'
];

const STAGE_CHOICES: string[] = [
  'synth', 'floorplan', 'place', 'cts', 'route', 'finish'
];

function fontChoices(current: string): string[] {
  const list: string[] = FONT_CHOICES.slice();
  if (current.length > 0 && list.indexOf(current) < 0) {
    list.unshift(current);
  }
  return list;
}

function fontIndex(current: string): number {
  const idx: number = fontChoices(current).indexOf(current);
  return idx >= 0 ? idx : 0;
}

function fontOptions(current: string): SelectOption[] {
  const list: string[] = FONT_CHOICES.slice();
  if (current.length > 0 && list.indexOf(current) < 0) {
    list.unshift(current);
  }
  const out: SelectOption[] = [];
  for (const name of list) {
    out.push({ value: name });
  }
  return out;
}

@Component
export struct SettingsPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop rootPath: string = '';
  @Prop homePath: string = '';
  onChooseHome: () => void = () => {};
  onOpenFolder: () => void = () => {};
  onNewTerminal: () => void = () => {};
  onToggleTerminal: () => void = () => {};
  onToggleSidebar: () => void = () => {};
  onClearHistory: () => void = () => {};
  onOpenShortcuts: () => void = () => {};
  onOpenFile: (path: string) => void = (path: string) => {};

  @StorageLink('uiFontSize') uiFontSize: number = 13;
  @StorageLink('editorFontFamily') editorFontFamily: string = 'monospace';
  @StorageLink('editorFontSize') editorFontSize: number = 13;
  @StorageLink('editorLineHeight') editorLineHeight: number = 20;
  @StorageLink('autoSave') autoSave: boolean = false;
  @StorageLink('terminalFontFamily') terminalFontFamily: string = 'monospace';
  @StorageLink('terminalFontSize') terminalFontSize: number = 13;
  @StorageLink('terminalLineHeight') terminalLineHeight: number = 18;
  @StorageLink('terminalProfiles') terminalProfilesText: string = '';
  @StorageLink('flowAutoGui') flowAutoGui: boolean = false;
  @StorageLink('flowSelectedStages') flowSelectedStages: string = DEFAULT_ALL_STAGES;
  @StorageLink('guiFontFamily') guiFontFamily: string = 'HarmonyOS Sans';
  @StorageLink('guiFontSize') guiFontSize: number = 12;

  @State filter: string = '';
  @State scope: string = 'user';
  @State newTerminalName: string = '';
  @State newTerminalCommand: string = '';

  private matches(id: string, label: string, desc: string): boolean {
    const q: string = this.filter.trim().toLowerCase();
    if (q.length === 0) {
      return true;
    }
    return (id + ' ' + label + ' ' + desc).toLowerCase().indexOf(q) >= 0;
  }

  private categoryVisible(items: string[]): boolean {
    const q: string = this.filter.trim().toLowerCase();
    if (q.length === 0) {
      return true;
    }
    for (const s of items) {
      if (s.toLowerCase().indexOf(q) >= 0) {
        return true;
      }
    }
    return false;
  }

  private commit(): void {
    applyUiFontScale();
    saveFontSettings();
    saveTerminalProfiles();
    saveSettingsSnapshot(this.scope, this.rootPath);
  }

  private openSettingsJson(): void {
    const path: string = prepareSettingsJson(this.scope, this.rootPath);
    if (path.length > 0) {
      this.onOpenFile(path);
    }
  }

  private resetDefaults(): void {
    this.uiFontFamily = 'HarmonyOS Sans';
    this.uiFontSize = 13;
    this.editorFontFamily = 'monospace';
    this.editorFontSize = 13;
    this.editorLineHeight = 20;
    this.autoSave = false;
    this.terminalFontFamily = 'monospace';
    this.terminalFontSize = 13;
    this.terminalLineHeight = 18;
    this.terminalProfilesText = '';
    this.flowAutoGui = false;
    this.flowSelectedStages = DEFAULT_ALL_STAGES;
    this.guiFontFamily = 'HarmonyOS Sans';
    this.guiFontSize = 12;
    AppStorage.setOrCreate('autoSave', false);
    AppStorage.setOrCreate('flowAutoGui', false);
    AppStorage.setOrCreate('flowSelectedStages', DEFAULT_ALL_STAGES);
    this.commit();
  }

  private addCustomProfile(): void {
    const name: string = this.newTerminalName.trim();
    const cmd: string = this.newTerminalCommand.trim();
    if (name.length === 0 || cmd.length === 0) {
      return;
    }
    const list: TerminalProfile[] = parseTerminalProfiles(this.terminalProfilesText);
    let replaced: boolean = false;
    for (const p of list) {
      if (p.name === name) {
        p.command = cmd;
        replaced = true;
      }
    }
    if (!replaced) {
      const prof: TerminalProfile = new TerminalProfile();
      prof.name = name;
      prof.command = cmd;
      list.push(prof);
    }
    this.terminalProfilesText = serializeTerminalProfiles(list);
    this.newTerminalName = '';
    this.newTerminalCommand = '';
    this.commit();
  }

  private removeCustomProfile(name: string): void {
    const kept: TerminalProfile[] = [];
    for (const p of parseTerminalProfiles(this.terminalProfilesText)) {
      if (p.name !== name) {
        kept.push(p);
      }
    }
    this.terminalProfilesText = serializeTerminalProfiles(kept);
    this.commit();
  }

  private currentScopePath(): string {
    return settingsFilePath(this.scope, this.rootPath);
  }

  @Builder RowHead(label: string, desc: string, id: string) {
    Column() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(13)
        .fontColor('#E7E7E7')
        .width('100%')
      if (desc.length > 0) {
        Text(desc).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#9A9A9A')
          .width('100%')
          .margin({ top: 2 })
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      Text(id).fontFamily('monospace')
        .fontSize(10)
        .fontColor('#6F6F6F')
        .width('100%')
        .margin({ top: 3 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
    .padding({ right: 16 })
  }

  @Builder BoolCheck(value: boolean, onChange: (v: boolean) => void) {
    Row() {
      Stack() {
        if (value) {
          Text('\u2713').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#FFFFFF')
        }
      }
      .width(18)
      .height(18)
      .backgroundColor(value ? '#007ACC' : '#3C3C3C')
      .border({ width: 1, color: value ? '#007ACC' : '#5A5A5A' })
      .borderRadius(2)
    }
    .width(42)
    .height(28)
    .justifyContent(FlexAlign.End)
    .onClick(() => {
      onChange(!value);
    })
  }

  @Builder NumberInput(value: number, onChange: (v: number) => void) {
    TextInput({ text: value.toString() })
      .fontFamily(this.uiFontFamily)
      .fontSize('12vp')
      .fontColor('#E7E7E7')
      .backgroundColor('#3C3C3C')
      .height(28)
      .width(92)
      .padding({ left: 8, right: 8, top: 0, bottom: 0 })
      .border({ width: 1, color: '#4A4A4A' })
      .borderRadius(2)
      .onChange((v: string) => {
        const n: number = Number.parseInt(v.trim(), 10);
        if (!Number.isNaN(n) && n > 0) {
          onChange(n);
        }
      })
  }

  @Builder TextInputControl(value: string, placeholder: string, onChange: (v: string) => void) {
    TextInput({ text: value, placeholder: placeholder })
      .fontFamily(this.uiFontFamily)
      .fontSize('12vp')
      .fontColor('#E7E7E7')
      .placeholderColor('#6A6A6A')
      .backgroundColor('#3C3C3C')
      .height(28)
      .width(190)
      .padding({ left: 8, right: 8, top: 0, bottom: 0 })
      .border({ width: 1, color: '#4A4A4A' })
      .borderRadius(2)
      .onChange((v: string) => {
        onChange(v);
      })
  }

  @Builder SelectRow(label: string, desc: string, id: string, modified: boolean,
                     value: string, onChange: (v: string) => void) {
    Row() {
      if (modified) {
        Row()
          .width(3)
          .height('100%')
          .backgroundColor('#007ACC')
          .margin({ right: 8 })
      }
      this.RowHead(label, desc, id)
      Select(fontOptions(value))
        .selected(fontIndex(value))
        .value(value.length > 0 ? value : 'monospace')
        .font({ size: 12, family: value })
        .fontColor('#E7E7E7')
        .selectedOptionFont({ size: 12 })
        .selectedOptionFontColor('#FFFFFF')
        .backgroundColor('#3C3C3C')
        .height(28)
        .width(190)
        .border({ width: 1, color: '#4A4A4A' })
        .borderRadius(2)
        .onSelect((index: number, val: string) => {
          onChange(val);
        })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 9, bottom: 9 })
    .backgroundColor('#1E1E1E')
    .border({ width: { bottom: 1 }, color: '#2B2B2B' })
  }

  @Builder BoolRow(label: string, desc: string, id: string, modified: boolean,
                   value: boolean, onChange: (v: boolean) => void) {
    Row() {
      if (modified) {
        Row()
          .width(3)
          .height('100%')
          .backgroundColor('#007ACC')
          .margin({ right: 8 })
      }
      this.RowHead(label, desc, id)
      this.BoolCheck(value, onChange)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 9, bottom: 9 })
    .backgroundColor('#1E1E1E')
    .border({ width: { bottom: 1 }, color: '#2B2B2B' })
  }

  @Builder NumberRow(label: string, desc: string, id: string, modified: boolean,
                     value: number, onChange: (v: number) => void) {
    Row() {
      if (modified) {
        Row()
          .width(3)
          .height('100%')
          .backgroundColor('#007ACC')
          .margin({ right: 8 })
      }
      this.RowHead(label, desc, id)
      this.NumberInput(value, onChange)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 9, bottom: 9 })
    .backgroundColor('#1E1E1E')
    .border({ width: { bottom: 1 }, color: '#2B2B2B' })
  }

  @Builder TextRow(label: string, desc: string, id: string, modified: boolean,
                   value: string, placeholder: string, onChange: (v: string) => void) {
    Row() {
      if (modified) {
        Row()
          .width(3)
          .height('100%')
          .backgroundColor('#007ACC')
          .margin({ right: 8 })
      }
      this.RowHead(label, desc, id)
      this.TextInputControl(value, placeholder, onChange)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 9, bottom: 9 })
    .backgroundColor('#1E1E1E')
    .border({ width: { bottom: 1 }, color: '#2B2B2B' })
  }

  @Builder CategoryTitle(title: string) {
    Text(title).fontFamily(this.uiFontFamily)
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .fontColor('#CCCCCC')
      .width('100%')
      .padding({ left: 14, right: 14, top: 14, bottom: 6 })
      .backgroundColor('#1E1E1E')
  }

  @Builder ActionRow(label: string, desc: string, id: string, actionLabel: string,
                     run: () => void) {
    Row() {
      this.RowHead(label, desc, id)
      Text(actionLabel).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#E7E7E7')
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
        .backgroundColor('#3C3C3C')
        .border({ width: 1, color: '#4A4A4A' })
        .borderRadius(2)
        .onClick(() => {
          run();
        })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 9, bottom: 9 })
    .backgroundColor('#1E1E1E')
    .border({ width: { bottom: 1 }, color: '#2B2B2B' })
  }

  build() {
    Column() {
      Row() {
        TextInput({ text: this.filter, placeholder: 'Search settings' })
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
            this.openSettingsJson();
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
            this.resetDefaults();
          })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
      .backgroundColor('#252526')
      .border({ width: { bottom: 1 }, color: '#2B2B2B' })

      Row() {
        Text('User').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor(this.scope === 'user' ? '#FFFFFF' : '#A0A0A0')
          .padding({ left: 14, right: 14, top: 7, bottom: 7 })
          .border({
            width: { bottom: 2 },
            color: { bottom: this.scope === 'user' ? '#007ACC' : '#00000000' }
          })
          .onClick(() => {
            this.scope = 'user';
          })
        Text('Workspace').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor(this.rootPath.length === 0 ? '#555555'
            : (this.scope === 'workspace' ? '#FFFFFF' : '#A0A0A0'))
          .padding({ left: 14, right: 14, top: 7, bottom: 7 })
          .border({
            width: { bottom: 2 },
            color: { bottom: this.scope === 'workspace' ? '#007ACC' : '#00000000' }
          })
          .onClick(() => {
            if (this.rootPath.length > 0) {
              this.scope = 'workspace';
            }
          })
        Text(this.currentScopePath()).fontFamily('monospace')
          .fontSize(10)
          .fontColor('#6F6F6F')
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.End)
          .margin({ left: 12 })
      }
      .width('100%')
      .backgroundColor('#252526')
      .border({ width: { bottom: 1 }, color: '#2B2B2B' })

      Scroll() {
        Column() {
          Column() {
          if (this.matches(SK_EDITOR_FONT_FAMILY, 'Font Family', 'editor font')
              || this.matches(SK_EDITOR_FONT_SIZE, 'Font Size', 'editor font')
              || this.matches(SK_EDITOR_LINE_HEIGHT, 'Line Height', 'editor')
              || this.matches(SK_AUTO_SAVE, 'Auto Save', 'files save editor')) {
            this.CategoryTitle('Text Editor')
            if (this.matches(SK_EDITOR_FONT_FAMILY, 'Font Family', 'editor font')) {
              this.SelectRow('Font Family', 'Controls the font family of the editor.',
                SK_EDITOR_FONT_FAMILY, this.editorFontFamily !== 'monospace',
                this.editorFontFamily, (v: string) => {
                  this.editorFontFamily = v;
                  this.commit();
                })
            }
            if (this.matches(SK_EDITOR_FONT_SIZE, 'Font Size', 'editor font')) {
              this.NumberRow('Font Size', 'Controls the font size in pixels of the editor.',
                SK_EDITOR_FONT_SIZE, this.editorFontSize !== 13, this.editorFontSize,
                (v: number) => {
                  this.editorFontSize = v;
                  this.commit();
                })
            }
            if (this.matches(SK_EDITOR_LINE_HEIGHT, 'Line Height', 'editor')) {
              this.NumberRow('Line Height', 'Controls the line height of the editor. 0 = default.',
                SK_EDITOR_LINE_HEIGHT, this.editorLineHeight !== 20, this.editorLineHeight,
                (v: number) => {
                  this.editorLineHeight = v;
                  this.commit();
                })
            }
            if (this.matches(SK_AUTO_SAVE, 'Auto Save', 'files save editor')) {
              this.BoolRow('Auto Save', 'Automatically save modified files after a short delay.',
                SK_AUTO_SAVE, this.autoSave, this.autoSave, (v: boolean) => {
                  this.autoSave = v;
                  AppStorage.setOrCreate('autoSave', v);
                  this.commit();
                })
            }
          }

          if (this.matches(SK_TERMINAL_FONT_FAMILY, 'Terminal Font Family', 'terminal')
              || this.matches(SK_TERMINAL_FONT_SIZE, 'Terminal Font Size', 'terminal')
              || this.matches(SK_TERMINAL_LINE_HEIGHT, 'Terminal Line Height', 'terminal')
              || this.matches(SK_TERMINAL_PROFILES, 'Terminal Profiles', 'custom terminal')) {
            this.CategoryTitle('Terminal')
            if (this.matches(SK_TERMINAL_FONT_FAMILY, 'Terminal Font Family', 'terminal')) {
              this.SelectRow('Font Family', 'Controls the font family of the integrated terminal.',
                SK_TERMINAL_FONT_FAMILY, this.terminalFontFamily !== 'monospace',
                this.terminalFontFamily, (v: string) => {
                  this.terminalFontFamily = v;
                  this.commit();
                })
            }
            if (this.matches(SK_TERMINAL_FONT_SIZE, 'Terminal Font Size', 'terminal')) {
              this.NumberRow('Font Size', 'Controls the font size of the integrated terminal.',
                SK_TERMINAL_FONT_SIZE, this.terminalFontSize !== 13, this.terminalFontSize,
                (v: number) => {
                  this.terminalFontSize = v;
                  this.commit();
                })
            }
            if (this.matches(SK_TERMINAL_LINE_HEIGHT, 'Terminal Line Height', 'terminal')) {
              this.NumberRow('Line Height', 'Controls the line height of the integrated terminal.',
                SK_TERMINAL_LINE_HEIGHT, this.terminalLineHeight !== 18, this.terminalLineHeight,
                (v: number) => {
                  this.terminalLineHeight = v;
                  this.commit();
                })
            }
            if (this.matches(SK_TERMINAL_PROFILES, 'Terminal Profiles', 'custom terminal')) {
              this.ActionRow('Profiles', 'Custom terminals shown in the Terminal "+" menu. Configure in settings.json or add below.',
                SK_TERMINAL_PROFILES, 'Edit JSON', () => {
                  this.openSettingsJson();
                })
              ForEach(parseTerminalProfiles(this.terminalProfilesText), (p: TerminalProfile) => {
                Row() {
                  Column() {
                    Text(p.name).fontFamily(this.uiFontFamily)
                      .fontSize(12)
                      .fontColor('#E7E7E7')
                      .width('100%')
                    Text(p.command).fontFamily('monospace')
                      .fontSize(10)
                      .fontColor('#8A8A8A')
                      .width('100%')
                      .maxLines(1)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  .margin({ left: 14 })
                  Text('\u2715').fontFamily(this.uiFontFamily)
                    .fontSize(12)
                    .fontColor('#C0C0C0')
                    .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                    .onClick(() => {
                      this.removeCustomProfile(p.name);
                    })
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 6, bottom: 6 })
                .backgroundColor('#1E1E1E')
                .border({ width: { bottom: 1 }, color: '#2B2B2B' })
              }, (p: TerminalProfile) => p.name + ':' + p.command)
              Row() {
                TextInput({ text: this.newTerminalName, placeholder: 'Profile name' })
                  .fontFamily(this.uiFontFamily)
                  .fontSize('12vp')
                  .fontColor('#E7E7E7')
                  .placeholderColor('#6A6A6A')
                  .backgroundColor('#3C3C3C')
                  .height(28)
                  .width(160)
                  .padding({ left: 8, right: 8, top: 0, bottom: 0 })
                  .border({ width: 1, color: '#4A4A4A' })
                  .onChange((v: string) => {
                    this.newTerminalName = v;
                  })
                TextInput({ text: this.newTerminalCommand, placeholder: 'Command' })
                  .fontFamily(this.uiFontFamily)
                  .fontSize('12vp')
                  .fontColor('#E7E7E7')
                  .placeholderColor('#6A6A6A')
                  .backgroundColor('#3C3C3C')
                  .height(28)
                  .layoutWeight(1)
                  .padding({ left: 8, right: 8, top: 0, bottom: 0 })
                  .border({ width: 1, color: '#4A4A4A' })
                  .margin({ left: 8 })
                  .onChange((v: string) => {
                    this.newTerminalCommand = v;
                  })
                Text('Add').fontFamily(this.uiFontFamily)
                  .fontSize(12)
                  .fontColor('#FFFFFF')
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                  .backgroundColor('#0E639C')
                  .borderRadius(2)
                  .margin({ left: 8 })
                  .onClick(() => {
                    this.addCustomProfile();
                  })
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 8, bottom: 8 })
              .backgroundColor('#1E1E1E')
              .border({ width: { bottom: 1 }, color: '#2B2B2B' })
            }
          }

          if (this.matches(SK_UI_FONT_FAMILY, 'UI Font Family', 'workbench interface')
              || this.matches(SK_UI_FONT_SIZE, 'UI Font Size', 'workbench interface zoom')
              || this.matches('shortcuts', 'Keyboard Shortcuts', 'keybindings')) {
            this.CategoryTitle('Workbench')
            if (this.matches(SK_UI_FONT_FAMILY, 'UI Font Family', 'workbench interface')) {
              this.SelectRow('UI Font Family', 'Controls the font family of menus, panels and tabs.',
                SK_UI_FONT_FAMILY, this.uiFontFamily !== 'HarmonyOS Sans',
                this.uiFontFamily, (v: string) => {
                  this.uiFontFamily = v;
                  this.commit();
                })
            }
            if (this.matches(SK_UI_FONT_SIZE, 'UI Font Size', 'workbench interface zoom')) {
              this.NumberRow('UI Font Size', 'Controls the interface font scale.',
                SK_UI_FONT_SIZE, this.uiFontSize !== 13, this.uiFontSize, (v: number) => {
                  this.uiFontSize = v;
                  this.commit();
                })
            }
            if (this.matches('shortcuts', 'Keyboard Shortcuts', 'keybindings')) {
              this.ActionRow('Keyboard Shortcuts', 'Open and customise keybindings.',
                'shortcuts.open', 'Open', () => {
                  this.onOpenShortcuts();
                })
            }
          }

          if (this.matches(SK_FLOW_AUTO_GUI, 'Open Result In GUI', 'flow openroad gui')
              || this.matches(SK_FLOW_STAGES, 'Flow Stages', 'flow stages openroad')) {
            this.CategoryTitle('OpenROAD Flow')
            if (this.matches(SK_FLOW_AUTO_GUI, 'Open Result In GUI', 'flow openroad gui')) {
              this.BoolRow('Open Result In GUI', 'Automatically open the result in the GUI after a flow run.',
                SK_FLOW_AUTO_GUI, this.flowAutoGui, this.flowAutoGui, (v: boolean) => {
                  this.flowAutoGui = v;
                  AppStorage.setOrCreate('flowAutoGui', v);
                  this.commit();
                })
            }
            if (this.matches(SK_FLOW_STAGES, 'Flow Stages', 'flow stages openroad')) {
              this.TextRow('Selected Stages', 'Comma-separated flow stages used by the Run button.',
                SK_FLOW_STAGES, this.flowSelectedStages !== DEFAULT_ALL_STAGES,
                this.flowSelectedStages, STAGE_CHOICES.join(','), (v: string) => {
                  const parts: string[] = [];
                  for (const raw of v.split(',')) {
                    const t: string = raw.trim();
                    if (t.length > 0 && STAGE_CHOICES.indexOf(t) >= 0) {
                      parts.push(t);
                    }
                  }
                  this.flowSelectedStages = parts.join(',');
                  AppStorage.setOrCreate('flowSelectedStages', this.flowSelectedStages);
                  this.commit();
                })
            }
          }

          if (this.matches(SK_GUI_FONT_FAMILY, 'OpenROAD GUI Font Family', 'gui font')
              || this.matches(SK_GUI_FONT_SIZE, 'OpenROAD GUI Font Size', 'gui font')) {
            this.CategoryTitle('OpenROAD GUI')
            if (this.matches(SK_GUI_FONT_FAMILY, 'OpenROAD GUI Font Family', 'gui font')) {
              this.SelectRow('Font Family', 'Font family used by OpenROAD GUI windows.',
                SK_GUI_FONT_FAMILY, this.guiFontFamily !== 'HarmonyOS Sans',
                this.guiFontFamily, (v: string) => {
                  this.guiFontFamily = v;
                  this.commit();
                })
            }
            if (this.matches(SK_GUI_FONT_SIZE, 'OpenROAD GUI Font Size', 'gui font')) {
              this.NumberRow('Font Size', 'Font size in points used by OpenROAD GUI windows.',
                SK_GUI_FONT_SIZE, this.guiFontSize !== 12, this.guiFontSize, (v: number) => {
                  this.guiFontSize = v;
                  this.commit();
                })
            }
          }

          if (this.matches('workspace', 'Workspace', 'folder root home history sidebar')
              || this.matches('home', 'Home Folder', 'home')) {
            this.CategoryTitle('Workspace and Files')
            if (this.matches('workspace', 'Workspace Folder', 'folder root')) {
              this.ActionRow('Workspace Folder', this.rootPath.length > 0 ? this.rootPath : '(none)',
                'workspace.folder', 'Open Folder...', () => {
                  this.onOpenFolder();
                })
            }
            if (this.matches('home', 'Home Folder', 'home zshrc')) {
              this.ActionRow('Home Folder', this.homePath.length > 0 ? this.homePath
                : 'Not granted (needed for ~/.zshrc)', 'workspace.home',
                this.homePath.length > 0 ? 'Change' : 'Choose', () => {
                  this.onChooseHome();
                })
            }
            if (this.matches('workspace', 'Show / Hide Sidebar', 'sidebar')) {
              this.ActionRow('Show / Hide Sidebar', 'Toggle the explorer and history sidebar.',
                'workspace.sidebar', 'Toggle', () => {
                  this.onToggleSidebar();
                })
            }
            if (this.matches('workspace', 'Clear History', 'recent files history')) {
              this.ActionRow('Clear History', 'Clear recent files and folders.',
                'workspace.history', 'Clear', () => {
                  this.onClearHistory();
                })
            }
          }

          if (this.matches('about', 'About OpenRoad Studio', 'about version')) {
            this.CategoryTitle('About')
            this.ActionRow('OpenRoad Studio', 'HarmonyOS workbench for OpenROAD · version 1.0.0',
              'about.version', '', () => {})
          }
          }
          .width('100%')
          .constraintSize({ maxWidth: 980 })
          .padding({ bottom: 30 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.TopStart)
      .scrollBar(BarState.Auto)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#1E1E1E')
  }
}
