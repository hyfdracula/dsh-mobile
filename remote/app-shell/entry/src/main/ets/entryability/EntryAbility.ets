import preferences from '@ohos.data.preferences';
import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { Adaptive } from '../common/Adaptive';
import { AppCtx } from '../common/AppCtx';
import { Drafts } from '../common/Drafts';
import { Marks } from '../common/Marks';
import { Net } from '../common/Net';
import { PushBridge } from '../common/PushBridge';
import { SafeArea } from '../common/SafeArea';
import { applyTheme, isApplyingColorMode, THEME_AUTO } from '../common/Theme';
import { Tokens } from '../common/Tokens';

const TAG: string = 'AgentMobile';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(0x0000, TAG, 'Ability onCreate');
    AppCtx.bindAbility(this.context);
    if (this.context.config !== undefined && this.context.config.colorMode !== undefined) {
      AppStorage.setOrCreate('sysDark',
        this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    }
    PushBridge.attachAbility(this);
    this.takeSession(want);
  }

  /** 通知点击（应用已在后台时走这里） */
  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(0x0000, TAG, 'Ability onNewWant');
    this.takeSession(want);
  }

  /** 系统深浅色变更时同步到 AppStorage，供跟随系统模式实时刷新（忽略手动固定深/浅色触发的回调） */
  onConfigurationUpdate(newConfig: Configuration): void {
    const mode: string = AppStorage.get<string>('themeMode') ?? THEME_AUTO;
    if (isApplyingColorMode()) {
      return;
    }
    if (mode !== THEME_AUTO) {
      return;
    }
    if (newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ||
      newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
      const isDark: boolean = newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      console.info('DSH_THEME cfgUpdate mode=' + mode + ' sysDark=' + isDark);
      AppStorage.setOrCreate('sysDark', isDark);
      AppStorage.setOrCreate('sysConfigTick', Date.now());
    }
  }

  /**
   * 同步写入通知跳转的 sessionId，由 ShellPage 在挂载及 @Watch 时消费，避免定时竞态。
   */
  private takeSession(want: Want): void {
    const params: Record<string, Object> | undefined = want.parameters;
    if (params === undefined) {
      return;
    }
    let id: string = '';
    const direct: Object | undefined = params['sessionId'];
    if (direct !== undefined) {
      id = String(direct).trim();
    }
    if (id === '') {
      const nested: Object | undefined = params['data'];
      if (typeof nested === 'string') {
        try {
          const parsed = JSON.parse(nested) as Record<string, Object>;
          if (parsed !== null && parsed !== undefined && parsed['sessionId'] !== undefined) {
            id = String(parsed['sessionId']).trim();
          }
        } catch (e) {
          // ignore invalid JSON click data
        }
      } else if (nested !== undefined && typeof nested === 'object') {
        const bag: Record<string, Object> = nested as Record<string, Object>;
        if (bag['sessionId'] !== undefined) {
          id = String(bag['sessionId']).trim();
        }
      }
    }
    if (id === '') {
      return;
    }
    AppStorage.setOrCreate('pendingOpenSession', id);
    AppStorage.setOrCreate('openSessionReq', id + '|' + Date.now());
    hilog.info(0x0000, TAG, 'open session from notification');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    AppCtx.bindAbility(this.context);
    void this.setupWindowAndLoad(windowStage);
  }

  private async setupWindowAndLoad(windowStage: window.WindowStage): Promise<void> {
    try {
      const win: window.Window = windowStage.getMainWindowSync();
      AppCtx.bindWindow(win);
      // 1. 预注入上次真实安全区高度与主题底色，在系统启动屏退场前完成全部窗口几何与配色就绪
      SafeArea.preloadSavedInsets(this.context);
      const sysDark: boolean = AppStorage.get<boolean>('sysDark') === true;
      let savedTheme: string = THEME_AUTO;
      try {
        const pref: preferences.Preferences = preferences.getPreferencesSync(this.context, { name: 'dsh_mobile_cfg' });
        savedTheme = pref.getSync('theme', THEME_AUTO) as string;
      } catch (_e) {
        savedTheme = THEME_AUTO;
      }
      applyTheme(savedTheme, sysDark);
      try {
        win.setWindowBackgroundColor(Tokens.bg);
      } catch (_e) {
      }
      SafeArea.attach(win);

      // 2. 等待全屏沉浸、系统栏隐藏与前景色全部落定后再 loadContent，彻底消除首帧安全区跳动与微闪
      const initTasks: Array<Promise<void>> = [
        win.setWindowLayoutFullScreen(true).catch((e: BusinessError) => {
          hilog.error(0x0000, TAG, 'layoutFullScreen failed: %{public}s', JSON.stringify(e));
        }),
        win.setWindowSystemBarEnable(['status']).catch((e: BusinessError) => {
          hilog.error(0x0000, TAG, 'barEnable failed: %{public}s', JSON.stringify(e));
        }),
        SafeArea.syncSystemBarAsync(Tokens.isDark, Tokens.bg)
      ];
      await Promise.all(initTasks);
      SafeArea.refreshInsets(win);
      Adaptive.attach(win);

      windowStage.loadContent('pages/Index', (err) => {
        if (err.code) {
          hilog.error(0x0000, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
          return;
        }
        AppCtx.bindWindow(win);
        SafeArea.attach(win);
        Adaptive.attach(win);
        SafeArea.setKeyboardResize(win);
      });
    } catch (err) {
      hilog.error(0x0000, TAG, 'window setup failed: %{public}s', JSON.stringify(err));
    }
  }

  onDestroy(): void {
    Drafts.flush();
    Marks.flush();
    Adaptive.detach();
    SafeArea.detach();
    Net.stop();
    PushBridge.dispose();
    AppCtx.clearWindow();
    hilog.info(0x0000, TAG, 'Ability onDestroy');
  }
}
