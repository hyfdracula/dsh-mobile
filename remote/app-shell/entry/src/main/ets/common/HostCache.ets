import preferences from '@ohos.data.preferences';
import { AppCtx } from './AppCtx';
import { BackendInfo } from './ApiTypes';
import {
  backendCacheStorageKey,
  normalizeBackendScopeId,
  previewCacheStorageKey,
  sanitizeBackendList,
  sessionRowsCacheStorageKey
} from './BackendScopeLogic';

interface CachedPreviewEntry {
  id: string;
  p: string;
  c: number;
}

export const HOST_SNAPSHOT_STORE: string = 'dsh_mobile_previews';

/**
 * 按配对电脑作用域严格隔离的磁盘快照仓库（单源管理引擎列表、摘要缓存与忘机清理）：
 * - 拒绝读写旧全局无作用域键（'backends' / 'items'），彻底防止旧缓存回流与多设备互相覆盖；
 * - 供 Api.ets 与 SessionModels.ets 共享，消除跨页面重复落盘与漏写。
 */
export class HostCache {
  private static store(): preferences.Preferences | null {
    try {
      const opts: preferences.Options = { name: HOST_SNAPSHOT_STORE };
      return preferences.getPreferencesSync(AppCtx.ability(), opts);
    } catch (_e) {
      return null;
    }
  }

  /** 按主机作用域同步读取已启用的智能体引擎快照。 */
  static readBackends(scopeId: string, fallback: BackendInfo[] = []): BackendInfo[] {
    const key: string = backendCacheStorageKey(scopeId);
    if (key === '') {
      return fallback;
    }
    const store: preferences.Preferences | null = HostCache.store();
    if (store === null) {
      return fallback;
    }
    try {
      const raw: string = store.getSync(key, '') as string;
      if (raw === '') {
        return fallback;
      }
      const parsed: BackendInfo[] = JSON.parse(raw) as BackendInfo[];
      const clean: BackendInfo[] = sanitizeBackendList(parsed);
      if (clean.length > 0) {
        return clean;
      }
    } catch (_e) {
    }
    return fallback;
  }

  /** 按主机作用域持久化净化后的智能体引擎快照。 */
  static writeBackends(scopeId: string, list: BackendInfo[]): void {
    const key: string = backendCacheStorageKey(scopeId);
    if (key === '') {
      return;
    }
    const store: preferences.Preferences | null = HostCache.store();
    if (store === null) {
      return;
    }
    try {
      const clean: BackendInfo[] = sanitizeBackendList(list);
      store.putSync(key, JSON.stringify(clean));
      store.flushSync();
    } catch (_e) {
    }
  }

  /** 按主机作用域同步读取会话摘要与消息数快照。 */
  static readPreviews(
    scopeId: string,
    textMap: Map<string, string>,
    countMap: Map<string, number>
  ): void {
    const key: string = previewCacheStorageKey(scopeId);
    if (key === '') {
      return;
    }
    const store: preferences.Preferences | null = HostCache.store();
    if (store === null) {
      return;
    }
    try {
      const raw: string = store.getSync(key, '') as string;
      if (raw === '') {
        return;
      }
      const parsed: CachedPreviewEntry[] = JSON.parse(raw) as CachedPreviewEntry[];
      if (!Array.isArray(parsed)) {
        return;
      }
      for (let i = 0; i < parsed.length; i++) {
        const item: CachedPreviewEntry = parsed[i];
        if (item === null || item === undefined || typeof item.id !== 'string' || item.id === '' ||
          typeof item.p !== 'string') {
          continue;
        }
        if (!textMap.has(item.id)) {
          textMap.set(item.id, item.p);
        }
        if (!countMap.has(item.id)) {
          const cnt: number = typeof item.c === 'number' && item.c >= 0 ? item.c : 0;
          countMap.set(item.id, cnt);
        }
      }
    } catch (_e) {
    }
  }

  /** 按主机作用域持久化首屏与近期活跃会话摘要（最多 80 条）。 */
  static writePreviews(
    scopeId: string,
    textMap: Map<string, string>,
    countMap: Map<string, number>,
    orderIds: string[]
  ): void {
    const key: string = previewCacheStorageKey(scopeId);
    if (key === '') {
      return;
    }
    const store: preferences.Preferences | null = HostCache.store();
    if (store === null) {
      return;
    }
    try {
      const out: CachedPreviewEntry[] = [];
      const seen: Set<string> = new Set<string>();
      for (let i = 0; i < orderIds.length && out.length < 80; i++) {
        const id: string = orderIds[i];
        if (id === '' || seen.has(id)) {
          continue;
        }
        if (textMap.has(id) || (countMap.get(id) ?? 0) > 0) {
          seen.add(id);
          out.push({
            id: id,
            p: textMap.get(id) ?? '',
            c: countMap.get(id) ?? 0
          });
        }
      }
      textMap.forEach((pv: string, id: string) => {
        if (out.length >= 80 || id === '' || seen.has(id)) {
          return;
        }
        const cnt: number = countMap.get(id) ?? 0;
        if (pv !== '' || cnt > 0) {
          seen.add(id);
          out.push({ id: id, p: pv, c: cnt });
        }
      });
      store.putSync(key, JSON.stringify(out));
      store.flushSync();
    } catch (_e) {
    }
  }

  /** 忘记指定配对电脑时清除其全部隔离磁盘快照（引擎列表、会话行、摘要）。 */
  static clearScope(scopeId: string): void {
    const clean: string = normalizeBackendScopeId(scopeId);
    if (clean === '') {
      return;
    }
    const store: preferences.Preferences | null = HostCache.store();
    if (store === null) {
      return;
    }
    try {
      const bk: string = backendCacheStorageKey(clean);
      const pk: string = previewCacheStorageKey(clean);
      const rk: string = sessionRowsCacheStorageKey(clean);
      if (bk !== '') {
        store.deleteSync(bk);
      }
      if (pk !== '') {
        store.deleteSync(pk);
      }
      if (rk !== '') {
        store.deleteSync(rk);
      }
      store.flushSync();
    } catch (_e) {
    }
  }
}
