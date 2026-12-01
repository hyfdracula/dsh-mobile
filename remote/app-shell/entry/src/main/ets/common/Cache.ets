import fs from '@ohos.file.fs';
import { backendIdOfSession, Message } from './Api';
import { AppCtx } from './AppCtx';

/** 一个会话最近一次拉到的样子：冷启动先拿它铺屏，再去要新的。 */
export interface ChatSnapshot {
  at: number;
  total: number;
  running: boolean;
  lastTurn: string;
  messages: Message[];
  id?: string;
  title?: string;
  backend?: string;
  fullCached?: boolean;
}

/** 单条对话本地缓存摘要（供存储空间页面逐条展示与按需删除）。 */
export interface CachedSessionEntry {
  id: string;
  fileName: string;
  filePath: string;
  title: string;
  backend: string;
  msgCount: number;
  total: number;
  bytes: number;
  updatedAt: number;
  fullCached: boolean;
}

interface CacheMeta {
  name: string;
  mtime: number;
}

const KEEP: number = 300;
const MAX_MSGS: number = 3000;
const MAX_FULL_MSGS: number = 12000;

function dirOf(): string {
  const d: string = AppCtx.ability().filesDir + '/msgs';
  try {
    if (!fs.accessSync(d)) {
      fs.mkdirSync(d);
    }
  } catch (e) {
  }
  return d;
}

/** 将含 `codex:` / `claude:` 等冒号或斜杠的会话 ID 映射为安全文件名。 */
function safeStem(id: string): string {
  return encodeURIComponent(id).replace(/%/g, '_');
}

function pathOf(id: string): string {
  return dirOf() + '/' + safeStem(id) + '.json';
}

function legacyPathOf(id: string): string {
  if (id.indexOf('/') >= 0 || id.indexOf('\\') >= 0 || id.indexOf(':') >= 0) {
    return '';
  }
  return dirOf() + '/' + id + '.json';
}

function fallbackTitleOf(id: string, messages: Message[]): string {
  for (let i = 0; i < messages.length; i++) {
    const m: Message = messages[i];
    if (m.role === 'user' && m.text.trim() !== '') {
      return m.text.replace(/\s+/g, ' ').trim().slice(0, 28);
    }
  }
  const colon: number = id.indexOf(':');
  const raw: string = colon >= 0 ? id.slice(colon + 1) : id;
  return raw.length > 14 ? raw.slice(0, 14) : (raw !== '' ? raw : '未命名会话');
}

/** 超出 KEEP 的旧文件按 mtime 数组精确排序删掉，避免同秒 mtime 碰撞漏删。 */
function prune(): void {
  try {
    const dir: string = dirOf();
    const names: string[] = fs.listFileSync(dir);
    if (names.length <= KEEP) {
      return;
    }
    const items: CacheMeta[] = [];
    for (let i = 0; i < names.length; i++) {
      const n: string = names[i];
      if (!n.endsWith('.json')) {
        continue;
      }
      try {
        const st = fs.statSync(dir + '/' + n);
        items.push({ name: n, mtime: st.mtime });
      } catch (e) {
      }
    }
    if (items.length <= KEEP) {
      return;
    }
    items.sort((a: CacheMeta, b: CacheMeta) => a.mtime - b.mtime);
    const drop: number = items.length - KEEP;
    for (let i = 0; i < drop; i++) {
      try {
        fs.unlinkSync(dir + '/' + items[i].name);
      } catch (e) {
      }
    }
  } catch (e) {
  }
}

export class ChatCache {
  static read(id: string): ChatSnapshot | null {
    try {
      let p: string = pathOf(id);
      if (!fs.accessSync(p)) {
        const leg: string = legacyPathOf(id);
        if (leg !== '' && fs.accessSync(leg)) {
          p = leg;
        } else {
          return null;
        }
      }
      const raw: string = fs.readTextSync(p);
      if (raw === '') {
        return null;
      }
      const s: ChatSnapshot = JSON.parse(raw) as ChatSnapshot;
      if (s.messages === undefined || s.messages.length === 0) {
        return null;
      }
      return s;
    } catch (e) {
      return null;
    }
  }

  static write(
    id: string,
    messages: Message[],
    total: number,
    running: boolean,
    lastTurn: string,
    title: string = '',
    fullCached?: boolean
  ): void {
    const p: string = pathOf(id);
    const tmp: string = p + '.tmp.' + String(Date.now());
    let f: fs.File | null = null;
    try {
      let effectiveTitle: string = title.trim();
      let effectiveFull: boolean = fullCached === true;
      if (effectiveTitle === '' || fullCached === undefined) {
        const prev: ChatSnapshot | null = ChatCache.read(id);
        if (prev !== null) {
          if (effectiveTitle === '' && prev.title !== undefined && prev.title.trim() !== '') {
            effectiveTitle = prev.title.trim();
          }
          if (fullCached === undefined && prev.fullCached === true && messages.length >= prev.messages.length) {
            effectiveFull = true;
          }
        }
      }
      const cap: number = effectiveFull ? MAX_FULL_MSGS : MAX_MSGS;
      const tail: Message[] = messages.length > cap ? messages.slice(messages.length - cap) : messages;
      const effTotal: number = total > tail.length ? total : tail.length;
      const s: ChatSnapshot = {
        at: Date.now(),
        total: effTotal,
        running: running,
        lastTurn: lastTurn,
        messages: tail,
        id: id,
        title: effectiveTitle !== '' ? effectiveTitle : fallbackTitleOf(id, tail),
        backend: backendIdOfSession(id),
        fullCached: effectiveFull || (effTotal > 0 && tail.length >= effTotal)
      };
      f = fs.openSync(tmp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      fs.writeSync(f.fd, JSON.stringify(s));
      fs.closeSync(f);
      f = null;
      fs.renameSync(tmp, p);
      prune();
    } catch (e) {
      try {
        fs.unlinkSync(tmp);
      } catch (e2) {
      }
    } finally {
      if (f !== null) {
        try {
          fs.closeSync(f);
        } catch (e3) {
        }
      }
    }
  }

  /** 枚举本机已缓存的所有单条会话快照（按占用体积降序排列），供存储空间管理逐条查看与删除。 */
  static listEntries(): CachedSessionEntry[] {
    const out: CachedSessionEntry[] = [];
    try {
      const dir: string = dirOf();
      const names: string[] = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const n: string = names[i];
        if (!n.endsWith('.json')) {
          continue;
        }
        const fp: string = dir + '/' + n;
        try {
          const st = fs.statSync(fp);
          const raw: string = fs.readTextSync(fp);
          if (raw === '') {
            continue;
          }
          const snap: ChatSnapshot = JSON.parse(raw) as ChatSnapshot;
          const msgs: Message[] = Array.isArray(snap.messages) ? snap.messages : [];
          const stem: string = n.slice(0, n.length - 5);
          const id: string = snap.id !== undefined && snap.id !== '' ? snap.id : stem;
          const title: string = snap.title !== undefined && snap.title.trim() !== ''
            ? snap.title.trim()
            : fallbackTitleOf(id, msgs);
          const backend: string = snap.backend !== undefined && snap.backend !== ''
            ? snap.backend
            : backendIdOfSession(id);
          const total: number = snap.total > msgs.length ? snap.total : msgs.length;
          const full: boolean = snap.fullCached === true || (total > 0 && msgs.length >= total);
          out.push({
            id: id,
            fileName: n,
            filePath: fp,
            title: title,
            backend: backend,
            msgCount: msgs.length,
            total: total,
            bytes: st.size,
            updatedAt: snap.at > 0 ? snap.at : st.mtime * 1000,
            fullCached: full
          });
        } catch (_e) {
        }
      }
    } catch (_e) {
    }
    out.sort((a: CachedSessionEntry, b: CachedSessionEntry) => b.bytes - a.bytes);
    return out;
  }

  /** 按文件路径精准删除单条会话缓存并返回释放字节数。 */
  static removeFile(filePath: string): number {
    if (filePath === '') {
      return 0;
    }
    let freed: number = 0;
    try {
      freed = fs.statSync(filePath).size;
    } catch (_e) {
      freed = 0;
    }
    try {
      fs.unlinkSync(filePath);
      return freed;
    } catch (_e) {
      return 0;
    }
  }

  static drop(id: string): void {
    try {
      fs.unlinkSync(pathOf(id));
    } catch (e) {
    }
    const leg: string = legacyPathOf(id);
    if (leg !== '') {
      try {
        fs.unlinkSync(leg);
      } catch (e) {
      }
    }
  }
}
