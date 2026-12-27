import { FlowRunner, FlowState } from '../common/FlowRunner';

@Component
export struct OutputPane {
  runner: FlowRunner = new FlowRunner();
  @State text: string = '';
  @State status: string = '';
  @State running: boolean = false;

  private scroller: Scroller = new Scroller();
  private cb: (s: FlowState) => void = (s: FlowState) => {};
  private scrollTimer: number = -1;

  aboutToAppear(): void {
    this.cb = (s: FlowState) => {
      const changed: boolean = s.output !== this.text;
      this.text = s.output;
      this.status = s.message;
      this.running = s.running;
      if (changed) {
        this.scrollBottom();
      }
    };
    this.runner.subscribe(this.cb);
    const st: FlowState = this.runner.state;
    this.text = st.output;
    this.status = st.message;
    this.running = st.running;
    this.scrollBottom();
  }

  aboutToDisappear(): void {
    this.runner.unsubscribe(this.cb);
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
      this.scrollTimer = -1;
    }
  }

  private scrollBottom(): void {
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
    }
    this.scrollTimer = setTimeout(() => {
      this.scrollTimer = -1;
      try {
        this.scroller.scrollEdge(Edge.Bottom);
      } catch (e) {
        // not attached yet
      }
    }, 40);
  }

  build() {
    Column() {
      Row() {
        Text(this.running ? 'Flow output (running)' : 'Flow output')
          .fontSize(10)
          .fontColor('#9D9D9D')
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.status.length > 0) {
          Text(this.status)
            .fontSize(10)
            .fontColor(this.status.indexOf('failed') >= 0 ? '#FF8080' : '#8AB4F8')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ right: 8 })
        }
        Text('Clear')
          .fontSize(10)
          .fontColor('#C5C5C5')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .backgroundColor('#3A3D41')
          .borderRadius(3)
          .onClick(() => {
            this.runner.clearOutput();
          })
      }
      .width('100%')
      .height(24)
      .padding({ left: 10, right: 8 })
      .backgroundColor('#252526')
      .border({ width: { bottom: 1 }, color: '#2B2B2B' })

      if (this.text.length === 0) {
        Text('No flow output yet. Start a stage or Run All to stream logs here.')
          .fontSize(12)
          .fontColor('#858585')
          .width('100%')
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
      } else {
        Scroll(this.scroller) {
          Text(this.text)
            .fontSize(12)
            .fontFamily('monospace')
            .fontColor('#D4D4D4')
            .width('100%')
            .padding({ left: 10, right: 10, top: 6, bottom: 14 })
            .copyOption(CopyOptions.LocalDevice)
        }
        .layoutWeight(1)
        .width('100%')
        .align(Alignment.TopStart)
        .scrollBar(BarState.Auto)
        .backgroundColor('#1E1E1E')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#1E1E1E')
  }
}
