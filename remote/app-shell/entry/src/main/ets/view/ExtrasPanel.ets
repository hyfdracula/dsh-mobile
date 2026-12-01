import { Api } from '../common/Api';
import { Tokens } from '../common/Tokens';
import { Motion } from '../common/Motion';
import { PageHeader } from '../common/Chrome';
import { Haptics } from '../common/Haptics';
import { ExtrasTabOpt } from './extras/ExtrasCommon';
import { PluginsView } from './extras/PluginsView';
import { SchedulesView } from './extras/SchedulesView';
import { TeamView } from './extras/TeamView';
import { WorkspaceFilesView } from './extras/WorkspaceFilesView';
import { GitChangesView } from './extras/GitChangesView';
import { TerminalView } from './extras/TerminalView';
import { LoopbackPreviewView } from './extras/LoopbackPreviewView';
import { RemoteDesktopView } from './extras/RemoteDesktopView';

const SESSION_MODES: ExtrasTabOpt[] = [
  { key: 'files', label: '文件', title: '工作区文件', subtitle: '浏览、上传、重命名与预览电脑工作区文件' },
  { key: 'git', label: 'Git', title: 'Git 变更', subtitle: '分支状态与红绿 Unified Diff 代码审阅' },
  { key: 'terminal', label: '终端', title: '工作区终端', subtitle: '受控远程交互式 Shell 与快捷指令' },
  { key: 'rd', label: '桌面', title: '远程桌面', subtitle: '查看并操控电脑屏幕、剪贴板与窗口切换' },
  { key: 'preview', label: '预览', title: '本机服务预览', subtitle: '实时内嵌预览电脑端白名单 localhost 端口' },
  { key: 'team', label: '团队', title: '智能体团队', subtitle: '多智能体协作开关、成员与任务板进度' }
];

const GLOBAL_MODES: ExtrasTabOpt[] = [
  { key: 'plugins', label: '插件', title: '电脑端插件', subtitle: '管理宿主插件启停与动态参数配置' },
  { key: 'schedules', label: '定时', title: '自动化任务', subtitle: '查看、启停或立即执行电脑端计划任务' },
  { key: 'rd', label: '桌面', title: '远程桌面', subtitle: '查看并操控电脑屏幕、剪贴板与窗口切换' }
];

/**
 * 电脑侧扩展能力统一全屏壳（K4 / C1 / U3 / M1 / M2 / R8）：
 * - 完整兼容外部契约：ExtrasPanel({ mode, sessionId, api, onExit })
 * - 支持全部 7 种模式：plugins | schedules | team | files | git | terminal | preview
 * - 插件管理与自动化任务独立展示，不显示顶部切换栏；会话内工作区工具保留横向切换。
 */
@Component
export struct ExtrasPanel {
  @Prop @Watch('onExternalMode') mode: string = 'plugins';
  @Prop sessionId: string = '';
  @Prop exitRdTick: number = 0;
  api: Api = new Api('', '');
  onExit: () => void = () => {};
  onRdFullscreen: (v: boolean) => void = () => {};

  @StorageLink('topInset') topInset: number = 40;
  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('themeBg') themeBg: string = Tokens.bg;
  @StorageLink('themeDark') themeDark: boolean = true;

  @State private curMode: string = 'plugins';
  @State private reloadTick: number = 0;
  @State private childBusy: boolean = false;
  @State private rdFullscreen: boolean = false;

  aboutToAppear(): void {
    this.curMode = this.resolveValidMode(this.mode);
  }

  onExternalMode(): void {
    const resolved: string = this.resolveValidMode(this.mode);
    if (resolved !== this.curMode) {
      this.setRdFullscreen(false);
      this.curMode = resolved;
    }
  }

  private setRdFullscreen(v: boolean): void {
    if (this.rdFullscreen === v) {
      return;
    }
    this.rdFullscreen = v;
    this.onRdFullscreen(v);
  }

  private showModeSwitcher(): boolean {
    if (this.curMode === 'rd' && this.rdFullscreen) {
      return false;
    }
    return this.sessionId !== '' && this.curMode !== 'plugins' && this.curMode !== 'schedules';
  }

  private availableModes(): ExtrasTabOpt[] {
    return this.sessionId !== '' ? SESSION_MODES : GLOBAL_MODES;
  }

  private resolveValidMode(raw: string): string {
    if (raw === 'plugins' || raw === 'schedules' || raw === 'rd') {
      return raw;
    }
    const list: ExtrasTabOpt[] = this.availableModes();
    for (let i = 0; i < list.length; i++) {
      if (list[i].key === raw) {
        return raw;
      }
    }
    return list[0].key;
  }

  private currentMeta(): ExtrasTabOpt {
    for (let i = 0; i < GLOBAL_MODES.length; i++) {
      if (GLOBAL_MODES[i].key === this.curMode) {
        return GLOBAL_MODES[i];
      }
    }
    for (let i = 0; i < SESSION_MODES.length; i++) {
      if (SESSION_MODES[i].key === this.curMode) {
        return SESSION_MODES[i];
      }
    }
    return GLOBAL_MODES[0];
  }

  private title(): string {
    return this.currentMeta().title;
  }

  private subtitle(): string {
    return this.currentMeta().subtitle;
  }

  private reloadCurrent(): void {
    this.reloadTick = this.reloadTick + 1;
  }

  private contentTopPad(): number {
    return this.showModeSwitcher() ? (this.topInset + 104) : (this.topInset + 64);
  }

  private switchMode(next: string): void {
    if (this.curMode === next) {
      return;
    }
    Haptics.tap();
    this.childBusy = false;
    this.curMode = next;
  }

  @Builder
  private modeSwitcherBar() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.availableModes(), (opt: ExtrasTabOpt) => {
          Text(opt.label)
            .fontSize(Tokens.fsFoot)
            .fontWeight(this.curMode === opt.key ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.curMode === opt.key ? Tokens.accentInk : Tokens.dim)
            .backgroundColor(this.curMode === opt.key ? Tokens.accent : Tokens.glassBtnBg)
            .border({
              width: 1,
              color: this.curMode === opt.key ? Tokens.accent : Tokens.glassBtnLine
            })
            .borderRadius(Tokens.rPill)
            .padding({ left: 13, right: 13, top: 6, bottom: 6 })
            .animation({ duration: Motion.fade, curve: Motion.std })
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
            .onClick(() => {
              this.switchMode(opt.key);
            })
        }, (opt: ExtrasTabOpt) => opt.key)
      }
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(38)
    .margin({ top: 4 })
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      // 子功能视图层（带面板切换过渡动画 M2）
      if (this.curMode === 'files' && this.sessionId !== '') {
        Column() {
          WorkspaceFilesView({
            api: this.api,
            sessionId: this.sessionId,
            reloadTick: this.reloadTick,
            topPad: this.contentTopPad()
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.themeBg)
        .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
      } else if (this.curMode === 'git' && this.sessionId !== '') {
        Column() {
          GitChangesView({
            api: this.api,
            sessionId: this.sessionId,
            reloadTick: this.reloadTick,
            topPad: this.contentTopPad()
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.themeBg)
        .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
      } else if (this.curMode === 'terminal' && this.sessionId !== '') {
        Column() {
          TerminalView({
            api: this.api,
            sessionId: this.sessionId,
            reloadTick: this.reloadTick,
            topPad: this.contentTopPad()
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.themeBg)
        .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
      } else if (this.curMode === 'rd') {
        Column() {
          RemoteDesktopView({
            api: this.api,
            reloadTick: this.reloadTick,
            exitTick: this.exitRdTick,
            topPad: this.rdFullscreen ? 0 : this.contentTopPad(),
            onFullscreenChange: (v: boolean) => {
              this.setRdFullscreen(v);
            },
            onIdleExit: () => {
              this.setRdFullscreen(false);
              this.onExit();
            }
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.rdFullscreen ? '#0B0E14' : this.themeBg)
        .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
      } else if (this.curMode === 'preview' && this.sessionId !== '') {
        Column() {
          LoopbackPreviewView({
            api: this.api,
            reloadTick: this.reloadTick,
            topPad: this.contentTopPad()
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.themeBg)
        .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
      } else if (this.curMode === 'team' && this.sessionId !== '') {
        Column() {
          TeamView({
            api: this.api,
            sessionId: this.sessionId,
            reloadTick: this.reloadTick,
            topPad: this.contentTopPad()
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.themeBg)
        .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
      } else if (this.curMode === 'schedules') {
        Column() {
          SchedulesView({
            api: this.api,
            reloadTick: this.reloadTick,
            topPad: this.contentTopPad(),
            onBusyChange: (b: boolean): void => {
              this.childBusy = b;
            }
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.themeBg)
        .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
      } else {
        Column() {
          PluginsView({
            api: this.api,
            reloadTick: this.reloadTick,
            topPad: this.contentTopPad(),
            onBusyChange: (b: boolean): void => {
              this.childBusy = b;
            }
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.themeBg)
        .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
      }

      // 统一顶栏（远程桌面横屏全屏时隐藏，释放全部画面空间）
      if (!(this.curMode === 'rd' && this.rdFullscreen)) {
        Column() {
          Column() {
            PageHeader({
              title: this.title(),
              subtitle: this.subtitle(),
              padTop: true,
              subPageDepth: 2,
              rightKind: 'glyph',
              rightGlyph: '\u21bb',
              rightBusy: this.childBusy,
              onBack: () => {
                this.setRdFullscreen(false);
                this.onExit();
              },
              onRight: () => {
                this.reloadCurrent();
              }
            })

            if (this.showModeSwitcher()) {
              this.modeSwitcherBar()
            }
          }
          .width('100%')
          .constraintSize({ maxWidth: 860 })
          .padding({ left: 16, right: 16 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.themeBg)
  }
}
