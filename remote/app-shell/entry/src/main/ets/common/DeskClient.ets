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
  DeskGhIssue,
  DeskIssueDetailResp
} from '../view/desk/DeskModels';

export const DEFAULT_DESK_BASE: string = 'https://desk.juo.de5.net';
const DESK_PREF_STORE: string = 'dsh_mobile_desk';
const KEY_BASE_URL: string = 'base_url';
const KEY_CACHE_JSON: string = 'cache_v2';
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
 * - 支持本地 preferences SWR 缓存（秒开）与 401 自动静默续登；
 * - 支持私有 GitHub/R2 截图带鉴权下载到本机缓存目录，供原生 Image 与全屏看图直接渲染。
 */
export class DeskClient {
  private static imgPathMem: Map<string, string> = new Map<string, string>();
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
      if (issues[i].state === 'open' && issues[i].unread) {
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
    withAuth: boolean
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
        readTimeout: 25000,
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
    body: string = ''
  ): Promise<string> {
    try {
      return await DeskClient.rawRequest(method, path, body, true);
    } catch (e) {
      if (e instanceof DeskHttpError && e.status === 401) {
        const savedPw: string = Secret.loadKey(SEC_PW);
        if (savedPw !== '') {
          await DeskClient.login(savedPw, DeskClient.baseUrl());
          return await DeskClient.rawRequest(method, path, body, true);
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
    try {
      const p: preferences.Preferences = deskStore();
      p.putSync(KEY_CACHE_JSON, '');
      p.flushSync();
    } catch (_e) {
    }
    AppStorage.setOrCreate('deskUnread', 0);
    AppStorage.setOrCreate('deskUnlocked', false);
  }

  static async bootstrap(lite: boolean = true): Promise<DeskBootstrap> {
    const qs: string = lite ? '?lite=1' : '';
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
    const resp: DeskIssueDetailResp = { issue: parsed.issue, linked_cf_tickets: linked };
    return resp;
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
    const resp: DeskIssueDetailResp = { issue: parsed.issue, linked_cf_tickets: linked };
    return resp;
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
    const resp: DeskIssueDetailResp = { issue: parsed.issue, linked_cf_tickets: linked };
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
   * 下载需要鉴权的私有截图到本机 cacheDir 并返回 file:// URI，供 Image 与 bigImg 直接显示。
   */
  static async downloadAuthImage(apiPathOrUrl: string): Promise<string> {
    if (apiPathOrUrl === '') {
      return '';
    }
    const hit: string | undefined = DeskClient.imgPathMem.get(apiPathOrUrl);
    if (hit !== undefined && hit !== '') {
      return hit;
    }
    if (!apiPathOrUrl.startsWith('/api/')) {
      return apiPathOrUrl;
    }
    const lower: string = apiPathOrUrl.toLowerCase();
    let ext: string = '.png';
    if (lower.indexOf('.jpg') >= 0 || lower.indexOf('.jpeg') >= 0) {
      ext = '.jpg';
    } else if (lower.indexOf('.webp') >= 0) {
      ext = '.webp';
    } else if (lower.indexOf('.gif') >= 0) {
      ext = '.gif';
    }
    const localPath: string = AppCtx.ability().cacheDir + '/desk_img_' + hashKey(apiPathOrUrl) + ext;
    const localUri: string = 'file://' + localPath;
    try {
      if (fileIo.accessSync(localPath)) {
        DeskClient.imgPathMem.set(apiPathOrUrl, localUri);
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
        connectTimeout: 8000,
        readTimeout: 20000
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
          DeskClient.imgPathMem.set(apiPathOrUrl, localUri);
          return localUri;
        }
      }
    } catch (_e) {
    } finally {
      req.destroy();
    }
    return '';
  }
}
