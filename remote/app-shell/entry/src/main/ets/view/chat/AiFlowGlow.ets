import { displaySync } from '@kit.ArkGraphics2D';

/**
 * 底部输入框专属 AI 思考流光特效引擎（5 套多色配色方案 × 5 种液态流体动效 = 25 种组合）：
 * - 基于 HarmonyOS 原生 Canvas + ArkGraphics2D displaySync 30fps 帧同步驱动，彻底根治
 *   .overlay() + animateTo(iterations: -1) 在父组件刷态时被中途打断锁死静止的问题；
 * - 显式绑定 expectedFrameRateRange = { min: 0, max: 60, expected: 30 }，兼顾丝滑流动与 LTPO 功耗安全；
 * - 切后台自动停帧、回前台自动续播，组件销毁完整释放 displaySync 与定时回退；
 * - 5 套深浅双标定多色方案（极光海韵 / 暮光星云 / 琥珀日落 / 翡翠流萤 / 樱落棱镜）× 5 种流体动效
 *   （双边游弋极光 / 同心水波涟漪 / 斜向焦散扫光 / 液态极光波浪 / 双轨环绕追光）+ 旋转棱彩流光描边。
 */

export const AI_FLOW_PALETTE_COUNT: number = 5;
export const AI_FLOW_MOTION_COUNT: number = 5;
export const AI_FLOW_VARIANT_COUNT: number = AI_FLOW_PALETTE_COUNT * AI_FLOW_MOTION_COUNT;

const GLOW_FRAME_RATE: ExpectedFrameRateRange = { min: 0, max: 60, expected: 30 };

interface Rgb {
  r: number;
  g: number;
  b: number;
}

interface GlowPalette {
  c1: Rgb;
  c2: Rgb;
  c3: Rgb;
}

interface Point2D {
  x: number;
  y: number;
}

const DARK_PALETTES: GlowPalette[] = [
  // 0: 冰川晴空（清透浅蓝 · 冰川青 · 柔雾靛）
  { c1: { r: 108, g: 186, b: 255 }, c2: { r: 86, g: 228, b: 242 }, c3: { r: 158, g: 182, b: 255 } },
  // 1: 薄荷青柠（嫩薄荷 · 清泉青 · 晴空蓝）
  { c1: { r: 94, g: 234, b: 194 }, c2: { r: 102, g: 226, b: 236 }, c3: { r: 126, g: 206, b: 255 } },
  // 2: 晨曦蜜桃（柔和杏桃 · 暖蜜糖 · 淡粉橘）
  { c1: { r: 255, g: 186, b: 142 }, c2: { r: 255, g: 214, b: 146 }, c3: { r: 255, g: 164, b: 186 } },
  // 3: 晴岚薰衣草（淡紫藤 · 云雾蓝 · 浅丁香）
  { c1: { r: 184, g: 168, b: 255 }, c2: { r: 138, g: 208, b: 255 }, c3: { r: 224, g: 180, b: 255 } },
  // 4: 淡樱微风（樱瓣粉 · 冰熏紫 · 晴水蓝）
  { c1: { r: 255, g: 170, b: 202 }, c2: { r: 196, g: 178, b: 255 }, c3: { r: 124, g: 214, b: 255 } }
];

const LIGHT_PALETTES: GlowPalette[] = [
  // 0: 冰川晴空
  { c1: { r: 82, g: 168, b: 255 }, c2: { r: 56, g: 210, b: 226 }, c3: { r: 134, g: 162, b: 255 } },
  // 1: 薄荷青柠
  { c1: { r: 64, g: 214, b: 172 }, c2: { r: 72, g: 208, b: 218 }, c3: { r: 100, g: 192, b: 255 } },
  // 2: 晨曦蜜桃
  { c1: { r: 255, g: 168, b: 120 }, c2: { r: 255, g: 200, b: 122 }, c3: { r: 255, g: 148, b: 172 } },
  // 3: 晴岚薰衣草
  { c1: { r: 158, g: 144, b: 252 }, c2: { r: 112, g: 190, b: 255 }, c3: { r: 208, g: 158, b: 252 } },
  // 4: 淡樱微风
  { c1: { r: 252, g: 150, b: 188 }, c2: { r: 178, g: 158, b: 252 }, c3: { r: 98, g: 200, b: 252 } }
];

function rgba(c: Rgb, a: number): string {
  const clamped: number = a < 0 ? 0 : (a > 1 ? 1 : a);
  return 'rgba(' + String(c.r) + ',' + String(c.g) + ',' + String(c.b) + ',' + clamped.toFixed(3) + ')';
}

function paletteOf(idx: number, dark: boolean): GlowPalette {
  const safe: number = ((idx % AI_FLOW_PALETTE_COUNT) + AI_FLOW_PALETTE_COUNT) % AI_FLOW_PALETTE_COUNT;
  return dark ? DARK_PALETTES[safe] : LIGHT_PALETTES[safe];
}

function traceRoundedRect(ctx: CanvasRenderingContext2D, x: number, y: number, w: number, h: number, r: number): void {
  const rr: number = Math.max(0, Math.min(r, w * 0.5, h * 0.5));
  ctx.beginPath();
  ctx.moveTo(x + rr, y);
  ctx.lineTo(x + w - rr, y);
  ctx.arcTo(x + w, y, x + w, y + rr, rr);
  ctx.lineTo(x + w, y + h - rr);
  ctx.arcTo(x + w, y + h, x + w - rr, y + h, rr);
  ctx.lineTo(x + rr, y + h);
  ctx.arcTo(x, y + h, x, y + h - rr, rr);
  ctx.lineTo(x, y + rr);
  ctx.arcTo(x, y, x + rr, y, rr);
  ctx.closePath();
}

/** 沿圆角矩形内周界按归一化弧长 u ∈ [0, 1) 采样坐标，供双轨环绕追光使用。 */
function sampleRoundedPerimeter(uRaw: number, w: number, h: number, r: number, inset: number): Point2D {
  const x0: number = inset;
  const y0: number = inset;
  const bw: number = Math.max(4, w - inset * 2);
  const bh: number = Math.max(4, h - inset * 2);
  const rr: number = Math.max(2, Math.min(r - inset * 0.5, bw * 0.5, bh * 0.5));
  const topLen: number = Math.max(0, bw - rr * 2);
  const sideLen: number = Math.max(0, bh - rr * 2);
  const arcLen: number = Math.PI * 0.5 * rr;
  const total: number = (topLen + sideLen) * 2 + arcLen * 4;
  let u: number = uRaw % 1;
  if (u < 0) u += 1;
  let d: number = u * total;

  // 上边
  if (d <= topLen) {
    return { x: x0 + rr + d, y: y0 };
  }
  d -= topLen;
  // 右上圆弧
  if (d <= arcLen) {
    const a: number = -Math.PI * 0.5 + (d / arcLen) * (Math.PI * 0.5);
    return { x: x0 + bw - rr + Math.cos(a) * rr, y: y0 + rr + Math.sin(a) * rr };
  }
  d -= arcLen;
  // 右边
  if (d <= sideLen) {
    return { x: x0 + bw, y: y0 + rr + d };
  }
  d -= sideLen;
  // 右下圆弧
  if (d <= arcLen) {
    const a: number = (d / arcLen) * (Math.PI * 0.5);
    return { x: x0 + bw - rr + Math.cos(a) * rr, y: y0 + bh - rr + Math.sin(a) * rr };
  }
  d -= arcLen;
  // 下边
  if (d <= topLen) {
    return { x: x0 + bw - rr - d, y: y0 + bh };
  }
  d -= topLen;
  // 左下圆弧
  if (d <= arcLen) {
    const a: number = Math.PI * 0.5 + (d / arcLen) * (Math.PI * 0.5);
    return { x: x0 + rr + Math.cos(a) * rr, y: y0 + bh - rr + Math.sin(a) * rr };
  }
  d -= arcLen;
  // 左边
  if (d <= sideLen) {
    return { x: x0, y: y0 + bh - rr - d };
  }
  d -= sideLen;
  // 左上圆弧
  const a: number = Math.PI + (d / arcLen) * (Math.PI * 0.5);
  return { x: x0 + rr + Math.cos(a) * rr, y: y0 + rr + Math.sin(a) * rr };
}

function drawSoftOrb(
  ctx: CanvasRenderingContext2D,
  cx: number,
  cy: number,
  rad: number,
  cInner: Rgb,
  cOuter: Rgb,
  aInner: number,
  aMid: number
): void {
  const safeR: number = rad > 4 ? rad : 4;
  const g: CanvasGradient = ctx.createRadialGradient(cx, cy, 0, cx, cy, safeR);
  g.addColorStop(0.0, rgba(cInner, aInner));
  g.addColorStop(0.5, rgba(cOuter, aMid));
  g.addColorStop(1.0, rgba(cOuter, 0));
  ctx.fillStyle = g;
  ctx.beginPath();
  ctx.arc(cx, cy, safeR, 0, Math.PI * 2);
  ctx.fill();
}

/** 在 0..24 的 25 种组合中为下一轮 AI 思考挑选不同配色且不同动效的新特效。 */
export function pickNextAiFlowVariant(prev: number): number {
  const seed: number = Date.now();
  if (prev < 0 || prev >= AI_FLOW_VARIANT_COUNT) {
    return seed % AI_FLOW_VARIANT_COUNT;
  }
  const prevP: number = Math.floor(prev / AI_FLOW_MOTION_COUNT) % AI_FLOW_PALETTE_COUNT;
  const prevM: number = prev % AI_FLOW_MOTION_COUNT;
  const stepP: number = 1 + (seed % (AI_FLOW_PALETTE_COUNT - 1));
  const stepM: number = 1 + (Math.floor(seed / 7) % (AI_FLOW_MOTION_COUNT - 1));
  const nextP: number = (prevP + stepP) % AI_FLOW_PALETTE_COUNT;
  const nextM: number = (prevM + stepM) % AI_FLOW_MOTION_COUNT;
  return nextP * AI_FLOW_MOTION_COUNT + nextM;
}

@Component
export struct AiFlowGlow {
  @Prop radius: number = 18;
  @Prop glowOpacity: number = 0.92;
  @Prop variant: number = 0;
  @Prop boxH: number = 104;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('appFg') @Watch('onFgChange') appFg: boolean = true;

  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private canvasCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private canvasReady: boolean = false;
  private alive: boolean = false;
  private startMs: number = 0;
  private ds: displaySync.DisplaySync | null = null;
  private fallbackTimer: number = -1;
  private lastDrawMs: number = 0;
  private frameCb: ((info: displaySync.IntervalInfo) => void) | null = null;

  aboutToAppear(): void {
    this.alive = true;
    this.startMs = Date.now();
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.canvasReady = false;
    this.stopLoop();
  }

  private onFgChange(): void {
    if (!this.alive || !this.canvasReady) {
      return;
    }
    if (this.appFg) {
      this.startLoop();
    } else {
      this.stopLoop();
    }
  }

  private paletteIdx(): number {
    const safe: number = ((Math.floor(this.variant) % AI_FLOW_VARIANT_COUNT) + AI_FLOW_VARIANT_COUNT) % AI_FLOW_VARIANT_COUNT;
    return Math.floor(safe / AI_FLOW_MOTION_COUNT) % AI_FLOW_PALETTE_COUNT;
  }

  private motionIdx(): number {
    const safe: number = ((Math.floor(this.variant) % AI_FLOW_VARIANT_COUNT) + AI_FLOW_VARIANT_COUNT) % AI_FLOW_VARIANT_COUNT;
    return safe % AI_FLOW_MOTION_COUNT;
  }

  private startLoop(): void {
    if (!this.alive || !this.canvasReady || !this.appFg) {
      return;
    }
    if (this.ds !== null || this.fallbackTimer >= 0) {
      return;
    }
    // 立即绘制首帧，确保挂载瞬间可见
    this.renderNow();
    try {
      const sync: displaySync.DisplaySync = displaySync.create();
      sync.setExpectedFrameRateRange(GLOW_FRAME_RATE);
      const cb = (_info: displaySync.IntervalInfo): void => {
        if (!this.alive || !this.canvasReady || !this.appFg) {
          return;
        }
        const now: number = Date.now();
        // 保险限频 <= 33fps，防止高刷屏过度绘制
        if (now - this.lastDrawMs < 28) {
          return;
        }
        this.renderNow();
      };
      this.frameCb = cb;
      sync.on('frame', cb);
      sync.start();
      this.ds = sync;
      return;
    } catch (_e) {
      this.ds = null;
      this.frameCb = null;
    }
    this.fallbackTimer = setInterval(() => {
      if (this.alive && this.canvasReady && this.appFg) {
        this.renderNow();
      }
    }, 33);
  }

  private stopLoop(): void {
    if (this.ds !== null) {
      try {
        if (this.frameCb !== null) {
          this.ds.off('frame', this.frameCb);
        } else {
          this.ds.off('frame');
        }
      } catch (_e) {}
      try {
        this.ds.stop();
      } catch (_e2) {}
      this.ds = null;
      this.frameCb = null;
    }
    if (this.fallbackTimer >= 0) {
      clearInterval(this.fallbackTimer);
      this.fallbackTimer = -1;
    }
  }

  private renderNow(): void {
    const ctx: CanvasRenderingContext2D = this.canvasCtx;
    const w: number = ctx.width;
    const h: number = ctx.height;
    if (w <= 4 || h <= 4) {
      return;
    }
    const now: number = Date.now();
    this.lastDrawMs = now;
    const t: number = (now - this.startMs) * 0.001;
    const dark: boolean = this.themeDark;
    const p: GlowPalette = paletteOf(this.paletteIdx(), dark);
    const motion: number = this.motionIdx();
    const r: number = this.radius;

    ctx.save();
    ctx.clearRect(0, 0, w, h);
    traceRoundedRect(ctx, 0, 0, w, h, r);
    ctx.clip();

    if (motion === 0) {
      this.drawDualEdgeAurora(ctx, w, h, t, p, dark);
    } else if (motion === 1) {
      this.drawConcentricRipples(ctx, w, h, t, p, dark);
    } else if (motion === 2) {
      this.drawDiagonalCaustic(ctx, w, h, t, p, dark);
    } else if (motion === 3) {
      this.drawLiquidWaves(ctx, w, h, t, p, dark);
    } else {
      this.drawPerimeterCometChase(ctx, w, h, r, t, p, dark);
    }

    // 统一动态旋转棱彩描边（五套动效均带柔和流动边界高光）
    this.drawFlowingPrismBorder(ctx, w, h, r, t, p, dark);
    ctx.restore();
  }

  // 动效 0：双边游弋极光（清透三源利萨如轨道交融流光）
  private drawDualEdgeAurora(
    ctx: CanvasRenderingContext2D,
    w: number,
    h: number,
    t: number,
    p: GlowPalette,
    dark: boolean
  ): void {
    const aScale: number = dark ? 0.56 : 0.52;
    const sweep: number = Math.sin(t * 0.9) * w * 0.25;
    const bg: CanvasGradient = ctx.createLinearGradient(sweep, 0, w + sweep, h);
    bg.addColorStop(0.0, rgba(p.c1, 0.16 * aScale));
    bg.addColorStop(0.5, rgba(p.c2, 0.06 * aScale));
    bg.addColorStop(1.0, rgba(p.c3, 0.16 * aScale));
    ctx.fillStyle = bg;
    ctx.fillRect(0, 0, w, h);

    const orbR: number = Math.max(w * 0.42, h * 1.15);
    const x1: number = w * (0.5 + 0.44 * Math.sin(t * 1.35));
    const y1: number = h * (0.48 + 0.34 * Math.cos(t * 0.95));
    drawSoftOrb(ctx, x1, y1, orbR, p.c1, p.c2, 0.50 * aScale, 0.22 * aScale);

    const x2: number = w * (0.5 - 0.44 * Math.sin(t * 1.15 + 1.4));
    const y2: number = h * (0.52 + 0.34 * Math.sin(t * 0.85 + 0.7));
    drawSoftOrb(ctx, x2, y2, orbR * 0.96, p.c2, p.c3, 0.48 * aScale, 0.20 * aScale);

    const x3: number = w * (0.5 + 0.36 * Math.cos(t * 1.55 + 2.3));
    const y3: number = h * (0.5 + 0.38 * Math.sin(t * 1.1 + 1.9));
    drawSoftOrb(ctx, x3, y3, orbR * 0.82, p.c3, p.c1, 0.40 * aScale, 0.16 * aScale);
  }

  // 动效 1：同心水波涟漪（清透三组错拍水环持续向外荡漾）
  private drawConcentricRipples(
    ctx: CanvasRenderingContext2D,
    w: number,
    h: number,
    t: number,
    p: GlowPalette,
    dark: boolean
  ): void {
    const aScale: number = dark ? 0.56 : 0.52;
    const pulse: number = 0.5 + 0.5 * Math.sin(t * 2.2);
    drawSoftOrb(ctx, w * 0.5, h * 0.5, Math.max(w * 0.55, h * 1.1), p.c1, p.c3, (0.16 + 0.10 * pulse) * aScale, 0.06 * aScale);

    const maxR: number = Math.max(w * 0.62, h * 1.35);
    const centersX: number[] = [w * 0.28, w * 0.72, w * 0.50];
    const centersY: number[] = [h * 0.56, h * 0.44, h * 0.50];
    const colors: Rgb[] = [p.c1, p.c2, p.c3];

    for (let i = 0; i < 3; i++) {
      const phase: number = ((t * 0.52) + i / 3) % 1;
      const rad: number = 14 + phase * maxR;
      const env: number = Math.sin(phase * Math.PI);
      const innerR: number = Math.max(0, rad - 34);
      const cx: number = centersX[i] + Math.sin(t * 0.9 + i * 2) * 18;
      const cy: number = centersY[i] + Math.cos(t * 0.8 + i) * 8;
      const g: CanvasGradient = ctx.createRadialGradient(cx, cy, innerR, cx, cy, rad);
      const cA: Rgb = colors[i];
      const cB: Rgb = colors[(i + 1) % 3];
      g.addColorStop(0.0, rgba(cA, 0));
      g.addColorStop(0.55, rgba(cA, 0.42 * env * aScale));
      g.addColorStop(0.84, rgba(cB, 0.56 * env * aScale));
      g.addColorStop(1.0, rgba(cB, 0));
      ctx.fillStyle = g;
      ctx.beginPath();
      ctx.arc(cx, cy, rad, 0, Math.PI * 2);
      ctx.fill();
    }
  }

  // 动效 2：斜向焦散流光带（清透双条错向棱镜光带斜扫）
  private drawDiagonalCaustic(
    ctx: CanvasRenderingContext2D,
    w: number,
    h: number,
    t: number,
    p: GlowPalette,
    dark: boolean
  ): void {
    const aScale: number = dark ? 0.56 : 0.52;
    const bg: CanvasGradient = ctx.createLinearGradient(0, 0, w, 0);
    bg.addColorStop(0.0, rgba(p.c1, 0.12 * aScale));
    bg.addColorStop(0.5, rgba(p.c2, 0.05 * aScale));
    bg.addColorStop(1.0, rgba(p.c3, 0.12 * aScale));
    ctx.fillStyle = bg;
    ctx.fillRect(0, 0, w, h);

    // 主斜扫光带（从左向右循环扫过）
    const p1: number = (t * 0.46) % 1;
    const x1: number = -w * 0.35 + p1 * w * 1.7;
    const bw1: number = w * 0.46;
    ctx.save();
    ctx.translate(x1, h * 0.5);
    ctx.rotate(0.34);
    const g1: CanvasGradient = ctx.createLinearGradient(-bw1 * 0.5, 0, bw1 * 0.5, 0);
    g1.addColorStop(0.0, rgba(p.c1, 0));
    g1.addColorStop(0.32, rgba(p.c1, 0.30 * aScale));
    g1.addColorStop(0.52, rgba(p.c2, 0.54 * aScale));
    g1.addColorStop(0.74, rgba(p.c3, 0.28 * aScale));
    g1.addColorStop(1.0, rgba(p.c3, 0));
    ctx.fillStyle = g1;
    ctx.fillRect(-bw1 * 0.5, -h * 1.4, bw1, h * 2.8);
    ctx.restore();

    // 反向副扫光带（来回摇曳交错）
    const x2: number = w * (0.5 - 0.52 * Math.sin(t * 1.25));
    const bw2: number = w * 0.36;
    ctx.save();
    ctx.translate(x2, h * 0.5);
    ctx.rotate(-0.30);
    const g2: CanvasGradient = ctx.createLinearGradient(-bw2 * 0.5, 0, bw2 * 0.5, 0);
    g2.addColorStop(0.0, rgba(p.c3, 0));
    g2.addColorStop(0.5, rgba(p.c3, 0.42 * aScale));
    g2.addColorStop(1.0, rgba(p.c1, 0));
    ctx.fillStyle = g2;
    ctx.fillRect(-bw2 * 0.5, -h * 1.4, bw2, h * 2.8);
    ctx.restore();
  }

  // 动效 3：液态极光波浪（清透多层相位错落绸缎波纹起伏流动）
  private drawLiquidWaves(
    ctx: CanvasRenderingContext2D,
    w: number,
    h: number,
    t: number,
    p: GlowPalette,
    dark: boolean
  ): void {
    const aScale: number = dark ? 0.54 : 0.50;
    const cols: Rgb[] = [p.c1, p.c2, p.c3];
    const speeds: number[] = [2.2, -1.75, 2.8];
    const amps: number[] = [h * 0.20, h * 0.17, h * 0.14];
    const baseYs: number[] = [h * 0.52, h * 0.44, h * 0.60];
    const freqs: number[] = [0.017, 0.022, 0.014];

    for (let layer = 0; layer < 3; layer++) {
      const cA: Rgb = cols[layer];
      const cB: Rgb = cols[(layer + 1) % 3];
      const grad: CanvasGradient = ctx.createLinearGradient(0, 0, w, h);
      grad.addColorStop(0.0, rgba(cA, 0.36 * aScale));
      grad.addColorStop(0.5, rgba(cB, 0.28 * aScale));
      grad.addColorStop(1.0, rgba(cA, 0.14 * aScale));
      ctx.fillStyle = grad;

      ctx.beginPath();
      const steps: number = 24;
      for (let i = 0; i <= steps; i++) {
        const px: number = (i / steps) * w;
        const py: number = baseYs[layer] +
          Math.sin(px * freqs[layer] + t * speeds[layer] + layer * 1.8) * amps[layer] +
          Math.cos(px * freqs[layer] * 0.55 - t * speeds[layer] * 0.7) * (amps[layer] * 0.45);
        if (i === 0) {
          ctx.moveTo(px, py);
        } else {
          ctx.lineTo(px, py);
        }
      }
      ctx.lineTo(w, h);
      ctx.lineTo(0, h);
      ctx.closePath();
      ctx.fill();
    }

    // 顶部柔和漂移高光波晕
    const hx: number = w * (0.5 + 0.40 * Math.cos(t * 1.4));
    drawSoftOrb(ctx, hx, h * 0.12, w * 0.34, p.c2, p.c1, 0.34 * aScale, 0.12 * aScale);
  }

  // 动效 4：双轨环绕追光（清透双色发光彗星沿圆角框周界追逐环绕）
  private drawPerimeterCometChase(
    ctx: CanvasRenderingContext2D,
    w: number,
    h: number,
    r: number,
    t: number,
    p: GlowPalette,
    dark: boolean
  ): void {
    const aScale: number = dark ? 0.62 : 0.58;
    const uHead1: number = (t * 0.34) % 1;
    const uHead2: number = (uHead1 + 0.5) % 1;

    // 彗星尾迹（各 12 节递减柔光圆点沿周界紧贴内壁追逐）
    const tailCount: number = 12;
    for (let k = tailCount - 1; k >= 0; k--) {
      const frac: number = 1 - k / tailCount;
      const du: number = k * 0.018;
      const pt1: Point2D = sampleRoundedPerimeter(uHead1 - du, w, h, r, 3);
      const rad1: number = 16 + frac * 32;
      drawSoftOrb(ctx, pt1.x, pt1.y, rad1, p.c1, p.c2, 0.30 * frac * aScale, 0.10 * frac * aScale);

      const pt2: Point2D = sampleRoundedPerimeter(uHead2 - du, w, h, r, 3);
      const rad2: number = 16 + frac * 32;
      drawSoftOrb(ctx, pt2.x, pt2.y, rad2, p.c3, p.c2, 0.28 * frac * aScale, 0.09 * frac * aScale);
    }

    // 双彗星高亮头部 + 精准周界描边光弧
    const h1: Point2D = sampleRoundedPerimeter(uHead1, w, h, r, 2);
    const h2: Point2D = sampleRoundedPerimeter(uHead2, w, h, r, 2);
    drawSoftOrb(ctx, h1.x, h1.y, 40, p.c2, p.c1, 0.54 * aScale, 0.20 * aScale);
    drawSoftOrb(ctx, h2.x, h2.y, 40, p.c3, p.c2, 0.50 * aScale, 0.18 * aScale);
  }

  // 统一清新旋转棱彩边界高光（所有 25 组合共用）
  private drawFlowingPrismBorder(
    ctx: CanvasRenderingContext2D,
    w: number,
    h: number,
    r: number,
    t: number,
    p: GlowPalette,
    dark: boolean
  ): void {
    const ang: number = t * 1.65;
    const dx: number = Math.cos(ang) * w * 0.58;
    const dy: number = Math.sin(ang) * h * 0.85;
    const borderGrad: CanvasGradient = ctx.createLinearGradient(
      w * 0.5 - dx,
      h * 0.5 - dy,
      w * 0.5 + dx,
      h * 0.5 + dy
    );
    const hi: number = dark ? 0.72 : 0.62;
    const mid: number = dark ? 0.42 : 0.34;
    const lo: number = dark ? 0.14 : 0.10;
    borderGrad.addColorStop(0.0, rgba(p.c1, hi));
    borderGrad.addColorStop(0.35, rgba(p.c2, mid));
    borderGrad.addColorStop(0.65, rgba(p.c3, hi));
    borderGrad.addColorStop(1.0, rgba(p.c1, lo));

    ctx.strokeStyle = borderGrad;
    ctx.lineWidth = 1.6;
    traceRoundedRect(ctx, 0.8, 0.8, w - 1.6, h - 1.6, Math.max(0, r - 0.8));
    ctx.stroke();
  }

  build() {
    Canvas(this.canvasCtx)
      .width('100%')
      .height(this.boxH > 0 ? this.boxH : 104)
      .borderRadius(this.radius)
      .opacity(this.glowOpacity)
      .hitTestBehavior(HitTestMode.None)
      .onReady(() => {
        this.canvasReady = true;
        this.startLoop();
      })
      .onAreaChange(() => {
        if (this.canvasReady) {
          this.renderNow();
        }
      })
  }
}
