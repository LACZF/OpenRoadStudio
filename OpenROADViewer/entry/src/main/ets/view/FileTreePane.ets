import { hilog } from '@kit.PerformanceAnalysisKit';
import { EntryKind } from '../common/HostProtocol';
import { baseName, joinPath, listDir, LocalEntry, LocalError, parentOf } from '../common/LocalFs';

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
  onOpenFile: (path: string) => void = (path: string) => {};
  onNavigate: (path: string) => void = (path: string) => {};
  onOpenRoot: (path: string) => void = (path: string) => {};

  @State nodes: TreeNode[] = [];
  @State problem: string = '';
  @State draft: string = '';
  @State title: string = '';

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

  build() {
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
  }
}
