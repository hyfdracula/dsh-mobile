import preferences from '@ohos.data.preferences';
import { fileIo } from '@kit.CoreFileKit';
import { AppCtx } from './AppCtx';
import { FilePart } from './Files';
import { ImagePart } from './Images';

const STORE: string = 'dsh_mobile_drafts';
const KEY: string = 'rows';
const KEY_DISMISSED_TASKS: string = 'dismissed_tasks';
const KEY_ATT_INDEX: string = 'att_index';
const KEY_SCROLL_MARKS: string = 'scroll_marks';
/** 只留最近这么多个会话的草稿，避免 preferences 无限长大。 */
const LIMIT: number = 60;
const SCROLL_LIMIT: number = 80;
/** 磁盘最多保留最近 12 个会话的未发送图片/文件草稿，防止占用过多存储空间。 */
const ATT_LIMIT: number = 12;
const ATT_MAX_BYTES: number = 22 * 1024 * 1024;

interface DraftRow {
  id: string;
  text: string;
}

interface DismissedTaskRow {
  id: string;
  sig: string;
}

export interface ScrollBookmark {
  seq: number;
  atBottom: boolean;
}

interface ScrollMarkRow {
  id: string;
  seq: number;
  atBottom: boolean;
}

interface DraftAttachPayload {
  id: string;
  images: ImagePart[];
  files: FilePart[];
}

function hashSessionKey(id: string): string {
  let h: number = 2166136261;
  for (let i = 0; i < id.length; i++) {
    h ^= id.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return 'att_' + (h >>> 0).toString(36) + '_' + String(id.length);
}

function cloneImages(src: ImagePart[]): ImagePart[] {
  const out: ImagePart[] = [];
  for (let i = 0; i < src.length; i++) {
    out.push({ mediaType: src[i].mediaType, data: src[i].data, name: src[i].name });
  }
  return out;
}

function cloneFiles(src: FilePart[]): FilePart[] {
  const out: FilePart[] = [];
  for (let i = 0; i < src.length; i++) {
    out.push({ name: src[i].name, data: src[i].data });
  }
  return out;
}

/**
 * 输入框草稿与待发附件（文字 / 图片 / 文件）+ 已手动右滑清除的任务签名：
 * - 文本与已清除任务签名存内存 + preferences；
 * - 待发图片/文件存内存即时恢复，并异步按会话落盘到应用沙箱 filesDir/draft_att/，
 *   切走退出会话甚至重启进程后再回来都还在，发送成功后自动清理。
 */
export class Drafts {
  private static mem: Map<string, string> | null = null;
  private static dismissedTasks: Map<string, string> | null = null;
  private static scrollMarks: Map<string, ScrollBookmark> | null = null;
  private static attMem: Map<string, DraftAttachPayload> = new Map<string, DraftAttachPayload>();
  private static attIndex: string[] = [];
  private static attIndexLoaded: boolean = false;
  private static store: preferences.Preferences | null = null;
  private static timer: number = 0;

  private static ensure(): void {
    if (Drafts.mem !== null && Drafts.dismissedTasks !== null && Drafts.scrollMarks !== null) {
      return;
    }
    Drafts.mem = new Map<string, string>();
    Drafts.dismissedTasks = new Map<string, string>();
    Drafts.scrollMarks = new Map<string, ScrollBookmark>();
    try {
      const p: preferences.Preferences = preferences.getPreferencesSync(AppCtx.ability(), { name: STORE });
      Drafts.store = p;
      const raw: string = p.getSync(KEY, '') as string;
      if (raw !== '') {
        const rows: DraftRow[] = JSON.parse(raw) as DraftRow[];
        for (let i = 0; i < rows.length; i++) {
          if (rows[i].text !== '') {
            Drafts.mem.set(rows[i].id, rows[i].text);
          }
        }
      }
      const rawDis: string = p.getSync(KEY_DISMISSED_TASKS, '') as string;
      if (rawDis !== '') {
        const drows: DismissedTaskRow[] = JSON.parse(rawDis) as DismissedTaskRow[];
        for (let i = 0; i < drows.length; i++) {
          if (drows[i].id !== '' && drows[i].sig !== '') {
            Drafts.dismissedTasks.set(drows[i].id, drows[i].sig);
          }
        }
      }
      const rawScroll: string = p.getSync(KEY_SCROLL_MARKS, '') as string;
      if (rawScroll !== '') {
        const srows: ScrollMarkRow[] = JSON.parse(rawScroll) as ScrollMarkRow[];
        if (Array.isArray(srows)) {
          for (let i = 0; i < srows.length; i++) {
            if (srows[i].id !== '') {
              Drafts.scrollMarks.set(srows[i].id, {
                seq: srows[i].seq,
                atBottom: srows[i].atBottom === true
              });
            }
          }
        }
      }
      if (!Drafts.attIndexLoaded) {
        Drafts.attIndexLoaded = true;
        const rawIdx: string = p.getSync(KEY_ATT_INDEX, '') as string;
        if (rawIdx !== '') {
          const parsedIdx: string[] = JSON.parse(rawIdx) as string[];
          if (Array.isArray(parsedIdx)) {
            Drafts.attIndex = parsedIdx;
          }
        }
      }
    } catch (e) {
      console.info('DSH_DRAFT load failed: ' + JSON.stringify(e));
    }
  }

  private static attDirPath(): string {
    try {
      return AppCtx.ability().filesDir + '/draft_att';
    } catch (_e) {
      return '';
    }
  }

  private static attFilePath(id: string): string {
    const dir: string = Drafts.attDirPath();
    if (dir === '') {
      return '';
    }
    return dir + '/' + hashSessionKey(id) + '.json';
  }

  private static ensureAttDir(): string {
    const dir: string = Drafts.attDirPath();
    if (dir === '') {
      return '';
    }
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir);
      }
    } catch (_e) {
      try {
        fileIo.mkdirSync(dir);
      } catch (_e2) {
      }
    }
    return dir;
  }

  private static readAttachFromDisk(id: string): DraftAttachPayload | null {
    const path: string = Drafts.attFilePath(id);
    if (path === '') {
      return null;
    }
    try {
      if (!fileIo.accessSync(path)) {
        return null;
      }
      const raw: string = fileIo.readTextSync(path);
      if (raw === '') {
        return null;
      }
      const parsed: DraftAttachPayload = JSON.parse(raw) as DraftAttachPayload;
      if (parsed === null || parsed === undefined || parsed.id !== id) {
        return null;
      }
      const imgs: ImagePart[] = Array.isArray(parsed.images) ? cloneImages(parsed.images) : [];
      const files: FilePart[] = Array.isArray(parsed.files) ? cloneFiles(parsed.files) : [];
      if (imgs.length === 0 && files.length === 0) {
        return null;
      }
      const clean: DraftAttachPayload = { id: id, images: imgs, files: files };
      return clean;
    } catch (_e) {
      return null;
    }
  }

  private static deleteAttachDisk(id: string): void {
    const path: string = Drafts.attFilePath(id);
    if (path === '') {
      return;
    }
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (_e) {
    }
  }

  private static writeAttachToDisk(id: string, payload: DraftAttachPayload | null): void {
    Drafts.ensure();
    const pos: number = Drafts.attIndex.indexOf(id);
    if (pos >= 0) {
      Drafts.attIndex.splice(pos, 1);
    }
    if (payload === null || (payload.images.length === 0 && payload.files.length === 0)) {
      Drafts.deleteAttachDisk(id);
    } else {
      const dir: string = Drafts.ensureAttDir();
      if (dir !== '') {
        const serialized: string = JSON.stringify(payload);
        if (serialized.length <= ATT_MAX_BYTES) {
          const path: string = Drafts.attFilePath(id);
          let file: fileIo.File | null = null;
          try {
            file = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
            fileIo.writeSync(file.fd, serialized);
            Drafts.attIndex.push(id);
          } catch (e) {
            console.info('DSH_DRAFT att save failed: ' + JSON.stringify(e));
          } finally {
            if (file !== null) {
              try {
                fileIo.closeSync(file);
              } catch (_e2) {
              }
            }
          }
        }
      }
    }
    while (Drafts.attIndex.length > ATT_LIMIT) {
      const oldest: string | undefined = Drafts.attIndex.shift();
      if (oldest !== undefined) {
        Drafts.attMem.delete(oldest);
        Drafts.deleteAttachDisk(oldest);
      }
    }
    if (Drafts.store !== null) {
      try {
        Drafts.store.putSync(KEY_ATT_INDEX, JSON.stringify(Drafts.attIndex));
        Drafts.store.flushSync();
      } catch (_e) {
      }
    }
  }

  private static loadAttachBundle(id: string): DraftAttachPayload | null {
    Drafts.ensure();
    const hit: DraftAttachPayload | undefined = Drafts.attMem.get(id);
    if (hit !== undefined) {
      return hit;
    }
    const disk: DraftAttachPayload | null = Drafts.readAttachFromDisk(id);
    if (disk !== null) {
      Drafts.attMem.set(id, disk);
    }
    return disk;
  }

  static get(id: string): string {
    Drafts.ensure();
    if (Drafts.mem === null) {
      return '';
    }
    const v: string | undefined = Drafts.mem.get(id);
    return v === undefined ? '' : v;
  }

  static set(id: string, text: string): void {
    Drafts.ensure();
    if (Drafts.mem === null) {
      return;
    }
    if (text.trim() === '') {
      Drafts.mem.delete(id);
    } else {
      // 重新 set 会把它挪到 Map 末尾，清旧的从头部删就够
      Drafts.mem.delete(id);
      Drafts.mem.set(id, text);
    }
    while (Drafts.mem.size > LIMIT) {
      const first: string | undefined = Drafts.mem.keys().next().value;
      if (first === undefined) {
        break;
      }
      Drafts.mem.delete(first);
    }
    if (Drafts.timer !== 0) {
      clearTimeout(Drafts.timer);
    }
    Drafts.timer = setTimeout(() => {
      Drafts.flush();
    }, 500);
  }

  static getImages(id: string): ImagePart[] {
    const bundle: DraftAttachPayload | null = Drafts.loadAttachBundle(id);
    return bundle !== null ? cloneImages(bundle.images) : [];
  }

  static getFiles(id: string): FilePart[] {
    const bundle: DraftAttachPayload | null = Drafts.loadAttachBundle(id);
    return bundle !== null ? cloneFiles(bundle.files) : [];
  }

  static setAttachments(id: string, images: ImagePart[], files: FilePart[]): void {
    Drafts.ensure();
    if (id === '') {
      return;
    }
    if (images.length === 0 && files.length === 0) {
      Drafts.attMem.delete(id);
      Drafts.writeAttachToDisk(id, null);
      return;
    }
    const bundle: DraftAttachPayload = {
      id: id,
      images: cloneImages(images),
      files: cloneFiles(files)
    };
    Drafts.attMem.delete(id);
    Drafts.attMem.set(id, bundle);
    Drafts.writeAttachToDisk(id, bundle);
  }

  static setImages(id: string, images: ImagePart[]): void {
    const curFiles: FilePart[] = Drafts.getFiles(id);
    Drafts.setAttachments(id, images, curFiles);
  }

  static setFiles(id: string, files: FilePart[]): void {
    const curImages: ImagePart[] = Drafts.getImages(id);
    Drafts.setAttachments(id, curImages, files);
  }

  static clearAttachments(id: string): void {
    Drafts.setAttachments(id, [], []);
  }

  /** 读取某个会话上次离开时的阅读位置书签。 */
  static getScrollBookmark(id: string): ScrollBookmark | null {
    Drafts.ensure();
    if (Drafts.scrollMarks === null || id === '') {
      return null;
    }
    const hit: ScrollBookmark | undefined = Drafts.scrollMarks.get(id);
    if (hit === undefined) {
      return null;
    }
    return { seq: hit.seq, atBottom: hit.atBottom };
  }

  /** 记录某个会话当前的阅读位置（在底部时自动清除向上锚点，恢复默认置底）。 */
  static setScrollBookmark(id: string, seq: number, atBottom: boolean): void {
    Drafts.ensure();
    if (Drafts.scrollMarks === null || id === '') {
      return;
    }
    if (atBottom || seq <= 0) {
      Drafts.scrollMarks.delete(id);
    } else {
      Drafts.scrollMarks.delete(id);
      Drafts.scrollMarks.set(id, { seq: seq, atBottom: false });
      while (Drafts.scrollMarks.size > SCROLL_LIMIT) {
        const first: string | undefined = Drafts.scrollMarks.keys().next().value;
        if (first === undefined) {
          break;
        }
        Drafts.scrollMarks.delete(first);
      }
    }
    if (Drafts.timer !== 0) {
      clearTimeout(Drafts.timer);
    }
    Drafts.timer = setTimeout(() => {
      Drafts.flush();
    }, 450);
  }

  /** 读取某个会话用户已手动右滑清除的已完成任务签名。 */
  static getDismissedTaskSig(id: string): string {
    Drafts.ensure();
    if (Drafts.dismissedTasks === null || id === '') {
      return '';
    }
    const v: string | undefined = Drafts.dismissedTasks.get(id);
    return v === undefined ? '' : v;
  }

  /** 记录或清除某个会话的已完成任务右滑隐藏签名。 */
  static setDismissedTaskSig(id: string, sig: string): void {
    Drafts.ensure();
    if (Drafts.dismissedTasks === null || id === '') {
      return;
    }
    if (sig === '') {
      Drafts.dismissedTasks.delete(id);
    } else {
      Drafts.dismissedTasks.delete(id);
      Drafts.dismissedTasks.set(id, sig);
    }
    while (Drafts.dismissedTasks.size > LIMIT) {
      const first: string | undefined = Drafts.dismissedTasks.keys().next().value;
      if (first === undefined) {
        break;
      }
      Drafts.dismissedTasks.delete(first);
    }
    Drafts.flush();
  }

  /** 草稿条数：设置里的「应用数据」用它显示与清理。 */
  static count(): number {
    Drafts.ensure();
    const ids: Set<string> = new Set<string>();
    if (Drafts.mem !== null) {
      Drafts.mem.forEach((_v: string, k: string) => {
        ids.add(k);
      });
    }
    for (let i = 0; i < Drafts.attIndex.length; i++) {
      ids.add(Drafts.attIndex[i]);
    }
    Drafts.attMem.forEach((_v: DraftAttachPayload, k: string) => {
      ids.add(k);
    });
    return ids.size;
  }

  static clearAll(): void {
    Drafts.ensure();
    if (Drafts.mem !== null) {
      Drafts.mem.clear();
    }
    for (let i = 0; i < Drafts.attIndex.length; i++) {
      Drafts.deleteAttachDisk(Drafts.attIndex[i]);
    }
    Drafts.attMem.forEach((_v: DraftAttachPayload, k: string) => {
      Drafts.deleteAttachDisk(k);
    });
    Drafts.attMem.clear();
    Drafts.attIndex = [];
    if (Drafts.store !== null) {
      try {
        Drafts.store.putSync(KEY_ATT_INDEX, '[]');
      } catch (_e) {
      }
    }
    Drafts.flush();
  }

  /** 立刻落盘（离页、退到后台时用）。 */
  static flush(): void {
    if (Drafts.mem === null || Drafts.store === null) {
      return;
    }
    if (Drafts.timer !== 0) {
      clearTimeout(Drafts.timer);
      Drafts.timer = 0;
    }
    const rows: DraftRow[] = [];
    const it = Drafts.mem.entries();
    let step: IteratorResult<[string, string], undefined> = it.next();
    while (!step.done) {
      const row: DraftRow = { id: step.value[0], text: step.value[1] };
      rows.push(row);
      step = it.next();
    }
    const drows: DismissedTaskRow[] = [];
    if (Drafts.dismissedTasks !== null) {
      const dit = Drafts.dismissedTasks.entries();
      let dstep: IteratorResult<[string, string], undefined> = dit.next();
      while (!dstep.done) {
        const drow: DismissedTaskRow = { id: dstep.value[0], sig: dstep.value[1] };
        drows.push(drow);
        dstep = dit.next();
      }
    }
    const srows: ScrollMarkRow[] = [];
    if (Drafts.scrollMarks !== null) {
      const sit = Drafts.scrollMarks.entries();
      let sstep: IteratorResult<[string, ScrollBookmark], undefined> = sit.next();
      while (!sstep.done) {
        const srow: ScrollMarkRow = {
          id: sstep.value[0],
          seq: sstep.value[1].seq,
          atBottom: sstep.value[1].atBottom
        };
        srows.push(srow);
        sstep = sit.next();
      }
    }
    try {
      Drafts.store.putSync(KEY, JSON.stringify(rows));
      Drafts.store.putSync(KEY_DISMISSED_TASKS, JSON.stringify(drows));
      Drafts.store.putSync(KEY_SCROLL_MARKS, JSON.stringify(srows));
      Drafts.store.flushSync();
    } catch (e) {
      console.info('DSH_DRAFT save failed: ' + JSON.stringify(e));
    }
  }
}
