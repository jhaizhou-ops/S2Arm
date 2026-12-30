// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import { UIAbility, Want, AbilityConstant, ConfigurationConstant } from '@kit.AbilityKit';
import { display, window } from '@kit.ArkUI';
import engine from 'libs2aprobehost.so';
import { fileIo as fs } from '@kit.CoreFileKit';
import { stopTouchFeedback } from '../controls/TouchFeedback';
import { installCrashWatcher } from '../controls/Diagnostics';
import { bindStrings } from '../ui/Strings';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    bindStrings(this.context.resourceManager);
    this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    installCrashWatcher(this.context.filesDir);
    this.acceptLaunch(want);
  }
  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void { this.acceptLaunch(want); }
  private acceptLaunch(want: Want): void {
    const id = want.parameters?.['s2armLaunchId'];
    const key = want.parameters?.['s2armGameKey'];
    if (typeof id !== 'string' || typeof key !== 'string' ||
        !/^[a-z0-9][a-z0-9-]{7,63}$/.test(id) || !/^[a-z0-9][a-z0-9-]{0,63}$/.test(key)) return;
    const root = this.context.filesDir;
    const request = root + '/launch-requests/launch-request-' + id + '.json';
    const result = root + '/launch-results/launch-result-' + id + '.json';
    try {
      if (!fs.accessSync(root + '/launch-requests')) fs.mkdirSync(root + '/launch-requests');
      if (!fs.accessSync(root + '/launch-results')) fs.mkdirSync(root + '/launch-results');
      // Never overwrite an ID: retries can observe its result but cannot start another session.
      if (!fs.accessSync(result) && !fs.accessSync(request)) {
        const file = fs.openSync(request + '.tmp', fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
        try { fs.writeSync(file.fd, JSON.stringify({ requestId: id, key: key })); }
        finally { fs.closeSync(file); }
        fs.renameSync(request + '.tmp', request);
      }
      AppStorage.setOrCreate<number>('s2armLaunchVersion', (AppStorage.get<number>('s2armLaunchVersion') ?? 0) + 1);
    } catch (error) { console.error('S2Arm launch request could not be persisted'); }
  }
  private mainWindow: window.Window | undefined;
  private updateAvoidArea(): void {
    if (!this.mainWindow) return;
    try {
      const sys = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cut = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const nav = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const winW = this.mainWindow.getWindowProperties().windowRect.width;
      const density = display.getDefaultDisplaySync().densityPixels || 1;
      const toVp = (px: number): number => {
        if (px <= 0) return 0;
        try { return this.mainWindow ? this.mainWindow.getUIContext().px2vp(px) : px / density; }
        catch (error) { return px / density; }
      };
      const sysTop = sys.topRect.height > 0 ? sys.topRect.top + sys.topRect.height : 0;
      const cutTop = cut.topRect.height > 0 ? cut.topRect.top + cut.topRect.height : 0;
      const topPx = Math.max(sysTop, cutTop);
      const bottomPx = Math.max(sys.bottomRect.height, nav.bottomRect.height);
      const cutLeft = cut.leftRect.width > 0 ? cut.leftRect.left + cut.leftRect.width : 0;
      const leftPx = Math.max(sys.leftRect.width, cutLeft);
      const cutRight = cut.rightRect.width > 0
        ? Math.max(cut.rightRect.width, winW > 0 ? winW - cut.rightRect.left : cut.rightRect.width) : 0;
      const rightPx = Math.max(sys.rightRect.width, cutRight);
      AppStorage.setOrCreate<number>('s2armTopAvoid', toVp(topPx));
      AppStorage.setOrCreate<number>('s2armBottomAvoid', toVp(bottomPx));
      AppStorage.setOrCreate<number>('s2armLeftAvoid', toVp(leftPx));
      AppStorage.setOrCreate<number>('s2armRightAvoid', toVp(rightPx));
    } catch (error) {
      console.warn('S2Arm avoid area read failed: ' + String(error));
    }
  }
  private avoidAreaChanged = (_data: window.AvoidAreaOptions): void => {
    this.updateAvoidArea();
  };
  private focusChanged = (event: window.WindowEventType): void => {
    if (event === window.WindowEventType.WINDOW_ACTIVE) {
      AppStorage.setOrCreate<boolean>('s2armFocused', true);
      engine.focus(true);   // 看门外因四态的焦点：窗口失焦（弹窗 / 通知栏）不算退后台，只透传给服务层
      engine.inputBlocked(AppStorage.get<boolean>('s2armOverlayInputBlocked') ?? false);
    } else if (event === window.WindowEventType.WINDOW_INACTIVE || event === window.WindowEventType.WINDOW_HIDDEN) {
      AppStorage.setOrCreate<boolean>('s2armFocused', false);
      engine.focus(false);
      engine.input(0, 0, 0, 0, 0); engine.inputBlocked(true);
      engine.stopFeedback(); stopTouchFeedback();
    }
  };
  onWindowStageCreate(stage: window.WindowStage): void {
    AppStorage.setOrCreate<boolean>('s2armForeground', true);
    AppStorage.setOrCreate<boolean>('s2armFocused', true);
    AppStorage.setOrCreate<boolean>('s2armOverlayInputBlocked', false);
    this.mainWindow = stage.getMainWindowSync();
    this.mainWindow.on('windowEvent', this.focusChanged);
    this.mainWindow.on('avoidAreaChange', this.avoidAreaChanged);
    this.mainWindow.setPreferredOrientation(window.Orientation.AUTO_ROTATION);
    this.mainWindow.setWindowLayoutFullScreen(true).then(() => { this.updateAvoidArea(); }).catch(() => {});
    this.mainWindow.setWindowSystemBarEnable(['status', 'navigation']).then(() => { this.updateAvoidArea(); }).catch(() => {});
    this.mainWindow.setWindowSystemBarProperties({ statusBarContentColor: '#F5F5F7' }).catch(() => {});
    this.updateAvoidArea();
    stage.loadContent('pages/Index', () => { this.updateAvoidArea(); });
  }
  onForeground(): void {
    AppStorage.setOrCreate<boolean>('s2armForeground', true);
    engine.foreground(true);
    const playing = AppStorage.get<boolean>('s2armPlaying') === true;
    this.mainWindow?.setPreferredOrientation(
      playing ? window.Orientation.AUTO_ROTATION_LANDSCAPE : window.Orientation.AUTO_ROTATION
    );
    this.updateAvoidArea();
    if (playing) this.mainWindow?.setWindowKeepScreenOn(true);
  }
  onBackground(): void {
    AppStorage.setOrCreate<boolean>('s2armForeground', false);
    AppStorage.setOrCreate<boolean>('s2armFocused', false);
    engine.inputBlocked(true); engine.stopFeedback(); stopTouchFeedback();
    engine.foreground(false);
    this.mainWindow?.setWindowKeepScreenOn(false);
  }
  onWindowStageDestroy(): void {
    this.mainWindow?.off('windowEvent', this.focusChanged);
    this.mainWindow?.off('avoidAreaChange', this.avoidAreaChanged);
    engine.inputBlocked(true); engine.stopFeedback(); stopTouchFeedback();
    this.mainWindow = undefined;
  }
}
