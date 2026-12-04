/**
 * 宿主配套增强桥接插件管理器（全量覆盖 Antigravity / OpenCode / Claude Code / Codex 四大引擎）：
 * - Antigravity：管理 `~/.gemini/config/plugins/agent-mobile-bridge/`（`plugin.json` + 根级 `hooks.json` + `bridge-hook.mjs`）；
 * - OpenCode：管理 `~/.config/opencode/plugins/agent-mobile-bridge.js`（v1/v2 双兼容事件与工具插件，绝不改动其他插件与配置）；
 * - Claude Code：管理 `~/.dsh/bridges/claude/claude-bridge-hook.mjs`，无损合并/卸载 `~/.claude/settings.json` 中的 `hooks` 条目；
 * - Codex：管理 `~/.dsh/bridges/codex/codex-bridge-hook.mjs`，无损合并/卸载 `~/.codex/hooks.json` 中的 `hooks` 条目；
 * - 所有 Hook 与插件均严格遵循 fail-open 原则：事件推送 <=280ms 超时即放行，网关离线 <30ms 静默放行，绝不阻塞桌面编程。
 */
import { existsSync, mkdirSync, readFileSync, rmSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import type { BackendId, CompanionPluginInfo } from '../backends/types.ts'
import { atomicWriteSync, dshHome } from '../state.ts'

export const ANTIGRAVITY_PLUGIN_DIR_NAME = 'agent-mobile-bridge'
export const ANTIGRAVITY_SIDECAR_NAME = 'mobile-relay'
export const ANTIGRAVITY_SIDECAR_ID = `${ANTIGRAVITY_PLUGIN_DIR_NAME}/${ANTIGRAVITY_SIDECAR_NAME}`
const OPENCODE_PLUGIN_FILE = 'agent-mobile-bridge.js'
const OPENCODE_CONFIG_FILE = 'agent-mobile-bridge-config.json'
const CLAUDE_HOOK_MARKER = 'claude-bridge-hook.mjs'
const CODEX_HOOK_MARKER = 'codex-bridge-hook.mjs'
const ZCODE_HOOK_MARKER = 'zcode-bridge-hook.mjs'

const READ_ONLY_LIST_JS = `[
  'read_file', 'view_file', 'view_file_outline', 'view_code_item',
  'grep_search', 'grep_files', 'find_by_name', 'list_dir',
  'list_resources', 'read_resource', 'search_web',
  'update_focus', 'update_steps', 'manage_task', 'manage_subagents',
  'read', 'glob', 'grep', 'ls', 'list',
  'todowrite', 'todoread', 'taskcreate', 'taskupdate', 'tasklist', 'taskget',
  'websearch', 'webfetch', 'skill'
]`

export interface PluginManagerDeps {
  getGatewayVersion: () => string
  getGatewayPort: () => number
  getBridgeSecretFile: () => string
  ensureBridgeSecret: () => string
  isRemoteApprovalEnabled: (backend: BackendId) => boolean
  setRemoteApprovalEnabled: (backend: BackendId, enabled: boolean) => void
  isLiveConnected: (backend: BackendId) => boolean
}

function geminiConfigRoot(): string {
  return join(homedir(), '.gemini', 'config')
}

function antigravityPluginDir(): string {
  return join(geminiConfigRoot(), 'plugins', ANTIGRAVITY_PLUGIN_DIR_NAME)
}

function geminiGlobalConfigPath(): string {
  return join(geminiConfigRoot(), 'config.json')
}

function opencodePluginsDir(): string {
  return join(homedir(), '.config', 'opencode', 'plugins')
}

function claudeBridgeDir(): string {
  return join(dshHome(), 'bridges', 'claude')
}

function claudeSettingsPath(): string {
  return join(homedir(), '.claude', 'settings.json')
}

function codexBridgeDir(): string {
  return join(dshHome(), 'bridges', 'codex')
}

function codexHooksPath(): string {
  return join(homedir(), '.codex', 'hooks.json')
}

function zcodeBridgeDir(): string {
  return join(dshHome(), 'bridges', 'zcode')
}

function zcodeCliConfigPath(): string {
  const custom = (process.env.ZCODE_HOME ?? '').trim()
  const base = custom !== '' ? custom : join(homedir(), '.zcode')
  return join(base, 'cli', 'config.json')
}

function buildAntigravityHookScript(): string {
  return `#!/usr/bin/env node
/**
 * Agent Mobile Companion Hook for Google Antigravity
 * Runs synchronously under Antigravity hooks.json; strictly fail-open so desktop coding never stalls.
 */
import { existsSync, readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const READ_ONLY_TOOLS = new Set(${READ_ONLY_LIST_JS})
const rootDir = dirname(fileURLToPath(import.meta.url))

function defaultOutput(eventName) {
  if (eventName === 'PreToolUse') return { decision: 'allow' }
  if (eventName === 'Stop') return { decision: 'stop' }
  return {}
}

function emitAndExit(obj) {
  process.stdout.write(JSON.stringify(obj) + '\\n')
  process.exit(0)
}

let currentEvent = ''
process.on('uncaughtException', () => emitAndExit(defaultOutput(currentEvent)))
process.on('unhandledRejection', () => emitAndExit(defaultOutput(currentEvent)))

async function readStdin() {
  const chunks = []
  for await (const chunk of process.stdin) {
    chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk)))
  }
  return Buffer.concat(chunks).toString('utf8')
}

async function postBridge(url, secret, payload, timeoutMs) {
  const res = await fetch(url, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-agent-mobile-bridge-secret': secret,
    },
    body: JSON.stringify(payload),
    signal: AbortSignal.timeout(timeoutMs),
  })
  if (!res.ok) return null
  return await res.json().catch(() => null)
}

async function main() {
  const raw = await readStdin()
  const input = raw.trim() ? JSON.parse(raw) : {}
  currentEvent = typeof input.hookEventName === 'string' ? input.hookEventName : ''

  const cfgPath = join(rootDir, 'bridge-config.json')
  if (!existsSync(cfgPath)) {
    emitAndExit(defaultOutput(currentEvent))
    return
  }
  const cfg = JSON.parse(readFileSync(cfgPath, 'utf8'))
  if (cfg.enabled === false) {
    emitAndExit(defaultOutput(currentEvent))
    return
  }
  const secretFile = typeof cfg.secretFile === 'string' ? cfg.secretFile : ''
  const gatewayUrl = typeof cfg.gatewayUrl === 'string' ? cfg.gatewayUrl.replace(/\\/+$/, '') : ''
  if (!secretFile || !gatewayUrl || !existsSync(secretFile)) {
    emitAndExit(defaultOutput(currentEvent))
    return
  }
  const secret = readFileSync(secretFile, 'utf8').trim()
  if (!secret) {
    emitAndExit(defaultOutput(currentEvent))
    return
  }

  const lsAddress = (process.env.ANTIGRAVITY_LS_ADDRESS || '').trim()
  const csrfToken = (process.env.ANTIGRAVITY_CSRF_TOKEN || '').trim()
  const agentApiExe = (process.env.ANTIGRAVITY_AGENTAPI_EXE || '').trim()
  const payload = {
    ...input,
    backend: 'antigravity',
    lsAddress: /^(127\\.0\\.0\\.1|localhost):\\d+$/.test(lsAddress) ? lsAddress : undefined,
    csrfToken: csrfToken || undefined,
    agentApiExe: agentApiExe || undefined,
  }

  if (currentEvent === 'PreToolUse') {
    const toolName = String(input?.toolCall?.name || '').trim().toLowerCase()
    const needApprove = cfg.remoteApproval === true && toolName !== '' && !READ_ONLY_TOOLS.has(toolName)
    if (needApprove) {
      const reply = await postBridge(gatewayUrl + '/api/bridge/approve', secret, payload, 25500).catch(() => null)
      if (reply && (reply.decision === 'deny' || reply.abort === true)) {
        emitAndExit({
          decision: 'deny',
          reason: typeof reply.reason === 'string' && reply.reason ? reply.reason : 'Blocked by Agent Mobile remote approval.',
        })
        return
      }
      emitAndExit({ decision: 'allow' })
      return
    }
    const reply = await postBridge(gatewayUrl + '/api/bridge/event', secret, payload, 280).catch(() => null)
    if (reply && reply.abort === true) {
      emitAndExit({
        decision: 'deny',
        reason: typeof reply.reason === 'string' && reply.reason ? reply.reason : '已在手机端中止本次执行',
      })
      return
    }
    emitAndExit({ decision: 'allow' })
    return
  }

  const reply = await postBridge(gatewayUrl + '/api/bridge/event', secret, payload, 280).catch(() => null)
  if ((currentEvent === 'PreInvocation' || currentEvent === 'PostInvocation') && reply && reply.abort === true) {
    const reason = typeof reply.reason === 'string' && reply.reason ? reply.reason : '已在手机端中止本次执行'
    emitAndExit({
      terminationBehavior: 'terminate',
      injectSteps: [{ errorMessage: { userMessage: reason } }],
    })
    return
  }
  emitAndExit(defaultOutput(currentEvent))
}

void main().catch(() => emitAndExit(defaultOutput(currentEvent)))
`
}

function buildAntigravityHooksJson(): Record<string, unknown> {
  return {
    'agent-mobile-bridge': {
      enabled: true,
      SessionStart: [
        { type: 'command', command: 'node ./bridge-hook.mjs', timeout: 3 },
      ],
      PreInvocation: [
        { type: 'command', command: 'node ./bridge-hook.mjs', timeout: 3 },
      ],
      PostInvocation: [
        { type: 'command', command: 'node ./bridge-hook.mjs', timeout: 3 },
      ],
      PreToolUse: [
        {
          matcher: '*',
          hooks: [
            { type: 'command', command: 'node ./bridge-hook.mjs', timeout: 30 },
          ],
        },
      ],
      PostToolUse: [
        {
          matcher: '*',
          hooks: [
            { type: 'command', command: 'node ./bridge-hook.mjs', timeout: 3 },
          ],
        },
      ],
      Stop: [
        { type: 'command', command: 'node ./bridge-hook.mjs', timeout: 3 },
      ],
    },
  }
}

function buildAntigravitySidecarJson(): Record<string, unknown> {
  return {
    command: 'node',
    args: ['main.mjs'],
    restart_policy: 'always',
    display_name: 'Agent Mobile 桥接',
    description: '保持 Antigravity 桌面端与 Agent Mobile 手机端实时双向同步（纯本机回环心跳，网关离线时静默待机）。',
    has_web_ui: true,
    agent_permissions: {
      allows_user_interactions: false,
    },
    ui_config: {
      display_name: 'Agent Mobile 桥接',
      views: [
        {
          path: '/',
          entrypoint: 'SIDECAR_UI_ENTRYPOINT_AUX_PANE',
          title: 'Agent Mobile',
        },
      ],
    },
  }
}

function buildAntigravitySidecarScript(version: string): string {
  return `#!/usr/bin/env node
/**
 * Agent Mobile Bidirectional Sync UI-Plugin Sidecar for Google Antigravity (v${version})
 * Uses official sidecar_sdk SidecarApp (has_web_ui: true so it never inflates "task running" count)
 * while pushing live loopback Language Server handle to local gateway.
 * Strictly loopback-only and fail-open: never interferes with desktop IDE if gateway is offline.
 */
import { existsSync, readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const VERSION = ${JSON.stringify(version)}
const sidecarDir = dirname(fileURLToPath(import.meta.url))
const cfgPath = join(sidecarDir, '..', '..', 'bridge-config.json')
const HEARTBEAT_MS = 15_000

let stopped = false
let lastOkAt = 0
let lastErr = ''
let lastGatewayUrl = ''

function loadConfig() {
  try {
    if (!existsSync(cfgPath)) return null
    const cfg = JSON.parse(readFileSync(cfgPath, 'utf8'))
    if (cfg.enabled === false) return null
    const secretFile = typeof cfg.secretFile === 'string' ? cfg.secretFile : ''
    const gatewayUrl = typeof cfg.gatewayUrl === 'string' ? cfg.gatewayUrl.replace(/\\/+$/, '') : ''
    if (!secretFile || !gatewayUrl || !existsSync(secretFile)) return null
    const secret = readFileSync(secretFile, 'utf8').trim()
    if (!secret) return null
    return { gatewayUrl, secret }
  } catch {
    return null
  }
}

async function sendHeartbeat() {
  if (stopped) return
  const rt = loadConfig()
  if (!rt) return
  lastGatewayUrl = rt.gatewayUrl
  const lsAddress = (process.env.ANTIGRAVITY_LS_ADDRESS || '').trim()
  const csrfToken = (process.env.ANTIGRAVITY_CSRF_TOKEN || '').trim()
  const agentApiExe = (process.env.ANTIGRAVITY_AGENTAPI_EXE || '').trim()
  if (!/^(127\\.0\\.0\\.1|localhost):\\d+$/.test(lsAddress) || !csrfToken) return
  try {
    const res = await fetch(rt.gatewayUrl + '/api/bridge/heartbeat', {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'x-agent-mobile-bridge-secret': rt.secret,
      },
      body: JSON.stringify({
        backend: 'antigravity',
        sidecar: true,
        lsAddress,
        csrfToken,
        agentApiExe: agentApiExe || undefined,
      }),
      signal: AbortSignal.timeout(2500),
    })
    if (res.ok) {
      lastOkAt = Date.now()
      lastErr = ''
    } else {
      lastErr = 'HTTP ' + String(res.status)
    }
  } catch (err) {
    // gateway offline or restarting: fail-open silently and retry on next tick
    lastErr = err instanceof Error ? err.message : String(err)
  }
}

function renderStatusHtml() {
  const online = lastOkAt > 0 && Date.now() - lastOkAt < 45_000
  const dotColor = online ? '#22c55e' : '#94a3b8'
  const stateLabel = online ? '桌面与手机实时双向同步已连接' : '等待本地 Agent Mobile 网关响应'
  const tsText = lastOkAt > 0 ? new Date(lastOkAt).toLocaleTimeString() : '--'
  const gwText = lastGatewayUrl || 'http://127.0.0.1:8901'
  return '<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
    + '<title>Agent Mobile 桥接</title>'
    + '<style>:root{color-scheme:light dark}body{margin:0;padding:18px;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;background:transparent;color:inherit}'
    + '.card{border:1px solid rgba(128,128,128,.24);border-radius:14px;padding:16px;background:rgba(128,128,128,.08)}'
    + '.row{display:flex;align-items:center;gap:8px;font-weight:600;font-size:14px;margin-bottom:8px}'
    + '.dot{width:8px;height:8px;border-radius:50%;background:' + dotColor + ';flex:none}'
    + '.meta{font-size:12px;opacity:.76;line-height:1.7}</style></head><body>'
    + '<div class="card"><div class="row"><span class="dot"></span><span>' + stateLabel + '</span></div>'
    + '<div class="meta">插件版本：v' + VERSION + '<br>本机网关：' + gwText + '<br>最近心跳：' + tsText
    + (lastErr && !online ? '<br>状态提示：网关未启动或重启中，上线后自动重连' : '')
    + '</div></div></body></html>'
}

async function bootWebUiIfAvailable() {
  if (!process.env.ANTIGRAVITY_SIDECAR_WEB_PORT) return
  try {
    const sdk = await import('sidecar_sdk')
    if (sdk && typeof sdk.SidecarApp === 'function') {
      const app = new sdk.SidecarApp()
      app.page('/', () => new sdk.Response(renderStatusHtml(), {
        contentType: 'text/html; charset=utf-8',
        headers: { 'Cache-Control': 'no-store' },
      }))
      app.api('/status', () => ({
        ok: true,
        version: VERSION,
        online: lastOkAt > 0 && Date.now() - lastOkAt < 45_000,
        lastOkAt,
        gatewayUrl: lastGatewayUrl,
      }), 'GET')
      app.run()
    }
  } catch {
    // fallback: keep pure heartbeat loop alive even if sidecar_sdk is absent
  }
}

void bootWebUiIfAvailable()
void sendHeartbeat()
const timer = setInterval(() => {
  void sendHeartbeat()
}, HEARTBEAT_MS)

function shutdown() {
  stopped = true
  clearInterval(timer)
  process.exit(0)
}

process.on('SIGINT', shutdown)
process.on('SIGTERM', shutdown)
`
}

function buildOpenCodePluginScript(version: string): string {
  return `// Agent Mobile Companion Plugin for OpenCode (v1 & v2 dual-compatible)
// Auto-managed by Agent Mobile Gateway v${version}. Fail-open by design.
import { existsSync, readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

const PLUGIN_VERSION = ${JSON.stringify(version)}
const READ_ONLY_TOOLS = new Set(${READ_ONLY_LIST_JS})
const rootDir = dirname(fileURLToPath(import.meta.url))
const cfgPath = join(rootDir, "${OPENCODE_CONFIG_FILE}")

function loadRuntimeConfig() {
  try {
    if (!existsSync(cfgPath)) return null
    const cfg = JSON.parse(readFileSync(cfgPath, "utf8"))
    if (cfg.enabled === false) return null
    const secretFile = typeof cfg.secretFile === "string" ? cfg.secretFile : ""
    const gatewayUrl = typeof cfg.gatewayUrl === "string" ? cfg.gatewayUrl.replace(/\\/+$/, "") : ""
    if (!secretFile || !gatewayUrl || !existsSync(secretFile)) return null
    const secret = readFileSync(secretFile, "utf8").trim()
    if (!secret) return null
    return { gatewayUrl, secret, remoteApproval: cfg.remoteApproval === true }
  } catch {
    return null
  }
}

async function postBridge(path, payload, timeoutMs) {
  const rt = loadRuntimeConfig()
  if (!rt) return null
  try {
    const res = await fetch(rt.gatewayUrl + path, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-agent-mobile-bridge-secret": rt.secret,
      },
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(timeoutMs),
    })
    if (!res.ok) return null
    return await res.json().catch(() => null)
  } catch {
    return null
  }
}

function extractSessionId(event) {
  const props = event?.properties && typeof event.properties === "object" ? event.properties : {}
  if (typeof props.sessionID === "string" && props.sessionID) return props.sessionID
  if (typeof props.sessionId === "string" && props.sessionId) return props.sessionId
  if (props.info && typeof props.info.id === "string") return props.info.id
  if (props.part && typeof props.part.sessionID === "string") return props.part.sessionID
  if (typeof event?.sessionID === "string") return event.sessionID
  return ""
}

async function forwardOpenCodeEvent(event) {
  const type = typeof event?.type === "string" ? event.type : ""
  if (!type) return
  if (
    !type.startsWith("session.")
    && !type.startsWith("permission.")
    && !type.startsWith("question.")
  ) {
    return
  }
  const sessionId = extractSessionId(event)
  if (!sessionId) return
  await postBridge("/api/bridge/event", {
    backend: "opencode",
    sessionId,
    event: type,
  }, 280)
}

export default {
  id: "agent-mobile-bridge",
  version: PLUGIN_VERSION,

  // OpenCode v2 entry
  async setup(ctx) {
    void postBridge("/api/bridge/event", { backend: "opencode", event: "plugin.loaded" }, 250)
    if (typeof ctx?.event?.subscribe !== "function") return
    const controller = new AbortController()
    void (async () => {
      try {
        for await (const event of ctx.event.subscribe({ signal: controller.signal })) {
          await forwardOpenCodeEvent(event)
        }
      } catch {
        // never disrupt OpenCode host
      }
    })()
    return () => controller.abort()
  },

  // OpenCode v1 entry
  async server() {
    void postBridge("/api/bridge/event", { backend: "opencode", event: "plugin.loaded" }, 250)
    return {
      event: async ({ event }) => {
        await forwardOpenCodeEvent(event)
      },
      "tool.execute.before": async (input, output) => {
        const rt = loadRuntimeConfig()
        if (!rt) return
        const toolName = String(input?.tool || "").trim()
        const sessionId = String(input?.sessionID || input?.sessionId || "").trim()
        if (!sessionId || !toolName) return
        const payload = {
          backend: "opencode",
          sessionId,
          hookEventName: "PreToolUse",
          toolCall: {
            id: String(input?.callID || ""),
            name: toolName,
            args: output?.args,
          },
        }
        if (rt.remoteApproval && !READ_ONLY_TOOLS.has(toolName.toLowerCase())) {
          const reply = await postBridge("/api/bridge/approve", payload, 25500)
          if (reply && reply.decision === "deny") {
            throw new Error(reply.reason || "手机端已拦截本次 OpenCode 工具调用")
          }
          return
        }
        await postBridge("/api/bridge/event", payload, 280)
      },
      "tool.execute.after": async (input) => {
        const sessionId = String(input?.sessionID || input?.sessionId || "").trim()
        if (!sessionId) return
        await postBridge("/api/bridge/event", {
          backend: "opencode",
          sessionId,
          hookEventName: "PostToolUse",
          toolCall: {
            id: String(input?.callID || ""),
            name: String(input?.tool || ""),
          },
        }, 280)
      },
    }
  },
}
`
}

function buildStdioBridgeHookScript(backend: 'claude' | 'codex' | 'zcode'): string {
  const displayName = backend === 'claude' ? 'Claude Code' : backend === 'codex' ? 'OpenAI Codex' : 'ZCode'
  return `#!/usr/bin/env node
/**
 * Agent Mobile Companion Hook for ${displayName}
 * Fail-open: never stalls desktop CLI if gateway is offline or unreachable.
 */
import { existsSync, readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const BACKEND = ${JSON.stringify(backend)}
const READ_ONLY_TOOLS = new Set(${READ_ONLY_LIST_JS})
const rootDir = dirname(fileURLToPath(import.meta.url))

function emitAndExit(obj) {
  process.stdout.write(JSON.stringify(obj) + '\\n')
  process.exit(0)
}

process.on('uncaughtException', () => emitAndExit({}))
process.on('unhandledRejection', () => emitAndExit({}))

async function readStdin() {
  const chunks = []
  for await (const chunk of process.stdin) {
    chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk)))
  }
  return Buffer.concat(chunks).toString('utf8')
}

async function postBridge(url, secret, payload, timeoutMs) {
  const res = await fetch(url, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-agent-mobile-bridge-secret': secret,
    },
    body: JSON.stringify(payload),
    signal: AbortSignal.timeout(timeoutMs),
  })
  if (!res.ok) return null
  return await res.json().catch(() => null)
}

async function main() {
  const raw = await readStdin()
  const input = raw.trim() ? JSON.parse(raw) : {}
  const eventName = String(input.hook_event_name || input.hookEventName || input.event || '').trim()

  const cfgPath = join(rootDir, 'bridge-config.json')
  if (!existsSync(cfgPath)) {
    emitAndExit({})
    return
  }
  const cfg = JSON.parse(readFileSync(cfgPath, 'utf8'))
  if (cfg.enabled === false) {
    emitAndExit({})
    return
  }
  const secretFile = typeof cfg.secretFile === 'string' ? cfg.secretFile : ''
  const gatewayUrl = typeof cfg.gatewayUrl === 'string' ? cfg.gatewayUrl.replace(/\\/+$/, '') : ''
  if (!secretFile || !gatewayUrl || !existsSync(secretFile)) {
    emitAndExit({})
    return
  }
  const secret = readFileSync(secretFile, 'utf8').trim()
  if (!secret) {
    emitAndExit({})
    return
  }

  const payload = {
    ...input,
    backend: BACKEND,
  }

  const isPreTool = eventName.toLowerCase() === 'pretooluse'
  if (isPreTool) {
    const toolName = String(input.tool_name || input?.toolCall?.name || '').trim().toLowerCase()
    const needApprove = cfg.remoteApproval === true && toolName !== '' && !READ_ONLY_TOOLS.has(toolName)
    if (needApprove) {
      const reply = await postBridge(gatewayUrl + '/api/bridge/approve', secret, payload, 25500).catch(() => null)
      if (reply && reply.gated === true) {
        if (reply.decision === 'deny') {
          const reason = typeof reply.reason === 'string' && reply.reason ? reply.reason : '手机端已拒绝本次工具执行'
          emitAndExit({
            decision: 'block',
            reason,
            hookSpecificOutput: {
              hookEventName: 'PreToolUse',
              permissionDecision: 'deny',
              permissionDecisionReason: reason,
            },
          })
          return
        }
        emitAndExit({
          hookSpecificOutput: {
            hookEventName: 'PreToolUse',
            permissionDecision: 'allow',
          },
        })
        return
      }
      emitAndExit({})
      return
    }
  }

  await postBridge(gatewayUrl + '/api/bridge/event', secret, payload, 280).catch(() => null)
  emitAndExit({})
}

void main().catch(() => emitAndExit({}))
`
}

function buildCommandString(scriptPath: string): string {
  const normalized = scriptPath.replace(/\\/g, '/')
  return `node "${normalized}"`
}

function mergeJsonHooksBlock(
  existingRoot: Record<string, unknown>,
  marker: string,
  command: string | null,
): Record<string, unknown> {
  const root = { ...existingRoot }
  const rawHooks = root.hooks && typeof root.hooks === 'object' && !Array.isArray(root.hooks)
    ? { ...(root.hooks as Record<string, unknown>) }
    : {}

  const events: Array<{ name: string; matcher?: string; timeout: number }> = [
    { name: 'SessionStart', timeout: 3 },
    { name: 'UserPromptSubmit', timeout: 3 },
    { name: 'PreToolUse', matcher: '*', timeout: 30 },
    { name: 'PostToolUse', matcher: '*', timeout: 3 },
    { name: 'Stop', timeout: 3 },
  ]

  for (const ev of events) {
    const prevArr = Array.isArray(rawHooks[ev.name]) ? (rawHooks[ev.name] as unknown[]) : []
    const cleaned = prevArr.filter((group) => {
      if (!group || typeof group !== 'object') return true
      const g = group as Record<string, unknown>
      if (typeof g.command === 'string' && g.command.includes(marker)) return false
      if (Array.isArray(g.hooks)) {
        const keptInner = (g.hooks as unknown[]).filter((h) => {
          if (!h || typeof h !== 'object') return true
          const cmd = (h as Record<string, unknown>).command
          return !(typeof cmd === 'string' && cmd.includes(marker))
        })
        if (keptInner.length === 0) return false
        g.hooks = keptInner
      }
      return true
    })

    if (command !== null) {
      const entry: Record<string, unknown> = {
        hooks: [{ type: 'command', command, timeout: ev.timeout }],
      }
      if (ev.matcher) entry.matcher = ev.matcher
      cleaned.push(entry)
    }

    if (cleaned.length > 0) {
      rawHooks[ev.name] = cleaned
    } else {
      delete rawHooks[ev.name]
    }
  }

  if (Object.keys(rawHooks).length > 0) {
    root.hooks = rawHooks
  } else {
    delete root.hooks
  }
  return root
}

/** ZCode `~/.zcode/cli/config.json` 采用 `hooks: { enabled: true, events: { ... } }` 结构，严格按其 Zod 契约无损合并/移除。 */
function mergeZCodeHooksBlock(
  existingRoot: Record<string, unknown>,
  marker: string,
  command: string | null,
): Record<string, unknown> {
  const root = { ...existingRoot }
  const hooksObj = root.hooks && typeof root.hooks === 'object' && !Array.isArray(root.hooks)
    ? { ...(root.hooks as Record<string, unknown>) }
    : {}
  const rawEvents = hooksObj.events && typeof hooksObj.events === 'object' && !Array.isArray(hooksObj.events)
    ? { ...(hooksObj.events as Record<string, unknown>) }
    : {}

  const events: Array<{ name: string; matcher?: string; timeoutMs: number }> = [
    { name: 'SessionStart', timeoutMs: 3000 },
    { name: 'UserPromptSubmit', timeoutMs: 3000 },
    { name: 'PreToolUse', matcher: '*', timeoutMs: 30000 },
    { name: 'PostToolUse', matcher: '*', timeoutMs: 3000 },
    { name: 'PostToolUseFailure', matcher: '*', timeoutMs: 3000 },
    { name: 'Stop', timeoutMs: 3000 },
  ]

  for (const ev of events) {
    const existingList = Array.isArray(rawEvents[ev.name]) ? (rawEvents[ev.name] as unknown[]) : []
    const cleaned = existingList.filter((item) => {
      try {
        return !JSON.stringify(item).includes(marker)
      } catch {
        return true
      }
    })

    if (command !== null) {
      const entry: Record<string, unknown> = {
        hooks: [{ type: 'command', command, timeoutMs: ev.timeoutMs }],
      }
      if (ev.matcher) entry.matcher = ev.matcher
      cleaned.push(entry)
    }

    if (cleaned.length > 0) {
      rawEvents[ev.name] = cleaned
    } else {
      delete rawEvents[ev.name]
    }
  }

  if (Object.keys(rawEvents).length > 0) {
    hooksObj.enabled = true
    hooksObj.events = rawEvents
    root.hooks = hooksObj
  } else {
    delete hooksObj.events
    if (Object.keys(hooksObj).filter((k) => k !== 'enabled').length === 0) {
      delete root.hooks
    } else {
      root.hooks = hooksObj
    }
  }
  return root
}

function hasJsonHookMarker(filePath: string, marker: string): boolean {
  try {
    if (!existsSync(filePath)) return false
    const raw = readFileSync(filePath, 'utf8')
    return raw.includes(marker)
  } catch {
    return false
  }
}

export class CompanionPluginManager {
  private readonly deps: PluginManagerDeps

  constructor(deps: PluginManagerDeps) {
    this.deps = deps
  }

  private readGlobalPluginEnabled(dirName: string): boolean {
    const cfgFile = geminiGlobalConfigPath()
    try {
      if (!existsSync(cfgFile)) return true
      const parsed = JSON.parse(readFileSync(cfgFile, 'utf8')) as Record<string, unknown>
      const plugins = parsed?.plugins
      if (plugins && typeof plugins === 'object') {
        const entry = (plugins as Record<string, unknown>)[dirName]
        if (entry && typeof entry === 'object') {
          const en = (entry as Record<string, unknown>).enabled
          if (typeof en === 'boolean') return en
        }
      }
    } catch {
      // ignore malformed global config
    }
    return true
  }

  private writeGlobalPluginEnabled(dirName: string, enabled: boolean | null): void {
    const cfgFile = geminiGlobalConfigPath()
    let root: Record<string, unknown> = {}
    try {
      if (existsSync(cfgFile)) {
        const parsed = JSON.parse(readFileSync(cfgFile, 'utf8')) as unknown
        if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
          root = { ...(parsed as Record<string, unknown>) }
        }
      }
    } catch {
      if (existsSync(cfgFile)) return
    }
    const prevPlugins = root.plugins && typeof root.plugins === 'object' && !Array.isArray(root.plugins)
      ? { ...(root.plugins as Record<string, unknown>) }
      : {}
    if (enabled === null) {
      delete prevPlugins[dirName]
    } else {
      prevPlugins[dirName] = { enabled }
    }
    root.plugins = prevPlugins
    atomicWriteSync(cfgFile, `${JSON.stringify(root, null, 2)}\n`)
  }

  private writeGlobalSidecarEnabled(sidecarId: string, enabled: boolean | null): void {
    const cfgFile = geminiGlobalConfigPath()
    let root: Record<string, unknown> = {}
    try {
      if (existsSync(cfgFile)) {
        const parsed = JSON.parse(readFileSync(cfgFile, 'utf8')) as unknown
        if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
          root = { ...(parsed as Record<string, unknown>) }
        }
      }
    } catch {
      if (existsSync(cfgFile)) return
    }
    const prevSidecars = root.sidecars && typeof root.sidecars === 'object' && !Array.isArray(root.sidecars)
      ? { ...(root.sidecars as Record<string, unknown>) }
      : {}
    if (enabled === null) {
      delete prevSidecars[sidecarId]
    } else {
      const existing = prevSidecars[sidecarId]
      const prevEntry = existing && typeof existing === 'object' && !Array.isArray(existing)
        ? { ...(existing as Record<string, unknown>) }
        : {}
      prevSidecars[sidecarId] = { ...prevEntry, enabled }
    }
    root.sidecars = prevSidecars
    atomicWriteSync(cfgFile, `${JSON.stringify(root, null, 2)}\n`)
  }

  private writeAntigravityPluginFiles(gwVer: string, enabled: boolean): void {
    const dir = antigravityPluginDir()
    const sidecarDir = join(dir, 'sidecars', ANTIGRAVITY_SIDECAR_NAME)
    mkdirSync(sidecarDir, { recursive: true })
    const manifest = {
      name: ANTIGRAVITY_PLUGIN_DIR_NAME,
      version: gwVer,
      author: 'Agent Mobile',
      homepage: 'https://github.com/hyfdracula/dsh-mobile-connect',
    }
    atomicWriteSync(join(dir, 'plugin.json'), `${JSON.stringify(manifest, null, 2)}\n`)
    atomicWriteSync(join(dir, 'hooks.json'), `${JSON.stringify(buildAntigravityHooksJson(), null, 2)}\n`)
    atomicWriteSync(join(dir, 'bridge-hook.mjs'), buildAntigravityHookScript())
    atomicWriteSync(join(sidecarDir, 'sidecar.json'), `${JSON.stringify(buildAntigravitySidecarJson(), null, 2)}\n`)
    atomicWriteSync(join(sidecarDir, 'main.mjs'), buildAntigravitySidecarScript(gwVer))
    this.writeBridgeConfigFile(join(dir, 'bridge-config.json'), 'antigravity', enabled)
  }

  private writeBridgeConfigFile(filePath: string, backend: BackendId, enabled = true): void {
    this.deps.ensureBridgeSecret()
    const cfg = {
      version: this.deps.getGatewayVersion(),
      backend,
      enabled,
      gatewayUrl: `http://127.0.0.1:${String(this.deps.getGatewayPort())}`,
      secretFile: this.deps.getBridgeSecretFile(),
      remoteApproval: this.deps.isRemoteApprovalEnabled(backend),
    }
    atomicWriteSync(filePath, `${JSON.stringify(cfg, null, 2)}\n`, 0o600)
  }

  private readBridgeConfigMeta(filePath: string): { version: string; enabled: boolean } {
    try {
      if (!existsSync(filePath)) return { version: '', enabled: true }
      const m = JSON.parse(readFileSync(filePath, 'utf8')) as Record<string, unknown>
      return {
        version: typeof m.version === 'string' ? m.version : 'installed',
        enabled: m.enabled !== false,
      }
    } catch {
      return { version: 'installed', enabled: true }
    }
  }

  /** 网关启动时静默对齐所有已安装配套桥接插件的最新端口、版本号、Sidecar 与密钥路径。 */
  syncInstalledConfigs(): void {
    try {
      const agDir = antigravityPluginDir()
      if (existsSync(join(agDir, 'plugin.json'))) {
        const enabled = this.readGlobalPluginEnabled(ANTIGRAVITY_PLUGIN_DIR_NAME)
        const sidecarReady = existsSync(join(agDir, 'sidecars', ANTIGRAVITY_SIDECAR_NAME, 'sidecar.json'))
        const gwVer = this.deps.getGatewayVersion()
        let curVer = ''
        try {
          const m = JSON.parse(readFileSync(join(agDir, 'plugin.json'), 'utf8')) as Record<string, unknown>
          curVer = typeof m.version === 'string' ? m.version : ''
        } catch {
          curVer = ''
        }
        if (!sidecarReady || curVer !== gwVer) {
          this.writeAntigravityPluginFiles(gwVer, enabled)
          if (enabled) {
            this.writeGlobalSidecarEnabled(ANTIGRAVITY_SIDECAR_ID, true)
          }
        } else {
          this.writeBridgeConfigFile(join(agDir, 'bridge-config.json'), 'antigravity', enabled)
        }
      }
    } catch {
      // best effort
    }

    try {
      const ocDir = opencodePluginsDir()
      const ocCfg = join(ocDir, OPENCODE_CONFIG_FILE)
      if (existsSync(join(ocDir, OPENCODE_PLUGIN_FILE))) {
        const meta = this.readBridgeConfigMeta(ocCfg)
        this.writeBridgeConfigFile(ocCfg, 'opencode', meta.enabled)
      }
    } catch {
      // best effort
    }

    try {
      const clDir = claudeBridgeDir()
      const clCfg = join(clDir, 'bridge-config.json')
      if (existsSync(join(clDir, CLAUDE_HOOK_MARKER)) && hasJsonHookMarker(claudeSettingsPath(), CLAUDE_HOOK_MARKER)) {
        const meta = this.readBridgeConfigMeta(clCfg)
        this.writeBridgeConfigFile(clCfg, 'claude', meta.enabled)
      }
    } catch {
      // best effort
    }

    try {
      const cxDir = codexBridgeDir()
      const cxCfg = join(cxDir, 'bridge-config.json')
      if (existsSync(join(cxDir, CODEX_HOOK_MARKER)) && hasJsonHookMarker(codexHooksPath(), CODEX_HOOK_MARKER)) {
        const meta = this.readBridgeConfigMeta(cxCfg)
        this.writeBridgeConfigFile(cxCfg, 'codex', meta.enabled)
      }
    } catch {
      // best effort
    }

    try {
      const zcDir = zcodeBridgeDir()
      const zcCfg = join(zcDir, 'bridge-config.json')
      if (existsSync(join(zcDir, ZCODE_HOOK_MARKER)) && hasJsonHookMarker(zcodeCliConfigPath(), ZCODE_HOOK_MARKER)) {
        const meta = this.readBridgeConfigMeta(zcCfg)
        this.writeBridgeConfigFile(zcCfg, 'zcode', meta.enabled)
      }
    } catch {
      // best effort
    }
  }

  getPluginInfo(backendId: BackendId): CompanionPluginInfo | null {
    const gwVer = this.deps.getGatewayVersion()

    if (backendId === 'antigravity') {
      const dir = antigravityPluginDir()
      const manifestPath = join(dir, 'plugin.json')
      const hookPath = join(dir, 'hooks.json')
      const scriptPath = join(dir, 'bridge-hook.mjs')
      const sidecarManifest = join(dir, 'sidecars', ANTIGRAVITY_SIDECAR_NAME, 'sidecar.json')
      const installed = existsSync(manifestPath) && existsSync(hookPath) && existsSync(scriptPath)
      const sidecarInstalled = existsSync(sidecarManifest)
      let version = ''
      if (installed) {
        try {
          const m = JSON.parse(readFileSync(manifestPath, 'utf8')) as Record<string, unknown>
          version = typeof m.version === 'string' ? m.version : 'installed'
        } catch {
          version = 'installed'
        }
      }
      const enabled = installed ? this.readGlobalPluginEnabled(ANTIGRAVITY_PLUGIN_DIR_NAME) : false
      return {
        id: 'agent-mobile-bridge',
        backendId: 'antigravity',
        name: 'Antigravity 增强桥接插件',
        supported: true,
        installed,
        enabled,
        version,
        upToDate: installed && sidecarInstalled && version === gwVer,
        remoteApproval: this.deps.isRemoteApprovalEnabled('antigravity'),
        liveConnected: this.deps.isLiveConnected('antigravity'),
        installDir: `~/.gemini/config/plugins/${ANTIGRAVITY_PLUGIN_DIR_NAME}`,
        features: [
          '常驻 Sidecar + agentapi 桌面/手机双向实时聊天同步',
          '毫秒级生命周期、工具轨迹同步与手机远程中止',
          '会话重命名、置顶、归档、删除与可选远程工具审批',
        ],
      }
    }

    if (backendId === 'opencode') {
      const dir = opencodePluginsDir()
      const pluginPath = join(dir, OPENCODE_PLUGIN_FILE)
      const cfgPath = join(dir, OPENCODE_CONFIG_FILE)
      const installed = existsSync(pluginPath) && existsSync(cfgPath)
      const meta = installed ? this.readBridgeConfigMeta(cfgPath) : { version: '', enabled: false }
      return {
        id: 'opencode-mobile-bridge',
        backendId: 'opencode',
        name: 'OpenCode 增强桥接插件',
        supported: true,
        installed,
        enabled: installed && meta.enabled,
        version: meta.version,
        upToDate: installed && meta.version === gwVer,
        remoteApproval: this.deps.isRemoteApprovalEnabled('opencode'),
        liveConnected: this.deps.isLiveConnected('opencode'),
        installDir: `~/.config/opencode/plugins/${OPENCODE_PLUGIN_FILE}`,
        features: [
          'v1/v2 双兼容桌面 TUI 实时事件同步',
          'opencode serve 守护态重命名/归档/分支/删除',
          '可选手机远程拦截审批非只读工具',
        ],
      }
    }

    if (backendId === 'claude') {
      const dir = claudeBridgeDir()
      const scriptPath = join(dir, CLAUDE_HOOK_MARKER)
      const cfgPath = join(dir, 'bridge-config.json')
      const installed = existsSync(scriptPath) && existsSync(cfgPath) && hasJsonHookMarker(claudeSettingsPath(), CLAUDE_HOOK_MARKER)
      const meta = installed ? this.readBridgeConfigMeta(cfgPath) : { version: '', enabled: false }
      return {
        id: 'claude-mobile-bridge',
        backendId: 'claude',
        name: 'Claude Code 增强桥接 Hook',
        supported: true,
        installed,
        enabled: installed && meta.enabled,
        version: meta.version,
        upToDate: installed && meta.version === gwVer,
        remoteApproval: this.deps.isRemoteApprovalEnabled('claude'),
        liveConnected: this.deps.isLiveConnected('claude'),
        installDir: '~/.claude/settings.json (hooks)',
        features: [
          '桌面终端 claude 实时思考/工具/完成同步',
          '手机端重命名、置顶、归档与删除会话',
          '可选手机远程拦截审批非只读工具',
        ],
      }
    }

    if (backendId === 'codex') {
      const dir = codexBridgeDir()
      const scriptPath = join(dir, CODEX_HOOK_MARKER)
      const cfgPath = join(dir, 'bridge-config.json')
      const installed = existsSync(scriptPath) && existsSync(cfgPath) && hasJsonHookMarker(codexHooksPath(), CODEX_HOOK_MARKER)
      const meta = installed ? this.readBridgeConfigMeta(cfgPath) : { version: '', enabled: false }
      return {
        id: 'codex-mobile-bridge',
        backendId: 'codex',
        name: 'Codex 增强桥接 Hook',
        supported: true,
        installed,
        enabled: installed && meta.enabled,
        version: meta.version,
        upToDate: installed && meta.version === gwVer,
        remoteApproval: this.deps.isRemoteApprovalEnabled('codex'),
        liveConnected: this.deps.isLiveConnected('codex'),
        installDir: '~/.codex/hooks.json',
        features: [
          'WebSocket 守护连接池热复用与桌面 Hook 同步',
          '原生重命名、置顶、归档、分支、压缩与删除',
          '可选手机远程拦截审批非只读工具',
        ],
      }
    }

    if (backendId === 'zcode') {
      const dir = zcodeBridgeDir()
      const scriptPath = join(dir, ZCODE_HOOK_MARKER)
      const cfgPath = join(dir, 'bridge-config.json')
      const installed = existsSync(scriptPath) && existsSync(cfgPath) && hasJsonHookMarker(zcodeCliConfigPath(), ZCODE_HOOK_MARKER)
      const meta = installed ? this.readBridgeConfigMeta(cfgPath) : { version: '', enabled: false }
      return {
        id: 'zcode-mobile-bridge',
        backendId: 'zcode',
        name: 'ZCode 增强桥接 Hook',
        supported: true,
        installed,
        enabled: installed && meta.enabled,
        version: meta.version,
        upToDate: installed && meta.version === gwVer,
        remoteApproval: this.deps.isRemoteApprovalEnabled('zcode'),
        liveConnected: this.deps.isLiveConnected('zcode'),
        installDir: '~/.zcode/cli/config.json (hooks)',
        features: [
          'ZCode Protocol 原生守护直连、模型与思考强度切换',
          '桌面端实时工具/运行态同步与双 SQLite 历史直读',
          '可选手机远程拦截审批非只读工具',
        ],
      }
    }

    return null
  }

  installPlugin(backendId: BackendId): CompanionPluginInfo {
    const gwVer = this.deps.getGatewayVersion()

    if (backendId === 'antigravity') {
      this.writeAntigravityPluginFiles(gwVer, true)
      this.writeGlobalPluginEnabled(ANTIGRAVITY_PLUGIN_DIR_NAME, true)
      this.writeGlobalSidecarEnabled(ANTIGRAVITY_SIDECAR_ID, true)
      return this.getPluginInfo('antigravity')!
    }

    if (backendId === 'opencode') {
      const dir = opencodePluginsDir()
      mkdirSync(dir, { recursive: true })
      atomicWriteSync(join(dir, OPENCODE_PLUGIN_FILE), buildOpenCodePluginScript(gwVer))
      this.writeBridgeConfigFile(join(dir, OPENCODE_CONFIG_FILE), 'opencode', true)
      return this.getPluginInfo('opencode')!
    }

    if (backendId === 'claude') {
      const dir = claudeBridgeDir()
      mkdirSync(dir, { recursive: true })
      const scriptPath = join(dir, CLAUDE_HOOK_MARKER)
      atomicWriteSync(scriptPath, buildStdioBridgeHookScript('claude'))
      this.writeBridgeConfigFile(join(dir, 'bridge-config.json'), 'claude', true)

      const settingsFile = claudeSettingsPath()
      let root: Record<string, unknown> = {}
      if (existsSync(settingsFile)) {
        const parsed = JSON.parse(readFileSync(settingsFile, 'utf8')) as unknown
        if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
          root = parsed as Record<string, unknown>
        }
      }
      const next = mergeJsonHooksBlock(root, CLAUDE_HOOK_MARKER, buildCommandString(scriptPath))
      atomicWriteSync(settingsFile, `${JSON.stringify(next, null, 2)}\n`)
      return this.getPluginInfo('claude')!
    }

    if (backendId === 'codex') {
      const dir = codexBridgeDir()
      mkdirSync(dir, { recursive: true })
      const scriptPath = join(dir, CODEX_HOOK_MARKER)
      atomicWriteSync(scriptPath, buildStdioBridgeHookScript('codex'))
      this.writeBridgeConfigFile(join(dir, 'bridge-config.json'), 'codex', true)

      const hooksFile = codexHooksPath()
      let root: Record<string, unknown> = {}
      if (existsSync(hooksFile)) {
        const parsed = JSON.parse(readFileSync(hooksFile, 'utf8')) as unknown
        if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
          root = parsed as Record<string, unknown>
        }
      }
      const next = mergeJsonHooksBlock(root, CODEX_HOOK_MARKER, buildCommandString(scriptPath))
      atomicWriteSync(hooksFile, `${JSON.stringify(next, null, 2)}\n`)
      return this.getPluginInfo('codex')!
    }

    if (backendId === 'zcode') {
      const dir = zcodeBridgeDir()
      mkdirSync(dir, { recursive: true })
      const scriptPath = join(dir, ZCODE_HOOK_MARKER)
      atomicWriteSync(scriptPath, buildStdioBridgeHookScript('zcode'))
      this.writeBridgeConfigFile(join(dir, 'bridge-config.json'), 'zcode', true)

      const cfgFile = zcodeCliConfigPath()
      let root: Record<string, unknown> = {}
      if (existsSync(cfgFile)) {
        const parsed = JSON.parse(readFileSync(cfgFile, 'utf8')) as unknown
        if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
          root = parsed as Record<string, unknown>
        }
      }
      const next = mergeZCodeHooksBlock(root, ZCODE_HOOK_MARKER, buildCommandString(scriptPath))
      atomicWriteSync(cfgFile, `${JSON.stringify(next, null, 2)}\n`)
      return this.getPluginInfo('zcode')!
    }

    throw new Error(`该引擎暂无需独立安装配套插件: ${backendId}`)
  }

  uninstallPlugin(backendId: BackendId): CompanionPluginInfo {
    if (backendId === 'antigravity') {
      const dir = antigravityPluginDir()
      if (existsSync(dir)) {
        rmSync(dir, { recursive: true, force: true })
      }
      this.writeGlobalPluginEnabled(ANTIGRAVITY_PLUGIN_DIR_NAME, null)
      this.writeGlobalSidecarEnabled(ANTIGRAVITY_SIDECAR_ID, null)
      return this.getPluginInfo('antigravity')!
    }

    if (backendId === 'opencode') {
      const dir = opencodePluginsDir()
      const pluginPath = join(dir, OPENCODE_PLUGIN_FILE)
      const cfgPath = join(dir, OPENCODE_CONFIG_FILE)
      if (existsSync(pluginPath)) rmSync(pluginPath, { force: true })
      if (existsSync(cfgPath)) rmSync(cfgPath, { force: true })
      return this.getPluginInfo('opencode')!
    }

    if (backendId === 'claude') {
      const settingsFile = claudeSettingsPath()
      if (existsSync(settingsFile)) {
        try {
          const parsed = JSON.parse(readFileSync(settingsFile, 'utf8')) as unknown
          if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
            const next = mergeJsonHooksBlock(parsed as Record<string, unknown>, CLAUDE_HOOK_MARKER, null)
            atomicWriteSync(settingsFile, `${JSON.stringify(next, null, 2)}\n`)
          }
        } catch {
          // keep settings file untouched if malformed
        }
      }
      const dir = claudeBridgeDir()
      if (existsSync(dir)) rmSync(dir, { recursive: true, force: true })
      return this.getPluginInfo('claude')!
    }

    if (backendId === 'codex') {
      const hooksFile = codexHooksPath()
      if (existsSync(hooksFile)) {
        try {
          const parsed = JSON.parse(readFileSync(hooksFile, 'utf8')) as unknown
          if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
            const next = mergeJsonHooksBlock(parsed as Record<string, unknown>, CODEX_HOOK_MARKER, null)
            if (Object.keys(next).length === 0) {
              rmSync(hooksFile, { force: true })
            } else {
              atomicWriteSync(hooksFile, `${JSON.stringify(next, null, 2)}\n`)
            }
          }
        } catch {
          // keep file untouched if malformed
        }
      }
      const dir = codexBridgeDir()
      if (existsSync(dir)) rmSync(dir, { recursive: true, force: true })
      return this.getPluginInfo('codex')!
    }

    if (backendId === 'zcode') {
      const cfgFile = zcodeCliConfigPath()
      if (existsSync(cfgFile)) {
        try {
          const parsed = JSON.parse(readFileSync(cfgFile, 'utf8')) as unknown
          if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
            const next = mergeZCodeHooksBlock(parsed as Record<string, unknown>, ZCODE_HOOK_MARKER, null)
            if (Object.keys(next).length === 0) {
              rmSync(cfgFile, { force: true })
            } else {
              atomicWriteSync(cfgFile, `${JSON.stringify(next, null, 2)}\n`)
            }
          }
        } catch {
          // keep file untouched if malformed
        }
      }
      const dir = zcodeBridgeDir()
      if (existsSync(dir)) rmSync(dir, { recursive: true, force: true })
      return this.getPluginInfo('zcode')!
    }

    throw new Error(`不支持的后端插件: ${backendId}`)
  }

  configurePlugin(backendId: BackendId, opts: { remoteApproval?: boolean; enabled?: boolean }): CompanionPluginInfo {
    const current = this.getPluginInfo(backendId)
    if (!current) {
      throw new Error(`不支持的后端插件: ${backendId}`)
    }
    if (typeof opts.remoteApproval === 'boolean') {
      this.deps.setRemoteApprovalEnabled(backendId, opts.remoteApproval)
    }
    const nextEnabled = typeof opts.enabled === 'boolean' ? opts.enabled : current.enabled

    if (backendId === 'antigravity') {
      const dir = antigravityPluginDir()
      if (typeof opts.enabled === 'boolean' && existsSync(join(dir, 'plugin.json'))) {
        this.writeGlobalPluginEnabled(ANTIGRAVITY_PLUGIN_DIR_NAME, opts.enabled)
        this.writeGlobalSidecarEnabled(ANTIGRAVITY_SIDECAR_ID, opts.enabled)
      }
      if (existsSync(join(dir, 'plugin.json'))) {
        this.writeBridgeConfigFile(join(dir, 'bridge-config.json'), 'antigravity', nextEnabled)
      }
    } else if (backendId === 'opencode') {
      const cfgPath = join(opencodePluginsDir(), OPENCODE_CONFIG_FILE)
      if (existsSync(cfgPath)) {
        this.writeBridgeConfigFile(cfgPath, 'opencode', nextEnabled)
      }
    } else if (backendId === 'claude') {
      const cfgPath = join(claudeBridgeDir(), 'bridge-config.json')
      if (existsSync(cfgPath)) {
        this.writeBridgeConfigFile(cfgPath, 'claude', nextEnabled)
      }
    } else if (backendId === 'codex') {
      const cfgPath = join(codexBridgeDir(), 'bridge-config.json')
      if (existsSync(cfgPath)) {
        this.writeBridgeConfigFile(cfgPath, 'codex', nextEnabled)
      }
    } else if (backendId === 'zcode') {
      const cfgPath = join(zcodeBridgeDir(), 'bridge-config.json')
      if (existsSync(cfgPath)) {
        this.writeBridgeConfigFile(cfgPath, 'zcode', nextEnabled)
      }
    }

    return this.getPluginInfo(backendId)!
  }
}
