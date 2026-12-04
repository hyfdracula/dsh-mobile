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
  release_url?: string;
  release_version?: string;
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

export interface DeskWorkerActiveJob {
  issue_number: number;
  app: string;
  title: string;
  phase: string;
  status: string;
  elapsed_sec: number;
  round: number;
}

export interface DeskWorkerStatus {
  online: boolean;
  received_at: number;
  model: string;
  timeout_minutes: number;
  max_concurrency: number;
  active_jobs: DeskWorkerActiveJob[];
  queued_numbers: number[];
  disk_mb?: number;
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

export interface DeskHealthCheck {
  id: string;
  label: string;
  ok: boolean;
  detail: string;
  optional?: boolean;
}

export interface DeskCollectorHealth {
  configured: boolean;
  online: boolean;
  ok: boolean;
  received_at: number;
  stale_minutes: number;
  checks: DeskHealthCheck[];
  summary: string;
}

export interface DeskCloudSyncHealth {
  ok: boolean;
  last_sync_at: number;
  stale_minutes: number;
  github_ok: boolean | null;
  github_error: string;
  cf_ok: boolean | null;
  cf_error: string;
}

export interface DeskHealthWorker {
  online: boolean;
  received_at: number;
  active_count: number;
  stuck_issues: number[];
}

export interface DeskSystemHealth {
  overall: string; // 'ok' | 'warn' | 'error'
  headline: string;
  collector: DeskCollectorHealth;
  cloud_sync: DeskCloudSyncHealth;
  worker: DeskHealthWorker;
}

export interface DeskQqOutboxItem {
  id: string;
  issue_number: number;
  app: string;
  group_id: string;
  message: string;
  status: string; // 'pending' | 'sent' | 'failed'
  created_at: number;
  sent_at: number;
  sent_by: string;
  error: string;
}

export interface DeskBootstrap {
  config: DeskConfig;
  sync: DeskSyncMeta;
  worker?: DeskWorkerStatus;
  health?: DeskSystemHealth;
  qq_outbox?: DeskQqOutboxItem[];
  github_issues: DeskGhIssue[];
  cf_tickets: DeskCfTicket[];
}

export interface DeskIssueDetailResp {
  issue: DeskGhIssue;
  linked_cf_tickets: DeskCfTicket[];
  qq_announcement_draft?: string;
  qq_announcements?: DeskQqOutboxItem[];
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

export interface DeskVideoRef {
  key: string;
  name: string;
  size: number;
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

export interface DeskMandateView {
  round: number;
  mode: string;
  app: string;
  note: string;
}

export interface DeskReleaseInfo {
  url: string;
  version: string;
}

export interface DeskCreateImgPayload {
  name: string;
  base64: string;
}

export interface DeskBadgeStyle {
  text: string;
  ink: string;
  bg: string;
}

interface MandateMetaJson {
  round?: number;
  mode?: string;
  app?: string;
}

export const QUICK_DISPATCH_CHIPS: string[] = [
  '请先查清根因再修',
  '按截图现象复现并修复',
  '优先修复崩溃/黑屏问题',
  '只修核心问题，不要改无关 UI',
  '补上空值与边界保护',
  '上一轮未完全解决，请继续排查'
];

export const QUICK_REPLY_CHIPS: string[] = [
  '收到反馈，正在排查修复中，稍后更新版本！',
  '已定位并修复该问题，将在下个版本发布，感谢反馈！',
  '麻烦补充一下复现步骤或截图，方便我们尽快定位~'
];

export function deskClassifyBucket(issue: DeskGhIssue): string {
  if (issue.state === 'closed') {
    return 'done';
  }
  if (issue.agent_status === 'queued' || issue.agent_status === 'running') {
    return 'running';
  }
  if (issue.agent_status === 'review' || issue.agent_status === 'merged') {
    return 'accept';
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
  if (status === 'review' || status === 'merged') {
    const s: DeskBadgeStyle = { text: '待验收', ink: Tokens.doneInk, bg: Tokens.doneBg };
    return s;
  }
  if (status === 'blocked') {
    const s: DeskBadgeStyle = { text: 'AGY 遇阻', ink: Tokens.err, bg: Tokens.intrBg };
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
  if (issue.state === 'closed') {
    return '#00000000';
  }
  if (issue.agent_status === 'running') {
    return Tokens.askInk;
  }
  if (issue.agent_status === 'queued' || issue.agent_status === 'ready') {
    return Tokens.accent;
  }
  if (issue.agent_status === 'review' || issue.agent_status === 'merged') {
    return Tokens.ok;
  }
  if (issue.agent_status === 'blocked') {
    return Tokens.err;
  }
  if (issue.priority === 'high') {
    return Tokens.err;
  }
  return '#00000000';
}

export function deskFormatDuration(sec: number): string {
  const s: number = Math.max(0, Math.floor(sec));
  if (s < 60) {
    return String(s) + 's';
  }
  const m: number = Math.floor(s / 60);
  const rem: number = s % 60;
  return rem > 0 ? String(m) + 'm' + String(rem) + 's' : String(m) + 'm';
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

export function deskExtractVideos(linkedCf: DeskCfTicket[]): DeskVideoRef[] {
  const out: DeskVideoRef[] = [];
  const seen: Set<string> = new Set<string>();
  for (let i = 0; i < linkedCf.length; i++) {
    const cf: DeskCfTicket = linkedCf[i];
    const files: DeskCfFile[] = cf.files !== undefined ? cf.files : [];
    for (let j = 0; j < files.length; j++) {
      const f: DeskCfFile = files[j];
      const lower: string = f.name.toLowerCase();
      const isVid: boolean = f.kind === 'video' ||
        lower.endsWith('.mp4') || lower.endsWith('.webm') || lower.endsWith('.mov') || lower.endsWith('.m4v');
      if (isVid) {
        const apiPath: string = '/api/cf/file?id=' + encodeURIComponent(cf.id) +
          '&name=' + encodeURIComponent(f.name) + '&inline=1';
        if (!seen.has(apiPath)) {
          seen.add(apiPath);
          const item: DeskVideoRef = {
            key: 'vid_' + String(out.length),
            name: f.name,
            size: f.size,
            apiPath: apiPath
          };
          out.push(item);
        }
      }
    }
  }
  return out;
}

export function deskStripMetadataHeader(rawBody: string): string {
  const lines: string[] = rawBody.replace(/<!--[\s\S]*?-->/g, '').split('\n');
  const out: string[] = [];
  let skipping: boolean = true;
  for (let i = 0; i < lines.length; i++) {
    const t: string = lines[i].trim();
    if (skipping) {
      if (t === '') {
        continue;
      }
      if (/^-\s*\*\*(应用|来源|受影响|版本与环境|联系方式)/.test(t)) {
        continue;
      }
      if (/^##\s*(用户描述|问题描述)$/.test(t)) {
        skipping = false;
        continue;
      }
      skipping = false;
    }
    out.push(lines[i]);
  }
  return out.join('\n').trim();
}

export function deskSplitBodyAndLogs(rawBody: string): DeskBodyParts {
  const logs: DeskLogFold[] = [];
  let text: string = deskStripMetadataHeader(rawBody);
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
  text = text.replace(/!\[[^\]]*\]\([^)\s]+(?:\s+"[^"]*")?\)/g, '');
  text = text.replace(/^##\s*截图附件\s*$/gm, '');
  text = text.replace(/^##\s*脱敏运行诊断日志\s*$/gm, '');
  text = text.replace(/\n{3,}/g, '\n\n').trim();
  const res: DeskBodyParts = { cleanMd: text, logs: logs };
  return res;
}

export function deskParseMandateComment(body: string): DeskMandateView | null {
  const m: RegExpExecArray | null = /<!--\s*agent-mandate:\s*(\{[\s\S]*?\})\s*-->/.exec(body);
  if (m === null) {
    return null;
  }
  let round: number = 1;
  let mode: string = '修复并编译';
  let app: string = '';
  try {
    const parsed: MandateMetaJson = JSON.parse(m[1]) as MandateMetaJson;
    if (parsed.round !== undefined && parsed.round > 0) {
      round = parsed.round;
    }
    if (parsed.mode === 'investigate') {
      mode = '仅排查';
    }
    if (parsed.app !== undefined) {
      app = parsed.app;
    }
  } catch (_e) {
  }
  const marker: string = '#### 开发者复现评价与具体要求';
  const idx: number = body.indexOf(marker);
  let note: string = idx >= 0 ? body.slice(idx + marker.length).trim() : '';
  if (note === '' || note.startsWith('（开发者未附加额外说明')) {
    note = '按工单原文、截图与日志排查修复';
  }
  const view: DeskMandateView = { round: round, mode: mode, app: app, note: note };
  return view;
}

export function deskExtractReleaseInfo(texts: string[]): DeskReleaseInfo {
  const re: RegExp = /https:\/\/github\.com\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\/releases\/tag\/(v\d+\.\d+\.\d+(?:-[A-Za-z0-9_.-]+)?)/g;
  let lastUrl: string = '';
  let lastVer: string = '';
  for (let i = 0; i < texts.length; i++) {
    const txt: string = texts[i];
    if (txt === '') {
      continue;
    }
    re.lastIndex = 0;
    let m: RegExpExecArray | null = re.exec(txt);
    while (m !== null) {
      lastUrl = m[0];
      lastVer = m[1];
      m = re.exec(txt);
    }
  }
  const out: DeskReleaseInfo = { url: lastUrl, version: lastVer };
  return out;
}

export function deskIsUserReply(r: DeskCfReply): boolean {
  const raw: string = r.from !== undefined && r.from !== ''
    ? r.from
    : (r.author !== undefined ? r.author : '');
  return raw.trim().toLowerCase() === 'user';
}

export function deskCleanLocalFileLinks(md: string): string {
  return md
    .replace(/<!--[\s\S]*?-->/g, '')
    .replace(/\[([^\]]+)\]\((?!https?:\/\/|\/api\/)[^)\s]+\)/g, '`$1`')
    .trim();
}

export function deskFallbackQqDraft(it: DeskGhIssue, releaseVer: string, releaseUrl: string): string {
  const appName: string = deskAppLabel(it.app);
  const title: string = deskCleanTitle(it.title, it.app);
  const verb: string = it.feedback_type === 'feature' ? '已优化' : (it.feedback_type === 'bug' ? '已修复' : '已处理');
  const lines: string[] = [
    releaseVer !== '' ? '【' + appName + ' ' + releaseVer + ' 测试版已更新】' : '【' + appName + ' 优化更新】',
    verb + '：' + title,
    '来源反馈：#' + String(it.number)
  ];
  if (releaseUrl !== '') {
    lines.push('测试包下载：' + releaseUrl);
  }
  lines.push('欢迎群友更新体验，有问题直接在群里反馈！');
  return lines.join('\n');
}
