/**
 * 桌面端 DSH 网关插件（dsh-mobile-connect）自检与面板内一键更新服务：
 * - 检测本机 DSH profile 安装模式（npm / tarball / 本地开发软链），严格保护本地开发目录不被误覆盖；
 * - 并行查询 npmmirror、npm 官方源与 GitHub Releases（支持正式版 stable / 开发版 dev 切换），取最高合法语义化版本；
 * - 直接定位宿主 DeepSeek Harness CLI 入口（ELECTRON_RUN_AS_NODE=1，零 shell 注入、零黑窗），安全执行
 *   `dsh plugin --profile <profile> add <allowlisted-spec>` 并在落盘后校验新版本，提示用户重启 DSH 生效。
 */
import { spawn } from 'node:child_process'
import { existsSync, lstatSync, readdirSync, readFileSync, realpathSync } from 'node:fs'
import { delimiter, dirname, join, resolve } from 'node:path'
import { killProcessTree } from './backends/process-util.ts'
import { dshHome, VERSION } from './state.ts'

export type UpdateChannel = 'stable' | 'dev'
export type InstallMode = 'npm' | 'tarball' | 'local_link' | 'unknown'
export type UpdateSource = 'npm' | 'npmmirror' | 'github' | 'github-dev' | null

export interface SelfUpdateStatus {
  currentVersion: string
  channel: UpdateChannel
  defaultChannel: UpdateChannel
  latestVersion: string | null
  hasUpdate: boolean
  source: UpdateSource
  releaseUrl: string
  publishedAt: string
  summary: string
  checkedAt: number
  installMode: InstallMode
  profile: string
  packageName: string
  currentSpec: string
  canSelfUpdate: boolean
  cannotUpdateReason: string
  manualCommand: string
  updating: boolean
  restartRequired: boolean
  installedVersion: string | null
  error: string
}

export interface SelfUpdateRunResult {
  ok: boolean
  updated?: boolean
  alreadyLatest?: boolean
  installedVersion?: string | null
  restartRequired?: boolean
  error?: string
  status: SelfUpdateStatus
}

interface InstallInspection {
  installMode: InstallMode
  profile: string
  packageName: string
  currentSpec: string
}

interface ResolvedDshCli {
  command: string
  prefixArgs: string[]
  env: Record<string, string>
  displayPath: string
}

interface RemoteCandidate {
  version: string
  source: Exclude<UpdateSource, null>
  targetSpec: string
  releaseUrl: string
  publishedAt: string
  summary: string
  mirrorAvailable: boolean
}

interface CachedCheck {
  checkedAt: number
  candidate: RemoteCandidate | null
  npmFallback: RemoteCandidate | null
  error: string
}

const PKG_PUBLIC = 'dsh-mobile-connect'
const PKG_INTERNAL = '@deepseek-ai/dsh-mobile'
const NPM_REGISTRY_URL = `https://registry.npmjs.org/${PKG_PUBLIC}/latest`
const NPM_MIRROR_URL = `https://registry.npmmirror.com/${PKG_PUBLIC}/latest`
const GH_STABLE_API = 'https://api.github.com/repos/hyfdracula/dsh-mobile-connect/releases/latest'
const GH_DEV_API = 'https://api.github.com/repos/hyfdracula/dsh-mobile-connect-dev/releases/latest'
const GH_STABLE_URL = 'https://github.com/hyfdracula/dsh-mobile-connect/releases'
const GH_DEV_URL = 'https://github.com/hyfdracula/dsh-mobile-connect-dev/releases'

const SEMVER_RE = /^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$/
const SAFE_PROFILE_RE = /^[a-zA-Z0-9._-]+$/
const CHECK_CACHE_TTL_MS = 10 * 60 * 1000
const FETCH_TIMEOUT_MS = 6500
const UPDATE_TIMEOUT_MS = 120_000
const MAX_OUTPUT_CHARS = 4096

export function normalizeSemver(raw: string | null | undefined): string | null {
  if (typeof raw !== 'string') return null
  const m = SEMVER_RE.exec(raw.trim())
  if (!m) return null
  const base = `${Number(m[1])}.${Number(m[2])}.${Number(m[3])}`
  return m[4] ? `${base}-${m[4]}` : base
}

export function compareSemver(aRaw: string | null | undefined, bRaw: string | null | undefined): number {
  const a = normalizeSemver(aRaw)
  const b = normalizeSemver(bRaw)
  if (!a && !b) return 0
  if (!a) return -1
  if (!b) return 1
  const ma = SEMVER_RE.exec(a)!
  const mb = SEMVER_RE.exec(b)!
  for (let i = 1; i <= 3; i++) {
    const diff = Number(ma[i]) - Number(mb[i])
    if (diff !== 0) return diff > 0 ? 1 : -1
  }
  const pa = ma[4] ?? ''
  const pb = mb[4] ?? ''
  if (pa === pb) return 0
  if (!pa) return 1
  if (!pb) return -1
  return pa.localeCompare(pb)
}

export function isDevSemver(ver: string): boolean {
  const clean = normalizeSemver(ver)
  if (!clean) return false
  const m = SEMVER_RE.exec(clean)
  if (!m) return false
  return Number(m[3]) > 0
}

function defaultChannelFor(ver: string): UpdateChannel {
  return isDevSemver(ver) ? 'dev' : 'stable'
}

function sanitizeSummary(raw: string | null | undefined): string {
  if (typeof raw !== 'string' || raw.trim().length === 0) return ''
  const lines = raw
    .replace(/\r\n/g, '\n')
    .split('\n')
    .map((line) => line.replace(/^[\s#>*`-]+/, '').trim())
    .filter((line) => line.length > 0 && !/^v?\d+\.\d+\.\d+/.test(line) && !/^SHA-?256/i.test(line))
  const joined = lines.slice(0, 2).join('；')
  const clean = joined
    .replace(/[\u2600-\u27BF]/g, '')
    .replace(/[\uD800-\uDFFF]/g, '')
    .replace(/\s+/g, ' ')
    .trim()
  return clean.length > 140 ? `${clean.slice(0, 140)}...` : clean
}

function stripAnsi(text: string): string {
  // eslint-disable-next-line no-control-regex
  return text.replace(/\u001b\[[0-9;]*[A-Za-z]/g, '').trim()
}

function isLocalLinkTarget(profileDir: string, pkgName: string, spec: string): boolean {
  const lower = spec.trim().toLowerCase()
  if (lower.startsWith('link:') || lower.startsWith('file:')) {
    return true
  }
  const modPath = join(profileDir, 'node_modules', ...pkgName.split('/'))
  try {
    const st = lstatSync(modPath)
    if (st.isSymbolicLink()) {
      const real = realpathSync(modPath).replace(/\\/g, '/').toLowerCase()
      const pnpmPrefix = join(profileDir, 'node_modules', '.pnpm').replace(/\\/g, '/').toLowerCase()
      if (!real.startsWith(pnpmPrefix)) {
        return true
      }
    }
  } catch {
    // ignore missing or inaccessible path
  }
  return false
}

function inspectInstall(): InstallInspection {
  const profilesRoot = join(dshHome(), 'profiles')
  const envProfile = (process.env.DSH_PROFILE ?? '').trim()
  const ordered: string[] = []
  if (envProfile && SAFE_PROFILE_RE.test(envProfile)) ordered.push(envProfile)
  if (!ordered.includes('desktop')) ordered.push('desktop')

  try {
    for (const entry of readdirSync(profilesRoot)) {
      if (SAFE_PROFILE_RE.test(entry) && !ordered.includes(entry)) {
        ordered.push(entry)
      }
    }
  } catch {
    // profiles dir unavailable
  }

  for (const profile of ordered) {
    const profileDir = join(profilesRoot, profile)
    const pkgFile = join(profileDir, 'package.json')
    if (!existsSync(pkgFile)) continue
    try {
      const parsed = JSON.parse(readFileSync(pkgFile, 'utf8')) as {
        dependencies?: Record<string, unknown>
      }
      const deps = parsed?.dependencies ?? {}
      for (const pkgName of [PKG_PUBLIC, PKG_INTERNAL]) {
        const rawSpec = deps[pkgName]
        if (typeof rawSpec !== 'string' || rawSpec.trim().length === 0) continue
        const spec = rawSpec.trim()
        if (isLocalLinkTarget(profileDir, pkgName, spec)) {
          return { installMode: 'local_link', profile, packageName: pkgName, currentSpec: spec }
        }
        if (/^(?:https?:\/\/|github:|git\+)/i.test(spec)) {
          return { installMode: 'tarball', profile, packageName: pkgName, currentSpec: spec }
        }
        return { installMode: 'npm', profile, packageName: pkgName, currentSpec: spec }
      }
    } catch {
      // skip malformed profile package.json
    }
  }

  return {
    installMode: 'unknown',
    profile: ordered[0] ?? 'desktop',
    packageName: PKG_PUBLIC,
    currentSpec: '',
  }
}

function parseDshCmdWrapper(cmdFile: string): ResolvedDshCli | null {
  try {
    const raw = readFileSync(cmdFile, 'utf8')
    const dp0 = dirname(cmdFile)
    const match = /"%~dp0([^"]+\.exe)"\s+--expose-internals\s+"%~dp0([^"]+cli\.js)"/i.exec(raw)
    if (match) {
      const exePath = resolve(dp0, match[1])
      const cliPath = resolve(dp0, match[2])
      if (existsSync(exePath)) {
        return {
          command: exePath,
          prefixArgs: ['--expose-internals', cliPath],
          env: { ELECTRON_RUN_AS_NODE: '1' },
          displayPath: exePath,
        }
      }
    }
  } catch {
    // ignore parse failure
  }
  return null
}

function isDshOnPath(): boolean {
  const isWin = process.platform === 'win32'
  const pathEnv = process.env.PATH || process.env.Path || ''
  for (const dir of pathEnv.split(delimiter)) {
    if (!dir) continue
    if (isWin) {
      if (existsSync(join(dir, 'dsh.cmd')) || existsSync(join(dir, 'dsh.exe'))) return true
    } else if (existsSync(join(dir, 'dsh'))) {
      return true
    }
  }
  return false
}

function buildManualUpdateCommand(profile: string, targetSpec: string): string {
  const safeProfile = profile || 'desktop'
  if (isDshOnPath()) {
    return `dsh plugin --profile ${safeProfile} add ${targetSpec}`
  }
  const resourcesPath = (process as NodeJS.Process & { resourcesPath?: string }).resourcesPath
  const isWin = process.platform === 'win32'
  if (typeof resourcesPath === 'string' && resourcesPath.length > 0) {
    const cliFile = join(resourcesPath, 'runtime', 'cli', 'bin', isWin ? 'dsh.cmd' : 'dsh')
    if (existsSync(cliFile)) {
      return isWin
        ? `& "${cliFile}" plugin --profile ${safeProfile} add ${targetSpec}`
        : `"${cliFile}" plugin --profile ${safeProfile} add ${targetSpec}`
    }
  }
  return `dsh plugin --profile ${safeProfile} add ${targetSpec}`
}

function resolveDshCli(): ResolvedDshCli | null {
  const resourcesPath = (process as NodeJS.Process & { resourcesPath?: string }).resourcesPath
  if (typeof resourcesPath === 'string' && resourcesPath.length > 0 && existsSync(process.execPath)) {
    const asarFile = join(resourcesPath, 'app.asar')
    const cliInsideAsar = join(asarFile, 'dsh', 'node_modules', '@deepseek-ai', 'dsh-desktop-host', 'lib', 'cli.js')
    if (existsSync(asarFile) || existsSync(cliInsideAsar)) {
      return {
        command: process.execPath,
        prefixArgs: ['--expose-internals', cliInsideAsar],
        env: { ELECTRON_RUN_AS_NODE: '1' },
        displayPath: process.execPath,
      }
    }
  }

  const isWin = process.platform === 'win32'
  const searchDirs: string[] = []
  if (typeof resourcesPath === 'string' && resourcesPath.length > 0) {
    searchDirs.push(join(resourcesPath, 'runtime', 'cli', 'bin'))
  }
  const pathEnv = process.env.PATH || process.env.Path || ''
  for (const dir of pathEnv.split(delimiter)) {
    if (dir && !searchDirs.includes(dir)) searchDirs.push(dir)
  }

  for (const dir of searchDirs) {
    if (isWin) {
      const cmdFile = join(dir, 'dsh.cmd')
      if (existsSync(cmdFile)) {
        const parsed = parseDshCmdWrapper(cmdFile)
        if (parsed) return parsed
      }
      const exeFile = join(dir, 'dsh.exe')
      if (existsSync(exeFile)) {
        return { command: exeFile, prefixArgs: [], env: {}, displayPath: exeFile }
      }
    } else {
      const binFile = join(dir, 'dsh')
      if (existsSync(binFile)) {
        return { command: binFile, prefixArgs: [], env: {}, displayPath: binFile }
      }
    }
  }

  return null
}

function readInstalledVersionFromDisk(profile: string, pkgName: string): string | null {
  const candidates = [pkgName, PKG_PUBLIC]
  for (const name of candidates) {
    const file = join(dshHome(), 'profiles', profile, 'node_modules', ...name.split('/'), 'package.json')
    try {
      if (!existsSync(file)) continue
      const parsed = JSON.parse(readFileSync(file, 'utf8')) as { version?: unknown }
      const ver = normalizeSemver(typeof parsed.version === 'string' ? parsed.version : '')
      if (ver) return ver
    } catch {
      // ignore
    }
  }
  return null
}

async function fetchJsonWithTimeout(url: string, headers?: Record<string, string>): Promise<Record<string, unknown> | null> {
  try {
    const res = await fetch(url, {
      method: 'GET',
      headers: {
        accept: 'application/json',
        'user-agent': `dsh-mobile-connect/${VERSION}`,
        ...(headers ?? {}),
      },
      signal: AbortSignal.timeout(FETCH_TIMEOUT_MS),
    })
    if (!res.ok) return null
    const parsed: unknown = await res.json()
    if (parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)) {
      return parsed as Record<string, unknown>
    }
    return null
  } catch {
    return null
  }
}

async function fetchRemoteCandidates(channel: UpdateChannel): Promise<{
  candidate: RemoteCandidate | null
  npmFallback: RemoteCandidate | null
  error: string
}> {
  const [mirrorRes, npmRes, ghStableRes, ghDevRes] = await Promise.all([
    fetchJsonWithTimeout(NPM_MIRROR_URL),
    fetchJsonWithTimeout(NPM_REGISTRY_URL),
    fetchJsonWithTimeout(GH_STABLE_API),
    channel === 'dev' ? fetchJsonWithTimeout(GH_DEV_API) : Promise.resolve(null),
  ])

  const mirrorVer = normalizeSemver(typeof mirrorRes?.version === 'string' ? mirrorRes.version : null)
  const npmVer = normalizeSemver(typeof npmRes?.version === 'string' ? npmRes.version : null)
  const ghStableVer = normalizeSemver(typeof ghStableRes?.tag_name === 'string' ? ghStableRes.tag_name : null)
  const ghDevVer = normalizeSemver(typeof ghDevRes?.tag_name === 'string' ? ghDevRes.tag_name : null)

  let bestNpm: RemoteCandidate | null = null
  if (mirrorVer || npmVer) {
    const useMirror = compareSemver(mirrorVer, npmVer) >= 0 && mirrorVer !== null
    const ver = useMirror ? mirrorVer! : npmVer!
    bestNpm = {
      version: ver,
      source: useMirror ? 'npmmirror' : 'npm',
      targetSpec: `${PKG_PUBLIC}@${ver}`,
      releaseUrl: `https://www.npmjs.com/package/${PKG_PUBLIC}`,
      publishedAt: '',
      summary: '',
      mirrorAvailable: mirrorVer === ver,
    }
  }

  let bestGhStable: RemoteCandidate | null = null
  if (ghStableVer) {
    bestGhStable = {
      version: ghStableVer,
      source: 'github',
      targetSpec: `https://codeload.github.com/hyfdracula/dsh-mobile-connect/tar.gz/refs/tags/v${ghStableVer}`,
      releaseUrl: typeof ghStableRes?.html_url === 'string' ? ghStableRes.html_url : GH_STABLE_URL,
      publishedAt: typeof ghStableRes?.published_at === 'string' ? ghStableRes.published_at : '',
      summary: sanitizeSummary(typeof ghStableRes?.body === 'string' ? ghStableRes.body : ''),
      mirrorAvailable: false,
    }
  }

  let bestGhDev: RemoteCandidate | null = null
  if (channel === 'dev' && ghDevVer) {
    bestGhDev = {
      version: ghDevVer,
      source: 'github-dev',
      targetSpec: `https://codeload.github.com/hyfdracula/dsh-mobile-connect-dev/tar.gz/refs/tags/v${ghDevVer}`,
      releaseUrl: typeof ghDevRes?.html_url === 'string' ? ghDevRes.html_url : GH_DEV_URL,
      publishedAt: typeof ghDevRes?.published_at === 'string' ? ghDevRes.published_at : '',
      summary: sanitizeSummary(typeof ghDevRes?.body === 'string' ? ghDevRes.body : ''),
      mirrorAvailable: false,
    }
  }

  const all: RemoteCandidate[] = []
  if (bestNpm) all.push(bestNpm)
  if (bestGhStable) all.push(bestGhStable)
  if (bestGhDev) all.push(bestGhDev)

  if (all.length === 0) {
    return {
      candidate: null,
      npmFallback: null,
      error: '暂时无法连接 npm 或 GitHub 检查最新版本，请确认网络后重试',
    }
  }

  // 取最高版本号；同版本优先使用 npm / npmmirror（国内安装稳定且自动写入语义化依赖），并沿用 GitHub Release 摘要与链接
  let winner = all[0]
  for (let i = 1; i < all.length; i++) {
    const cur = all[i]
    const cmp = compareSemver(cur.version, winner.version)
    if (cmp > 0) {
      winner = cur
    } else if (cmp === 0 && (cur.source === 'npm' || cur.source === 'npmmirror') && (winner.source === 'github' || winner.source === 'github-dev')) {
      winner = {
        ...cur,
        releaseUrl: winner.releaseUrl || cur.releaseUrl,
        publishedAt: winner.publishedAt || cur.publishedAt,
        summary: winner.summary || cur.summary,
      }
    } else if (cmp === 0 && (winner.source === 'npm' || winner.source === 'npmmirror') && (cur.source === 'github' || cur.source === 'github-dev')) {
      winner = {
        ...winner,
        releaseUrl: cur.releaseUrl || winner.releaseUrl,
        publishedAt: cur.publishedAt || winner.publishedAt,
        summary: cur.summary || winner.summary,
      }
    }
  }

  return { candidate: winner, npmFallback: bestNpm, error: '' }
}

function runDshPluginAdd(
  cli: ResolvedDshCli,
  profile: string,
  targetSpec: string,
  extraArgs?: string[],
): Promise<{ ok: boolean; code: number; output: string }> {
  return new Promise((resolvePromise) => {
    const args = [...cli.prefixArgs, 'plugin', '--profile', profile, 'add', targetSpec, ...(extraArgs ?? [])]
    const env: NodeJS.ProcessEnv = { ...process.env, ...cli.env }
    let output = ''
    let settled = false
    let timedOut = false

    const child = spawn(cli.command, args, {
      cwd: dshHome(),
      env,
      shell: false,
      windowsHide: true,
      stdio: ['ignore', 'pipe', 'pipe'],
    })

    const append = (chunk: Buffer | string): void => {
      const str = typeof chunk === 'string' ? chunk : chunk.toString('utf8')
      output += str
      if (output.length > MAX_OUTPUT_CHARS * 2) {
        output = output.slice(-MAX_OUTPUT_CHARS)
      }
    }

    child.stdout?.on('data', append)
    child.stderr?.on('data', append)

    const timer = setTimeout(() => {
      timedOut = true
      killProcessTree(child)
    }, UPDATE_TIMEOUT_MS)

    const finish = (code: number): void => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      const cleaned = stripAnsi(output).slice(-MAX_OUTPUT_CHARS)
      if (timedOut) {
        resolvePromise({ ok: false, code: -1, output: cleaned || '安装超时（超过 120 秒）' })
        return
      }
      resolvePromise({ ok: code === 0, code, output: cleaned })
    }

    child.on('error', (err) => {
      append(err.message)
      finish(-1)
    })
    child.on('close', (code) => {
      finish(code ?? -1)
    })
  })
}

export class PluginSelfUpdater {
  private readonly cache = new Map<UpdateChannel, CachedCheck>()
  private updating = false
  private restartRequired = false
  private installedVersion: string | null = null
  private readonly recordLog: (line: string) => Promise<void>

  constructor(recordLog: (line: string) => Promise<void>) {
    this.recordLog = recordLog
  }

  private effectiveBaseVersion(): string {
    if (this.installedVersion && compareSemver(this.installedVersion, VERSION) > 0) {
      return this.installedVersion
    }
    return VERSION
  }

  private buildStatus(channel: UpdateChannel, cached: CachedCheck | undefined): SelfUpdateStatus {
    const info = inspectInstall()
    const cli = resolveDshCli()
    const defaultChannel = defaultChannelFor(VERSION)
    const candidate = cached?.candidate ?? null
    const baseVer = this.effectiveBaseVersion()
    const hasUpdate = candidate !== null && compareSemver(candidate.version, baseVer) > 0

    let canSelfUpdate = true
    let cannotUpdateReason = ''
    if (info.installMode === 'local_link') {
      canSelfUpdate = false
      cannotUpdateReason = '当前通过本地开发目录软链加载，请在源码目录构建并重启，无需在线覆盖更新'
    } else if (!cli) {
      canSelfUpdate = false
      cannotUpdateReason = '未检测到本机 dsh 命令行入口，请使用终端手动更新'
    } else if (!SAFE_PROFILE_RE.test(info.profile)) {
      canSelfUpdate = false
      cannotUpdateReason = '无法识别有效的 DSH 配置集名称，请手动更新'
    }

    const manualSpec = candidate ? candidate.targetSpec : `${PKG_PUBLIC}@latest`
    const manualCommand = buildManualUpdateCommand(info.profile || 'desktop', manualSpec)

    return {
      currentVersion: VERSION,
      channel,
      defaultChannel,
      latestVersion: candidate?.version ?? null,
      hasUpdate,
      source: candidate?.source ?? null,
      releaseUrl: candidate?.releaseUrl ?? (channel === 'dev' ? GH_DEV_URL : GH_STABLE_URL),
      publishedAt: candidate?.publishedAt ?? '',
      summary: candidate?.summary ?? '',
      checkedAt: cached?.checkedAt ?? 0,
      installMode: info.installMode,
      profile: info.profile,
      packageName: info.packageName,
      currentSpec: info.currentSpec,
      canSelfUpdate,
      cannotUpdateReason,
      manualCommand,
      updating: this.updating,
      restartRequired: this.restartRequired,
      installedVersion: this.installedVersion,
      error: cached?.error ?? '',
    }
  }

  async check(opts?: { force?: boolean; channel?: UpdateChannel }): Promise<SelfUpdateStatus> {
    const channel: UpdateChannel = opts?.channel === 'dev' || opts?.channel === 'stable'
      ? opts.channel
      : defaultChannelFor(VERSION)
    const now = Date.now()
    const prev = this.cache.get(channel)
    if (!opts?.force && prev && now - prev.checkedAt < CHECK_CACHE_TTL_MS && prev.error.length === 0) {
      return this.buildStatus(channel, prev)
    }

    const res = await fetchRemoteCandidates(channel)
    const next: CachedCheck = {
      checkedAt: Date.now(),
      candidate: res.candidate,
      npmFallback: res.npmFallback,
      error: res.error,
    }
    this.cache.set(channel, next)
    return this.buildStatus(channel, next)
  }

  async update(opts?: { channel?: UpdateChannel }): Promise<SelfUpdateRunResult> {
    const channel: UpdateChannel = opts?.channel === 'dev' || opts?.channel === 'stable'
      ? opts.channel
      : defaultChannelFor(VERSION)

    if (this.updating) {
      return {
        ok: false,
        error: '插件更新正在进行中，请稍候',
        status: this.buildStatus(channel, this.cache.get(channel)),
      }
    }

    const info = inspectInstall()
    if (info.installMode === 'local_link') {
      const status = await this.check({ force: false, channel })
      return {
        ok: false,
        error: status.cannotUpdateReason,
        status,
      }
    }

    const cli = resolveDshCli()
    if (!cli || !SAFE_PROFILE_RE.test(info.profile)) {
      const status = await this.check({ force: false, channel })
      return {
        ok: false,
        error: status.cannotUpdateReason || '未找到本机 dsh 命令行入口',
        status,
      }
    }

    this.updating = true
    try {
      await this.check({ force: true, channel })
      const cached = this.cache.get(channel)
      const candidate = cached?.candidate ?? null
      const statusNow = this.buildStatus(channel, cached)

      if (!candidate) {
        return {
          ok: false,
          error: cached?.error || '未能获取到最新版本号，请稍后重试',
          status: statusNow,
        }
      }

      if (!statusNow.hasUpdate) {
        return {
          ok: true,
          updated: false,
          alreadyLatest: true,
          installedVersion: this.installedVersion ?? VERSION,
          restartRequired: this.restartRequired,
          status: statusNow,
        }
      }

      await this.recordLog(`200 PANEL self-update start profile=${info.profile} target=${candidate.version} source=${candidate.source}`)

      let run = await runDshPluginAdd(cli, info.profile, candidate.targetSpec)

      // 若官方 npm 源失败但镜像源已同步同版本，自动改用 npmmirror 重试一次
      if (!run.ok && (candidate.source === 'npm' || candidate.source === 'npmmirror') && candidate.mirrorAvailable) {
        await this.recordLog(`200 PANEL self-update retry npmmirror target=${candidate.version}`)
        run = await runDshPluginAdd(cli, info.profile, candidate.targetSpec, [
          '--registry=https://registry.npmmirror.com',
        ])
      }

      if (!run.ok) {
        const snippet = run.output.split('\n').filter((l) => l.trim().length > 0).slice(-3).join(' | ')
        await this.recordLog(`500 PANEL self-update failed code=${String(run.code)} err=${snippet.slice(0, 180)}`)
        return {
          ok: false,
          error: snippet ? `自动更新失败：${snippet}` : `自动更新失败（退出码 ${String(run.code)}）`,
          status: this.buildStatus(channel, cached),
        }
      }

      const diskVer = readInstalledVersionFromDisk(info.profile, info.packageName) ?? candidate.version
      this.installedVersion = diskVer
      this.restartRequired = true
      await this.recordLog(`200 PANEL self-update ok installed=${diskVer}`)

      return {
        ok: true,
        updated: true,
        installedVersion: diskVer,
        restartRequired: true,
        status: this.buildStatus(channel, cached),
      }
    } finally {
      this.updating = false
    }
  }
}
