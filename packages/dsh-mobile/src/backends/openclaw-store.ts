/**
 * OpenClaw 本地状态目录与会话转录读取器（零外部依赖、只读磁盘、mtime+size 增量缓存）：
 * - 读取 `~/.openclaw/openclaw.json`（兼容 JSON5 注释与尾随逗号），提取网关端口、默认工作区与模型目录；
 * - 扫描 `~/.openclaw/agents/<agentId>/sessions/sessions.json` 与 `<sessionId>.jsonl`，
 *   提取跨渠道会话列表（主会话 / WebChat / Telegram / 飞书 / Discord 等）、真实时间戳、最近摘要与完整对话历史；
 * - 结合真实 `usage` / `totalTokens` / `contextTokens` 构造统一上下文窗口构成明细（`ContextUsage`）与累计统计（`SessionStats`）。
 */
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { basename, isAbsolute, join, resolve } from 'node:path'
import {
  buildContextUsage,
  createEmptyContextBuckets,
  estimateTextTokens,
  registerModelContextWindow,
} from '../context-usage.ts'
import type { ContextUsage, SessionStats } from '../projections.ts'
import type { ChatMessage, ToolTrace } from '../transcript.ts'

const MAX_JSONL_BYTES = 16 * 1024 * 1024
const TRANSCRIPT_CACHE_CAP = 64

export interface OpenClawConfigInfo {
  stateDir: string
  gatewayPort: number
  defaultWorkspace: string
  agentWorkspaces: Record<string, string>
  defaultModel: string
  models: Array<{ id: string; name: string; provider: string }>
}

export interface OpenClawDiskSession {
  rawId: string
  sessionKey: string
  sessionId: string
  agentId: string
  title: string
  cwd: string
  updatedAt: number
  preview: string
  model: string
  provider: string
  sessionFile: string
  totalTokens: number
  contextTokens: number
}

export interface OpenClawTranscriptSnapshot {
  rawId: string
  sessionId: string
  messages: ChatMessage[]
  preview: string
  model: string
  provider: string
  cwd: string
  updatedAt: number
  context: ContextUsage | null
  stats: SessionStats | null
  fileMtimeMs: number
}

interface CachedTranscript {
  file: string
  mtimeMs: number
  size: number
  snapshot: OpenClawTranscriptSnapshot
}

const transcriptCache = new Map<string, CachedTranscript>()

export function openClawStateDir(): string {
  const custom = (process.env.OPENCLAW_STATE_DIR ?? '').trim()
  if (custom) return custom
  return join(homedir(), '.openclaw')
}

export function openClawConfigPath(): string {
  const custom = (process.env.OPENCLAW_CONFIG_PATH ?? '').trim()
  if (custom) return custom
  return join(openClawStateDir(), 'openclaw.json')
}

/**
 * 轻量容错解析 JSON5 / JSON（支持 `//`、`/* *\/` 注释、单引号键/字符串与尾随逗号），
 * 不引入外部解析依赖，失败时返回 null。
 */
export function parseLooseJson(raw: string): Record<string, unknown> | null {
  const trimmed = raw.trim()
  if (!trimmed) return null
  try {
    const parsed = JSON.parse(trimmed) as unknown
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed)
      ? (parsed as Record<string, unknown>)
      : null
  } catch {
    // 尝试剥离 JSON5 注释与尾随逗号
  }
  let out = ''
  let inStr: '"' | "'" | null = null
  let escaped = false
  for (let i = 0; i < trimmed.length; i++) {
    const ch = trimmed[i] as string
    const next = i + 1 < trimmed.length ? (trimmed[i + 1] as string) : ''
    if (inStr !== null) {
      if (escaped) {
        out += ch
        escaped = false
        continue
      }
      if (ch === '\\') {
        out += ch
        escaped = true
        continue
      }
      if (ch === inStr) {
        out += '"'
        inStr = null
        continue
      }
      if (inStr === "'" && ch === '"') {
        out += '\\"'
        continue
      }
      out += ch
      continue
    }
    if (ch === '/' && next === '/') {
      while (i < trimmed.length && trimmed[i] !== '\n') i++
      out += '\n'
      continue
    }
    if (ch === '/' && next === '*') {
      i += 2
      while (i + 1 < trimmed.length && !(trimmed[i] === '*' && trimmed[i + 1] === '/')) i++
      i++
      continue
    }
    if (ch === '"' || ch === "'") {
      inStr = ch
      out += '"'
      continue
    }
    out += ch
  }
  const normalized = out
    .replace(/([{,]\s*)([A-Za-z_$][A-Za-z0-9_$-]*)(\s*:)/g, '$1"$2"$3')
    .replace(/,(\s*[}\]])/g, '$1')
  try {
    const parsed = JSON.parse(normalized) as unknown
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed)
      ? (parsed as Record<string, unknown>)
      : null
  } catch {
    return null
  }
}

function expandHome(p: string): string {
  const clean = p.trim()
  if (!clean) return ''
  if (clean === '~') return homedir()
  if (clean.startsWith('~/') || clean.startsWith('~\\')) {
    return join(homedir(), clean.slice(2))
  }
  return clean
}

function parseTimestampMs(raw: unknown): number {
  if (typeof raw === 'number' && Number.isFinite(raw) && raw > 0) {
    return raw < 1e12 ? Math.round(raw * 1000) : Math.round(raw)
  }
  if (typeof raw === 'string' && raw.trim() !== '') {
    const asNum = Number(raw)
    if (Number.isFinite(asNum) && asNum > 0) {
      return asNum < 1e12 ? Math.round(asNum * 1000) : Math.round(asNum)
    }
    const ms = Date.parse(raw)
    if (Number.isFinite(ms) && ms > 0) return ms
  }
  return 0
}

function splitProviderModel(raw: string): { provider: string; model: string } {
  const s = raw.trim()
  if (!s) return { provider: 'openclaw', model: '' }
  const idx = s.indexOf('/')
  if (idx > 0 && idx < s.length - 1) {
    return { provider: s.slice(0, idx), model: s }
  }
  return { provider: 'openclaw', model: s }
}

/** 读取 `~/.openclaw/openclaw.json` 中的网关端口、工作区与配置模型目录。 */
export function readOpenClawConfig(): OpenClawConfigInfo {
  const stateDir = openClawStateDir()
  const cfgPath = openClawConfigPath()
  const info: OpenClawConfigInfo = {
    stateDir,
    gatewayPort: 18789,
    defaultWorkspace: join(stateDir, 'workspace'),
    agentWorkspaces: {},
    defaultModel: '',
    models: [],
  }
  const envPort = Number(process.env.OPENCLAW_GATEWAY_PORT ?? '')
  if (Number.isFinite(envPort) && envPort > 0 && envPort < 65536) {
    info.gatewayPort = Math.floor(envPort)
  }
  if (!existsSync(cfgPath)) return info

  try {
    const raw = readFileSync(cfgPath, 'utf8')
    const cfg = parseLooseJson(raw)
    if (!cfg) return info

    const gw = cfg.gateway && typeof cfg.gateway === 'object' ? (cfg.gateway as Record<string, unknown>) : null
    if (gw && typeof gw.port === 'number' && gw.port > 0 && gw.port < 65536) {
      info.gatewayPort = Math.floor(gw.port)
    }

    const agents = cfg.agents && typeof cfg.agents === 'object' ? (cfg.agents as Record<string, unknown>) : null
    const defaults = agents?.defaults && typeof agents.defaults === 'object'
      ? (agents.defaults as Record<string, unknown>)
      : null
    if (typeof defaults?.workspace === 'string' && defaults.workspace.trim() !== '') {
      info.defaultWorkspace = expandHome(defaults.workspace)
    }
    if (typeof defaults?.model === 'string' && defaults.model.trim() !== '') {
      info.defaultModel = defaults.model.trim()
    } else if (defaults?.model && typeof defaults.model === 'object') {
      const mObj = defaults.model as Record<string, unknown>
      if (typeof mObj.primary === 'string' && mObj.primary.trim() !== '') {
        info.defaultModel = mObj.primary.trim()
      }
    }

    const seenModels = new Set<string>()
    const pushModel = (idRaw: string, nameRaw?: string, providerRaw?: string): void => {
      const id = idRaw.trim()
      if (!id || seenModels.has(id)) return
      seenModels.add(id)
      const split = splitProviderModel(id)
      const provider = (providerRaw ?? '').trim() || split.provider
      info.models.push({ id, name: (nameRaw ?? '').trim() || id, provider })
    }

    if (info.defaultModel) {
      pushModel(info.defaultModel)
    }
    if (defaults?.models && typeof defaults.models === 'object' && !Array.isArray(defaults.models)) {
      for (const [k, v] of Object.entries(defaults.models as Record<string, unknown>)) {
        const alias = v && typeof v === 'object' && typeof (v as Record<string, unknown>).alias === 'string'
          ? String((v as Record<string, unknown>).alias)
          : ''
        pushModel(k, alias ? `${alias} (${k})` : k)
      }
    }

    if (Array.isArray(agents?.list)) {
      for (const item of agents.list) {
        if (!item || typeof item !== 'object') continue
        const a = item as Record<string, unknown>
        const aid = typeof a.id === 'string' ? a.id.trim() : ''
        const ws = typeof a.workspace === 'string' ? expandHome(a.workspace) : ''
        if (aid && ws) {
          info.agentWorkspaces[aid] = ws
        }
        if (typeof a.model === 'string' && a.model.trim() !== '') {
          pushModel(a.model)
        } else if (a.model && typeof a.model === 'object') {
          const pm = (a.model as Record<string, unknown>).primary
          if (typeof pm === 'string' && pm.trim() !== '') pushModel(pm)
        }
      }
    }

    const modelsCfg = cfg.models && typeof cfg.models === 'object' ? (cfg.models as Record<string, unknown>) : null
    const providers = modelsCfg?.providers && typeof modelsCfg.providers === 'object'
      ? (modelsCfg.providers as Record<string, unknown>)
      : null
    if (providers) {
      for (const [provId, provVal] of Object.entries(providers)) {
        if (!provVal || typeof provVal !== 'object') continue
        const list = (provVal as Record<string, unknown>).models
        if (!Array.isArray(list)) continue
        for (const item of list) {
          if (typeof item === 'string') {
            pushModel(item.includes('/') ? item : `${provId}/${item}`, item, provId)
          } else if (item && typeof item === 'object') {
            const mo = item as Record<string, unknown>
            const mid = typeof mo.id === 'string' ? mo.id.trim() : ''
            if (!mid) continue
            const fullId = mid.includes('/') ? mid : `${provId}/${mid}`
            const mname = typeof mo.name === 'string' && mo.name.trim() !== '' ? mo.name.trim() : fullId
            const ctxWin = Number(mo.contextWindow ?? mo.context_window ?? 0)
            if (Number.isFinite(ctxWin) && ctxWin > 0) {
              registerModelContextWindow(fullId, ctxWin)
            }
            pushModel(fullId, mname, provId)
          }
        }
      }
    }
  } catch {
    // 配置文件不可读时退回默认值
  }
  return info
}

function readableSessionTitle(key: string, agentId: string, entry?: Record<string, unknown>): string {
  const label = typeof entry?.label === 'string' ? entry.label.trim() : ''
  if (label) return label
  const displayName = typeof entry?.displayName === 'string' ? entry.displayName.trim() : ''
  if (displayName) return displayName
  const origin = entry?.origin && typeof entry.origin === 'object' ? (entry.origin as Record<string, unknown>) : null
  const originLabel = typeof origin?.label === 'string' ? origin.label.trim() : ''
  if (originLabel) return originLabel
  if (key === `agent:${agentId}:main` || key === 'main') {
    return agentId === 'main' ? 'OpenClaw 主会话' : `OpenClaw (${agentId})`
  }
  const parts = key.split(':').filter((s) => s.length > 0)
  if (parts.length >= 3 && parts[0] === 'agent') {
    return `OpenClaw · ${parts.slice(2).join(' / ')}`.slice(0, 48)
  }
  return key.slice(0, 48) || 'OpenClaw 会话'
}

function summarizeToolInput(input: unknown): string {
  if (typeof input === 'string') return input.trim().slice(0, 140)
  if (!input || typeof input !== 'object') return ''
  const o = input as Record<string, unknown>
  for (const k of ['command', 'cmd', 'path', 'file_path', 'url', 'query', 'pattern', 'message']) {
    if (typeof o[k] === 'string' && String(o[k]).trim() !== '') {
      return String(o[k]).trim().slice(0, 140)
    }
  }
  try {
    return JSON.stringify(o).slice(0, 140)
  } catch {
    return ''
  }
}

function extractTextFromContent(content: unknown): {
  text: string
  thinking: string
  tools: ToolTrace[]
  toolResultTexts: Array<{ callId: string; text: string; isError: boolean }>
} {
  const textParts: string[] = []
  const thinkParts: string[] = []
  const tools: ToolTrace[] = []
  const toolResultTexts: Array<{ callId: string; text: string; isError: boolean }> = []

  if (typeof content === 'string') {
    return { text: content, thinking: '', tools: [], toolResultTexts: [] }
  }
  if (!Array.isArray(content)) {
    return { text: '', thinking: '', tools: [], toolResultTexts: [] }
  }

  for (let i = 0; i < content.length; i++) {
    const raw = content[i]
    if (typeof raw === 'string') {
      if (raw.trim()) textParts.push(raw)
      continue
    }
    if (!raw || typeof raw !== 'object') continue
    const block = raw as Record<string, unknown>
    const btype = String(block.type ?? '').toLowerCase()

    if (btype === 'text' || btype === 'output_text' || btype === 'input_text') {
      const t = typeof block.text === 'string' ? block.text : ''
      if (t) textParts.push(t)
    } else if (btype === 'thinking' || btype === 'reasoning') {
      const t = typeof block.thinking === 'string'
        ? block.thinking
        : typeof block.text === 'string'
          ? block.text
          : ''
      if (t) thinkParts.push(t)
    } else if (btype === 'toolcall' || btype === 'tool_call' || btype === 'tool_use') {
      const id = String(block.id ?? block.toolCallId ?? `tc-${String(i)}`)
      const name = String(block.name ?? block.toolName ?? 'tool')
      const summary = summarizeToolInput(block.arguments ?? block.input ?? block.params) || name
      tools.push({ id, name, status: 'ok', summary })
    } else if (btype === 'toolresult' || btype === 'tool_result') {
      const callId = String(block.toolCallId ?? block.tool_use_id ?? block.id ?? '')
      const isErr = block.isError === true || block.is_error === true
      const inner = typeof block.content === 'string'
        ? block.content
        : typeof block.text === 'string'
          ? block.text
          : Array.isArray(block.content)
            ? (block.content as Array<Record<string, unknown>>)
                .map((x) => (typeof x?.text === 'string' ? x.text : ''))
                .filter((s) => s.length > 0)
                .join('\n')
            : ''
      toolResultTexts.push({ callId, text: inner, isError: isErr })
    } else if (btype === 'image' || btype === 'image_url') {
      textParts.push('[图片]')
    }
  }

  return {
    text: textParts.join('\n').trim(),
    thinking: thinkParts.join('\n').trim(),
    tools,
    toolResultTexts,
  }
}

function previewLineFromMessages(messages: readonly ChatMessage[]): string {
  for (let i = messages.length - 1; i >= 0; i--) {
    const t = messages[i]?.text.trim() ?? ''
    if (!t) continue
    const line = t.replace(/\s+/g, ' ').trim()
    if (line) return line.slice(0, 120)
  }
  return ''
}

function readJsonlTextTail(filePath: string): { content: string; mtimeMs: number; size: number } | null {
  try {
    const st = statSync(filePath)
    if (!st.isFile()) return null
    if (st.size <= MAX_JSONL_BYTES) {
      return { content: readFileSync(filePath, 'utf8'), mtimeMs: st.mtimeMs, size: st.size }
    }
    const buf = readFileSync(filePath)
    const slice = buf.subarray(buf.length - MAX_JSONL_BYTES).toString('utf8')
    const nl = slice.indexOf('\n')
    return {
      content: nl >= 0 ? slice.slice(nl + 1) : slice,
      mtimeMs: st.mtimeMs,
      size: st.size,
    }
  } catch {
    return null
  }
}

function parseTranscriptFile(
  filePath: string,
  meta: {
    rawId: string
    sessionId: string
    cwd: string
    model: string
    provider: string
    updatedAt: number
    totalTokens: number
    contextTokens: number
  },
): OpenClawTranscriptSnapshot | null {
  const cached = transcriptCache.get(filePath)
  try {
    const st = statSync(filePath)
    if (cached && cached.mtimeMs === st.mtimeMs && cached.size === st.size) {
      return cached.snapshot
    }
  } catch {
    return null
  }

  const read = readJsonlTextTail(filePath)
  if (!read) return null

  const messages: ChatMessage[] = []
  const toolIndex = new Map<string, ToolTrace>()
  const buckets = createEmptyContextBuckets()
  let lastModel = meta.model
  let lastProvider = meta.provider
  let lastUpdatedAt = Math.max(meta.updatedAt, Math.round(read.mtimeMs))
  let totalInput = 0
  let totalOutput = 0
  let totalCacheRead = 0
  let totalCacheWrite = 0
  let lastPromptUsed = 0
  let turns = 0
  let steps = 0
  let toolCalls = 0

  const lines = read.content.split(/\r?\n/)
  for (const line of lines) {
    const trimmed = line.trim()
    if (!trimmed || trimmed[0] !== '{') continue
    let rec: Record<string, unknown>
    try {
      rec = JSON.parse(trimmed) as Record<string, unknown>
    } catch {
      continue
    }

    const recType = String(rec.type ?? '').toLowerCase()
    const ts = parseTimestampMs(rec.timestamp) || lastUpdatedAt
    if (ts > lastUpdatedAt) lastUpdatedAt = ts

    if (recType === 'compaction') {
      const summary = typeof rec.summary === 'string' ? rec.summary : ''
      if (summary) buckets.compaction += estimateTextTokens(summary)
      continue
    }
    if (recType !== 'message') continue

    const msgObj = rec.message && typeof rec.message === 'object'
      ? (rec.message as Record<string, unknown>)
      : rec
    const roleRaw = String(msgObj.role ?? '').toLowerCase()
    const msgTs = parseTimestampMs(msgObj.timestamp) || ts
    if (msgTs > lastUpdatedAt) lastUpdatedAt = msgTs

    if (typeof msgObj.model === 'string' && msgObj.model.trim() !== '') {
      lastModel = msgObj.model.trim()
    }
    if (typeof msgObj.provider === 'string' && msgObj.provider.trim() !== '') {
      lastProvider = msgObj.provider.trim()
    }

    const usage = msgObj.usage && typeof msgObj.usage === 'object'
      ? (msgObj.usage as Record<string, unknown>)
      : null
    if (usage) {
      const inp = Number(usage.input ?? usage.inputTokens ?? usage.prompt_tokens ?? 0) || 0
      const out = Number(usage.output ?? usage.outputTokens ?? usage.completion_tokens ?? 0) || 0
      const cr = Number(usage.cacheRead ?? usage.cache_read_input_tokens ?? 0) || 0
      const cw = Number(usage.cacheWrite ?? usage.cache_creation_input_tokens ?? 0) || 0
      totalInput += Math.max(0, inp)
      totalOutput += Math.max(0, out)
      totalCacheRead += Math.max(0, cr)
      totalCacheWrite += Math.max(0, cw)
      const turnPrompt = Math.max(0, inp) + Math.max(0, cr) + Math.max(0, cw)
      const turnTotal = Number(usage.totalTokens ?? usage.total_tokens ?? 0) || (turnPrompt + Math.max(0, out))
      if (turnPrompt > 0) {
        lastPromptUsed = turnPrompt
      } else if (turnTotal > 0) {
        lastPromptUsed = turnTotal
      }
    }

    const extracted = extractTextFromContent(msgObj.content ?? msgObj.text)

    if (roleRaw === 'toolresult' || roleRaw === 'tool') {
      const callId = String(msgObj.toolCallId ?? msgObj.tool_call_id ?? '')
      const isErr = msgObj.isError === true || msgObj.is_error === true
      const tr = callId ? toolIndex.get(callId) : undefined
      if (tr) {
        tr.status = isErr ? 'err' : 'ok'
      }
      if (extracted.text) {
        buckets.tool_result += estimateTextTokens(extracted.text)
      }
      for (const item of extracted.toolResultTexts) {
        const hit = item.callId ? toolIndex.get(item.callId) : undefined
        if (hit && item.isError) hit.status = 'err'
        if (item.text) buckets.tool_result += estimateTextTokens(item.text)
      }
      continue
    }

    if (roleRaw === 'user') {
      if (!extracted.text) continue
      turns++
      buckets.user += estimateTextTokens(extracted.text)
      messages.push({
        seq: messages.length + 1,
        role: 'user',
        text: extracted.text,
        time: msgTs,
      })
      continue
    }

    if (roleRaw === 'assistant') {
      steps++
      for (const t of extracted.tools) {
        toolCalls++
        toolIndex.set(t.id, t)
        buckets.tool_call += estimateTextTokens(`${t.name} ${t.summary}`)
      }
      if (extracted.text) buckets.assistant += estimateTextTokens(extracted.text)
      if (extracted.thinking) buckets.assistant += estimateTextTokens(extracted.thinking)

      const prev = messages.length > 0 ? messages[messages.length - 1] : undefined
      const isPureToolStep = !extracted.text && (extracted.tools.length > 0 || extracted.thinking !== '')
      if (prev && prev.role === 'assistant' && isPureToolStep && !prev.text) {
        if (extracted.thinking) {
          prev.thinking = prev.thinking ? `${prev.thinking}\n\n${extracted.thinking}` : extracted.thinking
        }
        if (extracted.tools.length > 0) {
          prev.tools = [...(prev.tools ?? []), ...extracted.tools]
        }
        prev.time = msgTs
      } else if (extracted.text || extracted.thinking || extracted.tools.length > 0) {
        messages.push({
          seq: messages.length + 1,
          role: 'assistant',
          text: extracted.text,
          thinking: extracted.thinking || undefined,
          tools: extracted.tools.length > 0 ? extracted.tools : undefined,
          time: msgTs,
        })
      }
    }
  }

  const usedTokens = lastPromptUsed > 0 ? lastPromptUsed : meta.totalTokens
  const context = buildContextUsage(usedTokens, lastModel, buckets, meta.contextTokens)
  const hasUsage = totalInput + totalOutput + totalCacheRead + totalCacheWrite > 0 || turns > 0
  const stats: SessionStats | null = hasUsage
    ? {
        turns,
        steps,
        toolCalls,
        tokens: {
          uncachedInputTokens: totalInput,
          outputTokens: totalOutput,
          cacheReadTokens: totalCacheRead,
          cacheWriteTokens: totalCacheWrite,
        },
      }
    : null

  const snapshot: OpenClawTranscriptSnapshot = {
    rawId: meta.rawId,
    sessionId: meta.sessionId,
    messages,
    preview: previewLineFromMessages(messages),
    model: lastModel,
    provider: lastProvider,
    cwd: meta.cwd,
    updatedAt: lastUpdatedAt,
    context,
    stats,
    fileMtimeMs: read.mtimeMs,
  }

  transcriptCache.delete(filePath)
  transcriptCache.set(filePath, {
    file: filePath,
    mtimeMs: read.mtimeMs,
    size: read.size,
    snapshot,
  })
  while (transcriptCache.size > TRANSCRIPT_CACHE_CAP) {
    const oldest = transcriptCache.keys().next().value
    if (oldest === undefined) break
    transcriptCache.delete(oldest)
  }

  return snapshot
}

/** 扫描 `~/.openclaw/agents/<agentId>/sessions/` 下的全部本地 OpenClaw 会话。 */
export function listOpenClawDiskSessions(limit = 60): OpenClawDiskSession[] {
  const cfg = readOpenClawConfig()
  const agentsDir = join(cfg.stateDir, 'agents')
  if (!existsSync(agentsDir)) return []

  const results: OpenClawDiskSession[] = []
  const seenKeys = new Set<string>()
  const seenFiles = new Set<string>()

  let agentDirs: string[] = []
  try {
    agentDirs = readdirSync(agentsDir, { withFileTypes: true })
      .filter((d) => d.isDirectory())
      .map((d) => d.name)
  } catch {
    return []
  }

  for (const agentId of agentDirs) {
    const sessionsDir = join(agentsDir, agentId, 'sessions')
    if (!existsSync(sessionsDir)) continue
    const workspace = cfg.agentWorkspaces[agentId] || cfg.defaultWorkspace
    const storePath = join(sessionsDir, 'sessions.json')

    if (existsSync(storePath)) {
      try {
        const parsed = parseLooseJson(readFileSync(storePath, 'utf8'))
        if (parsed) {
          for (const [sessionKey, val] of Object.entries(parsed)) {
            if (!val || typeof val !== 'object' || Array.isArray(val)) continue
            const entry = val as Record<string, unknown>
            const sessionId = typeof entry.sessionId === 'string' ? entry.sessionId.trim() : ''
            let sessionFile = typeof entry.sessionFile === 'string' ? expandHome(entry.sessionFile) : ''
            if (sessionFile && !isAbsolute(sessionFile)) {
              sessionFile = resolve(sessionsDir, sessionFile)
            }
            if ((!sessionFile || !existsSync(sessionFile)) && sessionId) {
              const candidate = join(sessionsDir, `${sessionId}.jsonl`)
              if (existsSync(candidate)) sessionFile = candidate
            }
            if (sessionFile) seenFiles.add(sessionFile.toLowerCase())

            let updatedAt = parseTimestampMs(entry.updatedAt)
            if (sessionFile && existsSync(sessionFile)) {
              try {
                const st = statSync(sessionFile)
                if (st.mtimeMs > updatedAt) updatedAt = Math.round(st.mtimeMs)
              } catch {
                // ignore
              }
            }
            const rawModel = typeof entry.model === 'string' ? entry.model.trim() : ''
            const rawProv = typeof entry.modelProvider === 'string' ? entry.modelProvider.trim() : ''
            const fullModel = rawModel
              ? (rawModel.includes('/') || !rawProv ? rawModel : `${rawProv}/${rawModel}`)
              : cfg.defaultModel
            const split = splitProviderModel(fullModel)
            const totalTokens = Number(entry.totalTokens ?? 0) || 0
            const contextTokens = Number(entry.contextTokens ?? 0) || 0
            const rawId = sessionKey.trim() || sessionId
            if (!rawId || seenKeys.has(rawId)) continue
            seenKeys.add(rawId)

            results.push({
              rawId,
              sessionKey: rawId,
              sessionId: sessionId || rawId,
              agentId,
              title: readableSessionTitle(rawId, agentId, entry),
              cwd: workspace,
              updatedAt: updatedAt || Date.now(),
              preview: '',
              model: fullModel,
              provider: rawProv || split.provider,
              sessionFile,
              totalTokens,
              contextTokens,
            })
          }
        }
      } catch {
        // 忽略损坏的 sessions.json
      }
    }

    // 兜底扫描未索引进 sessions.json 的 .jsonl 文件
    try {
      const files = readdirSync(sessionsDir)
      for (const fname of files) {
        if (!fname.endsWith('.jsonl') || fname.includes('.deleted.') || fname.includes('.reset.')) continue
        const fullPath = join(sessionsDir, fname)
        if (seenFiles.has(fullPath.toLowerCase())) continue
        const st = statSync(fullPath)
        if (!st.isFile() || st.size === 0) continue
        const sid = basename(fname, '.jsonl')
        const rawId = `agent:${agentId}:${sid}`
        if (seenKeys.has(rawId)) continue
        seenKeys.add(rawId)
        results.push({
          rawId,
          sessionKey: rawId,
          sessionId: sid,
          agentId,
          title: readableSessionTitle(rawId, agentId),
          cwd: workspace,
          updatedAt: Math.round(st.mtimeMs),
          preview: '',
          model: cfg.defaultModel,
          provider: splitProviderModel(cfg.defaultModel).provider,
          sessionFile: fullPath,
          totalTokens: 0,
          contextTokens: 0,
        })
      }
    } catch {
      // ignore
    }
  }

  results.sort((a, b) => b.updatedAt - a.updatedAt)
  const top = results.slice(0, Math.max(1, limit))

  // 为前 16 条活跃会话预读摘要与首句标题（走 mtime+size 缓存，毫秒级开销）
  for (let i = 0; i < Math.min(16, top.length); i++) {
    const row = top[i]
    if (!row || !row.sessionFile) continue
    const snap = parseTranscriptFile(row.sessionFile, {
      rawId: row.rawId,
      sessionId: row.sessionId,
      cwd: row.cwd,
      model: row.model,
      provider: row.provider,
      updatedAt: row.updatedAt,
      totalTokens: row.totalTokens,
      contextTokens: row.contextTokens,
    })
    if (!snap) continue
    row.preview = snap.preview
    if (snap.updatedAt > row.updatedAt) row.updatedAt = snap.updatedAt
    if (snap.model) row.model = snap.model
    if (row.title.startsWith('OpenClaw ·') || row.title === 'OpenClaw 主会话') {
      const firstUser = snap.messages.find((m) => m.role === 'user' && m.text.trim() !== '')
      if (firstUser && row.title.startsWith('OpenClaw ·')) {
        row.title = firstUser.text.replace(/\s+/g, ' ').trim().slice(0, 36)
      }
    }
  }

  return top
}

/** 按 sessionKey 或 sessionId 定位并读取单条 OpenClaw 会话完整磁盘转录。 */
export function readOpenClawTranscript(rawId: string): OpenClawTranscriptSnapshot | null {
  const clean = rawId.trim()
  if (!clean) return null
  const all = listOpenClawDiskSessions(200)
  const hit = all.find((s) => s.rawId === clean || s.sessionKey === clean || s.sessionId === clean)
  if (!hit || !hit.sessionFile) return null
  return parseTranscriptFile(hit.sessionFile, {
    rawId: hit.rawId,
    sessionId: hit.sessionId,
    cwd: hit.cwd,
    model: hit.model,
    provider: hit.provider,
    updatedAt: hit.updatedAt,
    totalTokens: hit.totalTokens,
    contextTokens: hit.contextTokens,
  })
}
