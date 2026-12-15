import { CardIcon } from '../../common/CardIcon';
import { copyText } from '../../common/Clipboard';
import {
  isDevReply,
  sizeText,
  statusText,
  Ticket,
  TicketFile,
  TicketReply,
  ticketText,
  timeText
} from '../../common/Feedback';
import { Haptics } from '../../common/Haptics';
import { Mat } from '../../common/Mat';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../../common/Motion';
import { Tokens } from '../../common/Tokens';
import { EmptyState } from '../../common/Widgets';
import { ticketStatusBg, ticketStatusInk } from './FeedbackTypes';

/**
 * 工单详情视图：展示工单全文、环境信息、附件清单与开发者回复记录（统一纯蓝图标与空间距离逐卡绽放）。
 */
@Component
export struct FeedbackDetailView {
  @Prop cur: Ticket | null = null;
  @Prop note: string = '';
  @Prop err: string = '';
  @Prop busy: boolean = false;
  onRefresh: (id: string) => void = () => {};
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;

  @State private entered: boolean = true;
  private enterTimer: number = -1;
  private wave: BloomWaveTracker = new BloomWaveTracker();

  aboutToAppear(): void {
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

  build() {
    Column() {
      if (this.note !== '') {
        Row() {
          Text('√ ' + this.note)
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.ok)
            .lineHeight(18)
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .margin({ bottom: 12 })
        .backgroundColor(Tokens.doneBg)
        .borderRadius(Tokens.rMd)
      }

      if (this.err !== '') {
        Text(this.err)
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.err)
          .lineHeight(18)
          .width('100%')
          .padding(12)
          .margin({ bottom: 12 })
          .backgroundColor(Tokens.intrBg)
          .border({ width: 1, color: Tokens.err })
          .borderRadius(Tokens.rMd)
      }

      if (this.cur !== null) {
        Column() {
          Row() {
            CardIcon({
              symbol: $r('sys.symbol.doc_text_fill'),
              entered: this.entered,
              distanceVp: this.wave.distanceOf('det:main', 0)
            })
            .margin({ right: 12 })

            Text(this.cur.id)
              .fontSize(Tokens.fsCaption)
              .fontFamily('monospace')
              .fontColor(Tokens.dim2)
            Blank()
            Text(statusText(this.cur.status))
              .fontSize(Tokens.fsCaption)
              .fontWeight(FontWeight.Medium)
              .fontColor(ticketStatusInk(this.cur.status))
              .backgroundColor(ticketStatusBg(this.cur.status))
              .borderRadius(Tokens.rPill)
              .padding({ left: 8, right: 8, top: 2, bottom: 2 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Text(this.cur.title)
            .fontSize(Tokens.fsBodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.fg)
            .width('100%')
            .margin({ top: 10 })

          if (this.cur.body.trim() !== this.cur.title.trim()) {
            Text(this.cur.body)
              .fontSize(Tokens.fsBody)
              .lineHeight(20)
              .fontColor(Tokens.fg)
              .width('100%')
              .margin({ top: 10 })
              .copyOption(CopyOptions.LocalDevice)
          }

          Text('运行环境：' + (this.cur.env !== '' ? this.cur.env : '未采集'))
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
            .lineHeight(16)
            .width('100%')
            .margin({ top: 12 })

          Text('提交时间：' + timeText(this.cur.created_at))
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
            .width('100%')
            .margin({ top: 3 })

          if (this.cur.files !== undefined && this.cur.files.length > 0) {
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.cur.files, (f: TicketFile, idx: number) => {
                Text(f.name + ' · ' + sizeText(f.size))
                  .fontSize(Tokens.fsCaption)
                  .fontColor(Tokens.dim)
                  .backgroundColor(Tokens.surface2)
                  .borderRadius(Tokens.rSm)
                  .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                  .margin({ right: 6, top: 8 })
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }, (f: TicketFile, idx: number) => String(idx) + '-' + f.name)
            }
            .width('100%')
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 16, right: 16, top: 14, bottom: 14 })
        .borderRadius(Tokens.rRow)
        .backgroundColor(Mat.cardBg(this.hdsOn))
        .border(Mat.cardBorder(this.hdsOn))
        .shadow(Mat.rowShadow(this.hdsOn))
        .clip(true)
        .onAreaChange((_old: Area, area: Area) => {
          this.wave.record('det:main', area);
        })
        .animation(null)
        .opacity(this.entered ? 1 : 0)
        .animation(this.entered
          ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('det:main', 0), this.motionMode)
          : null)
        .scale({
          x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          centerX: '50%',
          centerY: '50%'
        })
        .animation(this.entered
          ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('det:main', 0), this.motionMode)
          : null)

        Text('处理记录')
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim2)
          .letterSpacing(1.4)
          .width('100%')
          .margin({ left: 6, top: 18, bottom: 8 })
          .onAreaChange((_old: Area, area: Area) => {
            this.wave.record('det:hdr', area);
          })
          .animation(null)
          .opacity(this.entered ? 1 : 0)
          .animation(this.entered
            ? Motion.bloomHeaderOpacityAnimByDist(this.wave.distanceOf('det:hdr', 190), this.motionMode)
            : null)
          .scale({
            x: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
            y: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
            centerX: '0%',
            centerY: '50%'
          })
          .animation(this.entered
            ? Motion.bloomHeaderScaleAnimByDist(this.wave.distanceOf('det:hdr', 190), this.motionMode)
            : null)

        if (this.cur.replies === undefined || this.cur.replies.length === 0) {
          Row({ space: 12 }) {
            CardIcon({
              symbol: $r('sys.symbol.clock_fill'),
              entered: this.entered,
              distanceVp: this.wave.distanceOf('det:empty', 240)
            })
            Text('暂时还没有新回复，有进展时会在此更新。')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim2)
              .layoutWeight(1)
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 14 })
          .alignItems(VerticalAlign.Center)
          .borderRadius(Tokens.rRow)
          .backgroundColor(Mat.cardBg(this.hdsOn))
          .border(Mat.cardBorder(this.hdsOn))
          .shadow(Mat.rowShadow(this.hdsOn))
          .clip(true)
          .onAreaChange((_old: Area, area: Area) => {
            this.wave.record('det:empty', area);
          })
          .animation(null)
          .opacity(this.entered ? 1 : 0)
          .animation(this.entered
            ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('det:empty', 240), this.motionMode)
            : null)
          .scale({
            x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
            y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
            centerX: '50%',
            centerY: '50%'
          })
          .animation(this.entered
            ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('det:empty', 240), this.motionMode)
            : null)
        } else {
          ForEach(this.cur.replies, (r: TicketReply, i: number) => {
            Column() {
              Row() {
                CardIcon({
                  symbol: isDevReply(r) ? $r('sys.symbol.wand_and_stars') : $r('sys.symbol.person_2_fill'),
                  entered: this.entered,
                  distanceVp: this.wave.distanceOf('det:r:' + String(i), 240 + i * 90)
                })
                .margin({ right: 12 })

                Text(isDevReply(r) ? '开发者' : '用户')
                  .fontSize(Tokens.fsCaption)
                  .fontColor(isDevReply(r) ? Tokens.accentInk : Tokens.dim)
                  .backgroundColor(isDevReply(r) ? Tokens.accent : Tokens.surface3)
                  .borderRadius(Tokens.rPill)
                  .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                Text(timeText(r.at))
                  .fontSize(Tokens.fsCaption)
                  .fontColor(Tokens.dim2)
                  .margin({ left: 8 })
                Blank()
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              Text(r.text)
                .fontSize(Tokens.fsBody)
                .lineHeight(20)
                .fontColor(Tokens.fg)
                .width('100%')
                .margin({ top: 8 })
                .copyOption(CopyOptions.LocalDevice)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 16, right: 16, top: 13, bottom: 13 })
            .margin({ bottom: 9 })
            .borderRadius(Tokens.rRow)
            .backgroundColor(Mat.cardBg(this.hdsOn))
            .border(Mat.cardBorder(this.hdsOn))
            .shadow(Mat.rowShadow(this.hdsOn))
            .clip(true)
            .onAreaChange((_old: Area, area: Area) => {
              this.wave.record('det:r:' + String(i), area);
            })
            .animation(null)
            .opacity(this.entered ? 1 : 0)
            .animation(this.entered
              ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('det:r:' + String(i), 240 + i * 90), this.motionMode)
              : null)
            .scale({
              x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
              y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
              centerX: '50%',
              centerY: '50%'
            })
            .animation(this.entered
              ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('det:r:' + String(i), 240 + i * 90), this.motionMode)
              : null)
          }, (r: TicketReply, i: number) => String(r.at) + '-' + String(i))
        }

        Row() {
          Text('复制工单')
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .textAlign(TextAlign.Center)
            .layoutWeight(1)
            .height(44)
            .borderRadius(Tokens.rPill)
            .backgroundColor(Tokens.surface2)
            .margin({ right: 8 })
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
            .onClick(() => {
              if (this.cur !== null) {
                void copyText(ticketText(this.cur), '工单已复制');
              }
            })
          Row({ space: 6 }) {
            if (this.busy) {
              LoadingProgress()
                .width(14)
                .height(14)
                .color(Tokens.dim)
            }
            Text(this.busy ? '刷新中…' : '刷新状态')
              .fontSize(Tokens.fsBody)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.busy ? Tokens.dim : Tokens.accentInk)
          }
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .layoutWeight(1)
          .height(44)
          .borderRadius(Tokens.rPill)
          .backgroundColor(this.busy ? Tokens.surface3 : Tokens.accentStrong)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
          .onClick(() => {
            if (!this.busy && this.cur !== null) {
              Haptics.tap();
              this.onRefresh(this.cur.id);
            }
          })
        }
        .width('100%')
        .margin({ top: 16 })
        .onAreaChange((_old: Area, area: Area) => {
          this.wave.record('det:acts', area);
        })
        .animation(null)
        .opacity(this.entered ? 1 : 0)
        .animation(this.entered
          ? Motion.bloomOpacityAnimByDist(
            this.wave.distanceOf('det:acts', 340 + (this.cur.replies !== undefined ? this.cur.replies.length * 90 : 0)),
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
            this.wave.distanceOf('det:acts', 340 + (this.cur.replies !== undefined ? this.cur.replies.length * 90 : 0)),
            this.motionMode)
          : null)
      } else {
        EmptyState({
          useSymbol: true,
          symbol: $r('sys.symbol.doc_text_fill'),
          title: '未找到该工单',
          hint: '请返回列表重新选择'
        })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
