import { Haptics } from '../common/Haptics';
import { MAX_MACHINE_NAME_LEN, sanitizeMachineName } from '../common/Machines';
import { Mat } from '../common/Mat';
import { Tokens } from '../common/Tokens';

/** 统一构造自定义设备名称半模态配置（ConnectPanel 与 SessionList 共享，防键盘遮挡）。 */
export function machineRenameSheetOpts(hdsOn: boolean, onDisappear: () => void): SheetOptions {
  const opts: SheetOptions = Mat.sheetOpts(hdsOn, SheetSize.FIT_CONTENT, onDisappear, false, true);
  opts.keyboardAvoidMode = SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE;
  return opts;
}

/**
 * 自定义设备名称半模态卡片（供「设置 -> 连接与设备」与首页「切换电脑」共用）：
 * - 顶部操作栏（关闭 / 标题 / 保存）与内联「恢复默认」均位于输入框上方，配合 FIT_CONTENT +
 *   TRANSLATE_AND_RESIZE 确保软键盘弹起时保存与恢复默认始终一键可达；
 * - 展示原始设备名与地址便于多台设备对照区分；
 * - 支持一键清空、字符计数、回车提交以及恢复默认名称；
 * - 完整适配沉浸光感 / 经典实色双皮肤与深浅色模式。
 */
@Component
export struct MachineRenameSheet {
  @Prop @Watch('onSeedChange') machineId: string = '';
  @Prop @Watch('onSeedChange') initialName: string = '';
  @Prop @Watch('onSeedChange') openSeq: number = 0;
  @Prop defaultName: string = '';
  @Prop primaryAddr: string = '';
  @Prop isCustom: boolean = false;
  onCancel: () => void = () => {};
  onConfirm: (nextName: string) => void = () => {};
  onResetDefault: () => void = () => {};

  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;

  @State private draft: string = '';
  @State private errText: string = '';

  aboutToAppear(): void {
    this.draft = this.initialName;
    this.errText = '';
  }

  private onSeedChange(): void {
    this.draft = this.initialName;
    this.errText = '';
  }

  private contextLine(): string {
    const defName: string = this.defaultName.trim();
    const addr: string = this.primaryAddr.trim();
    if (defName !== '' && addr !== '' && defName !== addr && addr.indexOf(defName) < 0) {
      return '原始设备：' + defName + ' · ' + addr;
    }
    if (addr !== '') {
      return '设备地址：' + addr;
    }
    if (defName !== '') {
      return '原始设备：' + defName;
    }
    return '';
  }

  private canResetDefault(): boolean {
    const defName: string = this.defaultName.trim();
    return this.isCustom && defName !== '';
  }

  private submit(): void {
    const clean: string = sanitizeMachineName(this.draft);
    if (clean === '') {
      this.errText = '设备名称不能为空。';
      Haptics.error();
      return;
    }
    this.errText = '';
    Haptics.confirm();
    this.onConfirm(clean);
  }

  build() {
    Column() {
      // 顶部栏采用「关闭 + 标题 + 保存」布局：软键盘弹起时保存与取消始终稳居输入框上方不被遮挡
      Row({ space: 10 }) {
        Stack({ alignContent: Alignment.Center }) {
          Image($r('app.media.ic_close'))
            .width(13)
            .height(13)
            .fillColor(Tokens.dim)
            .objectFit(ImageFit.Contain)
        }
        .id('machine_rename_close')
        .width(34)
        .height(34)
        .borderRadius(Tokens.rPill)
        .backgroundColor(Mat.subCardBg(this.hdsOn))
        .border(Mat.subCardBorder(this.hdsOn))
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
        .accessibilityText('关闭')
        .onClick(() => {
          Haptics.soft();
          this.onCancel();
        })

        Text('自定义设备名称')
          .fontSize(Tokens.fsTitle)
          .fontWeight(FontWeight.Bold)
          .fontColor(Tokens.fg)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        Text('保存')
          .id('machine_rename_save')
          .fontSize(Tokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor(sanitizeMachineName(this.draft) === '' ? Tokens.dim2 : Tokens.accentInk)
          .height(34)
          .padding({ left: 16, right: 16 })
          .textAlign(TextAlign.Center)
          .borderRadius(Tokens.rPill)
          .backgroundColor(sanitizeMachineName(this.draft) === '' ? Tokens.surface2 : Tokens.accent)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
          .onClick(() => {
            this.submit();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.contextLine() !== '' || this.canResetDefault()) {
        Row({ space: 8 }) {
          if (this.contextLine() !== '') {
            Text(this.contextLine())
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim2)
              .maxLines(1)
              .wordBreak(WordBreak.BREAK_ALL)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          } else {
            Blank()
          }
          if (this.canResetDefault()) {
            Text('恢复默认')
              .id('machine_rename_reset')
              .fontSize(Tokens.fsCaption)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.accent)
              .backgroundColor(Tokens.accentSoft)
              .borderRadius(Tokens.rPill)
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .flexShrink(0)
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
              .accessibilityText('恢复默认名称')
              .onClick(() => {
                Haptics.tap();
                this.onResetDefault();
              })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 10 })
      }

      TextInput({ text: this.draft, placeholder: '例如：公司主力机、家里 MacBook' })
        .id('machine_rename_input')
        .height(46)
        .fontSize(Tokens.fsBody)
        .fontColor(Tokens.fg)
        .placeholderColor(Tokens.dim2)
        .maxLength(MAX_MACHINE_NAME_LEN)
        .enterKeyType(EnterKeyType.Done)
        .cancelButton({ style: CancelButtonStyle.INPUT })
        .borderRadius(Tokens.rInput)
        .backgroundColor(Mat.subCardBg(this.hdsOn))
        .border(Mat.subCardBorder(this.hdsOn))
        .margin({ top: 12 })
        .onChange((v: string) => {
          this.draft = v;
          if (this.errText !== '') {
            this.errText = '';
          }
        })
        .onSubmit(() => {
          this.submit();
        })

      Row() {
        Text(this.canResetDefault()
          ? ('默认名称：' + this.defaultName.trim())
          : '自定义名称仅保存在本机，多台设备切换时更易区分')
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim2)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .padding({ right: 8 })
        Text(String(sanitizeMachineName(this.draft).length) + '/' + String(MAX_MACHINE_NAME_LEN))
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim2)
          .flexShrink(0)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 8 })

      if (this.errText !== '') {
        Text(this.errText)
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.err)
          .lineHeight(18)
          .width('100%')
          .padding(10)
          .margin({ top: 8 })
          .backgroundColor(Tokens.intrBg)
          .borderRadius(Tokens.rSm)
      }
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 16, bottom: this.bottomInset + 20 })
    .alignItems(HorizontalAlign.Start)
  }
}
