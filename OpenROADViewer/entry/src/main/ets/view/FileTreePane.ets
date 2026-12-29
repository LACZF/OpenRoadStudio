import { hilog } from '@kit.PerformanceAnalysisKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { EntryKind } from '../common/HostProtocol';
import {
  baseName, joinPath, listDir, LocalEntry, LocalError, parentOf, exists,
  createEmpty, makeDir, removePath, renamePath, copyPath
} from '../common/LocalFs';

const TAG: string = 'ORStudio';
const INDENT: number = 14;

class TreeNode {
  name: string = '';
  path: string = '';
  dir: boolean = false;
  depth: number = 0;
  expanded: boolean = false;
}

// An expandable tree of the local workspace or a picked folder.  Clicking a
// directory expands it in place; it does not change the root.  Children are
// read only when a directory is opened.
@Component
export struct FileTreePane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop @Watch('onRootChanged') root: string = '';
  @StorageLink('treeTick') @Watch('onTreeTick') treeTick: number = 0;
  @StorageLink('treeActionTick') @Watch('onTreeActionTick') treeActionTick: number = 0;
  @StorageLink('treeActionName') treeActionName: string = '';
  @StorageLink('explorerRevealTick') @Watch('onRevealTick') explorerRevealTick: number = 0;
  onOpenFile: (path: string) => void = (path: string) => {};
  onNavigate: (path: string) => void = (path: string) => {};
  onOpenRoot: (path: string) => void = (path: string) => {};

  @State nodes: TreeNode[] = [];
  @State problem: string = '';
  @State draft: string = '';
  @State title: string = '';
  @State hoverIndex: number = -1;
  @State copiedPath: string = '';
  @State copiedDir: boolean = false;
  @State dialogOpen: boolean = false;
  @State dialogKind: string = '';
  @State dialogTitle: string = '';
  @State dialogValue: string = '';
  @State dialogPlaceholder: string = '';
  @State dialogDir: string = '';
  @State dialogNodePath: string = '';
  @State dialogNodeDir: boolean = false;
  @State menuKey: string = '';
  @State hoverMenu: string = '';
  @State menuPath: string = '';
  @State menuName: string = '';
  @State menuDir: boolean = false;
  @State menuExpanded: boolean = false;
  @State menuIndex: number = -1;
  @State menuY: number = 40;
  @State panelW: number = 260;
  @State panelH: number = 800;
  private panelTopY: number = 0;

  aboutToAppear(): void {
    this.draft = this.root;
    this.reload();
  }

  onRootChanged(): void {
    this.draft = this.root;
    this.reload();
  }

  onTreeTick(): void {
    this.reload();
  }

  onRevealTick(): void {
    const path: string | undefined = AppStorage.get<string>('explorerRevealPath');
    if (path === undefined || path.length === 0) {
      return;
    }
    AppStorage.setOrCreate('explorerRevealPath', '');
    this.revealPath(path);
  }

  private revealPath(path: string): void {
    this.reload();
    let base: string = this.root;
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.length === 0 || path === base || !path.startsWith(base + '/')) {
      return;
    }
    const rel: string = path.substring(base.length + 1);
    const parts: string[] = rel.split('/');
    let prefix: string = base;
    for (let i: number = 0; i < parts.length - 1; i++) {
      prefix = prefix + '/' + parts[i];
      let idx: number = -1;
      for (let j: number = 0; j < this.nodes.length; j++) {
        if (this.nodes[j].path === prefix && this.nodes[j].dir) {
          idx = j;
          break;
        }
      }
      if (idx < 0) {
        return;
      }
      if (!this.nodes[idx].expanded) {
        this.toggle(idx);
      }
    }
  }

  onTreeActionTick(): void {
    const action: string = this.treeActionName;
    AppStorage.setOrCreate('treeActionName', '');
    if (action === 'newFile') {
      this.openDialog('newFile', 'New File', '', 'File name', this.root, '', false);
    } else if (action === 'newFolder') {
      this.openDialog('newFolder', 'New Folder', '', 'Folder name', this.root, '', true);
    } else if (action === 'refresh' || action === 'collapse') {
      this.reload();
    }
  }

  private reload(): void {
    this.nodes = [];
    this.problem = '';
    this.title = this.root.length > 0 ? baseName(this.root) : 'Workspace';
    if (this.root.length === 0) {
      return;
    }
    try {
      this.nodes = this.childrenOf(this.root, 0);
    } catch (e) {
      const err: LocalError = e as LocalError;
      this.problem = err.message;
      hilog.warn(0x0000, TAG, 'list %{public}s failed', this.root);
    }
  }

  private childrenOf(dir: string, depth: number): TreeNode[] {
    const entries: LocalEntry[] = listDir(dir);
    const out: TreeNode[] = [];
    for (const e of entries) {
      const node: TreeNode = new TreeNode();
      node.name = e.name;
      node.path = joinPath(dir, e.name);
      node.dir = e.kind === EntryKind.DIR;
      node.depth = depth;
      out.push(node);
    }
    return out;
  }

  private toggle(index: number): void {
    const node: TreeNode = this.nodes[index];
    if (!node.dir) {
      this.onOpenFile(node.path);
      return;
    }
    if (node.expanded) {
      const kept: TreeNode[] = [];
      for (let i: number = 0; i < this.nodes.length; i++) {
        if (i <= index || this.nodes[i].depth <= node.depth) {
          kept.push(this.nodes[i]);
        }
      }
      node.expanded = false;
      this.nodes = kept;
      return;
    }
    let children: TreeNode[] = [];
    try {
      children = this.childrenOf(node.path, node.depth + 1);
      this.problem = '';
    } catch (e) {
      const err: LocalError = e as LocalError;
      this.problem = err.message;
      return;
    }
    node.expanded = true;
    const out: TreeNode[] = [];
    for (let i: number = 0; i < this.nodes.length; i++) {
      out.push(this.nodes[i]);
      if (i === index) {
        for (const c of children) {
          out.push(c);
        }
      }
    }
    this.nodes = out;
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
      // Clipboard is optional.
    }
  }

  private relativePath(path: string): string {
    let base: string = this.root;
    if (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (path === base) {
      return baseName(path);
    }
    if (path.startsWith(base + '/')) {
      return path.substring(base.length + 1);
    }
    return baseName(path);
  }

  private openDialog(kind: string, title: string, value: string, placeholder: string,
                     dir: string, nodePath: string, nodeDir: boolean): void {
    this.dialogKind = kind;
    this.dialogTitle = title;
    this.dialogValue = value;
    this.dialogPlaceholder = placeholder;
    this.dialogDir = dir;
    this.dialogNodePath = nodePath;
    this.dialogNodeDir = nodeDir;
    this.dialogOpen = true;
    setTimeout(() => {
      try {
        focusControl.requestFocus('tree-dialog-input');
      } catch (e) {
        // Focus after the dialog is attached.
      }
    }, 60);
  }

  private closeDialog(): void {
    this.dialogOpen = false;
    this.dialogKind = '';
    this.dialogValue = '';
    this.dialogDir = '';
    this.dialogNodePath = '';
  }

  private submitDialog(): void {
    const value: string = this.dialogValue.trim();
    if (value.length === 0) {
      return;
    }
    const kind: string = this.dialogKind;
    try {
      if (kind === 'newFile') {
        const target: string = joinPath(this.dialogDir, value);
        const slash: number = target.lastIndexOf('/');
        if (slash > 0) {
          makeDir(target.substring(0, slash));
        }
        createEmpty(target);
      } else if (kind === 'newFolder') {
        const target: string = joinPath(this.dialogDir, value);
        makeDir(target);
      } else if (kind === 'rename') {
        if (value.indexOf('/') >= 0) {
          this.problem = 'Name cannot contain /';
          return;
        }
        const target: string = joinPath(parentOf(this.dialogNodePath), value);
        renamePath(this.dialogNodePath, target);
      }
      this.problem = '';
      this.closeDialog();
      this.reload();
    } catch (e) {
      const err: LocalError = e as LocalError;
      this.problem = err.message.length > 0 ? err.message : 'Operation failed';
      this.closeDialog();
    }
  }

  private deleteNode(node: TreeNode): void {
    AlertDialog.show({
      title: 'Delete',
      message: "Are you sure you want to delete '" + node.name + "'?",
      primaryButton: {
        value: 'Delete',
        action: () => {
          try {
            removePath(node.path, node.dir);
            this.problem = '';
            this.reload();
          } catch (e) {
            const err: LocalError = e as LocalError;
            this.problem = err.message.length > 0 ? err.message : 'Delete failed';
          }
        }
      },
      secondaryButton: {
        value: 'Cancel',
        action: () => {}
      }
    });
  }

  private splitExt(name: string): string[] {
    const dot: number = name.lastIndexOf('.');
    if (dot <= 0) {
      return [name, ''];
    }
    return [name.substring(0, dot), name.substring(dot)];
  }

  private uniqueDestination(dir: string, name: string): string {
    let dst: string = joinPath(dir, name);
    if (!exists(dst)) {
      return dst;
    }
    const parts: string[] = this.splitExt(name);
    for (let i: number = 1; i < 1000; i++) {
      const suffix: string = i === 1 ? ' copy' : ' copy ' + i.toString();
      dst = joinPath(dir, parts[0] + suffix + parts[1]);
      if (!exists(dst)) {
        return dst;
      }
    }
    return joinPath(dir, parts[0] + ' copy ' + Date.now().toString() + parts[1]);
  }

  private pasteInto(dir: string): void {
    if (this.copiedPath.length === 0) {
      return;
    }
    try {
      if (this.copiedDir && (dir === this.copiedPath || dir.startsWith(this.copiedPath + '/'))) {
        this.problem = 'Cannot copy a folder into itself';
        return;
      }
      const dst: string = this.uniqueDestination(dir, baseName(this.copiedPath));
      copyPath(this.copiedPath, dst);
      this.problem = '';
      this.reload();
    } catch (e) {
      const err: LocalError = e as LocalError;
      this.problem = err.message.length > 0 ? err.message : 'Paste failed';
    }
  }

  @Builder TreeMenuRow(key: string, label: string, action: () => void) {
    Row() {
      Text(label).fontFamily(this.uiFontFamily)
        .fontSize(12)
        .fontColor('#DCDCDC')
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(28)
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
      this.menuKey = '';
      this.hoverMenu = '';
      action();
    })
  }

  @Builder NodeMenuPopup() {
    Column() {
      if (!this.menuDir) {
        this.TreeMenuRow('open', 'Open', () => {
          this.onOpenFile(this.menuPath);
        })
      } else {
        this.TreeMenuRow('expand', this.menuExpanded ? 'Collapse' : 'Expand', () => {
          if (this.menuIndex >= 0) {
            this.toggle(this.menuIndex);
          }
        })
        this.TreeMenuRow('newfile', 'New File...', () => {
          this.openDialog('newFile', 'New File', '', 'File name', this.menuPath, '', false);
        })
        this.TreeMenuRow('newfolder', 'New Folder...', () => {
          this.openDialog('newFolder', 'New Folder', '', 'Folder name', this.menuPath, '', true);
        })
      }
      this.TreeMenuRow('copy', 'Copy', () => {
        this.copiedPath = this.menuPath;
        this.copiedDir = this.menuDir;
      })
      if (this.menuDir && this.copiedPath.length > 0) {
        this.TreeMenuRow('paste', 'Paste', () => {
          this.pasteInto(this.menuPath);
        })
      }
      this.TreeMenuRow('rename', 'Rename...', () => {
        this.openDialog('rename', 'Rename', this.menuName, 'New name',
          '', this.menuPath, this.menuDir);
      })
      this.TreeMenuRow('delete', 'Delete', () => {
        const node: TreeNode = new TreeNode();
        node.name = this.menuName;
        node.path = this.menuPath;
        node.dir = this.menuDir;
        node.expanded = this.menuExpanded;
        this.deleteNode(node);
      })
      this.TreeMenuRow('copypath', 'Copy Path', () => {
        this.copyText(this.menuPath);
      })
      this.TreeMenuRow('copyrel', 'Copy Relative Path', () => {
        this.copyText(this.relativePath(this.menuPath));
      })
      this.TreeMenuRow('copyname', 'Copy File Name', () => {
        this.copyText(this.menuName);
      })
    }
    .width(190)
    .padding({ top: 4, bottom: 4 })
    .backgroundColor('#252526')
    .border({ width: 1, color: '#454545' })
    .borderRadius(6)
    .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
    .position({ x: Math.max(4, this.panelW - 194), y: this.menuY })
  }

  private openNodeMenu(node: TreeNode, index: number, windowY: number): void {
    this.menuPath = node.path;
    this.menuName = node.name;
    this.menuDir = node.dir;
    this.menuExpanded = node.expanded;
    this.menuIndex = index;
    this.hoverMenu = '';
    this.menuY = Math.min(Math.max(4, windowY - this.panelTopY + 4),
      Math.max(4, this.panelH - 272));
    this.menuKey = 'node:' + node.path;
  }

  private openRootMenu(windowY: number): void {
    this.hoverMenu = '';
    this.menuY = Math.min(Math.max(4, windowY - this.panelTopY + 4),
      Math.max(4, this.panelH - 160));
    this.menuKey = 'root';
  }

  @Builder RootMenuPopup() {
    Column() {
      this.TreeMenuRow('r-newfile', 'New File...', () => {
        this.openDialog('newFile', 'New File', '', 'File name', this.root, '', false);
      })
      this.TreeMenuRow('r-newfolder', 'New Folder...', () => {
        this.openDialog('newFolder', 'New Folder', '', 'Folder name', this.root, '', true);
      })
      this.TreeMenuRow('r-paste', 'Paste', () => {
        this.pasteInto(this.root);
      })
      this.TreeMenuRow('r-path', 'Copy Path', () => {
        this.copyText(this.root);
      })
      this.TreeMenuRow('r-refresh', 'Refresh', () => {
        this.reload();
      })
    }
    .width(190)
    .padding({ top: 4, bottom: 4 })
    .backgroundColor('#252526')
    .border({ width: 1, color: '#454545' })
    .borderRadius(6)
    .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
    .position({ x: Math.max(4, this.panelW - 194), y: this.menuY })
  }

  @Builder DialogOverlay() {
    Row() {
      Column() {
        Text(this.dialogTitle).fontFamily(this.uiFontFamily)
          .fontSize(14)
          .fontColor('#E0E0E0')
          .width('100%')
          .margin({ bottom: 8 })
        TextInput({ text: this.dialogValue, placeholder: this.dialogPlaceholder })
          .id('tree-dialog-input')
          .fontFamily(this.uiFontFamily)
          .fontSize('12vp')
          .fontColor('#E0E0E0')
          .placeholderColor('#7A7A7A')
          .backgroundColor('#3C3C3C')
          .height(30)
          .width('100%')
          .padding({ left: 8, right: 8, top: 0, bottom: 0 })
          .border({ width: 1, color: '#4A4A4A' })
          .onChange((v: string) => {
            this.dialogValue = v;
          })
          .onSubmit(() => {
            this.submitDialog();
          })
        Row() {
          Blank()
          Text('Cancel').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#E0E0E0')
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .backgroundColor('#3C3C3C')
            .borderRadius(2)
            .margin({ right: 8 })
            .onClick(() => {
              this.closeDialog();
            })
          Text('OK').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .padding({ left: 14, right: 14, top: 5, bottom: 5 })
            .backgroundColor('#0E639C')
            .borderRadius(2)
            .onClick(() => {
              this.submitDialog();
            })
        }
        .width('100%')
        .margin({ top: 12 })
      }
      .width(340)
      .padding(14)
      .backgroundColor('#252526')
      .border({ width: 1, color: '#454545' })
      .borderRadius(6)
      .shadow({ radius: 16, color: '#90000000', offsetX: 0, offsetY: 5 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('#66000000')
    .onClick(() => {
      this.closeDialog();
    })
  }

  build() {
    Stack() {
    Column() {
      Row() {
        Text('..').fontFamily(this.uiFontFamily)
          .fontSize(13)
          .fontColor('#B0B0B0')
          .padding({ left: 10, right: 6, top: 6, bottom: 6 })
          .onClick(() => {
            this.onNavigate(parentOf(this.root));
          })
        TextInput({ text: this.draft, placeholder: 'relative folder name or path' }).fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#D0D0D0')
          .backgroundColor('#3C3C3C')
          .layoutWeight(1)
          .height(28)
          .onChange((v: string) => {
            this.draft = v;
          })
          .onSubmit(() => {
            if (this.draft.length > 0) {
              this.onOpenRoot(this.draft);
            }
          })
      }
      .width('100%')
      .padding({ left: 6, right: 6, top: 6, bottom: 4 })

      Text(this.title).fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#858585')
        .width('100%')
        .padding({ left: 10, top: 2, bottom: 2 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .onMouse((e: MouseEvent) => {
          if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
            e.stopPropagation();
            this.openRootMenu(e.windowY);
          }
        })

      if (this.problem.length > 0) {
        Text(this.problem).fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#FF8080')
          .padding(8)
      }

      List() {
        ForEach(this.nodes, (node: TreeNode, index: number) => {
          ListItem() {
            Row() {
              Text(node.dir ? (node.expanded ? '\u25BE' : '\u25B8') : ' ').fontFamily(this.uiFontFamily)
                .fontSize(16)
                .fontColor('#A0A0A0')
                .width(19)
                .textAlign(TextAlign.Center)
              Text(node.name).fontFamily(this.uiFontFamily)
                .fontSize(13)
                .fontColor(node.dir ? '#CCCCCC' : '#B8B8B8')
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .padding({ left: 8 + node.depth * INDENT, right: 8, top: 5, bottom: 5 })
            .backgroundColor(this.hoverIndex === index ? '#2A2D2E' : '#00000000')
            .onHover((isHover: boolean) => {
              if (isHover) {
                this.hoverIndex = index;
              } else if (this.hoverIndex === index) {
                this.hoverIndex = -1;
              }
            })
            .onMouse((e: MouseEvent) => {
              if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
                e.stopPropagation();
                this.openNodeMenu(node, index, e.windowY);
              }
            })
          }
          .onClick(() => {
            this.toggle(index);
          })
        }, (node: TreeNode) => node.path + (node.expanded ? '+' : '-'))
      }
      .layoutWeight(1)
      .width('100%')
      .divider({ strokeWidth: 1, color: '#2B2B2B' })

      Row() {
        Text(this.nodes.length.toString() + ' items').fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#707070')
      }
      .padding(4)
      .width('100%')
    }
    .width('100%')
    .height('100%')

      if (this.dialogOpen) {
        this.DialogOverlay()
      }
      if (this.menuKey.length > 0) {
        Row()
          .width('100%')
          .height('100%')
          .backgroundColor('#01000000')
          .onMouse((e: MouseEvent) => {
            if (e.button === MouseButton.Right && e.action === MouseAction.Press) {
              e.stopPropagation();
              this.menuKey = '';
              this.hoverMenu = '';
            }
          })
          .onClick(() => {
            this.menuKey = '';
            this.hoverMenu = '';
          })
        if (this.menuKey === 'root') {
          this.RootMenuPopup()
        } else {
          this.NodeMenuPopup()
        }
      }
    }
    .width('100%')
    .height('100%')
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.panelW = Number(newValue.width);
      this.panelH = Number(newValue.height);
      this.panelTopY = Number(newValue.globalPosition.y);
    })
  }
}
