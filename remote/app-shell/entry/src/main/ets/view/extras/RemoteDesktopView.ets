import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';
import { window } from '@kit.ArkUI';
import { Api, ApiInfo, RdFrameResp, RdInfoResp, RdMonitor, RdWindowItem, RdWindowsResp } from '../../common/Api';
import { AppCtx } from '../../common/AppCtx';
import { Clipboard } from '../../common/Clipboard';
import { Haptics } from '../../common/Haptics';
import { Mat } from '../../common/Mat';
import { Motion } from '../../common/Motion';
import { Toast } from '../../common/Toast';
import { Tokens } from '../../common/Tokens';
import { InlineLoadingPill, PageLoadingState } from '../../common/Widgets';

/** 旧帧 PixelMap 延迟释放，防止 Image 仍在消费纹理时过早回收导致黑块闪烁。 */
const OLD_PM_RELEASE_MS: number = 1400;
/** 双指滚轮换算：手指滑动换算为远端屏幕像素，每 120px 触发一格滚轮。 */
const WHEEL_NOTCH: number = 120;
/** 远程桌面无触控空闲自动退出阈值（2 分钟），保护手机续航与电脑资源。 */
const IDLE_EXIT_MS: number = 2 * 60 * 1000;
/** 交互爆发提速窗口（ms）：触摸、点击、按键或切窗后自动短暂提高刷新率。 */
const BURST_WINDOW_MS: number = 2000;

interface RdQualityPreset {
  label: string;
  scale: number;
  q: number;
  idleMs: number;
  burstMs: number;
}

interface RdShortcut {
  label: string;
  keys: string[];
}

const QUALITY_PRESETS: RdQualityPreset[] = [
  { label: '省流', scale: 0.35, q: 38, idleMs: 950, burstMs: 280 },
  { label: '均衡', scale: 0.50, q: 52, idleMs: 700, burstMs: 180 },
  { label: '高清', scale: 0.72, q: 66, idleMs: 520, burstMs: 140 },
  { label: '原画', scale: 1.00, q: 78, idleMs: 420, burstMs: 140 }
];

const SHORTCUTS: RdShortcut[] = [
  { label: 'Esc', keys: ['esc'] },
  { label: 'Enter', keys: ['enter'] },
  { label: 'Tab', keys: ['tab'] },
  { label: 'Back', keys: ['back'] },
  { label: 'Del', keys: ['del'] },
  { label: 'Win', keys: ['lwin'] },
  { label: 'Win+D', keys: ['lwin', 'd'] },
  { label: 'Alt+Tab', keys: ['alt', 'tab'] },
  { label: 'Ctrl+C', keys: ['ctrl', 'c'] },
  { label: 'Ctrl+V', keys: ['ctrl', 'v'] },
  { label: 'Ctrl+Z', keys: ['ctrl', 'z'] },
  { label: 'Ctrl+A', keys: ['ctrl', 'a'] },
  { label: 'Ctrl+S', keys: ['ctrl', 's'] },
  { label: '空格', keys: ['space'] },
  { label: '上', keys: ['up'] },
  { label: '下', keys: ['down'] },
  { label: '左', keys: ['left'] },
  { label: '右', keys: ['right'] }
];

const FS_SHORTCUTS: RdShortcut[] = [
  { label: 'Esc', keys: ['esc'] },
  { label: 'Enter', keys: ['enter'] },
  { label: 'Back', keys: ['back'] },
  { label: 'Ctrl+C', keys: ['ctrl', 'c'] },
  { label: 'Ctrl+V', keys: ['ctrl', 'v'] },
  { label: 'Win+D', keys: ['lwin', 'd'] },
  { label: 'Alt+Tab', keys: ['alt', 'tab'] }
];

/**
 * 远程桌面控制视图（Stage 1 零依赖 E2EE 增强版）：
 * - 严格尊重电脑端「默认关闭」权限边界，未开启或处于锁屏/UAC 安全桌面时给出清晰指引；
 * - 自适应帧流：静帧通过 64 位像素哈希跳过编解码（零流量），操作期间自动爆发提速至高帧率，切后台停帧；
 * - 触控板指针模式 / 直接触控模式双模切换、双指缩放与滚轮互斥、多显示器切换、真横屏全屏悬浮工具胶囊；
 * - 双向剪贴板同步（电脑剪贴板一键拉取 + 粘贴/逐字输入）与顶层可见窗口快速切前台；
 * - 全量零 Emoji（纯 SymbolGlyph）、适配沉浸光感双皮肤与深浅色模式、LTPO 帧率安全。
 */
@Component
export struct RemoteDesktopView {
  api: Api = new Api('', '');
  @Prop @Watch('onReload') reloadTick: number = 0;
  @Prop @Watch('onForceExit') exitTick: number = 0;
  @Prop topPad: number = 104;
  onFullscreenChange: (v: boolean) => void = () => {};
  onIdleExit: () => void = () => {};

  @StorageLink('topInset') topInset: number = 40;
  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('appFg') @Watch('onAppFgChange') appFg: boolean = true;

  @State private framePm: image.PixelMap | undefined = undefined;
  @State private phase: string = 'init'; // init | disabled | outdated | ready | error
  @State private secureDesktop: boolean = false;
  @State private errMsg: string = '';
  @State private frameMs: number = 0;
  @State private frameUnchanged: boolean = false;
  @State private qualityIdx: number = 1;
  @State private monitors: RdMonitor[] = [];
  @State private activeDisplay: number = 0;
  @State private fullscreen: boolean = false;
  @State private fsToolsOpen: boolean = false;
  @State private pointerMode: boolean = true;
  @State private controlOn: boolean = false;
  @State private curX: number = -1;
  @State private curY: number = -1;
  @State private zoom: number = 1;
  @State private panX: number = 0;
  @State private panY: number = 0;
  @State private viewW: number = 0;
  @State private viewH: number = 0;

  @State private textBuf: string = '';
  @State private pasteMode: boolean = true;
  @State private clipSheetOn: boolean = false;
  @State private clipBusy: boolean = false;
  @State private hostClipPreview: string = '';

  @State private winSheetOn: boolean = false;
  @State private winLoading: boolean = false;
  @State private winList: RdWindowItem[] = [];

  private pollTimer: number = -1;
  private polling: boolean = false;
  private alive: boolean = true;
  private screenW: number = 1920;
  private screenH: number = 1080;
  private lastHash: string = '';
  private burstUntil: number = 0;
  private lastTouchTs: number = 0;
  private lastLocalMove: number = 0;
  private movePending: boolean = false;
  private dragBtn: boolean = false;
  private dragging: boolean = false;
  private dragX: number = 0;
  private dragY: number = 0;
  private dragSeedLX: number = 0;
  private dragSeedLY: number = 0;
  private lastOffX: number = 0;
  private lastOffY: number = 0;
  private pan1OffX0: number = 0;
  private pan1OffY0: number = 0;
  private pan1PX0: number = 0;
  private pan1PY0: number = 0;
  private viewPanning: boolean = false;
  private touchMoved: boolean = false;
  private touchCount: number = 0;
  private pinching: boolean = false;
  private twoFingerMode: number = 0;
  private pinchZoom0: number = 1;
  private pinchPanX0: number = 0;
  private pinchPanY0: number = 0;
  private pan2X0: number = 0;
  private pan2Y0: number = 0;
  private pan2PX0: number = 0;
  private pan2PY0: number = 0;
  private pan2Fit: number = 1;
  private pan2LastY: number = 0;
  private wheelAcc: number = 0;
  private b64: util.Base64Helper = new util.Base64Helper();

  aboutToAppear(): void {
    this.alive = true;
    this.lastTouchTs = Date.now();
    this.bumpBurst();
    void this.bootstrap();
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.clearPollTimer();
    if (this.fullscreen) {
      this.applyWindowFullscreen(false);
      this.onFullscreenChange(false);
    }
    const old: image.PixelMap | undefined = this.framePm;
    this.framePm = undefined;
    if (old !== undefined) {
      old.release().catch(() => {
      });
    }
    void this.api.rdStop();
  }

  onReload(): void {
    this.lastTouchTs = Date.now();
    this.lastHash = '';
    this.bumpBurst();
    if (this.phase === 'ready') {
      this.scheduleNext(10);
    } else {
      void this.bootstrap();
    }
  }

  onForceExit(): void {
    if (this.fullscreen) {
      this.setFullscreen(false);
    }
  }

  onAppFgChange(): void {
    if (!this.alive) {
      return;
    }
    if (!this.appFg) {
      this.clearPollTimer();
    } else if (this.phase === 'ready') {
      this.lastTouchTs = Date.now();
      this.lastHash = '';
      this.bumpBurst();
      this.scheduleNext(60);
    }
  }

  private clearPollTimer(): void {
    if (this.pollTimer !== -1) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private bumpBurst(durationMs: number = BURST_WINDOW_MS): void {
    const until: number = Date.now() + durationMs;
    if (until > this.burstUntil) {
      this.burstUntil = until;
    }
  }

  private touchActivity(burst: boolean = true): void {
    this.lastTouchTs = Date.now();
    if (burst) {
      this.bumpBurst();
    }
  }

  /** 启动探测：先经 /api/info 判断网关版本与权限开关，未开启时零报错直出引导卡。 */
  private async bootstrap(): Promise<void> {
    this.clearPollTimer();
    this.phase = 'init';
    this.errMsg = '';
    this.secureDesktop = false;
    this.lastHash = '';
    try {
      const info: ApiInfo = await this.api.info();
      if (!this.alive) {
        return;
      }
      if (info.remoteDesktop === undefined) {
        this.phase = 'outdated';
        return;
      }
      if (info.remoteDesktop === false) {
        this.phase = 'disabled';
        return;
      }
      const rd: RdInfoResp = await this.api.rdInfo();
      if (!this.alive) {
        return;
      }
      if (rd.ok === true) {
        this.monitors = rd.monitors !== undefined ? rd.monitors : [];
        this.activeDisplay = rd.primary !== undefined ? rd.primary : 0;
        if (rd.w !== undefined && rd.w > 0) {
          this.screenW = rd.w;
        }
        if (rd.h !== undefined && rd.h > 0) {
          this.screenH = rd.h;
        }
        this.secureDesktop = rd.secureDesktop === true;
        this.phase = 'ready';
        this.bumpBurst(2600);
        this.scheduleNext(10);
      } else {
        this.errMsg = rd.error !== undefined && rd.error !== '' ? rd.error : '读取电脑屏幕信息失败';
        this.phase = 'error';
      }
    } catch (e) {
      if (!this.alive) {
        return;
      }
      const msg: string = (e as Error).message ?? '';
      if (msg.indexOf('未开启远程桌面') >= 0 || msg.indexOf('已关闭远程桌面') >= 0 || msg.indexOf('403') >= 0) {
        this.phase = 'disabled';
      } else {
        this.errMsg = msg !== '' ? msg : '连接电脑失败，请确认电脑端网关在线';
        this.phase = 'error';
      }
    }
  }

  private nextPollDelay(): number {
    if (this.secureDesktop) {
      return 1800;
    }
    const preset: RdQualityPreset = QUALITY_PRESETS[this.qualityIdx];
    const inBurst: boolean = Date.now() < this.burstUntil;
    const base: number = inBurst ? preset.burstMs : preset.idleMs;
    // 公网高延迟下按实际 RTT 柔和限流，避免链路拥塞
    if (!this.api.isLan() && this.frameMs > 280) {
      const adaptive: number = Math.min(1200, Math.round(this.frameMs * 0.7));
      return adaptive > base ? adaptive : base;
    }
    return base;
  }

  private scheduleNext(delayMs: number): void {
    this.clearPollTimer();
    if (!this.alive || !this.appFg || this.phase !== 'ready') {
      return;
    }
    const wait: number = delayMs < 10 ? 10 : delayMs;
    this.pollTimer = setTimeout(() => {
      this.pollTimer = -1;
      void this.tickFrame();
    }, wait);
  }

  private async tickFrame(): Promise<void> {
    if (!this.alive || !this.appFg || this.phase !== 'ready') {
      return;
    }
    if (Date.now() - this.lastTouchTs > IDLE_EXIT_MS) {
      this.clearPollTimer();
      Toast.info('远程桌面空闲 2 分钟已自动退出');
      this.onIdleExit();
      return;
    }
    if (this.polling) {
      return;
    }
    this.polling = true;
    try {
      const preset: RdQualityPreset = QUALITY_PRESETS[this.qualityIdx];
      const r: RdFrameResp = await this.api.rdFrame(this.activeDisplay, preset.scale, preset.q, this.lastHash);
      if (!this.alive || this.phase !== 'ready') {
        return;
      }
      if (r.ok === true) {
        this.secureDesktop = false;
        this.errMsg = '';
        if (r.w !== undefined && r.w > 0) {
          this.screenW = r.w;
        }
        if (r.h !== undefined && r.h > 0) {
          this.screenH = r.h;
        }
        if (r.hash !== undefined && r.hash !== '') {
          this.lastHash = r.hash;
        }
        if (r.ms !== undefined) {
          this.frameMs = r.ms;
        }
        this.frameUnchanged = r.unchanged === true;
        // 离散直接更新光标坐标，绝不叠加无界动画，保证 LTPO 屏幕不拉档
        if (r.cx !== undefined && r.cy !== undefined) {
          if (r.cx >= 0 && r.cy >= 0) {
            if (Date.now() - this.lastLocalMove > 520) {
              this.curX = r.cx;
              this.curY = r.cy;
            }
          } else {
            this.curX = -1;
            this.curY = -1;
          }
        }
        if (r.unchanged !== true && r.b64 !== undefined && r.b64 !== '') {
          await this.swapFrame(r.b64);
        }
      } else if (r.code === 'SECURE_DESKTOP') {
        this.secureDesktop = true;
      } else {
        this.errMsg = r.error !== undefined && r.error !== '' ? r.error : '画面获取失败';
      }
    } catch (e) {
      if (!this.alive) {
        return;
      }
      const msg: string = (e as Error).message ?? '';
      if (msg.indexOf('未开启远程桌面') >= 0 || msg.indexOf('已关闭远程桌面') >= 0 || msg.indexOf('403') >= 0) {
        this.phase = 'disabled';
        this.clearPollTimer();
        return;
      }
      if (msg.indexOf('锁屏') >= 0 || msg.indexOf('UAC') >= 0 || msg.indexOf('安全桌面') >= 0 || msg.indexOf('423') >= 0) {
        this.secureDesktop = true;
      } else if (this.framePm === undefined) {
        this.errMsg = msg !== '' ? msg : '连接中断';
      }
    } finally {
      this.polling = false;
      if (this.alive && this.appFg && this.phase === 'ready') {
        this.scheduleNext(this.nextPollDelay());
      }
    }
  }

  private async swapFrame(b64: string): Promise<void> {
    const bytes: Uint8Array = this.b64.decodeSync(b64);
    const src: image.ImageSource = image.createImageSource(bytes.buffer);
    const pm: image.PixelMap = await src.createPixelMap();
    const old: image.PixelMap | undefined = this.framePm;
    this.framePm = pm;
    src.release();
    if (old !== undefined) {
      setTimeout(() => {
        old.release().catch(() => {
        });
      }, OLD_PM_RELEASE_MS);
    }
  }

  private applyWindowFullscreen(on: boolean): void {
    const win: window.Window | null = AppCtx.windowOrNull();
    if (win === null) {
      return;
    }
    try {
      const targetOrient: window.Orientation = on
        ? window.Orientation.LANDSCAPE
        : window.Orientation.AUTO_ROTATION_RESTRICTED;
      win.setPreferredOrientation(targetOrient).catch(() => {
      });
      const bars: Array<'status' | 'navigation'> = on ? [] : ['status', 'navigation'];
      win.setWindowSystemBarEnable(bars).catch(() => {
      });
    } catch (_e) {
    }
  }

  private setFullscreen(v: boolean): void {
    if (this.fullscreen === v) {
      return;
    }
    Haptics.tap();
    this.fullscreen = v;
    this.fsToolsOpen = false;
    this.resetZoom();
    this.applyWindowFullscreen(v);
    this.onFullscreenChange(v);
    this.touchActivity(true);
  }

  private fitScale(): number {
    if (this.viewW <= 0 || this.viewH <= 0 || this.screenW <= 0 || this.screenH <= 0) {
      return 1;
    }
    const sx: number = this.viewW / this.screenW;
    const sy: number = this.viewH / this.screenH;
    return sx < sy ? sx : sy;
  }

  private mapX(px: number): number {
    const f: number = this.fitScale();
    const baseX: number = (px - this.viewW / 2 - this.panX) / this.zoom + this.viewW / 2;
    const offX: number = (this.viewW - this.screenW * f) / 2;
    const v: number = Math.round((baseX - offX) / f);
    return v < 0 ? 0 : (v > this.screenW - 1 ? this.screenW - 1 : v);
  }

  private mapY(py: number): number {
    const f: number = this.fitScale();
    const baseY: number = (py - this.viewH / 2 - this.panY) / this.zoom + this.viewH / 2;
    const offY: number = (this.viewH - this.screenH * f) / 2;
    const v: number = Math.round((baseY - offY) / f);
    return v < 0 ? 0 : (v > this.screenH - 1 ? this.screenH - 1 : v);
  }

  private pointerOverlayX(): number {
    const f: number = this.fitScale();
    const bx: number = (this.viewW - this.screenW * f) / 2 + this.curX * f;
    return this.viewW / 2 + this.panX + (bx - this.viewW / 2) * this.zoom;
  }

  private pointerOverlayY(): number {
    const f: number = this.fitScale();
    const by: number = (this.viewH - this.screenH * f) / 2 + this.curY * f;
    return this.viewH / 2 + this.panY + (by - this.viewH / 2) * this.zoom;
  }

  private applyPan(px: number, py: number): void {
    if (!Number.isFinite(px) || !Number.isFinite(py)) {
      return;
    }
    const f: number = this.fitScale();
    const w2: number = this.screenW * f * this.zoom;
    const h2: number = this.screenH * f * this.zoom;
    const mx: number = Math.max(0, (w2 - this.viewW) / 2);
    const my: number = Math.max(0, (h2 - this.viewH) / 2);
    this.panX = px < -mx ? -mx : (px > mx ? mx : px);
    this.panY = py < -my ? -my : (py > my ? my : py);
  }

  private resetZoom(): void {
    this.zoom = 1;
    this.panX = 0;
    this.panY = 0;
  }

  private inputLocked(): boolean {
    if (!this.controlOn) {
      Toast.info('当前仅观看模式，先点画面左上角解锁控制');
      return true;
    }
    return false;
  }

  private async sendMouse(mop: string, x: number, y: number, delta: number = 0): Promise<void> {
    this.touchActivity(true);
    try {
      await this.api.rdMouse(this.activeDisplay, mop, x, y, delta);
      if (mop !== 'move') {
        this.scheduleNext(80);
      }
    } catch (_e) {
    }
  }

  private movePointerBy(dxVp: number, dyVp: number): void {
    const f: number = this.fitScale();
    if (f <= 0) {
      return;
    }
    this.lastLocalMove = Date.now();
    this.touchActivity(true);
    const zf: number = f * this.zoom;
    const baseCx: number = this.curX >= 0 ? this.curX : Math.round(this.screenW / 2);
    const baseCy: number = this.curY >= 0 ? this.curY : Math.round(this.screenH / 2);
    let nx: number = baseCx + dxVp / zf;
    let ny: number = baseCy + dyVp / zf;
    if (nx < 0) {
      nx = 0;
    }
    if (nx > this.screenW - 1) {
      nx = this.screenW - 1;
    }
    if (ny < 0) {
      ny = 0;
    }
    if (ny > this.screenH - 1) {
      ny = this.screenH - 1;
    }
    this.curX = Math.round(nx);
    this.curY = Math.round(ny);
    if (this.movePending) {
      return;
    }
    this.movePending = true;
    this.api.rdMouse(this.activeDisplay, 'move', this.curX, this.curY).catch(() => {
    }).then(() => {
      this.movePending = false;
    });
  }

  private async sendKeys(keys: string[]): Promise<void> {
    if (this.inputLocked()) {
      return;
    }
    Haptics.tap();
    this.touchActivity(true);
    try {
      if (await this.api.rdKeys(keys)) {
        this.scheduleNext(100);
      } else {
        Toast.err('快捷键发送失败');
      }
    } catch (e) {
      Toast.err((e as Error).message ?? '快捷键发送失败');
    }
  }

  private async sendText(pasteNow: boolean): Promise<void> {
    const text: string = this.textBuf;
    if (text.trim() === '') {
      return;
    }
    if (this.inputLocked()) {
      return;
    }
    Haptics.tap();
    this.touchActivity(true);
    try {
      const ok: boolean = pasteNow
        ? await this.api.rdClipboardSet(text, true)
        : await this.api.rdText(text, false);
      if (ok) {
        this.textBuf = '';
        Toast.ok(pasteNow ? '已粘贴到电脑' : '已输入到电脑');
        this.scheduleNext(110);
      } else {
        Toast.err('文本发送失败');
      }
    } catch (e) {
      Toast.err((e as Error).message ?? '文本发送失败');
    }
  }

  private async pullHostClipboard(): Promise<void> {
    if (this.clipBusy) {
      return;
    }
    Haptics.tap();
    this.touchActivity(false);
    this.clipBusy = true;
    try {
      const r = await this.api.rdClipboardGet();
      const txt: string = r.text !== undefined ? r.text : '';
      this.hostClipPreview = txt;
      if (txt === '') {
        Toast.info('电脑剪贴板当前没有文字');
      } else {
        await Clipboard.copy(txt);
        Toast.ok('已复制电脑剪贴板（' + String(txt.length) + ' 字）');
      }
    } catch (e) {
      Toast.err((e as Error).message ?? '读取电脑剪贴板失败');
    } finally {
      this.clipBusy = false;
    }
  }

  private async pushOnlyClipboard(): Promise<void> {
    const txt: string = this.textBuf;
    if (txt === '') {
      Toast.info('先输入要同步到电脑剪贴板的文字');
      return;
    }
    Haptics.tap();
    this.touchActivity(false);
    this.clipBusy = true;
    try {
      if (await this.api.rdClipboardSet(txt, false)) {
        this.hostClipPreview = txt;
        Toast.ok('已写入电脑剪贴板');
      } else {
        Toast.err('写入电脑剪贴板失败');
      }
    } catch (e) {
      Toast.err((e as Error).message ?? '写入电脑剪贴板失败');
    } finally {
      this.clipBusy = false;
    }
  }

  private async openWindowsSheet(): Promise<void> {
    Haptics.tap();
    this.touchActivity(false);
    this.winSheetOn = true;
    this.winLoading = true;
    try {
      const r: RdWindowsResp = await this.api.rdWindows();
      this.winList = r.windows !== undefined ? r.windows : [];
    } catch (e) {
      Toast.err((e as Error).message ?? '获取窗口列表失败');
      this.winList = [];
    } finally {
      this.winLoading = false;
    }
  }

  private async focusHostWindow(item: RdWindowItem): Promise<void> {
    Haptics.tap();
    this.touchActivity(true);
    this.winSheetOn = false;
    try {
      if (await this.api.rdFocusWindow(item.hwnd)) {
        Toast.ok('已切到：' + item.title);
        this.lastHash = '';
        this.scheduleNext(120);
      } else {
        Toast.err('切换窗口失败');
      }
    } catch (e) {
      Toast.err((e as Error).message ?? '切换窗口失败');
    }
  }

  private selectDisplay(idx: number): void {
    if (this.activeDisplay === idx) {
      return;
    }
    Haptics.tap();
    this.activeDisplay = idx;
    this.lastHash = '';
    this.resetZoom();
    this.touchActivity(true);
    this.scheduleNext(10);
  }

  private selectQuality(idx: number): void {
    if (this.qualityIdx === idx) {
      return;
    }
    Haptics.tap();
    this.qualityIdx = idx;
    this.lastHash = '';
    this.touchActivity(true);
    this.scheduleNext(10);
  }

  private displayTitle(idx: number): string {
    if (idx === -1) {
      return '全屏拼接';
    }
    for (let i = 0; i < this.monitors.length; i++) {
      if (this.monitors[i].index === idx) {
        return this.monitors[i].label;
      }
    }
    return '主屏 1';
  }

  private statusSummary(): string {
    if (this.framePm === undefined) {
      return '正在连接桌面画面...';
    }
    const modeTag: string = this.frameUnchanged ? '静止省流' : (String(this.frameMs) + 'ms');
    return String(this.screenW) + 'x' + String(this.screenH) + ' · ' + modeTag;
  }

  private controlHint(): string {
    if (!this.controlOn) {
      return '仅观看模式：双指捏合缩放画面，点击画面左上角解锁操控';
    }
    if (this.pointerMode) {
      return '指针模式：单指滑动移光标 · 轻点左键 · 长按拖拽 · 双指轻点右键 · 双指滚动';
    }
    return '触控模式：指哪点哪 · 长按右键 · 单指按住拖拽 · 双指滚轮或捏合缩放';
  }

  private chipBg(active: boolean): ResourceColor {
    if (active) {
      return Tokens.accent;
    }
    return this.hdsOn ? Tokens.glassBtnBg : Tokens.surface;
  }

  private chipBorder(active: boolean): string {
    if (active) {
      return Tokens.accent;
    }
    return this.hdsOn ? Tokens.glassBtnLine : Tokens.line;
  }

  @Builder
  private floatingGlassBg() {
    // 悬浮在深色画面之上的控制胶囊，使用受控雾面底与高对比文字
  }

  @Builder
  private cursorOverlay() {
    Path()
      .width(22)
      .height(22)
      .commands('M2 1 L2 18 L6.4 14.3 L8.7 19.8 L10.5 19 L8.2 13.5 L13 13.3 Z')
      .fill('#F210131A')
      .stroke('#FFFFFFFF')
      .strokeWidth(1.5)
      .position({ x: this.pointerOverlayX() - 2, y: this.pointerOverlayY() - 1 })
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private controlBadge() {
    Row({ space: 6 }) {
      SymbolGlyph(this.controlOn ? $r('sys.symbol.hand_tap_fill') : $r('sys.symbol.eye'))
        .fontSize(14)
        .fontColor([this.controlOn ? Tokens.accentInk : '#F5F7FB'])
      Text(this.controlOn ? '操控中' : '仅观看 · 点此解锁')
        .fontSize(Tokens.fsFoot)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.controlOn ? Tokens.accentInk : '#F5F7FB')
    }
    .padding({ left: 12, right: 12, top: 7, bottom: 7 })
    .borderRadius(Tokens.rPill)
    .backgroundColor(this.controlOn ? Tokens.accent : '#B810141C')
    .border({ width: 1, color: this.controlOn ? Tokens.accent : '#38FFFFFF' })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
    .onClick(() => {
      Haptics.toggle(!this.controlOn);
      this.controlOn = !this.controlOn;
      this.touchActivity(true);
    })
  }

  @Builder
  private fullscreenToolbar() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        this.controlBadge()
        if (this.zoom > 1.02) {
          Row({ space: 4 }) {
            Text(String(Math.round(this.zoom * 100)) + '%')
              .fontSize(11)
              .fontColor('#F5F7FB')
          }
          .padding({ left: 10, right: 10, top: 7, bottom: 7 })
          .borderRadius(Tokens.rPill)
          .backgroundColor('#B810141C')
          .border({ width: 1, color: '#38FFFFFF' })
          .onClick(() => {
            Haptics.tap();
            this.resetZoom();
          })
        }
        Blank()
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.slider_vertical_3'))
            .fontSize(14)
            .fontColor([this.fsToolsOpen ? Tokens.accentInk : '#F5F7FB'])
          Text(this.fsToolsOpen ? '收起' : '工具')
            .fontSize(Tokens.fsFoot)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.fsToolsOpen ? Tokens.accentInk : '#F5F7FB')
        }
        .padding({ left: 12, right: 12, top: 7, bottom: 7 })
        .borderRadius(Tokens.rPill)
        .backgroundColor(this.fsToolsOpen ? Tokens.accent : '#B810141C')
        .border({ width: 1, color: this.fsToolsOpen ? Tokens.accent : '#38FFFFFF' })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
        .onClick(() => {
          Haptics.tap();
          this.fsToolsOpen = !this.fsToolsOpen;
          this.touchActivity(false);
        })

        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.arrow_down_right_and_arrow_up_left'))
            .fontSize(14)
            .fontColor(['#F5F7FB'])
          Text('退出全屏')
            .fontSize(Tokens.fsFoot)
            .fontWeight(FontWeight.Medium)
            .fontColor('#F5F7FB')
        }
        .padding({ left: 12, right: 12, top: 7, bottom: 7 })
        .borderRadius(Tokens.rPill)
        .backgroundColor('#B810141C')
        .border({ width: 1, color: '#38FFFFFF' })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
        .onClick(() => {
          this.setFullscreen(false);
        })
      }
      .width('100%')

      if (this.fsToolsOpen) {
        Column({ space: 8 }) {
          Scroll() {
            Row({ space: 6 }) {
              Text(this.pointerMode ? '指针模式' : '触控模式')
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.accentInk)
                .backgroundColor(Tokens.accent)
                .borderRadius(Tokens.rPill)
                .padding({ left: 11, right: 11, top: 6, bottom: 6 })
                .onClick(() => {
                  Haptics.tap();
                  this.pointerMode = !this.pointerMode;
                  this.touchActivity(false);
                })

              Text('切窗口')
                .fontSize(11)
                .fontColor('#F5F7FB')
                .backgroundColor('#30FFFFFF')
                .borderRadius(Tokens.rPill)
                .padding({ left: 11, right: 11, top: 6, bottom: 6 })
                .onClick(() => {
                  void this.openWindowsSheet();
                })

              Text('文本/剪贴板')
                .fontSize(11)
                .fontColor('#F5F7FB')
                .backgroundColor('#30FFFFFF')
                .borderRadius(Tokens.rPill)
                .padding({ left: 11, right: 11, top: 6, bottom: 6 })
                .onClick(() => {
                  Haptics.tap();
                  this.clipSheetOn = true;
                  this.touchActivity(false);
                })

              if (this.monitors.length > 1) {
                ForEach(this.monitors, (m: RdMonitor) => {
                  Text(m.label)
                    .fontSize(11)
                    .fontColor(this.activeDisplay === m.index ? Tokens.accentInk : '#F5F7FB')
                    .backgroundColor(this.activeDisplay === m.index ? Tokens.accent : '#26FFFFFF')
                    .borderRadius(Tokens.rPill)
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .onClick(() => {
                      this.selectDisplay(m.index);
                    })
                }, (m: RdMonitor) => 'fs-mon-' + String(m.index))
              }

              ForEach(QUALITY_PRESETS, (qp: RdQualityPreset, idx: number) => {
                Text(qp.label)
                  .fontSize(11)
                  .fontColor(this.qualityIdx === idx ? Tokens.accentInk : '#F5F7FB')
                  .backgroundColor(this.qualityIdx === idx ? Tokens.accent : '#26FFFFFF')
                  .borderRadius(Tokens.rPill)
                  .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                  .onClick(() => {
                    this.selectQuality(idx);
                  })
              }, (qp: RdQualityPreset) => 'fs-q-' + qp.label)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')

          Scroll() {
            Row({ space: 6 }) {
              ForEach(FS_SHORTCUTS, (sc: RdShortcut) => {
                Text(sc.label)
                  .fontSize(11)
                  .fontColor('#F5F7FB')
                  .backgroundColor('#28FFFFFF')
                  .border({ width: 1, color: '#33FFFFFF' })
                  .borderRadius(Tokens.rPill)
                  .padding({ left: 11, right: 11, top: 5, bottom: 5 })
                  .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
                  .onClick(() => {
                    void this.sendKeys(sc.keys);
                  })
              }, (sc: RdShortcut) => 'fs-sc-' + sc.label)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        .borderRadius(Tokens.rCard)
        .backgroundColor('#D610141C')
        .border({ width: 1, color: '#33FFFFFF' })
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 10 })
  }

  @Builder
  private desktopCanvas() {
    Stack({ alignContent: Alignment.TopStart }) {
      Stack({ alignContent: Alignment.Center }) {
        if (this.framePm !== undefined) {
          Image(this.framePm)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .draggable(false)
            .translate({ x: this.panX, y: this.panY })
            .scale({ x: this.zoom, y: this.zoom, centerX: this.viewW / 2, centerY: this.viewH / 2 })
        }

        if (this.framePm === undefined && this.errMsg === '' && !this.secureDesktop) {
          Column({ space: 10 }) {
            LoadingProgress()
              .width(30)
              .height(30)
              .color(Tokens.accent)
            Text('正在连接电脑画面...')
              .fontSize(Tokens.fsBody)
              .fontColor('#C8D1E0')
          }
        }

        if (this.errMsg !== '' && this.framePm === undefined) {
          Column({ space: 10 }) {
            Text(this.errMsg)
              .fontSize(Tokens.fsBody)
              .fontColor('#FF8A8A')
              .textAlign(TextAlign.Center)
              .padding({ left: 20, right: 20 })
            Text('重新连接')
              .fontSize(Tokens.fsBody)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.accentInk)
              .backgroundColor(Tokens.accent)
              .borderRadius(Tokens.rPill)
              .padding({ left: 18, right: 18, top: 8, bottom: 8 })
              .onClick(() => {
                Haptics.tap();
                this.errMsg = '';
                this.lastHash = '';
                void this.bootstrap();
              })
          }
        }

        if (this.framePm !== undefined && this.curX >= 0 && this.curY >= 0) {
          this.cursorOverlay()
        }

        if (this.secureDesktop) {
          Column({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.lock_shield_fill'))
              .fontSize(26)
              .fontColor([Tokens.accent])
            Text('电脑当前处于锁屏或 UAC 安全桌面')
              .fontSize(Tokens.fsBody)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
            Text('Windows 系统禁止外部截取与操控安全桌面，解锁或确认弹窗后会自动恢复画面')
              .fontSize(Tokens.fsFoot)
              .fontColor('#C8D1E0')
              .textAlign(TextAlign.Center)
              .lineHeight(18)
          }
          .padding({ left: 18, right: 18, top: 14, bottom: 14 })
          .margin({ left: 20, right: 20 })
          .borderRadius(Tokens.rCard)
          .backgroundColor('#E010141C')
          .border({ width: 1, color: '#38FFFFFF' })
        }
      }
      .width('100%')
      .height('100%')

      if (this.fullscreen) {
        this.fullscreenToolbar()
      } else {
        Row({ space: 6 }) {
          this.controlBadge()
          Blank()
          if (this.zoom > 1.02) {
            Text('复原 ' + String(Math.round(this.zoom * 100)) + '%')
              .fontSize(11)
              .fontColor('#F5F7FB')
              .padding({ left: 10, right: 10, top: 7, bottom: 7 })
              .borderRadius(Tokens.rPill)
              .backgroundColor('#B810141C')
              .border({ width: 1, color: '#38FFFFFF' })
              .onClick(() => {
                Haptics.tap();
                this.resetZoom();
              })
          }
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 10 })
        .hitTestBehavior(HitTestMode.Transparent)
      }
    }
    .width('100%')
    .layoutWeight(1)
    .backgroundColor('#0B0E14')
    .borderRadius(this.fullscreen ? 0 : Tokens.rCard)
    .border(this.fullscreen ? { width: 0 } : { width: 1, color: Tokens.line })
    .clip(true)
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const w: number = Number(newArea.width);
      const h: number = Number(newArea.height);
      if (Number.isFinite(w) && Number.isFinite(h) && w > 0 && h > 0) {
        this.viewW = w;
        this.viewH = h;
      }
    })
    .onTouch((e: TouchEvent) => {
      this.touchActivity(false);
      if (e.type === TouchType.Down) {
        this.touchMoved = false;
        this.touchCount = this.touchCount + 1;
      } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
        this.touchCount = this.touchCount > 0 ? this.touchCount - 1 : 0;
      }
    })
    .gesture(
      GestureGroup(GestureMode.Parallel,
        TapGesture({ count: 2, fingers: 1 })
          .onAction((e: GestureEvent) => {
            if (this.inputLocked() || this.touchMoved) {
              return;
            }
            Haptics.tap();
            if (this.pointerMode) {
              const x: number = this.curX >= 0 ? this.curX : Math.round(this.screenW / 2);
              const y: number = this.curY >= 0 ? this.curY : Math.round(this.screenH / 2);
              void this.sendMouse('dclick', x, y);
            } else {
              const f: FingerInfo | undefined = e.fingerList[0];
              if (f !== undefined) {
                void this.sendMouse('dclick', this.mapX(f.localX), this.mapY(f.localY));
              }
            }
          }),
        TapGesture({ count: 1, fingers: 1 })
          .onAction((e: GestureEvent) => {
            if (this.inputLocked() || this.touchMoved) {
              return;
            }
            if (this.pointerMode) {
              const x: number = this.curX >= 0 ? this.curX : Math.round(this.screenW / 2);
              const y: number = this.curY >= 0 ? this.curY : Math.round(this.screenH / 2);
              void this.sendMouse('click', x, y);
            } else {
              const f: FingerInfo | undefined = e.fingerList[0];
              if (f !== undefined) {
                void this.sendMouse('click', this.mapX(f.localX), this.mapY(f.localY));
              }
            }
          }),
        TapGesture({ count: 1, fingers: 2 })
          .onAction(() => {
            if (this.inputLocked() || this.touchMoved) {
              return;
            }
            Haptics.tap();
            if (this.pointerMode) {
              const x: number = this.curX >= 0 ? this.curX : Math.round(this.screenW / 2);
              const y: number = this.curY >= 0 ? this.curY : Math.round(this.screenH / 2);
              void this.sendMouse('right', x, y);
            }
          }),
        LongPressGesture({ repeat: false, duration: 480 })
          .onAction((e: GestureEvent) => {
            if (this.inputLocked()) {
              return;
            }
            Haptics.tap();
            if (this.pointerMode) {
              const x: number = this.curX >= 0 ? this.curX : Math.round(this.screenW / 2);
              const y: number = this.curY >= 0 ? this.curY : Math.round(this.screenH / 2);
              this.dragBtn = true;
              void this.sendMouse('mdown', x, y);
            } else {
              const f: FingerInfo | undefined = e.fingerList[0];
              if (f !== undefined) {
                void this.sendMouse('right', this.mapX(f.localX), this.mapY(f.localY));
              }
            }
          }),
        PanGesture({ fingers: 1, distance: 7 })
          .onActionStart((e: GestureEvent) => {
            this.touchMoved = true;
            if (this.touchCount >= 2 || this.pinching) {
              return;
            }
            this.pan1OffX0 = e.offsetX;
            this.pan1OffY0 = e.offsetY;
            this.lastOffX = e.offsetX;
            this.lastOffY = e.offsetY;
            if (!this.controlOn) {
              if (this.zoom > 1.01) {
                this.viewPanning = true;
                this.pan1PX0 = this.panX;
                this.pan1PY0 = this.panY;
              }
              return;
            }
            if (this.pointerMode) {
              return;
            }
            const f: FingerInfo | undefined = e.fingerList[0];
            if (f !== undefined) {
              this.dragging = true;
              this.dragSeedLX = f.localX;
              this.dragSeedLY = f.localY;
              this.dragX = this.mapX(f.localX);
              this.dragY = this.mapY(f.localY);
              void this.sendMouse('mdown', this.dragX, this.dragY);
            }
          })
          .onActionUpdate((e: GestureEvent) => {
            if (this.touchCount >= 2 || this.pinching) {
              return;
            }
            if (this.viewPanning) {
              this.applyPan(
                this.pan1PX0 + (e.offsetX - this.pan1OffX0),
                this.pan1PY0 + (e.offsetY - this.pan1OffY0)
              );
              return;
            }
            if (!this.controlOn) {
              return;
            }
            if (this.pointerMode) {
              this.movePointerBy(e.offsetX - this.lastOffX, e.offsetY - this.lastOffY);
              this.lastOffX = e.offsetX;
              this.lastOffY = e.offsetY;
            } else if (this.dragging) {
              this.dragX = this.mapX(this.dragSeedLX + (e.offsetX - this.pan1OffX0));
              this.dragY = this.mapY(this.dragSeedLY + (e.offsetY - this.pan1OffY0));
              void this.sendMouse('move', this.dragX, this.dragY);
            }
          })
          .onActionEnd(() => {
            if (this.viewPanning) {
              this.viewPanning = false;
              return;
            }
            if (this.pointerMode) {
              if (this.dragBtn) {
                this.dragBtn = false;
                void this.sendMouse('mup', this.curX, this.curY);
              }
            } else if (this.dragging) {
              this.dragging = false;
              void this.sendMouse('mup', this.dragX, this.dragY);
            }
          })
      )
    )
    .parallelGesture(
      GestureGroup(GestureMode.Parallel,
        PinchGesture({ fingers: 2 })
          .onActionStart(() => {
            this.pinching = true;
            this.twoFingerMode = 0;
            this.viewPanning = false;
            if (this.dragging) {
              this.dragging = false;
              void this.sendMouse('mup', this.dragX, this.dragY);
            }
            this.pinchZoom0 = this.zoom;
            this.pinchPanX0 = this.panX;
            this.pinchPanY0 = this.panY;
          })
          .onActionUpdate((e: GestureEvent) => {
            if (!Number.isFinite(e.scale) || e.scale <= 0) {
              return;
            }
            if (this.twoFingerMode === 0 && Math.abs(e.scale - 1) > 0.06) {
              this.twoFingerMode = 2;
              this.touchMoved = true;
            }
            if (this.twoFingerMode !== 2) {
              return;
            }
            const fl: Array<FingerInfo> = e.fingerList;
            if (fl.length < 2) {
              return;
            }
            const f0: FingerInfo | undefined = fl[0];
            const f1: FingerInfo | undefined = fl[1];
            if (f0 === undefined || f1 === undefined) {
              return;
            }
            let z: number = this.pinchZoom0 * e.scale;
            z = z < 1 ? 1 : (z > 3.5 ? 3.5 : z);
            const gx: number = (f0.localX + f1.localX) / 2;
            const gy: number = (f0.localY + f1.localY) / 2;
            if (!Number.isFinite(gx) || !Number.isFinite(gy)) {
              return;
            }
            this.zoom = z;
            this.applyPan(
              this.pinchPanX0 + (gx - this.viewW / 2) * (this.pinchZoom0 - z),
              this.pinchPanY0 + (gy - this.viewH / 2) * (this.pinchZoom0 - z)
            );
          })
          .onActionEnd(() => {
            this.pinching = false;
            this.twoFingerMode = 0;
            if (this.zoom <= 1.01) {
              this.resetZoom();
            }
          }),
        PanGesture({ fingers: 2, distance: 3 })
          .onActionStart((e: GestureEvent) => {
            this.twoFingerMode = 0;
            this.pan2X0 = e.offsetX;
            this.pan2Y0 = e.offsetY;
            this.pan2LastY = e.offsetY;
            this.pan2Fit = this.fitScale() > 0.01 ? this.fitScale() : 1;
            this.pan2PX0 = this.panX;
            this.pan2PY0 = this.panY;
          })
          .onActionUpdate((e: GestureEvent) => {
            if (this.twoFingerMode === 0 && (Math.abs(e.offsetX) > 8 || Math.abs(e.offsetY) > 8)) {
              this.twoFingerMode = 1;
              this.touchMoved = true;
            }
            if (this.twoFingerMode !== 1) {
              return;
            }
            if (this.zoom > 1.01) {
              this.applyPan(
                this.pan2PX0 + (e.offsetX - this.pan2X0),
                this.pan2PY0 + (e.offsetY - this.pan2Y0)
              );
              return;
            }
            if (!this.controlOn) {
              return;
            }
            this.wheelAcc += (e.offsetY - this.pan2LastY) / this.pan2Fit;
            this.pan2LastY = e.offsetY;
            while (this.wheelAcc >= WHEEL_NOTCH || this.wheelAcc <= -WHEEL_NOTCH) {
              if (this.wheelAcc >= WHEEL_NOTCH) {
                this.wheelAcc -= WHEEL_NOTCH;
                void this.sendMouse('wheel', 0, 0, 120);
              } else {
                this.wheelAcc += WHEEL_NOTCH;
                void this.sendMouse('wheel', 0, 0, -120);
              }
            }
          })
          .onActionEnd(() => {
            this.wheelAcc = 0;
            this.twoFingerMode = 0;
          }),
        // 占位消费双指长按，避免触发系统识屏拦截远程桌面手势
        LongPressGesture({ fingers: 2, repeat: false, duration: 400 })
          .onAction(() => {
          })
      )
    )
  }

  @Builder
  private windowsSheetContent() {
    Column({ space: 12 }) {
      Row() {
        Text('电脑窗口快速切换')
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.fg)
          .layoutWeight(1)
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise'))
            .fontSize(16)
            .fontColor([Tokens.dim])
        }
        .width(34)
        .height(34)
        .borderRadius(Tokens.rPill)
        .backgroundColor(Mat.subCardBg(this.hdsOn))
        .border(Mat.subCardBorder(this.hdsOn))
        .margin({ right: 8 })
        .onClick(() => {
          void this.openWindowsSheet();
        })
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(15)
            .fontColor([Tokens.dim])
        }
        .width(34)
        .height(34)
        .borderRadius(Tokens.rPill)
        .backgroundColor(Mat.subCardBg(this.hdsOn))
        .border(Mat.subCardBorder(this.hdsOn))
        .onClick(() => {
          this.winSheetOn = false;
        })
      }
      .width('100%')

      if (this.winLoading) {
        Row() {
          InlineLoadingPill({ label: '正在读取电脑运行中窗口...' })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 24, bottom: 24 })
      } else if (this.winList.length === 0) {
        Text('未检测到可切换的可见窗口')
          .fontSize(Tokens.fsBody)
          .fontColor(Tokens.dim2)
          .padding({ top: 24, bottom: 24 })
      } else {
        Scroll() {
          Column({ space: 8 }) {
            ForEach(this.winList, (item: RdWindowItem) => {
              Row({ space: 10 }) {
                Row()
                  .width(8)
                  .height(8)
                  .borderRadius(4)
                  .backgroundColor(item.active ? Tokens.accent : Tokens.dim2)
                Column({ space: 2 }) {
                  Text(item.title)
                    .fontSize(Tokens.fsBody)
                    .fontWeight(item.active ? FontWeight.Medium : FontWeight.Normal)
                    .fontColor(Tokens.fg)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text((item.process !== '' ? item.process : '应用') +
                    (item.active ? ' · 当前前台' : (item.minimized ? ' · 已最小化' : '')))
                    .fontSize(Tokens.fsFoot)
                    .fontColor(Tokens.dim2)
                    .maxLines(1)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                SymbolGlyph($r('sys.symbol.chevron_right'))
                  .fontSize(14)
                  .fontColor([Tokens.dim2])
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 12, bottom: 12 })
              .borderRadius(Tokens.rRow)
              .backgroundColor(Mat.subCardBg(this.hdsOn))
              .border(Mat.subCardBorder(this.hdsOn))
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
              .onClick(() => {
                void this.focusHostWindow(item);
              })
            }, (item: RdWindowItem) => item.hwnd)
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 360 })
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 18, bottom: this.bottomInset + 18 })
  }

  @Builder
  private clipboardSheetContent() {
    Column({ space: 12 }) {
      Row() {
        Text('文本输入与双向剪贴板')
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.fg)
          .layoutWeight(1)
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(15)
            .fontColor([Tokens.dim])
        }
        .width(34)
        .height(34)
        .borderRadius(Tokens.rPill)
        .backgroundColor(Mat.subCardBg(this.hdsOn))
        .border(Mat.subCardBorder(this.hdsOn))
        .onClick(() => {
          this.clipSheetOn = false;
        })
      }
      .width('100%')

      TextArea({ text: this.textBuf, placeholder: '输入或粘贴要发送到电脑的文字...' })
        .fontSize(Tokens.fsBody)
        .fontColor(Tokens.fg)
        .placeholderColor(Tokens.dim2)
        .backgroundColor(Mat.subCardBg(this.hdsOn))
        .border(Mat.subCardBorder(this.hdsOn))
        .borderRadius(Tokens.rRow)
        .height(92)
        .width('100%')
        .padding(12)
        .onChange((v: string) => {
          this.textBuf = v;
        })

      Row({ space: 8 }) {
        Text('粘贴到电脑')
          .fontSize(Tokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.textBuf.trim() === '' ? Tokens.dim2 : Tokens.accentInk)
          .backgroundColor(this.textBuf.trim() === '' ? Mat.subCardBg(this.hdsOn) : Tokens.accent)
          .borderRadius(Tokens.rPill)
          .padding({ left: 14, right: 14, top: 10, bottom: 10 })
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            void this.sendText(true);
          })
        Text('逐字输入')
          .fontSize(Tokens.fsBody)
          .fontColor(Tokens.fg)
          .backgroundColor(Mat.subCardBg(this.hdsOn))
          .border(Mat.subCardBorder(this.hdsOn))
          .borderRadius(Tokens.rPill)
          .padding({ left: 14, right: 14, top: 10, bottom: 10 })
          .onClick(() => {
            void this.sendText(false);
          })
        Text('仅写剪贴板')
          .fontSize(Tokens.fsBody)
          .fontColor(Tokens.fg)
          .backgroundColor(Mat.subCardBg(this.hdsOn))
          .border(Mat.subCardBorder(this.hdsOn))
          .borderRadius(Tokens.rPill)
          .padding({ left: 14, right: 14, top: 10, bottom: 10 })
          .onClick(() => {
            void this.pushOnlyClipboard();
          })
      }
      .width('100%')

      Row({ space: 10 }) {
        Column({ space: 2 }) {
          Text('获取电脑剪贴板')
            .fontSize(Tokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.fg)
          Text(this.hostClipPreview !== ''
            ? ('最近拉取：' + this.hostClipPreview.replace(/\s+/g, ' ').slice(0, 48))
            : '读取电脑当前剪贴板文字并同步到手机剪贴板')
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.dim2)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text(this.clipBusy ? '读取中...' : '拉取')
          .fontSize(Tokens.fsFoot)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.accent)
          .backgroundColor(Tokens.accentSoft)
          .borderRadius(Tokens.rPill)
          .padding({ left: 14, right: 14, top: 7, bottom: 7 })
          .onClick(() => {
            void this.pullHostClipboard();
          })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .borderRadius(Tokens.rRow)
      .backgroundColor(Mat.subCardBg(this.hdsOn))
      .border(Mat.subCardBorder(this.hdsOn))
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 18, bottom: this.bottomInset + 18 })
  }

  @Builder
  private disabledGuideView(outdated: boolean) {
    Column({ space: 14 }) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph($r('sys.symbol.lock_shield_fill'))
          .fontSize(34)
          .fontColor([Tokens.accent])
      }
      .width(64)
      .height(64)
      .borderRadius(20)
      .backgroundColor(Tokens.accentSoft)

      Text(outdated ? '请更新电脑端网关插件' : '电脑端未开启远程桌面')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(Tokens.fg)

      Text(outdated
        ? '当前连接的电脑端网关版本尚不支持远程桌面，请更新电脑端 dsh-mobile-connect 插件后重试。'
        : '出于安全考虑，远程桌面默认关闭。请在电脑端打开 DSH -> 设置 -> Agent Mobile，手动开启「允许远程桌面」开关后再点下方重新检测。')
        .fontSize(Tokens.fsBody)
        .fontColor(Tokens.dim)
        .lineHeight(22)
        .textAlign(TextAlign.Center)
        .constraintSize({ maxWidth: 320 })

      Text('重新检测')
        .fontSize(Tokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor(Tokens.accentInk)
        .backgroundColor(Tokens.accent)
        .borderRadius(Tokens.rPill)
        .padding({ left: 26, right: 26, top: 11, bottom: 11 })
        .margin({ top: 6 })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.95 })
        .onClick(() => {
          Haptics.tap();
          void this.bootstrap();
        })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 24, right: 24, bottom: 48 })
  }

  @Builder
  private portraitControls() {
    // 顶部控制条：分辨率状态 + 横屏全屏 + 窗口切换 + 剪贴板
    Row({ space: 6 }) {
      Text(this.statusSummary())
        .fontSize(Tokens.fsFoot)
        .fontColor(Tokens.dim2)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      Row({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.square_grid_2x2'))
          .fontSize(13)
          .fontColor([Tokens.fg])
        Text('窗口')
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.fg)
      }
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(Tokens.rPill)
      .backgroundColor(this.chipBg(false))
      .border({ width: 1, color: this.chipBorder(false) })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
      .onClick(() => {
        void this.openWindowsSheet();
      })

      Row({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.doc_text_fill'))
          .fontSize(13)
          .fontColor([Tokens.fg])
        Text('剪贴板')
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.fg)
      }
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(Tokens.rPill)
      .backgroundColor(this.chipBg(false))
      .border({ width: 1, color: this.chipBorder(false) })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
      .onClick(() => {
        Haptics.tap();
        this.clipSheetOn = true;
        this.touchActivity(false);
      })

      Row({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.arrow_up_left_and_arrow_down_right'))
          .fontSize(13)
          .fontColor([Tokens.accentInk])
        Text('横屏')
          .fontSize(Tokens.fsFoot)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.accentInk)
      }
      .padding({ left: 11, right: 11, top: 6, bottom: 6 })
      .borderRadius(Tokens.rPill)
      .backgroundColor(Tokens.accent)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
      .onClick(() => {
        this.setFullscreen(true);
      })
    }
    .width('100%')
    .margin({ bottom: 6 })

    // 第二行：操控模式 + 显示器切换（多屏时展示）+ 画质档位
    Scroll() {
      Row({ space: 6 }) {
        Text('指针')
          .fontSize(Tokens.fsFoot)
          .fontWeight(this.pointerMode ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.pointerMode ? Tokens.accentInk : Tokens.dim)
          .backgroundColor(this.chipBg(this.pointerMode))
          .border({ width: 1, color: this.chipBorder(this.pointerMode) })
          .borderRadius(Tokens.rPill)
          .padding({ left: 11, right: 11, top: 5, bottom: 5 })
          .onClick(() => {
            if (!this.pointerMode) {
              Haptics.tap();
              this.pointerMode = true;
            }
          })

        Text('触控')
          .fontSize(Tokens.fsFoot)
          .fontWeight(!this.pointerMode ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(!this.pointerMode ? Tokens.accentInk : Tokens.dim)
          .backgroundColor(this.chipBg(!this.pointerMode))
          .border({ width: 1, color: this.chipBorder(!this.pointerMode) })
          .borderRadius(Tokens.rPill)
          .padding({ left: 11, right: 11, top: 5, bottom: 5 })
          .onClick(() => {
            if (this.pointerMode) {
              Haptics.tap();
              this.pointerMode = false;
            }
          })

        if (this.monitors.length > 1) {
          Row().width(1).height(14).backgroundColor(Tokens.line).margin({ left: 2, right: 2 })
          ForEach(this.monitors, (m: RdMonitor) => {
            Text(m.label)
              .fontSize(Tokens.fsFoot)
              .fontWeight(this.activeDisplay === m.index ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.activeDisplay === m.index ? Tokens.accentInk : Tokens.dim)
              .backgroundColor(this.chipBg(this.activeDisplay === m.index))
              .border({ width: 1, color: this.chipBorder(this.activeDisplay === m.index) })
              .borderRadius(Tokens.rPill)
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              .onClick(() => {
                this.selectDisplay(m.index);
              })
          }, (m: RdMonitor) => 'mon-' + String(m.index))

          Text('全部')
            .fontSize(Tokens.fsFoot)
            .fontWeight(this.activeDisplay === -1 ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.activeDisplay === -1 ? Tokens.accentInk : Tokens.dim)
            .backgroundColor(this.chipBg(this.activeDisplay === -1))
            .border({ width: 1, color: this.chipBorder(this.activeDisplay === -1) })
            .borderRadius(Tokens.rPill)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .onClick(() => {
              this.selectDisplay(-1);
            })
        }

        Row().width(1).height(14).backgroundColor(Tokens.line).margin({ left: 2, right: 2 })

        ForEach(QUALITY_PRESETS, (qp: RdQualityPreset, idx: number) => {
          Text(qp.label)
            .fontSize(Tokens.fsFoot)
            .fontWeight(this.qualityIdx === idx ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.qualityIdx === idx ? Tokens.accentInk : Tokens.dim)
            .backgroundColor(this.chipBg(this.qualityIdx === idx))
            .border({ width: 1, color: this.chipBorder(this.qualityIdx === idx) })
            .borderRadius(Tokens.rPill)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .onClick(() => {
              this.selectQuality(idx);
            })
        }, (qp: RdQualityPreset) => 'q-' + qp.label)
      }
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .margin({ bottom: 6 })

    Text(this.controlHint())
      .fontSize(11)
      .fontColor(Tokens.dim2)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .width('100%')
      .margin({ bottom: 8 })
  }

  @Builder
  private portraitBottomBar() {
    // 快捷键横滚栏
    Scroll() {
      Row({ space: 7 }) {
        ForEach(SHORTCUTS, (sc: RdShortcut) => {
          Text(sc.label)
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.dim)
            .backgroundColor(this.chipBg(false))
            .border({ width: 1, color: this.chipBorder(false) })
            .borderRadius(Tokens.rPill)
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
            .onClick(() => {
              void this.sendKeys(sc.keys);
            })
        }, (sc: RdShortcut) => 'sc-' + sc.label)
      }
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(34)
    .margin({ top: 8 })

    // 底部快速发送栏（支持粘贴模式与逐字输入切换）
    Row({ space: 8 }) {
      Text(this.pasteMode ? '粘贴' : '打字')
        .fontSize(11)
        .fontWeight(FontWeight.Medium)
        .fontColor(Tokens.accent)
        .backgroundColor(Tokens.accentSoft)
        .borderRadius(Tokens.rPill)
        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
        .onClick(() => {
          Haptics.tap();
          this.pasteMode = !this.pasteMode;
        })

      TextInput({ text: this.textBuf, placeholder: this.pasteMode ? '输入后一键粘贴到电脑...' : '逐字键入到电脑...' })
        .fontSize(Tokens.fsBody)
        .fontColor(Tokens.fg)
        .placeholderColor(Tokens.dim2)
        .backgroundColor(Mat.subCardBg(this.hdsOn))
        .border(Mat.subCardBorder(this.hdsOn))
        .borderRadius(Tokens.rPill)
        .height(40)
        .padding({ left: 14, right: 12 })
        .layoutWeight(1)
        .onChange((v: string) => {
          this.textBuf = v;
        })
        .onSubmit(() => {
          void this.sendText(this.pasteMode);
        })

      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph($r('sys.symbol.paperplane_fill'))
          .fontSize(17)
          .fontColor([this.textBuf.trim() === '' ? Tokens.dim2 : Tokens.accentInk])
      }
      .width(40)
      .height(40)
      .borderRadius(Tokens.rPill)
      .backgroundColor(this.textBuf.trim() === '' ? Mat.subCardBg(this.hdsOn) : Tokens.accent)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
      .onClick(() => {
        void this.sendText(this.pasteMode);
      })
    }
    .width('100%')
    .margin({ top: 8 })
  }

  build() {
    Column() {
      if (this.phase === 'init') {
        Column() {
          PageLoadingState({ label: '正在连接电脑远程桌面...' })
        }
        .width('100%')
        .layoutWeight(1)
      } else if (this.phase === 'disabled' || this.phase === 'outdated') {
        this.disabledGuideView(this.phase === 'outdated')
      } else if (this.phase === 'error' && this.framePm === undefined) {
        Column({ space: 12 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle_fill'))
            .fontSize(32)
            .fontColor([Tokens.err])
          Text(this.errMsg !== '' ? this.errMsg : '无法连接电脑远程桌面')
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.dim)
            .textAlign(TextAlign.Center)
            .padding({ left: 24, right: 24 })
          Text('重试')
            .fontSize(Tokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.accentInk)
            .backgroundColor(Tokens.accent)
            .borderRadius(Tokens.rPill)
            .padding({ left: 24, right: 24, top: 10, bottom: 10 })
            .onClick(() => {
              Haptics.tap();
              void this.bootstrap();
            })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        if (!this.fullscreen) {
          this.portraitControls()
        }
        this.desktopCanvas()
        if (!this.fullscreen) {
          this.portraitBottomBar()
        }
      }

      // 独立 0x0 锚点：窗口切换半模态（严禁多 bindSheet 共享宿主）
      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.winSheetOn, this.windowsSheetContent(),
          Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => {
            this.winSheetOn = false;
          }))

      // 独立 0x0 锚点：文本与剪贴板半模态
      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.clipSheetOn, this.clipboardSheetContent(),
          Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => {
            this.clipSheetOn = false;
          }))
    }
    .width('100%')
    .height('100%')
    .padding({
      top: this.fullscreen ? 0 : this.topPad,
      left: this.fullscreen ? 0 : 14,
      right: this.fullscreen ? 0 : 14,
      bottom: this.fullscreen ? 0 : this.bottomInset + 8
    })
  }
}
