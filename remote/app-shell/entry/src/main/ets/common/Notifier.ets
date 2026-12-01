import notificationManager from '@ohos.notificationManager';
import wantAgent from '@ohos.app.ability.wantAgent';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@ohos.base';
import { AppCtx } from './AppCtx';
import { LinkLog } from './LinkLog';

/**
 * 系统通知与桌面角标管理（F11 / F12）：
 * - ensure(ctx) 支持显式传入 UIAbilityContext 并允许未授权时重试，直到用户授权或明确拒绝；
 * - noteId(sessionId) 统一计算单会话稳定通知 ID；
 * - done(...) 发布通知时不再硬编码累加 badgeNumber: 1，改为发完后严格同步 Unread 未读数；
 * - cancelSession / cancelAll / syncBadge 确保已读会话自动撤回通知并同步桌面角标。
 */
export class Notifier {
  private static granted: boolean = false;
  private static explicitlyDenied: boolean = false;
  private static slotReady: boolean = false;

  /** 计算单个会话对应的稳定通知 ID。 */
  static noteId(sessionId: string): number {
    if (sessionId === '') {
      return 1000;
    }
    let h: number = 0;
    for (let i = 0; i < sessionId.length; i++) {
      h = (h * 31 + sessionId.charCodeAt(i)) % 100000;
    }
    return 1000 + h;
  }

  /** 申请通知授权并建立横幅提醒通道；未显式拒绝前允许重试。 */
  static async ensure(ctx?: common.UIAbilityContext): Promise<void> {
    if (Notifier.granted && Notifier.slotReady) {
      return;
    }
    try {
      const enabled: boolean = await notificationManager.isNotificationEnabled();
      if (enabled) {
        Notifier.granted = true;
        Notifier.explicitlyDenied = false;
      } else if (!Notifier.explicitlyDenied) {
        try {
          const targetCtx: common.UIAbilityContext | null = ctx !== undefined ? ctx : AppCtx.abilityOrNull();
          if (targetCtx !== null) {
            await notificationManager.requestEnableNotification(targetCtx);
          } else {
            await notificationManager.requestEnableNotification();
          }
          Notifier.granted = await notificationManager.isNotificationEnabled();
        } catch (reqErr) {
          const be: BusinessError = reqErr as BusinessError;
          // 1600004: 用户显式拒绝通知弹窗，停止反复弹窗打扰
          if (be.code === 1600004) {
            Notifier.explicitlyDenied = true;
          }
          console.info('DSH_NOTIFY requestEnable failed code=' + String(be.code) + ' :: ' + (be.message ?? ''));
        }
      }
    } catch (e) {
      console.info('DSH_NOTIFY enable check failed :: ' + (e as BusinessError).message);
    }
    if (!Notifier.slotReady) {
      try {
        await notificationManager.addSlot(notificationManager.SlotType.SOCIAL_COMMUNICATION);
        try {
          await notificationManager.addSlot(notificationManager.SlotType.SERVICE_INFORMATION);
        } catch (_e2) {}
        Notifier.slotReady = true;
      } catch (e) {
        console.info('DSH_NOTIFY slot failed :: ' + (e as BusinessError).message);
      }
    }
  }

  /** 读取社交通讯通知通道当前系统提醒级别（用于诊断顶部状态栏图标被系统降级/静音）。 */
  static async inspectSocialSlotLevel(): Promise<number> {
    try {
      const slot: notificationManager.NotificationSlot =
        await notificationManager.getSlot(notificationManager.SlotType.SOCIAL_COMMUNICATION);
      if (slot !== undefined && slot.level !== undefined) {
        return Number(slot.level);
      }
    } catch (_e) {
    }
    return -1;
  }

  /**
   * 发一条通知，点它回到应用；带上 sessionId 时直接打开那个会话。
   * 兼容新签名 done(title, body, sessionId) 与旧签名 done(title, body, numericId, sessionId)。
   */
  static async done(
    title: string,
    body: string,
    sessionIdOrId: string | number = '',
    legacySessionId: string = ''
  ): Promise<void> {
    let id: number = 1000;
    let sessionId: string = '';
    if (typeof sessionIdOrId === 'number') {
      id = sessionIdOrId;
      sessionId = legacySessionId;
    } else {
      sessionId = sessionIdOrId;
      id = Notifier.noteId(sessionId);
    }

    let agent: object | undefined = undefined;
    try {
      const bName: string = AppCtx.bundleName();
      const aName: string = AppCtx.abilityName();
      if (bName !== '') {
        const info: wantAgent.WantAgentInfo = {
          wants: [
            {
              bundleName: bName,
              abilityName: aName,
              parameters: { sessionId: sessionId }
            }
          ],
          actionType: wantAgent.OperationType.START_ABILITY,
          requestCode: id % 100000,
          actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
        };
        agent = await wantAgent.getWantAgent(info);
      }
    } catch (e) {
      console.info('DSH_NOTIFY wantAgent failed :: ' + (e as BusinessError).message);
    }

    // 不在 publish 中写死 badgeNumber: 1，避免桌面角标无上限累加；关闭 isAlertOnce 确保状态栏与横幅提醒
    const req: notificationManager.NotificationRequest = {
      id: id,
      notificationSlotType: notificationManager.SlotType.SOCIAL_COMMUNICATION,
      isAlertOnce: false,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: title,
          text: body
        }
      }
    };
    if (agent !== undefined) {
      req.wantAgent = agent;
    }
    try {
      await notificationManager.publish(req);
      LinkLog.record('NOTIFY', 'published id=' + String(id) + ' sid=' + (sessionId !== '' ? sessionId : '-'));
      console.info('DSH_NOTIFY published id=' + String(id) + ' sid=' + sessionId);
    } catch (e) {
      LinkLog.record('NOTIFY', 'publish_fail id=' + String(id) + ' err=' + ((e as BusinessError).message ?? 'unknown'));
      console.info('DSH_NOTIFY publish failed :: ' + (e as BusinessError).message);
    }
    const totalBadge: number | undefined = AppStorage.get<number>('unreadTotalCount');
    const badgeCount: number | undefined = totalBadge !== undefined ? totalBadge : AppStorage.get<number>('unreadCount');
    if (badgeCount !== undefined) {
      await Notifier.syncBadge(badgeCount);
    }
  }

  /** 撤回指定会话的已发通知（同时覆盖本地空标签通知与 Push Kit 带标签/映射 ID 通知）。 */
  static async cancelSession(
    sessionId: string,
    titleHint: string = '',
    remainingUnread: number = -1
  ): Promise<void> {
    if (sessionId === '') {
      return;
    }
    const targetId: number = Notifier.noteId(sessionId);
    const cleanTitle: string = titleHint.trim().slice(0, 32);
    let localCanceled: boolean = false;
    try {
      await notificationManager.cancel(targetId);
      localCanceled = true;
    } catch (_e) {
      // 通知可能由 Push Kit 携带非空 label 发布，或已被用户划掉，交由下方存量扫描精准处理
    }

    let active: Array<notificationManager.NotificationRequest> = [];
    let queryOk: boolean = false;
    try {
      active = await notificationManager.getActiveNotifications();
      queryOk = true;
    } catch (e) {
      console.info('DSH_NOTIFY getActive failed :: ' + ((e as BusinessError).message ?? ''));
    }

    let canceledActive: number = 0;
    let hasOtherKnown: boolean = false;
    for (let i = 0; i < active.length; i++) {
      const req: notificationManager.NotificationRequest = active[i];
      const rid: number = req.id !== undefined ? req.id : -1;
      const rlabel: string = req.label !== undefined ? req.label : '';
      const reqSid: string = await Notifier.extractSessionId(req, rid, rlabel);
      const idMatched: boolean = rid === targetId;
      const sidMatched: boolean = reqSid !== '' && reqSid === sessionId;
      const titleMatched: boolean = reqSid === '' && cleanTitle !== '' && Notifier.matchesTitle(req, cleanTitle);

      if (idMatched || sidMatched || titleMatched) {
        const ok: boolean = await Notifier.cancelOne(rid, rlabel);
        if (ok) {
          canceledActive++;
        }
      } else if (reqSid !== '') {
        hasOtherKnown = true;
      }
    }

    // 当所有会话均已读且未发现属于其他会话的存量通知时，兜底清扫 Push Kit 托管/隐私隐藏标题残留图标
    const leftoverCount: number = active.length - canceledActive;
    let sweptAll: boolean = false;
    if (remainingUnread === 0 && !hasOtherKnown) {
      const noOtherActive: boolean = queryOk && leftoverCount <= 0;
      const unmatchedOnly: boolean = !localCanceled && canceledActive === 0;
      if (noOtherActive || unmatchedOnly) {
        try {
          await notificationManager.cancelAll();
          sweptAll = true;
        } catch (e) {
          console.info('DSH_NOTIFY sweep cancelAll failed :: ' + ((e as BusinessError).message ?? ''));
        }
      }
    }

    if (remainingUnread >= 0) {
      // 必须在 cancel / cancelAll 完成后再串行写 setBadgeNumber，彻底清除 Push Kit 累加的桌面红点角标
      await Notifier.syncBadge(remainingUnread);
    }

    const summary: string = 'cancel sid=' + sessionId +
      ' tid=' + String(targetId) +
      ' local=' + (localCanceled ? '1' : '0') +
      ' active=' + String(active.length) +
      ' matched=' + String(canceledActive) +
      ' other=' + (hasOtherKnown ? '1' : '0') +
      ' rem=' + String(remainingUnread) +
      ' sweep=' + (sweptAll ? '1' : '0');
    console.info('DSH_NOTIFY ' + summary);
    if (localCanceled || canceledActive > 0 || sweptAll || active.length > 0) {
      LinkLog.record('NOTIFY', summary);
    }
  }

  /** 按实际 (id, label) 组合精准取消单条存量通知；带非空 label 时必须传双参重载。 */
  private static async cancelOne(id: number, label: string): Promise<boolean> {
    if (id < 0) {
      return false;
    }
    if (label !== '') {
      try {
        await notificationManager.cancel(id, label);
        return true;
      } catch (_e) {
        // 个别系统版本对特定标签回退尝试单参
      }
    }
    try {
      await notificationManager.cancel(id);
      return true;
    } catch (_e) {
      return false;
    }
  }

  /** 从存量通知的 wantParameters（API 24+）与 extraInfo 提取关联 sessionId。 */
  private static async extractSessionId(
    req: notificationManager.NotificationRequest,
    id: number,
    label: string
  ): Promise<string> {
    if (id >= 0) {
      try {
        const params: notificationManager.NotificationParameters = label !== ''
          ? await notificationManager.getNotificationParameters(id, label)
          : await notificationManager.getNotificationParameters(id);
        if (params !== undefined && params.wantParameters !== undefined) {
          const fromWant: string = Notifier.readSessionIdFromBag(params.wantParameters);
          if (fromWant !== '') {
            return fromWant;
          }
        }
      } catch (_e) {
        // 低版本或无 wantAgent 通知不支持该查询时静默忽略
      }
    }
    if (req.extraInfo !== undefined) {
      try {
        const bag: Record<string, Object> = req.extraInfo as Record<string, Object>;
        const fromExtra: string = Notifier.readSessionIdFromBag(bag);
        if (fromExtra !== '') {
          return fromExtra;
        }
      } catch (_e) {
      }
    }
    return '';
  }

  private static readSessionIdFromBag(bag: Record<string, Object>): string {
    const direct: Object | undefined = bag['sessionId'];
    if (direct !== undefined && direct !== null) {
      const s: string = String(direct).trim();
      if (s !== '') {
        return s;
      }
    }
    const nested: Object | undefined = bag['data'];
    if (typeof nested === 'string') {
      try {
        const parsed: Record<string, Object> = JSON.parse(nested) as Record<string, Object>;
        if (parsed !== null && parsed !== undefined && parsed['sessionId'] !== undefined) {
          const s: string = String(parsed['sessionId']).trim();
          if (s !== '') {
            return s;
          }
        }
      } catch (_e) {
      }
    } else if (nested !== undefined && nested !== null && typeof nested === 'object') {
      const inner: Record<string, Object> = nested as Record<string, Object>;
      if (inner['sessionId'] !== undefined && inner['sessionId'] !== null) {
        const s: string = String(inner['sessionId']).trim();
        if (s !== '') {
          return s;
        }
      }
    }
    return '';
  }

  private static matchesTitle(req: notificationManager.NotificationRequest, cleanTitle: string): boolean {
    if (cleanTitle === '' || req.content === undefined) {
      return false;
    }
    const needle: string = '「' + cleanTitle + '」';
    const normal = req.content.normal;
    if (normal !== undefined) {
      if ((normal.text !== undefined && normal.text.indexOf(needle) >= 0) ||
        (normal.title !== undefined && normal.title.indexOf(needle) >= 0)) {
        return true;
      }
    }
    const longText = req.content.longText;
    if (longText !== undefined) {
      if ((longText.text !== undefined && longText.text.indexOf(needle) >= 0) ||
        (longText.longText !== undefined && longText.longText.indexOf(needle) >= 0)) {
        return true;
      }
    }
    const multiLine = req.content.multiLine;
    if (multiLine !== undefined) {
      if (multiLine.text !== undefined && multiLine.text.indexOf(needle) >= 0) {
        return true;
      }
    }
    return false;
  }

  /** 撤回本应用全部通知并立即把系统桌面角标归零。 */
  static async cancelAll(): Promise<void> {
    try {
      await notificationManager.cancelAll();
    } catch (e) {
      console.info('DSH_NOTIFY cancelAll failed :: ' + (e as BusinessError).message);
    }
    await Notifier.syncBadge(0);
  }

  /** 前后台切换时校准系统桌面角标：若已无未读且通知栏已空，强制把桌面红点归零。 */
  static async reconcileBadge(unreadCount: number): Promise<void> {
    const safe: number = unreadCount > 0 ? Math.floor(unreadCount) : 0;
    if (safe === 0) {
      try {
        const active: Array<notificationManager.NotificationRequest> =
          await notificationManager.getActiveNotifications();
        if (active.length === 0) {
          await Notifier.syncBadge(0);
          return;
        }
      } catch (_e) {
      }
    }
    await Notifier.syncBadge(safe);
  }

  /** 将系统桌面应用角标严格同步为当前未读会话数。 */
  static async syncBadge(n: number): Promise<void> {
    const safe: number = n > 0 ? Math.floor(n) : 0;
    try {
      await notificationManager.setBadgeNumber(safe);
    } catch (e) {
      console.info('DSH_NOTIFY setBadgeNumber failed :: ' + (e as BusinessError).message);
    }
  }
}
