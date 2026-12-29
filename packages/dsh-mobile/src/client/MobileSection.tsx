/**
 * Agent Mobile 桌面设置面板：
 * 简洁优雅的分层设计——首屏聚焦扫码连接，下方精炼呈现连接方式、已连接设备与使用偏好，
 * 本机地址、预览端口、安全指纹等技术细节统一收纳至可折叠「高级设置」。
 * @module agent-mobile-gateway/client/MobileSection
 */
import { useCallback, useEffect, useRef, useState, type ReactNode } from 'react'

type AnswerMode = 'phone' | 'desktop'

interface PairedDevice {
  deviceId: string
  pubKey: string
  name: string
  createdAt: number
  lastSeenAt: number
  revoked?: boolean
}

interface PendingAskItem {
  callId: string
  sessionId: string
  questionCount: number
  firstHeader: string
  firstPrompt: string
  createdAt: number
}

interface PendingPairRequestItem {
  id: string
  verifyCode: string
  deviceName: string
  source: 'lan' | 'remote'
  createdAt: number
  expiresAt: number
}

interface CompanionPluginItem {
  id: string
  backendId: string
  name: string
  supported: boolean
  installed: boolean
  enabled: boolean
  version: string
  upToDate: boolean
  remoteApproval: boolean
  liveConnected: boolean
  installDir: string
  features: string[]
}

interface PanelBackendItem {
  id: string
  label: string
  kind?: 'builtin' | 'custom_acp'
  installed: boolean
  enabled: boolean
  version: string
  status: string
  sessionCount: number
  error?: string
  command?: string
  args?: string[]
  autoApprove?: boolean
  companionPlugin?: CompanionPluginItem | null
}

interface PanelAcpTemplate {
  id: string
  label: string
  command: string
  args: string[]
  autoApprove: boolean
  description: string
}

interface BackendsPayload {
  ok: boolean
  backends?: PanelBackendItem[]
  templates?: PanelAcpTemplate[]
}

type SelfUpdateChannel = 'stable' | 'dev'

interface SelfUpdatePayload {
  ok: boolean
  currentVersion: string
  channel: SelfUpdateChannel
  defaultChannel: SelfUpdateChannel
  latestVersion: string | null
  hasUpdate: boolean
  source: 'npm' | 'npmmirror' | 'github' | 'github-dev' | null
  releaseUrl: string
  publishedAt: string
  summary: string
  checkedAt: number
  installMode: 'npm' | 'tarball' | 'local_link' | 'unknown'
  profile: string
  packageName: string
  currentSpec: string
  canSelfUpdate: boolean
  cannotUpdateReason: string
  manualCommand: string
  updating: boolean
  restartRequired: boolean
  installedVersion: string | null
  updated?: boolean
  alreadyLatest?: boolean
  error?: string
}

interface PanelCloudRelayQuota {
  textOnly: true
  maxRequestBytes: number
  maxResponseBytes: number
  dayKey: string
  monthKey: string
  dailyUsedBytes: number
  dailyLimitBytes: number
  monthlyUsedBytes: number
  monthlyLimitBytes: number
  dailyRequests: number
  dailyRequestLimit: number
  resetDailyAt: number
  resetMonthlyAt: number
}

interface PanelCloudRelayState {
  enabled: boolean
  standbyReason: '' | 'disabled' | 'remote_off' | 'custom_public_url' | 'unsupported_runtime'
  connected: boolean
  connecting: boolean
  relayOrigin: string
  publicUrl: string
  textOnly: true
  lastError: string
  quota: PanelCloudRelayQuota | null
}

interface PanelState {
  ok: boolean
  host: string
  hostId?: string
  e2ee?: boolean
  e2eePub?: string
  devices?: PairedDevice[]
  pendingAsks?: PendingAskItem[]
  pendingPairRequests?: PendingPairRequestItem[]
  remotePayload?: string
  version: string
  port: number
  code: string
  expiresAt: number
  allowLan: boolean
  allowRemote: boolean
  publicUrl: string
  effectivePublicUrl?: string
  cloudRelayEnabled?: boolean
  cloudRelay?: PanelCloudRelayState | null
  answerMode: AnswerMode
  allowTerminal: boolean
  allowRemoteDesktop?: boolean
  previewPorts: number[]
  lan: string[]
  alts?: string[]
  base: string
  payload: string
  phoneSeenAt: number
  phoneOnline: boolean
}

/** 适配深浅双色的宿主题变量，强调色对齐 #2F6BFF。 */
const C = {
  card: 'var(--dsw-alias-surface-card, var(--dsw-alias-bg-layer-3, rgba(127,127,127,0.07)))',
  cardSoft: 'var(--dsw-alias-bg-layer-2, var(--dsw-alias-bg-layer-1, rgba(127,127,127,0.06)))',
  border: 'var(--dsw-alias-border-l2, rgba(127,127,127,0.18))',
  divider: 'var(--dsw-alias-border-l1, rgba(127,127,127,0.12))',
  fg: 'var(--dsw-alias-label-primary, currentColor)',
  fgDim: 'var(--dsw-alias-label-secondary, rgba(127,127,127,0.84))',
  fgFaint: 'var(--dsw-alias-label-tertiary, rgba(127,127,127,0.64))',
  accent: 'var(--dsw-alias-state-business-primary, #2F6BFF)',
  accentSoft: 'rgba(47,107,255,0.12)',
  accentBorder: 'rgba(47,107,255,0.28)',
  onAccent: 'var(--dsw-alias-label-on-color, #FFFFFF)',
  ok: 'var(--dsw-alias-state-success-primary, #10A366)',
  okBg: 'rgba(16,163,102,0.12)',
  bad: 'var(--dsw-alias-state-error-primary, #DC3545)',
  badBg: 'rgba(220,53,69,0.10)',
  qrPlate: '#FFFFFF',
  mono: 'ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace',
}

const ROUTE = '/api/dsh-mobile/panel'

async function extractHttpError(res: Response): Promise<Error> {
  const text = await res.text()
  if (text.length > 0) {
    try {
      const parsed: unknown = JSON.parse(text)
      if (parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)) {
        const msg = (parsed as Record<string, unknown>).error
        if (typeof msg === 'string' && msg.trim().length > 0) {
          return new Error(msg.trim())
        }
      }
    } catch {
      // 非 JSON 错误体直接截断展示
    }
    return new Error(text.slice(0, 200))
  }
  return new Error(`HTTP ${String(res.status)}`)
}

async function getJson(path: string): Promise<PanelState> {
  const res = await fetch(path, { credentials: 'same-origin', cache: 'no-store' })
  if (!res.ok) throw await extractHttpError(res)
  return (await res.json()) as PanelState
}

async function postJson(path: string, body: unknown): Promise<PanelState> {
  const res = await fetch(path, {
    method: 'POST',
    credentials: 'same-origin',
    cache: 'no-store',
    headers: { 'content-type': 'application/json; charset=utf-8' },
    body: JSON.stringify(body),
  })
  if (!res.ok) throw await extractHttpError(res)
  return (await res.json()) as PanelState
}

function formatMb(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return '0 MB'
  const mb = bytes / (1024 * 1024)
  return mb >= 10 ? `${mb.toFixed(1)} MB` : `${mb.toFixed(2)} MB`
}

function validatePublicUrlInput(raw: string): { ok: true; url: string } | { ok: false; error: string } {
  const trimmed = raw.trim()
  if (trimmed === '') return { ok: true, url: '' }
  if (/\s/.test(trimmed)) return { ok: false, error: '外网地址不能包含空格' }
  if (!/^https?:\/\//i.test(trimmed)) {
    return { ok: false, error: '外网地址需以 https:// 或 http:// 开头' }
  }
  try {
    const u = new URL(trimmed)
    if ((u.protocol !== 'http:' && u.protocol !== 'https:') || !u.hostname) {
      return { ok: false, error: '外网地址格式不正确，请填写完整网址' }
    }
    const cleanPath = u.pathname === '/' ? '' : u.pathname.replace(/\/+$/, '')
    return { ok: true, url: `${u.origin}${cleanPath}` }
  } catch {
    return { ok: false, error: '外网地址格式不正确，请填写完整网址' }
  }
}

function parsePortsInput(raw: string): { ok: true; ports: number[] } | { ok: false; error: string } {
  const parts = raw.split(/[,，\s]+/).map((s) => s.trim()).filter((s) => s.length > 0)
  const seen = new Set<number>()
  const ports: number[] = []
  for (const part of parts) {
    if (!/^\d+$/.test(part)) {
      return { ok: false, error: `端口号「${part}」不合法，请填写 1 到 65535 之间的数字` }
    }
    const n = Number.parseInt(part, 10)
    if (!Number.isInteger(n) || n < 1 || n > 65535) {
      return { ok: false, error: `端口号 ${String(n)} 超出范围（1-65535）` }
    }
    if (!seen.has(n)) {
      seen.add(n)
      ports.push(n)
    }
    if (ports.length > 64) {
      return { ok: false, error: '最多支持配置 64 个预览端口' }
    }
  }
  return { ok: true, ports }
}

function Card(props: { children: ReactNode; accent?: boolean; padding?: string }): ReactNode {
  return (
    <div style={{
      border: `1px solid ${props.accent ? C.accentBorder : C.border}`,
      background: C.card,
      borderRadius: 16,
      padding: props.padding ?? '16px 18px',
      minWidth: 0,
    }}
    >
      {props.children}
    </div>
  )
}

function Hairline(): ReactNode {
  return <div style={{ height: 1, background: C.divider, margin: '10px 0' }} />
}

function SectionTitle(props: { title: string; right?: ReactNode }): ReactNode {
  return (
    <div style={{
      display: 'flex',
      alignItems: 'center',
      justifyContent: 'space-between',
      gap: 10,
      marginBottom: 10,
      minWidth: 0,
    }}
    >
      <span style={{ fontSize: 13.5, fontWeight: 600, color: C.fg, letterSpacing: '0.01em' }}>
        {props.title}
      </span>
      {props.right}
    </div>
  )
}

function StatusBadge(props: { text: string; tone: 'ok' | 'idle' | 'bad' | 'accent' }): ReactNode {
  const color = props.tone === 'ok'
    ? C.ok
    : props.tone === 'bad'
      ? C.bad
      : props.tone === 'accent'
        ? C.accent
        : C.fgFaint
  const bg = props.tone === 'ok'
    ? C.okBg
    : props.tone === 'bad'
      ? C.badBg
      : props.tone === 'accent'
        ? C.accentSoft
        : 'rgba(127,127,127,0.12)'
  return (
    <span style={{
      display: 'inline-flex',
      alignItems: 'center',
      gap: 6,
      fontSize: 12,
      fontWeight: 500,
      color,
      background: bg,
      borderRadius: 999,
      padding: '4px 10px',
      flexShrink: 0,
      whiteSpace: 'nowrap',
    }}
    >
      <span style={{ width: 6, height: 6, borderRadius: 3, background: color, flexShrink: 0 }} />
      {props.text}
    </span>
  )
}

function QuietDot(props: { text: string; color: string }): ReactNode {
  return (
    <span style={{
      display: 'inline-flex',
      alignItems: 'center',
      gap: 5,
      fontSize: 12,
      color: C.fgDim,
      whiteSpace: 'nowrap',
    }}
    >
      <span style={{ width: 6, height: 6, borderRadius: 3, background: props.color, flexShrink: 0 }} />
      {props.text}
    </span>
  )
}

function Toggle(props: { on: boolean; onChange: (next: boolean) => void; disabled?: boolean }): ReactNode {
  const width = 40
  const height = 22
  const disabled = props.disabled === true
  return (
    <button
      type="button"
      role="switch"
      aria-checked={props.on}
      disabled={disabled}
      onClick={() => { if (!disabled) props.onChange(!props.on) }}
      style={{
        width,
        height,
        borderRadius: height / 2,
        border: 'none',
        padding: 0,
        fontFamily: 'inherit',
        cursor: disabled ? 'default' : 'pointer',
        opacity: disabled ? 0.5 : 1,
        background: props.on ? C.accent : 'rgba(127,127,127,0.32)',
        position: 'relative',
        transition: 'background .18s ease',
        flexShrink: 0,
      }}
    >
      <span style={{
        position: 'absolute',
        top: 2.5,
        left: props.on ? width - height + 2.5 : 2.5,
        width: height - 5,
        height: height - 5,
        borderRadius: '50%',
        background: C.onAccent,
        boxShadow: '0 1px 2px rgba(0,0,0,0.22)',
        transition: 'left .18s cubic-bezier(.34,1.4,.64,1)',
      }}
      />
    </button>
  )
}

function Btn(props: { text: string; onClick: () => void; primary?: boolean; ghost?: boolean; disabled?: boolean }): ReactNode {
  const primary = props.primary === true
  const ghost = props.ghost === true
  const disabled = props.disabled === true
  return (
    <button
      type="button"
      disabled={disabled}
      onClick={props.onClick}
      style={{
        border: primary ? 'none' : ghost ? 'none' : `1px solid ${C.border}`,
        background: primary ? C.accent : ghost ? 'transparent' : C.cardSoft,
        color: primary ? C.onAccent : ghost ? C.fgDim : C.fg,
        borderRadius: 10,
        padding: ghost ? '6px 10px' : '7px 14px',
        fontSize: 12.5,
        fontWeight: primary ? 500 : 400,
        fontFamily: 'inherit',
        lineHeight: 1.4,
        cursor: disabled ? 'default' : 'pointer',
        opacity: disabled ? 0.5 : 1,
        flexShrink: 0,
        whiteSpace: 'nowrap',
      }}
    >
      {props.text}
    </button>
  )
}

function SettingRow(props: { title: string; desc?: string; right: ReactNode }): ReactNode {
  return (
    <div style={{
      display: 'flex',
      alignItems: 'center',
      justifyContent: 'space-between',
      gap: 14,
      padding: '2px 0',
      minWidth: 0,
    }}
    >
      <div style={{ minWidth: 0 }}>
        <div style={{ fontSize: 13.5, fontWeight: 500, color: C.fg }}>{props.title}</div>
        {props.desc
          ? (
            <div style={{ fontSize: 12, color: C.fgFaint, marginTop: 2, lineHeight: 1.45 }}>
              {props.desc}
            </div>
          )
          : null}
      </div>
      {props.right}
    </div>
  )
}

function InfoItem(props: { label: string; value: string }): ReactNode {
  return (
    <div style={{
      display: 'flex',
      alignItems: 'center',
      justifyContent: 'space-between',
      gap: 12,
      padding: '5px 0',
      fontSize: 12,
      minWidth: 0,
    }}
    >
      <span style={{ color: C.fgFaint, flexShrink: 0 }}>{props.label}</span>
      <span style={{
        color: C.fgDim,
        fontFamily: C.mono,
        overflowWrap: 'anywhere',
        textAlign: 'right',
      }}
      >
        {props.value}
      </span>
    </div>
  )
}

function countdown(secondsLeft: number): string {
  const safe = Math.max(0, secondsLeft)
  const mm = Math.floor(safe / 60)
  const ss = safe % 60
  return `${String(mm).padStart(2, '0')}:${String(ss).padStart(2, '0')}`
}

function formatFriendlySeen(ts: number, now: number): string {
  if (!Number.isFinite(ts) || ts <= 0) return '刚刚'
  const diffSec = Math.max(0, Math.floor((now - ts) / 1000))
  if (diffSec < 60) return '刚刚'
  if (diffSec < 3600) return `${String(Math.floor(diffSec / 60))} 分钟前`
  const d = new Date(ts)
  const cur = new Date(now)
  const pad = (n: number): string => String(n).padStart(2, '0')
  const hm = `${pad(d.getHours())}:${pad(d.getMinutes())}`
  if (d.getFullYear() === cur.getFullYear() && d.getMonth() === cur.getMonth() && d.getDate() === cur.getDate()) {
    return `今天 ${hm}`
  }
  return `${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${hm}`
}

/** 局域网地址排序：IPv4 优先展示，IPv6 放后。 */
function sortLanAddresses(list: readonly string[]): string[] {
  const ipv4: string[] = []
  const ipv6: string[] = []
  for (const addr of list) {
    if (addr.includes('[')) ipv6.push(addr)
    else ipv4.push(addr)
  }
  return [...ipv4, ...ipv6]
}

export function MobileSection(): ReactNode {
  const [state, setState] = useState<PanelState | null>(null)
  const [error, setError] = useState('')
  const [busy, setBusy] = useState('')
  const [draftUrl, setDraftUrl] = useState('')
  const [urlDirty, setUrlDirty] = useState(false)
  const urlDirtyRef = useRef(false)
  const [draftPorts, setDraftPorts] = useState('')
  const [portsDirty, setPortsDirty] = useState(false)
  const portsDirtyRef = useRef(false)
  const [qrFailed, setQrFailed] = useState(false)
  const [copied, setCopied] = useState('')
  const [now, setNow] = useState(Date.now())
  const [showAdvanced, setShowAdvanced] = useState(false)
  const [backends, setBackends] = useState<PanelBackendItem[]>([])
  const [templates, setTemplates] = useState<PanelAcpTemplate[]>([])
  const [showAddCustom, setShowAddCustom] = useState(false)
  const [customId, setCustomId] = useState('')
  const [customLabel, setCustomLabel] = useState('')
  const [customCmd, setCustomCmd] = useState('')
  const [customArgs, setCustomArgs] = useState('acp')
  const [customAutoApprove, setCustomAutoApprove] = useState(false)
  const [customTplId, setCustomTplId] = useState('')
  const [updateInfo, setUpdateInfo] = useState<SelfUpdatePayload | null>(null)
  const [updateChannel, setUpdateChannel] = useState<SelfUpdateChannel>('stable')
  const [updateErr, setUpdateErr] = useState('')
  const updateCardRef = useRef<HTMLDivElement | null>(null)
  const refreshedExpiredCodeRef = useRef('')
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  const syncDraftsFromState = useCallback((next: PanelState): void => {
    if (!urlDirtyRef.current) {
      setDraftUrl(next.publicUrl ?? '')
    }
    if (!portsDirtyRef.current) {
      const list = Array.isArray(next.previewPorts) ? next.previewPorts : []
      setDraftPorts(list.join(', '))
    }
  }, [])

  const loadBackends = useCallback(async (refresh = false): Promise<void> => {
    try {
      const q = refresh ? `${ROUTE}/backends?refresh=1` : `${ROUTE}/backends`
      const res = await fetch(q, { credentials: 'same-origin', cache: 'no-store' })
      if (!res.ok) return
      const data = (await res.json()) as BackendsPayload
      if (Array.isArray(data.backends)) setBackends(data.backends)
      if (Array.isArray(data.templates)) setTemplates(data.templates)
    } catch {
      // keep existing backends view
    }
  }, [])

  const loadSelfUpdate = useCallback(async (
    force = false,
    channelOverride?: SelfUpdateChannel,
    silent = false,
  ): Promise<void> => {
    if (!silent) {
      setBusy('self-update-check')
      setUpdateErr('')
    }
    try {
      const qs = new URLSearchParams()
      if (force) qs.set('force', '1')
      if (channelOverride) qs.set('channel', channelOverride)
      const q = qs.toString()
      const res = await fetch(`${ROUTE}/self-update${q ? `?${q}` : ''}`, {
        credentials: 'same-origin',
        cache: 'no-store',
      })
      if (!res.ok) throw await extractHttpError(res)
      const data = (await res.json()) as SelfUpdatePayload
      setUpdateInfo(data)
      if (!channelOverride && (data.channel === 'stable' || data.channel === 'dev')) {
        setUpdateChannel(data.channel)
      }
      if (!silent && data.error) {
        setUpdateErr(data.error)
      } else if (!data.error) {
        setUpdateErr('')
      }
    } catch (reason) {
      if (!silent) {
        setUpdateErr(reason instanceof Error ? reason.message : String(reason))
      }
    } finally {
      if (!silent) setBusy('')
    }
  }, [])

  const runSelfUpdate = useCallback(async (): Promise<void> => {
    setBusy('self-update-run')
    setUpdateErr('')
    try {
      const res = await fetch(`${ROUTE}/self-update/run`, {
        method: 'POST',
        credentials: 'same-origin',
        cache: 'no-store',
        headers: { 'content-type': 'application/json; charset=utf-8' },
        body: JSON.stringify({ channel: updateChannel }),
      })
      const data = (await res.json().catch(() => null)) as SelfUpdatePayload | null
      if (data && typeof data.currentVersion === 'string') {
        setUpdateInfo(data)
      }
      if (!res.ok || !data?.ok) {
        setUpdateErr(data?.error || `更新失败（HTTP ${String(res.status)}）`)
        return
      }
      setUpdateErr('')
    } catch (reason) {
      setUpdateErr(reason instanceof Error ? reason.message : String(reason))
    } finally {
      setBusy('')
    }
  }, [updateChannel])

  const load = useCallback(async (clearErr = false): Promise<void> => {
    try {
      const next = await getJson(`${ROUTE}/state`)
      setState(next)
      if (clearErr) setError('')
      syncDraftsFromState(next)
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : String(reason))
    }
  }, [syncDraftsFromState])

  useEffect(() => {
    void load(true)
    void loadBackends(false)
    void loadSelfUpdate(false, undefined, true)
    const poll = setInterval(() => {
      if (typeof document !== 'undefined' && document.visibilityState === 'hidden') return
      void load(false)
    }, 5000)
    const clock = setInterval(() => { setNow(Date.now()) }, 1000)
    return () => {
      clearInterval(poll)
      clearInterval(clock)
      if (copyTimerRef.current !== null) {
        clearTimeout(copyTimerRef.current)
        copyTimerRef.current = null
      }
    }
  }, [load, loadBackends, loadSelfUpdate])

  const callBackendPost = useCallback(async (busyKey: string, subPath: string, body: unknown, onDone?: () => void): Promise<void> => {
    setBusy(busyKey)
    try {
      const res = await fetch(`${ROUTE}${subPath}`, {
        method: 'POST',
        credentials: 'same-origin',
        cache: 'no-store',
        headers: { 'content-type': 'application/json; charset=utf-8' },
        body: JSON.stringify(body),
      })
      if (!res.ok) throw await extractHttpError(res)
      const data = (await res.json()) as BackendsPayload
      if (Array.isArray(data.backends)) setBackends(data.backends)
      if (Array.isArray(data.templates)) setTemplates(data.templates)
      setError('')
      onDone?.()
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : String(reason))
    } finally {
      setBusy('')
    }
  }, [])

  const applyTemplateDraft = useCallback((tpl: PanelAcpTemplate | null): void => {
    setShowAddCustom(true)
    if (!tpl) {
      setCustomTplId('')
      setCustomId('')
      setCustomLabel('')
      setCustomCmd('')
      setCustomArgs('acp')
      setCustomAutoApprove(false)
      return
    }
    setCustomTplId(tpl.id)
    setCustomId(tpl.id)
    setCustomLabel(tpl.label)
    setCustomCmd(tpl.command)
    setCustomArgs(tpl.args.join(' '))
    setCustomAutoApprove(tpl.autoApprove)
  }, [])

  const submitCustomBackend = useCallback(async (): Promise<void> => {
    await callBackendPost(
      'custom-save',
      '/backends/custom',
      {
        id: customId,
        label: customLabel,
        command: customCmd,
        argsText: customArgs,
        autoApprove: customAutoApprove,
        templateId: customTplId || undefined,
      },
      () => {
        setShowAddCustom(false)
        setCustomId('')
        setCustomLabel('')
        setCustomCmd('')
        setCustomArgs('acp')
        setCustomAutoApprove(false)
        setCustomTplId('')
      },
    )
  }, [callBackendPost, customId, customLabel, customCmd, customArgs, customAutoApprove, customTplId])

  const patch = useCallback(async (key: string, body: unknown, onSuccess?: (next: PanelState) => void): Promise<void> => {
    setBusy(key)
    try {
      const next = await postJson(`${ROUTE}/config`, body)
      setState(next)
      setError('')
      onSuccess?.(next)
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : String(reason))
    } finally {
      setBusy('')
    }
  }, [])

  const savePublicUrl = useCallback(async (): Promise<void> => {
    const checked = validatePublicUrlInput(draftUrl)
    if (!checked.ok) {
      setError(checked.error)
      return
    }
    await patch('url', { publicUrl: checked.url }, (next) => {
      urlDirtyRef.current = false
      setUrlDirty(false)
      setDraftUrl(next.publicUrl ?? '')
    })
  }, [draftUrl, patch])

  const savePreviewPorts = useCallback(async (): Promise<void> => {
    const checked = parsePortsInput(draftPorts)
    if (!checked.ok) {
      setError(checked.error)
      return
    }
    await patch('ports', { previewPorts: checked.ports }, (next) => {
      portsDirtyRef.current = false
      setPortsDirty(false)
      const list = Array.isArray(next.previewPorts) ? next.previewPorts : []
      setDraftPorts(list.join(', '))
    })
  }, [draftPorts, patch])

  const rotate = useCallback(async (): Promise<void> => {
    setBusy('code')
    try {
      const next = await postJson(`${ROUTE}/newcode`, {})
      setState(next)
      setQrFailed(false)
      setError('')
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : String(reason))
    } finally {
      setBusy('')
    }
  }, [])

  const toggleDeviceRevoke = useCallback(async (deviceId: string, revoked: boolean): Promise<void> => {
    setBusy(`dev:${deviceId}`)
    try {
      const next = await postJson(`${ROUTE}/devices/revoke`, { deviceId, revoked })
      setState(next)
      setError('')
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : String(reason))
    } finally {
      setBusy('')
    }
  }, [])

  const takeoverOnDesktop = useCallback(async (): Promise<void> => {
    setBusy('takeover')
    try {
      const res = await fetch(`${ROUTE}/asks/takeover`, {
        method: 'POST',
        credentials: 'same-origin',
        cache: 'no-store',
        headers: { 'content-type': 'application/json; charset=utf-8' },
        body: JSON.stringify({}),
      })
      if (!res.ok) throw await extractHttpError(res)
      const payload = (await res.json()) as { state?: PanelState }
      if (payload.state) setState(payload.state)
      else await load(false)
      setError('')
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : String(reason))
    } finally {
      setBusy('')
    }
  }, [load])

  const decidePairRequest = useCallback(async (id: string, approve: boolean): Promise<void> => {
    setBusy(`pair:${id}`)
    try {
      const res = await fetch(`${ROUTE}/pair-requests/decide`, {
        method: 'POST',
        credentials: 'same-origin',
        cache: 'no-store',
        headers: { 'content-type': 'application/json; charset=utf-8' },
        body: JSON.stringify({ id, approve }),
      })
      if (!res.ok) throw await extractHttpError(res)
      const payload = (await res.json()) as { state?: PanelState }
      if (payload.state) setState(payload.state)
      else await load(false)
      setError('')
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : String(reason))
    } finally {
      setBusy('')
    }
  }, [load])

  const copy = useCallback(async (text: string, label: string): Promise<void> => {
    try {
      await navigator.clipboard.writeText(text)
      setCopied(label)
      if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
      copyTimerRef.current = setTimeout(() => { setCopied('') }, 1800)
    } catch {
      setCopied('')
    }
  }, [])

  const online = state?.phoneOnline === true
  const secondsLeft = state === null ? 0 : Math.floor((state.expiresAt - now) / 1000)
  const qrSrc = state === null || state.payload.length === 0
    ? ''
    : `${ROUTE}/qr.svg?payload=${encodeURIComponent(state.payload)}`

  useEffect(() => {
    setQrFailed(false)
  }, [qrSrc])

  useEffect(() => {
    if (state === null) return
    if (secondsLeft <= 0 && refreshedExpiredCodeRef.current !== state.code) {
      refreshedExpiredCodeRef.current = state.code
      void load(false)
    }
  }, [state, secondsLeft, load])

  const currentAnswerMode: AnswerMode = state?.answerMode === 'desktop' ? 'desktop' : 'phone'
  const connectToken = (state?.remotePayload && state.remotePayload.length > 0)
    ? state.remotePayload
    : (state?.payload ?? '')
  const hasLanReady = state !== null && state.allowLan && state.lan.length > 0
  const hasCustomWan = state !== null && state.allowRemote && state.publicUrl.trim().length > 0
  const cloudRelay = state?.cloudRelay ?? null
  const hasFreeRelayActive = state !== null && state.allowRemote && !hasCustomWan && cloudRelay?.enabled === true
  const hasWanReady = hasCustomWan || (hasFreeRelayActive && cloudRelay?.connected === true)
  const devices = Array.isArray(state?.devices) ? state.devices : []
  const activeDeviceCount = devices.filter((d) => d.revoked !== true).length
  const sortedLan = state !== null && Array.isArray(state.lan) ? sortLanAddresses(state.lan) : []

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 14, minWidth: 0 }}>
      {/* 待处理提醒区：仅在有待确认事项时展示 */}
      {Array.isArray(state?.pendingPairRequests) && state.pendingPairRequests.length > 0
        ? (
          <Card accent>
            <SectionTitle title={`有 ${String(state.pendingPairRequests.length)} 台新手机请求连接`} />
            <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              {state.pendingPairRequests.map((req) => (
                <div
                  key={req.id}
                  style={{
                    display: 'flex',
                    alignItems: 'center',
                    justifyContent: 'space-between',
                    gap: 12,
                    flexWrap: 'wrap',
                    padding: '10px 12px',
                    borderRadius: 12,
                    background: C.cardSoft,
                  }}
                >
                  <div style={{ display: 'flex', alignItems: 'center', gap: 12, minWidth: 0 }}>
                    <span style={{
                      fontFamily: C.mono,
                      fontSize: 18,
                      fontWeight: 700,
                      letterSpacing: 3,
                      color: C.accent,
                      background: C.accentSoft,
                      borderRadius: 10,
                      padding: '4px 10px',
                    }}
                    >
                      {req.verifyCode}
                    </span>
                    <div style={{ minWidth: 0 }}>
                      <div style={{ fontSize: 13, fontWeight: 600, color: C.fg, overflowWrap: 'anywhere' }}>
                        {req.deviceName}
                      </div>
                      <div style={{ fontSize: 11.5, color: C.fgFaint }}>
                        请核对手机上的 4 位数字 · 剩余 {countdown(Math.floor((req.expiresAt - now) / 1000))}
                      </div>
                    </div>
                  </div>
                  <div style={{ display: 'flex', gap: 8 }}>
                    <Btn
                      text="拒绝"
                      disabled={busy === `pair:${req.id}`}
                      onClick={() => { void decidePairRequest(req.id, false) }}
                    />
                    <Btn
                      text={busy === `pair:${req.id}` ? '处理中...' : '批准连接'}
                      primary
                      disabled={busy === `pair:${req.id}`}
                      onClick={() => { void decidePairRequest(req.id, true) }}
                    />
                  </div>
                </div>
              ))}
            </div>
          </Card>
        )
        : null}

      {Array.isArray(state?.pendingAsks) && state.pendingAsks.length > 0
        ? (
          <Card accent>
            <SettingRow
              title={`有 ${String(state.pendingAsks.length)} 组提问正等待手机回答`}
              desc={state.pendingAsks[0]?.firstPrompt || state.pendingAsks[0]?.firstHeader || '可随时切回电脑直接作答'}
              right={(
                <Btn
                  text={busy === 'takeover' ? '切换中...' : '在电脑上回答'}
                  primary
                  disabled={busy === 'takeover'}
                  onClick={() => { void takeoverOnDesktop() }}
                />
              )}
            />
          </Card>
        )
        : null}

      {error.length > 0
        ? (
          <div
            role="alert"
            style={{
              display: 'flex',
              alignItems: 'center',
              justifyContent: 'space-between',
              gap: 10,
              border: `1px solid ${C.bad}`,
              background: C.badBg,
              color: C.bad,
              borderRadius: 12,
              padding: '9px 12px',
              fontSize: 12.5,
              lineHeight: 1.45,
              minWidth: 0,
              overflowWrap: 'anywhere',
            }}
          >
            <span style={{ minWidth: 0, overflowWrap: 'anywhere' }}>{error}</span>
            <button
              type="button"
              onClick={() => { setError('') }}
              style={{
                border: 'none',
                background: 'transparent',
                color: C.bad,
                fontSize: 15,
                fontFamily: 'inherit',
                padding: '0 4px',
                cursor: 'pointer',
                flexShrink: 0,
              }}
              aria-label="关闭提示"
            >
              ×
            </button>
          </div>
        )
        : null}

      {/* 首屏主角卡：品牌状态 + 扫码连手机，一卡搞定 */}
      <Card padding="18px 20px">
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 11, minWidth: 0 }}>
            <svg
              viewBox="0 0 64 64"
              width="34"
              height="34"
              fill="none"
              aria-hidden="true"
              style={{ flexShrink: 0, display: 'block', borderRadius: 9 }}
            >
              <defs>
                <radialGradient id="amGatewayIconBg" cx="50%" cy="28%" r="72%">
                  <stop offset="0%" stopColor="#2A2E39" />
                  <stop offset="55%" stopColor="#151821" />
                  <stop offset="100%" stopColor="#0B0C10" />
                </radialGradient>
              </defs>
              <rect
                x="1"
                y="1"
                width="62"
                height="62"
                rx="16"
                fill="url(#amGatewayIconBg)"
                stroke="#FFFFFF"
                strokeOpacity="0.16"
                strokeWidth="1.4"
              />
              <path d="M12.5 22.5 L20.5 30 L12.5 37.5" stroke="#FFFFFF" strokeWidth="5.2" strokeLinecap="round" strokeLinejoin="round" />
              <path d="M26 40 H38" stroke="#FFFFFF" strokeWidth="5.2" strokeLinecap="round" />
              <path d="M51.5 22.5 L43.5 30 L51.5 37.5" stroke="#FFFFFF" strokeWidth="5.2" strokeLinecap="round" strokeLinejoin="round" />
            </svg>
            <div style={{ minWidth: 0 }}>
              <div style={{ fontSize: 15, fontWeight: 600, color: C.fg, lineHeight: 1.25 }}>Agent Mobile</div>
              <div style={{ fontSize: 12, color: C.fgFaint, marginTop: 2, overflowWrap: 'anywhere' }}>
                {state?.host ?? '本机电脑'}{state?.version ? ` · v${state.version}` : ''}
              </div>
            </div>
          </div>
          <div style={{ display: 'inline-flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
            {updateInfo?.restartRequired
              ? <StatusBadge text="已更新 · 请重启" tone="ok" />
              : updateInfo?.hasUpdate && updateInfo.latestVersion
                ? (
                  <button
                    type="button"
                    onClick={() => { updateCardRef.current?.scrollIntoView({ behavior: 'smooth', block: 'center' }) }}
                    style={{ border: 'none', background: 'transparent', padding: 0, cursor: 'pointer', fontFamily: 'inherit' }}
                  >
                    <StatusBadge text={`有新版本 v${updateInfo.latestVersion}`} tone="accent" />
                  </button>
                )
                : null}
            <StatusBadge text={online ? '手机在线' : '等待连接'} tone={online ? 'ok' : 'idle'} />
          </div>
        </div>

        <Hairline />

        <div style={{ display: 'flex', alignItems: 'center', gap: 22, flexWrap: 'wrap', paddingTop: 4, minWidth: 0 }}>
          {/* 左侧二维码 */}
          <div style={{
            width: 176,
            height: 176,
            borderRadius: 14,
            background: qrSrc.length > 0 && !qrFailed ? C.qrPlate : C.cardSoft,
            border: `1px solid ${C.border}`,
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            padding: 10,
            boxSizing: 'border-box',
            flexShrink: 0,
            boxShadow: qrSrc.length > 0 && !qrFailed ? '0 2px 10px rgba(0,0,0,0.08)' : 'none',
          }}
          >
            {qrSrc.length > 0 && !qrFailed
              ? (
                <img
                  alt="Agent Mobile 连接二维码"
                  src={qrSrc}
                  width={156}
                  height={156}
                  onError={() => { setQrFailed(true) }}
                  style={{ display: 'block', width: 156, height: 156 }}
                />
              )
              : (
                <div style={{ fontSize: 12, color: C.fgFaint, textAlign: 'center', lineHeight: 1.5, padding: 6 }}>
                  {qrSrc.length === 0 ? '请先开启下方任意一种连接方式' : '二维码暂不可用，可点击右侧复制连接码'}
                </div>
              )}
          </div>

          {/* 右侧极简引导与操作 */}
          <div style={{ flex: '1 1 220px', minWidth: 0, display: 'flex', flexDirection: 'column', gap: 12 }}>
            <div>
              <div style={{ fontSize: 15, fontWeight: 600, color: C.fg }}>用手机 App 扫一扫连接</div>
              <div style={{ fontSize: 12.5, color: C.fgDim, marginTop: 4, lineHeight: 1.55 }}>
                同 Wi-Fi 或外出用流量均可自动连回电脑，全程端到端加密。
              </div>
            </div>

            <div style={{ display: 'flex', alignItems: 'center', gap: 14, flexWrap: 'wrap' }}>
              {hasLanReady ? <QuietDot text="局域网已就绪" color={C.ok} /> : null}
              {hasCustomWan ? <QuietDot text="自建外网已就绪" color={C.accent} /> : null}
              {hasFreeRelayActive
                ? (
                  <QuietDot
                    text={cloudRelay?.connected ? '免费云通道已就绪（纯文本）' : '免费云通道连接中'}
                    color={cloudRelay?.connected ? C.accent : C.fgFaint}
                  />
                )
                : null}
              {!hasLanReady && !hasWanReady && !hasFreeRelayActive
                ? <QuietDot text="未开启连接通道" color={C.bad} />
                : null}
            </div>

            <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap', paddingTop: 2 }}>
              <Btn
                text={copied === 'invite' ? '已复制连接码' : '复制连接码'}
                primary
                disabled={connectToken.length === 0}
                onClick={() => { if (connectToken.length > 0) void copy(connectToken, 'invite') }}
              />
              <Btn
                text={busy === 'code' ? '刷新中...' : '刷新'}
                disabled={busy === 'code'}
                onClick={() => { void rotate() }}
              />
              <span style={{
                fontSize: 12,
                color: secondsLeft > 60 ? C.fgFaint : C.bad,
                fontFamily: C.mono,
                marginLeft: 2,
              }}
              >
                {countdown(secondsLeft)}
              </span>
            </div>
          </div>
        </div>
      </Card>

      {/* 分组 1：连接方式 */}
      <Card>
        <SectionTitle title="连接方式" />

        <SettingRow
          title="局域网直连"
          desc="手机与电脑在同一 Wi-Fi 下高速直连"
          right={(
            <Toggle
              on={state?.allowLan === true}
              disabled={busy === 'lan'}
              onChange={(next) => { void patch('lan', { allowLan: next }) }}
            />
          )}
        />

        <Hairline />

        <SettingRow
          title="外网访问"
          desc="外出使用流量时通过公网地址连回电脑"
          right={(
            <Toggle
              on={state?.allowRemote === true}
              disabled={busy === 'remote'}
              onChange={(next) => { void patch('remote', { allowRemote: next }) }}
            />
          )}
        />

        {state !== null && state.allowRemote
          ? (
            <div style={{ marginTop: 12, display: 'flex', flexDirection: 'column', gap: 10, minWidth: 0 }}>
              <div style={{
                padding: '10px 12px',
                borderRadius: 12,
                background: C.cardSoft,
                border: `1px solid ${hasFreeRelayActive && cloudRelay?.connected ? C.accentBorder : C.divider}`,
                display: 'flex',
                flexDirection: 'column',
                gap: 8,
              }}
              >
                <SettingRow
                  title="官方免费云通道（免配置 · 纯文本）"
                  desc={hasCustomWan
                    ? '已配置下方自建外网地址（支持发图与无限流量），免费云通道已自动暂停'
                    : '无需域名或自建隧道，出门即可端到端加密纯文本对话；默认 15 MB/天、150 MB/月，不支持发图'}
                  right={(
                    <Toggle
                      on={state.cloudRelayEnabled !== false}
                      disabled={busy === 'cloud-relay' || hasCustomWan}
                      onChange={(next) => { void patch('cloud-relay', { cloudRelayEnabled: next }) }}
                    />
                  )}
                />
                {hasFreeRelayActive
                  ? (
                    <div style={{
                      display: 'flex',
                      alignItems: 'center',
                      justifyContent: 'space-between',
                      gap: 10,
                      flexWrap: 'wrap',
                      fontSize: 12,
                      color: C.fgDim,
                    }}
                    >
                      <QuietDot
                        text={cloudRelay?.connected
                          ? '已连通官方中继 · 端到端加密盲转发'
                          : (cloudRelay?.lastError || '正在连接官方中继...')}
                        color={cloudRelay?.connected ? C.ok : (cloudRelay?.lastError ? C.bad : C.fgFaint)}
                      />
                      {cloudRelay?.quota
                        ? (
                          <span style={{ fontFamily: C.mono, fontSize: 11.5, color: C.fgFaint }}>
                            今日 {formatMb(cloudRelay.quota.dailyUsedBytes)} / {formatMb(cloudRelay.quota.dailyLimitBytes)}
                            {' · '}本月 {formatMb(cloudRelay.quota.monthlyUsedBytes)} / {formatMb(cloudRelay.quota.monthlyLimitBytes)}
                          </span>
                        )
                        : null}
                    </div>
                  )
                  : null}
              </div>

              <div style={{ display: 'flex', gap: 8, minWidth: 0 }}>
                <input
                  value={draftUrl}
                  placeholder="可选：填写自建外网地址（支持发图与无限流量，如 https://your-domain.com）"
                  onChange={(event) => {
                    urlDirtyRef.current = true
                    setUrlDirty(true)
                    setDraftUrl(event.target.value)
                  }}
                  onKeyDown={(event) => {
                    if (event.key === 'Enter' && !event.nativeEvent.isComposing) {
                      event.preventDefault()
                      void savePublicUrl()
                    }
                  }}
                  style={{
                    flex: 1,
                    minWidth: 0,
                    border: `1px solid ${urlDirty ? C.accentBorder : C.border}`,
                    borderRadius: 10,
                    background: C.cardSoft,
                    color: C.fg,
                    padding: '7px 11px',
                    fontSize: 12.5,
                    fontFamily: 'inherit',
                  }}
                />
                <Btn
                  text={busy === 'url' ? '保存中' : '保存'}
                  primary={urlDirty}
                  disabled={busy === 'url'}
                  onClick={() => { void savePublicUrl() }}
                />
              </div>
            </div>
          )
          : null}
      </Card>

      {/* 分组 2：已连接设备 */}
      <Card>
        <SectionTitle
          title="已连接设备"
          right={(
            <span style={{ fontSize: 12, color: C.fgFaint }}>
              {activeDeviceCount > 0 ? `${String(activeDeviceCount)} 台可用` : '暂无设备'}
            </span>
          )}
        />

        {devices.length > 0
          ? (
            <div style={{ display: 'flex', flexDirection: 'column' }}>
              {devices.map((dev, index) => {
                const revoked = dev.revoked === true
                const itemBusy = busy === `dev:${dev.deviceId}`
                return (
                  <div key={dev.deviceId}>
                    {index > 0 ? <Hairline /> : null}
                    <div style={{
                      display: 'flex',
                      alignItems: 'center',
                      justifyContent: 'space-between',
                      gap: 12,
                      padding: '2px 0',
                      minWidth: 0,
                    }}
                    >
                      <div style={{ minWidth: 0, flex: 1 }}>
                        <div style={{ display: 'flex', alignItems: 'center', gap: 7, flexWrap: 'wrap' }}>
                          <span style={{
                            width: 7,
                            height: 7,
                            borderRadius: 4,
                            background: revoked ? C.bad : C.ok,
                            flexShrink: 0,
                          }}
                          />
                          <span style={{ fontSize: 13.5, fontWeight: 500, color: C.fg, overflowWrap: 'anywhere' }}>
                            {dev.name || '未命名手机'}
                          </span>
                          {revoked
                            ? <span style={{ fontSize: 11.5, color: C.bad }}>已暂停</span>
                            : null}
                        </div>
                        <div style={{ fontSize: 12, color: C.fgFaint, marginTop: 2, paddingLeft: 14 }}>
                          最近活跃：{formatFriendlySeen(dev.lastSeenAt, now)}
                        </div>
                      </div>
                      <Btn
                        text={itemBusy ? '处理中' : revoked ? '恢复' : '移除权限'}
                        ghost={!revoked}
                        disabled={itemBusy}
                        onClick={() => { void toggleDeviceRevoke(dev.deviceId, !revoked) }}
                      />
                    </div>
                  </div>
                )
              })}
            </div>
          )
          : (
            <div style={{ fontSize: 12.5, color: C.fgFaint, padding: '2px 0' }}>
              扫码配对后，你的手机会显示在这里。
            </div>
          )}
      </Card>

      {/* 分组 2.5：多智能体引擎与增强插件 */}
      <Card>
        <SectionTitle
          title="多智能体引擎与增强插件"
          right={(
            <div style={{ display: 'inline-flex', alignItems: 'center', gap: 8 }}>
              <Btn
                text={busy === 'backends-refresh' ? '检测中' : '刷新检测'}
                ghost
                disabled={busy === 'backends-refresh'}
                onClick={() => {
                  setBusy('backends-refresh')
                  void loadBackends(true).finally(() => { setBusy('') })
                }}
              />
            </div>
          )}
        />

        <div style={{ display: 'flex', flexDirection: 'column' }}>
          {backends.map((b, idx) => {
            const isDefault = b.id === 'dsh'
            const isCustom = b.kind === 'custom_acp'
            const plugin = b.companionPlugin ?? null
            const toggleKey = `b-toggle:${b.id}`
            const pluginKey = `b-plugin:${b.id}`
            const delKey = `b-del:${b.id}`
            const subLine = isDefault
              ? `默认宿主引擎 · 需保持启动${b.version ? ` · v${b.version}` : ''}`
              : !b.installed
                ? (b.error || '电脑未检测到该引擎')
                : `${b.enabled ? '已开启' : '未开启'}${b.version ? ` · ${b.version}` : ''}${isCustom && b.command ? ` · ${b.command} ${(b.args ?? []).join(' ')}`.trimEnd() : ''}`

            return (
              <div key={b.id}>
                {idx > 0 ? <Hairline /> : null}
                <div style={{ display: 'flex', flexDirection: 'column', gap: 8, padding: '2px 0' }}>
                  <div style={{
                    display: 'flex',
                    alignItems: 'center',
                    justifyContent: 'space-between',
                    gap: 12,
                    minWidth: 0,
                  }}
                  >
                    <div style={{ minWidth: 0, flex: 1 }}>
                      <div style={{ display: 'flex', alignItems: 'center', gap: 7, flexWrap: 'wrap' }}>
                        <span style={{ fontSize: 13.5, fontWeight: 500, color: C.fg }}>{b.label}</span>
                        {isCustom
                          ? (
                            <span style={{
                              fontSize: 11,
                              color: C.accent,
                              background: C.accentSoft,
                              borderRadius: 999,
                              padding: '1px 8px',
                            }}
                            >
                              自定义 ACP
                            </span>
                          )
                          : null}
                      </div>
                      <div style={{
                        fontSize: 12,
                        color: b.installed || isDefault ? C.fgFaint : C.bad,
                        marginTop: 2,
                        overflowWrap: 'anywhere',
                      }}
                      >
                        {subLine}
                      </div>
                    </div>

                    <div style={{ display: 'inline-flex', alignItems: 'center', gap: 8, flexShrink: 0 }}>
                      {isCustom
                        ? (
                          <Btn
                            text={busy === delKey ? '移除中' : '移除'}
                            ghost
                            disabled={busy === delKey}
                            onClick={() => { void callBackendPost(delKey, '/backends/custom/delete', { id: b.id }) }}
                          />
                        )
                        : null}
                      {isDefault
                        ? <StatusBadge text="默认" tone="accent" />
                        : (
                          <Toggle
                            on={b.enabled}
                            disabled={!b.installed || busy === toggleKey}
                            onChange={(next) => { void callBackendPost(toggleKey, '/backends/toggle', { id: b.id, enabled: next }) }}
                          />
                        )}
                    </div>
                  </div>

                  {plugin && plugin.supported
                    ? (
                      <div style={{
                        borderRadius: 12,
                        border: `1px solid ${C.border}`,
                        background: C.cardSoft,
                        padding: '10px 12px',
                        display: 'flex',
                        flexDirection: 'column',
                        gap: 8,
                      }}
                      >
                        <div style={{
                          display: 'flex',
                          alignItems: 'center',
                          justifyContent: 'space-between',
                          gap: 10,
                          flexWrap: 'wrap',
                        }}
                        >
                          <div style={{ minWidth: 0 }}>
                            <div style={{ display: 'flex', alignItems: 'center', gap: 7, flexWrap: 'wrap' }}>
                              <span style={{ fontSize: 12.5, fontWeight: 500, color: C.fg }}>{plugin.name}</span>
                              <StatusBadge
                                text={plugin.installed ? (plugin.upToDate ? `已就绪 v${plugin.version}` : `可更新 v${plugin.version}`) : '未安装'}
                                tone={plugin.installed ? 'ok' : 'idle'}
                              />
                              {plugin.installed && plugin.liveConnected
                                ? <StatusBadge text="实时已连" tone="accent" />
                                : null}
                            </div>
                            <div style={{ fontSize: 11.5, color: C.fgFaint, marginTop: 3 }}>
                              {Array.isArray(plugin.features) && plugin.features.length > 0
                                ? plugin.features.join(' · ')
                                : '解锁毫秒级 Hook 同步、手机端重命名/归档/置顶/删除会话与远程工具审批'}
                            </div>
                          </div>
                          <div style={{ display: 'inline-flex', alignItems: 'center', gap: 6 }}>
                            {!plugin.installed || !plugin.upToDate
                              ? (
                                <Btn
                                  text={busy === pluginKey ? '处理中' : plugin.installed ? '更新插件' : '一键安装'}
                                  primary
                                  disabled={busy === pluginKey}
                                  onClick={() => { void callBackendPost(pluginKey, '/backends/plugin', { id: b.id, action: 'install' }) }}
                                />
                              )
                              : null}
                            {plugin.installed
                              ? (
                                <Btn
                                  text={busy === pluginKey ? '处理中' : '卸载'}
                                  ghost
                                  disabled={busy === pluginKey}
                                  onClick={() => { void callBackendPost(pluginKey, '/backends/plugin', { id: b.id, action: 'uninstall' }) }}
                                />
                              )
                              : null}
                          </div>
                        </div>

                        {plugin.installed
                          ? (
                            <div style={{
                              display: 'flex',
                              alignItems: 'center',
                              justifyContent: 'space-between',
                              gap: 10,
                              paddingTop: 6,
                              borderTop: `1px solid ${C.divider}`,
                            }}
                            >
                              <span style={{ fontSize: 12, color: C.fgDim }}>
                                手机远程拦截审批非只读工具（离线/超时自动放行，不阻塞桌面端）
                              </span>
                              <Toggle
                                on={plugin.remoteApproval}
                                disabled={busy === `${pluginKey}:cfg`}
                                onChange={(next) => {
                                  void callBackendPost(`${pluginKey}:cfg`, '/backends/plugin', {
                                    id: b.id,
                                    action: 'config',
                                    remoteApproval: next,
                                  })
                                }}
                              />
                            </div>
                          )
                          : null}
                      </div>
                    )
                    : null}
                </div>
              </div>
            )
          })}
        </div>

        <Hairline />

        <div style={{ display: 'flex', flexDirection: 'column', gap: 8 }}>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
            <span style={{ fontSize: 12.5, fontWeight: 500, color: C.fg }}>接入更多 ACP 智能体</span>
            <Btn
              text={showAddCustom ? '收起表单' : '自定义添加'}
              ghost={showAddCustom}
              onClick={() => {
                if (showAddCustom) setShowAddCustom(false)
                else applyTemplateDraft(null)
              }}
            />
          </div>
          {templates.length > 0
            ? (
              <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                {templates.map((tpl) => {
                  const exists = backends.some((x) => x.id === tpl.id)
                  return (
                    <button
                      key={tpl.id}
                      type="button"
                      onClick={() => { applyTemplateDraft(tpl) }}
                      style={{
                        border: `1px solid ${customTplId === tpl.id && showAddCustom ? C.accentBorder : C.border}`,
                        background: customTplId === tpl.id && showAddCustom ? C.accentSoft : C.cardSoft,
                        color: C.fg,
                        borderRadius: 999,
                        padding: '4px 11px',
                        fontSize: 12,
                        fontFamily: 'inherit',
                        cursor: 'pointer',
                      }}
                    >
                      {exists ? `${tpl.label}（已添加）` : `+ ${tpl.label}`}
                    </button>
                  )
                })}
              </div>
            )
            : null}

          {showAddCustom
            ? (
              <div style={{
                marginTop: 4,
                padding: '12px',
                borderRadius: 12,
                border: `1px solid ${C.border}`,
                background: C.cardSoft,
                display: 'flex',
                flexDirection: 'column',
                gap: 8,
              }}
              >
                <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                  <input
                    value={customId}
                    placeholder="英文标识 ID，如 gemini"
                    onChange={(e) => { setCustomId(e.target.value) }}
                    style={{
                      flex: 1,
                      minWidth: 140,
                      border: `1px solid ${C.border}`,
                      borderRadius: 9,
                      background: C.card,
                      color: C.fg,
                      padding: '6px 10px',
                      fontSize: 12.5,
                      fontFamily: C.mono,
                    }}
                  />
                  <input
                    value={customLabel}
                    placeholder="显示名称，如 Gemini CLI"
                    onChange={(e) => { setCustomLabel(e.target.value) }}
                    style={{
                      flex: 1,
                      minWidth: 160,
                      border: `1px solid ${C.border}`,
                      borderRadius: 9,
                      background: C.card,
                      color: C.fg,
                      padding: '6px 10px',
                      fontSize: 12.5,
                      fontFamily: 'inherit',
                    }}
                  />
                </div>
                <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                  <input
                    value={customCmd}
                    placeholder="启动命令或可执行文件路径，如 gemini"
                    onChange={(e) => { setCustomCmd(e.target.value) }}
                    style={{
                      flex: 1,
                      minWidth: 160,
                      border: `1px solid ${C.border}`,
                      borderRadius: 9,
                      background: C.card,
                      color: C.fg,
                      padding: '6px 10px',
                      fontSize: 12.5,
                      fontFamily: C.mono,
                    }}
                  />
                  <input
                    value={customArgs}
                    placeholder="ACP 参数，如 --experimental-acp"
                    onChange={(e) => { setCustomArgs(e.target.value) }}
                    style={{
                      flex: 1,
                      minWidth: 160,
                      border: `1px solid ${C.border}`,
                      borderRadius: 9,
                      background: C.card,
                      color: C.fg,
                      padding: '6px 10px',
                      fontSize: 12.5,
                      fontFamily: C.mono,
                    }}
                  />
                </div>
                <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 10, marginTop: 2 }}>
                  <span style={{ fontSize: 12, color: C.fgDim }}>自动放行 ACP 工具执行权限</span>
                  <Toggle on={customAutoApprove} onChange={(next) => { setCustomAutoApprove(next) }} />
                </div>
                <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8, marginTop: 2 }}>
                  <Btn text="取消" ghost onClick={() => { setShowAddCustom(false) }} />
                  <Btn
                    text={busy === 'custom-save' ? '保存中' : '保存引擎'}
                    primary
                    disabled={busy === 'custom-save'}
                    onClick={() => { void submitCustomBackend() }}
                  />
                </div>
              </div>
            )
            : null}
        </div>
      </Card>

      {/* 分组 3：使用偏好 */}
      <Card>
        <SectionTitle title="使用偏好" />

        <SettingRow
          title="提问优先端"
          desc="决定需要确认的提问优先发给手机还是电脑"
          right={(
            <div style={{
              display: 'inline-flex',
              border: `1px solid ${C.border}`,
              background: C.cardSoft,
              borderRadius: 999,
              padding: 2,
              gap: 2,
              flexShrink: 0,
            }}
            >
              {([
                { id: 'phone' as const, label: '手机' },
                { id: 'desktop' as const, label: '电脑' },
              ]).map((opt) => {
                const active = currentAnswerMode === opt.id
                const disabled = busy === 'answerMode'
                return (
                  <button
                    key={opt.id}
                    type="button"
                    disabled={disabled}
                    onClick={() => {
                      if (active) return
                      void patch('answerMode', { answerMode: opt.id })
                    }}
                    style={{
                      border: 'none',
                      borderRadius: 999,
                      padding: '4px 13px',
                      fontSize: 12,
                      fontWeight: active ? 500 : 400,
                      fontFamily: 'inherit',
                      background: active ? C.accent : 'transparent',
                      color: active ? C.onAccent : C.fgDim,
                      cursor: disabled ? 'default' : 'pointer',
                      opacity: disabled ? 0.5 : 1,
                      whiteSpace: 'nowrap',
                    }}
                  >
                    {opt.label}
                  </button>
                )
              })}
            </div>
          )}
        />

        <Hairline />

        <SettingRow
          title="允许远程终端"
          desc="允许已授权手机在会话目录打开命令行"
          right={(
            <Toggle
              on={state?.allowTerminal !== false}
              disabled={busy === 'allowTerminal'}
              onChange={(next) => { void patch('allowTerminal', { allowTerminal: next }) }}
            />
          )}
        />

        <Hairline />

        <SettingRow
          title="允许远程桌面"
          desc="默认关闭；开启后允许已授权手机查看并操控本机屏幕、剪贴板与窗口切换"
          right={(
            <Toggle
              on={state?.allowRemoteDesktop === true}
              disabled={busy === 'allowRemoteDesktop'}
              onChange={(next) => { void patch('allowRemoteDesktop', { allowRemoteDesktop: next }) }}
            />
          )}
        />
      </Card>

      {/* 分组 3.5：网关插件版本与在线更新 */}
      <div ref={updateCardRef}>
        <Card>
          <SectionTitle
            title="插件版本与更新"
            right={(
              <div style={{
                display: 'inline-flex',
                alignItems: 'center',
                background: C.cardSoft,
                border: `1px solid ${C.border}`,
                borderRadius: 9,
                padding: 2,
                gap: 2,
              }}
              >
                {(['stable', 'dev'] as const).map((ch) => {
                  const active = updateChannel === ch
                  const locked = busy === 'self-update-check' || busy === 'self-update-run'
                  return (
                    <button
                      key={ch}
                      type="button"
                      disabled={locked}
                      onClick={() => {
                        if (ch === updateChannel) return
                        setUpdateChannel(ch)
                        void loadSelfUpdate(true, ch, false)
                      }}
                      style={{
                        border: 'none',
                        borderRadius: 7,
                        padding: '3px 9px',
                        fontSize: 11.5,
                        fontWeight: active ? 600 : 400,
                        fontFamily: 'inherit',
                        cursor: locked ? 'default' : 'pointer',
                        background: active ? C.accentSoft : 'transparent',
                        color: active ? C.accent : C.fgDim,
                        opacity: locked ? 0.55 : 1,
                        transition: 'background .15s ease, color .15s ease',
                      }}
                    >
                      {ch === 'stable' ? '正式版' : '开发版'}
                    </button>
                  )
                })}
              </div>
            )}
          />

          {(() => {
            const curVer = state?.version ?? updateInfo?.currentVersion ?? ''
            const chLabel = updateChannel === 'dev' ? '开发版' : '正式版'
            const isLocal = updateInfo?.installMode === 'local_link'
            const isUpdating = busy === 'self-update-run' || updateInfo?.updating === true
            const isChecking = busy === 'self-update-check'
            const sourceLabel = updateInfo?.source === 'npmmirror'
              ? 'npm 镜像'
              : updateInfo?.source === 'npm'
                ? 'npm'
                : updateInfo?.source === 'github-dev'
                  ? 'GitHub 开发版'
                  : updateInfo?.source === 'github'
                    ? 'GitHub Release'
                    : ''

            let descText = '点击右侧按钮检查 dsh-mobile-connect 最新版本'
            if (isUpdating) {
              descText = `正在下载并安装 v${updateInfo?.latestVersion ?? ''}，请稍候...`
            } else if (updateInfo?.restartRequired) {
              descText = `已安装 v${updateInfo.installedVersion ?? updateInfo.latestVersion ?? ''}，完全退出并重新打开 DeepSeek Harness 后生效`
            } else if (isLocal) {
              descText = updateInfo?.latestVersion
                ? `当前通过本地开发目录软链加载（线上${chLabel}最新 v${updateInfo.latestVersion}），请在本机源码构建并重启`
                : '当前通过本地开发目录软链加载，请在本机源码构建并重启'
            } else if (updateInfo?.hasUpdate && updateInfo.latestVersion) {
              descText = `发现${chLabel} v${updateInfo.latestVersion}${sourceLabel ? `（来源：${sourceLabel}）` : ''}${updateInfo.summary ? ` · ${updateInfo.summary}` : ''}`
            } else if (updateInfo?.latestVersion) {
              descText = `当前已是${chLabel}最新（线上 v${updateInfo.latestVersion}）`
            }

            return (
              <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
                <div style={{
                  display: 'flex',
                  alignItems: 'center',
                  justifyContent: 'space-between',
                  gap: 14,
                  flexWrap: 'wrap',
                  minWidth: 0,
                }}
                >
                  <div style={{ minWidth: 0, flex: '1 1 240px' }}>
                    <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                      <span style={{ fontSize: 13.5, fontWeight: 500, color: C.fg }}>
                        {curVer ? `dsh-mobile-connect v${curVer}` : 'dsh-mobile-connect'}
                      </span>
                      {updateInfo?.restartRequired
                        ? <StatusBadge text={`已装 v${updateInfo.installedVersion ?? ''} · 需重启`} tone="ok" />
                        : isLocal
                          ? <StatusBadge text="本地开发软链" tone="idle" />
                          : updateInfo?.hasUpdate && updateInfo.latestVersion
                            ? <StatusBadge text={`可更新 v${updateInfo.latestVersion}`} tone="accent" />
                            : updateInfo?.latestVersion
                              ? <StatusBadge text="已是最新" tone="ok" />
                              : null}
                    </div>
                    <div style={{ fontSize: 12, color: C.fgFaint, marginTop: 4, lineHeight: 1.5, overflowWrap: 'anywhere' }}>
                      {descText}
                    </div>
                  </div>
                  <div style={{ display: 'inline-flex', alignItems: 'center', gap: 8, flexShrink: 0, flexWrap: 'wrap' }}>
                    {updateInfo?.releaseUrl && (updateInfo.hasUpdate || updateInfo.latestVersion)
                      ? (
                        <a
                          href={updateInfo.releaseUrl}
                          target="_blank"
                          rel="noreferrer"
                          style={{
                            fontSize: 12,
                            color: C.fgDim,
                            textDecoration: 'none',
                            padding: '6px 8px',
                            borderRadius: 8,
                          }}
                        >
                          更新日志
                        </a>
                      )
                      : null}
                    <Btn
                      text={isChecking ? '检查中...' : '检查更新'}
                      ghost
                      disabled={isChecking || isUpdating}
                      onClick={() => { void loadSelfUpdate(true, updateChannel, false) }}
                    />
                    {updateInfo?.hasUpdate && updateInfo.canSelfUpdate && !updateInfo.restartRequired
                      ? (
                        <Btn
                          text={isUpdating ? '更新中...' : '立即更新'}
                          primary
                          disabled={isUpdating || isChecking}
                          onClick={() => { void runSelfUpdate() }}
                        />
                      )
                      : null}
                  </div>
                </div>

                {updateInfo?.restartRequired
                  ? (
                    <div style={{
                      borderRadius: 10,
                      background: C.okBg,
                      color: C.ok,
                      padding: '8px 11px',
                      fontSize: 12,
                      lineHeight: 1.5,
                    }}
                    >
                      新版本 v{updateInfo.installedVersion ?? updateInfo.latestVersion} 已写入配置集 {updateInfo.profile || 'desktop'}，重启 DeepSeek Harness 后即刻生效。
                    </div>
                  )
                  : null}

                {updateErr.length > 0
                  ? (
                    <div style={{
                      borderRadius: 10,
                      background: C.badBg,
                      border: `1px solid ${C.bad}`,
                      color: C.bad,
                      padding: '8px 11px',
                      fontSize: 12,
                      lineHeight: 1.5,
                      display: 'flex',
                      alignItems: 'center',
                      justifyContent: 'space-between',
                      gap: 10,
                      flexWrap: 'wrap',
                    }}
                    >
                      <span style={{ flex: '1 1 200px', overflowWrap: 'anywhere' }}>{updateErr}</span>
                      {updateInfo?.manualCommand
                        ? (
                          <Btn
                            text={copied === 'self-update-cmd' ? '已复制命令' : '复制手动更新命令'}
                            onClick={() => { void copy(updateInfo.manualCommand, 'self-update-cmd') }}
                          />
                        )
                        : null}
                    </div>
                  )
                  : null}

                {updateInfo && updateInfo.hasUpdate && !updateInfo.canSelfUpdate && !isLocal && updateInfo.manualCommand
                  ? (
                    <div style={{
                      borderRadius: 10,
                      background: C.cardSoft,
                      padding: '8px 11px',
                      fontSize: 12,
                      color: C.fgDim,
                      display: 'flex',
                      alignItems: 'center',
                      justifyContent: 'space-between',
                      gap: 10,
                      flexWrap: 'wrap',
                    }}
                    >
                      <span style={{ flex: '1 1 200px', overflowWrap: 'anywhere' }}>
                        {updateInfo.cannotUpdateReason}
                      </span>
                      <Btn
                        text={copied === 'self-update-cmd' ? '已复制命令' : '复制更新命令'}
                        onClick={() => { void copy(updateInfo.manualCommand, 'self-update-cmd') }}
                      />
                    </div>
                  )
                  : null}
              </div>
            )
          })()}
        </Card>
      </div>

      {/* 分组 4：折叠式高级设置（默认收起，保持主界面清爽） */}
      <Card padding="13px 18px">
        <button
          type="button"
          onClick={() => { setShowAdvanced((v) => !v) }}
          style={{
            width: '100%',
            border: 'none',
            background: 'transparent',
            padding: 0,
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'space-between',
            gap: 10,
            cursor: 'pointer',
            fontFamily: 'inherit',
            textAlign: 'left',
          }}
        >
          <span style={{ fontSize: 13.5, fontWeight: 500, color: C.fg }}>高级设置</span>
          <span style={{ display: 'inline-flex', alignItems: 'center', gap: 6, fontSize: 12, color: C.fgFaint }}>
            <span>{showAdvanced ? '收起' : '局域网地址、预览端口与安全信息'}</span>
            <svg
              width="14"
              height="14"
              viewBox="0 0 16 16"
              fill="none"
              aria-hidden="true"
              style={{
                transform: showAdvanced ? 'rotate(90deg)' : 'rotate(0deg)',
                transition: 'transform .18s ease',
                flexShrink: 0,
              }}
            >
              <path d="M6 3.5 L10.5 8 L6 12.5" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" />
            </svg>
          </span>
        </button>

        {showAdvanced
          ? (
            <div style={{ marginTop: 12, display: 'flex', flexDirection: 'column', gap: 14 }}>
              <div style={{ height: 1, background: C.divider }} />

              {sortedLan.length > 0
                ? (
                  <div>
                    <div style={{ fontSize: 12.5, fontWeight: 500, color: C.fg, marginBottom: 6 }}>本机局域网地址</div>
                    <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                      {sortedLan.slice(0, 4).map((addr) => (
                        <button
                          key={addr}
                          type="button"
                          onClick={() => { void copy(addr, `lan:${addr}`) }}
                          style={{
                            border: `1px solid ${C.border}`,
                            background: C.cardSoft,
                            color: C.fgDim,
                            borderRadius: 8,
                            padding: '4px 9px',
                            fontSize: 11.5,
                            fontFamily: C.mono,
                            cursor: 'pointer',
                          }}
                        >
                          {copied === `lan:${addr}` ? '已复制' : addr}
                        </button>
                      ))}
                    </div>
                  </div>
                )
                : null}

              <div>
                <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8, marginBottom: 4 }}>
                  <span style={{ fontSize: 12.5, fontWeight: 500, color: C.fg }}>本机开发预览端口</span>
                  {portsDirty ? <span style={{ fontSize: 11, color: C.accent }}>未保存</span> : null}
                </div>
                <div style={{ fontSize: 11.5, color: C.fgFaint, marginBottom: 6 }}>
                  逗号分隔（如 3000, 5173），留空则关闭预览代理
                </div>
                <div style={{ display: 'flex', gap: 8 }}>
                  <input
                    value={draftPorts}
                    placeholder="例如 3000, 5173"
                    onChange={(event) => {
                      portsDirtyRef.current = true
                      setPortsDirty(true)
                      setDraftPorts(event.target.value)
                    }}
                    onKeyDown={(event) => {
                      if (event.key === 'Enter' && !event.nativeEvent.isComposing) {
                        event.preventDefault()
                        void savePreviewPorts()
                      }
                    }}
                    style={{
                      flex: 1,
                      minWidth: 0,
                      border: `1px solid ${portsDirty ? C.accentBorder : C.border}`,
                      borderRadius: 10,
                      background: C.cardSoft,
                      color: C.fg,
                      padding: '6px 10px',
                      fontSize: 12.5,
                      fontFamily: 'inherit',
                    }}
                  />
                  <Btn
                    text={busy === 'ports' ? '保存中' : '保存'}
                    primary={portsDirty}
                    disabled={busy === 'ports'}
                    onClick={() => { void savePreviewPorts() }}
                  />
                </div>
              </div>

              {state !== null
                ? (
                  <div style={{
                    borderRadius: 10,
                    background: C.cardSoft,
                    padding: '8px 12px',
                  }}
                  >
                    <InfoItem label="网关版本" value={`v${state.version}`} />
                    <InfoItem label="服务端口" value={String(state.port)} />
                    {state.e2eePub ? <InfoItem label="电脑公钥指纹" value={state.e2eePub.slice(0, 12)} /> : null}
                    {state.hostId ? <InfoItem label="主机标识" value={state.hostId} /> : null}
                  </div>
                )
                : null}
            </div>
          )
          : null}
      </Card>
    </div>
  )
}
