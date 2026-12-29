import { AppIcon, ICON_LIGHT } from '../common/AppIcon';
import { Tokens } from '../common/Tokens';

/**
 * 「正在回复」的低功耗三态高亮圆点气泡：
 * - 父级仅在 running === true 时按 280ms 节拍推进 active（0/1/2），停止生成后立即清零定时器；
 * - 故意采用硬切三态高亮（不挂连续弹簧属性动画），避免 Render Service 将其判定为持续高帧动画
 *   而把 LTPO 屏幕档位从 60Hz 拉升至 72Hz/90Hz。
 */
@Component
export struct TypingBubble {
  /** 当前主相位的点下标（0/1/2），由父级在运行态推进。 */
  @Prop active: number = 0;
  /** 可选实时状态文案（如「正在思考…」「正在执行 read_file」）。 */
  @Prop statusText: string = '';
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('appIconStyle') appIconStyle: string = ICON_LIGHT;

  private dotOpacity(i: number): number {
    if (this.active === i) {
      return 1.0;
    }
    if ((this.active + 2) % 3 === i) {
      return 0.56;
    }
    return 0.24;
  }

  private dotScale(i: number): number {
    if (this.active === i) {
      return 1.22;
    }
    if ((this.active + 2) % 3 === i) {
      return 1.02;
    }
    return 0.86;
  }

  private dotOffsetY(i: number): number {
    return this.active === i ? -2.5 : 0;
  }

  @Builder
  private phaseDot(i: number) {
    Circle()
      .width(6)
      .height(6)
      .fill(Tokens.accent)
      .opacity(this.dotOpacity(i))
      .scale({ x: this.dotScale(i), y: this.dotScale(i) })
      .translate({ y: this.dotOffsetY(i) })
  }

  build() {
    Column() {
      Row() {
        Image(AppIcon.res(this.appIconStyle))
          .width(20)
          .height(20)
          .borderRadius(Tokens.rXs)
          .border({ width: 0.5, color: Tokens.line })
          .objectFit(ImageFit.Cover)
      }
      .width('100%')
      .margin({ bottom: 6 })

      Row({ space: 6 }) {
        this.phaseDot(0)
        this.phaseDot(1)
        this.phaseDot(2)
        if (this.statusText !== '') {
          Text(this.statusText)
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.dim)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 240 })
            .margin({ left: 4 })
        }
      }
      .alignItems(VerticalAlign.Center)
      .padding({ left: 16, right: 16, top: 13, bottom: 13 })
      .backgroundColor(Tokens.surface)
      .borderRadius(Tokens.rCard)
      .border({
        width: 1,
        color: Tokens.lineSoft
      })
      .clip(true)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 20 })
  }
}
