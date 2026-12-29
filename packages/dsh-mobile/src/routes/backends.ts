/**
 * 多 Agent 后端路由（Codex / Claude Code / OpenCode / Antigravity）：
 * - `GET /api/backends` & `POST /api/backends/:id/toggle`：探测与开关；
 * - `POST /api/sessions`（当 `backend !== 'dsh'`）：创建外部后端会话；
 * - 所有带 `codex:` / `claude:` / `opencode:` / `antigravity:` 前缀的 `/api/sessions/:id/*` 请求：
 *   统一转交对应驱动，复用相同 JSON 与 SSE `event: update` 契约，自动继承 E2EE 端到端加密。
 */
import { randomUUID } from 'node:crypto'
import type { IncomingMessage, ServerResponse } from 'node:http'
import { parseCliArgsInput } from '../backends/custom-acp-backend.ts'
import type { BackendRegistry } from '../backends/registry.ts'
import type {
  AgentBackend,
  BackendId,
  BackendImageInput,
  BackendStreamEvent,
} from '../backends/types.ts'
import type { CompanionPluginManager } from '../bridge/plugin-manager.ts'
import { readJson, send } from '../http-util.ts'
import { freeRelayMediaBlockedPayload, isFreeCloudRelayRequest } from '../cloud-relay.ts'
import { MAX_UPLOAD_BYTES, saveMobileFiles, withSessionLock } from '../outbox.ts'
import type { ContextUsage, SessionStats } from '../projections.ts'
import { contextUsageFingerprint } from '../context-usage.ts'
import { record } from '../state.ts'
import { taskStepsFingerprint, type TaskStep } from '../task-steps.ts'
import type { ChatMessage, ToolTrace } from '../transcript.ts'

export interface BackendRoutesDeps {
  registry: BackendRegistry
  pluginManager?: CompanionPluginManager
  sigOf: (kind: string, value: string, exp: string) => string
  sigTtlSec: number
  logFile: string
}

export interface BackendRoutesBundle {
  tryHandle: (req: IncomingMessage, res: ServerResponse, url: URL, path: string, method: string) => Promise<boolean>
  disposeStreams: () => void
}

function parseImagesFromBody(body: Record<string, unknown>): BackendImageInput[] {
  const raw = Array.isArray(body.images) ? body.images : []
  const out: BackendImageInput[] = []
  for (const item of raw) {
    if (!item || typeof item !== 'object') continue
    const o = item as Record<string, unknown>
    const data = typeof o.data === 'string' ? o.data : typeof o.base64 === 'string' ? o.base64 : ''
    const mime = typeof o.mime === 'string' ? o.mime : typeof o.mediaType === 'string' ? o.mediaType : 'image/jpeg'
    if (data.length > 0) {
      out.push({ mime, data, name: typeof o.name === 'string' ? o.name : undefined })
    }
  }
  return out
}

function buildAskPayload(driver: AgentBackend, rawId: string): { active: Array<Record<string, unknown>>; mode: string } {
  const ask = driver.getAsk(rawId).pending
  if (!ask) return { active: [], mode: 'phone' }
  return {
    mode: 'phone',
    active: [
      {
        callId: ask.askId,
        id: ask.askId,
        state: 'pending',
        synthetic: true,
        sessionId: ask.sessionId,
        createdAt: ask.createdAt,
        questions: ask.questions.map((q, idx) => ({
          id: `q${String(idx)}`,
          header: q.header,
          prompt: q.question,
          question: q.question,
          multiSelect: q.multiSelect === true,
          options: q.options.map((o) => ({
            label: o.label,
            description: o.description ?? '',
          })),
        })),
      },
    ],
  }
}

interface ExternalQueuedItem {
  id: string
  text: string
  at: number
  images: BackendImageInput[]
  model?: string
  cwd?: string
  idemKey?: string
}

export function createBackendRoutes(deps: BackendRoutesDeps): BackendRoutesBundle {
  const activeStreamClosers = new Set<() => void>()
  const externalQueues = new Map<string, ExternalQueuedItem[]>()
  const queueSubscribers = new Map<string, Set<() => void>>()
  const drainingSessions = new Set<string>()
  const recentIdemKeys = new Map<string, number>()
  const inflightIdemPromises = new Map<string, Promise<Record<string, unknown>>>()
  let queueDrainTimer: ReturnType<typeof setInterval> | null = null

  const publicQueueView = (sessionId: string): Array<Record<string, unknown>> => {
    const list = externalQueues.get(sessionId) ?? []
    return list.map((it, idx) => ({
      id: it.id,
      text: it.text,
      at: it.at,
      index: idx,
      images: it.images.length > 0
        ? it.images.map((im, i) => {
            const mediaType = im.mime || 'image/jpeg'
            const thumb = i < 4 && im.data && im.data.length <= 220_000
              ? `data:${mediaType};base64,${im.data}`
              : undefined
            return {
              mediaType,
              name: im.name || `image-${String(i + 1)}`,
              ...(thumb ? { thumb } : {}),
            }
          })
        : undefined,
    }))
  }

  const queueFingerprint = (sessionId: string): string => {
    const list = externalQueues.get(sessionId) ?? []
    if (list.length === 0) return ''
    return list.map((it) => `${it.id}:${it.text}:${String(it.images.length)}`).join(',')
  }

  const notifyQueueChanged = (sessionId: string): void => {
    const subs = queueSubscribers.get(sessionId)
    if (!subs) return
    for (const fn of subs) {
      try {
        fn()
      } catch {
        // isolate subscriber errors
      }
    }
  }

  const pruneQueueTimerIfIdle = (): void => {
    if (externalQueues.size === 0 && queueDrainTimer !== null) {
      clearInterval(queueDrainTimer)
      queueDrainTimer = null
    }
  }

  const drainQueueFor = async (sessionId: string): Promise<void> => {
    if (drainingSessions.has(sessionId)) return
    const list = externalQueues.get(sessionId)
    if (!list || list.length === 0) {
      externalQueues.delete(sessionId)
      pruneQueueTimerIfIdle()
      return
    }
    const resolved = deps.registry.resolveBySessionId(sessionId)
    if (resolved.backend === 'dsh' || !resolved.driver || !deps.registry.isEnabled(resolved.backend)) {
      return
    }
    if (resolved.driver.isRunning(resolved.rawId)) return

    drainingSessions.add(sessionId)
    try {
      await withSessionLock(sessionId, async () => {
        const cur = externalQueues.get(sessionId)
        if (!cur || cur.length === 0) return
        if (resolved.driver!.isRunning(resolved.rawId)) return
        const next = cur.shift()!
        if (cur.length === 0) {
          externalQueues.delete(sessionId)
        }
        notifyQueueChanged(sessionId)
        try {
          await resolved.driver!.sendMessage(resolved.rawId, next.text, {
            images: next.images,
            model: next.model,
            cwd: next.cwd,
          })
          await record(deps.logFile, `200 QUEUE drain external session=${sessionId} id=${next.id}`)
        } catch (err) {
          const msg = err instanceof Error ? err.message : String(err)
          await record(deps.logFile, `500 QUEUE drain failed session=${sessionId} id=${next.id} :: ${msg}`)
          // 若恰好与桌面端新回合冲突，则放回队首等待下一轮空闲
          if (/正在运行|running/i.test(msg)) {
            const back = externalQueues.get(sessionId) ?? []
            back.unshift(next)
            externalQueues.set(sessionId, back)
            notifyQueueChanged(sessionId)
          }
        }
      })
    } finally {
      drainingSessions.delete(sessionId)
      pruneQueueTimerIfIdle()
    }
  }

  const ensureQueueDrainTimer = (): void => {
    if (queueDrainTimer !== null) return
    queueDrainTimer = setInterval(() => {
      if (externalQueues.size === 0) {
        pruneQueueTimerIfIdle()
        return
      }
      for (const sid of Array.from(externalQueues.keys())) {
        void drainQueueFor(sid)
      }
    }, 900)
    queueDrainTimer.unref?.()
  }

  const enqueueExternal = (
    sessionId: string,
    item: Omit<ExternalQueuedItem, 'id' | 'at'>,
  ): ExternalQueuedItem => {
    const list = externalQueues.get(sessionId) ?? []
    if (item.idemKey) {
      const existing = list.find((x) => x.idemKey === item.idemKey)
      if (existing) return existing
    }
    const created: ExternalQueuedItem = {
      id: `extq-${randomUUID().slice(0, 8)}`,
      at: Date.now(),
      text: item.text,
      images: item.images,
      model: item.model,
      cwd: item.cwd,
      idemKey: item.idemKey,
    }
    list.push(created)
    externalQueues.set(sessionId, list)
    ensureQueueDrainTimer()
    notifyQueueChanged(sessionId)
    return created
  }

  const subscribeQueue = (sessionId: string, fn: () => void): (() => void) => {
    let set = queueSubscribers.get(sessionId)
    if (!set) {
      set = new Set()
      queueSubscribers.set(sessionId, set)
    }
    set.add(fn)
    return () => {
      const s = queueSubscribers.get(sessionId)
      if (!s) return
      s.delete(fn)
      if (s.size === 0) queueSubscribers.delete(sessionId)
    }
  }

  const streamExternalSession = async (
    res: ServerResponse,
    sessionId: string,
    rawId: string,
    driver: AgentBackend,
    limit: number,
  ): Promise<void> => {
    res.writeHead(200, {
      'content-type': 'text/event-stream; charset=utf-8',
      'cache-control': 'no-cache, no-transform',
      connection: 'keep-alive',
      'x-accel-buffering': 'no',
    })

    let closed = false
    const writeSse = (chunk: string): void => {
      if (closed || res.writableEnded || res.destroyed) return
      try {
        res.write(chunk)
      } catch {
        cleanup()
      }
    }

    let baseMessages: ChatMessage[] = []
    let liveAssistant: ChatMessage | null = null
    let tasks: TaskStep[] = []
    let context: ContextUsage | null = null
    let stats: SessionStats | null = null
    let running = driver.isRunning(rawId)
    let lastErr: { code: string; text: string; time: number } | null = null
    let lastPushedFp = ''
    let pollBusy = false

    const buildSnapshotFingerprint = (merged: readonly ChatMessage[], isRunning: boolean): string => {
      const tail = merged.length > 0 ? merged[merged.length - 1] : undefined
      const toolsSig = tail?.tools
        ? tail.tools.map((t) => t.status === 'run'
          ? `${t.id}:${t.name}:${t.status}:${t.summary.slice(-36)}`
          : `${t.id}:${t.name}:${t.status}:${String(t.summary.length)}`).join(',')
        : ''
      const turnSig = tail?.turn ? `${tail.turn.status}:${String(tail.turn.tokensOut)}` : ''
      const ask = driver.getAsk(rawId).pending
      return [
        String(merged.length),
        isRunning ? '1' : '0',
        String(tail?.seq ?? 0),
        tail?.role ?? '',
        String(tail?.text.length ?? 0),
        tail?.text.slice(-48) ?? '',
        String(tail?.thinking?.length ?? 0),
        tail?.thinking?.slice(-48) ?? '',
        toolsSig,
        turnSig,
        ask?.askId ?? '',
        lastErr?.text ?? '',
        taskStepsFingerprint(tasks),
        queueFingerprint(sessionId),
        contextUsageFingerprint(context),
        stats ? `${String(stats.turns)}:${String(stats.steps)}:${String(stats.tokens.outputTokens)}` : '',
      ].join('|')
    }

    const loadBase = async (): Promise<void> => {
      try {
        const resMsg = await driver.getMessages(rawId, { limit })
        const nextMsgs = resMsg.messages.map((m, idx) => ({ ...m, seq: m.seq || idx + 1 }))
        // 运行态防御：避免瞬时快照抖动导致末尾消息数量倒退或已输出文本短暂变空，触发 App 气泡跳变
        const prevTail = baseMessages.length > 0 ? baseMessages[baseMessages.length - 1] : undefined
        const nextTail = nextMsgs.length > 0 ? nextMsgs[nextMsgs.length - 1] : undefined
        const transientShrink =
          (resMsg.running || running)
          && prevTail !== undefined
          && nextTail !== undefined
          && (
            nextTail.seq < prevTail.seq
            || (
              nextTail.seq === prevTail.seq
              && nextTail.role === prevTail.role
              && prevTail.text.length > 0
              && nextTail.text.length === 0
            )
          )
        if (!transientShrink) {
          baseMessages = nextMsgs
        }
        running = resMsg.running
        if (Array.isArray(resMsg.tasks)) {
          tasks = resMsg.tasks
        }
        if (resMsg.context !== undefined) {
          context = resMsg.context ?? null
        }
        if (resMsg.stats !== undefined) {
          stats = resMsg.stats ?? null
        }
        if (!running && (externalQueues.get(sessionId)?.length ?? 0) > 0) {
          void drainQueueFor(sessionId)
        }
      } catch {
        // keep current base
      }
    }

    const pushSnapshot = (force = false): void => {
      let merged: ChatMessage[]
      if (liveAssistant) {
        const lastBase = baseMessages.length > 0 ? baseMessages[baseMessages.length - 1] : undefined
        // 若磁盘快照（如 Antigravity transcript.jsonl）已经落盘了当前轮次的助手气泡，原地合流避免出现两个重复助手气泡
        if (
          lastBase
          && lastBase.role === 'assistant'
          && liveAssistant.seq <= lastBase.seq + 1
          && (
            (lastBase.text !== '' && (liveAssistant.text.startsWith(lastBase.text) || lastBase.text.startsWith(liveAssistant.text)))
            || (lastBase.text === '' && (lastBase.thinking || (lastBase.tools && lastBase.tools.length > 0)))
          )
        ) {
          const combined: ChatMessage = {
            ...lastBase,
            text: liveAssistant.text.length >= lastBase.text.length ? liveAssistant.text : lastBase.text,
            thinking: (liveAssistant.thinking?.length ?? 0) >= (lastBase.thinking?.length ?? 0)
              ? liveAssistant.thinking
              : lastBase.thinking,
            tools: (liveAssistant.tools?.length ?? 0) >= (lastBase.tools?.length ?? 0)
              ? liveAssistant.tools
              : lastBase.tools,
          }
          merged = [...baseMessages.slice(0, -1), combined]
        } else {
          merged = [...baseMessages, liveAssistant]
        }
      } else {
        merged = [...baseMessages]
      }
      const fp = buildSnapshotFingerprint(merged, running)
      if (!force && fp === lastPushedFp) return
      lastPushedFp = fp
      const total = merged.length > 0 ? Math.max(merged.length, merged[merged.length - 1]?.seq ?? merged.length) : 0
      const windowMsgs = merged.slice(-40)
      const firstSeq = windowMsgs.length > 0 ? (windowMsgs[0]?.seq ?? 1) : 1
      const lastSeq = merged.length > 0 ? (merged[merged.length - 1]?.seq ?? merged.length) : 0
      const lastTurn = running
        ? null
        : (lastErr ? 'error' : (driver.getLastTurnStatus?.(rawId) ?? 'completed'))
      const payload = {
        ok: true,
        sessionId,
        total,
        firstSeq,
        lastSeq,
        messages: windowMsgs,
        lastTurn,
        lastErr,
        running,
        context,
        stats,
        plan: { active: false, pending: false },
        queue: publicQueueView(sessionId),
        questions: buildAskPayload(driver, rawId),
        tasks,
      }
      writeSse(`event: update\ndata: ${JSON.stringify(payload)}\n\n`)
    }

    const ensureLive = (): ChatMessage => {
      if (!liveAssistant) {
        const nextSeq = (baseMessages.length > 0 ? baseMessages[baseMessages.length - 1]!.seq : 0) + 1
        liveAssistant = {
          seq: nextSeq,
          role: 'assistant',
          text: '',
          thinking: '',
          tools: [],
          time: Date.now(),
        }
      }
      return liveAssistant
    }

    let flushTimer: ReturnType<typeof setTimeout> | null = null
    const scheduleFlush = (): void => {
      if (flushTimer || closed) return
      flushTimer = setTimeout(() => {
        flushTimer = null
        pushSnapshot()
      }, 120)
    }

    const onEvent = (ev: BackendStreamEvent): void => {
      if (closed) return
      if (ev.type === 'status') {
        running = ev.running === true
        if (running) {
          lastErr = null
          void loadBase().then(() => pushSnapshot())
        } else {
          pushSnapshot()
        }
        return
      }
      if (ev.type === 'delta' && ev.text) {
        running = true
        const a = ensureLive()
        a.text += ev.text
        scheduleFlush()
        return
      }
      if (ev.type === 'thinking' && ev.thinking) {
        running = true
        const a = ensureLive()
        a.thinking = (a.thinking ?? '') + ev.thinking
        scheduleFlush()
        return
      }
      if (ev.type === 'tool') {
        running = true
        const a = ensureLive()
        if (!a.tools) a.tools = []
        const tid = ev.toolId || `t-${a.tools.length}`
        const st: ToolTrace['status'] =
          ev.toolStatus === 'error' ? 'err' : ev.toolStatus === 'done' ? 'ok' : 'run'
        const summary = (ev.toolInput || ev.toolOutput || ev.toolName || 'tool').slice(0, 200)
        const existing = a.tools.find((t) => t.id === tid)
        if (existing) {
          if (ev.toolName) existing.name = ev.toolName
          if (summary) existing.summary = summary
          existing.status = st
        } else {
          a.tools.push({ id: tid, name: ev.toolName || 'tool', summary, status: st })
        }
        pushSnapshot()
        return
      }
      if (ev.type === 'tasks' && Array.isArray(ev.tasks)) {
        tasks = ev.tasks
        pushSnapshot()
        return
      }
      if (ev.type === 'ask') {
        pushSnapshot()
        return
      }
      if (ev.type === 'error' && ev.error) {
        lastErr = { code: 'backend_error', text: ev.error, time: Date.now() }
        pushSnapshot()
        return
      }
      if (ev.type === 'done') {
        running = false
        const finalLive = liveAssistant
        liveAssistant = null
        void loadBase().then(() => {
          // 若后端尚未落盘刚完成的回复，把 finalLive 保留在视图里避免闪白
          if (
            finalLive &&
            finalLive.text.trim() !== '' &&
            (baseMessages.length === 0 || baseMessages[baseMessages.length - 1]?.role !== 'assistant')
          ) {
            baseMessages = [...baseMessages, { ...finalLive, seq: baseMessages.length + 1 }]
          }
          pushSnapshot()
          if ((externalQueues.get(sessionId)?.length ?? 0) > 0) {
            void drainQueueFor(sessionId)
          }
        })
      }
    }

    const unsubscribe = driver.subscribe(rawId, onEvent)
    const unsubscribeQueue = subscribeQueue(sessionId, () => {
      if (!closed) pushSnapshot(false)
    })
    // 仅对支持桌面端磁盘并发写入的引擎开启定期轻量同步（Antigravity 650ms / OpenClaw & ZCode 1500ms / Claude 2500ms），避免向 Codex/OpenCode 发起无谓 RPC 轮询
    const pollIntervalMs = driver.id === 'antigravity'
      ? 650
      : driver.id === 'openclaw' || driver.id === 'zcode'
        ? 1500
        : driver.id === 'claude'
          ? 2500
          : 0
    const pollTimer = pollIntervalMs > 0
      ? setInterval(() => {
          if (closed || pollBusy || liveAssistant !== null) return
          pollBusy = true
          void loadBase()
            .then(() => pushSnapshot(false))
            .finally(() => {
              pollBusy = false
            })
        }, pollIntervalMs)
      : null
    const pingTimer = setInterval(() => {
      writeSse(': ping\n\n')
    }, 15_000)

    const cleanup = (): void => {
      if (closed) return
      closed = true
      if (flushTimer) {
        clearTimeout(flushTimer)
        flushTimer = null
      }
      if (pollTimer) clearInterval(pollTimer)
      clearInterval(pingTimer)
      unsubscribe()
      unsubscribeQueue()
      activeStreamClosers.delete(cleanup)
      try {
        if (!res.writableEnded) res.end()
      } catch {
        // ignore
      }
    }

    activeStreamClosers.add(cleanup)
    res.on('close', cleanup)
    res.on('error', cleanup)

    await loadBase()
    pushSnapshot(true)
  }

  const tryHandle = async (
    req: IncomingMessage,
    res: ServerResponse,
    url: URL,
    path: string,
    method: string,
  ): Promise<boolean> => {
    // 1. 列出全部 Agent 后端及本机检测状态（附带预设自定义 ACP 模板）
    if (path === '/api/backends' && method === 'GET') {
      const refresh = url.searchParams.get('refresh') === '1'
      const backends = await deps.registry.listBackendInfos(refresh)
      send(res, 200, { ok: true, backends, templates: deps.registry.listTemplates() })
      return true
    }

    if (path === '/api/backends/templates' && method === 'GET') {
      send(res, 200, { ok: true, templates: deps.registry.listTemplates() })
      return true
    }

    // 1.5 新增或更新通用自定义 ACP 引擎
    if (path === '/api/backends/custom' && method === 'POST') {
      const body = await readJson(req)
      const id = typeof body.id === 'string' ? body.id : ''
      const label = typeof body.label === 'string' ? body.label : ''
      const command = typeof body.command === 'string' ? body.command : ''
      const args = Array.isArray(body.args) ? parseCliArgsInput(body.args) : parseCliArgsInput(body.argsText)
      const autoApprove = body.autoApprove === true
      const templateId = typeof body.templateId === 'string' ? body.templateId.trim() : undefined
      const backend = await deps.registry.upsertCustomBackend({
        id,
        label,
        command,
        args,
        autoApprove,
        templateId,
        enableNow: body.enableNow !== false,
      })
      await record(deps.logFile, `200 BACKEND upsert custom id=${backend.id} cmd=${command}`)
      send(res, 200, { ok: true, backend })
      return true
    }

    // 1.6 删除自定义 ACP 引擎
    const delCustomMatch = /^\/api\/backends\/custom\/([a-z][a-z0-9_-]{1,31})(?:\/delete)?$/.exec(path)
    if (delCustomMatch && (method === 'DELETE' || method === 'POST')) {
      const id = delCustomMatch[1] as string
      const removed = deps.registry.removeCustomBackend(id)
      if (!removed) {
        send(res, 404, { error: `未找到自定义引擎: ${id}` })
        return true
      }
      await record(deps.logFile, `200 BACKEND delete custom id=${id}`)
      send(res, 200, { ok: true, id })
      return true
    }

    // 2. 开关任意已注册外部后端（内置 4 引擎 + 自定义 ACP 引擎）
    const toggleMatch = /^\/api\/backends\/([a-z][a-z0-9_-]{1,31})\/toggle$/.exec(path)
    if (toggleMatch && method === 'POST') {
      const id = toggleMatch[1] as BackendId
      const body = await readJson(req)
      const want = body.enabled === true
      const backend = await deps.registry.toggle(id, want)
      await record(deps.logFile, `200 BACKEND toggle ${id}=${String(want)}`)
      send(res, 200, { ok: true, backend })
      return true
    }

    // 2.5 配套宿主增强桥接插件管理（查询 / 安装 / 卸载 / 配置）
    const pluginMatch = /^\/api\/backends\/([a-z][a-z0-9_-]{1,31})\/plugin(?:\/(install|uninstall|config))?$/.exec(path)
    if (pluginMatch) {
      if (!deps.pluginManager) {
        send(res, 501, { error: '配套插件管理模块尚未就绪' })
        return true
      }
      const id = pluginMatch[1] as BackendId
      const act = pluginMatch[2] ?? ''
      if (act === '' && method === 'GET') {
        const plugin = deps.pluginManager.getPluginInfo(id)
        send(res, 200, { ok: true, plugin })
        return true
      }
      if (act === 'install' && method === 'POST') {
        const plugin = deps.pluginManager.installPlugin(id)
        const backend = await deps.registry.infoOf(id, false)
        await record(deps.logFile, `200 PLUGIN install backend=${id}`)
        send(res, 200, { ok: true, plugin, backend })
        return true
      }
      if (act === 'uninstall' && method === 'POST') {
        const plugin = deps.pluginManager.uninstallPlugin(id)
        const backend = await deps.registry.infoOf(id, false)
        await record(deps.logFile, `200 PLUGIN uninstall backend=${id}`)
        send(res, 200, { ok: true, plugin, backend })
        return true
      }
      if (act === 'config' && method === 'POST') {
        const body = await readJson(req)
        const plugin = deps.pluginManager.configurePlugin(id, {
          remoteApproval: typeof body.remoteApproval === 'boolean' ? body.remoteApproval : undefined,
          enabled: typeof body.enabled === 'boolean' ? body.enabled : undefined,
        })
        const backend = await deps.registry.infoOf(id, false)
        await record(deps.logFile, `200 PLUGIN config backend=${id} remoteApproval=${String(plugin.remoteApproval)}`)
        send(res, 200, { ok: true, plugin, backend })
        return true
      }
    }

    // 3. 新建外部后端会话（若 body.backend 未传或为 'dsh'，交由原有 sessionRoutes 处理）
    if (path === '/api/sessions' && method === 'POST') {
      const body = await readJson(req)
      const backendRaw = typeof body.backend === 'string' ? body.backend.trim().toLowerCase() : 'dsh'
      if (backendRaw === '' || backendRaw === 'dsh') {
        // 把已解析好的 body 挂回 req 避免 sessionRoutes 重复 readJson 读空流
        ;(req as unknown as { __parsedBody?: Record<string, unknown> }).__parsedBody = body
        return false
      }
      const id = backendRaw as BackendId
      const driver = deps.registry.getExternal(id)
      if (!driver) {
        send(res, 400, { error: `不支持的后端类型: ${backendRaw}` })
        return true
      }
      if (!deps.registry.isEnabled(id)) {
        send(res, 403, { error: `${driver.label} 后端尚未开启，请先在「设置 -> Agent 引擎与协作」中开启` })
        return true
      }
      const cwd = typeof body.cwd === 'string' ? body.cwd.trim() : ''
      const title = typeof body.title === 'string' ? body.title.trim() : undefined
      const model = typeof body.model === 'string' ? body.model.trim() : undefined
      const created = await driver.createSession(cwd, { title, model })
      await record(deps.logFile, `200 POST create external session=${created.id}`)
      send(res, 200, { ok: true, sessionId: created.id, backend: id, session: created })
      return true
    }

    // 3.5 模型与权限查询（带外部 sessionId 时拦截，兼容 AgentConfigApi）
    if (path === '/api/models' && method === 'GET') {
      const sidParam = (url.searchParams.get('sessionId') ?? '').trim()
      if (sidParam !== '') {
        const resolvedM = deps.registry.resolveBySessionId(sidParam)
        if (resolvedM.backend !== 'dsh' && resolvedM.driver) {
          // 先加载模型目录，保证分组映射表就绪后再解析当前选中模型与推理强度
          const list = await resolvedM.driver.listModels()
          const msgInfo = await resolvedM.driver.getMessages(resolvedM.rawId, { limit: 1 }).catch(() => null)
          const curModel = msgInfo?.model ?? ''
          const curEffort = msgInfo?.reasoningEffort ?? ''
          send(res, 200, {
            ok: true,
            sessionId: sidParam,
            catalog: {
              current: curModel
                ? { provider: resolvedM.backend, model: curModel, reasoningEffort: curEffort }
                : null,
              routable: true,
              groups: list.length > 0
                ? [
                    {
                      id: resolvedM.backend,
                      name: resolvedM.driver.label,
                      models: list.map((m) => ({
                        id: m.id,
                        name: m.name,
                        description: m.description ?? '',
                        efforts: m.efforts ?? [],
                        defaultEffort: m.defaultEffort ?? '',
                      })),
                    },
                  ]
                : [],
              failures: [],
            },
          })
          return true
        }
      }
      return false
    }

    if (path === '/api/permissions' && method === 'GET') {
      const sidParam = (url.searchParams.get('sessionId') ?? '').trim()
      if (sidParam !== '') {
        const resolvedP = deps.registry.resolveBySessionId(sidParam)
        if (resolvedP.backend !== 'dsh' && resolvedP.driver) {
          send(res, 200, { ok: true, current: '', presets: [] })
          return true
        }
      }
      return false
    }

    // 4. 所有带外部后端前缀（codex: / claude: / opencode:）的会话接口
    const sessMatch = /^\/api\/sessions\/([^/]+)(?:\/(.+))?$/.exec(path)
    if (!sessMatch) return false
    const sessionId = decodeURIComponent(sessMatch[1] as string)
    const sub = sessMatch[2] ?? ''
    const resolved = deps.registry.resolveBySessionId(sessionId)
    if (resolved.backend === 'dsh' || !resolved.driver) {
      return false
    }

    const driver = resolved.driver
    const rawId = resolved.rawId
    if (!deps.registry.isEnabled(resolved.backend)) {
      send(res, 403, { error: `${driver.label} 后端已关闭` })
      return true
    }

    if (sub === 'messages' && method === 'GET') {
      const limitRaw = Number(url.searchParams.get('limit') ?? '50')
      const limit = Number.isFinite(limitRaw) && limitRaw > 0 ? Math.min(limitRaw, 500) : 50
      const sinceRaw = url.searchParams.get('since')
      const since = sinceRaw !== null && sinceRaw !== '' ? Number(sinceRaw) : NaN
      const beforeRaw = url.searchParams.get('before')
      const before = beforeRaw !== null && beforeRaw !== '' ? Number(beforeRaw) : NaN
      const compact = url.searchParams.get('compact') === '1'
      const needAll = Number.isFinite(before) && before > 0
      const data = await driver.getMessages(rawId, { limit: needAll ? 0 : limit, compact })
      const allMsgs = data.messages.map((m, idx) => ({ ...m, seq: m.seq || idx + 1 }))
      let msgs: ChatMessage[]
      let hasMore = data.hasMore
      if (Number.isFinite(since) && since >= 0) {
        msgs = allMsgs.filter((m) => m.seq > since)
      } else if (needAll) {
        const older = allMsgs.filter((m) => m.seq < before)
        msgs = older.slice(-limit)
        hasMore = older.length > msgs.length
      } else {
        msgs = allMsgs
      }
      const firstSeq = msgs.length > 0 ? (msgs[0]?.seq ?? 1) : (allMsgs.length > 0 ? (allMsgs[0]?.seq ?? 1) : 1)
      const lastSeq = allMsgs.length > 0 ? (allMsgs[allMsgs.length - 1]?.seq ?? allMsgs.length) : 0
      send(res, 200, {
        ok: true,
        sessionId,
        backend: resolved.backend,
        capabilities: driver.capabilities,
        total: data.total,
        firstSeq,
        lastSeq,
        hasMore,
        messages: msgs,
        running: data.running,
        model: data.model
          ? { provider: resolved.backend, model: data.model, reasoningEffort: data.reasoningEffort ?? '' }
          : null,
        cwd: data.cwd ?? '',
        context: data.context ?? null,
        stats: data.stats ?? null,
        plan: { active: false, pending: false },
        queue: publicQueueView(sessionId),
        questions: buildAskPayload(driver, rawId),
        tasks: data.tasks ?? [],
        lastTurn: data.running ? null : (driver.getLastTurnStatus?.(rawId) ?? 'completed'),
        lastErr: null,
      })
      return true
    }

    if ((sub === 'messages' || sub === 'send' || sub === 'outbox') && method === 'POST') {
      const body = await readJson(req, MAX_UPLOAD_BYTES)
      const rawText = typeof body.text === 'string' ? body.text : typeof body.content === 'string' ? body.content : ''
      const images = parseImagesFromBody(body)
      const rawFiles = Array.isArray(body.files) ? body.files : []
      if (isFreeCloudRelayRequest(req) && (images.length > 0 || rawFiles.length > 0)) {
        send(res, 403, freeRelayMediaBlockedPayload())
        return true
      }
      const savedFiles = rawFiles.length > 0 ? await saveMobileFiles(rawFiles, false) : { saved: [], bytes: 0, text: '' }
      const text = savedFiles.text !== ''
        ? (rawText.trim() !== '' ? `${rawText.trim()}\n\n${savedFiles.text}` : savedFiles.text)
        : rawText
      if (text.trim() === '' && images.length === 0) {
        send(res, 400, { error: '消息内容不能为空' })
        return true
      }
      const model = typeof body.model === 'string' ? body.model.trim() : undefined
      const cwd = typeof body.cwd === 'string' ? body.cwd.trim() : undefined
      const mode = body.mode === 'steer' ? 'steer' : 'queue'
      const idemKey = String(req.headers['idempotency-key'] ?? '').trim()
      const partsCount = (text.trim() !== '' ? 1 : 0) + images.length + savedFiles.saved.length

      const fullIdemKey = idemKey !== '' ? `${sessionId}|${idemKey}` : ''
      if (fullIdemKey !== '') {
        const now = Date.now()
        for (const [k, ts] of recentIdemKeys.entries()) {
          if (now - ts > 5 * 60_000) recentIdemKeys.delete(k)
        }
        if (recentIdemKeys.has(fullIdemKey)) {
          send(res, 200, { ok: true, deduplicated: true, queue: publicQueueView(sessionId), parts: partsCount })
          return true
        }
        const existingInflight = inflightIdemPromises.get(fullIdemKey)
        if (existingInflight) {
          const outcome = await existingInflight
          send(res, 200, { ...outcome, deduplicated: true })
          return true
        }
      }

      const workPromise = withSessionLock(sessionId, async (): Promise<Record<string, unknown>> => {
        if (fullIdemKey !== '' && recentIdemKeys.has(fullIdemKey)) {
          return { ok: true, deduplicated: true, queue: publicQueueView(sessionId), parts: partsCount }
        }
        const runningNow = driver.isRunning(rawId)
        if (runningNow && mode !== 'steer') {
          const item = enqueueExternal(sessionId, { text, images, model, cwd, idemKey: idemKey || undefined })
          if (fullIdemKey !== '') recentIdemKeys.set(fullIdemKey, Date.now())
          return {
            ok: true,
            queued: true,
            mode: 'queue',
            item: item.id,
            queue: publicQueueView(sessionId),
            parts: partsCount,
          }
        }
        if (runningNow && mode === 'steer') {
          await driver.abort(rawId).catch(() => false)
          await new Promise((r) => setTimeout(r, 220))
        }
        const result = await driver.sendMessage(rawId, text, { images, model, cwd })
        if (fullIdemKey !== '') recentIdemKeys.set(fullIdemKey, Date.now())
        return { ...result, mode, queue: publicQueueView(sessionId), parts: partsCount }
      })

      if (fullIdemKey !== '') {
        inflightIdemPromises.set(fullIdemKey, workPromise)
      }
      let outcome: Record<string, unknown>
      try {
        outcome = await workPromise
      } finally {
        if (fullIdemKey !== '' && inflightIdemPromises.get(fullIdemKey) === workPromise) {
          inflightIdemPromises.delete(fullIdemKey)
        }
      }

      await record(
        deps.logFile,
        `200 POST ${sub} external session=${sessionId} queued=${String('queued' in outcome && outcome.queued === true)} imgs=${String(images.length)}`,
      )
      send(res, 200, outcome)
      return true
    }

    // 外部引擎待发送队列完整管理（与 DSH SessionApi 契约 100% 一致）
    if (sub === 'queue' && method === 'GET') {
      send(res, 200, { ok: true, sessionId, queue: publicQueueView(sessionId) })
      return true
    }

    if (sub === 'queue' && method === 'POST') {
      const body = await readJson(req, MAX_UPLOAD_BYTES)
      const text = typeof body.text === 'string' ? body.text.trim() : ''
      const images = parseImagesFromBody(body)
      if (text === '' && images.length === 0) {
        send(res, 400, { error: 'text is empty' })
        return true
      }
      const item = enqueueExternal(sessionId, { text, images })
      if (!driver.isRunning(rawId)) {
        void drainQueueFor(sessionId)
      }
      send(res, 200, { ok: true, sessionId, item: item.id, queue: publicQueueView(sessionId) })
      return true
    }

    if (sub === 'queue/reorder' && method === 'POST') {
      const body = await readJson(req)
      const wanted = Array.isArray(body.ids) ? body.ids.map((x: unknown) => String(x)) : []
      await withSessionLock(sessionId, async () => {
        const list = externalQueues.get(sessionId) ?? []
        const byId = new Map<string, ExternalQueuedItem>()
        for (const it of list) byId.set(it.id, it)
        const reordered: ExternalQueuedItem[] = []
        const seen = new Set<string>()
        for (const id of wanted) {
          const hit = byId.get(id)
          if (hit && !seen.has(id)) {
            reordered.push(hit)
            seen.add(id)
          }
        }
        for (const it of list) {
          if (!seen.has(it.id)) reordered.push(it)
        }
        if (reordered.length > 0) externalQueues.set(sessionId, reordered)
        else externalQueues.delete(sessionId)
        notifyQueueChanged(sessionId)
      })
      send(res, 200, { ok: true, sessionId, queue: publicQueueView(sessionId) })
      return true
    }

    const extQueueItemMatch = /^queue\/([^/]+)(?:\/(drop|fire|edit))?$/.exec(sub)
    if (extQueueItemMatch) {
      const itemId = decodeURIComponent(extQueueItemMatch[1] as string)
      const suffix = extQueueItemMatch[2] ?? ''
      const action =
        suffix === 'drop' || (suffix === '' && method === 'DELETE')
          ? 'drop'
          : suffix === 'edit' || (suffix === '' && method === 'PATCH')
            ? 'edit'
            : suffix === 'fire' && method === 'POST'
              ? 'fire'
              : ''
      if (action !== '') {
        let editText = ''
        if (action === 'edit') {
          const body = await readJson(req)
          editText = typeof body.text === 'string' ? body.text.trim() : ''
          if (editText === '') {
            send(res, 400, { error: 'text is empty' })
            return true
          }
        }
        const resObj = await withSessionLock(sessionId, async () => {
          const list = externalQueues.get(sessionId) ?? []
          const idx = list.findIndex((it) => it.id === itemId)
          if (idx < 0) return { found: false }
          if (action === 'drop') {
            list.splice(idx, 1)
            if (list.length === 0) externalQueues.delete(sessionId)
            notifyQueueChanged(sessionId)
            pruneQueueTimerIfIdle()
            return { found: true, dropped: true }
          }
          if (action === 'edit') {
            list[idx]!.text = editText
            notifyQueueChanged(sessionId)
            return { found: true, edited: true }
          }
          const picked = list.splice(idx, 1)[0]!
          if (list.length === 0) externalQueues.delete(sessionId)
          notifyQueueChanged(sessionId)
          pruneQueueTimerIfIdle()
          if (driver.isRunning(rawId)) {
            await driver.abort(rawId).catch(() => false)
            await new Promise((r) => setTimeout(r, 220))
          }
          await driver.sendMessage(rawId, picked.text, {
            images: picked.images,
            model: picked.model,
            cwd: picked.cwd,
          })
          return { found: true, fired: true }
        })
        if (!resObj.found) {
          send(res, 409, { error: 'queue item is no longer pending', queue: publicQueueView(sessionId) })
          return true
        }
        await record(deps.logFile, `200 QUEUE ${action} external session=${sessionId} id=${itemId}`)
        send(res, 200, { ok: true, sessionId, item: itemId, ...resObj, queue: publicQueueView(sessionId) })
        return true
      }
    }

    if (sub === 'stream/sign' && method === 'POST') {
      const exp = String(Math.floor(Date.now() / 1000) + deps.sigTtlSec)
      const sig = deps.sigOf('stream', sessionId, exp)
      send(res, 200, { ok: true, e: exp, sig })
      return true
    }

    if (sub === 'stream' && method === 'GET') {
      const limit = Number(url.searchParams.get('limit') ?? '50')
      await streamExternalSession(res, sessionId, rawId, driver, Number.isFinite(limit) && limit > 0 ? limit : 50)
      return true
    }

    if ((sub === 'abort' || sub === 'stop') && method === 'POST') {
      await driver.abort(rawId)
      send(res, 200, { ok: true, accepted: true })
      return true
    }

    if (sub === 'ask' && method === 'GET') {
      send(res, 200, { ok: true, ...buildAskPayload(driver, rawId) })
      return true
    }

    if ((sub === 'ask' || sub === 'questions/answer') && method === 'POST') {
      const body = await readJson(req)
      const askId =
        typeof body.callId === 'string'
          ? body.callId
          : typeof body.askId === 'string'
            ? body.askId
            : typeof body.id === 'string'
              ? body.id
              : ''
      const answers: Record<string, string> = {}
      if (Array.isArray(body.answers)) {
        for (const item of body.answers) {
          if (!item || typeof item !== 'object') continue
          const a = item as Record<string, unknown>
          const qid = typeof a.id === 'string' ? a.id : 'q0'
          const sel = Array.isArray(a.selected) && a.selected.length > 0 ? String(a.selected[0]) : ''
          const txt = typeof a.text === 'string' ? a.text : ''
          answers[qid] = sel || txt
        }
      } else if (body.answers && typeof body.answers === 'object') {
        for (const [k, v] of Object.entries(body.answers as Record<string, unknown>)) {
          answers[k] = typeof v === 'string' ? v : Array.isArray(v) ? String(v[0] ?? '') : String(v ?? '')
        }
      }
      const ok = await driver.answerAsk(rawId, askId, answers)
      send(res, ok ? 200 : 404, ok ? { ok: true } : { error: '未找到待处理的审批请求' })
      return true
    }

    if (sub === 'models' && method === 'GET') {
      const list = await driver.listModels()
      const msgInfo = await driver.getMessages(rawId, { limit: 1 }).catch(() => null)
      const curModel = msgInfo?.model ?? ''
      const curEffort = msgInfo?.reasoningEffort ?? ''
      send(res, 200, {
        ok: true,
        current: curModel
          ? { provider: resolved.backend, model: curModel, reasoningEffort: curEffort }
          : null,
        catalog: list.length > 0
          ? [
              {
                id: resolved.backend,
                name: driver.label,
                models: list.map((m) => ({
                  id: m.id,
                  name: m.name,
                  provider: m.provider,
                  description: m.description ?? '',
                  efforts: m.efforts ?? [],
                  defaultEffort: m.defaultEffort ?? '',
                })),
              },
            ]
          : [],
      })
      return true
    }

    if (sub === 'model' && method === 'POST') {
      const body = await readJson(req)
      const model = typeof body.model === 'string' ? body.model.trim() : ''
      const reasoningEffort = typeof body.reasoningEffort === 'string' ? body.reasoningEffort.trim() : ''
      if (!driver.setModel || !model) {
        send(res, 400, { error: `${driver.label} 暂不支持运行时切换模型` })
        return true
      }
      // 确保模型目录已加载，避免首次切换时 base+effort 映射缺失
      await driver.listModels().catch(() => [])
      const switched = await driver.setModel(rawId, model, reasoningEffort || undefined)
      if (!switched) {
        send(res, 400, { error: `${driver.label} 暂不支持运行时切换模型` })
        return true
      }
      await record(deps.logFile, `200 POST model external session=${sessionId} model=${model} effort=${reasoningEffort || '-'}`)
      send(res, 200, { ok: true, model: { provider: resolved.backend, model, reasoningEffort } })
      return true
    }

    if (sub === 'commands' && method === 'GET') {
      const cmds = driver.capabilities.compact
        ? [{ name: 'compact', description: '压缩当前会话上下文窗口', section: 'commands' }]
        : []
      send(res, 200, { ok: true, commands: cmds })
      return true
    }

    if (sub === 'commands/execute' && method === 'POST') {
      const body = await readJson(req)
      const line = typeof body.line === 'string' ? body.line.trim() : ''
      if ((line === '/compact' || line.startsWith('/compact ')) && driver.compactSession) {
        const ok = await driver.compactSession(rawId)
        send(res, ok ? 200 : 500, ok
          ? { ok: true, commandId: 'compact', kind: 'info', text: '已触发上下文压缩' }
          : { error: `${driver.label} 上下文压缩执行失败` })
        return true
      }
      send(res, 400, { error: `${driver.label} 暂不支持该斜杠指令` })
      return true
    }

    if (sub === 'compact' && method === 'POST') {
      if (!driver.compactSession) {
        send(res, 400, { error: `${driver.label} 暂不支持上下文压缩` })
        return true
      }
      const ok = await driver.compactSession(rawId)
      await record(deps.logFile, `200 POST compact external session=${sessionId}`)
      send(res, ok ? 200 : 500, ok ? { ok: true, sessionId } : { error: '压缩失败' })
      return true
    }

    if (sub === 'fork' && method === 'POST') {
      if (!driver.forkSession) {
        send(res, 400, { error: `${driver.label} 暂不支持分支新会话` })
        return true
      }
      const body = await readJson(req).catch((): Record<string, unknown> => ({}))
      const atSeq = typeof body.atSeq === 'number' && Number.isFinite(body.atSeq) ? body.atSeq : undefined
      const forkedSessionId = await driver.forkSession(rawId, { atSeq })
      if (!forkedSessionId) {
        send(res, 500, { error: `${driver.label} 分支创建失败` })
        return true
      }
      await record(deps.logFile, `200 POST fork external session=${sessionId} child=${forkedSessionId}`)
      send(res, 200, { ok: true, sessionId: forkedSessionId, atSeq: atSeq ?? null })
      return true
    }

    if (sub === 'stats' && method === 'GET') {
      const data = await driver.getMessages(rawId, { limit: 200 }).catch(() => null)
      if (data?.stats) {
        send(res, 200, { ok: true, stats: data.stats, context: data.context ?? null })
        return true
      }
      const msgs = data?.messages ?? []
      let userMsgs = 0
      let assistantMsgs = 0
      let toolCalls = 0
      for (const m of msgs) {
        if (m.role === 'user') userMsgs++
        else {
          assistantMsgs++
          toolCalls += m.tools?.length ?? 0
        }
      }
      send(res, 200, {
        ok: true,
        context: data?.context ?? null,
        stats: {
          turns: assistantMsgs,
          steps: assistantMsgs,
          userMsgs,
          assistantMsgs,
          toolCalls,
          tokens: { uncachedInputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 },
        },
      })
      return true
    }

    if (sub === 'team' && method === 'GET') {
      send(res, 200, { ok: true, enabled: false, sawMode: false, members: [], tasks: [] })
      return true
    }

    if (sub === 'goal' && method === 'GET') {
      send(res, 200, { ok: true, goal: null })
      return true
    }

    if (sub === '' && method === 'PATCH') {
      const body = await readJson(req)
      const title = typeof body.title === 'string' ? body.title.trim() : ''
      if (!title) {
        send(res, 400, { error: '会话标题不能为空' })
        return true
      }
      if (!driver.renameSession) {
        send(res, 400, { error: `${driver.label} 暂不支持重命名会话` })
        return true
      }
      const ok = await driver.renameSession(rawId, title)
      if (!ok) {
        send(res, 500, { error: `${driver.label} 重命名会话失败` })
        return true
      }
      await record(deps.logFile, `200 PATCH rename external session=${sessionId}`)
      send(res, 200, { ok: true, sessionId, title })
      return true
    }

    if (sub === 'archive' && method === 'POST') {
      if (!driver.archiveSession) {
        send(res, 400, { error: `${driver.label} 暂不支持归档会话` })
        return true
      }
      const ok = await driver.archiveSession(rawId, true)
      await record(deps.logFile, `200 POST archive external session=${sessionId}`)
      send(res, ok ? 200 : 500, ok ? { ok: true, sessionId, archived: true } : { error: '归档失败' })
      return true
    }

    if (sub === 'unarchive' && method === 'POST') {
      if (!driver.archiveSession) {
        send(res, 400, { error: `${driver.label} 暂不支持恢复归档会话` })
        return true
      }
      const ok = await driver.archiveSession(rawId, false)
      await record(deps.logFile, `200 POST unarchive external session=${sessionId}`)
      send(res, ok ? 200 : 500, ok ? { ok: true, sessionId, archived: false } : { error: '恢复失败' })
      return true
    }

    if (sub === 'pin' && method === 'POST') {
      if (!driver.pinSession) {
        send(res, 400, { error: `${driver.label} 暂不支持置顶会话` })
        return true
      }
      const body = await readJson(req)
      const pinned = body.pinned === true
      const ok = await driver.pinSession(rawId, pinned)
      await record(deps.logFile, `200 POST pin external session=${sessionId} pinned=${String(pinned)}`)
      send(res, ok ? 200 : 500, ok ? { ok: true, sessionId, pinned } : { error: '置顶操作失败' })
      return true
    }

    if ((sub === '' && method === 'DELETE') || (sub === 'delete' && method === 'POST')) {
      if (!driver.deleteSession) {
        send(res, 400, { error: `${driver.label} 暂不支持删除会话` })
        return true
      }
      const ok = await driver.deleteSession(rawId)
      await record(deps.logFile, `200 DELETE external session=${sessionId}`)
      send(res, ok ? 200 : 500, ok ? { ok: true, sessionId } : { error: '删除会话失败' })
      return true
    }

    // 工作区文件、Git 变更与远程终端统一交由 workspace-fs / git / terminal 路由处理（按外部会话 cwd 解析目录）
    if (
      sub === 'fs' || sub.startsWith('fs/')
      || sub === 'git' || sub.startsWith('git/')
      || sub === 'terminal' || sub.startsWith('terminal/')
    ) {
      return false
    }

    send(res, 400, { error: `${driver.label} 暂不支持该操作 (${sub || method})` })
    return true
  }

  return {
    tryHandle,
    disposeStreams: () => {
      if (queueDrainTimer !== null) {
        clearInterval(queueDrainTimer)
        queueDrainTimer = null
      }
      externalQueues.clear()
      queueSubscribers.clear()
      for (const close of Array.from(activeStreamClosers)) close()
    },
  }
}
