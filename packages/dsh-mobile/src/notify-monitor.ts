/**
 * 桌面端通知监控与 Push Kit 中继分发器：
 * - 统一监听 DSH 会话巡检与外部 Agent 后端事件，仅在真实回合结束（running -> false）或新增挂起提问时触发；
 * - 避免会话重命名、置顶、元数据同步等仅修改 `updatedAt` 的假阳性通知；
 * - 为 `/api/sessions` 补充 `lastTurnId` / `lastTurnStatus` / `lastDoneAt` 供客户端精准去重；
 * - 当手机端切后台或离线且已注册 Push Token 时，通过云端中继发送 Huawei Push Kit 后台系统通知。
 */
import type { AskBridge } from './ask-bridge.ts'
import type { BackendRegistry } from './backends/registry.ts'
import type { BackendNotifyEvent } from './backends/types.ts'
import { projectSessions, type SessionRow } from './projections.ts'
import { PRESENCE_TTL_MS, pushTargets, record, removePushTarget } from './state.ts'
import { findSessionFile, historyOf, historyOfEvents, type HistoryResult } from './transcript.ts'

export const DEFAULT_PUSH_RELAY = 'https://feedback.juo.de5.net'
const POLL_MS = 3500
const MAX_DEDUPE = 512
const MAX_TRACKED = 1024

export interface ObservableSessionRow {
  id: string
  title: string
  updatedAt: number
  running: boolean
  asking?: boolean
  backend?: string
  lastTurnId?: string
  lastTurnStatus?: string
  lastDoneAt?: number
}

interface TrackedSession {
  running: boolean
  asking: boolean
  updatedAt: number
  title: string
  lastTurnId: string
  lastTurnStatus: string
  lastDoneAt: number
}

export interface NotifyMonitorDeps {
  controller: () => any
  askBridge: AskBridge
  backendRegistry: BackendRegistry
  markArchived: (rows: SessionRow[]) => SessionRow[]
  markPinned: (rows: SessionRow[]) => SessionRow[]
  logFile: string
}

export interface PushRelayResult {
  ok: boolean
  code?: string
  hwCode?: string
  requestId?: string
  message: string
}

/** 计算与客户端 `Notifier.noteId` 一致的单会话稳定通知 ID。 */
export function notifyIdOf(sessionId: string): number {
  if (sessionId === '') return 1000
  let h = 0
  for (let i = 0; i < sessionId.length; i++) {
    h = (h * 31 + sessionId.charCodeAt(i)) % 100000
  }
  return 1000 + h
}

export function sanitizeRelayUrl(raw?: string): string {
  const s = (raw ?? '').trim()
  if (s === '') return DEFAULT_PUSH_RELAY
  try {
    const u = new URL(s)
    if (u.protocol !== 'https:' && u.protocol !== 'http:') return DEFAULT_PUSH_RELAY
    return u.toString().replace(/\/+$/, '')
  } catch {
    return DEFAULT_PUSH_RELAY
  }
}

export class NotifyMonitor {
  private readonly deps: NotifyMonitorDeps
  private readonly tracked = new Map<string, TrackedSession>()
  private readonly dedupe = new Map<string, number>()
  private readonly lastPushBySession = new Map<string, number>()
  private readonly lastNotifiedTurnKeyBySession = new Map<string, string>()
  private readonly gatewayStartedAt = Date.now()
  private baselined = false
  private polling = false
  private timer: ReturnType<typeof setInterval> | null = null
  private initTimer: ReturnType<typeof setTimeout> | null = null
  private presence = { online: false, activeSessionId: '', updatedAt: 0 }

  constructor(deps: NotifyMonitorDeps) {
    this.deps = deps
  }

  start(): void {
    this.deps.backendRegistry.setNotifyListener((ev) => this.onExternalEvent(ev))
    this.initTimer = setTimeout(() => {
      this.initTimer = null
      void this.pollOnce(true)
    }, 1500)
    this.timer = setInterval(() => {
      void this.pollOnce(false)
    }, POLL_MS)
  }

  dispose(): void {
    if (this.initTimer !== null) {
      clearTimeout(this.initTimer)
      this.initTimer = null
    }
    if (this.timer !== null) {
      clearInterval(this.timer)
      this.timer = null
    }
    this.deps.backendRegistry.setNotifyListener(null)
    this.tracked.clear()
    this.dedupe.clear()
    this.lastPushBySession.clear()
    this.lastNotifiedTurnKeyBySession.clear()
  }

  updatePresence(online: boolean, activeSessionId: string): void {
    this.presence = {
      online,
      activeSessionId: online ? activeSessionId.trim() : '',
      updatedAt: online ? Date.now() : 0,
    }
  }

  private hasAnyRunning(): boolean {
    for (const s of this.tracked.values()) {
      if (s.running) return true
    }
    return false
  }

  private setTracked(id: string, entry: TrackedSession): void {
    this.tracked.delete(id)
    this.tracked.set(id, entry)
    while (this.tracked.size > MAX_TRACKED) {
      const oldest = this.tracked.keys().next().value
      if (oldest === undefined) break
      this.tracked.delete(oldest)
    }
  }

  private markDedupe(key: string): boolean {
    const now = Date.now()
    const prev = this.dedupe.get(key)
    if (prev !== undefined && now - prev < 60_000) {
      return false
    }
    this.dedupe.delete(key)
    this.dedupe.set(key, now)
    while (this.dedupe.size > MAX_DEDUPE) {
      const oldest = this.dedupe.keys().next().value
      if (oldest === undefined) break
      this.dedupe.delete(oldest)
    }
    return true
  }

  private inspectTurnFromHistory(hist: HistoryResult): { turnKey: string; status: string; finishedAt: number; structuralOk: boolean } {
    const tail = hist.messages.length > 0 ? hist.messages[hist.messages.length - 1] : undefined
    if (!tail || tail.role !== 'assistant') {
      return { turnKey: '', status: '', finishedAt: 0, structuralOk: false }
    }
    // 严禁在工具执行中或空正文中间步骤触发完成通知
    if (tail.tools && tail.tools.some((t) => t.status === 'run')) {
      return { turnKey: '', status: '', finishedAt: 0, structuralOk: false }
    }
    const status = hist.lastTurn || tail.turn?.status || ''
    const isFailure = status === 'error' || status === 'interrupted'
    if (!isFailure && tail.text.trim() === '') {
      return { turnKey: '', status: '', finishedAt: 0, structuralOk: false }
    }
    const finishedAt = tail.turn?.finishedAt || tail.time || 0
    const seq = tail.seq ?? 0
    if (status === '' && seq === 0) {
      return { turnKey: '', status: '', finishedAt: 0, structuralOk: false }
    }
    const turnKey = `${status || 'done'}:${String(seq)}:${String(finishedAt)}`
    return { turnKey, status: status || 'completed', finishedAt, structuralOk: true }
  }

  private inspectDshTurn(sessionId: string): { turnKey: string; status: string; finishedAt: number; structuralOk: boolean } | null {
    const file = findSessionFile(sessionId)
    if (file === null) return null
    try {
      return this.inspectTurnFromHistory(historyOf(file))
    } catch {
      return null
    }
  }

  /** 无磁盘 JSONL 文件（如 DSH 0.3.0 启用 SQLite 持久化）时，通过 `ctl.events` 异步检查末尾回合状态。 */
  private async inspectDshTurnViaController(
    sessionId: string,
    title: string,
    allowDispatch: boolean,
    stoppedRunning: boolean,
  ): Promise<void> {
    const ctl = this.deps.controller()
    const fetchFn = ctl && typeof ctl.events === 'function'
      ? (req: unknown, signal: AbortSignal) => ctl.events(req, signal)
      : ctl && typeof ctl.page === 'function'
        ? (req: unknown, signal: AbortSignal) => ctl.page(req, signal)
        : null
    if (fetchFn === null) return
    try {
      const page = await Promise.resolve(
        fetchFn({ address: { kind: 'session', sessionId }, maxMessages: 6 }, AbortSignal.timeout(5000)),
      ) as { records?: unknown[] } | null
      const records = Array.isArray(page?.records) ? page.records : []
      if (records.length === 0) return
      const info = this.inspectTurnFromHistory(historyOfEvents(records))
      if (!info.structuralOk) return
      const tracked = this.tracked.get(sessionId)
      const prevTurnId = tracked?.lastTurnId ?? ''
      const genuinelyNew = (stoppedRunning || info.finishedAt >= this.gatewayStartedAt)
        && info.turnKey !== prevTurnId
        && this.lastNotifiedTurnKeyBySession.get(sessionId) !== info.turnKey
      if (genuinelyNew) {
        this.lastNotifiedTurnKeyBySession.set(sessionId, info.turnKey)
        if (tracked !== undefined) {
          this.setTracked(sessionId, {
            ...tracked,
            lastTurnId: info.turnKey,
            lastTurnStatus: info.status,
            lastDoneAt: Date.now(),
          })
        }
        if (allowDispatch) {
          void this.dispatchPush('done', sessionId, title, info.turnKey, info.status)
        }
      } else if (prevTurnId === '' && tracked !== undefined) {
        this.setTracked(sessionId, {
          ...tracked,
          lastTurnId: info.turnKey,
          lastTurnStatus: info.status,
        })
      }
    } catch {
      // 忽略暂不可读的冷会话。
    }
  }

  observeRows(rows: readonly ObservableSessionRow[], allowDispatch: boolean): void {
    if (!this.baselined) {
      this.baselined = true
      for (const row of rows) {
        this.setTracked(row.id, {
          running: row.running === true,
          asking: row.asking === true,
          updatedAt: row.updatedAt,
          title: row.title,
          lastTurnId: row.lastTurnId ?? '',
          lastTurnStatus: row.lastTurnStatus ?? '',
          lastDoneAt: row.lastDoneAt ?? 0,
        })
      }
      return
    }

    for (const row of rows) {
      const prev = this.tracked.get(row.id)
      const isExternal = row.backend !== undefined && row.backend !== '' && row.backend !== 'dsh'
      const nowRunning = row.running === true
      const nowAsking = row.asking === true
      let lastTurnId = prev?.lastTurnId ?? ''
      let lastTurnStatus = prev?.lastTurnStatus ?? ''
      let lastDoneAt = prev?.lastDoneAt ?? 0

      if (!isExternal) {
        const stoppedRunning = prev !== undefined && prev.running && !nowRunning
        const fastTurnUpdated = prev !== undefined && !prev.running && !nowRunning && row.updatedAt > prev.updatedAt
        if (stoppedRunning || fastTurnUpdated) {
          const info = this.inspectDshTurn(row.id)
          if (info === null) {
            void this.inspectDshTurnViaController(row.id, row.title, allowDispatch, stoppedRunning)
          } else if (info.structuralOk) {
            const genuinelyNew = (stoppedRunning || info.finishedAt >= this.gatewayStartedAt) &&
              info.turnKey !== lastTurnId &&
              this.lastNotifiedTurnKeyBySession.get(row.id) !== info.turnKey
            if (genuinelyNew) {
              lastTurnId = info.turnKey
              lastTurnStatus = info.status
              lastDoneAt = Date.now()
              this.lastNotifiedTurnKeyBySession.set(row.id, info.turnKey)
              if (allowDispatch) {
                void this.dispatchPush('done', row.id, row.title, info.turnKey, info.status)
              }
            } else if (lastTurnId === '') {
              lastTurnId = info.turnKey
              lastTurnStatus = info.status
            }
          }
        }
      } else {
        // 外部引擎从运行中自然落定为空闲时同步刷新 lastTurnStatus，避免旧状态（如历史 interrupted）滞留
        const extStopped = prev !== undefined && prev.running && !nowRunning
        if (extStopped) {
          const st = (row.lastTurnStatus && row.lastTurnStatus.trim() !== '') ? row.lastTurnStatus.trim() : 'completed'
          lastTurnStatus = st
          lastDoneAt = Date.now()
          lastTurnId = `ext:${st}:${String(Math.floor(Date.now() / 20_000))}`
        } else if (!nowRunning && row.lastTurnStatus && row.lastTurnStatus.trim() !== '' && lastTurnStatus === '') {
          lastTurnStatus = row.lastTurnStatus.trim()
        }
      }

      if (nowAsking && !(prev?.asking)) {
        if (allowDispatch) {
          void this.dispatchPush('asking', row.id, row.title, `ask:${String(Math.floor(Date.now() / 15000))}`)
        }
      }

      this.setTracked(row.id, {
        running: nowRunning,
        asking: nowAsking,
        updatedAt: row.updatedAt,
        title: row.title,
        lastTurnId,
        lastTurnStatus,
        lastDoneAt,
      })
    }
  }

  onExternalEvent(ev: BackendNotifyEvent): void {
    const prev = this.tracked.get(ev.sessionId)
    const title = ev.title || prev?.title || '会话'
    if (ev.kind === 'done') {
      const status = ev.status || 'completed'
      const bucket = Math.floor(Date.now() / 20_000)
      const turnKey = (ev.turnKey && ev.turnKey.trim() !== '')
        ? ev.turnKey.trim()
        : `ext:${status}:${String(bucket)}`
      // 同一确定性 turnKey 绝不重复通知（跨时间窗口永久去重，直至下一轮真实新回复）
      if (ev.turnKey && this.lastNotifiedTurnKeyBySession.get(ev.sessionId) === turnKey) {
        return
      }
      if (ev.turnKey) {
        this.lastNotifiedTurnKeyBySession.set(ev.sessionId, turnKey)
      }
      this.setTracked(ev.sessionId, {
        running: false,
        asking: prev?.asking ?? false,
        updatedAt: Date.now(),
        title,
        lastTurnId: turnKey,
        lastTurnStatus: status,
        lastDoneAt: Date.now(),
      })
      void this.dispatchPush('done', ev.sessionId, title, turnKey, status)
      return
    }
    this.setTracked(ev.sessionId, {
      running: prev?.running ?? true,
      asking: true,
      updatedAt: Date.now(),
      title,
      lastTurnId: prev?.lastTurnId ?? '',
      lastTurnStatus: prev?.lastTurnStatus ?? '',
      lastDoneAt: prev?.lastDoneAt ?? 0,
    })
    void this.dispatchPush('asking', ev.sessionId, title, `ask:${String(Math.floor(Date.now() / 15000))}`)
  }

  onDshAsk(sessionId: string, callId: string): void {
    const tracked = this.tracked.get(sessionId)
    const title = tracked?.title || '会话'
    if (tracked !== undefined) {
      tracked.asking = true
    }
    void this.dispatchPush('asking', sessionId, title, callId)
  }

  enrichRows<T extends ObservableSessionRow>(rows: T[]): T[] {
    return rows.map((row) => {
      if (row.running === true) {
        return row
      }
      const s = this.tracked.get(row.id)
      if (s === undefined || s.lastTurnId === '') return row
      // 若外部驱动已给出更新后的完成态且晚于旧记录，优先采信驱动权威结果
      const fresherBackendStatus =
        row.lastTurnStatus
        && row.lastTurnStatus.trim() !== ''
        && s.lastDoneAt > 0
        && row.updatedAt > s.lastDoneAt + 3000
      return {
        ...row,
        lastTurnId: s.lastTurnId,
        lastTurnStatus: (fresherBackendStatus ? row.lastTurnStatus : s.lastTurnStatus) || undefined,
        lastDoneAt: s.lastDoneAt > 0 ? s.lastDoneAt : undefined,
      }
    })
  }

  private async pollOnce(initial: boolean): Promise<void> {
    if (this.polling) return
    const targets = pushTargets().filter((t) => t.enabled)
    if (!initial && targets.length === 0 && !this.hasAnyRunning()) {
      return
    }
    const ctl = this.deps.controller()
    if (!ctl || typeof ctl.list !== 'function') return
    this.polling = true
    try {
      const listed = await Promise.resolve(ctl.list({}, AbortSignal.timeout(8000)))
      const rows = this.deps
        .markPinned(this.deps.markArchived(projectSessions(listed, this.deps.askBridge.liveAsking())))
        .map((row) => ({ ...row, backend: 'dsh' }))
      this.observeRows(rows, !initial)
    } catch {
      // 忽略后台单次轮询失败，等待下次重试。
    } finally {
      this.polling = false
    }
  }

  private async dispatchPush(
    event: 'done' | 'asking',
    sessionId: string,
    title: string,
    dedupeKey: string,
    status?: string,
  ): Promise<void> {
    if (!this.markDedupe(`${event}:${sessionId}:${dedupeKey}`)) {
      return
    }
    // 同一会话按事件类型强制冷却（done 25s / asking 15s），防止多步任务或双通路重复触发多条推送
    const sessionCooldownMs = event === 'done' ? 25_000 : 15_000
    const sessionKey = `${event}:${sessionId}`
    const nowMs = Date.now()
    const lastSent = this.lastPushBySession.get(sessionKey) ?? 0
    if (nowMs - lastSent < sessionCooldownMs) {
      return
    }
    this.lastPushBySession.set(sessionKey, nowMs)
    while (this.lastPushBySession.size > MAX_DEDUPE) {
      const oldest = this.lastPushBySession.keys().next().value
      if (oldest === undefined) break
      this.lastPushBySession.delete(oldest)
    }
    const rawTargets = pushTargets().filter((t) => t.enabled)
    if (rawTargets.length === 0) return

    const phoneOnline = this.presence.online && (Date.now() - this.presence.updatedAt < PRESENCE_TTL_MS)
    if (phoneOnline && this.presence.activeSessionId === sessionId) {
      return
    }

    const seenTokens = new Set<string>()
    const eligible = rawTargets.filter((target) => {
      if (phoneOnline && target.bgOnly) return false
      if (seenTokens.has(target.pushToken)) return false
      seenTokens.add(target.pushToken)
      return true
    })
    if (eligible.length === 0) return

    const safeTitle = (title.trim() || '会话').slice(0, 32)
    const isErr = status === 'error' || status === 'interrupted'
    const pushTitle = event === 'asking'
      ? '等你回答'
      : (isErr ? '回合已结束' : '任务完成')

    await Promise.allSettled(
      eligible.map((target) => {
        const pushBody = event === 'asking'
          ? (target.showTitle ? `「${safeTitle}」有一个问题需要你确认` : '智能体有一个问题需要你确认，点开查看')
          : (target.showTitle ? `「${safeTitle}」已经回复，点开看看` : '有一条智能体回复已完成，点开查看')

        return this.postToRelay(
          target.relayUrl,
          target.relaySecret,
          {
            pushToken: target.pushToken,
            event,
            sessionId,
            notifyId: notifyIdOf(sessionId),
            title: pushTitle,
            body: pushBody,
            foregroundShow: false,
            badgeAdd: 1,
          },
          target.deviceId,
        )
      }),
    )
  }

  private async postToRelay(
    relayUrl: string,
    relaySecret: string,
    payload: Record<string, unknown>,
    deviceId?: string,
  ): Promise<PushRelayResult> {
    const devTag = (deviceId && deviceId.trim() !== '')
      ? deviceId.trim().slice(0, 8)
      : (typeof payload.pushToken === 'string' ? payload.pushToken.slice(0, 8) : '-')
    const cleanSecret = relaySecret.trim()
    if (cleanSecret.length < 32) {
      return {
        ok: false,
        code: 'missing_relay_secret',
        message: '尚未同步推送凭据，请在手机「通知」页点击刷新状态',
      }
    }
    const base = sanitizeRelayUrl(relayUrl)
    try {
      const res = await fetch(`${base}/v1/push/send`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          authorization: `Bearer ${cleanSecret}`,
        },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(8000),
      })
      const data = (await res.json().catch(() => null)) as {
        ok?: unknown
        code?: unknown
        hwCode?: unknown
        requestId?: unknown
        message?: unknown
      } | null
      const code = String(data?.code ?? '')
      const hwCode = data?.hwCode !== undefined ? String(data.hwCode) : undefined
      const msg = String(data?.message ?? (res.ok ? 'ok' : `HTTP ${String(res.status)}`))
      if (res.ok && data?.ok === true) {
        void record(this.deps.logFile, `push sent dev=${devTag} event=${String(payload.event)} id=${String(payload.notifyId)}`)
        return { ok: true, code, hwCode, requestId: data.requestId ? String(data.requestId) : undefined, message: '已发送后台测试推送' }
      }
      const shouldPrune =
        code === 'invalid_token'
        || code === 'invalid_relay_secret'
        || code === 'bad_token'
        || code === 'missing_relay_secret'
        || res.status === 401
        || res.status === 403
        || res.status === 410
      if (shouldPrune && typeof payload.pushToken === 'string') {
        removePushTarget(payload.pushToken)
        void record(this.deps.logFile, `push removed stale target dev=${devTag} code=${code || String(res.status)}`)
      } else {
        void record(this.deps.logFile, `push relay failed dev=${devTag} code=${code} hw=${hwCode ?? '-'} msg=${msg}`)
      }
      return { ok: false, code, hwCode, message: msg }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err)
      void record(this.deps.logFile, `push relay error dev=${devTag}: ${msg}`)
      return { ok: false, code: 'network_error', message: msg }
    }
  }

  async relayStatus(relayUrl?: string): Promise<{ ok: boolean; configured: boolean; category?: string; testMode?: boolean; error?: string }> {
    const base = sanitizeRelayUrl(relayUrl ?? pushTargets()[0]?.relayUrl)
    try {
      const res = await fetch(`${base}/v1/push/status`, {
        method: 'GET',
        signal: AbortSignal.timeout(5000),
      })
      const data = (await res.json().catch(() => null)) as {
        ok?: unknown
        configured?: unknown
        category?: unknown
        testMode?: unknown
      } | null
      if (!res.ok || data === null) {
        return { ok: false, configured: false, error: `HTTP ${String(res.status)}` }
      }
      return {
        ok: data.ok === true,
        configured: data.configured === true,
        category: typeof data.category === 'string' ? data.category : 'WORK',
        testMode: data.testMode === true,
      }
    } catch (err) {
      return { ok: false, configured: false, error: err instanceof Error ? err.message : String(err) }
    }
  }

  async sendTestPush(deviceIdOrToken?: string, relayUrl?: string): Promise<PushRelayResult> {
    const all = pushTargets()
    const key = (deviceIdOrToken ?? '').trim()
    const target = key !== ''
      ? all.find((t) => t.deviceId === key || t.pushToken === key)
      : all[0]
    if (target === undefined) {
      return {
        ok: false,
        code: key !== '' ? 'device_not_registered' : 'no_push_token',
        message: key !== ''
          ? '当前手机尚未拿到 Push Token，请查看上方华为系统推送通道的错误提示'
          : '尚未收到手机上传的 Push Token',
      }
    }
    return await this.postToRelay(
      relayUrl || target.relayUrl,
      target.relaySecret,
      {
        pushToken: target.pushToken,
        event: 'test',
        notifyId: 990002,
        title: 'Agent Mobile 后台推送测试',
        body: target.showTitle ? '若能收到此通知，说明 Push Kit 与云端中继通道已打通' : '收到一条后台推送测试消息',
        foregroundShow: true,
        badgeAdd: 0,
      },
      target.deviceId,
    )
  }
}
