/**
 * Antigravity 实时磁盘转录读取器：
 * - 直接按字节偏移增量读取 `~/.gemini/antigravity/brain/<id>/.system_generated/logs/transcript.jsonl`，
 *   同步桌面端与手机端发出的全部最新消息、思考过程与工具调用轨迹；
 * - 结合只读 SQLite `conversations/<id>.db`（`steps.status === 2`）及 `-wal` 时间戳实时感知
 *   桌面端「正在思考（step_type=15） / 正在执行工具（step_type=132）」状态，无需等待回合结束。
 */
import { closeSync, existsSync, openSync, readdirSync, readFileSync, readSync, rmSync, statSync } from 'node:fs'
import { createRequire } from 'node:module'
import { homedir } from 'node:os'
import { basename, join } from 'node:path'
import { atomicWriteSync } from '../state.ts'
import {
  buildContextUsage,
  createEmptyContextBuckets,
  estimateTextTokens,
  registerModelContextWindow,
  type ContextRawBuckets,
} from '../context-usage.ts'
import type { ContextUsage, SessionStats } from '../projections.ts'
import {
  applyTaskToolCall,
  cloneTaskSteps,
  settleTasksOnTurnEnd,
  shouldResetTasksOnNewUserTurn,
  type TaskStep,
} from '../task-steps.ts'
import type { ChatMessage, ToolTrace } from '../transcript.ts'

const MAX_CACHE_ENTRIES = 24
const MAX_THINKING_CHARS = 4000
const RECENT_WAL_MS = 90_000
const MAX_RECENT_READ_BYTES = 24 * 1024 * 1024
const RUNNING_HYSTERESIS_MS = 9_000
const INTER_STEP_GRACE_MS = 18_000

export const MOBILE_MSG_MARKER = '[Agent Mobile 手机消息]'
export const MOBILE_ATT_MARKER = '[Agent Mobile 附件]'

interface SqliteDbLike {
  prepare(sql: string): { all(...args: unknown[]): Array<Record<string, unknown>> }
  close(): void
}

type DatabaseSyncCtor = new (path: string, opts?: { readOnly?: boolean }) => SqliteDbLike

let sqliteCtorLoaded = false
let sqliteCtor: DatabaseSyncCtor | null = null

function getSqliteCtor(): DatabaseSyncCtor | null {
  if (sqliteCtorLoaded) return sqliteCtor
  sqliteCtorLoaded = true
  try {
    const req = createRequire(import.meta.url)
    const mod = req('node:sqlite') as { DatabaseSync?: DatabaseSyncCtor }
    if (typeof mod?.DatabaseSync === 'function') {
      sqliteCtor = mod.DatabaseSync
    }
  } catch {
    sqliteCtor = null
  }
  return sqliteCtor
}

export interface AntigravityBgTask {
  idx: number
  id: string
  summary: string
  lastLine: string
  logTail: string
  logMtimeMs: number
}

export interface AntigravityLiveState {
  running: boolean
  sqliteActive: boolean
  phase: 'idle' | 'thinking' | 'tool'
  walMtimeMs: number
  maxStepIdx: number
  bgTasks: AntigravityBgTask[]
}

export interface AntigravityTranscriptSnapshot {
  messages: ChatMessage[]
  tasks: TaskStep[]
  context: ContextUsage | null
  stats: SessionStats
  model: string
  running: boolean
  sqliteActive: boolean
  bgTaskCount: number
  phase: 'idle' | 'thinking' | 'tool'
  terminalSettled?: boolean
  updatedAt: number
  preview: string
}

interface ParsedSessionState {
  filePath: string
  fileSize: number
  fileMtimeMs: number
  byteOffset: number
  leftover: string
  messages: ChatMessage[]
  tasks: TaskStep[]
  activeAssistant: ChatMessage | null
  pendingToolIndices: number[]
  pendingToolIsSkill: boolean[]
  turnStartTime: number
  turnTokensIn: number
  turnTokensOut: number
  lastPromptTokens: number
  stats: SessionStats
  windowBuckets: ContextRawBuckets
  model: string
  liveFocus: string
  lastStepType: string
  lastStepStatus: string
  lastStepHasTools: boolean
  lastEventTime: number
  walCacheMtime: number
  walCacheSize: number
  walCacheCheckedAt: number
  walCacheState: AntigravityLiveState | null
  walCacheFromGrace: boolean
  lastRunningTrueAt: number
  genMetaCacheSig: string
  genMetaContextWindow: number
}

interface BridgeLiveHint {
  running: boolean
  toolId?: string
  toolName?: string
  toolInput?: string
  toolStatus?: 'run' | 'ok' | 'err'
  updatedAt: number
}

const cache = new Map<string, ParsedSessionState>()
const abortedAtMap = new Map<string, number>()
const bridgeLiveHints = new Map<string, BridgeLiveHint>()

/** 供 agent-mobile-bridge Hook 写入实时工具执行提示（合并进权威磁盘快照，避免与 SSE 产生双气泡竞争）。 */
export function setAntigravityBridgeLiveHint(
  rawId: string,
  hint: { running: boolean; toolId?: string; toolName?: string; toolInput?: string; toolStatus?: 'run' | 'ok' | 'err' },
): void {
  if (!hint.running) {
    bridgeLiveHints.delete(rawId)
    return
  }
  bridgeLiveHints.set(rawId, { ...hint, updatedAt: Date.now() })
}

/** 清除指定会话的 SQLite 滞回宽限与 Bridge 实时运行提示（当桌面 Language Server 明确回报空闲或 Stop 时调用）。 */
export function clearAntigravityLiveGrace(rawId: string): void {
  bridgeLiveHints.delete(rawId)
  const st = cache.get(rawId)
  if (st) {
    st.walCacheState = null
    st.walCacheFromGrace = false
    st.lastRunningTrueAt = 0
  }
}

/** 记录会话被用户主动中断的时刻，立即清除运行中缓存，防止中断后残留「正在思考」态。 */
export function markAntigravityAborted(rawId: string): void {
  abortedAtMap.set(rawId, Date.now())
  clearAntigravityLiveGrace(rawId)
}

/** 清除主动中断标记（当用户发起新一轮对话时调用）。 */
export function clearAntigravityAborted(rawId: string): void {
  abortedAtMap.delete(rawId)
}

function baseAntigravityDir(): string {
  return join(homedir(), '.gemini', 'antigravity')
}

export function antigravityTranscriptPath(rawId: string): string {
  const full = antigravityFullTranscriptPath(rawId)
  try {
    if (existsSync(full) && statSync(full).size > 0) return full
  } catch {
    // fallback to compact transcript
  }
  return join(baseAntigravityDir(), 'brain', rawId, '.system_generated', 'logs', 'transcript.jsonl')
}

function antigravityFullTranscriptPath(rawId: string): string {
  return join(baseAntigravityDir(), 'brain', rawId, '.system_generated', 'logs', 'transcript_full.jsonl')
}

function sanitizeCompactTruncation(text: string): string {
  if (!text.includes('<truncated ')) return text
  return text.replace(/<truncated\s+\d+\s+bytes>/gi, '…')
}

interface FullContextCacheState {
  filePath: string
  byteOffset: number
  leftover: string
  buckets: ContextRawBuckets
  pendingSkillQueue: boolean[]
  lastPromptTokens: number
  model: string
}

const fullContextCache = new Map<string, FullContextCacheState>()
const MAX_FULL_TAIL_BYTES = 12 * 1024 * 1024

function isSkillToolCall(name: string, rawArgs: unknown): boolean {
  if (name === 'skill') return true
  if (rawArgs && typeof rawArgs === 'object') {
    const a = rawArgs as Record<string, unknown>
    const p = unquoteArg(a.Path || a.AbsolutePath || a.TargetFile || '')
    if (/skill\.md$/i.test(p) || /[\\/]skills[\\/]/i.test(p)) return true
  }
  return false
}

function ingestContextLine(
  buckets: ContextRawBuckets,
  pendingSkillQueue: boolean[],
  obj: Record<string, unknown>,
): { promptTokens: number; model: string } {
  const type = typeof obj.type === 'string' ? obj.type : ''
  const source = typeof obj.source === 'string' ? obj.source : ''
  const content = typeof obj.content === 'string' ? obj.content : ''
  let promptTokens = 0
  let model = ''

  if (type === 'CHECKPOINT') {
    buckets.tool_result = 0
    buckets.assistant = 0
    buckets.tool_call = 0
    buckets.skill = 0
    buckets.compaction = 0
    buckets.subagent = 0
    buckets.system = 0
    buckets.user = 0
    pendingSkillQueue.length = 0
    if (content) buckets.compaction += estimateTextTokens(content)
    return { promptTokens, model }
  }

  if (type === 'SYSTEM_MESSAGE' || source === 'SYSTEM') {
    if (content) {
      if (content.includes('[Message]') || content.includes('sender=')) {
        buckets.subagent += estimateTextTokens(content)
      } else {
        buckets.system += estimateTextTokens(content)
      }
    }
    return { promptTokens, model }
  }

  if (type === 'USER_INPUT' || source === 'USER_EXPLICIT' || source === 'USER') {
    const mediaArr = Array.isArray(obj.media) ? obj.media : []
    const text = extractUserText(content, 0)
    if (text.includes('[Message]') && text.includes('sender=')) {
      buckets.subagent += estimateTextTokens(text)
    } else if (text || mediaArr.length > 0) {
      buckets.user += estimateTextTokens(text) + mediaArr.length * 258
    }
    return { promptTokens, model }
  }

  if (type === 'PLANNER_RESPONSE') {
    if (typeof obj.model === 'string' && obj.model.trim() !== '') {
      model = obj.model.trim()
    }
    const inTok = typeof obj.input_tokens === 'number' ? obj.input_tokens : 0
    const crTok = typeof obj.cache_read_tokens === 'number' ? obj.cache_read_tokens : 0
    const cwTok = typeof obj.cache_write_tokens === 'number' ? obj.cache_write_tokens : 0
    if (inTok + crTok + cwTok > 0) promptTokens = inTok + crTok + cwTok

    if (content) buckets.assistant += estimateTextTokens(content)
    if (typeof obj.thinking === 'string' && obj.thinking) {
      buckets.assistant += estimateTextTokens(obj.thinking)
    }
    const toolCalls = Array.isArray(obj.tool_calls) ? obj.tool_calls : []
    pendingSkillQueue.length = 0
    for (const rawTc of toolCalls) {
      if (!rawTc || typeof rawTc !== 'object') continue
      const tc = rawTc as Record<string, unknown>
      const name = typeof tc.name === 'string' ? tc.name : ''
      pendingSkillQueue.push(isSkillToolCall(name, tc.args))
      try {
        buckets.tool_call += estimateTextTokens(JSON.stringify(tc))
      } catch {
        buckets.tool_call += 20
      }
    }
    return { promptTokens, model }
  }

  if (type === 'GENERIC' && source === 'MODEL') {
    const isSkill = pendingSkillQueue.shift() === true
    if (content) {
      const tok = estimateTextTokens(content)
      if (isSkill || /---\s*\nname:[\s\S]{0,200}description:/i.test(content.slice(0, 400))) {
        buckets.skill += tok
      } else {
        buckets.tool_result += tok
      }
    }
  }
  return { promptTokens, model }
}

/** 增量读取完整未截断转录 `transcript_full.jsonl`，获取精确活跃上下文构成。 */
function readFullTranscriptContext(rawId: string): {
  buckets: ContextRawBuckets
  promptTokens: number
  model: string
} | null {
  const filePath = antigravityFullTranscriptPath(rawId)
  let st: ReturnType<typeof statSync>
  try {
    st = statSync(filePath)
    if (!st.isFile() || st.size === 0) return null
  } catch {
    return null
  }

  let ctxSt = fullContextCache.get(rawId)
  if (!ctxSt || ctxSt.filePath !== filePath || st.size < ctxSt.byteOffset) {
    ctxSt = {
      filePath,
      byteOffset: 0,
      leftover: '',
      buckets: createEmptyContextBuckets(),
      pendingSkillQueue: [],
      lastPromptTokens: 0,
      model: '',
    }
  }

  if (st.size > ctxSt.byteOffset) {
    if (ctxSt.byteOffset === 0 && st.size > MAX_FULL_TAIL_BYTES) {
      ctxSt.byteOffset = st.size - MAX_FULL_TAIL_BYTES
    }
    const delta = readBytes(filePath, ctxSt.byteOffset, st.size - ctxSt.byteOffset)
    ctxSt.byteOffset = st.size
    const combined = ctxSt.leftover + delta
    const lines = combined.split('\n')
    ctxSt.leftover = lines.pop() ?? ''
    for (const rawLine of lines) {
      const line = rawLine.trim()
      if (!line) continue
      try {
        const parsed = JSON.parse(line) as unknown
        if (!parsed || typeof parsed !== 'object') continue
        const info = ingestContextLine(ctxSt.buckets, ctxSt.pendingSkillQueue, parsed as Record<string, unknown>)
        if (info.promptTokens > 0) ctxSt.lastPromptTokens = info.promptTokens
        if (info.model) ctxSt.model = info.model
      } catch {
        // 跳过首片半行或异常 JSON
      }
    }
  }

  fullContextCache.delete(rawId)
  fullContextCache.set(rawId, ctxSt)
  while (fullContextCache.size > MAX_CACHE_ENTRIES) {
    const oldest = fullContextCache.keys().next().value
    if (oldest === undefined) break
    fullContextCache.delete(oldest)
  }

  return {
    buckets: ctxSt.buckets,
    promptTokens: ctxSt.lastPromptTokens,
    model: ctxSt.model,
  }
}

export function antigravityDbPath(rawId: string): string {
  return join(baseAntigravityDir(), 'conversations', `${rawId}.db`)
}

function unquoteArg(val: unknown): string {
  if (typeof val !== 'string') {
    return val === undefined || val === null ? '' : String(val)
  }
  const s = val.trim()
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
    try {
      const parsed = JSON.parse(s)
      if (typeof parsed === 'string') return parsed
    } catch {
      return s.slice(1, -1)
    }
  }
  return s
}

function formatToolSummary(name: string, rawArgs: unknown): string {
  if (!rawArgs || typeof rawArgs !== 'object') return ''
  const args = rawArgs as Record<string, unknown>
  const summary = unquoteArg(args.toolSummary || args.Description || args.focus || args.query)
  if (summary) return summary.slice(0, 140)

  const pathVal = unquoteArg(args.Path || args.AbsolutePath || args.TargetFile || args.ScriptPath)
  if (pathVal) {
    const base = basename(pathVal.replace(/\\/g, '/'))
    return base || pathVal.slice(-80)
  }

  const cmdVal = unquoteArg(args.CommandLine)
  if (cmdVal) {
    return cmdVal.replace(/\s+/g, ' ').trim().slice(0, 120)
  }

  if (name === 'update_steps' && typeof args.steps === 'string') {
    return '更新执行计划'
  }

  for (const k of Object.keys(args)) {
    const v = unquoteArg(args[k]).replace(/\s+/g, ' ').trim()
    if (v) return `${k}: ${v}`.slice(0, 100)
  }
  return ''
}

function summarizeMobileAttachmentBlock(attBlock: string): string {
  const lines = attBlock
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter((l) => l.startsWith('- '))
  if (lines.length === 0) return ''
  const allImg = lines.every((l) => /\.(png|jpe?g|webp|gif)$/i.test(l))
  if (allImg) {
    return lines.length === 1 ? '[已附带 1 张图片]' : `[已附带 ${String(lines.length)} 张图片]`
  }
  return lines.length === 1 ? '[已附带 1 个附件]' : `[已附带 ${String(lines.length)} 个附件]`
}

function stripMobileAttachmentDirective(body: string): string {
  const idx = body.indexOf(MOBILE_ATT_MARKER)
  if (idx < 0) return body.trim()
  const main = body.slice(0, idx).trim()
  const attNote = summarizeMobileAttachmentBlock(body.slice(idx + MOBILE_ATT_MARKER.length))
  if (main && attNote) return `${main}\n${attNote}`
  return main || attNote
}

/** 识别经 `agentapi send-message` 由 Agent Mobile 手机端投递的真实用户消息（非本机系统通知）。 */
function extractMobileBridgeUserMessage(rawContent: string): string | null {
  if (!rawContent || !rawContent.includes(MOBILE_MSG_MARKER)) return null
  const m = /<SYSTEM_MESSAGE>[\s\S]*?\[Message\][^\n]*?\bcontent=([\s\S]*?)\r?\n?<\/SYSTEM_MESSAGE>/i.exec(rawContent)
  const extracted = (m ? m[1] : rawContent).trim()
  if (!extracted.startsWith(MOBILE_MSG_MARKER)) return null
  const body = extracted.slice(MOBILE_MSG_MARKER.length).trim()
  const clean = stripMobileAttachmentDirective(body)
  return clean || null
}

function extractUserText(rawContent: string, mediaCount: number): string {
  let body = ''
  const m = /<USER_REQUEST>([\s\S]*?)<\/USER_REQUEST>/i.exec(rawContent)
  if (m) {
    body = m[1].trim()
  } else {
    body = rawContent
      .replace(/<ADDITIONAL_METADATA>[\s\S]*?<\/ADDITIONAL_METADATA>/gi, '')
      .replace(/<\/?USER_REQUEST>/gi, '')
      .trim()
  }
  body = stripMobileAttachmentDirective(body)
  if (mediaCount > 0) {
    const note = mediaCount === 1 ? '[已附带 1 张图片]' : `[已附带 ${String(mediaCount)} 张图片]`
    return body ? `${body}\n${note}` : note
  }
  return body
}

function parseIsoTimeOptional(raw: unknown): number {
  if (typeof raw === 'number' && Number.isFinite(raw) && raw > 946_684_800_000) return raw
  if (typeof raw === 'string' && raw.trim() !== '') {
    const t = Date.parse(raw)
    if (Number.isFinite(t) && t > 946_684_800_000) return t
  }
  return 0
}

function appendThinking(prev: string | undefined, chunk: string): string {
  const clean = chunk.trim()
  if (!clean) return prev ?? ''
  const combined = prev && prev.trim() !== '' ? `${prev.trim()}\n\n${clean}` : clean
  if (combined.length <= MAX_THINKING_CHARS) return combined
  return combined.slice(combined.length - MAX_THINKING_CHARS)
}

function ensureAssistant(state: ParsedSessionState, ts: number): ChatMessage {
  if (!state.activeAssistant) {
    const m: ChatMessage = {
      seq: state.messages.length + 1,
      role: 'assistant',
      text: '',
      thinking: '',
      tools: [],
      time: ts,
    }
    state.messages.push(m)
    state.activeAssistant = m
    state.pendingToolIndices = []
    if (state.turnStartTime === 0) state.turnStartTime = ts
  }
  return state.activeAssistant
}

function finalizeAssistantTools(msg: ChatMessage | null): void {
  if (!msg?.tools) return
  for (const t of msg.tools) {
    if (t.status === 'run') t.status = 'ok'
  }
}

function ingestTranscriptLine(state: ParsedSessionState, rawLine: string): void {
  const line = rawLine.trim()
  if (!line) return
  let obj: Record<string, unknown>
  try {
    const parsed = JSON.parse(line)
    if (!parsed || typeof parsed !== 'object') return
    obj = parsed as Record<string, unknown>
  } catch {
    return
  }

  const type = typeof obj.type === 'string' ? obj.type : ''
  const source = typeof obj.source === 'string' ? obj.source : ''
  const status = typeof obj.status === 'string' ? obj.status : ''
  const parsedTs = parseIsoTimeOptional(obj.created_at)
  if (parsedTs > state.lastEventTime) state.lastEventTime = parsedTs
  const ts = parsedTs > 0 ? parsedTs : (state.lastEventTime || state.fileMtimeMs || Date.now())

  const ctxInfo = ingestContextLine(state.windowBuckets, state.pendingToolIsSkill, obj)
  if (ctxInfo.promptTokens > 0) state.lastPromptTokens = ctxInfo.promptTokens

  if (type === 'CHECKPOINT') {
    return
  }

  if (type === 'SYSTEM_MESSAGE' || source === 'SYSTEM') {
    const rawContent = typeof obj.content === 'string' ? sanitizeCompactTruncation(obj.content) : ''
    const mobileUserText = extractMobileBridgeUserMessage(rawContent)
    if (!mobileUserText) {
      // 跳过非手机端发出的系统注入与子代理通知，避免污染用户可见对话
      return
    }
    state.stats.turns += 1
    finalizeAssistantTools(state.activeAssistant)
    state.activeAssistant = null
    state.pendingToolIndices = []
    state.liveFocus = ''
    state.turnStartTime = ts
    state.turnTokensIn = 0
    state.turnTokensOut = 0
    state.lastStepType = 'USER_INPUT'
    state.lastStepStatus = status || 'DONE'
    state.lastStepHasTools = false
    if (shouldResetTasksOnNewUserTurn(state.tasks)) {
      state.tasks = []
    }
    state.messages.push({
      seq: state.messages.length + 1,
      role: 'user',
      text: mobileUserText,
      time: ts,
    })
    return
  }

  if (type === 'USER_INPUT' || source === 'USER_EXPLICIT' || source === 'USER') {
    state.stats.turns += 1
    finalizeAssistantTools(state.activeAssistant)
    state.activeAssistant = null
    state.pendingToolIndices = []
    state.liveFocus = ''
    state.turnStartTime = ts
    state.turnTokensIn = 0
    state.turnTokensOut = 0

    const rawContent = typeof obj.content === 'string' ? sanitizeCompactTruncation(obj.content) : ''
    const mediaArr = Array.isArray(obj.media) ? obj.media : []
    const text = extractUserText(rawContent, mediaArr.length)
    state.lastStepType = 'USER_INPUT'
    state.lastStepStatus = status || 'DONE'
    state.lastStepHasTools = false
    if (!text) return
    if (shouldResetTasksOnNewUserTurn(state.tasks)) {
      state.tasks = []
    }

    state.messages.push({
      seq: state.messages.length + 1,
      role: 'user',
      text,
      time: ts,
    })
    return
  }

  if (type === 'PLANNER_RESPONSE') {
    const a = ensureAssistant(state, ts)
    if (typeof obj.model === 'string' && obj.model.trim() !== '') {
      state.model = obj.model.trim()
    }
    const rawIn = typeof obj.input_tokens === 'number' && obj.input_tokens > 0 ? obj.input_tokens : 0
    const rawCr = typeof obj.cache_read_tokens === 'number' && obj.cache_read_tokens > 0 ? obj.cache_read_tokens : 0
    const rawCw = typeof obj.cache_write_tokens === 'number' && obj.cache_write_tokens > 0 ? obj.cache_write_tokens : 0
    const outTok = typeof obj.output_tokens === 'number' && obj.output_tokens > 0 ? obj.output_tokens : 0
    const inTok = rawIn + rawCr
    state.stats.steps += 1
    state.stats.tokens.uncachedInputTokens += rawIn
    state.stats.tokens.cacheReadTokens += rawCr
    state.stats.tokens.cacheWriteTokens += rawCw
    state.stats.tokens.outputTokens += outTok
    if (inTok + rawCw > 0) state.lastPromptTokens = inTok + rawCw
    if (inTok > state.turnTokensIn) state.turnTokensIn = inTok
    state.turnTokensOut += outTok

    if (typeof obj.thinking === 'string' && obj.thinking.trim() !== '') {
      a.thinking = appendThinking(a.thinking, obj.thinking)
    }

    const toolCalls = Array.isArray(obj.tool_calls) ? obj.tool_calls : []
    state.stats.toolCalls += toolCalls.length
    state.pendingToolIndices = []
    if (toolCalls.length > 0) {
      if (!a.tools) a.tools = []
      const stepIdx = typeof obj.step_index === 'number' ? obj.step_index : state.messages.length
      for (let i = 0; i < toolCalls.length; i++) {
        const rawTc = toolCalls[i]
        if (!rawTc || typeof rawTc !== 'object') continue
        const tc = rawTc as Record<string, unknown>
        const name = typeof tc.name === 'string' && tc.name.trim() !== '' ? tc.name.trim() : 'tool'
        const summary = formatToolSummary(name, tc.args)
        if (name === 'update_focus' && summary) {
          state.liveFocus = summary
        }
        const taskMut = applyTaskToolCall(state.tasks, name, tc.args)
        if (taskMut.changed) {
          state.tasks = taskMut.tasks
        }
        const trace: ToolTrace = {
          id: `ag-${String(stepIdx)}-${String(i)}`,
          name,
          summary: summary || name,
          status: 'run',
        }
        a.tools.push(trace)
        state.pendingToolIndices.push(a.tools.length - 1)
      }
    }

    const content = typeof obj.content === 'string' ? sanitizeCompactTruncation(obj.content) : ''
    if (content.trim() !== '') {
      a.text = a.text.trim() !== '' ? `${a.text}\n\n${content}` : content
    }

    state.lastStepType = 'PLANNER_RESPONSE'
    state.lastStepStatus = status || 'DONE'
    state.lastStepHasTools = toolCalls.length > 0

    // 无后续工具调用的 DONE 响应即本轮最终答复
    if (toolCalls.length === 0 && status === 'DONE' && content.trim() !== '') {
      finalizeAssistantTools(a)
      a.turn = {
        status: 'completed',
        ms: state.turnStartTime > 0 ? Math.max(0, ts - state.turnStartTime) : 0,
        tokensIn: state.turnTokensIn,
        tokensOut: state.turnTokensOut,
        atSeq: a.seq,
        finishedAt: ts,
      }
      state.liveFocus = ''
    }
    return
  }

  if (type === 'GENERIC' && source === 'MODEL') {
    state.lastStepType = 'GENERIC'
    state.lastStepStatus = status || 'DONE'
    const a = state.activeAssistant
    if (a?.tools && state.pendingToolIndices.length > 0) {
      const idx = state.pendingToolIndices[0]!
      const trace = a.tools[idx]
      if (trace) {
        if (status === 'RUNNING') {
          trace.status = 'run'
        } else if (status === 'ERROR') {
          trace.status = 'err'
          state.pendingToolIndices.shift()
        } else {
          trace.status = 'ok'
          state.pendingToolIndices.shift()
        }
      }
    }
  }
}

function decodeJsonFieldFromBlob(blob: unknown, key: string): string {
  if (!blob) return ''
  const raw = typeof blob === 'string'
    ? blob
    : (blob instanceof Uint8Array ? Buffer.from(blob).toString('utf8') : '')
  if (!raw) return ''
  const re = new RegExp(`"${key}"\\s*:\\s*"((?:[^"\\\\]|\\\\.)*)"`)
  const m = re.exec(raw)
  if (!m || !m[1]) return ''
  try {
    return JSON.parse(`"${m[1]}"`) as string
  } catch {
    return m[1]
  }
}

function readBgTaskLogTail(rawId: string, stepIdx: number): { lastLine: string; logTail: string; logMtimeMs: number } {
  const logPath = join(baseAntigravityDir(), 'brain', rawId, '.system_generated', 'tasks', `task-${String(stepIdx)}.log`)
  try {
    if (!existsSync(logPath)) return { lastLine: '', logTail: '', logMtimeMs: 0 }
    const st = statSync(logPath)
    if (!st.isFile()) return { lastLine: '', logTail: '', logMtimeMs: 0 }
    const maxTail = 2048
    const start = Math.max(0, st.size - maxTail)
    const raw = readBytes(logPath, start, st.size - start)
    const cleanLines = raw
      .replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '')
      .replace(/\r/g, '\n')
      .split('\n')
      .map((l) => l.trim())
      .filter((l) => l.length > 0)
    const tailSlice = cleanLines.slice(-6)
    const lastLine = tailSlice.length > 0 ? tailSlice[tailSlice.length - 1]!.slice(0, 120) : ''
    return {
      lastLine,
      logTail: tailSlice.join('\n').slice(0, 900),
      logMtimeMs: st.mtimeMs,
    }
  } catch {
    return { lastLine: '', logTail: '', logMtimeMs: 0 }
  }
}

function extractBgTaskFromRow(rawId: string, row: Record<string, unknown>): AntigravityBgTask {
  const idx = Number(row.idx ?? 0)
  const payload = row.step_payload
  const toolSummary = decodeJsonFieldFromBlob(payload, 'toolSummary').trim()
  const cmdLine = decodeJsonFieldFromBlob(payload, 'CommandLine').replace(/\s+/g, ' ').trim()
  const desc = decodeJsonFieldFromBlob(payload, 'Description').trim()
  const summary = (toolSummary || desc || cmdLine || `后台任务 #${String(idx)}`).slice(0, 110)
  const logInfo = readBgTaskLogTail(rawId, idx)
  return {
    idx,
    id: `ag-bg-${String(idx)}`,
    summary,
    lastLine: logInfo.lastLine,
    logTail: logInfo.logTail,
    logMtimeMs: logInfo.logMtimeMs,
  }
}

function probeSqliteLiveState(rawId: string, state?: ParsedSessionState): AntigravityLiveState {
  const dbPath = antigravityDbPath(rawId)
  const walPath = `${dbPath}-wal`
  let walMtimeMs = 0
  let walSize = 0
  try {
    if (existsSync(walPath)) {
      const ws = statSync(walPath)
      walMtimeMs = ws.mtimeMs
      walSize = ws.size
    } else if (existsSync(dbPath)) {
      const ds = statSync(dbPath)
      walMtimeMs = ds.mtimeMs
      walSize = ds.size
    } else {
      return { running: false, sqliteActive: false, phase: 'idle', walMtimeMs: 0, maxStepIdx: 0, bgTasks: [] }
    }
  } catch {
    return { running: false, sqliteActive: false, phase: 'idle', walMtimeMs: 0, maxStepIdx: 0, bgTasks: [] }
  }

  const now = Date.now()
  const ageMs = now - walMtimeMs
  const abortedAt = abortedAtMap.get(rawId) ?? 0
  if (abortedAt > 0) {
    if (now - abortedAt < 30_000 && walMtimeMs <= abortedAt + 4000) {
      return { running: false, sqliteActive: false, phase: 'idle', walMtimeMs, maxStepIdx: 0, bgTasks: [] }
    }
    if (walMtimeMs > abortedAt + 4000 || now - abortedAt >= 30_000) {
      abortedAtMap.delete(rawId)
    }
  }

  // 检查后台任务日志目录最新修改时间：后台下载/编译任务长达数十分钟时 db-wal 可能静止但 task-*.log 仍在持续写入
  let tasksDirMtime = 0
  try {
    const tDir = join(baseAntigravityDir(), 'brain', rawId, '.system_generated', 'tasks')
    if (existsSync(tDir)) {
      tasksDirMtime = statSync(tDir).mtimeMs
    }
  } catch {
    tasksDirMtime = 0
  }

  // 命中缓存：若此前存在真实 SQLite status=2 后台任务，每 1.2s 刷新一次 SQLite 与实时日志尾行；
  // 若此前为空闲且 wal 与 tasks 目录均未变动，直接复用缓存避免反复打开 SQLite。
  if (state && state.walCacheState && state.walCacheMtime === walMtimeMs && state.walCacheSize === walSize) {
    const cachedLive = state.walCacheState
    if (cachedLive.sqliteActive) {
      if (now - state.walCacheCheckedAt < 1200) {
        return cachedLive
      }
      // 超过 1.2s 后继续往下重查 SQLite 与实时 task-*.log 进度
    } else if (cachedLive.running) {
      if (ageMs > RECENT_WAL_MS || (state.walCacheFromGrace && ageMs > INTER_STEP_GRACE_MS)) {
        return { running: false, sqliteActive: false, phase: 'idle', walMtimeMs, maxStepIdx: cachedLive.maxStepIdx, bgTasks: [] }
      }
      return cachedLive
    } else if (tasksDirMtime <= state.walCacheCheckedAt) {
      return cachedLive
    }
  }

  const recentTasksActivity = tasksDirMtime > 0 && now - tasksDirMtime < 60 * 60_000
  if (ageMs > 30 * 60_000 && !recentTasksActivity && !(state?.walCacheState?.sqliteActive)) {
    const idle: AntigravityLiveState = { running: false, sqliteActive: false, phase: 'idle', walMtimeMs, maxStepIdx: 0, bgTasks: [] }
    if (state) {
      state.walCacheMtime = walMtimeMs
      state.walCacheSize = walSize
      state.walCacheCheckedAt = now
      state.walCacheState = idle
      state.walCacheFromGrace = false
    }
    return idle
  }

  const DatabaseSync = getSqliteCtor()
  if (DatabaseSync && existsSync(dbPath)) {
    let db: SqliteDbLike | null = null
    try {
      db = new DatabaseSync(dbPath, { readOnly: true })
      // 必须全表查询 WHERE status = 2，不能仅查最新 8 步：长耗时后台下载/命令步号可能远早于最新回复步！
      const activeRows = db
        .prepare('SELECT idx, step_type, status, task_details, step_payload FROM steps WHERE status = 2 ORDER BY idx DESC LIMIT 12')
        .all()
      const latestRows = db.prepare('SELECT idx, step_type, status FROM steps ORDER BY idx DESC LIMIT 3').all()
      let maxStepIdx = 0
      for (const r of latestRows) {
        const idx = Number(r.idx ?? 0)
        if (idx > maxStepIdx) maxStepIdx = idx
      }
      let running = false
      let sqliteActive = false
      let phase: 'idle' | 'thinking' | 'tool' = 'idle'
      let fromGrace = false
      const bgTasks: AntigravityBgTask[] = []

      if (activeRows.length > 0) {
        running = true
        sqliteActive = true
        let hasThinking = false
        for (const r of activeRows) {
          const idx = Number(r.idx ?? 0)
          if (idx > maxStepIdx) maxStepIdx = idx
          const stepType = Number(r.step_type ?? 0)
          if (stepType === 15) {
            hasThinking = true
          } else if (stepType === 132) {
            bgTasks.push(extractBgTaskFromRow(rawId, r))
          }
        }
        phase = bgTasks.length > 0 ? 'tool' : (hasThinking ? 'thinking' : 'tool')
      }

      // 防御：若最新步刚提交 USER_INPUT（step_type=14）或刚结束工具步（step_type=132）且处于步骤衔接窗口内，判定仍处于思考间隙
      const terminalPlannerDone =
        state !== undefined
        && state.lastStepType === 'PLANNER_RESPONSE'
        && state.lastStepStatus === 'DONE'
        && !state.lastStepHasTools
      if (!running && !terminalPlannerDone && ageMs < INTER_STEP_GRACE_MS && latestRows.length > 0) {
        const latestType = Number(latestRows[0]!.step_type ?? 0)
        const latestStatus = Number(latestRows[0]!.status ?? 0)
        if (latestType === 14 || (latestType === 132 && latestStatus === 3)) {
          running = true
          phase = 'thinking'
          fromGrace = true
        }
      }
      // 若最新步已明确不是终态且距上次确认 running 不足 RUNNING_HYSTERESIS_MS，保持 running 防闪烁（避免步骤衔接间隙抖动）
      if (
        !running
        && state
        && state.lastRunningTrueAt > 0
        && now - state.lastRunningTrueAt < RUNNING_HYSTERESIS_MS
        && !(terminalPlannerDone && ageMs > 900)
      ) {
        running = true
        phase = state.pendingToolIndices.length > 0 ? 'tool' : 'thinking'
        fromGrace = true
      }
      let latestBgMtime = walMtimeMs
      for (const bt of bgTasks) {
        if (bt.logMtimeMs > latestBgMtime) latestBgMtime = bt.logMtimeMs
      }
      const res: AntigravityLiveState = { running, sqliteActive, phase, walMtimeMs: latestBgMtime, maxStepIdx, bgTasks }
      if (state) {
        state.walCacheMtime = walMtimeMs
        state.walCacheSize = walSize
        state.walCacheCheckedAt = now
        state.walCacheState = res
        state.walCacheFromGrace = fromGrace
        if (running && !fromGrace) {
          state.lastRunningTrueAt = now
        }
      }
      return res
    } catch {
      // SQLite 短暂锁冲突时，若 3.5 秒内刚确认过运行态，平滑保持不跳变
      if (state && state.lastRunningTrueAt > 0 && now - state.lastRunningTrueAt < RUNNING_HYSTERESIS_MS) {
        return {
          running: true,
          sqliteActive: state.walCacheState?.sqliteActive === true,
          phase: state.pendingToolIndices.length > 0 ? 'tool' : 'thinking',
          walMtimeMs,
          maxStepIdx: state.walCacheState?.maxStepIdx ?? 0,
          bgTasks: state.walCacheState?.bgTasks ?? [],
        }
      }
      // 锁冲突或旧版 Node 无 node:sqlite 时回退到时间窗启发式
    } finally {
      try {
        db?.close()
      } catch {
        // ignore
      }
    }
  }

  // 无 SQLite 时的降级启发式
  const heuristicRunning =
    ageMs < RECENT_WAL_MS
    && state !== undefined
    && (
      state.lastStepStatus === 'RUNNING'
      || state.lastStepType === 'USER_INPUT'
      || state.lastStepType === 'GENERIC'
      || (state.lastStepType === 'PLANNER_RESPONSE' && state.lastStepHasTools)
    )
  const fallback: AntigravityLiveState = {
    running: heuristicRunning,
    sqliteActive: false,
    phase: heuristicRunning
      ? (state?.pendingToolIndices.length ? 'tool' : 'thinking')
      : 'idle',
    walMtimeMs,
    maxStepIdx: 0,
    bgTasks: [],
  }
  if (state) {
    state.walCacheMtime = walMtimeMs
    state.walCacheSize = walSize
    state.walCacheCheckedAt = now
    state.walCacheState = fallback
    state.walCacheFromGrace = true
  }
  return fallback
}

function readProtoVarint(buf: Uint8Array, pos: number): { val: number; next: number } | null {
  let val = 0
  let shift = 0
  let i = pos
  while (i < buf.length && shift <= 49) {
    const b = buf[i++]!
    val += (b & 0x7f) * (2 ** shift)
    if ((b & 0x80) === 0) return { val, next: i }
    shift += 7
  }
  return null
}

function skipProtoValue(buf: Uint8Array, pos: number, wireType: number): number {
  if (wireType === 0) {
    const v = readProtoVarint(buf, pos)
    return v ? v.next : buf.length
  }
  if (wireType === 1) return Math.min(buf.length, pos + 8)
  if (wireType === 2) {
    const len = readProtoVarint(buf, pos)
    return len ? Math.min(buf.length, len.next + len.val) : buf.length
  }
  if (wireType === 5) return Math.min(buf.length, pos + 4)
  return buf.length
}

/**
 * 轻量跳扫 Antigravity SQLite `gen_metadata` 最新 protobuf 载荷，
 * 提取权威模型标识（3.28）与服务端实际上下文窗口上限（3.13.2.22，如 1048576）。
 */
function parseGenMetaContextWindow(raw: Uint8Array): { model: string; contextWindow: number } {
  let model = ''
  let contextWindow = 0

  const scan3132 = (sub: Uint8Array): void => {
    let p = 0
    while (p < sub.length) {
      const tag = readProtoVarint(sub, p)
      if (!tag) break
      const fn = Math.floor(tag.val / 8)
      const wt = tag.val & 7
      p = tag.next
      if (fn === 22 && wt === 0) {
        const v = readProtoVarint(sub, p)
        if (v && v.val >= 32_000 && v.val <= 16_000_000) {
          contextWindow = Math.round(v.val)
        }
        p = v ? v.next : sub.length
      } else {
        p = skipProtoValue(sub, p, wt)
      }
    }
  }

  const scan313 = (sub: Uint8Array): void => {
    let p = 0
    while (p < sub.length) {
      const tag = readProtoVarint(sub, p)
      if (!tag) break
      const fn = Math.floor(tag.val / 8)
      const wt = tag.val & 7
      p = tag.next
      if (fn === 2 && wt === 2) {
        const len = readProtoVarint(sub, p)
        if (!len) break
        const end = Math.min(sub.length, len.next + len.val)
        scan3132(sub.subarray(len.next, end))
        p = end
      } else {
        p = skipProtoValue(sub, p, wt)
      }
    }
  }

  const scan3 = (sub: Uint8Array): void => {
    let p = 0
    while (p < sub.length) {
      const tag = readProtoVarint(sub, p)
      if (!tag) break
      const fn = Math.floor(tag.val / 8)
      const wt = tag.val & 7
      p = tag.next
      if (fn === 13 && wt === 2) {
        const len = readProtoVarint(sub, p)
        if (!len) break
        const end = Math.min(sub.length, len.next + len.val)
        scan313(sub.subarray(len.next, end))
        p = end
      } else if (fn === 28 && wt === 2) {
        const len = readProtoVarint(sub, p)
        if (!len) break
        const end = Math.min(sub.length, len.next + len.val)
        if (len.val > 0 && len.val < 128) {
          model = Buffer.from(sub.subarray(len.next, end)).toString('utf8').trim()
        }
        p = end
      } else {
        p = skipProtoValue(sub, p, wt)
      }
    }
  }

  let pos = 0
  while (pos < raw.length) {
    const tag = readProtoVarint(raw, pos)
    if (!tag) break
    const fn = Math.floor(tag.val / 8)
    const wt = tag.val & 7
    pos = tag.next
    if (fn === 3 && wt === 2) {
      const len = readProtoVarint(raw, pos)
      if (!len) break
      const end = Math.min(raw.length, len.next + len.val)
      scan3(raw.subarray(len.next, end))
      pos = end
      if (contextWindow > 0 && model !== '') break
    } else {
      pos = skipProtoValue(raw, pos, wt)
    }
  }

  return { model, contextWindow }
}

function readAntigravityDbContextWindow(rawId: string, state: ParsedSessionState): number {
  const dbPath = antigravityDbPath(rawId)
  const walPath = `${dbPath}-wal`
  let sig = ''
  try {
    if (!existsSync(dbPath)) return state.genMetaContextWindow
    const stDb = statSync(dbPath)
    sig = `${String(Math.round(stDb.mtimeMs))}:${String(stDb.size)}`
    if (existsSync(walPath)) {
      const stWal = statSync(walPath)
      sig += `|${String(Math.round(stWal.mtimeMs))}:${String(stWal.size)}`
    }
  } catch {
    return state.genMetaContextWindow
  }

  if (state.genMetaCacheSig === sig && state.genMetaContextWindow > 0) {
    return state.genMetaContextWindow
  }

  const DatabaseSync = getSqliteCtor()
  if (!DatabaseSync) return state.genMetaContextWindow

  let db: SqliteDbLike | null = null
  try {
    db = new DatabaseSync(dbPath, { readOnly: true })
    const rows = db.prepare('SELECT data FROM gen_metadata ORDER BY idx DESC LIMIT 1').all()
    const blob = rows[0]?.data
    if (blob instanceof Uint8Array && blob.length > 0) {
      const parsed = parseGenMetaContextWindow(blob)
      if (parsed.model && !state.model) {
        state.model = parsed.model
      }
      if (parsed.contextWindow > 0) {
        state.genMetaContextWindow = parsed.contextWindow
        state.genMetaCacheSig = sig
        const modelKey = parsed.model || state.model
        if (modelKey) {
          registerModelContextWindow(modelKey, parsed.contextWindow)
        }
      }
    }
  } catch {
    // 锁冲突或旧版表结构时静默沿用已有值
  } finally {
    try {
      db?.close()
    } catch {
      // ignore
    }
  }
  return state.genMetaContextWindow
}

function touchCache(rawId: string, state: ParsedSessionState): void {
  cache.delete(rawId)
  cache.set(rawId, state)
  while (cache.size > MAX_CACHE_ENTRIES) {
    const oldest = cache.keys().next().value
    if (oldest === undefined) break
    cache.delete(oldest)
  }
}

function readBytes(filePath: string, offset: number, length: number): string {
  if (length <= 0) return ''
  const fd = openSync(filePath, 'r')
  try {
    const buf = Buffer.allocUnsafe(length)
    let totalRead = 0
    while (totalRead < length) {
      const n = readSync(fd, buf, totalRead, length - totalRead, offset + totalRead)
      if (n <= 0) break
      totalRead += n
    }
    return buf.subarray(0, totalRead).toString('utf8')
  } finally {
    closeSync(fd)
  }
}

function lastPreviewText(messages: readonly ChatMessage[]): string {
  for (let i = messages.length - 1; i >= 0; i--) {
    const m = messages[i]!
    const txt = m.text.replace(/\s+/g, ' ').trim()
    if (txt) return txt.slice(0, 120)
  }
  return ''
}

export interface AntigravitySessionMeta {
  rawId: string
  title: string
  preview: string
  updatedAt: number
  workspaceUri: string
  projectId: string
  stepCount: number
  runningHint: boolean
  archived: boolean
  pinned: boolean
  isSubagent: boolean
  killed: boolean
  isOrphanStub: boolean
  hidden: boolean
  hasAnnotation: boolean
}

interface SessionIndexCache {
  sig: string
  checkedAt: number
  map: Map<string, AntigravitySessionMeta>
}

let sessionIndexCache: SessionIndexCache | null = null

export function invalidateAntigravitySessionIndex(): void {
  sessionIndexCache = null
}

const SAFE_CONV_ID_RE = /^[a-z0-9][a-z0-9_-]{5,95}$/i

function encodePbtxtString(val: string): string {
  return JSON.stringify(val).slice(1, -1)
}

/**
 * 更新或创建 `~/.gemini/antigravity/annotations/<rawId>.pbtxt`（作为 ConversationService 不可达时的原生兜底，
 * 同时保持与 Antigravity 桌面端文本 Protobuf 注释格式 100% 兼容）。
 */
export function mutateAntigravityPbtxtAnnotation(
  rawId: string,
  patch: { title?: string; archived?: boolean; pinned?: boolean },
): boolean {
  const cleanId = rawId.trim()
  if (!SAFE_CONV_ID_RE.test(cleanId)) return false
  const annDir = join(baseAntigravityDir(), 'annotations')
  const file = join(annDir, `${cleanId}.pbtxt`)
  let txt = ''
  try {
    if (existsSync(file)) {
      txt = readFileSync(file, 'utf8').trim()
    }
  } catch {
    txt = ''
  }

  // 解析现有保留字段
  const tm = /\btitle:\s*"((?:[^"\\]|\\.)*)"/.exec(txt)
  let curTitle = tm ? decodePbtxtString(tm[1] ?? '') : ''
  let curArchived = /\barchived:\s*true\b/.test(txt)
  let curPinned = /\bpinned:\s*true\b/.test(txt)
  const archTsMatch = /\barchival_status_timestamp:\s*\{[^}]*\}/.exec(txt)
  const viewTsMatch = /\blast_user_view_time:\s*\{[^}]*\}/.exec(txt)

  if (patch.title !== undefined) {
    curTitle = patch.title.trim()
  }
  if (patch.archived !== undefined) {
    curArchived = patch.archived
  }
  if (patch.pinned !== undefined) {
    curPinned = patch.pinned
  }

  const nowSec = Math.floor(Date.now() / 1000)
  const parts: string[] = []
  if (curTitle !== '') {
    parts.push(`title:"${encodePbtxtString(curTitle)}"`)
  }
  if (curPinned) {
    parts.push('pinned:true')
  }
  if (curArchived) {
    parts.push('archived:true')
    parts.push(archTsMatch ? archTsMatch[0] : `archival_status_timestamp:{seconds:${String(nowSec)} nanos:0}`)
  }
  if (viewTsMatch) {
    parts.push(viewTsMatch[0])
  } else {
    parts.push(`last_user_view_time:{seconds:${String(nowSec)} nanos:0}`)
  }

  try {
    atomicWriteSync(file, `${parts.join('  ')}\n`)
    invalidateAntigravitySessionIndex()
    return true
  } catch {
    return false
  }
}

/** 清理本机指定 Antigravity 会话的落盘目录与注释文件（供删除会话兜底使用）。 */
export function deleteAntigravityLocalArtifacts(rawId: string): boolean {
  const cleanId = rawId.trim()
  if (!SAFE_CONV_ID_RE.test(cleanId)) return false
  const root = baseAntigravityDir()
  let touched = false
  const targets = [
    join(root, 'annotations', `${cleanId}.pbtxt`),
    join(root, 'conversations', `${cleanId}.db`),
    join(root, 'conversations', `${cleanId}.db-wal`),
    join(root, 'conversations', `${cleanId}.db-shm`),
    join(root, 'brain', cleanId),
  ]
  for (const p of targets) {
    try {
      if (existsSync(p)) {
        rmSync(p, { recursive: true, force: true })
        touched = true
      }
    } catch {
      // best effort
    }
  }
  cache.delete(cleanId)
  fullContextCache.delete(cleanId)
  abortedAtMap.delete(cleanId)
  invalidateAntigravitySessionIndex()
  return touched
}

function parseAntigravityIsoTime(raw: unknown): number {
  if (typeof raw !== 'string') return 0
  const s = raw.trim()
  if (!s || s.startsWith('0001-')) return 0
  const norm = s.replace(' ', 'T').replace(/\.(\d{3})\d+/, '.$1')
  const ms = Date.parse(norm)
  return Number.isFinite(ms) && ms > 946_684_800_000 ? ms : 0
}

function parseFirstWorkspaceUri(raw: unknown): string {
  if (typeof raw !== 'string') return ''
  const s = raw.trim()
  if (!s) return ''
  if (s.startsWith('[')) {
    try {
      const arr = JSON.parse(s) as unknown
      if (Array.isArray(arr)) {
        for (const item of arr) {
          if (typeof item === 'string' && item.trim()) return item.trim()
        }
      }
    } catch {
      // ignore malformed workspace_uris
    }
  }
  return s
}

function decodePbtxtString(raw: string): string {
  try {
    return JSON.parse(`"${raw}"`) as string
  } catch {
    return raw
  }
}

/**
 * 读取 Antigravity 桌面端真实的会话元数据索引：
 * - 结合 `annotations/<id>.pbtxt`（`archived:true` 与用户自定义标题）和
 *   `conversation_summaries.db`（真实 `last_modified_time`、`nesting_depth`、`killed`、`preview`、`workspace_uris`）；
 * - 用于准确过滤已在桌面端归档/隐藏的旧会话与子 Agent，并还原每条会话的真实活跃时间。
 */
export function readAntigravitySessionIndex(): Map<string, AntigravitySessionMeta> {
  const root = baseAntigravityDir()
  const sumDbPath = join(root, 'conversation_summaries.db')
  const sumWalPath = `${sumDbPath}-wal`
  const annDir = join(root, 'annotations')

  const statTag = (p: string): string => {
    try {
      const st = statSync(p)
      return `${String(st.mtimeMs)}:${String(st.size)}`
    } catch {
      return '0'
    }
  }

  const now = Date.now()
  const sig = `${statTag(sumDbPath)}|${statTag(sumWalPath)}|${statTag(annDir)}`
  if (sessionIndexCache && sessionIndexCache.sig === sig && now - sessionIndexCache.checkedAt < 1500) {
    return sessionIndexCache.map
  }

  const map = new Map<string, AntigravitySessionMeta>()

  // 1. 扫描 annotations/*.pbtxt 获取精确的归档/置顶标记与桌面端自定义标题
  const annMap = new Map<string, { archived: boolean; pinned: boolean; title: string }>()
  try {
    if (existsSync(annDir)) {
      for (const name of readdirSync(annDir)) {
        if (!name.endsWith('.pbtxt')) continue
        const rawId = name.slice(0, -'.pbtxt'.length)
        if (!rawId) continue
        try {
          const txt = readFileSync(join(annDir, name), 'utf8')
          const archived = /\barchived:\s*true\b/.test(txt)
          const pinned = /\bpinned:\s*true\b/.test(txt)
          const tm = /\btitle:\s*"((?:[^"\\]|\\.)*)"/.exec(txt)
          const title = tm ? decodePbtxtString(tm[1] ?? '').trim() : ''
          annMap.set(rawId, { archived, pinned, title })
        } catch {
          // ignore unreadable annotation
        }
      }
    }
  } catch {
    // ignore missing annotations dir
  }

  // 2. 通过内置 node:sqlite 只读查询 conversation_summaries.db
  const SqliteDb = getSqliteCtor()
  if (SqliteDb && existsSync(sumDbPath)) {
    let db: SqliteDbLike | null = null
    try {
      db = new SqliteDb(sumDbPath, { readOnly: true })
      const ftsArchived = new Set<string>()
      try {
        const ftsRows = db
          .prepare('SELECT conversation_id, MAX(archived) AS arch FROM conversations_fts GROUP BY conversation_id')
          .all()
        for (const r of ftsRows) {
          const cid = typeof r.conversation_id === 'string' ? r.conversation_id : ''
          if (cid && Number(r.arch ?? 0) === 1) ftsArchived.add(cid)
        }
      } catch {
        // conversations_fts 可选
      }

      const rows = db
        .prepare(
          'SELECT conversation_id, title, preview, last_modified_time, status, project_id, nesting_depth, parent_conversation_id, not_fully_idle, killed, step_count, workspace_uris FROM conversation_summaries',
        )
        .all()
      for (const r of rows) {
        const rawId = typeof r.conversation_id === 'string' ? r.conversation_id.trim() : ''
        if (!rawId) continue
        const ann = annMap.get(rawId)
        const hasAnnotation = ann !== undefined
        const sumTitle = typeof r.title === 'string' ? r.title.trim() : ''
        const preview = typeof r.preview === 'string' ? r.preview.replace(/\s+/g, ' ').trim().slice(0, 120) : ''
        const recoveredTitle = ann?.title || sumTitle || (hasAnnotation && preview !== '' ? preview.slice(0, 28) : '')
        const title = recoveredTitle
        const updatedAt = parseAntigravityIsoTime(r.last_modified_time)
        const workspaceUri = parseFirstWorkspaceUri(r.workspace_uris)
        const projectId = typeof r.project_id === 'string' ? r.project_id.trim() : ''
        const nestingDepth = Number(r.nesting_depth ?? 0)
        const parentId = typeof r.parent_conversation_id === 'string' ? r.parent_conversation_id.trim() : ''
        const killed = Number(r.killed ?? 0) !== 0
        const stepCount = Number(r.step_count ?? 0)
        const statusStr = typeof r.status === 'string' ? r.status : ''
        const runningHint = statusStr === 'CASCADE_RUN_STATUS_RUNNING' || Number(r.not_fully_idle ?? 0) !== 0
        const archived = ann?.archived === true || ftsArchived.has(rawId)
        const pinned = ann?.pinned === true
        const isSubagent = nestingDepth > 0 || parentId !== ''
        // 剔除非用户创建的无名探针/CLI 测试/空桩会话（无注释且无标题，或默认 CLI 临时工程且无标题）
        const isOrphanStub =
          (stepCount <= 0 && !title)
          || (!title && !hasAnnotation)
          || (!sumTitle && !ann?.title && projectId === 'default-cli-project')
        const hidden = archived || isSubagent || killed || isOrphanStub

        map.set(rawId, {
          rawId,
          title,
          preview,
          updatedAt,
          workspaceUri,
          projectId,
          stepCount,
          runningHint,
          archived,
          pinned,
          isSubagent,
          killed,
          isOrphanStub,
          hidden,
          hasAnnotation,
        })
      }
    } catch {
      // SQLite 只读失败时退回 annotations-only 兜底
    } finally {
      try {
        db?.close()
      } catch {
        // ignore
      }
    }
  }

  // 3. 补齐仅存在于 annotations/*.pbtxt 的条目（例如 SQLite 不可用时的兜底）
  for (const [rawId, ann] of annMap.entries()) {
    if (map.has(rawId)) continue
    map.set(rawId, {
      rawId,
      title: ann.title,
      preview: '',
      updatedAt: 0,
      workspaceUri: '',
      projectId: '',
      stepCount: 0,
      runningHint: false,
      archived: ann.archived,
      pinned: ann.pinned,
      isSubagent: false,
      killed: false,
      isOrphanStub: false,
      hidden: ann.archived,
      hasAnnotation: true,
    })
  }

  sessionIndexCache = { sig, checkedAt: now, map }
  return map
}

/** 轻量探测某个 Antigravity 会话是否正在桌面端运行（用于会话列表绿点与排序）。 */
export function probeAntigravityDiskActivity(rawId: string): {
  exists: boolean
  running: boolean
  updatedAt: number
  model: string
  preview: string
} {
  const trPath = antigravityTranscriptPath(rawId)
  const cached = cache.get(rawId)
  const live = probeSqliteLiveState(rawId, cached)
  let trMtime = 0
  let trExists = false
  try {
    if (existsSync(trPath)) {
      trMtime = statSync(trPath).mtimeMs
      trExists = true
    }
  } catch {
    trExists = false
  }
  // 仅在会话真实运行中才计入 SQLite -wal mtime；空闲会话只读打开 SQLite 时 Windows/WAL 也会刷新 -wal mtime，
  // 若直接计入会导致所有被扫描到的历史会话 updatedAt 被污染为当前时刻（列表误显「刚刚」）。
  const updatedAt = live.running
    ? Math.max(trMtime, live.walMtimeMs, cached?.lastEventTime ?? 0)
    : Math.max(trMtime, cached?.lastEventTime ?? 0)
  const cacheFresh = Boolean(cached && (!trExists || trMtime <= cached.fileMtimeMs))
  return {
    exists: trExists || live.walMtimeMs > 0,
    running: live.running,
    updatedAt,
    model: cached?.model ?? '',
    preview: cacheFresh && cached ? lastPreviewText(cached.messages) : '',
  }
}

/**
 * 增量读取指定 Antigravity 会话的最新消息、思考链、工具轨迹与实时运行状态。
 * 若该会话没有桌面端 `transcript.jsonl` 文件则返回 `null`（交由 ACP 内存缓存兜底）。
 */
export function readAntigravityTranscript(rawId: string): AntigravityTranscriptSnapshot | null {
  const filePath = antigravityTranscriptPath(rawId)
  let st: ReturnType<typeof statSync>
  try {
    st = statSync(filePath)
    if (!st.isFile()) return null
  } catch {
    return null
  }

  let state = cache.get(rawId)
  if (!state || state.filePath !== filePath || st.size < state.byteOffset) {
    state = {
      filePath,
      fileSize: 0,
      fileMtimeMs: 0,
      byteOffset: 0,
      leftover: '',
      messages: [],
      tasks: [],
      activeAssistant: null,
      pendingToolIndices: [],
      pendingToolIsSkill: [],
      turnStartTime: 0,
      turnTokensIn: 0,
      turnTokensOut: 0,
      lastPromptTokens: 0,
      stats: {
        turns: 0,
        steps: 0,
        toolCalls: 0,
        tokens: { uncachedInputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      windowBuckets: createEmptyContextBuckets(),
      model: '',
      liveFocus: '',
      lastStepType: '',
      lastStepStatus: '',
      lastStepHasTools: false,
      lastEventTime: 0,
      walCacheMtime: 0,
      walCacheSize: 0,
      walCacheCheckedAt: 0,
      walCacheState: null,
      walCacheFromGrace: false,
      lastRunningTrueAt: 0,
      genMetaCacheSig: '',
      genMetaContextWindow: 0,
    }
  }

  if (st.size > state.byteOffset) {
    // 极大文件首次读取时只取末尾 24MB，并精准跳到首条完整换行后防止截断半行污染
    let seekedMidFile = false
    if (state.byteOffset === 0 && st.size > MAX_RECENT_READ_BYTES) {
      state.byteOffset = st.size - MAX_RECENT_READ_BYTES
      seekedMidFile = true
    }
    let delta = readBytes(filePath, state.byteOffset, st.size - state.byteOffset)
    state.byteOffset = st.size
    state.fileSize = st.size
    state.fileMtimeMs = st.mtimeMs
    if (seekedMidFile) {
      const firstNl = delta.indexOf('\n')
      if (firstNl >= 0) {
        delta = delta.slice(firstNl + 1)
      }
    }

    const combined = state.leftover + delta
    const lines = combined.split('\n')
    state.leftover = lines.pop() ?? ''
    for (const line of lines) {
      ingestTranscriptLine(state, line)
    }
  }

  touchCache(rawId, state)

  const live = probeSqliteLiveState(rawId, state)
  const rawBridgeHint = bridgeLiveHints.get(rawId)
  const terminalSettled =
    !live.running
    && state.lastStepType === 'PLANNER_RESPONSE'
    && state.lastStepStatus === 'DONE'
    && !state.lastStepHasTools
  // 若磁盘转录已落盘最终无工具回复且 SQLite 无运行中步骤，立即淘汰过期 bridgeLiveHint 避免残留“进行中”
  if (terminalSettled && rawBridgeHint && (state.fileMtimeMs >= rawBridgeHint.updatedAt - 1500 || Date.now() - rawBridgeHint.updatedAt > 6_000)) {
    bridgeLiveHints.delete(rawId)
  }
  const freshBridgeHint = bridgeLiveHints.get(rawId)
  const bridgeHint = freshBridgeHint && Date.now() - freshBridgeHint.updatedAt < 45_000 ? freshBridgeHint : null
  const effectiveRunning = live.running || bridgeHint?.running === true
  const outMessages: ChatMessage[] = state.messages.map((m) => ({
    ...m,
    tools: m.tools ? m.tools.map((t) => ({ ...t })) : undefined,
  }))

  if (!effectiveRunning) {
    // 非运行态：确保所有历史轨迹中不再残留蓝色运行中转圈
    for (const m of outMessages) {
      if (m.tools) {
        for (const t of m.tools) {
          if (t.status === 'run') t.status = 'ok'
        }
      }
    }
  } else {
    // 实时运行态：若当前正在思考或工具执行中但末尾仍是用户消息，补出一条占位助手轨迹气泡
    const tail = outMessages[outMessages.length - 1]
    if (!tail || tail.role === 'user') {
      const placeholderTools: ToolTrace[] = []
      if (bridgeHint?.toolName) {
        placeholderTools.push({
          id: bridgeHint.toolId || `ag-bridge-${String(live.maxStepIdx)}`,
          name: bridgeHint.toolName,
          summary: bridgeHint.toolInput || bridgeHint.toolName,
          status: bridgeHint.toolStatus || 'run',
        })
      }
      const placeholder: ChatMessage = {
        seq: outMessages.length + 1,
        role: 'assistant',
        text: '',
        thinking: state.liveFocus ? `${state.liveFocus}…` : '正在思考分析当前上下文…',
        tools: placeholderTools,
        time: Date.now(),
      }
      outMessages.push(placeholder)
    } else if (tail.role === 'assistant') {
      // 运行中不展示“已完成”角标
      if (tail.turn !== undefined) {
        delete tail.turn
      }
      if (bridgeHint?.toolName) {
        if (!tail.tools) tail.tools = []
        const tid = bridgeHint.toolId || `ag-bridge-${bridgeHint.toolName}`
        const hit = tail.tools.find((t) => t.id === tid)
        if (hit) {
          if (bridgeHint.toolStatus) hit.status = bridgeHint.toolStatus
        } else if (!tail.tools.some((t) => t.status === 'run')) {
          tail.tools.push({
            id: tid,
            name: bridgeHint.toolName,
            summary: bridgeHint.toolInput || bridgeHint.toolName,
            status: bridgeHint.toolStatus || 'run',
          })
        }
      }
      if (live.bgTasks.length > 0) {
        if (!tail.tools) tail.tools = []
        const prefix = live.bgTasks.length > 1 ? `${String(live.bgTasks.length)} 个后台任务 · ` : ''
        for (const bt of live.bgTasks) {
          const lineSummary = bt.lastLine ? `${bt.summary} · ${bt.lastLine}` : bt.summary
          const displaySummary = `${prefix}${lineSummary}`.slice(0, 160)
          const existing = tail.tools.find((t) => t.id === bt.id)
          if (existing) {
            existing.status = 'run'
            existing.summary = displaySummary
          } else {
            tail.tools.push({
              id: bt.id,
              name: '后台命令行',
              summary: displaySummary,
              status: 'run',
            })
          }
        }
      } else {
        const hasRunningTool = tail.tools?.some((t) => t.status === 'run') === true
        if (live.phase === 'tool' && !hasRunningTool) {
          if (!tail.tools) tail.tools = []
          if (tail.tools.length > 0) {
            tail.tools[tail.tools.length - 1]!.status = 'run'
          } else {
            tail.tools.push({
              id: `ag-live-${String(live.maxStepIdx)}`,
              name: 'tool',
              summary: state.liveFocus || '正在执行工具步骤…',
              status: 'run',
            })
          }
        } else if (live.phase === 'thinking' && (!tail.thinking || tail.thinking.trim() === '')) {
          tail.thinking = state.liveFocus ? `${state.liveFocus}…` : '正在思考分析…'
        }
      }
    }
  }

  const alreadyFull = filePath === antigravityFullTranscriptPath(rawId)
  const fullCtx = alreadyFull ? null : readFullTranscriptContext(rawId)
  const effectivePrompt = Math.max(state.lastPromptTokens, fullCtx?.promptTokens ?? 0)
  const effectiveModel = state.model || fullCtx?.model || ''
  const liveDbWindow = readAntigravityDbContextWindow(rawId, state)
  const context = buildContextUsage(effectivePrompt, effectiveModel, fullCtx?.buckets ?? state.windowBuckets, liveDbWindow)

  const outTasks = (
    !effectiveRunning
    && state.lastStepType === 'PLANNER_RESPONSE'
    && state.lastStepStatus === 'DONE'
    && !state.lastStepHasTools
  )
    ? settleTasksOnTurnEnd(state.tasks, true)
    : cloneTaskSteps(state.tasks)

  return {
    messages: outMessages,
    tasks: outTasks,
    context,
    stats: {
      turns: state.stats.turns,
      steps: state.stats.steps,
      toolCalls: state.stats.toolCalls,
      tokens: { ...state.stats.tokens },
    },
    model: effectiveModel,
    running: effectiveRunning,
    sqliteActive: live.sqliteActive,
    bgTaskCount: live.bgTasks.length,
    phase: effectiveRunning ? (live.phase === 'idle' && bridgeHint?.toolName ? 'tool' : live.phase) : 'idle',
    terminalSettled,
    updatedAt: effectiveRunning
      ? Math.max(state.fileMtimeMs, live.walMtimeMs, state.lastEventTime)
      : (state.lastEventTime > 0 ? state.lastEventTime : state.fileMtimeMs),
    preview: lastPreviewText(outMessages),
  }
}

/**
 * 结构化判定 Antigravity 会话是否已处于「真正完整结束」状态（不依赖单纯时间窗口）：
 * 1. SQLite `steps` 表中零条 `status === 2`（运行中）记录；
 * 2. 最新一条 SQLite 步骤必须是 `step_type === 15`（PLANNER_RESPONSE）且 `status === 3`（DONE），绝非工具步或用户提问步；
 * 3. `transcript_full.jsonl` 最新步已落定为无后续工具调用的 `PLANNER_RESPONSE DONE` 且无挂起工具；
 * 4. 尾部助手消息包含非空最终答复正文，并返回基于真实步号与消息数的确定性 `turnKey` 用于零重复通知去重。
 */
export function isAntigravityStructurallyComplete(rawId: string): {
  complete: boolean
  turnKey: string
  reason: string
} {
  const snap = readAntigravityTranscript(rawId)
  if (!snap || snap.messages.length === 0) {
    return { complete: false, turnKey: '', reason: 'no-transcript' }
  }
  if (!snap.terminalSettled) {
    return { complete: false, turnKey: '', reason: 'transcript-not-terminal' }
  }
  const tail = snap.messages[snap.messages.length - 1]
  if (!tail || tail.role !== 'assistant') {
    return { complete: false, turnKey: '', reason: 'tail-not-assistant' }
  }
  if (tail.tools && tail.tools.some((t) => t.status === 'run')) {
    return { complete: false, turnKey: '', reason: 'running-tool-in-tail' }
  }
  if (tail.text.trim() === '') {
    return { complete: false, turnKey: '', reason: 'empty-assistant-text' }
  }

  let maxStepIdx = 0
  const dbPath = antigravityDbPath(rawId)
  const DatabaseSync = getSqliteCtor()
  if (DatabaseSync && existsSync(dbPath)) {
    let db: SqliteDbLike | null = null
    try {
      db = new DatabaseSync(dbPath, { readOnly: true })
      const active = db.prepare('SELECT idx FROM steps WHERE status = 2 LIMIT 1').all()
      if (active.length > 0) {
        return { complete: false, turnKey: '', reason: 'sqlite-step-running' }
      }
      const latestRows = db.prepare('SELECT idx, step_type, status FROM steps ORDER BY idx DESC LIMIT 1').all()
      if (latestRows.length > 0) {
        const latest = latestRows[0]!
        maxStepIdx = Number(latest.idx ?? 0)
        const stepType = Number(latest.step_type ?? 0)
        const st = Number(latest.status ?? 0)
        // step_type 15 = PLANNER_RESPONSE, status 3 = DONE；132 = 工具步，14 = 用户输入
        if (stepType !== 15 || st !== 3) {
          return { complete: false, turnKey: '', reason: `sqlite-latest-${String(stepType)}-${String(st)}` }
        }
      }
    } catch {
      // 锁冲突时保守认为尚未彻底落定，避免中途误发通知
      return { complete: false, turnKey: '', reason: 'sqlite-busy' }
    } finally {
      try {
        db?.close()
      } catch {
        // ignore
      }
    }
  }

  const turnKey = `ag:${String(maxStepIdx)}:${String(snap.messages.length)}:${String(tail.text.length)}`
  return { complete: true, turnKey, reason: 'ok' }
}

function normalizeComparableDir(raw: string): string {
  let s = raw.trim()
  if (!s) return ''
  if (/^file:\/\//i.test(s)) {
    s = s.replace(/^file:\/\//i, '')
  }
  if (s.includes('%')) {
    try {
      s = decodeURIComponent(s)
    } catch {
      // keep raw
    }
  }
  if (/^\/[A-Za-z]:[\\/]/.test(s)) {
    s = s.slice(1)
  }
  s = s.replace(/\\/g, '/').replace(/\/+$/, '')
  return process.platform === 'win32' ? s.toLowerCase() : s
}

/** 根据工作区目录匹配 Antigravity 桌面端已配置的 Project ID（供新建会话归入对应项目）。 */
export function findAntigravityProjectIdForCwd(cwd: string): string {
  const target = normalizeComparableDir(cwd)
  if (!target) return ''
  const dir = join(homedir(), '.gemini', 'config', 'projects')
  if (!existsSync(dir)) return ''
  let files: string[]
  try {
    files = readdirSync(dir)
  } catch {
    return ''
  }
  for (const f of files) {
    if (!f.endsWith('.json')) continue
    try {
      const parsed = JSON.parse(readFileSync(join(dir, f), 'utf8')) as Record<string, unknown>
      const id = typeof parsed.id === 'string' ? parsed.id.trim() : ''
      if (!id || id === 'default-cli-project' || parsed.sidecar) continue
      const pr = parsed.projectResources
      if (!pr || typeof pr !== 'object') continue
      const resources = (pr as Record<string, unknown>).resources
      if (!Array.isArray(resources)) continue
      for (const r of resources) {
        if (!r || typeof r !== 'object') continue
        const uri = typeof (r as Record<string, unknown>).folderUri === 'string'
          ? String((r as Record<string, unknown>).folderUri)
          : ''
        if (uri && normalizeComparableDir(uri) === target) {
          return id
        }
      }
    } catch {
      // skip unreadable project file
    }
  }
  return ''
}
