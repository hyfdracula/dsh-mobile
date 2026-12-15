import { bundleManager } from '@kit.AbilityKit';
import { CardIcon } from '../common/CardIcon';
import { ChangelogEntry, filterChangelogEntries, isDevVersionName } from '../common/Changelog';
import { Haptics } from '../common/Haptics';
import { Mat } from '../common/Mat';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../common/Motion';
import { Tokens } from '../common/Tokens';

/**
 * 「更新说明」二级子页（设置 -> 关于与协议 -> 更新说明）：
 * - 正式版（patch === 0，如 3.1.0 / 3.2.0）：仅展示跨中版本 / 大版本汇总说明；
 * - 开发版 dev（patch > 0，如 3.1.19）：完整展示每个独立小版本与正式里程碑，并支持在页顶切换「仅看正式版 / 含小版本」；
 * - 默认展开前 3 条，点击任意版本卡片平滑展开/收起，遵循全站单条圆角卡片与欠阻尼弹簧绽放规范。
 */
@Component
export struct ChangelogPanel {
  @State private entered: boolean = true;
  @State private currentVer: string = '';
  @State private isDevBuild: boolean = false;
  @State private showDevEntries: boolean = false;
  @State private expandedSet: string[] = [];
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('textScale') textScale: number = 1;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;

  private enterTimer: number = -1;
  private wave: BloomWaveTracker = new BloomWaveTracker();

  aboutToAppear(): void {
    let verName: string = '';
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      verName = info.versionName;
    } catch (_e) {
      verName = '';
    }
    this.currentVer = verName !== '' ? ('v' + verName.replace(/^v/i, '')) : '';
    this.isDevBuild = isDevVersionName(verName);
    this.showDevEntries = this.isDevBuild;
    this.resetExpandedToRecent();

    if (Motion.isFlagship(this.motionMode) && !Motion.isEnterSuppressed()) {
      this.entered = false;
      this.enterTimer = setTimeout(() => {
        this.enterTimer = -1;
        this.entered = true;
      }, 24);
    } else {
      this.entered = true;
    }
  }

  aboutToDisappear(): void {
    if (this.enterTimer >= 0) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
  }

  private visibleEntries(): ChangelogEntry[] {
    return filterChangelogEntries(this.showDevEntries);
  }

  private resetExpandedToRecent(): void {
    const list: ChangelogEntry[] = this.visibleEntries();
    const initial: string[] = [];
    for (let i = 0; i < Math.min(3, list.length); i++) {
      initial.push(list[i].version);
    }
    this.expandedSet = initial;
  }

  private isExpanded(version: string): boolean {
    return this.expandedSet.indexOf(version) >= 0;
  }

  private allExpanded(): boolean {
    const list: ChangelogEntry[] = this.visibleEntries();
    if (list.length === 0) {
      return false;
    }
    for (let i = 0; i < list.length; i++) {
      if (this.expandedSet.indexOf(list[i].version) < 0) {
        return false;
      }
    }
    return true;
  }

  private toggleVersion(version: string): void {
    Haptics.tap();
    this.getUIContext().animateTo(Motion.moveOpts(this.motionMode), () => {
      const idx: number = this.expandedSet.indexOf(version);
      if (idx >= 0) {
        const next: string[] = this.expandedSet.slice();
        next.splice(idx, 1);
        this.expandedSet = next;
      } else {
        this.expandedSet = [...this.expandedSet, version];
      }
    });
  }

  private toggleAll(): void {
    Haptics.tap();
    const list: ChangelogEntry[] = this.visibleEntries();
    this.getUIContext().animateTo(Motion.moveOpts(this.motionMode), () => {
      if (this.allExpanded()) {
        const recent: string[] = [];
        for (let i = 0; i < Math.min(3, list.length); i++) {
          recent.push(list[i].version);
        }
        this.expandedSet = recent;
      } else {
        const all: string[] = [];
        for (let i = 0; i < list.length; i++) {
          all.push(list[i].version);
        }
        this.expandedSet = all;
      }
    });
  }

  private toggleScope(): void {
    Haptics.tap();
    this.getUIContext().animateTo(Motion.moveOpts(this.motionMode), () => {
      this.showDevEntries = !this.showDevEntries;
      this.resetExpandedToRecent();
    });
  }

  private tagLabel(entry: ChangelogEntry): string {
    if (this.currentVer !== '' && entry.version === this.currentVer) {
      return '当前版本';
    }
    return entry.channel === 'release' ? '正式版' : '开发版';
  }

  private tagInk(entry: ChangelogEntry): string {
    if (this.currentVer !== '' && entry.version === this.currentVer) {
      return Tokens.accent;
    }
    if (entry.channel === 'release') {
      return Tokens.doneInk;
    }
    return Tokens.dim;
  }

  private tagBg(entry: ChangelogEntry): string {
    if (this.currentVer !== '' && entry.version === this.currentVer) {
      return Tokens.accentSoft;
    }
    if (entry.channel === 'release') {
      return Tokens.doneBg;
    }
    return Tokens.surface2;
  }

  private entrySymbol(entry: ChangelogEntry): Resource {
    if (this.currentVer !== '' && entry.version === this.currentVer) {
      return $r('sys.symbol.wand_and_stars');
    }
    if (entry.channel === 'release') {
      return $r('sys.symbol.checkmark_circle_fill');
    }
    return $r('sys.symbol.clock_fill');
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Text(this.showDevEntries ? '开发版全量记录' : '正式版更新汇总')
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim2)
          .letterSpacing(1.2)
          .layoutWeight(1)

        if (this.isDevBuild) {
          Text(this.showDevEntries ? '仅看正式版' : '含开发小版本')
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.dim)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(Tokens.rPill)
            .backgroundColor(Mat.subCardBg(this.hdsOn))
            .border(Mat.subCardBorder(this.hdsOn))
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
            .onClick(() => {
              this.toggleScope();
            })
        }

        Text(this.allExpanded() ? '仅看近期' : '全部展开')
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.accent)
          .padding({ left: 4, right: 4, top: 2, bottom: 2 })
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
          .onClick(() => {
            this.toggleAll();
          })
      }
      .width('100%')
      .padding({ left: 6, right: 4, top: 6, bottom: 8 })
      .alignItems(VerticalAlign.Center)
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('hdr:chg', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomHeaderOpacityAnimByDist(this.wave.distanceOf('hdr:chg', 0), this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        centerX: '0%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomHeaderScaleAnimByDist(this.wave.distanceOf('hdr:chg', 0), this.motionMode)
        : null)

      Column({ space: 10 }) {
        ForEach(this.visibleEntries(), (entry: ChangelogEntry, idx: number) => {
          Column() {
            // 卡片头部：图标 + 版本号 + 通道/当前标签 + 日期 + 折叠箭头
            Row({ space: 8 }) {
              CardIcon({
                symbol: this.entrySymbol(entry),
                entered: this.entered,
                distanceVp: this.wave.distanceOf('ver:' + entry.version, 34 + idx * 82)
              })
              .margin({ right: 2 })

              Text(entry.version)
                .fontSize(15 * this.textScale)
                .fontWeight(FontWeight.Bold)
                .fontFamily('monospace')
                .fontColor(Tokens.fg)

              Text(this.tagLabel(entry))
                .fontSize(10.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.tagInk(entry))
                .backgroundColor(this.tagBg(entry))
                .borderRadius(Tokens.rPill)
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })

              Blank()

              Text(entry.date)
                .fontSize(Tokens.fsCaption)
                .fontFamily('monospace')
                .fontColor(Tokens.dim2)

              SymbolGlyph(this.isExpanded(entry.version) ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
                .fontSize(13)
                .fontColor([Tokens.dim2])
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Text(entry.summary)
              .fontSize(13 * this.textScale)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.isExpanded(entry.version) ? Tokens.fg : Tokens.dim)
              .lineHeight(19 * this.textScale)
              .margin({ top: 6 })
              .width('100%')

            if (this.isExpanded(entry.version)) {
              Divider()
                .color(Tokens.lineSoft)
                .margin({ top: 10, bottom: 9 })

              Column({ space: 7 }) {
                ForEach(entry.items, (line: string, lineIdx: number) => {
                  Row({ space: 8 }) {
                    Circle()
                      .width(5)
                      .height(5)
                      .fill(entry.version === this.currentVer || entry.channel === 'release' ? Tokens.accent : Tokens.dim2)
                      .margin({ top: 7 })

                    Text(line)
                      .fontSize(12.5 * this.textScale)
                      .lineHeight(19.5 * this.textScale)
                      .fontColor(Tokens.dim)
                      .layoutWeight(1)
                      .copyOption(CopyOptions.LocalDevice)
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Top)
                }, (line: string, lineIdx: number) => entry.version + '_' + String(lineIdx))
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 14 })
          .alignItems(HorizontalAlign.Start)
          .backgroundColor(Mat.cardBg(this.hdsOn))
          .border(Mat.cardBorder(this.hdsOn))
          .shadow(Mat.rowShadow(this.hdsOn))
          .borderRadius(Tokens.rRow)
          .clip(true)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.985 })
          .onClick(() => {
            this.toggleVersion(entry.version);
          })
          .onAreaChange((_old: Area, area: Area) => {
            this.wave.record('ver:' + entry.version, area);
          })
          .animation(null)
          .opacity(this.entered ? 1 : 0)
          .animation(this.entered
            ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('ver:' + entry.version, 34 + idx * 82), this.motionMode)
            : null)
          .scale({
            x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
            y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
            centerX: '50%',
            centerY: '50%'
          })
          .animation(this.entered
            ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('ver:' + entry.version, 34 + idx * 82), this.motionMode)
            : null)
        }, (entry: ChangelogEntry) =>
          entry.version + '_' + (this.isExpanded(entry.version) ? '1' : '0') + '_' + (this.showDevEntries ? 'd' : 'r'))
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
