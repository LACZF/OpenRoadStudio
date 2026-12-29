import { UIAbility, Want } from '@kit.AbilityKit';
import { window, display } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { SessionManager } from '../model/SessionManager';
import { ensureFontSettings } from '../common/FontSettings';

const DOMAIN = 0x0000;
const TAG = 'ORGui';

// One window per `openroad -gui` connection.  It contains only the OpenROAD
// surface: no explorer, tabs, terminal or status bar.  A normal decorated
// window is used so the user can move/minimize/close it.
export default class GuiAbility extends UIAbility {
  private port: number = 0;
  private duplicate: boolean = false;
  private gdsHtml: string = '';
  private gdsTitle: string = '';

  onCreate(want: Want): void {
    ensureFontSettings();
    const params: Record<string, Object> | undefined = want.parameters;
    if (params !== undefined) {
      const raw: Object | undefined = params['port'];
      if (typeof raw === 'number') {
        this.port = raw;
      } else if (typeof raw === 'string') {
        const n: number = Number.parseInt(raw, 10);
        if (!Number.isNaN(n) && n > 0 && n < 65536) {
          this.port = n;
        }
      }
    }
    if (params !== undefined) {
      const rawHtml: Object | undefined = params['gdsHtml'];
      if (typeof rawHtml === 'string') {
        this.gdsHtml = rawHtml;
      }
      const rawTitle: Object | undefined = params['gdsTitle'];
      if (typeof rawTitle === 'string') {
        this.gdsTitle = rawTitle;
      }
    }
    if (this.gdsHtml.length === 0) {
      const pending: string | undefined = AppStorage.get<string>('pendingGdsHtml');
      if (pending !== undefined && pending.length > 0) {
        this.gdsHtml = pending;
        const pendingTitle: string | undefined = AppStorage.get<string>('pendingGdsTitle');
        if (pendingTitle !== undefined) {
          this.gdsTitle = pendingTitle;
        }
        AppStorage.setOrCreate('pendingGdsHtml', '');
      }
    }
    if (this.port > 0 && this.gdsHtml.length === 0) {
      this.duplicate = !SessionManager.instance().claimGuiWindow(this.port);
    }
    hilog.info(DOMAIN, TAG, 'onCreate port=%{public}d gds=%{public}s duplicate=%{public}s',
      this.port, this.gdsHtml, this.duplicate.toString());
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    if (this.duplicate) {
      this.context.terminateSelf().catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'terminate duplicate %{public}d', e.code);
      });
      return;
    }
    const mainWindow: window.Window = windowStage.getMainWindowSync();
    let density: number = AppStorage.get<number>('density') ?? 0;
    if (density <= 0) {
      try {
        density = display.getDefaultDisplaySync().densityPixels;
      } catch (e) {
        density = 1;
      }
      AppStorage.setOrCreate('density', density);
    }
    try {
      const props: window.WindowProperties = mainWindow.getWindowProperties();
      AppStorage.setOrCreate('winW', props.windowRect.width);
      AppStorage.setOrCreate('winH', props.windowRect.height);
    } catch (e) {
      // window metrics unavailable
    }
    mainWindow.on('windowSizeChange', (size: window.Size) => {
      AppStorage.setOrCreate('winW', size.width);
      AppStorage.setOrCreate('winH', size.height);
    });
    try {
      mainWindow.setWindowTitle(this.gdsHtml.length > 0
        ? (this.gdsTitle.length > 0 ? this.gdsTitle : 'OpenROAD GDS Viewer')
        : 'OpenROAD');
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'setWindowTitle %{public}d', e.code);
    }
    AppStorage.setOrCreate('guiPortApp', this.port);
    AppStorage.setOrCreate('gdsHtml', this.gdsHtml);
    const storage: LocalStorage = new LocalStorage();
    storage.setOrCreate('guiPort', this.port);
    storage.setOrCreate('gdsHtml', this.gdsHtml);
    windowStage.loadContent('pages/GuiWindow', storage, (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed %{public}s', JSON.stringify(err));
        return;
      }
      // Keep the native title bar (and its buttons) and give the surface a
      // large, centered window.  Maximizing removes the title bar on this
      // platform, so size the window instead.
      this.fitWindow(mainWindow);
    });
  }

  private fitWindow(mainWindow: window.Window): void {
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      const width: number = Math.floor(d.width * 0.92);
      const height: number = Math.floor(d.height * 0.88);
      const rawSeq: number | undefined = AppStorage.get<number>('guiWindowSeq');
      const seq: number = rawSeq === undefined ? 0 : rawSeq;
      AppStorage.setOrCreate('guiWindowSeq', seq + 1);
      const offset: number = (seq % 4) * 48;
      mainWindow.resize(width, height).then(() => {
        mainWindow.moveWindowTo(Math.floor((d.width - width) / 2) + offset,
          Math.floor((d.height - height) / 2) + offset).catch((e: BusinessError) => {
          hilog.warn(DOMAIN, TAG, 'moveWindowTo %{public}d', e.code);
        });
      }).catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'resize %{public}d', e.code);
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'fitWindow failed');
    }
  }

  onWindowStageDestroy(): void {
    if (this.port > 0 && !this.duplicate) {
      SessionManager.instance().releaseGuiWindow(this.port);
      SessionManager.instance().closeGuiPort(this.port);
    }
  }

  onDestroy(): void {
    if (this.port > 0 && !this.duplicate) {
      SessionManager.instance().releaseGuiWindow(this.port);
    }
  }
}
