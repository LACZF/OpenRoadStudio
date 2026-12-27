import { webview } from '@kit.ArkWeb';
import { ViewerPane } from '../view/ViewerPane';

// One GUI window: either an OpenROAD surface driven by the viewer protocol,
// or a rendered final-GDS viewer (KLayout headless render + pan/zoom page).
@Entry
@Component
struct GuiWindow {
  @LocalStorageLink('guiPort') guiPort: number = 0;
  @StorageLink('gdsHtml') gdsHtml: string = '';
  @StorageLink('guiPortApp') appPort: number = 0;
  private gdsController: webview.WebviewController = new webview.WebviewController();

  build() {
    Column() {
      if (this.gdsHtml.length > 0) {
        Web({ src: 'file://' + this.gdsHtml, controller: this.gdsController })
          .width('100%')
          .height('100%')
          .fileAccess(true)
          .domStorageAccess(true)
          .backgroundColor('#111111')
      } else if (this.guiPort > 0 || this.appPort > 0) {
        ViewerPane({ port: this.guiPort > 0 ? this.guiPort : this.appPort })
      } else {
        Text('No OpenROAD session')
          .fontSize(13)
          .fontColor('#C08080')
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(Color.Black)
  }
}
