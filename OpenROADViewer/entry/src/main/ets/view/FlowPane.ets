import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  ensureAll, ensureRuntime, ensurePdks, ensureExample, setOrfsProgressListener, orfsRuntimeRoot,
  orfsPdkRoot, orfsExampleRoot
} from '../common/OrfsAssets';
import {
  ProjectInfo, loadCurrentProject, loadProjectAt, saveCurrentProject, openExampleProject,
  createProjectFromExample, openExternalProject, pickExternalProjectFolder, validateProject,
  projectPdkDir
} from '../common/ProjectService';
import { FlowRunner, FlowState, StageInfo } from '../common/FlowRunner';
import { launchProjectGui, stageGuiTarget, openFinalGds } from '../common/GuiLauncher';
import { persistUri } from '../common/LocalFs';
import { saveFontSettings } from '../common/FontSettings';

const TAG: string = 'ORStudio';
const ALL_STAGES: string[] = ['synth', 'floorplan', 'place', 'cts', 'route', 'finish'];

function stageGlyph(status: string): string {
  if (status === 'done') {
    return '\u2713';
  }
  if (status === 'running') {
    return '\u25B6';
  }
  if (status === 'failed') {
    return '\u2715';
  }
  if (status === 'stopped') {
    return '\u25A0';
  }
  if (status === 'pending') {
    return '\u2026';
  }
  return '\u25CB';
}

function stageColor(status: string): string {
  if (status === 'done') {
    return '#73C991';
  }
  if (status === 'running') {
    return '#4FC1FF';
  }
  if (status === 'failed') {
    return '#F14C4C';
  }
  if (status === 'stopped') {
    return '#E2C08D';
  }
  return '#8A8A8A';
}

@Component
struct FlowInfoRow {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop label: string = '';
  @Prop value: string = '';

  build() {
    Row() {
      Text(this.label).fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#8A8A8A')
        .width(72)
      Text(this.value.length > 0 ? this.value : '-').fontFamily(this.uiFontFamily)
        .fontSize(10)
        .fontColor('#D0D0D0')
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .margin({ bottom: 3 })
  }
}

@Component
export struct FlowPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  windowKey: string = '';
  runner: FlowRunner = new FlowRunner();
  onOpenFile: (path: string) => void = (path: string) => {};
  onRevealFolder: (path: string) => void = (path: string) => {};
  onShowOutput: () => void = () => {};
  onOpenSchematic: () => void = () => {};

  @State project: ProjectInfo | undefined = undefined;
  @State projectName: string = '';
  @State designName: string = '';
  @State platformText: string = '';
  @State pdkText: string = '';
  @State rtlText: string = '';
  @State sdcText: string = '';
  @State busy: boolean = false;
  @State status: string = '';
  @State running: boolean = false;
  @State stages: StageInfo[] = [];
  @State selectedStagesCsv: string = ALL_STAGES.join(',');
  @State autoGui: boolean = false;
  @StorageLink('flowProjectTick') @Watch('onProjectTick') projectTick: number = 0;

  private flowCb: (s: FlowState) => void = (s: FlowState) => {};

  private loadOwnProject(): ProjectInfo | undefined {
    if (this.windowKey.length > 0) {
      const key: string = 'flowProjectRoot_' + this.windowKey;
      const root: string | undefined = AppStorage.get<string>(key);
      if (root !== undefined) {
        if (root.length === 0) {
          return undefined;
        }
        return loadProjectAt(root);
      }
    }
    return loadCurrentProject();
  }

  aboutToAppear(): void {
    const savedGui: boolean | undefined = AppStorage.get<boolean>('flowAutoGui');
    this.autoGui = savedGui !== undefined && savedGui;
    const savedCsv: string | undefined = AppStorage.get<string>('flowSelectedStages');
    this.selectedStagesCsv = savedCsv !== undefined ? savedCsv : ALL_STAGES.join(',');
    setOrfsProgressListener((msg: string) => {
      this.status = msg;
    });
    this.flowCb = (s: FlowState) => {
      this.running = s.running;
      this.stages = s.stages.slice();
    };
    this.runner.subscribe(this.flowCb);
    const cur: ProjectInfo | undefined = this.loadOwnProject();
    if (cur !== undefined) {
      this.project = cur;
      this.syncProjectView();
    }
    const st: FlowState = this.runner.state;
    this.running = st.running;
    this.stages = st.stages.slice();
    this.ensureStages();
  }

  onProjectTick(): void {
    const cur: ProjectInfo | undefined = this.loadOwnProject();
    this.project = cur;
    this.syncProjectView();
    this.ensureStages();
  }

  private ensureStages(): void {
    if (this.stages.length > 0) {
      return;
    }
    const arr: StageInfo[] = [];
    for (const name of ALL_STAGES) {
      const st: StageInfo = new StageInfo();
      st.name = name;
      arr.push(st);
    }
    this.stages = arr;
  }

  private isStageSelected(name: string): boolean {
    return (',' + this.selectedStagesCsv + ',').indexOf(',' + name + ',') >= 0;
  }

  private toggleStage(name: string): void {
    const next: string[] = [];
    for (const s of ALL_STAGES) {
      const selected: boolean = s === name ? !this.isStageSelected(name) : this.isStageSelected(s);
      if (selected) {
        next.push(s);
      }
    }
    this.selectedStagesCsv = next.join(',');
    AppStorage.setOrCreate('flowSelectedStages', this.selectedStagesCsv);
    saveFontSettings();
  }

  private selectedRunList(): string[] {
    const list: string[] = [];
    for (const name of ALL_STAGES) {
      if (this.isStageSelected(name)) {
        list.push(name);
      }
    }
    return list;
  }

  aboutToDisappear(): void {
    this.runner.unsubscribe(this.flowCb);
    setOrfsProgressListener((msg: string) => {});
  }

  private syncProjectView(): void {
    const p: ProjectInfo | undefined = this.project;
    if (p === undefined) {
      this.projectName = '';
      this.designName = '';
      this.platformText = '';
      this.pdkText = '';
      this.rtlText = '';
      this.sdcText = '';
      return;
    }
    this.projectName = p.name;
    this.designName = p.designName;
    this.platformText = p.platformName + ' (' + p.platformSource + ')';
    this.pdkText = projectPdkDir(p);
    this.rtlText = p.externalRtl.length > 0 ? p.externalRtl.join(', ') : 'rtl/';
    this.sdcText = p.sdcOverride.length > 0 ? p.sdcOverride : 'constraint.sdc';
  }

  private applyProject(p: ProjectInfo | undefined): void {
    this.project = p;
    this.syncProjectView();
    this.ensureStages();
    if (p !== undefined) {
      saveCurrentProject(p.root);
      if (this.windowKey.length > 0) {
        AppStorage.setOrCreate('flowProjectRoot_' + this.windowKey, p.root);
      }
    }
  }

  private openGui(target: string): void {
    if (this.running || this.busy) {
      return;
    }
    const p: ProjectInfo | undefined = this.project;
    if (p === undefined) {
      return;
    }
    this.status = 'Opening OpenROAD GUI...';
    launchProjectGui(p, target).then((err: string) => {
      this.status = err.length > 0 ? err : 'OpenROAD GUI launched';
    }).catch((e: Object) => {
      this.status = 'GUI launch failed';
    });
  }

  private async openGuiAfterRun(p: ProjectInfo, fullFlow: boolean,
                                 stage: string): Promise<void> {
    if (fullFlow) {
      this.status = 'Opening final GDS in GUI...';
      const err: string = await openFinalGds(p);
      this.status = err.length > 0 ? err : 'Final GDS opened';
      return;
    }
    let done: boolean = false;
    for (const s of this.runner.state.stages) {
      if (s.name === stage && s.status === 'done') {
        done = true;
      }
    }
    if (done) {
      this.openGui(stageGuiTarget(stage));
    }
  }

  private async startFlow(stages: string[]): Promise<void> {
    const p: ProjectInfo | undefined = this.project;
    if (p === undefined || this.runner.isRunning()) {
      return;
    }
    const err: string = validateProject(p);
    if (err.length > 0) {
      this.status = err;
      return;
    }
    this.busy = true;
    this.status = 'Preparing runtime...';
    const ok: boolean = await ensureAll();
    this.busy = false;
    if (!ok) {
      this.status = 'Runtime assets failed to extract';
      return;
    }
    this.status = '';
    this.onShowOutput();
    try {
      await this.runner.start(p, stages);
    } catch (e) {
      hilog.warn(0x0000, TAG, 'flow start failed: %{public}s', e.toString());
      this.status = 'Flow start failed: ' + e.toString();
      this.busy = false;
      return;
    }
    const st: FlowState = this.runner.state;
    if (this.autoGui && !st.cancelled && st.message === 'Flow finished') {
      const lastStage: string = stages.length > 0 ? stages[stages.length - 1] : '';
      await this.openGuiAfterRun(p, stages.length === 0, lastStage);
    }
  }

  private startSelected(): void {
    const selected: string[] = this.selectedRunList();
    if (selected.length === 0) {
      this.status = 'Select at least one stage';
      return;
    }
    this.startFlow(selected);
  }

  @Builder StageRow(s: StageInfo) {
    Row() {
      Text(this.isStageSelected(s.name) ? '\u2611' : '\u2610').fontFamily(this.uiFontFamily)
        .fontSize(14)
        .fontColor(this.isStageSelected(s.name) ? '#4FC1FF' : '#7A7A7A')
        .width(20)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          if (!this.running) {
            this.toggleStage(s.name);
          }
        })
      Text(stageGlyph(s.status)).fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor(stageColor(s.status))
        .width(18)
      Text(s.name).fontFamily(this.uiFontFamily)
        .fontSize(11)
        .fontColor('#D0D0D0')
        .layoutWeight(1)
      if (s.status === 'running') {
        Text('running').fontFamily(this.uiFontFamily)
          .fontSize(9)
          .fontColor('#4FC1FF')
      } else if (s.seconds > 0) {
        Text(s.seconds.toString() + 's').fontFamily(this.uiFontFamily)
          .fontSize(9)
          .fontColor('#8A8A8A')
      }
      if (s.logPath.length > 0 && (s.status === 'failed' || s.status === 'done')) {
        Text('\u24D8').fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#8A8A8A')
          .margin({ left: 8 })
          .onClick(() => {
            this.onOpenFile(s.logPath);
          })
      }
    }
    .width('100%')
    .height(22)
    .padding({ left: 6, right: 4 })
    .backgroundColor(s.status === 'running' ? '#2A2D2E' : '#00000000')
  }

  build() {
    Column() {
      Row() {
        Text('OPENROAD FLOW').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#CCCCCC')
          .layoutWeight(1)
        Text('\u21BB').fontFamily(this.uiFontFamily)
          .fontSize(14)
          .fontColor('#C5C5C5')
          .width(24)
          .height(24)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            const cur: ProjectInfo | undefined = this.loadOwnProject();
            this.project = cur;
            this.syncProjectView();
            this.ensureStages();
          })
      }
      .width('100%')
      .height(35)
      .padding({ left: 12, right: 6 })
      .backgroundColor('#252526')
      .border({ width: { bottom: 1 }, color: '#2B2B2B' })

      Scroll() {
        Column() {
          if (this.project !== undefined) {
            Column() {
              FlowInfoRow({ label: 'Project', value: this.projectName })
              FlowInfoRow({ label: 'Design', value: this.designName })
              FlowInfoRow({ label: 'Platform', value: this.platformText })
              FlowInfoRow({ label: 'PDK', value: this.pdkText })
              FlowInfoRow({ label: 'RTL', value: this.rtlText })
              FlowInfoRow({ label: 'SDC', value: this.sdcText })
            }
            .width('100%')
            .padding({ left: 10, right: 10, top: 8, bottom: 4 })

            Row() {
              Text(this.running ? '\u25A0 Stop' : '\u25B6 Run').fontFamily(this.uiFontFamily)
                .fontSize(10)
                .fontColor(this.running ? '#FFD0D0' : (this.busy ? '#888888' : '#FFFFFF'))
                .height(28)
                .layoutWeight(1)
                .textAlign(TextAlign.Center)
                .backgroundColor(this.running ? '#6B2D2D' : (this.busy ? '#3A3D41' : '#0E639C'))
                .borderRadius(3)
                .margin({ right: 4 })
                .onClick(() => {
                  if (this.running) {
                    this.runner.stop();
                  } else if (!this.busy) {
                    this.startSelected();
                  }
                })
              Text('\u25B6 Run All').fontFamily(this.uiFontFamily)
                .fontSize(10)
                .fontColor(this.running || this.busy ? '#888888' : '#FFFFFF')
                .height(28)
                .layoutWeight(1)
                .textAlign(TextAlign.Center)
                .backgroundColor(this.running || this.busy ? '#3A3D41' : '#0E639C')
                .borderRadius(3)
                .margin({ right: 4 })
                .onClick(() => {
                  if (!this.running && !this.busy) {
                    this.startFlow([]);
                  }
                })
              Text('Clean').fontFamily(this.uiFontFamily)
                .fontSize(10)
                .fontColor(this.running ? '#888888' : '#D0D0D0')
                .height(28)
                .width(48)
                .textAlign(TextAlign.Center)
                .backgroundColor('#3A3D41')
                .borderRadius(3)
                .onClick(() => {
                  if (!this.running && !this.busy) {
                    this.status = 'Use terminal: make clean_all';
                  }
                })
              Text('Schematic').fontFamily(this.uiFontFamily)
                .fontSize(10)
                .fontColor(this.busy ? '#888888' : '#D0D0D0')
                .height(28)
                .width(68)
                .textAlign(TextAlign.Center)
                .backgroundColor('#3A3D41')
                .borderRadius(3)
                .margin({ left: 4 })
                .onClick(() => {
                  this.onOpenSchematic();
                })
            }
            .width('100%')
            .padding({ left: 10, right: 10, top: 4, bottom: 2 })

            Row() {
              Text(this.autoGui ? '\u25C9' : '\u25CB').fontFamily(this.uiFontFamily)
                .fontSize(14)
                .fontColor(this.autoGui ? '#4FC1FF' : '#8A8A8A')
                .width(18)
              Text('Open result in GUI').fontFamily(this.uiFontFamily)
                .fontSize(11)
                .fontColor('#D0D0D0')
                .layoutWeight(1)
              Text(this.autoGui ? 'stage → ODB, all → GDS' : 'off').fontFamily(this.uiFontFamily)
                .fontSize(9)
                .fontColor('#7A7A7A')
            }
            .width('100%')
            .height(24)
            .padding({ left: 10, right: 10 })
            .onClick(() => {
              this.autoGui = !this.autoGui;
              AppStorage.setOrCreate('flowAutoGui', this.autoGui);
              saveFontSettings();
            })

            if (this.stages.length > 0) {
              Column() {
                ForEach(this.stages, (s: StageInfo) => {
                  this.StageRow(s)
                }, (s: StageInfo) => s.name + s.status + s.seconds.toString()
                  + (this.isStageSelected(s.name) ? '1' : '0'))
              }
              .width('100%')
              .padding({ left: 6, right: 6, top: 2, bottom: 4 })
            }

          } else {
            Column() {
              Text('No project open').fontFamily(this.uiFontFamily)
                .fontSize(12)
                .fontColor('#B0B0B0')
                .width('100%')
                .textAlign(TextAlign.Center)
                .margin({ bottom: 8 })
              Text('Use the Flow menu to open the bundled sky130hd/gcd example, create a new project from it, or open a project folder.')
                .fontFamily(this.uiFontFamily)
                .fontSize(10)
                .fontColor('#8A8A8A')
                .width('100%')
                .margin({ bottom: 8 })
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 18 })
          }

          if (this.status.length > 0) {
            Text(this.status).fontFamily(this.uiFontFamily)
              .fontSize(10)
              .fontColor('#8AB4F8')
              .width('100%')
              .padding({ left: 10, right: 8, bottom: 8 })
              .maxLines(4)
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.TopStart)
      .scrollBar(BarState.Auto)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#252526')
  }
}
