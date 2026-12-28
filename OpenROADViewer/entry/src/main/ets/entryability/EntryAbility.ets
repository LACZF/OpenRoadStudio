import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window, display } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { VIEWER_DEFAULT_PORT } from '../common/ViewerProtocol';
import { ensureTermAssets } from '../common/TermAssets';
import { SessionManager } from '../model/SessionManager';
import { ensureFontSettings, loadFontSettings } from '../common/FontSettings';
import { ensureTerminalProfiles, loadTerminalProfiles } from '../common/TerminalProfiles';
import { loadAppSettings } from '../common/AppSettings';

const DOMAIN = 0x0000;
const TAG = 'ORViewer';

export default class EntryAbility extends UIAbility {
  private guiMode: boolean = false;
  private guiPort: number = 0;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    ensureFontSettings();
    ensureTerminalProfiles();
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.error(DOMAIN, TAG, 'setColorMode failed %{public}d', e.code);
    }
    let port: number = VIEWER_DEFAULT_PORT;
    let explicitPort: boolean = false;
    const params: Record<string, Object> | undefined = want.parameters;
    if (params !== undefined) {
      const raw: Object | undefined = params['port'];
      if (typeof raw === 'number') {
        port = raw;
        explicitPort = true;
      } else if (typeof raw === 'string') {
        const n: number = Number.parseInt(raw, 10);
        if (!Number.isNaN(n) && n > 0 && n < 65536) {
          port = n;
          explicitPort = true;
        }
      }
    }
    this.guiMode = explicitPort;
    this.guiPort = port;
    AppStorage.setOrCreate('viewerPort', port);
    let hostPort: number = 46000;
    if (params !== undefined) {
      const rawHost: Object | undefined = params['host'];
      if (typeof rawHost === 'number') {
        hostPort = rawHost;
      } else if (typeof rawHost === 'string') {
        const n: number = Number.parseInt(rawHost, 10);
        if (!Number.isNaN(n) && n > 0 && n < 65536) {
          hostPort = n;
        }
      }
    }
    AppStorage.setOrCreate('hostPort', hostPort);
    // The workbench is self-contained: the ability context is used for the
    // sandbox workspace and for the system file pickers, and `path` opens a
    // file that is already reachable from the app.
    AppStorage.setOrCreate('abilityContext', this.context);
    loadFontSettings(this.context).then(() => {
      return loadTerminalProfiles(this.context);
    }).then(() => {
      loadAppSettings();
    }).catch(() => {
      loadAppSettings();
    });
    if (!this.guiMode) {
      ensureTermAssets().catch(() => {});
    }
    let startupPath: string = '';
    if (params !== undefined) {
      const rawPath: Object | undefined = params['path'];
      if (typeof rawPath === 'string') {
        startupPath = rawPath;
      }
    }
    AppStorage.setOrCreate('startupPath', startupPath);
    // --ps debug 1 shows an on-screen HUD with the input the viewer receives.
    let viewerDebug: boolean = false;
    if (params !== undefined) {
      const rawDebug: Object | undefined = params['debug'];
      if (typeof rawDebug === 'number') {
        viewerDebug = rawDebug !== 0;
      } else if (typeof rawDebug === 'string') {
        viewerDebug = rawDebug !== '' && rawDebug !== '0';
      }
    }
    AppStorage.setOrCreate('viewerDebug', viewerDebug);
    let density: number = 1;
    try {
      density = display.getDefaultDisplaySync().densityPixels;
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.error(DOMAIN, TAG, 'getDefaultDisplaySync failed %{public}d', e.code);
    }
    AppStorage.setOrCreate('density', density);
    hilog.info(DOMAIN, TAG, 'onCreate port=%{public}d density=%{public}s',
      port, density.toString());
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // The GUI plugin starts EntryAbility with a port.  A running workbench is
    // a singleton, so this want would otherwise be ignored and OpenROAD
    // would fall back to VNC.  Forward it to the multiton GUI ability so the
    // workbench stays open and exactly one extra GUI-only window appears.
    const port: number = this.portFromWant(want);
    if (port <= 0) {
      return;
    }
    const params: Record<string, Object> = { 'port': port };
    const target: Want = {
      bundleName: this.context.abilityInfo.bundleName,
      abilityName: 'GuiAbility',
      parameters: params
    };
    this.context.startAbility(target).catch((e: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'start GuiAbility %{public}d', e.code);
    });
  }

  private portFromWant(want: Want): number {
    const params: Record<string, Object> | undefined = want.parameters;
    if (params === undefined) {
      return 0;
    }
    const raw: Object | undefined = params['port'];
    if (typeof raw === 'number') {
      return raw > 0 && raw < 65536 ? raw : 0;
    }
    if (typeof raw === 'string') {
      const n: number = Number.parseInt(raw, 10);
      return !Number.isNaN(n) && n > 0 && n < 65536 ? n : 0;
    }
    return 0;
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    AppStorage.setOrCreate('windowStage', windowStage);
    const wcur: number | undefined = AppStorage.get<number>('windowCount');
    AppStorage.setOrCreate('windowCount', (wcur === undefined ? 0 : wcur) + 1);
    const mainWindow: window.Window = windowStage.getMainWindowSync();
    // The workbench draws its own window buttons; hand the window object to
    // the page so minimize/maximize/close can call it.
    AppStorage.setOrCreate('mainWindow', mainWindow);

    // MKCode/VS Code style: no system window decoration and no separate
    // application title bar.  The workbench itself fills the window, so the
    // first row on screen is the editor tab strip.
    mainWindow.setWindowKeepScreenOn(true).catch((err: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'setWindowKeepScreenOn %{public}d', err.code);
    });
    try {
      mainWindow.setWindowTitle('OpenRoad Studio');
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'setWindowTitle %{public}d', e.code);
    }

    const props: window.WindowProperties = mainWindow.getWindowProperties();
    AppStorage.setOrCreate('winW', props.windowRect.width);
    AppStorage.setOrCreate('winH', props.windowRect.height);

    mainWindow.on('windowSizeChange', (size: window.Size) => {
      AppStorage.setOrCreate('winW', size.width);
      AppStorage.setOrCreate('winH', size.height);
      hilog.info(DOMAIN, TAG, 'windowSizeChange %{public}d x %{public}d', size.width, size.height);
    });

    if (this.guiMode) {
      // Launched by `openroad -gui`: this very window is the GUI-only window.
      // No workbench Index is loaded, so only one window appears.
      SessionManager.instance().listenGui(this.guiPort);
      AppStorage.setOrCreate('guiPortApp', this.guiPort);
      const storage: LocalStorage = new LocalStorage();
      storage.setOrCreate('guiPort', this.guiPort);
      try {
        mainWindow.setWindowTitle('OpenROAD');
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'gui setWindowTitle failed');
      }
      windowStage.loadContent('pages/GuiWindow', storage, (err) => {
        if (err.code) {
          hilog.error(DOMAIN, TAG, 'gui loadContent failed %{public}s', JSON.stringify(err));
          return;
        }
        // Keep the native decorated window and give the GUI surface a large
        // centered area without removing the system title bar.
        this.fitGuiWindow(mainWindow);
      });
      return;
    }

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'content loaded');
      // The decor API only takes effect after the content exists: hide the
      // system title bar and the three window buttons so the workbench is the
      // whole window.
      try {
        mainWindow.setWindowDecorVisible(false);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'post-load setWindowDecorVisible failed');
      }
      try {
        mainWindow.setWindowTitleButtonVisible(false, false, false);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'setWindowTitleButtonVisible failed');
      }
    });
  }

  private fitGuiWindow(mainWindow: window.Window): void {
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
          hilog.warn(DOMAIN, TAG, 'gui moveWindowTo %{public}d', e.code);
        });
      }).catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'gui resize %{public}d', e.code);
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'fitGuiWindow failed');
    }
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onWindowStageDestroy');
    const wcur: number | undefined = AppStorage.get<number>('windowCount');
    const wn: number = wcur === undefined ? 1 : wcur;
    AppStorage.setOrCreate('windowCount', Math.max(0, wn - 1));
    if (this.guiMode && this.guiPort > 0) {
      SessionManager.instance().closeGuiPort(this.guiPort);
    }
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, 'onForeground');
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, 'onBackground');
  }
}
