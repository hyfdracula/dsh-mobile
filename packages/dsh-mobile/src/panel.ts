/**
 * DSH 设置面板同源路由：配对状态、二维码、多引擎管理与连接安全权限开关。
 */
import type { LiveAskSummary } from './ask-bridge.ts'
import { parseCliArgsInput } from './backends/custom-acp-backend.ts'
import type { BackendRegistry } from './backends/registry.ts'
import type { CompanionPluginManager } from './bridge/plugin-manager.ts'
import { parsePreviewPorts, validatePublicUrl } from './http-util.ts'
import { PluginSelfUpdater, type UpdateChannel } from './self-update.ts'
import { type AnswerMode, type PairedDeviceRecord, type RemotePairRequestSummary } from './state.ts'

export interface PanelPrefs {
  allowLan: boolean
  allowRemote: boolean
  publicUrl: string
  cloudRelayEnabled: boolean
  answerMode: AnswerMode
  allowTerminal: boolean
  allowRemoteDesktop: boolean
  previewPorts: number[]
}

export interface PanelCtx {
  pairState(): Record<string, unknown>
  pendingAsks(): LiveAskSummary[]
  pendingPairRequests(): RemotePairRequestSummary[]
  decidePairRequest(id: string, approve: boolean): { ok: true } | { ok: false; error: string }
  takeoverAsk(callId?: string, switchToDesktop?: boolean): { delegated: number; pending: LiveAskSummary[] }
  rotatePair(): void
  writePrefs(next: PanelPrefs): void
  revokeDevice(deviceId: string, revoked: boolean): { ok: true; devices: PairedDeviceRecord[] } | { ok: false; error: string }
  pairPayload(base: string, code: string, alts: string[]): string
  record(line: string): Promise<void>
  backendRegistry?: BackendRegistry
  pluginManager?: CompanionPluginManager
}

export interface PanelBundle {
  routes: readonly Record<string, unknown>[]
}

const PANEL_PREFIX = '/api/dsh-mobile/panel'

const panelJson = (status: number, payload: unknown): Response =>
  new Response(JSON.stringify(payload), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' },
  })

const qrSvg = async (text: string): Promise<string | null> => {
  try {
    const mod: any = await import('qrcode')
    const code = mod?.default ?? mod
    const svg: unknown = await code.toString(text, { type: 'svg', margin: 1, width: 240, errorCorrectionLevel: 'M' })
    return typeof svg === 'string' ? svg : null
  } catch {
    return null
  }
}

const panelBody = async (request: Request): Promise<{ ok: true; data: Record<string, unknown> } | { ok: false; error: string }> => {
  try {
    const text = await request.text()
    if (text.trim().length === 0) return { ok: true, data: {} }
    const parsed: unknown = JSON.parse(text)
    if (parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)) {
      return { ok: true, data: parsed as Record<string, unknown> }
    }
    return { ok: false, error: '请求体必须是 JSON 对象' }
  } catch {
    return { ok: false, error: '请求体 JSON 格式不合法' }
  }
}

export const createPanel = (ctx: PanelCtx): PanelBundle => {
  const selfUpdater = new PluginSelfUpdater((line) => ctx.record(line))

  const parseUpdateChannel = (raw: unknown): UpdateChannel | undefined => {
    if (raw === 'stable' || raw === 'dev') return raw
    return undefined
  }

  const panelSelfUpdateCheck = async (request: Request): Promise<Response> => {
    let force = false
    let channel: UpdateChannel | undefined
    try {
      const url = new URL(request.url, 'http://localhost')
      force = url.searchParams.get('force') === '1' || url.searchParams.get('force') === 'true'
      channel = parseUpdateChannel(url.searchParams.get('channel'))
    } catch {
      force = false
    }
    const status = await selfUpdater.check({ force, channel })
    return panelJson(200, { ok: true, ...status })
  }

  const panelSelfUpdateRun = async (request: Request): Promise<Response> => {
    const parsedBody = await panelBody(request)
    if (!parsedBody.ok) return panelJson(400, { ok: false, error: parsedBody.error })
    const channel = parseUpdateChannel(parsedBody.data.channel)
    const result = await selfUpdater.update({ channel })
    if (!result.ok) {
      return panelJson(result.status.updating ? 409 : 400, {
        ok: false,
        ...result.status,
        error: result.error || '更新失败',
      })
    }
    return panelJson(200, {
      ok: true,
      updated: result.updated === true,
      alreadyLatest: result.alreadyLatest === true,
      ...result.status,
    })
  }

  const panelSnapshot = (): Record<string, unknown> => {
    const snapshot = ctx.pairState()
    const base = String(snapshot.base ?? '')
    const alts = Array.isArray(snapshot.alts) ? (snapshot.alts as string[]) : []
    const payload = base.length > 0 ? ctx.pairPayload(base, String(snapshot.code ?? ''), alts) : ''
    return { ...snapshot, payload, pendingAsks: ctx.pendingAsks(), pendingPairRequests: ctx.pendingPairRequests() }
  }

  const panelConfig = async (request: Request): Promise<Response> => {
    const parsedBody = await panelBody(request)
    if (!parsedBody.ok) {
      return panelJson(400, { error: parsedBody.error })
    }
    const body = parsedBody.data
    const current = ctx.pairState() as Record<string, unknown>

    let publicUrl = String(current.publicUrl ?? '')
    if (body.publicUrl !== undefined) {
      if (typeof body.publicUrl !== 'string') {
        return panelJson(400, { error: '公网地址必须是字符串' })
      }
      const checked = validatePublicUrl(body.publicUrl)
      if (!checked.ok) {
        return panelJson(400, { error: checked.error })
      }
      publicUrl = checked.url
    }

    let nextAnswerMode: AnswerMode = current.answerMode === 'desktop' ? 'desktop' : 'phone'
    if (body.answerMode !== undefined) {
      if (body.answerMode !== 'phone' && body.answerMode !== 'desktop') {
        return panelJson(400, { error: '回答模式只能是 phone 或 desktop' })
      }
      nextAnswerMode = body.answerMode
    }

    let nextAllowTerminal = current.allowTerminal !== false
    if (body.allowTerminal !== undefined) {
      if (typeof body.allowTerminal !== 'boolean') {
        return panelJson(400, { error: '允许远程终端开关必须是布尔值' })
      }
      nextAllowTerminal = body.allowTerminal
    }

    let nextAllowRemoteDesktop = current.allowRemoteDesktop === true
    if (body.allowRemoteDesktop !== undefined) {
      if (typeof body.allowRemoteDesktop !== 'boolean') {
        return panelJson(400, { error: '允许远程桌面开关必须是布尔值' })
      }
      nextAllowRemoteDesktop = body.allowRemoteDesktop
    }

    let nextPreviewPorts: number[] = Array.isArray(current.previewPorts)
      ? (current.previewPorts as number[])
      : []
    if (body.previewPorts !== undefined) {
      const checkedPorts = parsePreviewPorts(body.previewPorts)
      if (!checkedPorts.ok) {
        return panelJson(400, { error: checkedPorts.error })
      }
      nextPreviewPorts = checkedPorts.ports
    }

    const next: PanelPrefs = {
      allowLan: typeof body.allowLan === 'boolean' ? body.allowLan : Boolean(current.allowLan),
      allowRemote: typeof body.allowRemote === 'boolean' ? body.allowRemote : Boolean(current.allowRemote),
      publicUrl,
      cloudRelayEnabled: typeof body.cloudRelayEnabled === 'boolean'
        ? body.cloudRelayEnabled
        : current.cloudRelayEnabled !== false,
      answerMode: nextAnswerMode,
      allowTerminal: nextAllowTerminal,
      allowRemoteDesktop: nextAllowRemoteDesktop,
      previewPorts: nextPreviewPorts,
    }

    ctx.writePrefs(next)
    await ctx.record(
      `200 PANEL config lan=${String(next.allowLan)} remote=${String(next.allowRemote)} relay=${String(next.cloudRelayEnabled)} answer=${next.answerMode} term=${String(next.allowTerminal)} rd=${String(next.allowRemoteDesktop)} ports=${next.previewPorts.join(',')}`,
    )
    return panelJson(200, panelSnapshot())
  }

  const panelQr = async (request: Request): Promise<Response> => {
    const url = new URL(request.url)
    const asked = url.searchParams.get('payload')
    const snapshot = ctx.pairState()
    const base = String(snapshot.base ?? '')
    const alts = Array.isArray(snapshot.alts) ? (snapshot.alts as string[]) : []
    const text = asked !== null && asked.length > 0
      ? asked
      : base.length > 0
        ? ctx.pairPayload(base, String(snapshot.code ?? ''), alts)
        : ''
    if (text.length === 0) {
      return panelJson(409, { error: '当前没有可用的连接地址，请开启「局域网直连」或填写公网地址' })
    }
    const svg = await qrSvg(text)
    if (svg === null) {
      return panelJson(503, { error: '二维码组件未就绪，请使用下方 6 位配对码连接' })
    }
    return new Response(svg, {
      status: 200,
      headers: { 'content-type': 'image/svg+xml; charset=utf-8', 'cache-control': 'no-store' },
    })
  }

  const panelDeviceRevoke = async (request: Request): Promise<Response> => {
    const parsedBody = await panelBody(request)
    if (!parsedBody.ok) return panelJson(400, { error: parsedBody.error })
    const body = parsedBody.data
    const deviceId = typeof body.deviceId === 'string' ? body.deviceId.trim() : ''
    if (deviceId === '' || typeof body.revoked !== 'boolean') {
      return panelJson(400, { error: 'deviceId 不能为空且 revoked 必须为布尔值' })
    }
    const result = ctx.revokeDevice(deviceId, body.revoked)
    if (!result.ok) {
      return panelJson(404, { error: result.error })
    }
    await ctx.record(`200 PANEL device-revoke device=${deviceId} revoked=${String(body.revoked)}`)
    return panelJson(200, panelSnapshot())
  }

  const panelAsksState = (): Response => {
    const snapshot = ctx.pairState()
    return panelJson(200, {
      pending: ctx.pendingAsks(),
      pairRequests: ctx.pendingPairRequests(),
      answerMode: snapshot.answerMode === 'desktop' ? 'desktop' : 'phone',
      phoneOnline: snapshot.phoneOnline === true,
    })
  }

  const panelPairRequestDecide = async (request: Request): Promise<Response> => {
    const parsedBody = await panelBody(request)
    if (!parsedBody.ok) return panelJson(400, { error: parsedBody.error })
    const body = parsedBody.data
    const id = typeof body.id === 'string' ? body.id.trim() : ''
    if (id === '' || typeof body.approve !== 'boolean') {
      return panelJson(400, { error: 'id 不能为空且 approve 必须为布尔值' })
    }
    const result = ctx.decidePairRequest(id, body.approve)
    if (!result.ok) {
      return panelJson(404, { error: result.error })
    }
    await ctx.record(`200 PANEL pair-request-decide id=${id.slice(0, 8)} approve=${String(body.approve)}`)
    return panelJson(200, {
      ok: true,
      pairRequests: ctx.pendingPairRequests(),
      state: panelSnapshot(),
    })
  }

  const panelAsksTakeover = async (request: Request): Promise<Response> => {
    const parsedBody = await panelBody(request)
    if (!parsedBody.ok) return panelJson(400, { error: parsedBody.error })
    const body = parsedBody.data
    const callId = typeof body.callId === 'string' && body.callId.trim().length > 0 ? body.callId.trim() : undefined
    const switchToDesktop = body.switchToDesktop === true
    const result = ctx.takeoverAsk(callId, switchToDesktop)
    await ctx.record(
      `200 PANEL asks-takeover delegated=${String(result.delegated)} switchDesktop=${String(switchToDesktop)}`,
    )
    return panelJson(200, {
      ok: true,
      delegated: result.delegated,
      pending: result.pending,
      state: panelSnapshot(),
    })
  }

  const panelBackendsList = async (request: Request): Promise<Response> => {
    if (!ctx.backendRegistry) return panelJson(503, { error: '多引擎注册中心未初始化' })
    const url = new URL(request.url)
    const refresh = url.searchParams.get('refresh') === '1'
    const backends = await ctx.backendRegistry.listBackendInfos(refresh)
    return panelJson(200, {
      ok: true,
      backends,
      templates: ctx.backendRegistry.listTemplates(),
    })
  }

  const panelBackendToggle = async (request: Request): Promise<Response> => {
    if (!ctx.backendRegistry) return panelJson(503, { error: '多引擎注册中心未初始化' })
    const parsedBody = await panelBody(request)
    if (!parsedBody.ok) return panelJson(400, { error: parsedBody.error })
    const body = parsedBody.data
    const id = typeof body.id === 'string' ? body.id.trim().toLowerCase() : ''
    if (!id || typeof body.enabled !== 'boolean') {
      return panelJson(400, { error: '参数 id 与 enabled 不合法' })
    }
    try {
      const backend = await ctx.backendRegistry.toggle(id, body.enabled)
      await ctx.record(`200 PANEL backend-toggle id=${id} enabled=${String(body.enabled)}`)
      const backends = await ctx.backendRegistry.listBackendInfos(false)
      return panelJson(200, { ok: true, backend, backends, templates: ctx.backendRegistry.listTemplates() })
    } catch (err) {
      return panelJson(400, { error: err instanceof Error ? err.message : String(err) })
    }
  }

  const panelBackendCustomSave = async (request: Request): Promise<Response> => {
    if (!ctx.backendRegistry) return panelJson(503, { error: '多引擎注册中心未初始化' })
    const parsedBody = await panelBody(request)
    if (!parsedBody.ok) return panelJson(400, { error: parsedBody.error })
    const body = parsedBody.data
    try {
      const args = Array.isArray(body.args) ? parseCliArgsInput(body.args) : parseCliArgsInput(body.argsText)
      const backend = await ctx.backendRegistry.upsertCustomBackend({
        id: typeof body.id === 'string' ? body.id : '',
        label: typeof body.label === 'string' ? body.label : '',
        command: typeof body.command === 'string' ? body.command : '',
        args,
        autoApprove: body.autoApprove === true,
        templateId: typeof body.templateId === 'string' ? body.templateId : undefined,
        enableNow: body.enableNow !== false,
      })
      await ctx.record(`200 PANEL backend-custom-upsert id=${backend.id}`)
      const backends = await ctx.backendRegistry.listBackendInfos(false)
      return panelJson(200, { ok: true, backend, backends, templates: ctx.backendRegistry.listTemplates() })
    } catch (err) {
      return panelJson(400, { error: err instanceof Error ? err.message : String(err) })
    }
  }

  const panelBackendCustomDelete = async (request: Request): Promise<Response> => {
    if (!ctx.backendRegistry) return panelJson(503, { error: '多引擎注册中心未初始化' })
    const parsedBody = await panelBody(request)
    if (!parsedBody.ok) return panelJson(400, { error: parsedBody.error })
    const id = typeof parsedBody.data.id === 'string' ? parsedBody.data.id.trim().toLowerCase() : ''
    if (!id) return panelJson(400, { error: '引擎 ID 不能为空' })
    const removed = ctx.backendRegistry.removeCustomBackend(id)
    if (!removed) return panelJson(404, { error: `未找到自定义引擎: ${id}` })
    await ctx.record(`200 PANEL backend-custom-delete id=${id}`)
    const backends = await ctx.backendRegistry.listBackendInfos(false)
    return panelJson(200, { ok: true, backends, templates: ctx.backendRegistry.listTemplates() })
  }

  const panelBackendPluginAction = async (request: Request): Promise<Response> => {
    if (!ctx.backendRegistry || !ctx.pluginManager) {
      return panelJson(503, { error: '配套插件管理器未初始化' })
    }
    const parsedBody = await panelBody(request)
    if (!parsedBody.ok) return panelJson(400, { error: parsedBody.error })
    const body = parsedBody.data
    const id = typeof body.id === 'string' ? body.id.trim().toLowerCase() : ''
    const action = typeof body.action === 'string' ? body.action.trim() : ''
    if (!id || !action) return panelJson(400, { error: '缺少 id 或 action' })
    try {
      const plugin = action === 'install'
        ? ctx.pluginManager.installPlugin(id)
        : action === 'uninstall'
          ? ctx.pluginManager.uninstallPlugin(id)
          : ctx.pluginManager.configurePlugin(id, {
              remoteApproval: typeof body.remoteApproval === 'boolean' ? body.remoteApproval : undefined,
              enabled: typeof body.enabled === 'boolean' ? body.enabled : undefined,
            })
      await ctx.record(`200 PANEL plugin-${action} id=${id}`)
      const backend = await ctx.backendRegistry.infoOf(id, false)
      const backends = await ctx.backendRegistry.listBackendInfos(false)
      return panelJson(200, { ok: true, plugin, backend, backends, templates: ctx.backendRegistry.listTemplates() })
    } catch (err) {
      return panelJson(400, { error: err instanceof Error ? err.message : String(err) })
    }
  }

  const routes: readonly Record<string, unknown>[] = [
    { path: `${PANEL_PREFIX}/state`, methods: ['GET'], requestBody: 'buffered', fetch: async () => panelJson(200, panelSnapshot()) },
    { path: `${PANEL_PREFIX}/backends`, methods: ['GET'], requestBody: 'buffered', fetch: async (request: Request) => panelBackendsList(request) },
    { path: `${PANEL_PREFIX}/backends/toggle`, methods: ['POST'], requestBody: 'buffered', fetch: async (request: Request) => panelBackendToggle(request) },
    { path: `${PANEL_PREFIX}/backends/custom`, methods: ['POST'], requestBody: 'buffered', fetch: async (request: Request) => panelBackendCustomSave(request) },
    { path: `${PANEL_PREFIX}/backends/custom/delete`, methods: ['POST'], requestBody: 'buffered', fetch: async (request: Request) => panelBackendCustomDelete(request) },
    { path: `${PANEL_PREFIX}/backends/plugin`, methods: ['POST'], requestBody: 'buffered', fetch: async (request: Request) => panelBackendPluginAction(request) },
    { path: `${PANEL_PREFIX}/asks`, methods: ['GET'], requestBody: 'buffered', fetch: async () => panelAsksState() },
    { path: `${PANEL_PREFIX}/asks/takeover`, methods: ['POST'], requestBody: 'buffered', fetch: async (request: Request) => panelAsksTakeover(request) },
    { path: `${PANEL_PREFIX}/pair-requests/decide`, methods: ['POST'], requestBody: 'buffered', fetch: async (request: Request) => panelPairRequestDecide(request) },
    {
      path: `${PANEL_PREFIX}/newcode`,
      methods: ['POST'],
      requestBody: 'buffered',
      fetch: async () => {
        ctx.rotatePair()
        return panelJson(200, panelSnapshot())
      },
    },
    { path: `${PANEL_PREFIX}/config`, methods: ['POST'], requestBody: 'buffered', fetch: async (request: Request) => panelConfig(request) },
    { path: `${PANEL_PREFIX}/devices/revoke`, methods: ['POST'], requestBody: 'buffered', fetch: async (request: Request) => panelDeviceRevoke(request) },
    { path: `${PANEL_PREFIX}/qr.svg`, methods: ['GET'], requestBody: 'buffered', fetch: async (request: Request) => panelQr(request) },
    { path: `${PANEL_PREFIX}/self-update`, methods: ['GET'], requestBody: 'buffered', fetch: async (request: Request) => panelSelfUpdateCheck(request) },
    { path: `${PANEL_PREFIX}/self-update/run`, methods: ['POST'], requestBody: 'buffered', fetch: async (request: Request) => panelSelfUpdateRun(request) },
  ]

  return { routes }
}
