/**
 * DevEco Code（华为鸿蒙终端 AI Agent，`@deveco/deveco-code`）内置后端适配器：
 * - 基于实测确认的 `deveco serve`（本地无头 HTTP 守护，Basic 鉴权 `deveco:<password>`）+ `deveco acp`（ACP v1 stdio）双通道；
 * - 可选兼容 `~/.dsh/deveco-acp.json` 或 `DEVECO_ACP_URL` 环境变量直连外部 DevEco Studio ACP 端点；
 * - 支持全目录会话发现（聚合 `/project` 工作区）、模型目录拉取与上下文窗口注册、重命名/归档/置顶/分支/删除与实时流式对话。
 */
import type { ChildProcess } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import type { BridgeBus, BridgeHookEvent } from '../bridge/bridge-bus.ts'
import { registerModelContextWindow } from '../context-usage.ts'
import { dshHome, getExternalSessionMeta, patchExternalSessionMeta } from '../state.ts'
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

export const DEVECO_CAPABILITIES: BackendCapabilities = {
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

interface ExternalEndpointCfg {
  baseUrl: string
  username: string
  password: string
}

export class DevecoBackend extends AcpSessionBackend {
  readonly id = 'deveco' as const
  readonly label = 'DevEco Code'
  readonly capabilities = DEVECO_CAPABILITIES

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
    return this.bridgeBus?.isSessionRunningViaBridge('deveco', rawId) === true
  }

  override getAsk(rawId: string): BackendAskState {
    const bridgeAsk = this.bridgeBus?.getPendingApproval('deveco', rawId) ?? null
    if (bridgeAsk) return { pending: bridgeAsk }
    return super.getAsk(rawId)
  }

  override async answerAsk(rawId: string, askId: string, answers: Record<string, string>): Promise<boolean> {
    if (this.bridgeBus?.answerPendingApproval('deveco', rawId, askId, answers)) {
      return true
    }
    return await super.answerAsk(rawId, askId, answers)
  }

  protected resolveSpec(force = false): AcpCliSpec | null {
    const cli = resolveCliCommand('deveco', force)
    if (!cli) return null
    return { cli, args: ['acp', '--pure', '--cwd', homedir()] }
  }

  protected missingCliMessage(): string {
    return '本机未检测到 deveco 命令（请先运行 npm install -g @deveco/deveco-code 并执行 deveco auth login）'
  }

  private readExternalEndpointConfig(): ExternalEndpointCfg | null {
    const envUrl = (process.env.DEVECO_ACP_URL ?? '').trim()
    const envUser = (process.env.DEVECO_ACP_USERNAME ?? '').trim()
    const envPass = (process.env.DEVECO_ACP_PASSWORD ?? '').trim()
    if (envUrl && envUser && envPass) {
      return { baseUrl: envUrl.replace(/\/+$/, ''), username: envUser, password: envPass }
    }
    const cfgPath = join(dshHome(), 'deveco-acp.json')
    if (!existsSync(cfgPath)) return null
    try {
      const raw = JSON.parse(readFileSync(cfgPath, 'utf8')) as Record<string, unknown>
      const url = typeof raw.url === 'string' ? raw.url.trim() : ''
      const username = typeof raw.username === 'string' ? raw.username.trim() : ''
      const password = typeof raw.password === 'string' ? raw.password.trim() : ''
      if (url && username && password) {
        return { baseUrl: url.replace(/\/+$/, ''), username, password }
      }
    } catch {
      // ignore malformed config
    }
    return null
  }

  private authHeaderOf(username: string, password: string): string {
    const token = Buffer.from(`${username}:${password}`, 'utf8').toString('base64')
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

  private async ensureServeTarget(): Promise<{ baseUrl: string; authHeader: string } | null> {
    const ext = this.readExternalEndpointConfig()
    if (ext) {
      return { baseUrl: ext.baseUrl, authHeader: this.authHeaderOf(ext.username, ext.password) }
    }
    if (this.serveBase && this.serveChild && this.serveChild.exitCode === null && !this.serveChild.killed) {
      this.serveLastUsedAt = Date.now()
      return { baseUrl: this.serveBase, authHeader: this.authHeaderOf('deveco', this.servePassword) }
    }
    if (this.serveStartPromise) {
      const base = await this.serveStartPromise
      return base ? { baseUrl: base, authHeader: this.authHeaderOf('deveco', this.servePassword) } : null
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
          env: {
            DEVECO_SERVER_PASSWORD: password,
            OPENCODE_SERVER_PASSWORD: password,
          },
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

      const timer = setTimeout(() => finish(null), 7000)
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
    const base = await startTask
    return base ? { baseUrl: base, authHeader: this.authHeaderOf('deveco', this.servePassword) } : null
  }

  private async serveFetchJson(
    path: string,
    init?: { method?: string; body?: Record<string, unknown>; timeoutMs?: number },
  ): Promise<{ ok: boolean; status: number; data: unknown }> {
    const target = await this.ensureServeTarget()
    if (!target) return { ok: false, status: 503, data: null }
    this.serveLastUsedAt = Date.now()
    try {
      const headers: Record<string, string> = {
        authorization: target.authHeader,
      }
      let bodyStr: string | undefined
      if (init?.body !== undefined) {
        headers['content-type'] = 'application/json'
        bodyStr = JSON.stringify(init.body)
      }
      const res = await fetch(`${target.baseUrl}${path}`, {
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
    const rawItems: unknown[] = []
    const serveRes = await this.serveFetchJson(`/session?limit=${String(Math.max(limit * 3, 80))}`)
    if (serveRes.ok && Array.isArray(serveRes.data)) {
      rawItems.push(...(serveRes.data as unknown[]))
      // 同步聚合 /project 下的所有已登记工程工作区会话，避免跨目录漏列
      const projRes = await this.serveFetchJson('/project')
      if (projRes.ok && Array.isArray(projRes.data)) {
        const dirs: string[] = []
        for (const p of projRes.data as unknown[]) {
          if (!p || typeof p !== 'object') continue
          const wt = typeof (p as Record<string, unknown>).worktree === 'string'
            ? String((p as Record<string, unknown>).worktree).trim()
            : ''
          if (wt && !dirs.includes(wt)) dirs.push(wt)
        }
        const extraLists = await Promise.all(
          dirs.slice(0, 12).map((dir) =>
            this.serveFetchJson(`/session?limit=${String(Math.max(limit, 30))}&directory=${encodeURIComponent(dir)}`),
          ),
        )
        for (const extra of extraLists) {
          if (extra.ok && Array.isArray(extra.data)) {
            rawItems.push(...(extra.data as unknown[]))
          }
        }
      }

      const activeRows: BackendSessionRow[] = []
      const archivedRows: BackendSessionRow[] = []
      const seen = new Set<string>()
      const home = homedir()

      for (const raw of rawItems) {
        if (!raw || typeof raw !== 'object') continue
        const item = raw as Record<string, unknown>
        const rawId = typeof item.id === 'string' ? item.id.trim() : ''
        if (!rawId || seen.has(rawId)) continue
        seen.add(rawId)

        const meta = getExternalSessionMeta('deveco', rawId)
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
        const providerId = typeof modelObj?.providerID === 'string' && modelObj.providerID ? modelObj.providerID : 'deveco'
        const modelId = typeof modelObj?.id === 'string' ? modelObj.id : ''
        const fullModel = modelId ? (providerId !== 'deveco' ? `${providerId}/${modelId}` : modelId) : ''

        const cache = this.getOrCreateCache(rawId, rawDir, title)
        cache.title = title
        cache.cwd = rawDir
        if (updatedAt > 0) cache.updatedAt = updatedAt
        if (fullModel && !cache.model) cache.model = fullModel

        const row: BackendSessionRow = {
          id: formatSessionId('deveco', rawId),
          rawId,
          backend: 'deveco',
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
        const meta = getExternalSessionMeta('deveco', cache.rawId)
        if (meta.deleted) continue
        const archived = meta.archived === true
        if (archived && !includeArchived) continue
        const row: BackendSessionRow = {
          id: formatSessionId('deveco', cache.rawId),
          rawId: cache.rawId,
          backend: 'deveco',
          title: meta.title || cache.title,
          cwd: cache.cwd,
          updatedAt: cache.updatedAt,
          running: this.isRunning(cache.rawId),
          asking: this.getAsk(cache.rawId).pending !== null,
          archived,
          pinned: meta.pinned === true,
          model: cache.model ? { provider: 'deveco', model: cache.model, reasoningEffort: '' } : null,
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
      const meta = getExternalSessionMeta('deveco', row.rawId)
      if (meta.deleted) return false
      if (meta.title) row.title = meta.title
      row.pinned = meta.pinned === true
      row.archived = meta.archived === true
      return includeArchived || !row.archived
    })
  }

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
        const pid = typeof po.id === 'string' && po.id ? po.id : 'deveco'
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
          items.push({ id, name: id, provider: prov || 'deveco' })
        }
        finish(items)
      })
    })
  }

  override async abort(rawId: string): Promise<boolean> {
    this.bridgeBus?.cancelPendingApproval('deveco', rawId)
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
    patchExternalSessionMeta('deveco', rawId, { title: clean })
    const cache = this.sessions.get(rawId)
    if (cache) cache.title = clean
    return true
  }

  async archiveSession(rawId: string, archived: boolean): Promise<boolean> {
    await this.serveFetchJson(`/session/${encodeURIComponent(rawId)}`, {
      method: 'PATCH',
      body: { time: { archived: archived ? Date.now() : 0 } },
    })
    patchExternalSessionMeta('deveco', rawId, { archived })
    return true
  }

  async pinSession(rawId: string, pinned: boolean): Promise<boolean> {
    patchExternalSessionMeta('deveco', rawId, { pinned })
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
    patchExternalSessionMeta('deveco', rawId, { deleted: true, pinned: false, archived: false })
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
      : `${this.sessions.get(rawId)?.title || 'DevEco Code 会话'} (分支)`
    const dir = typeof data.directory === 'string' && data.directory.trim() !== ''
      ? this.normalizeSessionCwd(data.directory)
      : (this.sessions.get(rawId)?.cwd || homedir())
    const cache = this.getOrCreateCache(childId, dir, title)
    cache.updatedAt = Date.now()
    return formatSessionId('deveco', childId)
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
