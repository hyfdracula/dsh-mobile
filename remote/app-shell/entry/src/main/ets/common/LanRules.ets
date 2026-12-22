/**
 * 纯函数局域网/私网地址判定与 IPv4 子网匹配工具（零鸿蒙系统依赖，可直接单测）。
 *
 * 覆盖：
 * 1) IPv4 私有段与回环/链路本地/共享地址空间（10/8、127/8、169.254/16、192.168/16、
 *    172.16..31/12、100.64..127/10 CGNAT/Tailscale、0/8）以及国内路由器常见的 172.168/16 局域网段；
 * 2) 当前设备活跃 Wi-Fi/以太网接口的真实 IPv4 子网（覆盖任意企业/校园非 RFC1918 内网段）；
 * 3) localhost、单段主机名、.local/.lan、IPv4 映射 IPv6（::ffff:x.x.x.x）、
 *    以及 IPv6 回环/链路本地（fe80::/10）/唯一本地（fc00::/7）。
 */

export interface LocalIpv4Subnet {
  address: string;
  prefixLength: number;
}

/** 提取 URL 中的纯主机部分（去协议、用户信息、路径、端口、IPv6 方括号与 zone id，并转小写）。 */
export function extractUrlHost(u: string): string {
  const trimmed: string = u.trim();
  if (trimmed === '') {
    return '';
  }
  const noScheme: string = trimmed.replace(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//, '');
  const cutMatch: number = noScheme.search(/[/?#]/);
  let hostPort: string = cutMatch >= 0 ? noScheme.substring(0, cutMatch) : noScheme;
  const atIdx: number = hostPort.lastIndexOf('@');
  if (atIdx >= 0) {
    hostPort = hostPort.substring(atIdx + 1);
  }
  let host: string = '';
  if (hostPort.startsWith('[')) {
    const closeIdx: number = hostPort.indexOf(']');
    host = closeIdx > 1 ? hostPort.substring(1, closeIdx) : hostPort.substring(1);
  } else if (hostPort.indexOf(':') !== hostPort.lastIndexOf(':')) {
    host = hostPort;
  } else {
    const colonIdx: number = hostPort.indexOf(':');
    host = colonIdx >= 0 ? hostPort.substring(0, colonIdx) : hostPort;
  }
  const zoneIdx: number = host.indexOf('%');
  if (zoneIdx >= 0) {
    host = host.substring(0, zoneIdx);
  }
  return host.toLowerCase();
}

/** 严格解析 IPv4 点分十进制为无符号 32 位整数；非法返回 -1。 */
export function parseIpv4ToUint32(host: string): number {
  const clean: string = host.trim();
  if (!/^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(clean)) {
    return -1;
  }
  const parts: string[] = clean.split('.');
  if (parts.length !== 4) {
    return -1;
  }
  let acc: number = 0;
  for (let i = 0; i < 4; i++) {
    const n: number = Number.parseInt(parts[i], 10);
    if (!Number.isFinite(n) || n < 0 || n > 255) {
      return -1;
    }
    acc = ((acc << 8) | n) >>> 0;
  }
  return acc;
}

/** 判断 IPv4 地址是否落在指定本机接口子网内（仅接受合法整数前缀长度 8..32）。 */
export function ipv4InSubnet(ipHost: string, subnet: LocalIpv4Subnet): boolean {
  if (!Number.isInteger(subnet.prefixLength) || subnet.prefixLength < 8 || subnet.prefixLength > 32) {
    return false;
  }
  const ipInt: number = parseIpv4ToUint32(ipHost);
  if (ipInt < 0) {
    return false;
  }
  const subInt: number = parseIpv4ToUint32(subnet.address);
  if (subInt < 0) {
    return false;
  }
  const mask: number = (0xFFFFFFFF << (32 - subnet.prefixLength)) >>> 0;
  return ((ipInt & mask) >>> 0) === ((subInt & mask) >>> 0);
}

/** 判断 IPv4（前两段）是否属于静态局域网/私网/共享内网/常见非标路由局域网段。 */
export function isStaticLanIpv4Octets(a: number, b: number): boolean {
  if (a === 127 || a === 10 || a === 0) {
    return true;
  }
  if (a === 192 && b === 168) {
    return true;
  }
  if (a === 169 && b === 254) {
    return true;
  }
  if (a === 172 && ((b >= 16 && b <= 31) || b === 168)) {
    return true;
  }
  if (a === 100 && b >= 64 && b <= 127) {
    return true;
  }
  return false;
}

function isLanIpv4Host(host: string, ipInt: number, localSubnets: LocalIpv4Subnet[]): boolean {
  const a: number = (ipInt >>> 24) & 0xFF;
  const b: number = (ipInt >>> 16) & 0xFF;
  if (isStaticLanIpv4Octets(a, b)) {
    return true;
  }
  for (let i = 0; i < localSubnets.length; i++) {
    if (ipv4InSubnet(host, localSubnets[i])) {
      return true;
    }
  }
  return false;
}

/** 结合静态局域网规则与本机活跃 Wi-Fi/以太网子网列表判定地址是否属于局域网。 */
export function isLanUrlWithSubnets(u: string, localSubnets: LocalIpv4Subnet[]): boolean {
  const host: string = extractUrlHost(u);
  if (host === '') {
    return false;
  }
  if (host === 'localhost' || host === '0.0.0.0' || host === '::1' || host === '::' || host === '0:0:0:0:0:0:0:1') {
    return true;
  }
  if (host.indexOf(':') >= 0) {
    if (host.startsWith('::ffff:')) {
      const mapped: string = host.substring(7);
      const mappedInt: number = parseIpv4ToUint32(mapped);
      if (mappedInt >= 0) {
        return isLanIpv4Host(mapped, mappedInt, localSubnets);
      }
      return false;
    }
    if (/^fe[89ab]/i.test(host) || host.startsWith('fc') || host.startsWith('fd')) {
      return true;
    }
    return false;
  }
  const ipInt: number = parseIpv4ToUint32(host);
  if (ipInt >= 0) {
    return isLanIpv4Host(host, ipInt, localSubnets);
  }
  if (/^\d+\.\d+\.\d+\.\d+$/.test(host)) {
    return false;
  }
  if (host.endsWith('.local') || host.endsWith('.lan')) {
    return true;
  }
  return host.indexOf('.') < 0;
}

/** 仅按静态规则判断地址是否为局域网地址。 */
export function isStaticLanUrl(u: string): boolean {
  return isLanUrlWithSubnets(u, []);
}

/** 判断地址主机部分是否为裸 IPv4（含 ::ffff:x.x.x.x 映射字面量）。 */
export function isRawIpv4Url(u: string): boolean {
  const host: string = extractUrlHost(u);
  if (host === '') {
    return false;
  }
  if (host.startsWith('::ffff:')) {
    return parseIpv4ToUint32(host.substring(7)) >= 0;
  }
  return parseIpv4ToUint32(host) >= 0;
}

/** 判断地址是否为明文 HTTP 裸 IPv4 字面量（区别于 HTTPS 隧道或域名公网入口）。 */
export function isRawHttpIpv4Url(u: string): boolean {
  const trimmed: string = u.trim().toLowerCase();
  if (!trimmed.startsWith('http://')) {
    return false;
  }
  return isRawIpv4Url(trimmed);
}

/** 判断地址主机部分是否为裸 IPv6 字面量（如 http://[2409:...]:8901）。家用宽带路由器常默认拦截入站 IPv6，不可当作公网隧道入口。 */
export function isRawIpv6Url(u: string): boolean {
  const host: string = extractUrlHost(u);
  return host.indexOf(':') >= 0;
}
