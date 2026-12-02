import { DeskClient, DEFAULT_DESK_BASE } from '../../common/DeskClient';
import { Haptics } from '../../common/Haptics';
import { Mat } from '../../common/Mat';
import { Toast } from '../../common/Toast';
import { Tokens } from '../../common/Tokens';

/**
 * 开发者工单台登录 / 管理半模态卡片：
 * - 普通用户未登录时底部栏保持「会话 | 设置」两栏；
 * - 开发者输入 DESK_PASSWORD 验证通过后，加密保存在系统 Asset Store 并开启底部「工单」栏。
 */
@Component
export struct DeskLoginSheet {
  onClose: () => void = () => {};
  onJumpToDesk: () => void = () => {};

  @StorageLink('deskUnlocked') deskUnlocked: boolean = false;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('bottomInset') bottomInset: number = 20;

  @State private password: string = '';
  @State private baseUrl: string = DEFAULT_DESK_BASE;
  @State private showServerEdit: boolean = false;
  @State private busy: boolean = false;
  @State private errMsg: string = '';

  aboutToAppear(): void {
    this.baseUrl = DeskClient.baseUrl();
  }

  private async doLogin(): Promise<void> {
    const pw: string = this.password.trim();
    if (pw === '') {
      this.errMsg = '请输入管理员密码';
      return;
    }
    this.busy = true;
    this.errMsg = '';
    try {
      await DeskClient.login(pw, this.baseUrl);
      this.password = '';
      Haptics.success();
      Toast.ok('已开启底部「工单」栏');
      this.onClose();
      this.onJumpToDesk();
    } catch (e) {
      Haptics.error();
      this.errMsg = (e as Error).message !== '' ? (e as Error).message : '登录失败，请检查密码或网络';
    } finally {
      this.busy = false;
    }
  }

  private doLogout(): void {
    Haptics.warn();
    DeskClient.logout();
    Toast.info('已退出并隐藏底部「工单」栏');
    this.onClose();
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.lock_shield_fill'))
            .fontSize(20)
            .fontColor([Tokens.accent])
        }
        .width(38)
        .height(38)
        .borderRadius(Tokens.rMd)
        .backgroundColor(Tokens.accentSoft)

        Column({ space: 2 }) {
          Text('开发者工单台')
            .fontSize(Tokens.fsBodyLg + 2)
            .fontWeight(FontWeight.Bold)
            .fontColor(Tokens.fg)
          Text(this.deskUnlocked ? '已连接云端 Feedback Desk' : '验证管理员密码以开启原生工单管理')
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.dim2)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.deskUnlocked) {
        Column({ space: 10 }) {
          Row() {
            Text('工单服务地址')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim)
            Blank()
            Text(DeskClient.baseUrl())
              .fontSize(Tokens.fsFoot)
              .fontFamily('monospace')
              .fontColor(Tokens.fg)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')

          Row() {
            Text('凭据存储')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim)
            Blank()
            Text('鸿蒙 Asset Store 硬件加密')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.ok)
          }
          .width('100%')
        }
        .width('100%')
        .padding(14)
        .borderRadius(Tokens.rRow)
        .backgroundColor(Mat.subCardBg(this.hdsOn))
        .border(Mat.subCardBorder(this.hdsOn))

        Text('立即前往「工单」栏')
          .fontSize(Tokens.fsBodyLg)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.accentInk)
          .textAlign(TextAlign.Center)
          .width('100%')
          .padding({ top: 13, bottom: 13 })
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.accent)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
          .onClick(() => {
            Haptics.tap();
            this.onClose();
            this.onJumpToDesk();
          })

        Text('退出登录并隐藏底部「工单」栏')
          .fontSize(Tokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.err)
          .textAlign(TextAlign.Center)
          .width('100%')
          .padding({ top: 12, bottom: 12 })
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.intrBg)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
          .onClick(() => {
            this.doLogout();
          })
      } else {
        Text('开启后底部栏会多出「工单」页，可直接查看多端反馈、截图与日志，一键派给本机 AGY 自动修复，或直接回复应用内用户。')
          .fontSize(Tokens.fsBody)
          .fontColor(Tokens.dim)
          .lineHeight(20)
          .width('100%')

        Column({ space: 8 }) {
          TextInput({ placeholder: '输入管理员密码（DESK_PASSWORD）', text: this.password })
            .type(InputType.Password)
            .fontSize(Tokens.fsBodyLg)
            .fontColor(Tokens.fg)
            .placeholderColor(Tokens.dim2)
            .backgroundColor(Tokens.surface2)
            .borderRadius(Tokens.rInput)
            .border({ width: 1, color: Tokens.line })
            .height(46)
            .padding({ left: 14, right: 14 })
            .onChange((v: string) => {
              this.password = v;
              if (this.errMsg !== '') {
                this.errMsg = '';
              }
            })
            .onSubmit(() => {
              if (!this.busy) {
                void this.doLogin();
              }
            })

          Row() {
            Text(this.showServerEdit ? '收起服务地址' : '自定义服务地址（默认 desk.juo.de5.net）')
              .fontSize(Tokens.fsCaption)
              .fontColor(Tokens.dim2)
              .onClick(() => {
                Haptics.tap();
                this.showServerEdit = !this.showServerEdit;
              })
          }
          .width('100%')
          .padding({ left: 4 })

          if (this.showServerEdit) {
            TextInput({ placeholder: DEFAULT_DESK_BASE, text: this.baseUrl })
              .fontSize(Tokens.fsBody)
              .fontFamily('monospace')
              .fontColor(Tokens.fg)
              .placeholderColor(Tokens.dim2)
              .backgroundColor(Tokens.surface2)
              .borderRadius(Tokens.rInput)
              .border({ width: 1, color: Tokens.line })
              .height(42)
              .padding({ left: 12, right: 12 })
              .onChange((v: string) => {
                this.baseUrl = v;
              })
          }
        }
        .width('100%')

        if (this.errMsg !== '') {
          Text(this.errMsg)
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.err)
            .width('100%')
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .borderRadius(Tokens.rSm)
            .backgroundColor(Tokens.intrBg)
        }

        Row({ space: 8 }) {
          if (this.busy) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color(Tokens.accentInk)
          }
          Text(this.busy ? '验证中…' : '验证并开启「工单」栏')
            .fontSize(Tokens.fsBodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.accentInk)
        }
        .width('100%')
        .height(46)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .borderRadius(Tokens.rInput)
        .backgroundColor(Tokens.accent)
        .opacity(this.busy ? 0.65 : 1)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
        .onClick(() => {
          if (!this.busy) {
            void this.doLogin();
          }
        })
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: Math.max(20, this.bottomInset + 16) })
  }
}
