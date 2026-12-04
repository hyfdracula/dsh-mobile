/**
 * ZCode（智谱 AI 原生智能体开发环境）专属后端驱动：
 * - 主控通道：常驻 `node <zcode>/resources/glm/zcode.cjs app-server --surface desktop`（ZCode Protocol NDJSON RPC）；
 *   通过 `workspace/updateProviderRegistry` 注入 `~/.zcode/v2/config.json` 模型提供商目录，原生支持：
 *   - 实时流式文本与思考链（`model.streaming` / `part.delta`）、工具轨迹（`tool.updated`）、任务步骤（`todos`）
 *   - 模型切换（`session/setModel`）、思考强度切换（`session/setThoughtLevel`）、模式切换（`session/setMode`：plan/build/yolo）
 *   - 双向权限审批（`interaction/requestPermission`）与多题提问交互（`interaction/requestUserInput`）
 *   - 会话分支（`session/fork`）、上下文压缩（`session/compact`）与即时中断（`session/stop`）
 * - 持久化与零冷启直读：只读 `~/.zcode/cli/db/db.sqlite` 与 `~/.zcode/v2/tasks-index.sqlite`（`zcode-store.ts`），
 *   毫秒级拉取全部历史会话、置顶/归档态与精确 `model_usage` 上下文/Token 明细；
 * - 桌面窗口协同：挂载本地 `BridgeBus`，配合 `zcode-bridge-hook.mjs` 实现桌面端运行态与高危工具审批同步。
 */
import type { ChildProcess } from 'node:child_process'
import { existsSync } from 'node:fs'
import { homedir } from 'node:os'
import { join, resolve } from 'node:path'
import type { BridgeBus, BridgeHookEvent } from '../bridge/bridge-bus.ts'
import { registerModelContextWindow } from '../context-usage.ts'
import { saveMobileFiles } from '../outbox.ts'
import { getExternalSessionMeta, patchExternalSessionMeta } from '../state.ts'
import {
  applyTaskToolCall,
  cloneTaskSteps,
  parseTaskStepArray,
  settleTasksOnTurnEnd,
  shouldResetTasksOnNewUserTurn,
  type TaskStep,
} from '../task-steps.ts'
import type { ChatMessage, ToolTrace } from '../transcript.ts'
import { killProcessTree, spawnCli } from './process-util.ts'
import {
  formatSessionId,
  type AgentBackend,
  type BackendAskOption,
  type BackendAskQuestion,
  type BackendAskState,
  type BackendCapabilities,
  type BackendImageInput,
  type BackendMessagesResult,
  type BackendModelEffort,
  type BackendModelOption,
  type BackendNotifyEvent,
  type BackendPendingAsk,
  type BackendProbeResult,
  type BackendSessionRow,
  type BackendStreamEvent,
} from './types.ts'
import {
  listZCodeDiskSessions,
  loadZCodeV2Providers,
  readZCodeDiskTranscript,
  resolveZCodeRuntime,
  zcodeHomeDir,
} from './zcode-store.ts'

export const ZCODE_CAPABILITIES: BackendCapabilities = {
  listExistingSessions: true,
  historyReplay: true,
  streamDelta: true,
  approval: true,
  abort: true,
  images: true,
  files: true,
  modelSwitch: true,
  reasoningEffort: true,
  planMode: true,
  goalMode: true,
  compact: true,
  fork: true,
  archivePin: true,
  webConsole: false,
  renameSession: true,
  deleteSession: true,
}

const DAEMON_IDLE_RECLAIM_MS = 15 * 60 * 1000
const RPC_TIMEOUT_MS = 35_000
const SEND_RPC_TIMEOUT_MS = 60_000
const READ_ONLY_TOOLS = new Set([
  'read',
  'read_file',
  'view_file',
  'glob',
  'grep',
  'grep_search',
  'list',
  'ls',
  'list_dir',
  'todoread',
  'todowrite',
  'tasklist',
  'taskget',
  'websearch',
  'webfetch',
  'skill',
])

interface PendingRpc {
  resolve: (value: unknown) => void
  reject: (err: Error) => void
  timer: ReturnType<typeof setTimeout>
}

interface ActivePendingInteraction {
  askId: string
  rpcId: number | string
  kind: 'permission' | 'userInput'
  ask: BackendPendingAsk
  toolName?: string
  questionIds: string[]
}

interface LiveSessionState {
  rawId: string
  cwd: string
  title: string
  attached: boolean
  running: boolean
  mode: string
  model: string
  provider: string
  reasoningEffort: string
  liveUserText: string
  liveUserTime: number
  liveText: string
  liveThinking: string
  liveTools: ToolTrace[]
  tasks: TaskStep[]
  lastTurnId: string
  lastTurnStatus: string
  lastDoneAt: number
  updatedAt: number
  pendingInteraction: ActivePendingInteraction | null
}

interface ModelCatalogEntry {
  key: string
  providerId: string
  providerLabel: string
  modelId: string
  label: string
  contextWindow: number
  supportsImages: boolean
  efforts: BackendModelEffort[]
  defaultEffort: string
}

function defaultWorkspacePath(): string {
  const def = join(zcodeHomeDir(), 'workspace', 'default')
  if (existsSync(def)) return def
  return homedir()
}

function normalizeWorkspaceObj(cwdRaw: string): { workspaceKey: string; workspacePath: string } {
  const clean = resolve((cwdRaw || '').trim() || defaultWorkspacePath())
  return { workspaceKey: clean, workspacePath: clean }
}

function formatEffortLabel(val: string): string {
  const low = val.trim().toLowerCase()
  if (low === 'low') return '低 (low)'
  if (low === 'medium' || low === 'med') return '中 (medium)'
  if (low === 'high') return '高 (high)'
  if (low === 'max' || low === 'xhigh') return '极高 (max)'
  if (low === 'enabled' || low === 'on') return '开启思考'
  if (low === 'disabled' || low === 'off' || low === 'none') return '关闭思考'
  return val
}

function summarizeInput(input: unknown): string {
  if (typeof input === 'string') return input.replace(/\s+/g, ' ').trim().slice(0, 140)
  if (!input || typeof input !== 'object') return ''
  const o = input as Record<string, unknown>
  for (const k of ['command', 'cmd', 'path', 'file_path', 'filePath', 'pattern', 'query', 'url', 'description', 'title']) {
    const v = o[k]
    if (typeof v === 'string' && v.trim()) {
      return v.replace(/\s+/g, ' ').trim().slice(0, 140)
    }
  }
  try {
    const s = JSON.stringify(o)
    return s.length > 2 ? s.slice(0, 140) : ''
  } catch {
    return ''
  }
}

export class ZCodeBackend implements AgentBackend {
  readonly id = 'zcode' as const
  readonly label = 'ZCode'
  readonly kind = 'builtin' as const
  readonly capabilities = ZCODE_CAPABILITIES

  private daemon: ChildProcess | null = null
  private daemonBuf = ''
  private nextRpcId = 1
  private readonly pendingRpcs = new Map<number, PendingRpc>()
  private readonly syncedWorkspaces = new Map<string, string>()
  private readonly sessions = new Map<string, LiveSessionState>()
  private readonly listeners = new Map<string, Set<(ev: BackendStreamEvent) => void>>()
  private readonly modelCatalog = new Map<string, ModelCatalogEntry>()
  private defaultModelRef: { providerId: string; modelId: string } | null = null
  private defaultThoughtLevel = ''
  private lastActivityAt = Date.now()
  private idleTimer: ReturnType<typeof setInterval> | null = null
  private notifyFn: ((ev: BackendNotifyEvent) => void) | null = null
  private bridgeBus: BridgeBus | null = null

  constructor() {
    this.idleTimer = setInterval(() => {
      if (!this.daemon) return
      if (this.hasAnyRunningSession()) return
      if (Date.now() - this.lastActivityAt > DAEMON_IDLE_RECLAIM_MS) {
        this.teardownDaemon('idle timeout')
      }
    }, 60_000)
    this.idleTimer.unref?.()
  }

  attachBridgeBus(bus: BridgeBus): void {
    this.bridgeBus = bus
  }

  handleBridgeHookEvent(ev: BridgeHookEvent): void {
    const rawId = (ev.rawId || '').trim()
    if (!rawId) return
    const st = this.getOrCreateState(rawId, ev.cwd)
    st.updatedAt = Date.now()
    if (ev.model && ev.model.trim()) st.model = ev.model.trim()
    if (ev.isStop) {
      if (!st.running) {
        st.lastDoneAt = Date.now()
        st.lastTurnStatus = ev.error ? 'error' : 'completed'
        this.emit(rawId, { type: 'done', running: false })
      }
      return
    }
    const lower = (ev.event || '').toLowerCase()
    if (lower.includes('tool') && ev.toolName) {
      const toolStatus: 'running' | 'done' | 'error' =
        lower.includes('failure') || ev.error
          ? 'error'
          : lower.includes('post')
            ? 'done'
            : 'running'
      this.emit(rawId, {
        type: 'tool',
        toolId: ev.toolId || `zbridge-${ev.toolName}`,
        toolName: ev.toolName,
        toolInput: ev.toolInput,
        toolStatus,
        running: true,
      })
    } else {
      this.emit(rawId, { type: 'status', running: true })
    }
  }

  handleBridgeApprovalChanged(rawId: string, ask: BackendPendingAsk | null): void {
    if (!rawId) return
    this.emit(rawId, { type: 'ask', asking: ask !== null, ask })
  }

  setNotifyHook(fn: ((ev: BackendNotifyEvent) => void) | null): void {
    this.notifyFn = fn
  }

  private hasAnyRunningSession(): boolean {
    for (const s of this.sessions.values()) {
      if (s.running) return true
    }
    return false
  }

  private getOrCreateState(rawId: string, cwd?: string): LiveSessionState {
    let st = this.sessions.get(rawId)
    if (!st) {
      const disk = readZCodeDiskTranscript(rawId)
      const meta = getExternalSessionMeta('zcode', rawId)
      st = {
        rawId,
        cwd: (cwd && cwd.trim()) || disk?.cwd || defaultWorkspacePath(),
        title: meta?.title || disk?.title || 'ZCode 会话',
        attached: false,
        running: false,
        mode: 'build',
        model: disk?.model || this.defaultModelRef?.modelId || '',
        provider: disk?.provider || this.defaultModelRef?.providerId || '',
        reasoningEffort: disk?.reasoningEffort || this.defaultThoughtLevel || '',
        liveUserText: '',
        liveUserTime: 0,
        liveText: '',
        liveThinking: '',
        liveTools: [],
        tasks: disk?.tasks ? cloneTaskSteps(disk.tasks) : [],
        lastTurnId: '',
        lastTurnStatus: '',
        lastDoneAt: 0,
        updatedAt: disk?.updatedAt || Date.now(),
        pendingInteraction: null,
      }
      this.sessions.set(rawId, st)
    } else if (cwd && cwd.trim() && !st.cwd) {
      st.cwd = cwd.trim()
    }
    return st
  }

  private emit(rawId: string, ev: BackendStreamEvent): void {
    const set = this.listeners.get(rawId)
    if (!set || set.size === 0) return
    for (const fn of set) {
      try {
        fn(ev)
      } catch {
        // ignore listener error
      }
    }
  }

  private teardownDaemon(reason: string): void {
    const child = this.daemon
    this.daemon = null
    this.daemonBuf = ''
    this.syncedWorkspaces.clear()
    for (const st of this.sessions.values()) {
      st.attached = false
      if (st.running) {
        st.running = false
        st.lastTurnStatus = 'error'
        this.emit(st.rawId, { type: 'error', error: `ZCode 服务连接中断：${reason}`, running: false })
        this.emit(st.rawId, { type: 'done', running: false })
      }
      if (st.pendingInteraction) {
        st.pendingInteraction = null
        this.emit(st.rawId, { type: 'ask', asking: false, ask: null })
      }
    }
    for (const [id, p] of this.pendingRpcs.entries()) {
      clearTimeout(p.timer)
      p.reject(new Error(`ZCode app-server disconnected: ${reason}`))
      this.pendingRpcs.delete(id)
    }
    if (child) {
      killProcessTree(child)
    }
  }

  private ensureDaemon(): ChildProcess {
    if (this.daemon && !this.daemon.killed && this.daemon.exitCode === null) {
      this.lastActivityAt = Date.now()
      return this.daemon
    }
    const rt = resolveZCodeRuntime(false)
    if (!rt) {
      throw new Error('本机未检测到 ZCode（请先安装 ZCode 桌面端或将 zcode 加入 PATH）')
    }
    const child = spawnCli(rt.cli, ['app-server', '--surface', 'desktop'], {
      cwd: defaultWorkspacePath(),
    })
    this.daemon = child
    this.daemonBuf = ''
    this.lastActivityAt = Date.now()

    child.stdout?.on('data', (chunk: Buffer | string) => {
      this.lastActivityAt = Date.now()
      this.daemonBuf += typeof chunk === 'string' ? chunk : chunk.toString('utf8')
      let nl = this.daemonBuf.indexOf('\n')
      while (nl >= 0) {
        const line = this.daemonBuf.slice(0, nl).trim()
        this.daemonBuf = this.daemonBuf.slice(nl + 1)
        if (line.length > 0) {
          this.handleDaemonLine(line)
        }
        nl = this.daemonBuf.indexOf('\n')
      }
    })

    child.stderr?.on('data', () => {
      // ZCode logger stderr output is informational; drain pipe so it never blocks
    })

    child.once('exit', (code, signal) => {
      if (this.daemon === child) {
        this.teardownDaemon(`exit code=${String(code)} signal=${String(signal)}`)
      }
    })

    child.once('error', (err) => {
      if (this.daemon === child) {
        this.teardownDaemon(err.message)
      }
    })

    return child
  }

  private writeWire(payload: Record<string, unknown>): void {
    const child = this.ensureDaemon()
    if (!child.stdin || child.stdin.destroyed) {
      throw new Error('ZCode app-server stdin unavailable')
    }
    child.stdin.write(`${JSON.stringify(payload)}\n`)
  }

  private callRpc<T = Record<string, unknown>>(
    method: string,
    params: Record<string, unknown> = {},
    timeoutMs = RPC_TIMEOUT_MS,
  ): Promise<T> {
    return new Promise<T>((resolvePromise, rejectPromise) => {
      try {
        this.ensureDaemon()
      } catch (err) {
        rejectPromise(err instanceof Error ? err : new Error(String(err)))
        return
      }
      const id = this.nextRpcId++
      const timer = setTimeout(() => {
        this.pendingRpcs.delete(id)
        rejectPromise(new Error(`ZCode RPC timeout: ${method}`))
      }, timeoutMs)

      this.pendingRpcs.set(id, {
        resolve: (v) => resolvePromise(v as T),
        reject: rejectPromise,
        timer,
      })
      try {
        // ZCode Protocol 严格要求不含 "jsonrpc" 字段，仅传 { id, method, params }
        this.writeWire({ id, method, params })
      } catch (err) {
        clearTimeout(timer)
        this.pendingRpcs.delete(id)
        rejectPromise(err instanceof Error ? err : new Error(String(err)))
      }
    })
  }

  private handleDaemonLine(line: string): void {
    let msg: Record<string, unknown>
    try {
      const parsed = JSON.parse(line) as unknown
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return
      msg = parsed as Record<string, unknown>
    } catch {
      return
    }

    const hasId = msg.id !== undefined && msg.id !== null
    const hasMethod = typeof msg.method === 'string' && msg.method.length > 0

    // 1. RPC 响应
    if (hasId && !hasMethod && ('result' in msg || 'error' in msg)) {
      const idNum = Number(msg.id)
      const p = this.pendingRpcs.get(idNum)
      if (!p) return
      this.pendingRpcs.delete(idNum)
      clearTimeout(p.timer)
      if (msg.error && typeof msg.error === 'object') {
        const eo = msg.error as Record<string, unknown>
        p.reject(new Error(typeof eo.message === 'string' ? eo.message : JSON.stringify(eo)))
      } else {
        p.resolve(msg.result)
      }
      return
    }

    // 2. 服务端反向发起的交互请求（权限审批 / 用户提问）
    if (hasId && hasMethod) {
      this.handleServerRequest(msg.id as number | string, String(msg.method), (msg.params ?? {}) as Record<string, unknown>)
      return
    }

    // 3. 单向通知（session/event, state.updated）
    if (hasMethod) {
      this.handleNotification(String(msg.method), (msg.params ?? {}) as Record<string, unknown>)
    }
  }

  private handleServerRequest(rpcId: number | string, method: string, params: Record<string, unknown>): void {
    if (method === 'session/requestRuntimePreferences') {
      try {
        this.writeWire({
          id: rpcId,
          result: {
            nativeSearchEnhancementsEnabled: true,
            memoryEnabled: false,
            askUserQuestionAutoResolutionEnabled: false,
          },
        })
      } catch {
        // ignore
      }
      return
    }

    if (method === 'interaction/requestProviderRuntimeHeaders') {
      // ZCode Start Plan 会在每次模型请求前回调校验运行时凭证/头；若本地 v2 配置更新则顺带刷新，再放行 headersApplied: true
      const ws = params.workspace && typeof params.workspace === 'object'
        ? (params.workspace as Record<string, unknown>)
        : null
      const wsPath = typeof ws?.workspacePath === 'string' ? ws.workspacePath : ''
      const { providers, fingerprint } = loadZCodeV2Providers()
      if (wsPath && providers.length > 0) {
        const wsNorm = normalizeWorkspaceObj(wsPath)
        if (this.syncedWorkspaces.get(wsNorm.workspaceKey) !== fingerprint) {
          this.syncedWorkspaces.set(wsNorm.workspaceKey, fingerprint)
          void this.callRpc('workspace/updateProviderRegistry', {
            workspace: wsNorm,
            registry: {
              revision: fingerprint || `rev-${String(Date.now())}`,
              generatedAt: Date.now(),
              providers,
            },
            includeWorkspaceState: false,
          }).catch(() => null)
        }
      }
      try {
        this.writeWire({
          id: rpcId,
          result: {
            headersApplied: true,
            ...(fingerprint ? { providerRevision: fingerprint } : {}),
          },
        })
      } catch {
        // ignore
      }
      return
    }

    if (method === 'interaction/requestOfficialMcpAuthHeaders') {
      try {
        this.writeWire({ id: rpcId, result: { ok: false, reason: 'official_auth_unavailable' } })
      } catch {
        // ignore
      }
      return
    }

    const rawId = typeof params.sessionId === 'string' ? params.sessionId : ''
    const st = rawId ? this.getOrCreateState(rawId) : null

    if (method === 'interaction/requestPermission') {
      const toolName = typeof params.toolName === 'string' ? params.toolName : 'tool'
      const reason = typeof params.reason === 'string' ? params.reason : ''
      const riskLevel = typeof params.riskLevel === 'string' ? params.riskLevel : 'medium'
      const inputSummary = summarizeInput(params.input)
      const isReadOnly = READ_ONLY_TOOLS.has(toolName.toLowerCase())

      // 只读工具或 yolo 模式直接放行；其他高风险操作若手机端连着则弹出审批卡片
      if (isReadOnly || st?.mode === 'yolo' || !st) {
        try {
          this.writeWire({ id: rpcId, result: { decision: 'allow' } })
        } catch {
          // ignore
        }
        return
      }

      const reqId = typeof params.requestId === 'string' && params.requestId ? params.requestId : `zperm-${String(rpcId)}`
      const header = `ZCode 权限审批 · ${toolName}`
      const descParts = [
        riskLevel ? `风险级别：${riskLevel}` : '',
        reason || '',
        inputSummary ? `参数：${inputSummary}` : '',
      ].filter(Boolean)
      const ask: BackendPendingAsk = {
        askId: reqId,
        sessionId: formatSessionId('zcode', rawId),
        createdAt: Date.now(),
        questions: [
          {
            header,
            question: descParts.join('\n') || `允许 ZCode 执行工具 ${toolName} 吗？`,
            multiSelect: false,
            options: [
              { label: '允许本次', value: 'allow', description: '放行当前工具调用' },
              { label: '拒绝', value: 'deny', description: '拒绝本次工具执行' },
            ],
          },
        ],
      }
      st.pendingInteraction = {
        askId: reqId,
        rpcId,
        kind: 'permission',
        ask,
        toolName,
        questionIds: [header],
      }
      this.emit(rawId, { type: 'ask', asking: true, ask })
      this.notifyFn?.({
        sessionId: formatSessionId('zcode', rawId),
        title: st.title,
        kind: 'asking',
        turnKey: reqId,
      })
      return
    }

    if (method === 'interaction/requestUserInput') {
      if (!st) {
        try {
          this.writeWire({ id: rpcId, result: { action: 'decline' } })
        } catch {
          // ignore
        }
        return
      }
      const reqId = typeof params.requestId === 'string' && params.requestId ? params.requestId : `zask-${String(rpcId)}`
      const rawQs = Array.isArray(params.questions) ? (params.questions as Array<Record<string, unknown>>) : []
      const questions: BackendAskQuestion[] = []
      const questionIds: string[] = []

      if (rawQs.length > 0) {
        for (let i = 0; i < rawQs.length; i++) {
          const q = rawQs[i]
          const header =
            (typeof q.header === 'string' && q.header.trim())
            || (typeof q.title === 'string' && q.title.trim())
            || `问题 ${String(i + 1)}`
          const qText =
            (typeof q.question === 'string' && q.question.trim())
            || (typeof q.prompt === 'string' && q.prompt.trim())
            || header
          const rawOpts = Array.isArray(q.options) ? (q.options as Array<Record<string, unknown> | string>) : []
          const options: BackendAskOption[] = rawOpts
            .map((o) => {
              if (typeof o === 'string') return { label: o, value: o }
              const lbl = String(o.label ?? o.title ?? o.value ?? '').trim()
              if (!lbl) return null
              const opt: BackendAskOption = {
                label: lbl,
                value: typeof o.value === 'string' && o.value ? o.value : lbl,
              }
              if (typeof o.description === 'string' && o.description.trim()) {
                opt.description = o.description.trim()
              }
              return opt
            })
            .filter((x): x is BackendAskOption => x !== null)
          questions.push({
            header,
            question: qText,
            multiSelect: q.multiSelect === true,
            options,
          })
          questionIds.push(typeof q.id === 'string' && q.id ? q.id : header)
        }
      } else {
        const prompt = typeof params.prompt === 'string' && params.prompt.trim() ? params.prompt.trim() : '请回复 ZCode 的提问'
        questions.push({
          header: 'ZCode 提问',
          question: prompt,
          multiSelect: false,
          options: [
            { label: '确认继续', value: 'accept' },
            { label: '取消', value: 'decline' },
          ],
        })
        questionIds.push('answer')
      }

      const ask: BackendPendingAsk = {
        askId: reqId,
        sessionId: formatSessionId('zcode', rawId),
        createdAt: Date.now(),
        questions,
      }
      st.pendingInteraction = {
        askId: reqId,
        rpcId,
        kind: 'userInput',
        ask,
        questionIds,
      }
      this.emit(rawId, { type: 'ask', asking: true, ask })
      this.notifyFn?.({
        sessionId: formatSessionId('zcode', rawId),
        title: st.title,
        kind: 'asking',
        turnKey: reqId,
      })
      return
    }

    // 其他客户端反向请求（如浏览器控制、官方 MCP Auth Header）：干净返回不支持，防止对端死等
    try {
      this.writeWire({
        id: rpcId,
        error: { code: -32601, message: `Unsupported mobile bridge request: ${method}` },
      })
    } catch {
      // ignore
    }
  }

  private handleNotification(method: string, params: Record<string, unknown>): void {
    if (method === 'state.updated') {
      const sid = typeof params.sessionId === 'string' ? params.sessionId : ''
      if (!sid) return
      const st = this.sessions.get(sid)
      if (!st) return
      const patch = params.patch && typeof params.patch === 'object' ? (params.patch as Record<string, unknown>) : null
      if (patch && typeof patch.title === 'string' && patch.title.trim()) {
        st.title = patch.title.trim()
      }
      return
    }

    if (method !== 'session/event') return
    const rawId = typeof params.sessionId === 'string' ? params.sessionId : ''
    if (!rawId) return
    const st = this.getOrCreateState(rawId)
    const evType = typeof params.type === 'string' ? params.type : ''
    const payload = params.payload && typeof params.payload === 'object' ? (params.payload as Record<string, unknown>) : {}
    st.updatedAt = Date.now()

    if (evType === 'session.titleUpdated') {
      const t = typeof payload.title === 'string' ? payload.title.trim() : ''
      if (t) st.title = t
      return
    }

    if (evType === 'turn.started') {
      st.running = true
      st.liveText = ''
      st.liveThinking = ''
      st.liveTools = []
      if (typeof params.turnId === 'string' && params.turnId) {
        st.lastTurnId = params.turnId
      }
      this.emit(rawId, { type: 'status', running: true })
      return
    }

    if (evType === 'model.streaming') {
      const kind = typeof payload.kind === 'string' ? payload.kind : ''
      const delta = typeof payload.delta === 'string' ? payload.delta : ''
      if (kind === 'text_delta' && delta) {
        st.running = true
        st.liveText += delta
        this.emit(rawId, { type: 'delta', text: delta, running: true })
      } else if (kind === 'reasoning_delta' && delta) {
        st.running = true
        st.liveThinking += delta
        this.emit(rawId, { type: 'thinking', thinking: delta, running: true })
      } else if (kind === 'tool_input_start') {
        const toolName = typeof payload.toolName === 'string' ? payload.toolName : 'tool'
        const callId = typeof payload.toolCallId === 'string' && payload.toolCallId ? payload.toolCallId : `zt-${String(st.liveTools.length)}`
        this.upsertLiveTool(st, callId, toolName, 'run', '')
        this.emit(rawId, { type: 'tool', toolId: callId, toolName, toolStatus: 'running', running: true })
      }
      return
    }

    if (evType === 'part.delta') {
      const field = typeof payload.field === 'string' ? payload.field : ''
      const delta = typeof payload.delta === 'string' ? payload.delta : ''
      if (field === 'text' && delta && !st.liveText.endsWith(delta)) {
        st.running = true
        st.liveText += delta
        this.emit(rawId, { type: 'delta', text: delta, running: true })
      } else if (field === 'reasoning' && delta && !st.liveThinking.endsWith(delta)) {
        st.running = true
        st.liveThinking += delta
        this.emit(rawId, { type: 'thinking', thinking: delta, running: true })
      }
      return
    }

    if (evType === 'tool.updated') {
      const kind = typeof payload.kind === 'string' ? payload.kind : ''
      const callId = typeof payload.toolCallId === 'string' && payload.toolCallId ? payload.toolCallId : `zt-${String(st.liveTools.length)}`
      const toolName = typeof payload.toolName === 'string' && payload.toolName ? payload.toolName : 'tool'
      const summary = summarizeInput(payload.input)
      const status: ToolTrace['status'] =
        kind === 'error' || kind === 'failed'
          ? 'err'
          : kind === 'result' || kind === 'completed' || kind === 'done'
            ? 'ok'
            : 'run'
      this.upsertLiveTool(st, callId, toolName, status, summary)

      const taskUpdate = applyTaskToolCall(st.tasks, toolName, payload.input)
      if (taskUpdate.changed) {
        st.tasks = taskUpdate.tasks
        this.emit(rawId, { type: 'tasks', tasks: cloneTaskSteps(st.tasks), running: st.running })
      }

      this.emit(rawId, {
        type: 'tool',
        toolId: callId,
        toolName,
        toolInput: summary,
        toolStatus: status === 'err' ? 'error' : status === 'ok' ? 'done' : 'running',
        running: st.running,
      })
      return
    }

    if (evType === 'turn.completed' || evType === 'turn.failed') {
      const failed = evType === 'turn.failed'
      st.running = false
      st.liveUserText = ''
      st.liveUserTime = 0
      st.liveText = ''
      st.liveThinking = ''
      st.liveTools = []
      st.lastDoneAt = Date.now()
      st.lastTurnStatus = failed ? 'error' : 'completed'
      if (!st.lastTurnId) {
        st.lastTurnId = `zturn-${String(st.lastDoneAt)}`
      }
      st.tasks = settleTasksOnTurnEnd(st.tasks, !failed)
      if (st.pendingInteraction) {
        st.pendingInteraction = null
        this.emit(rawId, { type: 'ask', asking: false, ask: null })
      }
      if (failed) {
        const errObj = payload.error && typeof payload.error === 'object' ? (payload.error as Record<string, unknown>) : null
        const errMsg =
          (typeof errObj?.message === 'string' && errObj.message.trim())
          || (typeof errObj?.detail === 'string' && errObj.detail.trim())
          || (typeof payload.message === 'string' && payload.message.trim())
          || (typeof payload.error === 'string' && payload.error.trim())
          || 'ZCode 回合执行失败'
        this.emit(rawId, { type: 'error', error: errMsg, running: false })
      }
      this.emit(rawId, { type: 'tasks', tasks: cloneTaskSteps(st.tasks), running: false })
      this.emit(rawId, { type: 'done', running: false })
      this.notifyFn?.({
        sessionId: formatSessionId('zcode', rawId),
        title: st.title,
        kind: 'done',
        status: st.lastTurnStatus,
        turnKey: st.lastTurnId,
      })
    }
  }

  private upsertLiveTool(
    st: LiveSessionState,
    id: string,
    name: string,
    status: ToolTrace['status'],
    summary: string,
  ): void {
    const idx = st.liveTools.findIndex((t) => t.id === id)
    if (idx >= 0) {
      const cur = st.liveTools[idx]
      st.liveTools[idx] = {
        id,
        name: name || cur.name,
        status,
        summary: summary || cur.summary,
      }
    } else {
      st.liveTools.push({ id, name, status, summary })
    }
  }

  private ingestWorkspaceSettings(settings: Record<string, unknown> | undefined): void {
    if (!settings || typeof settings !== 'object') return
    const modelObj = settings.model && typeof settings.model === 'object' ? (settings.model as Record<string, unknown>) : null
    if (modelObj) {
      const cur = modelObj.current && typeof modelObj.current === 'object' ? (modelObj.current as Record<string, unknown>) : null
      if (cur && typeof cur.providerId === 'string' && typeof cur.modelId === 'string') {
        this.defaultModelRef = { providerId: cur.providerId, modelId: cur.modelId }
      }
      const avail = Array.isArray(modelObj.available) ? (modelObj.available as Array<Record<string, unknown>>) : []
      if (avail.length > 0) {
        this.modelCatalog.clear()
        for (const item of avail) {
          const ref = item.ref && typeof item.ref === 'object' ? (item.ref as Record<string, unknown>) : null
          const providerId = typeof ref?.providerId === 'string' ? ref.providerId : ''
          const modelId = typeof ref?.modelId === 'string' ? ref.modelId : ''
          if (!providerId || !modelId) continue
          const label = typeof item.label === 'string' && item.label.trim() ? item.label.trim() : modelId
          const providerLabel = typeof item.providerLabel === 'string' && item.providerLabel.trim() ? item.providerLabel.trim() : providerId
          const cw = typeof item.contextWindow === 'number' && item.contextWindow > 0 ? Math.round(item.contextWindow) : 0
          if (cw > 0) {
            registerModelContextWindow(modelId, cw)
            registerModelContextWindow(`${providerId}/${modelId}`, cw)
          }

          const efforts: BackendModelEffort[] = []
          let defaultEffort = ''
          const reas = item.reasoning && typeof item.reasoning === 'object' ? (item.reasoning as Record<string, unknown>) : null
          if (reas && reas.enabled !== false && Array.isArray(reas.levels)) {
            for (const lv of reas.levels as Array<Record<string, unknown>>) {
              const v = typeof lv.value === 'string' ? lv.value.trim() : ''
              if (!v) continue
              efforts.push({ id: v, name: formatEffortLabel(v) })
            }
            if (typeof reas.defaultLevel === 'string') {
              defaultEffort = reas.defaultLevel.trim()
            }
          }

          const key = `${providerId}/${modelId}`
          this.modelCatalog.set(key, {
            key,
            providerId,
            providerLabel,
            modelId,
            label,
            contextWindow: cw,
            supportsImages: item.supportsImages === true,
            efforts,
            defaultEffort,
          })
        }
      }
    }
    const tl = settings.thoughtLevel && typeof settings.thoughtLevel === 'object' ? (settings.thoughtLevel as Record<string, unknown>) : null
    if (tl && typeof tl.defaultLevel === 'string' && tl.defaultLevel.trim()) {
      this.defaultThoughtLevel = tl.defaultLevel.trim()
    }
  }

  private async ensureWorkspaceSynced(cwdRaw: string, force = false): Promise<{ workspaceKey: string; workspacePath: string }> {
    const ws = normalizeWorkspaceObj(cwdRaw)
    const { providers, fingerprint } = loadZCodeV2Providers()
    const prevFp = this.syncedWorkspaces.get(ws.workspaceKey)

    if (!force && prevFp === fingerprint && this.modelCatalog.size > 0) {
      return ws
    }

    if (providers.length > 0) {
      const res = await this.callRpc<{ workspaceState?: { settings?: Record<string, unknown> } }>(
        'workspace/updateProviderRegistry',
        {
          workspace: ws,
          registry: {
            revision: fingerprint || `rev-${String(Date.now())}`,
            generatedAt: Date.now(),
            providers,
          },
          includeWorkspaceState: true,
        },
      )
      this.ingestWorkspaceSettings(res?.workspaceState?.settings)
    } else {
      const stateRes = await this.callRpc<{ settings?: Record<string, unknown> }>('workspace/readState', { workspace: ws })
      this.ingestWorkspaceSettings(stateRes?.settings)
    }

    // 禁用自动跳过提问，让 interaction/requestUserInput 能推送到手机端提问卡片
    try {
      await this.callRpc('workspace/updateInteractionPreferences', {
        workspace: ws,
        preferences: { askUserQuestionAutoResolutionEnabled: false },
      })
    } catch {
      // non-fatal
    }

    this.syncedWorkspaces.set(ws.workspaceKey, fingerprint)
    return ws
  }

  private resolveModelRef(modelInput: string | undefined): { providerId: string; modelId: string } | null {
    const raw = (modelInput ?? '').trim()
    if (!raw) return this.defaultModelRef
    const direct = this.modelCatalog.get(raw)
    if (direct) return { providerId: direct.providerId, modelId: direct.modelId }

    const slash = raw.indexOf('/')
    if (slash > 0) {
      const prov = raw.slice(0, slash)
      const mid = raw.slice(slash + 1)
      const byPair = this.modelCatalog.get(`${prov}/${mid}`)
      if (byPair) return { providerId: byPair.providerId, modelId: byPair.modelId }
      return { providerId: prov, modelId: mid }
    }

    // 按纯 modelId 匹配（优先默认 provider）
    if (this.defaultModelRef) {
      const pref = this.modelCatalog.get(`${this.defaultModelRef.providerId}/${raw}`)
      if (pref) return { providerId: pref.providerId, modelId: pref.modelId }
    }
    for (const entry of this.modelCatalog.values()) {
      if (entry.modelId.toLowerCase() === raw.toLowerCase()) {
        return { providerId: entry.providerId, modelId: entry.modelId }
      }
    }
    if (this.defaultModelRef) {
      return { providerId: this.defaultModelRef.providerId, modelId: raw }
    }
    return null
  }

  private async ensureSessionAttached(rawId: string, cwdHint?: string): Promise<LiveSessionState> {
    const st = this.getOrCreateState(rawId, cwdHint)
    const ws = await this.ensureWorkspaceSynced(st.cwd)
    if (st.attached) return st

    try {
      const resumed = await this.callRpc<Record<string, unknown>>('session/resume', {
        sessionId: rawId,
        workspace: ws,
      })
      const rSettings = resumed?.settings && typeof resumed.settings === 'object' ? (resumed.settings as Record<string, unknown>) : undefined
      this.ingestWorkspaceSettings(rSettings)
      const rSess = resumed?.session && typeof resumed.session === 'object' ? (resumed.session as Record<string, unknown>) : null
      if (rSess && typeof rSess.title === 'string' && rSess.title.trim()) {
        st.title = rSess.title.trim()
      }
    } catch {
      // 若磁盘尚未建档（极端情况），仍尝试继续订阅
    }

    const sub = await this.callRpc<{ snapshot?: Record<string, unknown> }>('session/subscribe', {
      sessionId: rawId,
      deliveryKind: 'desktop-continuous',
      includeSnapshot: true,
    })

    const snap = sub?.snapshot
    if (snap && typeof snap === 'object') {
      if (Array.isArray(snap.todos)) {
        const parsed = parseTaskStepArray(snap.todos)
        if (parsed.length > 0) st.tasks = parsed
      }
      const sSettings = snap.settings && typeof snap.settings === 'object' ? (snap.settings as Record<string, unknown>) : undefined
      this.ingestWorkspaceSettings(sSettings)
      const sModel = sSettings?.model && typeof sSettings.model === 'object' ? (sSettings.model as Record<string, unknown>) : null
      const curM = sModel?.current && typeof sModel.current === 'object' ? (sModel.current as Record<string, unknown>) : null
      if (curM && typeof curM.modelId === 'string') st.model = curM.modelId
      if (curM && typeof curM.providerId === 'string') st.provider = curM.providerId
      const sMode = sSettings?.mode && typeof sSettings.mode === 'object' ? (sSettings.mode as Record<string, unknown>) : null
      if (sMode && typeof sMode.current === 'string') st.mode = sMode.current
    }

    st.attached = true
    return st
  }

  // ==================== AgentBackend 接口实现 ====================

  async probe(force = false): Promise<BackendProbeResult> {
    const rt = resolveZCodeRuntime(force)
    if (!rt) {
      return {
        installed: false,
        version: '',
        binaryPath: '',
        error: '本机未检测到 ZCode（请安装 ZCode 桌面端，或将 zcode 命令加入 PATH）',
      }
    }
    return {
      installed: true,
      version: rt.version || '0.16',
      binaryPath: rt.cli.displayPath,
    }
  }

  async listSessions(limit = 60, opts?: { includeArchived?: boolean }): Promise<BackendSessionRow[]> {
    const includeArchived = opts?.includeArchived === true
    const diskRows = listZCodeDiskSessions(limit, includeArchived)
    const seen = new Set<string>()
    const out: BackendSessionRow[] = []

    for (const r of diskRows) {
      const meta = getExternalSessionMeta('zcode', r.rawId)
      if (meta?.deleted) continue
      const archived = meta?.archived !== undefined ? meta.archived : r.archived
      if (archived && !includeArchived) continue
      const pinned = meta?.pinned !== undefined ? meta.pinned : r.pinned
      const live = this.sessions.get(r.rawId)
      const bridgeRunning = this.bridgeBus?.isSessionRunningViaBridge('zcode', r.rawId) === true
      const running = live?.running === true || bridgeRunning
      const asking = live?.pendingInteraction !== null && live?.pendingInteraction !== undefined
        || Boolean(this.bridgeBus?.getPendingApproval('zcode', r.rawId))

      seen.add(r.rawId)
      out.push({
        id: formatSessionId('zcode', r.rawId),
        rawId: r.rawId,
        backend: 'zcode',
        title: (meta?.title || live?.title || r.title || 'ZCode 会话').trim(),
        cwd: live?.cwd || r.cwd,
        updatedAt: Math.max(r.updatedAt, live?.updatedAt ?? 0),
        running,
        asking,
        archived,
        pinned,
        preview: live?.liveText ? live.liveText.replace(/\s+/g, ' ').trim().slice(0, 140) : r.preview,
        model: live?.model
          ? { provider: live.provider || 'zcode', model: live.model, reasoningEffort: live.reasoningEffort }
          : r.model,
        lastTurnId: live?.lastTurnId || undefined,
        lastTurnStatus: live?.lastTurnStatus || undefined,
        lastDoneAt: live?.lastDoneAt || undefined,
      })
    }

    // 合并刚在手机新建、尚未落盘首条消息的内存会话
    for (const live of this.sessions.values()) {
      if (seen.has(live.rawId)) continue
      const meta = getExternalSessionMeta('zcode', live.rawId)
      if (meta?.deleted) continue
      const archived = meta?.archived === true
      if (archived && !includeArchived) continue
      out.push({
        id: formatSessionId('zcode', live.rawId),
        rawId: live.rawId,
        backend: 'zcode',
        title: (meta?.title || live.title || 'ZCode 会话').trim(),
        cwd: live.cwd,
        updatedAt: live.updatedAt,
        running: live.running,
        asking: live.pendingInteraction !== null,
        archived,
        pinned: meta?.pinned === true,
        preview: live.liveText ? live.liveText.replace(/\s+/g, ' ').trim().slice(0, 140) : '',
        model: live.model ? { provider: live.provider || 'zcode', model: live.model, reasoningEffort: live.reasoningEffort } : null,
        lastTurnId: live.lastTurnId || undefined,
        lastTurnStatus: live.lastTurnStatus || undefined,
        lastDoneAt: live.lastDoneAt || undefined,
      })
    }

    out.sort((a, b) => {
      if (Boolean(a.pinned) !== Boolean(b.pinned)) return a.pinned ? -1 : 1
      return b.updatedAt - a.updatedAt
    })
    return out.slice(0, limit)
  }

  async getMessages(
    rawId: string,
    opts?: { limit?: number; offset?: number; compact?: boolean },
  ): Promise<BackendMessagesResult> {
    const disk = readZCodeDiskTranscript(rawId)
    const live = this.sessions.get(rawId)
    const bridgeRunning = this.bridgeBus?.isSessionRunningViaBridge('zcode', rawId) === true
    const running = live?.running === true || bridgeRunning
    const asking = (live?.pendingInteraction !== null && live?.pendingInteraction !== undefined)
      || Boolean(this.bridgeBus?.getPendingApproval('zcode', rawId))

    const allMsgs: ChatMessage[] = disk ? disk.messages.map((m) => ({ ...m })) : []

    // 运行态附加尚未刷入 SQLite 的本轮用户消息与流式增量助手气泡（严禁在空闲态伪造气泡）
    if (live && live.running) {
      if (live.liveUserText) {
        const last = allMsgs[allMsgs.length - 1]
        const alreadySaved = last && last.role === 'user' && last.text.trim() === live.liveUserText.trim()
        if (!alreadySaved) {
          allMsgs.push({
            seq: allMsgs.length + 1,
            role: 'user',
            text: live.liveUserText,
            time: live.liveUserTime || Date.now(),
          })
        }
      }
      if (live.liveText || live.liveThinking || live.liveTools.length > 0) {
        const last = allMsgs[allMsgs.length - 1]
        if (last && last.role === 'assistant' && live.liveText && last.text.length >= live.liveText.length) {
          // 磁盘已写入更完整回复，不重复追加
        } else {
          const streamMsg: ChatMessage = {
            seq: allMsgs.length + 1,
            role: 'assistant',
            text: live.liveText,
            time: Date.now(),
          }
          if (live.liveThinking) streamMsg.thinking = live.liveThinking
          if (live.liveTools.length > 0) streamMsg.tools = live.liveTools.map((t) => ({ ...t }))
          allMsgs.push(streamMsg)
        }
      }
    }

    const total = allMsgs.length
    const limit = typeof opts?.limit === 'number' && opts.limit > 0 ? opts.limit : 120
    const offset = typeof opts?.offset === 'number' && opts.offset > 0 ? opts.offset : 0
    const end = Math.max(0, total - offset)
    const start = Math.max(0, end - limit)
    const slice = allMsgs.slice(start, end)
    const hasMore = start > 0

    const tasks = live && live.tasks.length > 0
      ? cloneTaskSteps(live.tasks)
      : disk && disk.tasks.length > 0
        ? cloneTaskSteps(disk.tasks)
        : []

    return {
      messages: slice,
      total,
      hasMore,
      model: live?.model || disk?.model || this.defaultModelRef?.modelId || '',
      reasoningEffort: live?.reasoningEffort || disk?.reasoningEffort || this.defaultThoughtLevel || '',
      cwd: live?.cwd || disk?.cwd || '',
      running,
      asking,
      tasks,
      context: disk?.context ?? null,
      stats: disk?.stats ?? null,
    }
  }

  async createSession(cwd: string, opts?: { title?: string; model?: string }): Promise<BackendSessionRow> {
    const ws = await this.ensureWorkspaceSynced(cwd)
    const modelRef = this.resolveModelRef(opts?.model)
    const createParams: Record<string, unknown> = {
      workspace: ws,
      mode: 'build',
      persistence: 'immediate',
    }
    if (modelRef) createParams.model = modelRef
    if (this.defaultThoughtLevel) createParams.thoughtLevel = this.defaultThoughtLevel

    const created = await this.callRpc<Record<string, unknown>>('session/create', createParams)
    const sessObj = created?.session && typeof created.session === 'object' ? (created.session as Record<string, unknown>) : created
    const rawId =
      (typeof sessObj?.sessionId === 'string' && sessObj.sessionId)
      || (typeof sessObj?.id === 'string' && sessObj.id)
      || (typeof created?.sessionId === 'string' && created.sessionId)
      || ''
    if (!rawId) {
      throw new Error('ZCode session/create 未返回有效的 sessionId')
    }

    const title = (opts?.title && opts.title.trim()) || (typeof sessObj?.title === 'string' && sessObj.title.trim()) || 'ZCode 新会话'
    if (opts?.title && opts.title.trim()) {
      patchExternalSessionMeta('zcode', rawId, { title: opts.title.trim() })
    }

    const st = this.getOrCreateState(rawId, ws.workspacePath)
    st.title = title
    st.cwd = ws.workspacePath
    if (modelRef) {
      st.model = modelRef.modelId
      st.provider = modelRef.providerId
    }
    st.updatedAt = Date.now()

    await this.callRpc('session/subscribe', {
      sessionId: rawId,
      deliveryKind: 'desktop-continuous',
      includeSnapshot: false,
    })
    st.attached = true

    return {
      id: formatSessionId('zcode', rawId),
      rawId,
      backend: 'zcode',
      title: st.title,
      cwd: st.cwd,
      updatedAt: st.updatedAt,
      running: false,
      asking: false,
      model: st.model ? { provider: st.provider || 'zcode', model: st.model, reasoningEffort: st.reasoningEffort } : null,
    }
  }

  async sendMessage(
    rawId: string,
    text: string,
    opts?: { images?: BackendImageInput[]; model?: string; cwd?: string },
  ): Promise<{ ok: boolean; runId?: string; status?: string }> {
    const st = await this.ensureSessionAttached(rawId, opts?.cwd)

    if (st.running) {
      throw Object.assign(new Error('ZCode 当前正在回复中，请稍候或先停止当前回合'), { status: 409 })
    }

    // 处理常用斜杠命令（/plan、/plan off、/yolo、/compact）
    const trimmed = text.trim()
    if (/^\/plan(?:\s+(on|off))?$/i.test(trimmed)) {
      const m = /^\/plan(?:\s+(on|off))?$/i.exec(trimmed)
      const nextMode = m?.[1]?.toLowerCase() === 'off' ? 'build' : 'plan'
      await this.callRpc('session/setMode', { sessionId: rawId, mode: nextMode })
      st.mode = nextMode
      return { ok: true, status: `mode:${nextMode}` }
    }
    if (/^\/yolo$/i.test(trimmed)) {
      await this.callRpc('session/setMode', { sessionId: rawId, mode: 'yolo' })
      st.mode = 'yolo'
      return { ok: true, status: 'mode:yolo' }
    }
    if (/^\/build$/i.test(trimmed)) {
      await this.callRpc('session/setMode', { sessionId: rawId, mode: 'build' })
      st.mode = 'build'
      return { ok: true, status: 'mode:build' }
    }
    if (/^\/compact\b/i.test(trimmed)) {
      await this.compactSession(rawId)
      return { ok: true, status: 'compacted' }
    }

    // 若指定模型与当前不一致，先切换模型
    if (opts?.model && opts.model.trim() && opts.model.trim() !== st.model) {
      await this.setModel(rawId, opts.model.trim()).catch(() => false)
    }

    // 处理图片附件：落盘一份便于非视觉模型用工具读取，同时对视觉模型附带 dataUrl attachments
    let finalContent = text
    const attachments: Record<string, unknown>[] = []
    if (opts?.images && opts.images.length > 0) {
      const filePayload = opts.images.map((img, i) => ({
        name: img.name || `image-${String(i + 1)}.jpg`,
        data: img.data,
      }))
      const saved = await saveMobileFiles(filePayload, false)
      const currentEntry = st.provider && st.model ? this.modelCatalog.get(`${st.provider}/${st.model}`) : undefined
      if (currentEntry?.supportsImages) {
        for (let i = 0; i < opts.images.length; i++) {
          const img = opts.images[i]
          attachments.push({
            type: 'image',
            mimeType: img.mime || 'image/jpeg',
            filename: img.name || `image-${String(i + 1)}.jpg`,
            url: `data:${img.mime || 'image/jpeg'};base64,${img.data}`,
          })
        }
      }
      if (saved.text) {
        finalContent = finalContent.trim()
          ? `${finalContent}\n\n[已附带 ${String(opts.images.length)} 张图片]\n${saved.text}`
          : `[已附带 ${String(opts.images.length)} 张图片]\n${saved.text}`
      }
    }

    if (shouldResetTasksOnNewUserTurn(st.tasks)) {
      st.tasks = []
      this.emit(rawId, { type: 'tasks', tasks: [], running: true })
    }

    const runId = `zrun-${String(Date.now())}`
    st.running = true
    st.liveUserText = finalContent
    st.liveUserTime = Date.now()
    st.liveText = ''
    st.liveThinking = ''
    st.liveTools = []
    st.lastTurnId = runId
    st.updatedAt = Date.now()
    this.emit(rawId, { type: 'status', running: true })

    const sendParams: Record<string, unknown> = {
      sessionId: rawId,
      content: finalContent,
      inputId: runId,
    }
    if (attachments.length > 0) {
      sendParams.attachments = attachments
    }

    // 异步发送 session/send，流式进度通过 session/event 实时推送；若调用自身直接报错则回收运行态
    void this.callRpc('session/send', sendParams, SEND_RPC_TIMEOUT_MS).catch((err) => {
      if (!st.running) return
      const errMsg = err instanceof Error ? err.message : String(err)
      // 超时但不代表后台回合已死：仅对明确协议拒绝立即报错回收
      if (errMsg.includes('ZCode RPC timeout')) return
      st.running = false
      st.lastTurnStatus = 'error'
      st.lastDoneAt = Date.now()
      this.emit(rawId, { type: 'error', error: errMsg, running: false })
      this.emit(rawId, { type: 'done', running: false })
    })

    return { ok: true, runId, status: 'started' }
  }

  async abort(rawId: string): Promise<boolean> {
    const st = this.sessions.get(rawId)
    this.bridgeBus?.cancelPendingApproval('zcode', rawId)
    if (st?.pendingInteraction) {
      const pi = st.pendingInteraction
      st.pendingInteraction = null
      try {
        if (pi.kind === 'permission') {
          this.writeWire({ id: pi.rpcId, result: { decision: 'deny', reason: '用户已中断当前任务' } })
        } else {
          this.writeWire({ id: pi.rpcId, result: { action: 'cancel', reason: '用户已中断当前任务' } })
        }
      } catch {
        // ignore
      }
      this.emit(rawId, { type: 'ask', asking: false, ask: null })
    }

    if (this.daemon && st?.attached) {
      try {
        await this.callRpc('session/stop', { sessionId: rawId }, 8000)
      } catch {
        // ignore stop race
      }
    }

    if (st) {
      st.running = false
      st.liveText = ''
      st.liveThinking = ''
      st.liveTools = []
      st.lastTurnStatus = 'interrupted'
      st.lastDoneAt = Date.now()
      this.emit(rawId, { type: 'done', running: false })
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
      const cur = this.listeners.get(rawId)
      if (!cur) return
      cur.delete(listener)
      if (cur.size === 0) this.listeners.delete(rawId)
    }
  }

  getAsk(rawId: string): BackendAskState {
    const st = this.sessions.get(rawId)
    if (st?.pendingInteraction) {
      return { pending: st.pendingInteraction.ask }
    }
    const bridgeAsk = this.bridgeBus?.getPendingApproval('zcode', rawId) ?? null
    return { pending: bridgeAsk }
  }

  async answerAsk(rawId: string, askId: string, answers: Record<string, string>): Promise<boolean> {
    if (this.bridgeBus?.answerPendingApproval('zcode', rawId, askId, answers)) {
      return true
    }
    const st = this.sessions.get(rawId)
    const pi = st?.pendingInteraction
    if (!st || !pi || pi.askId !== askId) return false
    st.pendingInteraction = null

    try {
      if (pi.kind === 'permission') {
        const firstVal = Object.values(answers)[0] ?? ''
        const allowed = firstVal === 'allow' || firstVal.includes('允许')
        this.writeWire({
          id: pi.rpcId,
          result: allowed
            ? { decision: 'allow' }
            : { decision: 'deny', reason: '手机端已拒绝该操作' },
        })
      } else {
        const vals = Object.values(answers)
        if (vals.length === 1 && (vals[0] === 'decline' || vals[0] === '取消')) {
          this.writeWire({ id: pi.rpcId, result: { action: 'decline' } })
        } else {
          const content: Record<string, unknown> = {}
          const entries = Object.entries(answers)
          for (let i = 0; i < entries.length; i++) {
            const qKey = pi.questionIds[i] || entries[i][0]
            content[qKey] = entries[i][1]
          }
          this.writeWire({ id: pi.rpcId, result: { action: 'accept', content } })
        }
      }
      this.emit(rawId, { type: 'ask', asking: false, ask: null })
      return true
    } catch {
      return false
    }
  }

  async listModels(): Promise<BackendModelOption[]> {
    try {
      await this.ensureWorkspaceSynced(defaultWorkspacePath())
    } catch {
      // 守护未起或未安装时优雅兜底从本地 v2 config 提取
      const { providers } = loadZCodeV2Providers()
      const fallback: BackendModelOption[] = []
      for (const p of providers) {
        for (const m of p.models) {
          fallback.push({
            id: `${p.providerId}/${m.modelId}`,
            name: m.label || m.modelId,
            provider: p.label || p.providerId,
            description: m.contextWindow ? `${String(Math.round(m.contextWindow / 1000))}K 上下文` : undefined,
          })
        }
      }
      return fallback
    }

    const out: BackendModelOption[] = []
    const seenLabel = new Map<string, number>()
    for (const entry of this.modelCatalog.values()) {
      seenLabel.set(entry.modelId, (seenLabel.get(entry.modelId) ?? 0) + 1)
    }

    for (const entry of this.modelCatalog.values()) {
      const dup = (seenLabel.get(entry.modelId) ?? 0) > 1
      const cwDesc = entry.contextWindow >= 1_000_000
        ? `${String(Math.round(entry.contextWindow / 100_000) / 10)}M 上下文`
        : entry.contextWindow > 0
          ? `${String(Math.round(entry.contextWindow / 1000))}K 上下文`
          : ''
      const visionDesc = entry.supportsImages ? '支持识图' : ''
      const desc = [entry.providerLabel, cwDesc, visionDesc].filter(Boolean).join(' · ')
      const opt: BackendModelOption = {
        id: dup ? entry.key : entry.modelId,
        name: entry.label,
        provider: entry.providerLabel,
        description: desc || undefined,
      }
      if (entry.efforts.length > 0) {
        opt.efforts = entry.efforts
        opt.defaultEffort = entry.defaultEffort || entry.efforts[0].id
      }
      out.push(opt)
    }
    return out
  }

  async setModel(rawId: string, model: string, reasoningEffort?: string): Promise<boolean> {
    const st = await this.ensureSessionAttached(rawId)
    const ref = this.resolveModelRef(model)
    if (!ref) return false

    await this.callRpc('session/setModel', {
      sessionId: rawId,
      model: ref,
      persistAsWorkspaceLastUsed: true,
    })
    st.model = ref.modelId
    st.provider = ref.providerId

    if (reasoningEffort && reasoningEffort.trim()) {
      try {
        await this.callRpc('session/setThoughtLevel', {
          sessionId: rawId,
          thoughtLevel: reasoningEffort.trim(),
          persistAsWorkspaceLastUsed: true,
        })
        st.reasoningEffort = reasoningEffort.trim()
      } catch {
        // 某些模型不支持指定 thoughtLevel，保留已成功切换的模型
      }
    }
    return true
  }

  async renameSession(rawId: string, title: string): Promise<boolean> {
    const clean = title.trim()
    if (!clean) return false
    patchExternalSessionMeta('zcode', rawId, { title: clean })
    const st = this.sessions.get(rawId)
    if (st) st.title = clean
    return true
  }

  async archiveSession(rawId: string, archived: boolean): Promise<boolean> {
    patchExternalSessionMeta('zcode', rawId, { archived })
    return true
  }

  async pinSession(rawId: string, pinned: boolean): Promise<boolean> {
    patchExternalSessionMeta('zcode', rawId, { pinned })
    return true
  }

  async deleteSession(rawId: string): Promise<boolean> {
    await this.abort(rawId).catch(() => false)
    if (this.daemon && this.sessions.get(rawId)?.attached) {
      await this.callRpc('session/close', { sessionId: rawId }).catch(() => null)
    }
    this.sessions.delete(rawId)
    patchExternalSessionMeta('zcode', rawId, { deleted: true, pinned: false, archived: false })
    return true
  }

  async forkSession(rawId: string): Promise<string> {
    const st = await this.ensureSessionAttached(rawId)
    const res = await this.callRpc<Record<string, unknown>>('session/fork', { sessionId: rawId })
    const sess = res?.session && typeof res.session === 'object' ? (res.session as Record<string, unknown>) : res
    const childId =
      (typeof res?.forkedSessionId === 'string' && res.forkedSessionId)
      || (typeof sess?.sessionId === 'string' && sess.sessionId)
      || (typeof sess?.id === 'string' && sess.id)
      || (typeof res?.sessionId === 'string' && res.sessionId)
      || ''
    if (!childId) {
      throw new Error('ZCode session/fork 未返回新会话 ID')
    }
    const childState = this.getOrCreateState(childId, st.cwd)
    childState.title = `${st.title} (分支)`
    patchExternalSessionMeta('zcode', childId, { title: childState.title })
    return formatSessionId('zcode', childId)
  }

  async compactSession(rawId: string): Promise<boolean> {
    await this.ensureSessionAttached(rawId)
    await this.callRpc('session/compact', { sessionId: rawId }, 60_000)
    return true
  }

  getLastTurnStatus(rawId: string): string | null {
    return this.sessions.get(rawId)?.lastTurnStatus || null
  }

  isRunning(rawId: string): boolean {
    if (this.sessions.get(rawId)?.running === true) return true
    return this.bridgeBus?.isSessionRunningViaBridge('zcode', rawId) === true
  }

  dispose(): void {
    if (this.idleTimer) {
      clearInterval(this.idleTimer)
      this.idleTimer = null
    }
    this.teardownDaemon('gateway dispose')
    this.listeners.clear()
  }
}
