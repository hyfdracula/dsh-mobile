/**
 * 本地 Bridge 回调总线（严格绑定 `127.0.0.1` 回环地址 + 独立 `bridge-secret.key` 常量时间鉴权）：
 * - 统一接收四大宿主增强插件（Antigravity / OpenCode / Claude Code / Codex）毫秒级生命周期事件（`POST /api/bridge/event`）；
 * - 提供手机端可选远程工具审批挂起网关（`POST /api/bridge/approve`，离线或超时自动放行，绝不卡死桌面端）；
 * - 在内存中暂存由本机 Hook 上报的 Antigravity `ConversationService` 连接句柄（不落盘、不外泄）。
 */
import { execFile } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import type { IncomingMessage, ServerResponse } from 'node:http'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { formatSessionId, type BackendId, type BackendPendingAsk } from '../backends/types.ts'
import { readJson, send, tokenMatches } from '../http-util.ts'
import { record } from '../state.ts'

export interface BridgeHookEvent {
  backend: BackendId
  rawId: string
  event: string
  isStop?: boolean
  cwd?: string
  model?: string
  toolId?: string
  toolName?: string
  toolInput?: string
  error?: string
  terminationReason?: string
}

export interface PendingBridgeApproval {
  ask: BackendPendingAsk
  backend: BackendId
  rawId: string
  resolve: (res: { decision: 'allow' | 'deny'; reason?: string }) => void
  timer: ReturnType<typeof setTimeout>
}

export interface BridgeBusDeps {
  getBridgeSecret: () => string
  isRemoteApprovalEnabled: (backend: BackendId) => boolean
  canRouteApprovalToPhone: () => boolean
  logFile: string
  onEvent?: (ev: BridgeHookEvent) => void
  onApprovalChanged?: (backend: BackendId, rawId: string, ask: BackendPendingAsk | null) => void
}

interface AntigravityLsHandle {
  address: string
  csrfToken: string
  agentApiExe?: string
  sidecarConnected?: boolean
  updatedAt: number
}

export const BRIDGE_READ_ONLY_TOOLS = new Set([
  'read_file',
  'view_file',
  'view_file_outline',
  'view_code_item',
  'grep_search',
  'grep_files',
  'find_by_name',
  'list_dir',
  'list_resources',
  'read_resource',
  'search_web',
  'update_focus',
  'update_steps',
  'manage_task',
  'manage_subagents',
  // Claude Code / OpenCode 只读与任务状态工具
  'read',
  'glob',
  'grep',
  'ls',
  'list',
  'todowrite',
  'todoread',
  'taskcreate',
  'taskupdate',
  'tasklist',
  'taskget',
  'websearch',
  'webfetch',
  'skill',
])

const STOP_EVENTS = new Set([
  'stop',
  'sessionend',
  'session.idle',
  'session.execution.succeeded',
  'session.execution.failed',
  'session.execution.interrupted',
  'interrupt',
])

const LS_ADDR_RE = /^(127\.0\.0\.1|localhost):\d{2,5}$/i
const APPROVAL_TIMEOUT_MS = 24_000
const LIVE_HOOK_TTL_MS = 45_000
const HEARTBEAT_TTL_MS = 12 * 60 * 60 * 1000
const ABORT_WINDOW_MS = 20_000

/**
 * 解析 Antigravity `agentapi` 真实原生可执行文件（Windows 优先解析 `language_server.exe` 避免 `.bat` 经 `cmd.exe`
 * 转义破坏多行文本/引号/符号；macOS/Linux 直接调用 `~/.gemini/antigravity/bin/agentapi`）。
 */
function resolveAntigravityAgentApiTarget(hintExe?: string): { file: string; prefixArgs: string[] } | null {
  const cleanHint = (hintExe ?? '').trim()
  if (cleanHint && existsSync(cleanHint)) {
    const lower = cleanHint.toLowerCase()
    if (lower.endsWith('language_server.exe') || lower.endsWith('language_server')) {
      return { file: cleanHint, prefixArgs: ['agentapi'] }
    }
    if (!lower.endsWith('.bat') && !lower.endsWith('.cmd')) {
      return { file: cleanHint, prefixArgs: [] }
    }
  }

  const binDir = join(homedir(), '.gemini', 'antigravity', 'bin')
  if (process.platform === 'win32') {
    const batPath = join(binDir, 'agentapi.bat')
    if (existsSync(batPath)) {
      try {
        const raw = readFileSync(batPath, 'utf8')
        const m = /"([^"]+language_server\.exe)"\s+agentapi/i.exec(raw)
        if (m && m[1] && existsSync(m[1])) {
          return { file: m[1], prefixArgs: ['agentapi'] }
        }
      } catch {
        // ignore parse failure
      }
    }
    const localAppData = (process.env.LOCALAPPDATA ?? '').trim()
    if (localAppData) {
      const stdExe = join(localAppData, 'Programs', 'antigravity', 'resources', 'bin', 'language_server.exe')
      if (existsSync(stdExe)) {
        return { file: stdExe, prefixArgs: ['agentapi'] }
      }
    }
    return null
  }

  const unixBin = join(binDir, 'agentapi')
  if (existsSync(unixBin)) {
    return { file: unixBin, prefixArgs: [] }
  }
  return null
}

export function isStrictLoopbackRequest(req: IncomingMessage): boolean {
  const remote = (req.socket.remoteAddress ?? '').trim()
  const isLoopbackIp =
    remote === '127.0.0.1'
    || remote === '::1'
    || remote === '::ffff:127.0.0.1'
  if (!isLoopbackIp) return false
  // 严禁任何反向代理/Cloudflare Tunnel 转发流量伪装访问本机 Bridge 总线
  if (
    req.headers['cf-connecting-ip'] !== undefined
    || req.headers['x-forwarded-for'] !== undefined
    || req.headers['x-real-ip'] !== undefined
    || req.headers['true-client-ip'] !== undefined
  ) {
    return false
  }
  return true
}

function pickFirstString(obj: Record<string, unknown>, keys: readonly string[]): string {
  for (const k of keys) {
    const v = obj[k]
    if (typeof v === 'string' && v.trim() !== '') return v.trim()
  }
  return ''
}

function stringifyCompact(val: unknown, maxLen: number): string {
  if (val === undefined || val === null) return ''
  if (typeof val === 'string') return val.slice(0, maxLen)
  try {
    return JSON.stringify(val).slice(0, maxLen)
  } catch {
    return String(val).slice(0, maxLen)
  }
}

export class BridgeBus {
  private readonly deps: BridgeBusDeps
  private antigravityLs: AntigravityLsHandle | null = null
  private readonly backendHeartbeats = new Map<string, number>()
  private readonly liveSessions = new Map<string, { running: boolean; toolName?: string; updatedAt: number }>()
  private readonly pendingApprovals = new Map<string, PendingBridgeApproval>()
  private readonly abortDeadlines = new Map<string, number>()
  private eventListener: ((ev: BridgeHookEvent) => void) | null = null
  private approvalListener: ((backend: BackendId, rawId: string, ask: BackendPendingAsk | null) => void) | null = null

  constructor(deps: BridgeBusDeps) {
    this.deps = deps
    this.eventListener = deps.onEvent ?? null
    this.approvalListener = deps.onApprovalChanged ?? null
  }

  setListeners(hooks: {
    onEvent?: (ev: BridgeHookEvent) => void
    onApprovalChanged?: (backend: BackendId, rawId: string, ask: BackendPendingAsk | null) => void
  }): void {
    if (hooks.onEvent !== undefined) this.eventListener = hooks.onEvent
    if (hooks.onApprovalChanged !== undefined) this.approvalListener = hooks.onApprovalChanged
  }

  hasLiveAntigravityLs(): boolean {
    if (!this.antigravityLs) return false
    return Date.now() - this.antigravityLs.updatedAt < HEARTBEAT_TTL_MS
  }

  hasLiveAntigravitySidecar(): boolean {
    if (!this.antigravityLs?.sidecarConnected) return false
    return Date.now() - this.antigravityLs.updatedAt < 60_000
  }

  hasLiveBridge(backend: BackendId): boolean {
    if (backend === 'antigravity' && this.hasLiveAntigravityLs()) return true
    const ts = this.backendHeartbeats.get(backend)
    if (!ts) return false
    return Date.now() - ts < HEARTBEAT_TTL_MS
  }

  markBackendHeartbeat(backend: BackendId): void {
    this.backendHeartbeats.set(backend, Date.now())
  }

  requestAbort(backend: BackendId, rawId: string): void {
    const key = `${backend}:${rawId}`
    this.abortDeadlines.set(key, Date.now() + ABORT_WINDOW_MS)
    this.cancelPendingApproval(backend, rawId)
  }

  clearAbort(backend: BackendId, rawId: string): void {
    this.abortDeadlines.delete(`${backend}:${rawId}`)
  }

  isAbortRequested(backend: BackendId, rawId: string): boolean {
    const key = `${backend}:${rawId}`
    const until = this.abortDeadlines.get(key)
    if (!until) return false
    if (Date.now() > until) {
      this.abortDeadlines.delete(key)
      return false
    }
    return true
  }

  private captureLsFromBody(body: Record<string, unknown>): void {
    const addr = typeof body.lsAddress === 'string' ? body.lsAddress.trim() : ''
    const csrf = typeof body.csrfToken === 'string' ? body.csrfToken.trim() : ''
    const agentApiExe = typeof body.agentApiExe === 'string' ? body.agentApiExe.trim() : ''
    const fromSidecar = body.sidecar === true
    if (addr && csrf && LS_ADDR_RE.test(addr)) {
      const prevExe = this.antigravityLs?.agentApiExe
      const prevSidecar = this.antigravityLs?.address === addr ? this.antigravityLs.sidecarConnected : false
      this.antigravityLs = {
        address: addr,
        csrfToken: csrf,
        agentApiExe: agentApiExe || prevExe,
        sidecarConnected: fromSidecar || prevSidecar,
        updatedAt: Date.now(),
      }
    }
  }

  private getEffectiveAntigravityHandle(): AntigravityLsHandle | null {
    if (this.antigravityLs && Date.now() - this.antigravityLs.updatedAt < HEARTBEAT_TTL_MS) {
      return this.antigravityLs
    }
    const envAddr = (process.env.ANTIGRAVITY_LS_ADDRESS ?? '').trim()
    const envCsrf = (process.env.ANTIGRAVITY_CSRF_TOKEN ?? '').trim()
    if (LS_ADDR_RE.test(envAddr) && envCsrf) {
      return {
        address: envAddr,
        csrfToken: envCsrf,
        agentApiExe: (process.env.ANTIGRAVITY_AGENTAPI_EXE ?? '').trim() || undefined,
        updatedAt: Date.now(),
      }
    }
    return null
  }

  private invalidateAntigravityHandleIfSame(address: string): void {
    if (this.antigravityLs && this.antigravityLs.address === address) {
      this.antigravityLs = null
    }
  }

  /** 调用本机运行中的 Antigravity `ConversationService` Connect HTTP+JSON 接口。 */
  async callAntigravityConversationService(
    methodName: string,
    payload: Record<string, unknown>,
    timeoutMs = 5000,
  ): Promise<{ ok: boolean; data?: Record<string, unknown>; error?: string; disconnected?: boolean }> {
    const handle = this.getEffectiveAntigravityHandle()
    if (!handle) {
      return { ok: false, error: 'Antigravity 语言服务尚未建立连接', disconnected: true }
    }
    try {
      const res = await fetch(`http://${handle.address}/product.v1.ConversationService/${methodName}`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'connect-protocol-version': '1',
          'x-antigravity-csrf-token': handle.csrfToken,
        },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(timeoutMs),
      })
      const text = await res.text()
      if (!res.ok) {
        return { ok: false, error: text.slice(0, 200) || `HTTP ${String(res.status)}` }
      }
      let data: Record<string, unknown> = {}
      try {
        const parsed = JSON.parse(text) as unknown
        if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
          data = parsed as Record<string, unknown>
        }
      } catch {
        // empty or non-json
      }
      return { ok: true, data }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err)
      const lower = msg.toLowerCase()
      const disconnected = lower.includes('econnrefused') || lower.includes('fetch failed') || lower.includes('connect')
      if (disconnected) {
        this.invalidateAntigravityHandleIfSame(handle.address)
      }
      return { ok: false, error: msg, disconnected }
    }
  }

  /** 调用官方 `agentapi` 命令行接口直连运行中的 Antigravity 桌面端 Language Server。 */
  async callAntigravityAgentApi(
    args: string[],
    timeoutMs = 15_000,
  ): Promise<{ ok: boolean; data?: Record<string, unknown>; error?: string; disconnected?: boolean }> {
    const handle = this.getEffectiveAntigravityHandle()
    if (!handle) {
      return { ok: false, error: 'Antigravity 语言服务尚未建立连接', disconnected: true }
    }
    const target = resolveAntigravityAgentApiTarget(handle.agentApiExe)
    if (!target) {
      return { ok: false, error: '未找到本机 Antigravity agentapi 可执行文件' }
    }
    const fullArgs = [...target.prefixArgs, ...args]
    return await new Promise((resolveCall) => {
      execFile(
        target.file,
        fullArgs,
        {
          env: {
            ...process.env,
            ANTIGRAVITY_LS_ADDRESS: handle.address,
            ANTIGRAVITY_CSRF_TOKEN: handle.csrfToken,
          },
          timeout: timeoutMs,
          maxBuffer: 4 * 1024 * 1024,
          windowsHide: true,
        },
        (err, stdout, stderr) => {
          const outText = String(stdout ?? '').trim()
          const errText = String(stderr ?? '').trim()
          if (err) {
            const combined = errText || outText || err.message
            const lower = combined.toLowerCase()
            const disconnected =
              lower.includes('econnrefused')
              || lower.includes('connectex')
              || lower.includes('connection refused')
              || lower.includes('actively refused')
            if (disconnected) {
              this.invalidateAntigravityHandleIfSame(handle.address)
            }
            resolveCall({ ok: false, error: combined.slice(0, 300), disconnected })
            return
          }
          let data: Record<string, unknown> = {}
          if (outText) {
            try {
              const parsed = JSON.parse(outText) as unknown
              if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
                data = parsed as Record<string, unknown>
                if (typeof data.error === 'string' && data.error.trim() !== '') {
                  resolveCall({ ok: false, error: data.error.trim() })
                  return
                }
              }
            } catch {
              // non-json stdout
            }
          }
          resolveCall({ ok: true, data })
        },
      )
    })
  }

  isSessionRunningViaBridge(backend: BackendId, rawId: string): boolean {
    const key = `${backend}:${rawId}`
    const st = this.liveSessions.get(key)
    if (!st) return false
    if (Date.now() - st.updatedAt > LIVE_HOOK_TTL_MS) {
      this.liveSessions.delete(key)
      return false
    }
    return st.running
  }

  markSessionIdle(backend: BackendId, rawId: string): void {
    const key = `${backend}:${rawId}`
    this.liveSessions.set(key, { running: false, updatedAt: Date.now() })
  }

  getPendingApproval(backend: BackendId, rawId: string): BackendPendingAsk | null {
    return this.pendingApprovals.get(`${backend}:${rawId}`)?.ask ?? null
  }

  answerPendingApproval(backend: BackendId, rawId: string, askId: string, answers: Record<string, string>): boolean {
    const key = `${backend}:${rawId}`
    const pending = this.pendingApprovals.get(key)
    if (!pending) return false
    if (askId && pending.ask.askId !== askId) return false
    this.pendingApprovals.delete(key)
    clearTimeout(pending.timer)

    const val = (Object.values(answers)[0] ?? '').trim().toLowerCase()
    const denied = val === 'deny' || val.includes('拒绝') || val.includes('拦截')
    pending.resolve(
      denied
        ? { decision: 'deny', reason: '手机端已拒绝本次工具执行' }
        : { decision: 'allow' },
    )
    this.approvalListener?.(backend, rawId, null)
    return true
  }

  cancelPendingApproval(backend: BackendId, rawId: string): void {
    const key = `${backend}:${rawId}`
    const pending = this.pendingApprovals.get(key)
    if (!pending) return
    this.pendingApprovals.delete(key)
    clearTimeout(pending.timer)
    pending.resolve({ decision: 'deny', reason: '会话已在手机端中止' })
    this.approvalListener?.(backend, rawId, null)
  }

  isBridgePath(path: string): boolean {
    return (
      path === '/api/bridge/event'
      || path === '/api/bridge/approve'
      || path === '/api/bridge/ping'
      || path === '/api/bridge/heartbeat'
    )
  }

  async tryHandle(req: IncomingMessage, res: ServerResponse, path: string, method: string): Promise<boolean> {
    if (!this.isBridgePath(path)) return false

    if (!isStrictLoopbackRequest(req)) {
      send(res, 403, { error: 'bridge endpoint restricted to 127.0.0.1 loopback' })
      return true
    }

    const givenSecret = String(req.headers['x-agent-mobile-bridge-secret'] ?? '').trim()
    const expectedSecret = this.deps.getBridgeSecret()
    if (!givenSecret || !tokenMatches(givenSecret, expectedSecret)) {
      send(res, 401, { error: 'invalid bridge secret' })
      return true
    }

    if (path === '/api/bridge/ping' && method === 'GET') {
      const reqUrl = new URL(req.url ?? '/api/bridge/ping', 'http://127.0.0.1')
      const pingBackend = (reqUrl.searchParams.get('backend') ?? '').trim().toLowerCase()
      if (pingBackend) this.markBackendHeartbeat(pingBackend as BackendId)
      send(res, 200, { ok: true })
      return true
    }

    if (method !== 'POST') {
      send(res, 405, { error: 'method not allowed' })
      return true
    }

    let body: Record<string, unknown>
    try {
      body = await readJson(req, 256 * 1024)
    } catch {
      send(res, 400, { error: 'invalid json' })
      return true
    }

    this.captureLsFromBody(body)

    const backend = (typeof body.backend === 'string' && body.backend.trim() !== ''
      ? body.backend.trim().toLowerCase()
      : 'antigravity') as BackendId
    this.markBackendHeartbeat(backend)

    if (path === '/api/bridge/heartbeat') {
      send(res, 200, { ok: true, liveLs: this.hasLiveAntigravityLs() })
      return true
    }

    const rawId = pickFirstString(body, [
      'conversationId',
      'sessionId',
      'session_id',
      'threadId',
      'thread_id',
    ])
    const hookEvent = pickFirstString(body, [
      'hookEventName',
      'hook_event_name',
      'event',
      'type',
    ])

    if (!rawId) {
      send(res, 200, { ok: true, decision: 'allow' })
      return true
    }

    const tc = body.toolCall && typeof body.toolCall === 'object'
      ? (body.toolCall as Record<string, unknown>)
      : null
    const toolName = (typeof tc?.name === 'string' && tc.name.trim() !== '')
      ? tc.name.trim()
      : pickFirstString(body, ['toolName', 'tool_name'])
    const toolId = (typeof tc?.id === 'string' && tc.id.trim() !== '')
      ? tc.id.trim()
      : pickFirstString(body, ['toolId', 'tool_use_id', 'tool_id'])
    const rawToolInput = tc?.args !== undefined
      ? tc.args
      : (body.toolInput !== undefined ? body.toolInput : body.tool_input)
    const toolArgs = stringifyCompact(rawToolInput, 280)

    const lowerEvent = hookEvent.toLowerCase()
    const isStop = STOP_EVENTS.has(lowerEvent)
    const sessionKey = `${backend}:${rawId}`
    if (isStop) {
      this.liveSessions.set(sessionKey, { running: false, updatedAt: Date.now() })
      this.clearAbort(backend, rawId)
    } else if (hookEvent && lowerEvent !== 'sessionstart' && lowerEvent !== 'postinvocation') {
      // PostInvocation 在模型单次调用结束后触发（可能是最终答复前的收尾），不再续租 running 避免结束后卡“进行中”
      this.liveSessions.set(sessionKey, { running: true, toolName: toolName || undefined, updatedAt: Date.now() })
    }

    const ev: BridgeHookEvent = {
      backend,
      rawId,
      event: hookEvent,
      isStop,
      cwd: pickFirstString(body, ['cwd', 'directory']) || undefined,
      model: pickFirstString(body, ['modelName', 'model']) || undefined,
      toolId: toolId || undefined,
      toolName: toolName || undefined,
      toolInput: toolArgs || undefined,
      error: typeof body.error === 'string' ? body.error : undefined,
      terminationReason: pickFirstString(body, ['terminationReason', 'reason']) || undefined,
    }
    try {
      this.eventListener?.(ev)
    } catch {
      // isolate listener errors
    }

    const abortRequested = !isStop && this.isAbortRequested(backend, rawId)

    if (path === '/api/bridge/event') {
      send(res, 200, abortRequested ? { ok: true, abort: true, reason: '已在手机端中止本次执行' } : { ok: true })
      return true
    }

    if (abortRequested) {
      send(res, 200, { ok: true, gated: true, abort: true, decision: 'deny', reason: '已在手机端中止本次执行' })
      return true
    }

    // POST /api/bridge/approve — 仅在用户显式开启手机远程审批、非只读工具且手机可达时挂起等待
    const shouldGate =
      this.deps.isRemoteApprovalEnabled(backend)
      && this.deps.canRouteApprovalToPhone()
      && toolName !== ''
      && !BRIDGE_READ_ONLY_TOOLS.has(toolName.toLowerCase())

    if (!shouldGate) {
      send(res, 200, { ok: true, decision: 'allow', gated: false })
      return true
    }

    // 若同会话已有旧挂起请求，先安全放行旧请求
    const prev = this.pendingApprovals.get(sessionKey)
    if (prev) {
      clearTimeout(prev.timer)
      prev.resolve({ decision: 'allow' })
      this.pendingApprovals.delete(sessionKey)
    }

    const askId = `bridge-${randomUUID().slice(0, 8)}`
    const summaryText = toolArgs ? `${toolName}\n${toolArgs}` : toolName
    const ask: BackendPendingAsk = {
      askId,
      sessionId: formatSessionId(backend, rawId),
      createdAt: Date.now(),
      questions: [
        {
          header: `${backend.toUpperCase()} 远程工具审批`,
          question: `允许桌面端执行工具 ${summaryText} 吗？`,
          multiSelect: false,
          options: [
            { label: '允许执行', description: '立即放行本次工具调用', value: 'allow' },
            { label: '拒绝拦截', description: '阻止本次工具执行并返回原因', value: 'deny' },
          ],
        },
      ],
    }

    await record(this.deps.logFile, `BRIDGE approve waiting session=${ask.sessionId} tool=${toolName}`)

    const decisionResult = await new Promise<{ decision: 'allow' | 'deny'; reason?: string }>((resolveDecision) => {
      const timer = setTimeout(() => {
        this.pendingApprovals.delete(sessionKey)
        this.approvalListener?.(backend, rawId, null)
        resolveDecision({ decision: 'allow' })
      }, APPROVAL_TIMEOUT_MS)

      this.pendingApprovals.set(sessionKey, {
        ask,
        backend,
        rawId,
        resolve: resolveDecision,
        timer,
      })
      this.approvalListener?.(backend, rawId, ask)
    })

    await record(this.deps.logFile, `BRIDGE approve decided session=${ask.sessionId} decision=${decisionResult.decision}`)
    send(res, 200, { ok: true, gated: true, ...decisionResult })
    return true
  }

  dispose(): void {
    for (const p of this.pendingApprovals.values()) {
      clearTimeout(p.timer)
      p.resolve({ decision: 'allow' })
    }
    this.pendingApprovals.clear()
    this.liveSessions.clear()
  }
}
