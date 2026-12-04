/**
 * ZCode 本地运行时发现、配置解析与双 SQLite 只读存储层：
 * - 跨平台探测 ZCode 安装目录与核心运行时 `resources/glm/zcode.cjs`（支持环境变量、PATH、Windows 常见安装目录与卸载注册表、macOS/Linux 应用路径）；
 * - 读取 `~/.zcode/v2/config.json`（与 `coding-plan-cache.json`）构造 `workspace/updateProviderRegistry` 所需模型提供商目录（绝不打印或外泄任何 API Key）；
 * - 只读访问 `~/.zcode/cli/db/db.sqlite`（`session` / `message` / `part` / `model_usage`）与 `~/.zcode/v2/tasks-index.sqlite`（`tasks` 置顶/归档/标题元数据），
 *   毫秒级还原历史会话列表、完整对话、工具轨迹、任务步骤与精准上下文/Token 统计。
 */
import { execFileSync } from 'node:child_process'
import { existsSync, readFileSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import {
  buildContextUsage,
  createEmptyContextBuckets,
  estimateTextTokens,
  registerModelContextWindow,
} from '../context-usage.ts'
import type { ContextUsage, SessionStats } from '../projections.ts'
import { applyTaskToolCall, type TaskStep } from '../task-steps.ts'
import type { ChatMessage, ToolTrace } from '../transcript.ts'
import { resolveCliCommand, resolveNodeExecutable, type ResolvedCli } from './process-util.ts'

export interface ZCodeResolvedRuntime {
  cli: ResolvedCli
  version: string
  isBundleCjs: boolean
}

export interface ZCodeProviderModelSpec {
  modelId: string
  label?: string
  description?: string
  contextWindow?: number
  maxOutputTokens?: number
  supportsImages?: boolean
  supportsPdf?: boolean
  supportsVideo?: boolean
}

export interface ZCodeProviderSpec {
  providerId: string
  kind: 'anthropic' | 'openai' | 'openai-compatible'
  label?: string
  source: 'workspace'
  baseURL?: string
  apiKey?: { source: 'inline'; value: string }
  apiKeyRequired?: boolean
  models: ZCodeProviderModelSpec[]
}

export interface ZCodeDiskSessionSummary {
  rawId: string
  title: string
  cwd: string
  updatedAt: number
  createdAt: number
  archived: boolean
  pinned: boolean
  deleted: boolean
  model: { provider: string; model: string; reasoningEffort: string } | null
  preview: string
  taskStatus: string
}

export interface ZCodeDiskTranscript {
  rawId: string
  title: string
  cwd: string
  updatedAt: number
  messages: ChatMessage[]
  total: number
  model: string
  provider: string
  reasoningEffort: string
  tasks: TaskStep[]
  context: ContextUsage | null
  stats: SessionStats | null
  preview: string
}

const EXCLUDED_TASK_TYPES = new Set([
  'selection_side_chat',
  'subagent_child',
  'workflow_child',
  'nested_workflow_child',
])

let cachedRuntime: ZCodeResolvedRuntime | null | undefined = undefined
let cachedRuntimeAt = 0
const RUNTIME_CACHE_TTL_MS = 60_000

export function zcodeHomeDir(): string {
  const custom = (process.env.ZCODE_HOME ?? '').trim()
  if (custom) return resolve(custom)
  return join(homedir(), '.zcode')
}

export function zcodeCliDbPath(): string {
  return join(zcodeHomeDir(), 'cli', 'db', 'db.sqlite')
}

export function zcodeV2TasksDbPath(): string {
  return join(zcodeHomeDir(), 'v2', 'tasks-index.sqlite')
}

export function zcodeV2ConfigPath(): string {
  return join(zcodeHomeDir(), 'v2', 'config.json')
}

export function zcodeCliConfigPath(): string {
  return join(zcodeHomeDir(), 'cli', 'config.json')
}

function queryWindowsInstallDirFromRegistry(): string[] {
  if (process.platform !== 'win32') return []
  const out: string[] = []
  const hives = [
    'HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall',
    'HKLM\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall',
    'HKLM\\Software\\WOW6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall',
  ]
  for (const hive of hives) {
    try {
      const stdout = execFileSync('reg', ['query', hive, '/s', '/f', 'ZCode', '/d'], {
        encoding: 'utf8',
        timeout: 2500,
        windowsHide: true,
        stdio: ['ignore', 'pipe', 'ignore'],
      })
      const lines = stdout.split(/\r?\n/)
      for (const rawLine of lines) {
        const line = rawLine.trim()
        const m = /^(?:InstallLocation|DisplayIcon)\s+REG_\w+\s+(.+)$/i.exec(line)
        if (!m) continue
        let val = m[1].trim().replace(/^"(.*)"$/, '$1').replace(/,\d+$/, '')
        if (!val) continue
        if (/\.exe$/i.test(val)) val = dirname(val)
        if (existsSync(val) && !out.includes(val)) {
          out.push(val)
        }
      }
    } catch {
      // ignore missing hive or timeout
    }
  }
  return out
}

function candidateZCodeCjsPaths(): string[] {
  const candidates: string[] = []
  const push = (p: string): void => {
    if (p && !candidates.includes(p)) candidates.push(p)
  }

  const envCli = (process.env.ZCODE_CLI_PATH ?? '').trim()
  if (envCli) push(resolve(envCli))
  const envAppDir = (process.env.ZCODE_APP_DIR ?? '').trim()
  if (envAppDir) push(join(resolve(envAppDir), 'resources', 'glm', 'zcode.cjs'))

  if (process.platform === 'win32') {
    const localAppData = process.env.LOCALAPPDATA ?? ''
    const progFiles = process.env.ProgramFiles ?? 'C:\\Program Files'
    const progFiles86 = process.env['ProgramFiles(x86)'] ?? 'C:\\Program Files (x86)'
    const dirs = [
      localAppData ? join(localAppData, 'Programs', 'ZCode') : '',
      localAppData ? join(localAppData, 'ZCode') : '',
      join(progFiles, 'ZCode'),
      join(progFiles86, 'ZCode'),
      'D:\\software\\zcode',
      'C:\\software\\zcode',
      'D:\\ZCode',
      'E:\\ZCode',
      ...queryWindowsInstallDirFromRegistry(),
    ]
    for (const dir of dirs) {
      if (!dir) continue
      push(join(dir, 'resources', 'glm', 'zcode.cjs'))
    }
  } else if (process.platform === 'darwin') {
    push('/Applications/ZCode.app/Contents/Resources/glm/zcode.cjs')
    push(join(homedir(), 'Applications', 'ZCode.app', 'Contents', 'Resources', 'glm', 'zcode.cjs'))
  } else {
    push('/opt/ZCode/resources/glm/zcode.cjs')
    push('/usr/lib/zcode/resources/glm/zcode.cjs')
    push(join(homedir(), '.local', 'share', 'zcode', 'resources', 'glm', 'zcode.cjs'))
  }

  return candidates
}

function probeZCodeVersion(cli: ResolvedCli): string {
  try {
    const stdout = execFileSync(cli.command, [...cli.prefixArgs, '--version'], {
      encoding: 'utf8',
      timeout: 5000,
      windowsHide: true,
      stdio: ['ignore', 'pipe', 'ignore'],
    })
    const m = /(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)/.exec(stdout)
    return m ? m[1] : stdout.trim().split(/\r?\n/)[0] ?? ''
  } catch {
    return ''
  }
}

export function resolveZCodeRuntime(force = false): ZCodeResolvedRuntime | null {
  const now = Date.now()
  if (!force && cachedRuntime !== undefined && now - cachedRuntimeAt < RUNTIME_CACHE_TTL_MS) {
    return cachedRuntime
  }

  // 1. 优先尝试 PATH 上的独立 `zcode` CLI
  const pathCli = resolveCliCommand('zcode', force)
  if (pathCli) {
    const ver = probeZCodeVersion(pathCli)
    cachedRuntime = { cli: pathCli, version: ver, isBundleCjs: /\.cjs$/i.test(pathCli.displayPath) }
    cachedRuntimeAt = now
    return cachedRuntime
  }

  // 2. 探测桌面版 ZCode 内置 `resources/glm/zcode.cjs`
  const nodeExe = resolveNodeExecutable()
  for (const cjsPath of candidateZCodeCjsPaths()) {
    try {
      if (existsSync(cjsPath) && statSync(cjsPath).isFile()) {
        const cli: ResolvedCli = {
          command: nodeExe,
          prefixArgs: [cjsPath],
          displayPath: cjsPath,
        }
        const ver = probeZCodeVersion(cli)
        cachedRuntime = { cli, version: ver, isBundleCjs: true }
        cachedRuntimeAt = now
        return cachedRuntime
      }
    } catch {
      // skip invalid candidate
    }
  }

  cachedRuntime = null
  cachedRuntimeAt = now
  return null
}

/** 读取 `~/.zcode/v2/config.json` 与 `coding-plan-cache.json`，返回 `workspace/updateProviderRegistry` 所需提供商列表及 mtime 指纹。 */
export function loadZCodeV2Providers(): { providers: ZCodeProviderSpec[]; fingerprint: string } {
  const cfgPath = zcodeV2ConfigPath()
  if (!existsSync(cfgPath)) {
    return { providers: [], fingerprint: '' }
  }
  let mtimeMs = 0
  try {
    mtimeMs = Math.round(statSync(cfgPath).mtimeMs)
  } catch {
    mtimeMs = 0
  }

  // 可选读取 coding-plan-cache.json，剔除明确标注 unavailable 的 Coding Plan 入口
  const unavailablePlans = new Set<string>()
  const cachePath = join(zcodeHomeDir(), 'v2', 'coding-plan-cache.json')
  try {
    if (existsSync(cachePath)) {
      const parsed = JSON.parse(readFileSync(cachePath, 'utf8')) as {
        entryStatus?: { items?: Record<string, { status?: string }> }
      }
      const items = parsed?.entryStatus?.items ?? {}
      for (const [k, v] of Object.entries(items)) {
        if (v && typeof v === 'object' && v.status === 'unavailable') {
          unavailablePlans.add(k)
        }
      }
    }
  } catch {
    // ignore cache parse failure
  }

  let rawCfg: { provider?: Record<string, unknown> }
  try {
    rawCfg = JSON.parse(readFileSync(cfgPath, 'utf8')) as { provider?: Record<string, unknown> }
  } catch {
    return { providers: [], fingerprint: '' }
  }

  const providers: ZCodeProviderSpec[] = []
  const map = rawCfg?.provider ?? {}
  for (const [providerId, val] of Object.entries(map)) {
    if (!val || typeof val !== 'object') continue
    const raw = val as Record<string, unknown>
    if (raw.enabled === false) continue
    if (unavailablePlans.has(providerId)) continue

    const opts = (raw.options && typeof raw.options === 'object' ? raw.options : {}) as Record<string, unknown>
    const apiKeyStr = typeof opts.apiKey === 'string' ? opts.apiKey.trim() : ''
    const apiKeyRequired = opts.apiKeyRequired !== false
    if (!apiKeyStr && apiKeyRequired) continue

    const rawModels = (raw.models && typeof raw.models === 'object' ? raw.models : {}) as Record<string, unknown>
    const models: ZCodeProviderModelSpec[] = []
    for (const [modelId, mv] of Object.entries(rawModels)) {
      if (!mv || typeof mv !== 'object') continue
      const m = mv as Record<string, unknown>
      const limit = (m.limit && typeof m.limit === 'object' ? m.limit : {}) as Record<string, unknown>
      const modalities = (m.modalities && typeof m.modalities === 'object' ? m.modalities : {}) as Record<string, unknown>
      const inputMods = Array.isArray(modalities.input) ? (modalities.input as unknown[]).map((x) => String(x)) : []

      const spec: ZCodeProviderModelSpec = {
        modelId,
        label: typeof m.name === 'string' && m.name.trim() ? m.name.trim() : modelId,
      }
      if (typeof limit.context === 'number' && Number.isFinite(limit.context) && limit.context > 0) {
        spec.contextWindow = Math.round(limit.context)
        registerModelContextWindow(modelId, spec.contextWindow)
        registerModelContextWindow(`${providerId}/${modelId}`, spec.contextWindow)
      }
      if (typeof limit.output === 'number' && Number.isFinite(limit.output) && limit.output > 0) {
        spec.maxOutputTokens = Math.round(limit.output)
      }
      if (inputMods.length > 0) {
        spec.supportsImages = inputMods.includes('image')
        spec.supportsPdf = inputMods.includes('pdf')
        spec.supportsVideo = inputMods.includes('video')
      }
      models.push(spec)
    }

    if (models.length === 0) continue

    const kindRaw = typeof raw.kind === 'string' ? raw.kind : ''
    const kind: 'anthropic' | 'openai' | 'openai-compatible' =
      kindRaw === 'openai' || kindRaw === 'openai-compatible' ? kindRaw : 'anthropic'

    const entry: ZCodeProviderSpec = {
      providerId,
      kind,
      label: typeof raw.name === 'string' && raw.name.trim() ? raw.name.trim() : providerId,
      source: 'workspace',
      models,
    }
    if (typeof opts.baseURL === 'string' && opts.baseURL.trim()) {
      entry.baseURL = opts.baseURL.trim()
    }
    if (apiKeyStr) {
      entry.apiKey = { source: 'inline', value: apiKeyStr }
    } else if (!apiKeyRequired) {
      entry.apiKeyRequired = false
    }
    providers.push(entry)
  }

  const fp = `v2-${String(mtimeMs)}-${String(providers.length)}`
  return { providers, fingerprint: fp }
}

interface V2TaskOverlay {
  title: string
  titleOverridden: boolean
  pinned: boolean
  archived: boolean
  deleted: boolean
  model: string
  provider: string
  taskStatus: string
  updatedAt: number
}

function readV2TaskOverlays(): Map<string, V2TaskOverlay> {
  const out = new Map<string, V2TaskOverlay>()
  const dbPath = zcodeV2TasksDbPath()
  if (!existsSync(dbPath)) return out
  let db: DatabaseSync | null = null
  try {
    db = new DatabaseSync(dbPath, { open: true, readOnly: true })
    const rows = db
      .prepare(
        'SELECT task_id, title, title_overridden, pinned, archived, deleted, model, provider, task_status, updated_at FROM tasks',
      )
      .all() as Array<Record<string, unknown>>
    for (const r of rows) {
      const id = typeof r.task_id === 'string' ? r.task_id.trim() : ''
      if (!id) continue
      out.set(id, {
        title: typeof r.title === 'string' ? r.title : '',
        titleOverridden: Number(r.title_overridden ?? 0) === 1,
        pinned: Number(r.pinned ?? 0) === 1,
        archived: Number(r.archived ?? 0) === 1,
        deleted: Number(r.deleted ?? 0) === 1,
        model: typeof r.model === 'string' ? r.model : '',
        provider: typeof r.provider === 'string' ? r.provider : '',
        taskStatus: typeof r.task_status === 'string' ? r.task_status : '',
        updatedAt: typeof r.updated_at === 'number' && Number.isFinite(r.updated_at) ? r.updated_at : 0,
      })
    }
  } catch {
    // ignore read error when desktop DB is absent or locked
  } finally {
    try {
      db?.close()
    } catch {
      // ignore
    }
  }
  return out
}

function summarizeToolArgs(toolName: string, input: unknown): string {
  if (typeof input === 'string') return input.trim().slice(0, 140)
  if (!input || typeof input !== 'object') return ''
  const o = input as Record<string, unknown>
  for (const key of ['command', 'cmd', 'path', 'file_path', 'filePath', 'pattern', 'query', 'url', 'description', 'title']) {
    const v = o[key]
    if (typeof v === 'string' && v.trim()) {
      return v.replace(/\s+/g, ' ').trim().slice(0, 140)
    }
  }
  try {
    const s = JSON.stringify(o)
    return s.length > 2 ? s.slice(0, 140) : ''
  } catch {
    return toolName
  }
}

function formatSnippet(raw: string, maxLen = 140): string {
  const clean = raw.replace(/\s+/g, ' ').trim()
  return clean.length > maxLen ? `${clean.slice(0, maxLen)}...` : clean
}

function parseJsonSafe(raw: unknown): Record<string, unknown> | null {
  if (raw && typeof raw === 'object' && !Array.isArray(raw)) return raw as Record<string, unknown>
  if (typeof raw !== 'string' || !raw.trim()) return null
  try {
    const p = JSON.parse(raw) as unknown
    return p && typeof p === 'object' && !Array.isArray(p) ? (p as Record<string, unknown>) : null
  } catch {
    return null
  }
}

export function listZCodeDiskSessions(limit = 60, includeArchived = false): ZCodeDiskSessionSummary[] {
  const dbPath = zcodeCliDbPath()
  if (!existsSync(dbPath)) return []
  const overlays = readV2TaskOverlays()
  const out: ZCodeDiskSessionSummary[] = []
  let db: DatabaseSync | null = null
  try {
    db = new DatabaseSync(dbPath, { open: true, readOnly: true })
    const rows = db
      .prepare(
        `SELECT id, directory, path, title, time_created, time_updated, time_archived, task_type
         FROM session
         WHERE parent_id IS NULL OR parent_id = ''
         ORDER BY time_updated DESC
         LIMIT ?`,
      )
      .all(Math.max(20, Math.min(300, limit * 2))) as Array<Record<string, unknown>>

    // 预查询每条会话最新一条可读文本摘要与最近模型使用记录
    const previewStmt = db.prepare(
      `SELECT data FROM part WHERE session_id = ? ORDER BY COALESCE(sequence, 0) DESC, time_created DESC LIMIT 12`,
    )
    const usageStmt = db.prepare(
      `SELECT provider_id, model_id, variant FROM model_usage WHERE session_id = ? ORDER BY started_at DESC LIMIT 1`,
    )

    for (const r of rows) {
      const rawId = typeof r.id === 'string' ? r.id.trim() : ''
      if (!rawId) continue
      const taskType = typeof r.task_type === 'string' ? r.task_type : 'interactive'
      if (EXCLUDED_TASK_TYPES.has(taskType)) continue

      const ov = overlays.get(rawId)
      if (ov?.deleted) continue

      const archived = ov?.archived === true || (typeof r.time_archived === 'number' && r.time_archived > 0)
      if (archived && !includeArchived) continue

      const cwd = (typeof r.path === 'string' && r.path.trim()) || (typeof r.directory === 'string' ? r.directory.trim() : '')
      const baseTitle = typeof r.title === 'string' ? r.title.trim() : ''
      const title = (ov?.titleOverridden && ov.title ? ov.title : baseTitle || ov?.title || 'ZCode 会话').trim()
      const createdAt = typeof r.time_created === 'number' ? r.time_created : 0
      const updatedAt = Math.max(
        typeof r.time_updated === 'number' ? r.time_updated : 0,
        ov?.updatedAt ?? 0,
        createdAt,
      )

      let preview = ''
      try {
        const pRows = previewStmt.all(rawId) as Array<{ data?: string }>
        for (const pr of pRows) {
          const pd = parseJsonSafe(pr.data)
          if (!pd) continue
          if (pd.type === 'text' && typeof pd.text === 'string' && pd.text.trim() && pd.synthetic !== true && pd.ignored !== true) {
            preview = formatSnippet(pd.text, 140)
            break
          }
        }
      } catch {
        // ignore preview error
      }

      let model: { provider: string; model: string; reasoningEffort: string } | null = null
      try {
        const uRow = usageStmt.get(rawId) as Record<string, unknown> | undefined
        if (uRow && typeof uRow.model_id === 'string' && uRow.model_id.trim()) {
          model = {
            provider: typeof uRow.provider_id === 'string' && uRow.provider_id.trim() ? uRow.provider_id.trim() : 'zcode',
            model: uRow.model_id.trim(),
            reasoningEffort: typeof uRow.variant === 'string' ? uRow.variant.trim() : '',
          }
        } else if (ov?.model) {
          model = { provider: ov.provider || 'zcode', model: ov.model, reasoningEffort: '' }
        }
      } catch {
        // ignore
      }

      out.push({
        rawId,
        title,
        cwd,
        updatedAt,
        createdAt,
        archived,
        pinned: ov?.pinned === true,
        deleted: false,
        model,
        preview,
        taskStatus: ov?.taskStatus ?? '',
      })
      if (out.length >= limit) break
    }
  } catch {
    return []
  } finally {
    try {
      db?.close()
    } catch {
      // ignore
    }
  }
  return out
}

export function readZCodeDiskTranscript(rawId: string): ZCodeDiskTranscript | null {
  const dbPath = zcodeCliDbPath()
  if (!existsSync(dbPath) || !rawId.trim()) return null

  let db: DatabaseSync | null = null
  try {
    db = new DatabaseSync(dbPath, { open: true, readOnly: true })
    const sRow = db
      .prepare('SELECT id, directory, path, title, time_created, time_updated FROM session WHERE id = ?')
      .get(rawId) as Record<string, unknown> | undefined
    if (!sRow) return null

    const msgRows = db
      .prepare('SELECT id, time_created, time_updated, data, sequence FROM message WHERE session_id = ? ORDER BY COALESCE(sequence, 0) ASC, time_created ASC')
      .all(rawId) as Array<Record<string, unknown>>

    const partRows = db
      .prepare('SELECT id, message_id, time_created, data, sequence FROM part WHERE session_id = ? ORDER BY COALESCE(sequence, 0) ASC, time_created ASC')
      .all(rawId) as Array<Record<string, unknown>>

    const partsByMsg = new Map<string, Array<Record<string, unknown>>>()
    for (const pr of partRows) {
      const mid = typeof pr.message_id === 'string' ? pr.message_id : ''
      if (!mid) continue
      const parsed = parseJsonSafe(pr.data)
      if (!parsed) continue
      const list = partsByMsg.get(mid) ?? []
      list.push(parsed)
      partsByMsg.set(mid, list)
    }

    const messages: ChatMessage[] = []
    let latestTasks: TaskStep[] = []
    const buckets = createEmptyContextBuckets()
    let lastModel = ''
    let lastProvider = ''
    let lastEffort = ''
    let seq = 1

    for (const mr of msgRows) {
      const mid = typeof mr.id === 'string' ? mr.id : ''
      const md = parseJsonSafe(mr.data)
      if (!md) continue
      const roleRaw = typeof md.role === 'string' ? md.role.toLowerCase() : ''
      if (roleRaw !== 'user' && roleRaw !== 'assistant') continue

      const time = typeof mr.time_created === 'number' && mr.time_created > 0
        ? mr.time_created
        : Date.now()

      if (typeof md.modelID === 'string' && md.modelID) lastModel = md.modelID
      else if (typeof md.modelId === 'string' && md.modelId) lastModel = md.modelId
      else if (md.model && typeof md.model === 'object') {
        const mo = md.model as Record<string, unknown>
        if (typeof mo.modelId === 'string' && mo.modelId) lastModel = mo.modelId
        if (typeof mo.providerId === 'string' && mo.providerId) lastProvider = mo.providerId
      }
      if (typeof md.providerID === 'string' && md.providerID) lastProvider = md.providerID
      else if (typeof md.providerId === 'string' && md.providerId) lastProvider = md.providerId
      if (typeof md.variant === 'string' && md.variant) lastEffort = md.variant
      else if (typeof md.thoughtLevel === 'string' && md.thoughtLevel) lastEffort = md.thoughtLevel

      const parts = partsByMsg.get(mid) ?? []
      const textParts: string[] = []
      const thinkParts: string[] = []
      const tools: ToolTrace[] = []
      const fileNames: string[] = []

      for (const p of parts) {
        const ptype = typeof p.type === 'string' ? p.type : ''
        if (ptype === 'text') {
          if (p.ignored === true || p.synthetic === true) continue
          const t = typeof p.text === 'string' ? p.text : ''
          if (t) {
            textParts.push(t)
            if (roleRaw === 'user') buckets.user += estimateTextTokens(t)
            else buckets.assistant += estimateTextTokens(t)
          }
        } else if (ptype === 'reasoning') {
          const t = typeof p.text === 'string' ? p.text : ''
          if (t) {
            thinkParts.push(t)
            buckets.assistant += estimateTextTokens(t)
          }
        } else if (ptype === 'file') {
          const fname = typeof p.filename === 'string' && p.filename ? p.filename : '附件'
          fileNames.push(fname)
        } else if (ptype === 'tool') {
          const toolName = typeof p.tool === 'string' ? p.tool : 'tool'
          const callId = typeof p.callId === 'string' && p.callId ? p.callId : `${mid}-tool-${String(tools.length)}`
          const stateObj = parseJsonSafe(p.state) ?? {}
          const statusRaw = typeof stateObj.status === 'string' ? stateObj.status.toLowerCase() : ''
          const status: ToolTrace['status'] =
            statusRaw === 'error' || statusRaw === 'failed'
              ? 'err'
              : statusRaw === 'running' || statusRaw === 'pending' || statusRaw === 'scheduled'
                ? 'run'
                : 'ok'
          const input = stateObj.input
          const output = stateObj.output ?? stateObj.error ?? ''
          const summary = summarizeToolArgs(toolName, input)
          const outputStr = typeof output === 'string' ? output : output ? JSON.stringify(output) : ''

          buckets.tool_call += estimateTextTokens(toolName) + estimateTextTokens(summary)
          if (outputStr) buckets.tool_result += estimateTextTokens(outputStr)

          const taskUpdate = applyTaskToolCall(latestTasks, toolName, input)
          if (taskUpdate.changed) {
            latestTasks = taskUpdate.tasks
          }

          tools.push({
            id: callId,
            name: toolName,
            status,
            summary,
          })
        }
      }

      // 兜底纯文本消息（若无 part 行但 message.data 直接含 content）
      if (textParts.length === 0 && typeof md.content === 'string' && md.content.trim()) {
        textParts.push(md.content)
        if (roleRaw === 'user') buckets.user += estimateTextTokens(md.content)
        else buckets.assistant += estimateTextTokens(md.content)
      }

      let text = textParts.join('\n').trim()
      if (roleRaw === 'user' && fileNames.length > 0 && !text.includes(fileNames[0])) {
        text = text ? `${text}\n[已附带 ${String(fileNames.length)} 个附件: ${fileNames.join(', ')}]` : `[已附带 ${String(fileNames.length)} 个附件: ${fileNames.join(', ')}]`
      }
      const thinking = thinkParts.join('\n').trim()

      if (!text && !thinking && tools.length === 0) continue

      const msg: ChatMessage = {
        seq: seq++,
        role: roleRaw === 'user' ? 'user' : 'assistant',
        text,
        time,
      }
      if (thinking) msg.thinking = thinking
      if (tools.length > 0) msg.tools = tools
      messages.push(msg)
    }

    // 聚合 model_usage 精确统计（总用量 + 最新一轮上下文占用）
    let stats: SessionStats | null = null
    let context: ContextUsage | null = null
    try {
      const sumRow = db
        .prepare(
          `SELECT
             COALESCE(SUM(input_tokens), 0) AS inp,
             COALESCE(SUM(output_tokens), 0) AS outp,
             COALESCE(SUM(reasoning_tokens), 0) AS reas,
             COALESCE(SUM(cache_read_input_tokens), 0) AS cr,
             COALESCE(SUM(cache_creation_input_tokens), 0) AS cw,
             COALESCE(SUM(tool_call_count), 0) AS tc,
             COUNT(*) AS turns
           FROM model_usage
           WHERE session_id = ?`,
        )
        .get(rawId) as Record<string, unknown> | undefined

      const lastRow = db
        .prepare(
          `SELECT provider_id, model_id, variant, input_tokens, output_tokens, reasoning_tokens,
                  cache_read_input_tokens, cache_creation_input_tokens, computed_total_tokens
           FROM model_usage
           WHERE session_id = ?
           ORDER BY started_at DESC
           LIMIT 1`,
        )
        .get(rawId) as Record<string, unknown> | undefined

      if (lastRow) {
        if (typeof lastRow.model_id === 'string' && lastRow.model_id.trim()) lastModel = lastRow.model_id.trim()
        if (typeof lastRow.provider_id === 'string' && lastRow.provider_id.trim()) lastProvider = lastRow.provider_id.trim()
        if (typeof lastRow.variant === 'string' && lastRow.variant.trim()) lastEffort = lastRow.variant.trim()

        const latestUsed =
          Number(lastRow.input_tokens ?? 0)
          + Number(lastRow.cache_read_input_tokens ?? 0)
          + Number(lastRow.cache_creation_input_tokens ?? 0)
          + Number(lastRow.output_tokens ?? 0)
        const fallbackUsed = Number(lastRow.computed_total_tokens ?? 0)
        const usedTokens = latestUsed > 0 ? latestUsed : fallbackUsed
        if (usedTokens > 0) {
          context = buildContextUsage(usedTokens, lastModel || 'glm-5.3', buckets)
        }
      }

      if (sumRow && Number(sumRow.turns ?? 0) > 0) {
        const turns = Number(sumRow.turns ?? 0)
        stats = {
          turns,
          steps: turns,
          toolCalls: Number(sumRow.tc ?? 0),
          tokens: {
            uncachedInputTokens: Number(sumRow.inp ?? 0),
            outputTokens: Number(sumRow.outp ?? 0) + Number(sumRow.reas ?? 0),
            cacheReadTokens: Number(sumRow.cr ?? 0),
            cacheWriteTokens: Number(sumRow.cw ?? 0),
          },
        }
      }
    } catch {
      // ignore usage query failure
    }

    let preview = ''
    for (let i = messages.length - 1; i >= 0; i--) {
      if (messages[i].text.trim()) {
        preview = formatSnippet(messages[i].text, 140)
        break
      }
    }

    const cwd = (typeof sRow.path === 'string' && sRow.path.trim()) || (typeof sRow.directory === 'string' ? sRow.directory.trim() : '')
    const title = typeof sRow.title === 'string' && sRow.title.trim() ? sRow.title.trim() : 'ZCode 会话'
    const updatedAt = typeof sRow.time_updated === 'number' ? sRow.time_updated : Date.now()

    return {
      rawId,
      title,
      cwd,
      updatedAt,
      messages,
      total: messages.length,
      model: lastModel,
      provider: lastProvider,
      reasoningEffort: lastEffort,
      tasks: latestTasks,
      context,
      stats,
      preview,
    }
  } catch {
    return null
  } finally {
    try {
      db?.close()
    } catch {
      // ignore
    }
  }
}
