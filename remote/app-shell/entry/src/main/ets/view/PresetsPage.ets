import { HdsNavDestination, HdsNavigationTitleBarOptions } from '@kit.UIDesignKit';
import { Api, PermRow, PresetRow } from '../common/Api';
import { CardIcon } from '../common/CardIcon';
import { PageHeader, buildTransparentHdsTitle } from '../common/Chrome';
import { copyText } from '../common/Clipboard';
import { Haptics } from '../common/Haptics';
import { Mat } from '../common/Mat';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../common/Motion';
import { Tokens } from '../common/Tokens';
import { ChatParam } from '../common/Types';
import { EmptyState, InlineLoadingPill, PageLoadingState } from '../common/Widgets';

/**
 * Agent 预设与权限策略页：
 * - 支持会话级与设置页全局默认两种入口，独立拉取预设与权限避免单项失败互相遮蔽；
 * - 对网关返回的 current 缺失自动回退至 defaultPreset / isDefault 项，确保当前选中态稳定可读；
 * - 完整保留配置损坏预设（broken）的告警与原因复制。
 */
@Component
export struct PresetsPage {
  @Consume('stack') stack: NavPathStack;
  api: Api = new Api('', '');
  param: ChatParam = { id: '', title: '' };

  @StorageLink('topInset') topInset: number = 40;
  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('themeBg') themeBg: string = Tokens.bg;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;

  @State private presets: PresetRow[] = [];
  @State private currentPreset: string = '';
  @State private permPresets: PermRow[] = [];
  @State private currentPerm: string = '';
  @State private loading: boolean = true;
  @State private saving: boolean = false;
  @State private err: string = '';
  @State private note: string = '';
  @State private entered: boolean = true;
  @State private listEntered: boolean = true;
  @State private listBaseDelay: number = Motion.BLOOM_SUB_BASE_DELAY;

  private loadSeq: number = 0;
  private appearAt: number = 0;
  private enterTimer: number = -1;
  private listEnterTimer: number = -1;
  private listBloomed: boolean = false;
  private wave: BloomWaveTracker = new BloomWaveTracker();
  private listWave: BloomWaveTracker = new BloomWaveTracker();

  aboutToAppear(): void {
    this.appearAt = Date.now();
    if (Motion.isFlagship(this.motionMode) && !Motion.isEnterSuppressed()) {
      this.entered = false;
      this.listEntered = false;
      this.enterTimer = setTimeout(() => {
        this.enterTimer = -1;
        this.entered = true;
      }, 24);
    } else {
      this.entered = true;
      this.listEntered = true;
      this.listBloomed = true;
    }
    void this.load();
  }

  aboutToDisappear(): void {
    if (this.enterTimer >= 0) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
    if (this.listEnterTimer >= 0) {
      clearTimeout(this.listEnterTimer);
      this.listEnterTimer = -1;
    }
  }

  private triggerListBloomIfNeeded(): void {
    if (this.listBloomed) {
      return;
    }
    this.listBloomed = true;
    if (!Motion.isFlagship(this.motionMode) || Motion.isEnterSuppressed()) {
      this.listEntered = true;
      return;
    }
    const elapsed: number = Date.now() - this.appearAt;
    const remain: number = Motion.BLOOM_SUB_BASE_DELAY - elapsed;
    this.listBaseDelay = remain > 16 ? remain : 16;
    this.listWave.reset();
    if (this.listEnterTimer >= 0) {
      clearTimeout(this.listEnterTimer);
    }
    this.listEnterTimer = setTimeout(() => {
      this.listEnterTimer = -1;
      this.listEntered = true;
    }, 24);
  }

  private isBroken(p: PresetRow): boolean {
    return p.broken !== undefined && p.broken !== '' && p.broken !== 'false';
  }

  private isGlobalScope(): boolean {
    return this.param.id.trim() === '';
  }

  private resolveCurrentPreset(rows: PresetRow[], serverCurrent: string): string {
    const clean: string = serverCurrent.trim();
    if (clean !== '') {
      return clean;
    }
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].isDefault) {
        return rows[i].id;
      }
    }
    return '';
  }

  private resolveCurrentPerm(rows: PermRow[], serverCurrent: string, defaultPreset: string): string {
    const clean: string = serverCurrent.trim();
    if (clean !== '') {
      return clean;
    }
    const def: string = defaultPreset.trim();
    if (def !== '') {
      return def;
    }
    if (rows.length === 1) {
      return rows[0].value;
    }
    return '';
  }

  private async load(): Promise<void> {
    const seq: number = ++this.loadSeq;
    this.loading = true;
    this.err = '';
    const errors: string[] = [];
    let pUnavailable: boolean = false;
    let qUnavailable: boolean = false;

    try {
      const p = await this.api.presets(this.param.id);
      if (seq !== this.loadSeq) {
        return;
      }
      this.presets = p.presets;
      this.currentPreset = this.resolveCurrentPreset(p.presets, p.current !== undefined ? p.current : '');
      pUnavailable = p.unavailable === true;
    } catch (e) {
      errors.push('预设读取失败：' + (e as Error).message);
    }

    try {
      const q = await this.api.permissions(this.param.id);
      if (seq !== this.loadSeq) {
        return;
      }
      this.permPresets = q.presets;
      this.currentPerm = this.resolveCurrentPerm(
        q.presets,
        q.current !== undefined ? q.current : '',
        q.defaultPreset !== undefined ? q.defaultPreset : ''
      );
      qUnavailable = q.unavailable === true;
    } catch (e) {
      errors.push('权限读取失败：' + (e as Error).message);
    }

    if (seq !== this.loadSeq) {
      return;
    }
    if (errors.length > 0) {
      this.err = errors.join('\n');
    }
    if (pUnavailable && qUnavailable) {
      this.note = '当前宿主未暴露预设与权限服务';
    } else if (pUnavailable) {
      this.note = 'Agent 预设目录不可用，权限仍可切换';
    } else if (qUnavailable) {
      this.note = '权限预设目录不可用，Agent 预设仍可切换';
    } else {
      this.note = '';
    }
    this.loading = false;
    this.triggerListBloomIfNeeded();
  }

  private async choosePreset(p: PresetRow): Promise<void> {
    if (this.saving || this.loading) {
      return;
    }
    Haptics.tap();
    this.saving = true;
    this.err = '';
    try {
      const scope: string = await this.api.selectPreset(this.param.id, p.id);
      this.currentPreset = p.id;
      if (this.isGlobalScope()) {
        this.note = '已将「' + p.name + '」设为后续新会话默认预设';
      } else {
        this.note = scope === 'global'
          ? ('当前会话已开始对话，已将「' + p.name + '」设为后续新会话默认预设')
          : ('已切换至预设「' + p.name + '」');
      }
    } catch (e) {
      this.err = (e as Error).message;
    } finally {
      this.saving = false;
    }
  }

  private async choosePerm(p: PermRow): Promise<void> {
    if (this.saving || this.loading) {
      return;
    }
    Haptics.tap();
    this.saving = true;
    this.err = '';
    try {
      const now: string = await this.api.setPermission(this.param.id, p.value);
      this.currentPerm = now !== '' ? now : p.value;
      this.note = this.isGlobalScope()
        ? ('全局默认权限策略已切换为「' + p.name + '」')
        : ('权限策略已切换为「' + p.name + '」');
    } catch (e) {
      this.err = (e as Error).message;
    } finally {
      this.saving = false;
    }
  }

  private currentPresetName(): string {
    for (let i = 0; i < this.presets.length; i++) {
      if (this.presets[i].id === this.currentPreset) {
        return this.presets[i].name;
      }
    }
    return this.currentPreset !== '' ? this.currentPreset : '默认';
  }

  private currentPermName(): string {
    for (let i = 0; i < this.permPresets.length; i++) {
      if (this.permPresets[i].value === this.currentPerm) {
        return this.permPresets[i].name;
      }
    }
    return this.currentPerm !== '' ? this.currentPerm : '默认';
  }

  @Builder
  sectionHeader(title: string, waveKey: string, fallbackDistVp: number, topMargin: number) {
    Text(title)
      .fontSize(Tokens.fsCaption)
      .fontColor(Tokens.dim2)
      .letterSpacing(1.4)
      .width('100%')
      .margin({ left: 6, top: topMargin, bottom: 8 })
      .onAreaChange((_old: Area, area: Area) => {
        this.listWave.record(waveKey, area);
      })
      .animation(null)
      .opacity(this.listEntered ? 1 : 0)
      .animation(this.listEntered
        ? Motion.bloomHeaderOpacityAnimByDist(this.listWave.distanceOf(waveKey, fallbackDistVp), this.motionMode, this.listBaseDelay)
        : null)
      .scale({
        x: this.listEntered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        y: this.listEntered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        centerX: '0%',
        centerY: '50%'
      })
      .animation(this.listEntered
        ? Motion.bloomHeaderScaleAnimByDist(this.listWave.distanceOf(waveKey, fallbackDistVp), this.motionMode, this.listBaseDelay)
        : null)
  }

  @Builder
  scopeOverviewCard() {
    Row({ space: 12 }) {
      CardIcon({
        symbol: $r('sys.symbol.slider_vertical_3'),
        entered: this.entered,
        distanceVp: this.wave.distanceOf('pre:overview', 0)
      })

      Column({ space: 4 }) {
        Text(this.isGlobalScope() ? '全局默认策略' : (this.param.title !== '' ? this.param.title : '当前会话策略'))
          .fontSize(Tokens.fsBodyLg)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.fg)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 6 }) {
          Text('预设: ' + this.currentPresetName())
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.accent)
            .backgroundColor(Tokens.accentSoft)
            .borderRadius(Tokens.rPill)
            .padding({ left: 8, right: 8, top: 2.5, bottom: 2.5 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text('权限: ' + this.currentPermName())
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.accent)
            .backgroundColor(Tokens.accentSoft)
            .borderRadius(Tokens.rPill)
            .padding({ left: 8, right: 8, top: 2.5, bottom: 2.5 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .margin({ bottom: 12 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn))
    .shadow(Mat.rowShadow(this.hdsOn))
    .borderRadius(Tokens.rRow)
    .clip(true)
    .onAreaChange((_old: Area, area: Area) => {
      this.wave.record('pre:overview', area);
    })
    .animation(null)
    .opacity(this.entered ? 1 : 0)
    .animation(this.entered
      ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('pre:overview', 0), this.motionMode)
      : null)
    .scale({
      x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      centerX: '50%',
      centerY: '50%'
    })
    .animation(this.entered
      ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('pre:overview', 0), this.motionMode)
      : null)
  }

  @Builder
  radioDot(active: boolean) {
    Stack({ alignContent: Alignment.Center }) {
      if (active) {
        Circle()
          .width(21)
          .height(21)
          .fill(Tokens.accent)
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor(['#FFFFFF'])
      } else {
        Circle()
          .width(21)
          .height(21)
          .fill(Color.Transparent)
          .stroke(Tokens.line)
          .strokeWidth(1.5)
      }
    }
    .width(21)
    .height(21)
    .margin({ left: 10 })
    .flexShrink(0)
  }

  @Builder
  presetCard(p: PresetRow, idx: number) {
    Column() {
      Row() {
        CardIcon({
          symbol: this.isBroken(p) ? $r('sys.symbol.exclamationmark_circle_fill') : $r('sys.symbol.slider_vertical_3'),
          entered: this.listEntered,
          distanceVp: this.listWave.distanceOf('pre:p:' + p.id, 36 + idx * 78),
          baseDelay: this.listBaseDelay
        })
        .margin({ right: 12 })

        Column() {
          Row() {
            Text(p.name)
              .fontSize(Tokens.fsBodyLg)
              .fontWeight(p.id === this.currentPreset ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(p.id === this.currentPreset ? Tokens.accent : Tokens.fg)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)

            if (p.isDefault && p.id !== this.currentPreset) {
              Text('默认')
                .fontSize(Tokens.fsCaption)
                .fontColor(Tokens.dim)
                .backgroundColor(Tokens.surface2)
                .borderRadius(Tokens.rPill)
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .margin({ left: 6 })
            }

            if (this.isBroken(p)) {
              Text('配置异常')
                .fontSize(Tokens.fsCaption)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.err)
                .backgroundColor(Tokens.intrBg)
                .border({ width: 1, color: Tokens.err })
                .borderRadius(Tokens.rPill)
                .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                .margin({ left: 6 })
            }

            if (p.id === this.currentPreset) {
              Text('当前')
                .fontSize(Tokens.fsCaption)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.accentInk)
                .backgroundColor(Tokens.accentStrong)
                .borderRadius(Tokens.rPill)
                .padding({ left: 9, right: 9, top: 2, bottom: 2 })
                .margin({ left: 6 })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (p.description !== '') {
            Text(p.description)
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim2)
              .lineHeight(17)
              .margin({ top: 4 })
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        this.radioDot(p.id === this.currentPreset)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.isBroken(p)) {
        Row() {
          Text('异常原因：' + p.broken)
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.err)
            .lineHeight(17)
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text('复制')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.err)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(Tokens.rPill)
            .border({ width: 1, color: Tokens.err })
            .margin({ left: 8 })
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
            .onClick(() => {
              void copyText(p.broken, '已复制异常原因');
            })
        }
        .width('100%')
        .padding(10)
        .margin({ top: 10 })
        .backgroundColor(Tokens.intrBg)
        .borderRadius(Tokens.rSm)
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 13, bottom: 13 })
    .borderRadius(Tokens.rRow)
    .backgroundColor(p.id === this.currentPreset ? Tokens.accentSoft : Mat.cardBg(this.hdsOn))
    .border(this.isBroken(p)
      ? { width: 1, color: Tokens.err }
      : (p.id === this.currentPreset ? { width: 1, color: Tokens.accent } : Mat.cardBorder(this.hdsOn)))
    .shadow(Mat.rowShadow(this.hdsOn))
    .clip(true)
    .margin({ bottom: 9 })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
    .onAreaChange((_old: Area, area: Area) => {
      this.listWave.record('pre:p:' + p.id, area);
    })
    .animation(null)
    .opacity(this.listEntered ? 1 : 0)
    .animation(this.listEntered
      ? Motion.bloomOpacityAnimByDist(this.listWave.distanceOf('pre:p:' + p.id, 36 + idx * 78), this.motionMode, this.listBaseDelay)
      : null)
    .scale({
      x: this.listEntered ? 1 : Motion.BLOOM_SCALE_START,
      y: this.listEntered ? 1 : Motion.BLOOM_SCALE_START,
      centerX: '50%',
      centerY: '50%'
    })
    .animation(this.listEntered
      ? Motion.bloomScaleAnimByDist(this.listWave.distanceOf('pre:p:' + p.id, 36 + idx * 78), this.motionMode, this.listBaseDelay)
      : null)
    .onClick(() => {
      void this.choosePreset(p);
    })
  }

  @Builder
  permCard(p: PermRow, idx: number, baseOffsetVp: number) {
    Row() {
      CardIcon({
        symbol: $r('sys.symbol.lock_shield_fill'),
        entered: this.listEntered,
        distanceVp: this.listWave.distanceOf('pre:q:' + p.value, baseOffsetVp + idx * 78),
        baseDelay: this.listBaseDelay
      })
      .margin({ right: 12 })

      Column() {
        Row() {
          Text(p.name)
            .fontSize(Tokens.fsBodyLg)
            .fontWeight(p.value === this.currentPerm ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(p.value === this.currentPerm ? Tokens.accent : Tokens.fg)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (p.value === this.currentPerm) {
            Text('当前')
              .fontSize(Tokens.fsCaption)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
              .backgroundColor(Tokens.accent)
              .borderRadius(Tokens.rPill)
              .padding({ left: 9, right: 9, top: 2, bottom: 2 })
              .margin({ left: 6 })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (p.description !== '') {
          Text(p.description)
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.dim2)
            .lineHeight(17)
            .margin({ top: 3 })
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      this.radioDot(p.value === this.currentPerm)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 13, bottom: 13 })
    .alignItems(VerticalAlign.Center)
    .borderRadius(Tokens.rRow)
    .backgroundColor(p.value === this.currentPerm ? Tokens.accentSoft : Mat.cardBg(this.hdsOn))
    .border(p.value === this.currentPerm ? { width: 1, color: Tokens.accent } : Mat.cardBorder(this.hdsOn))
    .shadow(Mat.rowShadow(this.hdsOn))
    .clip(true)
    .margin({ bottom: 9 })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
    .onAreaChange((_old: Area, area: Area) => {
      this.listWave.record('pre:q:' + p.value, area);
    })
    .animation(null)
    .opacity(this.listEntered ? 1 : 0)
    .animation(this.listEntered
      ? Motion.bloomOpacityAnimByDist(this.listWave.distanceOf('pre:q:' + p.value, baseOffsetVp + idx * 78), this.motionMode, this.listBaseDelay)
      : null)
    .scale({
      x: this.listEntered ? 1 : Motion.BLOOM_SCALE_START,
      y: this.listEntered ? 1 : Motion.BLOOM_SCALE_START,
      centerX: '50%',
      centerY: '50%'
    })
    .animation(this.listEntered
      ? Motion.bloomScaleAnimByDist(this.listWave.distanceOf('pre:q:' + p.value, baseOffsetVp + idx * 78), this.motionMode, this.listBaseDelay)
      : null)
    .onClick(() => {
      void this.choosePerm(p);
    })
  }

  @Builder
  private headerBar() {
    Column() {
      PageHeader({
        title: '预设与权限',
        subtitle: this.isGlobalScope()
          ? '全局默认配置'
          : (this.param.title !== '' ? this.param.title : '当前会话'),
        padTop: true,
        immersive: true,
        subPageDepth: 2,
        rightKind: 'glyph',
        rightGlyph: '\u21bb',
        rightBusy: this.loading,
        onBack: () => {
          this.stack.pop();
        },
        onRight: () => {
          void this.load();
        }
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
  }

  private hdsTitle(): HdsNavigationTitleBarOptions {
    const stack: CustomBuilder = (): void => { this.headerBar(); };
    return buildTransparentHdsTitle(stack);
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        Scroll() {
          Column() {
            Column() {
              this.scopeOverviewCard()

              if (this.loading && this.presets.length === 0 && this.permPresets.length === 0) {
                Column() {
                  PageLoadingState({
                    label: '正在读取预设与权限…',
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
                  this.wave.record('pre:loading', area);
                })
                .animation(null)
                .opacity(this.entered ? 1 : 0)
                .animation(this.entered
                  ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('pre:loading', 96), this.motionMode)
                  : null)
                .scale({
                  x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
                  y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
                  centerX: '50%',
                  centerY: '50%'
                })
                .animation(this.entered
                  ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('pre:loading', 96), this.motionMode)
                  : null)
              } else {
                if (this.loading) {
                  Row() {
                    InlineLoadingPill({ label: '正在刷新预设与权限…' })
                  }
                  .width('100%')
                  .justifyContent(FlexAlign.Center)
                  .margin({ bottom: 10 })
                }

                if (this.err !== '') {
                  Row() {
                    Text(this.err)
                      .fontSize(Tokens.fsFoot)
                      .fontColor(Tokens.err)
                      .lineHeight(18)
                      .maxLines(4)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                    Text('复制')
                      .fontSize(Tokens.fsCaption)
                      .fontColor(Tokens.err)
                      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                      .borderRadius(Tokens.rPill)
                      .border({ width: 1, color: Tokens.err })
                      .margin({ left: 8 })
                      .onClick(() => {
                        void copyText(this.err, '已复制错误信息');
                      })
                  }
                  .width('100%')
                  .padding(12)
                  .margin({ bottom: 12 })
                  .backgroundColor(Tokens.intrBg)
                  .border({ width: 1, color: Tokens.err })
                  .borderRadius(Tokens.rMd)
                  .alignItems(VerticalAlign.Center)
                  .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
                }

                if (this.note !== '') {
                  Row({ space: 6 }) {
                    SymbolGlyph($r('sys.symbol.checkmark'))
                      .fontSize(13)
                      .fontWeight(FontWeight.Bold)
                      .fontColor([Tokens.accent])
                    Text(this.note)
                      .fontSize(Tokens.fsFoot)
                      .fontColor(Tokens.accent)
                      .lineHeight(18)
                      .layoutWeight(1)
                  }
                  .width('100%')
                  .padding({ left: 12, right: 12, top: 10, bottom: 10 })
                  .margin({ bottom: 12 })
                  .backgroundColor(Tokens.accentSoft)
                  .borderRadius(Tokens.rMd)
                  .alignItems(VerticalAlign.Center)
                  .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
                }

                this.sectionHeader('Agent 预设', 'hdr:presets', 0, 4)

                if (this.presets.length === 0) {
                  Column() {
                    EmptyState({
                      useSymbol: true,
                      symbol: $r('sys.symbol.slider_vertical_3'),
                      title: '暂无可用 Agent 预设',
                      hint: '当前电脑端宿主未提供预设目录',
                      action: '重新加载',
                      onAction: () => {
                        void this.load();
                      }
                    })
                  }
                  .width('100%')
                  .onAreaChange((_old: Area, area: Area) => {
                    this.listWave.record('pre:p:empty', area);
                  })
                  .animation(null)
                  .opacity(this.listEntered ? 1 : 0)
                  .animation(this.listEntered
                    ? Motion.bloomOpacityAnimByDist(this.listWave.distanceOf('pre:p:empty', 48), this.motionMode, this.listBaseDelay)
                    : null)
                  .scale({
                    x: this.listEntered ? 1 : Motion.BLOOM_SCALE_START,
                    y: this.listEntered ? 1 : Motion.BLOOM_SCALE_START,
                    centerX: '50%',
                    centerY: '50%'
                  })
                  .animation(this.listEntered
                    ? Motion.bloomScaleAnimByDist(this.listWave.distanceOf('pre:p:empty', 48), this.motionMode, this.listBaseDelay)
                    : null)
                } else {
                  ForEach(this.presets, (p: PresetRow, idx: number) => {
                    this.presetCard(p, idx)
                  }, (p: PresetRow) => 'p-' + p.id + '-' + (p.id === this.currentPreset ? '1' : '0') + '-' + p.broken)
                }

                this.sectionHeader('权限策略', 'hdr:perms', 54 + Math.max(this.presets.length, 1) * 78, 16)

                if (this.permPresets.length === 0) {
                  Column() {
                    EmptyState({
                      useSymbol: true,
                      symbol: $r('sys.symbol.lock_shield_fill'),
                      title: '暂无可用权限策略',
                      hint: '当前电脑端宿主未提供权限目录',
                      action: '重新加载',
                      onAction: () => {
                        void this.load();
                      }
                    })
                  }
                  .width('100%')
                  .onAreaChange((_old: Area, area: Area) => {
                    this.listWave.record('pre:q:empty', area);
                  })
                  .animation(null)
                  .opacity(this.listEntered ? 1 : 0)
                  .animation(this.listEntered
                    ? Motion.bloomOpacityAnimByDist(
                      this.listWave.distanceOf('pre:q:empty', 96 + Math.max(this.presets.length, 1) * 78),
                      this.motionMode,
                      this.listBaseDelay)
                    : null)
                  .scale({
                    x: this.listEntered ? 1 : Motion.BLOOM_SCALE_START,
                    y: this.listEntered ? 1 : Motion.BLOOM_SCALE_START,
                    centerX: '50%',
                    centerY: '50%'
                  })
                  .animation(this.listEntered
                    ? Motion.bloomScaleAnimByDist(
                      this.listWave.distanceOf('pre:q:empty', 96 + Math.max(this.presets.length, 1) * 78),
                      this.motionMode,
                      this.listBaseDelay)
                    : null)
                } else {
                  ForEach(this.permPresets, (p: PermRow, idx: number) => {
                    this.permCard(p, idx, 96 + Math.max(this.presets.length, 1) * 78)
                  }, (p: PermRow) => 'q-' + p.value + '-' + (p.value === this.currentPerm ? '1' : '0'))
                }
              }
            }
            .width('100%')
            .constraintSize({ maxWidth: 520 })
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .padding({
            left: 16,
            right: 16,
            top: this.topInset + 64,
            bottom: this.bottomInset + 40
          })
          .alignItems(HorizontalAlign.Center)
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.themeBg)
    }
    .hideTitleBar(false)
    .titleBar(this.hdsTitle())
    .hideBackButton(true)
    .backgroundColor(this.themeBg)
    .onShown(() => {
      if (!this.loading) {
        void this.load();
      }
    })
  }
}
