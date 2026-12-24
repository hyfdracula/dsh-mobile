import {
  AcpAgentTemplate,
  Api,
  BackendInfo,
  BackendsBundle,
  CompanionPluginInfo,
  CustomBackendBody
} from '../common/Api';
import { CardIcon } from '../common/CardIcon';
import { Haptics } from '../common/Haptics';
import { HostCache } from '../common/HostCache';
import { Machines } from '../common/Machines';
import { Mat } from '../common/Mat';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../common/Motion';
import { Toast } from '../common/Toast';
import { Tokens } from '../common/Tokens';
import { HintLabel, PageLoadingState } from '../common/Widgets';

const DEFAULT_ACP_TEMPLATES: AcpAgentTemplate[] = [
  {
    id: 'gemini',
    label: 'Gemini CLI',
    command: 'gemini',
    args: ['--experimental-acp'],
    autoApprove: false,
    description: 'Google Gemini 终端编程智能体（ACP 模式）'
  },
  {
    id: 'qwen',
    label: 'Qwen Code',
    command: 'qwen',
    args: ['--acp'],
    autoApprove: false,
    description: '通义千问终端编程智能体（ACP 模式）'
  },
  {
    id: 'goose',
    label: 'Goose',
    command: 'goose',
    args: ['acp'],
    autoApprove: false,
    description: 'Block Goose 自主工程智能体（goose acp）'
  },
  {
    id: 'kimi',
    label: 'Kimi CLI',
    command: 'kimi',
    args: ['acp'],
    autoApprove: false,
    description: 'Moonshot Kimi 终端编程智能体（kimi acp）'
  }
];

/**
 * 可观察的引擎行视图模型：
 * 配合 @ObjectLink 在 ForEach 保持按 id 复用且不重放入场动画的前提下，
 * 让引擎开关、配套桥接插件状态与自定义引擎属性原地即时响应更新。
 */
@Observed
class EngineRowVm {
  id: string = '';
  label: string = '';
  kind: string = 'builtin';
  installed: boolean = false;
  isOn: boolean = false;
  version: string = '';
  errorText: string = '';
  commandText: string = '';
  hasPlugin: boolean = false;
  pluginName: string = '';
  pluginDesc: string = '';
  pluginInstalled: boolean = false;
  pluginVersion: string = '';
  pluginUpToDate: boolean = false;
  pluginRemoteApproval: boolean = false;
  pluginLiveConnected: boolean = false;
  busy: boolean = false;

  constructor(b: BackendInfo, busy: boolean = false) {
    this.id = b.id;
    this.apply(b, busy);
  }

  apply(b: BackendInfo, busy: boolean): void {
    this.label = b.label;
    this.kind = b.kind !== undefined && b.kind !== '' ? b.kind : 'builtin';
    this.installed = b.installed;
    this.isOn = b.enabled;
    this.version = b.version;
    this.errorText = b.error !== undefined ? b.error : '';
    const cmd: string = b.command !== undefined ? b.command : '';
    const argsStr: string = b.args !== undefined && b.args.length > 0 ? b.args.join(' ') : '';
    this.commandText = argsStr !== '' ? (cmd + ' ' + argsStr) : cmd;
    const p: CompanionPluginInfo | null = b.companionPlugin !== undefined ? b.companionPlugin : null;
    if (p !== null && p.supported) {
      this.hasPlugin = true;
      this.pluginName = p.name;
      this.pluginDesc = p.features !== undefined && p.features.length > 0
        ? p.features.join(' · ')
        : '毫秒级同步 · 重命名/归档/置顶/删除会话 · 远程工具审批';
      this.pluginInstalled = p.installed;
      this.pluginVersion = p.version;
      this.pluginUpToDate = p.upToDate;
      this.pluginRemoteApproval = p.remoteApproval;
      this.pluginLiveConnected = p.liveConnected === true;
    } else {
      this.hasPlugin = false;
      this.pluginName = '';
      this.pluginDesc = '';
      this.pluginInstalled = false;
      this.pluginVersion = '';
      this.pluginUpToDate = false;
      this.pluginRemoteApproval = false;
      this.pluginLiveConnected = false;
    }
    this.busy = busy;
  }
}

@Component
struct EngineRowCard {
  @ObjectLink vm: EngineRowVm;
  @Prop entered: boolean = true;
  @Prop distanceVp: number = 72;
  @Prop baseDelay: number = Motion.BLOOM_SUB_BASE_DELAY;
  onToggle: (id: string, want: boolean) => void = () => {};
  onRemoveCustom: (id: string, label: string) => void = () => {};
  onPluginInstall: (id: string) => void = () => {};
  onPluginUninstall: (id: string) => void = () => {};
  onPluginApprovalToggle: (id: string, want: boolean) => void = () => {};
  onDisabledTap: (reason: string) => void = () => {};
  onAreaMeasured: (area: Area) => void = () => {};

  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;

  private subText(): string {
    if (this.vm.id === 'dsh') {
      return '默认宿主引擎 · 需保持启动' + (this.vm.version !== '' ? (' · ' + this.vm.version) : '');
    }
    if (!this.vm.installed) {
      return this.vm.errorText !== '' ? this.vm.errorText : '电脑未检测到该引擎';
    }
    const ver: string = this.vm.version !== '' ? this.vm.version : '已就绪';
    const base: string = this.vm.isOn ? ('已开启 · ' + ver) : ('未开启 · ' + ver);
    if (this.vm.kind === 'custom_acp' && this.vm.commandText !== '') {
      return base + ' · ' + this.vm.commandText;
    }
    return base;
  }

  private engineSymbol(): Resource {
    if (this.vm.id === 'dsh') {
      return $r('sys.symbol.display');
    }
    if (this.vm.id === 'antigravity') {
      return $r('sys.symbol.wand_and_stars');
    }
    if (this.vm.id === 'claude') {
      return $r('sys.symbol.cloud_fill');
    }
    if (this.vm.id === 'opencode') {
      return $r('sys.symbol.slider_vertical_3');
    }
    if (this.vm.id === 'openclaw') {
      return $r('sys.symbol.paperplane_fill');
    }
    if (this.vm.id === 'deveco') {
      return $r('sys.symbol.puzzle_fill');
    }
    if (this.vm.id === 'zcode') {
      return $r('sys.symbol.square_grid_2x2');
    }
    if (this.vm.kind === 'custom_acp') {
      return $r('sys.symbol.plus_square_on_square_fill');
    }
    return $r('sys.symbol.gearshape_fill');
  }

  private pluginStatusLabel(): string {
    if (!this.vm.pluginInstalled) {
      return '未安装';
    }
    if (this.vm.pluginUpToDate) {
      return this.vm.pluginVersion !== '' ? ('已就绪 v' + this.vm.pluginVersion) : '已就绪';
    }
    return '可更新';
  }

  build() {
    Column({ space: 10 }) {
      Row() {
        CardIcon({
          symbol: this.engineSymbol(),
          entered: this.entered,
          distanceVp: this.distanceVp,
          baseDelay: this.baseDelay
        })
        .margin({ right: 12 })

        Column() {
          Row({ space: 6 }) {
            Text(this.vm.label)
              .fontSize(Tokens.fsBodyLg)
              .fontColor(Tokens.fg)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.vm.kind === 'custom_acp') {
              Text('自定义 ACP')
                .fontSize(Tokens.fsCaption)
                .fontColor(Tokens.accent)
                .backgroundColor(Tokens.accentSoft)
                .borderRadius(Tokens.rPill)
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            }
          }
          .alignItems(VerticalAlign.Center)

          Text(this.subText())
            .fontSize(Tokens.fsFoot)
            .fontColor(this.vm.installed ? Tokens.dim2 : Tokens.err)
            .margin({ top: 2 })
            .maxLines(this.vm.installed ? 1 : 2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ right: 8 })

        if (this.vm.kind === 'custom_acp') {
          Text('移除')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.err)
            .backgroundColor(this.themeDark ? '#24FF5C5C' : '#14FF3B30')
            .borderRadius(Tokens.rPill)
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .margin({ right: 8 })
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
            .onClick(() => {
              if (!this.vm.busy) {
                this.onRemoveCustom(this.vm.id, this.vm.label);
              }
            })
        }

        if (this.vm.id === 'dsh') {
          Text('默认')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.accent)
            .backgroundColor(Tokens.accentSoft)
            .borderRadius(Tokens.rPill)
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
        } else {
          Toggle({ type: ToggleType.Switch, isOn: this.vm.isOn })
            .selectedColor(Tokens.accent)
            .enabled(this.vm.installed && !this.vm.busy)
            .opacity(this.vm.installed ? 1 : 0.4)
            .onChange((v: boolean) => {
              if (!this.vm.busy && v !== this.vm.isOn) {
                this.onToggle(this.vm.id, v);
              }
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        if (this.vm.id === 'dsh') {
          return;
        }
        if (!this.vm.installed) {
          this.onDisabledTap(this.subText());
          return;
        }
        if (!this.vm.busy) {
          this.onToggle(this.vm.id, !this.vm.isOn);
        }
      })

      if (this.vm.hasPlugin) {
        Column({ space: 8 }) {
          Row()
            .width('100%')
            .height(0.5)
            .backgroundColor(Tokens.line)

          Row({ space: 8 }) {
            Text(this.vm.pluginName)
              .fontSize(Tokens.fsFoot)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.fg)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)

            Row({ space: 6 }) {
              if (!this.vm.pluginInstalled || !this.vm.pluginUpToDate) {
                Text(this.vm.pluginInstalled ? '更新' : '一键安装')
                  .fontSize(Tokens.fsCaption)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Tokens.accentInk)
                  .backgroundColor(Tokens.accent)
                  .borderRadius(Tokens.rPill)
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                  .opacity(this.vm.busy ? 0.5 : 1)
                  .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
                  .onClick(() => {
                    if (!this.vm.busy) {
                      this.onPluginInstall(this.vm.id);
                    }
                  })
              }
              if (this.vm.pluginInstalled) {
                Text('卸载')
                  .fontSize(Tokens.fsCaption)
                  .fontColor(Tokens.dim)
                  .backgroundColor(Tokens.surface2)
                  .borderRadius(Tokens.rPill)
                  .padding({ left: 9, right: 9, top: 5, bottom: 5 })
                  .opacity(this.vm.busy ? 0.5 : 1)
                  .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
                  .onClick(() => {
                    if (!this.vm.busy) {
                      this.onPluginUninstall(this.vm.id);
                    }
                  })
              }
            }
            .alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Row({ space: 6 }) {
            Text(this.pluginStatusLabel())
              .fontSize(Tokens.fsCaption)
              .fontColor(this.vm.pluginInstalled ? Tokens.ok : Tokens.dim2)
              .backgroundColor(this.vm.pluginInstalled ? Tokens.doneBg : Tokens.surface2)
              .borderRadius(Tokens.rPill)
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            if (this.vm.pluginInstalled && this.vm.pluginLiveConnected) {
              Text('实时已连')
                .fontSize(Tokens.fsCaption)
                .fontColor(Tokens.accent)
                .backgroundColor(Tokens.accentSoft)
                .borderRadius(Tokens.rPill)
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Text(this.vm.pluginDesc)
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
            .lineHeight(17)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')

          if (this.vm.pluginInstalled) {
            Row({ space: 8 }) {
              Text('手机远程拦截审批非只读工具（离线自动放行）')
                .fontSize(Tokens.fsCaption)
                .fontColor(Tokens.dim)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.vm.pluginRemoteApproval })
                .selectedColor(Tokens.accent)
                .enabled(!this.vm.busy)
                .onChange((v: boolean) => {
                  if (!this.vm.busy && v !== this.vm.pluginRemoteApproval) {
                    this.onPluginApprovalToggle(this.vm.id, v);
                  }
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn))
    .shadow(Mat.rowShadow(this.hdsOn))
    .borderRadius(Tokens.rRow)
    .clip(true)
    .onAreaChange((_old: Area, area: Area) => {
      this.onAreaMeasured(area);
    })
    .animation(null)
    .opacity(this.entered ? 1 : 0)
    .animation(this.entered
      ? Motion.bloomOpacityAnimByDist(this.distanceVp, this.motionMode, this.baseDelay)
      : null)
    .scale({
      x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      centerX: '50%',
      centerY: '50%'
    })
    .animation(this.entered
      ? Motion.bloomScaleAnimByDist(this.distanceVp, this.motionMode, this.baseDelay)
      : null)
  }
}

/**
 * 电脑端多智能体引擎、配套增强桥接插件与自定义 ACP 引擎管理二级子页。
 */
@Component
export struct AgentEnginesPanel {
  api: Api = new Api('', '');

  @State private rows: EngineRowVm[] = [];
  @State private templates: AcpAgentTemplate[] = DEFAULT_ACP_TEMPLATES;
  @State private backendsLoading: boolean = false;
  @State private backendsHint: string = '';
  @State private actionBusyId: string = '';
  @State private entered: boolean = true;
  @State private rowsEntered: boolean = true;
  @State private rowsBaseDelay: number = Motion.BLOOM_SUB_BASE_DELAY;

  @State @Watch('onSheetChange') private customSheetOn: boolean = false;
  @State private draftId: string = '';
  @State private draftLabel: string = '';
  @State private draftCommand: string = '';
  @State private draftArgs: string = 'acp';
  @State private draftAutoApprove: boolean = false;
  @State private draftTemplateId: string = '';
  @State private savingCustom: boolean = false;

  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;
  @StorageLink('machineEpoch') @Watch('onMachineEpoch') machineEpoch: number = 0;
  private enterTimer: number = -1;
  private rowsEnterTimer: number = -1;
  private appearAt: number = 0;
  private rowsBloomed: boolean = false;
  private loadGen: number = 0;
  private wave: BloomWaveTracker = new BloomWaveTracker();
  private rowsWave: BloomWaveTracker = new BloomWaveTracker();

  aboutToAppear(): void {
    this.appearAt = Date.now();
    const scopeId: string = Machines.activeId();
    const mem: BackendInfo[] = Api.cachedBackends(scopeId);
    const cached: BackendInfo[] = mem.length > 0 ? mem : HostCache.readBackends(scopeId, []);
    if (cached.length > 0) {
      this.syncRows(cached);
    }
    const cachedTpls: AcpAgentTemplate[] = Api.cachedTemplates(scopeId);
    if (cachedTpls.length > 0) {
      this.templates = cachedTpls;
    }
    const useBloom: boolean = Motion.isFlagship(this.motionMode) && !Motion.isEnterSuppressed();
    if (useBloom) {
      this.entered = false;
      this.rowsEntered = false;
      this.rowsBaseDelay = Motion.BLOOM_SUB_BASE_DELAY;
      if (cached.length > 0) {
        this.rowsBloomed = true;
      }
      this.enterTimer = setTimeout(() => {
        this.enterTimer = -1;
        this.entered = true;
        if (this.rowsBloomed) {
          this.rowsEntered = true;
        }
      }, 24);
    } else {
      this.entered = true;
      this.rowsEntered = true;
      this.rowsBloomed = true;
    }
    void this.loadBackends(false);
  }

  aboutToDisappear(): void {
    if (this.enterTimer >= 0) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
    if (this.rowsEnterTimer >= 0) {
      clearTimeout(this.rowsEnterTimer);
      this.rowsEnterTimer = -1;
    }
    if (this.customSheetOn) {
      AppStorage.setOrCreate('sheetOpen', false);
    }
  }

  private triggerRowsBloomIfNeeded(): void {
    if (this.rowsBloomed) {
      return;
    }
    this.rowsBloomed = true;
    if (!Motion.isFlagship(this.motionMode) || Motion.isEnterSuppressed()) {
      this.rowsEntered = true;
      return;
    }
    const elapsed: number = Date.now() - this.appearAt;
    const remain: number = Motion.BLOOM_SUB_BASE_DELAY - elapsed;
    this.rowsBaseDelay = remain > 16 ? remain : 16;
    this.rowsWave.reset();
    if (this.rowsEnterTimer >= 0) {
      clearTimeout(this.rowsEnterTimer);
    }
    this.rowsEnterTimer = setTimeout(() => {
      this.rowsEnterTimer = -1;
      this.rowsEntered = true;
    }, 24);
  }

  private onSheetChange(): void {
    AppStorage.setOrCreate('sheetOpen', this.customSheetOn);
  }

  private setAllBusy(busy: boolean): void {
    for (let i = 0; i < this.rows.length; i++) {
      this.rows[i].busy = busy;
    }
  }

  private findRow(id: string): EngineRowVm | null {
    for (let i = 0; i < this.rows.length; i++) {
      if (this.rows[i].id === id) {
        return this.rows[i];
      }
    }
    return null;
  }

  private hasEngineId(id: string): boolean {
    return this.findRow(id) !== null;
  }

  private syncRows(list: BackendInfo[]): void {
    const busyNow: boolean = this.actionBusyId !== '';
    let sameOrder: boolean = list.length === this.rows.length;
    if (sameOrder) {
      for (let i = 0; i < list.length; i++) {
        if (this.rows[i].id !== list[i].id) {
          sameOrder = false;
          break;
        }
      }
    }
    if (sameOrder) {
      for (let i = 0; i < list.length; i++) {
        this.rows[i].apply(list[i], busyNow);
      }
      return;
    }
    const next: EngineRowVm[] = [];
    for (let i = 0; i < list.length; i++) {
      next.push(new EngineRowVm(list[i], busyNow));
    }
    this.rows = next;
  }

  private onMachineEpoch(): void {
    this.loadGen++;
    this.actionBusyId = '';
    this.backendsHint = '';
    this.customSheetOn = false;
    const scopeId: string = Machines.activeId();
    const mem: BackendInfo[] = Api.cachedBackends(scopeId);
    const cached: BackendInfo[] = mem.length > 0 ? mem : HostCache.readBackends(scopeId, []);
    this.syncRows(cached);
    const cachedTpls: AcpAgentTemplate[] = Api.cachedTemplates(scopeId);
    this.templates = cachedTpls.length > 0 ? cachedTpls : DEFAULT_ACP_TEMPLATES;
    if (scopeId !== '') {
      void this.loadBackends(false);
    }
  }

  private async loadBackends(refresh: boolean): Promise<void> {
    const reqEpoch: number = this.machineEpoch;
    const reqScope: string = Machines.activeId();
    const gen: number = ++this.loadGen;
    if (refresh || this.rows.length === 0) {
      this.backendsLoading = true;
    }
    this.backendsHint = '';
    try {
      const bundle: BackendsBundle = await this.api.backendsBundle(refresh);
      if (reqEpoch !== this.machineEpoch || gen !== this.loadGen || reqScope !== Machines.activeId()) {
        return;
      }
      this.syncRows(bundle.backends);
      if (bundle.templates.length > 0) {
        this.templates = bundle.templates;
      }
      if (refresh) {
        Toast.ok('已刷新电脑端智能体引擎');
      }
    } catch (e) {
      if (reqEpoch !== this.machineEpoch || gen !== this.loadGen || reqScope !== Machines.activeId()) {
        return;
      }
      const msg: string = (e as Error).message ?? '';
      if (this.rows.length === 0) {
        if (msg.indexOf('404') >= 0) {
          this.backendsHint = '电脑端网关尚未加载多引擎模块，重启电脑端 Agent Mobile 网关后点击「刷新检测」即可启用多智能体。';
        } else if (msg !== '') {
          this.backendsHint = '检测失败：' + msg;
        }
      } else if (refresh && msg !== '') {
        Toast.err('刷新失败：' + msg);
      }
    } finally {
      if (reqEpoch === this.machineEpoch && gen === this.loadGen) {
        this.backendsLoading = false;
        this.triggerRowsBloomIfNeeded();
      }
    }
  }

  private async onToggleBackend(id: string, want: boolean): Promise<void> {
    if (id === 'dsh' || this.actionBusyId !== '') {
      return;
    }
    const row: EngineRowVm | null = this.findRow(id);
    if (row === null || !row.installed) {
      return;
    }
    const reqEpoch: number = this.machineEpoch;
    const reqScope: string = Machines.activeId();
    const prevOn: boolean = row.isOn;
    Haptics.toggle(want);
    this.actionBusyId = id;
    this.setAllBusy(true);
    row.isOn = want;
    try {
      const updated: BackendInfo | null = await this.api.toggleBackend(id, want);
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      if (updated !== null) {
        row.apply(updated, false);
        AppStorage.setOrCreate('backendsDirty', Date.now());
        AppStorage.setOrCreate('listDirty', Date.now());
        Toast.ok(updated.label + (updated.enabled ? ' 已开启' : ' 已关闭'));
      } else {
        row.isOn = prevOn;
      }
    } catch (e) {
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      row.isOn = prevOn;
      Toast.err('切换失败：' + (e as Error).message);
      void this.loadBackends(false);
    } finally {
      if (reqEpoch === this.machineEpoch) {
        this.actionBusyId = '';
        this.setAllBusy(false);
      }
    }
  }

  private async onInstallPlugin(id: string): Promise<void> {
    if (this.actionBusyId !== '') {
      return;
    }
    const reqEpoch: number = this.machineEpoch;
    const reqScope: string = Machines.activeId();
    Haptics.tap();
    this.actionBusyId = id;
    this.setAllBusy(true);
    try {
      const updated: BackendInfo | null = await this.api.installBackendPlugin(id);
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      if (updated !== null) {
        const row: EngineRowVm | null = this.findRow(id);
        if (row !== null) {
          row.apply(updated, false);
        }
        AppStorage.setOrCreate('backendsDirty', Date.now());
        Toast.ok('已安装并启用增强桥接插件');
      }
    } catch (e) {
      if (reqEpoch === this.machineEpoch) {
        Toast.err('安装失败：' + (e as Error).message);
      }
    } finally {
      if (reqEpoch === this.machineEpoch) {
        this.actionBusyId = '';
        this.setAllBusy(false);
      }
    }
  }

  private async onUninstallPlugin(id: string): Promise<void> {
    if (this.actionBusyId !== '') {
      return;
    }
    const reqEpoch: number = this.machineEpoch;
    const reqScope: string = Machines.activeId();
    Haptics.soft();
    this.actionBusyId = id;
    this.setAllBusy(true);
    try {
      const updated: BackendInfo | null = await this.api.uninstallBackendPlugin(id);
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      if (updated !== null) {
        const row: EngineRowVm | null = this.findRow(id);
        if (row !== null) {
          row.apply(updated, false);
        }
        AppStorage.setOrCreate('backendsDirty', Date.now());
        Toast.ok('已卸载增强桥接插件');
      }
    } catch (e) {
      if (reqEpoch === this.machineEpoch) {
        Toast.err('卸载失败：' + (e as Error).message);
      }
    } finally {
      if (reqEpoch === this.machineEpoch) {
        this.actionBusyId = '';
        this.setAllBusy(false);
      }
    }
  }

  private async onTogglePluginApproval(id: string, want: boolean): Promise<void> {
    if (this.actionBusyId !== '') {
      return;
    }
    const reqEpoch: number = this.machineEpoch;
    const reqScope: string = Machines.activeId();
    const row: EngineRowVm | null = this.findRow(id);
    const prev: boolean = row !== null ? row.pluginRemoteApproval : false;
    Haptics.toggle(want);
    if (row !== null) {
      row.pluginRemoteApproval = want;
    }
    this.actionBusyId = id;
    this.setAllBusy(true);
    try {
      const updated: BackendInfo | null = await this.api.configBackendPlugin(id, want);
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      if (updated !== null && row !== null) {
        row.apply(updated, false);
        Toast.ok(want ? '已开启手机远程工具审批' : '已关闭手机远程工具审批');
      }
    } catch (e) {
      if (reqEpoch === this.machineEpoch) {
        if (row !== null) {
          row.pluginRemoteApproval = prev;
        }
        Toast.err('保存失败：' + (e as Error).message);
      }
    } finally {
      if (reqEpoch === this.machineEpoch) {
        this.actionBusyId = '';
        this.setAllBusy(false);
      }
    }
  }

  private openTemplateSheet(tpl: AcpAgentTemplate | null): void {
    Haptics.tap();
    if (tpl === null) {
      this.draftTemplateId = '';
      this.draftId = '';
      this.draftLabel = '';
      this.draftCommand = '';
      this.draftArgs = 'acp';
      this.draftAutoApprove = false;
    } else {
      this.draftTemplateId = tpl.id;
      this.draftId = tpl.id;
      this.draftLabel = tpl.label;
      this.draftCommand = tpl.command;
      this.draftArgs = tpl.args.join(' ');
      this.draftAutoApprove = tpl.autoApprove;
    }
    this.customSheetOn = true;
  }

  private async submitCustomSheet(): Promise<void> {
    if (this.savingCustom) {
      return;
    }
    const cleanId: string = this.draftId.trim().toLowerCase();
    const cleanLabel: string = this.draftLabel.trim();
    const cleanCommand: string = this.draftCommand.trim();
    if (cleanId === '' || cleanLabel === '' || cleanCommand === '') {
      Toast.err('请填写完整的标识 ID、名称和启动命令');
      return;
    }
    const reqEpoch: number = this.machineEpoch;
    const reqScope: string = Machines.activeId();
    this.savingCustom = true;
    try {
      const body: CustomBackendBody = {
        id: cleanId,
        label: cleanLabel,
        command: cleanCommand,
        argsText: this.draftArgs.trim(),
        autoApprove: this.draftAutoApprove,
        templateId: this.draftTemplateId !== '' ? this.draftTemplateId : undefined
      };
      const saved: BackendInfo | null = await this.api.upsertCustomBackend(body);
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      if (saved !== null) {
        this.customSheetOn = false;
        await this.loadBackends(false);
        AppStorage.setOrCreate('backendsDirty', Date.now());
        AppStorage.setOrCreate('listDirty', Date.now());
        Toast.ok(saved.installed ? ('已添加并检测就绪：' + saved.label) : ('已保存配置：' + saved.label));
      }
    } catch (e) {
      if (reqEpoch === this.machineEpoch) {
        Toast.err('添加失败：' + (e as Error).message);
      }
    } finally {
      if (reqEpoch === this.machineEpoch) {
        this.savingCustom = false;
      }
    }
  }

  private async onRemoveCustomBackend(id: string, label: string): Promise<void> {
    if (this.actionBusyId !== '') {
      return;
    }
    const reqEpoch: number = this.machineEpoch;
    const reqScope: string = Machines.activeId();
    Haptics.soft();
    this.actionBusyId = id;
    this.setAllBusy(true);
    try {
      const ok: boolean = await this.api.deleteCustomBackend(id);
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      if (ok) {
        await this.loadBackends(false);
        AppStorage.setOrCreate('backendsDirty', Date.now());
        AppStorage.setOrCreate('listDirty', Date.now());
        Toast.ok('已移除 ' + label);
      }
    } catch (e) {
      if (reqEpoch === this.machineEpoch) {
        Toast.err('移除失败：' + (e as Error).message);
      }
    } finally {
      if (reqEpoch === this.machineEpoch) {
        this.actionBusyId = '';
        this.setAllBusy(false);
      }
    }
  }

  @Builder
  private customSheetBody() {
    Scroll() {
      Column({ space: 12 }) {
        Text('接入自定义 ACP 智能体')
          .fontSize(Tokens.fsTitle)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.fg)
          .width('100%')

        Text('支持任意遵循 Agent Client Protocol (ACP v1) 的终端智能体，填写本机命令与参数即可零代码接入。')
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.dim2)
          .lineHeight(18)
          .width('100%')

        Column({ space: 6 }) {
          Text('英文标识 ID（2-32 位小写字母/数字）')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
          TextInput({ text: this.draftId, placeholder: '例如 gemini 或 my_agent' })
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .placeholderColor(Tokens.dim2)
            .backgroundColor(Mat.subCardBg(this.hdsOn))
            .border(Mat.subCardBorder(this.hdsOn))
            .borderRadius(Tokens.rInput)
            .height(44)
            .onChange((v: string) => { this.draftId = v; })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Column({ space: 6 }) {
          Text('显示名称')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
          TextInput({ text: this.draftLabel, placeholder: '例如 Gemini CLI' })
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .placeholderColor(Tokens.dim2)
            .backgroundColor(Mat.subCardBg(this.hdsOn))
            .border(Mat.subCardBorder(this.hdsOn))
            .borderRadius(Tokens.rInput)
            .height(44)
            .onChange((v: string) => { this.draftLabel = v; })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Column({ space: 6 }) {
          Text('电脑端启动命令或可执行文件路径')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
          TextInput({ text: this.draftCommand, placeholder: '例如 gemini、qwen、goose' })
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .placeholderColor(Tokens.dim2)
            .backgroundColor(Mat.subCardBg(this.hdsOn))
            .border(Mat.subCardBorder(this.hdsOn))
            .borderRadius(Tokens.rInput)
            .height(44)
            .onChange((v: string) => { this.draftCommand = v; })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Column({ space: 6 }) {
          Text('ACP 启动参数（空格分隔）')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
          TextInput({ text: this.draftArgs, placeholder: '例如 acp 或 --experimental-acp' })
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .placeholderColor(Tokens.dim2)
            .backgroundColor(Mat.subCardBg(this.hdsOn))
            .border(Mat.subCardBorder(this.hdsOn))
            .borderRadius(Tokens.rInput)
            .height(44)
            .onChange((v: string) => { this.draftArgs = v; })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Row({ space: 10 }) {
          Text('自动放行 ACP 工具执行权限')
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.draftAutoApprove })
            .selectedColor(Tokens.accent)
            .onChange((v: boolean) => { this.draftAutoApprove = v; })
        }
        .width('100%')
        .padding({ top: 4, bottom: 4 })
        .alignItems(VerticalAlign.Center)

        Row({ space: 10 }) {
          Text('取消')
            .fontSize(Tokens.fsBodyLg)
            .fontColor(Tokens.dim)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .height(44)
            .borderRadius(Tokens.rInput)
            .backgroundColor(Mat.subCardBg(this.hdsOn))
            .border(Mat.subCardBorder(this.hdsOn))
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
            .onClick(() => {
              Haptics.tap();
              this.customSheetOn = false;
            })
          Text(this.savingCustom ? '保存中…' : '保存引擎')
            .fontSize(Tokens.fsBodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.accentInk)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .height(44)
            .borderRadius(Tokens.rInput)
            .backgroundColor(Tokens.accent)
            .opacity(this.savingCustom ? 0.6 : 1)
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
            .onClick(() => {
              Haptics.tap();
              void this.submitCustomSheet();
            })
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 18, bottom: this.bottomInset + 20 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .scrollBar(BarState.Off)
    .backgroundColor(Color.Transparent)
  }

  build() {
    Column() {
      Row() {
        Row() {
          Text('已检测引擎')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
            .letterSpacing(1.4)
          HintLabel({
            title: '',
            tipText: '电脑端 DSH 是所有引擎的宿主网关，使用外部引擎与自定义 ACP 智能体时也必须保持电脑端 DSH 启动并在线。'
          })
          .margin({ left: 6 })
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)

        Row({ space: 5 }) {
          if (this.backendsLoading) {
            LoadingProgress()
              .width(13)
              .height(13)
              .color(Tokens.accent)
          }
          Text(this.backendsLoading ? '检测中…' : '刷新检测')
            .fontSize(Tokens.fsCaption)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.accent)
        }
        .padding({ left: 10, right: 10, top: 4, bottom: 4 })
        .borderRadius(Tokens.rPill)
        .backgroundColor(Tokens.accentSoft)
        .alignItems(VerticalAlign.Center)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
        .onClick(() => {
          if (this.backendsLoading) {
            return;
          }
          Haptics.tap();
          void this.loadBackends(true);
        })
      }
      .width('100%')
      .padding({ left: 6, right: 4, top: 6, bottom: 8 })
      .alignItems(VerticalAlign.Center)
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('hdr:eng', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomHeaderOpacityAnimByDist(this.wave.distanceOf('hdr:eng', 0), this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        centerX: '0%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomHeaderScaleAnimByDist(this.wave.distanceOf('hdr:eng', 0), this.motionMode)
        : null)

      if (this.rows.length > 0) {
        Column({ space: 9 }) {
          ForEach(this.rows, (vm: EngineRowVm, idx: number) => {
            EngineRowCard({
              vm: vm,
              entered: this.rowsEntered,
              distanceVp: this.rowsWave.distanceOf('eng:' + vm.id, (idx + 1) * 72),
              baseDelay: this.rowsBaseDelay,
              onToggle: (id: string, want: boolean): void => {
                void this.onToggleBackend(id, want);
              },
              onRemoveCustom: (id: string, label: string): void => {
                void this.onRemoveCustomBackend(id, label);
              },
              onPluginInstall: (id: string): void => {
                void this.onInstallPlugin(id);
              },
              onPluginUninstall: (id: string): void => {
                void this.onUninstallPlugin(id);
              },
              onPluginApprovalToggle: (id: string, want: boolean): void => {
                void this.onTogglePluginApproval(id, want);
              },
              onDisabledTap: (reason: string): void => {
                Toast.err(reason);
              },
              onAreaMeasured: (area: Area): void => {
                this.rowsWave.record('eng:' + vm.id, area);
                this.wave.record('eng:' + vm.id, area);
              }
            })
          }, (vm: EngineRowVm) => vm.id)
        }
        .width('100%')
      } else if (this.backendsLoading) {
        Column() {
          PageLoadingState({
            label: '正在检测电脑端智能体引擎…',
            fillHeight: false
          })
        }
        .width('100%')
        .backgroundColor(Mat.cardBg(this.hdsOn))
        .border(Mat.cardBorder(this.hdsOn))
        .shadow(Mat.rowShadow(this.hdsOn))
        .borderRadius(Tokens.rRow)
        .clip(true)
        .onAreaChange((_old: Area, area: Area) => {
          this.wave.record('eng:loading', area);
        })
        .animation(null)
        .opacity(this.entered ? 1 : 0)
        .animation(this.entered
          ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('eng:loading', 72), this.motionMode)
          : null)
        .scale({
          x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          centerX: '50%',
          centerY: '50%'
        })
        .animation(this.entered
          ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('eng:loading', 72), this.motionMode)
          : null)
      } else {
        Row({ space: 12 }) {
          CardIcon({
            symbol: $r('sys.symbol.exclamationmark_circle_fill'),
            entered: this.rowsEntered,
            distanceVp: this.rowsWave.distanceOf('eng:empty', 72),
            baseDelay: this.rowsBaseDelay
          })
          Text(this.backendsHint !== '' ? this.backendsHint : '暂未获取到电脑端引擎列表，请点右上角「刷新检测」。')
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.dim)
            .lineHeight(19)
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 14, bottom: 14 })
        .alignItems(VerticalAlign.Center)
        .backgroundColor(Mat.cardBg(this.hdsOn))
        .border(Mat.cardBorder(this.hdsOn))
        .shadow(Mat.rowShadow(this.hdsOn))
        .borderRadius(Tokens.rRow)
        .clip(true)
        .onAreaChange((_old: Area, area: Area) => {
          this.rowsWave.record('eng:empty', area);
          this.wave.record('eng:empty', area);
        })
        .animation(null)
        .opacity(this.rowsEntered ? 1 : 0)
        .animation(this.rowsEntered
          ? Motion.bloomOpacityAnimByDist(this.rowsWave.distanceOf('eng:empty', 72), this.motionMode, this.rowsBaseDelay)
          : null)
        .scale({
          x: this.rowsEntered ? 1 : Motion.BLOOM_SCALE_START,
          y: this.rowsEntered ? 1 : Motion.BLOOM_SCALE_START,
          centerX: '50%',
          centerY: '50%'
        })
        .animation(this.rowsEntered
          ? Motion.bloomScaleAnimByDist(this.rowsWave.distanceOf('eng:empty', 72), this.motionMode, this.rowsBaseDelay)
          : null)
      }

      // 接入更多 ACP 智能体（一键预设模板 + 自定义命令表单）
      Row() {
        Text('接入更多 ACP 智能体')
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim2)
          .letterSpacing(1.4)
          .layoutWeight(1)

        Text('自定义添加')
          .fontSize(Tokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.accent)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(Tokens.rPill)
          .backgroundColor(Tokens.accentSoft)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
          .onClick(() => {
            this.openTemplateSheet(null);
          })
      }
      .width('100%')
      .padding({ left: 6, right: 4, top: 18, bottom: 8 })
      .alignItems(VerticalAlign.Center)
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('hdr:acp', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomHeaderOpacityAnimByDist(
          this.wave.distanceOf('hdr:acp', (this.rows.length + 1) * 72),
          this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        centerX: '0%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomHeaderScaleAnimByDist(
          this.wave.distanceOf('hdr:acp', (this.rows.length + 1) * 72),
          this.motionMode)
        : null)

      Column({ space: 10 }) {
        Row({ space: 12 }) {
          CardIcon({
            symbol: $r('sys.symbol.plus_square_on_square_fill'),
            entered: this.entered,
            distanceVp: this.wave.distanceOf('card:acp', (this.rows.length + 2) * 72)
          })
          Text('点击下方预设模板快速填入，或点右上角「自定义添加」接入任意支持 ACP 协议的 CLI 智能体：')
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.dim2)
            .lineHeight(18)
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.templates, (tpl: AcpAgentTemplate) => {
            Text(this.hasEngineId(tpl.id) ? (tpl.label + '（已添加）') : ('+ ' + tpl.label))
              .fontSize(Tokens.fsFoot)
              .fontColor(this.hasEngineId(tpl.id) ? Tokens.dim : Tokens.accent)
              .backgroundColor(this.hasEngineId(tpl.id) ? Tokens.surface2 : Tokens.accentSoft)
              .borderRadius(Tokens.rPill)
              .padding({ left: 11, right: 11, top: 6, bottom: 6 })
              .margin({ right: 8, bottom: 8 })
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
              .onClick(() => {
                this.openTemplateSheet(tpl);
              })
          }, (tpl: AcpAgentTemplate) => tpl.id)
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 13, bottom: 6 })
      .backgroundColor(Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .shadow(Mat.rowShadow(this.hdsOn))
      .borderRadius(Tokens.rRow)
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('card:acp', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomOpacityAnimByDist(
          this.wave.distanceOf('card:acp', (this.rows.length + 2) * 72),
          this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        centerX: '50%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomScaleAnimByDist(
          this.wave.distanceOf('card:acp', (this.rows.length + 2) * 72),
          this.motionMode)
        : null)

      Column() {
        Text('说明：电脑端 DSH 需保持启动状态，所有外部引擎与自定义 ACP 智能体均经由 DSH 内置网关加密中转；开启后的引擎会自动出现在首页筛选与新建会话入口中。')
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.dim2)
          .lineHeight(18)
          .width('100%')
      }
      .width('100%')
      .padding({ left: 6, right: 6, top: 10 })
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('note:eng', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomHeaderOpacityAnimByDist(
          this.wave.distanceOf('note:eng', (this.rows.length + 3) * 72),
          this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        centerX: '0%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomHeaderScaleAnimByDist(
          this.wave.distanceOf('note:eng', (this.rows.length + 3) * 72),
          this.motionMode)
        : null)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .bindSheet($$this.customSheetOn, this.customSheetBody(), Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT))
  }
}
