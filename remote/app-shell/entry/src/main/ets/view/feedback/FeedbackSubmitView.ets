import { Api } from '../../common/Api';
import { CardIcon } from '../../common/CardIcon';
import { copyText } from '../../common/Clipboard';
import { envLine, setNotifyPref } from '../../common/Feedback';
import { Haptics } from '../../common/Haptics';
import { LinkLog } from '../../common/LinkLog';
import { Mat } from '../../common/Mat';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../../common/Motion';
import { Net } from '../../common/Net';
import { PickerOption, PopupPicker } from '../../common/PopupPicker';
import { Tokens } from '../../common/Tokens';
import { RowSwitch } from '../../common/Widgets';
import { PendingAttachment } from './FeedbackTypes';

const KIND_PICKER_OPTIONS: PickerOption[] = [
  { id: 'bug', label: '问题反馈', sub: '异常报错、崩溃或功能失效' },
  { id: 'feature', label: '功能建议', sub: '希望新增的能力或体验改进' },
  { id: 'ux', label: '体验问题', sub: '界面布局、动效或交互细节' },
  { id: 'other', label: '其他', sub: '使用咨询与其他说明' }
];

/**
 * 提交反馈表单视图：
 * 分类下拉选择（PopupPicker）、描述输入、附件管理、运行环境与运行诊断日志一键复制、进度通知与联系方式。
 */
@Component
export struct FeedbackSubmitView {
  @Link kind: string;
  @Link text: string;
  @Link contact: string;
  @Link notifyOn: boolean;
  @Link autoAttachLog: boolean;
  @Prop pend: PendingAttachment[] = [];
  @Prop busy: boolean = false;
  @Prop err: string = '';

  onAddShot: () => void = () => {};
  onAddLog: () => void = () => {};
  onAddVideo: () => void = () => {};
  onDropPending: (idx: number) => void = () => {};
  onBottomFieldFocus: () => void = () => {};
  onSubmit: () => void = () => {};

  @State private logCount: number = 0;
  @State private entered: boolean = true;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;
  private enterTimer: number = -1;
  private wave: BloomWaveTracker = new BloomWaveTracker();

  aboutToAppear(): void {
    this.logCount = LinkLog.count();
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

  private countOf(targetKind: string): number {
    let n: number = 0;
    for (let i = 0; i < this.pend.length; i++) {
      if (this.pend[i].spec.kind === targetKind) {
        n++;
      }
    }
    return n;
  }

  private copyDiagnostics(): void {
    const parts: string[] = [];
    parts.push(envLine());
    parts.push('网络：' + (Net.isOnline() ? '在线' : '离线'));
    const errs: string[] = Api.recentErrors();
    if (errs.length === 0) {
      parts.push('最近错误：无');
    } else {
      parts.push('最近错误：');
      for (let i = 0; i < errs.length; i++) {
        parts.push('  ' + errs[i]);
      }
    }
    const logs: string[] = LinkLog.recent(16);
    if (logs.length > 0) {
      parts.push('最近运行记录：');
      for (let i = 0; i < logs.length; i++) {
        parts.push('  ' + logs[i]);
      }
    }
    void copyText(parts.join('\n'), '运行诊断信息已复制');
  }

  @Builder
  attachBtn(label: string, kindKey: string, act: () => void) {
    Row() {
      Text('+')
        .fontSize(Tokens.fsBody)
        .fontColor(Tokens.accent)
      Text(label)
        .fontSize(Tokens.fsFoot)
        .fontColor(Tokens.fg)
        .margin({ left: 4 })
      if (this.countOf(kindKey) > 0) {
        Text(String(this.countOf(kindKey)))
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.accentInk)
          .backgroundColor(Tokens.accent)
          .borderRadius(Tokens.rPill)
          .padding({ left: 6, right: 6, top: 1, bottom: 1 })
          .margin({ left: 5 })
      }
    }
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .margin({ right: 8, bottom: 6 })
    .borderRadius(Tokens.rPill)
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn))
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.95 })
    .onClick(() => {
      Haptics.tap();
      act();
    })
  }

  build() {
    Column() {
      Row() {
        CardIcon({
          symbol: $r('sys.symbol.list_bullet'),
          entered: this.entered,
          distanceVp: this.wave.distanceOf('sub:kind', 0)
        })
        .margin({ right: 12 })

        Text('反馈类型')
          .fontSize(Tokens.fsBodyLg)
          .fontColor(Tokens.fg)
          .layoutWeight(1)

        PopupPicker({
          options: KIND_PICKER_OPTIONS,
          selected: this.kind,
          title: '选择反馈类型',
          popupWidth: 236,
          onSelect: (id: string) => {
            this.kind = id;
          }
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })
      .borderRadius(Tokens.rRow)
      .backgroundColor(Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .shadow(Mat.rowShadow(this.hdsOn))
      .clip(true)
      .alignItems(VerticalAlign.Center)
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('sub:kind', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('sub:kind', 0), this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        centerX: '50%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('sub:kind', 0), this.motionMode)
        : null)

      Column({ space: 10 }) {
        Row() {
          CardIcon({
            symbol: $r('sys.symbol.square_and_pencil'),
            entered: this.entered,
            distanceVp: this.wave.distanceOf('sub:body', 84)
          })
          .margin({ right: 12 })

          Text('问题描述')
            .fontSize(Tokens.fsBodyLg)
            .fontColor(Tokens.fg)
            .layoutWeight(1)

          Text(String(this.text.length) + ' / 10000')
            .fontSize(Tokens.fsCaption)
            .fontColor(this.text.length > 10000 ? Tokens.err : Tokens.dim2)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        TextArea({
          placeholder: '请描述发生了什么：在哪一步、看到什么提示、期待什么结果。第一行会自动作为工单标题。',
          text: this.text
        })
          .fontSize(Tokens.fsBody)
          .fontColor(Tokens.fg)
          .placeholderColor(Tokens.dim2)
          .lineHeight(21)
          .padding(12)
          .backgroundColor(Mat.subCardBg(this.hdsOn))
          .borderRadius(Tokens.rInput)
          .border(Mat.subCardBorder(this.hdsOn))
          .constraintSize({ minHeight: 132, maxHeight: 236 })
          .barState(BarState.Auto)
          .onChange((v: string) => {
            this.text = v;
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 13, bottom: 13 })
      .margin({ top: 10, bottom: 14 })
      .borderRadius(Tokens.rRow)
      .backgroundColor(Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .shadow(Mat.rowShadow(this.hdsOn))
      .clip(true)
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('sub:body', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('sub:body', 84), this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        centerX: '50%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('sub:body', 84), this.motionMode)
        : null)

      Text('附件（可选）')
        .fontSize(Tokens.fsCaption)
        .fontColor(Tokens.dim2)
        .letterSpacing(1.4)
        .width('100%')
        .margin({ left: 6, bottom: 8 })
        .onAreaChange((_old: Area, area: Area) => {
          this.wave.record('hdr:attach', area);
        })
        .animation(null)
        .opacity(this.entered ? 1 : 0)
        .animation(this.entered
          ? Motion.bloomHeaderOpacityAnimByDist(this.wave.distanceOf('hdr:attach', 274), this.motionMode)
          : null)
        .scale({
          x: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
          y: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
          centerX: '0%',
          centerY: '50%'
        })
        .animation(this.entered
          ? Motion.bloomHeaderScaleAnimByDist(this.wave.distanceOf('hdr:attach', 274), this.motionMode)
          : null)

      Flex({ wrap: FlexWrap.Wrap }) {
        this.attachBtn('添加截图', 'screenshot', () => {
          this.onAddShot();
        })
        this.attachBtn(this.autoAttachLog && this.countOf('log') === 0 ? '其他日志' : '日志与样本', 'log', () => {
          this.onAddLog();
        })
        this.attachBtn('录屏', 'video', () => {
          this.onAddVideo();
        })
      }
      .width('100%')
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('sub:attach', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('sub:attach', 316), this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        centerX: '50%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('sub:attach', 316), this.motionMode)
        : null)

      if (this.pend.length > 0) {
        Column() {
          ForEach(this.pend, (p: PendingAttachment, i: number) => {
            Row() {
              Text(p.spec.label)
                .fontSize(Tokens.fsCaption)
                .fontColor(Tokens.accentInk)
                .backgroundColor(Tokens.accent)
                .borderRadius(Tokens.rPill)
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
              Text(p.name)
                .fontSize(Tokens.fsFoot)
                .fontColor(Tokens.fg)
                .margin({ left: 8 })
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text('×')
                .fontSize(16)
                .fontColor(Tokens.dim2)
                .padding({ left: 8, right: 4, top: 2, bottom: 2 })
                .onClick(() => {
                  this.onDropPending(i);
                })
            }
            .width('100%')
            .padding({ top: 6, bottom: 6 })
            .alignItems(VerticalAlign.Center)
          }, (p: PendingAttachment, i: number) => p.spec.kind + '-' + String(i) + '-' + p.name)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .margin({ top: 6 })
        .backgroundColor(Mat.cardBg(this.hdsOn))
        .borderRadius(Tokens.rRow)
        .border(Mat.cardBorder(this.hdsOn))
        .shadow(Mat.rowShadow(this.hdsOn))
      }

      Column() {
        Row() {
          CardIcon({
            symbol: $r('sys.symbol.info_circle_fill'),
            entered: this.entered,
            distanceVp: this.wave.distanceOf('sub:env', 392)
          })
          .margin({ right: 12 })

          Text('运行环境')
            .fontSize(Tokens.fsBodyLg)
            .fontColor(Tokens.fg)
          Blank()
          Text('随工单自动附带')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(envLine())
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim)
          .lineHeight(16)
          .width('100%')
          .margin({ top: 8 })

        Text('不含账号、对话正文、访问令牌与本地私人文件。')
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim2)
          .width('100%')
          .margin({ top: 3 })

        Text('复制运行诊断信息')
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.accent)
          .backgroundColor(Tokens.accentSoft)
          .borderRadius(Tokens.rPill)
          .padding({ left: 12, right: 12, top: 5, bottom: 5 })
          .margin({ top: 9 })
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.95 })
          .onClick(() => {
            this.copyDiagnostics();
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, top: 14, bottom: 14 })
      .margin({ top: 12 })
      .borderRadius(Tokens.rRow)
      .backgroundColor(Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .shadow(Mat.rowShadow(this.hdsOn))
      .clip(true)
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('sub:env', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('sub:env', 392), this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        centerX: '50%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('sub:env', 392), this.motionMode)
        : null)

      Column() {
        RowSwitch({
          title: '自动附带脱敏运行诊断日志',
          hint: this.countOf('log') > 0
            ? '已手动添加日志文件，提交时优先上传手动附件'
            : ('当前 ' + String(this.logCount) + ' 条记录 · 提交时自动上传，无需手动导出再导入'),
          value: this.autoAttachLog,
          showIcon: true,
          iconSymbol: $r('sys.symbol.doc_text_fill'),
          entered: this.entered,
          distanceVp: this.wave.distanceOf('sub:autolog', 524),
          onChanged: (on: boolean) => {
            this.autoAttachLog = on;
          }
        })
      }
      .width('100%')
      .margin({ top: 9 })
      .borderRadius(Tokens.rRow)
      .backgroundColor(Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .shadow(Mat.rowShadow(this.hdsOn))
      .clip(true)
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('sub:autolog', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('sub:autolog', 524), this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        centerX: '50%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('sub:autolog', 524), this.motionMode)
        : null)

      Column() {
        RowSwitch({
          title: '工单有新动态时通知我',
          hint: '开发者回复或工单状态更新时发送提醒',
          value: this.notifyOn,
          showIcon: true,
          iconSymbol: $r('sys.symbol.bell_fill'),
          entered: this.entered,
          distanceVp: this.wave.distanceOf('sub:notify', 604),
          onChanged: (on: boolean) => {
            this.notifyOn = on;
            setNotifyPref(on);
          }
        })
      }
      .width('100%')
      .margin({ top: 9 })
      .borderRadius(Tokens.rRow)
      .backgroundColor(Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .shadow(Mat.rowShadow(this.hdsOn))
      .clip(true)
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('sub:notify', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('sub:notify', 604), this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        centerX: '50%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('sub:notify', 604), this.motionMode)
        : null)

      Column() {
        Row() {
          CardIcon({
            symbol: $r('sys.symbol.person_2_fill'),
            entered: this.entered,
            distanceVp: this.wave.distanceOf('sub:contact', 684)
          })
          .margin({ right: 12 })

          Text('联系方式')
            .fontSize(Tokens.fsBodyLg)
            .fontColor(Tokens.fg)
          Text('选填')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
            .backgroundColor(Tokens.surface2)
            .borderRadius(Tokens.rPill)
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .margin({ left: 6 })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        TextInput({ placeholder: '邮箱或微信号（选填），方便补充复现信息时联系你', text: this.contact })
          .fontSize(Tokens.fsBody)
          .fontColor(Tokens.fg)
          .placeholderColor(Tokens.dim2)
          .height(42)
          .backgroundColor(Mat.subCardBg(this.hdsOn))
          .border(Mat.subCardBorder(this.hdsOn))
          .borderRadius(Tokens.rInput)
          .margin({ top: 10 })
          .onEditChange((editing: boolean) => {
            if (editing) {
              this.onBottomFieldFocus();
            }
          })
          .onChange((v: string) => {
            this.contact = v;
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, top: 14, bottom: 14 })
      .margin({ top: 9 })
      .borderRadius(Tokens.rRow)
      .backgroundColor(Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .shadow(Mat.rowShadow(this.hdsOn))
      .clip(true)
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('sub:contact', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('sub:contact', 684), this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        centerX: '50%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('sub:contact', 684), this.motionMode)
        : null)

      if (this.err !== '') {
        Text(this.err)
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.err)
          .lineHeight(18)
          .maxLines(5)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding(12)
          .margin({ top: 12 })
          .backgroundColor(Tokens.intrBg)
          .border({ width: 1, color: Tokens.err })
          .borderRadius(Tokens.rMd)
      }

      Text(this.busy ? '正在提交…' : '提交反馈')
        .fontSize(Tokens.fsBodyLg)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.busy ? Tokens.dim : Tokens.accentInk)
        .textAlign(TextAlign.Center)
        .width('100%')
        .height(48)
        .borderRadius(Tokens.rPill)
        .backgroundColor(this.busy ? Tokens.surface3 : Tokens.accentStrong)
        .margin({ top: 16 })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
        .onAreaChange((_old: Area, area: Area) => {
          this.wave.record('sub:btn', area);
        })
        .animation(null)
        .opacity(this.entered ? 1 : 0)
        .animation(this.entered
          ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('sub:btn', 780), this.motionMode)
          : null)
        .scale({
          x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          centerX: '50%',
          centerY: '50%'
        })
        .animation(this.entered
          ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('sub:btn', 780), this.motionMode)
          : null)
        .onClick(() => {
          if (!this.busy) {
            Haptics.confirm();
            this.onSubmit();
          }
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
