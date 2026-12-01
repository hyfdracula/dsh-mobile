/**
 * 通用自定义 ACP 引擎驱动与常见 ACP 智能体预设模板：
 * - 允许用户填写任意支持 ACP v1（JSON-RPC 2.0 over stdio）的 CLI 命令与参数零代码接入；
 * - 内置 Gemini CLI / Qwen Code / Goose / Kimi CLI 等一键模板。
 */
import { AcpSessionBackend, type AcpCliSpec } from './acp-backend.ts'
import { resolveCustomExecutable } from './process-util.ts'
import type {
  AcpAgentTemplate,
  BackendCapabilities,
  CustomAcpBackendSpec,
} from './types.ts'

export const CUSTOM_ACP_CAPABILITIES: BackendCapabilities = {
  listExistingSessions: true,
  historyReplay: true,
  streamDelta: true,
  approval: true,
  abort: true,
  images: true,
  files: false,
  modelSwitch: true,
  reasoningEffort: false,
  planMode: false,
  goalMode: false,
  compact: false,
  fork: false,
  archivePin: false,
  webConsole: false,
  renameSession: false,
  deleteSession: false,
}

export const ACP_AGENT_TEMPLATES: readonly AcpAgentTemplate[] = [
  {
    id: 'gemini',
    label: 'Gemini CLI',
    command: 'gemini',
    args: ['--experimental-acp'],
    autoApprove: false,
    description: 'Google Gemini 终端编程智能体（ACP 模式）',
  },
  {
    id: 'qwen',
    label: 'Qwen Code',
    command: 'qwen',
    args: ['--acp'],
    autoApprove: false,
    description: '通义千问终端编程智能体（ACP 模式）',
  },
  {
    id: 'goose',
    label: 'Goose',
    command: 'goose',
    args: ['acp'],
    autoApprove: false,
    description: 'Block Goose 自主工程智能体（goose acp）',
  },
  {
    id: 'kimi',
    label: 'Kimi CLI',
    command: 'kimi',
    args: ['acp'],
    autoApprove: false,
    description: 'Moonshot Kimi 终端编程智能体（kimi acp）',
  },
]

export function parseCliArgsInput(raw: unknown): string[] {
  if (Array.isArray(raw)) {
    return raw
      .map((x) => (typeof x === 'string' ? x.trim() : ''))
      .filter((x) => x.length > 0 && !x.includes('\0'))
      .slice(0, 24)
  }
  if (typeof raw !== 'string') return []
  const out: string[] = []
  const re = /"([^"]*)"|'([^']*)'|(\S+)/g
  let m: RegExpExecArray | null
  while ((m = re.exec(raw)) !== null) {
    const token = (m[1] ?? m[2] ?? m[3] ?? '').trim()
    if (token && !token.includes('\0')) {
      out.push(token)
      if (out.length >= 24) break
    }
  }
  return out
}

export class CustomAcpBackend extends AcpSessionBackend {
  readonly id: string
  readonly label: string
  readonly kind = 'custom_acp' as const
  readonly capabilities = CUSTOM_ACP_CAPABILITIES
  readonly spec: CustomAcpBackendSpec

  constructor(spec: CustomAcpBackendSpec) {
    super()
    this.id = spec.id
    this.label = spec.label
    this.spec = {
      ...spec,
      args: [...spec.args],
    }
  }

  protected override autoApprovePermissions(): boolean {
    return this.spec.autoApprove === true
  }

  protected override autoInitForList(): boolean {
    return true
  }

  protected resolveSpec(force = false): AcpCliSpec | null {
    const cli = resolveCustomExecutable(this.spec.command, force)
    if (!cli) return null
    return { cli, args: [...this.spec.args] }
  }

  protected missingCliMessage(): string {
    return `电脑未检测到命令 ${this.spec.command}（请确认已安装并加入 PATH）`
  }
}
