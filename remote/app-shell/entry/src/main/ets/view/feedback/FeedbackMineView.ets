import { CardIcon } from '../../common/CardIcon';
import { Ticket, statusText, timeText } from '../../common/Feedback';
import { Haptics } from '../../common/Haptics';
import { Mat } from '../../common/Mat';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../../common/Motion';
import { Tokens } from '../../common/Tokens';
import { EmptyState, InlineLoadingPill, PageLoadingState } from '../../common/Widgets';
import { feedbackKindName, ticketStatusBg, ticketStatusInk } from './FeedbackTypes';

/**
 * 「我的反馈」工单列表视图：区分加载中、空态与工单卡片列表（统一材质、纯蓝图标与空间距离逐卡绽放）。
 */
@Component
export struct FeedbackMineView {
  @Prop @Watch('onDataChange') rows: Ticket[] = [];
  @Prop @Watch('onDataChange') loaded: boolean = false;
  @Prop busy: boolean = false;
  @Prop err: string = '';
  onGoSubmit: () => void = () => {};
  onOpenTicket: (id: string) => void = () => {};
  onRetry: () => void = () => {};
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;

  @State private listEntered: boolean = true;
  @State private listBaseDelay: number = Motion.BLOOM_SUB_BASE_DELAY;
  private appearAt: number = 0;
  private enterTimer: number = -1;
  private hasBloomed: boolean = false;
  private wave: BloomWaveTracker = new BloomWaveTracker();

  aboutToAppear(): void {
    this.appearAt = Date.now();
    if (!Motion.isFlagship(this.motionMode) || Motion.isEnterSuppressed()) {
      this.listEntered = true;
      this.hasBloomed = true;
      return;
    }
    this.listEntered = false;
    if (this.loaded) {
      this.triggerListBloomIfNeeded();
    }
  }

  aboutToDisappear(): void {
    if (this.enterTimer >= 0) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
  }

  private onDataChange(): void {
    if (this.loaded) {
      this.triggerListBloomIfNeeded();
    }
  }

  private triggerListBloomIfNeeded(): void {
    if (this.hasBloomed) {
      return;
    }
    this.hasBloomed = true;
    if (!Motion.isFlagship(this.motionMode) || Motion.isEnterSuppressed()) {
      this.listEntered = true;
      return;
    }
    const elapsed: number = Date.now() - this.appearAt;
    const remain: number = Motion.BLOOM_SUB_BASE_DELAY - elapsed;
    this.listBaseDelay = remain > 16 ? remain : 16;
    this.wave.reset();
    if (this.enterTimer >= 0) {
      clearTimeout(this.enterTimer);
    }
    this.enterTimer = setTimeout(() => {
      this.enterTimer = -1;
      this.listEntered = true;
    }, 24);
  }

  private kindSymbol(kind: string): Resource {
    if (kind === 'bug') {
      return $r('sys.symbol.exclamationmark_circle_fill');
    }
    if (kind === 'feature') {
      return $r('sys.symbol.lightbulb');
    }
    if (kind === 'ux') {
      return $r('sys.symbol.wand_and_stars');
    }
    return $r('sys.symbol.ellipsis_message_fill');
  }

  private replySuffix(t: Ticket): string {
    if (t.replies !== undefined && t.replies.length > 0) {
      return ' · ' + String(t.replies.length) + ' 条回复';
    }
    return '';
  }

  build() {
    Column() {
      if (this.err !== '') {
        Row() {
          Text(this.err)
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.err)
            .lineHeight(18)
            .maxLines(4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text('重试')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.accent)
            .backgroundColor(Tokens.accentSoft)
            .borderRadius(Tokens.rPill)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .margin({ left: 8 })
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
            .onClick(() => {
              Haptics.tap();
              this.onRetry();
            })
        }
        .width('100%')
        .padding(12)
        .margin({ bottom: 12 })
        .backgroundColor(Tokens.intrBg)
        .border({ width: 1, color: Tokens.err })
        .borderRadius(Tokens.rMd)
        .alignItems(VerticalAlign.Center)
      }

      if (!this.loaded && this.busy) {
        PageLoadingState({
          label: '正在读取工单列表…',
          fillHeight: false
        })
      } else if (this.rows.length === 0) {
        EmptyState({
          useSymbol: true,
          symbol: $r('sys.symbol.ellipsis_message_fill'),
          title: '还没有提交过反馈',
          hint: '遇到连接异常、界面细节问题或新功能建议，欢迎随时提交',
          action: '去提交反馈',
          onAction: () => {
            this.onGoSubmit();
          }
        })
      } else {
        if (this.busy) {
          Row() {
            InlineLoadingPill({ label: '正在刷新工单列表…' })
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .margin({ bottom: 10 })
        }
        ForEach(this.rows, (t: Ticket, idx: number) => {
          Row({ space: 12 }) {
            CardIcon({
              symbol: this.kindSymbol(t.kind),
              entered: this.listEntered,
              distanceVp: this.wave.distanceOf('fb:t:' + t.id, idx * 96),
              baseDelay: this.listBaseDelay
            })

            Column() {
              Row() {
                Text(t.id)
                  .fontSize(Tokens.fsCaption)
                  .fontFamily('monospace')
                  .fontColor(Tokens.dim2)
                Blank()
                Text(statusText(t.status))
                  .fontSize(Tokens.fsCaption)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(ticketStatusInk(t.status))
                  .backgroundColor(ticketStatusBg(t.status))
                  .borderRadius(Tokens.rPill)
                  .padding({ left: 8, right: 8, top: 2, bottom: 2 })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              Text(t.title)
                .fontSize(Tokens.fsBodyLg)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.fg)
                .width('100%')
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ top: 5 })

              Text(feedbackKindName(t.kind) + ' · ' + timeText(t.created_at) + this.replySuffix(t))
                .fontSize(Tokens.fsCaption)
                .fontColor(Tokens.dim2)
                .width('100%')
                .margin({ top: 5 })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .padding({ left: 16, right: 14, top: 13, bottom: 13 })
          .margin({ bottom: 9 })
          .borderRadius(Tokens.rRow)
          .backgroundColor(Mat.cardBg(this.hdsOn))
          .border(Mat.cardBorder(this.hdsOn))
          .shadow(Mat.rowShadow(this.hdsOn))
          .clip(true)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
          .onAreaChange((_old: Area, area: Area) => {
            this.wave.record('fb:t:' + t.id, area);
          })
          .animation(null)
          .opacity(this.listEntered ? 1 : 0)
          .animation(this.listEntered
            ? Motion.bloomOpacityAnimByDist(
              this.wave.distanceOf('fb:t:' + t.id, idx * 96),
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
              this.wave.distanceOf('fb:t:' + t.id, idx * 96),
              this.motionMode,
              this.listBaseDelay)
            : null)
          .onClick(() => {
            Haptics.tap();
            this.onOpenTicket(t.id);
          })
        }, (t: Ticket) => t.id + ':' + t.status + ':' + String(t.updated_at))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
