import { ApiTransport } from '../ApiTransport';
import {
  RdClipResp,
  RdFrameResp,
  RdInfoResp,
  RdInputBody,
  RdOkResp,
  RdWindowsResp
} from '../ApiTypes';

/**
 * 远程桌面（Stage 1 零依赖 E2EE 增强版）客户端接口：
 * - 多显示器信息查询、自适应 JPEG 帧（支持静帧哈希跳过）；
 * - 双通道解耦鼠标 / 组合键 / 文本与粘贴注入；
 * - 双向剪贴板同步与顶层可见窗口枚举切换。
 */
export class RdApi {
  static async info(t: ApiTransport): Promise<RdInfoResp> {
    return await t.call<RdInfoResp>('/api/rd/info', 'GET', undefined, undefined, undefined, 16000);
  }

  static async frame(
    t: ApiTransport,
    display: number,
    scale: number,
    q: number,
    hash: string = ''
  ): Promise<RdFrameResp> {
    let url: string = '/api/rd/frame?display=' + String(display) +
      '&scale=' + String(scale) + '&q=' + String(q);
    if (hash !== '') {
      url += '&hash=' + encodeURIComponent(hash);
    }
    return await t.call<RdFrameResp>(url, 'GET', undefined, undefined, undefined, 14000);
  }

  static async input(t: ApiTransport, body: RdInputBody): Promise<boolean> {
    const r: RdOkResp = await t.call<RdOkResp>('/api/rd/input', 'POST', JSON.stringify(body), undefined, undefined, 8000);
    return r.ok === true;
  }

  static async mouse(
    t: ApiTransport,
    display: number,
    mop: string,
    x: number,
    y: number,
    delta: number = 0
  ): Promise<boolean> {
    const body: RdInputBody = { display: display, mop: mop, x: x, y: y, delta: delta };
    return await RdApi.input(t, body);
  }

  static async keys(t: ApiTransport, keys: string[]): Promise<boolean> {
    const body: RdInputBody = { keys: keys };
    return await RdApi.input(t, body);
  }

  static async text(t: ApiTransport, text: string, paste: boolean = false): Promise<boolean> {
    const body: RdInputBody = { text: text, paste: paste };
    return await RdApi.input(t, body);
  }

  static async clipboardGet(t: ApiTransport): Promise<RdClipResp> {
    return await t.call<RdClipResp>('/api/rd/clipboard', 'GET', undefined, undefined, undefined, 8000);
  }

  static async clipboardSet(t: ApiTransport, text: string, paste: boolean = false): Promise<boolean> {
    const body: RdInputBody = { text: text, paste: paste };
    const r: RdOkResp = await t.call<RdOkResp>('/api/rd/clipboard', 'POST', JSON.stringify(body), undefined, undefined, 8000);
    return r.ok === true;
  }

  static async windows(t: ApiTransport): Promise<RdWindowsResp> {
    return await t.call<RdWindowsResp>('/api/rd/windows', 'GET', undefined, undefined, undefined, 8000);
  }

  static async focusWindow(t: ApiTransport, hwnd: string): Promise<boolean> {
    const payload: string = JSON.stringify({ hwnd: hwnd });
    const r: RdOkResp = await t.call<RdOkResp>('/api/rd/windows/focus', 'POST', payload, undefined, undefined, 8000);
    return r.ok === true;
  }

  static async stop(t: ApiTransport): Promise<void> {
    try {
      await t.call<RdOkResp>('/api/rd/stop', 'POST', '{}', undefined, undefined, 4000);
    } catch (_e) {
    }
  }
}
