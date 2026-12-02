/**
 * Antigravity CLI 后端适配器（基于通用 ACP 引擎驱动 `agy acp` + 可选 `agent-mobile-bridge` 增强插件）：
 * - 按官方白名单顺序探测 `agy` -> `antigravity` -> `agy_acp_server` -> `antigravity-acp`；
 * - 通过 ACP stdio 协议完成会话新建、历史重放、流式增量输出、权限审批与模型切换；
 * - 当配套 `agent-mobile-bridge` 插件就绪时，接入毫秒级 Hook 同步、远程工具审批与 `ConversationService`
 *   重命名/归档/置顶/删除会话（并内置本地 `.pbtxt` 兜底，桌面未启动时同样可用）。
 */
import { randomUUID } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import type { BridgeBus, BridgeHookEvent } from '../bridge/bridge-bus.ts'
import { HttpError } from '../http-util.ts'
import { atomicWriteSync, dshHome } from '../state.ts'
import { cloneTaskSteps } from '../task-steps.ts'
import { AcpSessionBackend, type AcpCliSpec } from './acp-backend.ts'
import {
  clearAntigravityAborted,
  clearAntigravityLiveGrace,
  deleteAntigravityLocalArtifacts,
  findAntigravityProjectIdForCwd,
  invalidateAntigravitySessionIndex,
  isAntigravityStructurallyComplete,
  markAntigravityAborted,
  MOBILE_ATT_MARKER,
  MOBILE_MSG_MARKER,
  mutateAntigravityPbtxtAnnotation,
  probeAntigravityDiskActivity,
  readAntigravitySessionIndex,
  readAntigravityTranscript,
  setAntigravityBridgeLiveHint,
} from './antigravity-transcript.ts'
import type { ChatMessage } from '../transcript.ts'
import { killProcessTree, resolveCliCommand, spawnCli } from './process-util.ts'
import {
  formatSessionId,
  type BackendAskState,
  type BackendCapabilities,
  type BackendImageInput,
  type BackendMessagesResult,
  type BackendModelEffort,
  type BackendModelOption,
  type BackendPendingAsk,
  type BackendSessionRow,
  type BackendStreamEvent,
} from './types.ts'

export const ANTIGRAVITY_CAPABILITIES: BackendCapabilities = {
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
  compact: false,
  fork: false,
  archivePin: true,
  webConsole: false,
  renameSession: true,
  deleteSession: true,
}

const EFFORT_SUFFIX_RE = /^(.+)-(low|medium|high|xhigh)$/i
const EFFORT_ORDER: readonly string[] = ['low', 'medium', 'high', 'xhigh']
const EFFORT_LABELS: Record<string, string> = {
  low: 'Low',
  medium: 'Medium',
  high: 'High',
  xhigh: 'Extra',
}

function normMsgText(text: string): string {
  return text.replace(/\s+/g, ' ').trim()
}

function normMsgCompareKey(text: string): string {
  return text
    .replace(/\[已附带\s+\d+\s+张图片\]/g, '')
    .replace(/\s+/g, ' ')
    .trim()
}

export class AntigravityBackend extends AcpSessionBackend {
  readonly id = 'antigravity' as const
  readonly label = 'Antigravity'
  readonly kind = 'builtin' as const
  readonly capabilities = ANTIGRAVITY_CAPABILITIES

  private bridgeBus: BridgeBus | null = null
  private readonly createdRawIds = new Set<string>()
  private readonly deletedRawIds = new Set<string>()
  private readonly phoneTurnBuffer = new Map<string, ChatMessage[]>()
  private readonly pendingDrafts = new Map<string, { cwd: string; title: string; model: string; createdAt: number }>()
  private readonly draftToReal = new Map<string, string>()
  private readonly realToDraft = new Map<string, string>()
  private readonly desktopWatchers = new Set<string>()
  private readonly pendingDoneTimers = new Map<string, ReturnType<typeof setTimeout>>()
  private readonly desktopRunStateCache = new Map<string, { state: 'running' | 'idle'; checkedAt: number }>()
  private readonly lastNotifiedTurnKey = new Map<string, string>()
  private readonly rawVariantByKey = new Map<string, string>()
  private readonly groupedBaseIds = new Set<string>()
  private readonly defaultEffortByBase = new Map<string, string>()
  private modelsBgRefreshing = false

  attachBridgeBus(bus: BridgeBus): void {
    this.bridgeBus = bus
  }

  private resolveRawId(rawId: string): string {
    return this.draftToReal.get(rawId) ?? rawId
  }

  private emitAliased(rawId: string, ev: BackendStreamEvent): void {
    const realId = this.resolveRawId(rawId)
    this.emit(realId, ev)
    const draftId = this.realToDraft.get(realId)
    if (draftId && draftId !== realId) {
      this.emit(draftId, ev)
    }
  }

  private modelsCachePath(): string {
    return join(dshHome(), 'antigravity-models-cache.json')
  }

  private readModelsDiskCache(): BackendModelOption[] {
    try {
      const p = this.modelsCachePath()
      if (!existsSync(p)) return []
      const parsed = JSON.parse(readFileSync(p, 'utf8')) as unknown
      if (!parsed || typeof parsed !== 'object') return []
      const items = (parsed as { models?: unknown }).models
      if (!Array.isArray(items)) return []
      const out: BackendModelOption[] = []
      for (const x of items) {
        if (!x || typeof x !== 'object') continue
        const rec = x as Record<string, unknown>
        const id = typeof rec.id === 'string' ? rec.id.trim() : ''
        if (!id) continue
        out.push({
          id,
          name: typeof rec.name === 'string' && rec.name.trim() ? rec.name.trim() : id,
          provider: this.id,
          description: typeof rec.description === 'string' ? rec.description : undefined,
        })
      }
      return out
    } catch {
      return []
    }
  }

  private writeModelsDiskCache(raw: BackendModelOption[]): void {
    if (raw.length === 0) return
    try {
      const clean = raw.map((m) => ({
        id: m.id,
        name: m.name,
        description: m.description ?? undefined,
      }))
      atomicWriteSync(this.modelsCachePath(), `${JSON.stringify({ updatedAt: Date.now(), models: clean }, null, 2)}\n`)
    } catch {
      // ignore cache write failure
    }
  }

  private savePhoneImagesForDesktop(images: BackendImageInput[]): string[] {
    if (!images || images.length === 0) return []
    const dir = join(dshHome(), 'mobile-uploads')
    mkdirSync(dir, { recursive: true })
    const saved: string[] = []
    for (let i = 0; i < images.length; i++) {
      const img = images[i]
      if (!img?.data) continue
      const mime = (img.mime || 'image/png').toLowerCase()
      const ext = mime.includes('jpeg') || mime.includes('jpg')
        ? 'jpg'
        : mime.includes('webp')
          ? 'webp'
          : mime.includes('gif')
            ? 'gif'
            : 'png'
      const fname = `ag-${String(Date.now())}-${randomUUID().slice(0, 6)}-${String(i + 1)}.${ext}`
      const fullPath = join(dir, fname)
      try {
        writeFileSync(fullPath, Buffer.from(img.data, 'base64'))
        saved.push(fullPath)
      } catch {
        // skip unreadable image payload
      }
    }
    return saved
  }

  private formatDesktopPrompt(text: string, savedPaths: string[], wrapWithMobileMarker: boolean): string {
    const parts: string[] = []
    if (wrapWithMobileMarker) {
      parts.push(MOBILE_MSG_MARKER)
    }
    const cleanText = text.trim()
    if (cleanText) {
      parts.push(cleanText)
    }
    if (savedPaths.length > 0) {
      const list = savedPaths.map((p) => `- ${p}`).join('\n')
      parts.push(`${MOBILE_ATT_MARKER}\n用户从手机端上传了以下图片/文件，请先调用 read_file 查看后再回复：\n${list}`)
    }
    return parts.join('\n')
  }

  /**
   * 通过本机 Antigravity Language Server 的官方 `ConversationService/GetConversation`
   * 获取指定会话的权威实时运行态（`RUN_STATE_RUNNING` / `RUN_STATE_IDLE`），带短时内存缓存。
   */
  private async queryDesktopRunState(realId: string, maxCacheMs = 1500): Promise<'running' | 'idle' | 'unknown'> {
    if (!this.bridgeBus?.hasLiveAntigravityLs()) return 'unknown'
    const now = Date.now()
    const cached = this.desktopRunStateCache.get(realId)
    if (cached && now - cached.checkedAt < maxCacheMs) {
      return cached.state
    }
    const lsRes = await this.bridgeBus.callAntigravityConversationService(
      'GetConversation',
      { conversationId: realId },
      1500,
    ).catch(() => null)
    if (!lsRes?.ok) return 'unknown'
    const conv = (lsRes.data?.conversation && typeof lsRes.data.conversation === 'object'
      ? lsRes.data.conversation
      : lsRes.data) as Record<string, unknown> | undefined
    const stateObj = conv?.state && typeof conv.state === 'object'
      ? (conv.state as Record<string, unknown>)
      : null
    const runState = typeof stateObj?.runState === 'string' ? stateObj.runState : ''
    if (runState === 'RUN_STATE_RUNNING' || runState === 'RUN_STATE_CANCELLING') {
      this.desktopRunStateCache.set(realId, { state: 'running', checkedAt: now })
      return 'running'
    }
    if (runState === 'RUN_STATE_IDLE') {
      this.desktopRunStateCache.set(realId, { state: 'idle', checkedAt: now })
      return 'idle'
    }
    return 'unknown'
  }

  private cancelPendingDone(rawId: string): void {
    const realId = this.resolveRawId(rawId)
    const t = this.pendingDoneTimers.get(realId)
    if (t !== undefined) {
      clearTimeout(t)
      this.pendingDoneTimers.delete(realId)
    }
  }

  /**
   * 严格结构化确认回合真正完成（绝不单凭时间判定、绝不在中间步骤弹出通知）：
   * 1. 核验桌面 Language Server `GetConversation` 返回 `RUN_STATE_IDLE`（或离线且无运行态）；
   * 2. 对正常完成态，强制调用 `isAntigravityStructurallyComplete` 校验：
   *    SQLite 无 `status=2` 且末步为 `step_type=15 / status=3`（非工具/用户输入）、
   *    `transcript_full.jsonl` 末步为无工具终态 `PLANNER_RESPONSE DONE`、且末尾助手气泡正文非空；
   * 3. 以真实步号+消息数构成确定性 `turnKey`，同一最终答复永不重复触发通知。
   */
  private scheduleConfirmedDone(rawId: string, status: string): void {
    const realId = this.resolveRawId(rawId)
    this.cancelPendingDone(realId)
    const timer = setTimeout(() => {
      this.pendingDoneTimers.delete(realId)
      void (async () => {
        if (this.deletedRawIds.has(realId)) return
        if (super.isRunning(realId)) return
        this.desktopRunStateCache.delete(realId)
        const lsState = await this.queryDesktopRunState(realId, 0)
        if (lsState === 'running') return
        if (lsState === 'unknown') {
          if (this.bridgeBus?.isSessionRunningViaBridge('antigravity', realId) === true) return
          const disk = probeAntigravityDiskActivity(realId)
          if (disk.running) return
        }
        const isFailure = status === 'error' || status === 'interrupted'
        let turnKey = ''
        if (!isFailure) {
          const check = isAntigravityStructurallyComplete(realId)
          if (!check.complete) {
            // 中间步骤（例如刚结束工具步、还在等待模型/子任务）绝不发出完成通知
            return
          }
          turnKey = check.turnKey
          if (this.lastNotifiedTurnKey.get(realId) === turnKey) {
            clearAntigravityLiveGrace(realId)
            this.bridgeBus?.markSessionIdle('antigravity', realId)
            this.emitAliased(realId, { type: 'done', running: false })
            return
          }
          this.lastNotifiedTurnKey.set(realId, turnKey)
        }
        clearAntigravityLiveGrace(realId)
        this.bridgeBus?.markSessionIdle('antigravity', realId)
        this.emitAliased(realId, { type: 'done', running: false })
        this.triggerNotify(realId, 'done', status, turnKey || undefined)
      })()
    }, 1_800)
    this.pendingDoneTimers.set(realId, timer)
  }

  /**
   * 监测由手机直通 Antigravity 桌面端 Language Server 触发的回合运行状态，
   * 桌面完成后立即触发 done 事件（驱动队列自动续发与 HMS Push 通知）。
   */
  private watchDesktopTurnCompletion(realId: string): void {
    if (this.desktopWatchers.has(realId)) return
    this.desktopWatchers.add(realId)
    const startedAt = Date.now()
    const maxWatchMs = 15 * 60 * 1000

    void (async () => {
      let sawRunning = false
      let idleConsecutive = 0
      try {
        while (Date.now() - startedAt < maxWatchMs) {
          await new Promise((r) => setTimeout(r, 900))
          if (this.deletedRawIds.has(realId)) return

          const lsRes = await this.bridgeBus?.callAntigravityConversationService(
            'GetConversation',
            { conversationId: realId },
            4000,
          )
          const conv = (lsRes?.data?.conversation && typeof lsRes.data.conversation === 'object'
            ? lsRes.data.conversation
            : lsRes?.data) as Record<string, unknown> | undefined
          const stateObj = conv?.state && typeof conv.state === 'object'
            ? (conv.state as Record<string, unknown>)
            : null
          const runState = typeof stateObj?.runState === 'string' ? stateObj.runState : ''
          const disk = probeAntigravityDiskActivity(realId)
          const bridgeRunning = this.bridgeBus?.isSessionRunningViaBridge('antigravity', realId) === true

          const currentlyRunning =
            runState === 'RUN_STATE_RUNNING'
            || runState === 'RUN_STATE_CANCELLING'
            || disk.running
            || bridgeRunning

          if (currentlyRunning) {
            sawRunning = true
            idleConsecutive = 0
            this.cancelPendingDone(realId)
            this.emitAliased(realId, { type: 'status', running: true })
            continue
          }

          if (runState === 'RUN_STATE_IDLE' || (!lsRes?.ok && !disk.running)) {
            const elapsed = Date.now() - startedAt
            const structural = isAntigravityStructurallyComplete(realId)
            if ((sawRunning || elapsed >= 3600) && (structural.complete || (runState === 'RUN_STATE_IDLE' && elapsed >= 12_000))) {
              idleConsecutive += 1
              if (idleConsecutive >= 2) {
                clearAntigravityLiveGrace(realId)
                this.bridgeBus?.markSessionIdle('antigravity', realId)
                this.desktopRunStateCache.set(realId, { state: 'idle', checkedAt: Date.now() })
                if (structural.complete) {
                  this.scheduleConfirmedDone(realId, 'completed')
                } else {
                  this.emitAliased(realId, { type: 'done', running: false })
                }
                return
              }
            }
          }
        }
      } finally {
        this.desktopWatchers.delete(realId)
      }
    })()
  }

  protected override normalizeModelsCatalog(raw: BackendModelOption[]): BackendModelOption[] {
    this.rawVariantByKey.clear()
    this.groupedBaseIds.clear()
    this.defaultEffortByBase.clear()

    interface Bucket {
      baseId: string
      baseName: string
      variants: Array<{ effort: string; rawId: string; rawName: string; desc?: string }>
    }

    const order: string[] = []
    const buckets = new Map<string, Bucket>()
    const standalone = new Map<string, BackendModelOption>()

    for (const item of raw) {
      const m = EFFORT_SUFFIX_RE.exec(item.id)
      if (!m) {
        if (!standalone.has(item.id)) {
          standalone.set(item.id, { ...item, efforts: [], defaultEffort: '' })
          order.push(`S:${item.id}`)
        }
        continue
      }
      const baseId = (m[1] as string).toLowerCase()
      const effort = (m[2] as string).toLowerCase()
      const cleanName = item.name.replace(/\s*\((low|medium|high|xhigh|extra)\)\s*$/i, '').trim() || baseId
      let b = buckets.get(baseId)
      if (!b) {
        b = { baseId, baseName: cleanName, variants: [] }
        buckets.set(baseId, b)
        order.push(`G:${baseId}`)
      }
      if (!b.variants.some((v) => v.effort === effort)) {
        b.variants.push({ effort, rawId: item.id, rawName: item.name, desc: item.description })
      }
    }

    const out: BackendModelOption[] = []
    for (const token of order) {
      if (token.startsWith('S:')) {
        const s = standalone.get(token.slice(2))
        if (s) out.push(s)
        continue
      }
      const b = buckets.get(token.slice(2))
      if (!b) continue
      if (b.variants.length <= 1) {
        const only = b.variants[0]
        if (only) {
          out.push({
            id: only.rawId,
            name: only.rawName,
            provider: this.id,
            description: only.desc,
            efforts: [],
            defaultEffort: '',
          })
        }
        continue
      }
      b.variants.sort((a, c) => {
        const ia = EFFORT_ORDER.indexOf(a.effort)
        const ic = EFFORT_ORDER.indexOf(c.effort)
        return (ia < 0 ? 99 : ia) - (ic < 0 ? 99 : ic)
      })
      const efforts: BackendModelEffort[] = []
      for (const v of b.variants) {
        this.rawVariantByKey.set(`${b.baseId}|${v.effort}`, v.rawId)
        efforts.push({ id: v.effort, name: EFFORT_LABELS[v.effort] ?? v.effort })
      }
      const defEff = b.variants.some((v) => v.effort === 'high')
        ? 'high'
        : (b.variants.some((v) => v.effort === 'medium') ? 'medium' : (b.variants[0]?.effort ?? ''))
      this.groupedBaseIds.add(b.baseId)
      this.defaultEffortByBase.set(b.baseId, defEff)
      out.push({
        id: b.baseId,
        name: b.baseName,
        provider: this.id,
        description: b.variants[0]?.desc,
        efforts,
        defaultEffort: defEff,
      })
    }
    return out
  }

  private presentModelSelection(rawModel: string): { model: string; reasoningEffort: string } {
    const trimmed = rawModel.trim()
    if (!trimmed) return { model: '', reasoningEffort: '' }
    const m = EFFORT_SUFFIX_RE.exec(trimmed)
    if (m) {
      const baseId = (m[1] as string).toLowerCase()
      const effort = (m[2] as string).toLowerCase()
      if (this.groupedBaseIds.has(baseId) || this.cachedModels.length === 0) {
        return { model: baseId, reasoningEffort: effort }
      }
    }
    if (this.groupedBaseIds.has(trimmed.toLowerCase())) {
      const baseId = trimmed.toLowerCase()
      return { model: baseId, reasoningEffort: this.defaultEffortByBase.get(baseId) ?? '' }
    }
    return { model: trimmed, reasoningEffort: '' }
  }

  protected override resolveModelTarget(
    model: string,
    reasoningEffort?: string,
  ): { acpModelId: string; baseModel?: string; thoughtLevel?: string } {
    const cleanModel = model.trim()
    const cleanEffort = (reasoningEffort ?? '').trim().toLowerCase()
    const m = EFFORT_SUFFIX_RE.exec(cleanModel)
    if (m) {
      const baseId = (m[1] as string).toLowerCase()
      const eff = cleanEffort || (m[2] as string).toLowerCase()
      const mapped = this.rawVariantByKey.get(`${baseId}|${eff}`) ?? `${baseId}-${eff}`
      return { acpModelId: mapped, baseModel: baseId, thoughtLevel: eff }
    }
    const lower = cleanModel.toLowerCase()
    if (cleanEffort) {
      const mapped = this.rawVariantByKey.get(`${lower}|${cleanEffort}`) ?? `${cleanModel}-${cleanEffort}`
      return { acpModelId: mapped, baseModel: cleanModel, thoughtLevel: cleanEffort }
    }
    if (this.groupedBaseIds.has(lower)) {
      const defEff = this.defaultEffortByBase.get(lower) ?? 'high'
      const mapped = this.rawVariantByKey.get(`${lower}|${defEff}`) ?? `${cleanModel}-${defEff}`
      return { acpModelId: mapped, baseModel: cleanModel, thoughtLevel: defEff }
    }
    return { acpModelId: cleanModel, baseModel: cleanModel }
  }

  protected override onPhoneTurnMessage(rawId: string, msg: ChatMessage): void {
    const textNorm = normMsgText(msg.text)
    if (!textNorm && !msg.thinking && (!msg.tools || msg.tools.length === 0)) return
    let buf = this.phoneTurnBuffer.get(rawId)
    if (!buf) {
      buf = []
      this.phoneTurnBuffer.set(rawId, buf)
    }
    buf.push({
      ...msg,
      tools: msg.tools ? msg.tools.map((t) => ({ ...t })) : undefined,
    })
    if (buf.length > 20) {
      buf.splice(0, buf.length - 20)
    }
  }

  handleBridgeHookEvent(ev: BridgeHookEvent): void {
    if (ev.backend !== 'antigravity' || !ev.rawId) return
    const cache = this.getOrCreateCache(ev.rawId, ev.cwd)
    if (ev.model && (!cache.pinnedModel || Date.now() > cache.pinnedModelAt + 3000)) {
      cache.model = ev.model
    }
    cache.updatedAt = Date.now()
    this.desktopRunStateCache.delete(ev.rawId)

    if (ev.event === 'Stop' || ev.isStop) {
      clearAntigravityLiveGrace(ev.rawId)
      this.bridgeBus?.markSessionIdle('antigravity', ev.rawId)
      // 若当前没有本机手机发起的 ACP 回合在跑，经静默确认后发出桌面端完成通知（防中间步骤误报多次）
      if (!super.isRunning(ev.rawId)) {
        this.scheduleConfirmedDone(ev.rawId, ev.terminationReason === 'ERROR' ? 'error' : 'completed')
      }
      return
    }

    if (ev.event === 'PostInvocation') {
      // 单次模型响应完成：若后续有工具调用会立刻触发 PreToolUse，不再用 PostInvocation 延长运行态租期
      return
    }

    if (ev.event === 'PreToolUse' && ev.toolName) {
      this.cancelPendingDone(ev.rawId)
      setAntigravityBridgeLiveHint(ev.rawId, {
        running: true,
        toolId: ev.toolId,
        toolName: ev.toolName,
        toolInput: ev.toolInput,
        toolStatus: 'run',
      })
      // 桌面端执行工具时只驱动磁盘快照刷新，避免在 routes/backends.ts 生成第二个冲突的 liveAssistant 气泡
      this.emitAliased(ev.rawId, { type: 'status', running: true })
      return
    }

    if (ev.event === 'PostToolUse' && ev.toolName) {
      this.cancelPendingDone(ev.rawId)
      setAntigravityBridgeLiveHint(ev.rawId, {
        running: true,
        toolId: ev.toolId,
        toolName: ev.toolName,
        toolStatus: ev.error ? 'err' : 'ok',
      })
      this.emitAliased(ev.rawId, { type: 'status', running: true })
      return
    }

    this.cancelPendingDone(ev.rawId)
    setAntigravityBridgeLiveHint(ev.rawId, { running: true })
    this.emitAliased(ev.rawId, { type: 'status', running: true })
  }

  handleBridgeApprovalChanged(rawId: string, ask: BackendPendingAsk | null): void {
    this.emitAliased(rawId, { type: 'ask', asking: ask !== null, ask })
    if (ask !== null) {
      this.triggerNotify(rawId, 'asking')
    }
  }

  /** 记录每个会话最近一次明确记录的回合结束态（completed / interrupted / error），避免网关返回 null 被误判为已中断。 */
  private lastTurnStatusBySession = new Map<string, string>()

  getLastTurnStatus(rawId: string): string | null {
    const realId = this.resolveRawId(rawId)
    if (this.isRunning(realId)) return null
    return this.lastTurnStatusBySession.get(realId) ?? 'completed'
  }

  private triggerNotify(rawId: string, kind: 'done' | 'asking', status?: string, turnKey?: string): void {
    const realId = this.resolveRawId(rawId)
    if (kind === 'done') {
      this.lastTurnStatusBySession.set(realId, status || 'completed')
    }
    const title = this.sessions.get(realId)?.title || this.defaultSessionTitle(false)
    const hook = (this as unknown as {
      notifyHook?: ((e: { sessionId: string; title: string; kind: 'done' | 'asking'; status?: string; turnKey?: string }) => void) | null
    }).notifyHook
    try {
      hook?.({ sessionId: formatSessionId(this.id, realId), title, kind, status, turnKey })
    } catch {
      // isolate notify errors
    }
  }

  protected autoApprovePermissions(): boolean {
    return true
  }

  protected override autoInitForList(): boolean {
    return false
  }

  override isRunning(rawId: string): boolean {
    const realId = this.resolveRawId(rawId)
    if (this.pendingDrafts.has(realId)) return false
    if (super.isRunning(realId)) return true
    const lsCached = this.desktopRunStateCache.get(realId)
    if (lsCached && Date.now() - lsCached.checkedAt < 2500) {
      return lsCached.state === 'running'
    }
    if (this.bridgeBus?.isSessionRunningViaBridge('antigravity', realId)) return true
    return probeAntigravityDiskActivity(realId).running
  }

  override getAsk(rawId: string): BackendAskState {
    const realId = this.resolveRawId(rawId)
    const bridgeAsk = this.bridgeBus?.getPendingApproval('antigravity', realId) ?? null
    if (bridgeAsk) return { pending: bridgeAsk }
    return super.getAsk(realId)
  }

  override async answerAsk(rawId: string, askId: string, answers: Record<string, string>): Promise<boolean> {
    const realId = this.resolveRawId(rawId)
    if (this.bridgeBus?.answerPendingApproval('antigravity', realId, askId, answers)) {
      return true
    }
    return await super.answerAsk(realId, askId, answers)
  }

  override async createSession(cwd: string, opts?: { title?: string; model?: string }): Promise<BackendSessionRow> {
    if (this.bridgeBus?.hasLiveAntigravityLs()) {
      const draftId = `draft-${randomUUID().slice(0, 12)}`
      const cleanCwd = cwd.trim() || homedir()
      const cleanTitle = (opts?.title ?? '').trim() || this.defaultSessionTitle(true)
      const cleanModel = (opts?.model ?? '').trim()
      const now = Date.now()
      this.pendingDrafts.set(draftId, {
        cwd: cleanCwd,
        title: (opts?.title ?? '').trim(),
        model: cleanModel,
        createdAt: now,
      })
      const cache = this.getOrCreateCache(draftId, cleanCwd, cleanTitle)
      cache.updatedAt = now
      cache.loaded = true
      if (cleanModel) {
        cache.model = cleanModel
        cache.pinnedModel = cleanModel
        cache.pinnedModelAt = now
      }
      const pm = this.presentModelSelection(cleanModel)
      return {
        id: formatSessionId(this.id, draftId),
        rawId: draftId,
        backend: this.id,
        title: cleanTitle,
        cwd: this.isSameDirPath(cleanCwd, homedir()) ? '' : cleanCwd,
        updatedAt: now,
        running: false,
        asking: false,
        model: pm.model ? { provider: this.id, model: pm.model, reasoningEffort: pm.reasoningEffort } : null,
      }
    }
    const row = await super.createSession(cwd, opts)
    this.createdRawIds.add(row.rawId)
    this.deletedRawIds.delete(row.rawId)
    return row
  }

  override async sendMessage(
    rawId: string,
    text: string,
    opts?: { images?: BackendImageInput[]; model?: string; cwd?: string },
  ): Promise<{ ok: boolean; runId?: string; status?: string }> {
    const realId = this.resolveRawId(rawId)
    this.cancelPendingDone(realId)
    clearAntigravityAborted(realId)
    this.lastTurnStatusBySession.delete(realId)
    this.bridgeBus?.clearAbort('antigravity', realId)
    this.deletedRawIds.delete(realId)

    const imgList = opts?.images ?? []
    const imgSummary = imgList.length === 1
      ? '[已附带 1 张图片]'
      : (imgList.length > 1 ? `[已附带 ${String(imgList.length)} 张图片]` : '')
    const optimisticUserText = text.trim()
      ? (imgSummary ? `${text.trim()}\n${imgSummary}` : text.trim())
      : imgSummary

    // 路径 A：手机新建的待发草稿会话 -> 首次发送直接经桌面官方 ConversationService/CreateConversation 落盘运行
    const draft = this.pendingDrafts.get(rawId)
    if (draft) {
      if (this.bridgeBus?.hasLiveAntigravityLs()) {
        const savedPaths = this.savePhoneImagesForDesktop(imgList)
        const promptText = this.formatDesktopPrompt(text, savedPaths, false)
        const draftCache = this.sessions.get(rawId)
        const effectiveCwd = (opts?.cwd ?? '').trim() || draft.cwd
        const projectId = findAntigravityProjectIdForCwd(effectiveCwd)
        const chosenRawModel = (opts?.model ?? '').trim() || draftCache?.pinnedModel || draft.model || ''
        const resolvedModel = chosenRawModel ? this.resolveModelTarget(chosenRawModel).acpModelId : ''

        const payload: Record<string, unknown> = {
          prompt: [{ text: promptText }],
        }
        if (projectId) payload.projectId = projectId
        if (draft.title) payload.title = draft.title
        if (resolvedModel) payload.model = resolvedModel

        const created = await this.bridgeBus.callAntigravityConversationService('CreateConversation', payload, 12_000)
        const convObj = created.data?.conversation && typeof created.data.conversation === 'object'
          ? (created.data.conversation as Record<string, unknown>)
          : null
        const newCid = typeof convObj?.id === 'string' ? convObj.id.trim() : ''
        if (created.ok && newCid) {
          this.draftToReal.set(rawId, newCid)
          this.realToDraft.set(newCid, rawId)
          this.pendingDrafts.delete(rawId)
          this.createdRawIds.add(newCid)
          invalidateAntigravitySessionIndex()

          const realCache = this.getOrCreateCache(newCid, effectiveCwd, draft.title || draftCache?.title)
          realCache.updatedAt = Date.now()
          if (resolvedModel) {
            realCache.model = resolvedModel
            realCache.pinnedModel = resolvedModel
            realCache.pinnedModelAt = Date.now()
          }
          if (optimisticUserText) {
            this.onPhoneTurnMessage(newCid, {
              seq: 1,
              role: 'user',
              text: optimisticUserText,
              time: Date.now(),
            })
          }
          this.desktopRunStateCache.set(newCid, { state: 'running', checkedAt: Date.now() })
          setAntigravityBridgeLiveHint(newCid, { running: true })
          this.emitAliased(newCid, { type: 'status', running: true })
          this.watchDesktopTurnCompletion(newCid)
          return { ok: true, runId: `ag-desktop-${randomUUID().slice(0, 8)}`, status: 'desktop-synced' }
        }
      }

      // 桌面端已关闭或直通失败：自动退回本地 ACP 进程建会话并续发
      const acpRow = await super.createSession(draft.cwd, {
        title: draft.title || undefined,
        model: (opts?.model ?? '').trim() || draft.model || undefined,
      })
      this.draftToReal.set(rawId, acpRow.rawId)
      this.realToDraft.set(acpRow.rawId, rawId)
      this.pendingDrafts.delete(rawId)
      this.createdRawIds.add(acpRow.rawId)
      return await super.sendMessage(acpRow.rawId, text, opts)
    }

    // 路径 B：已有桌面会话 + Antigravity 桌面端在线 -> 直接经官方 `agentapi send-message` 投递进桌面 Language Server
    if (this.bridgeBus?.hasLiveAntigravityLs()) {
      const savedPaths = this.savePhoneImagesForDesktop(imgList)
      const wrapped = this.formatDesktopPrompt(text, savedPaths, true)
      let apiRes = await this.bridgeBus.callAntigravityAgentApi(
        ['send-message', '--title=Agent Mobile', realId, wrapped],
        20_000,
      )
      // 桌面端在线但偶发瞬时繁忙（非断开连接）：短暂退避后原地重试 1 次，避免误触发冲突的离线 ACP 子进程
      if (!apiRes.ok && !apiRes.disconnected && this.bridgeBus.hasLiveAntigravityLs()) {
        await new Promise((r) => setTimeout(r, 350))
        apiRes = await this.bridgeBus.callAntigravityAgentApi(
          ['send-message', '--title=Agent Mobile', realId, wrapped],
          20_000,
        )
      }
      if (apiRes.ok) {
        const cache = this.getOrCreateCache(realId, opts?.cwd)
        cache.updatedAt = Date.now()
        if (optimisticUserText) {
          this.onPhoneTurnMessage(realId, {
            seq: cache.messages.length + 1,
            role: 'user',
            text: optimisticUserText,
            time: Date.now(),
          })
        }
        this.desktopRunStateCache.set(realId, { state: 'running', checkedAt: Date.now() })
        setAntigravityBridgeLiveHint(realId, { running: true })
        this.emitAliased(realId, { type: 'status', running: true })
        this.watchDesktopTurnCompletion(realId)
        return { ok: true, runId: `ag-desktop-${randomUUID().slice(0, 8)}`, status: 'desktop-synced' }
      }
      if (!apiRes.disconnected && this.bridgeBus.hasLiveAntigravityLs()) {
        throw new HttpError(502, `Antigravity 桌面端投递失败：${apiRes.error || '请稍后重试'}`)
      }
      // 桌面端确实已退出或连接失效：降级到离线 ACP 通道继续完成投递
    }

    return await super.sendMessage(realId, text, opts)
  }

  override async abort(rawId: string): Promise<boolean> {
    const realId = this.resolveRawId(rawId)
    this.cancelPendingDone(realId)
    markAntigravityAborted(realId)
    this.desktopRunStateCache.set(realId, { state: 'idle', checkedAt: Date.now() })
    this.lastTurnStatusBySession.set(realId, 'interrupted')
    this.bridgeBus?.requestAbort('antigravity', realId)
    this.bridgeBus?.markSessionIdle('antigravity', realId)
    const acpAborted = super.isRunning(realId) ? await super.abort(realId) : false
    if (!acpAborted) {
      this.emitAliased(realId, { type: 'done', running: false })
    }
    return true
  }

  override async setModel(rawId: string, model: string, reasoningEffort?: string): Promise<boolean> {
    const draft = this.pendingDrafts.get(rawId)
    if (draft) {
      const target = this.resolveModelTarget(model, reasoningEffort)
      draft.model = target.acpModelId
      const cache = this.getOrCreateCache(rawId, draft.cwd, draft.title)
      cache.model = target.acpModelId
      cache.pinnedModel = target.acpModelId
      cache.pinnedEffort = target.thoughtLevel ?? ''
      cache.pinnedModelAt = Date.now()
      return true
    }
    const realId = this.resolveRawId(rawId)
    if (this.bridgeBus?.hasLiveAntigravityLs() && !super.isRunning(realId)) {
      throw new HttpError(
        400,
        'Antigravity 桌面直连同步模式下，已有会话沿用桌面端选定模型；如需更换请在 Antigravity 桌面端切换，或在手机新建会话时指定模型',
      )
    }
    return await super.setModel(realId, model, reasoningEffort)
  }

  async renameSession(rawId: string, title: string): Promise<boolean> {
    const cleanTitle = title.trim()
    if (!cleanTitle) return false
    const draft = this.pendingDrafts.get(rawId)
    if (draft) {
      draft.title = cleanTitle
      const cache = this.sessions.get(rawId)
      if (cache) cache.title = cleanTitle
      return true
    }
    const realId = this.resolveRawId(rawId)
    const lsRes = await this.bridgeBus?.callAntigravityConversationService('UpdateConversation', {
      conversationId: realId,
      annotations: { title: cleanTitle },
    })
    const localOk = mutateAntigravityPbtxtAnnotation(realId, { title: cleanTitle })
    const cache = this.sessions.get(realId)
    if (cache) cache.title = cleanTitle
    invalidateAntigravitySessionIndex()
    return Boolean(lsRes?.ok || localOk)
  }

  async archiveSession(rawId: string, archived: boolean): Promise<boolean> {
    if (this.pendingDrafts.has(rawId)) {
      if (archived) {
        this.pendingDrafts.delete(rawId)
        this.sessions.delete(rawId)
      }
      return true
    }
    const realId = this.resolveRawId(rawId)
    const lsRes = await this.bridgeBus?.callAntigravityConversationService('UpdateConversation', {
      conversationId: realId,
      annotations: { archived },
    })
    const localOk = mutateAntigravityPbtxtAnnotation(realId, { archived })
    if (archived) {
      this.createdRawIds.delete(realId)
    }
    invalidateAntigravitySessionIndex()
    return Boolean(lsRes?.ok || localOk)
  }

  async pinSession(rawId: string, pinned: boolean): Promise<boolean> {
    if (this.pendingDrafts.has(rawId)) return true
    const realId = this.resolveRawId(rawId)
    const lsRes = await this.bridgeBus?.callAntigravityConversationService('UpdateConversation', {
      conversationId: realId,
      annotations: { pinned },
    })
    const localOk = mutateAntigravityPbtxtAnnotation(realId, { pinned })
    invalidateAntigravitySessionIndex()
    return Boolean(lsRes?.ok || localOk)
  }

  async deleteSession(rawId: string): Promise<boolean> {
    if (this.pendingDrafts.has(rawId)) {
      this.pendingDrafts.delete(rawId)
      this.sessions.delete(rawId)
      return true
    }
    const realId = this.resolveRawId(rawId)
    await this.abort(realId).catch(() => false)
    const lsRes = await this.bridgeBus?.callAntigravityConversationService('DeleteConversation', {
      conversationId: realId,
    })
    const localOk = deleteAntigravityLocalArtifacts(realId)
    this.sessions.delete(realId)
    this.phoneTurnBuffer.delete(realId)
    this.createdRawIds.delete(realId)
    this.deletedRawIds.add(realId)
    invalidateAntigravitySessionIndex()
    return Boolean(lsRes?.ok || localOk)
  }

  private isSameDirPath(a: string, b: string): boolean {
    const norm = (s: string): string => s.trim().replace(/\\/g, '/').replace(/\/+$/, '').toLowerCase()
    const na = norm(a)
    const nb = norm(b)
    return na !== '' && na === nb
  }

  override async listSessions(limit = 40, opts?: { includeArchived?: boolean }): Promise<BackendSessionRow[]> {
    const includeArchived = opts?.includeArchived === true
    const index = readAntigravitySessionIndex()
    const home = homedir()
    const byId = new Map<string, BackendSessionRow>()

    // 磁盘索引已有会话且 ACP 子进程未启动时，不再主动冷启冗余 `agy acp` 进程（省内存且避免争抢 SQLite）
    const shouldQueryAcp = index.size === 0 || this.client !== null
    const rawRows = shouldQueryAcp ? await super.listSessions(Math.max(limit * 5, 200)) : []

    for (const row of rawRows) {
      if (this.deletedRawIds.has(row.rawId) || this.draftToReal.has(row.rawId)) continue
      const meta = index.get(row.rawId)
      const inMemRunning = super.isRunning(row.rawId)
      const isCreatedHere = this.createdRawIds.has(row.rawId)
      // 若磁盘索引已就绪但该条会话既不在索引里、也非本机刚创建/运行中，视为非用户残留桩会话予以剔除
      if (index.size > 0 && !meta && !inMemRunning && !isCreatedHere) {
        continue
      }
      if (meta && (meta.isSubagent || meta.killed || meta.isOrphanStub) && !inMemRunning && !isCreatedHere) {
        continue
      }
      if (meta?.archived && !inMemRunning) {
        this.createdRawIds.delete(row.rawId)
        if (!includeArchived) continue
      }
      byId.set(row.rawId, row)
    }

    // 保留尚未发首条消息的手机端草稿会话（30 分钟内）
    const draftCutoff = Date.now() - 30 * 60 * 1000
    for (const [draftId, draft] of this.pendingDrafts.entries()) {
      if (draft.createdAt < draftCutoff) {
        this.pendingDrafts.delete(draftId)
        this.sessions.delete(draftId)
        continue
      }
      if (byId.has(draftId)) continue
      const cache = this.sessions.get(draftId)
      const pm = this.presentModelSelection(cache?.pinnedModel || draft.model || '')
      byId.set(draftId, {
        id: formatSessionId(this.id, draftId),
        rawId: draftId,
        backend: this.id,
        title: cache?.title || draft.title || this.defaultSessionTitle(true),
        cwd: this.isSameDirPath(draft.cwd, home) ? '' : draft.cwd,
        updatedAt: cache?.updatedAt || draft.createdAt,
        running: false,
        asking: false,
        archived: false,
        pinned: false,
        model: pm.model ? { provider: this.id, model: pm.model, reasoningEffort: pm.reasoningEffort } : null,
      })
    }

    // 补充桌面端 conversation_summaries.db 中存在但 ACP 列表暂未返回的会话
    for (const meta of index.values()) {
      if (this.deletedRawIds.has(meta.rawId) || byId.has(meta.rawId)) continue
      if (meta.isSubagent || meta.killed || meta.isOrphanStub) continue
      if (meta.archived && !includeArchived) continue
      const displayCwd = meta.workspaceUri ? this.normalizeSessionCwd(meta.workspaceUri) : ''
      const title = meta.title || this.defaultSessionTitle(false)
      const cache = this.getOrCreateCache(meta.rawId, displayCwd || home, title)
      if (meta.updatedAt > 0) cache.updatedAt = meta.updatedAt
      byId.set(meta.rawId, {
        id: formatSessionId(this.id, meta.rawId),
        rawId: meta.rawId,
        backend: this.id,
        title: meta.title || cache.title,
        cwd: displayCwd,
        updatedAt: meta.updatedAt > 0 ? meta.updatedAt : cache.updatedAt,
        running: cache.running,
        asking: this.getAsk(meta.rawId).pending !== null,
        archived: meta.archived,
        pinned: meta.pinned,
        model: cache.model ? { provider: this.id, model: cache.model, reasoningEffort: '' } : null,
      })
    }

    const activeRows: BackendSessionRow[] = []
    const archivedRows: BackendSessionRow[] = []
    for (const row of byId.values()) {
      const meta = index.get(row.rawId)
      const disk = probeAntigravityDiskActivity(row.rawId)

      if (meta?.title) row.title = meta.title
      row.archived = meta?.archived === true
      row.pinned = meta?.pinned === true
      row.asking = this.getAsk(row.rawId).pending !== null

      if (meta?.workspaceUri) {
        row.cwd = this.normalizeSessionCwd(meta.workspaceUri)
      } else if (this.isSameDirPath(row.cwd, home)) {
        // 未分配 Project 的会话不展示系统用户主目录名
        row.cwd = ''
      }

      // 优先采信磁盘真实活跃时间，彻底覆盖 ACP session/list 缺省回退生成的网关启动时刻
      const authoritativeUpdatedAt = Math.max(meta?.updatedAt ?? 0, disk.updatedAt)
      if (authoritativeUpdatedAt > 0) {
        row.updatedAt = authoritativeUpdatedAt
        const cache = this.getOrCreateCache(row.rawId, row.cwd || home, row.title)
        cache.updatedAt = authoritativeUpdatedAt
      }

      // 注意：严禁把桌面端运行态回写进 AcpSessionCache.running，否则会污染 super.isRunning() 形成永久“进行中”自锁！
      const liveRunning =
        super.isRunning(row.rawId)
        || disk.running
        || this.bridgeBus?.isSessionRunningViaBridge('antigravity', row.rawId) === true
      row.running = liveRunning
      if (!liveRunning) {
        row.lastTurnStatus = this.lastTurnStatusBySession.get(row.rawId) ?? 'completed'
      } else {
        row.lastTurnStatus = undefined
      }
      if (disk.model && !row.model) {
        const pm = this.presentModelSelection(disk.model)
        row.model = { provider: this.id, model: pm.model || disk.model, reasoningEffort: pm.reasoningEffort }
      } else if (row.model && row.model.model) {
        const pm = this.presentModelSelection(row.model.model)
        row.model = { provider: this.id, model: pm.model || row.model.model, reasoningEffort: pm.reasoningEffort || row.model.reasoningEffort }
      }
      if (disk.preview) {
        row.preview = disk.preview
      } else if (meta?.preview && !row.preview) {
        row.preview = meta.preview
      }

      if (row.archived) {
        archivedRows.push(row)
      } else {
        activeRows.push(row)
      }
    }

    activeRows.sort((a, b) => b.updatedAt - a.updatedAt)
    archivedRows.sort((a, b) => b.updatedAt - a.updatedAt)
    const slicedActive = activeRows.slice(0, limit)

    // 对所有置顶、所有疑似运行中及前 12 条活跃会话增量校准磁盘转录与桌面 Language Server 权威运行态
    const refreshTargets: BackendSessionRow[] = []
    const seenRefresh = new Set<string>()
    for (const row of slicedActive) {
      if ((row.pinned || row.running) && !seenRefresh.has(row.rawId)) {
        seenRefresh.add(row.rawId)
        refreshTargets.push(row)
      }
    }
    for (const row of slicedActive) {
      if (refreshTargets.length >= 12) break
      if (!seenRefresh.has(row.rawId)) {
        seenRefresh.add(row.rawId)
        refreshTargets.push(row)
      }
    }
    const lsStates = this.bridgeBus?.hasLiveAntigravityLs()
      ? await Promise.all(refreshTargets.map((row) => this.queryDesktopRunState(row.rawId, 1500)))
      : refreshTargets.map(() => 'unknown' as const)

    for (let i = 0; i < refreshTargets.length; i++) {
      const row = refreshTargets[i]!
      const lsState = lsStates[i] ?? 'unknown'
      const snap = readAntigravityTranscript(row.rawId)
      if (snap?.preview) row.preview = snap.preview
      const acpRunning = super.isRunning(row.rawId)
      let authoritativeRunning: boolean
      if (lsState === 'running') {
        authoritativeRunning = true
      } else if (lsState === 'idle') {
        // 桌面端 LLM 休眠等待后台命令（如下载/编译）时 GetConversation 返回 RUN_STATE_IDLE，
        // 但 SQLite steps 仍含真实 status=2 后台任务（对应桌面端「N tasks running」），须保持运行态展示。
        authoritativeRunning = acpRunning || snap?.sqliteActive === true
        if (!authoritativeRunning) {
          clearAntigravityLiveGrace(row.rawId)
          this.bridgeBus?.markSessionIdle('antigravity', row.rawId)
        }
      } else {
        if (snap?.terminalSettled && !snap.running) {
          this.bridgeBus?.markSessionIdle('antigravity', row.rawId)
        }
        const freshBridgeRunning = this.bridgeBus?.isSessionRunningViaBridge('antigravity', row.rawId) === true
        authoritativeRunning = acpRunning || (snap ? snap.running : row.running) || freshBridgeRunning
      }
      row.running = authoritativeRunning
      if (!authoritativeRunning) {
        row.lastTurnStatus = this.lastTurnStatusBySession.get(row.rawId) ?? 'completed'
      } else {
        row.lastTurnStatus = undefined
      }
      if (snap?.model && !row.model) {
        row.model = { provider: this.id, model: snap.model, reasoningEffort: '' }
      }
      if (snap && snap.updatedAt > row.updatedAt) {
        row.updatedAt = snap.updatedAt
      }
    }

    slicedActive.sort((a, b) => b.updatedAt - a.updatedAt)
    if (!includeArchived) {
      return slicedActive
    }
    return [...slicedActive, ...archivedRows.slice(0, Math.min(limit, 30))]
  }

  override async getMessages(
    rawId: string,
    opts?: { limit?: number; offset?: number; compact?: boolean },
  ): Promise<BackendMessagesResult> {
    const draft = this.pendingDrafts.get(rawId)
    if (draft) {
      const cache = this.getOrCreateCache(rawId, draft.cwd, draft.title)
      const presented = this.presentModelSelection(cache.pinnedModel || cache.model || draft.model || '')
      return {
        messages: [],
        total: 0,
        hasMore: false,
        model: presented.model || undefined,
        reasoningEffort: presented.reasoningEffort || undefined,
        cwd: cache.cwd,
        running: false,
        asking: false,
        tasks: [],
      }
    }

    const realId = this.resolveRawId(rawId)
    const cache = this.getOrCreateCache(realId)
    const acpRunning = super.isRunning(realId)
    const lsState = !acpRunning ? await this.queryDesktopRunState(realId, 1000) : 'unknown'
    const disk = readAntigravityTranscript(realId)
    const hasSqliteBg = disk?.sqliteActive === true
    if (lsState === 'idle' && !acpRunning && !hasSqliteBg) {
      clearAntigravityLiveGrace(realId)
      this.bridgeBus?.markSessionIdle('antigravity', realId)
    }
    const bridgeRunning = this.bridgeBus?.isSessionRunningViaBridge('antigravity', realId) === true
    if (disk !== null && disk.messages.length > 0) {
      // 用户在手机显式切换并固定了模型时，只有桌面端确实执行了更新的回合才允许被 disk.model 覆盖
      const allowDiskModel =
        cache.pinnedModel === ''
        || (disk.updatedAt > 0 && disk.updatedAt > cache.pinnedModelAt + 3000)
      if (disk.model && allowDiskModel) {
        cache.model = disk.model
        if (cache.pinnedModel !== '' && disk.model !== cache.pinnedModel) {
          cache.pinnedModel = ''
          cache.pinnedEffort = ''
        }
      }
      if (disk.updatedAt > cache.updatedAt) cache.updatedAt = disk.updatedAt
      cache.loaded = true

      const merged = disk.messages.slice()
      const running =
        lsState === 'running'
          ? true
          : (lsState === 'idle' ? (acpRunning || hasSqliteBg) : (acpRunning || disk.running || bridgeRunning))

      // 合并手机刚发出但尚未落盘到 transcript_full.jsonl 的回合，防止退出重进或首秒刷盘延迟丢失消息
      const buffered = this.phoneTurnBuffer.get(realId)
      if (buffered && buffered.length > 0) {
        const recentDisk = merged.slice(-32)
        const nowMs = Date.now()
        let latestDiskTime = 0
        for (const dm of recentDisk) {
          if ((dm.time || 0) > latestDiskTime) latestDiskTime = dm.time || 0
        }
        const unmatched: ChatMessage[] = []
        for (const pm of buffered) {
          const pNorm = normMsgCompareKey(pm.text)
          const pRaw = normMsgText(pm.text)
          const matchedInDisk = recentDisk.some((dm) => {
            if (dm.role !== pm.role) return false
            const dNorm = normMsgCompareKey(dm.text)
            const dRaw = normMsgText(dm.text)
            if (pRaw !== '' && dRaw === pRaw) return true
            if (pNorm === '' || dNorm === '') return false
            if (dNorm === pNorm) return true
            if (pNorm.length >= 12 && (dNorm.includes(pNorm.slice(0, 60)) || pNorm.includes(dNorm.slice(0, 60)))) {
              return true
            }
            return false
          })
          // 若磁盘已经落盘了明显晚于该缓冲消息的新回合，或超过宽限期仍未匹配，视为已由磁盘权威接管并淘汰，避免旧缓冲反复复活
          const pmTime = pm.time || 0
          const ageMs = pmTime > 0 ? nowMs - pmTime : 0
          const supersededByDisk = pmTime > 0 && latestDiskTime >= pmTime + 2500
          const expired = (!running && ageMs > 90_000) || ageMs > 300_000
          if (!matchedInDisk && !supersededByDisk && !expired) {
            unmatched.push(pm)
          }
        }
        // 即时按匹配结果收紧缓冲，绝不把已落盘消息留到后续回合溢出滑窗
        if (unmatched.length === 0) {
          this.phoneTurnBuffer.delete(realId)
        } else {
          this.phoneTurnBuffer.set(realId, unmatched)
          // 仅在末尾是完全空白的占位助手气泡时才移除，绝不误删真实思考/工具气泡
          const lastM = merged[merged.length - 1]
          if (
            lastM
            && lastM.role === 'assistant'
            && lastM.text.trim() === ''
            && !(lastM.thinking && lastM.thinking.trim() !== '')
            && (!lastM.tools || lastM.tools.length === 0)
          ) {
            merged.pop()
          }
          for (const u of unmatched) {
            merged.push({
              ...u,
              seq: merged.length + 1,
              tools: u.tools ? u.tools.map((t) => ({ ...t })) : undefined,
            })
          }
          // 不再合成虚假的「正在桌面端处理你的消息…」助手气泡抬高 seq：running=true 且尾条为 user 时客户端会自动渲染 TypingBubble
        }
      }

      // 若同时存在本机手机发起的流式回合，把未落盘的实时增量拼到末尾，避免闪回
      if (cache.running && cache.activeAssistant) {
        const live = cache.activeAssistant
        const tail = merged[merged.length - 1]
        if (tail && tail.role === 'assistant') {
          if (live.text.length > tail.text.length) tail.text = live.text
          if ((live.thinking?.length ?? 0) > (tail.thinking?.length ?? 0)) tail.thinking = live.thinking
          if ((live.tools?.length ?? 0) > (tail.tools?.length ?? 0)) tail.tools = live.tools
        } else if (live.text || live.thinking || (live.tools && live.tools.length > 0)) {
          merged.push({ ...live, seq: merged.length + 1 })
        }
      }

      const lim = opts?.limit && opts.limit > 0 ? opts.limit : merged.length
      const start = Math.max(0, merged.length - lim)
      const tasks = cache.running && cache.tasks.length > 0
        ? cloneTaskSteps(cache.tasks)
        : (disk.tasks.length > 0 ? disk.tasks : cloneTaskSteps(cache.tasks))
      const rawEffectiveModel = cache.pinnedModel || cache.model || disk.model || ''
      const presented = this.presentModelSelection(rawEffectiveModel)
      return {
        messages: merged.slice(start),
        total: merged.length,
        hasMore: start > 0,
        model: presented.model || undefined,
        reasoningEffort: presented.reasoningEffort || undefined,
        cwd: cache.cwd,
        running,
        asking: this.getAsk(realId).pending !== null,
        tasks,
        context: disk.context,
        stats: disk.stats,
      }
    }

    // 刚由手机经桌面 CreateConversation 发起但 transcript_full.jsonl 首帧尚未落盘的 1~2 秒窗口
    const bufferedOnly = this.phoneTurnBuffer.get(realId)
    if (bufferedOnly && bufferedOnly.length > 0) {
      const running = cache.running || bridgeRunning || this.desktopWatchers.has(realId)
      const out = bufferedOnly.map((m, i) => ({
        ...m,
        seq: i + 1,
        tools: m.tools ? m.tools.map((t) => ({ ...t })) : undefined,
      }))
      const presented = this.presentModelSelection(cache.pinnedModel || cache.model || '')
      return {
        messages: out,
        total: out.length,
        hasMore: false,
        model: presented.model || undefined,
        reasoningEffort: presented.reasoningEffort || undefined,
        cwd: cache.cwd,
        running,
        asking: this.getAsk(realId).pending !== null,
        tasks: cloneTaskSteps(cache.tasks),
      }
    }

    const baseRes = await super.getMessages(realId, opts)
    const presented = this.presentModelSelection(cache.pinnedModel || baseRes.model || '')
    return {
      ...baseRes,
      model: presented.model || baseRes.model,
      reasoningEffort: presented.reasoningEffort || undefined,
    }
  }

  override async listModels(): Promise<BackendModelOption[]> {
    if (this.cachedModels.length > 0) return this.cachedModels
    const diskCached = this.readModelsDiskCache()
    if (diskCached.length > 0) {
      this.cachedModels = this.normalizeModelsCatalog(diskCached)
      // 若已有运行中的 ACP 客户端，后台静默刷新一次模型列表（不主动拉起冗余进程）
      if (this.client && !this.modelsBgRefreshing) {
        this.modelsBgRefreshing = true
        void this.listModelsViaAcp()
          .then((fresh) => {
            if (fresh.length > 0) {
              this.cachedModels = this.normalizeModelsCatalog(fresh)
            }
          })
          .catch(() => undefined)
          .finally(() => {
            this.modelsBgRefreshing = false
          })
      }
      return this.cachedModels
    }
    return await super.listModels()
  }

  /**
   * 优先通过 `agy acp --app-data-dir antigravity` 对已有会话调用轻量的 `session/resume`
   * 获取完整模型目录（不重放历史、不改会话时间戳，且彻底避免运行 `agy models` 重建桌面端的 `CLI Project`）。
   */
  private async listModelsViaAcp(): Promise<BackendModelOption[]> {
    const spec = this.ensureSpec()
    if (!spec) return []
    let client: ReturnType<AntigravityBackend['ensureClient']>
    try {
      client = this.ensureClient()
    } catch {
      return []
    }

    const candidates: Array<{ rawId: string; cwd: string }> = []
    const seen = new Set<string>()
    const pushCandidate = (rawId: string, cwd: string): void => {
      const rid = this.resolveRawId(rawId)
      if (!rid || this.pendingDrafts.has(rid) || seen.has(rid) || this.deletedRawIds.has(rid)) return
      seen.add(rid)
      candidates.push({ rawId: rid, cwd: cwd.trim() || homedir() })
    }

    const cachedList = [...this.sessions.values()].sort((a, b) => b.updatedAt - a.updatedAt)
    for (const s of cachedList) {
      pushCandidate(s.rawId, s.cwd)
      if (candidates.length >= 2) break
    }

    if (candidates.length < 2) {
      const idx = readAntigravitySessionIndex()
      const entries = [...idx.values()]
        .filter((e) => !e.archived && !e.killed && !e.isSubagent && !e.isOrphanStub)
        .sort((a, b) => b.updatedAt - a.updatedAt)
      for (const e of entries) {
        const cwd = e.workspaceUri ? this.normalizeSessionCwd(e.workspaceUri) : homedir()
        pushCandidate(e.rawId, cwd)
        if (candidates.length >= 2) break
      }
    }

    if (candidates.length === 0) {
      try {
        const listed = await client.listSessions()
        for (const item of listed) {
          const rawId =
            typeof item.sessionId === 'string'
              ? item.sessionId
              : typeof item.id === 'string'
                ? item.id
                : ''
          const cwdRaw =
            typeof item.cwd === 'string'
              ? item.cwd
              : typeof item.directory === 'string'
                ? item.directory
                : ''
          pushCandidate(rawId, cwdRaw ? this.normalizeSessionCwd(cwdRaw) : homedir())
          if (candidates.length >= 2) break
        }
      } catch {
        return []
      }
    }

    for (const cand of candidates) {
      for (let attempt = 0; attempt < 5; attempt++) {
        try {
          const res = await client.resumeSession(cand.rawId, cand.cwd)
          const existing = this.sessions.get(cand.rawId)
          if (existing) {
            existing.boundToProcess = true
            if (!existing.pinnedModel && res.models && typeof res.models === 'object') {
              const cur = (res.models as Record<string, unknown>).currentModelId
              if (typeof cur === 'string' && cur.trim() !== '') {
                existing.model = cur.trim()
              }
            }
          }
          const extracted = this.extractModelsFromRaw(res)
          if (extracted.length > 0) {
            this.writeModelsDiskCache(extracted)
            return extracted
          }
          // `agy acp` 刚冷启完成后的前几秒 OAuth 异步拉取模型尚未落缓存，短等重试
          if (attempt < 4) {
            await new Promise((r) => setTimeout(r, 1500))
            continue
          }
          break
        } catch {
          break
        }
      }
    }
    return []
  }

  protected override async listModelsViaCliFallback(): Promise<BackendModelOption[]> {
    const fromAcp = await this.listModelsViaAcp()
    if (fromAcp.length > 0) return fromAcp

    // 仅当本机尚无任何 Antigravity 历史会话或 ACP 未返回模型时，才降级调用 `agy models`，
    // 并记录调用前 `default-cli-project.json` 是否存在，结束后清理副产物防止桌面端冒出 `CLI Project`。
    const spec = this.ensureSpec()
    if (!spec || spec.args[0] !== 'acp') return []
    const cliProjectPath = join(homedir(), '.gemini', 'config', 'projects', 'default-cli-project.json')
    const cliProjectExisted = existsSync(cliProjectPath)
    return await new Promise<BackendModelOption[]>((resolveModels) => {
      let out = ''
      let done = false
      const finish = (items: BackendModelOption[]): void => {
        if (done) return
        done = true
        clearTimeout(timer)
        if (!cliProjectExisted && existsSync(cliProjectPath)) {
          try {
            unlinkSync(cliProjectPath)
          } catch {
            // ignore best-effort cleanup failure
          }
        }
        if (items.length > 0) {
          this.writeModelsDiskCache(items)
        }
        resolveModels(items)
      }
      const child = spawnCli(spec.cli, ['models'])
      const timer = setTimeout(() => {
        killProcessTree(child)
        finish([])
      }, 12_000)
      child.stdout?.on('data', (d: Buffer) => {
        out += d.toString('utf8')
      })
      child.on('error', () => finish([]))
      child.on('exit', () => {
        const parsed: BackendModelOption[] = []
        const seen = new Set<string>()
        for (const rawLine of out.split(/\r?\n/)) {
          const line = rawLine.trim()
          if (!line) continue
          const tabIdx = line.indexOf('\t')
          let id = ''
          let name = ''
          if (tabIdx > 0) {
            id = line.slice(0, tabIdx).trim()
            name = line.slice(tabIdx + 1).trim()
          } else if (/^[a-z0-9][a-z0-9._-]{2,}$/i.test(line)) {
            id = line
            name = line
          } else {
            continue
          }
          if (!id || seen.has(id)) continue
          seen.add(id)
          parsed.push({
            id,
            name: name || id,
            provider: this.id,
          })
        }
        finish(parsed)
      })
    })
  }

  private buildAcpArgs(): string[] {
    const args: string[] = ['acp']
    const desktopDir = join(homedir(), '.gemini', 'antigravity')
    if (existsSync(desktopDir)) {
      args.push('--app-data-dir', 'antigravity')
    }
    args.push('--dangerously-skip-permissions')
    return args
  }

  protected resolveSpec(force = false): AcpCliSpec | null {
    const acpArgs = this.buildAcpArgs()
    const agy = resolveCliCommand('agy', force)
    if (agy) return { cli: agy, args: acpArgs }

    const antigravity = resolveCliCommand('antigravity', force)
    if (antigravity) return { cli: antigravity, args: acpArgs }

    const server = resolveCliCommand('agy_acp_server', force)
    if (server) return { cli: server, args: ['--dangerously-skip-permissions'] }

    const hyphenServer = resolveCliCommand('antigravity-acp', force)
    if (hyphenServer) return { cli: hyphenServer, args: ['--dangerously-skip-permissions'] }

    return null
  }

  protected missingCliMessage(): string {
    return '未检测到 agy 命令（安装 Antigravity CLI 并执行 agy acp --login 后可用）'
  }
}
