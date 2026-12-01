/**
 * Codex 深度桥接后端适配器（WebSocket 守护连接池 + stdio 自动回退 + 原生 v2 会话全能力 + Hook 桥接）：
 * - 优先拉起并连接池化复用 `codex --enable codex_hooks app-server --listen ws://127.0.0.1:0 --ws-auth capability-token`
 *   （支持 `/healthz` 存活探测与断线瞬时重连，旧版 CLI 无缝回退 `stdio`）；
 * - 原生打通 `thread/list`（含已归档列表）、`thread/read`、`thread/start`、`thread/resume`、`turn/start`、`turn/interrupt`、
 *   `thread/name/set`（重命名）、`thread/archive` / `thread/unarchive`（归档/恢复）、`thread/delete`（删除）、
 *   `thread/fork`（分支）与 `thread/compact/start`（上下文压缩）；
 * - 联动 `~/.codex/hooks.json` 实时接收桌面端 Codex CLI 事件与可选手机远程工具审批。
 */
import type { ChildProcess } from 'node:child_process'
import { randomBytes, randomUUID } from 'node:crypto'
import { closeSync, existsSync, openSync, readdirSync, readFileSync, readSync, rmSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import type { BridgeBus, BridgeHookEvent } from '../bridge/bridge-bus.ts'
import {
  buildContextUsage,
  createEmptyContextBuckets,
  estimateTextTokens,
  type ContextRawBuckets,
} from '../context-usage.ts'
import type { ContextUsage, SessionStats } from '../projections.ts'
import {
  atomicWriteSync,
  clearExternalSessionMeta,
  dshHome,
  getExternalSessionMeta,
  patchExternalSessionMeta,
} from '../state.ts'
import {
  applyTaskToolCall,
  cloneTaskSteps,
  parseChecklistMarkdown,
  parseTaskStepArray,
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
  type BackendAskOption,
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

export const CODEX_CAPABILITIES: BackendCapabilities = {
  listExistingSessions: true,
  historyReplay: true,
  streamDelta: true,
  approval: true,
  abort: true,
  images: true,
  files: false,
  modelSwitch: true,
  reasoningEffort: true,
  planMode: false,
  goalMode: false,
  compact: true,
  fork: true,
  archivePin: true,
  webConsole: false,
  renameSession: true,
  deleteSession: true,
}

interface PendingRpc {
  resolve: (val: unknown) => void
  reject: (err: Error) => void
  timer: ReturnType<typeof setTimeout>
}

interface CodexRuntimeSession {
  rawId: string
  cwd: string
  model: string
  title: string
  updatedAt: number
  loaded: boolean
  running: boolean
  activeTurnId: string
  liveAssistant: ChatMessage | null
  tasks: TaskStep[]
  lastPromptTokens: number
  contextWindow: number
  liveStats: SessionStats | null
  rolloutPath: string
  rolloutSig: string
  rolloutPromptTokens: number
  rolloutWindow: number
  rolloutStats: SessionStats | null
  pendingAsk: { ask: BackendPendingAsk; rpcId: number | string; method: string } | null
}

const IDLE_TTL_MS = 15 * 60 * 1000

function tsMs(raw: unknown): number {
  if (typeof raw !== 'number' || !Number.isFinite(raw) || raw <= 0) return 0
  return raw > 1e12 ? raw : Math.round(raw * 1000)
}

function extractTextFromContent(content: unknown): string {
  if (typeof content === 'string') return content
  if (!Array.isArray(content)) return ''
  const parts: string[] = []
  for (const item of content) {
    if (typeof item === 'string') {
      parts.push(item)
    } else if (item && typeof item === 'object') {
      const o = item as Record<string, unknown>
      if (typeof o.text === 'string') parts.push(o.text)
    }
  }
  return parts.join('\n')
}

function findCodexRolloutFile(rawId: string): string {
  const root = join(homedir(), '.codex', 'sessions')
  if (!existsSync(root) || !rawId) return ''
  const suffix = `${rawId}.jsonl`
  const stack: string[] = [root]
  let visited = 0
  while (stack.length > 0 && visited < 400) {
    const dir = stack.pop()!
    visited++
    try {
      const ents = readdirSync(dir, { withFileTypes: true })
      for (const ent of ents) {
        const p = join(dir, ent.name)
        if (ent.isDirectory()) {
          stack.push(p)
        } else if (ent.name.endsWith(suffix)) {
          return p
        }
      }
    } catch {
      // ignore unreadable dirs
    }
  }
  return ''
}

function readTailText(filePath: string, maxBytes: number): string {
  const st = statSync(filePath)
  const len = Math.min(st.size, maxBytes)
  if (len <= 0) return ''
  const fd = openSync(filePath, 'r')
  try {
    const buf = Buffer.allocUnsafe(len)
    let got = 0
    while (got < len) {
      const n = readSync(fd, buf, got, len - got, st.size - len + got)
      if (n <= 0) break
      got += n
    }
    return buf.subarray(0, got).toString('utf8')
  } finally {
    closeSync(fd)
  }
}

function mapTurnsToMessages(
  turns: unknown,
  fallbackTime: number,
): { messages: ChatMessage[]; tasks: TaskStep[]; buckets: ContextRawBuckets; turnsCount: number; stepsCount: number; toolCallsCount: number } {
  const buckets = createEmptyContextBuckets()
  if (!Array.isArray(turns)) {
    return { messages: [], tasks: [], buckets, turnsCount: 0, stepsCount: 0, toolCallsCount: 0 }
  }
  const out: ChatMessage[] = []
  let tasks: TaskStep[] = []
  let seq = 0
  let turnsCount = 0
  let stepsCount = 0
  let toolCallsCount = 0
  for (const t of turns) {
    if (!t || typeof t !== 'object') continue
    const turnObj = t as Record<string, unknown>
    const items = Array.isArray(turnObj.items) ? turnObj.items : []
    let curAssistant: ChatMessage | null = null

    const ensureA = (): ChatMessage => {
      if (!curAssistant) {
        curAssistant = {
          seq: ++seq,
          role: 'assistant',
          text: '',
          thinking: '',
          tools: [],
          time: fallbackTime,
        }
        out.push(curAssistant)
      }
      return curAssistant
    }

    for (const rawItem of items) {
      if (!rawItem || typeof rawItem !== 'object') continue
      const item = rawItem as Record<string, unknown>
      const typ = typeof item.type === 'string' ? item.type : ''

      if (typ === 'userMessage') {
        curAssistant = null
        const txt = extractTextFromContent(item.content) || (typeof item.text === 'string' ? item.text : '')
        if (txt.trim() !== '') {
          if (shouldResetTasksOnNewUserTurn(tasks)) {
            tasks = []
          }
          turnsCount += 1
          buckets.user += estimateTextTokens(txt)
          out.push({
            seq: ++seq,
            role: 'user',
            text: txt,
            time: fallbackTime,
          })
        }
        continue
      }

      if (typ === 'agentMessage') {
        const a = ensureA()
        const txt = typeof item.text === 'string' ? item.text : extractTextFromContent(item.content)
        if (txt) {
          stepsCount += 1
          buckets.assistant += estimateTextTokens(txt)
          a.text = a.text ? `${a.text}\n${txt}` : txt
        }
        continue
      }

      if (typ === 'reasoning') {
        const a = ensureA()
        const summary = Array.isArray(item.summary)
          ? item.summary.map((x) => (typeof x === 'string' ? x : extractTextFromContent(x))).filter(Boolean).join('\n')
          : typeof item.summary === 'string'
            ? item.summary
            : ''
        const body = extractTextFromContent(item.content)
        const combined = [summary, body].filter(Boolean).join('\n')
        if (combined) {
          buckets.assistant += estimateTextTokens(combined)
          a.thinking = a.thinking ? `${a.thinking}\n${combined}` : combined
        }
        continue
      }

      if (typ === 'commandExecution') {
        const a = ensureA()
        if (!a.tools) a.tools = []
        toolCallsCount += 1
        const cmd = typeof item.command === 'string' ? item.command : 'shell'
        buckets.tool_call += estimateTextTokens(cmd) + 12
        const outTxt = typeof item.aggregatedOutput === 'string' ? item.aggregatedOutput : (typeof item.output === 'string' ? item.output : '')
        if (outTxt) buckets.tool_result += estimateTextTokens(outTxt)
        const status = typeof item.status === 'string' ? item.status : ''
        const done = status !== 'inProgress' && status !== 'running'
        const ok = status !== 'failed' && status !== 'declined' && (item.exitCode === undefined || item.exitCode === 0)
        const tc: ToolTrace = {
          id: typeof item.id === 'string' ? item.id : `cx-cmd-${seq}`,
          name: 'command',
          summary: cmd.slice(0, 200),
          status: !done ? 'run' : ok ? 'ok' : 'err',
        }
        a.tools.push(tc)
        continue
      }

      if (typ === 'plan') {
        const structured = parseTaskStepArray(item.plan ?? item.steps ?? item.entries ?? item.items)
        if (structured.length > 0) {
          tasks = structured
        } else if (typeof item.text === 'string') {
          const parsedMd = parseChecklistMarkdown(item.text)
          if (parsedMd.length > 0) tasks = parsedMd
        }
        continue
      }

      if (typ === 'fileChange' || typ === 'mcpToolCall' || typ === 'toolCall' || typ === 'webSearch') {
        const a = ensureA()
        if (!a.tools) a.tools = []
        toolCallsCount += 1
        const name =
          typeof item.tool === 'string'
            ? item.tool
            : typeof item.name === 'string'
              ? item.name
              : typ
        const taskMut = applyTaskToolCall(tasks, name, item.arguments)
        if (taskMut.changed) tasks = taskMut.tasks
        const rawInputStr =
          item.arguments !== undefined
            ? JSON.stringify(item.arguments)
            : item.changes !== undefined
              ? JSON.stringify(item.changes)
              : typeof item.query === 'string'
                ? item.query
                : ''
        if (rawInputStr) buckets.tool_call += estimateTextTokens(rawInputStr) + 12
        const rawOutStr = typeof item.output === 'string' ? item.output : (item.result !== undefined ? JSON.stringify(item.result) : '')
        if (rawOutStr) buckets.tool_result += estimateTextTokens(rawOutStr)
        const input = rawInputStr ? rawInputStr.slice(0, 200) : name
        const status = typeof item.status === 'string' ? item.status : ''
        const done = status !== 'inProgress' && status !== 'running'
        const ok = status !== 'failed' && status !== 'declined'
        a.tools.push({
          id: typeof item.id === 'string' ? item.id : `cx-t-${seq}`,
          name,
          summary: input,
          status: !done ? 'run' : ok ? 'ok' : 'err',
        })
      }
    }
  }
  return { messages: out, tasks, buckets, turnsCount, stepsCount, toolCallsCount }
}

export class CodexBackend implements AgentBackend {
  readonly id = 'codex' as const
  readonly label = 'Codex'
  readonly capabilities = CODEX_CAPABILITIES

  private cli: ResolvedCli | null = null
  private bridgeBus: BridgeBus | null = null
  private child: ChildProcess | null = null
  private ws: WebSocket | null = null
  private transportMode: 'none' | 'ws' | 'stdio' = 'none'
  private wsEndpoint: { wsUrl: string; httpBase: string; token: string } | null = null
  private connectPromise: Promise<void> | null = null
  private stdoutBuf = ''
  private nextId = 1
  private readonly pending = new Map<number, PendingRpc>()
  private initPromise: Promise<void> | null = null
  private initialized = false
  private lastActivity = Date.now()
  private idleTimer: ReturnType<typeof setInterval> | null = null
  private readonly runtime = new Map<string, CodexRuntimeSession>()
  private readonly listeners = new Map<string, Set<(ev: BackendStreamEvent) => void>>()
  private modelsCache: { at: number; items: BackendModelOption[] } | null = null
  private notifyHook: ((ev: BackendNotifyEvent) => void) | null = null

  attachBridgeBus(bus: BridgeBus | null): void {
    this.bridgeBus = bus
  }

  handleBridgeHookEvent(ev: BridgeHookEvent): void {
    if (!ev.rawId) return
    const s = this.getOrCreateRuntime(ev.rawId)
    s.updatedAt = Date.now()
    if (ev.cwd) s.cwd = ev.cwd
    if (ev.model) s.model = ev.model

    if (ev.isStop) {
      if (s.running && !s.activeTurnId) {
        s.running = false
        s.liveAssistant = null
        this.emit(ev.rawId, { type: 'done', running: false })
        this.emitNotify(ev.rawId, 'done', ev.error ? 'error' : 'completed')
      }
      return
    }

    const evLower = ev.event.toLowerCase()
    if (evLower === 'pretooluse' && ev.toolName && !s.activeTurnId) {
      s.running = true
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

    if (evLower === 'posttooluse' && ev.toolName && !s.activeTurnId) {
      s.running = true
      this.emit(ev.rawId, {
        type: 'tool',
        toolId: ev.toolId,
        toolName: ev.toolName,
        toolStatus: ev.error ? 'error' : 'done',
        running: true,
      })
      return
    }

    if (evLower !== 'sessionstart' && !s.activeTurnId) {
      s.running = true
      this.emit(ev.rawId, { type: 'status', running: true })
    }
  }

  handleBridgeApprovalChanged(rawId: string, ask: BackendPendingAsk | null): void {
    this.emit(rawId, { type: 'ask', asking: ask !== null, ask })
    if (ask !== null) {
      this.emitNotify(rawId, 'asking')
    }
  }

  setNotifyHook(fn: ((ev: BackendNotifyEvent) => void) | null): void {
    this.notifyHook = fn
  }

  private emitNotify(rawId: string, kind: 'done' | 'asking', status?: string): void {
    if (!this.notifyHook) return
    const title = this.runtime.get(rawId)?.title || 'Codex 会话'
    try {
      this.notifyHook({ sessionId: formatSessionId(this.id, rawId), title, kind, status })
    } catch {
      // isolate notify listener errors
    }
  }

  private ensureCli(force = false): ResolvedCli | null {
    if (!force && this.cli) return this.cli
    this.cli = resolveCliCommand('codex', force)
    return this.cli
  }

  private getOrCreateRuntime(rawId: string): CodexRuntimeSession {
    let s = this.runtime.get(rawId)
    if (!s) {
      s = {
        rawId,
        cwd: homedir(),
        model: '',
        title: 'Codex 会话',
        updatedAt: 0,
        loaded: false,
        running: false,
        activeTurnId: '',
        liveAssistant: null,
        tasks: [],
        lastPromptTokens: 0,
        contextWindow: 0,
        liveStats: null,
        rolloutPath: '',
        rolloutSig: '',
        rolloutPromptTokens: 0,
        rolloutWindow: 0,
        rolloutStats: null,
        pendingAsk: null,
      }
      this.runtime.set(rawId, s)
    }
    return s
  }

  private refreshRolloutUsage(rt: CodexRuntimeSession): void {
    try {
      if (!rt.rolloutPath || !existsSync(rt.rolloutPath)) {
        rt.rolloutPath = findCodexRolloutFile(rt.rawId)
      }
      if (!rt.rolloutPath) return
      const st = statSync(rt.rolloutPath)
      const sig = `${String(st.mtimeMs)}:${String(st.size)}`
      if (sig === rt.rolloutSig) return
      rt.rolloutSig = sig
      const tail = readTailText(rt.rolloutPath, 128 * 1024)
      const lines = tail.split(/\r?\n/)
      for (let i = lines.length - 1; i >= 0; i--) {
        const line = lines[i]?.trim() ?? ''
        if (!line || !line.includes('token_count')) continue
        try {
          const obj = JSON.parse(line) as Record<string, unknown>
          const payload = obj.payload as Record<string, unknown> | undefined
          if (payload?.type !== 'token_count') continue
          const info = payload.info as Record<string, unknown> | undefined
          if (!info) continue
          const last = info.last_token_usage as Record<string, unknown> | undefined
          const total = info.total_token_usage as Record<string, unknown> | undefined
          const cw = Number(info.model_context_window ?? 0) || 0
          const lastIn = Number(last?.input_tokens ?? 0) || 0
          if (cw > 0) rt.rolloutWindow = cw
          if (lastIn > 0) rt.rolloutPromptTokens = lastIn
          if (total) {
            const totIn = Number(total.input_tokens ?? 0) || 0
            const cached = Number(total.cached_input_tokens ?? 0) || 0
            const cwIn = Number(total.cache_write_input_tokens ?? 0) || 0
            const outTok = Number(total.output_tokens ?? 0) || 0
            rt.rolloutStats = {
              turns: 0,
              steps: 0,
              toolCalls: 0,
              tokens: {
                uncachedInputTokens: Math.max(0, totIn - cached),
                cacheReadTokens: cached,
                cacheWriteTokens: cwIn,
                outputTokens: outTok,
              },
            }
          }
          break
        } catch {
          // skip truncated line
        }
      }
    } catch {
      // ignore rollout read failure
    }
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

  private daemonStatePath(): string {
    return join(dshHome(), 'codex-daemon.json')
  }

  private daemonTokenPath(): string {
    return join(dshHome(), 'codex-ws-token.key')
  }

  private isTransportOpen(): boolean {
    if (this.transportMode === 'ws') {
      return this.ws !== null && this.ws.readyState === WebSocket.OPEN
    }
    if (this.transportMode === 'stdio') {
      return this.child !== null && !this.child.killed && this.child.exitCode === null
    }
    return false
  }

  private ensureIdleReaper(): void {
    if (this.idleTimer) return
    this.idleTimer = setInterval(() => {
      const anyRunning = Array.from(this.runtime.values()).some((s) => s.running)
      if (!anyRunning && (this.child || this.ws) && Date.now() - this.lastActivity > IDLE_TTL_MS) {
        this.stopProcess()
      }
    }, 60_000)
    this.idleTimer.unref?.()
  }

  private onTransportDropped(reason: string): void {
    this.failAllPending(reason)
    this.ws = null
    if (this.transportMode === 'stdio') {
      this.child = null
    }
    this.transportMode = 'none'
    this.initialized = false
    this.initPromise = null
    for (const s of this.runtime.values()) {
      s.loaded = false
      if (s.running) {
        s.running = false
        s.activeTurnId = ''
        s.liveAssistant = null
        this.emit(s.rawId, { type: 'done', running: false })
        this.emitNotify(s.rawId, 'done', 'interrupted')
      }
      if (s.pendingAsk) {
        s.pendingAsk = null
        this.emit(s.rawId, { type: 'ask', asking: false, ask: null })
      }
    }
  }

  private async openWebSocketClient(wsUrl: string, token: string): Promise<WebSocket> {
    const NodeWebSocket = WebSocket as unknown as new (
      url: string,
      opts?: { headers?: Record<string, string> },
    ) => WebSocket
    return await new Promise<WebSocket>((resolveWs, rejectWs) => {
      const sock = new NodeWebSocket(wsUrl, {
        headers: { Authorization: `Bearer ${token}` },
      })
      const timer = setTimeout(() => {
        try {
          sock.close()
        } catch {
          // ignore
        }
        rejectWs(new Error('codex ws connect timeout'))
      }, 3000)

      sock.addEventListener('open', () => {
        clearTimeout(timer)
        resolveWs(sock)
      })
      sock.addEventListener('error', () => {
        clearTimeout(timer)
        rejectWs(new Error('codex ws connect error'))
      })
    })
  }

  private bindWebSocketEvents(sock: WebSocket): void {
    sock.addEventListener('message', (ev) => {
      this.lastActivity = Date.now()
      const text = typeof ev.data === 'string' ? ev.data : String(ev.data ?? '')
      for (const rawLine of text.split(/\r?\n/)) {
        const line = rawLine.trim()
        if (line) this.handleLine(line)
      }
    })
    sock.addEventListener('close', () => {
      if (this.ws === sock) {
        this.onTransportDropped('codex ws closed')
      }
    })
    sock.addEventListener('error', () => {
      if (this.ws === sock) {
        this.onTransportDropped('codex ws error')
      }
    })
  }

  private async tryAttachWarmWsDaemon(): Promise<boolean> {
    const candidates: Array<{ wsUrl: string; httpBase: string; token: string }> = []
    if (this.wsEndpoint) {
      candidates.push(this.wsEndpoint)
    }
    const stateFile = this.daemonStatePath()
    if (existsSync(stateFile)) {
      try {
        const parsed = JSON.parse(readFileSync(stateFile, 'utf8')) as Record<string, unknown>
        const wsUrl = typeof parsed.wsUrl === 'string' ? parsed.wsUrl.trim() : ''
        const httpBase = typeof parsed.httpBase === 'string' ? parsed.httpBase.trim() : ''
        const token = typeof parsed.token === 'string' ? parsed.token.trim() : ''
        if (/^ws:\/\/127\.0\.0\.1:\d+$/.test(wsUrl) && /^http:\/\/127\.0\.0\.1:\d+$/.test(httpBase) && token.length >= 16) {
          candidates.push({ wsUrl, httpBase, token })
        }
      } catch {
        // ignore stale state file
      }
    }

    for (const cand of candidates) {
      try {
        const health = await fetch(`${cand.httpBase}/healthz`, { signal: AbortSignal.timeout(900) })
        if (!health.ok) continue
        const sock = await this.openWebSocketClient(cand.wsUrl, cand.token)
        this.ws = sock
        this.wsEndpoint = cand
        this.transportMode = 'ws'
        this.initialized = false
        this.initPromise = null
        this.lastActivity = Date.now()
        this.bindWebSocketEvents(sock)
        this.ensureIdleReaper()
        return true
      } catch {
        // try next candidate
      }
    }
    return false
  }

  private async trySpawnWsDaemon(cli: ResolvedCli): Promise<boolean> {
    const token = randomBytes(24).toString('base64url')
    const tokenFile = this.daemonTokenPath()
    try {
      atomicWriteSync(tokenFile, `${token}\n`, 0o600)
    } catch {
      return false
    }

    const child = spawnCli(
      cli,
      [
        '--enable',
        'codex_hooks',
        'app-server',
        '--listen',
        'ws://127.0.0.1:0',
        '--ws-auth',
        'capability-token',
        '--ws-token-file',
        tokenFile,
      ],
      { cwd: homedir() },
    )

    const wsUrl = await new Promise<string | null>((resolveUrl) => {
      let settled = false
      let buf = ''
      const finish = (url: string | null): void => {
        if (settled) return
        settled = true
        clearTimeout(timer)
        resolveUrl(url)
      }
      const onChunk = (chunk: Buffer): void => {
        buf += chunk.toString('utf8')
        const m = /ws:\/\/127\.0\.0\.1:(\d+)/i.exec(buf)
        if (m) finish(`ws://127.0.0.1:${m[1]}`)
      }
      const timer = setTimeout(() => finish(null), 5000)
      child.stdout?.on('data', onChunk)
      child.stderr?.on('data', onChunk)
      child.on('error', () => finish(null))
      child.on('exit', () => finish(null))
    })

    if (!wsUrl) {
      killProcessTree(child)
      return false
    }

    const httpBase = wsUrl.replace(/^ws:/i, 'http:')
    try {
      const sock = await this.openWebSocketClient(wsUrl, token)
      this.child = child
      this.ws = sock
      this.wsEndpoint = { wsUrl, httpBase, token }
      this.transportMode = 'ws'
      this.initialized = false
      this.initPromise = null
      this.lastActivity = Date.now()
      this.bindWebSocketEvents(sock)
      this.ensureIdleReaper()

      child.on('exit', (code, signal) => {
        if (this.child === child) {
          this.child = null
          this.wsEndpoint = null
          try {
            rmSync(this.daemonStatePath(), { force: true })
          } catch {
            // ignore
          }
          this.onTransportDropped(`codex ws daemon exited (code=${String(code)}, signal=${String(signal)})`)
        }
      })

      try {
        atomicWriteSync(
          this.daemonStatePath(),
          `${JSON.stringify({ wsUrl, httpBase, token, pid: child.pid ?? 0, updatedAt: Date.now() }, null, 2)}\n`,
          0o600,
        )
      } catch {
        // best effort
      }
      return true
    } catch {
      killProcessTree(child)
      return false
    }
  }

  private startStdioFallback(cli: ResolvedCli): void {
    this.stdoutBuf = ''
    this.initialized = false
    this.initPromise = null
    const child = spawnCli(cli, ['--enable', 'codex_hooks', 'app-server'], { cwd: homedir() })
    this.child = child
    this.ws = null
    this.transportMode = 'stdio'
    this.lastActivity = Date.now()

    child.stdout?.on('data', (chunk: Buffer) => {
      this.lastActivity = Date.now()
      this.stdoutBuf += chunk.toString('utf8')
      let nl: number
      while ((nl = this.stdoutBuf.indexOf('\n')) >= 0) {
        const line = this.stdoutBuf.slice(0, nl).trim()
        this.stdoutBuf = this.stdoutBuf.slice(nl + 1)
        if (!line) continue
        this.handleLine(line)
      }
    })

    child.stderr?.on('data', () => {
      // ignore stderr logs
    })

    child.on('exit', (code, signal) => {
      if (this.child === child) {
        this.onTransportDropped(`codex app-server exited (code=${String(code)}, signal=${String(signal)})`)
      }
    })

    child.on('error', (err) => {
      if (this.child === child) {
        this.onTransportDropped(err.message)
      }
    })

    this.ensureIdleReaper()
  }

  private async ensureConnected(): Promise<void> {
    if (this.isTransportOpen()) return
    if (this.connectPromise) {
      await this.connectPromise
      return
    }
    const cli = this.ensureCli()
    if (!cli) throw new Error('本机未检测到 codex 命令')

    const p = (async (): Promise<void> => {
      if (await this.tryAttachWarmWsDaemon()) return
      if (await this.trySpawnWsDaemon(cli)) return
      this.startStdioFallback(cli)
    })()

    this.connectPromise = p
    try {
      await p
    } finally {
      if (this.connectPromise === p) {
        this.connectPromise = null
      }
    }
  }

  private stopProcess(): void {
    this.failAllPending('codex app-server stopped')
    if (this.ws) {
      const sock = this.ws
      this.ws = null
      try {
        sock.close()
      } catch {
        // ignore
      }
    }
    if (this.child) {
      killProcessTree(this.child)
      this.child = null
      try {
        rmSync(this.daemonStatePath(), { force: true })
      } catch {
        // ignore
      }
    }
    this.wsEndpoint = null
    this.transportMode = 'none'
    this.initialized = false
    this.initPromise = null
  }

  private failAllPending(reason: string): void {
    for (const [, p] of this.pending) {
      clearTimeout(p.timer)
      p.reject(new Error(reason))
    }
    this.pending.clear()
  }

  private writeFrame(frame: Record<string, unknown>): void {
    this.lastActivity = Date.now()
    if (this.transportMode === 'ws' && this.ws && this.ws.readyState === WebSocket.OPEN) {
      this.ws.send(JSON.stringify(frame))
      return
    }
    if (this.transportMode === 'stdio' && this.child?.stdin && !this.child.stdin.destroyed) {
      this.child.stdin.write(JSON.stringify(frame) + '\n')
      return
    }
    throw new Error('codex app-server 传输通道尚未就绪')
  }

  private async ensureInitialized(): Promise<void> {
    await this.ensureConnected()
    if (this.initialized && this.isTransportOpen()) return
    if (this.initPromise) return this.initPromise
    this.initPromise = this.rawRequest(
      'initialize',
      { clientInfo: { name: 'dsh-mobile', version: '3.2.13' } },
      15_000,
    )
      .then(() => {
        this.initialized = true
      })
      .catch((err) => {
        this.initPromise = null
        throw err
      })
    return this.initPromise
  }

  private async rawRequest(method: string, params: Record<string, unknown>, timeoutMs = 25_000): Promise<unknown> {
    await this.ensureConnected()
    const id = this.nextId++
    return await new Promise<unknown>((resolveReq, rejectReq) => {
      const timer = setTimeout(() => {
        this.pending.delete(id)
        rejectReq(new Error(`codex RPC timeout: ${method}`))
      }, timeoutMs)
      this.pending.set(id, { resolve: resolveReq, reject: rejectReq, timer })
      try {
        this.writeFrame({ jsonrpc: '2.0', id, method, params })
      } catch (err) {
        clearTimeout(timer)
        this.pending.delete(id)
        rejectReq(err instanceof Error ? err : new Error(String(err)))
      }
    })
  }

  private async request(method: string, params: Record<string, unknown>, timeoutMs = 25_000): Promise<unknown> {
    await this.ensureInitialized()
    return await this.rawRequest(method, params, timeoutMs)
  }

  private handleLine(line: string): void {
    let msg: Record<string, unknown>
    try {
      const parsed = JSON.parse(line)
      if (!parsed || typeof parsed !== 'object') return
      msg = parsed as Record<string, unknown>
    } catch {
      return
    }

    // 1. Response
    if (msg.id !== undefined && msg.method === undefined) {
      const id = Number(msg.id)
      const p = this.pending.get(id)
      if (!p) return
      this.pending.delete(id)
      clearTimeout(p.timer)
      if (msg.error !== undefined && msg.error !== null) {
        const errObj = msg.error as Record<string, unknown>
        p.reject(new Error(typeof errObj.message === 'string' ? errObj.message : JSON.stringify(errObj)))
      } else {
        p.resolve(msg.result)
      }
      return
    }

    // 2. Server -> Client bidirectional approval request
    if (msg.id !== undefined && typeof msg.method === 'string') {
      const rpcId = msg.id as number | string
      const params = (msg.params && typeof msg.params === 'object' ? msg.params : {}) as Record<string, unknown>
      const threadId = typeof params.threadId === 'string' ? params.threadId : ''
      if (
        msg.method === 'item/commandExecution/requestApproval' ||
        msg.method === 'item/fileChange/requestApproval' ||
        msg.method.endsWith('/requestApproval')
      ) {
        if (!threadId) {
          this.replyApproval(rpcId, 'decline')
          return
        }
        const s = this.getOrCreateRuntime(threadId)
        const askId = `cx-ask-${randomUUID().slice(0, 8)}`
        const isCmd = msg.method.includes('commandExecution')
        const detail =
          typeof params.command === 'string'
            ? params.command
            : typeof params.reason === 'string'
              ? params.reason
              : JSON.stringify(params).slice(0, 260)
        const options: BackendAskOption[] = [
          { label: '允许本次', description: '仅允许这一次操作', value: 'accept' },
          { label: '本会话始终允许', description: '当前会话内同类操作自动放行', value: 'acceptForSession' },
          { label: '拒绝', description: '拒绝此操作', value: 'decline' },
        ]
        const ask: BackendPendingAsk = {
          askId,
          sessionId: formatSessionId('codex', threadId),
          createdAt: Date.now(),
          questions: [
            {
              header: isCmd ? 'Codex 命令审批' : 'Codex 文件修改审批',
              question: detail,
              multiSelect: false,
              options,
            },
          ],
        }
        s.pendingAsk = { ask, rpcId, method: msg.method }
        this.emit(threadId, { type: 'ask', asking: true, ask })
        this.emitNotify(threadId, 'asking')
        return
      }
      try {
        this.writeFrame({
          jsonrpc: '2.0',
          id: rpcId,
          error: { code: -32601, message: `Unsupported method: ${msg.method}` },
        })
      } catch {
        // ignore
      }
      return
    }

    // 3. Notifications
    if (typeof msg.method !== 'string') return
    const params = (msg.params && typeof msg.params === 'object' ? msg.params : {}) as Record<string, unknown>
    const threadId =
      typeof params.threadId === 'string'
        ? params.threadId
        : params.thread && typeof (params.thread as Record<string, unknown>).id === 'string'
          ? String((params.thread as Record<string, unknown>).id)
          : ''
    if (!threadId) return
    const s = this.getOrCreateRuntime(threadId)

    const ensureLiveAssistant = (): ChatMessage => {
      if (!s.liveAssistant) {
        s.liveAssistant = {
          seq: 0,
          role: 'assistant',
          text: '',
          thinking: '',
          tools: [],
          time: Date.now(),
        }
      }
      return s.liveAssistant
    }

    if (msg.method === 'turn/started') {
      const turn = params.turn as Record<string, unknown> | undefined
      if (shouldResetTasksOnNewUserTurn(s.tasks)) {
        s.tasks = []
        this.emit(threadId, { type: 'tasks', tasks: [], running: true })
      }
      s.running = true
      s.activeTurnId = typeof turn?.id === 'string' ? turn.id : (typeof params.turnId === 'string' ? params.turnId : '')
      s.liveAssistant = null
      s.updatedAt = Date.now()
      this.emit(threadId, { type: 'status', running: true })
      return
    }

    if (msg.method === 'item/agentMessage/delta') {
      const delta = typeof params.delta === 'string' ? params.delta : ''
      if (delta) {
        s.updatedAt = Date.now()
        ensureLiveAssistant().text += delta
        this.emit(threadId, { type: 'delta', text: delta, running: true })
      }
      return
    }

    if (msg.method === 'item/reasoning/summaryTextDelta' || msg.method === 'item/reasoning/textDelta') {
      const delta = typeof params.delta === 'string' ? params.delta : ''
      if (delta) {
        s.updatedAt = Date.now()
        const live = ensureLiveAssistant()
        live.thinking = (live.thinking ?? '') + delta
        this.emit(threadId, { type: 'thinking', thinking: delta, running: true })
      }
      return
    }

    if (msg.method === 'thread/tokenUsage/updated') {
      const tu = (params.tokenUsage && typeof params.tokenUsage === 'object'
        ? params.tokenUsage
        : params) as Record<string, unknown>
      const last = (tu.last && typeof tu.last === 'object' ? tu.last : null) as Record<string, unknown> | null
      const total = (tu.total && typeof tu.total === 'object' ? tu.total : null) as Record<string, unknown> | null
      const cw = Number(tu.modelContextWindow ?? params.modelContextWindow ?? 0) || 0
      if (cw > 0) s.contextWindow = cw
      const lastIn = Number(last?.inputTokens ?? last?.input_tokens ?? 0) || 0
      if (lastIn > 0) s.lastPromptTokens = lastIn
      if (total) {
        const totIn = Number(total.inputTokens ?? total.input_tokens ?? 0) || 0
        const cached = Number(total.cachedInputTokens ?? total.cached_input_tokens ?? 0) || 0
        const outTok = Number(total.outputTokens ?? total.output_tokens ?? 0) || 0
        s.liveStats = {
          turns: 0,
          steps: 0,
          toolCalls: 0,
          tokens: {
            uncachedInputTokens: Math.max(0, totIn - cached),
            cacheReadTokens: cached,
            cacheWriteTokens: 0,
            outputTokens: outTok,
          },
        }
      }
      return
    }

    if (msg.method === 'turn/plan/updated' || msg.method === 'plan/updated') {
      const parsed = parseTaskStepArray(params.plan ?? params.steps ?? params.entries ?? params.items)
      s.tasks = parsed
      s.updatedAt = Date.now()
      this.emit(threadId, { type: 'tasks', tasks: cloneTaskSteps(s.tasks), running: s.running })
      return
    }

    if (msg.method === 'item/started' || msg.method === 'item/completed') {
      const item = params.item as Record<string, unknown> | undefined
      if (!item) return
      const typ = typeof item.type === 'string' ? item.type : ''
      if (typ === 'plan') {
        const structured = parseTaskStepArray(item.plan ?? item.steps ?? item.entries ?? item.items)
        const nextTasks = structured.length > 0
          ? structured
          : (typeof item.text === 'string' ? parseChecklistMarkdown(item.text) : [])
        if (nextTasks.length > 0) {
          s.tasks = nextTasks
          s.updatedAt = Date.now()
          this.emit(threadId, { type: 'tasks', tasks: cloneTaskSteps(s.tasks), running: s.running })
        }
        return
      }
      if (typ === 'commandExecution' || typ === 'fileChange' || typ === 'mcpToolCall' || typ === 'toolCall') {
        const done = msg.method === 'item/completed'
        const statusRaw = typeof item.status === 'string' ? item.status : ''
        const toolStatus: 'running' | 'done' | 'error' = !done
          ? 'running'
          : statusRaw === 'failed' || statusRaw === 'declined'
            ? 'error'
            : 'done'
        const toolName =
          typ === 'commandExecution'
            ? 'command'
            : typeof item.tool === 'string'
              ? item.tool
              : typeof item.name === 'string'
                ? item.name
                : typ
        const toolInput =
          typeof item.command === 'string'
            ? item.command.slice(0, 400)
            : item.arguments !== undefined
              ? JSON.stringify(item.arguments).slice(0, 400)
              : ''
        const toolOutput =
          typeof item.aggregatedOutput === 'string'
            ? item.aggregatedOutput.slice(0, 1200)
            : typeof item.output === 'string'
              ? item.output.slice(0, 1200)
              : ''
        const live = ensureLiveAssistant()
        if (!live.tools) live.tools = []
        const tid = typeof item.id === 'string' ? item.id : `cx-live-${live.tools.length}`
        const stMapped: ToolTrace['status'] = toolStatus === 'error' ? 'err' : toolStatus === 'done' ? 'ok' : 'run'
        const summary = (toolInput || toolOutput || toolName).slice(0, 200)
        const existing = live.tools.find((t) => t.id === tid)
        if (existing) {
          existing.name = toolName
          if (summary) existing.summary = summary
          existing.status = stMapped
        } else {
          live.tools.push({ id: tid, name: toolName, summary, status: stMapped })
        }
        const taskMut = applyTaskToolCall(s.tasks, toolName, item.arguments)
        if (taskMut.changed) {
          s.tasks = taskMut.tasks
          this.emit(threadId, { type: 'tasks', tasks: cloneTaskSteps(s.tasks), running: true })
        }
        this.emit(threadId, {
          type: 'tool',
          toolId: tid,
          toolName,
          toolInput,
          toolOutput,
          toolStatus,
          running: true,
        })
      }
      return
    }

    if (msg.method === 'turn/completed') {
      s.running = false
      s.activeTurnId = ''
      s.liveAssistant = null
      s.updatedAt = Date.now()
      const turn = params.turn as Record<string, unknown> | undefined
      const errObj = turn?.error as Record<string, unknown> | undefined
      const hasErr = Boolean(errObj && typeof errObj.message === 'string' && errObj.message.trim() !== '')
      if (!hasErr && s.tasks.length > 0) {
        const settled = settleTasksOnTurnEnd(s.tasks, true)
        s.tasks = settled
        this.emit(threadId, { type: 'tasks', tasks: cloneTaskSteps(s.tasks), running: false })
      }
      if (hasErr) {
        this.emit(threadId, { type: 'error', error: String(errObj!.message), running: false })
      }
      this.emit(threadId, { type: 'done', running: false })
      this.emitNotify(threadId, 'done', hasErr ? 'error' : 'completed')
      return
    }

    if (msg.method === 'thread/name/updated') {
      const name = typeof params.name === 'string' ? params.name.trim() : ''
      if (name) {
        s.title = name
        patchExternalSessionMeta('codex', threadId, { title: name })
      }
      return
    }

    if (msg.method === 'thread/archived') {
      patchExternalSessionMeta('codex', threadId, { archived: true })
      return
    }

    if (msg.method === 'thread/unarchived') {
      patchExternalSessionMeta('codex', threadId, { archived: false })
      return
    }

    if (msg.method === 'thread/deleted') {
      this.runtime.delete(threadId)
      clearExternalSessionMeta('codex', threadId)
      return
    }

    if (msg.method === 'error') {
      const errMsg =
        typeof params.message === 'string'
          ? params.message
          : params.error && typeof (params.error as Record<string, unknown>).message === 'string'
            ? String((params.error as Record<string, unknown>).message)
            : 'Codex 运行出错'
      this.emit(threadId, { type: 'error', error: errMsg, running: s.running })
    }
  }

  private replyApproval(rpcId: number | string, decision: string): void {
    try {
      this.writeFrame({
        jsonrpc: '2.0',
        id: rpcId,
        result: { decision },
      })
    } catch {
      // ignore
    }
  }

  async probe(force = false): Promise<BackendProbeResult> {
    const cli = this.ensureCli(force)
    if (!cli) {
      return { installed: false, version: '', binaryPath: '', error: '未检测到 codex 命令' }
    }
    const version = await probeCliVersion(cli, force)
    return { installed: true, version: version || 'installed', binaryPath: cli.displayPath }
  }

  private mapThreadListItems(data: unknown[], forcedArchived: boolean): BackendSessionRow[] {
    const rows: BackendSessionRow[] = []
    for (const item of data) {
      if (!item || typeof item !== 'object') continue
      const o = item as Record<string, unknown>
      const rawId = typeof o.id === 'string' ? o.id : ''
      if (!rawId) continue
      const meta = getExternalSessionMeta('codex', rawId)
      if (meta.deleted) continue

      const rt = this.getOrCreateRuntime(rawId)
      const nameStr = typeof o.name === 'string' && o.name.trim() !== '' ? o.name.trim() : ''
      const preview = typeof o.preview === 'string' ? o.preview.trim() : ''
      const title = meta.title || nameStr || preview.slice(0, 48) || 'Codex 会话'
      const cwd = typeof o.cwd === 'string' && o.cwd.trim() !== '' ? o.cwd : homedir()
      const updatedAt = tsMs(o.updatedAt ?? o.createdAt)
      const model = typeof o.model === 'string' ? o.model : ''
      const provider = typeof o.modelProvider === 'string' ? o.modelProvider : 'codex'
      const stObj = o.status as Record<string, unknown> | undefined
      const running = this.isRunning(rawId) || stObj?.type === 'active'
      rt.cwd = cwd
      rt.title = title
      if (model) rt.model = model
      if (updatedAt > 0 && (rt.updatedAt === 0 || updatedAt > rt.updatedAt)) {
        rt.updatedAt = updatedAt
      }
      const effectiveUpdatedAt = rt.updatedAt > 0 ? rt.updatedAt : Date.now()
      const archived = meta.archived !== undefined ? meta.archived : forcedArchived
      rows.push({
        id: formatSessionId('codex', rawId),
        rawId,
        backend: 'codex',
        title,
        cwd,
        updatedAt: effectiveUpdatedAt,
        running,
        asking: this.getAsk(rawId).pending !== null,
        archived,
        pinned: meta.pinned === true,
        preview: preview.slice(0, 120),
        model: model ? { provider, model, reasoningEffort: typeof o.reasoningEffort === 'string' ? o.reasoningEffort : '' } : null,
      })
    }
    return rows
  }

  async listSessions(limit = 40, opts?: { includeArchived?: boolean }): Promise<BackendSessionRow[]> {
    const includeArchived = opts?.includeArchived === true
    const res = (await this.request('thread/list', { limit, archived: false }, 15_000)) as Record<string, unknown> | null
    const activeData = res && Array.isArray(res.data) ? res.data : []
    const allMapped = this.mapThreadListItems(activeData, false)

    if (includeArchived) {
      try {
        const archRes = (await this.request(
          'thread/list',
          { limit: Math.min(limit, 30), archived: true },
          15_000,
        )) as Record<string, unknown> | null
        const archData = archRes && Array.isArray(archRes.data) ? archRes.data : []
        const seen = new Set(allMapped.map((r) => r.rawId))
        for (const r of this.mapThreadListItems(archData, true)) {
          if (!seen.has(r.rawId)) allMapped.push(r)
        }
      } catch {
        // ignore if archived filter unsupported
      }
    }

    const activeRows = allMapped.filter((r) => !r.archived).sort((a, b) => b.updatedAt - a.updatedAt)
    if (!includeArchived) {
      return activeRows.slice(0, limit)
    }
    const archivedRows = allMapped.filter((r) => r.archived === true).sort((a, b) => b.updatedAt - a.updatedAt)
    return [...activeRows.slice(0, limit), ...archivedRows.slice(0, Math.min(limit, 30))]
  }

  async getMessages(
    rawId: string,
    opts?: { limit?: number; offset?: number; compact?: boolean },
  ): Promise<BackendMessagesResult> {
    const rt = this.getOrCreateRuntime(rawId)
    const res = (await this.request(
      'thread/read',
      { threadId: rawId, includeTurns: true },
      20_000,
    )) as Record<string, unknown> | null
    const thread = (res?.thread && typeof res.thread === 'object' ? res.thread : {}) as Record<string, unknown>
    if (typeof thread.cwd === 'string' && thread.cwd) rt.cwd = thread.cwd
    if (typeof thread.model === 'string' && thread.model) rt.model = thread.model
    const updatedAt = tsMs(thread.updatedAt ?? thread.createdAt) || Date.now()
    const mapped = mapTurnsToMessages(thread.turns, updatedAt)
    const all = mapped.messages
    if (!rt.running && mapped.tasks.length > 0) {
      rt.tasks = mapped.tasks
    }
    const tasks = rt.running && rt.tasks.length > 0
      ? cloneTaskSteps(rt.tasks)
      : (mapped.tasks.length > 0 ? mapped.tasks : cloneTaskSteps(rt.tasks))
    // 公网 E2EE 轮询场景下同步拼入运行中增量（正文/思考/工具），避免流式过程空白
    if (rt.running && rt.liveAssistant) {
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
    const lim = opts?.limit && opts.limit > 0 ? opts.limit : all.length
    const start = Math.max(0, all.length - lim)
    this.refreshRolloutUsage(rt)
    const promptTokens = Math.max(rt.lastPromptTokens, rt.rolloutPromptTokens)
    const explicitWin = rt.contextWindow || rt.rolloutWindow
    const context = buildContextUsage(promptTokens, rt.model || 'codex', mapped.buckets, explicitWin)
    const baseTok = rt.liveStats?.tokens ?? rt.rolloutStats?.tokens ?? {
      uncachedInputTokens: 0,
      outputTokens: 0,
      cacheReadTokens: 0,
      cacheWriteTokens: 0,
    }
    const stats: SessionStats = {
      turns: mapped.turnsCount,
      steps: Math.max(mapped.stepsCount, mapped.turnsCount),
      toolCalls: mapped.toolCallsCount,
      tokens: { ...baseTok },
    }
    return {
      messages: all.slice(start),
      total: all.length,
      hasMore: start > 0,
      model: rt.model || undefined,
      cwd: rt.cwd,
      running: rt.running,
      asking: rt.pendingAsk !== null,
      tasks,
      context,
      stats,
    }
  }

  async createSession(cwd: string, opts?: { title?: string; model?: string }): Promise<BackendSessionRow> {
    const safeCwd = validateWorkingDir(cwd, true)
    const params: Record<string, unknown> = { cwd: safeCwd }
    if (opts?.model && opts.model.trim() !== '') {
      params.model = opts.model.trim()
    }
    const res = (await this.request('thread/start', params, 20_000)) as Record<string, unknown> | null
    const thread = (res?.thread && typeof res.thread === 'object' ? res.thread : res) as Record<string, unknown>
    const rawId = typeof thread?.id === 'string' ? thread.id : ''
    if (!rawId) throw new Error('Codex thread/start 未返回线程 ID')
    const rt = this.getOrCreateRuntime(rawId)
    rt.cwd = safeCwd
    rt.loaded = true
    rt.title = opts?.title?.trim() || 'Codex 新会话'
    rt.model = typeof thread.model === 'string' ? thread.model : (opts?.model ?? '')
    rt.updatedAt = Date.now()
    return {
      id: formatSessionId('codex', rawId),
      rawId,
      backend: 'codex',
      title: rt.title,
      cwd: rt.cwd,
      updatedAt: rt.updatedAt,
      running: false,
      asking: false,
      model: rt.model ? { provider: 'codex', model: rt.model, reasoningEffort: '' } : null,
    }
  }

  async sendMessage(
    rawId: string,
    text: string,
    opts?: { images?: BackendImageInput[]; model?: string; cwd?: string },
  ): Promise<{ ok: boolean; runId?: string; status?: string }> {
    const rt = this.getOrCreateRuntime(rawId)
    if (opts?.cwd) rt.cwd = opts.cwd
    if (rt.running) {
      throw new Error('Codex 当前会话正在运行，请等待完成或先中断')
    }

    if (!rt.loaded) {
      try {
        await this.request('thread/resume', { threadId: rawId }, 20_000)
        rt.loaded = true
      } catch {
        // 已加载或新创建的 thread 可能无需 resume
        rt.loaded = true
      }
    }

    const input: Array<Record<string, unknown>> = []
    if (text.trim() !== '') {
      input.push({ type: 'text', text })
    }
    if (opts?.images && opts.images.length > 0) {
      for (const img of opts.images) {
        const url = img.data.startsWith('data:') ? img.data : `data:${img.mime || 'image/jpeg'};base64,${img.data}`
        input.push({ type: 'image', url })
      }
    }
    if (input.length === 0) {
      throw new Error('消息内容不能为空')
    }

    const params: Record<string, unknown> = { threadId: rawId, input }
    const wantModel = opts?.model?.trim() || rt.model
    if (wantModel) {
      params.model = wantModel
    }

    rt.running = true
    rt.liveAssistant = null
    rt.updatedAt = Date.now()
    if (rt.title === 'Codex 新会话' || rt.title === 'Codex 会话') {
      rt.title = text.trim().slice(0, 36) || rt.title
    }
    this.emit(rawId, { type: 'status', running: true })

    try {
      const res = (await this.request('turn/start', params, 30_000)) as Record<string, unknown> | null
      const turn = (res?.turn && typeof res.turn === 'object' ? res.turn : {}) as Record<string, unknown>
      if (typeof turn.id === 'string') {
        rt.activeTurnId = turn.id
      }
      return { ok: true, runId: rt.activeTurnId || `cx-${Date.now()}`, status: 'started' }
    } catch (err) {
      rt.running = false
      rt.activeTurnId = ''
      rt.liveAssistant = null
      const msg = err instanceof Error ? err.message : String(err)
      this.emit(rawId, { type: 'error', error: msg, running: false })
      this.emit(rawId, { type: 'done', running: false })
      throw err
    }
  }

  async abort(rawId: string): Promise<boolean> {
    this.bridgeBus?.cancelPendingApproval('codex', rawId)
    const rt = this.runtime.get(rawId)
    if (rt?.pendingAsk) {
      this.replyApproval(rt.pendingAsk.rpcId, 'cancel')
      rt.pendingAsk = null
      this.emit(rawId, { type: 'ask', asking: false, ask: null })
    }
    try {
      const params: Record<string, unknown> = { threadId: rawId }
      if (rt?.activeTurnId) params.turnId = rt.activeTurnId
      await this.request('turn/interrupt', params, 8_000)
    } catch {
      // ignore if turn already finished
    }
    if (rt) {
      rt.running = false
      rt.activeTurnId = ''
      rt.liveAssistant = null
      this.emit(rawId, { type: 'done', running: false })
      this.emitNotify(rawId, 'done', 'interrupted')
    }
    return true
  }

  async renameSession(rawId: string, title: string): Promise<boolean> {
    const clean = title.trim()
    if (!clean) return false
    try {
      await this.request('thread/name/set', { threadId: rawId, name: clean }, 10_000)
    } catch {
      // fallback to local metadata when older CLI lacks thread/name/set
    }
    patchExternalSessionMeta('codex', rawId, { title: clean })
    const rt = this.runtime.get(rawId)
    if (rt) rt.title = clean
    return true
  }

  async archiveSession(rawId: string, archived: boolean): Promise<boolean> {
    try {
      await this.request(archived ? 'thread/archive' : 'thread/unarchive', { threadId: rawId }, 10_000)
    } catch {
      // fallback to local metadata
    }
    patchExternalSessionMeta('codex', rawId, { archived })
    return true
  }

  async pinSession(rawId: string, pinned: boolean): Promise<boolean> {
    patchExternalSessionMeta('codex', rawId, { pinned })
    return true
  }

  async deleteSession(rawId: string): Promise<boolean> {
    await this.abort(rawId).catch(() => false)
    let rpcDeleted = false
    try {
      await this.request('thread/delete', { threadId: rawId }, 12_000)
      rpcDeleted = true
    } catch {
      // fallback to local rollout file delete + tombstone
      const rollout = findCodexRolloutFile(rawId)
      if (rollout && existsSync(rollout)) {
        try {
          rmSync(rollout, { force: true })
          rpcDeleted = true
        } catch {
          // keep tombstone below
        }
      }
    }
    this.runtime.delete(rawId)
    clearExternalSessionMeta('codex', rawId)
    if (!rpcDeleted) {
      patchExternalSessionMeta('codex', rawId, { deleted: true })
    }
    return true
  }

  async forkSession(rawId: string): Promise<string> {
    const res = (await this.request(
      'thread/fork',
      { threadId: rawId, excludeTurns: true },
      15_000,
    )) as Record<string, unknown> | null
    const thread = (res?.thread && typeof res.thread === 'object' ? res.thread : res) as Record<string, unknown>
    const childId = typeof thread?.id === 'string' ? thread.id.trim() : ''
    if (!childId) return ''
    const rt = this.getOrCreateRuntime(childId)
    rt.cwd = typeof thread.cwd === 'string' && thread.cwd ? thread.cwd : (this.runtime.get(rawId)?.cwd ?? homedir())
    rt.title = typeof thread.name === 'string' && thread.name
      ? thread.name
      : `${this.runtime.get(rawId)?.title || 'Codex 会话'} (分支)`
    rt.updatedAt = Date.now()
    rt.loaded = true
    return formatSessionId('codex', childId)
  }

  async compactSession(rawId: string): Promise<boolean> {
    try {
      await this.request('thread/compact/start', { threadId: rawId }, 20_000)
      return true
    } catch {
      return false
    }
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
    const rpcAsk = this.runtime.get(rawId)?.pendingAsk?.ask ?? null
    if (rpcAsk) return { pending: rpcAsk }
    return { pending: this.bridgeBus?.getPendingApproval('codex', rawId) ?? null }
  }

  async answerAsk(rawId: string, askId: string, answers: Record<string, string>): Promise<boolean> {
    if (this.bridgeBus?.answerPendingApproval('codex', rawId, askId, answers)) {
      return true
    }
    const rt = this.runtime.get(rawId)
    if (!rt?.pendingAsk) return false
    if (askId && rt.pendingAsk.ask.askId !== askId) return false
    const pending = rt.pendingAsk
    rt.pendingAsk = null
    const chosen = Object.values(answers)[0] ?? ''
    const q = pending.ask.questions[0]
    const matched = q?.options.find((o) => o.label === chosen || o.value === chosen)
    const decision = matched?.value || 'decline'
    this.replyApproval(pending.rpcId, decision)
    this.emit(rawId, { type: 'ask', asking: false, ask: null })
    return true
  }

  async listModels(): Promise<BackendModelOption[]> {
    if (this.modelsCache && Date.now() - this.modelsCache.at < 5 * 60 * 1000) {
      return this.modelsCache.items
    }
    try {
      const res = (await this.request('model/list', {}, 12_000)) as Record<string, unknown> | null
      const data = res && Array.isArray(res.data) ? res.data : []
      const items: BackendModelOption[] = []
      for (const item of data) {
        if (!item || typeof item !== 'object') continue
        const o = item as Record<string, unknown>
        if (o.hidden === true) continue
        const id = typeof o.model === 'string' ? o.model : typeof o.id === 'string' ? o.id : ''
        if (!id) continue
        items.push({
          id,
          name: typeof o.displayName === 'string' && o.displayName ? o.displayName : id,
          provider: 'codex',
          description: typeof o.description === 'string' ? o.description : undefined,
        })
      }
      this.modelsCache = { at: Date.now(), items }
      return items
    } catch {
      return this.modelsCache?.items ?? []
    }
  }

  async setModel(rawId: string, model: string): Promise<boolean> {
    const rt = this.getOrCreateRuntime(rawId)
    rt.model = model.trim()
    return true
  }

  isRunning(rawId: string): boolean {
    if (this.runtime.get(rawId)?.running === true) return true
    return this.bridgeBus?.isSessionRunningViaBridge('codex', rawId) === true
  }

  dispose(): void {
    if (this.idleTimer) {
      clearInterval(this.idleTimer)
      this.idleTimer = null
    }
    this.stopProcess()
    this.runtime.clear()
    this.listeners.clear()
  }
}
