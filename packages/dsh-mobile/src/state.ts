/**
 * 插件持久化状态、路径解析、原子落盘、日志轮转与配对码防爆破管理。
 */
import { createHash, randomBytes, randomInt, randomUUID } from 'node:crypto'
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs'
import { appendFile, mkdir, rename, stat, unlink } from 'node:fs/promises'
import { homedir, hostname } from 'node:os'
import { dirname, join } from 'node:path'
import { decodeBase64Flexible, generateX25519Keypair, x25519PublicFromPrivate } from './crypto/noise.ts'
import { isValidCustomBackendId, type CustomAcpBackendSpec } from './backends/types.ts'
import { hostPort, isLocalHostHeader, lanAddresses, lanRank, tokenMatches } from './http-util.ts'

export const VERSION = '3.6.0'
export const DEFAULT_PORT = 8901
export const PAIR_TTL_MS = 15 * 60 * 1000
export const PAIR_FAIL_LIMIT = 8
export const PAIR_LOCK_MS = 5 * 60 * 1000
export const PHONE_ONLINE_MS = 10 * 60 * 1000
export const PRESENCE_TTL_MS = 15 * 1000
export const REMOTE_PAIR_TTL_MS = 3 * 60 * 1000
const REMOTE_PAIR_MAX_PENDING = 16
const REMOTE_PAIR_PEER_LIMIT = 5
const REMOTE_PAIR_WINDOW_MS = 5 * 60 * 1000
const PAIR_FAIL_MAP_CAP = 256
const PAIR_FAIL_EXPIRE_MS = 10 * 60 * 1000
const MAX_LOG_BYTES = 5 * 1024 * 1024

export type AnswerMode = 'phone' | 'desktop'

/** 配对开关与公网入口配置。 */
export interface PairPrefs {
  allowLan: boolean
  allowRemote: boolean
  publicUrl: string
  /** 未自建外网地址时是否自动启用官方免费纯文本云通道（默认 true）。 */
  cloudRelayEnabled: boolean
}

/** 已配对且建立过端到端加密身份的设备记录。 */
export interface PairedDeviceRecord {
  deviceId: string
  pubKey: string
  name: string
  createdAt: number
  lastSeenAt: number
  revoked?: boolean
}

/** 手机端推送注册记录（仅保存经授权配对手机的 Push Token 与偏好）。 */
export interface PushRegistration {
  deviceId: string
  pushToken: string
  relayUrl: string
  relaySecret: string
  enabled: boolean
  bgOnly: boolean
  showTitle: boolean
  updatedAt: number
}

/** 外部引擎会话补充元数据（供无原生置顶/归档注解字段的引擎做跨重启持久化）。 */
export interface ExternalSessionMeta {
  title?: string
  pinned?: boolean
  archived?: boolean
  deleted?: boolean
  updatedAt?: number
}

/** 落盘在 `<dshHome>/dsh-mobile.json` 中的完整结构。 */
export interface MobileState {
  token: string
  hostId?: string
  cloudRelaySecret?: string
  e2eePriv?: string
  e2eePub?: string
  devices?: PairedDeviceRecord[]
  pushTargets?: PushRegistration[]
  pair?: Partial<PairPrefs>
  answerMode?: AnswerMode
  allowTerminal?: boolean
  allowRemoteDesktop?: boolean
  previewPorts?: number[]
  enabledBackends?: Record<string, boolean>
  customBackends?: CustomAcpBackendSpec[]
  bridgeApproval?: Record<string, boolean>
  externalSessionMeta?: Record<string, ExternalSessionMeta>
}

/** 当前有效的 6 位一次性配对码，自带累计错误次数。 */
export interface PairCode {
  code: string
  expiresAt: number
  fails: number
}

/** 统一解析 DSH 主目录，尊重 `DSH_HOME` 环境变量覆盖。 */
export function dshHome(): string {
  const override = process.env.DSH_HOME
  return override !== undefined && override.length > 0 ? override : join(homedir(), '.dsh')
}

export const statePath = (): string => join(dshHome(), 'dsh-mobile.json')

/**
 * 原子写入文件：先写入带 pid 与随机后缀的同目录临时文件，再 rename 覆盖目标。
 */
export function atomicWriteSync(file: string, content: string, mode?: number): void {
  const temp = `${file}.${String(process.pid)}.${randomBytes(4).toString('hex')}.tmp`
  try {
    mkdirSync(dirname(file), { recursive: true })
    if (mode !== undefined) {
      writeFileSync(temp, content, { encoding: 'utf8', mode })
    } else {
      writeFileSync(temp, content, 'utf8')
    }
    renameSync(temp, file)
    if (mode !== undefined) {
      try {
        chmodSync(file, mode)
      } catch {
        // Windows 下 chmod 仅作最佳努力。
      }
    }
  } catch (error) {
    try {
      unlinkSync(temp)
    } catch {
      // 临时文件未创建或已被消费。
    }
    throw error
  }
}

interface StateCacheEntry {
  file: string
  mtimeMs: number
  size: number
  data: Partial<MobileState>
}

let stateCache: StateCacheEntry | null = null

/** 读取持久化状态（内存缓存 + mtime/size 校验，避免每次请求 readFileSync）。 */
export function readState(): Partial<MobileState> {
  const file = statePath()
  let mtimeMs = -1
  let size = -1
  try {
    const st = statSync(file)
    mtimeMs = st.mtimeMs
    size = st.size
  } catch {
    stateCache = { file, mtimeMs: -1, size: -1, data: {} }
    return {}
  }
  if (
    stateCache !== null
    && stateCache.file === file
    && stateCache.mtimeMs === mtimeMs
    && stateCache.size === size
  ) {
    return stateCache.data
  }
  try {
    const parsed: unknown = JSON.parse(readFileSync(file, 'utf8'))
    const data = parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)
      ? (parsed as Partial<MobileState>)
      : {}
    stateCache = { file, mtimeMs, size, data }
    return data
  } catch {
    return {}
  }
}

/** 合并补丁并原子写回 `dsh-mobile.json`（权限 0600），同步刷新内存缓存；永不覆盖丢失既有身份字段。 */
export function writeState(patch: Partial<MobileState>, onError?: (error: unknown) => void): boolean {
  const file = statePath()
  const existing = readState()
  const cleanPatch: Partial<MobileState> = {}
  for (const [k, v] of Object.entries(patch)) {
    if (v !== undefined) {
      ;(cleanPatch as Record<string, unknown>)[k] = v
    }
  }
  const next: Partial<MobileState> = { ...existing, ...cleanPatch }
  try {
    atomicWriteSync(file, `${JSON.stringify(next, null, 2)}\n`, 0o600)
    try {
      const st = statSync(file)
      stateCache = { file, mtimeMs: st.mtimeMs, size: st.size, data: next }
    } catch {
      stateCache = { file, mtimeMs: Date.now(), size: 0, data: next }
    }
    return true
  } catch (error) {
    onError?.(error)
    return false
  }
}

/** 当前配对偏好（默认开启局域网、公网与免费云通道开关，兼容已有升级用户）。 */
export function pairPrefs(): PairPrefs {
  const raw = readState().pair
  const envPublic = process.env.DSH_MOBILE_PUBLIC_URL
  const envCloudRelay = process.env.DSH_MOBILE_CLOUD_RELAY_ENABLED
  const cloudRelayDefault = envCloudRelay === '0' || envCloudRelay === 'false' ? false : true
  return {
    allowLan: raw?.allowLan !== false,
    allowRemote: raw?.allowRemote !== false,
    publicUrl:
      typeof raw?.publicUrl === 'string'
        ? raw.publicUrl
        : typeof envPublic === 'string'
          ? envPublic
          : '',
    cloudRelayEnabled:
      typeof raw?.cloudRelayEnabled === 'boolean'
        ? raw.cloudRelayEnabled
        : cloudRelayDefault,
  }
}

/** 当前提问回答模式（默认 `phone`）。 */
export function answerMode(): AnswerMode {
  return readState().answerMode === 'desktop' ? 'desktop' : 'phone'
}

/** 是否允许手机使用远程交互终端（默认 `true`）。 */
export function allowTerminal(): boolean {
  return readState().allowTerminal !== false
}

/** 是否允许手机查看与操控电脑远程桌面（默认 `false`，需电脑端显式开启）。 */
export function allowRemoteDesktop(): boolean {
  return readState().allowRemoteDesktop === true
}

/** 允许手机预览的本机 127.0.0.1 端口白名单（默认 `[]`）。 */
export function previewPorts(): number[] {
  const raw = readState().previewPorts
  if (!Array.isArray(raw)) return []
  const out: number[] = []
  const seen = new Set<number>()
  for (const item of raw) {
    const n = Number(item)
    if (Number.isInteger(n) && n >= 1 && n <= 65535 && !seen.has(n)) {
      seen.add(n)
      out.push(n)
    }
  }
  return out
}

/** 读取已启用的外部 Agent 后端开关（默认全部关闭，保障本机权限边界）。 */
export function enabledBackends(): Record<string, boolean> {
  const raw = readState().enabledBackends
  if (!raw || typeof raw !== 'object') return {}
  const out: Record<string, boolean> = {}
  for (const [k, v] of Object.entries(raw)) {
    if (v === true) out[k] = true
  }
  return out
}

/** 持久化某个外部 Agent 后端的开关状态。 */
export function setBackendEnabled(id: string, enabled: boolean): void {
  const next = enabledBackends()
  if (enabled) {
    next[id] = true
  } else {
    delete next[id]
  }
  writeState({ enabledBackends: next })
}

/** 读取用户自定义的 ACP 引擎列表。 */
export function customBackends(): CustomAcpBackendSpec[] {
  const raw = readState().customBackends
  if (!Array.isArray(raw)) return []
  const out: CustomAcpBackendSpec[] = []
  const seen = new Set<string>()
  for (const item of raw as unknown[]) {
    if (!item || typeof item !== 'object') continue
    const o = item as Record<string, unknown>
    const id = typeof o.id === 'string' ? o.id.trim().toLowerCase() : ''
    const label = typeof o.label === 'string' ? o.label.trim() : ''
    const command = typeof o.command === 'string' ? o.command.trim() : ''
    if (!id || !label || !command || seen.has(id) || !isValidCustomBackendId(id)) continue
    seen.add(id)
    const args = Array.isArray(o.args)
      ? o.args.map((a) => (typeof a === 'string' ? a.trim() : '')).filter((a) => a.length > 0).slice(0, 24)
      : []
    out.push({
      id,
      label,
      command,
      args,
      autoApprove: o.autoApprove === true,
      templateId: typeof o.templateId === 'string' ? o.templateId : undefined,
      createdAt: typeof o.createdAt === 'number' && Number.isFinite(o.createdAt) ? o.createdAt : Date.now(),
    })
  }
  return out
}

/** 新增或覆盖一条自定义 ACP 引擎配置。 */
export function upsertCustomBackendState(spec: CustomAcpBackendSpec): CustomAcpBackendSpec[] {
  const list = customBackends().filter((x) => x.id !== spec.id)
  list.push(spec)
  writeState({ customBackends: list })
  return list
}

/** 删除一条自定义 ACP 引擎配置。 */
export function removeCustomBackendState(id: string): CustomAcpBackendSpec[] {
  const cleanId = id.trim().toLowerCase()
  const list = customBackends().filter((x) => x.id !== cleanId)
  writeState({ customBackends: list })
  return list
}

/** 各引擎配套桥接插件的手机远程工具审批开关（默认关闭，不阻断桌面端正常操作）。 */
export function bridgeApprovalMap(): Record<string, boolean> {
  const raw = readState().bridgeApproval
  if (!raw || typeof raw !== 'object') return {}
  const out: Record<string, boolean> = {}
  for (const [k, v] of Object.entries(raw)) {
    if (v === true) out[k] = true
  }
  return out
}

export function setBridgeApproval(backendId: string, enabled: boolean): void {
  const next = bridgeApprovalMap()
  if (enabled) {
    next[backendId] = true
  } else {
    delete next[backendId]
  }
  writeState({ bridgeApproval: next })
}

const MAX_EXTERNAL_SESSION_META = 600

export function externalSessionMetaMap(): Record<string, ExternalSessionMeta> {
  const raw = readState().externalSessionMeta
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return {}
  const out: Record<string, ExternalSessionMeta> = {}
  for (const [k, v] of Object.entries(raw)) {
    if (!v || typeof v !== 'object' || Array.isArray(v)) continue
    const o = v as Record<string, unknown>
    out[k] = {
      title: typeof o.title === 'string' && o.title.trim() !== '' ? o.title.trim() : undefined,
      pinned: typeof o.pinned === 'boolean' ? o.pinned : undefined,
      archived: typeof o.archived === 'boolean' ? o.archived : undefined,
      deleted: typeof o.deleted === 'boolean' ? o.deleted : undefined,
      updatedAt: typeof o.updatedAt === 'number' && Number.isFinite(o.updatedAt) ? o.updatedAt : undefined,
    }
  }
  return out
}

export function getExternalSessionMeta(backendId: string, rawId: string): ExternalSessionMeta {
  const map = externalSessionMetaMap()
  return map[`${backendId}:${rawId}`] ?? {}
}

export function patchExternalSessionMeta(
  backendId: string,
  rawId: string,
  patch: Partial<ExternalSessionMeta>,
): ExternalSessionMeta {
  const key = `${backendId}:${rawId}`
  const map = externalSessionMetaMap()
  const prev = map[key] ?? {}
  const next: ExternalSessionMeta = {
    ...prev,
    ...patch,
    updatedAt: Date.now(),
  }
  if (next.title !== undefined && next.title.trim() === '') delete next.title
  if (next.pinned === false) delete next.pinned
  if (next.archived === false) delete next.archived
  if (next.deleted === false) delete next.deleted

  if (!next.title && !next.pinned && !next.archived && !next.deleted) {
    delete map[key]
  } else {
    map[key] = next
  }

  const keys = Object.keys(map)
  if (keys.length > MAX_EXTERNAL_SESSION_META) {
    const removable = keys
      .filter((k) => !map[k]?.pinned && !map[k]?.archived)
      .sort((a, b) => (map[a]?.updatedAt ?? 0) - (map[b]?.updatedAt ?? 0))
    while (Object.keys(map).length > MAX_EXTERNAL_SESSION_META && removable.length > 0) {
      const victim = removable.shift()
      if (victim) delete map[victim]
    }
  }

  writeState({ externalSessionMeta: map })
  return next
}

export function clearExternalSessionMeta(backendId: string, rawId: string): void {
  const key = `${backendId}:${rawId}`
  const map = externalSessionMetaMap()
  if (key in map) {
    delete map[key]
    writeState({ externalSessionMeta: map })
  }
}

/** 本机 Bridge 独立密钥文件路径（权限 0600，仅 127.0.0.1 Hook 脚本可读，与手机配对令牌完全隔离）。 */
export const bridgeSecretPath = (): string => join(dshHome(), 'bridge-secret.key')

let cachedBridgeSecret = ''

/** 读取或首次生成本机 Bridge 独立密钥（绝不写入日志或对外暴露）。 */
export function resolveBridgeSecret(): string {
  if (cachedBridgeSecret.length >= 24) return cachedBridgeSecret
  const file = bridgeSecretPath()
  try {
    if (existsSync(file)) {
      const existing = readFileSync(file, 'utf8').trim()
      if (existing.length >= 24) {
        cachedBridgeSecret = existing
        return cachedBridgeSecret
      }
    }
  } catch {
    // regenerate below
  }
  const secret = randomBytes(32).toString('base64url')
  atomicWriteSync(file, `${secret}\n`, 0o600)
  cachedBridgeSecret = secret
  return secret
}

/** 读取或首次铸造 Bearer 令牌（绝不向日志打印明文）。 */
export function resolveToken(fromConfig: string | undefined): string {
  if (fromConfig !== undefined && fromConfig.length > 0) return fromConfig
  const env = process.env.DSH_MOBILE_TOKEN
  if (env !== undefined && env.length > 0) return env
  const existing = readState().token
  if (typeof existing === 'string' && existing.length >= 16) return existing
  const token = randomBytes(24).toString('base64url')
  writeState({ token })
  return token
}

/** 读取或首次生成持久 `hostId`（UUID v4，后续永久不变）。 */
export function resolveHostId(): string {
  const existing = readState().hostId
  if (typeof existing === 'string' && existing.trim().length > 0) {
    return existing.trim()
  }
  const hostId = randomUUID()
  writeState({ hostId })
  return hostId
}

/** 读取或首次生成本机连接官方免费云通道的 TOFU 鉴权密钥（绝不对外暴露）。 */
export function resolveCloudRelaySecret(): string {
  const existing = readState().cloudRelaySecret
  if (typeof existing === 'string' && existing.trim().length >= 24) {
    return existing.trim()
  }
  const secret = randomBytes(32).toString('base64url')
  writeState({ cloudRelaySecret: secret })
  return secret
}

/** 读取或首次生成 32 字节 X25519 静态密钥对（标准 Base64 落盘）。 */
export function resolveE2eeKeypair(): { priv: string; pub: string } {
  const state = readState()
  if (typeof state.e2eePriv === 'string' && state.e2eePriv.trim().length > 0) {
    try {
      const privBuf = decodeBase64Flexible(state.e2eePriv)
      if (privBuf.length === 32) {
        const priv = privBuf.toString('base64')
        const pub = x25519PublicFromPrivate(privBuf).toString('base64')
        if (state.e2eePriv !== priv || state.e2eePub !== pub) {
          writeState({ e2eePriv: priv, e2eePub: pub })
        }
        return { priv, pub }
      }
    } catch {
      // 密钥损坏则重新生成。
    }
  }
  const pair = generateX25519Keypair()
  const priv = pair.privateKey.toString('base64')
  const pub = pair.publicKey.toString('base64')
  writeState({ e2eePriv: priv, e2eePub: pub })
  return { priv, pub }
}

const MAX_PAIRED_DEVICES = 64

/** 读取已配对设备列表（按最近活跃时间倒序）。 */
export function pairedDevices(): PairedDeviceRecord[] {
  const raw = readState().devices
  if (!Array.isArray(raw)) return []
  const out: PairedDeviceRecord[] = []
  for (const item of raw) {
    if (item === null || typeof item !== 'object') continue
    const r = item as Partial<PairedDeviceRecord>
    const deviceId = typeof r.deviceId === 'string' ? r.deviceId.trim() : ''
    const pubKey = typeof r.pubKey === 'string' ? r.pubKey.trim() : ''
    if (deviceId === '' || pubKey === '') continue
    out.push({
      deviceId,
      pubKey,
      name: typeof r.name === 'string' && r.name.trim() !== '' ? r.name.trim() : '未命名设备',
      createdAt: typeof r.createdAt === 'number' && Number.isFinite(r.createdAt) ? r.createdAt : 0,
      lastSeenAt: typeof r.lastSeenAt === 'number' && Number.isFinite(r.lastSeenAt) ? r.lastSeenAt : 0,
      revoked: r.revoked === true,
    })
  }
  out.sort((a, b) => b.lastSeenAt - a.lastSeenAt)
  return out
}

/** 写入或更新已配对设备记录。 */
export function upsertPairedDevice(entry: PairedDeviceRecord): PairedDeviceRecord[] {
  const list = pairedDevices()
  const idx = list.findIndex((d) => d.deviceId === entry.deviceId)
  if (idx >= 0) {
    list[idx] = { ...list[idx], ...entry }
  } else {
    list.push({ ...entry })
  }
  list.sort((a, b) => b.lastSeenAt - a.lastSeenAt)
  const bounded = list.slice(0, MAX_PAIRED_DEVICES)
  writeState({ devices: bounded })
  return bounded
}

/** 撤销或恢复指定设备授权。 */
export function setDeviceRevoked(
  deviceId: string,
  revoked: boolean,
): { ok: true; devices: PairedDeviceRecord[] } | { ok: false } {
  const list = pairedDevices()
  const idx = list.findIndex((d) => d.deviceId === deviceId)
  if (idx < 0) return { ok: false }
  const current = list[idx] as PairedDeviceRecord
  list[idx] = { ...current, revoked }
  writeState({ devices: list })
  return { ok: true, devices: list }
}

const MAX_PUSH_TARGETS = 8
const PUSH_TARGET_TTL_MS = 30 * 24 * 60 * 60 * 1000

/** 读取已注册的手机推送目标列表（按更新时间倒序，自动按 deviceId / pushToken 去重并剔除超 30 天僵尸项）。 */
export function pushTargets(): PushRegistration[] {
  const raw = readState().pushTargets
  if (!Array.isArray(raw)) return []
  const now = Date.now()
  const parsed: PushRegistration[] = []
  for (const item of raw) {
    if (!item || typeof item !== 'object') continue
    const r = item as Partial<PushRegistration>
    const pushToken = typeof r.pushToken === 'string' ? r.pushToken.trim() : ''
    if (pushToken.length < 16) continue
    const updatedAt = Number(r.updatedAt) || 0
    if (updatedAt > 0 && now - updatedAt > PUSH_TARGET_TTL_MS) continue
    parsed.push({
      deviceId: typeof r.deviceId === 'string' && r.deviceId.trim() !== '' ? r.deviceId.trim() : pushToken.slice(0, 16),
      pushToken,
      relayUrl: typeof r.relayUrl === 'string' && r.relayUrl.trim() !== '' ? r.relayUrl.trim() : 'https://feedback.juo.de5.net',
      relaySecret: typeof r.relaySecret === 'string' ? r.relaySecret.trim() : '',
      enabled: r.enabled !== false,
      bgOnly: r.bgOnly !== false,
      showTitle: r.showTitle !== false,
      updatedAt,
    })
  }
  parsed.sort((a, b) => b.updatedAt - a.updatedAt)
  const out: PushRegistration[] = []
  const seenDev = new Set<string>()
  const seenTok = new Set<string>()
  for (const item of parsed) {
    if (seenDev.has(item.deviceId) || seenTok.has(item.pushToken)) continue
    seenDev.add(item.deviceId)
    seenTok.add(item.pushToken)
    out.push(item)
  }
  return out
}

/** 写入或更新手机 Push Token 与推送偏好（按 deviceId 与 pushToken 双重去重，清理超 30 天过期项，上限 8 条）。 */
export function upsertPushTarget(reg: PushRegistration): PushRegistration[] {
  const now = Date.now()
  const current = pushTargets()
  const matched = current.find((t) => t.deviceId === reg.deviceId || t.pushToken === reg.pushToken)
  const keptSecret = reg.relaySecret.trim() !== '' ? reg.relaySecret.trim() : (matched?.relaySecret ?? '')
  const list = current.filter(
    (t) =>
      t.deviceId !== reg.deviceId
      && t.pushToken !== reg.pushToken
      && !(t.updatedAt > 0 && now - t.updatedAt > PUSH_TARGET_TTL_MS),
  )
  list.unshift({ ...reg, relaySecret: keptSecret, updatedAt: now })
  const bounded = list.slice(0, MAX_PUSH_TARGETS)
  writeState({ pushTargets: bounded })
  return bounded
}

/** 按 deviceId 或 pushToken 移除失效的手机推送目标。 */
export function removePushTarget(deviceIdOrToken: string): PushRegistration[] {
  const clean = deviceIdOrToken.trim()
  if (clean === '') return pushTargets()
  const next = pushTargets().filter((t) => t.deviceId !== clean && t.pushToken !== clean)
  writeState({ pushTargets: next })
  return next
}

/** 生成 6 位密码学随机数字码。 */
export function freshPairCode(): string {
  return String(randomInt(0, 1_000_000)).padStart(6, '0')
}

/** 生成二维码承载的 `dshmobile://pair?...` 深链，公网域名隧道优先排在首个备选。 */
export function pairPayload(base: string, code: string, alts: readonly string[] = []): string {
  const list = alts.filter((one) => one.length > 0 && one !== base)
  const tunnel = list.find((one) => {
    if (/^https:\/\//i.test(one)) return true
    if (/^http:\/\//i.test(one)) {
      try {
        const parsed = new URL(one)
        const host = parsed.hostname
        const isIp = /^\d+\.\d+\.\d+\.\d+$/.test(host) || host.includes(':')
        return !isIp && !isLocalHostHeader(parsed.host)
      } catch {
        return false
      }
    }
    return false
  }) ?? ''
  const rest = list.filter((one) => one !== tunnel)
  const kept = rest.slice(0, tunnel !== '' ? 3 : 4)
  const ordered = tunnel !== '' ? [tunnel, ...kept] : kept
  const extra = ordered.map((one) => `&a=${encodeURIComponent(one)}`).join('')
  return `dshmobile://pair?b=${encodeURIComponent(base)}&c=${encodeURIComponent(code)}${extra}`
}

/** 计算本机局域网可拨号的基础 URL 列表（IPv4 按可达性排前，IPv6 兜底）。 */
export function lanBases(port: number): string[] {
  const all = lanAddresses()
  const v6 = all.filter((address) => address.includes(':') && !/^f[cd]/i.test(address))
  const v4 = all.filter((address) => !address.includes(':')).sort((left, right) => lanRank(left) - lanRank(right))
  return [...v4, ...v6].map((address) => `http://${hostPort(address, port)}`)
}

/** 追加诊断日志；超过 5 MiB 自动轮转为 `.1`。 */
export async function record(file: string, line: string): Promise<void> {
  if (file.length === 0) return
  try {
    await mkdir(dirname(file), { recursive: true })
    try {
      const st = await stat(file)
      if (st.size >= MAX_LOG_BYTES) {
        const backup = `${file}.1`
        await unlink(backup).catch(() => undefined)
        await rename(file, backup).catch(() => undefined)
      }
    } catch {
      // 日志文件尚未创建。
    }
    await appendFile(file, `${new Date().toISOString()} pid=${String(process.pid)} ${line}\n`, 'utf8')
  } catch {
    // 诊断日志异常绝不影响主请求。
  }
}

export interface PairFailEntry {
  n: number
  until: number
  updatedAt: number
}

export type RemotePairStatus = 'pending' | 'approved' | 'rejected'

export interface RemotePairRequestSummary {
  id: string
  verifyCode: string
  deviceName: string
  source: 'lan' | 'remote'
  createdAt: number
  expiresAt: number
}

export interface RemotePairRequestRecord extends RemotePairRequestSummary {
  secret: string
  peer: string
  status: RemotePairStatus
  claimed: boolean
}

export interface RemoteInviteResult {
  ok: boolean
  payload: string
  code: string
  expiresAt: number
  base: string
  alts: string[]
  host: string
  allowRemote: boolean
  publicUrl: string
}

/**
 * 配对状态与防爆破控制器：
 * 1) `pairFails` 有界（上限 256 + 10 分钟过期清理）；
 * 2) 每个 6 位配对码自身记录 `fails`，累计错满 8 次立即作废并自动旋转新码；
 * 3) 远程隧道经 127.0.0.1 转发时优先按转发头识别来源，避免把本机回环整体锁死；
 * 4) 远程配对审批队列（`remoteRequests`）有界限流，4 位核对码人工确认后单次领取令牌。
 */
export class PairingRuntime {
  private pairCode: PairCode | null = null
  private readonly pairFails = new Map<string, PairFailEntry>()
  private readonly remoteRequests = new Map<string, RemotePairRequestRecord>()
  private readonly remotePeerTimes = new Map<string, number[]>()
  phoneSeenAt = 0

  private readonly port: number
  private readonly logFile: string
  private readonly resolveEffectivePublicUrl: () => string
  private readonly getCloudRelaySnapshot: () => Record<string, unknown> | null

  constructor(
    port: number,
    logFile: string,
    opts?: {
      effectivePublicUrl?: () => string
      cloudRelaySnapshot?: () => Record<string, unknown> | null
    },
  ) {
    this.port = port
    this.logFile = logFile
    this.resolveEffectivePublicUrl = opts?.effectivePublicUrl ?? (() => {
      const p = pairPrefs()
      return p.allowRemote ? p.publicUrl.trim() : ''
    })
    this.getCloudRelaySnapshot = opts?.cloudRelaySnapshot ?? (() => null)
  }

  private pruneFails(now: number): void {
    for (const [peer, item] of this.pairFails) {
      if (now - item.updatedAt > PAIR_FAIL_EXPIRE_MS && item.until <= now) {
        this.pairFails.delete(peer)
      }
    }
    while (this.pairFails.size > PAIR_FAIL_MAP_CAP) {
      const oldest = this.pairFails.keys().next().value
      if (oldest === undefined) break
      this.pairFails.delete(oldest)
    }
  }

  /** 解析限流键：若经本机回环代理外网隧道请求，结合转发客户端 IP 区分来源。 */
  peerKey(remoteAddress: string | undefined, local: boolean, headers: Record<string, string | string[] | undefined>): string {
    const rawPeer = remoteAddress ?? '?'
    const isLoopback = rawPeer === '127.0.0.1' || rawPeer === '::1' || rawPeer === '::ffff:127.0.0.1'
    if (!local && isLoopback) {
      const cf = headers['cf-connecting-ip']
      if (typeof cf === 'string' && cf.trim().length > 0) return `cf:${cf.trim()}`
      const xff = headers['x-forwarded-for']
      if (typeof xff === 'string' && xff.trim().length > 0) {
        const first = xff.split(',')[0]?.trim() ?? ''
        if (first.length > 0) return `xff:${first}`
      }
      return `tunnel:${String(headers.host ?? 'remote')}`
    }
    return rawPeer
  }

  /** 获取当前有效配对码（过期则自动换新）。 */
  ensurePair(): PairCode {
    if (this.pairCode === null || this.pairCode.expiresAt <= Date.now()) {
      this.pairCode = { code: freshPairCode(), expiresAt: Date.now() + PAIR_TTL_MS, fails: 0 }
      void record(this.logFile, `pair code minted ttl=${String(PAIR_TTL_MS)}`)
    }
    return this.pairCode
  }

  /** 立即作废旧码并铸造新 6 位配对码。 */
  rotatePair(clearPeerLocks = false): PairCode {
    this.pairCode = { code: freshPairCode(), expiresAt: Date.now() + PAIR_TTL_MS, fails: 0 }
    if (clearPeerLocks) this.pairFails.clear()
    void record(this.logFile, 'pair code rotated')
    return this.pairCode
  }

  /** 检查该 peer 是否处于冷却锁定期。 */
  lockedUntil(peer: string, now = Date.now()): number {
    this.pruneFails(now)
    const gate = this.pairFails.get(peer)
    return gate !== undefined && gate.until > now ? gate.until : 0
  }

  /** 在读取请求体前预占一次尝试计数，防止并发猜码共享同一次计数。 */
  reserveAttempt(peer: string, now = Date.now()): PairFailEntry {
    this.pruneFails(now)
    const gate = this.pairFails.get(peer)
    const expired = gate !== undefined && gate.until !== 0 && gate.until <= now
    const attempt: PairFailEntry = gate === undefined || expired
      ? { n: 1, until: 0, updatedAt: now }
      : { n: gate.n + 1, until: 0, updatedAt: now }
    this.pairFails.delete(peer)
    this.pairFails.set(peer, attempt)
    this.pruneFails(now)
    return attempt
  }

  /**
   * 核验配对码：
   * - 成功：旋转新码并清除该 peer 失败记录；
   * - 失败：累增 peer 失败次数与配对码自身 `fails`，满 8 次立即作废旧码并旋转新码。
   */
  verifyClaim(
    peer: string,
    attempt: PairFailEntry,
    given: string,
    isLoopbackTunnel: boolean,
  ): { ok: true } | { ok: false; left: number; rotated: boolean } {
    const pending = this.ensurePair()
    if (given.length === 6 && tokenMatches(given, pending.code)) {
      this.rotatePair(false)
      this.pairFails.delete(peer)
      this.phoneSeenAt = Date.now()
      return { ok: true }
    }

    pending.fails += 1
    let rotated = false
    if (pending.fails >= PAIR_FAIL_LIMIT) {
      this.rotatePair(false)
      rotated = true
      void record(this.logFile, `pair code burned after ${String(PAIR_FAIL_LIMIT)} wrong claims; rotated`)
    }

    // 若为无独立转发 IP 的回环隧道桶，依赖每码 8 次即焚旋转防爆破，不锁死整个隧道入口。
    const lockPeer = !isLoopbackTunnel && attempt.n >= PAIR_FAIL_LIMIT
    const next: PairFailEntry = {
      n: attempt.n,
      until: lockPeer ? Date.now() + PAIR_LOCK_MS : 0,
      updatedAt: Date.now(),
    }
    this.pairFails.set(peer, next)
    const codeLeft = Math.max(0, PAIR_FAIL_LIMIT - pending.fails)
    const peerLeft = Math.max(0, PAIR_FAIL_LIMIT - next.n)
    return { ok: false, left: rotated ? 0 : Math.min(codeLeft, peerLeft), rotated }
  }

  private pruneRemoteRequests(now = Date.now()): void {
    for (const [id, rec] of this.remoteRequests) {
      if (rec.expiresAt <= now || rec.claimed) {
        this.remoteRequests.delete(id)
      }
    }
    while (this.remoteRequests.size > REMOTE_PAIR_MAX_PENDING) {
      const oldest = this.remoteRequests.keys().next().value
      if (oldest === undefined) break
      this.remoteRequests.delete(oldest)
    }
    for (const [peer, times] of this.remotePeerTimes) {
      const kept = times.filter((t) => now - t < REMOTE_PAIR_WINDOW_MS)
      if (kept.length === 0) this.remotePeerTimes.delete(peer)
      else this.remotePeerTimes.set(peer, kept)
    }
  }

  /** 新设备发起远程配对申请：按 peer 限流，生成 4 位人工核对码与单次轮询秘钥。 */
  createRemoteRequest(
    peer: string,
    rawDeviceName: string,
    local: boolean,
  ): { ok: true; request: RemotePairRequestRecord } | { ok: false; retryAfterSec: number } {
    const now = Date.now()
    this.pruneRemoteRequests(now)
    const times = this.remotePeerTimes.get(peer) ?? []
    if (times.length >= REMOTE_PAIR_PEER_LIMIT) {
      const oldest = times[0] ?? now
      const retryAfterSec = Math.max(5, Math.ceil((REMOTE_PAIR_WINDOW_MS - (now - oldest)) / 1000))
      return { ok: false, retryAfterSec }
    }
    times.push(now)
    this.remotePeerTimes.set(peer, times)

    const cleanName = rawDeviceName.replace(/[\r\n\t]+/g, ' ').trim().slice(0, 48)
    const rec: RemotePairRequestRecord = {
      id: randomBytes(12).toString('hex'),
      secret: randomBytes(16).toString('hex'),
      verifyCode: String(randomInt(0, 10000)).padStart(4, '0'),
      deviceName: cleanName.length > 0 ? cleanName : '鸿蒙设备',
      source: local ? 'lan' : 'remote',
      peer,
      status: 'pending',
      createdAt: now,
      expiresAt: now + REMOTE_PAIR_TTL_MS,
      claimed: false,
    }
    this.remoteRequests.set(rec.id, rec)
    this.pruneRemoteRequests(now)
    void record(this.logFile, `remote pair request id=${rec.id.slice(0, 8)} source=${rec.source} dev=${rec.deviceName}`)
    return { ok: true, request: rec }
  }

  /** 列出全部待审批的远程配对申请（不含轮询 secret，按最新排序）。 */
  listPendingRemoteRequests(): RemotePairRequestSummary[] {
    this.pruneRemoteRequests()
    const list: RemotePairRequestSummary[] = []
    for (const rec of this.remoteRequests.values()) {
      if (rec.status === 'pending' && !rec.claimed) {
        list.push({
          id: rec.id,
          verifyCode: rec.verifyCode,
          deviceName: rec.deviceName,
          source: rec.source,
          createdAt: rec.createdAt,
          expiresAt: rec.expiresAt,
        })
      }
    }
    list.sort((a, b) => b.createdAt - a.createdAt)
    return list
  }

  /** 电脑端或已配对手机审批一条远程配对申请。 */
  decideRemoteRequest(
    id: string,
    approve: boolean,
  ): { ok: true; status: RemotePairStatus } | { ok: false; error: string } {
    const now = Date.now()
    this.pruneRemoteRequests(now)
    const rec = this.remoteRequests.get(id)
    if (rec === undefined || rec.claimed) {
      return { ok: false, error: '该配对申请已过期或已处理' }
    }
    if (rec.status !== 'pending') {
      return { ok: false, error: '该配对申请已处理完成' }
    }
    rec.status = approve ? 'approved' : 'rejected'
    rec.expiresAt = Math.max(rec.expiresAt, now + 60_000)
    void record(this.logFile, `remote pair ${rec.status} id=${rec.id.slice(0, 8)} dev=${rec.deviceName}`)
    return { ok: true, status: rec.status }
  }

  /** 新设备凭 requestId + secret 轮询审批状态；批准后仅允许单次领取。 */
  pollRemoteRequest(
    id: string,
    secret: string,
  ): { status: 'expired' } | { status: 'pending'; expiresAt: number } | { status: 'rejected' } | { status: 'approved' } {
    const now = Date.now()
    this.pruneRemoteRequests(now)
    const rec = this.remoteRequests.get(id)
    if (rec === undefined || rec.claimed || secret.length === 0 || !tokenMatches(secret, rec.secret)) {
      return { status: 'expired' }
    }
    if (rec.status === 'pending') {
      return { status: 'pending', expiresAt: rec.expiresAt }
    }
    if (rec.status === 'rejected') {
      rec.claimed = true
      this.remoteRequests.delete(id)
      return { status: 'rejected' }
    }
    rec.claimed = true
    this.remoteRequests.delete(id)
    this.phoneSeenAt = now
    void record(this.logFile, `remote pair claimed id=${id.slice(0, 8)} dev=${rec.deviceName}`)
    return { status: 'approved' }
  }

  /** 生成适合远程分发的一次性配对口令（若已开启公网访问则公网地址置首位，局域网列为备选）。 */
  buildRemoteInvitePayload(rotate = false): RemoteInviteResult {
    const prefs = pairPrefs()
    const pending = rotate ? this.rotatePair(false) : this.ensurePair()
    const lan = prefs.allowLan ? lanBases(this.port) : []
    const tunnelUrl = prefs.allowRemote ? this.resolveEffectivePublicUrl().trim() : ''
    const base = tunnelUrl.length > 0 ? tunnelUrl : (lan[0] ?? '')
    const alts = [...lan, tunnelUrl].filter((one) => one.length > 0 && one !== base)
    const payload = base.length > 0 ? pairPayload(base, pending.code, alts) : ''
    return {
      ok: payload.length > 0,
      payload,
      code: pending.code,
      expiresAt: pending.expiresAt,
      base,
      alts,
      host: hostname(),
      allowRemote: prefs.allowRemote,
      publicUrl: tunnelUrl,
    }
  }

  /** 构造桌面设置面板与 `/api/pair/state` 共享的状态快照（不含明文 token）。 */
  snapshot(): Record<string, unknown> {
    const prefs = pairPrefs()
    const pending = this.ensurePair()
    const lan = lanBases(this.port)
    const tunnelUrl = prefs.allowRemote ? this.resolveEffectivePublicUrl().trim() : ''
    const primary = prefs.allowLan && lan.length > 0 ? (lan[0] as string) : tunnelUrl
    const restLan = lan.slice(1).filter((one) => one !== primary)
    const v4rest = restLan.filter((one) => !one.includes('['))
    const v6rest = restLan.filter((one) => one.includes('['))
    const alts = [tunnelUrl, ...v4rest, ...v6rest].filter((one) => one.length > 0 && one !== primary)
    const remoteInvite = this.buildRemoteInvitePayload(false)
    const cloudRelay = this.getCloudRelaySnapshot()
    return {
      ok: true,
      host: hostname(),
      hostId: resolveHostId(),
      e2ee: true,
      e2eePub: resolveE2eeKeypair().pub,
      devices: pairedDevices(),
      pendingPairRequests: this.listPendingRemoteRequests(),
      remotePayload: remoteInvite.payload,
      version: VERSION,
      port: this.port,
      code: pending.code,
      expiresAt: pending.expiresAt,
      allowLan: prefs.allowLan,
      allowRemote: prefs.allowRemote,
      publicUrl: prefs.publicUrl,
      effectivePublicUrl: tunnelUrl,
      cloudRelayEnabled: prefs.cloudRelayEnabled,
      cloudRelay,
      answerMode: answerMode(),
      allowTerminal: allowTerminal(),
      allowRemoteDesktop: allowRemoteDesktop(),
      previewPorts: previewPorts(),
      lan,
      alts,
      base: primary,
      phoneSeenAt: this.phoneSeenAt,
      phoneOnline: this.phoneSeenAt > 0 && Date.now() - this.phoneSeenAt < PHONE_ONLINE_MS,
      sessions: true,
    }
  }
}

/** 幂等请求体摘要（SHA-256 前 32 位十六进制）。 */
export const hashText = (text: string): string => createHash('sha256').update(text).digest('hex').slice(0, 32)
