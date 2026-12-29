import { inputMethod } from '@kit.IMEKit';
import { HdsNavDestination, HdsNavigationTitleBarOptions } from '@kit.UIDesignKit';
import window from '@ohos.window';
import {
  AgentRef,
  Api,
  AskAnswer,
  AskState,
  BackendCapabilities,
  BackendInfo,
  CatalogGroup,
  CommandExecResp,
  ContextUsage,
  GoalView,
  Message,
  MessagesResult,
  PendingAsk,
  PermRow,
  PermsResp,
  PlanState,
  QueuedItem,
  SessionRow,
  SessionStats,
  SlashCommandRow,
  StreamUpdate,
  TaskStep,
  ToolStep,
  TurnErr,
  backendIdOfSession,
  backendLabelOf,
  defaultBackendCapabilities
} from '../common/Api';
import { AppCtx } from '../common/AppCtx';
import { ChatCache, ChatSnapshot } from '../common/Cache';
import { buildTransparentHdsTitle } from '../common/Chrome';
import { Drafts } from '../common/Drafts';
import { isFeedbackEnabled } from '../common/Feedback';
import { FilePart } from '../common/Files';
import { dayLabel, sameDay } from '../common/Format';
import { Haptics } from '../common/Haptics';
import { ImagePart, pickImages } from '../common/Images';
import { Machines } from '../common/Machines';
import { Marks } from '../common/Marks';
import { Mat } from '../common/Mat';
import { MdBlock, parseMd } from '../common/Md';
import { Motion, MOTION_VIVID } from '../common/Motion';
import { Net } from '../common/Net';
import { Outbox, StashItem } from '../common/Outbox';
import { SafeArea } from '../common/SafeArea';
import { Toast } from '../common/Toast';
import { Tokens } from '../common/Tokens';
import { ChatParam } from '../common/Types';
import { Unread } from '../common/Unread';
import { AttachMenu } from './AttachMenu';
import { ExtrasPanel } from './ExtrasPanel';
import { PendingBoard, PendRow } from './PendingBoard';
import { PendingImages } from './PendingImages';
import { TypingBubble } from './TypingBubble';
import { WebConsolePage } from './WebConsolePage';
import { AiFlowGlow, pickNextAiFlowVariant } from './chat/AiFlowGlow';
import { AskQuestionCard } from './chat/AskQuestionCard';
import { BigEditorOverlay } from './chat/BigEditorOverlay';
import { ChatBubbleItem } from './chat/ChatBubbleItem';
import {
  ChatEmptyWelcome,
  ComposerSendCluster,
  ContextPill,
  HeaderCirclePill,
  HeaderTitleCapsule,
  PlanModeBanner,
  ScrollBottomFab,
  SubagentStrip
} from './chat/ChatComposerWidgets';
import { ChatErrorCard, OutboxRescueCard } from './chat/ChatErrorCard';
import {
  archiveSessionNow,
  buildMsgForEachKey,
  buildPendRows,
  captureCameraParts,
  collectImageIds,
  dispatchOnlineSend,
  EMPTY_GOAL,
  EMPTY_STATS,
  exportSessionByFormat,
  fetchResolvedModelState,
  forkSessionNow,
  formatLinkBadge,
  hasDeliveredMessageInSnapshot,
  hasTrailingDesktopPlaceholder,
  mergeMessageList,
  modelLabelOf,
  pickLocalFileParts,
  reconcileOutboxItems,
  ReorderOutcome,
  reorderPendList,
  replayOutboxItems,
  ResolvedModelState,
  clampKeyboardByContainer,
  resolveKeyboardHeightVp,
  resolveLinkState,
  saveSessionMarkdown,
  stashOfflineSend,
  stripStaleDesktopPlaceholders,
  toggleSessionPinState,
  trimMessagesAfterSeq
} from './chat/ChatHelpers';
import { ChatSearchOverlay } from './chat/ChatSearchOverlay';
import { ChatStatsSheet } from './chat/ChatStatsSheet';
import { ChatMenuPopup, RenameSessionSheet } from './chat/ChatTopMenu';
import { FeedbackQuickSheet } from './chat/FeedbackQuickSheet';
import { GoalSheet } from './chat/GoalSheet';
import { MessageMapSheet } from './chat/MessageMapSheet';
import { MessageSelectSheet } from './chat/MessageSelectSheet';
import { ModelPickerSheet } from './chat/ModelPickerSheet';
import { PermPickerSheet } from './chat/PermPickerSheet';
import { TaskStepsCard } from './chat/TaskStepsCard';

@Component
export struct ChatPage {
  api: Api = new Api('', '');
  param: ChatParam = { id: '', title: '' };
  @Consume('stack') stack: NavPathStack;
  @StorageLink('themeBg') themeBg: string = Tokens.bg;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('topInset') topInset: number = 40;
  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;
  @StorageLink('flowGlowOn') flowGlowOn: boolean = true;
  @StorageLink('enterSend') enterSend: boolean = true;
  @StorageLink('compactHistory') @Watch('onCompactHistoryChange') compactHistory: boolean = false;
  @StorageLink('textScale') textScale: number = 1;
  @StorageLink('online') @Watch('onOnline') online: boolean = true;
  @StorageLink('bigImg') bigImg: string = '';
  @StorageLink('bigImgGeoId') bigImgGeoId: string = '';
  @StorageLink('appFg') @Watch('onAppFgChange') appFg: boolean = true;
  @StorageLink('linkMode') linkMode: string = 'lan';
  @StorageLink('linkEncrypted') linkEncrypted: boolean = false;
  @StorageLink('wideScreen') wideScreen: boolean = false;

  @State private kbH: number = 0;
  @State private kbVisualLift: number = 0;
  @State private kbSlot0: number = 0;
  @State private kbSlot1: number = 0;
  @State private kbSlot2: number = 0;
  @State private kbSlot3: number = 0;
  @State private kbSlotFab: number = 0;
  private tailMarkerY: number = 0;
  private kwWin: window.Window | null = null;
  private kwCb: ((h: number) => void) | null = null;
  private kwRep: number = 0;
  private kwAvoid: number = 0;
  private kwAvoidSeen: boolean = false;
  private kwAvoidCb: ((data: window.AvoidAreaOptions) => void) | null = null;
  private winH: number = 0;
  private pageH: number = 0;
  private pageGlobalY: number = 0;
  private kbToken: number = 0;
  private kbHeld: boolean = false;
  private kbLatestVp: number = -1;
  private dismissedTaskSig: string = '';

  @State private msgs: Message[] = [];
  @State private total: number = 0;
  @State private loading: boolean = true;
  @State private hasMore: boolean = false;
  @State private loadingMore: boolean = false;
  @State private cached: boolean = false;
  private initialMaxSeq: number = Number.MAX_SAFE_INTEGER;
  private seenSeqs: Set<number> = new Set<number>();
  private mdCache: Map<string, MdBlock[]> = new Map<string, MdBlock[]>();
  private scroller: Scroller = new Scroller();
  private draftAreaCtrl: TextAreaController = new TextAreaController();
  private draftScrolledOnRestore: boolean = false;
  private draftScrollTimer: number = -1;
  private lastVisibleSeq: number = 0;
  private initListIdx: number = 0;
  @State private listReady: boolean = false;
  private listReadyTimer: number = -1;
  private runningHoldTimer: number = -1;
  private localQueueThumbs: Map<string, string[]> = new Map<string, string[]>();
  @State private atBottom: boolean = true;
  @State private mapOn: boolean = false;
  @State private fullCached: boolean = false;
  @State private cachingAll: boolean = false;

  @State private draft: string = '';
  @State @Watch('onSendingChange') private sending: boolean = false;
  @State @Watch('onRunningChange') private running: boolean = false;
  private static lastFlowVariant: number = -1;
  @State private flowVariant: number = 0;
  private flowWasActive: boolean = false;
  @State private pendImgs: ImagePart[] = [];
  @State private pendFiles: FilePart[] = [];
  @State private queueItems: QueuedItem[] = [];
  @State private pendH: number = 0;
  @State private pendBusy: boolean = false;
  @State private rescue: StashItem[] = [];
  @State private rescueBusy: boolean = false;
  private retryText: string = '';
  private pendingKey: string = '';

  @State private ctx: ContextUsage | null = null;
  @State private stats: SessionStats | null = null;
  @State private statsOn: boolean = false;
  @State private statsRefreshing: boolean = false;
  @State private groups: CatalogGroup[] = [];
  @State private groupsLoaded: boolean = false;
  private loadingModels: boolean = false;
  @State private modelOn: boolean = false;
  @State private pickingModelId: string = '';
  @State private curModel: string = '';
  @State private curModelId: string = '';
  @State private curEffort: string = '';
  @State private teamOn: boolean = false;
  @State private teamBusy: boolean = false;
  private teamSeq: number = 0;
  @State private agents: AgentRef[] = [];

  @State private goalOn: boolean = false;
  @State private goal: GoalView | null = null;
  @State private goalBusy: boolean = false;

  @State private planActive: boolean = false;
  @State private planBusy: boolean = false;
  @State private hostCommands: SlashCommandRow[] = [];
  @State private slashOpened: boolean = false;
  @State private cmdBusyText: string = '';

  @State private permOn: boolean = false;
  @State private permLoading: boolean = false;
  @State private permUnavailable: boolean = false;
  @State private permPresets: PermRow[] = [];
  @State private permCurrent: string = '';
  @State private permSaving: string = '';

  @State private fbQuickOn: boolean = false;
  @State private fbQuickBusy: boolean = false;

  @State private titleNow: string = '';
  @State private pinned: boolean = false;
  @State private menuOn: boolean = false;
  @State private renaming: boolean = false;
  @State private searchOn: boolean = false;
  @State private bigEditOn: boolean = false;
  @State private composerExpanded: boolean = false;
  @State private expandDragY: number = 0;
  @State private expandIconTrigger: number = 0;
  @State private queueEditId: string = '';
  @State private editBuf: string = '';
  @State private attachOn: boolean = false;
  @State private inputH: number = 0;
  @State private composerH: number = 104;
  @State private bottomStackH: number = 0;
  @State private backendCaps: BackendCapabilities = defaultBackendCapabilities('dsh');
  @State private msgMenuOn: boolean = false;
  @State private menuMsg: Message | null = null;
  @State private asks: PendingAsk[] = [];
  @State private tasks: TaskStep[] = [];
  @State private extrasMode: string = '';
  @State private rdFullscreen: boolean = false;
  @State private rdFsExitTick: number = 0;
  @State private webConsoleOn: boolean = false;

  @State private err: string = '';
  @State private errCard: string = '';
  @State private errCardCode: string = '';

  private stopStream: (() => void) | null = null;
  private sseActive: boolean = false;
  private poller: number = 0;
  @State private dotOn: number = 0;
  @State private hdrEntered: boolean = true;
  private hdrTimer: number = -1;
  private dotTimer: number = 0;
  private alive: boolean = false;
  private gen: number = 0;
  private retried: number = 0;
  private retryTimer: number = 0;

  // ---------- 生命周期与未读消点（F12） ----------

  aboutToAppear(): void {
    this.alive = true;
    this.gen++;
    if (Motion.isFlagship(this.motionMode) && !Motion.isEnterSuppressed()) {
      this.hdrEntered = false;
      this.hdrTimer = setTimeout(() => {
        this.hdrTimer = -1;
        this.hdrEntered = true;
      }, 24);
    } else {
      this.hdrEntered = true;
    }
    this.initialMaxSeq = Number.MAX_SAFE_INTEGER;
    this.seenSeqs.clear();
    this.dismissedTaskSig = Drafts.getDismissedTaskSig(this.param.id);
    this.tasks = [];
    this.ctx = null;
    this.stats = null;
    this.pinKeyboard();
    this.titleNow = this.param.title;
    Marks.clear(this.param.id);
    Unread.markRead(this.param.id, undefined, this.titleNow);
    this.draft = Drafts.get(this.param.id);
    this.draftScrolledOnRestore = false;
    this.pendImgs = Drafts.getImages(this.param.id);
    this.pendFiles = Drafts.getFiles(this.param.id);
    this.atBottom = true;
    this.lastVisibleSeq = 0;
    // 首屏同步预水合本地缓存，配合 List(initialIndex) + 置底遮罩，首次与再次进入直接落底零顶闪
    const bootSnap: ChatSnapshot | null = ChatCache.read(this.param.id);
    if (bootSnap !== null && bootSnap.messages.length > 0) {
      const bootRunning: boolean = bootSnap.running && (Date.now() - bootSnap.at < 12000);
      const bootMsgs: Message[] = stripStaleDesktopPlaceholders(bootSnap.messages, bootRunning);
      this.msgs = bootMsgs;
      this.total = bootMsgs.length < bootSnap.messages.length ? bootMsgs.length : bootSnap.total;
      this.running = bootRunning;
      this.fullCached = bootSnap.fullCached === true;
      this.hasMore = bootMsgs.length < this.total;
      this.cached = true;
      this.loading = false;
      this.lastVisibleSeq = bootMsgs.length > 0 ? bootMsgs[bootMsgs.length - 1].seq : 0;
      this.initListIdx = this.computeBottomListIndex();
      this.listReady = false;
    } else {
      this.initListIdx = 0;
      this.listReady = false;
    }
    AppStorage.setOrCreate('openSession', this.param.id);
    AppStorage.setOrCreate('pendingOpenSession', '');
    this.curModelId = this.param.model ?? '';
    this.curModel = '';
    this.curEffort = this.param.effort ?? '';
    this.syncFromCachedSessions();
    this.backendCaps = defaultBackendCapabilities(this.sessionBackend());
    void this.load(true);
    void this.loadBackendCaps();
    void this.loadModels();
    void this.loadSessionMeta();
    void this.loadHostCommands();
    if (!this.isExternalBackend()) {
      void this.loadTeamMode();
      void this.loadPlanState();
      void this.loadGoalSilent();
    }
  }

  aboutToDisappear(): void {
    Drafts.set(this.param.id, this.draft);
    Drafts.setAttachments(this.param.id, this.pendImgs, this.pendFiles);
    Drafts.flush();
    this.unpinKeyboard();
    if (this.bigImg !== '') {
      this.bigImg = '';
      this.bigImgGeoId = '';
    }
    AppStorage.setOrCreate('openSession', '');
    this.alive = false;
    this.gen++;
    if (this.hdrTimer >= 0) {
      clearTimeout(this.hdrTimer);
      this.hdrTimer = -1;
    }
    if (this.listReadyTimer >= 0) {
      clearTimeout(this.listReadyTimer);
      this.listReadyTimer = -1;
    }
    if (this.draftScrollTimer >= 0) {
      clearTimeout(this.draftScrollTimer);
      this.draftScrollTimer = -1;
    }
    if (this.runningHoldTimer >= 0) {
      clearTimeout(this.runningHoldTimer);
      this.runningHoldTimer = -1;
    }
    if (this.retryTimer !== 0) {
      clearTimeout(this.retryTimer);
      this.retryTimer = 0;
    }
    this.closeStream();
    this.stopPolling();
    this.stopDotTimer();
  }

  private onAppFgChange(): void {
    if (!this.alive) return;
    if (this.appFg === true) {
      this.acquireKbPin();
      this.refreshWinHeight();
      Unread.markRead(this.param.id, undefined, this.titleNow);
      void this.refreshSoft();
      this.startRealtimeStream();
    } else {
      this.closeStream();
      this.stopPolling();
    }
  }

  private markReadIfForeground(): void {
    if (this.alive && this.appFg === true) {
      Unread.markRead(this.param.id, undefined, this.titleNow);
    }
  }

  private isComposerFlowActive(): boolean {
    return this.running && this.flowGlowOn;
  }

  /** 将长草稿输入框光标与视口滚动至最后一行，避免重进后只看见第一行。 */
  private scrollDraftToEnd(delayMs: number = 60): void {
    if (this.draft.length === 0) {
      return;
    }
    if (this.draftScrollTimer >= 0) {
      clearTimeout(this.draftScrollTimer);
      this.draftScrollTimer = -1;
    }
    const len: number = this.draft.length;
    this.draftScrollTimer = setTimeout(() => {
      this.draftScrollTimer = -1;
      if (!this.alive || this.draft.length === 0) {
        return;
      }
      try {
        this.draftAreaCtrl.caretPosition(len);
      } catch (_e) {}
    }, delayMs);
  }

  /** 将当前会话最新的运行态/已完成态即时同步回 SessionList 内存缓存，避免列表页标签滞后。 */
  private syncSessionStatusToListCache(runningNow: boolean, lastTurn?: string): void {
    const rows: SessionRow[] = this.api.cachedSessions();
    let changed: boolean = false;
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === this.param.id) {
        if (rows[i].running !== runningNow) {
          rows[i].running = runningNow;
          changed = true;
        }
        if (!runningNow && lastTurn !== undefined && lastTurn !== '' && rows[i].lastTurnStatus !== lastTurn) {
          rows[i].lastTurnStatus = lastTurn;
          changed = true;
        }
        break;
      }
    }
    if (!runningNow) {
      const k: string = lastTurn !== undefined ? lastTurn.trim() : '';
      const isIntr: boolean = k === 'interrupted' || k === 'aborted' || k === 'cancelled' || k === 'error';
      if (changed) {
        Marks.set(this.param.id, isIntr ? 'interrupted' : 'done');
      }
    }
    if (changed) {
      AppStorage.setOrCreate('listDirty', Date.now());
    }
  }

  /**
   * 稳态运行状态更新（防气泡底栏与正在思考占位条反复出现消失导致跳变）：
   * 若尾部消息尚未落定 turn 结束态且无报错，短暂 2.4s 缓冲防步骤间隙抖动；
   * 若已确认回合完成或出错，则立即落地。
   */
  private applyLiveRunning(nextRunning: boolean, tailMsg?: Message, hasErr: boolean = false, lastTurn?: string): void {
    if (nextRunning) {
      if (this.runningHoldTimer >= 0) {
        clearTimeout(this.runningHoldTimer);
        this.runningHoldTimer = -1;
      }
      if (!this.running) {
        this.running = true;
        this.syncSessionStatusToListCache(true);
      }
      return;
    }
    if (!this.running) {
      this.syncSessionStatusToListCache(false, lastTurn);
      return;
    }
    const confirmedDone: boolean = hasErr
      || (tailMsg !== undefined && tailMsg.turn !== undefined)
      || (lastTurn !== undefined && lastTurn !== '' && (tailMsg === undefined || tailMsg.text.trim() !== ''));
    if (confirmedDone) {
      if (this.runningHoldTimer >= 0) {
        clearTimeout(this.runningHoldTimer);
        this.runningHoldTimer = -1;
      }
      this.running = false;
      this.syncSessionStatusToListCache(false, lastTurn);
      return;
    }
    if (this.runningHoldTimer < 0) {
      this.runningHoldTimer = setTimeout(() => {
        this.runningHoldTimer = -1;
        if (this.alive && this.running) {
          this.running = false;
          this.syncSessionStatusToListCache(false, lastTurn);
        }
      }, 2400);
    }
  }

  /** 当尾部助手气泡已在 TrajectoryCard 里展示实时思考/工具进度且尚未出正文时，不重复叠放第二条 TypingBubble。 */
  private shouldShowTypingBubble(): boolean {
    if (!this.running) {
      return false;
    }
    if (this.msgs.length === 0) {
      return true;
    }
    const tail: Message = this.msgs[this.msgs.length - 1];
    if (tail.role !== 'assistant') {
      return true;
    }
    const hasTraj: boolean = (tail.thinking !== undefined && tail.thinking.trim() !== '') ||
      (tail.tools !== undefined && tail.tools.length > 0);
    if (hasTraj && tail.text.trim() === '') {
      return false;
    }
    return true;
  }

  /** 计算底部占位 ListItem 索引，供首次进页直接落底（零顶闪）。 */
  private computeBottomListIndex(): number {
    if (this.msgs.length === 0) {
      return 0;
    }
    let idx: number = 1;
    if (this.hasMore) {
      idx += 1;
    }
    idx += this.msgs.length;
    if (this.shouldShowTypingBubble()) {
      idx += 1;
    }
    if (this.errCard !== '') {
      idx += 1;
    }
    return idx;
  }

  /** 首帧贴底落位并在布局稳定后淡入展示，消除首次进页闪现顶部再跳底部的抖动。 */
  private revealAtBottomNow(): void {
    if (!this.alive) {
      return;
    }
    if (this.msgs.length === 0) {
      this.listReady = true;
      return;
    }
    const lastIdx: number = this.computeBottomListIndex();
    try {
      this.scroller.scrollToIndex(lastIdx, false, ScrollAlign.END);
      this.scroller.scrollEdge(Edge.Bottom);
    } catch (_e) {}
    if (this.listReadyTimer >= 0) {
      clearTimeout(this.listReadyTimer);
    }
    this.listReadyTimer = setTimeout(() => {
      this.listReadyTimer = -1;
      if (!this.alive) {
        return;
      }
      try {
        this.scroller.scrollToIndex(this.computeBottomListIndex(), false, ScrollAlign.END);
        this.scroller.scrollEdge(Edge.Bottom);
      } catch (_e) {}
      this.atBottom = true;
      this.listReady = true;
    }, 32);
  }

  /** 返回与会话列表同序（置顶优先，其后按 updatedAt 降序）的未归档可切换会话列表。 */
  private orderedSwitchSessions(): SessionRow[] {
    const raw: SessionRow[] = this.api.cachedSessions();
    const list: SessionRow[] = [];
    for (let i = 0; i < raw.length; i++) {
      if (raw[i].archived !== true) {
        list.push(raw[i]);
      }
    }
    list.sort((a: SessionRow, b: SessionRow): number => {
      const pa: number = a.pinned === true ? 1 : 0;
      const pb: number = b.pinned === true ? 1 : 0;
      if (pa !== pb) {
        return pb - pa;
      }
      const ta: number = a.updatedAt !== undefined ? a.updatedAt : 0;
      const tb: number = b.updatedAt !== undefined ? b.updatedAt : 0;
      return tb - ta;
    });
    return list;
  }

  private adjacentSession(dir: number): SessionRow | null {
    const list: SessionRow[] = this.orderedSwitchSessions();
    let idx: number = -1;
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === this.param.id) {
        idx = i;
        break;
      }
    }
    if (idx < 0) {
      return null;
    }
    const nextIdx: number = idx + dir;
    if (nextIdx < 0 || nextIdx >= list.length) {
      return null;
    }
    return list[nextIdx];
  }

  private adjacentSessionTitle(dir: number): string {
    const row: SessionRow | null = this.adjacentSession(dir);
    if (row === null) {
      return '';
    }
    return row.title !== '' ? row.title : '会话';
  }

  /** 顶部标题胶囊左右轻扫切换相邻会话（原地替换路由栈顶，不堆积历史页）。 */
  private switchToAdjacentSession(dir: number): void {
    const target: SessionRow | null = this.adjacentSession(dir);
    if (target === null) {
      return;
    }
    this.hideKb();
    Drafts.set(this.param.id, this.draft);
    Drafts.setAttachments(this.param.id, this.pendImgs, this.pendFiles);
    Drafts.flush();
    Unread.markRead(target.id, undefined, target.title);
    AppStorage.setOrCreate('themeSuppressUntil', Date.now() + 260);
    const nextParam: ChatParam = {
      id: target.id,
      title: target.title !== '' ? target.title : '会话',
      model: target.model !== undefined ? target.model.model : undefined,
      effort: target.model !== undefined ? target.model.reasoningEffort : undefined
    };
    this.stack.replacePathByName('chat', nextParam, false);
  }

  private syncFlowVariant(): void {
    const now: boolean = this.isComposerFlowActive();
    if (now && !this.flowWasActive) {
      const next: number = pickNextAiFlowVariant(ChatPage.lastFlowVariant);
      ChatPage.lastFlowVariant = next;
      this.flowVariant = next;
    }
    this.flowWasActive = now;
  }

  private onSendingChange(): void {
    this.syncFlowVariant();
  }

  private onRunningChange(): void {
    this.syncFlowVariant();
    if (this.running && this.alive) {
      if (this.dotTimer === 0) {
        this.dotTimer = setInterval(() => {
          this.dotOn = (this.dotOn + 1) % 3;
        }, 280);
      }
    } else {
      this.stopDotTimer();
    }
  }

  private liveActivityLabel(): string {
    if (this.msgs.length === 0) {
      return '正在思考…';
    }
    const tail: Message = this.msgs[this.msgs.length - 1];
    if (tail.role === 'user') {
      return '正在思考…';
    }
    const tools: ToolStep[] | undefined = tail.tools;
    if (tools !== undefined && tools.length > 0) {
      for (let i = tools.length - 1; i >= 0; i--) {
        if (tools[i].status === 'run') {
          const name: string = tools[i].name !== '' ? tools[i].name : '工具';
          const sum: string = tools[i].summary.trim();
          if (sum !== '' && sum !== name) {
            return '正在执行 ' + name + ' · ' + sum;
          }
          return '正在执行 ' + name + '…';
        }
      }
    }
    if (tail.text.trim() === '') {
      return '正在思考…';
    }
    return '正在回复…';
  }

  private showDayHeader(i: number, m: Message): boolean {
    if (i <= 0 || i >= this.msgs.length) {
      return i === 0;
    }
    const prev: Message | undefined = this.msgs[i - 1];
    if (prev === undefined) {
      return true;
    }
    return !sameDay(prev.time, m.time);
  }

  private isTailStreaming(m: Message): boolean {
    if (!this.running || this.msgs.length === 0) {
      return false;
    }
    const tail: Message | undefined = this.msgs[this.msgs.length - 1];
    return tail !== undefined && tail.seq === m.seq;
  }

  private tasksSignature(list: TaskStep[]): string {
    let out: string = '';
    for (let i = 0; i < list.length; i++) {
      const t: TaskStep = list[i];
      out += t.id + ':' + t.status + ':' + t.title + ':' + (t.detail ?? '') + '|';
    }
    return out;
  }

  private allTasksDone(list: TaskStep[]): boolean {
    if (list.length === 0) {
      return false;
    }
    let hasDone: boolean = false;
    for (let i = 0; i < list.length; i++) {
      const st: string = list[i].status;
      if (st === 'done') {
        hasDone = true;
      } else if (st !== 'skipped') {
        return false;
      }
    }
    return hasDone || list.length > 0;
  }

  private setTasksAnimated(next: TaskStep[]): void {
    try {
      this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
        this.tasks = next;
      });
    } catch (_e) {
      this.tasks = next;
    }
  }

  private setPlanAnimated(nextActive: boolean): void {
    if (this.planActive === nextActive) {
      return;
    }
    try {
      this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
        this.planActive = nextActive;
      });
    } catch (_e) {
      this.planActive = nextActive;
    }
  }

  /** 用户右滑清除任务步骤卡片：记住当前签名并持久化，直到出现新任务或进度变更才重新展示。 */
  private dismissTasksNow(): void {
    if (this.tasks.length === 0) {
      return;
    }
    const sig: string = this.tasksSignature(this.tasks);
    this.dismissedTaskSig = sig;
    Drafts.setDismissedTaskSig(this.param.id, sig);
    this.setTasksAnimated([]);
  }

  private applyTasks(next: TaskStep[] | undefined, _isInitial: boolean = false): void {
    if (next === undefined) {
      return;
    }
    if (next.length === 0) {
      if (this.tasks.length > 0) {
        this.setTasksAnimated([]);
      }
      return;
    }
    const sig: string = this.tasksSignature(next);
    if (sig === this.dismissedTaskSig) {
      if (this.tasks.length > 0) {
        this.tasks = [];
      }
      return;
    }
    // 任务内容或状态有更新时，清除旧的手动右滑记录，正常展示最新任务（已完成任务默认保留，由用户右滑手动清除）
    if (this.dismissedTaskSig !== '') {
      this.dismissedTaskSig = '';
      Drafts.setDismissedTaskSig(this.param.id, '');
    }
    if (this.tasksSignature(this.tasks) !== sig) {
      this.setTasksAnimated(next);
    }
  }

  private stopDotTimer(): void {
    if (this.dotTimer !== 0) {
      clearInterval(this.dotTimer);
      this.dotTimer = 0;
    }
  }

  private onCompactHistoryChange(): void {
    if (!this.alive) return;
    this.closeStream();
    this.stopPolling();
    void this.load(true);
  }

  // ---------- 键盘避让与气泡无限次物理耦合（U5 / M2） ----------

  private acquireKbPin(): void {
    if (this.kbToken === 0) {
      this.kbToken = SafeArea.nextKbToken();
    }
    this.kbHeld = true;
    try {
      SafeArea.holdKeyboardNone(this.kbToken, this.getUIContext());
    } catch (_e) {
      SafeArea.holdKeyboardNone(this.kbToken);
    }
  }

  private releaseKbPin(): void {
    if (this.kbHeld && this.kbToken !== 0) {
      this.kbHeld = false;
      try {
        SafeArea.releaseKeyboardNone(this.kbToken, this.getUIContext());
      } catch (_e) {
        SafeArea.releaseKeyboardNone(this.kbToken);
      }
    }
  }

  private clearKbState(): void {
    this.kbLatestVp = -1;
    this.kbH = 0;
    this.kbVisualLift = 0;
    this.kbSlot0 = 0;
    this.kbSlot1 = 0;
    this.kbSlot2 = 0;
    this.kbSlot3 = 0;
    this.kbSlotFab = 0;
  }

  private refreshWinHeight(): void {
    if (this.kwWin === null) {
      return;
    }
    try {
      const hVp: number = AppCtx.px2vp(this.kwWin.getWindowProperties().windowRect.height);
      if (hVp > 0) {
        this.winH = hVp;
      }
    } catch (_e) {}
  }

  private padForKb(kb: number): number {
    return kb > 0 ? (kb + 10) : Math.max(20, this.bottomInset + 6);
  }

  private kbDeltaOf(kb: number): number {
    return kb > 0 ? Math.max(0, this.padForKb(kb) - this.padForKb(0)) : 0;
  }

  /**
   * 计算指定键盘高度下聊天气泡列表应当跟随抬升的 GPU 物理位移（vp）：
   * - 键盘收起时恒归 0，无论连续开合多少次均零累积漂移、零锚点丢失；
   * - 长对话（可滚）与输入框 1:1 完全耦合；
   * - 短对话按末尾消息真实底边坐标精确抬升至输入框上方，避免把单条顶部消息顶出状态栏。
   */
  private computeTargetBubbleLift(nextKb: number): number {
    const kbDelta: number = this.kbDeltaOf(nextKb);
    if (kbDelta <= 0.5) {
      return 0;
    }
    if (this.msgs.length === 0 && !this.running) {
      return Math.round(kbDelta * 0.42);
    }
    let scrollY: number = 0;
    try {
      scrollY = this.scroller.currentOffset()?.yOffset ?? 0;
    } catch (_e) {
      scrollY = 0;
    }
    if (scrollY > 2) {
      return kbDelta;
    }
    const dockH: number = this.restingDockHeight();
    const effPageH: number = this.pageH > 200 ? this.pageH : (this.winH > 200 ? this.winH : 820);
    const raisedTop: number = effPageH - dockH - this.padForKb(nextKb) - 8;
    if (this.tailMarkerY <= 0) {
      return this.msgs.length >= 3 ? kbDelta : 0;
    }
    const overlap: number = this.tailMarkerY - raisedTop;
    if (overlap <= 0) {
      return 0;
    }
    return Math.min(kbDelta, overlap);
  }

  private pinKeyboard(): void {
    this.acquireKbPin();
    window.getLastWindow(AppCtx.ability()).then((w: window.Window) => {
      if (!this.alive) return;
      this.kwWin = w;
      this.refreshWinHeight();
      this.acquireKbPin();
      this.kwCb = (h: number) => {
        const vp: number = h > 0 ? AppCtx.px2vp(h) : 0;
        this.kwRep = vp;
        if (vp === 0) {
          this.kwAvoid = 0;
        }
        this.kbLatestVp = vp;
        this.refreshWinHeight();
        this.applyKb();
      };
      w.on('keyboardHeightChange', this.kwCb);
      this.kwAvoidCb = (data: window.AvoidAreaOptions) => {
        if (data.type !== window.AvoidAreaType.TYPE_KEYBOARD) return;
        const area: window.AvoidArea = data.area;
        const px: number = area === undefined || area.bottomRect === undefined ? 0 : area.bottomRect.height;
        const vp: number = px > 0 ? AppCtx.px2vp(px) : 0;
        this.kwAvoid = vp;
        this.kwAvoidSeen = true;
        if (vp === 0) {
          this.kwRep = 0;
        }
        this.kbLatestVp = vp;
        this.refreshWinHeight();
        this.applyKb();
      };
      w.on('avoidAreaChange', this.kwAvoidCb);
    }).catch(() => {});
  }

  private applyKb(): void {
    this.refreshWinHeight();
    const rawNext: number = resolveKeyboardHeightVp(
      this.kwRep, this.kwAvoid, this.kwAvoidSeen, this.winH, this.kbLatestVp
    );
    const next: number = clampKeyboardByContainer(rawNext, this.winH, this.pageH, this.pageGlobalY);
    const targetDelta: number = this.kbDeltaOf(next);
    const targetBubbleLift: number = this.computeTargetBubbleLift(next);

    if (Math.abs(next - this.kbH) <= 0.5 && Math.abs(targetBubbleLift - this.kbVisualLift) <= 0.5) {
      return;
    }

    const rising: boolean = next > this.kbH;
    // 按运动方向做依次排排队（one by one）错拍弹簧耦合：
    // 上推时上层先行避让、下层紧随推进；回落时下层先行归位、上层依次轻落，全程零重叠、任意帧可中断反向
    const dFab: number = rising ? 0 : 72;
    const dBubble: number = rising ? 10 : 58;
    const dSlot3: number = rising ? 18 : 48;
    const dSlot2: number = rising ? 34 : 32;
    const dSlot1: number = rising ? 48 : 16;
    const dSlot0: number = rising ? 60 : 0;

    try {
      const ui: UIContext = this.getUIContext();
      ui.animateTo(Motion.kbSlotAnim(dFab, this.motionMode), () => {
        this.kbSlotFab = targetDelta;
      });
      ui.animateTo(Motion.kbSlotAnim(dBubble, this.motionMode), () => {
        this.kbVisualLift = targetBubbleLift;
      });
      ui.animateTo(Motion.kbSlotAnim(dSlot3, this.motionMode), () => {
        this.kbSlot3 = targetDelta;
      });
      ui.animateTo(Motion.kbSlotAnim(dSlot2, this.motionMode), () => {
        this.kbSlot2 = targetDelta;
      });
      ui.animateTo(Motion.kbSlotAnim(dSlot1, this.motionMode), () => {
        this.kbSlot1 = targetDelta;
      });
      ui.animateTo(Motion.kbSlotAnim(dSlot0, this.motionMode), () => {
        this.kbH = next;
        this.kbSlot0 = targetDelta;
      });
    } catch (_e) {
      this.kbH = next;
      this.kbSlot0 = targetDelta;
      this.kbSlot1 = targetDelta;
      this.kbSlot2 = targetDelta;
      this.kbSlot3 = targetDelta;
      this.kbSlotFab = targetDelta;
      this.kbVisualLift = targetBubbleLift;
    }
  }

  private unpinKeyboard(): void {
    if (this.kwWin !== null && this.kwCb !== null) {
      try { this.kwWin.off('keyboardHeightChange', this.kwCb); } catch (e) {}
    }
    if (this.kwWin !== null && this.kwAvoidCb !== null) {
      try { this.kwWin.off('avoidAreaChange', this.kwAvoidCb); } catch (e) {}
    }
    this.kwWin = null;
    this.kwCb = null;
    this.kwAvoidCb = null;
    this.kwRep = 0;
    this.kwAvoid = 0;
    this.kwAvoidSeen = false;
    this.clearKbState();
    this.releaseKbPin();
  }

  private hideKb(): void {
    try { inputMethod.getController().stopInputSession(); } catch (err) {}
  }

  // ---------- SSE 实时流与自动回退轮询（G4 / R4） ----------

  private closeStream(): void {
    const fn: (() => void) | null = this.stopStream;
    this.stopStream = null;
    this.sseActive = false;
    if (fn !== null) fn();
  }

  private startRealtimeStream(): void {
    if (!this.alive) return;
    this.closeStream();
    this.stopPolling();
    if (this.api.onWan() && this.api.isEncrypted()) {
      this.sseActive = false;
      this.startFallbackPoll();
      return;
    }
    const g: number = this.gen;
    const lastSeq: number = this.msgs.length > 0 ? this.msgs[this.msgs.length - 1].seq : 0;
    const sinceSeq: number = this.running && lastSeq > 0 ? lastSeq - 1 : lastSeq;
    this.sseActive = true;
    this.stopStream = this.api.streamSession(
      this.param.id,
      sinceSeq,
      (u: StreamUpdate): void => {
        if (!this.alive || g !== this.gen) return;
        this.handleStreamUpdate(u);
      },
      (reason: string): void => {
        if (!this.alive || g !== this.gen) return;
        console.info('DSH_SSE fallback -> poll (' + reason + ')');
        this.sseActive = false;
        this.stopStream = null;
        this.startFallbackPoll();
      },
      this.compactHistory
    );
  }

  private handleStreamUpdate(u: StreamUpdate): void {
    if (!this.alive) return;
    const wasBottom: boolean = this.atBottom;
    if (u.context !== undefined && u.context !== null) this.ctx = u.context;
    if (u.stats !== undefined && u.stats !== null) this.stats = u.stats;
    if (u.plan !== undefined) this.setPlanAnimated(u.plan.active === true);
    if (u.queue !== undefined) this.applyQueue(u.queue);
    if (u.questions !== undefined) {
      this.asks = u.questions.active === undefined ? [] : u.questions.active;
    }
    this.applyTasks(u.tasks, false);
    const incomingRunning: boolean = u.running !== undefined ? (u.running === true) : this.running;
    const serverLastSeq: number = (u.lastSeq !== undefined && u.lastSeq >= 0) ? u.lastSeq : -1;
    if (u.messages !== undefined && u.messages.length > 0) {
      const mergedRaw: Message[] = mergeMessageList(this.msgs, u.messages, incomingRunning, serverLastSeq);
      const merged: Message[] = stripStaleDesktopPlaceholders(mergedRaw, incomingRunning);
      this.msgs = merged;
      this.total = u.total > 0 ? u.total : Math.max(this.total, merged.length);
      this.hasMore = this.msgs.length < this.total;
      if (u.running !== undefined) {
        const tailM: Message | undefined = merged.length > 0 ? merged[merged.length - 1] : undefined;
        this.applyLiveRunning(u.running === true, tailM, u.lastErr !== undefined && u.lastErr !== null, u.lastTurn);
      }
      const imgIds: string[] = collectImageIds(u.messages);
      if (imgIds.length > 0) {
        this.api.signAttachments(imgIds).then(() => {
          if (this.alive) this.msgs = this.msgs.slice();
        }).catch(() => {});
      }
      ChatCache.write(this.param.id, this.msgs, this.total, this.running, u.lastTurn ?? '', this.titleNow);
      const synRes: MessagesResult = {
        total: this.total,
        messages: this.msgs,
        running: this.running,
        lastTurn: u.lastTurn,
        lastErr: u.lastErr,
        queue: this.queueItems,
        questions: u.questions,
        plan: u.plan
      };
      this.rescue = reconcileOutboxItems(this.param.id, synRes);
      this.markReadIfForeground();
      if (wasBottom) {
        setTimeout(() => {
          if (this.alive) this.scroller.scrollEdge(Edge.Bottom);
        }, 40);
      }
    } else {
      const trimmedBase: Message[] = serverLastSeq >= 0
        ? trimMessagesAfterSeq(this.msgs, serverLastSeq)
        : this.msgs;
      const cleaned: Message[] = stripStaleDesktopPlaceholders(trimmedBase, incomingRunning);
      const tailTrimmed: boolean = cleaned.length !== this.msgs.length;
      if (tailTrimmed) {
        this.msgs = cleaned;
      }
      if (u.running !== undefined) {
        const tailM: Message | undefined = this.msgs.length > 0 ? this.msgs[this.msgs.length - 1] : undefined;
        this.applyLiveRunning(u.running === true, tailM, u.lastErr !== undefined && u.lastErr !== null, u.lastTurn);
      }
      if (u.total > 0 && u.total !== this.total) {
        this.total = u.total;
        this.hasMore = this.msgs.length < this.total;
      } else if (tailTrimmed) {
        this.total = u.total > 0 ? u.total : this.msgs.length;
        this.hasMore = this.msgs.length < this.total;
      }
      if (tailTrimmed) {
        ChatCache.write(this.param.id, this.msgs, this.total, this.running, u.lastTurn ?? '', this.titleNow);
      }
    }
    if (u.lastErr !== undefined) {
      this.takeLastErr(u.lastErr);
    } else if (this.running && this.errCard !== '') {
      this.dismissErrCard();
    }
    if (this.err !== '') this.err = '';
  }

  private startFallbackPoll(): void {
    this.stopPolling();
    this.schedulePoll(1200);
  }

  private schedulePoll(ms: number): void {
    if (!this.alive || this.sseActive) return;
    if (this.poller !== 0) clearTimeout(this.poller);
    this.poller = setTimeout(() => {
      this.poller = 0;
      void this.pollOnce();
    }, ms);
  }

  private stopPolling(): void {
    if (this.poller !== 0) {
      clearTimeout(this.poller);
      this.poller = 0;
    }
  }

  private async pollOnce(): Promise<void> {
    if (!this.alive || this.sseActive) return;
    if (this.sending || this.loading) {
      this.schedulePoll(1200);
      return;
    }
    const g: number = this.gen;
    const lastSeq: number = this.msgs.length > 0 ? this.msgs[this.msgs.length - 1].seq : 0;
    // 免费云通道下空闲态仅拉取新消息（since = lastSeq），避免每轮重复下载最后一条长回复白耗流量；运行中保持 lastSeq - 1 跟踪流式尾气泡
    const isFreeRelayNow: boolean = this.api.isFreeRelay();
    const sinceSeq: number = lastSeq > 0 ? ((isFreeRelayNow && !this.running) ? lastSeq : lastSeq - 1) : 0;
    const prevTailKey: string = this.msgs.length > 0 ? buildMsgForEachKey(this.msgs[this.msgs.length - 1]) : '';
    try {
      const r: MessagesResult = await this.api.messagesSince(this.param.id, sinceSeq, this.compactHistory);
      if (!this.alive || g !== this.gen || this.sseActive) return;
      this.takeLastErr(r.lastErr);
      this.applyQueue(r.queue === undefined ? [] : r.queue);
      const qs: AskState | undefined = r.questions;
      this.asks = qs === undefined || qs.active === undefined ? [] : qs.active;
      this.applyTasks(r.tasks, false);
      if (r.context !== undefined && r.context !== null) this.ctx = r.context;
      if (r.stats !== undefined && r.stats !== null) this.stats = r.stats;
      if (r.plan !== undefined) this.setPlanAnimated(r.plan.active === true);
      if (this.err !== '') this.err = '';
      const serverLastSeq: number = (r.lastSeq !== undefined && r.lastSeq >= 0) ? r.lastSeq : -1;
      const localTailSeq: number = this.msgs.length > 0 ? this.msgs[this.msgs.length - 1].seq : 0;
      const needsTailTrim: boolean = serverLastSeq >= 0 && localTailSeq > serverLastSeq;
      const hasGhostTail: boolean = r.running !== true && hasTrailingDesktopPlaceholder(this.msgs);
      if (r.total !== this.total || r.messages.length > 0 || needsTailTrim || hasGhostTail) {
        const mergedRaw: Message[] = mergeMessageList(this.msgs, r.messages, r.running === true, serverLastSeq);
        const merged: Message[] = stripStaleDesktopPlaceholders(mergedRaw, r.running === true);
        const nextTailKey: string = merged.length > 0 ? buildMsgForEachKey(merged[merged.length - 1]) : '';
        const changed: boolean = r.total !== this.total || merged.length !== this.msgs.length || nextTailKey !== prevTailKey;
        const tailM: Message | undefined = merged.length > 0 ? merged[merged.length - 1] : undefined;
        this.applyLiveRunning(r.running === true, tailM, r.lastErr !== undefined && r.lastErr !== null, r.lastTurn);
        if (changed) {
          await this.api.signAttachments(collectImageIds(r.messages));
          if (!this.alive || g !== this.gen) return;
          this.msgs = merged;
          this.total = r.total > 0 ? r.total : merged.length;
          this.hasMore = this.msgs.length < this.total;
          if (r.stats !== undefined && r.stats !== null) this.stats = r.stats;
          ChatCache.write(this.param.id, this.msgs, this.total, this.running, r.lastTurn ?? '', this.titleNow);
          this.rescue = reconcileOutboxItems(this.param.id, r);
          this.markReadIfForeground();
          if (this.atBottom) {
            setTimeout(() => {
              if (this.alive) this.scroller.scrollEdge(Edge.Bottom);
            }, 80);
          }
          // 若因服务端尾部回缩裁剪了本地超尾残留且本次增量为空，立即补拉一次尾部确保最新有效消息完整对齐
          if (needsTailTrim && r.messages.length === 0) {
            void this.load(false);
          }
        }
      } else {
        const tailM: Message | undefined = this.msgs.length > 0 ? this.msgs[this.msgs.length - 1] : undefined;
        this.applyLiveRunning(r.running === true, tailM, r.lastErr !== undefined && r.lastErr !== null, r.lastTurn);
      }
    } catch (e) {
    }
    const pollGapMs: number = this.api.isFreeRelay()
      ? (this.running ? 1600 : 8000)
      : (this.running ? 1000 : 3000);
    this.schedulePoll(pollGapMs);
  }

  // ---------- 消息加载与分页 ----------

  private async load(startStreamAfter: boolean = false): Promise<void> {
    const g: number = this.gen;
    if (this.msgs.length === 0) {
      const snap: ChatSnapshot | null = ChatCache.read(this.param.id);
      if (snap !== null) {
        // 缓存超过 12 秒不盲信旧 running=true，避免进入已结束会话时闪现「进行中」
        const snapRunning: boolean = snap.running && (Date.now() - snap.at < 12000);
        const snapMsgs: Message[] = stripStaleDesktopPlaceholders(snap.messages, snapRunning);
        this.msgs = snapMsgs;
        this.total = snapMsgs.length < snap.messages.length ? snapMsgs.length : snap.total;
        this.running = snapRunning;
        this.fullCached = snap.fullCached === true;
        this.hasMore = snapMsgs.length < this.total;
        this.cached = true;
        this.loading = false;
        if (!this.listReady) {
          this.revealAtBottomNow();
        } else if (this.atBottom) {
          setTimeout(() => {
            if (this.alive) this.scroller.scrollEdge(Edge.Bottom);
          }, 30);
        }
      }
    }
    const wasBottom: boolean = this.atBottom;
    const beforeTail: string = this.msgs.length === 0 ? '' :
      String(this.msgs[this.msgs.length - 1].seq) + ':' + String(this.msgs[this.msgs.length - 1].text.length);
    try {
      const pageLimit: number = this.api.isFreeRelay() ? 30 : 60;
      const r: MessagesResult = await this.api.messages(this.param.id, pageLimit, this.compactHistory);
      if (!this.alive || g !== this.gen) return;
      await this.api.signAttachments(collectImageIds(r.messages));
      if (!this.alive || g !== this.gen) return;
      if (startStreamAfter || this.initialMaxSeq === Number.MAX_SAFE_INTEGER) {
        this.initialMaxSeq = r.messages.length > 0 ? r.messages[r.messages.length - 1].seq : 0;
      }
      // 若本地已缓存了更多早期历史，保留已加载的早期消息并与最新返回按 seq 无缝合并，同时按服务端权威尾 seq 截断任何超尾残留占位气泡
      const serverLastSeq: number = (r.lastSeq !== undefined && r.lastSeq >= 0)
        ? r.lastSeq
        : (r.messages.length > 0 ? r.messages[r.messages.length - 1].seq : (r.total === 0 ? 0 : -1));
      const mergedRaw: Message[] = (this.msgs.length > r.messages.length && r.messages.length > 0 &&
        this.msgs[0].seq < r.messages[0].seq)
        ? mergeMessageList(this.msgs, r.messages, r.running === true, serverLastSeq)
        : (serverLastSeq >= 0 ? trimMessagesAfterSeq(r.messages, serverLastSeq) : r.messages);
      const nextMsgs: Message[] = stripStaleDesktopPlaceholders(mergedRaw, r.running === true);
      this.msgs = nextMsgs;
      this.total = r.total > nextMsgs.length ? r.total : nextMsgs.length;
      this.stats = r.stats ?? null;
      this.ctx = r.context === undefined ? null : r.context;
      const tailM: Message | undefined = nextMsgs.length > 0 ? nextMsgs[nextMsgs.length - 1] : undefined;
      if (startStreamAfter) {
        this.running = r.running === true;
        this.syncSessionStatusToListCache(this.running, r.lastTurn);
      } else {
        this.applyLiveRunning(r.running === true, tailM, r.lastErr !== undefined && r.lastErr !== null, r.lastTurn);
      }
      if (r.plan !== undefined) this.setPlanAnimated(r.plan.active === true);
      this.applyQueue(r.queue === undefined ? [] : r.queue);
      const qs: AskState | undefined = r.questions;
      this.asks = qs === undefined || qs.active === undefined ? [] : qs.active;
      this.applyTasks(r.tasks === undefined ? [] : r.tasks, startStreamAfter);
      this.hasMore = nextMsgs.length < this.total;
      this.fullCached = !this.hasMore && nextMsgs.length > 0;
      this.err = '';
      this.takeLastErr(r.lastErr);
      this.cached = false;
      ChatCache.write(this.param.id, nextMsgs, this.total, r.running === true, r.lastTurn ?? '', this.titleNow);
      this.rescue = reconcileOutboxItems(this.param.id, r);
      this.markReadIfForeground();
      const afterTail: string = nextMsgs.length === 0 ? '' :
        String(nextMsgs[nextMsgs.length - 1].seq) + ':' + String(nextMsgs[nextMsgs.length - 1].text.length);
      if (!this.listReady) {
        this.revealAtBottomNow();
      } else if (wasBottom && afterTail !== beforeTail) {
        setTimeout(() => {
          if (this.alive) this.scroller.scrollEdge(Edge.Bottom);
        }, 80);
      }
      if (startStreamAfter || (!this.sseActive && this.poller === 0)) {
        this.startRealtimeStream();
      }
    } catch (e) {
      const msg: string = (e as Error).message;
      if (!this.alive || g !== this.gen) return;
      if (msg.indexOf('session log not found') >= 0 && this.retried < 6) {
        this.retried++;
        this.err = '';
        this.retryTimer = setTimeout(() => {
          this.retryTimer = 0;
          if (this.alive) void this.load(startStreamAfter);
        }, 500);
        return;
      }
      if (this.cached) {
        this.err = '';
      } else {
        this.err = msg;
        this.showErrCard('', msg, Date.now());
      }
      if (!this.listReady) {
        this.listReady = true;
      }
      if (!this.sseActive && this.poller === 0) this.startFallbackPoll();
    } finally {
      this.loading = false;
      if (!this.listReady && this.msgs.length === 0) {
        this.listReady = true;
      }
    }
  }

  private async refreshSoft(): Promise<void> {
    const g: number = this.gen;
    Haptics.tap();
    this.statsRefreshing = true;
    try {
      const pageLimit: number = this.api.isFreeRelay() ? 30 : 60;
      const r: MessagesResult = await this.api.messages(this.param.id, pageLimit, this.compactHistory);
      if (!this.alive || g !== this.gen) return;
      if (this.msgs.length > 0 && r.messages.length > 0) {
        const localLast: number = this.msgs[this.msgs.length - 1].seq;
        const srvFirst: number = r.messages[0].seq;
        const srvLast: number = r.messages[r.messages.length - 1].seq;
        if (srvLast < localLast || srvFirst > localLast + 1) {
          await this.load(false);
          return;
        }
      }
      await this.api.signAttachments(collectImageIds(r.messages));
      if (!this.alive || g !== this.gen) return;
      const serverLastSeq: number = (r.lastSeq !== undefined && r.lastSeq >= 0)
        ? r.lastSeq
        : (r.messages.length > 0 ? r.messages[r.messages.length - 1].seq : (r.total === 0 ? 0 : -1));
      const outRaw: Message[] = mergeMessageList(this.msgs, r.messages, r.running === true, serverLastSeq);
      const out: Message[] = stripStaleDesktopPlaceholders(outRaw, r.running === true);
      this.msgs = out;
      this.total = r.total > out.length ? r.total : out.length;
      this.stats = r.stats ?? null;
      this.ctx = r.context === undefined ? null : r.context;
      const tailM: Message | undefined = out.length > 0 ? out[out.length - 1] : undefined;
      this.applyLiveRunning(r.running === true, tailM, r.lastErr !== undefined && r.lastErr !== null, r.lastTurn);
      if (r.plan !== undefined) this.setPlanAnimated(r.plan.active === true);
      this.applyQueue(r.queue === undefined ? [] : r.queue);
      const qs: AskState | undefined = r.questions;
      this.asks = qs === undefined || qs.active === undefined ? [] : qs.active;
      this.applyTasks(r.tasks === undefined ? [] : r.tasks, false);
      this.hasMore = out.length < this.total;
      this.fullCached = !this.hasMore && out.length > 0;
      this.err = '';
      this.takeLastErr(r.lastErr);
      this.cached = false;
      ChatCache.write(this.param.id, out, this.total, r.running === true, r.lastTurn ?? '', this.titleNow);
      this.rescue = reconcileOutboxItems(this.param.id, r);
      this.markReadIfForeground();
    } catch (e) {
      const msg: string = (e as Error).message;
      if (!this.alive || g !== this.gen) return;
      this.err = msg;
      this.showErrCard('', msg, Date.now());
    } finally {
      this.statsRefreshing = false;
    }
  }

  private async loadOlder(): Promise<void> {
    if (this.loadingMore || this.msgs.length === 0) return;
    this.loadingMore = true;
    const g: number = this.gen;
    try {
      const oldest: number = this.msgs[0].seq;
      const r: MessagesResult = await this.api.messagesBefore(this.param.id, oldest, 60, this.compactHistory);
      if (!this.alive || g !== this.gen) return;
      if (r.messages.length === 0) {
        this.hasMore = false;
      } else {
        await this.api.signAttachments(collectImageIds(r.messages));
        if (!this.alive || g !== this.gen) return;
        this.msgs = r.messages.concat(this.msgs);
        this.total = r.total > this.msgs.length ? r.total : this.msgs.length;
        this.hasMore = this.msgs.length < this.total;
        this.fullCached = !this.hasMore && this.msgs.length > 0;
        ChatCache.write(this.param.id, this.msgs, this.total, this.running, '', this.titleNow, this.fullCached);
      }
      this.err = '';
    } catch (e) {
      if (this.alive && g === this.gen) {
        this.err = (e as Error).message;
      }
    } finally {
      this.loadingMore = false;
    }
  }

  /** 单条会话全量历史离线下载与缓存（#17）：分页拉齐本会话全部消息并永久写入本地快照。 */
  private async downloadFullSessionCache(): Promise<void> {
    if (this.cachingAll) {
      return;
    }
    this.cachingAll = true;
    const g: number = this.gen;
    try {
      let acc: Message[] = this.msgs.slice();
      if (acc.length === 0) {
        this.cmdBusyText = '正在拉取最新消息…';
        const first: MessagesResult = await this.api.messages(this.param.id, 200, false);
        if (!this.alive || g !== this.gen) return;
        acc = first.messages.slice();
        this.total = first.total > acc.length ? first.total : acc.length;
      }
      let pages: number = 0;
      const maxPages: number = 40;
      while (acc.length > 0 && pages < maxPages) {
        const oldestSeq: number = acc[0].seq;
        if (oldestSeq <= 1) {
          break;
        }
        const totalHint: number = this.total > acc.length ? this.total : acc.length;
        this.cmdBusyText = '正在缓存历史消息（已拉取 ' + String(acc.length) + ' / ' + String(totalHint) + ' 条）…';
        const r: MessagesResult = await this.api.messagesBefore(this.param.id, oldestSeq, 200, false);
        if (!this.alive || g !== this.gen) return;
        if (r.messages.length === 0) {
          break;
        }
        if (r.total > this.total) {
          this.total = r.total;
        }
        const prevLen: number = acc.length;
        acc = mergeMessageList(r.messages, acc, false);
        if (acc.length === prevLen) {
          break;
        }
        pages++;
        if (r.messages.length < 200 && acc.length >= this.total) {
          break;
        }
      }
      if (!this.alive || g !== this.gen) return;
      await this.api.signAttachments(collectImageIds(acc));
      if (!this.alive || g !== this.gen) return;
      this.msgs = acc;
      this.total = acc.length;
      this.hasMore = false;
      this.fullCached = true;
      ChatCache.write(this.param.id, acc, acc.length, this.running, '', this.titleNow, true);
      Haptics.success();
      Toast.ok('已离线缓存全部 ' + String(acc.length) + ' 条消息');
    } catch (e) {
      if (this.alive && g === this.gen) {
        Toast.err('下载全部缓存失败：' + (e as Error).message);
      }
    } finally {
      this.cachingAll = false;
      if (this.cmdBusyText.indexOf('缓存') >= 0 || this.cmdBusyText.indexOf('拉取最新') >= 0) {
        this.cmdBusyText = '';
      }
    }
  }

  // ---------- 会话元数据、模型、协作、计划、目标与指令（F04 / F09） ----------

  private syncFromCachedSessions(): void {
    const rows: SessionRow[] = this.api.cachedSessions();
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === this.param.id) {
        this.pinned = rows[i].pinned === true;
        if (rows[i].title !== '' && this.titleNow === '') this.titleNow = rows[i].title;
        const pl: PlanState | undefined = rows[i].plan;
        if (pl !== undefined) this.planActive = pl.active === true;
        const a = rows[i].agents;
        if (a !== undefined && a.subagents.length > 0) this.agents = a.subagents;
        break;
      }
    }
  }

  private async loadSessionMeta(): Promise<void> {
    const g: number = this.gen;
    try {
      const rows: SessionRow[] = await this.api.sessions();
      if (!this.alive || g !== this.gen) return;
      for (let i = 0; i < rows.length; i++) {
        if (rows[i].id === this.param.id) {
          this.pinned = rows[i].pinned === true;
          const pl: PlanState | undefined = rows[i].plan;
          if (pl !== undefined) this.setPlanAnimated(pl.active === true);
          const a = rows[i].agents;
          if (a !== undefined && a.subagents.length > 0) this.agents = a.subagents;
          break;
        }
      }
    } catch (e) {
    }
  }

  private async loadPlanState(): Promise<void> {
    const g: number = this.gen;
    try {
      const st: PlanState = await this.api.plan(this.param.id);
      if (this.alive && g === this.gen) {
        this.setPlanAnimated(st.active === true);
      }
    } catch (e) {
    }
  }

  private async togglePlanMode(nextActive: boolean): Promise<void> {
    if (this.planBusy) return;
    this.planBusy = true;
    const g: number = this.gen;
    try {
      const st: PlanState = await this.api.setPlan(this.param.id, nextActive);
      if (!this.alive || g !== this.gen) return;
      this.setPlanAnimated(st.active === true);
      Toast.ok(this.planActive ? '已开启计划模式' : '已退出计划模式');
    } catch (e) {
      Toast.err('切换计划模式失败：' + (e as Error).message);
    } finally {
      this.planBusy = false;
    }
  }

  private async loadHostCommands(): Promise<void> {
    const g: number = this.gen;
    try {
      const list: SlashCommandRow[] = await this.api.commands(this.param.id);
      if (this.alive && g === this.gen) {
        this.hostCommands = list;
      }
    } catch (e) {
      // 旧宿主 404 时由内置指令列表兜底
    }
  }

  private async loadGoalSilent(): Promise<void> {
    const g: number = this.gen;
    try {
      const gv: GoalView | null = await this.api.goal(this.param.id);
      if (this.alive && g === this.gen) {
        this.goal = gv;
      }
    } catch (e) {
    }
  }

  private async loadModels(): Promise<void> {
    if (this.loadingModels) return;
    this.loadingModels = true;
    const g: number = this.gen;
    try {
      const mState: ResolvedModelState = await fetchResolvedModelState(this.api, this.param.id);
      if (!this.alive || g !== this.gen) return;
      this.groups = mState.groups;
      this.groupsLoaded = true;
      if (mState.modelId !== '') {
        this.curModelId = mState.modelId;
        this.curModel = mState.modelLabel;
        this.curEffort = mState.effort;
      }
    } catch (e) {
      if (this.alive && g === this.gen) {
        this.err = (e as Error).message;
        this.groupsLoaded = true;
      }
    } finally {
      this.loadingModels = false;
    }
  }

  private openModels(): void {
    this.modelOn = true;
    if (!this.isExternalBackend()) {
      void this.loadTeamMode();
    }
    if (!this.groupsLoaded || this.groups.length === 0) {
      this.groupsLoaded = false;
    }
    // 每次打开模型面板都静默同步一次服务端当前模型与推理强度，防止桌面切换或重入后高亮过期
    void this.loadModels();
  }

  private async pickModel(groupId: string, modelId: string, effort: string, effortOnly: boolean): Promise<void> {
    if (this.pickingModelId !== '') return;
    this.pickingModelId = effortOnly ? '__effort__' : modelId;
    try {
      await this.api.selectModel(this.param.id, groupId, modelId, effort);
      this.curModelId = modelId;
      this.curModel = modelLabelOf(this.groups, modelId);
      this.curEffort = effort;
      if (effortOnly) {
        Toast.ok('推理强度已更新');
      } else {
        Toast.ok('已切换模型');
        this.modelOn = false;
      }
    } catch (e) {
      Toast.err('切换失败：' + (e as Error).message);
    } finally {
      this.pickingModelId = '';
    }
  }

  private async loadTeamMode(): Promise<void> {
    const seq: number = this.teamSeq;
    const g: number = this.gen;
    try {
      const r = await this.api.team(this.param.id);
      if (this.alive && g === this.gen && seq === this.teamSeq) this.teamOn = r.enabled === true;
    } catch (e) {
    }
  }

  private async setTeamMode(v: boolean): Promise<void> {
    if (this.teamBusy) return;
    this.teamBusy = true;
    this.teamOn = v;
    Haptics.tap();
    this.teamSeq++;
    const seq: number = this.teamSeq;
    const g: number = this.gen;
    try {
      const on: boolean = await this.api.teamMode(this.param.id, v);
      if (!this.alive || g !== this.gen || seq !== this.teamSeq) return;
      this.teamOn = on;
      Toast.ok(on ? '智能体协作已开启' : '智能体协作已关闭');
    } catch (e) {
      if (!this.alive || g !== this.gen || seq !== this.teamSeq) return;
      try {
        const r = await this.api.team(this.param.id);
        if (this.alive && g === this.gen && seq === this.teamSeq) {
          this.teamOn = r.enabled === true;
          Toast.ok(this.teamOn ? '智能体协作已开启' : '智能体协作已关闭');
          return;
        }
      } catch (e2) {
      }
      Toast.err('切换结果未确认：' + (e as Error).message);
    } finally {
      this.teamBusy = false;
    }
  }

  private openGoal(): void {
    this.goalOn = true;
    this.api.goal(this.param.id).then((gv: GoalView | null) => {
      if (this.alive) this.goal = gv;
    }).catch((e: Error) => {
      if (this.alive) this.err = e.message;
    });
  }

  private async createGoal(objective: string, maxRounds: number): Promise<boolean> {
    const text: string = objective.trim();
    if (text === '' || this.goalBusy) return false;
    this.goalBusy = true;
    try {
      this.goal = await this.api.goalCreate(
        this.param.id,
        text,
        maxRounds > 0 ? maxRounds : undefined
      );
      Toast.ok('长期目标已创建');
      return true;
    } catch (e) {
      Toast.err('创建目标失败：' + (e as Error).message);
      return false;
    } finally {
      this.goalBusy = false;
    }
  }

  private async actGoal(action: string): Promise<void> {
    if (this.goalBusy) return;
    this.goalBusy = true;
    try {
      this.goal = await this.api.goalAction(this.param.id, action);
      if (action === 'clear') {
        Toast.ok('目标已清除');
      } else if (action === 'complete') {
        Toast.ok('目标已标记完成');
      } else {
        Toast.ok('目标已更新');
      }
    } catch (e) {
      Toast.err('操作失败：' + (e as Error).message);
    } finally {
      this.goalBusy = false;
    }
  }

  private async saveGoalEdit(objective: string): Promise<boolean> {
    const text: string = objective.trim();
    if (text === '' || this.goalBusy) return false;
    this.goalBusy = true;
    try {
      this.goal = await this.api.goalAction(this.param.id, 'edit', text);
      Toast.ok('目标已修改');
      return true;
    } catch (e) {
      Toast.err('修改失败：' + (e as Error).message);
      return false;
    } finally {
      this.goalBusy = false;
    }
  }

  private openPermPicker(): void {
    this.permOn = true;
    this.permLoading = true;
    this.permUnavailable = false;
    const g: number = this.gen;
    this.api.permissions(this.param.id).then((r: PermsResp) => {
      if (!this.alive || g !== this.gen) return;
      this.permPresets = r.presets ?? [];
      this.permCurrent = r.current !== '' ? r.current : r.defaultPreset;
      this.permUnavailable = r.unavailable === true;
    }).catch((e: Error) => {
      if (!this.alive || g !== this.gen) return;
      this.permUnavailable = true;
      Toast.err('读取权限失败：' + e.message);
    }).finally(() => {
      this.permLoading = false;
    });
  }

  private async pickPermission(val: string): Promise<void> {
    if (this.permSaving !== '') return;
    this.permSaving = val;
    try {
      const next: string = await this.api.setPermission(this.param.id, val);
      this.permCurrent = next;
      Toast.ok('权限档位已更新');
      this.permOn = false;
    } catch (e) {
      Toast.err('切换权限失败：' + (e as Error).message);
    } finally {
      this.permSaving = '';
    }
  }

  private async submitQuickFeedback(category: string, content: string): Promise<boolean> {
    if (this.fbQuickBusy) return false;
    this.fbQuickBusy = true;
    try {
      const line: string = '/feedback [' + category + '] ' + content;
      const resp: CommandExecResp = await this.api.execCommand(this.param.id, line);
      this.fbQuickOn = false;
      Toast.ok(resp.text !== '' ? resp.text : '反馈已记录到当前会话');
      await this.refreshSoft();
      return true;
    } catch (e) {
      Toast.err('提交反馈失败：' + (e as Error).message);
      return false;
    } finally {
      this.fbQuickBusy = false;
    }
  }

  private openExportFormatPicker(): void {
    Haptics.tap();
    if (this.isExternalBackend()) {
      void this.runExportFormat('markdown');
      return;
    }
    this.getUIContext().getPromptAction().showDialog({
      title: '下载会话日志',
      message: '选择导出格式并保存到手机本地：',
      buttons: [
        { text: '导出 .md', color: Tokens.accent },
        { text: '下载 .zip', color: Tokens.fg },
        { text: '取消', color: Tokens.dim }
      ]
    }).then((res) => {
      if (res.index === 0) {
        void this.runExportFormat('markdown');
      } else if (res.index === 1) {
        void this.runExportFormat('zip');
      }
    }).catch(() => {});
  }

  private async runExportFormat(format: string): Promise<void> {
    if (this.cmdBusyText !== '') return;
    this.cmdBusyText = format === 'zip' ? '正在打包完整会话…' : '正在导出 Markdown…';
    try {
      const ok: boolean = await exportSessionByFormat(
        this.api,
        AppCtx.ability(),
        this.param.id,
        this.titleNow,
        this.msgs,
        format
      );
      if (ok) {
        Toast.ok(format === 'zip' ? '已保存完整会话包 (.zip)' : '已导出 Markdown');
      }
    } catch (e) {
      Toast.err('导出失败：' + (e as Error).message);
    } finally {
      this.cmdBusyText = '';
    }
  }

  private async executeCompactCommand(): Promise<void> {
    if (this.cmdBusyText !== '') return;
    this.cmdBusyText = '正在压缩上下文…';
    try {
      const resp: CommandExecResp = await this.api.execCommand(this.param.id, '/compact');
      Toast.ok(resp.text !== '' ? resp.text : '上下文压缩完成');
      await this.refreshSoft();
    } catch (e) {
      Toast.err('压缩失败：' + (e as Error).message);
    } finally {
      this.cmdBusyText = '';
    }
  }

  private async runHostSlashCommand(cmd: SlashCommandRow): Promise<void> {
    if (this.cmdBusyText !== '') return;
    this.cmdBusyText = '正在执行 /' + cmd.name + '…';
    try {
      const resp: CommandExecResp = await this.api.execCommand(this.param.id, '/' + cmd.name);
      if (resp.kind === 'error' || resp.ok === false) {
        Toast.err(resp.text !== '' ? resp.text : ('执行 /' + cmd.name + ' 失败'));
      } else {
        Toast.ok(resp.text !== '' ? resp.text : ('已执行 /' + cmd.name));
      }
      await this.refreshSoft();
    } catch (e) {
      Toast.err('执行 /' + cmd.name + ' 失败：' + (e as Error).message);
    } finally {
      this.cmdBusyText = '';
    }
  }

  private clearSlashDraftIfNeeded(): void {
    if (this.draft.startsWith('/')) {
      this.draft = '';
      this.pendingKey = '';
      Drafts.set(this.param.id, '');
    }
    this.slashOpened = false;
  }

  private handleSlashCommand(cmd: SlashCommandRow): void {
    this.attachOn = false;
    this.clearSlashDraftIfNeeded();
    const n: string = cmd.name.trim().toLowerCase();
    if (n === 'compact') {
      void this.executeCompactCommand();
      return;
    }
    if (n === 'permission') {
      this.hideKb();
      this.openPermPicker();
      return;
    }
    if (n === 'model') {
      this.hideKb();
      this.openModels();
      return;
    }
    if (n === 'export') {
      this.hideKb();
      this.openExportFormatPicker();
      return;
    }
    if (n === 'restart' || n === 'restart-force') {
      const isForce: boolean = n === 'restart-force';
      AppCtx.confirm(
        isForce ? '立即强制重启电脑端网关？' : '空闲重启电脑端网关？',
        isForce
          ? '将立即中断正在执行的任务并重启电脑端服务，手机连接会短暂断开。'
          : '将在当前任务空闲后重启电脑端服务，重启期间连接会短暂断开。',
        isForce ? '强制重启' : '确认重启',
        () => {
          void this.runHostSlashCommand(cmd);
        },
        isForce
      );
      return;
    }
    void this.runHostSlashCommand(cmd);
  }

  private currentSlashFilter(): string {
    if (!this.attachOn || !this.draft.startsWith('/')) {
      return '';
    }
    const body: string = this.draft.slice(1);
    if (body.indexOf(' ') >= 0 || body.indexOf('\n') >= 0 || body.length > 24) {
      return '';
    }
    return body;
  }

  private openPresetsPage(): void {
    const p: ChatParam = { id: this.param.id, title: this.titleNow !== '' ? this.titleNow : this.param.title };
    this.stack.pushPathByName('presets', p);
  }

  // ---------- 提问回答、发送、队列、附件与重发 ----------

  private async submitAskAnswers(callId: string, answers: AskAnswer[]): Promise<void> {
    try {
      await this.api.answerQuestions(this.param.id, callId, answers);
      this.asks = this.asks.filter((x: PendingAsk) => x.callId !== callId);
      Toast.ok('已回答');
      if (!this.sseActive) this.schedulePoll(800);
    } catch (e) {
      this.err = (e as Error).message;
    }
  }

  private hasPend(): boolean {
    return this.pendImgs.length > 0 || this.pendFiles.length > 0;
  }

  private queueSignature(list: QueuedItem[]): string {
    let out: string = '';
    for (let i = 0; i < list.length; i++) {
      out += list[i].id + ':' + list[i].text + '|';
    }
    return out;
  }

  private applyQueue(list: QueuedItem[]): void {
    const changed: boolean = this.queueSignature(this.queueItems) !== this.queueSignature(list);
    if (!changed) {
      if (this.pendFiles.length + list.length === 0 && this.pendH !== 0) {
        this.pendH = 0;
      }
      return;
    }
    try {
      this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
        this.queueItems = list;
        if (this.pendFiles.length + list.length === 0) {
          this.pendH = 0;
        }
      });
    } catch (_e) {
      this.queueItems = list;
      if (this.pendFiles.length + list.length === 0) this.pendH = 0;
    }
  }

  private pendCardHeight(): number {
    const n: number = this.pendFiles.length + this.queueItems.length;
    return (n > 4 ? 4 : n) * 48 + 8;
  }

  private pendMove(from: number, to: number): void {
    const outcome: ReorderOutcome | null = reorderPendList(this.pendFiles, this.queueItems, from, to);
    if (outcome === null) return;
    this.pendFiles = outcome.files;
    Drafts.setFiles(this.param.id, outcome.files);
    Haptics.tap();
    if (!outcome.queueChanged) return;
    this.api.queueReorder(this.param.id, outcome.queueIds)
      .then(() => { Toast.ok('顺序已更新'); void this.refreshSoft(); })
      .catch((e: Error) => { Toast.err('排序失败：' + e.message); });
  }

  private queueById(id: string): QueuedItem | null {
    for (let i = 0; i < this.queueItems.length; i++) {
      if (this.queueItems[i].id === id) return this.queueItems[i];
    }
    return null;
  }

  private fireRow(r: PendRow): void {
    if (r.kind === 'queue') {
      const q: QueuedItem | null = this.queueById(r.id);
      if (q !== null) void this.doQueueFire(q);
      return;
    }
    void this.fireLocal(r.kind, r.idx);
  }

  private async fireLocal(kind: string, idx: number): Promise<void> {
    if (this.pendBusy) return;
    if (this.api.isFreeRelay()) {
      Haptics.warn();
      Toast.err('免费云通道仅支持纯文本，请移除图片/文件或切回局域网后发送');
      return;
    }
    const imgs: ImagePart[] = kind === 'img' && idx < this.pendImgs.length ? [this.pendImgs[idx]] : [];
    const files: FilePart[] = kind === 'file' && idx < this.pendFiles.length ? [this.pendFiles[idx]] : [];
    const text: string = this.draft.trim();
    this.pendBusy = true;
    try {
      Haptics.tap();
      await this.api.sendOutbox(this.param.id, text, imgs, files, 'steer');
      if (text !== '') {
        this.draft = '';
        Drafts.set(this.param.id, '');
      }
      if (kind === 'img' && idx < this.pendImgs.length) this.dropImg(idx);
      if (kind === 'file' && idx < this.pendFiles.length) this.dropFile(idx);
      Toast.ok('已经插队发出');
      await this.refreshSoft();
    } catch (e) {
      Toast.err('发不出去：' + (e as Error).message);
    } finally {
      this.pendBusy = false;
    }
  }

  private dropRow(r: PendRow): void {
    if (r.kind === 'queue') {
      const q: QueuedItem | null = this.queueById(r.id);
      if (q !== null) void this.doQueueDrop(q);
      return;
    }
    Haptics.tap();
    if (r.kind === 'img') {
      this.dropImg(r.idx);
    } else {
      this.dropFile(r.idx);
    }
  }

  private dropImg(i: number): void {
    if (i < 0 || i >= this.pendImgs.length) return;
    const next: ImagePart[] = this.pendImgs.filter((_: ImagePart, k: number) => k !== i);
    Drafts.setImages(this.param.id, next);
    try {
      this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
        this.pendImgs = next;
      });
    } catch (_e) {
      this.pendImgs = next;
    }
  }

  private dropFile(i: number): void {
    if (i < 0 || i >= this.pendFiles.length) return;
    const next: FilePart[] = this.pendFiles.filter((_: FilePart, k: number) => k !== i);
    Drafts.setFiles(this.param.id, next);
    try {
      this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
        this.pendFiles = next;
        if (next.length + this.queueItems.length === 0) this.pendH = 0;
      });
    } catch (_e) {
      this.pendFiles = next;
      if (next.length + this.queueItems.length === 0) this.pendH = 0;
    }
  }

  private async doQueueDrop(q: QueuedItem): Promise<void> {
    try {
      await this.api.queueDrop(this.param.id, q.id);
      this.applyQueue(this.queueItems.filter((x: QueuedItem) => x.id !== q.id));
      Haptics.tap();
    } catch (e) {
      this.err = '撤不回来：' + (e as Error).message;
    }
  }

  private doQueueEdit(q: QueuedItem): void {
    Haptics.tap();
    this.queueEditId = q.id;
    this.editBuf = q.text;
    this.bigEditOn = true;
  }

  private async saveQueueEdit(): Promise<void> {
    const id: string = this.queueEditId;
    if (id === '') return;
    const text: string = this.editBuf.trim();
    if (text === '') {
      Toast.ok('内容不能为空');
      return;
    }
    try {
      await this.api.queueEdit(this.param.id, id, text);
      const out: QueuedItem[] = [];
      for (let i = 0; i < this.queueItems.length; i++) {
        const x: QueuedItem = this.queueItems[i];
        if (x.id === id) {
          const updated: QueuedItem = { id: x.id, text: text, at: x.at, index: x.index, images: x.images };
          out.push(updated);
        } else {
          out.push(x);
        }
      }
      this.queueItems = out;
      this.queueEditId = '';
      this.editBuf = '';
      this.bigEditOn = false;
      Toast.ok('已更新');
    } catch (e) {
      Toast.err('更新失败：' + (e as Error).message);
    }
  }

  private async doQueueFire(q: QueuedItem): Promise<void> {
    try {
      Haptics.tap();
      await this.api.queueFire(this.param.id, q.id);
      this.applyQueue(this.queueItems.filter((x: QueuedItem) => x.id !== q.id));
      Toast.ok('已插队');
      if (!this.sseActive) this.schedulePoll(800);
    } catch (e) {
      this.err = '插队失败：' + (e as Error).message;
    }
  }

  private onOnline(): void {
    if (!this.alive || !this.online) return;
    void this.refreshSoft();
    this.startRealtimeStream();
    if (this.rescue.length === 0 || this.rescueBusy || this.running) return;
    Toast.info('网络已恢复，正在重发未发出的消息');
    void this.resendRescue();
  }

  private async resendRescue(): Promise<void> {
    if (this.rescueBusy || this.rescue.length === 0) return;
    Haptics.tap();
    this.rescueBusy = true;
    const items: StashItem[] = this.rescue;
    try {
      await replayOutboxItems(this.api, this.param.id, items, (left: StashItem[]): void => {
        this.rescue = left;
      });
      Toast.ok('已重发 ' + String(items.length) + ' 条');
      this.rescue = Outbox.mine(this.param.id);
      await this.refreshSoft();
    } catch (e) {
      this.err = (e as Error).message;
    } finally {
      this.rescueBusy = false;
    }
  }

  private dismissRescue(): void {
    Haptics.soft();
    Outbox.clear(this.param.id);
    this.rescue = [];
  }

  private async send(steerNow: boolean = false): Promise<void> {
    const text: string = this.draft.trim();
    if ((text === '' && !this.hasPend()) || this.sending) return;
    if (this.composerExpanded) {
      this.setComposerExpanded(false);
    }
    this.attachOn = false;
    this.slashOpened = false;
    const runningNow: boolean = this.running;
    const mode: string = steerNow ? 'steer' : 'queue';
    const idem: string = this.pendingKey !== '' ? this.pendingKey : Api.newIdemKey();
    this.pendingKey = idem;
    if (!Net.isOnline()) {
      if (!stashOfflineSend(this.param.id, text, this.pendImgs, this.pendFiles, idem)) return;
      this.rescue = Outbox.mine(this.param.id);
      this.draft = '';
      Drafts.set(this.param.id, '');
      Drafts.clearAttachments(this.param.id);
      this.pendImgs = [];
      this.pendFiles = [];
      this.pendH = 0;
      return;
    }
    if (this.api.isFreeRelay() && (this.pendImgs.length > 0 || this.pendFiles.length > 0)) {
      Haptics.warn();
      const tip: string = '当前使用免费云通道（仅支持纯文本），暂不支持发送图片或文件；请移除附件或切回同一 Wi-Fi / 自建外网后再发';
      this.err = tip;
      this.showErrCard('', tip, Date.now());
      Toast.err('免费云通道仅支持纯文本，不支持发送图片/文件');
      return;
    }
    Haptics.soft();
    this.sending = true;
    const imgs: ImagePart[] = this.pendImgs.slice();
    const files: FilePart[] = this.pendFiles.slice();
    const sentDraft: string = this.draft;
    const sendStartedAt: number = Date.now();
    const prevLastSeq: number = this.msgs.length > 0 ? this.msgs[this.msgs.length - 1].seq : 0;
    try {
      await dispatchOnlineSend(this.api, this.param.id, text, imgs, files, mode, idem, runningNow);
      if (runningNow && !steerNow) {
        if (imgs.length > 0) {
          const thumbs: string[] = [];
          for (let k = 0; k < imgs.length && thumbs.length < 4; k++) {
            thumbs.push('data:' + imgs[k].mediaType + ';base64,' + imgs[k].data);
          }
          this.localQueueThumbs.set('sig:' + text.trim() + '|' + String(imgs.length), thumbs);
        }
        Toast.ok(imgs.length > 0 ? ('已加入待发送队列（含 ' + String(imgs.length) + ' 张图）') : '已加入待发送队列');
      }
      // 仅在服务端明确受理成功后才清空草稿与附件，防止弱网/超时失败导致用户辛辛苦苦码好的文字丢失
      if (this.draft === sentDraft || this.draft.trim() === text) {
        this.draft = '';
        Drafts.set(this.param.id, '');
      }
      Drafts.clearAttachments(this.param.id);
      try {
        this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
          this.pendImgs = [];
          this.pendFiles = [];
          if (this.queueItems.length === 0) this.pendH = 0;
        });
      } catch (_e) {
        this.pendImgs = [];
        this.pendFiles = [];
        if (this.queueItems.length === 0) this.pendH = 0;
      }
      this.pendingKey = '';
      this.atBottom = true;
      await this.refreshSoft();
      setTimeout(() => {
        if (!this.alive) return;
        this.scroller.scrollEdge(Edge.Bottom);
        if (this.kbH > 0) {
          setTimeout(() => {
            if (!this.alive || this.kbH <= 0) return;
            const nextLift: number = this.computeTargetBubbleLift(this.kbH);
            try {
              this.getUIContext().animateTo(Motion.kbSlotAnim(12, this.motionMode), () => {
                this.kbVisualLift = nextLift;
              });
            } catch (_e) {
              this.kbVisualLift = nextLift;
            }
          }, 50);
        }
      }, 48);
    } catch (e) {
      const errMsg: string = (e as Error).message ?? '';
      // 回包丢包/超时二次对账：若服务端消息流或队列已真实收到本条消息，则静默按发送成功落盘，杜绝“已发出却误报失败”
      const isHardReject: boolean = errMsg.indexOf('HTTP 400') >= 0 || errMsg.indexOf('HTTP 401') >= 0 ||
        errMsg.indexOf('HTTP 403') >= 0 || errMsg.indexOf('HTTP 413') >= 0 || errMsg.indexOf('HTTP 429') >= 0 ||
        errMsg.startsWith('请求受限') || errMsg.startsWith('这台电脑拒绝') || errMsg.startsWith('还没连上');
      let confirmedDelivered: boolean = false;
      if (!isHardReject && Net.isOnline() && this.alive) {
        try {
          await new Promise<void>((resolve: () => void) => {
            setTimeout(resolve, 550);
          });
          if (this.alive) {
            const check: MessagesResult = await this.api.messages(this.param.id, 12, this.compactHistory);
            if (hasDeliveredMessageInSnapshot(check, text, imgs.length, prevLastSeq, sendStartedAt)) {
              confirmedDelivered = true;
            }
          }
        } catch (_verifyErr) {
        }
      }
      if (confirmedDelivered) {
        if (this.draft === sentDraft || this.draft.trim() === text) {
          this.draft = '';
          Drafts.set(this.param.id, '');
        }
        Drafts.clearAttachments(this.param.id);
        try {
          this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
            this.pendImgs = [];
            this.pendFiles = [];
            if (this.queueItems.length === 0) this.pendH = 0;
          });
        } catch (_e2) {
          this.pendImgs = [];
          this.pendFiles = [];
          if (this.queueItems.length === 0) this.pendH = 0;
        }
        this.pendingKey = '';
        this.atBottom = true;
        Toast.ok('已发送');
        await this.refreshSoft();
        setTimeout(() => {
          if (this.alive) this.scroller.scrollEdge(Edge.Bottom);
        }, 48);
        return;
      }
      this.err = errMsg;
      this.retryText = text;
      // 发送失败时严格保留输入框文字、待发图片/文件与幂等键，同时刷新本地草稿持久化，零丢失可直接点重发
      if (this.draft.trim() === '' && text !== '') {
        this.draft = sentDraft !== '' ? sentDraft : text;
      }
      Drafts.set(this.param.id, this.draft);
      if (this.pendImgs.length === 0 && imgs.length > 0) {
        this.pendImgs = imgs;
      }
      if (this.pendFiles.length === 0 && files.length > 0) {
        this.pendFiles = files;
      }
      Drafts.setAttachments(this.param.id, this.pendImgs, this.pendFiles);
      this.showErrCard('', this.err, Date.now());
      Toast.err('发送失败，文字与附件已保留，可直接重试');
    } finally {
      this.sending = false;
    }
  }

  private async doStop(): Promise<void> {
    try {
      const ok: boolean = await this.api.stop(this.param.id);
      if (!ok) this.err = '这一轮已经不在了，或服务端没有受理';
      await this.refreshSoft();
    } catch (e) {
      this.err = (e as Error).message;
    }
  }

  private async pickAttach(): Promise<void> {
    if (this.sending) return;
    if (this.api.isFreeRelay()) {
      Haptics.warn();
      Toast.ok('免费云通道仅支持纯文本，连同一 Wi-Fi 或自配外网可发图');
      return;
    }
    try {
      const room: number = 9 - this.pendImgs.length - this.pendFiles.length;
      if (room <= 0) { Toast.ok('一次最多 9 个附件'); return; }
      const parts: ImagePart[] = await pickImages(room);
      if (parts.length > 0) {
        const next: ImagePart[] = this.pendImgs.concat(parts);
        Drafts.setImages(this.param.id, next);
        try {
          this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
            this.pendImgs = next;
          });
        } catch (_e) {
          this.pendImgs = next;
        }
        Haptics.tap();
        this.err = '';
      }
    } catch (e) {
      this.err = (e as Error).message;
    }
  }

  private async pickAttachFile(): Promise<void> {
    if (this.sending) return;
    if (this.api.isFreeRelay()) {
      Haptics.warn();
      Toast.ok('免费云通道仅支持纯文本，连同一 Wi-Fi 或自配外网可传文件');
      return;
    }
    try {
      const room: number = 9 - this.pendImgs.length - this.pendFiles.length;
      if (room <= 0) { Toast.ok('一次最多 9 个附件'); return; }
      const parts: FilePart[] | null = await pickLocalFileParts(room);
      if (parts === null) return;
      if (parts.length === 0) { this.err = '选中的文件为空或超过 8 MB'; return; }
      const next: FilePart[] = this.pendFiles.concat(parts);
      Drafts.setFiles(this.param.id, next);
      try {
        this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
          this.pendFiles = next;
        });
      } catch (_e) {
        this.pendFiles = next;
      }
      Haptics.tap();
      this.err = '';
    } catch (e) {
      this.err = (e as Error).message;
    }
  }

  private async pickCamera(): Promise<void> {
    if (this.sending) return;
    if (this.api.isFreeRelay()) {
      Haptics.warn();
      Toast.ok('免费云通道仅支持纯文本，连同一 Wi-Fi 或自配外网可拍照发送');
      return;
    }
    try {
      const room: number = 9 - this.pendImgs.length - this.pendFiles.length;
      if (room <= 0) { Toast.ok('一次最多 9 个附件'); return; }
      const parts: ImagePart[] | null = await captureCameraParts(AppCtx.ability());
      if (parts === null) return;
      if (parts.length === 0) { this.err = '拍到的照片读不出来'; return; }
      const next: ImagePart[] = this.pendImgs.concat(parts);
      Drafts.setImages(this.param.id, next);
      try {
        this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
          this.pendImgs = next;
        });
      } catch (_e) {
        this.pendImgs = next;
      }
      Haptics.tap();
      this.err = '';
    } catch (e) {
      this.err = (e as Error).message;
    }
  }

  // ---------- 会话管理操作（F05 / I3） ----------

  private async doRename(rawTitle: string): Promise<void> {
    const t: string = rawTitle.trim();
    if (t === '') { this.err = '名字不能为空'; return; }
    try {
      await this.api.rename(this.param.id, t);
      this.titleNow = t;
      this.renaming = false;
      this.err = '';
      AppStorage.setOrCreate('listDirty', Date.now());
      Toast.ok('已重命名会话');
    } catch (e) {
      Toast.err('重命名失败：' + (e as Error).message);
    }
  }

  private async togglePinSession(): Promise<void> {
    const nextPinned: boolean = !this.pinned;
    if (await toggleSessionPinState(this.api, this.param.id, nextPinned)) this.pinned = nextPinned;
  }

  private async archiveCurrentSession(): Promise<void> {
    Haptics.soft();
    if (await archiveSessionNow(this.api, this.param.id) && this.stack.size() >= 1) this.stack.pop();
  }

  private async forkWholeSession(): Promise<void> {
    await forkSessionNow(this.api, this.param.id, -1, '已分支新会话，返回列表可查看');
  }

  private async forkAt(m: Message): Promise<void> {
    const at: number = m.turn !== undefined ? m.turn.atSeq : m.seq;
    Haptics.tap();
    await forkSessionNow(this.api, this.param.id, at, '已分叉，回列表可看到新会话');
  }

  private async exportMd(): Promise<void> {
    try {
      const ok: boolean = await saveSessionMarkdown(AppCtx.ability(), this.titleNow, this.param.id, this.msgs);
      if (ok) Toast.ok('已导出 Markdown');
    } catch (e) {
      Toast.err('导出失败：' + (e as Error).message);
    }
  }

  private quoteMessage(m: Message): void {
    const t: string = m.text.trim();
    if (t === '') return;
    const quote: string = t.split('\n').slice(0, 6).map((x: string) => '> ' + x).join('\n');
    this.draft = this.draft === '' ? quote + '\n\n' : this.draft + '\n' + quote + '\n\n';
    Drafts.set(this.param.id, this.draft);
  }

  private jumpToMessage(m: Message): void {
    let idx: number = 0;
    for (let i = 0; i < this.msgs.length; i++) {
      if (this.msgs[i].seq === m.seq) { idx = i; break; }
    }
    this.searchOn = false;
    this.mapOn = false;
    this.lastVisibleSeq = m.seq;
    this.atBottom = idx >= this.msgs.length - 1;
    const off: number = this.hasMore ? 2 : 1;
    setTimeout(() => {
      try { this.scroller.scrollToIndex(idx + off, true, ScrollAlign.CENTER); } catch (e) {}
    }, 120);
  }

  private openExtras(mode: string): void {
    this.hideKb();
    this.extrasMode = mode;
  }

  // ---------- 辅助计算与缓存 ----------

  private immersiveOn(): boolean {
    return this.hdsOn && Mat.isImmersiveReady();
  }

  private sessionBackend(): string {
    return backendIdOfSession(this.param.id);
  }

  private sessionCaps(): BackendCapabilities {
    return this.backendCaps;
  }

  private async loadBackendCaps(): Promise<void> {
    const g: number = this.gen;
    const bid: string = this.sessionBackend();
    const reqScope: string = Machines.activeId();
    const cached: BackendInfo[] = Api.cachedBackends(reqScope);
    for (let i = 0; i < cached.length; i++) {
      if (cached[i].id === bid && cached[i].capabilities !== undefined) {
        this.backendCaps = cached[i].capabilities!;
        break;
      }
    }
    try {
      const rows: BackendInfo[] = await this.api.backends(false);
      if (!this.alive || g !== this.gen || reqScope !== Machines.activeId()) return;
      for (let i = 0; i < rows.length; i++) {
        if (rows[i].id === bid && rows[i].capabilities !== undefined) {
          this.backendCaps = rows[i].capabilities!;
          return;
        }
      }
    } catch (e) {
      // 保留按智能体 ID 推导的默认能力
    }
  }

  private isExternalBackend(): boolean {
    return this.sessionBackend() !== 'dsh';
  }

  private headerEffortLabel(): string {
    const e: string = this.curEffort.trim().toLowerCase();
    if (e === '') return '';
    if (e === 'xhigh' || e === 'extra' || e === 'max') return 'Extra';
    if (e === 'high') return 'High';
    if (e === 'medium' || e === 'med') return 'Med';
    if (e === 'low') return 'Low';
    return this.curEffort.trim();
  }

  private headerSubtitle(): string {
    const linkTag: string = formatLinkBadge(this.online, this.linkMode, this.linkEncrypted);
    const engineTag: string = this.isExternalBackend() ? (backendLabelOf(this.sessionBackend()) + ' · ') : '';
    if (this.curModel !== '') {
      // 有模型名时直接呈现模型名，思考强度由独立不截断微标呈现，彻底解决长模型名挤掉推理强度的问题
      return this.curModel;
    }
    if (this.loading) {
      return '拉取中… · ' + engineTag + linkTag;
    }
    return engineTag + linkTag;
  }

  private listTopSpacerHeight(): number {
    return this.topInset + 72 + (this.agents.length > 0 ? 44 : 0);
  }

  private inputBottomPad(): number {
    return this.padForKb(this.kbH);
  }

  /**
   * 底部输入区在任务步骤卡与排队抽屉处于折叠静息态时的确定性占位高度：
   * 注意 `this.inputH` 已完整包含输入框内部待发图片条（PendingImages）的高度，绝不重复叠加 74vp，
   * 保证导入图片时最下气泡底边与输入框上沿严丝合缝贴合。
   */
  private restingDockHeight(): number {
    let h: number = this.inputH > 0 ? this.inputH : 108;
    if (this.planActive) {
      h += 42;
    }
    if (this.cmdBusyText !== '' && !this.attachOn) {
      h += 38;
    }
    if (this.tasks.length > 0 && !this.attachOn) {
      h += 46;
    }
    if (this.pendFiles.length + this.queueItems.length > 0) {
      h += 46;
    }
    if (this.rescue.length > 0) {
      h += 54;
    }
    return h;
  }

  /** 列表底部真实占位高度：固定采用静息底部安全边距与折叠态停靠高度，展开/收起抽屉与键盘开合全程零重排跳变 */
  private listBottomSpacerHeight(): number {
    return this.restingDockHeight() + this.padForKb(0) + 6;
  }

  /** 原地展开编辑态的自适应 TextArea 高度：自动避让顶栏、键盘、待发图片与快捷指令面板 */
  private expandedTextAreaHeight(): number {
    const vh: number = this.pageH > 260 ? this.pageH : 780;
    const kbGap: number = this.kbH > 0 ? this.kbH : 0;
    const topReserve: number = this.topInset + 72;
    const bottomReserve: number = this.padForKb(0) + kbGap + 14;
    const extraH: number = (this.pendImgs.length > 0 ? 74 : 0) + (this.attachOn ? 186 : 0);
    const chromeH: number = 50 + 48 + 14 + extraH;
    const maxAvail: number = Math.max(128, vh - topReserve - bottomReserve - chromeH);
    if (kbGap > 0) {
      return Math.min(maxAvail, 360);
    }
    return Math.min(maxAvail, Math.max(240, Math.round(vh * 0.54)));
  }

  private draftStatsText(): string {
    if (this.draft.length === 0) {
      return '回车换行';
    }
    const lines: number = this.draft.split('\n').length;
    return String(this.draft.length) + ' 字 · ' + String(lines) + ' 行';
  }

  private setComposerExpanded(next: boolean): void {
    if (this.composerExpanded === next && this.expandDragY === 0) {
      return;
    }
    if (next) {
      Haptics.tap();
    } else {
      Haptics.soft();
    }
    this.expandIconTrigger += 1;
    try {
      this.getUIContext().animateTo({ duration: Motion.emph, curve: Motion.std }, () => {
        this.composerExpanded = next;
        this.expandDragY = 0;
      });
    } catch (_e) {
      this.composerExpanded = next;
      this.expandDragY = 0;
    }
  }

  private clearDraftFromExpanded(): void {
    if (this.draft === '') {
      return;
    }
    if (this.draft.length > 40) {
      Haptics.warn();
      AppCtx.confirm('清空当前输入', '已输入 ' + String(this.draft.length) + ' 字，确定要清空吗？', '清空', () => {
        this.draft = '';
        this.pendingKey = '';
        Drafts.set(this.param.id, '');
        Toast.ok('已清空');
      }, true);
      return;
    }
    Haptics.soft();
    this.draft = '';
    this.pendingKey = '';
    Drafts.set(this.param.id, '');
  }

  private ctxUsed(): number {
    return this.ctx === null ? 0 : this.ctx.used;
  }

  private ctxWindow(): number {
    return this.ctx === null || this.ctx.window <= 0 ? 128000 : this.ctx.window;
  }

  private ctxPct(): number {
    if (this.ctx === null) return 0;
    return Math.min(100, Math.round((this.ctxUsed() * 100) / this.ctxWindow()));
  }

  private blocksOf(m: Message): MdBlock[] {
    const head: string = m.text.length > 8 ? m.text.slice(0, 8) : m.text;
    const tail: string = m.text.length > 8 ? m.text.slice(m.text.length - 8) : '';
    const key: string = String(m.seq) + ':' + String(m.text.length) + ':' + head + ':' + tail;
    const hit: MdBlock[] | undefined = this.mdCache.get(key);
    if (hit !== undefined) return hit;
    const blocks: MdBlock[] = parseMd(m.text);
    if (this.mdCache.size > 160) this.mdCache.clear();
    this.mdCache.set(key, blocks);
    return blocks;
  }

  private historyMsgs(): Message[] {
    return this.msgs.length > 1 ? this.msgs.slice(0, this.msgs.length - 1) : [];
  }

  private shouldAnimateBubble(m: Message): boolean {
    if (m.seq <= this.initialMaxSeq || this.seenSeqs.has(m.seq)) return false;
    this.seenSeqs.add(m.seq);
    return true;
  }

  private showErrCard(code: string, text: string, at: number): void {
    if (text === '') return;
    this.errCardCode = code;
    this.errCard = text;
    console.info('DSH_ERRCARD code=' + code + ' len=' + String(text.length) + ' at=' + String(at));
  }

  private dismissErrCard(): void {
    this.errCard = '';
    this.errCardCode = '';
  }

  private takeLastErr(le: TurnErr | null | undefined): void {
    if (this.running) {
      if (this.errCard !== '') this.dismissErrCard();
      return;
    }
    if (le === undefined || le === null || le.text === '' || le.text === this.errCard) return;
    let lastMark: number = 0;
    for (let i = 0; i < this.msgs.length; i++) {
      if (this.msgs[i].time > lastMark) lastMark = this.msgs[i].time;
    }
    if (lastMark > 0 && le.time > 0 && le.time < lastMark) {
      if (this.errCard !== '') this.dismissErrCard();
      return;
    }
    this.showErrCard(le.code, le.text, le.time);
  }

  // ---------- 视图局部 Builder ----------

  @Builder
  private modelSheetBuilder() {
    ModelPickerSheet({
      groups: this.groups,
      groupsLoaded: this.groupsLoaded,
      curModelId: this.curModelId,
      curModel: this.curModel,
      curEffort: this.curEffort,
      pickingId: this.pickingModelId,
      allowTeam: !this.isExternalBackend(),
      teamOn: this.teamOn,
      teamBusy: this.teamBusy,
      onToggleTeam: (v: boolean): void => { void this.setTeamMode(v); },
      onPick: (groupId: string, modelId: string, effort: string, effortOnly: boolean): void => {
        void this.pickModel(groupId, modelId, effort, effortOnly);
      },
      onClose: (): void => { this.modelOn = false; }
    })
  }

  @Builder
  private statsSheetBuilder() {
    ChatStatsSheet({
      hasCtx: this.ctx !== null,
      ctxUsed: this.ctx !== null ? this.ctx.used : 0,
      ctxWindow: this.ctx !== null ? this.ctx.window : 0,
      ctxBreakdown: this.ctx !== null && this.ctx.breakdown !== undefined ? this.ctx.breakdown : [],
      hasStats: this.stats !== null,
      stats: this.stats !== null ? this.stats : EMPTY_STATS,
      msgs: this.msgs,
      hasMore: this.hasMore,
      curModel: this.curModel,
      refreshing: this.statsRefreshing,
      onRefresh: (): void => { void this.refreshSoft(); },
      onClose: (): void => { this.statsOn = false; }
    })
  }

  @Builder
  private goalSheetBuilder() {
    GoalSheet({
      hasGoal: this.goal !== null,
      goal: this.goal !== null ? this.goal : EMPTY_GOAL,
      busy: this.goalBusy,
      kbH: this.kbH,
      onCreate: (objective: string, maxRounds: number): Promise<boolean> => this.createGoal(objective, maxRounds),
      onAction: (action: string): void => { void this.actGoal(action); },
      onSaveEdit: (objective: string): Promise<boolean> => this.saveGoalEdit(objective),
      onClose: (): void => { this.goalOn = false; }
    })
  }

  @Builder
  private selectSheetBuilder() {
    MessageSelectSheet({
      text: this.menuMsg === null ? '' : this.menuMsg.text,
      onQuote: (): void => {
        const target: Message | null = this.menuMsg;
        this.msgMenuOn = false;
        if (target !== null) this.quoteMessage(target);
      },
      onClose: (): void => { this.msgMenuOn = false; }
    })
  }

  @Builder
  private renameSheetBuilder() {
    RenameSessionSheet({
      initialTitle: this.titleNow,
      kbH: this.kbH,
      onSave: (title: string): void => { void this.doRename(title); },
      onCancel: (): void => { this.renaming = false; }
    })
  }

  @Builder
  private permSheetBuilder() {
    PermPickerSheet({
      loading: this.permLoading,
      unavailable: this.permUnavailable,
      presets: this.permPresets,
      current: this.permCurrent,
      savingVal: this.permSaving,
      onPick: (val: string): void => { void this.pickPermission(val); },
      onOpenFullPresets: (): void => { this.openPresetsPage(); },
      onClose: (): void => { this.permOn = false; }
    })
  }

  @Builder
  private feedbackSheetBuilder() {
    FeedbackQuickSheet({
      busy: this.fbQuickBusy,
      kbH: this.kbH,
      onSubmit: (category: string, content: string): Promise<boolean> => this.submitQuickFeedback(category, content),
      onClose: (): void => { this.fbQuickOn = false; }
    })
  }

  @Builder
  private messageMapSheetBuilder() {
    MessageMapSheet({
      msgs: this.msgs,
      total: this.total,
      currentSeq: this.lastVisibleSeq,
      hasMore: this.hasMore,
      onJump: (m: Message): void => { this.jumpToMessage(m); },
      onManage: (m: Message): void => {
        this.mapOn = false;
        this.menuMsg = m;
        setTimeout(() => {
          if (this.alive) this.msgMenuOn = true;
        }, 160);
      },
      onLoadAll: (): void => {
        this.mapOn = false;
        void this.downloadFullSessionCache();
      },
      onClose: (): void => { this.mapOn = false; }
    })
  }

  @Builder
  private chatMenuBuilder() {
    ChatMenuPopup({
      pinned: this.pinned,
      fullCached: this.fullCached,
      backendId: this.sessionBackend(),
      caps: this.sessionCaps(),
      onOpenExtras: (mode: string): void => { this.openExtras(mode); },
      onStartRename: (): void => { this.hideKb(); this.renaming = true; },
      onTogglePin: (): void => { void this.togglePinSession(); },
      onForkSession: (): void => { void this.forkWholeSession(); },
      onOpenMap: (): void => {
        this.hideKb();
        Haptics.tap();
        this.mapOn = true;
      },
      onOpenSearch: (): void => {
        this.getUIContext().animateTo(Motion.moveOpts(this.motionMode), () => {
          this.searchOn = true;
        });
      },
      onDownloadAll: (): void => {
        this.hideKb();
        void this.downloadFullSessionCache();
      },
      onExportMd: (): void => { void this.exportMd(); },
      onOpenPresets: (): void => { this.openPresetsPage(); },
      onOpenWebConsole: (): void => { this.hideKb(); this.webConsoleOn = true; },
      onRefresh: (): void => { void this.refreshSoft(); },
      onArchive: (): void => { void this.archiveCurrentSession(); },
      onDismiss: (): void => { this.menuOn = false; }
    })
  }

  private openBigImg(url: string, geoId: string): void {
    const kbWasOpen: boolean = this.kbH > 0;
    if (kbWasOpen) {
      this.hideKb();
    }
    const effGeo: string = kbWasOpen ? '' : geoId;
    if (Motion.isVivid(this.motionMode) && effGeo !== '') {
      this.bigImgGeoId = effGeo;
      this.getUIContext().animateTo(Motion.moveOpts(this.motionMode), () => {
        this.bigImg = url;
      });
    } else {
      this.bigImgGeoId = '';
      this.bigImg = url;
    }
  }

  private closeBigImg(): void {
    if (this.bigImg === '') {
      return;
    }
    if (Motion.isVivid(this.motionMode) && this.bigImgGeoId !== '') {
      this.getUIContext().animateTo(Motion.moveOpts(this.motionMode), () => {
        this.bigImg = '';
      });
      setTimeout(() => {
        if (this.bigImg === '') {
          this.bigImgGeoId = '';
        }
      }, 320);
    } else {
      this.bigImg = '';
      this.bigImgGeoId = '';
    }
  }

  /** HDS 标题栏内容：放回 HdsNavDestination.titleBar 以激活 HarmonyOS 6 真实沉浸光感材质，并保持四控件单行水平居中对齐 */
  @Builder
  private headerPadded() {
    Column() {
      Column() {
        Row({ space: 9 }) {
          HeaderCirclePill({
            glyph: 'back',
            immersive: this.immersiveOn(),
            onTap: (): void => { this.stack.pop(); }
          })
            .accessibilityText('返回')
            .animation(null)
            .opacity(this.hdrEntered ? 1 : 0)
            .animation(this.hdrEntered ? Motion.headerPopOpacityAnim(Motion.HEADER_DELAY_BACK, this.motionMode, 180) : null)
            .translate({ x: this.hdrEntered ? 0 : Motion.HEADER_SLIDE_BACK_X })
            .animation(this.hdrEntered ? Motion.headerPopScaleAnim(Motion.HEADER_DELAY_BACK, this.motionMode) : null)

          HeaderTitleCapsule({
            title: this.titleNow !== '' ? this.titleNow : '会话',
            subtitle: this.headerSubtitle(),
            effortLabel: this.headerEffortLabel(),
            linkState: resolveLinkState(this.online, this.linkMode),
            immersive: this.immersiveOn(),
            prevSessionTitle: this.adjacentSessionTitle(-1),
            nextSessionTitle: this.adjacentSessionTitle(1),
            onTap: (): void => {
              if (!this.sessionCaps().modelSwitch) return;
              this.hideKb();
              this.openModels();
            },
            onSwitchSession: (dir: number): void => {
              this.switchToAdjacentSession(dir);
            }
          })
            .layoutWeight(1)
            .animation(null)
            .opacity(this.hdrEntered ? 1 : 0)
            .animation(this.hdrEntered ? Motion.headerPopOpacityAnim(Motion.HEADER_DELAY_TITLE, this.motionMode, 200) : null)
            .translate({ x: this.hdrEntered ? 0 : Motion.HEADER_SLIDE_TITLE_X })
            .animation(this.hdrEntered ? Motion.headerTitleSlideAnim(Motion.HEADER_DELAY_TITLE, this.motionMode) : null)

          HeaderCirclePill({
            glyph: 'stats',
            immersive: this.immersiveOn(),
            onTap: (): void => { this.hideKb(); this.statsOn = true; }
          })
            .accessibilityText('上下文与统计')
            .animation(null)
            .opacity(this.hdrEntered ? 1 : 0)
            .animation(this.hdrEntered ? Motion.headerPopOpacityAnim(Motion.HEADER_DELAY_RIGHT_INNER, this.motionMode, 220) : null)
            .translate({ x: this.hdrEntered ? 0 : Motion.HEADER_SLIDE_RIGHT_INNER_X })
            .animation(this.hdrEntered ? Motion.headerPopScaleAnim(Motion.HEADER_DELAY_RIGHT_INNER, this.motionMode) : null)

          HeaderCirclePill({
            glyph: '···',
            immersive: this.immersiveOn(),
            onTap: (): void => { this.hideKb(); this.menuOn = true; }
          })
            .accessibilityText('更多菜单')
            .animation(null)
            .opacity(this.hdrEntered ? 1 : 0)
            .animation(this.hdrEntered ? Motion.headerPopOpacityAnim(Motion.HEADER_DELAY_RIGHT_OUTER, this.motionMode, 220) : null)
            .translate({ x: this.hdrEntered ? 0 : Motion.HEADER_SLIDE_RIGHT_OUTER_X })
            .animation(this.hdrEntered ? Motion.headerPopScaleAnim(Motion.HEADER_DELAY_RIGHT_OUTER, this.motionMode) : null)
            .bindPopup(this.menuOn, Mat.popupOpts(
              this.hdsOn,
              (): void => { this.chatMenuBuilder(); },
              Placement.BottomRight,
              { x: 0, y: 6 },
              (vis: boolean): void => { if (!vis) this.menuOn = false; },
              20,
              Motion.popupMenuTransition(this.motionMode, true)
            ))
        }
        .width('100%')
        .height(50)
        .alignItems(VerticalAlign.Center)
        .padding({ left: 14, right: 14 })

        if (this.agents.length > 0) {
          SubagentStrip({ agents: this.agents })
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: this.wideScreen ? 760 : 9999 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ top: this.topInset + 10, bottom: 8 })
  }

  private hdsTitle(): HdsNavigationTitleBarOptions {
    const stack: CustomBuilder = (): void => { this.headerPadded(); };
    return buildTransparentHdsTitle(stack);
  }

  // ---------- 主构建树 ----------

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        // 底色层
        Row()
          .width('100%')
          .height('100%')
          .backgroundColor(this.themeBg)
          .hitTestBehavior(HitTestMode.None)

        if (this.loading && this.msgs.length === 0) {
          Column() {
            LoadingProgress().width(46).height(46).color(Tokens.accent)
            Text('正在拉取会话…').fontSize(Tokens.fsFoot).fontColor(Tokens.dim).margin({ top: 10 })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .zIndex(5)
          .hitTestBehavior(HitTestMode.None)
          .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
        }

        // 消息流列表（L4 宽屏/折叠屏居中限宽 760vp；首帧以 initialIndex 直达底部，零顶闪）
        List({ space: 0, initialIndex: this.initListIdx, scroller: this.scroller }) {
          ListItem() { Row().width('100%').height(this.listTopSpacerHeight()) }

          if (this.hasMore) {
            ListItem() {
              Row() {
                Text(this.loadingMore ? '正在取更早的消息…' : '↑ 加载更早的消息')
                  .fontSize(Tokens.fsBody)
                  .fontColor(this.loadingMore ? Tokens.dim2 : Tokens.accent)
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
              .padding({ top: 6, bottom: 16 })
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
              .onClick(() => { void this.loadOlder(); })
            }
          }

          if (!this.loading && this.msgs.length === 0) {
            ListItem() {
              Column() {
                ChatEmptyWelcome()
              }
              .width('100%')
              .alignItems(HorizontalAlign.Center)
            }
          }

          ForEach(this.historyMsgs(), (m: Message, i: number) => {
            ListItem() {
              Column() {
                Column() {
                  if (this.showDayHeader(i, m)) {
                    Text(dayLabel(m.time))
                      .fontSize(Tokens.fsCaption)
                      .fontColor(Tokens.dim2)
                      .backgroundColor(Tokens.chip)
                      .borderRadius(Tokens.rPill)
                      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                      .margin({ top: 10, bottom: 8 })
                  }
                  ChatBubbleItem({
                    msg: m,
                    blocks: m.text !== '' ? this.blocksOf(m) : [],
                    isStreaming: false,
                    canFork: this.sessionCaps().fork,
                    api: this.api,
                    onPreviewImage: (url: string, geoId: string): void => { this.openBigImg(url, geoId); },
                    onFork: (target: Message): void => { void this.forkAt(target); },
                    onLongPress: (target: Message): void => {
                      this.menuMsg = target;
                      this.msgMenuOn = true;
                    }
                  })
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
                .constraintSize({ maxWidth: this.wideScreen ? 760 : 9999 })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Center)
            }
            .transition(this.shouldAnimateBubble(m)
              ? Motion.bubbleTransition(this.motionMode)
              : TransitionEffect.IDENTITY)
          }, (m: Message) => buildMsgForEachKey(m))

          // 活跃尾部气泡独立驻留 ListItem：流式更新原地刷新属性，彻底消除 ForEach 销毁重建导致的底部跳变与上方气泡闪现
          if (this.msgs.length > 0) {
            ListItem() {
              Column() {
                Column() {
                  if (this.showDayHeader(this.msgs.length - 1, this.msgs[this.msgs.length - 1])) {
                    Text(dayLabel(this.msgs[this.msgs.length - 1].time))
                      .fontSize(Tokens.fsCaption)
                      .fontColor(Tokens.dim2)
                      .backgroundColor(Tokens.chip)
                      .borderRadius(Tokens.rPill)
                      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                      .margin({ top: 10, bottom: 8 })
                  }
                  ChatBubbleItem({
                    msg: this.msgs[this.msgs.length - 1],
                    blocks: this.msgs[this.msgs.length - 1].text !== ''
                      ? this.blocksOf(this.msgs[this.msgs.length - 1])
                      : [],
                    isStreaming: this.isTailStreaming(this.msgs[this.msgs.length - 1]),
                    canFork: this.sessionCaps().fork,
                    api: this.api,
                    onPreviewImage: (url: string, geoId: string): void => { this.openBigImg(url, geoId); },
                    onFork: (target: Message): void => { void this.forkAt(target); },
                    onLongPress: (target: Message): void => {
                      this.menuMsg = target;
                      this.msgMenuOn = true;
                    }
                  })
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
                .constraintSize({ maxWidth: this.wideScreen ? 760 : 9999 })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Center)
            }
          }

          if (this.shouldShowTypingBubble()) {
            ListItem() {
              Column() {
                Column() {
                  TypingBubble({ active: this.dotOn, statusText: this.liveActivityLabel() })
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
                .constraintSize({ maxWidth: this.wideScreen ? 760 : 9999 })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Center)
            }
            .transition(Motion.panelTransition(this.motionMode))
          }

          if (this.errCard !== '') {
            ListItem() {
              Column() {
                Column() {
                  ChatErrorCard({
                    errText: this.errCard,
                    errCode: this.errCardCode,
                    hasRetry: this.retryText !== '',
                    onRetry: (): void => {
                      const t: string = this.retryText;
                      this.retryText = '';
                      this.dismissErrCard();
                      this.draft = t;
                      void this.send();
                    },
                    onDismiss: (): void => { this.dismissErrCard(); }
                  })
                }
                .width('100%')
                .constraintSize({ maxWidth: this.wideScreen ? 760 : 9999 })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Center)
            }
          }

          ListItem() {
            Row().width('100%').height(this.listBottomSpacerHeight())
          }
          .onAreaChange((_oldVal: Area, newVal: Area) => {
            const py: number = Number(newVal.position.y);
            if (Number.isFinite(py) && py > 0) {
              this.tailMarkerY = py;
              if (this.kbH > 0 && this.atBottom) {
                const nextLift: number = this.computeTargetBubbleLift(this.kbH);
                if (Math.abs(nextLift - this.kbVisualLift) > 1.5) {
                  try {
                    this.getUIContext().animateTo(Motion.kbSlotAnim(14, this.motionMode), () => {
                      this.kbVisualLift = nextLift;
                    });
                  } catch (_e) {
                    this.kbVisualLift = nextLift;
                  }
                }
              }
            }
          })
        }
        .width('100%')
        .height('100%')
        .padding({ left: 14, right: 14 })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .animation(null)
        .opacity(this.listReady ? 1 : 0)
        .animation({ duration: 90, curve: Motion.std })
        .onAppear(() => {
          if (!this.listReady && this.msgs.length > 0) {
            this.revealAtBottomNow();
          }
        })
        .translate({ y: -this.kbVisualLift })
        .onScrollFrameBegin((offset: number, _state: ScrollState) => {
          if (this.kbH > 0) {
            let curY: number = 0;
            try {
              curY = this.scroller.currentOffset()?.yOffset ?? 0;
            } catch (_e) {
              curY = 0;
            }
            if (offset < 0 && curY <= 0.5 && this.kbVisualLift > 0) {
              const nextLift: number = Math.max(0, this.kbVisualLift + offset);
              const consumed: number = nextLift - this.kbVisualLift;
              this.kbVisualLift = nextLift;
              return { offsetRemain: offset - consumed };
            }
            if (offset > 0 && this.scroller.isAtEnd()) {
              const maxLift: number = this.computeTargetBubbleLift(this.kbH);
              if (this.kbVisualLift < maxLift) {
                const nextLift: number = Math.min(maxLift, this.kbVisualLift + offset);
                const consumed: number = nextLift - this.kbVisualLift;
                this.kbVisualLift = nextLift;
                return { offsetRemain: offset - consumed };
              }
            }
          }
          return { offsetRemain: offset };
        })
        .onScrollIndex((start: number, end: number) => {
          if (this.msgs.length === 0) return;
          const off: number = this.hasMore ? 2 : 1;
          const mid: number = Math.floor((start + end) / 2) - off;
          const clamped: number = Math.max(0, Math.min(this.msgs.length - 1, mid));
          this.lastVisibleSeq = this.msgs[clamped].seq;
        })
        .onDidScroll(() => {
          try {
            const atEnd: boolean = this.scroller.isAtEnd();
            if (this.kbH > 0) {
              const maxLift: number = this.computeTargetBubbleLift(this.kbH);
              this.atBottom = atEnd && (maxLift <= 1 || this.kbVisualLift >= maxLift - 4);
            } else {
              this.atBottom = atEnd;
            }
          } catch (e) {}
        })
        .hitTestBehavior(HitTestMode.Transparent)

        if (this.composerExpanded) {
          Row()
            .width('100%')
            .height('100%')
            .backgroundColor(this.themeDark ? '#78000000' : '#3A000000')
            .transition(TransitionEffect.OPACITY.animation({ duration: Motion.move, curve: Motion.std }))
            .onClick(() => {
              this.setComposerExpanded(false);
            })
        }

        // 底部输入总成（L4 居中限宽 760vp，各层级按 kbSlot0..3 依次排排队物理耦合）
        Stack({ alignContent: Alignment.Bottom }) {
          Row()
            .width('100%')
            .height(this.hdsOn ? (this.inputBottomPad() + 18) : (this.pendH + 210 + this.inputBottomPad()))
            .linearGradient({
              angle: 180,
              colors: this.hdsOn
                ? [
                    ['#00' + (this.themeBg.startsWith('#') ? this.themeBg.slice(1) : this.themeBg), 0.0],
                    ['#CC' + (this.themeBg.startsWith('#') ? this.themeBg.slice(1) : this.themeBg), 1.0]
                  ]
                : [
                    ['#00' + (this.themeBg.startsWith('#') ? this.themeBg.slice(1) : this.themeBg), 0.0],
                    [this.themeBg, 0.72],
                    [this.themeBg, 1.0]
                  ]
            })
            .hitTestBehavior(HitTestMode.None)

          Column() {
            Column() {
              if (!this.composerExpanded) {
                Column() {
                  if (this.err !== '') {
                    Text(this.err)
                      .fontSize(Tokens.fsFoot)
                      .fontColor(Tokens.err)
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                      .padding({ left: 4, bottom: 6 })
                  }

                  if (this.asks.length > 0) {
                    Column({ space: 6 }) {
                      ForEach(this.asks, (a: PendingAsk) => {
                        AskQuestionCard({
                          ask: a,
                          onSubmit: (callId: string, answers: AskAnswer[]): void => {
                            void this.submitAskAnswers(callId, answers);
                          }
                        })
                      }, (a: PendingAsk) => a.callId + '_' + String(a.questions.length))
                    }
                    .width('100%')
                    .margin({ bottom: 8 })
                  }

                  if (this.rescue.length > 0) {
                    OutboxRescueCard({
                      count: this.rescue.length,
                      firstText: this.rescue[0].text,
                      busy: this.rescueBusy,
                      onResend: (): void => { void this.resendRescue(); },
                      onDismiss: (): void => { this.dismissRescue(); }
                    })
                  }

                  if (this.pendFiles.length + this.queueItems.length > 0) {
                    PendingBoard({
                      rows: buildPendRows(this.pendFiles, this.queueItems, this.localQueueThumbs),
                      cardH: this.pendCardHeight(),
                      onFire: (r: PendRow): void => { this.fireRow(r); },
                      onEdit: (r: PendRow): void => {
                        const q: QueuedItem | null = this.queueById(r.id);
                        if (q !== null) this.doQueueEdit(q);
                      },
                      onRemove: (r: PendRow): void => { this.dropRow(r); },
                      onMove: (from: number, to: number): void => { this.pendMove(from, to); },
                      onHeight: (h: number): void => {
                        if (Math.abs(h - this.pendH) > 1) {
                          this.pendH = h;
                        }
                      },
                      onPreviewImage: (url: string): void => {
                        this.openBigImg(url, '');
                      }
                    })
                  }
                }
                .width('100%')
                .translate({ y: -this.kbSlot3 })

                Column() {
                  if (this.tasks.length > 0 && !this.attachOn) {
                    TaskStepsCard({
                      tasks: this.tasks,
                      running: this.running,
                      onDismiss: (): void => { this.dismissTasksNow(); }
                    })
                  }
                }
                .width('100%')
                .translate({ y: -this.kbSlot2 })

                Column() {
                  if (this.planActive) {
                    PlanModeBanner({
                      busy: this.planBusy,
                      onClose: (): void => { void this.togglePlanMode(false); }
                    })
                  }

                  if (this.cmdBusyText !== '' && !this.attachOn) {
                    Row({ space: 8 }) {
                      LoadingProgress().width(14).height(14).color(Tokens.accent)
                      Text(this.cmdBusyText)
                        .fontSize(Tokens.fsCaption)
                        .fontColor(Tokens.accent)
                        .layoutWeight(1)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .width('100%')
                    .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                    .margin({ bottom: 8 })
                    .borderRadius(Tokens.rMd)
                    .backgroundColor(Tokens.accentSoft)
                    .transition(Motion.panelTransition(this.motionMode))
                  }
                }
                .width('100%')
                .translate({ y: -this.kbSlot1 })
              }

              Stack({ alignContent: Alignment.TopStart }) {
                // 底层：零高度溢出容器承接 Canvas 流光，绝不参与 Stack 高度撑开，彻底消除反复点「+」时的高度反馈环与空白错位
                Column() {
                  if (this.isComposerFlowActive()) {
                    AiFlowGlow({
                      boxH: this.composerH,
                      radius: Tokens.rCard,
                      glowOpacity: 0.78,
                      variant: this.flowVariant
                    })
                  }
                }
                .width('100%')
                .height(0)
                .clip(false)
                .hitTestBehavior(HitTestMode.None)

                // 顶部细腻晶体棱线
                if (this.hdsOn) {
                  Row()
                    .width('86%')
                    .height(1)
                    .linearGradient({
                      angle: 90,
                      colors: [
                        ['#00FFFFFF', 0.0],
                        [this.themeDark ? '#42FFFFFF' : '#B8FFFFFF', 0.5],
                        ['#00FFFFFF', 1.0]
                      ]
                    })
                    .position({ x: '7%', y: 0 })
                    .hitTestBehavior(HitTestMode.None)
                }

                Column() {
                  if (this.composerExpanded) {
                  Column() {
                    Row()
                      .width(36)
                      .height(4)
                      .borderRadius(Tokens.rPill)
                      .backgroundColor(Tokens.line)
                      .margin({ top: 2, bottom: 6 })

                    Row({ space: 8 }) {
                      Text('长文编辑')
                        .fontSize(Tokens.fsBody)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(Tokens.fg)

                      Text(this.draftStatsText())
                        .fontSize(Tokens.fsCaption)
                        .fontFamily('monospace')
                        .fontColor(Tokens.dim2)
                        .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                        .borderRadius(Tokens.rPill)
                        .backgroundColor(Mat.subCardBg(this.hdsOn))

                      Blank()

                      if (this.draft !== '') {
                        Text('清空')
                          .fontSize(Tokens.fsCaption)
                          .fontColor(Tokens.dim)
                          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                          .borderRadius(Tokens.rPill)
                          .backgroundColor(Mat.subCardBg(this.hdsOn))
                          .border(Mat.subCardBorder(this.hdsOn))
                          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
                          .onClick(() => {
                            this.clearDraftFromExpanded();
                          })
                      }

                      Stack({ alignContent: Alignment.Center }) {
                        SymbolGlyph($r('sys.symbol.arrow_down_right_and_arrow_up_left'))
                          .fontSize(15)
                          .fontWeight(FontWeight.Medium)
                          .fontColor([Tokens.dim])
                          .symbolEffect(Motion.replaceEffect(), this.expandIconTrigger)
                      }
                      .width(30)
                      .height(30)
                      .borderRadius(Tokens.rPill)
                      .backgroundColor(Mat.subCardBg(this.hdsOn))
                      .border(Mat.subCardBorder(this.hdsOn))
                      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
                      .accessibilityText('收起编辑')
                      .onClick(() => {
                        this.setComposerExpanded(false);
                      })
                    }
                    .width('100%')
                    .padding({ left: 14, right: 12, bottom: 8 })
                    .alignItems(VerticalAlign.Center)

                    Row()
                      .width('100%')
                      .height(0.5)
                      .backgroundColor(Tokens.lineSoft)
                  }
                  .width('100%')
                  .alignItems(HorizontalAlign.Center)
                  .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
                  .gesture(
                    PanGesture({ direction: PanDirection.Vertical, distance: 4 })
                      .onActionUpdate((e: GestureEvent) => {
                        if (e.offsetY > 0) {
                          this.expandDragY = Math.min(180, e.offsetY);
                        } else {
                          this.expandDragY = 0;
                        }
                      })
                      .onActionEnd((e: GestureEvent) => {
                        if (e.offsetY > 52 || e.velocityY > 450) {
                          this.setComposerExpanded(false);
                        } else {
                          try {
                            this.getUIContext().animateTo({ duration: Motion.move, curve: Motion.std }, () => {
                              this.expandDragY = 0;
                            });
                          } catch (_err) {
                            this.expandDragY = 0;
                          }
                        }
                      })
                  )
                }

                if (this.pendImgs.length > 0) {
                  PendingImages({
                    images: this.pendImgs,
                    onPreview: (d: string, geoId: string): void => { this.openBigImg(d, geoId); },
                    onRemove: (i: number): void => { this.dropImg(i); }
                  })
                }

                if (this.attachOn) {
                  AttachMenu({
                    planActive: this.planActive,
                    hasGoal: this.goal !== null,
                    hostCommands: this.hostCommands,
                    filterPrefix: this.currentSlashFilter(),
                    cmdBusyText: this.cmdBusyText,
                    backendId: this.sessionBackend(),
                    caps: this.sessionCaps(),
                    showFeedback: isFeedbackEnabled(),
                    onCamera: (): void => { this.attachOn = false; this.clearSlashDraftIfNeeded(); void this.pickCamera(); },
                    onPhotos: (): void => { this.attachOn = false; this.clearSlashDraftIfNeeded(); void this.pickAttach(); },
                    onFiles: (): void => { this.attachOn = false; this.clearSlashDraftIfNeeded(); void this.pickAttachFile(); },
                    onGoal: (): void => { this.attachOn = false; this.clearSlashDraftIfNeeded(); this.hideKb(); this.openGoal(); },
                    onTogglePlan: (): void => {
                      this.attachOn = false;
                      this.clearSlashDraftIfNeeded();
                      void this.togglePlanMode(!this.planActive);
                    },
                    onFeedback: (): void => {
                      this.attachOn = false;
                      this.clearSlashDraftIfNeeded();
                      this.hideKb();
                      this.fbQuickOn = true;
                    },
                    onSelectCommand: (cmd: SlashCommandRow): void => {
                      this.handleSlashCommand(cmd);
                    }
                  })
                }

                Row() {
                  TextArea({
                    placeholder: this.composerExpanded ? '支持多行长文与结构化指令，回车换行…' : '发消息，或输入 / 呼出指令…',
                    text: this.draft,
                    controller: this.draftAreaCtrl
                  })
                    .placeholderColor(Tokens.dim2)
                    .fontColor(Tokens.fg)
                    .fontSize(Tokens.fsBodyLg)
                    .lineHeight(this.composerExpanded ? 23 : 21)
                    .padding(this.composerExpanded
                      ? { left: 14, right: 14, top: 10, bottom: 10 }
                      : { left: 12, right: 4, top: 12, bottom: 12 })
                    .backgroundColor(Color.Transparent)
                    .layoutWeight(1)
                    .constraintSize(this.composerExpanded
                      ? { minHeight: this.expandedTextAreaHeight(), maxHeight: this.expandedTextAreaHeight() }
                      : { minHeight: 46, maxHeight: 96 })
                    .barState(BarState.Auto)
                    .enterKeyType(this.enterSend && !this.composerExpanded ? EnterKeyType.Send : EnterKeyType.NEW_LINE)
                    .onAppear(() => {
                      if (this.draft.length > 0 && !this.draftScrolledOnRestore) {
                        this.scrollDraftToEnd(80);
                      }
                    })
                    .onChange((v: string) => {
                      const prev: string = this.draft;
                      this.draft = v;
                      this.pendingKey = '';
                      Drafts.set(this.param.id, v);
                      if (prev === '' && v === '/') {
                        this.slashOpened = true;
                        void this.loadHostCommands();
                        this.getUIContext().animateTo({ duration: 190, curve: Motion.std }, () => {
                          this.attachOn = true;
                        });
                      } else if (this.slashOpened && (!v.startsWith('/') || v.indexOf(' ') >= 0 || v.indexOf('\n') >= 0)) {
                        this.slashOpened = false;
                        this.attachOn = false;
                      }
                    })
                    .onFocus(() => {
                      this.acquireKbPin();
                      this.refreshWinHeight();
                      if (this.draft.length > 0 && !this.draftScrolledOnRestore) {
                        this.draftScrolledOnRestore = true;
                        this.scrollDraftToEnd(50);
                      }
                    })
                    .onSubmit(() => {
                      if (this.enterSend && !this.composerExpanded) void this.send();
                    })

                  if (!this.composerExpanded) {
                    Stack({ alignContent: Alignment.Center }) {
                      SymbolGlyph($r('sys.symbol.arrow_up_left_and_arrow_down_right'))
                        .fontSize(16)
                        .fontWeight(FontWeight.Medium)
                        .fontColor([Tokens.dim])
                        .symbolEffect(Motion.replaceEffect(), this.expandIconTrigger)
                    }
                    .width(36)
                    .height(36)
                    .borderRadius(Tokens.rPill)
                    .margin({ left: 2, right: 6, top: 5 })
                    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
                    .accessibilityText('展开编辑')
                    .onClick(() => {
                      this.setComposerExpanded(true);
                    })
                  }
                }
                .width('100%')
                .alignItems(VerticalAlign.Top)
                .flexShrink(0)

                Row() {
                  if (this.sessionCaps().goalMode || this.ctx !== null) {
                    ContextPill({
                      hasCtx: this.ctx !== null,
                      pct: this.ctxPct(),
                      onTap: (): void => {
                        this.hideKb();
                        this.statsOn = true;
                      }
                    })
                  }

                  if (this.sessionCaps().goalMode) {
                    Stack() {
                      Image($r('app.media.ic_goal'))
                        .width(17)
                        .height(17)
                        .fillColor(this.goal !== null ? Tokens.accent : Tokens.dim)
                    }
                    .width(30)
                    .height(30)
                    .margin({ left: 8 })
                    .borderRadius(Tokens.rPill)
                    .backgroundColor(this.goal !== null ? Tokens.accentSoft : Color.Transparent)
                    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
                    .accessibilityText('长期目标')
                    .onClick(() => {
                      Haptics.tap();
                      this.hideKb();
                      this.openGoal();
                    })
                  } else {
                    Text(backendLabelOf(this.sessionBackend()))
                      .fontSize(Tokens.fsCaption)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(Tokens.accent)
                      .backgroundColor(Tokens.accentSoft)
                      .borderRadius(Tokens.rPill)
                      .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                      .margin({ left: this.ctx !== null ? 8 : 0 })
                      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
                      .onClick(() => {
                        Haptics.tap();
                        this.hideKb();
                        this.statsOn = true;
                      })
                  }

                  Blank()

                  ComposerSendCluster({
                    running: this.running,
                    sending: this.sending,
                    hasContent: this.draft.trim() !== '' || this.hasPend(),
                    attachOn: this.attachOn,
                    onToggleAttach: (): void => {
                      const nextOn: boolean = !this.attachOn;
                      if (nextOn) {
                        void this.loadHostCommands();
                      }
                      this.slashOpened = false;
                      this.getUIContext().animateTo({ duration: 190, curve: Motion.std }, () => {
                        this.attachOn = nextOn;
                      });
                    },
                    onSendNormal: (): void => { void this.send(false); },
                    onSendQueue: (): void => { void this.send(false); },
                    onSendSteer: (): void => { void this.send(true); },
                    onStop: (): void => { void this.doStop(); }
                  })
                }
                .width('100%')
                .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                .alignItems(VerticalAlign.Center)
              }
              .width('100%')
              .padding({ top: 6, bottom: 6 })
              .onAreaChange((_oldValue: Area, newValue: Area) => {
                const h: number = Number(newValue.height);
                if (h > 0 && Math.abs(h - this.composerH) > 0.5) {
                  this.composerH = h;
                }
                // 展开附加菜单或长文编辑时不覆盖静息态 inputH，防止列表底部留白与沉底球高度跳变
                if (!this.composerExpanded && !this.attachOn && h > 0 && Math.abs(h - this.inputH) > 1) {
                  this.inputH = h;
                }
              })
            }
            .width('100%')
            .backgroundColor(this.hdsOn ? Color.Transparent : Tokens.surface)
            .backgroundEffect(Mat.composerGlassEffect(this.hdsOn, this.composerExpanded || this.attachOn || this.pendImgs.length > 0))
            .borderRadius(Tokens.rCard)
            .border(Mat.glassRimBorder(this.hdsOn))
            .shadow(Mat.glassFloatShadow(this.hdsOn))
            .clip(true)
            .translate({ y: -this.kbSlot0 + (this.composerExpanded ? this.expandDragY : 0) })
            }
            .width('100%')
            .constraintSize({ maxWidth: this.wideScreen ? 760 : 9999 })
            .onAreaChange((_oldVal: Area, newVal: Area) => {
              const h: number = Number(newVal.height);
              if (!this.composerExpanded && h > 0 && Math.abs(h - this.bottomStackH) > 1) {
                this.bottomStackH = h;
              }
            })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)
          .padding({ left: 16, right: 16, top: 12, bottom: this.padForKb(0) })
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.Transparent)

        if (!this.atBottom && !this.composerExpanded) {
          ScrollBottomFab({
            baseBottom: this.padForKb(0) + 12,
            liftY: this.kbSlotFab + (this.bottomStackH > 0 ? this.bottomStackH : (this.inputH > 0 ? this.inputH : 104)),
            onTap: (): void => {
              Haptics.mapJump();
              this.scroller.scrollEdge(Edge.Bottom);
              this.atBottom = true;
              if (this.kbH > 0) {
                const nextLift: number = this.computeTargetBubbleLift(this.kbH);
                try {
                  this.getUIContext().animateTo(Motion.kbSlotAnim(10, this.motionMode), () => {
                    this.kbVisualLift = nextLift;
                  });
                } catch (_e) {
                  this.kbVisualLift = nextLift;
                }
              }
            }
          })
        }

        if (this.extrasMode !== '') {
          ExtrasPanel({
            mode: this.extrasMode,
            sessionId: this.param.id,
            exitRdTick: this.rdFsExitTick,
            api: this.api,
            onRdFullscreen: (v: boolean): void => {
              this.rdFullscreen = v;
            },
            onExit: (): void => {
              this.rdFullscreen = false;
              this.extrasMode = '';
            }
          })
        }

        if (this.webConsoleOn) {
          WebConsolePage({
            api: this.api,
            hostName: Machines.displayName(),
            onExit: (): void => { this.webConsoleOn = false; }
          })
        }

        if (this.bigEditOn) {
          BigEditorOverlay({
            isQueueEdit: this.queueEditId !== '',
            text: this.queueEditId === '' ? this.draft : this.editBuf,
            canSendAttach: this.hasPend(),
            kbH: this.kbH,
            onTextChange: (v: string): void => {
              if (this.queueEditId !== '') {
                this.editBuf = v;
              } else {
                this.draft = v;
                this.pendingKey = '';
                Drafts.set(this.param.id, v);
              }
            },
            onSend: (): void => { this.bigEditOn = false; void this.send(); },
            onSaveQueue: (): void => { void this.saveQueueEdit(); },
            onClose: (): void => {
              this.bigEditOn = false;
              this.queueEditId = '';
              this.editBuf = '';
            }
          })
        }

        if (this.searchOn) {
          ChatSearchOverlay({
            msgs: this.msgs,
            kbH: this.kbH,
            onJump: (m: Message): void => { this.jumpToMessage(m); },
            onClose: (): void => {
              this.getUIContext().animateTo(Motion.moveOpts(this.motionMode), () => {
                this.searchOn = false;
              });
            }
          })
        }

        // 所有半模态统一挂载在页面底部独立零尺寸锚点上（F03 / F04 / F05 / F09）
        Row()
          .width(0)
          .height(0)
          .hitTestBehavior(HitTestMode.None)
          .bindSheet($$this.modelOn, this.modelSheetBuilder(),
            Mat.sheetOpts(this.hdsOn, '72%', () => { this.modelOn = false; }))

        Row()
          .width(0)
          .height(0)
          .hitTestBehavior(HitTestMode.None)
          .bindSheet($$this.statsOn, this.statsSheetBuilder(),
            Mat.sheetOpts(this.hdsOn, '72%', () => { this.statsOn = false; }))

        Row()
          .width(0)
          .height(0)
          .hitTestBehavior(HitTestMode.None)
          .bindSheet($$this.goalOn, this.goalSheetBuilder(),
            Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => { this.goalOn = false; }))

        Row()
          .width(0)
          .height(0)
          .hitTestBehavior(HitTestMode.None)
          .bindSheet($$this.msgMenuOn, this.selectSheetBuilder(),
            Mat.sheetOpts(this.hdsOn, '88%', () => { this.msgMenuOn = false; }))

        Row()
          .width(0)
          .height(0)
          .hitTestBehavior(HitTestMode.None)
          .bindSheet($$this.renaming, this.renameSheetBuilder(),
            Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => { this.renaming = false; }))

        Row()
          .width(0)
          .height(0)
          .hitTestBehavior(HitTestMode.None)
          .bindSheet($$this.permOn, this.permSheetBuilder(),
            Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => { this.permOn = false; }))

        Row()
          .width(0)
          .height(0)
          .hitTestBehavior(HitTestMode.None)
          .bindSheet($$this.fbQuickOn, this.feedbackSheetBuilder(),
            Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => { this.fbQuickOn = false; }))

        Row()
          .width(0)
          .height(0)
          .hitTestBehavior(HitTestMode.None)
          .bindSheet($$this.mapOn, this.messageMapSheetBuilder(),
            Mat.sheetOpts(this.hdsOn, '86%', () => { this.mapOn = false; }))
      }
      .width('100%')
      .height('100%')
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        const h: number = Number(newVal.height);
        const gy: number = Number(newVal.globalPosition.y);
        const changed: boolean = (h > 100 && Math.abs(h - this.pageH) > 2) ||
          (Number.isFinite(gy) && Math.abs(gy - this.pageGlobalY) > 2);
        if (h > 100) {
          this.pageH = h;
        }
        if (Number.isFinite(gy)) {
          this.pageGlobalY = gy;
        }
        if (changed && (this.kwRep > 0 || this.kwAvoid > 0 || this.kbH > 0)) {
          this.refreshWinHeight();
          this.applyKb();
        }
      })
    }
    .hideTitleBar(this.extrasMode !== '' || this.searchOn || this.webConsoleOn)
    .titleBar(this.hdsTitle())
    .padding({ top: 0 })
    .onBackPressed(() => {
      if (this.bigImg !== '') {
        this.closeBigImg();
        return true;
      }
      if (this.webConsoleOn) { this.webConsoleOn = false; return true; }
      if (this.extrasMode !== '') {
        if (this.extrasMode === 'rd' && this.rdFullscreen) {
          this.rdFsExitTick += 1;
          return true;
        }
        this.rdFullscreen = false;
        this.extrasMode = '';
        return true;
      }
      if (this.searchOn) { this.searchOn = false; return true; }
      if (this.bigEditOn) {
        this.bigEditOn = false;
        this.queueEditId = '';
        this.editBuf = '';
        return true;
      }
      if (this.composerExpanded) {
        this.setComposerExpanded(false);
        return true;
      }
      if (this.attachOn) { this.attachOn = false; this.slashOpened = false; return true; }
      if (this.renaming) { this.renaming = false; return true; }
      if (this.menuOn) { this.menuOn = false; return true; }
      if (this.permOn) { this.permOn = false; return true; }
      if (this.fbQuickOn) { this.fbQuickOn = false; return true; }
      if (this.goalOn) { this.goalOn = false; return true; }
      if (this.mapOn) { this.mapOn = false; return true; }
      if (this.msgMenuOn) { this.msgMenuOn = false; return true; }
      if (this.modelOn || this.statsOn) {
        this.modelOn = false;
        this.statsOn = false;
        return true;
      }
      if (this.stack.size() >= 1) { this.stack.pop(); return true; }
      return false;
    })
    .hideBackButton(true)
    .bindToScrollable([this.scroller])
    .backgroundColor(this.themeBg)
    .mode(NavDestinationMode.STANDARD)
    .onShown(() => {
      if (this.alive) {
        this.acquireKbPin();
        this.refreshWinHeight();
      }
    })
    .onHidden(() => {
      this.clearKbState();
      this.releaseKbPin();
    })
  }
}
