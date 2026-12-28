import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { webview } from '@kit.ArkWeb';
import { encodeUtf8 } from '../common/HostProtocol';
import { exists, makeDir, writeFile } from '../common/LocalFs';
import { listAllFiles } from '../common/LocalSearch';
import { ProjectInfo, loadProjectAt } from '../common/ProjectService';
import {
  GateModule, HwModule, SchematicModel, SvgResult, buildSchematic,
  renderGateSvg, renderSchematicSvg, schematicNodePath
} from '../common/Schematic';

const TAG: string = 'ORStudio';

class SchematicBridge {
  pick: (id: string) => void = (id: string) => {};
  modulePick: (name: string) => void = (name: string) => {};

  onPick(id: string): void {
    this.pick(id);
  }

  onModule(name: string): void {
    this.modulePick(name);
  }
}

function isVerilogFile(path: string): boolean {
  const dot: number = path.lastIndexOf('.');
  if (dot < 0) {
    return false;
  }
  const ext: string = path.substring(dot + 1).toLowerCase();
  return ext === 'v' || ext === 'sv' || ext === 'vh' || ext === 'svh';
}

function safeName(s: string): string {
  let out: string = '';
  for (let i: number = 0; i < s.length; i++) {
    const c: string = s.charAt(i);
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
        || (c >= '0' && c <= '9') || c === '_' || c === '-') {
      out += c;
    } else {
      out += '_';
    }
  }
  return out.length > 0 ? out : 'schematic';
}

@Component
export struct SchematicPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop @Watch('onRootChanged') root: string = '';
  @Prop title: string = 'Schematic';
  @Prop @Watch('onTargetChanged') targetModule: string = '';
  @Prop sourceFile: string = '';

  @State currentId: string = '';
  @State crumbs: string = '';
  @State note: string = '';
  @State sourceText: string = '';
  @State svgPath: string = '';
  @State mode: string = 'rtl';
  @State hasNetlist: boolean = false;
  @State webReady: boolean = false;
  @State viewMode: string = 'hierarchy';
  @State gateModule: string = '';

  private model: SchematicModel = new SchematicModel();
  private bridge: SchematicBridge = new SchematicBridge();
  private controller: webview.WebviewController = new webview.WebviewController();
  private project: ProjectInfo | undefined = undefined;
  private pendingSvg: string = '';
  private pendingMessage: string = '';
  private gateStack: string[] = [];

  aboutToAppear(): void {
    this.bridge.pick = (id: string) => {
      this.pickNode(id);
    };
    this.bridge.modulePick = (name: string) => {
      this.pickSubmodule(name);
    };
    this.project = loadProjectAt(this.root);
    this.detectNetlist();
    this.loadSource(this.mode);
    this.applyTargetModule();
  }

  onRootChanged(): void {
    this.project = loadProjectAt(this.root);
    this.detectNetlist();
    this.mode = 'rtl';
    this.loadSource('rtl');
    this.applyTargetModule();
  }

  onTargetChanged(): void {
    this.project = loadProjectAt(this.root);
    this.detectNetlist();
    this.loadSource(this.mode);
    this.applyTargetModule();
  }

  private applyTargetModule(): void {
    if (this.targetModule.length === 0) {
      return;
    }
    if (this.model.modules.has(this.targetModule)) {
      this.enterModule(this.targetModule);
    } else if (this.model.error.length === 0) {
      this.note = 'Module not found: ' + this.targetModule;
    }
  }

  private detectNetlist(): void {
    this.hasNetlist = false;
    const p: ProjectInfo | undefined = this.project;
    if (p === undefined) {
      return;
    }
    const base: string = this.root + '/build/results/' + p.platformName + '/'
      + p.designName + '/' + p.flowVariant;
    this.hasNetlist = exists(base + '/1_synth.v') || exists(base + '/6_final.v');
  }

  private netlistPath(): string {
    const p: ProjectInfo | undefined = this.project;
    if (p === undefined) {
      return '';
    }
    const base: string = this.root + '/build/results/' + p.platformName + '/'
      + p.designName + '/' + p.flowVariant;
    if (exists(base + '/1_synth.v')) {
      return base + '/1_synth.v';
    }
    if (exists(base + '/6_final.v')) {
      return base + '/6_final.v';
    }
    return '';
  }

  private rtlFiles(): string[] {
    const out: string[] = [];
    const seen: Set<string> = new Set<string>();
    if (this.sourceFile.length > 0 && exists(this.sourceFile)
        && isVerilogFile(this.sourceFile)) {
      seen.add(this.sourceFile);
      out.push(this.sourceFile);
    }
    const addList = (dir: string): void => {
      if (dir.length === 0) {
        return;
      }
      let files: string[] = [];
      try {
        files = listAllFiles(dir, 2000);
      } catch (e) {
        return;
      }
      for (const f of files) {
        if (isVerilogFile(f) && !seen.has(f)) {
          seen.add(f);
          out.push(f);
        }
      }
    };
    const rtlDir: string = this.root + '/rtl';
    if (exists(rtlDir)) {
      addList(rtlDir);
    }
    const p: ProjectInfo | undefined = this.project;
    if (p !== undefined) {
      for (const ext of p.externalRtl) {
        if (exists(ext)) {
          if (isVerilogFile(ext)) {
            if (!seen.has(ext)) {
              seen.add(ext);
              out.push(ext);
            }
          } else {
            addList(ext);
          }
        }
      }
    }
    return out;
  }

  private loadSource(mode: string): void {
    this.mode = mode;
    this.detectNetlist();
    this.pendingMessage = '';
    this.pendingSvg = '';
    this.viewMode = 'hierarchy';
    this.gateModule = '';
    this.gateStack = [];
    let files: string[] = [];
    let label: string = 'RTL';
    if (mode === 'netlist') {
      const np: string = this.netlistPath();
      if (np.length === 0) {
        this.model = new SchematicModel();
        this.model.error = 'No synthesized netlist found. Run the synth stage first.';
        this.currentId = '';
        this.crumbs = '';
        this.note = this.model.error;
        this.svgPath = '';
        this.pushMessage(this.note);
        return;
      }
      files = [np];
      label = 'Netlist';
    } else {
      files = this.rtlFiles();
      if (files.length === 0) {
        this.model = new SchematicModel();
        this.model.error = 'No Verilog/SystemVerilog RTL files found in this project.';
        this.currentId = '';
        this.crumbs = '';
        this.note = this.model.error;
        this.svgPath = '';
        this.pushMessage(this.note);
        return;
      }
      label = 'RTL';
    }
    const top: string = this.project !== undefined ? this.project.designName : '';
    this.model = buildSchematic(files, this.root, top, label);
    this.sourceText = label + ' · ' + this.model.moduleCount.toString() + ' modules';
    if (this.model.error.length > 0) {
      this.currentId = '';
      this.crumbs = '';
      this.note = this.model.error;
      this.svgPath = '';
      this.pushMessage(this.note);
      return;
    }
    this.note = '';
    this.currentId = this.model.root.id;
    this.renderCurrent();
  }

  private pickNode(id: string): void {
    if (this.model.nodes.size === 0) {
      return;
    }
    const n = this.model.nodes.get(id);
    if (n === undefined) {
      return;
    }
    if (n.kind === 'module') {
      this.enterModule(n.name);
    }
  }

  private enterModule(name: string): void {
    if (!this.model.modules.has(name)) {
      return;
    }
    this.gateStack = [name];
    this.gateModule = name;
    this.viewMode = 'gate';
    this.renderGateView();
  }

  private pickSubmodule(name: string): void {
    if (this.viewMode !== 'gate' || !this.model.modules.has(name)) {
      return;
    }
    if (this.gateStack.length > 0 && this.gateStack[this.gateStack.length - 1] === name) {
      return;
    }
    this.gateStack.push(name);
    this.gateModule = name;
    this.renderGateView();
  }

  private goBack(): void {
    if (this.viewMode === 'gate') {
      if (this.gateStack.length > 1) {
        this.gateStack.pop();
        this.gateModule = this.gateStack[this.gateStack.length - 1];
        this.renderGateView();
      } else {
        this.gateStack = [];
        this.gateModule = '';
        this.viewMode = 'hierarchy';
        this.currentId = this.model.root.id;
        this.renderCurrent();
      }
      return;
    }
    if (this.currentId.length === 0) {
      return;
    }
    const cur = this.model.nodes.get(this.currentId);
    if (cur === undefined || cur.parentId.length === 0) {
      return;
    }
    this.currentId = cur.parentId;
    this.renderCurrent();
  }

  private renderCurrent(): void {
    if (this.model.nodes.size === 0 || this.currentId.length === 0) {
      return;
    }
    const cur = this.model.nodes.get(this.currentId);
    if (cur === undefined) {
      return;
    }
    const res: SvgResult = renderSchematicSvg(this.model, this.currentId, 1400);
    this.note = '';
    this.crumbs = schematicNodePath(this.model, this.currentId);
    this.saveSvg(cur.name, res.svg);
    this.sourceText = this.model.sourceLabel + ' · '
      + this.model.moduleCount.toString() + ' modules';
    if (this.webReady) {
      this.pushSvg(res.svg);
    } else {
      this.pendingSvg = res.svg;
    }
  }

  private renderGateView(): void {
    if (this.viewMode !== 'gate' || this.gateModule.length === 0) {
      return;
    }
    const mod: HwModule | undefined = this.model.modules.get(this.gateModule);
    if (mod === undefined) {
      return;
    }
    const detail: GateModule = mod.detail;
    if (detail.gates.length === 0) {
      this.crumbs = 'Hierarchy › ' + this.gateStack.join(' › ');
      this.note = 'Module ' + mod.name + ' has no gate-level logic';
      this.pushMessage(this.note);
      return;
    }
    const res: SvgResult = renderGateSvg(detail, this.model.modules, this.root, 1400);
    this.crumbs = 'Hierarchy › ' + this.gateStack.join(' › ');
    this.sourceText = this.model.sourceLabel + ' · ' + mod.name + ' · '
      + detail.gates.length.toString() + ' gates'
      + (detail.truncated ? ' (truncated)' : '');
    this.note = detail.truncated ? 'Large module: showing first '
      + detail.gates.length.toString() + ' gates' : '';
    this.saveSvg(mod.name + '_gates', res.svg);
    if (this.webReady) {
      this.pushSvg(res.svg);
    } else {
      this.pendingSvg = res.svg;
    }
  }

  private saveSvg(name: string, svg: string): void {
    if (this.root.length === 0 || svg.length === 0) {
      return;
    }
    try {
      const dir: string = this.root + '/build/schematic';
      if (!exists(dir)) {
        makeDir(dir);
      }
      const file: string = dir + '/' + safeName(name) + '.svg';
      writeFile(file, 0, encodeUtf8(svg));
      this.svgPath = 'build/schematic/' + safeName(name) + '.svg';
    } catch (e) {
      hilog.warn(0x0000, TAG, 'schematic svg save failed');
    }
  }

  private pushSvg(svg: string): void {
    if (!this.webReady) {
      this.pendingSvg = svg;
      return;
    }
    this.pendingSvg = '';
    try {
      this.controller.runJavaScript('renderSchematic(' + JSON.stringify(svg) + ')',
        (err: BusinessError, result: string) => {});
    } catch (e) {
      hilog.warn(0x0000, TAG, 'schematic render failed');
    }
  }

  private pushMessage(msg: string): void {
    if (!this.webReady) {
      this.pendingMessage = msg;
      return;
    }
    this.pendingMessage = '';
    try {
      this.controller.runJavaScript('showSchematicMessage(' + JSON.stringify(msg) + ')',
        (err: BusinessError, result: string) => {});
    } catch (e) {
      // The page may not be ready yet.
    }
  }

  private onWebReady(): void {
    this.webReady = true;
    if (this.pendingSvg.length > 0) {
      this.pushSvg(this.pendingSvg);
    } else if (this.pendingMessage.length > 0) {
      this.pushMessage(this.pendingMessage);
    } else if (this.note.length > 0) {
      this.pushMessage(this.note);
    } else {
      this.renderCurrent();
    }
  }

  build() {
    Column() {
      Row() {
        Text('← Back').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor(this.viewMode === 'gate' || this.crumbs.indexOf('›') >= 0
            ? '#4EA1E0' : '#666666')
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .backgroundColor('#333333')
          .borderRadius(3)
          .onClick(() => {
            this.goBack();
          })
        Text(this.crumbs.length > 0 ? this.crumbs : this.title).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#CCCCCC')
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 8 })
        Text('RTL').fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor(this.mode === 'rtl' ? '#FFFFFF' : '#8A8A8A')
          .padding({ left: 7, right: 7, top: 4, bottom: 4 })
          .backgroundColor(this.mode === 'rtl' ? '#0E639C' : '#333333')
          .borderRadius(3)
          .margin({ right: 4 })
          .onClick(() => {
            if (this.mode !== 'rtl') {
              this.loadSource('rtl');
            }
          })
        if (this.hasNetlist) {
          Text('Netlist').fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor(this.mode === 'netlist' ? '#FFFFFF' : '#8A8A8A')
            .padding({ left: 7, right: 7, top: 4, bottom: 4 })
            .backgroundColor(this.mode === 'netlist' ? '#0E639C' : '#333333')
            .borderRadius(3)
            .margin({ right: 4 })
            .onClick(() => {
              if (this.mode !== 'netlist') {
                this.loadSource('netlist');
              }
            })
        }
        Text('↻').fontFamily(this.uiFontFamily)
          .fontSize(13)
          .fontColor('#CCCCCC')
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .onClick(() => {
            this.loadSource(this.mode);
          })
      }
      .width('100%')
      .padding({ left: 6, right: 6, top: 4, bottom: 4 })
      .backgroundColor('#252526')

      Row() {
        Text(this.note.length > 0 ? this.note
          : (this.sourceText + (this.svgPath.length > 0 ? ' · SVG: ' + this.svgPath : '')))
          .fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor(this.note.length > 0 ? '#E0A040' : '#858585')
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.viewMode === 'gate' ? 'Click a module box to open its gates'
          : 'Click a module block to open its gate diagram').fontFamily(this.uiFontFamily)
          .fontSize(10)
          .fontColor('#6E6E6E')
      }
      .width('100%')
      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
      .backgroundColor('#1E1E1E')

      Stack() {
        Web({ src: $rawfile('schematic/schematic.html'), controller: this.controller })
          .javaScriptProxy({
            object: this.bridge,
            name: 'orfs',
            methodList: ['onPick', 'onModule'],
            controller: this.controller
          })
          .width('100%')
          .height('100%')
          .backgroundColor('#1E1E1E')
          .onPageEnd(() => {
            this.onWebReady();
          })
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#1E1E1E')
  }
}
