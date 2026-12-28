import { TabItem, TabKind } from '../model/TabItem';

function fileExt(path: string, title: string): string {
  const src: string = path.length > 0 ? path : title;
  const slash: number = src.lastIndexOf('/');
  const base: string = slash >= 0 ? src.substring(slash + 1) : src;
  const low: string = base.toLowerCase();
  if (low === 'makefile' || low === 'gnumakefile') {
    return 'makefile';
  }
  const dot: number = low.lastIndexOf('.');
  if (dot <= 0 || dot >= low.length - 1) {
    return '';
  }
  return low.substring(dot + 1);
}

function kindGlyph(kind: string, title: string, path: string): string {
  if (kind === TabKind.TERM) {
    return '\u276F';
  }
  if (kind === TabKind.GIT) {
    return 'GIT';
  }
  if (kind === TabKind.DIFF) {
    return '\u00B1';
  }
  if (kind === TabKind.GUI) {
    return 'GUI';
  }
  if (kind === TabKind.SETTINGS) {
    return '\u2699';
  }
  if (kind === TabKind.SHORTCUTS) {
    return '\u2328';
  }
  if (kind === TabKind.HELP) {
    return '?';
  }
  if (kind === TabKind.SCHEMATIC) {
    return 'SVG';
  }
  const ext: string = fileExt(path, title);
  switch (ext) {
    case 'ets': return 'ETS';
    case 'ts': case 'tsx': return 'TS';
    case 'js': case 'jsx': case 'mjs': case 'cjs': return 'JS';
    case 'json': case 'json5': return 'JSON';
    case 'md': case 'markdown': return 'MD';
    case 'c': case 'h': return 'C';
    case 'cc': case 'cpp': case 'cxx': case 'hpp': case 'hh': return 'C++';
    case 'py': return 'PY';
    case 'tcl': return 'TCL';
    case 'v': case 'sv': case 'svh': return 'V';
    case 'sh': case 'zsh': case 'bash': return 'SH';
    case 'yaml': case 'yml': return 'YML';
    case 'xml': return 'XML';
    case 'html': case 'htm': return '<>';
    case 'css': case 'scss': case 'less': return 'CSS';
    case 'svg': return 'SVG';
    case 'makefile': case 'mk': return 'MK';
    case 'cmake': return 'CM';
    case 'diff': case 'patch': return '\u00B1';
    case 'txt': case 'log': return 'TXT';
    default: return 'TXT';
  }
}

function kindColor(kind: string, title: string, path: string): string {
  if (kind === TabKind.TERM) {
    return '#4EC9B0';
  }
  if (kind === TabKind.GIT) {
    return '#E06C75';
  }
  if (kind === TabKind.DIFF) {
    return '#C586C0';
  }
  if (kind === TabKind.GUI) {
    return '#4EA1E0';
  }
  if (kind === TabKind.SETTINGS) {
    return '#CCCCCC';
  }
  if (kind === TabKind.SHORTCUTS) {
    return '#CCCCCC';
  }
  if (kind === TabKind.HELP) {
    return '#C586C0';
  }
  if (kind === TabKind.SCHEMATIC) {
    return '#E06C75';
  }
  const ext: string = fileExt(path, title);
  switch (ext) {
    case 'ets': return '#4EC9B0';
    case 'ts': case 'tsx': return '#3178C6';
    case 'js': case 'jsx': case 'mjs': case 'cjs': return '#E8C547';
    case 'json': case 'json5': return '#CBCB41';
    case 'md': case 'markdown': return '#4EA1E0';
    case 'c': case 'h': case 'cc': case 'cpp': case 'cxx': case 'hpp': case 'hh':
      return '#6295CB';
    case 'py': return '#4B8BBE';
    case 'tcl': return '#E4A64A';
    case 'v': case 'sv': case 'svh': return '#22AD85';
    case 'sh': case 'zsh': case 'bash': return '#89E051';
    case 'yaml': case 'yml': return '#CBCB41';
    case 'xml': case 'html': case 'htm': case 'svg': return '#E34C26';
    case 'css': case 'scss': case 'less': return '#42A5F5';
    case 'makefile': case 'mk': case 'cmake': return '#6A9955';
    case 'diff': case 'patch': return '#C586C0';
    default: return '#A0A0A0';
  }
}

function isBadge(kind: string): boolean {
  return kind === TabKind.EDITOR || kind === TabKind.GIT || kind === TabKind.GUI
    || kind === TabKind.SCHEMATIC;
}

// The tab strip entry.  @ObjectLink is what makes the dirty dot appear without
// rebuilding the page (and the editor inside it) on every keystroke.
@Component
export struct TabChip {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @ObjectLink item: TabItem;
  @Prop active: boolean;
  onPick: (id: string) => void = (id: string) => {};
  onClose: (id: string) => void = (id: string) => {};
  onContext: (id: string, x: number, y: number) => void = (id: string, x: number, y: number) => {};

  build() {
    Row() {
      Text(kindGlyph(this.item.kind, this.item.title, this.item.path))
        .fontSize(isBadge(this.item.kind) ? 8 : 12)
        .fontFamily('monospace')
        .fontWeight(FontWeight.Bold)
        .fontColor(kindColor(this.item.kind, this.item.title, this.item.path))
        .width(26)
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .backgroundColor(this.active ? '#2E2E2E' : '#383838')
        .borderRadius(3)
        .margin({ right: 6 })
      Text(this.item.title).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor(this.active ? '#FFFFFF' : '#969696')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 180 })
      if (this.item.dirty) {
        Text('\u25CF').fontFamily(this.uiFontFamily)
          .fontSize(9)
          .fontColor('#E0E0E0')
          .margin({ left: 6 })
      }
      Text('\u2715').fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor(this.active ? '#CCCCCC' : '#7A7A7A')
        .margin({ left: 8 })
        .padding({ left: 4, right: 4 })
        .onClick(() => {
          this.onClose(this.item.id);
        })
    }
    .height('100%')
    .padding({ left: 10, right: 6 })
    .backgroundColor(this.active ? '#1E1E1E' : '#2D2D2D')
    .border({
      width: { top: 1, right: 1 },
      color: { top: this.active ? '#0097FB' : '#252526', right: '#252526' }
    })
    .onClick(() => {
      this.onPick(this.item.id);
    })
    .onMouse((event: MouseEvent) => {
      if (event.action === MouseAction.Press && event.button === MouseButton.Right) {
        event.stopPropagation();
        this.onContext(this.item.id, event.windowX, event.windowY);
      }
    })
  }
}
