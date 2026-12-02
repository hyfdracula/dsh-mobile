/**
 * OpenClaw 内置后端适配器（`openclaw acp` 实时流式主通道 + `~/.openclaw` 磁盘转录直读 + `openclaw gateway call` 管理兜底）：
 * - 通过官方 `openclaw acp`（ACP v1 over stdio）复用本机已鉴权的 OpenClaw Gateway，无需额外设备配对审批；
 * - 直接读取 `~/.openclaw/openclaw.json` 与 `~/.openclaw/agents/<agentId>/sessions/` 毫秒级列出全部跨渠道会话、
 *   还原完整对话历史与真实上下文/Token 统计；
 * - 若既有非 ACP 会话键无法通过 ACP `session/load` 绑定，自动无感降级至 `openclaw gateway call chat.send` 并跟踪磁盘转录落盘；
 * - 支持会话重命名、置顶、归档/恢复、删除、模型目录拉取与中止运行。
 */
import { randomUUID } from 'node:crypto'
import { createConnection } from 'node:net'
import { saveMobileFiles } from '../outbox.ts'
import { getExternalSessionMeta, patchExternalSessionMeta } from '../state.ts'
import type { ChatMessage } from '../transcript.ts'
import { AcpSessionBackend, type AcpCliSpec } from './acp-backend.ts'
import {
  listOpenClawDiskSessions,
  readOpenClawConfig,
  readOpenClawTranscript,
  type OpenClawDiskSession,
} from './openclaw-store.ts'
import { probeCliVersion, resolveCliCommand, spawnCli } from './process-util.ts'
import {
  formatSessionId,
  type BackendCapabilities,
  type BackendImageInput,
  type BackendMessagesResult,
  type BackendModelOption,
  type BackendProbeResult,
  type BackendSessionRow,
} from './types.ts'

export const OPENCLAW_CAPABILITIES: BackendCapabilities = {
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
  fork: false,
  archivePin: true,
  webConsole: false,
  renameSession: true,
  deleteSession: true,
}

const MODELS_CACHE_TTL_MS = 5 * 60 * 1000
const GW_LIST_CACHE_TTL_MS = 8 * 1000
const CLI_CALL_TIMEOUT_MS = 12_000
const GW_TURN_POLL_MS = 900
const GW_TURN_MAX_MS = 10 * 60 * 1000

function isPortListening(port: number, host = '127.0.0.1', timeoutMs = 450): Promise<boolean> {
  return new Promise((resolve) => {
    const sock = createConnection({ host, port })
    let settled = false
    const finish = (ok: boolean): void => {
      if (settled) return
      settled = true
      try {
        sock.destroy()
      } catch {
        // ignore
      }
      resolve(ok)
    }
    sock.setTimeout(timeoutMs)
    sock.once('connect', () => finish(true))
    sock.once('timeout', () => finish(false))
    sock.once('error', () => finish(false))
  })
}

function runOpenClawCli(args: string[], timeoutMs = CLI_CALL_TIMEOUT_MS): Promise<{ ok: boolean; stdout: string; stderr: string }> {
  const cli = resolveCliCommand('openclaw', false)
  if (!cli) {
    return Promise.resolve({ ok: false, stdout: '', stderr: 'openclaw CLI not found' })
  }
  return new Promise((resolve) => {
    const child = spawnCli(cli, args)
    child.stdin?.end()
    let stdout = ''
    let stderr = ''
    let done = false
    const timer = setTimeout(() => {
      if (done) return
      done = true
      try {
        child.kill()
      } catch {
        // ignore
      }
      resolve({ ok: false, stdout, stderr: stderr || 'timeout' })
    }, timeoutMs)

    child.stdout?.on('data', (chunk: Buffer) => {
      stdout += chunk.toString('utf8')
    })
    child.stderr?.on('data', (chunk: Buffer) => {
      stderr += chunk.toString('utf8')
    })
    child.once('error', (err) => {
      if (done) return
      done = true
      clearTimeout(timer)
      resolve({ ok: false, stdout, stderr: err.message })
    })
    child.once('close', (code) => {
      if (done) return
      done = true
      clearTimeout(timer)
      resolve({ ok: code === 0, stdout, stderr })
    })
  })
}

function parseJsonFromStdout(raw: string): unknown {
  const trimmed = raw.trim()
  if (!trimmed) return null
  try {
    return JSON.parse(trimmed)
  } catch {
    const firstBrace = trimmed.indexOf('{')
    const firstBracket = trimmed.indexOf('[')
    let start = -1
    if (firstBrace >= 0 && firstBracket >= 0) start = Math.min(firstBrace, firstBracket)
    else start = Math.max(firstBrace, firstBracket)
    if (start < 0) return null
    try {
      return JSON.parse(trimmed.slice(start))
    } catch {
      return null
    }
  }
}

export class OpenClawBackend extends AcpSessionBackend {
  readonly id = 'openclaw' as const
  readonly label = 'OpenClaw'
  readonly capabilities = OPENCLAW_CAPABILITIES

  private readonly lastTurnStatusBySession = new Map<string, string>()
  private readonly phoneTurnBuffer = new Map<string, Array<{ role: 'user' | 'assistant'; text: string; time: number }>>()
  private readonly gwTurnTimers = new Map<string, ReturnType<typeof setInterval>>()
  private modelsCache: { at: number; items: BackendModelOption[] } | null = null
  private gwSessionsCache: { at: number; rows: Array<Record<string, unknown>> } | null = null

  protected resolveSpec(force = false): AcpCliSpec | null {
    const cli = resolveCliCommand('openclaw', force)
    if (!cli) return null
    return { cli, args: ['acp'] }
  }

  protected missingCliMessage(): string {
    return '电脑未检测到 openclaw 命令（请确认已安装 OpenClaw CLI 并加入 PATH）'
  }

  protected override onPhoneTurnMessage(rawId: string, msg: ChatMessage): void {
    const text = msg.text.trim()
    if (!text) return
    const list = this.phoneTurnBuffer.get(rawId) ?? []
    list.push({ role: msg.role, text, time: msg.time || Date.now() })
    if (list.length > 24) list.splice(0, list.length - 24)
    this.phoneTurnBuffer.set(rawId, list)
  }

  protected override emitNotify(rawId: string, kind: 'done' | 'asking', status?: string): void {
    if (kind === 'done') {
      this.lastTurnStatusBySession.set(rawId, status || 'completed')
    }
    super.emitNotify(rawId, kind, status)
  }

  getLastTurnStatus(rawId: string): string | null {
    return this.lastTurnStatusBySession.get(rawId) ?? 'completed'
  }

  override async probe(force = false): Promise<BackendProbeResult> {
    const cli = resolveCliCommand('openclaw', force)
    if (!cli) {
      return {
        installed: false,
        version: '',
        binaryPath: '',
        error: this.missingCliMessage(),
      }
    }
    const ver = await probeCliVersion(cli, force)
    const cfg = readOpenClawConfig()
    const gwUp = await isPortListening(cfg.gatewayPort)
    const cleanVer = ver || 'installed'
    const displayVer = gwUp ? `${cleanVer} · Gateway :${String(cfg.gatewayPort)}` : `${cleanVer} · 网关未启动`
    return {
      installed: true,
      version: displayVer,
      binaryPath: cli.displayPath,
    }
  }

  private async fetchGatewaySessionsIfOnline(): Promise<Array<Record<string, unknown>>> {
    if (this.gwSessionsCache && Date.now() - this.gwSessionsCache.at < GW_LIST_CACHE_TTL_MS) {
      return this.gwSessionsCache.rows
    }
    const cfg = readOpenClawConfig()
    if (!(await isPortListening(cfg.gatewayPort))) {
      return []
    }
    const res = await runOpenClawCli(['gateway', 'call', 'sessions.list', '--json', '--params', '{"limit":60}'], 6000)
    if (!res.ok) return []
    const parsed = parseJsonFromStdout(res.stdout)
    const arr = Array.isArray(parsed)
      ? parsed
      : parsed && typeof parsed === 'object' && Array.isArray((parsed as Record<string, unknown>).sessions)
        ? ((parsed as Record<string, unknown>).sessions as unknown[])
        : []
    const rows = arr.filter((x): x is Record<string, unknown> => Boolean(x && typeof x === 'object'))
    this.gwSessionsCache = { at: Date.now(), rows }
    return rows
  }

  override async listSessions(limit = 50, opts?: { includeArchived?: boolean }): Promise<BackendSessionRow[]> {
    const includeArchived = opts?.includeArchived === true
    const cfg = readOpenClawConfig()
    const byRaw = new Map<string, BackendSessionRow>()

    const diskRows: OpenClawDiskSession[] = listOpenClawDiskSessions(Math.max(limit * 2, 60))
    for (const d of diskRows) {
      const meta = getExternalSessionMeta('openclaw', d.rawId)
      if (meta?.deleted === true) continue
      const cache = this.sessions.get(d.rawId)
      const archived = meta?.archived === true
      const pinned = meta?.pinned === true
      if (!includeArchived && archived) continue
      const title = meta?.title || d.title || cache?.title || 'OpenClaw 会话'
      byRaw.set(d.rawId, {
        id: formatSessionId('openclaw', d.rawId),
        rawId: d.rawId,
        backend: 'openclaw',
        title,
        cwd: d.cwd || cache?.cwd || cfg.defaultWorkspace,
        updatedAt: Math.max(d.updatedAt, cache?.updatedAt ?? 0),
        running: cache?.running === true,
        asking: Boolean(cache?.pendingAsk),
        archived,
        pinned,
        preview: d.preview || undefined,
        model: d.model ? { provider: d.provider || 'openclaw', model: d.model, reasoningEffort: '' } : null,
      })
    }

    // 合并 Gateway 在线会话（覆盖尚无本地 .jsonl 的新会话）
    const gwRows = await this.fetchGatewaySessionsIfOnline()
    for (const r of gwRows) {
      const rawId = String(r.key ?? r.sessionKey ?? r.sessionId ?? r.id ?? '').trim()
      if (!rawId) continue
      const meta = getExternalSessionMeta('openclaw', rawId)
      if (meta?.deleted === true) continue
      const archived = meta?.archived === true
      const pinned = meta?.pinned === true
      if (!includeArchived && archived) continue
      const updated = Number(r.updatedAt ?? r.lastActiveAt ?? 0) || Date.now()
      const existing = byRaw.get(rawId)
      if (existing) {
        if (updated > existing.updatedAt) existing.updatedAt = updated
        if (!existing.title && typeof r.label === 'string' && r.label.trim()) {
          existing.title = r.label.trim()
        }
        continue
      }
      const cache = this.sessions.get(rawId)
      const title = meta?.title
        || (typeof r.label === 'string' && r.label.trim() ? r.label.trim() : '')
        || (typeof r.displayName === 'string' && r.displayName.trim() ? r.displayName.trim() : '')
        || cache?.title
        || rawId.slice(0, 40)
      const modelStr = typeof r.model === 'string' ? r.model.trim() : cfg.defaultModel
      byRaw.set(rawId, {
        id: formatSessionId('openclaw', rawId),
        rawId,
        backend: 'openclaw',
        title,
        cwd: cache?.cwd || cfg.defaultWorkspace,
        updatedAt: Math.max(updated, cache?.updatedAt ?? 0),
        running: cache?.running === true,
        asking: Boolean(cache?.pendingAsk),
        archived,
        pinned,
        model: modelStr ? { provider: 'openclaw', model: modelStr, reasoningEffort: '' } : null,
      })
    }

    // 合并仅存在于当前内存的 ACP 新建会话
    for (const cache of this.sessions.values()) {
      const meta = getExternalSessionMeta('openclaw', cache.rawId)
      if (meta?.deleted === true) continue
      const archived = meta?.archived === true
      const pinned = meta?.pinned === true
      if (!includeArchived && archived) continue
      const existing = byRaw.get(cache.rawId)
      if (existing) {
        existing.running = existing.running || cache.running
        existing.asking = existing.asking || Boolean(cache.pendingAsk)
        if (cache.updatedAt > existing.updatedAt) existing.updatedAt = cache.updatedAt
        continue
      }
      const lastMsg = cache.messages.length > 0 ? cache.messages[cache.messages.length - 1] : undefined
      byRaw.set(cache.rawId, {
        id: formatSessionId('openclaw', cache.rawId),
        rawId: cache.rawId,
        backend: 'openclaw',
        title: meta?.title || cache.title || 'OpenClaw 新会话',
        cwd: cache.cwd || cfg.defaultWorkspace,
        updatedAt: cache.updatedAt,
        running: cache.running,
        asking: Boolean(cache.pendingAsk),
        archived,
        pinned,
        preview: lastMsg?.text ? lastMsg.text.replace(/\s+/g, ' ').trim().slice(0, 120) : undefined,
        model: cache.model ? { provider: 'openclaw', model: cache.model, reasoningEffort: '' } : null,
      })
    }

    const out = Array.from(byRaw.values())
    out.sort((a, b) => b.updatedAt - a.updatedAt)
    return out.slice(0, Math.max(1, limit))
  }

  private mergePhoneBuffer(rawId: string, base: ChatMessage[]): ChatMessage[] {
    const buf = this.phoneTurnBuffer.get(rawId)
    if (!buf || buf.length === 0) return base
    const out = base.slice()
    const recentTail = out.slice(-24)
    const nowMs = Date.now()
    let latestBaseTime = 0
    for (const m of recentTail) {
      if ((m.time || 0) > latestBaseTime) latestBaseTime = m.time || 0
    }
    const remaining: Array<{ role: 'user' | 'assistant'; text: string; time: number }> = []
    for (const item of buf) {
      const norm = item.text.trim()
      if (!norm) continue
      const exists = recentTail.some(
        (m) => m.role === item.role && (m.text.trim() === norm || m.text.includes(norm.slice(0, 48))),
      )
      const superseded = item.time > 0 && latestBaseTime >= item.time + 2500
      const expired = item.time > 0 && nowMs - item.time > 180_000
      if (!exists && !superseded && !expired) {
        remaining.push(item)
        out.push({
          seq: out.length + 1,
          role: item.role,
          text: item.text,
          time: item.time,
        })
      }
    }
    if (remaining.length === 0) {
      this.phoneTurnBuffer.delete(rawId)
    } else if (remaining.length !== buf.length) {
      this.phoneTurnBuffer.set(rawId, remaining)
    }
    return out.map((m, idx) => ({ ...m, seq: idx + 1 }))
  }

  override async getMessages(
    rawId: string,
    opts?: { limit?: number; offset?: number; compact?: boolean },
  ): Promise<BackendMessagesResult> {
    const limit = Math.max(1, Math.min(200, opts?.limit ?? 40))
    const offset = Math.max(0, opts?.offset ?? 0)
    const cfg = readOpenClawConfig()
    const cache = this.sessions.get(rawId)
    const disk = readOpenClawTranscript(rawId)

    let allMsgs: ChatMessage[] = []
    if (disk && disk.messages.length > 0) {
      allMsgs = this.mergePhoneBuffer(rawId, disk.messages)
    } else if (cache && cache.messages.length > 0) {
      allMsgs = cache.messages.map((m, idx) => ({ ...m, seq: idx + 1 }))
    } else {
      allMsgs = this.mergePhoneBuffer(rawId, [])
    }

    if (cache?.activeAssistant) {
      const active = cache.activeAssistant
      const alreadyAtTail = allMsgs.length > 0
        && allMsgs[allMsgs.length - 1]?.role === 'assistant'
        && active.text.trim() !== ''
        && allMsgs[allMsgs.length - 1]?.text.trim() === active.text.trim()
      if (!alreadyAtTail) {
        allMsgs = [
          ...allMsgs,
          {
            ...active,
            seq: allMsgs.length + 1,
            tools: active.tools ? active.tools.map((t) => ({ ...t })) : undefined,
          },
        ]
      }
    }

    const total = allMsgs.length
    const end = Math.max(0, total - offset)
    const start = Math.max(0, end - limit)
    const slice = allMsgs.slice(start, end)
    const model = cache?.pinnedModel || cache?.model || disk?.model || cfg.defaultModel

    return {
      messages: slice,
      total,
      hasMore: start > 0,
      model: model || undefined,
      cwd: disk?.cwd || cache?.cwd || cfg.defaultWorkspace,
      running: cache?.running === true,
      asking: Boolean(cache?.pendingAsk),
      tasks: cache?.tasks ?? [],
      context: disk?.context ?? null,
      stats: disk?.stats ?? null,
    }
  }

  override async createSession(cwd: string, opts?: { title?: string; model?: string }): Promise<BackendSessionRow> {
    const cfg = readOpenClawConfig()
    const workDir = cwd.trim() || cfg.defaultWorkspace
    try {
      return await super.createSession(workDir, opts)
    } catch {
      // 若 Gateway 暂未启动或 ACP session/new 不可用，仍允许创建轻量键名并在发消息时给出清晰提示
      const rawId = `agent:main:mobile-${randomUUID().slice(0, 8)}`
      const cache = this.getOrCreateCache(rawId, workDir)
      cache.title = opts?.title?.trim() || 'OpenClaw 新会话'
      if (opts?.model?.trim()) {
        cache.model = opts.model.trim()
        cache.pinnedModel = opts.model.trim()
      }
      cache.updatedAt = Date.now()
      return {
        id: formatSessionId('openclaw', rawId),
        rawId,
        backend: 'openclaw',
        title: cache.title,
        cwd: workDir,
        updatedAt: cache.updatedAt,
        running: false,
        asking: false,
        model: cache.model ? { provider: 'openclaw', model: cache.model, reasoningEffort: '' } : null,
      }
    }
  }

  private stopGwTurnWatcher(rawId: string): void {
    const t = this.gwTurnTimers.get(rawId)
    if (t) {
      clearInterval(t)
      this.gwTurnTimers.delete(rawId)
    }
  }

  /**
   * 针对既有非 ACP 会话键（如 `agent:main:main` / Telegram / 飞书会话），
   * 当 `openclaw acp` 无法通过 `session/load` 接管时，回退至官方 `openclaw gateway call chat.send` 投递并轮询磁盘转录。
   */
  private async sendViaGatewayCli(
    rawId: string,
    text: string,
    opts?: { images?: BackendImageInput[]; model?: string; cwd?: string },
  ): Promise<{ ok: boolean; runId?: string; status?: string }> {
    const cfg = readOpenClawConfig()
    if (!(await isPortListening(cfg.gatewayPort))) {
      throw new Error(`未检测到本机 OpenClaw Gateway（端口 ${String(cfg.gatewayPort)}），请先在电脑运行 openclaw gateway`)
    }

    let finalMessage = text.trim()
    if (opts?.images && opts.images.length > 0) {
      try {
        const saved = await saveMobileFiles(
          opts.images.map((im, i) => ({
            name: im.name || `openclaw-img-${String(i + 1)}.jpg`,
            mime: im.mime || 'image/jpeg',
            data: im.data,
          })),
          false,
        )
        if (saved.text) {
          finalMessage = finalMessage ? `${finalMessage}\n\n${saved.text}` : saved.text
        }
      } catch {
        // 忽略附件落盘失败，保留正文投递
      }
    }
    if (!finalMessage) {
      throw new Error('消息内容不能为空')
    }

    const cache = this.getOrCreateCache(rawId, opts?.cwd || cfg.defaultWorkspace)
    const beforeSnap = readOpenClawTranscript(rawId)
    const beforeCount = beforeSnap?.messages.length ?? 0
    const beforeMtime = beforeSnap?.fileMtimeMs ?? 0

    const idemKey = `am-${randomUUID()}`
    const params = JSON.stringify({
      sessionKey: rawId,
      message: finalMessage,
      idempotencyKey: idemKey,
    })
    const res = await runOpenClawCli(['gateway', 'call', 'chat.send', '--json', '--params', params], 20_000)
    if (!res.ok) {
      const errDetail = (res.stderr || res.stdout || 'chat.send 调用失败').trim().slice(0, 220)
      throw new Error(`OpenClaw 投递失败：${errDetail}`)
    }

    const userMsg: ChatMessage = {
      seq: Math.max(beforeCount, cache.messages.length) + 1,
      role: 'user',
      text: finalMessage,
      time: Date.now(),
    }
    this.onPhoneTurnMessage(rawId, userMsg)
    cache.running = true
    cache.updatedAt = Date.now()
    this.emit(rawId, { type: 'status', running: true })

    this.stopGwTurnWatcher(rawId)
    const startedAt = Date.now()
    let lastObservedMtime = beforeMtime
    let lastAssistantText = ''
    let stableTicks = 0

    const timer = setInterval(() => {
      const snap = readOpenClawTranscript(rawId)
      const now = Date.now()
      if (snap && (snap.fileMtimeMs > lastObservedMtime || snap.messages.length > beforeCount)) {
        lastObservedMtime = snap.fileMtimeMs
        const tail = snap.messages.length > 0 ? snap.messages[snap.messages.length - 1] : undefined
        if (tail && tail.role === 'assistant' && tail.text.trim() !== '') {
          if (tail.text !== lastAssistantText) {
            lastAssistantText = tail.text
            stableTicks = 0
            cache.updatedAt = now
            this.emit(rawId, { type: 'snapshot', running: true })
          } else {
            stableTicks++
            if (stableTicks >= 3) {
              this.stopGwTurnWatcher(rawId)
              cache.running = false
              cache.updatedAt = now
              this.emit(rawId, { type: 'done', running: false })
              this.emitNotify(rawId, 'done', 'completed')
              return
            }
          }
        }
      }
      if (now - startedAt > GW_TURN_MAX_MS) {
        this.stopGwTurnWatcher(rawId)
        cache.running = false
        this.emit(rawId, { type: 'done', running: false })
        this.emitNotify(rawId, 'done', 'completed')
      }
    }, GW_TURN_POLL_MS)

    this.gwTurnTimers.set(rawId, timer)
    return { ok: true, runId: idemKey, status: 'started' }
  }

  override async sendMessage(
    rawId: string,
    text: string,
    opts?: { images?: BackendImageInput[]; model?: string; cwd?: string },
  ): Promise<{ ok: boolean; runId?: string; status?: string }> {
    const cache = this.sessions.get(rawId)
    const isLikelyGatewayKey = rawId.startsWith('agent:') && !(cache?.boundToProcess === true)
    if (isLikelyGatewayKey) {
      try {
        return await this.sendViaGatewayCli(rawId, text, opts)
      } catch (gwErr) {
        // 若网关直发不可用，再尝试标准 ACP 通道
        try {
          return await super.sendMessage(rawId, text, opts)
        } catch {
          throw gwErr
        }
      }
    }
    try {
      return await super.sendMessage(rawId, text, opts)
    } catch (acpErr) {
      const msg = acpErr instanceof Error ? acpErr.message : String(acpErr)
      if (/not\s+found|not\s+loaded|unknown\s+session|invalid/i.test(msg)) {
        return await this.sendViaGatewayCli(rawId, text, opts)
      }
      throw acpErr
    }
  }

  override async abort(rawId: string): Promise<boolean> {
    this.stopGwTurnWatcher(rawId)
    this.lastTurnStatusBySession.set(rawId, 'interrupted')
    void runOpenClawCli(['gateway', 'call', 'chat.abort', '--params', JSON.stringify({ sessionKey: rawId })], 5000)
    return await super.abort(rawId)
  }

  override async listModels(): Promise<BackendModelOption[]> {
    if (this.modelsCache && Date.now() - this.modelsCache.at < MODELS_CACHE_TTL_MS) {
      return this.modelsCache.items
    }
    const seen = new Set<string>()
    const items: BackendModelOption[] = []
    const add = (idRaw: string, nameRaw?: string, providerRaw?: string): void => {
      const id = idRaw.trim()
      if (!id || seen.has(id)) return
      seen.add(id)
      const slash = id.indexOf('/')
      const provider = (providerRaw ?? '').trim() || (slash > 0 ? id.slice(0, slash) : 'openclaw')
      items.push({ id, name: (nameRaw ?? '').trim() || id, provider })
    }

    const cfg = readOpenClawConfig()
    for (const m of cfg.models) {
      add(m.id, m.name, m.provider)
    }

    const gwUp = await isPortListening(cfg.gatewayPort)
    if (gwUp) {
      const res = await runOpenClawCli(['gateway', 'call', 'models.list', '--json', '--params', '{}'], 6000)
      if (res.ok) {
        const parsed = parseJsonFromStdout(res.stdout)
        const arr = Array.isArray(parsed)
          ? parsed
          : parsed && typeof parsed === 'object' && Array.isArray((parsed as Record<string, unknown>).models)
            ? ((parsed as Record<string, unknown>).models as unknown[])
            : []
        for (const entry of arr) {
          if (typeof entry === 'string') {
            add(entry)
          } else if (entry && typeof entry === 'object') {
            const o = entry as Record<string, unknown>
            const id = String(o.id ?? o.model ?? '').trim()
            const prov = String(o.provider ?? '').trim()
            const fullId = id && prov && !id.includes('/') ? `${prov}/${id}` : id
            if (fullId) add(fullId, String(o.name ?? fullId), prov)
          }
        }
      }
    }

    if (items.length === 0) {
      const cliRes = await runOpenClawCli(['models', 'list', '--json'], 8000)
      if (cliRes.ok) {
        const parsed = parseJsonFromStdout(cliRes.stdout)
        const arr = Array.isArray(parsed)
          ? parsed
          : parsed && typeof parsed === 'object' && Array.isArray((parsed as Record<string, unknown>).models)
            ? ((parsed as Record<string, unknown>).models as unknown[])
            : []
        for (const entry of arr) {
          if (typeof entry === 'string') {
            add(entry)
          } else if (entry && typeof entry === 'object') {
            const o = entry as Record<string, unknown>
            const id = String(o.key ?? o.id ?? o.model ?? '').trim()
            if (id) add(id, String(o.name ?? id), String(o.provider ?? ''))
          }
        }
      }
    }

    const acpModels = await super.listModels().catch(() => [])
    for (const m of acpModels) {
      add(m.id, m.name, m.provider)
    }

    if (items.length > 0) {
      this.modelsCache = { at: Date.now(), items }
    }
    return items
  }

  override async setModel(rawId: string, model: string, reasoningEffort?: string): Promise<boolean> {
    const clean = model.trim()
    if (!clean) return false
    const acpOk = await super.setModel(rawId, clean, reasoningEffort).catch(() => false)
    const gwRes = await runOpenClawCli(
      ['gateway', 'call', 'sessions.patch', '--params', JSON.stringify({ key: rawId, model: clean })],
      6000,
    )
    return acpOk || gwRes.ok
  }

  async renameSession(rawId: string, title: string): Promise<boolean> {
    const clean = title.trim()
    if (!clean) return false
    const cache = this.sessions.get(rawId)
    if (cache) cache.title = clean
    patchExternalSessionMeta('openclaw', rawId, { title: clean })
    void runOpenClawCli(
      ['gateway', 'call', 'sessions.patch', '--params', JSON.stringify({ key: rawId, label: clean })],
      6000,
    )
    return true
  }

  async archiveSession(rawId: string, archived: boolean): Promise<boolean> {
    patchExternalSessionMeta('openclaw', rawId, { archived })
    return true
  }

  async pinSession(rawId: string, pinned: boolean): Promise<boolean> {
    patchExternalSessionMeta('openclaw', rawId, { pinned })
    return true
  }

  async deleteSession(rawId: string): Promise<boolean> {
    this.stopGwTurnWatcher(rawId)
    this.sessions.delete(rawId)
    this.phoneTurnBuffer.delete(rawId)
    patchExternalSessionMeta('openclaw', rawId, { deleted: true, pinned: false, archived: false })
    void runOpenClawCli(
      ['gateway', 'call', 'sessions.delete', '--params', JSON.stringify({ key: rawId })],
      6000,
    )
    this.gwSessionsCache = null
    return true
  }

  override dispose(): void {
    for (const timer of this.gwTurnTimers.values()) {
      clearInterval(timer)
    }
    this.gwTurnTimers.clear()
    this.phoneTurnBuffer.clear()
    this.gwSessionsCache = null
    super.dispose()
  }
}
