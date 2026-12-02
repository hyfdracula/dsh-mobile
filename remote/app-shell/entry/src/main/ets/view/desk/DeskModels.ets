import { Tokens } from '../../common/Tokens';

export interface DeskGhComment {
  id: number;
  author: string;
  body: string;
  created_at: string;
  updated_at: string;
  html_url: string;
}

export interface DeskGhIssue {
  number: number;
  state: string;
  title: string;
  body: string;
  body_preview?: string;
  has_images?: boolean;
  has_logs?: boolean;
  labels: string[];
  app: string;
  apps: string[];
  sources: string[];
  feedback_type: string;
  priority: string;
  agent_ready: boolean;
  agent_status: string;
  affected_count: number;
  comments_count: number;
  comments_synced_at: number;
  html_url: string;
  author: string;
  created_at: string;
  updated_at: string;
  linked_cf_ids: string[];
  unread: boolean;
  comments?: DeskGhComment[];
}

export interface DeskCfReply {
  author?: string;
  from?: string;
  text: string;
  at: number;
}

export interface DeskCfFile {
  name: string;
  kind: string;
  size: number;
  at?: number;
}

export interface DeskCfTicket {
  id: string;
  app: string;
  kind: string;
  title: string;
  body: string;
  status: string;
  app_version: string;
  env: string;
  contact: string;
  created_at: number;
  updated_at: number;
  replies: DeskCfReply[];
  files: DeskCfFile[];
  linked_issue_numbers?: number[];
  unread?: boolean;
}

export interface DeskConfig {
  mode: string;
  desk_public_url: string;
  github_owner: string;
  github_repo: string;
  github_configured: boolean;
  cf_feedback_url: string;
  cf_configured: boolean;
}

export interface DeskSyncMeta {
  syncing: boolean;
  last_sync_at: number;
  next_sync_at: number;
  github_ok: boolean | null;
  github_error: string;
  cf_ok: boolean | null;
  cf_error: string;
}

export interface DeskBootstrap {
  config: DeskConfig;
  sync: DeskSyncMeta;
  github_issues: DeskGhIssue[];
  cf_tickets: DeskCfTicket[];
}

export interface DeskIssueDetailResp {
  issue: DeskGhIssue;
  linked_cf_tickets: DeskCfTicket[];
}

export interface DeskCfDispatchResp {
  ok: boolean;
  issue_number: number;
  issue?: DeskGhIssue;
  ticket?: DeskCfTicket;
}

export interface DeskImageRef {
  key: string;
  label: string;
  apiPath: string;
}

export interface DeskLogFold {
  summary: string;
  content: string;
}

export interface DeskBodyParts {
  cleanMd: string;
  logs: DeskLogFold[];
}

export interface DeskBadgeStyle {
  text: string;
  ink: string;
  bg: string;
}

export const QUICK_DISPATCH_CHIPS: string[] = [
  '请先查清根因再修',
  '按截图现象复现并修复',
  '优先修复崩溃/黑屏问题',
  '只修核心问题，不要改无关 UI',
  '补上空值与边界保护',
  '上一轮未完全解决，继续排查'
];

export const QUICK_REPLY_CHIPS: string[] = [
  '收到反馈，正在排查修复中，稍后更新版本！',
  '已定位并修复该问题，将在下个版本发布，感谢反馈！',
  '麻烦补充一下复现步骤或截图，方便我们尽快定位~'
];

export function deskClassifyBucket(issue: DeskGhIssue): string {
  if (issue.state === 'closed' || issue.agent_status === 'merged') {
    return 'done';
  }
  if (issue.agent_status === 'queued' || issue.agent_status === 'running' || issue.agent_status === 'review') {
    return 'agy';
  }
  return 'todo';
}

export function deskAppLabel(slug: string): string {
  if (slug === 'balabala') {
    return 'BalaBala';
  }
  if (slug === 'agent-mobile') {
    return 'Agent Mobile';
  }
  return slug !== '' ? slug : '未分类';
}

export function deskCleanTitle(raw: string, app: string): string {
  const t: string = raw.trim();
  if (app === '') {
    return t;
  }
  const cleaned: string = t.replace(/^\[(BalaBala|Agent Mobile|balabala|agent-mobile)\]\s*/i, '').trim();
  return cleaned !== '' ? cleaned : t;
}

export function deskAgentBadge(status: string): DeskBadgeStyle | null {
  if (status === 'queued' || status === 'ready') {
    const s: DeskBadgeStyle = { text: status === 'queued' ? '排队中' : '已授权', ink: Tokens.runInk, bg: Tokens.runBg };
    return s;
  }
  if (status === 'running') {
    const s: DeskBadgeStyle = { text: 'AGY 修复中', ink: Tokens.askInk, bg: Tokens.askBg };
    return s;
  }
  if (status === 'review') {
    const s: DeskBadgeStyle = { text: '待验收', ink: Tokens.doneInk, bg: Tokens.doneBg };
    return s;
  }
  if (status === 'blocked') {
    const s: DeskBadgeStyle = { text: 'AGY 遇阻', ink: Tokens.err, bg: Tokens.intrBg };
    return s;
  }
  if (status === 'merged') {
    const s: DeskBadgeStyle = { text: '已合入', ink: Tokens.bucket3, bg: Tokens.accentSoft };
    return s;
  }
  return null;
}

export function deskCfStatusBadge(status: string): DeskBadgeStyle {
  if (status === 'doing') {
    const s: DeskBadgeStyle = { text: '处理中', ink: Tokens.askInk, bg: Tokens.askBg };
    return s;
  }
  if (status === 'done') {
    const s: DeskBadgeStyle = { text: '已解决', ink: Tokens.doneInk, bg: Tokens.doneBg };
    return s;
  }
  if (status === 'wontfix') {
    const s: DeskBadgeStyle = { text: '不处理', ink: Tokens.dim, bg: Tokens.surface2 };
    return s;
  }
  const s: DeskBadgeStyle = { text: '待处理', ink: Tokens.runInk, bg: Tokens.runBg };
  return s;
}

export function deskAccentColor(issue: DeskGhIssue): string {
  if (issue.agent_status === 'running') {
    return Tokens.askInk;
  }
  if (issue.agent_status === 'queued' || issue.agent_status === 'ready') {
    return Tokens.accent;
  }
  if (issue.agent_status === 'review') {
    return Tokens.ok;
  }
  if (issue.agent_status === 'blocked') {
    return Tokens.err;
  }
  if (issue.agent_status === 'merged') {
    return Tokens.bucket3;
  }
  if (issue.priority === 'high' && issue.state === 'open') {
    return Tokens.err;
  }
  return '#00000000';
}

export function deskRelTime(raw: string | number): string {
  let ms: number = 0;
  if (typeof raw === 'number') {
    ms = raw > 1e11 ? raw : raw * 1000;
  } else if (raw !== '') {
    ms = Date.parse(raw);
  }
  if (!Number.isFinite(ms) || ms <= 0) {
    return '';
  }
  const diff: number = Math.max(0, Math.floor((Date.now() - ms) / 1000));
  if (diff < 45) {
    return '刚刚';
  }
  if (diff < 3600) {
    return String(Math.floor(diff / 60)) + 'm';
  }
  if (diff < 86400) {
    return String(Math.floor(diff / 3600)) + 'h';
  }
  if (diff < 86400 * 30) {
    return String(Math.floor(diff / 86400)) + 'd';
  }
  const d: Date = new Date(ms);
  return String(d.getMonth() + 1) + '/' + String(d.getDate());
}

export function deskFullTime(raw: string | number): string {
  let ms: number = 0;
  if (typeof raw === 'number') {
    ms = raw > 1e11 ? raw : raw * 1000;
  } else if (raw !== '') {
    ms = Date.parse(raw);
  }
  if (!Number.isFinite(ms) || ms <= 0) {
    return '';
  }
  const d: Date = new Date(ms);
  const mm: string = String(d.getMonth() + 1);
  const dd: string = d.getDate() < 10 ? '0' + String(d.getDate()) : String(d.getDate());
  const hh: string = d.getHours() < 10 ? '0' + String(d.getHours()) : String(d.getHours());
  const mi: string = d.getMinutes() < 10 ? '0' + String(d.getMinutes()) : String(d.getMinutes());
  return mm + '-' + dd + ' ' + hh + ':' + mi;
}

export function deskRewritePrivateUrl(rawUrl: string, owner: string, repo: string): string {
  const u: string = rawUrl.trim();
  if (u === '' || u.startsWith('/api/')) {
    return u;
  }
  const ownL: string = (owner !== '' ? owner : 'hyfdracula').toLowerCase();
  const repL: string = (repo !== '' ? repo : 'feedback-hub').toLowerCase();
  const blobPrefix: string = 'https://github.com/' + ownL + '/' + repL + '/blob/';
  const rawPrefix: string = 'https://github.com/' + ownL + '/' + repL + '/raw/';
  const ghRawPrefix: string = 'https://raw.githubusercontent.com/' + ownL + '/' + repL + '/';
  const uLow: string = u.toLowerCase();

  let tail: string = '';
  if (uLow.startsWith(blobPrefix)) {
    tail = u.slice(blobPrefix.length);
  } else if (uLow.startsWith(rawPrefix)) {
    tail = u.slice(rawPrefix.length);
  } else if (uLow.startsWith(ghRawPrefix)) {
    tail = u.slice(ghRawPrefix.length);
  }
  if (tail !== '') {
    const slash: number = tail.indexOf('/');
    if (slash > 0) {
      const ref: string = tail.slice(0, slash);
      const qIdx: number = tail.indexOf('?');
      const pathPart: string = qIdx > slash ? tail.slice(slash + 1, qIdx) : tail.slice(slash + 1);
      return '/api/github/raw?path=' + encodeURIComponent(pathPart) + '&ref=' + encodeURIComponent(ref);
    }
  }
  return u;
}

export function deskExtractImages(
  body: string,
  linkedCf: DeskCfTicket[],
  owner: string,
  repo: string
): DeskImageRef[] {
  const out: DeskImageRef[] = [];
  const seen: Set<string> = new Set<string>();
  const re: RegExp = /!\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)/g;
  let m: RegExpExecArray | null = re.exec(body);
  while (m !== null) {
    const alt: string = m[1] !== '' ? m[1] : '截图附件';
    const rawUrl: string = m[2];
    const apiPath: string = deskRewritePrivateUrl(rawUrl, owner, repo);
    if (apiPath !== '' && !seen.has(apiPath)) {
      seen.add(apiPath);
      const item: DeskImageRef = { key: 'img_' + String(out.length), label: alt, apiPath: apiPath };
      out.push(item);
    }
    m = re.exec(body);
  }
  for (let i = 0; i < linkedCf.length; i++) {
    const cf: DeskCfTicket = linkedCf[i];
    const files: DeskCfFile[] = cf.files !== undefined ? cf.files : [];
    for (let j = 0; j < files.length; j++) {
      const f: DeskCfFile = files[j];
      const lower: string = f.name.toLowerCase();
      const isImg: boolean = f.kind === 'screenshot' ||
        lower.endsWith('.png') || lower.endsWith('.jpg') || lower.endsWith('.jpeg') ||
        lower.endsWith('.webp') || lower.endsWith('.gif');
      if (isImg) {
        const apiPath: string = '/api/cf/file?id=' + encodeURIComponent(cf.id) +
          '&name=' + encodeURIComponent(f.name) + '&inline=1';
        if (!seen.has(apiPath)) {
          seen.add(apiPath);
          const item: DeskImageRef = {
            key: 'cf_' + String(out.length),
            label: cf.id + ' · ' + f.name,
            apiPath: apiPath
          };
          out.push(item);
        }
      }
    }
  }
  return out;
}

export function deskSplitBodyAndLogs(rawBody: string): DeskBodyParts {
  const logs: DeskLogFold[] = [];
  let text: string = rawBody.replace(/<!--[\s\S]*?-->/g, '');
  const detailsRe: RegExp = /<details[^>]*>\s*<summary[^>]*>([\s\S]*?)<\/summary>([\s\S]*?)<\/details>/gi;
  text = text.replace(detailsRe, (_full: string, sum: string, inner: string): string => {
    const cleanInner: string = inner
      .replace(/^\s*```[a-zA-Z0-9_-]*\n?/, '')
      .replace(/\n?```\s*$/, '')
      .trim();
    const fold: DeskLogFold = {
      summary: sum.trim() !== '' ? sum.trim() : '运行诊断日志',
      content: cleanInner
    };
    logs.push(fold);
    return '';
  });
  // Strip raw markdown image lines already shown in the native horizontal gallery strip
  text = text.replace(/!\[[^\]]*\]\([^)\s]+(?:\s+"[^"]*")?\)/g, '');
  text = text.replace(/\n{3,}/g, '\n\n').trim();
  const res: DeskBodyParts = { cleanMd: text, logs: logs };
  return res;
}

export function deskIsUserReply(r: DeskCfReply): boolean {
  const raw: string = r.from !== undefined && r.from !== ''
    ? r.from
    : (r.author !== undefined ? r.author : '');
  return raw.trim().toLowerCase() === 'user';
}
