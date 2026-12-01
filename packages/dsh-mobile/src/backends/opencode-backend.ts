/**
 * OpenCode 深度桥接后端适配器（`opencode serve` 本机无头守护进程 + ACP 双通道 + 桌面插件桥接）：
 * - 按需拉起并池化复用 `opencode serve --port 0 --hostname 127.0.0.1 --pure`（随机内存密码 Basic 鉴权 + 15 分钟空闲回收）；
 * - 通过守护 REST 接口毫秒级列出跨目录会话、拉取真实模型目录，并支持会话重命名、置顶、归档/恢复、分支与删除；
 * - 联动 `~/.config/opencode/plugins/agent-mobile-bridge.js` 实时接收桌面 TUI 事件与可选远程工具审批；
 * - 对话流式输出与历史重放保留标准 `AcpSessionBackend` 保底通道，任何时刻守护服务异常均可零感知回退。
 */
import type { ChildProcess } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { homedir } from 'node:os'
import type { BridgeBus, BridgeHookEvent } from '../bridge/bridge-bus.ts'
import { registerModelContextWindow } from '../context-usage.ts'
import { getExternalSessionMeta, patchExternalSessionMeta } from '../state.ts'
import { AcpSessionBackend, type AcpCliSpec } from './acp-backend.ts'
import { killProcessTree, resolveCliCommand, spawnCli } from './process-util.ts'
import {
  formatSessionId,
  type BackendAskState,
  type BackendCapabilities,
  type BackendModelOption,
  type BackendPendingAsk,
  type BackendSessionRow,
} from './types.ts'

export const OPENCODE_CAPABILITIES: BackendCapabilities = {
  listExistingSessions: true,
  historyReplay: true,
  streamDelta: true,
  approval: true,
  abort: true,
  images: true,
  files: false,
  modelSwitch: true,
  reasoningEffort: false,
  planMode: false,
  goalMode: false,
  compact: false,
  fork: true,
  archivePin: true,
  webConsole: false,
  renameSession: true,
  deleteSession: true,
}

const SERVE_IDLE_TTL_MS = 15 * 60 * 1000

export class OpenCodeBackend extends AcpSessionBackend {
  readonly id = 'opencode' as const
  readonly label = 'OpenCode'
  readonly capabilities = OPENCODE_CAPABILITIES

  private bridgeBus: BridgeBus | null = null
  private serveChild: ChildProcess | null = null
  private serveBase = ''
  private servePassword = ''
  private serveStartPromise: Promise<string | null> | null = null
  private serveLastUsedAt = 0
  private serveIdleTimer: ReturnType<typeof setInterval> | null = null

  attachBridgeBus(bus: BridgeBus | null): void {
    this.bridgeBus = bus
  }

  handleBridgeHookEvent(ev: BridgeHookEvent): void {
    if (!ev.rawId) return
    const cache = this.getOrCreateCache(ev.rawId, ev.cwd ? this.normalizeSessionCwd(ev.cwd) : homedir())
    cache.updatedAt = Date.now()
    if (ev.model) cache.model = ev.model

    if (ev.isStop) {
      const wasRunning = cache.running
      cache.running = false
      const failed = ev.event.includes('failed') || Boolean(ev.error)
      const interrupted = ev.event.includes('interrupted')
      this.emit(ev.rawId, { type: 'done', running: false })
      if (wasRunning || ev.event.startsWith('session.execution.')) {
        this.emitNotify(ev.rawId, 'done', failed ? 'error' : interrupted ? 'interrupted' : 'completed')
      }
      return
    }

    if (ev.event === 'permission.asked') {
      this.emitNotify(ev.rawId, 'asking')
      return
    }

    if (ev.event === 'PreToolUse' && ev.toolName) {
      cache.running = true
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

    if (ev.event === 'PostToolUse' && ev.toolName) {
      cache.running = true
      this.emit(ev.rawId, {
        type: 'tool',
        toolId: ev.toolId,
        toolName: ev.toolName,
        toolStatus: ev.error ? 'error' : 'done',
        running: true,
      })
      return
    }

    cache.running = true
    this.emit(ev.rawId, { type: 'status', running: true })
  }

  handleBridgeApprovalChanged(rawId: string, ask: BackendPendingAsk | null): void {
    this.emit(rawId, { type: 'ask', asking: ask !== null, ask })
    if (ask !== null) {
      this.emitNotify(rawId, 'asking')
    }
  }

  override isRunning(rawId: string): boolean {
    if (super.isRunning(rawId)) return true
    return this.bridgeBus?.isSessionRunningViaBridge('opencode', rawId) === true
  }

  override getAsk(rawId: string): BackendAskState {
    const bridgeAsk = this.bridgeBus?.getPendingApproval('opencode', rawId) ?? null
    if (bridgeAsk) return { pending: bridgeAsk }
    return super.getAsk(rawId)
  }

  override async answerAsk(rawId: string, askId: string, answers: Record<string, string>): Promise<boolean> {
    if (this.bridgeBus?.answerPendingApproval('opencode', rawId, askId, answers)) {
      return true
    }
    return await super.answerAsk(rawId, askId, answers)
  }

  protected resolveSpec(force = false): AcpCliSpec | null {
    const cli = resolveCliCommand('opencode', force)
    if (!cli) return null
    return { cli, args: ['acp', '--pure', '--cwd', homedir()] }
  }

  protected missingCliMessage(): string {
    return '本机未检测到 opencode 命令'
  }

  private serveAuthHeader(): string {
    const token = Buffer.from(`opencode:${this.servePassword}`, 'utf8').toString('base64')
    return `Basic ${token}`
  }

  private stopServeDaemon(): void {
    if (this.serveChild) {
      killProcessTree(this.serveChild)
      this.serveChild = null
    }
    this.serveBase = ''
    this.servePassword = ''
    this.serveStartPromise = null
  }

  private async ensureServeBase(): Promise<string | null> {
    if (this.serveBase && this.serveChild && this.serveChild.exitCode === null && !this.serveChild.killed) {
      this.serveLastUsedAt = Date.now()
      return this.serveBase
    }
    if (this.serveStartPromise) {
      return await this.serveStartPromise
    }
    const spec = this.ensureSpec()
    if (!spec) return null

    const startTask = new Promise<string | null>((resolveBase) => {
      const password = randomBytes(24).toString('base64url')
      const child = spawnCli(
        spec.cli,
        ['serve', '--port', '0', '--hostname', '127.0.0.1', '--pure'],
        {
          cwd: homedir(),
          env: { OPENCODE_SERVER_PASSWORD: password },
        },
      )
      this.serveChild = child
      this.servePassword = password
      this.serveLastUsedAt = Date.now()

      let settled = false
      let buf = ''
      const finish = (base: string | null): void => {
        if (settled) return
        settled = true
        clearTimeout(timer)
        if (!base) {
          killProcessTree(child)
          if (this.serveChild === child) {
            this.serveChild = null
            this.serveBase = ''
          }
        } else {
          this.serveBase = base
        }
        this.serveStartPromise = null
        resolveBase(base)
      }

      const inspectChunk = (chunk: Buffer): void => {
        buf += chunk.toString('utf8')
        const m = /http:\/\/127\.0\.0\.1:(\d+)/i.exec(buf)
        if (m) {
          finish(`http://127.0.0.1:${m[1]}`)
        }
      }

      const timer = setTimeout(() => finish(null), 6500)
      child.stdout?.on('data', inspectChunk)
      child.stderr?.on('data', inspectChunk)
      child.on('error', () => finish(null))
      child.on('exit', () => {
        if (this.serveChild === child) {
          this.serveChild = null
          this.serveBase = ''
        }
        finish(null)
      })

      if (!this.serveIdleTimer) {
        this.serveIdleTimer = setInterval(() => {
          const anyRunning = Array.from(this.sessions.values()).some((s) => s.running)
          if (!anyRunning && this.serveChild && Date.now() - this.serveLastUsedAt > SERVE_IDLE_TTL_MS) {
            this.stopServeDaemon()
          }
        }, 60_000)
        this.serveIdleTimer.unref?.()
      }
    })

    this.serveStartPromise = startTask
    return await startTask
  }

  private async serveFetchJson(
    path: string,
    init?: { method?: string; body?: Record<string, unknown>; timeoutMs?: number },
  ): Promise<{ ok: boolean; status: number; data: unknown }> {
    const base = await this.ensureServeBase()
    if (!base) return { ok: false, status: 503, data: null }
    this.serveLastUsedAt = Date.now()
    try {
      const headers: Record<string, string> = {
        authorization: this.serveAuthHeader(),
      }
      let bodyStr: string | undefined
      if (init?.body !== undefined) {
        headers['content-type'] = 'application/json'
        bodyStr = JSON.stringify(init.body)
      }
      const res = await fetch(`${base}${path}`, {
        method: init?.method ?? 'GET',
        headers,
        body: bodyStr,
        signal: AbortSignal.timeout(init?.timeoutMs ?? 6000),
      })
      const text = await res.text()
      let data: unknown = null
      if (text.trim() !== '') {
        try {
          data = JSON.parse(text)
        } catch {
          data = text
        }
      }
      return { ok: res.ok, status: res.status, data }
    } catch {
      return { ok: false, status: 502, data: null }
    }
  }

  override async listSessions(limit = 40, opts?: { includeArchived?: boolean }): Promise<BackendSessionRow[]> {
    const includeArchived = opts?.includeArchived === true
    const serveRes = await this.serveFetchJson(`/session?limit=${String(Math.max(limit * 3, 80))}`)
    if (serveRes.ok && Array.isArray(serveRes.data)) {
      const activeRows: BackendSessionRow[] = []
      const archivedRows: BackendSessionRow[] = []
      const seen = new Set<string>()
      const home = homedir()

      for (const raw of serveRes.data as unknown[]) {
        if (!raw || typeof raw !== 'object') continue
        const item = raw as Record<string, unknown>
        const rawId = typeof item.id === 'string' ? item.id.trim() : ''
        if (!rawId || seen.has(rawId)) continue
        seen.add(rawId)

        const meta = getExternalSessionMeta('opencode', rawId)
        if (meta.deleted) continue

        const timeObj = item.time && typeof item.time === 'object' ? (item.time as Record<string, unknown>) : null
        const nativeArchived = typeof timeObj?.archived === 'number' && timeObj.archived > 0
        const archived = meta.archived !== undefined ? meta.archived : nativeArchived
        if (archived && !includeArchived) continue

        const rawTitle = typeof item.title === 'string' && item.title.trim() !== ''
          ? item.title.trim()
          : this.defaultSessionTitle(false)
        const title = meta.title || rawTitle
        const rawDir = typeof item.directory === 'string' && item.directory.trim() !== ''
          ? this.normalizeSessionCwd(item.directory)
          : home
        const updatedAt = typeof timeObj?.updated === 'number' && timeObj.updated > 0
          ? timeObj.updated
          : (typeof timeObj?.created === 'number' && timeObj.created > 0 ? timeObj.created : Date.now())

        const modelObj = item.model && typeof item.model === 'object' ? (item.model as Record<string, unknown>) : null
        const providerId = typeof modelObj?.providerID === 'string' && modelObj.providerID ? modelObj.providerID : 'opencode'
        const modelId = typeof modelObj?.id === 'string' ? modelObj.id : ''
        const fullModel = modelId ? (providerId !== 'opencode' ? `${providerId}/${modelId}` : modelId) : ''

        const cache = this.getOrCreateCache(rawId, rawDir, title)
        cache.title = title
        cache.cwd = rawDir
        if (updatedAt > 0) cache.updatedAt = updatedAt
        if (fullModel && !cache.model) cache.model = fullModel

        const row: BackendSessionRow = {
          id: formatSessionId('opencode', rawId),
          rawId,
          backend: 'opencode',
          title,
          cwd: rawDir,
          updatedAt: cache.updatedAt,
          running: this.isRunning(rawId),
          asking: this.getAsk(rawId).pending !== null,
          archived,
          pinned: meta.pinned === true,
          model: cache.model ? { provider: providerId, model: cache.model, reasoningEffort: '' } : null,
        }
        if (archived) archivedRows.push(row)
        else activeRows.push(row)
      }

      for (const cache of this.sessions.values()) {
        if (seen.has(cache.rawId)) continue
        const meta = getExternalSessionMeta('opencode', cache.rawId)
        if (meta.deleted) continue
        const archived = meta.archived === true
        if (archived && !includeArchived) continue
        const row: BackendSessionRow = {
          id: formatSessionId('opencode', cache.rawId),
          rawId: cache.rawId,
          backend: 'opencode',
          title: meta.title || cache.title,
          cwd: cache.cwd,
          updatedAt: cache.updatedAt,
          running: this.isRunning(cache.rawId),
          asking: this.getAsk(cache.rawId).pending !== null,
          archived,
          pinned: meta.pinned === true,
          model: cache.model ? { provider: 'opencode', model: cache.model, reasoningEffort: '' } : null,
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

    const fallback = await super.listSessions(limit)
    return fallback.filter((row) => {
      const meta = getExternalSessionMeta('opencode', row.rawId)
      if (meta.deleted) return false
      if (meta.title) row.title = meta.title
      row.pinned = meta.pinned === true
      row.archived = meta.archived === true
      return includeArchived || !row.archived
    })
  }

  /** 快速通过 CLI 列出本机历史会话（当守护服务与 ACP 均未初始化时兜底）。 */
  protected override async listViaCliFallback(limit: number): Promise<Array<Record<string, unknown>>> {
    const spec = this.ensureSpec()
    if (!spec) return []
    return await new Promise((resolveList) => {
      let out = ''
      let done = false
      const finish = (rows: Array<Record<string, unknown>>): void => {
        if (done) return
        done = true
        clearTimeout(timer)
        resolveList(rows)
      }
      const child = spawnCli(spec.cli, ['session', 'list', '--format', 'json', '-n', String(limit)])
      const timer = setTimeout(() => {
        killProcessTree(child)
        finish([])
      }, 10_000)
      child.stdout?.on('data', (d: Buffer) => {
        out += d.toString('utf8')
      })
      child.on('error', () => finish([]))
      child.on('exit', () => {
        try {
          const parsed = JSON.parse(out.trim())
          if (Array.isArray(parsed)) {
            finish(parsed.filter((x): x is Record<string, unknown> => x !== null && typeof x === 'object'))
            return
          }
        } catch {
          // ignore
        }
        finish([])
      })
    })
  }

  protected override async listModelsViaCliFallback(): Promise<BackendModelOption[]> {
    const serveRes = await this.serveFetchJson('/config/providers')
    if (serveRes.ok && serveRes.data && typeof serveRes.data === 'object') {
      const root = serveRes.data as Record<string, unknown>
      const providers = Array.isArray(root.providers) ? root.providers : []
      const out: BackendModelOption[] = []
      const seen = new Set<string>()
      for (const p of providers) {
        if (!p || typeof p !== 'object') continue
        const po = p as Record<string, unknown>
        const pid = typeof po.id === 'string' && po.id ? po.id : 'opencode'
        const pName = typeof po.name === 'string' && po.name ? po.name : pid
        const modelsRaw = po.models
        const modelEntries: Array<Record<string, unknown>> = Array.isArray(modelsRaw)
          ? modelsRaw.filter((x): x is Record<string, unknown> => x !== null && typeof x === 'object')
          : modelsRaw && typeof modelsRaw === 'object'
            ? Object.entries(modelsRaw as Record<string, unknown>).map(([k, v]) =>
                (v && typeof v === 'object' ? { id: k, ...(v as Record<string, unknown>) } : { id: k }))
            : []
        for (const m of modelEntries) {
          const mid = typeof m.id === 'string' ? m.id : ''
          if (!mid) continue
          const fullId = `${pid}/${mid}`
          if (seen.has(fullId)) continue
          seen.add(fullId)
          const mName = typeof m.name === 'string' && m.name ? `${m.name} (${pName})` : fullId
          const limitObj = m.limit && typeof m.limit === 'object' ? (m.limit as Record<string, unknown>) : null
          const ctxLimit = Number(limitObj?.context ?? 0)
          if (Number.isFinite(ctxLimit) && ctxLimit > 0) {
            registerModelContextWindow(fullId, ctxLimit)
            registerModelContextWindow(mid, ctxLimit)
          }
          out.push({ id: fullId, name: mName, provider: pid })
        }
      }
      if (out.length > 0) return out
    }

    const spec = this.ensureSpec()
    if (!spec) return []
    return await new Promise<BackendModelOption[]>((resolveModels) => {
      let out = ''
      let done = false
      const finish = (items: BackendModelOption[]): void => {
        if (done) return
        done = true
        clearTimeout(timer)
        resolveModels(items)
      }
      const child = spawnCli(spec.cli, ['models'])
      const timer = setTimeout(() => {
        killProcessTree(child)
        finish([])
      }, 8000)
      child.stdout?.on('data', (d: Buffer) => {
        out += d.toString('utf8')
      })
      child.on('error', () => finish([]))
      child.on('exit', () => {
        const items: BackendModelOption[] = []
        for (const line of out.split(/\r?\n/)) {
          const id = line.trim()
          if (!id || id.includes(' ') || !id.includes('/')) continue
          const [prov] = id.split('/')
          items.push({ id, name: id, provider: prov || 'opencode' })
        }
        finish(items)
      })
    })
  }

  override async abort(rawId: string): Promise<boolean> {
    this.bridgeBus?.cancelPendingApproval('opencode', rawId)
    void this.serveFetchJson(`/session/${encodeURIComponent(rawId)}/abort`, { method: 'POST', body: {} })
    return await super.abort(rawId)
  }

  async renameSession(rawId: string, title: string): Promise<boolean> {
    const clean = title.trim()
    if (!clean) return false
    await this.serveFetchJson(`/session/${encodeURIComponent(rawId)}`, {
      method: 'PATCH',
      body: { title: clean },
    })
    patchExternalSessionMeta('opencode', rawId, { title: clean })
    const cache = this.sessions.get(rawId)
    if (cache) cache.title = clean
    return true
  }

  async archiveSession(rawId: string, archived: boolean): Promise<boolean> {
    await this.serveFetchJson(`/session/${encodeURIComponent(rawId)}`, {
      method: 'PATCH',
      body: { time: { archived: archived ? Date.now() : 0 } },
    })
    patchExternalSessionMeta('opencode', rawId, { archived })
    return true
  }

  async pinSession(rawId: string, pinned: boolean): Promise<boolean> {
    patchExternalSessionMeta('opencode', rawId, { pinned })
    return true
  }

  async deleteSession(rawId: string): Promise<boolean> {
    await this.abort(rawId).catch(() => false)
    const delRes = await this.serveFetchJson(`/session/${encodeURIComponent(rawId)}`, {
      method: 'DELETE',
    })
    if (!delRes.ok) {
      const spec = this.ensureSpec()
      if (spec) {
        await new Promise<void>((resolveDel) => {
          const child = spawnCli(spec.cli, ['session', 'delete', rawId])
          const timer = setTimeout(() => {
            killProcessTree(child)
            resolveDel()
          }, 6000)
          child.on('exit', () => {
            clearTimeout(timer)
            resolveDel()
          })
          child.on('error', () => {
            clearTimeout(timer)
            resolveDel()
          })
        })
      }
    }
    this.sessions.delete(rawId)
    patchExternalSessionMeta('opencode', rawId, { deleted: true, pinned: false, archived: false })
    return true
  }

  async forkSession(rawId: string): Promise<string> {
    const res = await this.serveFetchJson(`/session/${encodeURIComponent(rawId)}/fork`, {
      method: 'POST',
      body: {},
      timeoutMs: 10_000,
    })
    if (!res.ok || !res.data || typeof res.data !== 'object') return ''
    const data = res.data as Record<string, unknown>
    const childId = typeof data.id === 'string' ? data.id.trim() : ''
    if (!childId) return ''
    const title = typeof data.title === 'string' && data.title.trim() !== ''
      ? data.title.trim()
      : `${this.sessions.get(rawId)?.title || 'OpenCode 会话'} (分支)`
    const dir = typeof data.directory === 'string' && data.directory.trim() !== ''
      ? this.normalizeSessionCwd(data.directory)
      : (this.sessions.get(rawId)?.cwd || homedir())
    const cache = this.getOrCreateCache(childId, dir, title)
    cache.updatedAt = Date.now()
    return formatSessionId('opencode', childId)
  }

  override dispose(): void {
    if (this.serveIdleTimer) {
      clearInterval(this.serveIdleTimer)
      this.serveIdleTimer = null
    }
    this.stopServeDaemon()
    super.dispose()
  }
}
