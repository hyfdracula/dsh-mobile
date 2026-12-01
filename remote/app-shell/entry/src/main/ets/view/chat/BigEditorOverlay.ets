import { Haptics } from '../../common/Haptics';
import { Mat } from '../../common/Mat';
import { Motion } from '../../common/Motion';
import { Tokens } from '../../common/Tokens';

/**
 * 悬浮液态玻璃长文编辑卡（用于编辑待发送队列中的消息）：
 * - 半透明遮罩 + 居中限宽液态玻璃浮卡，不触发顶部标题栏显隐跳动；
 * - 顶部拖拽条支持跟手下滑收起，自动聚焦 TextArea 并实时展示字数与行数；
 * - 全程使用 Motion.std 贝塞尔曲线与键盘底距联动。
 */
@Component
export struct BigEditorOverlay {
  @Prop isQueueEdit: boolean = false;
  @Prop text: string = '';
  @Prop canSendAttach: boolean = false;
  @Prop kbH: number = 0;
  onTextChange: (v: string) => void = () => {};
  onSend: () => void = () => {};
  onSaveQueue: () => void = () => {};
  onClose: () => void = () => {};

  @State private dragY: number = 0;
  @StorageLink('topInset') topInset: number = 40;
  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;

  private statsText(): string {
    if (this.text.length === 0) {
      return '回车换行';
    }
    const lines: number = this.text.split('\n').length;
    return String(this.text.length) + ' 字 · ' + String(lines) + ' 行';
  }

  private editorHeight(): number {
    return this.kbH > 0 ? 200 : 280;
  }

  private canSubmit(): boolean {
    if (this.isQueueEdit) {
      return this.text.trim() !== '';
    }
    return this.text.trim() !== '' || this.canSendAttach;
  }

  private closeNow(): void {
    Haptics.soft();
    this.onClose();
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // 柔和暗化遮罩：轻点卡片外区域平滑收起
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor(this.themeDark ? '#78000000' : '#3A000000')
        .transition(TransitionEffect.OPACITY.animation({ duration: Motion.move, curve: Motion.std }))
        .onClick(() => {
          this.closeNow();
        })

      Column() {
        Column() {
          // 顶部拖拽条 + 标题与字数统计
          Column() {
            Row()
              .width(36)
              .height(4)
              .borderRadius(Tokens.rPill)
              .backgroundColor(Tokens.line)
              .margin({ top: 8, bottom: 6 })

            Row({ space: 8 }) {
              Text(this.isQueueEdit ? '编辑待发送' : '长文编辑')
                .fontSize(Tokens.fsBody)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.fg)

              Text(this.statsText())
                .fontSize(Tokens.fsCaption)
                .fontFamily('monospace')
                .fontColor(Tokens.dim2)
                .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                .borderRadius(Tokens.rPill)
                .backgroundColor(Mat.subCardBg(this.hdsOn))

              Blank()

              Stack({ alignContent: Alignment.Center }) {
                SymbolGlyph($r('sys.symbol.xmark'))
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor([Tokens.dim])
              }
              .width(30)
              .height(30)
              .borderRadius(Tokens.rPill)
              .backgroundColor(Mat.subCardBg(this.hdsOn))
              .border(Mat.subCardBorder(this.hdsOn))
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
              .accessibilityText('关闭编辑')
              .onClick(() => {
                this.closeNow();
              })
            }
            .width('100%')
            .padding({ left: 14, right: 12, bottom: 8 })
            .alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)
          .gesture(
            PanGesture({ direction: PanDirection.Vertical, distance: 4 })
              .onActionUpdate((e: GestureEvent) => {
                if (e.offsetY > 0) {
                  this.dragY = Math.min(180, e.offsetY);
                } else {
                  this.dragY = 0;
                }
              })
              .onActionEnd((e: GestureEvent) => {
                if (e.offsetY > 52 || e.velocityY > 450) {
                  this.dragY = 0;
                  this.closeNow();
                } else {
                  try {
                    this.getUIContext().animateTo({ duration: Motion.move, curve: Motion.std }, () => {
                      this.dragY = 0;
                    });
                  } catch (_err) {
                    this.dragY = 0;
                  }
                }
              })
          )

          Row()
            .width('100%')
            .height(0.5)
            .backgroundColor(Tokens.lineSoft)

          TextArea({ text: this.text, placeholder: '编辑要发送的内容，回车换行…' })
            .id('big_editor_ta')
            .placeholderColor(Tokens.dim2)
            .fontColor(Tokens.fg)
            .fontSize(Tokens.fsBodyLg)
            .lineHeight(23)
            .width('100%')
            .height(this.editorHeight())
            .backgroundColor(Color.Transparent)
            .padding({ left: 14, right: 14, top: 10, bottom: 10 })
            .barState(BarState.Auto)
            .enterKeyType(EnterKeyType.NEW_LINE)
            .onAppear(() => {
              setTimeout(() => {
                try {
                  this.getUIContext().getFocusController().requestFocus('big_editor_ta');
                } catch (_err) {}
              }, 80);
            })
            .onChange((v: string) => {
              this.onTextChange(v);
            })

          Row()
            .width('100%')
            .height(0.5)
            .backgroundColor(Tokens.lineSoft)

          Row({ space: 10 }) {
            Blank()

            Text('取消')
              .fontSize(Tokens.fsBody)
              .fontColor(Tokens.dim)
              .padding({ left: 16, right: 16, top: 8, bottom: 8 })
              .backgroundColor(Mat.subCardBg(this.hdsOn))
              .border(Mat.subCardBorder(this.hdsOn))
              .borderRadius(Tokens.rPill)
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
              .onClick(() => {
                this.closeNow();
              })

            Text(this.isQueueEdit ? '保存' : '发送')
              .fontSize(Tokens.fsBody)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.canSubmit() ? Tokens.accentInk : Tokens.dim)
              .padding({ left: 20, right: 20, top: 8, bottom: 8 })
              .backgroundColor(this.canSubmit() ? Tokens.accent : Tokens.surface3)
              .borderRadius(Tokens.rPill)
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
              .onClick(() => {
                if (!this.canSubmit()) {
                  return;
                }
                Haptics.confirm();
                if (this.isQueueEdit) {
                  this.onSaveQueue();
                } else {
                  this.onSend();
                }
              })
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 10, bottom: 10 })
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .constraintSize({ maxWidth: 760 })
        .backgroundColor(this.hdsOn ? Color.Transparent : Tokens.surface)
        .backgroundEffect(Mat.composerGlassEffect(this.hdsOn, true))
        .borderRadius(Tokens.rCard)
        .border(Mat.glassRimBorder(this.hdsOn))
        .shadow(Mat.glassFloatShadow(this.hdsOn))
        .clip(true)
        .translate({ y: this.dragY })
        .transition(
          TransitionEffect.OPACITY.animation({ duration: Motion.move, curve: Motion.std })
            .combine(TransitionEffect.translate({ y: 42 }).animation({ duration: Motion.emph, curve: Motion.std }))
        )
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
      .padding({
        left: 16,
        right: 16,
        top: this.topInset + 72,
        bottom: this.kbH > 0 ? this.kbH + 12 : this.bottomInset + 16
      })
    }
    .width('100%')
    .height('100%')
  }
}
