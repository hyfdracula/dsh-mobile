import { Tokens } from '../../common/Tokens';
import { Motion, MOTION_VIVID } from '../../common/Motion';
import { Machine, Machines } from '../../common/Machines';
import { Haptics } from '../../common/Haptics';
import { Mat } from '../../common/Mat';
import { PopupItem, PopupSection, UnifiedPopupCard } from '../../common/UnifiedPopup';
import { BackendInfo } from '../../common/Api';
import { WsOpt } from './SessionModels';
import { SessionControlPanel } from './SessionControlPanel';

/**
 * 会话列表浮动玻璃顶栏（F01 / F02 / F05 / L3 / L4）：
 * 包含最左侧切换电脑胶囊（内置状态着色图标与连接状态）、按能力显隐的远程桌面入口、
 * 统一三页签控制面板（智能体引擎 / 选择工作区 / 分组排序）与流式搜索框。
 */
@Component
export struct SessionHeaderBar {
  @Prop wsOpts: WsOpt[] = [];
  @Prop wsFilter: string = '';
  @Prop archivedView: boolean = false;
  @Prop groupBy: string = 'time';
  @Prop sortBy: string = 'recent';
  @Prop listState: string = 'all';
  @Prop searching: boolean = false;
  @Prop q: string = '';
  @Prop rdCapable: boolean = false;
  @Prop backends: BackendInfo[] = [];
  @Prop backendFilter: string = 'all';

  onSearchingChange: (v: boolean) => void = () => {};
  onQueryChange: (v: string) => void = () => {};
  onSheetActiveChange: (active: boolean) => void = () => {};
  onPickWs: (opt: WsOpt) => void = () => {};
  onOpenNewWs: () => void = () => {};
  onExitArchived: () => void = () => {};
  onPickMachine: (id: string) => void = () => {};
  onRenameActiveMachine: () => void = () => {};
  onOpenRemoteDesktop: () => void = () => {};
  onSelectGroupBy: (g: string) => void = () => {};
  onSelectSortBy: (sb: string) => void = () => {};
  onSetArchived: (want: boolean) => void = () => {};
  onSelectListState: (st: string) => void = () => {};
  onEnterSelect: () => void = () => {};
  onPickBackend: (id: string) => void = () => {};
  onMarkAllRead: () => void = () => {};

  @StorageLink('topInset') topInset: number = 40;
  @StorageLink('machinesVer') machinesVer: number = 0;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;
  @StorageLink('online') online: boolean = true;
  @StorageLink('linkMode') linkMode: string = 'lan';
  @StorageLink('linkEncrypted') linkEncrypted: boolean = false;
  @StorageLink('wideScreen') wideScreen: boolean = false;
  @StorageLink('shellTab') @Watch('onShellTabChange') shellTab: number = 0;

  @State private hdrEntered: boolean = true;
  @State private searchGrow: number = 1;
  @State private searchGlyphTrigger: number = -1;
  @State private devOn: boolean = false;
  @State private viewOn: boolean = false;
  private hdrTimer: number = -1;
  private lastTab: number = 0;
  private static coldMountDone: boolean = false;

  aboutToAppear(): void {
    this.lastTab = this.shellTab;
    // 冷启动首帧或深浅主题平滑切换窗口内直接以稳态呈现顶栏，消除启动屏退场及换肤时的空顶栏弹入闪烁；
    // 后续切页返回首页时仍保留完整的旗舰弹簧横扫入场动效。
    if (!SessionHeaderBar.coldMountDone || !Motion.isFlagship(this.motionMode) || Motion.isEnterSuppressed()) {
      SessionHeaderBar.coldMountDone = true;
      this.hdrEntered = true;
      return;
    }
    this.hdrEntered = false;
    if (this.shellTab === 0 && !this.searching) {
      this.scheduleHeaderEnter(24);
    }
  }

  aboutToDisappear(): void {
    if (this.hdrTimer >= 0) {
      clearTimeout(this.hdrTimer);
      this.hdrTimer = -1;
    }
  }

  private clearHeaderTimer(): void {
    if (this.hdrTimer >= 0) {
      clearTimeout(this.hdrTimer);
      this.hdrTimer = -1;
    }
  }

  private scheduleHeaderEnter(waitMs: number): void {
    this.clearHeaderTimer();
    this.hdrTimer = setTimeout(() => {
      this.hdrTimer = -1;
      if (this.shellTab === 0) {
        this.hdrEntered = true;
      }
    }, waitMs);
  }

  private onShellTabChange(): void {
    this.clearHeaderTimer();
    if (!Motion.isFlagship(this.motionMode)) {
      this.hdrEntered = true;
      this.lastTab = this.shellTab;
      return;
    }
    if (this.shellTab !== 0) {
      // 离开首页时在离屏态无动画归位，切回时零闪现、零反向回弹
      if (!this.searching) {
        this.hdrEntered = false;
      }
    } else if (this.lastTab !== 0) {
      if (this.searching) {
        this.hdrEntered = true;
      } else {
        this.hdrEntered = false;
        this.scheduleHeaderEnter(20);
      }
    }
    this.lastTab = this.shellTab;
  }

  private immersiveOn(): boolean {
    return this.hdsOn && Mat.isImmersiveReady();
  }

  private pillBg(): ResourceColor {
    if (!this.hdsOn) {
      return Tokens.surface;
    }
    return this.immersiveOn() ? Color.Transparent : (this.themeDark ? '#4D161C28' : '#59FFFFFF');
  }

  private pillBlur(): number {
    return this.hdsOn && !this.immersiveOn() ? 18 : 0;
  }

  private pillBorderColor(): string {
    if (!this.hdsOn) {
      return Tokens.line;
    }
    return this.immersiveOn() ? Tokens.glassLine : Tokens.pillEdge;
  }

  private pillShadow(): ShadowOptions {
    if (!this.hdsOn || this.immersiveOn()) {
      const clear: ShadowOptions = { radius: 0, color: Color.Transparent };
      return clear;
    }
    const glow: ShadowOptions = { radius: 12, color: Tokens.accentGlow, offsetY: 2 };
    return glow;
  }

  private pillMat() {
    return this.hdsOn ? Mat.whiteOn(this.immersiveOn()) : Mat.empty();
  }

  private openSearch(): void {
    if (Motion.isVivid(this.motionMode)) {
      this.searchGrow = 1;
      this.searchGlyphTrigger += 1;
      this.getUIContext().animateTo(Motion.flagshipSnappy(), () => {
        this.onSearchingChange(true);
      });
      return;
    }
    this.searchGrow = 0.12;
    this.onSearchingChange(true);
    setTimeout(() => { this.searchGrow = 1; }, 32);
  }

  private clearSearch(): void {
    this.onQueryChange('');
    this.hdrEntered = true;
    if (Motion.isVivid(this.motionMode)) {
      this.getUIContext().animateTo(Motion.flagshipSnappy(), () => {
        this.onSearchingChange(false);
      });
      return;
    }
    this.searchGrow = 0.12;
    setTimeout(() => {
      this.onSearchingChange(false);
      this.searchGrow = 1;
    }, Motion.move);
  }

  private linkDotColor(): string {
    if (!this.online || this.linkMode === 'offline') {
      return Tokens.err;
    }
    if (this.linkMode === 'lan') {
      return Tokens.ok;
    }
    return Tokens.accent;
  }

  private curMachineLabel(): string {
    const _v: number = this.machinesVer;
    if (_v < 0) {
      return '选择电脑';
    }
    const m: Machine | null = Machines.active();
    if (m === null) {
      return '选择电脑';
    }
    return m.name !== '' ? m.name : m.id;
  }

  private hasActivePanelFilter(): boolean {
    return this.archivedView || this.wsFilter !== '' || this.backendFilter !== 'all';
  }

  private linkStatusText(): string {
    if (!this.online || this.linkMode === 'offline') {
      return '离线';
    }
    const base: string = this.linkMode === 'lan'
      ? '局域网'
      : (this.linkMode === 'relay' ? '免费云' : '公网');
    return this.linkEncrypted ? (base + ' · 加密') : base;
  }

  private buildDevSections(): PopupSection[] {
    const _v: number = this.machinesVer;
    const list: Machine[] = _v >= 0 ? Machines.list() : [];
    const curId: string = Machines.activeId();
    if (list.length === 0) {
      const emptyItems: PopupItem[] = [
        { id: '__empty__', label: '尚未配对电脑', sub: '请到「设置 › 连接」配对', disabled: true }
      ];
      return [{ title: '切换电脑', items: emptyItems }];
    }
    const items: PopupItem[] = [];
    for (let i = 0; i < list.length; i++) {
      const m: Machine = list[i];
      const item: PopupItem = {
        id: 'dev:' + m.id,
        label: m.name !== '' ? m.name : m.id,
        sub: Machines.popupSub(m),
        checked: m.id === curId
      };
      items.push(item);
    }
    const sections: PopupSection[] = [
      { title: '选择电脑', items: items }
    ];
    const curMachine: Machine | null = Machines.active();
    if (curMachine !== null) {
      const curLabel: string = curMachine.name !== '' ? curMachine.name : curMachine.id;
      const actItems: PopupItem[] = [
        {
          id: '__rename_cur__',
          label: '重命名当前电脑...',
          sub: '当前：' + curLabel
        }
      ];
      sections.push({ title: '操作', items: actItems });
    }
    return sections;
  }

  private handleDevSelect(id: string): void {
    this.devOn = false;
    if (id === '__rename_cur__') {
      this.onRenameActiveMachine();
      return;
    }
    if (!id.startsWith('dev:')) {
      return;
    }
    const mid: string = id.substring(4);
    if (mid !== '' && Machines.activeId() !== mid) {
      this.onPickMachine(mid);
    }
  }

  @Builder
  private devPopup() {
    UnifiedPopupCard({
      sections: this.buildDevSections(),
      cardWidth: 248,
      maxCardHeight: 420,
      onSelect: (id: string) => {
        this.handleDevSelect(id);
      }
    })
  }

  @Builder
  private controlPanel() {
    SessionControlPanel({
      wsOpts: this.wsOpts,
      wsFilter: this.wsFilter,
      archivedView: this.archivedView,
      groupBy: this.groupBy,
      sortBy: this.sortBy,
      listState: this.listState,
      backends: this.backends,
      backendFilter: this.backendFilter,
      onPickWs: (o: WsOpt) => { this.onPickWs(o); },
      onOpenNewWs: () => { this.onOpenNewWs(); },
      onExitArchived: () => { this.onExitArchived(); },
      onPickBackend: (id: string) => { this.onPickBackend(id); },
      onSelectGroupBy: (g: string) => { this.onSelectGroupBy(g); },
      onSelectSortBy: (sb: string) => { this.onSelectSortBy(sb); },
      onSetArchived: (want: boolean) => { this.onSetArchived(want); },
      onSelectListState: (st: string) => { this.onSelectListState(st); },
      onEnterSelect: () => { this.onEnterSelect(); },
      onMarkAllRead: () => { this.onMarkAllRead(); },
      onClose: () => { this.viewOn = false; }
    })
  }

  build() {
    Column() {
      Column() {
        if (this.searching) {
          Row() {
            if (Motion.isVivid(this.motionMode)) {
              SymbolGlyph($r('sys.symbol.magnifyingglass'))
                .fontSize(17)
                .fontColor([Tokens.accent])
                .symbolEffect(Motion.bounceEffect(EffectDirection.UP), this.searchGlyphTrigger)
                .margin({ left: 16, right: 10 })
            } else {
              Image($r('app.media.ic_search'))
                .width(17).height(17).fillColor(Tokens.accent)
                .objectFit(ImageFit.Contain).margin({ left: 16, right: 10 })
            }
            TextInput({ placeholder: '搜索会话标题', text: this.q })
              .fontSize(Tokens.fsBody).fontColor(Tokens.fg).placeholderColor(Tokens.dim2)
              .backgroundColor(Color.Transparent).height(46).layoutWeight(1).padding({ left: 0, right: 4 })
              .onChange((v: string) => {
                this.onQueryChange(v);
              })
            Text('取消')
              .fontSize(Tokens.fsBody).fontColor(Tokens.dim).padding({ left: 8, right: 16 })
              .onClick(() => {
                Haptics.tap();
                this.clearSearch();
              })
          }
          .width('100%').height(46)
          .backgroundColor(this.pillBg())
          .backdropBlur(this.pillBlur())
          .borderRadius(Tokens.rPill)
          .border({ width: 1, color: this.pillBorderColor() })
          .shadow(this.pillShadow())
          .systemMaterial(this.pillMat())
          .geometryTransition(Motion.geoId('session_search_bar', this.motionMode), { follow: true })
          .scale(Motion.isVivid(this.motionMode)
            ? { x: 1, y: 1 }
            : { x: this.searchGrow, y: 1, centerX: '92%', centerY: '50%' })
          .opacity(Motion.isVivid(this.motionMode) ? 1 : (this.searchGrow <= 0.12 ? 0 : 1))
          .animation(Motion.isVivid(this.motionMode) ? undefined : { duration: Motion.emph, curve: Motion.std })
          .transition(Motion.isVivid(this.motionMode)
            ? TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std })
            : TransitionEffect.IDENTITY)
        } else {
          Row() {
            // 切换电脑胶囊（最左侧，主标题为当前电脑，副标题为连接状态，图标颜色表达链路状态）
            Row() {
              Image($r('app.media.ic_pc'))
                .width(20).height(20)
                .fillColor(this.linkDotColor())
                .objectFit(ImageFit.Contain)
                .flexShrink(0)
              Column() {
                Row() {
                  Text(this.curMachineLabel())
                    .fontSize(Tokens.fsBodyLg)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(Tokens.fg)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: this.wideScreen ? 176 : 108 })
                    .flexShrink(1)
                  Image($r('app.media.ic_down'))
                    .width(13).height(13).margin({ left: 4 })
                    .fillColor(Tokens.dim2).objectFit(ImageFit.Contain)
                    .flexShrink(0)
                }
                .alignItems(VerticalAlign.Center)

                Row() {
                  Text(this.linkStatusText())
                    .fontSize(9).fontColor(Tokens.dim2).maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: this.wideScreen ? 192 : 124 })
                }
                .alignItems(VerticalAlign.Center)
                .margin({ top: 1 })
              }
              .alignItems(HorizontalAlign.Start)
              .justifyContent(FlexAlign.Center)
              .height('100%')
              .margin({ left: 8 })
            }
            .id('session_header_dev_btn')
            .constraintSize({ maxWidth: this.wideScreen ? 250 : 182 })
            .height(46)
            .padding({ left: 12, right: 12, top: 4, bottom: 4 })
            .backgroundColor(this.pillBg())
            .backdropBlur(this.pillBlur())
            .border({ width: 1, color: this.pillBorderColor() })
            .borderRadius(Tokens.rPill)
            .clip(true)
            .shadow(this.pillShadow())
            .systemMaterial(this.pillMat())
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
            .accessibilityText('切换电脑')
            .onClick(() => {
              Haptics.tap();
              this.devOn = !this.devOn;
              this.viewOn = false;
            })
            .animation(null)
            .opacity(this.hdrEntered ? 1 : 0)
            .animation(this.hdrEntered ? Motion.headerPopOpacityAnim(170, this.motionMode, 200) : null)
            .translate({ x: this.hdrEntered ? 0 : -96 })
            .animation(this.hdrEntered ? Motion.headerPopScaleAnim(170, this.motionMode) : null)
            .bindPopup(this.devOn, Mat.popupOpts(
              this.hdsOn,
              (): void => { this.devPopup(); },
              Placement.BottomLeft,
              { x: 0, y: 6 },
              (vis: boolean): void => {
                if (!vis) {
                  this.devOn = false;
                }
              },
              20,
              Motion.popupMenuTransition(this.motionMode, false)
            ))

            Blank()

            if (this.rdCapable) {
              // 远程桌面直达圆钮（首页顶栏设备级入口，按 /api/info.remoteDesktop 能力显隐）
              Stack() {
                Image($r('app.media.ic_remote_desktop'))
                  .width(20).height(20)
                  .fillColor(Tokens.fg)
                  .objectFit(ImageFit.Contain)
              }
              .id('session_header_rd_btn')
              .width(46).height(46).borderRadius(Tokens.rPill)
              .backgroundColor(this.pillBg())
              .backdropBlur(this.pillBlur())
              .border({ width: 1, color: this.pillBorderColor() })
              .shadow(this.pillShadow())
              .systemMaterial(this.pillMat())
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
              .accessibilityText('远程桌面')
              .onClick(() => {
                Haptics.tap();
                this.onOpenRemoteDesktop();
              })
              .animation(null)
              .opacity(this.hdrEntered ? 1 : 0)
              .animation(this.hdrEntered ? Motion.headerPopOpacityAnim(145, this.motionMode, 205) : null)
              .translate({ x: this.hdrEntered ? 0 : -148 })
              .animation(this.hdrEntered ? Motion.headerPopScaleAnim(145, this.motionMode) : null)
            }

            // 统一三页签控制面板圆钮（智能体引擎 / 选择工作区 / 分组排序，有激活筛选时高亮提示）
            Stack() {
              Image($r('app.media.ic_group'))
                .width(20).height(20)
                .fillColor(this.hasActivePanelFilter() ? Tokens.accent : Tokens.fg)
                .objectFit(ImageFit.Contain)
            }
            .id('session_header_panel_btn')
            .width(46).height(46).borderRadius(Tokens.rPill).margin({ left: 7 })
            .backgroundColor(this.pillBg())
            .backdropBlur(this.pillBlur())
            .border({ width: 1, color: this.pillBorderColor() })
            .shadow(this.pillShadow())
            .systemMaterial(this.pillMat())
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
            .accessibilityText('智能体引擎、工作区与分组排序')
            .onClick(() => {
              Haptics.tap();
              this.viewOn = !this.viewOn;
              this.devOn = false;
            })
            .animation(null)
            .opacity(this.hdrEntered ? 1 : 0)
            .animation(this.hdrEntered ? Motion.headerPopOpacityAnim(Motion.HEADER_DELAY_RIGHT_INNER, this.motionMode, 220) : null)
            .translate({ x: this.hdrEntered ? 0 : Motion.HEADER_SLIDE_RIGHT_INNER_X })
            .animation(this.hdrEntered ? Motion.headerPopScaleAnim(Motion.HEADER_DELAY_RIGHT_INNER, this.motionMode) : null)
            .bindPopup(this.viewOn, Mat.popupOpts(
              this.hdsOn,
              (): void => { this.controlPanel(); },
              Placement.BottomRight,
              { x: 0, y: 6 },
              (vis: boolean): void => {
                if (!vis) {
                  this.viewOn = false;
                }
              },
              20,
              Motion.popupMenuTransition(this.motionMode, true)
            ))

            // 搜索圆钮（外层承接横扫入场，内层挂载 geometryTransition，避免两者在离屏切 Tab 时冲突卡位）
            Stack() {
              Stack() {
                if (Motion.isVivid(this.motionMode)) {
                  SymbolGlyph($r('sys.symbol.magnifyingglass'))
                    .fontSize(20)
                    .fontColor([Tokens.fg])
                } else {
                  Image($r('app.media.ic_search'))
                    .width(20).height(20).fillColor(Tokens.fg).objectFit(ImageFit.Contain)
                }
              }
              .width(46).height(46).borderRadius(Tokens.rPill)
              .backgroundColor(this.pillBg())
              .backdropBlur(this.pillBlur())
              .border({ width: 1, color: this.pillBorderColor() })
              .shadow(this.pillShadow())
              .systemMaterial(this.pillMat())
              .geometryTransition(Motion.geoId('session_search_bar', this.motionMode), { follow: true })
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
              .accessibilityText('搜索会话')
              .onClick(() => {
                Haptics.tap();
                this.openSearch();
              })
            }
            .width(46).height(46).margin({ left: 7 })
            .animation(null)
            .opacity(this.hdrEntered ? 1 : 0)
            .animation(this.hdrEntered ? Motion.headerPopOpacityAnim(Motion.HEADER_DELAY_RIGHT_OUTER, this.motionMode, 220) : null)
            .translate({ x: this.hdrEntered ? 0 : Motion.HEADER_SLIDE_RIGHT_OUTER_X })
            .animation(this.hdrEntered ? Motion.headerPopScaleAnim(Motion.HEADER_DELAY_RIGHT_OUTER, this.motionMode) : null)
          }
          .width('100%')
          .height(50)
          .alignItems(VerticalAlign.Center)
          .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })
      .padding({ left: this.wideScreen ? 12 : 0, right: this.wideScreen ? 12 : 0 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ top: this.topInset + 10, left: 14, right: 14, bottom: 8 })
  }
}
