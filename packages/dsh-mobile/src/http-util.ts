/**
 * HTTP 工具函数：请求体解析（含 413 限额）、常量时间令牌校验、网卡枚举与入口分类。
 */
import type { IncomingMessage, ServerResponse } from 'node:http'
import { networkInterfaces } from 'node:os'
import { timingSafeEqual } from 'node:crypto'

/** 普通请求体上限 1 MiB；上传路由显式传入更大限额。 */
export const DEFAULT_BODY_BYTES = 1 << 20

/** 带 HTTP 状态码的请求错误，供顶层路由直接返回对应状态码。 */
export class HttpError extends Error {
  readonly status: number

  constructor(status: number, message: string) {
    super(message)
    this.status = status
  }
}

/** 判断网卡名是否属于 Clash/Mihomo 等代理 TUN 或本机虚拟交换机网卡。 */
function isVirtualTunInterface(name: string): boolean {
  const clean = name.trim()
  if (clean === '') return false
  if (/^(?:meta|mihomo|clash|flclash|sing-?box|v2rayn|nekoray|hiddify|loopback)$/i.test(clean)) return true
  if (/^(?:clash|mihomo|sing-?box|flclash|vmware\s+network\s+adapter|virtualbox\s+host-only)/i.test(clean)) return true
  if (/^vethernet\s*\((?:wsl|default\s+switch|nat)/i.test(clean)) return true
  return false
}

/** 判断是否为 Clash/Mihomo 等 TUN 虚拟网卡（198.18.0.0/15）或 APIPA 链路本地地址（169.254.0.0/16）。 */
function isVirtualOrLinkLocalV4(address: string): boolean {
  const parts = address.split('.').map((p) => Number.parseInt(p, 10))
  if (parts.length !== 4 || parts.some((p) => !Number.isFinite(p))) return false
  const a = parts[0] as number
  const b = parts[1] as number
  if (a === 198 && (b === 18 || b === 19)) return true
  if (a === 169 && b === 254) return true
  return false
}

/** 判断 IPv6 地址是否为链路本地（fe80::/10）、ULA 私有网段（fc00::/7，如 Clash TUN 的 fdfe:...）或非全局可达地址。 */
function isNonGlobalV6(address: string): boolean {
  const bare = (address.split('%')[0] ?? '').trim().toLowerCase()
  if (bare === '' || bare.startsWith('::')) return true
  if (/^fe[89ab]/i.test(bare)) return true
  if (/^f[cd]/i.test(bare)) return true
  if (/^ff/i.test(bare)) return true
  return false
}

/** 枚举本机所有非回环 IPv4（过滤 TUN 虚拟网卡与链路本地地址）与全局可达 IPv6 地址。 */
export function lanAddresses(): string[] {
  const out: string[] = []
  const seen = new Set<string>()
  const nets = networkInterfaces()
  for (const [ifaceName, entries] of Object.entries(nets)) {
    if (entries === undefined || isVirtualTunInterface(ifaceName)) continue
    for (const entry of entries) {
      if (entry.internal) continue
      const addr = entry.address.trim()
      if (addr === '' || seen.has(addr)) continue
      const v4 = entry.family === 'IPv4'
      const v6 = entry.family === 'IPv6'
      if (v4) {
        if (isVirtualOrLinkLocalV4(addr)) continue
        seen.add(addr)
        out.push(addr)
        continue
      }
      if (v6 && !isNonGlobalV6(addr)) {
        seen.add(addr)
        out.push(addr)
      }
    }
  }
  return out
}

/** 为 IPv6 字面量补上方括号后拼接端口。 */
export function hostPort(address: string, port: number): string {
  return address.includes(':') ? `[${address}]:${String(port)}` : `${address}:${String(port)}`
}

/** 严格解析 IPv4 点分十进制为无符号 32 位整数；非法返回 -1。 */
export function parseIpv4ToUint32(ip: string): number {
  const clean = ip.trim()
  if (!/^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(clean)) return -1
  const parts = clean.split('.')
  if (parts.length !== 4) return -1
  let acc = 0
  for (let i = 0; i < 4; i += 1) {
    const n = Number.parseInt(parts[i] ?? '', 10)
    if (!Number.isFinite(n) || n < 0 || n > 255) return -1
    acc = ((acc << 8) | n) >>> 0
  }
  return acc
}

/** 判断 IPv4 前两段是否属于 RFC1918 / 回环 / 链路本地 / RFC6598 共享地址空间（CGNAT/Tailscale）。 */
function isPrivateOrCgnatIpv4(a: number, b: number): boolean {
  if (a === 127 || a === 10 || a === 0) return true
  if (a === 192 && b === 168) return true
  if (a === 172 && b >= 16 && b <= 31) return true
  if (a === 100 && b >= 64 && b <= 127) return true
  if (a === 169 && b === 254) return true
  return false
}

export interface LocalIpv4Interface {
  address: string
  netmask: string
  ipInt: number
  maskInt: number
}

/** 枚举本机所有非回环、非代理 TUN 虚拟网卡的 IPv4 地址与真实子网掩码。 */
export function localIpv4Interfaces(): LocalIpv4Interface[] {
  const out: LocalIpv4Interface[] = []
  const seen = new Set<string>()
  const nets = networkInterfaces()
  for (const [ifaceName, entries] of Object.entries(nets)) {
    if (entries === undefined || isVirtualTunInterface(ifaceName)) continue
    for (const entry of entries) {
      if (entry.internal || entry.family !== 'IPv4') continue
      const addr = entry.address.trim()
      if (addr === '' || seen.has(addr) || isVirtualOrLinkLocalV4(addr)) continue
      const ipInt = parseIpv4ToUint32(addr)
      if (ipInt < 0) continue
      const rawMask = typeof entry.netmask === 'string' ? entry.netmask.trim() : ''
      const maskInt = parseIpv4ToUint32(rawMask)
      seen.add(addr)
      out.push({
        address: addr,
        netmask: rawMask,
        ipInt,
        maskInt: maskInt >= 0 ? maskInt : 0,
      })
    }
  }
  return out
}

function extractHostBare(host: string | undefined): string {
  if (typeof host !== 'string' || host.trim().length === 0) return ''
  const trimmed = host.trim()
  const bracketed = trimmed.startsWith('[')
    ? trimmed.slice(1, trimmed.indexOf(']') >= 0 ? trimmed.indexOf(']') : undefined)
    : ''
  const bare = bracketed !== '' ? bracketed : (trimmed.split(':')[0] ?? '')
  return (bare.split('%')[0] ?? '').trim().toLowerCase()
}

function normalizeRemoteIp(raw: string | undefined): string {
  if (typeof raw !== 'string') return ''
  let clean = raw.trim()
  if (clean.toLowerCase().startsWith('::ffff:')) {
    clean = clean.slice(7)
  }
  const zoneIdx = clean.indexOf('%')
  if (zoneIdx >= 0) {
    clean = clean.slice(0, zoneIdx)
  }
  return clean.toLowerCase()
}

function hasNonEmptyHeader(val: string | string[] | undefined): boolean {
  if (typeof val === 'string') return val.trim().length > 0
  if (Array.isArray(val)) return val.some((item) => item.trim().length > 0)
  return false
}

function hasReverseProxyHeaders(headers: Record<string, string | string[] | undefined>): boolean {
  return (
    hasNonEmptyHeader(headers['cf-connecting-ip'])
    || hasNonEmptyHeader(headers['x-forwarded-for'])
    || hasNonEmptyHeader(headers['x-forwarded-host'])
  )
}

export interface LocalRequestLike {
  headers: Record<string, string | string[] | undefined>
  socket?: { remoteAddress?: string | undefined } | null
}

/**
 * 判断请求是否经由本机或局域网 Host 头到达。
 * Cloudflare 等隧道从 127.0.0.1 转发，因此依据 Host 头而非 socket 对端区分内外网。
 */
export function isLocalHostHeader(host: string | undefined): boolean {
  if (typeof host !== 'string' || host.length === 0) return true
  const bare = extractHostBare(host)
  if (bare === '' || bare === 'localhost' || bare === '127.0.0.1' || bare === '::1' || bare === '::' || bare === '0.0.0.0') {
    return true
  }
  if (bare.includes(':')) {
    if (bare.startsWith('::ffff:')) {
      const mappedInt = parseIpv4ToUint32(bare.slice(7))
      if (mappedInt < 0) return false
      return isPrivateOrCgnatIpv4((mappedInt >>> 24) & 0xff, (mappedInt >>> 16) & 0xff)
    }
    return /^f[cd]/i.test(bare) || /^fe[89ab]/i.test(bare)
  }
  const ipInt = parseIpv4ToUint32(bare)
  if (ipInt < 0) return false
  const a = (ipInt >>> 24) & 0xff
  const b = (ipInt >>> 16) & 0xff
  return isPrivateOrCgnatIpv4(a, b)
}

/**
 * 综合反代转发头、Host 头、本机真实网卡子网与对端 IP 判断请求是否来自局域网直连：
 * - 携带 Cloudflare/Nginx 反代转发头（cf-connecting-ip / x-forwarded-for / x-forwarded-host）一律判定为公网请求；
 * - 标准私网 / 回环 / CGNAT（10/8、127/8、172.16..31/12、192.168/16、100.64..127/10、169.254/16）直接放行；
 * - 若 Host 命中本机实际绑定的非标内网 IPv4（如 172.168.1.70 或企业自定义内网段），且对端 IP
 *   落在同子网（至少 /8 掩码）/ 私网 / 回环或同 172.168/16 跨 VLAN 内网内，则判定为局域网直连；
 * - 云服务器公网 IPv4 收到公网客户端访问时仍判定为公网请求，严守 allowRemote=false 安全边界。
 */
export function isLocalRequest(
  req: LocalRequestLike,
  nicsOverride?: readonly LocalIpv4Interface[],
): boolean {
  if (hasReverseProxyHeaders(req.headers)) {
    return false
  }
  const hostHeader = typeof req.headers.host === 'string' ? req.headers.host : undefined
  if (isLocalHostHeader(hostHeader)) return true
  const bare = extractHostBare(hostHeader)
  const hostIp = parseIpv4ToUint32(bare)
  if (hostIp < 0) return false

  const nics = nicsOverride ?? localIpv4Interfaces()
  const matchedNic = nics.find((nic) => nic.ipInt === hostIp)
  if (matchedNic === undefined) return false

  const peer = normalizeRemoteIp(req.socket?.remoteAddress)
  if (peer === '') return false
  if (peer === '::1') return true
  if (peer.includes(':')) {
    return /^f[cd]/i.test(peer) || /^fe[89ab]/i.test(peer)
  }
  const peerIp = parseIpv4ToUint32(peer)
  if (peerIp < 0) return false
  const pa = (peerIp >>> 24) & 0xff
  const pb = (peerIp >>> 16) & 0xff
  if (isPrivateOrCgnatIpv4(pa, pb)) return true

  for (const nic of nics) {
    if (((nic.maskInt >>> 24) === 0xff) && (((peerIp & nic.maskInt) >>> 0) === ((nic.ipInt & nic.maskInt) >>> 0))) {
      return true
    }
  }

  const ha = (hostIp >>> 24) & 0xff
  const hb = (hostIp >>> 16) & 0xff
  if (ha === 172 && hb === 168 && pa === 172 && pb === 168) {
    return true
  }
  return false
}

/**
 * 对局域网候选地址或完整 http(s) URL 按手机可达性排序，越小越优先。
 * 同时识别裸 IP、host:port 以及 http:// / https:// 域名或地址。
 */
export function lanRank(input: string): number {
  const raw = input.trim()
  let host = raw
  let scheme = ''
  if (/^https?:\/\//i.test(raw)) {
    try {
      const parsed = new URL(raw)
      scheme = parsed.protocol.toLowerCase()
      host = parsed.hostname
    } catch {
      return 8
    }
  } else if (raw.startsWith('[')) {
    const close = raw.indexOf(']')
    host = close > 1 ? raw.slice(1, close) : raw
  } else {
    const colons = (raw.match(/:/g) ?? []).length
    if (colons === 1) host = raw.split(':')[0] ?? raw
  }
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.slice(1, -1)
  }
  if (host.includes(':')) return 9
  if (host.startsWith('192.168.')) return host.startsWith('192.168.56.') ? 6 : 0
  if (host.startsWith('10.')) return host.startsWith('10.0.2.') ? 7 : 1
  if (host.startsWith('172.')) {
    const second = Number.parseInt(host.split('.')[1] ?? '', 10)
    return second >= 16 && second <= 31 ? 5 : 2
  }
  if (host.startsWith('100.')) {
    const second = Number.parseInt(host.split('.')[1] ?? '', 10)
    if (second >= 64 && second <= 127) return 4
  }
  if (/^\d+\.\d+\.\d+\.\d+$/.test(host)) return 3
  return scheme === 'https:' ? 2 : 3
}

/**
 * 校验公网访问地址：允许空字符串（表示清空）；非空时必须为合法的 http:// 或 https:// URL。
 */
export function validatePublicUrl(raw: string): { ok: true; url: string } | { ok: false; error: string } {
  const trimmed = raw.trim()
  if (trimmed === '') return { ok: true, url: '' }
  if (/\s/.test(trimmed)) {
    return { ok: false, error: '公网地址不能包含空格' }
  }
  if (!/^https?:\/\//i.test(trimmed)) {
    return { ok: false, error: '公网地址必须以 http:// 或 https:// 开头' }
  }
  try {
    const parsed = new URL(trimmed)
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
      return { ok: false, error: '公网地址协议仅支持 http:// 或 https://' }
    }
    if (!parsed.hostname || parsed.hostname.length === 0) {
      return { ok: false, error: '公网地址缺少有效的主机名或域名' }
    }
    const cleanPath = parsed.pathname === '/' ? '' : parsed.pathname.replace(/\/+$/, '')
    return { ok: true, url: `${parsed.origin}${cleanPath}` }
  } catch {
    return { ok: false, error: '公网地址格式不合法，请填写完整的 http:// 或 https:// 地址' }
  }
}

/**
 * 校验并归一化允许预览的本机开发端口列表（支持数组或逗号分隔字符串，范围 1..65535）。
 */
export function parsePreviewPorts(raw: unknown): { ok: true; ports: number[] } | { ok: false; error: string } {
  const tokens: unknown[] = Array.isArray(raw)
    ? raw
    : typeof raw === 'string'
      ? raw.split(/[,，\s]+/).filter((s) => s.length > 0)
      : []
  if (!Array.isArray(raw) && typeof raw !== 'string') {
    return { ok: false, error: 'previewPorts 必须是端口数组或逗号分隔的端口字符串' }
  }
  const seen = new Set<number>()
  const ports: number[] = []
  for (const item of tokens) {
    const str = String(item).trim()
    if (str === '') continue
    if (!/^\d+$/.test(str)) {
      return { ok: false, error: `端口号「${str}」不合法，请填写 1 到 65535 之间的整数` }
    }
    const n = Number.parseInt(str, 10)
    if (!Number.isInteger(n) || n < 1 || n > 65535) {
      return { ok: false, error: `端口号 ${String(n)} 超出范围（允许 1..65535）` }
    }
    if (!seen.has(n)) {
      seen.add(n)
      ports.push(n)
    }
    if (ports.length > 64) {
      return { ok: false, error: '最多允许配置 64 个预览端口' }
    }
  }
  return { ok: true, ports }
}

/** 常量时间字符串比较，防时序侧信道。 */
export function tokenMatches(given: string, expected: string): boolean {
  if (given.length === 0 || expected.length === 0) return false
  const a = Buffer.from(given, 'utf8')
  const b = Buffer.from(expected, 'utf8')
  if (a.length !== b.length) return false
  return timingSafeEqual(a, b)
}

/** 从 Authorization: Bearer 头或查询参数 ?t= 提取访问令牌。 */
export function presentedToken(req: IncomingMessage, url: URL): string {
  const header = req.headers.authorization
  if (typeof header === 'string' && header.toLowerCase().startsWith('bearer ')) {
    return header.slice(7).trim()
  }
  const query = url.searchParams.get('t')
  return query === null ? '' : query.trim()
}

/** 读取并解析有界 JSON 对象请求体；超限抛出 status=413 的 HttpError。 */
export async function readJson(req: IncomingMessage, limit: number = DEFAULT_BODY_BYTES): Promise<Record<string, unknown>> {
  const chunks: Buffer[] = []
  let size = 0
  for await (const chunk of req) {
    const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk as string)
    size += buf.length
    if (size > limit) {
      req.resume()
      throw new HttpError(413, `body too large (limit ${String(limit)} bytes)`)
    }
    chunks.push(buf)
  }
  if (size === 0) return {}
  const text = Buffer.concat(chunks).toString('utf8')
  let parsed: unknown
  try {
    parsed = JSON.parse(text)
  } catch {
    throw new HttpError(400, 'body must be valid JSON')
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new HttpError(400, 'body must be a JSON object')
  }
  return parsed as Record<string, unknown>
}

/** 发送 JSON 或纯文本响应（若响应头已发送则安全忽略）。 */
export const send = (res: ServerResponse, status: number, body: unknown): void => {
  if (res.headersSent) return
  const text = typeof body === 'string' ? body : JSON.stringify(body)
  const headers: Record<string, string> = {
    'content-type': typeof body === 'string' ? 'text/plain; charset=utf-8' : 'application/json; charset=utf-8',
    'content-length': String(Buffer.byteLength(text)),
    'access-control-allow-origin': '*',
    'access-control-allow-headers': 'authorization,content-type,idempotency-key',
    'access-control-allow-methods': 'GET,HEAD,POST,PATCH,OPTIONS',
    'cache-control': 'no-store',
  }
  if (status === 413) {
    headers.connection = 'close'
  }
  res.writeHead(status, headers)
  res.end(text)
}
