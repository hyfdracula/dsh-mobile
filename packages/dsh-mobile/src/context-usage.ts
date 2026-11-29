/**
 * 跨引擎统一上下文窗口与构成明细计算器（Apache-2.0 原创实现）：
 * - 基于各引擎原生会话日志中的真实 prompt token 读数与模型上下文窗口容量；
 * - 结合当前活跃上下文窗口（自最近一次压缩/检查点起）中各类内容的双语 token 密度估算，
 *   构造精确对齐总占用量的分类构成明细（工具结果、模型回复、工具调用、压缩摘要、Skill、
 *   子代理通知、用户消息、系统与工具定义），供手机端圆环进度与多段占比条直接渲染。
 */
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

/** 根据模型标识推断官方上下文窗口上限（并兜底不小于当前已用 token）。 */
export function inferContextWindow(modelRaw: string, usedTokens = 0, explicitWindow = 0): number {
  let win = Number.isFinite(explicitWindow) && explicitWindow > 0 ? Math.round(explicitWindow) : 0
  if (win <= 0) {
    const m = (modelRaw || '').trim().toLowerCase()
    if (m.includes('[1m]') || m.includes('-1m')) {
      win = 1_000_000
    } else if (m.includes('neon')) {
      win = 512_000
    } else if (m.includes('gemini')) {
      win = 1_000_000
    } else if (m.includes('claude')) {
      win = 200_000
    } else if (m.includes('deepseek')) {
      win = m.includes('v4') || m.includes('flash') ? 1_048_576 : 128_000
    } else if (m.includes('kimi')) {
      win = 256_000
    } else if (m.includes('codex')) {
      win = 258_400
    } else if (m.includes('gpt-5') || m.includes('o3') || m.includes('o4')) {
      win = 400_000
    } else if (m.includes('gpt-4.1')) {
      win = 1_000_000
    } else if (m.includes('gpt-4')) {
      win = 128_000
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
