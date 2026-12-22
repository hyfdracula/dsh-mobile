import preferences from '@ohos.data.preferences';
import { AppCtx } from './AppCtx';
import { LocalIpv4Subnet } from './LanRules';
import { LinkLog } from './LinkLog';
import {
  Machine,
  MAX_MACHINE_NAME_LEN,
  applyMachineHostNameMeta,
  applyMachineRename,
  applyMachineResetName,
  hasMachineLanChannel,
  hasMachineWanChannel,
  hostOfMachineUrl,
  looksDefaultMachineName,
  machineChannelLabel,
  machineDefaultName,
  machineHasE2ee,
  machinePopupSub,
  machinePrimaryAddress,
  machineSubInfoLine,
  mergeMachineUrls,
  migrateLegacyLanInWan,
  normalizeMachineLanList,
  rowWanPriorityWithSubnets,
  sanitizeMachineName,
  trimMachineUrl,
  wanPriorityWithSubnets
} from './MachineLogic';
import { Net } from './Net';
import { Secret } from './Secret';

export { Machine, MAX_MACHINE_NAME_LEN, sanitizeMachineName };

interface MachineFile {
  rows: Machine[];
  active: string;
}

const STORE: string = 'dsh_mobile_machines';
const KEY: string = 'rows';

let loaded: boolean = false;
let rows: Machine[] = [];
let activeId: string = '';
let ver: number = 0;

function activeSubnets(): LocalIpv4Subnet[] {
  return Net.localIpv4Subnets();
}

function tokenOfRow(row: Machine): string {
  const sec: string = Secret.loadFor(row.id);
  if (sec !== '') {
    return sec;
  }
  return row.token !== undefined ? row.token : '';
}

function allUrlsOf(wan: string, lan: string[]): string[] {
  const out: string[] = [];
  const w: string = trimMachineUrl(wan);
  if (w !== '') {
    out.push(w);
  }
  for (let i = 0; i < lan.length; i++) {
    const u: string = trimMachineUrl(lan[i]);
    if (u !== '' && out.indexOf(u) < 0) {
      out.push(u);
    }
  }
  return out;
}

function hasUrlOverlap(aWan: string, aLan: string[], bWan: string, bLan: string[]): boolean {
  const urlsA: string[] = allUrlsOf(aWan, aLan);
  const urlsB: string[] = allUrlsOf(bWan, bLan);
  for (let i = 0; i < urlsA.length; i++) {
    if (urlsB.indexOf(urlsA[i]) >= 0) {
      return true;
    }
  }
  return false;
}

function sameMachineRow(a: Machine, b: Machine): boolean {
  const hidA: string = a.hostId !== undefined ? a.hostId.trim() : '';
  const hidB: string = b.hostId !== undefined ? b.hostId.trim() : '';
  if (hidA !== '' && hidB !== '') {
    return hidA === hidB;
  }
  const tokA: string = tokenOfRow(a);
  const tokB: string = tokenOfRow(b);
  if (tokA !== '' && tokB !== '' && tokA === tokB) {
    return true;
  }
  if (hasUrlOverlap(a.wan, a.lan, b.wan, b.lan)) {
    return true;
  }
  return false;
}

/**
 * 扫描并合并历史分裂记录（同 hostId、同 Secret 令牌或重叠地址）。
 * 返回是否发生了合并。
 */
function dedupeRows(): boolean {
  if (rows.length <= 1) {
    return false;
  }
  const subnets: LocalIpv4Subnet[] = activeSubnets();
  // 优先保留当前激活项、带公网地址项以及最近使用项
  const sorted: Machine[] = rows.slice();
  sorted.sort((a: Machine, b: Machine) => {
    const aAct: number = a.id === activeId ? 1 : 0;
    const bAct: number = b.id === activeId ? 1 : 0;
    if (aAct !== bAct) {
      return bAct - aAct;
    }
    const aWan: number = rowWanPriorityWithSubnets(a, subnets);
    const bWan: number = rowWanPriorityWithSubnets(b, subnets);
    if (aWan !== bWan) {
      return bWan - aWan;
    }
    return b.at - a.at;
  });

  const kept: Machine[] = [];
  let changed: boolean = false;
  for (let i = 0; i < sorted.length; i++) {
    const cand: Machine = sorted[i];
    let hit: Machine | null = null;
    for (let j = 0; j < kept.length; j++) {
      if (sameMachineRow(kept[j], cand)) {
        hit = kept[j];
        break;
      }
    }
    if (hit === null) {
      kept.push(cand);
      continue;
    }
    changed = true;
    const keepTok: string = tokenOfRow(hit);
    const dupTok: string = tokenOfRow(cand);
    const bestTok: string = keepTok !== '' ? keepTok : dupTok;

    mergeMachineUrls(hit, cand.wan, cand.lan, subnets);
    if ((hit.hostId === undefined || hit.hostId === '') && cand.hostId !== undefined && cand.hostId !== '') {
      hit.hostId = cand.hostId;
    }
    if ((hit.e2eePub === undefined || hit.e2eePub === '') && cand.e2eePub !== undefined && cand.e2eePub !== '') {
      hit.e2eePub = cand.e2eePub;
    }
    if ((hit.hostName === undefined || hit.hostName === '') && cand.hostName !== undefined && cand.hostName !== '') {
      hit.hostName = cand.hostName;
    }
    if (cand.customName === true && hit.customName !== true && cand.name !== '') {
      if ((hit.hostName === undefined || hit.hostName === '') && hit.name !== '' && !looksDefaultMachineName(hit)) {
        hit.hostName = hit.name;
      }
      hit.name = cand.name;
      hit.customName = true;
    } else if (looksDefaultMachineName(hit) && cand.name !== '' && !looksDefaultMachineName(cand)) {
      hit.name = cand.name;
    }
    if (cand.at > hit.at) {
      hit.at = cand.at;
    }
    if (bestTok !== '') {
      hit.token = Secret.saveFor(hit.id, bestTok) ? '' : bestTok;
    }
    if (cand.id !== hit.id) {
      Secret.removeFor(cand.id);
    }
    if (activeId === cand.id) {
      activeId = hit.id;
    }
  }
  if (changed) {
    rows = kept;
    console.info('DSH_MACH deduped -> count=' + String(rows.length));
  }
  return changed;
}

function getPref(): preferences.Preferences | null {
  try {
    const host = AppCtx.ability();
    const opts: preferences.Options = { name: STORE };
    return preferences.getPreferencesSync(host, opts);
  } catch (e) {
    console.error('DSH_MACH prefs fail ' + JSON.stringify(e));
    return null;
  }
}

function load(): void {
  if (loaded) {
    return;
  }
  loaded = true;
  const p = getPref();
  if (p === null) {
    return;
  }
  try {
    const raw: string = p.getSync(KEY, '') as string;
    if (raw !== '') {
      const f: MachineFile = JSON.parse(raw) as MachineFile;
      rows = f.rows !== undefined && f.rows !== null ? f.rows : [];
      activeId = f.active !== undefined && f.active !== null ? f.active : '';
      let dirty: boolean = false;
      const subnets: LocalIpv4Subnet[] = rows.length > 0 ? activeSubnets() : [];
      for (let i = 0; i < rows.length; i++) {
        rows[i].wan = trimMachineUrl(rows[i].wan !== undefined ? rows[i].wan : '');
        rows[i].lan = normalizeMachineLanList(rows[i].lan);
        if (migrateLegacyLanInWan(rows[i], subnets)) {
          dirty = true;
        }
        // 旧版本把每台电脑的令牌明文写在这里：迁进 Asset Store，然后把明文清掉。
        if (rows[i].token !== undefined && rows[i].token !== '') {
          if (Secret.saveFor(rows[i].id, rows[i].token)) {
            rows[i].token = '';
            dirty = true;
          }
        }
      }
      if (dedupeRows()) {
        dirty = true;
      }
      if (dirty) {
        flush();
      } else {
        AppStorage.setOrCreate('activeMachineId', activeId);
        AppStorage.setOrCreate('machineName', nameOf(activeId));
      }
    }
  } catch (e) {
    console.error('DSH_MACH parse fail ' + JSON.stringify(e));
    rows = [];
    activeId = '';
  }
}

function flush(): void {
  const p = getPref();
  if (p === null) {
    return;
  }
  const f: MachineFile = { rows: rows, active: activeId };
  try {
    p.putSync(KEY, JSON.stringify(f));
    p.flushSync();
  } catch (e) {
    console.error('DSH_MACH write fail ' + JSON.stringify(e));
  }
  ver++;
  AppStorage.setOrCreate('machinesVer', ver);
  AppStorage.setOrCreate('activeMachineId', activeId);
  AppStorage.setOrCreate('machineName', nameOf(activeId));
}

function nameOf(id: string): string {
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].id === id) {
      return rows[i].name;
    }
  }
  return '';
}

export class Machines {
  /** 读取列表（按最后使用时间倒序）。 */
  static list(): Machine[] {
    load();
    const copy: Machine[] = rows.slice();
    copy.sort((a: Machine, b: Machine) => b.at - a.at);
    return copy;
  }

  static active(): Machine | null {
    load();
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === activeId) {
        return rows[i];
      }
    }
    return null;
  }

  static activeId(): string {
    load();
    return activeId;
  }

  static displayName(): string {
    const m = Machines.active();
    return m !== null ? m.name : '';
  }

  static getById(id: string): Machine | null {
    load();
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === id) {
        return rows[i];
      }
    }
    return null;
  }

  /** 返回这台电脑未自定义时的默认展示名（优先原始主机名，回退地址主机部分或 ID）。 */
  static defaultNameOf(m: Machine): string {
    return machineDefaultName(m);
  }

  /** 返回这台电脑的主连接地址（优先公网/隧道地址，回退首个局域网地址）。 */
  static primaryAddressOf(m: Machine): string {
    return machinePrimaryAddress(m);
  }

  /** 判断电脑是否具备独立公网通路（全仓 MachineList 与 SessionHeaderBar 单源共享）。 */
  static hasWanChannel(m: Machine): boolean {
    return hasMachineWanChannel(m, activeSubnets());
  }

  /** 判断电脑是否具备局域网通路（全仓 MachineList 与 SessionHeaderBar 单源共享）。 */
  static hasLanChannel(m: Machine): boolean {
    return hasMachineLanChannel(m, activeSubnets());
  }

  /** 是否同时拥有局域网与公网双通路。 */
  static isDualChannel(m: Machine): boolean {
    const subnets: LocalIpv4Subnet[] = activeSubnets();
    return hasMachineWanChannel(m, subnets) && hasMachineLanChannel(m, subnets);
  }

  /** 统一通路标签文案（局域网 + 公网 / 局域网 / 公网）。 */
  static channelLabel(m: Machine): string {
    return machineChannelLabel(m, activeSubnets());
  }

  /** 是否已钉扎端到端加密主机公钥。 */
  static hasE2ee(m: Machine): boolean {
    return machineHasE2ee(m);
  }

  /** 首页「切换电脑」弹出项副标题。 */
  static popupSub(m: Machine): string {
    return machinePopupSub(m, activeSubnets());
  }

  /** 电脑列表项底行说明（含自定义名称时的原始主机名对照）。 */
  static subInfoLine(m: Machine, timeAgoText: string): string {
    return machineSubInfoLine(m, timeAgoText);
  }

  /** 按优先级查找是否为同一台已配对电脑；hostId 不同视为另一台电脑绝不合并。 */
  private static findMatch(wan: string, token: string, lan: string[], hostId: string): Machine | null {
    const hid: string = hostId.trim();
    if (hid !== '') {
      for (let i = 0; i < rows.length; i++) {
        if (rows[i].hostId !== undefined && rows[i].hostId === hid) {
          return rows[i];
        }
      }
    }
    const hostMismatch = (r: Machine): boolean => {
      const rh: string = r.hostId !== undefined ? r.hostId.trim() : '';
      return hid !== '' && rh !== '' && rh !== hid;
    };
    if (token !== '') {
      for (let i = 0; i < rows.length; i++) {
        if (!hostMismatch(rows[i]) && tokenOfRow(rows[i]) === token) {
          return rows[i];
        }
      }
    }
    for (let i = 0; i < rows.length; i++) {
      if (!hostMismatch(rows[i]) && hasUrlOverlap(rows[i].wan, rows[i].lan, wan, lan)) {
        return rows[i];
      }
    }
    const h: string = hostOfMachineUrl(wan);
    if (h !== '') {
      for (let i = 0; i < rows.length; i++) {
        if (!hostMismatch(rows[i]) && rows[i].id === h) {
          return rows[i];
        }
      }
    }
    return null;
  }

  /**
   * 新增或合并更新一台电脑（F08 / L6）：
   * 按 hostId -> 同 Secret 令牌 -> 地址交集 -> hostOf(wan) 顺序自动去重合并，
   * 保留非局域网地址在 wan、所有局域网地址去重并入 lan[]，并保护用户自定义名称与原始主机名。
   */
  static upsertEx(
    wan: string,
    token: string,
    lan: string[],
    name: string = '',
    activate: boolean = true,
    hostId: string = '',
    e2eePub: string = '',
    isCustomName: boolean = false,
    rawHostName: string = ''
  ): Machine {
    load();
    const subnets: LocalIpv4Subnet[] = activeSubnets();
    const normWan: string = trimMachineUrl(wan);
    const normLan: string[] = normalizeMachineLanList(lan);
    const cleanHostId: string = hostId.trim();
    const cleanPub: string = e2eePub.trim();
    const cleanName: string = isCustomName ? sanitizeMachineName(name) : name.trim();
    const cleanRawHost: string = rawHostName.trim();
    const effectiveRawHost: string = cleanRawHost !== '' ? cleanRawHost : (!isCustomName ? cleanName : '');
    const now: number = Date.now();

    let found: Machine | null = Machines.findMatch(normWan, token, normLan, cleanHostId);
    if (found !== null) {
      mergeMachineUrls(found, normWan, normLan, subnets);
      if (token !== '') {
        found.token = Secret.saveFor(found.id, token) ? '' : token;
      }
      const oldHid: string = found.hostId !== undefined ? found.hostId.trim() : '';
      const oldPub: string = found.e2eePub !== undefined ? found.e2eePub.trim() : '';
      if (cleanHostId !== '') {
        found.hostId = cleanHostId;
      }
      if (cleanPub !== '') {
        if (oldPub !== '' && oldPub !== cleanPub && (oldHid === '' || cleanHostId === '' || oldHid === cleanHostId)) {
          LinkLog.record('E2EE', 'host pubkey mismatch ignored');
          AppStorage.setOrCreate('e2eeKeyMismatch', found.name !== '' ? found.name : found.id);
        } else {
          found.e2eePub = cleanPub;
        }
      }
      if (effectiveRawHost !== '') {
        found.hostName = effectiveRawHost;
      }
      if (isCustomName && cleanName !== '') {
        found.name = cleanName;
        found.customName = true;
      } else if (cleanName !== '' && found.customName !== true) {
        found.name = cleanName;
      } else if (found.name === '') {
        found.name = cleanName !== '' ? cleanName : found.id;
      }
      found.at = now;
    } else {
      const temp: Machine = {
        id: '',
        name: '',
        wan: '',
        lan: [],
        token: '',
        at: now
      };
      mergeMachineUrls(temp, normWan, normLan, subnets);
      const idBase: string = hostOfMachineUrl(temp.wan);
      const id: string = idBase !== '' ? idBase : (cleanHostId !== '' ? cleanHostId : temp.wan);
      const stored: string = token !== '' ? (Secret.saveFor(id, token) ? '' : token) : '';
      temp.id = id;
      temp.name = cleanName !== '' ? cleanName : id;
      temp.token = stored;
      if (isCustomName && cleanName !== '') {
        temp.customName = true;
      }
      if (effectiveRawHost !== '') {
        temp.hostName = effectiveRawHost;
      }
      if (cleanHostId !== '') {
        temp.hostId = cleanHostId;
      }
      if (cleanPub !== '') {
        temp.e2eePub = cleanPub;
      }
      rows.push(temp);
      found = temp;
    }

    if (activate) {
      activeId = found.id;
    }
    dedupeRows();
    flush();
    return found;
  }

  /** 新增或更新一台电脑（向后兼容旧签名，委托给 upsertEx）。 */
  static upsert(wan: string, token: string, lan: string[], name: string = '', activate: boolean = true): Machine {
    return Machines.upsertEx(wan, token, lan, name, activate, '', '');
  }

  /** 回写 /api/info 探测到的 hostId / e2eePub / 新局域网候选 / 公网隧道地址与原始主机名并触发同机去重与入口自愈。 */
  static updateMeta(
    id: string,
    hostId: string,
    e2eePub: string,
    lanAdd: string[] = [],
    publicUrl: string = '',
    allowReplaceWan: boolean = false,
    hostName: string = ''
  ): Machine | null {
    load();
    let target: Machine | null = null;
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === id) {
        target = rows[i];
        break;
      }
    }
    if (target === null) {
      return null;
    }
    const subnets: LocalIpv4Subnet[] = activeSubnets();
    let changed: boolean = false;
    const cleanHid: string = hostId.trim();
    const cleanPub: string = e2eePub.trim();
    const cleanPubUrl: string = trimMachineUrl(publicUrl);
    const oldHid: string = target.hostId !== undefined ? target.hostId.trim() : '';
    const oldPub: string = target.e2eePub !== undefined ? target.e2eePub.trim() : '';
    if (applyMachineHostNameMeta(target, hostName)) {
      changed = true;
    }
    if (cleanHid !== '' && target.hostId !== cleanHid) {
      target.hostId = cleanHid;
      changed = true;
    }
    if (cleanPub !== '') {
      if (oldPub !== '' && oldPub !== cleanPub && (oldHid === '' || cleanHid === '' || oldHid === cleanHid)) {
        LinkLog.record('E2EE', 'host pubkey mismatch ignored');
        AppStorage.setOrCreate('e2eeKeyMismatch', target.name !== '' ? target.name : target.id);
      } else if (target.e2eePub !== cleanPub) {
        target.e2eePub = cleanPub;
        changed = true;
      }
    }
    if (migrateLegacyLanInWan(target, subnets)) {
      changed = true;
    }
    if (cleanPubUrl !== '' && wanPriorityWithSubnets(cleanPubUrl, subnets) >= 2 && target.wan !== cleanPubUrl) {
      const curScore: number = rowWanPriorityWithSubnets(target, subnets);
      const nextScore: number = wanPriorityWithSubnets(cleanPubUrl, subnets);
      if (nextScore > curScore || (allowReplaceWan && nextScore >= curScore)) {
        target.wan = cleanPubUrl;
        changed = true;
      }
    }
    if (lanAdd.length > 0) {
      const beforeCount: number = target.lan.length;
      const beforeWan: string = target.wan;
      mergeMachineUrls(target, '', lanAdd, subnets);
      if (target.lan.length !== beforeCount || target.wan !== beforeWan) {
        changed = true;
      }
    }
    if (dedupeRows()) {
      changed = true;
    }
    if (changed) {
      flush();
    }
    return Machines.active() !== null && activeId === target.id ? Machines.active() : target;
  }

  static activate(id: string): Machine | null {
    load();
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === id) {
        rows[i].at = Date.now();
        activeId = id;
        flush();
        return rows[i];
      }
    }
    return null;
  }

  static rename(id: string, name: string): boolean {
    load();
    let hit: boolean = false;
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === id) {
        hit = applyMachineRename(rows[i], name);
        break;
      }
    }
    if (hit) {
      flush();
    }
    return hit;
  }

  /** 恢复为设备默认名称（优先电脑上报的主机名，回退地址主机部分），并清除自定义标记。 */
  static resetName(id: string): string {
    load();
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === id) {
        const fallback: string = applyMachineResetName(rows[i]);
        flush();
        return fallback;
      }
    }
    return '';
  }

  static remove(id: string): void {
    load();
    const keep: Machine[] = [];
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id !== id) {
        keep.push(rows[i]);
      }
    }
    rows = keep;
    Secret.removeFor(id);
    if (activeId === id) {
      activeId = rows.length > 0 ? rows[0].id : '';
    }
    flush();
  }
}
