/**
 * Claude Code 原生后端适配器（无需安装第三方 `claude-agent-acp`）：
 * - 直接扫描 `~/.claude/projects/` 下的 `.jsonl` 发现电脑端已有 Claude Code 会话与完整历史；
 * - 使用原生 `claude -p --output-format stream-json --verbose [--resume <id>] [--model <m>]` 执行续聊与新建；
 * - 实时解析 `stream-json` 增量（思考、正文、工具调用与结果），支持按进程树安全中断。
 */
import type { ChildProcess } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { appendFileSync, existsSync, readdirSync, readFileSync, rmSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { basename, join, resolve, sep } from 'node:path'
import type { BridgeBus, BridgeHookEvent } from '../bridge/bridge-bus.ts'
import {
  buildContextUsage,
  createEmptyContextBuckets,
  estimateTextTokens,
} from '../context-usage.ts'
import type { ContextUsage, SessionStats } from '../projections.ts'
import { clearExternalSessionMeta, getExternalSessionMeta, patchExternalSessionMeta } from '../state.ts'
import {
  applyTaskToolCall,
  cloneTaskSteps,
  settleTasksOnTurnEnd,
  shouldResetTasksOnNewUserTurn,
  type TaskStep,
} from '../task-steps.ts'
import type { ChatMessage, ToolTrace } from '../transcript.ts'
import {
  killProcessTree,
  probeCliVersion,
  resolveCliCommand,
  spawnCli,
  validateWorkingDir,
  type ResolvedCli,
} from './process-util.ts'
import {
  formatSessionId,
  type AgentBackend,
  type BackendAskState,
  type BackendCapabilities,
  type BackendImageInput,
  type BackendMessagesResult,
  type BackendModelOption,
  type BackendNotifyEvent,
  type BackendPendingAsk,
  type BackendProbeResult,
  type BackendSessionRow,
  type BackendStreamEvent,
} from './types.ts'

export const CLAUDE_CAPABILITIES: BackendCapabilities = {
  listExistingSessions: true,
  historyReplay: true,
  streamDelta: true,
  approval: true,
  abort: true,
  images: false,
  files: false,
  modelSwitch: true,
  reasoningEffort: false,
  planMode: false,
  goalMode: false,
  compact: false,
  fork: false,
  archivePin: true,
  webConsole: false,
  renameSession: true,
  deleteSession: true,
}

interface ClaudeRuntimeSession {
  rawId: string
  filePath: string
  cwd: string
  title: string
  model: string
  updatedAt: number
  isNew: boolean
  running: boolean
  activeChild: ChildProcess | null
  localMessages: ChatMessage[]
  liveAssistant: ChatMessage | null
  tasks: TaskStep[]
}

const DEFAULT_CLAUDE_MODELS: BackendModelOption[] = [
  { id: 'sonnet', name: 'Claude Sonnet (默认)', provider: 'claude' },
  { id: 'opus', name: 'Claude Opus', provider: 'claude' },
  { id: 'haiku', name: 'Claude Haiku', provider: 'claude' },
]

function claudeProjectsDir(): string {
  return join(homedir(), '.claude', 'projects')
}

function decodeProjectDirName(dirName: string): string {
  // Windows 编码示例: `C--Users-alice-workspace` -> 尝试还原为可读路径
  const winDrive = /^([A-Za-z])--(.*)$/.exec(dirName)
  if (winDrive) {
    return `${winDrive[1]}:\\${winDrive[2].replace(/-/g, '\\')}`
  }
  return dirName
}

interface ParsedClaudeFile {
  sessionId: string
  title: string
  cwd: string
  model: string
  preview: string
  messages: ChatMessage[]
  tasks: TaskStep[]
  context: ContextUsage | null
  stats: SessionStats
}

function extractUserText(content: unknown): string {
  if (typeof content === 'string') return content
  if (!Array.isArray(content)) return ''
  const out: string[] = []
  for (const item of content) {
    if (typeof item === 'string') {
      out.push(item)
    } else if (item && typeof item === 'object') {
      const o = item as Record<string, unknown>
      if (o.type === 'text' && typeof o.text === 'string') {
        out.push(o.text)
      }
    }
  }
  return out.join('\n')
}

function parseClaudeJsonl(filePath: string, fullHistory: boolean): ParsedClaudeFile {
  const sessionId = basename(filePath, '.jsonl')
  let title = ''
  let cwd = ''
  let model = ''
  let preview = ''
  const messages: ChatMessage[] = []
  let tasks: TaskStep[] = []
  const toolIndex = new Map<string, ToolTrace>()
  const skillToolIds = new Set<string>()
  const buckets = createEmptyContextBuckets()
  const stats: SessionStats = {
    turns: 0,
    steps: 0,
    toolCalls: 0,
    tokens: { uncachedInputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 },
  }
  let lastPromptTokens = 0

  let raw = ''
  try {
    raw = readFileSync(filePath, 'utf8')
  } catch {
    return { sessionId, title: 'Claude 会话', cwd: homedir(), model: '', preview: '', messages: [], tasks: [], context: null, stats }
  }

  const lines = raw.split(/\r?\n/)
  let seq = 0
  for (const line of lines) {
    if (!line.trim()) continue
    let o: Record<string, unknown>
    try {
      const p = JSON.parse(line)
      if (!p || typeof p !== 'object') continue
      o = p as Record<string, unknown>
    } catch {
      continue
    }

    if (typeof o.cwd === 'string' && o.cwd.trim() !== '') {
      cwd = o.cwd.trim()
    }
    const typ = typeof o.type === 'string' ? o.type : ''
    if (typ === 'custom-title' && typeof o.customTitle === 'string' && o.customTitle.trim() !== '') {
      title = o.customTitle.trim()
      continue
    }
    if (typ === 'ai-title' && typeof o.aiTitle === 'string' && o.aiTitle.trim() !== '') {
      title = o.aiTitle.trim()
      continue
    }
    if (typ === 'last-prompt' && typeof o.lastPrompt === 'string' && !title) {
      title = o.lastPrompt.replace(/\s+/g, ' ').trim().slice(0, 48)
      continue
    }

    const msgObj = o.message && typeof o.message === 'object' ? (o.message as Record<string, unknown>) : null
    if (!msgObj) continue
    const tMs = typeof o.timestamp === 'string' ? Date.parse(o.timestamp) || Date.now() : Date.now()

    if (typ === 'user') {
      const content = msgObj.content
      // 合并 tool_result 到上一个 assistant 工具卡片
      if (Array.isArray(content)) {
        let onlyToolResults = true
        for (const block of content) {
          if (block && typeof block === 'object') {
            const b = block as Record<string, unknown>
            if (b.type === 'tool_result') {
              const tid = typeof b.tool_use_id === 'string' ? b.tool_use_id : ''
              const tc = tid ? toolIndex.get(tid) : undefined
              if (tc) {
                tc.status = b.is_error === true ? 'err' : 'ok'
              }
              if (fullHistory) {
                const resStr = typeof b.content === 'string'
                  ? b.content
                  : (b.content !== undefined ? JSON.stringify(b.content) : '')
                if (resStr) {
                  const tok = estimateTextTokens(resStr)
                  if (tid && skillToolIds.has(tid)) buckets.skill += tok
                  else buckets.tool_result += tok
                }
              }
            } else if (b.type === 'text' && typeof b.text === 'string' && b.text.trim() !== '') {
              onlyToolResults = false
            }
          }
        }
        if (onlyToolResults) continue
      }
      const txt = extractUserText(content).trim()
      if (!txt) continue
      if (!title) title = txt.replace(/\s+/g, ' ').slice(0, 48)
      if (!preview) preview = txt.replace(/\s+/g, ' ').slice(0, 120)
      if (fullHistory) {
        if (shouldResetTasksOnNewUserTurn(tasks)) {
          tasks = []
        }
        stats.turns += 1
        buckets.user += estimateTextTokens(txt)
        messages.push({
          seq: ++seq,
          role: 'user',
          text: txt,
          time: tMs,
        })
      }
      continue
    }

    if (typ === 'assistant') {
      if (typeof msgObj.model === 'string' && msgObj.model.trim() !== '') {
        model = msgObj.model.trim()
      }
      if (fullHistory) {
        stats.steps += 1
        const usage = msgObj.usage && typeof msgObj.usage === 'object' ? (msgObj.usage as Record<string, unknown>) : null
        if (usage) {
          const inTok = Number(usage.input_tokens ?? 0) || 0
          const crTok = Number(usage.cache_read_input_tokens ?? 0) || 0
          const cwTok = Number(usage.cache_creation_input_tokens ?? 0) || 0
          const outTok = Number(usage.output_tokens ?? 0) || 0
          stats.tokens.uncachedInputTokens += inTok
          stats.tokens.cacheReadTokens += crTok
          stats.tokens.cacheWriteTokens += cwTok
          stats.tokens.outputTokens += outTok
          if (inTok + crTok + cwTok > 0) lastPromptTokens = inTok + crTok + cwTok
        }
      }
      const content = msgObj.content
      let text = ''
      let thinking = ''
      const tools: ToolTrace[] = []
      if (typeof content === 'string') {
        text = content
      } else if (Array.isArray(content)) {
        for (const block of content) {
          if (!block || typeof block !== 'object') continue
          const b = block as Record<string, unknown>
          if (b.type === 'thinking' && typeof b.thinking === 'string') {
            thinking = thinking ? `${thinking}\n${b.thinking}` : b.thinking
          } else if (b.type === 'text' && typeof b.text === 'string') {
            text = text ? `${text}\n${b.text}` : b.text
          } else if (b.type === 'tool_use') {
            const tid = typeof b.id === 'string' ? b.id : `cl-t-${seq}`
            const name = typeof b.name === 'string' ? b.name : 'tool'
            if (fullHistory) {
              stats.toolCalls += 1
              const inJson = b.input !== undefined ? JSON.stringify(b.input) : ''
              if (inJson) {
                buckets.tool_call += estimateTextTokens(inJson) + 12
                if (name === 'Skill' || /skill\.md/i.test(inJson)) skillToolIds.add(tid)
              }
              const taskMut = applyTaskToolCall(tasks, name, b.input)
              if (taskMut.changed) tasks = taskMut.tasks
            }
            const tc: ToolTrace = {
              id: tid,
              name,
              summary: b.input !== undefined ? JSON.stringify(b.input).slice(0, 200) : name,
              status: 'ok',
            }
            tools.push(tc)
            toolIndex.set(tid, tc)
          }
        }
      }
      if (text.trim() !== '') {
        preview = text.replace(/\s+/g, ' ').trim().slice(0, 120)
      }
      if (fullHistory && (text.trim() !== '' || thinking.trim() !== '' || tools.length > 0)) {
        if (text) buckets.assistant += estimateTextTokens(text)
        if (thinking) buckets.assistant += estimateTextTokens(thinking)
        const prev = messages[messages.length - 1]
        if (prev && prev.role === 'assistant' && !text && !thinking && tools.length > 0) {
          prev.tools = [...(prev.tools ?? []), ...tools]
        } else {
          messages.push({
            seq: ++seq,
            role: 'assistant',
            text,
            thinking,
            tools,
            time: tMs,
          })
        }
      }
    }
  }

  const context = fullHistory ? buildContextUsage(lastPromptTokens, model, buckets) : null
  return {
    sessionId,
    title: title || 'Claude 会话',
    cwd,
    model,
    preview,
    messages,
    tasks,
    context,
    stats,
  }
}

export class ClaudeBackend implements AgentBackend {
  readonly id = 'claude' as const
  readonly label = 'Claude Code'
  readonly capabilities = CLAUDE_CAPABILITIES

  private cli: ResolvedCli | null = null
  private bridgeBus: BridgeBus | null = null
  private readonly runtime = new Map<string, ClaudeRuntimeSession>()
  private readonly summaryCache = new Map<string, { sig: string; parsed: ParsedClaudeFile }>()
  private readonly listeners = new Map<string, Set<(ev: BackendStreamEvent) => void>>()
  private notifyHook: ((ev: BackendNotifyEvent) => void) | null = null

  attachBridgeBus(bus: BridgeBus | null): void {
    this.bridgeBus = bus
  }

  handleBridgeHookEvent(ev: BridgeHookEvent): void {
    if (!ev.rawId) return
    let rt = this.runtime.get(ev.rawId)
    if (!rt) {
      const fp = this.locateSessionFile(ev.rawId)
      rt = {
        rawId: ev.rawId,
        filePath: fp,
        cwd: ev.cwd || homedir(),
        title: getExternalSessionMeta('claude', ev.rawId).title || 'Claude 会话',
        model: ev.model || '',
        updatedAt: Date.now(),
        isNew: !fp,
        running: false,
        activeChild: null,
        localMessages: [],
        liveAssistant: null,
        tasks: [],
      }
      this.runtime.set(ev.rawId, rt)
    }
    rt.updatedAt = Date.now()
    if (ev.cwd) rt.cwd = ev.cwd
    if (ev.model) rt.model = ev.model

    // 若当前由本网关自己拉起的 activeChild 正在流式推送，避免重复触发 done
    const ownedByGateway = rt.activeChild !== null

    if (ev.isStop) {
      if (!ownedByGateway) {
        rt.running = false
        rt.liveAssistant = null
        this.emit(ev.rawId, { type: 'done', running: false })
        this.emitNotify(ev.rawId, 'done', ev.error ? 'error' : 'completed')
      }
      return
    }

    const evLower = ev.event.toLowerCase()
    if (evLower === 'pretooluse' && ev.toolName && !ownedByGateway) {
      rt.running = true
      this.emit(ev.rawId, {
        type: 'tool',
        toolId: ev.toolId,
        toolName: ev.toolName,
        toolInput: ev.toolInput,
        toolStatus: 'running',
        running: true,
      })
      return
    }

    if (evLower === 'posttooluse' && ev.toolName && !ownedByGateway) {
      rt.running = true
      this.emit(ev.rawId, {
        type: 'tool',
        toolId: ev.toolId,
        toolName: ev.toolName,
        toolStatus: ev.error ? 'error' : 'done',
        running: true,
      })
      return
    }

    if (!ownedByGateway && evLower !== 'sessionstart') {
      rt.running = true
      this.emit(ev.rawId, { type: 'status', running: true })
    }
  }

  handleBridgeApprovalChanged(rawId: string, ask: BackendPendingAsk | null): void {
    this.emit(rawId, { type: 'ask', asking: ask !== null, ask })
    if (ask !== null) {
      this.emitNotify(rawId, 'asking')
    }
  }

  private readSummaryCached(filePath: string, mtimeMs: number, size: number): ParsedClaudeFile {
    const sig = `${String(mtimeMs)}:${String(size)}`
    const hit = this.summaryCache.get(filePath)
    if (hit && hit.sig === sig) return hit.parsed
    const parsed = parseClaudeJsonl(filePath, false)
    this.summaryCache.set(filePath, { sig, parsed })
    if (this.summaryCache.size > 120) {
      const oldest = this.summaryCache.keys().next().value
      if (oldest !== undefined) this.summaryCache.delete(oldest)
    }
    return parsed
  }

  setNotifyHook(fn: ((ev: BackendNotifyEvent) => void) | null): void {
    this.notifyHook = fn
  }

  private emitNotify(rawId: string, kind: 'done' | 'asking', status?: string): void {
    if (!this.notifyHook) return
    const title = this.runtime.get(rawId)?.title || 'Claude 会话'
    try {
      this.notifyHook({ sessionId: formatSessionId(this.id, rawId), title, kind, status })
    } catch {
      // isolate notify listener errors
    }
  }

  private ensureCli(force = false): ResolvedCli | null {
    if (!force && this.cli) return this.cli
    this.cli = resolveCliCommand('claude', force)
    return this.cli
  }

  private emit(rawId: string, ev: BackendStreamEvent): void {
    const set = this.listeners.get(rawId)
    if (!set) return
    for (const fn of set) {
      try {
        fn(ev)
      } catch {
        // isolate subscriber errors
      }
    }
  }

  private scanSessionFiles(): Array<{ rawId: string; filePath: string; mtimeMs: number; size: number; dirName: string }> {
    const root = claudeProjectsDir()
    if (!existsSync(root)) return []
    const found: Array<{ rawId: string; filePath: string; mtimeMs: number; size: number; dirName: string }> = []
    try {
      for (const projDir of readdirSync(root)) {
        const fullDir = join(root, projDir)
        let st
        try {
          st = statSync(fullDir)
        } catch {
          continue
        }
        if (!st.isDirectory()) continue
        for (const name of readdirSync(fullDir)) {
          if (!name.endsWith('.jsonl')) continue
          const fp = join(fullDir, name)
          try {
            const fst = statSync(fp)
            if (!fst.isFile() || fst.size === 0) continue
            found.push({
              rawId: basename(name, '.jsonl'),
              filePath: fp,
              mtimeMs: fst.mtimeMs,
              size: fst.size,
              dirName: projDir,
            })
          } catch {
            // skip unreadable file
          }
        }
      }
    } catch {
      return []
    }
    found.sort((a, b) => b.mtimeMs - a.mtimeMs)
    return found
  }

  private locateSessionFile(rawId: string): string {
    const cached = this.runtime.get(rawId)
    if (cached?.filePath && existsSync(cached.filePath)) return cached.filePath
    const hit = this.scanSessionFiles().find((f) => f.rawId === rawId)
    return hit?.filePath ?? ''
  }

  async probe(force = false): Promise<BackendProbeResult> {
    const cli = this.ensureCli(force)
    if (!cli) {
      return { installed: false, version: '', binaryPath: '', error: '未检测到 claude 命令' }
    }
    const version = await probeCliVersion(cli, force)
    return { installed: true, version: version || 'installed', binaryPath: cli.displayPath }
  }

  async listSessions(limit = 40, opts?: { includeArchived?: boolean }): Promise<BackendSessionRow[]> {
    const includeArchived = opts?.includeArchived === true
    const files = this.scanSessionFiles().slice(0, Math.max(limit * 3, 80))
    const activeRows: BackendSessionRow[] = []
    const archivedRows: BackendSessionRow[] = []
    const seen = new Set<string>()

    for (const f of files) {
      seen.add(f.rawId)
      const meta = getExternalSessionMeta('claude', f.rawId)
      if (meta.deleted) continue
      const archived = meta.archived === true
      if (archived && !includeArchived) continue

      const parsed = this.readSummaryCached(f.filePath, f.mtimeMs, f.size)
      const fallbackCwd = decodeProjectDirName(f.dirName)
      const cwd = parsed.cwd || (existsSync(fallbackCwd) ? fallbackCwd : homedir())
      let rt = this.runtime.get(f.rawId)
      if (!rt) {
        rt = {
          rawId: f.rawId,
          filePath: f.filePath,
          cwd,
          title: meta.title || parsed.title,
          model: parsed.model,
          updatedAt: Math.round(f.mtimeMs),
          isNew: false,
          running: false,
          activeChild: null,
          localMessages: [],
          liveAssistant: null,
          tasks: [],
        }
        this.runtime.set(f.rawId, rt)
      } else {
        rt.filePath = f.filePath
        rt.isNew = false
        if (meta.title) rt.title = meta.title
        else if (parsed.title && parsed.title !== 'Claude 会话') rt.title = parsed.title
        if (parsed.model) rt.model = parsed.model
        if (cwd) rt.cwd = cwd
        if (f.mtimeMs > rt.updatedAt) rt.updatedAt = Math.round(f.mtimeMs)
      }
      const row: BackendSessionRow = {
        id: formatSessionId('claude', f.rawId),
        rawId: f.rawId,
        backend: 'claude',
        title: meta.title || rt.title,
        cwd: rt.cwd,
        updatedAt: rt.updatedAt,
        running: this.isRunning(f.rawId),
        asking: this.getAsk(f.rawId).pending !== null,
        archived,
        pinned: meta.pinned === true,
        preview: parsed.preview,
        model: rt.model ? { provider: 'claude', model: rt.model, reasoningEffort: '' } : null,
      }
      if (archived) archivedRows.push(row)
      else activeRows.push(row)
    }

    // 合并手机端刚新建、尚未发第一条消息落盘的会话
    for (const rt of this.runtime.values()) {
      if (seen.has(rt.rawId)) continue
      const meta = getExternalSessionMeta('claude', rt.rawId)
      if (meta.deleted) continue
      const archived = meta.archived === true
      if (archived && !includeArchived) continue
      const row: BackendSessionRow = {
        id: formatSessionId('claude', rt.rawId),
        rawId: rt.rawId,
        backend: 'claude',
        title: meta.title || rt.title,
        cwd: rt.cwd,
        updatedAt: rt.updatedAt,
        running: this.isRunning(rt.rawId),
        asking: this.getAsk(rt.rawId).pending !== null,
        archived,
        pinned: meta.pinned === true,
        model: rt.model ? { provider: 'claude', model: rt.model, reasoningEffort: '' } : null,
      }
      if (archived) archivedRows.push(row)
      else activeRows.push(row)
    }

    activeRows.sort((a, b) => b.updatedAt - a.updatedAt)
    archivedRows.sort((a, b) => b.updatedAt - a.updatedAt)
    return includeArchived
      ? [...activeRows.slice(0, limit), ...archivedRows.slice(0, Math.min(limit, 30))]
      : activeRows.slice(0, limit)
  }

  async getMessages(
    rawId: string,
    opts?: { limit?: number; offset?: number; compact?: boolean },
  ): Promise<BackendMessagesResult> {
    const rt = this.runtime.get(rawId)
    const fp = this.locateSessionFile(rawId)
    let all: ChatMessage[] = []
    let tasks: TaskStep[] = []
    let context: ContextUsage | null = null
    let stats: SessionStats | null = null
    let model = rt?.model ?? ''
    let cwd = rt?.cwd ?? homedir()

    if (fp) {
      const parsed = parseClaudeJsonl(fp, true)
      all = parsed.messages
      tasks = parsed.tasks
      context = parsed.context
      stats = parsed.stats
      if (parsed.model) model = parsed.model
      if (parsed.cwd) cwd = parsed.cwd
      if (rt) {
        rt.filePath = fp
        rt.isNew = false
        if (model) rt.model = model
        if (cwd) rt.cwd = cwd
        if (!rt.running && parsed.tasks.length > 0) rt.tasks = parsed.tasks
      }
    } else if (rt && rt.localMessages.length > 0) {
      all = [...rt.localMessages]
    }
    if (rt?.running && rt.tasks.length > 0) {
      tasks = cloneTaskSteps(rt.tasks)
    } else if (tasks.length === 0 && rt && rt.tasks.length > 0) {
      tasks = cloneTaskSteps(rt.tasks)
    }

    // 公网 E2EE 轮询场景下拼入当前运行中的流式助手增量（正文/思考/工具状态）
    if (rt?.running && rt.liveAssistant) {
      const live = rt.liveAssistant
      const tail = all[all.length - 1]
      if (tail && tail.role === 'assistant') {
        if (live.text.length > tail.text.length) tail.text = live.text
        if ((live.thinking?.length ?? 0) > (tail.thinking?.length ?? 0)) tail.thinking = live.thinking
        if ((live.tools?.length ?? 0) > (tail.tools?.length ?? 0)) tail.tools = live.tools?.map((t) => ({ ...t }))
      } else if (live.text || live.thinking || (live.tools && live.tools.length > 0)) {
        all.push({
          ...live,
          seq: all.length + 1,
          tools: live.tools?.map((t) => ({ ...t })),
        })
      }
    }

    const isRunningNow = this.isRunning(rawId)
    if (!isRunningNow && tasks.length > 0) {
      tasks = settleTasksOnTurnEnd(tasks, true)
    }

    const lim = opts?.limit && opts.limit > 0 ? opts.limit : all.length
    const start = Math.max(0, all.length - lim)
    return {
      messages: all.slice(start),
      total: all.length,
      hasMore: start > 0,
      model: model || undefined,
      cwd,
      running: isRunningNow,
      asking: this.getAsk(rawId).pending !== null,
      tasks,
      context,
      stats,
    }
  }

  async createSession(cwd: string, opts?: { title?: string; model?: string }): Promise<BackendSessionRow> {
    const safeCwd = validateWorkingDir(cwd, true)
    const rawId = randomUUID()
    const rt: ClaudeRuntimeSession = {
      rawId,
      filePath: '',
      cwd: safeCwd,
      title: opts?.title?.trim() || 'Claude 新会话',
      model: opts?.model?.trim() || '',
      updatedAt: Date.now(),
      isNew: true,
      running: false,
      activeChild: null,
      localMessages: [],
      liveAssistant: null,
      tasks: [],
    }
    this.runtime.set(rawId, rt)
    return {
      id: formatSessionId('claude', rawId),
      rawId,
      backend: 'claude',
      title: rt.title,
      cwd: rt.cwd,
      updatedAt: rt.updatedAt,
      running: false,
      asking: false,
      model: rt.model ? { provider: 'claude', model: rt.model, reasoningEffort: '' } : null,
    }
  }

  async sendMessage(
    rawId: string,
    text: string,
    opts?: { images?: BackendImageInput[]; model?: string; cwd?: string },
  ): Promise<{ ok: boolean; runId?: string; status?: string }> {
    const cli = this.ensureCli()
    if (!cli) throw new Error('本机未检测到 claude 命令')
    const trimmed = text.trim()
    if (!trimmed) throw new Error('消息内容不能为空')

    let rt = this.runtime.get(rawId)
    if (!rt) {
      const fp = this.locateSessionFile(rawId)
      const parsed = fp ? parseClaudeJsonl(fp, false) : null
      rt = {
        rawId,
        filePath: fp,
        cwd: opts?.cwd || parsed?.cwd || homedir(),
        title: parsed?.title || trimmed.slice(0, 36),
        model: opts?.model || parsed?.model || '',
        updatedAt: Date.now(),
        isNew: !fp,
        running: false,
        activeChild: null,
        localMessages: [],
        liveAssistant: null,
        tasks: [],
      }
      this.runtime.set(rawId, rt)
    }
    if (rt.running) {
      throw new Error('Claude Code 当前会话正在运行，请等待完成或先中断')
    }

    const safeCwd = validateWorkingDir(opts?.cwd || rt.cwd, true)
    rt.cwd = safeCwd
    if (opts?.model && opts.model.trim() !== '') {
      rt.model = opts.model.trim()
    }
    if (rt.title === 'Claude 新会话' || rt.title === 'Claude 会话') {
      rt.title = trimmed.slice(0, 36)
    }

    const args: string[] = [
      '-p',
      '--output-format',
      'stream-json',
      '--verbose',
      '--include-partial-messages',
    ]
    if (rt.isNew) {
      args.push('--session-id', rawId)
    } else {
      args.push('--resume', rawId)
    }
    if (rt.model) {
      args.push('--model', rt.model)
    }
    args.push(trimmed)

    if (shouldResetTasksOnNewUserTurn(rt.tasks)) {
      rt.tasks = []
      this.emit(rawId, { type: 'tasks', tasks: [], running: true })
    }
    rt.localMessages.push({
      seq: rt.localMessages.length + 1,
      role: 'user',
      text: trimmed,
      time: Date.now(),
    })

    const child = spawnCli(cli, args, { cwd: safeCwd })
    rt.activeChild = child
    rt.running = true
    rt.liveAssistant = {
      seq: rt.localMessages.length + 1,
      role: 'assistant',
      text: '',
      thinking: '',
      tools: [],
      time: Date.now(),
    }
    rt.updatedAt = Date.now()
    this.emit(rawId, { type: 'status', running: true })

    let stdoutBuf = ''
    let stderrText = ''
    let accText = ''
    let accThinking = ''
    let sawStreamDeltas = false

    const handleJsonLine = (line: string): void => {
      let ev: Record<string, unknown>
      try {
        const p = JSON.parse(line)
        if (!p || typeof p !== 'object') return
        ev = p as Record<string, unknown>
      } catch {
        return
      }

      // 1. 流式增量事件（--include-partial-messages）
      if (ev.type === 'stream_event' && ev.event && typeof ev.event === 'object') {
        const inner = ev.event as Record<string, unknown>
        if (inner.type === 'content_block_delta' && inner.delta && typeof inner.delta === 'object') {
          const d = inner.delta as Record<string, unknown>
          if (d.type === 'text_delta' && typeof d.text === 'string' && d.text !== '') {
            sawStreamDeltas = true
            accText += d.text
            if (rt!.liveAssistant) rt!.liveAssistant.text = accText
            rt!.updatedAt = Date.now()
            this.emit(rawId, { type: 'delta', text: d.text, running: true })
          } else if (d.type === 'thinking_delta' && typeof d.thinking === 'string' && d.thinking !== '') {
            sawStreamDeltas = true
            accThinking += d.thinking
            if (rt!.liveAssistant) rt!.liveAssistant.thinking = accThinking
            rt!.updatedAt = Date.now()
            this.emit(rawId, { type: 'thinking', thinking: d.thinking, running: true })
          }
        }
        return
      }

      // 2. 工具执行结果事件（把对应 tool_use 从运行中翻转为 ok / err，消除常驻转圈）
      if (ev.type === 'user' && ev.message && typeof ev.message === 'object') {
        const m = ev.message as Record<string, unknown>
        const content = Array.isArray(m.content) ? m.content : []
        for (const block of content) {
          if (!block || typeof block !== 'object') continue
          const b = block as Record<string, unknown>
          if (b.type === 'tool_result') {
            const tid = typeof b.tool_use_id === 'string' ? b.tool_use_id : ''
            const isErr = b.is_error === true
            const existing = tid ? rt!.liveAssistant?.tools?.find((t) => t.id === tid) : undefined
            if (existing) {
              existing.status = isErr ? 'err' : 'ok'
            }
            if (tid) {
              this.emit(rawId, {
                type: 'tool',
                toolId: tid,
                toolName: existing?.name || 'tool',
                toolStatus: isErr ? 'error' : 'done',
                running: true,
              })
            }
          }
        }
        return
      }

      // 3. 完整 assistant 块（若未开启/未收到增量时兜底补发，同时推送工具调用）
      if (ev.type === 'assistant' && ev.message && typeof ev.message === 'object') {
        const m = ev.message as Record<string, unknown>
        if (typeof m.model === 'string' && m.model) rt!.model = m.model
        const content = Array.isArray(m.content) ? m.content : []
        for (const block of content) {
          if (!block || typeof block !== 'object') continue
          const b = block as Record<string, unknown>
          if (b.type === 'text' && typeof b.text === 'string' && b.text && !sawStreamDeltas) {
            const diff = b.text.startsWith(accText) ? b.text.slice(accText.length) : b.text
            if (diff) {
              accText += diff
              if (rt!.liveAssistant) rt!.liveAssistant.text = accText
              this.emit(rawId, { type: 'delta', text: diff, running: true })
            }
          } else if (b.type === 'thinking' && typeof b.thinking === 'string' && b.thinking && !sawStreamDeltas) {
            const diff = b.thinking.startsWith(accThinking) ? b.thinking.slice(accThinking.length) : b.thinking
            if (diff) {
              accThinking += diff
              if (rt!.liveAssistant) rt!.liveAssistant.thinking = accThinking
              this.emit(rawId, { type: 'thinking', thinking: diff, running: true })
            }
          } else if (b.type === 'tool_use') {
            const tid = typeof b.id === 'string' ? b.id : `cl-live-${String(rt!.liveAssistant?.tools?.length ?? 0)}`
            const tName = typeof b.name === 'string' ? b.name : 'tool'
            const tInput = b.input !== undefined ? JSON.stringify(b.input).slice(0, 500) : ''
            if (rt!.liveAssistant) {
              if (!rt!.liveAssistant.tools) rt!.liveAssistant.tools = []
              if (!rt!.liveAssistant.tools.some((t) => t.id === tid)) {
                rt!.liveAssistant.tools.push({
                  id: tid,
                  name: tName,
                  summary: (tInput || tName).slice(0, 200),
                  status: 'run',
                })
              }
            }
            const taskMut = applyTaskToolCall(rt!.tasks, tName, b.input)
            if (taskMut.changed) {
              rt!.tasks = taskMut.tasks
              this.emit(rawId, { type: 'tasks', tasks: cloneTaskSteps(rt!.tasks), running: true })
            }
            this.emit(rawId, {
              type: 'tool',
              toolId: tid,
              toolName: tName,
              toolInput: tInput,
              toolStatus: 'running',
              running: true,
            })
          }
        }
        return
      }

      // 4. 最终结果事件
      if (ev.type === 'result') {
        if (ev.is_error === true) {
          const errStr = typeof ev.result === 'string' ? ev.result : 'Claude Code 执行失败'
          this.emit(rawId, { type: 'error', error: errStr, running: false })
        } else if (typeof ev.result === 'string' && ev.result !== '' && accText === '') {
          accText = ev.result
          if (rt!.liveAssistant) rt!.liveAssistant.text = accText
          this.emit(rawId, { type: 'delta', text: ev.result, running: true })
        }
      }
    }

    child.stdout?.on('data', (chunk: Buffer) => {
      stdoutBuf += chunk.toString('utf8')
      let nl: number
      while ((nl = stdoutBuf.indexOf('\n')) >= 0) {
        const line = stdoutBuf.slice(0, nl).trim()
        stdoutBuf = stdoutBuf.slice(nl + 1)
        if (line) handleJsonLine(line)
      }
    })

    child.stderr?.on('data', (chunk: Buffer) => {
      stderrText += chunk.toString('utf8')
      if (stderrText.length > 2000) stderrText = stderrText.slice(-2000)
    })

    child.on('exit', (code) => {
      if (stdoutBuf.trim()) handleJsonLine(stdoutBuf.trim())
      if (accText || accThinking) {
        rt!.localMessages.push({
          seq: rt!.localMessages.length + 1,
          role: 'assistant',
          text: accText,
          thinking: accThinking,
          time: Date.now(),
        })
      }
      rt!.isNew = false
      rt!.running = false
      rt!.activeChild = null
      rt!.liveAssistant = null
      rt!.updatedAt = Date.now()
      const fp = this.locateSessionFile(rawId)
      if (fp) rt!.filePath = fp
      const hadErr = code !== 0 && code !== null && !accText
      if (!hadErr && rt!.tasks.length > 0) {
        rt!.tasks = settleTasksOnTurnEnd(rt!.tasks, true)
        this.emit(rawId, { type: 'tasks', tasks: cloneTaskSteps(rt!.tasks), running: false })
      }
      if (hadErr) {
        const hint = stderrText.trim().slice(0, 260) || `Claude Code 退出码 ${String(code)}`
        this.emit(rawId, { type: 'error', error: hint, running: false })
      }
      this.emit(rawId, { type: 'done', running: false })
      this.emitNotify(rawId, 'done', hadErr ? 'error' : 'completed')
    })

    child.on('error', (err) => {
      rt!.running = false
      rt!.activeChild = null
      rt!.liveAssistant = null
      this.emit(rawId, { type: 'error', error: err.message, running: false })
      this.emit(rawId, { type: 'done', running: false })
      this.emitNotify(rawId, 'done', 'error')
    })

    return { ok: true, runId: `cl-${Date.now()}`, status: 'started' }
  }

  async abort(rawId: string): Promise<boolean> {
    this.bridgeBus?.cancelPendingApproval('claude', rawId)
    const rt = this.runtime.get(rawId)
    if (rt?.activeChild) {
      killProcessTree(rt.activeChild)
      rt.activeChild = null
    }
    if (rt) {
      rt.running = false
      rt.liveAssistant = null
      this.emit(rawId, { type: 'done', running: false })
      this.emitNotify(rawId, 'done', 'interrupted')
    }
    return true
  }

  async renameSession(rawId: string, title: string): Promise<boolean> {
    const clean = title.trim()
    if (!clean) return false
    patchExternalSessionMeta('claude', rawId, { title: clean })
    const rt = this.runtime.get(rawId)
    if (rt) rt.title = clean
    const fp = this.locateSessionFile(rawId)
    if (fp && existsSync(fp)) {
      try {
        appendFileSync(fp, `${JSON.stringify({ type: 'custom-title', customTitle: clean, sessionId: rawId })}\n`, 'utf8')
      } catch {
        // metadata state already persisted
      }
    }
    return true
  }

  async archiveSession(rawId: string, archived: boolean): Promise<boolean> {
    patchExternalSessionMeta('claude', rawId, { archived })
    return true
  }

  async pinSession(rawId: string, pinned: boolean): Promise<boolean> {
    patchExternalSessionMeta('claude', rawId, { pinned })
    return true
  }

  async deleteSession(rawId: string): Promise<boolean> {
    await this.abort(rawId).catch(() => false)
    const fp = this.locateSessionFile(rawId)
    if (fp && existsSync(fp)) {
      const root = resolve(claudeProjectsDir())
      const resolvedFp = resolve(fp)
      if (resolvedFp.startsWith(root + sep)) {
        try {
          rmSync(resolvedFp, { force: true })
          this.summaryCache.delete(fp)
        } catch {
          // fallback to deleted tombstone below
        }
      }
    }
    this.runtime.delete(rawId)
    clearExternalSessionMeta('claude', rawId)
    if (fp && existsSync(fp)) {
      patchExternalSessionMeta('claude', rawId, { deleted: true })
    }
    return true
  }

  subscribe(rawId: string, listener: (ev: BackendStreamEvent) => void): () => void {
    let set = this.listeners.get(rawId)
    if (!set) {
      set = new Set()
      this.listeners.set(rawId, set)
    }
    set.add(listener)
    return () => {
      const s = this.listeners.get(rawId)
      if (!s) return
      s.delete(listener)
      if (s.size === 0) this.listeners.delete(rawId)
    }
  }

  getAsk(rawId: string): BackendAskState {
    return { pending: this.bridgeBus?.getPendingApproval('claude', rawId) ?? null }
  }

  async answerAsk(rawId: string, askId: string, answers: Record<string, string>): Promise<boolean> {
    return this.bridgeBus?.answerPendingApproval('claude', rawId, askId, answers) === true
  }

  async listModels(): Promise<BackendModelOption[]> {
    return DEFAULT_CLAUDE_MODELS
  }

  async setModel(rawId: string, model: string): Promise<boolean> {
    const rt = this.runtime.get(rawId)
    if (rt) rt.model = model.trim()
    return true
  }

  isRunning(rawId: string): boolean {
    if (this.runtime.get(rawId)?.running === true) return true
    return this.bridgeBus?.isSessionRunningViaBridge('claude', rawId) === true
  }

  dispose(): void {
    for (const rt of this.runtime.values()) {
      if (rt.activeChild) {
        killProcessTree(rt.activeChild)
        rt.activeChild = null
      }
    }
    this.runtime.clear()
    this.listeners.clear()
  }
}
