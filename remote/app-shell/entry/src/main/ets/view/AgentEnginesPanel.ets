import { Api, BackendInfo } from '../common/Api';
import { CardIcon } from '../common/CardIcon';
import { Haptics } from '../common/Haptics';
import { Mat } from '../common/Mat';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../common/Motion';
import { Toast } from '../common/Toast';
import { Tokens } from '../common/Tokens';
import { HintLabel } from '../common/Widgets';

/**
 * 可观察的引擎行视图模型：
 * 配合 @ObjectLink 在 ForEach 保持按 id 复用且不重放入场动画的前提下，
 * 让 Toggle 开关与「已开启 / 未开启」副标题原地即时响应更新。
 */
@Observed
class EngineRowVm {
  id: string = '';
  label: string = '';
  installed: boolean = false;
  isOn: boolean = false;
  version: string = '';
  errorText: string = '';
  busy: boolean = false;

  constructor(b: BackendInfo, busy: boolean = false) {
    this.id = b.id;
    this.apply(b, busy);
  }

  apply(b: BackendInfo, busy: boolean): void {
    this.label = b.label;
    this.installed = b.installed;
    this.isOn = b.enabled;
    this.version = b.version;
    this.errorText = b.error !== undefined ? b.error : '';
    this.busy = busy;
  }
}

@Component
struct EngineRowCard {
  @ObjectLink vm: EngineRowVm;
  @Prop entered: boolean = true;
  @Prop distanceVp: number = 72;
  onToggle: (id: string, want: boolean) => void = () => {};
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
    return this.vm.isOn ? ('已开启 · ' + ver) : ('未开启 · ' + ver);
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
    return $r('sys.symbol.gearshape_fill');
  }

  build() {
    Row() {
      CardIcon({
        symbol: this.engineSymbol(),
        entered: this.entered,
        distanceVp: this.distanceVp
      })
      .margin({ right: 12 })

      Column() {
        Text(this.vm.label)
          .fontSize(Tokens.fsBodyLg)
          .fontColor(Tokens.fg)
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
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn))
    .shadow(Mat.rowShadow(this.hdsOn))
    .borderRadius(Tokens.rRow)
    .clip(true)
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
    .onAreaChange((_old: Area, area: Area) => {
      this.onAreaMeasured(area);
    })
    .animation(null)
    .opacity(this.entered ? 1 : 0)
    .animation(this.entered
      ? Motion.bloomOpacityAnimByDist(this.distanceVp, this.motionMode)
      : null)
    .scale({
      x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      centerX: '50%',
      centerY: '50%'
    })
    .animation(this.entered
      ? Motion.bloomScaleAnimByDist(this.distanceVp, this.motionMode)
      : null)
  }
}

/**
 * 电脑端多智能体引擎管理二级子页（DSH / Codex / Claude Code / OpenCode / Antigravity）：
 * - 进入时立刻读取 Api.cachedBackends() 静态缓存，零等待零白屏闪烁；
 * - 后台静默向网关拉取最新状态，支持手动「刷新检测」实时重扫。
 */
@Component
export struct AgentEnginesPanel {
  api: Api = new Api('', '');

  @State private rows: EngineRowVm[] = [];
  @State private backendsLoading: boolean = false;
  @State private backendsHint: string = '';
  @State private togglingBackend: string = '';
  @State private entered: boolean = true;

  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;
  private enterTimer: number = -1;
  private wave: BloomWaveTracker = new BloomWaveTracker();

  aboutToAppear(): void {
    const cached: BackendInfo[] = Api.cachedBackends();
    if (cached.length > 0) {
      this.syncRows(cached);
    }
    if (Motion.isFlagship(this.motionMode)) {
      this.entered = false;
      this.enterTimer = setTimeout(() => {
        this.enterTimer = -1;
        this.entered = true;
      }, 24);
    } else {
      this.entered = true;
    }
    void this.loadBackends(false);
  }

  aboutToDisappear(): void {
    if (this.enterTimer >= 0) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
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

  private syncRows(list: BackendInfo[]): void {
    const busyNow: boolean = this.togglingBackend !== '';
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

  private async loadBackends(refresh: boolean): Promise<void> {
    if (refresh || this.rows.length === 0) {
      this.backendsLoading = true;
    }
    this.backendsHint = '';
    try {
      const list: BackendInfo[] = await this.api.backends(refresh);
      this.syncRows(list);
      if (refresh) {
        Toast.ok('已刷新电脑端智能体引擎');
      }
    } catch (e) {
      const msg: string = (e as Error).message ?? '';
      if (this.rows.length === 0) {
        if (msg.indexOf('404') >= 0) {
          this.backendsHint = '电脑端网关尚未加载多引擎模块，重启电脑端 Agent Mobile 网关后点击「刷新检测」即可启用 Codex / Claude / OpenCode / Antigravity。';
        } else if (msg !== '') {
          this.backendsHint = '检测失败：' + msg;
        }
      } else if (refresh && msg !== '') {
        Toast.err('刷新失败：' + msg);
      }
    } finally {
      this.backendsLoading = false;
    }
  }

  private async onToggleBackend(id: string, want: boolean): Promise<void> {
    if (id === 'dsh' || this.togglingBackend !== '') {
      return;
    }
    const row: EngineRowVm | null = this.findRow(id);
    if (row === null || !row.installed) {
      return;
    }
    const prevOn: boolean = row.isOn;
    Haptics.toggle(want);
    this.togglingBackend = id;
    this.setAllBusy(true);
    // 乐观原地更新：@ObjectLink 立刻刷新 Toggle 开关与状态副标题
    row.isOn = want;
    try {
      const updated: BackendInfo | null = await this.api.toggleBackend(id, want);
      if (updated !== null) {
        row.apply(updated, false);
        AppStorage.setOrCreate('backendsDirty', Date.now());
        AppStorage.setOrCreate('listDirty', Date.now());
        Toast.ok(updated.label + (updated.enabled ? ' 已开启' : ' 已关闭'));
      } else {
        row.isOn = prevOn;
      }
    } catch (e) {
      row.isOn = prevOn;
      Toast.err('切换失败：' + (e as Error).message);
      void this.loadBackends(false);
    } finally {
      this.togglingBackend = '';
      this.setAllBusy(false);
    }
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
            tipText: '电脑端 DSH 是所有引擎的宿主网关，使用 Codex、Claude Code、OpenCode、Antigravity 时也必须保持电脑端 DSH 启动并在线。'
          })
          .margin({ left: 6 })
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)

        Text(this.backendsLoading ? '检测中…' : '刷新检测')
          .fontSize(Tokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.accent)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(Tokens.rPill)
          .backgroundColor(Tokens.accentSoft)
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
              entered: this.entered,
              distanceVp: this.wave.distanceOf('eng:' + vm.id, (idx + 1) * 72),
              onToggle: (id: string, want: boolean): void => {
                void this.onToggleBackend(id, want);
              },
              onDisabledTap: (reason: string): void => {
                Toast.err(reason);
              },
              onAreaMeasured: (area: Area): void => {
                this.wave.record('eng:' + vm.id, area);
              }
            })
          }, (vm: EngineRowVm) => vm.id)
        }
        .width('100%')
      } else {
        Column() {
          Text(this.backendsLoading
            ? '正在检测电脑端已安装的智能体引擎…'
            : (this.backendsHint !== '' ? this.backendsHint : '暂未获取到电脑端引擎列表，请点右上角「刷新检测」。'))
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.dim)
            .lineHeight(19)
            .width('100%')
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 14, bottom: 14 })
        .backgroundColor(Mat.cardBg(this.hdsOn))
        .border(Mat.cardBorder(this.hdsOn))
        .shadow(Mat.rowShadow(this.hdsOn))
        .borderRadius(Tokens.rRow)
        .onAreaChange((_old: Area, area: Area) => {
          this.wave.record('eng:empty', area);
        })
        .animation(null)
        .opacity(this.entered ? 1 : 0)
        .animation(this.entered
          ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('eng:empty', 72), this.motionMode)
          : null)
        .scale({
          x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          centerX: '50%',
          centerY: '50%'
        })
        .animation(this.entered
          ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('eng:empty', 72), this.motionMode)
          : null)
      }

      Column() {
        Text('说明：电脑端 DSH 需保持启动状态，Codex、Claude Code、OpenCode、Antigravity 等引擎均通过 DSH 内置网关中转连接；开启后的引擎会自动出现在首页「全部工作区 / 引擎筛选」与新建会话入口中。')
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
          this.wave.distanceOf('note:eng', (this.rows.length > 0 ? this.rows.length + 1 : 2) * 72),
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
          this.wave.distanceOf('note:eng', (this.rows.length > 0 ? this.rows.length + 1 : 2) * 72),
          this.motionMode)
        : null)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
