/**
 * 电脑端免费云通道出站长连接客户端与纯文本禁图守卫：
 * - 仅在「开启外网访问 + 未配置自定义公网地址 + 开启官方免费云通道」时自动建立 WSS 出站连接；
 * - 用户一旦配置了自己的公网地址（如 Cloudflare Tunnel / 自建 frp），立即断开云通道不占公共额度；
 * - 转发进网关的请求携带内部标记头 `x-agentmobile-relay: free-text-only`，穿透 E2EE 内部路由统一拦截图片与二进制流量。
 */
import { EventEmitter } from 'node:events'
import type { IncomingMessage, ServerResponse } from 'node:http'
import { Readable } from 'node:stream'

export const DEFAULT_CLOUD_RELAY_URL = 'https://relay.agentmobile.top'
export const FREE_RELAY_HEADER = 'x-agentmobile-relay'
export const FREE_RELAY_MODE = 'free-text-only'

const MAX_RELAY_RESPONSE_BYTES = 512 * 1024
const PING_INTERVAL_MS = 25_000
const BACKOFF_MS = [1500, 3000, 6000, 15_000, 30_000]

export interface CloudRelayQuota {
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

export interface CloudRelaySnapshot {
  enabled: boolean
  standbyReason: '' | 'disabled' | 'remote_off' | 'custom_public_url' | 'unsupported_runtime'
  connected: boolean
  connecting: boolean
  relayOrigin: string
  publicUrl: string
  textOnly: true
  lastError: string
  quota: CloudRelayQuota | null
}

export interface CloudRelayPolicyInput {
  allowRemote: boolean
  customPublicUrl: string
  cloudRelayEnabled: boolean
}

export interface FreeRelayGuardResult {
  blocked: boolean
  status: number
  code: string
  error: string
}

/** 判断 HTTP 或 E2EE 内部转发请求是否来自官方免费纯文本云通道。 */
export function isFreeCloudRelayRequest(req: IncomingMessage | { headers?: Record<string, string | string[] | undefined> }): boolean {
  const raw = req.headers?.[FREE_RELAY_HEADER]
  if (typeof raw === 'string') return raw.trim().toLowerCase() === FREE_RELAY_MODE
  if (Array.isArray(raw)) return raw.some((item) => item.trim().toLowerCase() === FREE_RELAY_MODE)
  return false
}

/** 校验在免费云通道下是否允许访问指定内部接口（拒绝图片下载、远程桌面、文件上传、日志导出与网页控制台）。 */
export function checkFreeRelayInnerGuard(method: string, pathname: string): FreeRelayGuardResult {
  const p = pathname.trim()
  const m = method.trim().toUpperCase()
  if (
    (p.startsWith('/api/attachments/') && m === 'GET')
    || p === '/api/rd'
    || p.startsWith('/api/rd/')
    || p === '/api/web-console'
    || p.startsWith('/api/web-console/')
    || p === '/api/loopback'
    || p.startsWith('/api/loopback/')
    || /^\/api\/sessions\/[^/]+\/(?:fs\/raw|fs\/upload|export|export\/sign|stream)$/.test(p)
  ) {
    return {
      blocked: true,
      status: 403,
      code: 'FREE_RELAY_MEDIA_BLOCKED',
      error: '免费云通道仅支持纯文本通信，暂不支持图片、文件传输、日志导出与远程桌面；同一 Wi-Fi 局域网或自建外网下可用',
    }
  }
  return { blocked: false, status: 200, code: 'OK', error: '' }
}

/** 校验发往免费云通道的消息体中是否携带了图片或文件附件。 */
export function freeRelayMediaBlockedPayload(): { ok: false; code: string; error: string; textOnly: true } {
  return {
    ok: false,
    code: 'FREE_RELAY_MEDIA_BLOCKED',
    error: '免费云通道仅支持纯文本消息，不支持发送图片或文件；请切回同一 Wi-Fi 或在设置中配置自建外网',
    textOnly: true,
  }
}

export function resolveCloudRelayOrigin(override?: string): string {
  const raw = (override ?? process.env.DSH_MOBILE_CLOUD_RELAY_URL ?? DEFAULT_CLOUD_RELAY_URL).trim()
  if (!/^https?:\/\//i.test(raw)) return DEFAULT_CLOUD_RELAY_URL
  try {
    const u = new URL(raw)
    if (u.protocol !== 'http:' && u.protocol !== 'https:') return DEFAULT_CLOUD_RELAY_URL
    const cleanPath = u.pathname === '/' ? '' : u.pathname.replace(/\/+$/, '')
    return `${u.origin}${cleanPath}`
  } catch {
    return DEFAULT_CLOUD_RELAY_URL
  }
}

function toWsTunnelUrl(origin: string): string {
  const u = new URL(origin)
  u.protocol = u.protocol === 'https:' ? 'wss:' : 'ws:'
  const basePath = u.pathname === '/' ? '' : u.pathname.replace(/\/+$/, '')
  u.pathname = `${basePath}/tunnel`
  u.search = ''
  u.hash = ''
  return u.toString()
}

function parseQuota(raw: unknown): CloudRelayQuota | null {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) return null
  const o = raw as Record<string, unknown>
  const num = (k: string, fallback = 0): number => {
    const v = o[k]
    return typeof v === 'number' && Number.isFinite(v) ? v : fallback
  }
  const str = (k: string): string => (typeof o[k] === 'string' ? o[k] : '')
  const dailyLimitBytes = num('dailyLimitBytes')
  const monthlyLimitBytes = num('monthlyLimitBytes')
  if (dailyLimitBytes <= 0 && monthlyLimitBytes <= 0) return null
  return {
    textOnly: true,
    maxRequestBytes: num('maxRequestBytes', 96 * 1024),
    maxResponseBytes: num('maxResponseBytes', 512 * 1024),
    dayKey: str('dayKey'),
    monthKey: str('monthKey'),
    dailyUsedBytes: num('dailyUsedBytes'),
    dailyLimitBytes,
    monthlyUsedBytes: num('monthlyUsedBytes'),
    monthlyLimitBytes,
    dailyRequests: num('dailyRequests'),
    dailyRequestLimit: num('dailyRequestLimit', 2400),
    resetDailyAt: num('resetDailyAt'),
    resetMonthlyAt: num('resetMonthlyAt'),
  }
}

export class CloudRelayClient {
  private readonly hostId: string
  private readonly secret: string
  private readonly gatewayVersion: string
  private readonly relayOrigin: string
  private readonly dispatchHttp: (req: IncomingMessage, res: ServerResponse) => Promise<void>
  private readonly log: (line: string) => Promise<void>

  private policy: CloudRelayPolicyInput = {
    allowRemote: true,
    customPublicUrl: '',
    cloudRelayEnabled: true,
  }

  private ws: WebSocket | null = null
  private connected = false
  private connecting = false
  private disposed = false
  private lastError = ''
  private registeredUrl = ''
  private quota: CloudRelayQuota | null = null
  private reconnectAttempt = 0
  private reconnectTimer: ReturnType<typeof setTimeout> | null = null
  private pingTimer: ReturnType<typeof setInterval> | null = null

  constructor(deps: {
    hostId: string
    secret: string
    gatewayVersion: string
    relayOrigin?: string
    dispatchHttp: (req: IncomingMessage, res: ServerResponse) => Promise<void>
    log: (line: string) => Promise<void>
  }) {
    this.hostId = deps.hostId
    this.secret = deps.secret
    this.gatewayVersion = deps.gatewayVersion
    this.relayOrigin = resolveCloudRelayOrigin(deps.relayOrigin)
    this.dispatchHttp = deps.dispatchHttp
    this.log = deps.log
  }

  private deterministicPublicUrl(): string {
    return `${this.relayOrigin}/r/${encodeURIComponent(this.hostId)}`
  }

  private standbyReason(): CloudRelaySnapshot['standbyReason'] {
    if (typeof globalThis.WebSocket !== 'function') return 'unsupported_runtime'
    if (!this.policy.allowRemote) return 'remote_off'
    if (this.policy.customPublicUrl.trim() !== '') return 'custom_public_url'
    if (!this.policy.cloudRelayEnabled) return 'disabled'
    return ''
  }

  shouldConnect(): boolean {
    return !this.disposed && this.standbyReason() === ''
  }

  /** 返回当前应向配对二维码与客户端暴露的云通道地址（仅当启用且无自建外网时返回）。 */
  activePublicUrl(): string {
    if (!this.shouldConnect()) return ''
    return this.registeredUrl !== '' ? this.registeredUrl : this.deterministicPublicUrl()
  }

  snapshot(): CloudRelaySnapshot {
    const reason = this.standbyReason()
    const enabled = this.policy.cloudRelayEnabled
    return {
      enabled,
      standbyReason: reason,
      connected: reason === '' && this.connected,
      connecting: reason === '' && this.connecting,
      relayOrigin: this.relayOrigin,
      publicUrl: reason === '' ? this.activePublicUrl() : '',
      textOnly: true,
      lastError: reason === '' ? this.lastError : '',
      quota: this.quota,
    }
  }

  syncPolicy(next: CloudRelayPolicyInput): void {
    this.policy = {
      allowRemote: next.allowRemote,
      customPublicUrl: next.customPublicUrl.trim(),
      cloudRelayEnabled: next.cloudRelayEnabled,
    }
    if (this.shouldConnect()) {
      if (this.ws === null && !this.connecting) {
        this.reconnectAttempt = 0
        this.connectNow()
      }
    } else {
      this.disconnectInternal('policy disabled')
      this.lastError = ''
    }
  }

  dispose(): void {
    this.disposed = true
    this.disconnectInternal('dispose')
  }

  private clearTimers(): void {
    if (this.reconnectTimer !== null) {
      clearTimeout(this.reconnectTimer)
      this.reconnectTimer = null
    }
    if (this.pingTimer !== null) {
      clearInterval(this.pingTimer)
      this.pingTimer = null
    }
  }

  private disconnectInternal(reason: string): void {
    this.clearTimers()
    this.connected = false
    this.connecting = false
    const current = this.ws
    this.ws = null
    if (current !== null) {
      try {
        current.close(1000, reason)
      } catch {
        // ignore
      }
    }
  }

  private scheduleReconnect(): void {
    if (!this.shouldConnect() || this.reconnectTimer !== null) return
    const baseDelay = BACKOFF_MS[Math.min(this.reconnectAttempt, BACKOFF_MS.length - 1)] ?? 30_000
    const jitter = Math.floor(Math.random() * 600)
    this.reconnectAttempt += 1
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null
      if (this.shouldConnect() && this.ws === null && !this.connecting) {
        this.connectNow()
      }
    }, baseDelay + jitter)
    this.reconnectTimer.unref?.()
  }

  private connectNow(): void {
    if (!this.shouldConnect() || this.ws !== null || this.connecting) return
    const wsUrl = toWsTunnelUrl(this.relayOrigin)
    this.connecting = true
    let socket: WebSocket
    try {
      socket = new WebSocket(wsUrl)
    } catch (err) {
      this.connecting = false
      this.lastError = err instanceof Error ? err.message : String(err)
      void this.log(`cloud-relay connect init error: ${this.lastError}`)
      this.scheduleReconnect()
      return
    }
    this.ws = socket

    socket.addEventListener('open', () => {
      if (this.ws !== socket || this.disposed) {
        try { socket.close() } catch { /* ignore */ }
        return
      }
      try {
        socket.send(JSON.stringify({
          type: 'register',
          hostId: this.hostId,
          secret: this.secret,
          gatewayVersion: this.gatewayVersion,
        }))
      } catch (err) {
        this.lastError = err instanceof Error ? err.message : String(err)
        try { socket.close() } catch { /* ignore */ }
      }
    })

    socket.addEventListener('message', (ev) => {
      if (this.ws !== socket || this.disposed) return
      const text = typeof ev.data === 'string' ? ev.data : ''
      if (text === '') return
      void this.handleMessage(socket, text)
    })

    socket.addEventListener('error', () => {
      if (this.ws !== socket) return
      this.lastError = '云通道连接中断，正在自动重试'
    })

    socket.addEventListener('close', (ev) => {
      if (this.ws !== socket) return
      this.ws = null
      this.connected = false
      this.connecting = false
      if (this.pingTimer !== null) {
        clearInterval(this.pingTimer)
        this.pingTimer = null
      }
      if (this.shouldConnect()) {
        if (ev.code === 4003 || ev.code === 4013) {
          this.lastError = ev.reason || `云通道拒绝连接 (${String(ev.code)})`
        } else if (this.lastError === '') {
          this.lastError = '云通道已断开，正在重连'
        }
        void this.log(`cloud-relay closed code=${String(ev.code)} reason=${ev.reason || '-'}`)
        this.scheduleReconnect()
      }
    })
  }

  private async handleMessage(socket: WebSocket, raw: string): Promise<void> {
    let msg: Record<string, unknown>
    try {
      const parsed: unknown = JSON.parse(raw)
      if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) return
      msg = parsed as Record<string, unknown>
    } catch {
      return
    }

    const type = typeof msg.type === 'string' ? msg.type : ''
    if (type === 'registered' && msg.ok === true) {
      this.connected = true
      this.connecting = false
      this.reconnectAttempt = 0
      this.lastError = ''
      if (typeof msg.publicUrl === 'string' && msg.publicUrl.trim() !== '') {
        this.registeredUrl = msg.publicUrl.trim().replace(/\/+$/, '')
      }
      const q = parseQuota(msg.quota)
      if (q !== null) this.quota = q
      void this.log(`cloud-relay connected url=${this.activePublicUrl()}`)

      if (this.pingTimer !== null) clearInterval(this.pingTimer)
      this.pingTimer = setInterval(() => {
        if (this.ws === socket && socket.readyState === WebSocket.OPEN) {
          try {
            socket.send(JSON.stringify({ type: 'ping', ts: Date.now() }))
          } catch {
            // ignore
          }
        }
      }, PING_INTERVAL_MS)
      this.pingTimer.unref?.()
      return
    }

    if (type === 'error') {
      this.lastError = typeof msg.error === 'string' && msg.error.trim() !== ''
        ? msg.error.trim()
        : (typeof msg.code === 'string' ? msg.code : '云通道错误')
      void this.log(`cloud-relay error: ${this.lastError}`)
      return
    }

    if (type === 'quota' || type === 'pong') {
      const q = parseQuota(msg.quota)
      if (q !== null) this.quota = q
      return
    }

    if (type === 'http_req') {
      const reqId = typeof msg.id === 'string' ? msg.id : ''
      if (reqId === '') return
      const resp = await this.executeTunneledHttp(msg)
      if (this.ws === socket && socket.readyState === WebSocket.OPEN) {
        try {
          socket.send(JSON.stringify({
            type: 'http_res',
            id: reqId,
            status: resp.status,
            headers: resp.headers,
            body: resp.body,
          }))
        } catch {
          // ignore
        }
      }
    }
  }

  private async executeTunneledHttp(msg: Record<string, unknown>): Promise<{
    status: number
    headers: Record<string, string>
    body: string
  }> {
    const method = typeof msg.method === 'string' ? msg.method.trim().toUpperCase() : 'GET'
    const reqPath = typeof msg.path === 'string' && msg.path.startsWith('/') ? msg.path : '/'
    const clientIp = typeof msg.clientIp === 'string' && msg.clientIp.trim() !== '' ? msg.clientIp.trim() : 'relay'
    const bodyStr = typeof msg.body === 'string' ? msg.body : ''
    const bodyBuf = bodyStr.length > 0 ? Buffer.from(bodyStr, 'utf8') : Buffer.alloc(0)

    const relayUrlObj = new URL(this.relayOrigin)
    const headers: Record<string, string> = {
      host: relayUrlObj.host,
      'x-forwarded-proto': relayUrlObj.protocol === 'https:' ? 'https' : 'http',
      'x-forwarded-host': relayUrlObj.host,
      'x-forwarded-for': clientIp,
      [FREE_RELAY_HEADER]: FREE_RELAY_MODE,
    }
    if (msg.headers !== null && typeof msg.headers === 'object' && !Array.isArray(msg.headers)) {
      for (const [k, v] of Object.entries(msg.headers as Record<string, unknown>)) {
        const lk = k.toLowerCase()
        if (lk === 'host' || lk.startsWith('x-forwarded-') || lk === 'cf-connecting-ip' || lk === FREE_RELAY_HEADER) {
          continue
        }
        if (typeof v === 'string' && v.trim() !== '') {
          headers[lk] = v
        }
      }
    }
    if (bodyBuf.length > 0) {
      if (!headers['content-type']) headers['content-type'] = 'application/json; charset=utf-8'
      headers['content-length'] = String(bodyBuf.length)
    }

    const mockReq = Readable.from(bodyBuf.length > 0 ? [bodyBuf] : []) as unknown as IncomingMessage
    mockReq.method = method
    mockReq.url = reqPath
    mockReq.headers = headers
    ;(mockReq as unknown as { socket: { remoteAddress: string } }).socket = { remoteAddress: '127.0.0.1' }

    return await new Promise((resolveDone) => {
      const emitter = new EventEmitter()
      const resHeaders = new Map<string, string>()
      const chunks: Buffer[] = []
      let totalSize = 0
      let overflowed = false
      let statusCode = 200
      let headersSent = false
      let writableEnded = false
      let destroyed = false
      let settled = false

      const finish = (): void => {
        if (settled) return
        settled = true
        if (overflowed) {
          resolveDone({
            status: 413,
            headers: { 'content-type': 'application/json; charset=utf-8' },
            body: JSON.stringify({
              ok: false,
              code: 'FREE_RELAY_RESPONSE_TOO_LARGE',
              error: `响应体积超过免费云通道限制（${String(Math.floor(MAX_RELAY_RESPONSE_BYTES / 1024))} KB），请缩小拉取条数或切回局域网/自建外网`,
            }),
          })
          return
        }
        const outHeaders: Record<string, string> = {}
        const ct = resHeaders.get('content-type')
        if (ct) outHeaders['content-type'] = ct
        const cc = resHeaders.get('cache-control')
        if (cc) outHeaders['cache-control'] = cc
        resolveDone({
          status: statusCode,
          headers: outHeaders,
          body: Buffer.concat(chunks, totalSize).toString('utf8'),
        })
      }

      const appendChunk = (chunk: Uint8Array | string): void => {
        const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk)
        totalSize += buf.length
        if (totalSize > MAX_RELAY_RESPONSE_BYTES) {
          overflowed = true
          return
        }
        chunks.push(buf)
      }

      const mockRes = Object.assign(emitter, {
        get statusCode(): number { return statusCode },
        set statusCode(code: number) { statusCode = code },
        get headersSent(): boolean { return headersSent },
        get writableEnded(): boolean { return writableEnded },
        get destroyed(): boolean { return destroyed },
        setHeader(name: string, value: string | number | readonly string[]): void {
          resHeaders.set(name.toLowerCase(), Array.isArray(value) ? value.join(', ') : String(value))
        },
        getHeader(name: string): string | undefined {
          return resHeaders.get(name.toLowerCase())
        },
        removeHeader(name: string): void {
          resHeaders.delete(name.toLowerCase())
        },
        writeHead(code: number, hdrs?: Record<string, string | string[] | number>): unknown {
          statusCode = code
          headersSent = true
          if (hdrs !== undefined && typeof hdrs === 'object') {
            for (const [k, v] of Object.entries(hdrs)) {
              resHeaders.set(k.toLowerCase(), Array.isArray(v) ? v.join(', ') : String(v))
            }
          }
          return mockRes
        },
        write(chunk: Uint8Array | string): boolean {
          headersSent = true
          appendChunk(chunk)
          return !overflowed
        },
        end(chunk?: Uint8Array | string): unknown {
          headersSent = true
          if (chunk !== undefined) appendChunk(chunk)
          writableEnded = true
          emitter.emit('finish')
          emitter.emit('close')
          finish()
          return mockRes
        },
        destroy(): unknown {
          destroyed = true
          writableEnded = true
          emitter.emit('close')
          finish()
          return mockRes
        },
      }) as unknown as ServerResponse

      void this.dispatchHttp(mockReq, mockRes).then(() => {
        if (!settled) finish()
      }, (err) => {
        if (!settled) {
          settled = true
          resolveDone({
            status: 500,
            headers: { 'content-type': 'application/json; charset=utf-8' },
            body: JSON.stringify({ error: err instanceof Error ? err.message : String(err) }),
          })
        }
      })
    })
  }
}
