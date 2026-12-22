import {
  LocalIpv4Subnet,
  isLanUrlWithSubnets,
  isRawHttpIpv4Url,
  isRawIpv6Url
} from './LanRules';

/**
 * 一台已经配对过的电脑。
 * 一个手机可以同时记着多台，切换时只换「当前这台」的地址与令牌，
 * 会话列表、聊天页都跟着换过去。
 */
export interface Machine {
  /** 稳定标识：优先用配对时电脑报的 host，没有就用公网地址 */
  id: string;
  /** 显示名，默认取 host（局域网 IP:端口或主机名） */
  name: string;
  /** 公网/隧道入口（仅当无公网地址时暂存局域网地址） */
  wan: string;
  /** 局域网候选地址（同一个 Wi-Fi 下优先走这个） */
  lan: string[];
  token: string;
  /** 最后一次使用时间，用来排序 */
  at: number;
  /** 宿主持久设备 ID（用于同机公网/局域网自动去重合并与 E2EE 会话绑定） */
  hostId?: string;
  /** 宿主 X25519 静态公钥（Base64URL，用于 Noise_IK 端到端加密） */
  e2eePub?: string;
  /** 用户是否手动重命名过（true 时合并刷新不覆盖自定义名称） */
  customName?: boolean;
  /** 电脑端原始上报的主机名（自定义名称后保留用于对照与一键恢复默认） */
  hostName?: string;
}

/** saveCfg 归一化后的公网与局域网入口结果。 */
export interface SaveCfgEndpoints {
  wan: string;
  lanOne: string;
}

/** 自定义设备名称最大字符数 */
export const MAX_MACHINE_NAME_LEN: number = 40;

/** 规范化用户输入的设备名称：折叠控制空白并限制长度。 */
export function sanitizeMachineName(raw: string): string {
  const collapsed: string = raw.replace(/[\r\n\t]+/g, ' ').trim();
  if (collapsed.length <= MAX_MACHINE_NAME_LEN) {
    return collapsed;
  }
  return collapsed.substring(0, MAX_MACHINE_NAME_LEN).trim();
}

export function trimMachineUrl(raw: string): string {
  const s: string = raw.trim();
  let end: number = s.length;
  while (end > 0 && s.charAt(end - 1) === '/') {
    end -= 1;
  }
  return s.substring(0, end);
}

export function hostOfMachineUrl(base: string): string {
  let s: string = trimMachineUrl(base);
  const i: number = s.indexOf('://');
  if (i >= 0) {
    s = s.substring(i + 3);
  }
  const j: number = s.indexOf('/');
  if (j >= 0) {
    s = s.substring(0, j);
  }
  return s;
}

export function normalizeMachineLanList(list: string[] | undefined): string[] {
  const out: string[] = [];
  if (list === undefined || list === null) {
    return out;
  }
  for (let i = 0; i < list.length; i++) {
    const u: string = trimMachineUrl(list[i]);
    if (u !== '' && out.indexOf(u) < 0) {
      out.push(u);
    }
  }
  return out;
}

/** 评估一个地址作为公网入口的优先级：0=局域网/空，1=裸 IPv6（家用路由器常默认拦截入站），2=公网 HTTP 域名/IPv4，3=公网 HTTPS 隧道。 */
export function wanPriorityWithSubnets(u: string, localSubnets: LocalIpv4Subnet[]): number {
  const clean: string = trimMachineUrl(u);
  if (clean === '' || isLanUrlWithSubnets(clean, localSubnets)) {
    return 0;
  }
  if (isRawIpv6Url(clean)) {
    return 1;
  }
  return clean.toLowerCase().startsWith('https://') ? 3 : 2;
}

function lanContainsUrl(lan: string[] | undefined, targetUrl: string): boolean {
  if (lan === undefined || targetUrl === '') {
    return false;
  }
  for (let i = 0; i < lan.length; i++) {
    if (trimMachineUrl(lan[i]) === targetUrl) {
      return true;
    }
  }
  return false;
}

/** 结合单机已确认的 lan[] 评估该条记录当前 wan 字段的公网优先级（已在 lan[] 中则恒为 0）。 */
export function rowWanPriorityWithSubnets(row: Machine, localSubnets: LocalIpv4Subnet[]): number {
  const clean: string = trimMachineUrl(row.wan);
  if (clean === '') {
    return 0;
  }
  if (lanContainsUrl(row.lan, clean)) {
    return 0;
  }
  return wanPriorityWithSubnets(clean, localSubnets);
}

/** 合并一台电脑的新旧公网与局域网候选地址（切蜂窝时不误清或误提拔已确认的局域网裸 HTTP IPv4）。 */
export function mergeMachineUrls(
  target: Machine,
  incomingWan: string,
  incomingLan: string[],
  localSubnets: LocalIpv4Subnet[]
): void {
  const curWan: string = trimMachineUrl(target.wan);
  const newWan: string = trimMachineUrl(incomingWan);
  const curLan: string[] = normalizeMachineLanList(target.lan);
  const newLan: string[] = normalizeMachineLanList(incomingLan);
  const curWanIsKnownLan: boolean = curWan !== '' && curLan.indexOf(curWan) >= 0;

  let bestWan: string = '';
  let bestScore: number = 0;
  const considerWan = (u: string, allowIpv6: boolean): void => {
    const clean: string = trimMachineUrl(u);
    const score: number = wanPriorityWithSubnets(clean, localSubnets);
    if (score === 0) {
      return;
    }
    if (score === 1 && !allowIpv6) {
      return;
    }
    if (score > bestScore) {
      bestWan = clean;
      bestScore = score;
    }
  };
  const considerLanAsLegacyWan = (u: string): void => {
    // 兼容旧网关（<= 3.3.0）将公网隧道 URL 尾附于 lan[] 的做法，但绝不把裸 HTTP IPv4 局域网候选误提拔为公网入口
    if (isRawHttpIpv4Url(u)) {
      return;
    }
    considerWan(u, false);
  };

  // 先看显式入参（新地址优先级同分时胜出，便于无缝切换新隧道），再看现有 wan
  considerWan(newWan, false);
  for (let i = 0; i < newLan.length; i++) {
    considerLanAsLegacyWan(newLan[i]);
  }
  if (!curWanIsKnownLan) {
    considerWan(curWan, false);
  }
  for (let i = 0; i < curLan.length; i++) {
    considerLanAsLegacyWan(curLan[i]);
  }
  // 仅当无任何 HTTPS / 公网域名 / IPv4 入口，且调用方显式把裸 IPv6 作为主入口传入时才保底
  if (bestWan === '') {
    considerWan(newWan, true);
    if (!curWanIsKnownLan) {
      considerWan(curWan, true);
    }
  }

  const lanMerged: string[] = [];
  const pushLan = (u: string, preserveRawHttpIpv4: boolean): void => {
    if (u === '' || lanMerged.indexOf(u) >= 0) {
      return;
    }
    if (isLanUrlWithSubnets(u, localSubnets) || (preserveRawHttpIpv4 && isRawHttpIpv4Url(u) && u !== bestWan)) {
      lanMerged.push(u);
    }
  };
  if (newWan !== '' && isLanUrlWithSubnets(newWan, localSubnets)) {
    pushLan(newWan, false);
  }
  for (let i = 0; i < newLan.length; i++) {
    pushLan(newLan[i], false);
  }
  if (curWan !== '' && (isLanUrlWithSubnets(curWan, localSubnets) || curWanIsKnownLan)) {
    pushLan(curWan, curWanIsKnownLan);
  }
  for (let i = 0; i < curLan.length; i++) {
    pushLan(curLan[i], true);
  }

  if (bestWan === '') {
    if (newWan !== '') {
      bestWan = newWan;
    } else if (curWan !== '') {
      bestWan = curWan;
    } else if (lanMerged.length > 0) {
      bestWan = lanMerged[0];
    }
  }

  target.wan = bestWan;
  target.lan = lanMerged;
}

/** 迁移修复：旧版将非标局域网段（172.168/16、100.64/10 或同子网）存入 wan 且清空 lan[]，原地补回 lan[]。 */
export function migrateLegacyLanInWan(row: Machine, localSubnets: LocalIpv4Subnet[]): boolean {
  const cleanWan: string = trimMachineUrl(row.wan);
  if (cleanWan === '') {
    return false;
  }
  if (isLanUrlWithSubnets(cleanWan, localSubnets) && !lanContainsUrl(row.lan, cleanWan)) {
    row.lan.unshift(cleanWan);
    return true;
  }
  return false;
}

/** 统一判断一台电脑是否拥有独立公网通路（全仓 MachineList 与 SessionHeaderBar 共享单源）。 */
export function hasMachineWanChannel(m: Machine, localSubnets: LocalIpv4Subnet[]): boolean {
  const w: string = m.wan !== undefined ? trimMachineUrl(m.wan) : '';
  if (w === '' || isLanUrlWithSubnets(w, localSubnets)) {
    return false;
  }
  if (lanContainsUrl(m.lan, w)) {
    return false;
  }
  return true;
}

/** 统一判断一台电脑是否拥有局域网通路（全仓 MachineList 与 SessionHeaderBar 共享单源）。 */
export function hasMachineLanChannel(m: Machine, localSubnets: LocalIpv4Subnet[]): boolean {
  if (m.lan !== undefined && m.lan.length > 0) {
    return true;
  }
  const w: string = m.wan !== undefined ? trimMachineUrl(m.wan) : '';
  return w !== '' && isLanUrlWithSubnets(w, localSubnets);
}

/** 统一生成单台电脑的通路展示标签（局域网 + 公网 / 局域网 / 公网）。 */
export function machineChannelLabel(m: Machine, localSubnets: LocalIpv4Subnet[]): string {
  const wan: boolean = hasMachineWanChannel(m, localSubnets);
  const lan: boolean = hasMachineLanChannel(m, localSubnets);
  if (wan && lan) {
    return '局域网 + 公网';
  }
  if (lan) {
    return '局域网';
  }
  if (wan) {
    return '公网';
  }
  return '';
}

export function machineHasE2ee(m: Machine): boolean {
  return m.e2eePub !== undefined && m.e2eePub.trim() !== '';
}

/** 首页「切换电脑」弹出项副标题（与 MachineList 通路判定完全一致）。 */
export function machinePopupSub(m: Machine, localSubnets: LocalIpv4Subnet[]): string {
  const label: string = machineChannelLabel(m, localSubnets);
  const channel: string = label !== '' ? label : '公网';
  const enc: string = machineHasE2ee(m) ? ' · 加密' : '';
  return channel + enc;
}

/** 返回这台电脑的主连接地址（优先公网/隧道地址，回退首个局域网地址）。 */
export function machinePrimaryAddress(m: Machine): string {
  if (m.wan !== undefined && m.wan.trim() !== '') {
    return m.wan.trim();
  }
  if (m.lan !== undefined && m.lan.length > 0) {
    return m.lan[0];
  }
  return '';
}

/** 返回这台电脑未自定义时的默认展示名（优先原始主机名，回退地址主机部分或 ID）。 */
export function machineDefaultName(m: Machine): string {
  const rawHost: string = m.hostName !== undefined ? m.hostName.trim() : '';
  if (rawHost !== '') {
    return rawHost;
  }
  const wanHost: string = hostOfMachineUrl(m.wan);
  if (wanHost !== '') {
    return wanHost;
  }
  if (m.lan !== undefined && m.lan.length > 0) {
    const lanHost: string = hostOfMachineUrl(m.lan[0]);
    if (lanHost !== '') {
      return lanHost;
    }
  }
  return m.id;
}

export function looksDefaultMachineName(row: Machine): boolean {
  if (row.customName === true) {
    return false;
  }
  const n: string = row.name !== undefined ? row.name.trim() : '';
  if (n === '' || n === row.id || n === hostOfMachineUrl(row.wan) || n === row.wan) {
    return true;
  }
  return false;
}

/** 电脑列表项底行说明：已自定义名称且原始主机名不同于展示名与地址时自动附带原始主机名。 */
export function machineSubInfoLine(m: Machine, timeAgoText: string): string {
  const addr: string = machinePrimaryAddress(m);
  const rawHost: string = m.hostName !== undefined ? m.hostName.trim() : '';
  const showHost: boolean = m.customName === true && rawHost !== '' && rawHost !== m.name &&
    addr.indexOf(rawHost) < 0;
  const prefix: string = showHost ? (rawHost + ' · ' + addr) : addr;
  return prefix !== '' ? (prefix + ' · ' + timeAgoText) : timeAgoText;
}

/** 对指定电脑记录应用用户自定义名称（首次重命名前自动保留原非默认主机名）。 */
export function applyMachineRename(row: Machine, nextName: string): boolean {
  const trimmed: string = sanitizeMachineName(nextName);
  if (trimmed === '') {
    return false;
  }
  if ((row.hostName === undefined || row.hostName === '') && row.customName !== true &&
    row.name !== '' && !looksDefaultMachineName(row)) {
    row.hostName = row.name;
  }
  row.name = trimmed;
  row.customName = true;
  return true;
}

/** 将指定电脑记录恢复为默认名称并清除自定义标记。 */
export function applyMachineResetName(row: Machine): string {
  const fallback: string = machineDefaultName(row);
  row.name = fallback;
  row.customName = false;
  return fallback;
}

/** 应用电脑端 /api/info 上报的主机名元数据：更新 hostName，绝不覆盖用户自定义名称。 */
export function applyMachineHostNameMeta(row: Machine, reportedHostName: string): boolean {
  const cleanHostName: string = reportedHostName.trim();
  if (cleanHostName === '') {
    return false;
  }
  let changed: boolean = false;
  if (row.hostName !== cleanHostName) {
    row.hostName = cleanHostName;
    changed = true;
  }
  if (row.customName !== true && looksDefaultMachineName(row) && row.name !== cleanHostName) {
    row.name = cleanHostName;
    changed = true;
  }
  return changed;
}

/**
 * 归一化保存配对/新增电脑时的 wan 与 lanOne：
 * 仅当明确更新「当前同一台活跃电脑」时才沿用旧 activeWanBase，
 * 严禁新增另一台局域网电脑时串用旧电脑的公网隧道地址导致多设备误合并覆盖。
 */
export function resolveSaveCfgEndpoints(
  incomingBase: string,
  incomingLan: string[],
  activeWanBase: string,
  sameActiveHost: boolean,
  defaultBase: string,
  localSubnets: LocalIpv4Subnet[]
): SaveCfgEndpoints {
  let lanOne: string = incomingLan.length > 0 ? incomingLan[0] : '';
  let wan: string = incomingBase;
  if (isLanUrlWithSubnets(incomingBase, localSubnets)) {
    lanOne = lanOne !== '' ? lanOne : incomingBase;
    const canKeepActiveWan: boolean = sameActiveHost && activeWanBase !== '' &&
      !isLanUrlWithSubnets(activeWanBase, localSubnets);
    wan = canKeepActiveWan ? activeWanBase : defaultBase;
  }
  if (wan === '' && lanOne !== '') {
    wan = lanOne;
  }
  return { wan: wan, lanOne: lanOne };
}
