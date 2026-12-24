import { AcpAgentTemplate, BackendInfo, SessionRow, backendIdOfSession } from './ApiTypes';

/** 默认后端状态静默同步最小间隔（毫秒）：避免频繁切前后台重复打网关。 */
export const BACKEND_SYNC_MIN_INTERVAL_MS: number = 20000;
/** 当会话列表出现未收录外部引擎会话时的快速自愈同步间隔（毫秒）。 */
export const BACKEND_HEAL_MIN_INTERVAL_MS: number = 4000;
/** 首次/切机引擎同步因网络瞬断失败后的静默重试最小间隔（毫秒），即使尚无外部会话也可自愈。 */
export const BACKEND_RETRY_UNSYNCED_INTERVAL_MS: number = 10000;

/**
 * 规范化主机作用域 ID，空白或无归属时返回空串。
 */
export function normalizeBackendScopeId(scopeId: string | undefined): string {
  if (scopeId === undefined || scopeId === null) {
    return '';
  }
  return scopeId.trim();
}

/**
 * 生成按配对电脑严格隔离的引擎缓存键；空作用域返回空串并拒绝读写全局键，
 * 彻底杜绝多台设备共享同一缓存键造成的功能串机与反向覆盖。
 */
export function backendCacheStorageKey(scopeId: string | undefined): string {
  const clean: string = normalizeBackendScopeId(scopeId);
  return clean !== '' ? ('backends_v1_' + clean) : '';
}

/**
 * 生成按配对电脑严格隔离的会话摘要缓存键。
 */
export function previewCacheStorageKey(scopeId: string | undefined): string {
  const clean: string = normalizeBackendScopeId(scopeId);
  return clean !== '' ? ('previews_v1_' + clean) : '';
}

/**
 * 生成按配对电脑严格隔离的会话列表快照缓存键。
 */
export function sessionRowsCacheStorageKey(scopeId: string | undefined): string {
  const clean: string = normalizeBackendScopeId(scopeId);
  return clean !== '' ? ('rows_v1_' + clean) : '';
}

/**
 * 净化引擎列表（过滤空项、无效 ID 及重复条目），兼容损坏缓存或异构网关响应。
 */
export function sanitizeBackendList(raw: BackendInfo[] | undefined): BackendInfo[] {
  const out: BackendInfo[] = [];
  if (!Array.isArray(raw)) {
    return out;
  }
  const seen: Set<string> = new Set<string>();
  for (let i = 0; i < raw.length; i++) {
    const item: BackendInfo = raw[i];
    if (item === null || item === undefined || typeof item !== 'object') {
      continue;
    }
    const id: string = typeof item.id === 'string' ? item.id.trim() : '';
    if (id === '' || seen.has(id)) {
      continue;
    }
    seen.add(id);
    const label: string = typeof item.label === 'string' && item.label.trim() !== '' ? item.label : id;
    const isDsh: boolean = id === 'dsh';
    const installed: boolean = isDsh ? true : item.installed === true;
    const enabled: boolean = isDsh ? true : (installed && item.enabled === true);
    out.push({
      id: id,
      label: label,
      kind: typeof item.kind === 'string' ? item.kind : undefined,
      installed: installed,
      enabled: enabled,
      version: typeof item.version === 'string' ? item.version : '',
      status: typeof item.status === 'string' ? item.status : (enabled ? 'ready' : (installed ? 'disabled' : 'unavailable')),
      sessionCount: typeof item.sessionCount === 'number' && Number.isFinite(item.sessionCount) ? item.sessionCount : 0,
      error: typeof item.error === 'string' ? item.error : undefined,
      command: typeof item.command === 'string' ? item.command : undefined,
      args: Array.isArray(item.args) ? item.args.slice() : undefined,
      autoApprove: item.autoApprove === true ? true : (item.autoApprove === false ? false : undefined),
      companionPlugin: item.companionPlugin !== undefined ? item.companionPlugin : undefined,
      capabilities: item.capabilities
    });
  }
  return out;
}

/**
 * 全仓单源筛选「当前主机真正可用且已开启」的智能体引擎（DSH 始终保留，外部引擎需同时满足 installed && enabled）。
 */
export function selectEnabledBackends(list: BackendInfo[]): BackendInfo[] {
  const out: BackendInfo[] = [];
  for (let i = 0; i < list.length; i++) {
    const b: BackendInfo = list[i];
    if (b.id === 'dsh' || (b.installed && b.enabled)) {
      out.push(b);
    }
  }
  return out;
}

/**
 * 判断会话列表是否应展示顶部多引擎分类筛选胶囊条（仅非归档视图且当前主机启用至少 2 个引擎时展示）。
 */
export function shouldShowBackendFilterBar(list: BackendInfo[], archivedView: boolean): boolean {
  if (archivedView) {
    return false;
  }
  return selectEnabledBackends(list).length >= 2;
}

/**
 * 校准当前选中的引擎筛选器：若目标引擎在当前主机未开启或已关闭，自动回落为 'all'。
 */
export function reconcileBackendFilter(currentFilter: string, list: BackendInfo[]): string {
  if (currentFilter === '' || currentFilter === 'all') {
    return 'all';
  }
  const enabled: BackendInfo[] = selectEnabledBackends(list);
  for (let i = 0; i < enabled.length; i++) {
    if (enabled[i].id === currentFilter) {
      return currentFilter;
    }
  }
  return 'all';
}

/**
 * 校验当前主机的活跃会话列表中是否存在「尚未在当前引擎列表里标记为已启用」的外部引擎会话。
 * 用于在电脑端插件刚开启某引擎（如 DevEco Code）或冷启动引擎拉取偶发失败后自动触发后台校准。
 */
export function hasUnlistedExternalSession(rows: SessionRow[], backends: BackendInfo[]): boolean {
  const enabledIds: Set<string> = new Set<string>();
  const enabled: BackendInfo[] = selectEnabledBackends(backends);
  for (let i = 0; i < enabled.length; i++) {
    enabledIds.add(enabled[i].id);
  }
  for (let i = 0; i < rows.length; i++) {
    const r: SessionRow = rows[i];
    if (r.archived === true) {
      continue;
    }
    const bid: string = (r.backend !== undefined && r.backend !== '') ? r.backend : backendIdOfSession(r.id);
    if (bid !== '' && bid !== 'dsh' && !enabledIds.has(bid)) {
      return true;
    }
  }
  return false;
}

/**
 * 节流判断是否需要刷新当前主机的引擎列表。
 */
export function shouldRefreshBackends(
  syncedAt: number,
  now: number,
  minIntervalMs: number,
  force: boolean
): boolean {
  if (force || syncedAt <= 0) {
    return true;
  }
  return (now - syncedAt) >= minIntervalMs;
}

/**
 * 统一判断本轮是否应发起 /api/backends 同步：
 * - force=true 总是放行（切电脑、下拉刷新、手机端手动开关）；
 * - 旧网关明确返回 404（unsupported=true）时停止自动重试，直到切机或显式强制刷新；
 * - 尚未成功同步过（syncedAt<=0）时按 minIntervalMs 对 lastAttemptAt 节流，支持零外部会话场景下网络恢复自愈；
 * - 已同步过时同时满足距上次成功与上次尝试均达到 minIntervalMs。
 */
export function shouldAttemptBackendSync(
  syncedAt: number,
  lastAttemptAt: number,
  now: number,
  minIntervalMs: number,
  force: boolean,
  unsupported: boolean
): boolean {
  if (force) {
    return true;
  }
  if (unsupported) {
    return false;
  }
  if (syncedAt <= 0) {
    if (lastAttemptAt <= 0) {
      return true;
    }
    return (now - lastAttemptAt) >= minIntervalMs;
  }
  if ((now - syncedAt) < minIntervalMs) {
    return false;
  }
  return lastAttemptAt <= 0 || (now - lastAttemptAt) >= minIntervalMs;
}

/**
 * 竞态过期判定：切电脑（epoch / scope 变更）或更新一代请求已发出时，直接丢弃旧响应。
 */
export function isStaleBackendResponse(
  reqEpoch: number,
  curEpoch: number,
  reqGen: number,
  curGen: number,
  reqScope: string,
  curScope: string
): boolean {
  if (reqEpoch !== curEpoch || reqGen !== curGen) {
    return true;
  }
  return normalizeBackendScopeId(reqScope) !== normalizeBackendScopeId(curScope);
}

/**
 * 按主机作用域严格隔离的内存级引擎与模板缓存容器，彻底取代无归属全局单例数组。
 */
export class BackendScopedCache {
  private backendsByScope: Map<string, BackendInfo[]> = new Map<string, BackendInfo[]>();
  private templatesByScope: Map<string, AcpAgentTemplate[]> = new Map<string, AcpAgentTemplate[]>();

  getBackends(scopeId: string | undefined): BackendInfo[] {
    const key: string = normalizeBackendScopeId(scopeId);
    if (key === '') {
      return [];
    }
    const hit: BackendInfo[] | undefined = this.backendsByScope.get(key);
    return hit !== undefined ? hit.slice() : [];
  }

  getTemplates(scopeId: string | undefined): AcpAgentTemplate[] {
    const key: string = normalizeBackendScopeId(scopeId);
    if (key === '') {
      return [];
    }
    const hit: AcpAgentTemplate[] | undefined = this.templatesByScope.get(key);
    return hit !== undefined ? hit.slice() : [];
  }

  setBundle(scopeId: string | undefined, backends: BackendInfo[], templates: AcpAgentTemplate[]): void {
    const key: string = normalizeBackendScopeId(scopeId);
    if (key === '') {
      return;
    }
    this.backendsByScope.set(key, sanitizeBackendList(backends));
    if (templates.length > 0) {
      this.templatesByScope.set(key, templates.slice());
    }
  }

  patchBackend(scopeId: string | undefined, updated: BackendInfo): void {
    const key: string = normalizeBackendScopeId(scopeId);
    if (key === '') {
      return;
    }
    const cur: BackendInfo[] | undefined = this.backendsByScope.get(key);
    if (cur === undefined || cur.length === 0) {
      return;
    }
    const cleanArr: BackendInfo[] = sanitizeBackendList([updated]);
    if (cleanArr.length === 0) {
      return;
    }
    const clean: BackendInfo = cleanArr[0];
    this.backendsByScope.set(key, cur.map((x: BackendInfo): BackendInfo => x.id === clean.id ? clean : x));
  }

  upsertBackend(scopeId: string | undefined, saved: BackendInfo): void {
    const key: string = normalizeBackendScopeId(scopeId);
    if (key === '') {
      return;
    }
    const cleanArr: BackendInfo[] = sanitizeBackendList([saved]);
    if (cleanArr.length === 0) {
      return;
    }
    const clean: BackendInfo = cleanArr[0];
    const cur: BackendInfo[] = this.backendsByScope.get(key) ?? [];
    const exists: boolean = cur.some((x: BackendInfo): boolean => x.id === clean.id);
    if (exists) {
      this.backendsByScope.set(key, cur.map((x: BackendInfo): BackendInfo => x.id === clean.id ? clean : x));
    } else {
      this.backendsByScope.set(key, cur.concat([clean]));
    }
  }

  removeBackend(scopeId: string | undefined, id: string): void {
    const key: string = normalizeBackendScopeId(scopeId);
    if (key === '') {
      return;
    }
    const cur: BackendInfo[] | undefined = this.backendsByScope.get(key);
    if (cur === undefined || cur.length === 0) {
      return;
    }
    this.backendsByScope.set(key, cur.filter((x: BackendInfo): boolean => x.id !== id));
  }

  clearScope(scopeId: string | undefined): void {
    const key: string = normalizeBackendScopeId(scopeId);
    if (key === '') {
      return;
    }
    this.backendsByScope.delete(key);
    this.templatesByScope.delete(key);
  }

  clearAll(): void {
    this.backendsByScope.clear();
    this.templatesByScope.clear();
  }
}
