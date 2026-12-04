/**
 * 跨引擎统一上下文窗口与构成明细计算器（Apache-2.0 原创实现）：
 * - 上下文窗口容量按优先级实时解析：
 *   1) 当前会话/引擎直接上报的权威窗口值（DSH context.window、Codex modelContextWindow、
 *      OpenClaw contextTokens、Antigravity SQLite gen_metadata maxContextTokens）；
 *   2) 运行期各引擎动态发现的模型目录注册表（Antigravity / OpenCode / OpenClaw）；
 *   3) 本机磁盘缓存与后台静默同步的公开模型能力目录（~/.dsh/model-context-cache.json，24h 节流、离线无阻）；
 *   4) 最新主流模型系列启发式兜底（含 Gemini 4 Neon/Carbon/Argon/Hydrogen 1M、Claude 4.6/5.5 1M 等）；
 * - 结合当前活跃上下文窗口（自最近一次压缩/检查点起）中各类内容的双语 token 密度估算，
 *   构造精确对齐总占用量的分类构成明细，供手机端圆环进度与多段占比条直接渲染。
 */
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join } from 'node:path'
import type { ContextBreakdownItem, ContextUsage } from './projections.ts'

export type ContextBucketKey =
  | 'tool_result'
  | 'assistant'
  | 'tool_call'
  | 'skill'
  | 'compaction'
  | 'subagent'
  | 'system'
  | 'user'

export type ContextRawBuckets = Record<ContextBucketKey, number>

const BUCKET_META: ReadonlyArray<{ key: ContextBucketKey; label: string }> = [
  { key: 'tool_result', label: '工具结果' },
  { key: 'assistant', label: '模型回复' },
  { key: 'tool_call', label: '工具调用' },
  { key: 'skill', label: 'Skill' },
  { key: 'compaction', label: '压缩摘要' },
  { key: 'subagent', label: '子代理通知' },
  { key: 'system', label: '系统与工具定义' },
  { key: 'user', label: '用户消息' },
]

const MIN_VALID_WINDOW = 16_000
const MAX_VALID_WINDOW = 16_000_000
const REMOTE_CATALOG_TTL_MS = 24 * 60 * 60 * 1000
const REMOTE_RETRY_COOLDOWN_MS = 30 * 60 * 1000
const MODELS_DEV_API_URL = 'https://models.dev/api.json'

/** 运行期由各引擎原生接口/本地元数据实测到的权威模型窗口表（优先级高于远程目录）。 */
const engineWindowMap = new Map<string, number>()
/** 从 ~/.dsh/model-context-cache.json 加载并后台按天静默更新的公开模型窗口目录。 */
const remoteWindowMap = new Map<string, number>()

let diskCacheLoaded = false
let remoteUpdatedAt = 0
let lastRemoteAttemptAt = 0
let remoteSyncInFlight = false

function modelCacheFilePath(): string {
  const customHome = (process.env.DSH_HOME ?? '').trim()
  const base = customHome !== '' ? customHome : join(homedir(), '.dsh')
  return join(base, 'model-context-cache.json')
}

function normalizeModelLookupKeys(modelRaw: string): string[] {
  const raw = (modelRaw || '').trim().toLowerCase()
  if (!raw) return []
  const keys = new Set<string>()
  const push = (k: string): void => {
    const clean = k.trim()
    if (clean) keys.add(clean)
  }
  push(raw)
  const slashIdx = raw.lastIndexOf('/')
  const bare = slashIdx >= 0 ? raw.slice(slashIdx + 1) : raw
  push(bare)
  const noBracket = bare.replace(/\[[^\]]+\]$/g, '').trim()
  push(noBracket)
  const noEffort = noBracket.replace(/-(xhigh|high|medium|low|max|minimal|tiered|thinking)$/i, '').trim()
  push(noEffort)
  const noTieredEffort = noEffort.replace(/-tiered$/i, '').trim()
  push(noTieredEffort)
  return Array.from(keys)
}

function isReasonableWindow(n: number): boolean {
  return Number.isFinite(n) && n >= MIN_VALID_WINDOW && n <= MAX_VALID_WINDOW
}

/** 由各引擎在读取本地元数据/模型目录时注册实测上下文窗口，供全局复用。 */
export function registerModelContextWindow(modelRaw: string, windowTokens: number): void {
  const win = Math.round(windowTokens)
  if (!isReasonableWindow(win)) return
  for (const key of normalizeModelLookupKeys(modelRaw)) {
    engineWindowMap.set(key, win)
  }
}

function ensureDiskCatalogLoaded(): void {
  if (diskCacheLoaded) return
  diskCacheLoaded = true
  try {
    const p = modelCacheFilePath()
    if (!existsSync(p)) return
    const parsed = JSON.parse(readFileSync(p, 'utf8')) as {
      updatedAt?: number
      windows?: Record<string, number>
    }
    if (typeof parsed.updatedAt === 'number' && Number.isFinite(parsed.updatedAt)) {
      remoteUpdatedAt = parsed.updatedAt
    }
    if (parsed.windows && typeof parsed.windows === 'object') {
      for (const [k, v] of Object.entries(parsed.windows)) {
        if (typeof v === 'number' && isReasonableWindow(v)) {
          remoteWindowMap.set(k.toLowerCase(), Math.round(v))
        }
      }
    }
  } catch {
    // 缓存文件损坏或不存在时静默忽略
  }
}

function maybeRefreshRemoteCatalog(): void {
  ensureDiskCatalogLoaded()
  if (remoteSyncInFlight) return
  const now = Date.now()
  if (remoteUpdatedAt > 0 && now - remoteUpdatedAt < REMOTE_CATALOG_TTL_MS) return
  if (lastRemoteAttemptAt > 0 && now - lastRemoteAttemptAt < REMOTE_RETRY_COOLDOWN_MS) return
  remoteSyncInFlight = true
  lastRemoteAttemptAt = now

  void (async () => {
    try {
      const res = await fetch(MODELS_DEV_API_URL, {
        method: 'GET',
        headers: { accept: 'application/json' },
        signal: AbortSignal.timeout(6000),
      })
      if (!res.ok) return
      const payload = (await res.json()) as Record<string, unknown>
      if (!payload || typeof payload !== 'object') return

      const extracted: Record<string, number> = {}
      for (const [provId, provVal] of Object.entries(payload)) {
        if (!provVal || typeof provVal !== 'object') continue
        const modelsObj = (provVal as Record<string, unknown>).models
        if (!modelsObj || typeof modelsObj !== 'object') continue
        for (const [modelId, modelVal] of Object.entries(modelsObj as Record<string, unknown>)) {
          if (!modelVal || typeof modelVal !== 'object') continue
          const limit = (modelVal as Record<string, unknown>).limit
          if (!limit || typeof limit !== 'object') continue
          const ctx = Number((limit as Record<string, unknown>).context ?? 0)
          if (!isReasonableWindow(ctx)) continue
          const win = Math.round(ctx)
          const idLow = modelId.trim().toLowerCase()
          const fullLow = `${provId.trim().toLowerCase()}/${idLow}`
          extracted[fullLow] = win
          if (!(idLow in extracted) || win > extracted[idLow]!) {
            extracted[idLow] = win
          }
        }
      }
      if (Object.keys(extracted).length < 20) return
      remoteWindowMap.clear()
      for (const [k, v] of Object.entries(extracted)) {
        remoteWindowMap.set(k, v)
      }
      remoteUpdatedAt = Date.now()
      const target = modelCacheFilePath()
      mkdirSync(dirname(target), { recursive: true })
      const tmp = `${target}.${String(process.pid)}.tmp`
      writeFileSync(tmp, `${JSON.stringify({ updatedAt: remoteUpdatedAt, windows: extracted })}\n`, 'utf8')
      renameSync(tmp, target)
    } catch {
      // 无外网或接口超时时完全静默降级
    } finally {
      remoteSyncInFlight = false
    }
  })()
}

/** 按优先级查询运行期引擎注册表与远端同步目录中的模型窗口上限。 */
export function lookupDynamicContextWindow(modelRaw: string): number {
  ensureDiskCatalogLoaded()
  maybeRefreshRemoteCatalog()
  const keys = normalizeModelLookupKeys(modelRaw)
  for (const k of keys) {
    const hit = engineWindowMap.get(k)
    if (hit && isReasonableWindow(hit)) return hit
  }
  for (const k of keys) {
    const hit = remoteWindowMap.get(k)
    if (hit && isReasonableWindow(hit)) return hit
  }
  return 0
}

export function createEmptyContextBuckets(): ContextRawBuckets {
  return {
    tool_result: 0,
    assistant: 0,
    tool_call: 0,
    skill: 0,
    compaction: 0,
    subagent: 0,
    system: 0,
    user: 0,
  }
}

/**
 * 轻量双语/代码 token 估算（无需加载大型分词器）：
 * - 常规 ASCII 文本约 0.30 tok/char，符号密集的 JSON/代码略高（约 0.36 tok/char）；
 * - 中日韩/非 ASCII 字符约 0.68 tok/char。
 */
export function estimateTextTokens(text: string): number {
  if (!text) return 0
  const len = text.length
  let nonAscii = 0
  let punct = 0
  const countSample = (start: number, step: number): number => {
    let sampled = 0
    for (let i = start; i < len; i += step) {
      sampled++
      const c = text.charCodeAt(i)
      if (c > 127) {
        nonAscii++
      } else if ((c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126)) {
        punct++
      }
    }
    return sampled
  }
  const stride = len <= 8192 ? 1 : Math.max(1, Math.floor(len / 4096))
  const sampled = countSample(0, stride)
  if (sampled <= 0) return 0
  const nonAsciiRatio = nonAscii / sampled
  const punctRatio = punct / sampled
  const estNonAscii = len * nonAsciiRatio
  const estAscii = len - estNonAscii
  const asciiRate = punctRatio > 0.14 ? 0.36 : 0.30
  return Math.max(1, Math.round(estAscii * asciiRate + estNonAscii * 0.68))
}

/** 根据实时权威元数据、动态目录与最新模型规则解析上下文窗口上限（并兜底不小于当前已用 token）。 */
export function inferContextWindow(modelRaw: string, usedTokens = 0, explicitWindow = 0): number {
  let win = isReasonableWindow(explicitWindow) ? Math.round(explicitWindow) : 0
  if (win <= 0) {
    win = lookupDynamicContextWindow(modelRaw)
  }
  if (win <= 0) {
    const m = (modelRaw || '').trim().toLowerCase()
    if (m.includes('[1m]') || m.includes('-1m')) {
      win = 1_000_000
    } else if (m.includes('[2m]') || m.includes('-2m')) {
      win = 2_000_000
    } else if (
      m.includes('gemini-4')
      || m.includes('neon')
      || m.includes('carbon')
      || m.includes('argon')
      || m.includes('hydrogen')
    ) {
      win = 1_048_576
    } else if (m.includes('gemini')) {
      win = 1_048_576
    } else if (m.includes('claude')) {
      const is1mClaude =
        /claude-(opus|sonnet|fable)-(4[._-][6-9]|5\b|5[._-])/i.test(m)
        || /opus[._-]?5|sonnet[._-]?5|fable[._-]?5/i.test(m)
      win = is1mClaude ? 1_000_000 : 200_000
    } else if (m.includes('deepseek')) {
      win = m.includes('v4') || m.includes('flash') ? 1_048_576 : 128_000
    } else if (m.includes('kimi')) {
      win = 256_000
    } else if (m.includes('codex')) {
      win = 258_400
    } else if (/gpt-5\.[4-9]|gpt-4\.1/i.test(m)) {
      win = 1_000_000
    } else if (m.includes('gpt-5') || m.includes('o3') || m.includes('o4')) {
      win = 400_000
    } else if (m.includes('gpt-oss')) {
      win = 131_072
    } else if (m.includes('gpt-4')) {
      win = 128_000
    } else if (m.includes('glm-5.3') || m.includes('glm-5.4')) {
      win = 1_000_000
    } else if (m.includes('glm-5') || m.includes('glm-4')) {
      win = 200_000
    } else if (m.includes('qwen')) {
      win = 262_144
    } else {
      win = 200_000
    }
  }
  if (usedTokens > win) {
    const tiers = [200_000, 258_400, 400_000, 512_000, 1_000_000, 1_048_576, 2_000_000]
    const hit = tiers.find((t) => t >= usedTokens)
    win = hit ?? Math.ceil((usedTokens * 1.25) / 1000) * 1000
  }
  return win
}

/**
 * 将原始分类 token 估算与权威 `used` 总量对齐：
 * - 若可见历史估算总和小于真实 prompt token，将差额自然归入「系统与工具定义」（含系统提示词、工具声明、MCP 声明与用户规则）；
 * - 若可见历史估算总和大于真实 prompt token（例如部分历史已裁剪或字符密度偏高），保留至少约 4% 给基础系统开销（若系统项已有测量则按实计），其余按比例缩放到精确总和；
 * - 返回按占比从高到低排序的非零分类列表，保证各分类之和严格等于 `used`。
 */
export function buildContextUsage(
  usedRaw: number,
  model: string,
  buckets?: ContextRawBuckets | null,
  explicitWindow = 0,
): ContextUsage | null {
  const used = Number.isFinite(usedRaw) && usedRaw > 0 ? Math.round(usedRaw) : 0
  if (used <= 0) return null
  const window = inferContextWindow(model, used, explicitWindow)
  if (!buckets) {
    return { used, window }
  }

  const values: Record<ContextBucketKey, number> = {
    tool_result: Math.max(0, Math.round(buckets.tool_result)),
    assistant: Math.max(0, Math.round(buckets.assistant)),
    tool_call: Math.max(0, Math.round(buckets.tool_call)),
    skill: Math.max(0, Math.round(buckets.skill)),
    compaction: Math.max(0, Math.round(buckets.compaction)),
    subagent: Math.max(0, Math.round(buckets.subagent)),
    system: Math.max(0, Math.round(buckets.system)),
    user: Math.max(0, Math.round(buckets.user)),
  }

  const rawSum = Object.values(values).reduce((acc, n) => acc + n, 0)
  if (rawSum <= 0) {
    return { used, window }
  }

  const scaled: Record<ContextBucketKey, number> = { ...values }
  if (rawSum < used) {
    // 系统提示词 + 内置/MCP 工具声明 + 用户规则通常为固定基线（约 12K~24K token）；
    // 若剩余差额更大（例如图片多模态块、截断字段或代码分词密度差异），按比例回填至已测活跃对话桶，避免把几十万 token 误归给系统提示词。
    const gap = used - rawSum
    const systemBaselineCap = Math.min(24_000, Math.max(6_000, Math.round(used * 0.14)))
    const systemAdd = values.system < systemBaselineCap ? Math.min(gap, systemBaselineCap - values.system) : 0
    scaled.system = values.system + systemAdd
    const remGap = gap - systemAdd
    const histSum = rawSum - values.system
    if (remGap > 0 && histSum > 0) {
      const targetHist = histSum + remGap
      const ratio = targetHist / histSum
      for (const { key } of BUCKET_META) {
        if (key === 'system') continue
        scaled[key] = Math.round(values[key] * ratio)
      }
    } else if (remGap > 0) {
      scaled.system += remGap
    }
    const afterSum = Object.values(scaled).reduce((acc, n) => acc + n, 0)
    const diff = used - afterSum
    if (diff !== 0) {
      let maxKey: ContextBucketKey = 'tool_result'
      let maxVal = -1
      for (const { key } of BUCKET_META) {
        if (scaled[key] > maxVal) {
          maxVal = scaled[key]
          maxKey = key
        }
      }
      scaled[maxKey] = Math.max(0, scaled[maxKey] + diff)
    }
  } else if (rawSum > used) {
    const ratio = used / rawSum
    for (const { key } of BUCKET_META) {
      scaled[key] = Math.round(values[key] * ratio)
    }
    const afterSum = Object.values(scaled).reduce((acc, n) => acc + n, 0)
    const diff = used - afterSum
    if (diff !== 0) {
      // 把舍入尾差补回最大分项，确保分项合计严格等于 used
      let maxKey: ContextBucketKey = 'tool_result'
      let maxVal = -1
      for (const { key } of BUCKET_META) {
        if (scaled[key] > maxVal) {
          maxVal = scaled[key]
          maxKey = key
        }
      }
      scaled[maxKey] = Math.max(0, scaled[maxKey] + diff)
    }
  }

  const breakdown: ContextBreakdownItem[] = []
  for (const { key, label } of BUCKET_META) {
    const tok = scaled[key]
    if (tok > 0) {
      breakdown.push({ key, label, tokens: tok })
    }
  }
  breakdown.sort((a, b) => b.tokens - a.tokens)
  return breakdown.length > 0 ? { used, window, breakdown } : { used, window }
}

/** 生成用于 SSE 变化检测的稳定上下文指纹。 */
export function contextUsageFingerprint(ctx: ContextUsage | null | undefined): string {
  if (!ctx) return ''
  const bd = ctx.breakdown
    ? ctx.breakdown.map((b) => `${b.key}:${String(b.tokens)}`).join(',')
    : ''
  return `${String(ctx.used)}/${String(ctx.window)}|${bd}`
}
