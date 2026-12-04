import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { AppCtx } from './AppCtx';
import { Secret } from './Secret';
import {
  DeskBootstrap,
  DeskCfDispatchResp,
  DeskCfTicket,
  DeskCreateImgPayload,
  DeskGhIssue,
  DeskImageRef,
  DeskIssueDetailResp,
  DeskQqOutboxItem,
  deskClassifyBucket,
  deskExtractImages
} from '../view/desk/DeskModels';

export const DEFAULT_DESK_BASE: string = 'https://desk.juo.de5.net';
const DESK_PREF_STORE: string = 'dsh_mobile_desk';
const KEY_BASE_URL: string = 'base_url';
const KEY_CACHE_JSON: string = 'cache_v3';
const SEC_TOKEN: string = 'dsh_desk_token';
const SEC_PW: string = 'dsh_desk_pw';

interface DeskErrorBody {
  error?: string;
  code?: string;
}

interface DeskLoginResp {
  ok?: boolean;
  authenticated?: boolean;
  token?: string;
}

interface DeskIssueWrap {
  ok?: boolean;
  issue?: DeskGhIssue;
  linked_cf_tickets?: DeskCfTicket[];
  qq_announcement_draft?: string;
  qq_announcements?: DeskQqOutboxItem[];
  qq_outbox_item?: DeskQqOutboxItem | null;
}

interface DeskQqAnnounceWrap {
  ok?: boolean;
  item?: DeskQqOutboxItem;
}

interface DeskCfWrap {
  ok?: boolean;
  ticket?: DeskCfTicket;
}

interface LoginPayload {
  password: string;
}

interface DispatchPayload {
  note: string;
  mode: string;
  app: string;
}

interface AcceptPayload {
  reply_text: string;
  close_issue: boolean;
  cf_status: string;
  qq_announce?: boolean;
  qq_message?: string;
  qq_group_id?: string;
}

interface QqAnnouncePayload {
  issue_number: number;
  app: string;
  group_id: string;
  message: string;
}

interface CancelWorkerPayload {
  issue_number: number;
}

interface CreateIssuePayload {
  app: string;
  kind: string;
  priority: string;
  title: string;
  body: string;
  images: DeskCreateImgPayload[];
  dispatch: boolean;
  dispatch_mode: string;
  dispatch_note: string;
}

interface StatePayload {
  state: string;
}

interface LabelsPayload {
  labels: string[];
}

interface CommentPayload {
  body: string;
}

interface CfReplyPayload {
  text: string;
  status: string;
}

interface CfStatusPayload {
  status: string;
}

interface MarkReadPayload {
  scope: string;
}

class DeskHttpError extends Error {
  status: number;

  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

function hashKey(s: string): string {
  let h: number = 2166136261;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return (h >>> 0).toString(16);
}

function deskStore(): preferences.Preferences {
  const opts: preferences.Options = { name: DESK_PREF_STORE };
  return preferences.getPreferencesSync(AppCtx.ability(), opts);
}

/**
 * 开发者云端工单台（Feedback Desk）原生客户端：
 * - 直连 `https://desk.juo.de5.net/api/*`，使用 Bearer 签名会话令牌；
 * - 管理员密码与会话令牌均加密存放在鸿蒙系统 Asset Store Kit 中，源码零硬编码；
 * - 支持本地 preferences SWR 缓存 + 活跃工单详情/首图后台静默预取（秒开 0ms）；
 * - 支持私有 GitHub/R2 截图与视频带鉴权下载到本机缓存目录。
 */
export class DeskClient {
  private static filePathMem: Map<string, string> = new Map<string, string>();
  private static detailMem: Map<number, DeskIssueDetailResp> = new Map<number, DeskIssueDetailResp>();
  private static prefetching: Set<number> = new Set<number>();
  private static memBootstrap: DeskBootstrap | null = null;

  static baseUrl(): string {
    try {
      const saved: string = deskStore().getSync(KEY_BASE_URL, DEFAULT_DESK_BASE) as string;
      const clean: string = saved.trim().replace(/\/+$/, '');
      return clean !== '' ? clean : DEFAULT_DESK_BASE;
    } catch (_e) {
      return DEFAULT_DESK_BASE;
    }
  }

  static saveBaseUrl(url: string): void {
    const clean: string = url.trim().replace(/\/+$/, '');
    const next: string = clean !== '' ? clean : DEFAULT_DESK_BASE;
    try {
      const p: preferences.Preferences = deskStore();
      p.putSync(KEY_BASE_URL, next);
      p.flushSync();
    } catch (_e) {
    }
  }

  static isUnlocked(): boolean {
    return Secret.loadKey(SEC_TOKEN) !== '' || Secret.loadKey(SEC_PW) !== '';
  }

  static restoreUnlockState(): boolean {
    const on: boolean = DeskClient.isUnlocked();
    AppStorage.setOrCreate('deskUnlocked', on);
    if (on) {
      const cached: DeskBootstrap | null = DeskClient.loadCached();
      if (cached !== null) {
        DeskClient.updateUnreadStorage(cached);
      }
    } else {
      AppStorage.setOrCreate('deskUnread', 0);
    }
    return on;
  }

  static updateUnreadStorage(data: DeskBootstrap): void {
    let unread: number = 0;
    const issues: DeskGhIssue[] = data.github_issues !== undefined ? data.github_issues : [];
    for (let i = 0; i < issues.length; i++) {
      const b: string = deskClassifyBucket(issues[i]);
      if (issues[i].state === 'open' && (issues[i].unread || b === 'accept')) {
        unread += 1;
      }
    }
    AppStorage.setOrCreate('deskUnread', unread);
  }

  static loadCached(): DeskBootstrap | null {
    if (DeskClient.memBootstrap !== null) {
      return DeskClient.memBootstrap;
    }
    try {
      const raw: string = deskStore().getSync(KEY_CACHE_JSON, '') as string;
      if (raw === '') {
        return null;
      }
      const parsed: DeskBootstrap = JSON.parse(raw) as DeskBootstrap;
      if (parsed !== null && parsed.github_issues !== undefined) {
        DeskClient.memBootstrap = parsed;
        return parsed;
      }
    } catch (_e) {
    }
    return null;
  }

  static saveCached(data: DeskBootstrap): void {
    DeskClient.memBootstrap = data;
    DeskClient.updateUnreadStorage(data);
    try {
      const p: preferences.Preferences = deskStore();
      p.putSync(KEY_CACHE_JSON, JSON.stringify(data));
      p.flushSync();
    } catch (_e) {
    }
  }

  static getCachedDetail(num: number): DeskIssueDetailResp | null {
    const hit: DeskIssueDetailResp | undefined = DeskClient.detailMem.get(num);
    return hit !== undefined ? hit : null;
  }

  private static putCachedDetail(num: number, resp: DeskIssueDetailResp): void {
    DeskClient.detailMem.set(num, resp);
    if (DeskClient.detailMem.size > 30) {
      const firstKey: IteratorResult<number> = DeskClient.detailMem.keys().next();
      if (!firstKey.done && firstKey.value !== undefined) {
        DeskClient.detailMem.delete(firstKey.value);
      }
    }
  }

  static mergeIssueIntoCache(updated: DeskGhIssue): void {
    const cur: DeskBootstrap | null = DeskClient.loadCached();
    if (cur === null) {
      return;
    }
    const nextList: DeskGhIssue[] = [];
    let found: boolean = false;
    for (let i = 0; i < cur.github_issues.length; i++) {
      if (cur.github_issues[i].number === updated.number) {
        nextList.push(updated);
        found = true;
      } else {
        nextList.push(cur.github_issues[i]);
      }
    }
    if (!found) {
      nextList.unshift(updated);
    }
    cur.github_issues = nextList;
    DeskClient.saveCached(cur);
    AppStorage.setOrCreate('deskDirty', Date.now());
  }

  static mergeCfIntoCache(updated: DeskCfTicket): void {
    const cur: DeskBootstrap | null = DeskClient.loadCached();
    if (cur === null) {
      return;
    }
    const nextList: DeskCfTicket[] = [];
    let found: boolean = false;
    for (let i = 0; i < cur.cf_tickets.length; i++) {
      if (cur.cf_tickets[i].id === updated.id) {
        nextList.push(updated);
        found = true;
      } else {
        nextList.push(cur.cf_tickets[i]);
      }
    }
    if (!found) {
      nextList.unshift(updated);
    }
    cur.cf_tickets = nextList;
    DeskClient.saveCached(cur);
    AppStorage.setOrCreate('deskDirty', Date.now());
  }

  private static parseErr(code: number, body: string): string {
    if (body.startsWith('{')) {
      try {
        const j: DeskErrorBody = JSON.parse(body) as DeskErrorBody;
        if (j.error !== undefined && j.error !== '') {
          return j.error;
        }
      } catch (_e) {
      }
    }
    if (code === 401) {
      return '登录已过期，请重新验证密码';
    }
    return '请求失败 (HTTP ' + String(code) + ')';
  }

  private static async rawRequest(
    method: http.RequestMethod,
    path: string,
    body: string,
    withAuth: boolean,
    readTimeoutMs: number = 25000
  ): Promise<string> {
    const req: http.HttpRequest = http.createHttp();
    const headers: Record<string, string> = {
      'Content-Type': 'application/json; charset=utf-8'
    };
    if (withAuth) {
      const tok: string = Secret.loadKey(SEC_TOKEN);
      if (tok !== '') {
        headers['Authorization'] = 'Bearer ' + tok;
      }
    }
    const url: string = DeskClient.baseUrl() + path;
    try {
      const res: http.HttpResponse = await req.request(url, {
        method: method,
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000,
        readTimeout: readTimeoutMs,
        extraData: body !== '' ? body : undefined
      });
      const text: string = typeof res.result === 'string' ? (res.result as string) : '';
      if (res.responseCode < 200 || res.responseCode >= 300) {
        throw new DeskHttpError(res.responseCode, DeskClient.parseErr(res.responseCode, text));
      }
      return text;
    } catch (e) {
      if (e instanceof DeskHttpError) {
        throw e;
      }
      const be: BusinessError = e as BusinessError;
      const msg: string = be !== undefined && be.message !== undefined && be.message !== ''
        ? be.message
        : '无法连接工单台，请检查网络';
      throw new DeskHttpError(0, msg);
    } finally {
      req.destroy();
    }
  }

  private static async authRequest(
    method: http.RequestMethod,
    path: string,
    body: string = '',
    readTimeoutMs: number = 25000
  ): Promise<string> {
    try {
      return await DeskClient.rawRequest(method, path, body, true, readTimeoutMs);
    } catch (e) {
      if (e instanceof DeskHttpError && e.status === 401) {
        const savedPw: string = Secret.loadKey(SEC_PW);
        if (savedPw !== '') {
          await DeskClient.login(savedPw, DeskClient.baseUrl());
          return await DeskClient.rawRequest(method, path, body, true, readTimeoutMs);
        }
      }
      if (e instanceof Error) {
        throw e;
      }
      throw new Error(String(e));
    }
  }

  static async login(password: string, baseUrl?: string): Promise<void> {
    if (baseUrl !== undefined && baseUrl.trim() !== '') {
      DeskClient.saveBaseUrl(baseUrl);
    }
    const payload: LoginPayload = { password: password };
    const text: string = await DeskClient.rawRequest(
      http.RequestMethod.POST,
      '/api/auth/login',
      JSON.stringify(payload),
      false
    );
    const parsed: DeskLoginResp = JSON.parse(text) as DeskLoginResp;
    const token: string = parsed.token !== undefined ? parsed.token.trim() : '';
    if (token === '') {
      throw new Error('服务端未返回访问令牌，请确认 cloud-desk 已更新');
    }
    Secret.saveKey(SEC_TOKEN, token);
    Secret.saveKey(SEC_PW, password);
    AppStorage.setOrCreate('deskUnlocked', true);
    AppStorage.setOrCreate('deskDirty', Date.now());
  }

  static logout(): void {
    Secret.removeKey(SEC_TOKEN);
    Secret.removeKey(SEC_PW);
    DeskClient.memBootstrap = null;
    DeskClient.detailMem.clear();
    try {
      const p: preferences.Preferences = deskStore();
      p.putSync(KEY_CACHE_JSON, '');
      p.flushSync();
    } catch (_e) {
    }
    AppStorage.setOrCreate('deskUnread', 0);
    AppStorage.setOrCreate('deskUnlocked', false);
  }

  static async bootstrap(lite: boolean = true, nosync: boolean = false): Promise<DeskBootstrap> {
    const parts: string[] = [];
    if (lite) {
      parts.push('lite=1');
    }
    if (nosync) {
      parts.push('nosync=1');
    }
    const qs: string = parts.length > 0 ? '?' + parts.join('&') : '';
    const text: string = await DeskClient.authRequest(http.RequestMethod.GET, '/api/bootstrap' + qs);
    const data: DeskBootstrap = JSON.parse(text) as DeskBootstrap;
    DeskClient.saveCached(data);
    return data;
  }

  static async syncNow(): Promise<DeskBootstrap> {
    const text: string = await DeskClient.authRequest(http.RequestMethod.POST, '/api/sync?lite=1', '{}');
    const data: DeskBootstrap = JSON.parse(text) as DeskBootstrap;
    DeskClient.saveCached(data);
    return data;
  }

  static async getIssueDetail(num: number, refresh: boolean = false): Promise<DeskIssueDetailResp> {
    const qs: string = refresh ? '?refresh=1' : '';
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.GET,
      '/api/github/issues/' + String(num) + qs
    );
    const parsed: DeskIssueWrap = JSON.parse(text) as DeskIssueWrap;
    if (parsed.issue === undefined) {
      throw new Error('工单 #' + String(num) + ' 数据为空');
    }
    DeskClient.mergeIssueIntoCache(parsed.issue);
    const linked: DeskCfTicket[] = parsed.linked_cf_tickets !== undefined ? parsed.linked_cf_tickets : [];
    for (let i = 0; i < linked.length; i++) {
      DeskClient.mergeCfIntoCache(linked[i]);
    }
    const resp: DeskIssueDetailResp = {
      issue: parsed.issue,
      linked_cf_tickets: linked,
      qq_announcement_draft: parsed.qq_announcement_draft !== undefined ? parsed.qq_announcement_draft : '',
      qq_announcements: parsed.qq_announcements !== undefined ? parsed.qq_announcements : []
    };
    DeskClient.putCachedDetail(num, resp);
    return resp;
  }

  static prefetchTopIssues(issues: DeskGhIssue[], limit: number = 5): void {
    const targets: number[] = [];
    for (let i = 0; i < issues.length && targets.length < limit; i++) {
      const it: DeskGhIssue = issues[i];
      if (it.state !== 'open') {
        continue;
      }
      if (DeskClient.detailMem.has(it.number) || DeskClient.prefetching.has(it.number)) {
        continue;
      }
      targets.push(it.number);
    }
    if (targets.length === 0) {
      return;
    }
    const boot: DeskBootstrap | null = DeskClient.loadCached();
    const owner: string = boot !== null && boot.config !== undefined && boot.config.github_owner !== ''
      ? boot.config.github_owner : 'hyfdracula';
    const repo: string = boot !== null && boot.config !== undefined && boot.config.github_repo !== ''
      ? boot.config.github_repo : 'feedback-hub';
    void DeskClient.runPrefetchBatch(targets, owner, repo);
  }

  private static async runPrefetchBatch(nums: number[], owner: string, repo: string): Promise<void> {
    for (let i = 0; i < nums.length; i++) {
      const num: number = nums[i];
      if (DeskClient.prefetching.has(num) || DeskClient.detailMem.has(num)) {
        continue;
      }
      DeskClient.prefetching.add(num);
      try {
        const res: DeskIssueDetailResp = await DeskClient.getIssueDetail(num, false);
        const imgs: DeskImageRef[] = deskExtractImages(res.issue.body, res.linked_cf_tickets, owner, repo);
        if (imgs.length > 0) {
          void DeskClient.downloadAuthImage(imgs[0].apiPath);
        }
      } catch (_e) {
      } finally {
        DeskClient.prefetching.delete(num);
      }
    }
  }

  static async createIssue(
    app: string,
    kind: string,
    priority: string,
    title: string,
    body: string,
    images: DeskCreateImgPayload[],
    dispatch: boolean
  ): Promise<DeskGhIssue> {
    const payload: CreateIssuePayload = {
      app: app,
      kind: kind,
      priority: priority,
      title: title,
      body: body,
      images: images,
      dispatch: dispatch,
      dispatch_mode: 'fix',
      dispatch_note: body
    };
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.POST,
      '/api/github/issues',
      JSON.stringify(payload),
      45000
    );
    const parsed: DeskIssueWrap = JSON.parse(text) as DeskIssueWrap;
    if (parsed.issue === undefined) {
      throw new Error('创建工单失败');
    }
    DeskClient.mergeIssueIntoCache(parsed.issue);
    const resp: DeskIssueDetailResp = { issue: parsed.issue, linked_cf_tickets: [] };
    DeskClient.putCachedDetail(parsed.issue.number, resp);
    return parsed.issue;
  }

  static async dispatchIssue(
    num: number,
    note: string,
    mode: string,
    app: string
  ): Promise<DeskIssueDetailResp> {
    const payload: DispatchPayload = { note: note, mode: mode, app: app };
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.POST,
      '/api/github/issues/' + String(num) + '/dispatch?compact=1',
      JSON.stringify(payload)
    );
    const parsed: DeskIssueWrap = JSON.parse(text) as DeskIssueWrap;
    if (parsed.issue === undefined) {
      throw new Error('派单返回异常');
    }
    DeskClient.mergeIssueIntoCache(parsed.issue);
    const linked: DeskCfTicket[] = parsed.linked_cf_tickets !== undefined ? parsed.linked_cf_tickets : [];
    const resp: DeskIssueDetailResp = {
      issue: parsed.issue,
      linked_cf_tickets: linked,
      qq_announcement_draft: parsed.qq_announcement_draft !== undefined ? parsed.qq_announcement_draft : '',
      qq_announcements: parsed.qq_announcements !== undefined ? parsed.qq_announcements : []
    };
    DeskClient.putCachedDetail(num, resp);
    return resp;
  }

  static async acceptIssue(
    num: number,
    replyText: string,
    closeIssue: boolean,
    cfStatus: string = 'done',
    qqAnnounce: boolean = false,
    qqMessage: string = '',
    qqGroupId: string = '1131519744'
  ): Promise<DeskIssueDetailResp> {
    const payload: AcceptPayload = {
      reply_text: replyText,
      close_issue: closeIssue,
      cf_status: cfStatus,
      qq_announce: qqAnnounce,
      qq_message: qqMessage,
      qq_group_id: qqGroupId
    };
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.POST,
      '/api/github/issues/' + String(num) + '/accept',
      JSON.stringify(payload)
    );
    const parsed: DeskIssueWrap = JSON.parse(text) as DeskIssueWrap;
    if (parsed.issue === undefined) {
      throw new Error('验收提交返回异常');
    }
    DeskClient.mergeIssueIntoCache(parsed.issue);
    const linked: DeskCfTicket[] = parsed.linked_cf_tickets !== undefined ? parsed.linked_cf_tickets : [];
    for (let i = 0; i < linked.length; i++) {
      DeskClient.mergeCfIntoCache(linked[i]);
    }
    const qqList: DeskQqOutboxItem[] = [];
    if (parsed.qq_outbox_item !== undefined && parsed.qq_outbox_item !== null) {
      qqList.push(parsed.qq_outbox_item);
      DeskClient.mergeQqOutboxItem(parsed.qq_outbox_item);
    }
    const prev: DeskIssueDetailResp | null = DeskClient.getCachedDetail(num);
    const resp: DeskIssueDetailResp = {
      issue: parsed.issue,
      linked_cf_tickets: linked,
      qq_announcement_draft: qqMessage !== '' ? qqMessage : (prev !== null && prev.qq_announcement_draft !== undefined ? prev.qq_announcement_draft : ''),
      qq_announcements: qqList.length > 0 ? qqList : (prev !== null && prev.qq_announcements !== undefined ? prev.qq_announcements : [])
    };
    DeskClient.putCachedDetail(num, resp);
    return resp;
  }

  private static mergeQqOutboxItem(item: DeskQqOutboxItem): void {
    const cur: DeskBootstrap | null = DeskClient.loadCached();
    if (cur === null) {
      return;
    }
    const next: DeskQqOutboxItem[] = [item];
    const old: DeskQqOutboxItem[] = cur.qq_outbox !== undefined ? cur.qq_outbox : [];
    for (let i = 0; i < old.length && next.length < 20; i++) {
      if (old[i].id !== item.id) {
        next.push(old[i]);
      }
    }
    cur.qq_outbox = next;
    DeskClient.saveCached(cur);
  }

  static async announceToQq(
    issueNumber: number,
    app: string,
    message: string,
    groupId: string = '1131519744'
  ): Promise<DeskQqOutboxItem> {
    const payload: QqAnnouncePayload = {
      issue_number: issueNumber,
      app: app,
      group_id: groupId,
      message: message
    };
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.POST,
      '/api/qq/announce',
      JSON.stringify(payload)
    );
    const parsed: DeskQqAnnounceWrap = JSON.parse(text) as DeskQqAnnounceWrap;
    if (parsed.item === undefined) {
      throw new Error('提交 QQ 群播报失败');
    }
    DeskClient.mergeQqOutboxItem(parsed.item);
    const prev: DeskIssueDetailResp | null = DeskClient.getCachedDetail(issueNumber);
    if (prev !== null) {
      const nextList: DeskQqOutboxItem[] = [parsed.item];
      const oldList: DeskQqOutboxItem[] = prev.qq_announcements !== undefined ? prev.qq_announcements : [];
      for (let i = 0; i < oldList.length; i++) {
        if (oldList[i].id !== parsed.item.id) {
          nextList.push(oldList[i]);
        }
      }
      prev.qq_announcements = nextList;
      DeskClient.putCachedDetail(issueNumber, prev);
    }
    return parsed.item;
  }

  static async cancelWorkerIssue(num: number): Promise<void> {
    const payload: CancelWorkerPayload = { issue_number: num };
    await DeskClient.authRequest(
      http.RequestMethod.POST,
      '/api/worker/cancel',
      JSON.stringify(payload)
    );
  }

  static async setIssueState(num: number, state: string): Promise<DeskGhIssue> {
    const payload: StatePayload = { state: state };
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.POST,
      '/api/github/issues/' + String(num) + '/state',
      JSON.stringify(payload)
    );
    const parsed: DeskIssueWrap = JSON.parse(text) as DeskIssueWrap;
    if (parsed.issue === undefined) {
      throw new Error('更新状态失败');
    }
    DeskClient.mergeIssueIntoCache(parsed.issue);
    return parsed.issue;
  }

  static async setIssueLabels(num: number, labels: string[]): Promise<DeskGhIssue> {
    const payload: LabelsPayload = { labels: labels };
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.POST,
      '/api/github/issues/' + String(num) + '/labels',
      JSON.stringify(payload)
    );
    const parsed: DeskIssueWrap = JSON.parse(text) as DeskIssueWrap;
    if (parsed.issue === undefined) {
      throw new Error('更新标签失败');
    }
    DeskClient.mergeIssueIntoCache(parsed.issue);
    return parsed.issue;
  }

  static async addIssueComment(num: number, body: string): Promise<DeskIssueDetailResp> {
    const payload: CommentPayload = { body: body };
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.POST,
      '/api/github/issues/' + String(num) + '/comment',
      JSON.stringify(payload)
    );
    const parsed: DeskIssueWrap = JSON.parse(text) as DeskIssueWrap;
    if (parsed.issue === undefined) {
      throw new Error('发布评论失败');
    }
    DeskClient.mergeIssueIntoCache(parsed.issue);
    const linked: DeskCfTicket[] = parsed.linked_cf_tickets !== undefined ? parsed.linked_cf_tickets : [];
    const resp: DeskIssueDetailResp = {
      issue: parsed.issue,
      linked_cf_tickets: linked,
      qq_announcement_draft: parsed.qq_announcement_draft !== undefined ? parsed.qq_announcement_draft : '',
      qq_announcements: parsed.qq_announcements !== undefined ? parsed.qq_announcements : []
    };
    DeskClient.putCachedDetail(num, resp);
    return resp;
  }

  static async getCfTicket(id: string): Promise<DeskCfTicket> {
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.GET,
      '/api/cf/tickets/' + encodeURIComponent(id)
    );
    const parsed: DeskCfWrap = JSON.parse(text) as DeskCfWrap;
    if (parsed.ticket === undefined) {
      throw new Error('未找到应用内工单 ' + id);
    }
    DeskClient.mergeCfIntoCache(parsed.ticket);
    return parsed.ticket;
  }

  static async replyCfTicket(id: string, replyText: string, status: string): Promise<DeskCfTicket> {
    const payload: CfReplyPayload = { text: replyText, status: status };
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.POST,
      '/api/cf/tickets/' + encodeURIComponent(id) + '/reply?compact=1',
      JSON.stringify(payload)
    );
    const parsed: DeskCfWrap = JSON.parse(text) as DeskCfWrap;
    if (parsed.ticket === undefined) {
      throw new Error('回复发送失败');
    }
    DeskClient.mergeCfIntoCache(parsed.ticket);
    return parsed.ticket;
  }

  static async setCfStatus(id: string, status: string): Promise<DeskCfTicket> {
    const payload: CfStatusPayload = { status: status };
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.POST,
      '/api/cf/tickets/' + encodeURIComponent(id) + '/status?compact=1',
      JSON.stringify(payload)
    );
    const parsed: DeskCfWrap = JSON.parse(text) as DeskCfWrap;
    if (parsed.ticket === undefined) {
      throw new Error('更新状态失败');
    }
    DeskClient.mergeCfIntoCache(parsed.ticket);
    return parsed.ticket;
  }

  static async dispatchCfTicket(
    id: string,
    note: string,
    mode: string,
    app: string
  ): Promise<DeskCfDispatchResp> {
    const payload: DispatchPayload = { note: note, mode: mode, app: app };
    const text: string = await DeskClient.authRequest(
      http.RequestMethod.POST,
      '/api/cf/tickets/' + encodeURIComponent(id) + '/dispatch?compact=1',
      JSON.stringify(payload)
    );
    const parsed: DeskCfDispatchResp = JSON.parse(text) as DeskCfDispatchResp;
    if (parsed.issue !== undefined) {
      DeskClient.mergeIssueIntoCache(parsed.issue);
    }
    return parsed;
  }

  static async markAllRead(): Promise<void> {
    const payload: MarkReadPayload = { scope: 'all' };
    await DeskClient.authRequest(http.RequestMethod.POST, '/api/mark-all-read', JSON.stringify(payload));
    const cur: DeskBootstrap | null = DeskClient.loadCached();
    if (cur !== null) {
      for (let i = 0; i < cur.github_issues.length; i++) {
        cur.github_issues[i].unread = false;
      }
      for (let i = 0; i < cur.cf_tickets.length; i++) {
        cur.cf_tickets[i].unread = false;
      }
      DeskClient.saveCached(cur);
    }
  }

  /**
   * 下载需要鉴权的私有附件（图片或视频）到本机 cacheDir 并返回 file:// URI。
   */
  static async downloadAuthFile(apiPathOrUrl: string, fallbackExt: string = '.png'): Promise<string> {
    if (apiPathOrUrl === '') {
      return '';
    }
    const hit: string | undefined = DeskClient.filePathMem.get(apiPathOrUrl);
    if (hit !== undefined && hit !== '') {
      return hit;
    }
    if (!apiPathOrUrl.startsWith('/api/')) {
      return apiPathOrUrl;
    }
    const lower: string = apiPathOrUrl.toLowerCase();
    let ext: string = fallbackExt;
    if (lower.indexOf('.jpg') >= 0 || lower.indexOf('.jpeg') >= 0) {
      ext = '.jpg';
    } else if (lower.indexOf('.webp') >= 0) {
      ext = '.webp';
    } else if (lower.indexOf('.gif') >= 0) {
      ext = '.gif';
    } else if (lower.indexOf('.mp4') >= 0) {
      ext = '.mp4';
    } else if (lower.indexOf('.webm') >= 0) {
      ext = '.webm';
    } else if (lower.indexOf('.mov') >= 0) {
      ext = '.mov';
    }
    const localPath: string = AppCtx.ability().cacheDir + '/desk_file_' + hashKey(apiPathOrUrl) + ext;
    const localUri: string = 'file://' + localPath;
    try {
      if (fileIo.accessSync(localPath)) {
        DeskClient.filePathMem.set(apiPathOrUrl, localUri);
        return localUri;
      }
    } catch (_e) {
    }

    const req: http.HttpRequest = http.createHttp();
    const headers: Record<string, string> = {};
    const tok: string = Secret.loadKey(SEC_TOKEN);
    if (tok !== '') {
      headers['Authorization'] = 'Bearer ' + tok;
    }
    try {
      const res: http.HttpResponse = await req.request(DeskClient.baseUrl() + apiPathOrUrl, {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 10000,
        readTimeout: 45000
      });
      if (res.responseCode >= 200 && res.responseCode < 300 && res.result instanceof ArrayBuffer) {
        const buf: ArrayBuffer = res.result as ArrayBuffer;
        if (buf.byteLength > 0) {
          const f: fileIo.File = fileIo.openSync(
            localPath,
            fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY
          );
          try {
            fileIo.writeSync(f.fd, buf);
          } finally {
            fileIo.closeSync(f);
          }
          DeskClient.filePathMem.set(apiPathOrUrl, localUri);
          return localUri;
        }
      }
    } catch (_e) {
    } finally {
      req.destroy();
    }
    return '';
  }

  static async downloadAuthImage(apiPathOrUrl: string): Promise<string> {
    return DeskClient.downloadAuthFile(apiPathOrUrl, '.png');
  }
}
