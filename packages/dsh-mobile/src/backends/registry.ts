/**
 * 多 Agent 后端注册表与调度中心（完全独立于 Cordis `ctx`）：
 * - 统一管理内置外部后端（Codex / Claude Code / OpenCode / Antigravity）与动态自定义 ACP 引擎；
 * - 支持运行时热插拔自定义 ACP 引擎、配套增强插件状态查询、会话聚合与按 ID 前缀动态路由。
 */
import type { BridgeBus } from '../bridge/bridge-bus.ts'
import { AntigravityBackend } from './antigravity-backend.ts'
import { ClaudeBackend } from './claude-backend.ts'
import { CodexBackend } from './codex-backend.ts'
import { ACP_AGENT_TEMPLATES, CustomAcpBackend } from './custom-acp-backend.ts'
import { DevecoBackend } from './deveco-backend.ts'
import { OpenClawBackend } from './openclaw-backend.ts'
import { OpenCodeBackend } from './opencode-backend.ts'
import { ZCodeBackend } from './zcode-backend.ts'
import {
  BUILTIN_EXTERNAL_BACKEND_IDS,
  DSH_CAPABILITIES,
  isValidCustomBackendId,
  parseSessionId,
  type AcpAgentTemplate,
  type AgentBackend,
  type BackendId,
  type BackendInfo,
  type BackendNotifyEvent,
  type BackendProbeResult,
  type BackendSessionRow,
  type CompanionPluginInfo,
  type CustomAcpBackendSpec,
} from './types.ts'

export interface RegistryDeps {
  getEnabledMap: () => Record<string, boolean>
  setEnabled: (id: BackendId, enabled: boolean) => void
  getCustomSpecs?: () => CustomAcpBackendSpec[]
  saveCustomSpec?: (spec: CustomAcpBackendSpec) => CustomAcpBackendSpec[]
  deleteCustomSpec?: (id: string) => CustomAcpBackendSpec[]
  getCompanionPlugin?: (id: BackendId) => CompanionPluginInfo | null
  dshSessionCount?: () => number
  dshVersion?: string
}

export class BackendRegistry {
  private readonly deps: RegistryDeps
  private readonly backends = new Map<BackendId, AgentBackend>()
  private readonly customSpecs = new Map<string, CustomAcpBackendSpec>()
  private readonly probeCache = new Map<BackendId, BackendProbeResult>()
  private readonly countCache = new Map<BackendId, number>()
  private notifyFn: ((ev: BackendNotifyEvent) => void) | null = null
  private companionProvider: ((id: BackendId) => CompanionPluginInfo | null) | null = null

  constructor(deps: RegistryDeps) {
    this.deps = deps
    this.companionProvider = deps.getCompanionPlugin ?? null

    const codex = new CodexBackend()
    const claude = new ClaudeBackend()
    const opencode = new OpenCodeBackend()
    const antigravity = new AntigravityBackend()
    const openclaw = new OpenClawBackend()
    const deveco = new DevecoBackend()
    const zcode = new ZCodeBackend()
    this.backends.set(codex.id, codex)
    this.backends.set(claude.id, claude)
    this.backends.set(opencode.id, opencode)
    this.backends.set(antigravity.id, antigravity)
    this.backends.set(openclaw.id, openclaw)
    this.backends.set(deveco.id, deveco)
    this.backends.set(zcode.id, zcode)

    const initialSpecs = deps.getCustomSpecs ? deps.getCustomSpecs() : []
    for (const spec of initialSpecs) {
      if (!isValidCustomBackendId(spec.id)) continue
      this.mountCustomDriver(spec)
    }
  }

  private mountCustomDriver(spec: CustomAcpBackendSpec): CustomAcpBackend {
    const existing = this.backends.get(spec.id)
    if (existing) {
      existing.dispose()
    }
    const driver = new CustomAcpBackend(spec)
    if (this.notifyFn) {
      driver.setNotifyHook?.(this.notifyFn)
    }
    this.customSpecs.set(spec.id, spec)
    this.backends.set(spec.id, driver)
    this.probeCache.delete(spec.id)
    return driver
  }

  setCompanionPluginProvider(fn: ((id: BackendId) => CompanionPluginInfo | null) | null): void {
    this.companionProvider = fn
  }

  setNotifyListener(fn: ((ev: BackendNotifyEvent) => void) | null): void {
    this.notifyFn = fn
    for (const driver of this.backends.values()) {
      driver.setNotifyHook?.(fn)
    }
  }

  hasBackend(id: string): boolean {
    return id === 'dsh' || this.backends.has(id)
  }

  allExternalIds(): BackendId[] {
    const out: BackendId[] = [...BUILTIN_EXTERNAL_BACKEND_IDS]
    for (const id of this.customSpecs.keys()) {
      if (!out.includes(id)) out.push(id)
    }
    return out
  }

  listTemplates(): readonly AcpAgentTemplate[] {
    return ACP_AGENT_TEMPLATES
  }

  listCustomSpecs(): CustomAcpBackendSpec[] {
    return Array.from(this.customSpecs.values())
  }

  getExternal(id: BackendId): AgentBackend | null {
    if (id === 'dsh') return null
    return this.backends.get(id) ?? null
  }

  getAntigravity(): AntigravityBackend | null {
    const d = this.backends.get('antigravity')
    return d instanceof AntigravityBackend ? d : null
  }

  /** 将本地 Bridge 总线统一绑定到内置增强后端，路由毫秒级事件与手机远程审批状态。 */
  attachBridgeBus(bus: BridgeBus): void {
    const antigravity = this.backends.get('antigravity')
    const opencode = this.backends.get('opencode')
    const deveco = this.backends.get('deveco')
    const claude = this.backends.get('claude')
    const codex = this.backends.get('codex')
    const zcode = this.backends.get('zcode')

    if (antigravity instanceof AntigravityBackend) antigravity.attachBridgeBus(bus)
    if (opencode instanceof OpenCodeBackend) opencode.attachBridgeBus(bus)
    if (deveco instanceof DevecoBackend) deveco.attachBridgeBus(bus)
    if (claude instanceof ClaudeBackend) claude.attachBridgeBus(bus)
    if (codex instanceof CodexBackend) codex.attachBridgeBus(bus)
    if (zcode instanceof ZCodeBackend) zcode.attachBridgeBus(bus)

    bus.setListeners({
      onEvent: (ev) => {
        if (ev.backend === 'antigravity' && antigravity instanceof AntigravityBackend) {
          antigravity.handleBridgeHookEvent(ev)
        } else if (ev.backend === 'opencode' && opencode instanceof OpenCodeBackend) {
          opencode.handleBridgeHookEvent(ev)
        } else if (ev.backend === 'deveco' && deveco instanceof DevecoBackend) {
          deveco.handleBridgeHookEvent(ev)
        } else if (ev.backend === 'claude' && claude instanceof ClaudeBackend) {
          claude.handleBridgeHookEvent(ev)
        } else if (ev.backend === 'codex' && codex instanceof CodexBackend) {
          codex.handleBridgeHookEvent(ev)
        } else if (ev.backend === 'zcode' && zcode instanceof ZCodeBackend) {
          zcode.handleBridgeHookEvent(ev)
        }
      },
      onApprovalChanged: (bid, rawId, ask) => {
        if (bid === 'antigravity' && antigravity instanceof AntigravityBackend) {
          antigravity.handleBridgeApprovalChanged(rawId, ask)
        } else if (bid === 'opencode' && opencode instanceof OpenCodeBackend) {
          opencode.handleBridgeApprovalChanged(rawId, ask)
        } else if (bid === 'deveco' && deveco instanceof DevecoBackend) {
          deveco.handleBridgeApprovalChanged(rawId, ask)
        } else if (bid === 'claude' && claude instanceof ClaudeBackend) {
          claude.handleBridgeApprovalChanged(rawId, ask)
        } else if (bid === 'codex' && codex instanceof CodexBackend) {
          codex.handleBridgeApprovalChanged(rawId, ask)
        } else if (bid === 'zcode' && zcode instanceof ZCodeBackend) {
          zcode.handleBridgeApprovalChanged(rawId, ask)
        }
      },
    })
  }

  resolveBySessionId(sid: string): { backend: BackendId; rawId: string; driver: AgentBackend | null } {
    const parsed = parseSessionId(sid)
    if (parsed.backend === 'dsh') {
      return { backend: 'dsh', rawId: sid, driver: null }
    }
    const driver = this.getExternal(parsed.backend)
    if (!driver) {
      return { backend: 'dsh', rawId: sid, driver: null }
    }
    return {
      backend: parsed.backend,
      rawId: parsed.rawId,
      driver,
    }
  }

  isEnabled(id: BackendId): boolean {
    if (id === 'dsh') return true
    const map = this.deps.getEnabledMap()
    return map[id] === true
  }

  async upsertCustomBackend(input: {
    id: string
    label: string
    command: string
    args: string[]
    autoApprove?: boolean
    templateId?: string
    enableNow?: boolean
  }): Promise<BackendInfo> {
    const cleanId = input.id.trim().toLowerCase()
    if (!isValidCustomBackendId(cleanId)) {
      throw new Error('引擎标识需为 2-32 位小写字母、数字、下划线或连字符，且不能与内置引擎重名')
    }
    const cleanLabel = input.label.trim()
    if (!cleanLabel || cleanLabel.length > 48) {
      throw new Error('引擎显示名称不能为空（最多 48 个字符）')
    }
    const cleanCommand = input.command.trim()
    if (!cleanCommand || cleanCommand.length > 260 || cleanCommand.includes('\0')) {
      throw new Error('启动命令不能为空')
    }
    const existing = this.customSpecs.get(cleanId)
    const spec: CustomAcpBackendSpec = {
      id: cleanId,
      label: cleanLabel,
      command: cleanCommand,
      args: input.args.slice(0, 24),
      autoApprove: input.autoApprove === true,
      templateId: input.templateId,
      createdAt: existing?.createdAt ?? Date.now(),
    }
    this.deps.saveCustomSpec?.(spec)
    const driver = this.mountCustomDriver(spec)
    const probe = await driver.probe(true)
    this.probeCache.set(cleanId, probe)
    if (input.enableNow !== false && probe.installed) {
      this.deps.setEnabled(cleanId, true)
    }
    return await this.infoOf(cleanId, false)
  }

  removeCustomBackend(id: string): boolean {
    const cleanId = id.trim().toLowerCase()
    if (!this.customSpecs.has(cleanId)) {
      return false
    }
    const driver = this.backends.get(cleanId)
    driver?.dispose()
    this.backends.delete(cleanId)
    this.customSpecs.delete(cleanId)
    this.probeCache.delete(cleanId)
    this.countCache.delete(cleanId)
    this.deps.setEnabled(cleanId, false)
    this.deps.deleteCustomSpec?.(cleanId)
    return true
  }

  async toggle(id: BackendId, enabled: boolean): Promise<BackendInfo> {
    if (id === 'dsh') {
      throw new Error('DSH 为默认内置后端，不可关闭')
    }
    const driver = this.backends.get(id)
    if (!driver) {
      throw new Error(`未知后端: ${id}`)
    }
    const probe = await driver.probe(false)
    this.probeCache.set(id, probe)
    if (enabled && !probe.installed) {
      throw new Error(`${driver.label} 未安装或不在 PATH 中`)
    }
    this.deps.setEnabled(id, enabled)
    if (!enabled) {
      driver.dispose()
    }
    return await this.infoOf(id, false)
  }

  async infoOf(id: BackendId, forceProbe = false): Promise<BackendInfo> {
    if (id === 'dsh') {
      return {
        id: 'dsh',
        label: 'DSH',
        kind: 'builtin',
        installed: true,
        enabled: true,
        version: this.deps.dshVersion || 'builtin',
        status: 'ready',
        sessionCount: this.deps.dshSessionCount ? this.deps.dshSessionCount() : 0,
        companionPlugin: null,
        capabilities: DSH_CAPABILITIES,
      }
    }
    const driver = this.backends.get(id)
    if (!driver) {
      return {
        id,
        label: id,
        kind: 'builtin',
        installed: false,
        enabled: false,
        version: '',
        status: 'unavailable',
        sessionCount: 0,
        companionPlugin: null,
        capabilities: DSH_CAPABILITIES,
      }
    }
    let probe = this.probeCache.get(id)
    if (forceProbe || !probe) {
      probe = await driver.probe(forceProbe)
      this.probeCache.set(id, probe)
    }
    const enabled = this.isEnabled(id)
    const status: BackendInfo['status'] = !probe.installed
      ? 'unavailable'
      : enabled
        ? 'ready'
        : 'disabled'
    const customSpec = this.customSpecs.get(id)
    const companionPlugin = this.companionProvider ? this.companionProvider(id) : null
    return {
      id: driver.id,
      label: driver.label,
      kind: customSpec ? 'custom_acp' : 'builtin',
      installed: probe.installed,
      enabled: probe.installed && enabled,
      version: probe.version,
      status,
      sessionCount: this.countCache.get(id) ?? 0,
      error: probe.error,
      command: customSpec?.command,
      args: customSpec ? [...customSpec.args] : undefined,
      autoApprove: customSpec?.autoApprove,
      companionPlugin,
      capabilities: driver.capabilities,
    }
  }

  async listBackendInfos(forceProbe = false): Promise<BackendInfo[]> {
    const ids: BackendId[] = ['dsh', ...this.allExternalIds()]
    return await Promise.all(ids.map((id) => this.infoOf(id, forceProbe)))
  }

  /** 拉取已启用外部后端的会话（支持单个指定或全部聚合，单后端失败不拖垮整体列表）。 */
  async listExternalSessions(
    filter: BackendId | 'all' = 'all',
    limitPerBackend = 30,
    includeArchived = false,
  ): Promise<BackendSessionRow[]> {
    const targets: BackendId[] =
      filter === 'all'
        ? this.allExternalIds()
        : filter === 'dsh'
          ? []
          : [filter]

    const activeTargets = targets.filter((id) => this.isEnabled(id))
    if (activeTargets.length === 0) return []

    const chunks = await Promise.all(
      activeTargets.map(async (id) => {
        const driver = this.backends.get(id)
        if (!driver) return []
        try {
          const rows = await driver.listSessions(limitPerBackend, { includeArchived })
          this.countCache.set(id, rows.filter((r) => !r.archived).length)
          return rows
        } catch {
          return []
        }
      }),
    )
    return chunks.flat()
  }

  dispose(): void {
    for (const driver of this.backends.values()) {
      driver.dispose()
    }
  }
}
