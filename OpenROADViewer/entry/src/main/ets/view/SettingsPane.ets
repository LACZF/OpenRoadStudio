import { applyUiFontScale, saveFontSettings } from '../common/FontSettings';
import {
  TerminalProfile, parseTerminalProfiles, serializeTerminalProfiles, saveTerminalProfiles
} from '../common/TerminalProfiles';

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

@Component
struct FontFamilyRow {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop label: string = '';
  @Prop value: string = '';
  onChange: (v: string) => void = (v: string) => {};

  private choices(): string[] {
    const list: string[] = FONT_CHOICES.slice();
    if (this.value.length > 0 && list.indexOf(this.value) < 0) {
      list.unshift(this.value);
    }
    return list;
  }

  private selectedIndex(): number {
    const list: string[] = this.choices();
    const idx: number = list.indexOf(this.value);
    return idx >= 0 ? idx : 0;
  }

  private selectOptions(): SelectOption[] {
    const list: string[] = this.choices();
    const opts: SelectOption[] = [];
    for (const name of list) {
      opts.push({ value: name });
    }
    return opts;
  }

  build() {
    Row() {
      Text(this.label).fontFamily(this.uiFontFamily)
        .fontSize(13)
        .fontColor('#E0E0E0')
        .width(120)
      Select(this.selectOptions())
        .selected(this.selectedIndex())
        .value(this.value.length > 0 ? this.value : 'monospace')
        .font({ size: 12, family: this.value })
        .fontColor('#E0E0E0')
        .selectedOptionFont({ size: 12, family: this.value })
        .selectedOptionFontColor('#FFFFFF')
        .backgroundColor('#1E1E1E')
        .height(28)
        .layoutWeight(1)
        .onSelect((index: number, value: string) => {
          this.onChange(value);
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
  }
}

@Component
struct FontNumberRow {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop label: string = '';
  @Prop value: number = 13;
  @Prop min: number = 8;
  @Prop max: number = 32;
  onDec: () => void = () => {};
  onInc: () => void = () => {};

  build() {
    Row() {
      Text(this.label).fontFamily(this.uiFontFamily)
        .fontSize(13)
        .fontColor('#E0E0E0')
        .layoutWeight(1)
      Text('\u2212').fontFamily(this.uiFontFamily)
        .fontSize(16)
        .fontColor(this.value > this.min ? '#E0E0E0' : '#555555')
        .width(30)
        .height(26)
        .textAlign(TextAlign.Center)
        .backgroundColor('#333333')
        .borderRadius(3)
        .margin({ right: 6 })
        .onClick(() => {
          if (this.value > this.min) {
            this.onDec();
          }
        })
      Text(this.value.toString()).fontFamily(this.uiFontFamily)
        .fontSize(13)
        .fontColor('#FFFFFF')
        .width(38)
        .textAlign(TextAlign.Center)
      Text('+').fontFamily(this.uiFontFamily)
        .fontSize(16)
        .fontColor(this.value < this.max ? '#E0E0E0' : '#555555')
        .width(30)
        .height(26)
        .textAlign(TextAlign.Center)
        .backgroundColor('#333333')
        .borderRadius(3)
        .margin({ left: 6 })
        .onClick(() => {
          if (this.value < this.max) {
            this.onInc();
          }
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
  }
}

// The Settings tab.  It mirrors the useful entries of the MKCode/VS Code
// Manage menu without any account/login surface.
@Component
export struct SettingsPane {
  @StorageLink('uiFontFamily') @Watch('saveFonts') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop rootPath: string = '';
  @Prop homePath: string = '';
  onChooseHome: () => void = () => {};
  onOpenFolder: () => void = () => {};
  onNewTerminal: () => void = () => {};
  onToggleTerminal: () => void = () => {};
  onToggleSidebar: () => void = () => {};
  onClearHistory: () => void = () => {};
  onOpenShortcuts: () => void = () => {};

  @StorageLink('editorFontFamily') @Watch('saveFonts') editorFontFamily: string = 'monospace';
  @StorageLink('editorFontSize') @Watch('saveFonts') editorFontSize: number = 13;
  @StorageLink('editorLineHeight') @Watch('saveFonts') editorLineHeight: number = 20;
  @StorageLink('terminalFontFamily') @Watch('saveFonts') terminalFontFamily: string = 'monospace';
  @StorageLink('terminalFontSize') @Watch('saveFonts') terminalFontSize: number = 13;
  @StorageLink('terminalLineHeight') @Watch('saveFonts') terminalLineHeight: number = 18;
  @StorageLink('guiFontFamily') @Watch('saveFonts') guiFontFamily: string = 'HarmonyOS Sans';
  @StorageLink('guiFontSize') @Watch('saveFonts') guiFontSize: number = 12;
  @StorageLink('uiFontSize') @Watch('onUiFontSizeChanged') uiFontSize: number = 13;
  @StorageLink('terminalProfiles') terminalProfilesText: string = '';
  @State newTerminalName: string = '';
  @State newTerminalCommand: string = '';

  private saveFonts(): void {
    saveFontSettings();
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
    saveTerminalProfiles();
    this.newTerminalName = '';
    this.newTerminalCommand = '';
  }

  private removeCustomProfile(name: string): void {
    const kept: TerminalProfile[] = [];
    for (const p of parseTerminalProfiles(this.terminalProfilesText)) {
      if (p.name !== name) {
        kept.push(p);
      }
    }
    this.terminalProfilesText = serializeTerminalProfiles(kept);
    saveTerminalProfiles();
  }

  private onUiFontSizeChanged(): void {
    applyUiFontScale();
    saveFontSettings();
  }

  private resetDefaults(): void {
    this.uiFontFamily = 'HarmonyOS Sans';
    this.uiFontSize = 13;
    this.editorFontFamily = 'monospace';
    this.editorFontSize = 13;
    this.editorLineHeight = 20;
    this.terminalFontFamily = 'monospace';
    this.terminalFontSize = 13;
    this.terminalLineHeight = 18;
    this.guiFontFamily = 'HarmonyOS Sans';
    this.guiFontSize = 12;
    AppStorage.setOrCreate('flowAutoGui', false);
    AppStorage.setOrCreate('flowSelectedStages', 'synth,floorplan,place,cts,route,finish');
    applyUiFontScale();
    saveFontSettings();
  }

  @Builder Section(title: string) {
    Text(title).fontFamily(this.uiFontFamily)
      .fontSize(12)
      .fontColor('#9D9D9D')
      .width('100%')
      .padding({ left: 16, top: 18, bottom: 6 })
  }

  @Builder SettingRow(label: string, value: string, action: string, run: () => void) {
    Column() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(13)
        .fontColor('#E0E0E0')
        .width('100%')
      Text(value).fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor('#858585')
        .width('100%')
        .margin({ top: 3 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
    if (action.length > 0) {
      Text(action).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#4EA1E0')
        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
        .onClick(run)
    }
  }

  build() {
    Column() {
      Row() {
        Text('\u2699').fontFamily(this.uiFontFamily)
          .fontSize(18)
          .fontColor('#CCCCCC')
          .margin({ right: 8 })
        Text('Settings').fontFamily(this.uiFontFamily)
          .fontSize(18)
          .fontColor('#E0E0E0')
          .layoutWeight(1)
        Text('Restore defaults').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#4EA1E0')
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .backgroundColor('#2D2D2D')
          .borderRadius(3)
          .onClick(() => {
            this.resetDefaults();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 6 })

      Scroll() {
        Column() {
          this.Section('WORKBENCH UI')
          Column() {
            FontFamilyRow({
              label: 'Font family',
              value: this.uiFontFamily,
              onChange: (v: string) => {
                this.uiFontFamily = v;
              }
            })
            FontNumberRow({
              label: 'Font size',
              value: this.uiFontSize,
              min: 2,
              max: 32,
              onDec: () => {
                this.uiFontSize = this.uiFontSize - 1;
              },
              onInc: () => {
                this.uiFontSize = this.uiFontSize + 1;
              }
            })
            Text('Applies to menus, side panels, tabs and buttons. "Restore defaults" resets all font settings.')
              .fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor('#858585')
              .width('100%')
              .padding({ left: 16, right: 16, bottom: 10 })
          }
          .width('100%')
          .backgroundColor('#252526')
          .border({ width: { top: 1, bottom: 1 }, color: '#2B2B2B' })

          this.Section('EDITOR')
          Column() {
            FontFamilyRow({
              label: 'Font family',
              value: this.editorFontFamily,
              onChange: (v: string) => {
                this.editorFontFamily = v;
              }
            })
            FontNumberRow({
              label: 'Font size',
              value: this.editorFontSize,
              min: 2,
              max: 32,
              onDec: () => {
                this.editorFontSize = this.editorFontSize - 1;
              },
              onInc: () => {
                this.editorFontSize = this.editorFontSize + 1;
              }
            })
            FontNumberRow({
              label: 'Line height',
              value: this.editorLineHeight,
              min: 12,
              max: 48,
              onDec: () => {
                this.editorLineHeight = this.editorLineHeight - 1;
              },
              onInc: () => {
                this.editorLineHeight = this.editorLineHeight + 1;
              }
            })
          }
          .width('100%')
          .backgroundColor('#252526')
          .border({ width: { top: 1, bottom: 1 }, color: '#2B2B2B' })

          this.Section('TERMINAL')
          Column() {
            Row() {
              this.SettingRow('Terminal shell', 'zsh (bundled with the app, falls back to /system/bin/sh)', '', () => {})
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            Row() {
              this.SettingRow('New terminal', 'Open a shell in the current folder', 'New', () => {
                this.onNewTerminal();
              })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            Row() {
              this.SettingRow('Show / hide terminal', 'Toggle the bottom panel', 'Toggle', () => {
                this.onToggleTerminal();
              })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            FontFamilyRow({
              label: 'Font family',
              value: this.terminalFontFamily,
              onChange: (v: string) => {
                this.terminalFontFamily = v;
              }
            })
            FontNumberRow({
              label: 'Font size',
              value: this.terminalFontSize,
              min: 2,
              max: 32,
              onDec: () => {
                this.terminalFontSize = this.terminalFontSize - 1;
              },
              onInc: () => {
                this.terminalFontSize = this.terminalFontSize + 1;
              }
            })
            FontNumberRow({
              label: 'Line height',
              value: this.terminalLineHeight,
              min: 10,
              max: 48,
              onDec: () => {
                this.terminalLineHeight = this.terminalLineHeight - 1;
              },
              onInc: () => {
                this.terminalLineHeight = this.terminalLineHeight + 1;
              }
            })
          }
          .width('100%')
          .backgroundColor('#252526')
          .border({ width: { top: 1, bottom: 1 }, color: '#2B2B2B' })

          this.Section('CUSTOM TERMINALS')
          Column() {
            ForEach(parseTerminalProfiles(this.terminalProfilesText), (p: TerminalProfile) => {
              Row() {
                Column() {
                  Text(p.name).fontFamily(this.uiFontFamily)
                    .fontSize(13)
                    .fontColor('#E0E0E0')
                    .width('100%')
                  Text(p.command).fontFamily(this.uiFontFamily)
                    .fontSize(11)
                    .fontColor('#858585')
                    .width('100%')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Text('Remove').fontFamily(this.uiFontFamily)
                  .fontSize(12)
                  .fontColor('#E06C6C')
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                  .onClick(() => {
                    this.removeCustomProfile(p.name);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            }, (p: TerminalProfile) => p.name + ':' + p.command)
            Row() {
              TextInput({ text: this.newTerminalName, placeholder: 'Name' })
                .fontFamily(this.uiFontFamily)
                .fontSize('12vp')
                .fontColor('#E0E0E0')
                .placeholderColor('#6A6A6A')
                .backgroundColor('#1E1E1E')
                .height(32)
                .width(180)
                .padding({ left: 8, right: 8, top: 0, bottom: 0 })
                .onChange((v: string) => {
                  this.newTerminalName = v;
                })
              TextInput({ text: this.newTerminalCommand, placeholder: 'Command (e.g. python3 -i)' })
                .fontFamily(this.uiFontFamily)
                .fontSize('12vp')
                .fontColor('#E0E0E0')
                .placeholderColor('#6A6A6A')
                .backgroundColor('#1E1E1E')
                .height(32)
                .layoutWeight(1)
                .padding({ left: 8, right: 8, top: 0, bottom: 0 })
                .margin({ left: 8 })
                .onChange((v: string) => {
                  this.newTerminalCommand = v;
                })
              Text('Add').fontFamily(this.uiFontFamily)
                .fontSize(12)
                .fontColor('#4EA1E0')
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .margin({ left: 8 })
                .onClick(() => {
                  this.addCustomProfile();
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            Text('Custom terminals appear in the Terminal "+" menu. The command runs in the bundled zsh inside a PTY.')
              .fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor('#858585')
              .width('100%')
              .padding({ left: 16, right: 16, bottom: 10 })
          }
          .width('100%')
          .backgroundColor('#252526')
          .border({ width: { top: 1, bottom: 1 }, color: '#2B2B2B' })

          this.Section('OPENROAD GUI')
          Column() {
            FontFamilyRow({
              label: 'Font family',
              value: this.guiFontFamily,
              onChange: (v: string) => {
                this.guiFontFamily = v;
              }
            })
            FontNumberRow({
              label: 'Font size (pt)',
              value: this.guiFontSize,
              min: 2,
              max: 28,
              onDec: () => {
                this.guiFontSize = this.guiFontSize - 1;
              },
              onInc: () => {
                this.guiFontSize = this.guiFontSize + 1;
              }
            })
            Text('Applied to newly opened OpenROAD GUI windows (same as its Application font setting). System fonts include HarmonyOS Sans, HarmonyOS Sans SC and monospace.').fontFamily(this.uiFontFamily)
              .fontSize(11)
              .fontColor('#858585')
              .width('100%')
              .padding({ left: 16, right: 16, bottom: 10 })
          }
          .width('100%')
          .backgroundColor('#252526')
          .border({ width: { top: 1, bottom: 1 }, color: '#2B2B2B' })

          this.Section('WORKSPACE AND FILES')
          Column() {
            Row() {
              this.SettingRow('Explorer root', this.rootPath.length > 0 ? this.rootPath : '(none)',
                'Change', () => {
                  this.onOpenFolder();
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            Row() {
              this.SettingRow('Home folder access',
                this.homePath.length > 0 ? this.homePath : 'Not granted (needed for ~/.zshrc)',
                this.homePath.length > 0 ? 'Change' : 'Choose', () => {
                  this.onChooseHome();
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            Row() {
              this.SettingRow('Show / hide sidebar', 'Explorer and history', 'Toggle', () => {
                this.onToggleSidebar();
              })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          }
          .width('100%')
          .backgroundColor('#252526')
          .border({ width: { top: 1, bottom: 1 }, color: '#2B2B2B' })

          this.Section('HISTORY')
          Column() {
            Row() {
              this.SettingRow('Recent files and folders', 'Stored in preferences', 'Clear', () => {
                this.onClearHistory();
              })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          }
          .width('100%')
          .backgroundColor('#252526')
          .border({ width: { top: 1, bottom: 1 }, color: '#2B2B2B' })

          this.Section('KEYBOARD SHORTCUTS')
          Column() {
            Row() {
              this.SettingRow('Keyboard shortcuts', 'Configure each command individually',
                'Open', () => {
                  this.onOpenShortcuts();
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          }
          .width('100%')
          .backgroundColor('#252526')
          .border({ width: { top: 1, bottom: 1 }, color: '#2B2B2B' })

          this.Section('ABOUT')
          Column() {
            Row() {
              this.SettingRow('OpenRoad Studio', 'HarmonyOS workbench for OpenROAD · version 1.0.0', '', () => {})
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            Row() {
              this.SettingRow('No account required', 'Settings and files stay on this device', '', () => {})
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          }
          .width('100%')
          .backgroundColor('#252526')
          .border({ width: { top: 1, bottom: 1 }, color: '#2B2B2B' })
        }
        .width('100%')
        .padding({ left: 20, right: 20, bottom: 30 })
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
