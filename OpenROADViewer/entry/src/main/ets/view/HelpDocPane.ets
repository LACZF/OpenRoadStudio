import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { readFile } from '../common/LocalFs';

const TAG: string = 'ORStudio';

@Component
export struct HelpDocPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop @Watch('onPathChanged') path: string = '';
  @Prop title: string = '';

  @State problem: string = '';
  private controller: webview.WebviewController = new webview.WebviewController();
  private loaded: boolean = false;

  aboutToAppear(): void {
    if (this.path.length === 0) {
      this.problem = 'No help page selected.';
    } else {
      this.problem = '';
    }
  }

  onPathChanged(): void {
    if (this.path.length === 0) {
      this.problem = 'No help page selected.';
      return;
    }
    this.problem = '';
    const url: string = 'file://' + this.path;
    const load = (): void => {
      try {
        this.controller.loadUrl(url);
      } catch (e) {
        // The webview may still be attaching; try once more shortly.
        setTimeout(() => {
          try {
            this.controller.loadUrl(url);
          } catch (e2) {
            hilog.warn(0x0000, TAG, 'help page load failed');
          }
        }, 80);
      }
    };
    setTimeout(load, 0);
  }

  build() {
    Column() {
      Row() {
        Text('\u279C').fontFamily(this.uiFontFamily)
          .fontSize(13)
          .fontColor('#8A8A8A')
          .width(24)
          .textAlign(TextAlign.Center)
        Text(this.title).fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#CCCCCC')
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('Offline docs').fontFamily(this.uiFontFamily)
          .fontSize(9)
          .fontColor('#6A6A6A')
      }
      .width('100%')
      .height(26)
      .padding({ left: 6, right: 10 })
      .backgroundColor('#252526')
      .border({ width: { bottom: 1 }, color: '#2B2B2B' })

      if (this.problem.length > 0) {
        Text(this.problem).fontFamily(this.uiFontFamily)
          .fontSize(12)
          .fontColor('#FF8080')
          .width('100%')
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
      } else {
        Web({ src: 'file://' + this.path, controller: this.controller })
          .width('100%')
          .layoutWeight(1)
          .backgroundColor('#1E1E1E')
          .fileAccess(true)
          .domStorageAccess(true)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#1E1E1E')
  }
}
