/**
 * Agent Mobile 浏览器侧入口：注册设置面板「Agent Mobile」配对与权限控制页及桌面接管弹层。
 * @module agent-mobile-gateway/client
 */
import { MobileSection } from './MobileSection.tsx'
import { AskTakeoverOverlay } from './AskTakeoverOverlay.tsx'

export const inject = ['slots']

export function apply(ctx: any): void {
  ctx.slots.inject('settings.section', () => ctx.slots.register({
    name: 'settings.section',
    id: 'dsh-mobile',
    order: 36,
    label: () => 'Agent Mobile',
  }, MobileSection as never))

  ctx.slots.inject('shell.overlay', () => ctx.slots.register({
    name: 'shell.overlay',
    id: 'dsh-mobile-ask-takeover',
  }, AskTakeoverOverlay as never))
}
