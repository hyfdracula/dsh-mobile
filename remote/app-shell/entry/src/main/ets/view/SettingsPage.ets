import preferences from '@ohos.data.preferences';
import { bundleManager } from '@kit.AbilityKit';
import { HdsNavDestination, HdsNavigationTitleBarOptions } from '@kit.UIDesignKit';
import { Api, ApiInfo, SessionRow } from '../common/Api';
import { AppCtx } from '../common/AppCtx';
import { AppIcon, ICON_LIGHT } from '../common/AppIcon';
import { CardIcon } from '../common/CardIcon';
import { PageHeader, buildTransparentHdsTitle } from '../common/Chrome';
import { Haptics } from '../common/Haptics';
import { LegalDocKind } from '../common/LegalDocs';
import { LinkLog } from '../common/LinkLog';
import { Machines } from '../common/Machines';
import { Mat } from '../common/Mat';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../common/Motion';
import { Pairing } from '../common/Pairing';
import { PushBridge } from '../common/PushBridge';
import { Toast } from '../common/Toast';
import { Tokens } from '../common/Tokens';
import { ChatParam } from '../common/Types';
import { Unread } from '../common/Unread';
import { AboutPanel, AboutRow } from './AboutPanel';
import { AgentEnginesPanel } from './AgentEnginesPanel';
import { AgentPanel } from './AgentPanel';
import { AppearancePanel } from './AppearancePanel';
import { ChangelogPanel } from './ChangelogPanel';
import { ConnectAddressPanel } from './ConnectForm';
import { ConnectPanel } from './ConnectPanel';
import { DataStoragePanel } from './DataStoragePanel';
import { ExtrasPanel } from './ExtrasPanel';
import { FeedbackPage } from './FeedbackPage';
import { NotifyPanel } from './NotifyPanel';
import { PairPage } from './PairPage';
import { ReadingSheetOverlay } from './ReadingSheetOverlay';
import { StoragePage } from './StoragePage';
import { WebConsolePage } from './WebConsolePage';
import { DeskLoginSheet } from './desk/DeskLoginSheet';

interface NavRow {
  id: string;
  name: string;
  hint: string;
}

const AGENT_GROUP_ROWS: NavRow[] = [
  { id: 'connect', name: '连接与设备', hint: '多电脑切换、网络策略与外网配置' },
  { id: 'agents', name: 'Agent 引擎与控制台', hint: '多智能体引擎、预设、插件与控制台' }
];

const PREF_GROUP_ROWS: NavRow[] = [
  { id: 'appearance', name: '外观与交互', hint: '深浅模式、沉浸光感、应用图标与交互' },
  { id: 'notify', name: '通知', hint: '回合完成提醒与系统权限' }
];

const DATA_GROUP_ROWS: NavRow[] = [
  { id: 'data', name: '数据与存储', hint: '缓存空间、草稿与待发清理' },
  { id: 'about', name: '关于与协议', hint: '版本、更新说明、反馈与隐私协议' }
];

/**
 * 设置页信息架构协调器：
 * - 顶部状态概览 Hero 卡片（仅展示连接状态，不可点击，连接入口收口在下方「连接与设备」）；
 * - 三大语义分组卡片：「电脑与智能体」、「偏好设置」、「数据与支持」；
 * - 所有二级/三级功能页统一采用全屏水平推拉 + 页内逐卡绽放，仅保留隐私政策/用户协议/开源许可
 *   与外网访问向导为景深高斯模糊悬浮阅读卡，并完整适配全局沉浸光感开关。
 */
@Component
export struct SettingsPage {
  @Consume('stack') rootStack: NavPathStack;
  api: Api = new Api('', '');
  @Prop @Watch('onConnProp') wanBase: string = '';
  @Prop @Watch('onConnProp') token0: string = '';
  @Prop machineName: string = '';
  @Prop netMode: string = 'auto';
  @Prop autoLan: boolean = true;
  @Prop @Watch('onHapticsProp') haptics: boolean = true;
  @Prop @Watch('onHdsProp') hdsOn: boolean = true;
  @Prop themeMode: string = 'auto';
  @Prop systemDark: boolean = true;
  forceWan: boolean = false;
  defaultLan: string = '';

  onSave: (b: string, t: string) => void = () => {};
  onSaveLan: (
    b: string,
    t: string,
    lan: string[],
    hostId?: string,
    e2eePub?: string,
    hostName?: string,
    isCustomName?: boolean,
    rawHost?: string
  ) => void = () => {};
  onPickMachine: (id: string) => void = () => {};
  onRemoveMachine: (id: string) => void = () => {};
  onAddMachine: (wan: string, token: string, name: string) => void = () => {};
  onTheme: (m: string) => void = () => {};
  onNetMode: (m: string) => void = () => {};
  onHaptics: (v: boolean) => void = () => {};
  onHds: (v: boolean) => void = () => {};
  onWan: (v: boolean) => void = () => {};
  onAutoLan: (v: boolean) => void = () => {};
  onReset: () => void = () => {};

  @StorageLink('topInset') topInset: number = 40;
  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('themeBg') themeBg: string = Tokens.bg;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('machinesVer') machinesVer: number = 0;
  @StorageLink('machineName') liveMachineName: string = '';
  @StorageLink('settingsSub') sub: string = '';
  @StorageLink('settingsBack') @Watch('onSettingsBack') settingsBack: number = 0;
  @StorageLink('machineEpoch') @Watch('onMachineEpoch') machineEpoch: number = 0;
  @StorageLink('linkEncrypted') linkEncrypted: boolean = false;
  @StorageLink('wideScreen') wideScreen: boolean = false;
  @StorageLink('unreadCount') unreadCount: number = 0;
  @StorageLink('appIconStyle') appIconStyle: string = ICON_LIGHT;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;
  @StorageLink('sheetOpen') sheetOpen: boolean = false;
  @StorageLink('shellTab') @Watch('onShellTabChange') shellTab: number = 0;
  @StorageLink('deskUnlocked') deskUnlocked: boolean = false;

  @State private deskSheetOpen: boolean = false;
  @State private pairEntry: string = '';
  @State private dataRefreshTick: number = 0;
  @State private hapticsUi: boolean = true;
  @State private hdsUi: boolean = true;
  @State private enterSendUi: boolean = true;
  @State private compactHistoryUi: boolean = false;
  @State private textScaleUi: number = 1;
  @State private rootEntered: boolean = false;
  private rootEnterTimer: number = -1;
  private lastTab: number = 0;
  private rootWave: BloomWaveTracker = new BloomWaveTracker();

  // 仅用于「隐私政策 / 用户协议 / 开源许可 / 外网向导（AI 与隧道）」的高帧率隔离悬浮阅读卡
  @State private readingRoute: string = '';
  @State private readingMounted: boolean = false;
  @State private readingCloseSignal: number = 0;

  @State private info: ApiInfo | null = null;
  @State private base: string = '';
  @State private lan: boolean = false;
  @State private err: string = '';
  @State private loading: boolean = true;

  @State private editBase: string = '';
  @State private editToken: string = '';
  @State private saved: string = '';
  @State private saveErr: string = '';
  @State private saving: boolean = false;
  @State private saveStage: number = 0;
  @State private saveDetail: string = '';
  @State private saveElapsed: number = 0;

  @State private notifyDone: boolean = true;
  @State private notifyBgOnly: boolean = true;
  @State private notifyShowTitle: boolean = true;
  @State private verText: string = 'Agent远程控制台';
  @State private answerMode: string = 'phone';
  @State private answerBusy: boolean = false;
  @State private devCount: number = -1;

  private linkTimer: number = -1;
  private saveTimer: number = -1;
  private subStack: NavPathStack = new NavPathStack();
  private static cachedInfo: ApiInfo | null = null;
  private static cachedBase: string = '';
  private static cachedLan: boolean = false;

  private onConnProp(): void {
    if (this.wanBase !== '') {
      this.editBase = this.wanBase;
    }
    if (this.token0 !== '') {
      this.editToken = this.token0;
    }
  }

  private onMachineEpoch(): void {
    this.editBase = this.wanBase;
    this.editToken = this.token0;
    this.saved = '';
    this.saveErr = '';
    this.info = null;
    this.base = '';
    this.err = '';
    this.devCount = -1;
    SettingsPage.cachedInfo = null;
    SettingsPage.cachedBase = '';
    SettingsPage.cachedLan = false;
    void this.load();
    void this.loadDeviceCount();
    if (this.token0 !== '' && this.wanBase !== '') {
      void this.api.backends(false).catch(() => {});
    }
  }

  private onHapticsProp(): void {
    if (this.hapticsUi !== this.haptics) {
      this.hapticsUi = this.haptics;
    }
  }

  private onHdsProp(): void {
    if (this.hdsUi !== this.hdsOn) {
      this.hdsUi = this.hdsOn;
    }
  }

  private syncSubFromStack(): void {
    const names: string[] = this.subStack.getAllPathName();
    AppStorage.setOrCreate('settingsSubStack', names.join('|'));
    if (names.length > 0) {
      this.sub = names[names.length - 1];
    } else if (this.readingMounted && this.readingRoute !== '') {
      this.sub = this.readingRoute;
    } else {
      this.sub = '';
    }
  }

  private openReadingSheet(route: string): void {
    LinkLog.record('NAV', 'reading ' + route);
    this.readingRoute = route;
    this.readingCloseSignal = 0;
    this.readingMounted = true;
    this.sheetOpen = true;
    this.syncSubFromStack();
  }

  private closeReadingSheet(): void {
    if (!this.readingMounted) {
      this.sheetOpen = false;
      this.syncSubFromStack();
      return;
    }
    this.readingCloseSignal += 1;
  }

  private finishReadingSheetClose(): void {
    this.readingMounted = false;
    this.readingRoute = '';
    this.readingCloseSignal = 0;
    this.sheetOpen = false;
    this.syncSubFromStack();
  }

  private openSettingEntry(id: string): void {
    Haptics.tap();
    LinkLog.record('NAV', 'open ' + id);
    this.subStack.pushPathByName(id, null);
    this.syncSubFromStack();
  }

  private onSettingsBack(): void {
    if (this.readingMounted) {
      this.closeReadingSheet();
      return;
    }
    if (this.sub === 'feedback') {
      const at: string | undefined = AppStorage.get<string>('fbStage');
      if (at !== undefined && at !== '' && at !== 'entry') {
        const n: number | undefined = AppStorage.get<number>('fbBack');
        AppStorage.setOrCreate('fbBack', (n === undefined ? 0 : n) + 1);
        return;
      }
    }
    if (this.sub !== '') {
      this.closeSub();
    }
  }

  aboutToAppear(): void {
    this.hapticsUi = this.haptics;
    this.hdsUi = this.hdsOn;
    const es: boolean | undefined = AppStorage.get<boolean>('enterSend');
    this.enterSendUi = es !== undefined ? es : true;
    this.compactHistoryUi = AppStorage.get<boolean>('compactHistory') === true;
    const ts: number | undefined = AppStorage.get<number>('textScale');
    this.textScaleUi = ts !== undefined && ts > 0 ? ts : 1;
    this.readVersion();
    const suppressEnter: boolean = Motion.isEnterSuppressed();
    if (suppressEnter) {
      // 主题平滑重建时无动画还原用户当前停留的设置子页栈，绝不踢回根目录
      const savedStack: string = AppStorage.get<string>('settingsSubStack') ?? '';
      if (savedStack !== '') {
        const parts: string[] = savedStack.split('|');
        for (let i = 0; i < parts.length; i++) {
          const p: string = parts[i].trim();
          if (p !== '') {
            this.subStack.pushPathByName(p, null, false);
          }
        }
      }
      if (SettingsPage.cachedInfo !== null) {
        this.info = SettingsPage.cachedInfo;
        this.base = SettingsPage.cachedBase;
        this.lan = SettingsPage.cachedLan;
        this.loading = false;
      } else {
        this.lan = this.api.isLan();
      }
    } else {
      this.lan = this.api.isLan();
    }
    this.syncSubFromStack();
    const nd: boolean | undefined = AppStorage.get<boolean>('notifyDone');
    const nb: boolean | undefined = AppStorage.get<boolean>('notifyBgOnly');
    const nst: boolean | undefined = AppStorage.get<boolean>('notifyShowTitle');
    this.notifyDone = nd !== undefined ? nd : true;
    this.notifyBgOnly = nb !== undefined ? nb : true;
    this.notifyShowTitle = nst !== undefined ? nst : true;
    this.editBase = this.wanBase;
    this.editToken = this.token0;
    this.lastTab = this.shellTab;
    if (!Motion.isFlagship(this.motionMode) || suppressEnter) {
      this.rootEntered = true;
    } else if (this.shellTab === this.settingsTabIdx()) {
      this.rootEntered = false;
      this.scheduleRootEnter(24);
    } else {
      this.rootEntered = false;
    }
    void this.load();
    if (this.token0 !== '' && this.wanBase !== '' && Api.cachedBackends(Machines.activeId()).length === 0) {
      void this.api.backends(false).catch(() => {});
    }
    this.linkTimer = setInterval(() => {
      const lanNow: boolean = this.api.isLan();
      if (lanNow !== this.lan) {
        this.lan = lanNow;
      }
    }, 2000);
  }

  private clearRootEnterTimer(): void {
    if (this.rootEnterTimer >= 0) {
      clearTimeout(this.rootEnterTimer);
      this.rootEnterTimer = -1;
    }
  }

  private settingsTabIdx(): number {
    return this.deskUnlocked ? 2 : 1;
  }

  private scheduleRootEnter(waitMs: number): void {
    this.clearRootEnterTimer();
    this.rootEnterTimer = setTimeout(() => {
      this.rootEnterTimer = -1;
      if (this.shellTab === this.settingsTabIdx()) {
        this.rootEntered = true;
      }
    }, waitMs);
  }

  private onShellTabChange(): void {
    this.clearRootEnterTimer();
    if (!Motion.isFlagship(this.motionMode)) {
      this.rootEntered = true;
      this.lastTab = this.shellTab;
      return;
    }
    const targetIdx: number = this.settingsTabIdx();
    if (this.shellTab !== targetIdx) {
      // 离开设置页时在离屏态无动画归位，再次切回时零闪现、零顶部大卡片反向收缩
      this.rootEntered = false;
    } else if (this.lastTab !== targetIdx) {
      if (this.sub === '' && !this.readingMounted) {
        this.rootEntered = false;
        this.scheduleRootEnter(24);
      } else {
        this.rootEntered = true;
      }
    }
    this.lastTab = this.shellTab;
  }

  aboutToDisappear(): void {
    if (this.linkTimer >= 0) {
      clearInterval(this.linkTimer);
      this.linkTimer = -1;
    }
    this.stopSaveTimer();
    this.clearRootEnterTimer();
  }

  private startSaveTimer(): void {
    this.stopSaveTimer();
    const t0: number = Date.now();
    this.saveElapsed = 0;
    this.saveTimer = setInterval(() => {
      this.saveElapsed = Math.round((Date.now() - t0) / 100) / 10;
    }, 100);
  }

  private stopSaveTimer(): void {
    if (this.saveTimer >= 0) {
      clearInterval(this.saveTimer);
      this.saveTimer = -1;
    }
  }

  private async load(): Promise<void> {
    const reqEpoch: number = this.machineEpoch;
    if (this.info === null) {
      this.loading = true;
    }
    try {
      const nextInfo: ApiInfo = await this.api.info();
      if (reqEpoch !== this.machineEpoch) {
        return;
      }
      this.info = nextInfo;
      this.base = this.api.currentBase();
      this.lan = this.api.isLan();
      SettingsPage.cachedInfo = this.info;
      SettingsPage.cachedBase = this.base;
      SettingsPage.cachedLan = this.lan;
      this.err = '';
    } catch (e) {
      if (reqEpoch !== this.machineEpoch) {
        return;
      }
      this.err = (e as Error).message;
    } finally {
      if (reqEpoch === this.machineEpoch) {
        this.loading = false;
      }
    }
  }

  private activeMachineLabel(): string {
    return this.liveMachineName !== '' ? this.liveMachineName : this.machineName;
  }

  private async reconnectHost(): Promise<void> {
    await this.api.poke();
    await this.load();
    void this.loadDeviceCount();
    if (this.err === '') {
      Haptics.success();
      const label: string = this.activeMachineLabel() !== ''
        ? this.activeMachineLabel()
        : (this.info !== null ? this.info.host : '在线');
      Toast.ok('已刷新连接 · ' + label);
    } else {
      Toast.err(this.err);
    }
  }

  private async doSave(): Promise<void> {
    if (this.saving) {
      return;
    }
    const rawBase: string = this.editBase.trim();
    const rawToken: string = this.editToken.trim();
    if (rawBase === '' || rawToken === '') {
      Haptics.error();
      this.saved = '';
      this.saveErr = '连接地址与访问令牌均不能为空。';
      return;
    }
    if (rawBase.indexOf('://') >= 0 && !/^https?:\/\//i.test(rawBase)) {
      Haptics.error();
      this.saved = '';
      this.saveErr = '地址协议仅支持 http:// 或 https://。';
      return;
    }
    const normBase: string = Pairing.normalizeBase(rawBase);
    if (!/^https?:\/\/[^\s/]+/i.test(normBase)) {
      Haptics.error();
      this.saved = '';
      this.saveErr = '连接地址格式不合法，请检查后重试。';
      return;
    }
    this.editBase = normBase;
    this.editToken = rawToken;
    this.saving = true;
    this.saved = '';
    this.saveErr = '';
    this.saveStage = 0;
    this.saveDetail = '正在写入新连接地址 · ' + normBase;
    this.startSaveTimer();
    try {
      this.onSave(normBase, rawToken);
      this.saveStage = 1;
      this.saveDetail = '正在探测可达入口…';
      await this.api.poke((st: number, det: string) => {
        this.saveStage = 1;
        this.saveDetail = det;
      });
      this.saveStage = 2;
      this.saveDetail = '正在验证访问令牌与电脑状态…';
      const inf: ApiInfo = await this.api.info((st: number, det: string) => {
        this.saveStage = 2;
        this.saveDetail = det;
      });
      this.info = inf;
      this.base = this.api.currentBase();
      this.lan = this.api.isLan();
      this.err = '';
      this.saveErr = '';
      const label: string = this.activeMachineLabel() !== '' ? this.activeMachineLabel() : inf.host;
      this.saved = '已连接 · ' + label;
      void this.loadDeviceCount();
      Haptics.success();
      Toast.ok('已连接 ' + label);
    } catch (e) {
      const msg: string = (e as Error).message !== undefined && (e as Error).message !== ''
        ? (e as Error).message
        : '无法连接到该地址，请检查电脑端网关是否开启或令牌是否正确';
      Haptics.error();
      this.err = msg;
      this.saveErr = msg;
      this.saved = '';
    } finally {
      this.stopSaveTimer();
      this.saving = false;
    }
  }

  private async loadDeviceCount(): Promise<void> {
    const reqEpoch: number = this.machineEpoch;
    try {
      const rows: SessionRow[] = await this.api.sessions();
      if (reqEpoch !== this.machineEpoch) {
        return;
      }
      this.devCount = rows.length;
    } catch (e) {
      if (reqEpoch === this.machineEpoch) {
        this.devCount = -1;
      }
    }
  }

  private async loadAnswerMode(): Promise<void> {
    try {
      const m: string = await this.api.answerMode();
      if (m === 'phone' || m === 'desktop') {
        this.answerMode = m;
      }
    } catch (e) {
      // 旧网关无该路由时保留默认手机为主
    }
  }

  private async setAnswerMode(mode: string): Promise<void> {
    const old: string = this.answerMode;
    this.answerMode = mode;
    this.answerBusy = true;
    try {
      const m: string = await this.api.setAnswerMode(mode);
      this.answerMode = (m === 'desktop' || m === 'phone') ? m : mode;
    } catch (e) {
      this.answerMode = old;
      Toast.err('切换失败：' + (e as Error).message);
    } finally {
      this.answerBusy = false;
    }
  }

  private readVersion(): void {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.verText = 'Agent远程控制台 v' + info.versionName;
    } catch (e) {
      this.verText = 'Agent远程控制台';
    }
  }

  private async savePrefFlag(key: string, v: boolean): Promise<void> {
    AppStorage.setOrCreate(key, v);
    try {
      const p = await preferences.getPreferences(AppCtx.ability(), 'dsh_mobile_cfg');
      await p.put(key, v ? '1' : '0');
      await p.flush();
    } catch (e) {
      console.info('AM_CFG save failed key=' + key);
    }
  }

  private async saveTextScale(v: number): Promise<void> {
    try {
      const p = await preferences.getPreferences(AppCtx.ability(), 'dsh_mobile_cfg');
      await p.put('textScale', String(v));
      await p.flush();
    } catch (e) {
      console.info('AM_CFG textScale save failed');
    }
  }

  private closeSub(): void {
    if (this.subStack.size() > 0) {
      this.subStack.pop();
    }
    this.syncSubFromStack();
  }

  private popAllPairSub(): void {
    let guard: number = 0;
    while (this.subStack.size() > 0 && guard < 8) {
      const names: string[] = this.subStack.getAllPathName();
      const top: string = names.length > 0 ? names[names.length - 1] : '';
      if (top !== 'pair' && top !== 'pair_prepare' && top !== 'pair_connect') {
        break;
      }
      this.subStack.pop(false);
      guard++;
    }
    this.syncSubFromStack();
  }

  private switchPairSub(target: string): void {
    const names: string[] = this.subStack.getAllPathName();
    if (names.length >= 2 && names[names.length - 2] === target) {
      this.subStack.pop();
    } else {
      this.subStack.pushPathByName(target, null);
    }
    this.syncSubFromStack();
  }

  private clearUnread(): void {
    Unread.clearAll();
    Haptics.success();
    Toast.ok('已清除全部未读与桌面红点');
  }

  private panelMaxWidth(): number {
    return this.wideScreen ? 680 : 520;
  }

  private bannerStatusText(): string {
    if (this.loading) {
      return '正在检测连接…';
    }
    if (this.err !== '') {
      return '未连接 · 请在下方「连接与设备」管理';
    }
    const route: string = this.lan ? '已连接 · 局域网直连' : '已连接 · 公网入口';
    return this.linkEncrypted ? route + ' · 端到端加密' : route;
  }

  private isFullScreenSub(name: string): boolean {
    return name === 'pair' || name === 'pair_prepare' || name === 'pair_connect' ||
      name === 'feedback' || name === 'storage' ||
      name === 'extras_plugins' || name === 'extras_schedules' || name === 'web_console';
  }

  private subTitleOf(name: string): string {
    if (name === 'connect') return '连接与设备';
    if (name === 'connect_address') return '连接地址与外网';
    if (name === 'agents') return 'Agent 引擎与控制台';
    if (name === 'agent_engines') return '电脑端智能体引擎';
    if (name === 'appearance') return '外观与交互';
    if (name === 'notify') return '通知';
    if (name === 'data') return '数据与存储';
    if (name === 'about_changelog') return '更新说明';
    return '关于与协议';
  }

  private navIconTone(id: string): string {
    if (id === 'connect') return 'blue';
    if (id === 'agents') return 'violet';
    if (id === 'appearance') return 'amber';
    if (id === 'notify') return 'green';
    if (id === 'data') return 'teal';
    return 'neutral';
  }

  private navIconSymbol(id: string): Resource {
    if (id === 'connect') return $r('sys.symbol.display');
    if (id === 'agents') return $r('sys.symbol.wand_and_stars');
    if (id === 'appearance') return $r('sys.symbol.paintbrush_pointed_circle_fill');
    if (id === 'notify') return $r('sys.symbol.bell_fill');
    if (id === 'data') return $r('sys.symbol.externaldrive_fill');
    return $r('sys.symbol.info_circle_fill');
  }

  private aboutRows(): AboutRow[] {
    const label: string = this.activeMachineLabel();
    const hostDisp: string = label !== '' ? label : (this.info !== null ? this.info.host : '');
    return [
      { k: '客户端', v: this.verText, mono: false },
      { k: '电脑网关', v: this.info !== null ? (this.info.version + ' · ' + hostDisp) : '未连接', mono: false },
      { k: '监听端口', v: this.info !== null ? String(this.info.port) : '-', mono: true },
      { k: '数据流向', v: '仅在授权设备间加密传输', mono: false }
    ];
  }

  @Builder
  rootHeader() {
    Row() {
      Text('设置')
        .fontSize(Tokens.fsDisplay)
        .fontWeight(FontWeight.Bold)
        .fontColor(Tokens.fg)
        .animation(null)
        .opacity(this.rootEntered ? 1 : 0)
        .animation(this.rootEntered ? Motion.headerPopOpacityAnim(Motion.HEADER_DELAY_RIGHT_OUTER, this.motionMode, 220) : null)
        .translate({ x: this.rootEntered ? 0 : Math.abs(Motion.HEADER_SLIDE_RIGHT_OUTER_X) })
        .animation(this.rootEntered ? Motion.headerPopScaleAnim(Motion.HEADER_DELAY_RIGHT_OUTER, this.motionMode) : null)
      Blank()
    }
    .width('100%').height(52).padding({ left: 16, right: 16 })
    .margin({ top: this.topInset }).alignItems(VerticalAlign.Center)
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  groupTitle(text: string, topGap: number, waveKey: string, fallbackDistVp: number) {
    Text(text)
      .fontSize(Tokens.fsCaption)
      .fontColor(Tokens.dim2)
      .letterSpacing(1.4)
      .margin({ left: 6, top: topGap, bottom: 8 })
      .onAreaChange((_old: Area, area: Area) => {
        this.rootWave.record(waveKey, area);
      })
      .animation(null)
      .opacity(this.rootEntered ? 1 : 0)
      .animation(this.rootEntered
        ? Motion.bloomHeaderOpacityAnimByDist(this.rootWave.distanceOf(waveKey, fallbackDistVp), this.motionMode, 12)
        : null)
      .scale({
        x: this.rootEntered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        y: this.rootEntered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        centerX: '0%',
        centerY: '50%'
      })
      .animation(this.rootEntered
        ? Motion.bloomHeaderScaleAnimByDist(this.rootWave.distanceOf(waveKey, fallbackDistVp), this.motionMode, 12)
        : null)
  }

  @Builder
  navRowCard(r: NavRow, fallbackDistVp: number) {
    Row() {
      CardIcon({
        symbol: this.navIconSymbol(r.id),
        badgeSize: 24,
        glyphSize: 22,
        entered: this.rootEntered,
        distanceVp: this.rootWave.distanceOf('row:' + r.id, fallbackDistVp),
        baseDelay: 12
      })

      Column() {
        Text(r.name).fontSize(Tokens.fsBodyLg).fontColor(Tokens.fg).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (r.hint !== '') {
          Text(r.hint).fontSize(Tokens.fsFoot).fontColor(Tokens.dim2).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ top: 2 })
        }
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1).margin({ left: 12 })

      if (r.id === 'notify' && this.unreadCount > 0) {
        Text(String(this.unreadCount))
          .fontSize(Tokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.accentInk)
          .backgroundColor(Tokens.accent)
          .borderRadius(Tokens.rPill)
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .margin({ right: 8 })
          .contentTransition(Motion.numTransition(this.motionMode))
      }
      if (Motion.isFlagship(this.motionMode)) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(14)
          .fontColor([Tokens.dim2])
      } else {
        Text('›').fontSize(17).fontColor(Tokens.dim2)
      }
    }
    .id('settings_entry_' + r.id)
    .width('100%')
    .padding({ left: 16, right: 16, top: 13, bottom: 13 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn))
    .shadow(Mat.rowShadow(this.hdsOn))
    .borderRadius(Tokens.rRow)
    .clip(true)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
    .onAreaChange((_old: Area, area: Area) => {
      this.rootWave.record('row:' + r.id, area);
    })
    .animation(null)
    .opacity(this.rootEntered ? 1 : 0)
    .animation(this.rootEntered
      ? Motion.bloomOpacityAnimByDist(this.rootWave.distanceOf('row:' + r.id, fallbackDistVp), this.motionMode, 12)
      : null)
    .scale({
      x: this.rootEntered ? 1 : Motion.BLOOM_SCALE_START,
      y: this.rootEntered ? 1 : Motion.BLOOM_SCALE_START,
      centerX: '50%',
      centerY: '50%'
    })
    .animation(this.rootEntered
      ? Motion.bloomScaleAnimByDist(this.rootWave.distanceOf('row:' + r.id, fallbackDistVp), this.motionMode, 12)
      : null)
    .onClick(() => { this.openSettingEntry(r.id); })
  }

  /**
   * 顶部 Hero 概览卡：纯状态指示展示（不可点击，连接入口独立为下方「连接与设备」）。
   */
  @Builder
  deviceBanner() {
    Row() {
      Image(AppIcon.res(this.appIconStyle))
        .width(46)
        .height(46)
        .borderRadius(Tokens.rMd)
        .border({ width: 0.5, color: Tokens.line })
      Column() {
        Row({ space: 6 }) {
          Text(this.activeMachineLabel() !== '' ? this.activeMachineLabel() : (this.info !== null ? this.info.host : '电脑连接'))
            .fontSize(Tokens.fsBodyLg).fontWeight(FontWeight.Medium).fontColor(Tokens.fg)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (!this.loading && this.err === '' && this.linkEncrypted) {
            Text('E2EE')
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.doneInk)
              .backgroundColor(Tokens.doneBg)
              .borderRadius(Tokens.rPill)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          }
        }
        Text(this.bannerStatusText())
          .fontSize(Tokens.fsFoot)
          .fontColor(this.loading ? Tokens.dim2 : (this.err === '' ? Tokens.ok : Tokens.err))
          .margin({ top: 3 }).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1).margin({ left: 12 })

      if (this.loading) {
        Row({ space: 5 }) {
          LoadingProgress()
            .width(13)
            .height(13)
            .color(Tokens.accent)
          Text('检测中')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.accent)
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .borderRadius(Tokens.rPill)
        .backgroundColor(Tokens.accentSoft)
        .alignItems(VerticalAlign.Center)
      } else if (this.err === '') {
        Row() {
          Row().width(7).height(7).borderRadius(Tokens.rPill).backgroundColor(Tokens.ok)
          Text(this.lan ? '局域网' : '公网')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.ok)
            .margin({ left: 5 })
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .borderRadius(Tokens.rPill)
        .backgroundColor(Tokens.doneBg)
      } else {
        Row() {
          Row().width(7).height(7).borderRadius(Tokens.rPill).backgroundColor(Tokens.err)
          Text('未连接')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.err)
            .margin({ left: 5 })
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .borderRadius(Tokens.rPill)
        .backgroundColor(Tokens.intrBg)
      }
    }
    .width('100%').padding(16).backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn)).shadow(Mat.cardShadow(this.hdsOn)).borderRadius(Tokens.rCard)
    .onAreaChange((_old: Area, area: Area) => {
      this.rootWave.record('banner', area);
    })
    .animation(null)
    .opacity(this.rootEntered ? 1 : 0)
    .animation(this.rootEntered
      ? Motion.bloomOpacityAnimByDist(this.rootWave.distanceOf('banner', 0), this.motionMode, 12)
      : null)
    .scale({
      x: this.rootEntered ? 1 : Motion.BLOOM_SCALE_START,
      y: this.rootEntered ? 1 : Motion.BLOOM_SCALE_START,
      centerX: '50%',
      centerY: '50%'
    })
    .animation(this.rootEntered
      ? Motion.bloomScaleAnimByDist(this.rootWave.distanceOf('banner', 0), this.motionMode, 12)
      : null)
  }

  @Builder
  rootList() {
    Column() {
      this.deviceBanner()

      this.groupTitle('电脑与智能体', 16, 'grp:agent', 64)
      Column({ space: 9 }) {
        this.navRowCard(AGENT_GROUP_ROWS[0], 112)
        this.navRowCard(AGENT_GROUP_ROWS[1], 186)
      }
      .width('100%')

      this.groupTitle('偏好设置', 16, 'grp:pref', 244)
      Column({ space: 9 }) {
        this.navRowCard(PREF_GROUP_ROWS[0], 292)
        this.navRowCard(PREF_GROUP_ROWS[1], 366)
      }
      .width('100%')

      this.groupTitle('数据与支持', 16, 'grp:data', 424)
      Column({ space: 9 }) {
        this.navRowCard(DATA_GROUP_ROWS[0], 472)
        this.navRowCard(DATA_GROUP_ROWS[1], 546)
      }
      .width('100%')

      Text(this.verText)
        .fontSize(Tokens.fsFoot)
        .fontColor(Tokens.dim2)
        .width('100%')
        .textAlign(TextAlign.Center)
        .padding({ top: 22, bottom: 8 })
        .gesture(
          LongPressGesture({ repeat: false, duration: 500 })
            .onAction(() => {
              Haptics.tap();
              this.deskSheetOpen = true;
            })
        )
        .onAreaChange((_old: Area, area: Area) => {
          this.rootWave.record('ver', area);
        })
        .animation(null)
        .opacity(this.rootEntered ? 1 : 0)
        .animation(this.rootEntered
          ? Motion.bloomHeaderOpacityAnimByDist(this.rootWave.distanceOf('ver', 610), this.motionMode, 12)
          : null)
        .scale({
          x: this.rootEntered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
          y: this.rootEntered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
          centerX: '0%',
          centerY: '50%'
        })
        .animation(this.rootEntered
          ? Motion.bloomHeaderScaleAnimByDist(this.rootWave.distanceOf('ver', 610), this.motionMode, 12)
          : null)
    }
    .width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  fullScreenSubBody(name: string) {
    if (name === 'pair_prepare' || name === 'pair_connect' || name === 'pair') {
      PairPage({
        api: this.api,
        defaultBase: this.defaultLan,
        entry: name === 'pair_prepare' ? 'guide' : this.pairEntry,
        mode: name === 'pair_prepare' ? 'prepare' : 'connect',
        hasBack: true,
        popHeader: true,
        onExit: () => { this.closeSub(); },
        onGoOtherStep: () => {
          this.switchPairSub(name === 'pair_prepare' ? 'pair_connect' : 'pair_prepare');
        },
        onPaired: (
          b: string,
          t: string,
          host: string,
          lan: string[],
          hostId?: string,
          e2eePub?: string,
          isCustomName?: boolean,
          rawHost?: string
        ) => {
          this.popAllPairSub();
          this.onSaveLan(b, t, lan, hostId, e2eePub, host, isCustomName, rawHost);
          this.editBase = b;
          this.editToken = t;
          Api.clearBackendsCache(Machines.activeId());
          void this.load();
          void this.loadDeviceCount();
        }
      })
    } else if (name === 'feedback') {
      FeedbackPage({ verText: this.verText, onExit: () => { this.closeSub(); } })
    } else if (name === 'storage') {
      StoragePage({ onExit: () => { this.closeSub(); } })
    } else if (name === 'extras_plugins') {
      ExtrasPanel({ mode: 'plugins', sessionId: '', api: this.api, onExit: () => { this.closeSub(); } })
    } else if (name === 'extras_schedules') {
      ExtrasPanel({ mode: 'schedules', sessionId: '', api: this.api, onExit: () => { this.closeSub(); } })
    } else if (name === 'web_console') {
      WebConsolePage({
        api: this.api,
        hostName: this.activeMachineLabel() !== '' ? this.activeMachineLabel() : (this.info !== null ? this.info.host : ''),
        onExit: () => { this.closeSub(); }
      })
    }
  }

  @Builder
  panelSubBody(name: string) {
    if (name === 'connect') {
      ConnectPanel({
        api: this.api,
        editBase: $editBase, editToken: $editToken, saved: this.saved, saveErr: this.saveErr,
        saving: this.saving, saveStage: this.saveStage, saveDetail: this.saveDetail, saveElapsed: this.saveElapsed,
        netMode: this.netMode, machineName: this.machineName, currentBase: this.base,
        pluginVersion: this.info !== null ? this.info.version : '', sessionsCount: this.devCount,
        connected: !this.loading && this.err === '', linkLoading: this.loading, isLanLink: this.lan,
        onSave: (): void => { void this.doSave(); },
        onNetMode: (mode: string): void => { this.onNetMode(mode); },
        onPickMachine: (id: string): void => { this.onPickMachine(id); },
        onRemoveMachine: (id: string): void => { this.onRemoveMachine(id); },
        onAddMachine: (wan: string, token: string, mName: string): void => {
          this.onAddMachine(wan, token, mName);
        },
        onOpenPair: (entry: string): void => {
          this.pairEntry = entry;
          const target: string = entry === 'guide' ? 'pair_prepare' : 'pair_connect';
          LinkLog.record('NAV', 'open ' + target + ' (' + entry + ')');
          this.subStack.pushPathByName(target, null);
          this.syncSubFromStack();
        },
        onOpenGuide: (kind: string): void => {
          this.openReadingSheet(kind === 'ai' ? 'guide:ai' : 'guide:tunnel');
        },
        onOpenConnectForm: (): void => {
          LinkLog.record('NAV', 'open connect_address');
          this.subStack.pushPathByName('connect_address', null);
          this.syncSubFromStack();
        },
        onReconnect: (): void => { void this.reconnectHost(); },
        onRemoveCurrent: (): void => {
          Haptics.warn();
          AppCtx.confirm(
            '移除此电脑',
            '会清掉这台手机与它的配对凭据；若无其余电脑将回到连接页。电脑端不受影响。',
            '移除',
            () => {
              this.closeSub();
              this.onReset();
            },
            true
          );
        }
      })
    } else if (name === 'connect_address') {
      ConnectAddressPanel({
        base: $editBase,
        token: $editToken,
        saved: this.saved,
        errMsg: this.saveErr,
        saving: this.saving,
        stageIdx: this.saveStage,
        stageDetail: this.saveDetail,
        elapsedSec: this.saveElapsed,
        onSave: (): void => { void this.doSave(); },
        onRePair: (): void => {
          this.pairEntry = 'scan';
          LinkLog.record('NAV', 'open pair_connect (from connect_address)');
          this.subStack.pushPathByName('pair_connect', null);
          this.syncSubFromStack();
        }
      })
    } else if (name === 'agents') {
      AgentPanel({
        api: this.api,
        answerMode: this.answerMode,
        answerBusy: this.answerBusy,
        onAnswerMode: (m: string): void => { void this.setAnswerMode(m); },
        onOpenEngines: (): void => {
          LinkLog.record('NAV', 'open agent_engines');
          this.subStack.pushPathByName('agent_engines', null);
          this.syncSubFromStack();
        },
        onOpenPresets: (): void => {
          const p: ChatParam = { id: '', title: '全局默认配置' };
          this.rootStack.pushPathByName('presets', p);
        },
        onOpenExtras: (mode: string): void => {
          const route: string = mode === 'schedules' ? 'extras_schedules' : 'extras_plugins';
          LinkLog.record('NAV', 'open ' + route);
          this.subStack.pushPathByName(route, null);
          this.syncSubFromStack();
        },
        onOpenWebConsole: (): void => {
          LinkLog.record('NAV', 'open web_console');
          this.subStack.pushPathByName('web_console', null);
          this.syncSubFromStack();
        }
      })
    } else if (name === 'agent_engines') {
      AgentEnginesPanel({ api: this.api })
    } else if (name === 'appearance') {
      AppearancePanel({
        themeMode: this.themeMode, haptics: this.hapticsUi, hds: this.hdsUi, enterSend: this.enterSendUi,
        textScale: this.textScaleUi, compactHistory: this.compactHistoryUi,
        onTheme: (m: string): void => { this.onTheme(m); },
        onHaptics: (v: boolean): void => { this.hapticsUi = v; this.onHaptics(v); },
        onHds: (v: boolean): void => { this.hdsUi = v; this.onHds(v); },
        onEnterSend: (v: boolean): void => { this.enterSendUi = v; void this.savePrefFlag('enterSend', v); },
        onTextScale: (v: number): void => {
          this.textScaleUi = v;
          AppStorage.setOrCreate('textScale', v);
          void this.saveTextScale(v);
        },
        onCompactHistory: (v: boolean): void => {
          this.compactHistoryUi = v;
          void this.savePrefFlag('compactHistory', v);
        }
      })
    } else if (name === 'notify') {
      NotifyPanel({
        api: this.api,
        done: this.notifyDone,
        bgOnly: this.notifyBgOnly,
        showTitle: this.notifyShowTitle,
        onDone: (v: boolean): void => {
          this.notifyDone = v;
          void this.savePrefFlag('notifyDone', v);
          void PushBridge.syncToGateway(this.api, true);
        },
        onBgOnly: (v: boolean): void => {
          this.notifyBgOnly = v;
          void this.savePrefFlag('notifyBgOnly', v);
          void PushBridge.syncToGateway(this.api, true);
        },
        onShowTitle: (v: boolean): void => {
          this.notifyShowTitle = v;
          void this.savePrefFlag('notifyShowTitle', v);
          void PushBridge.syncToGateway(this.api, true);
        },
        onClearUnread: (): void => { this.clearUnread(); }
      })
    } else if (name === 'data') {
      DataStoragePanel({
        refreshTick: this.dataRefreshTick,
        onStorage: (): void => {
          LinkLog.record('NAV', 'open storage');
          this.subStack.pushPathByName('storage', null);
          this.syncSubFromStack();
        }
      })
    } else if (name === 'about_changelog') {
      ChangelogPanel()
    } else {
      AboutPanel({
        rows: this.aboutRows(),
        onChangelog: (): void => {
          LinkLog.record('NAV', 'open about_changelog');
          this.subStack.pushPathByName('about_changelog', null);
          this.syncSubFromStack();
        },
        onFeedback: (): void => {
          LinkLog.record('NAV', 'open feedback');
          this.subStack.pushPathByName('feedback', null);
          this.syncSubFromStack();
        },
        onLegal: (kind: LegalDocKind): void => {
          this.openReadingSheet('legal:' + kind);
        },
        onDeveloperDesk: (): void => {
          this.deskSheetOpen = true;
        }
      })
    }
  }

  @Builder
  deskLoginSheetView() {
    DeskLoginSheet({
      onClose: () => {
        this.deskSheetOpen = false;
      },
      onJumpToDesk: () => {
        AppStorage.setOrCreate('jumpToDeskTab', Date.now());
      }
    })
  }

  @Builder
  subHeaderBar(name: string) {
    Column() {
      PageHeader({
        title: this.subTitleOf(name),
        padTop: true,
        immersive: true,
        subPageDepth: (name === 'agent_engines' || name === 'connect_address' || name === 'about_changelog') ? 2 : 1,
        rightKind: 'none',
        onBack: () => { this.closeSub(); }
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
  }

  private subHdsTitle(name: string): HdsNavigationTitleBarOptions {
    const stack: CustomBuilder = (): void => { this.subHeaderBar(name); };
    return buildTransparentHdsTitle(stack);
  }

  @Builder
  subDest(name: string) {
    HdsNavDestination() {
      if (this.isFullScreenSub(name)) {
        this.fullScreenSubBody(name)
      } else {
        Stack({ alignContent: Alignment.Top }) {
          Scroll() {
            Column() {
              Column() { this.panelSubBody(name) }
                .width('100%').constraintSize({ maxWidth: this.panelMaxWidth() }).alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: this.topInset + 64, bottom: this.bottomInset + 40 })
            .alignItems(HorizontalAlign.Center)
          }
          .width('100%').height('100%').scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring).align(Alignment.Top)
        }
        .width('100%').height('100%').backgroundColor(this.themeBg)
      }
    }
    .hideTitleBar(this.isFullScreenSub(name))
    .titleBar(this.subHdsTitle(name))
    .hideBackButton(true)
    .backgroundColor(this.themeBg)
    .onBackPressed(() => {
      const openImg: string | undefined = AppStorage.get<string>('bigImg');
      if (openImg !== undefined && openImg !== '') {
        AppStorage.setOrCreate('bigImg', '');
        AppStorage.setOrCreate('bigImgGeoId', '');
        return true;
      }
      if (this.readingMounted) {
        Haptics.soft();
        this.closeReadingSheet();
        return true;
      }
      if (name === 'feedback') {
        const at: string | undefined = AppStorage.get<string>('fbStage');
        if (at !== undefined && at !== '' && at !== 'entry') {
          const n: number | undefined = AppStorage.get<number>('fbBack');
          AppStorage.setOrCreate('fbBack', (n === undefined ? 0 : n) + 1);
          return true;
        }
      }
      Haptics.soft();
      this.closeSub();
      return true;
    })
    .onShown(() => {
      this.syncSubFromStack();
      if (name === 'connect') {
        void this.load();
        void this.loadDeviceCount();
      } else if (name === 'agents') {
        void this.loadAnswerMode();
      } else if (name === 'data') {
        this.dataRefreshTick++;
      }
    })
    .onHidden(() => {
      this.syncSubFromStack();
    })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        Navigation(this.subStack) {
          Stack({ alignContent: Alignment.Top }) {
            Scroll() {
              Column() {
                Column() { this.rootList() }
                  .width('100%').constraintSize({ maxWidth: this.panelMaxWidth() }).alignItems(HorizontalAlign.Start)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: this.topInset + 62, bottom: this.bottomInset + 96 })
              .alignItems(HorizontalAlign.Center)
            }
            .width('100%').height('100%').scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring).align(Alignment.Top)

            this.rootHeader()
          }
          .width('100%').height('100%').backgroundColor(this.themeBg)
        }
        .hideTitleBar(true)
        .mode(NavigationMode.Stack)
        .navDestination(this.subDest)
        .width('100%')
        .height('100%')
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.themeBg)

      if (this.readingMounted && this.readingRoute !== '') {
        ReadingSheetOverlay({
          route: this.readingRoute,
          maxCardWidth: this.panelMaxWidth() + 32,
          closeSignal: this.readingCloseSignal,
          onClosed: () => {
            this.finishReadingSheetClose();
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.themeBg)
    .bindSheet($$this.deskSheetOpen, this.deskLoginSheetView(),
      Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => {
        this.deskSheetOpen = false;
      }))
  }
}
