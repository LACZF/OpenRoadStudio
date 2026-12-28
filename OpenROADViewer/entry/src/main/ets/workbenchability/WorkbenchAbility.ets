import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window, display } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ensureFontSettings, loadFontSettings } from '../common/FontSettings';
import { ensureTerminalProfiles, loadTerminalProfiles } from '../common/TerminalProfiles';
import { loadAppSettings } from '../common/AppSettings';
import { VIEWER_DEFAULT_PORT } from '../common/ViewerProtocol';
import { ensureTermAssets } from '../common/TermAssets';

const DOMAIN = 0x0000;
const TAG = 'ORWorkbench';

// A separate workbench window.  Each instance is its own UIAbility so closing
// one window does not terminate the others.
export default class WorkbenchAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    ensureFontSettings();
    ensureTerminalProfiles();
    AppStorage.setOrCreate('viewerPort', VIEWER_DEFAULT_PORT);
    AppStorage.setOrCreate('hostPort', 46000);
    AppStorage.setOrCreate('abilityContext', this.context);
    loadFontSettings(this.context).then(() => {
      return loadTerminalProfiles(this.context);
    }).then(() => {
      loadAppSettings();
    }).catch(() => {
      loadAppSettings();
    });
    ensureTermAssets().catch(() => {});
    let startupPath: string = '';
    let openExample: string = '';
    const params: Record<string, Object> | undefined = want.parameters;
    if (params !== undefined) {
      const rawPath: Object | undefined = params['path'];
      if (typeof rawPath === 'string') {
        startupPath = rawPath;
      }
      const rawEx: Object | undefined = params['openExample'];
      if (typeof rawEx === 'string') {
        openExample = rawEx;
      }
    }
    AppStorage.setOrCreate('startupPath', startupPath);
    AppStorage.setOrCreate('pendingNewWindowExample', openExample);
    let density: number = 1;
    try {
      density = display.getDefaultDisplaySync().densityPixels;
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'display density unavailable');
    }
    AppStorage.setOrCreate('density', density);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    const mainWindow: window.Window = windowStage.getMainWindowSync();
    AppStorage.setOrCreate('mainWindow', mainWindow);
    AppStorage.setOrCreate('windowStage', windowStage);
    const cur: number | undefined = AppStorage.get<number>('windowCount');
    AppStorage.setOrCreate('windowCount', (cur === undefined ? 1 : cur) + 1);
    try {
      mainWindow.setWindowTitle('OpenRoad Studio');
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'setWindowTitle failed');
    }
    const props: window.WindowProperties = mainWindow.getWindowProperties();
    AppStorage.setOrCreate('winW', props.windowRect.width);
    AppStorage.setOrCreate('winH', props.windowRect.height);
    mainWindow.on('windowSizeChange', (size: window.Size) => {
      AppStorage.setOrCreate('winW', size.width);
      AppStorage.setOrCreate('winH', size.height);
    });
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      const width: number = Math.floor(d.width * 0.92);
      const height: number = Math.floor(d.height * 0.88);
      mainWindow.resize(width, height).then(() => {
        mainWindow.moveWindowTo(Math.floor((d.width - width) / 2) + 48,
          Math.floor((d.height - height) / 2) + 48).catch((e: BusinessError) => {
          hilog.warn(DOMAIN, TAG, 'moveWindowTo %{public}d', e.code);
        });
      }).catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'resize %{public}d', e.code);
      });
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'display unavailable');
    }
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed %{public}s', JSON.stringify(err));
        return;
      }
      try {
        mainWindow.setWindowDecorVisible(false);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'setWindowDecorVisible failed');
      }
      try {
        mainWindow.setWindowTitleButtonVisible(false, false, false);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'setWindowTitleButtonVisible failed');
      }
    });
  }

  onWindowStageDestroy(): void {
    const cur: number | undefined = AppStorage.get<number>('windowCount');
    const n: number = cur === undefined ? 1 : cur;
    AppStorage.setOrCreate('windowCount', Math.max(0, n - 1));
  }
}
