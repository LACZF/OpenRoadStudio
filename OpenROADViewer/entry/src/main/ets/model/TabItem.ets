export class TabKind {
  static readonly EDITOR: string = 'editor';
  static readonly TERM: string = 'term';
  static readonly GIT: string = 'git';
  static readonly DIFF: string = 'diff';
  static readonly GUI: string = 'gui';
  static readonly SETTINGS: string = 'settings';
  static readonly SHORTCUTS: string = 'shortcuts';
  static readonly HELP: string = 'help';
  static readonly SCHEMATIC: string = 'schematic';
}

// One tab.  @Observed so a title or dirty flag changing repaints the tab strip
// without the page rebuilding the whole list.
@Observed
export class TabItem {
  id: string = '';
  kind: string = TabKind.EDITOR;
  title: string = '';
  // File path, repository path, or the starting directory of a terminal.
  path: string = '';
  // Viewer port of a GUI tab, or the port reserved for a terminal's openroad.
  port: number = 0;
  // PTY channel of a terminal tab.
  chan: number = 0;
  // Commit and file a diff tab shows; schematic target module / source file.
  commit: string = '';
  file: string = '';
  moduleName: string = '';
  dirty: boolean = false;
  connected: boolean = false;
  // Shown under the title or in the status bar: an error, an exit code, ...
  note: string = '';

  constructor(id: string, kind: string, title: string) {
    this.id = id;
    this.kind = kind;
    this.title = title;
  }
}
