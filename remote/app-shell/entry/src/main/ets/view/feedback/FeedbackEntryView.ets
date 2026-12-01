import { bundleManager, OpenLinkOptions } from '@kit.AbilityKit';
import { AppCtx } from '../../common/AppCtx';
import { CardIcon } from '../../common/CardIcon';
import { copyText } from '../../common/Clipboard';
import { appVersion } from '../../common/Feedback';
import { Haptics } from '../../common/Haptics';
import { LinkLog } from '../../common/LinkLog';
import { Mat } from '../../common/Mat';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../../common/Motion';
import { Saver } from '../../common/Saver';
import { Toast } from '../../common/Toast';
import { Tokens } from '../../common/Tokens';
import { QQ_GROUP } from './FeedbackTypes';

/**
 * 反馈入口视图：提交反馈 / 我的反馈 / 导出运行诊断日志 / QQ 交流群一键复制并跳转 QQ（与外部设置页材质、错峰绽放统一）。
 */
@Component
export struct FeedbackEntryView {
  @Prop verText: string = '';
  onGoSubmit: () => void = () => {};
  onGoMine: () => void = () => {};
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;
  @State private logCount: number = 0;
  @State private exporting: boolean = false;
  @State private entered: boolean = true;
  private enterTimer: number = -1;
  private wave: BloomWaveTracker = new BloomWaveTracker();

  aboutToAppear(): void {
    this.logCount = LinkLog.count();
    if (Motion.isFlagship(this.motionMode)) {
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

  private async tryOpenExternalLink(url: string): Promise<boolean> {
    try {
      const canOpen: boolean = bundleManager.canOpenLink(url);
      if (!canOpen) {
        return false;
      }
      const ctx = AppCtx.abilityOrNull();
      if (ctx === null) {
        return false;
      }
      const opts: OpenLinkOptions = { appLinkingOnly: false };
      await ctx.openLink(url, opts);
      return true;
    } catch (_e) {
      return false;
    }
  }

  private async openQqGroup(groupId: string): Promise<void> {
    Haptics.tap();
    // 先把群号写入剪贴板，即使 QQ 仅拉起首页也可直接粘贴搜索
    await copyText(groupId, '');
    const groupCardUrl: string =
      'mqqapi://card/show_pslcard?src_type=internal&version=1&card_type=group&uin=' +
      encodeURIComponent(groupId) + '&source=external';
    const groupChatUrl: string =
      'mqqwpa://im/chat?chat_type=group&uin=' + encodeURIComponent(groupId);
    const qqRootUrl: string = 'mqq://';

    if (await this.tryOpenExternalLink(groupCardUrl)) {
      LinkLog.record('NAV', 'open qq group via mqqapi');
      Toast.ok('群号 ' + groupId + ' 已复制，正在跳转 QQ 群');
      return;
    }
    if (await this.tryOpenExternalLink(groupChatUrl)) {
      LinkLog.record('NAV', 'open qq group via mqqwpa');
      Toast.ok('群号 ' + groupId + ' 已复制，正在跳转 QQ 群');
      return;
    }
    if (await this.tryOpenExternalLink(qqRootUrl)) {
      LinkLog.record('NAV', 'open qq root via mqq');
      Toast.ok('群号 ' + groupId + ' 已复制，正在打开 QQ');
      return;
    }
    LinkLog.record('NAV', 'qq scheme unavailable, clipboard fallback');
    Toast.info('未检测到 QQ，群号 ' + groupId + ' 已复制');
  }

  private async exportDiagLog(): Promise<void> {
    if (this.exporting) {
      return;
    }
    Haptics.tap();
    this.exporting = true;
    try {
      const ctx = AppCtx.ability();
      const ver: string = this.verText !== '' ? this.verText
        : ('Agent远程控制台' + (appVersion() !== '' ? ' v' + appVersion() : ''));
      const content: string = LinkLog.exportContent(ver);
      const saved: boolean = await Saver.saveText(ctx, content, 'agent-mobile-diag-log.txt');
      this.logCount = LinkLog.count();
      if (saved) {
        Haptics.success();
        Toast.ok('已导出脱敏运行诊断日志');
      }
    } catch (e) {
      Toast.err('导出失败：' + (e as Error).message);
    } finally {
      this.exporting = false;
    }
  }

  @Builder
  entryRow(title: string, sub: string, iconSymbol: Resource, waveKey: string, fallbackDistVp: number,
    busy: boolean, act: () => void) {
    Row() {
      CardIcon({
        symbol: iconSymbol,
        entered: this.entered,
        distanceVp: this.wave.distanceOf(waveKey, fallbackDistVp)
      })
      .margin({ right: 12 })

      Column() {
        Text(title)
          .fontSize(Tokens.fsBodyLg)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.fg)
          .width('100%')
        if (sub !== '') {
          Text(sub)
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.dim2)
            .lineHeight(17)
            .width('100%')
            .margin({ top: 3 })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ right: 10 })

      if (busy) {
        LoadingProgress()
          .width(16)
          .height(16)
          .color(Tokens.accent)
      } else if (Motion.isFlagship(this.motionMode)) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(14)
          .fontColor([Tokens.dim2])
      } else {
        Text('›')
          .fontSize(17)
          .fontColor(Tokens.dim2)
      }
    }
    .width('100%')
    .padding({ left: 16, right: 14, top: 14, bottom: 14 })
    .margin({ bottom: 9 })
    .borderRadius(Tokens.rRow)
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn))
    .shadow(Mat.rowShadow(this.hdsOn))
    .clip(true)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
    .onAreaChange((_old: Area, area: Area) => {
      this.wave.record(waveKey, area);
    })
    .animation(null)
    .opacity(this.entered ? 1 : 0)
    .animation(this.entered
      ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf(waveKey, fallbackDistVp), this.motionMode)
      : null)
    .scale({
      x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      centerX: '50%',
      centerY: '50%'
    })
    .animation(this.entered
      ? Motion.bloomScaleAnimByDist(this.wave.distanceOf(waveKey, fallbackDistVp), this.motionMode)
      : null)
    .onClick(act)
  }

  build() {
    Column() {
      Text('遇到问题或有新功能想法都可以在这里直接提交；无需电脑在线也可发送。')
        .fontSize(Tokens.fsBody)
        .fontColor(Tokens.dim)
        .lineHeight(19)
        .width('100%')
        .margin({ bottom: 16 })
        .onAreaChange((_old: Area, area: Area) => {
          this.wave.record('fb:hdr', area);
        })
        .animation(null)
        .opacity(this.entered ? 1 : 0)
        .animation(this.entered
          ? Motion.bloomHeaderOpacityAnimByDist(this.wave.distanceOf('fb:hdr', 0), this.motionMode)
          : null)
        .scale({
          x: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
          y: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
          centerX: '0%',
          centerY: '50%'
        })
        .animation(this.entered
          ? Motion.bloomHeaderScaleAnimByDist(this.wave.distanceOf('fb:hdr', 0), this.motionMode)
          : null)

      this.entryRow('提交反馈', '填写描述并默认自动附带脱敏运行诊断日志', $r('sys.symbol.square_and_pencil'),
        'fb:submit', 72, false, () => {
        Haptics.tap();
        this.onGoSubmit();
      })
      this.entryRow('我的反馈', '查看本机提交过的工单与处理进展', $r('sys.symbol.ellipsis_message_fill'),
        'fb:mine', 150, false, () => {
        Haptics.tap();
        this.onGoMine();
      })
      this.entryRow(
        this.exporting ? '正在导出运行诊断日志…' : '导出运行诊断日志',
        String(this.logCount) + ' 条脱敏记录 · 网络/引擎/运行状态，不含令牌与正文',
        $r('sys.symbol.doc_text_fill'),
        'fb:diag',
        228,
        this.exporting,
        () => {
          void this.exportDiagLog();
        }
      )
      if (QQ_GROUP !== '') {
        this.entryRow('交流群 ' + QQ_GROUP, '点此复制群号并跳转 QQ 进群交流', $r('sys.symbol.person_2_fill'),
          'fb:qq', 306, false, () => {
          void this.openQqGroup(QQ_GROUP);
        })
      }

      Text('隐私说明：提交内容仅开发者可见，不会采集账号、会话正文、访问令牌或本地私人文件。')
        .fontSize(Tokens.fsCaption)
        .fontColor(Tokens.dim2)
        .lineHeight(17)
        .width('100%')
        .margin({ top: 14 })
        .onAreaChange((_old: Area, area: Area) => {
          this.wave.record('fb:foot', area);
        })
        .animation(null)
        .opacity(this.entered ? 1 : 0)
        .animation(this.entered
          ? Motion.bloomHeaderOpacityAnimByDist(this.wave.distanceOf('fb:foot', 380), this.motionMode)
          : null)
        .scale({
          x: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
          y: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
          centerX: '0%',
          centerY: '50%'
        })
        .animation(this.entered
          ? Motion.bloomHeaderScaleAnimByDist(this.wave.distanceOf('fb:foot', 380), this.motionMode)
          : null)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
