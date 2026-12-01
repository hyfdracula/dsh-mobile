import { ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { AppCtx } from './AppCtx';
import { Mat } from './Mat';
import { SafeArea } from './SafeArea';
import { Tokens } from './Tokens';

/** 深浅外观模式：跟随系统 / 深色 / 浅色。 */
export const THEME_AUTO: string = 'auto';
export const THEME_DARK: string = 'dark';
export const THEME_LIGHT: string = 'light';

let applyingColorMode: boolean = false;
let hasAppliedTheme: boolean = false;
let lastAppliedMode: string = '';
let lastAppliedDark: boolean = true;
let lastAppliedColorMode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
let hasAppliedColorMode: boolean = false;

/** 标记正在执行平滑深浅主题过渡：期间新挂载的页面直接以稳态落位，不重播入场/绽放动效。 */
export function markThemeTransition(durationMs: number = 1100): void {
  AppStorage.setOrCreate('themeSuppressUntil', Date.now() + durationMs);
}

/** 当前是否处于主题过渡静默窗口内。 */
export function isThemeTransitioning(): boolean {
  const until: number | undefined = AppStorage.get<number>('themeSuppressUntil');
  return until !== undefined && Date.now() < until;
}

/** 供外部在原生 Ace UpdateConfiguration 落定后手动触发外壳重建。 */
export function bumpThemeRevNow(): void {
  const rev: number = AppStorage.get<number>('themeRev') ?? 0;
  AppStorage.setOrCreate('themeRev', rev + 1);
}

/** 供 EntryAbility.onConfigurationUpdate 识别应用自身触发的 setColorMode 回调，防止污染 sysDark。 */
export function isApplyingColorMode(): boolean {
  return applyingColorMode;
}

/** 规范化深浅模式枚举，避免异常值回退错乱。 */
export function normalizeThemeMode(raw: string): string {
  if (raw === THEME_DARK || raw === THEME_LIGHT || raw === THEME_AUTO) {
    return raw;
  }
  return THEME_AUTO;
}

/** 把模式与系统深浅合成最终颜色。 */
export function resolveDark(mode: string, systemDark: boolean): boolean {
  if (mode === THEME_DARK) {
    return true;
  }
  if (mode === THEME_LIGHT) {
    return false;
  }
  return systemDark;
}

/**
 * 应用深浅模式：
 * 1) 同步写入 AppStorage.themeMode，先下发系统 setColorMode（带重入保护，防止 onConfigurationUpdate 污染 sysDark）；
 * 2) 当 trustSystemDark=true（来自 onConfigurationUpdate 的最新 newConfig）或刚切换 targetMode 时，
 *    绝不用尚未异步刷新的旧 ctx.config.colorMode 覆写 effectiveSysDark，彻底根除系统深浅切换后底板与 HDS 玻璃反色错位；
 * 3) 更新调色板、材质缓存、状态栏前景色及 themeBg / themeDark，按 deferRevBump 决定是否立即自增 themeRev；
 * 4) 返回本次有效深浅状态（dark）是否发生实质切换。
 */
export function applyTheme(
  modeIn: string,
  systemDarkIn: boolean,
  trustSystemDark: boolean = false,
  deferRevBump: boolean = false
): boolean {
  const mode: string = normalizeThemeMode(modeIn);
  AppStorage.setOrCreate('themeMode', mode);
  let effectiveSysDark: boolean = systemDarkIn;
  let colorModeChanged: boolean = false;

  // 系统沉浸光感材质跟的是应用色彩模式：跟随系统时设为 NOT_SET 以便继续接收系统深浅色切换事件。
  // 严格幂等保护：若 targetMode 与上次完全一致则不再重复调用 setColorMode，消除冷启动首帧二次合成微闪。
  try {
    const ctx = AppCtx.abilityOrNull();
    if (ctx !== null) {
      const targetMode: ConfigurationConstant.ColorMode = mode === THEME_AUTO
        ? ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET
        : (mode === THEME_DARK
          ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
          : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
      if (!hasAppliedColorMode || targetMode !== lastAppliedColorMode) {
        applyingColorMode = true;
        try {
          ctx.getApplicationContext().setColorMode(targetMode);
          hasAppliedColorMode = true;
          lastAppliedColorMode = targetMode;
          colorModeChanged = true;
        } finally {
          applyingColorMode = false;
        }
      }
      // 仅在冷启动/前台校准且未刚变更 colorMode、未传入新鲜 newConfig 值时才从 ctx.config 兜底校准；
      // 否则 onConfigurationUpdate 期间的 ctx.config.colorMode 仍保留旧值，覆写会导致 APP 卡死在旧主题而原生玻璃已切换。
      if (mode === THEME_AUTO && !trustSystemDark && !colorModeChanged &&
        ctx.config !== undefined && ctx.config.colorMode !== undefined) {
        if (ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ||
          ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
          effectiveSysDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
          AppStorage.setOrCreate('sysDark', effectiveSysDark);
        }
      }
    }
  } catch (e) {
    applyingColorMode = false;
    console.info('DSH_THEME colorMode skipped: ' + JSON.stringify(e));
  }

  const prevDark: boolean | undefined = AppStorage.get<boolean>('themeDark');
  const dark: boolean = resolveDark(mode, effectiveSysDark);
  if (hasAppliedTheme && mode === lastAppliedMode && dark === lastAppliedDark && prevDark === dark) {
    return false;
  }
  const darkChanged: boolean = prevDark !== undefined && prevDark !== dark;
  hasAppliedTheme = true;
  lastAppliedMode = mode;
  lastAppliedDark = dark;

  Tokens.applyDark(dark);
  Mat.invalidate();
  SafeArea.syncSystemBar(dark, Tokens.bg);
  AppStorage.setOrCreate('themeBg', Tokens.bg);
  AppStorage.setOrCreate('themeDark', dark);
  try {
    const win: window.Window | null = AppCtx.windowOrNull();
    if (win !== null) {
      win.setWindowBackgroundColor(Tokens.bg);
    }
  } catch (_e) {
  }
  if (darkChanged && !deferRevBump) {
    bumpThemeRevNow();
  }
  console.info('DSH_THEME mode=' + mode + ' systemDark=' + effectiveSysDark + ' dark=' + dark +
    ' changed=' + darkChanged + ' trust=' + trustSystemDark);
  return darkChanged;
}
