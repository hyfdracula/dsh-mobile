/**
 * Api 的纯函数部分：HTTP 方法映射、错误文案、错误分类、幂等键、局域网判定、sleep。
 *
 * 从 Api.ets 拆出来：不依赖连接状态；Api 保留同名包装，调用方不用动。
 */
import http from '@ohos.net.http';
import { ErrBody } from './ApiTypes';
import {
  isLanUrlWithSubnets,
  isRawHttpIpv4Url as isRawHttpIpv4UrlPure,
  isRawIpv4Url as isRawIpv4UrlPure,
  isRawIpv6Url as isRawIpv6UrlPure,
  isStaticLanUrl
} from './LanRules';
import { Net } from './Net';

export function httpMethodOf(method: string): http.RequestMethod {
  if (method === 'POST') {
    return http.RequestMethod.POST;
  }
  if (method === 'PATCH') {
    return http.RequestMethod.PATCH;
  }
  if (method === 'PUT') {
    return http.RequestMethod.PUT;
  }
  if (method === 'DELETE') {
    return http.RequestMethod.DELETE;
  }
  return http.RequestMethod.GET;
}

export function friendlyError(code: number, text: string, path: string): string {
  const body: string = (text ?? '').trim();
  const lower: string = body.toLowerCase();
  const html: boolean = lower.startsWith('<!doctype html') || lower.startsWith('<html') || lower.includes('<html');
  console.info('DSH_API_ERR ' + path + ' code=' + String(code));
  if (code === 401) {
    return '这台电脑不认这个令牌了，去设置里重新配对';
  }
  if (body.startsWith('{')) {
    try {
      const obj: ErrBody = JSON.parse(body) as ErrBody;
      const msg: string = obj.error !== undefined ? obj.error : '';
      if (msg !== '') {
        return (code >= 500 ? '电脑端出错（HTTP ' + String(code) + '）：' : '请求被拒（HTTP ' + String(code) + '）：') + msg;
      }
    } catch (e) {
      // 不是合法 JSON，退回通用说法
    }
  }
  if (code >= 500) {
    if (html || code === 502 || code === 503 || code === 504 || code === 520 || code === 522 || code === 524 || code === 530) {
      return '连不上电脑（隧道 HTTP ' + String(code) + '），稍后自动重试';
    }
    return '电脑端出错（HTTP ' + String(code) + '）';
  }
  const tail: string = html ? '' : body.slice(0, 80);
  return '请求失败（HTTP ' + String(code) + '）' + (tail !== '' ? '：' + tail : '');
}

export function newIdemKey(): string {
  return Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 10);
}

export function classifyError(msg: string): string {
  if (msg.startsWith('还没连上')) {
    return 'nobase';
  }
  if (msg.startsWith('响应格式')) {
    return 'parse';
  }
  if (msg.indexOf('401') >= 0 || msg.indexOf('403') >= 0 ||
    msg.indexOf('不认这个令牌') >= 0 || msg.indexOf('拒绝了此设备') >= 0) {
    return 'auth';
  }
  if (msg.startsWith('请求') || msg.startsWith('这台电脑') || msg.startsWith('电脑端出错')) {
    return 'http';
  }
  return 'net';
}

/**
 * 判断地址是否为局域网/本机回环/私网地址：
 * 覆盖 IPv4 私有段与共享内网（10/127/169.254/192.168/172.16..31/100.64..127/0）、常见非标 172.168/16 路由局域网段、
 * 当前设备活跃 Wi-Fi/以太网真实子网（覆盖任意企业/校园内网）、localhost、单段主机名/.local/.lan、
 * 以及 IPv6 回环与链路/唯一本地地址（::1 / fe80::/10 / fc00::/7）。
 * 仅对非静态裸 IPv4 字面量查询活跃子网缓存，避免空串/域名/常规私网触发无谓的系统网络查询。
 */
export function isLanUrl(u: string): boolean {
  if (u.trim() === '') {
    return false;
  }
  if (isStaticLanUrl(u)) {
    return true;
  }
  if (!isRawIpv4UrlPure(u)) {
    return false;
  }
  return isLanUrlWithSubnets(u, Net.localIpv4Subnets());
}

/** 判断地址是否为明文 HTTP 裸 IPv4 字面量（如 http://172.168.1.70:8901）。 */
export function isRawHttpIpv4Url(u: string): boolean {
  return isRawHttpIpv4UrlPure(u);
}

/** 判断地址主机部分是否为裸 IPv6 字面量（如 http://[2409:...]:8901）。家用宽带路由器常默认拦截入站 IPv6，不可当作公网隧道入口。 */
export function isRawIpv6Url(u: string): boolean {
  return isRawIpv6UrlPure(u);
}

export function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}
