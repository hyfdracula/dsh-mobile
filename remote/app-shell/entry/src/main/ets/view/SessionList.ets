import { HdsNavigation, HdsNavigationTitleBarOptions, HdsNavigationTitleMode } from '@kit.UIDesignKit';
import {
  Api,
  BackendCapabilities,
  BackendInfo,
  PreviewRow,
  SessionRow,
  backendIdOfSession,
  backendLabelOf,
  defaultBackendCapabilities
} from '../common/Api';
import {
  BACKEND_HEAL_MIN_INTERVAL_MS,
  BACKEND_RETRY_UNSYNCED_INTERVAL_MS,
  BACKEND_SYNC_MIN_INTERVAL_MS,
  hasUnlistedExternalSession,
  isStaleBackendResponse,
  reconcileBackendFilter,
  sanitizeBackendList,
  selectEnabledBackends,
  shouldAttemptBackendSync
} from '../common/BackendScopeLogic';
import { Mat } from '../common/Mat';
import { Tokens } from '../common/Tokens';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../common/Motion';
import { buildTransparentHdsTitle } from '../common/Chrome';
import { EmptyState } from '../common/Widgets';
import { copyText } from '../common/Clipboard';
import { Haptics } from '../common/Haptics';
import { Machine, Machines } from '../common/Machines';
import { Toast } from '../common/Toast';
import { Unread } from '../common/Unread';
import { Marks } from '../common/Marks';
import { ChatParam } from '../common/Types';
import { MachineRenameSheet, machineRenameSheetOpts } from './MachineRenameSheet';
import {
  ListViewPrefs, RowModel, SessionDataSource, WsBuildResult, WsOpt,
  buildSessionRowModels, buildWsOptions, collectGroupLabels,
  collectRecentWsChoices, normCwdKey, plainPreview, readCachedBackends, readCachedPreviews,
  readCachedSessionRows, readListViewPrefs,
  resolveBaseCwd, sanitizeSessionRows, sigOfSessionRows, tidyCwd, writeCachedPreviews,
  writeCachedSessionRows, writeListViewPrefs, wsLeafName
} from './session/SessionModels';
import { SessionTile } from './session/SessionTile';
import { SessionHeaderBar } from './session/SessionHeaderBar';
import { WorkspaceSheet } from './session/WorkspaceSheet';
import {
  SessionBatchBar, SessionListEmptyView, SessionLoadingBox, SessionNewFab, SessionRenameSheet
} from './session/SessionOverlays';

export { SessionTile } from './session/SessionTile';

/**
 * 第一栏：会话列表主视图与状态协调器（F01 / F02 / F05 / F12 / L3 / L4）：
 * - 全屏 Stack 自绘 TopFade + 浮动玻璃顶栏，彻底避让状态栏与挖孔区（F02）
 * - 未读新回复胶囊条定位查看与一键全部已读闭环清理（F12）
 * - 宽屏与折叠屏展开态居中限宽 760vp 自适应布局（L4）
 */
@Component
export struct SessionList {
  api: Api = new Api('', '');
  @Consume('stack') stack: NavPathStack;
  @Prop machineName: string = '';
  onPickMachine: (id: string) => void = () => {};

  @StorageLink('topInset') topInset: number = 40;
  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('themeBg') themeBg: string = Tokens.bg;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;
  @StorageLink('online') @Watch('onOnlineChange') online: boolean = true;
  @StorageLink('wideScreen') wideScreen: boolean = false;
  @StorageLink('unreadCount') unreadCount: number = 0;
  @StorageLink('unreadVer') unreadVer: number = 0;
  @StorageLink('marksVer') @Watch('onMarksVer') marksVer: number = 0;
  @StorageLink('listDirty') @Watch('onListDirty') listDirty: number = 0;
  @StorageLink('backendsDirty') @Watch('onBackendsDirty') backendsDirty: number = 0;
  @StorageLink('machineEpoch') @Watch('onMachineEpoch') machineEpoch: number = 0;
  @StorageLink('fgProbe') @Watch('onForegroundProbe') fgProbe: number = 0;
  @StorageLink('sharedSessionsTick') @Watch('onSharedSessions') sharedSessionsTick: number = 0;
  @StorageLink('openSessionReq') @Watch('onOpenReq') openReq: string = '';

  @State private backends: BackendInfo[] = [];
  @State private backendFilter: string = 'all';
  @State private rdCapable: boolean = false;
  private rdSyncedAt: number = 0;
  @State private allRows: SessionRow[] = [];
  @State private rows: SessionRow[] = [];
  @State private wsOpts: WsOpt[] = [];
  @State private rowCount: number = 0;
  private previewTextMap: Map<string, string> = new Map<string, string>();
  private previewCountMap: Map<string, number> = new Map<string, number>();
  private dataSource: SessionDataSource = new SessionDataSource();

  @State private loading: boolean = true;
  @State private pullState: RefreshStatus = RefreshStatus.Inactive;
  @State private loadSlow: boolean = false;
  @State private timedOut: boolean = false;
  @State private refreshing: boolean = false;
  @State private creating: boolean = false;
  @State private err: string = '';

  @State private groupBy: string = 'time';
  @State private listState: string = 'all';
  @State private sortBy: string = 'recent';
  @State private archivedView: boolean = false;
  @State private folded: string[] = [];

  @State private q: string = '';
  @State private searching: boolean = false;
  @State private wsFilter: string = '';
  @State private wsFilterLabel: string = '';

  @State @Watch('syncSheet') private selectOn: boolean = false;
  @State private selected: string[] = [];
  @State @Watch('syncSheet') private renameOn: boolean = false;
  @State private renameId: string = '';
  @State private renameText: string = '';
  @State @Watch('syncSheet') private machineRenameOn: boolean = false;
  @State private machineRenameId: string = '';
  @State private machineRenameName: string = '';
  @State private machineRenameDefault: string = '';
  @State private machineRenameAddr: string = '';
  @State private machineRenameIsCustom: boolean = false;
  @State private machineRenameOpenSeq: number = 0;
  @State @Watch('syncSheet') private wsSheetOn: boolean = false;
  @State private wsSheetTab: string = 'pick';
  @State @Watch('syncSheet') private headerSheetOn: boolean = false;

  @State private listEntered: boolean = true;
  /** 置顶/取消置顶一镜到底飞升动画中的目标会话 ID，以及列表项平滑变更开关 */
  @State private pinAnimId: string = '';
  @State private listDiffAnim: boolean = false;
  private pinAnimTimer: number = -1;
  private pinStartTimer: number = -1;
  private wave: BloomWaveTracker = new BloomWaveTracker();
  private scroller: Scroller = new Scroller();
  private loadStart: number = 0;
  private slowTimer: number = -1;
  private loadGen: number = 0;
  private backendsGen: number = 0;
  private backendsSyncedAt: number = 0;
  private backendsLastAttemptAt: number = 0;
  private backendsUnsupported: boolean = false;
  private lastMachineSwitchAt: number = 0;
  private rowSig: string = '';
  private poll: number = 0;
  private revealDone: boolean = false;
  private revealFinishAt: number = 0;
  private revealTimer: number = -1;
  private previewFlushTimer: number = -1;
  private backendsFlushTimer: number = -1;
  private rowsFlushTimer: number = -1;
  private coldRevealInFlight: boolean = false;
  private static coldMountDone: boolean = false;

  aboutToAppear(): void {
    const prefs: ListViewPrefs = readListViewPrefs();
    this.groupBy = prefs.groupBy;
    this.listState = prefs.listState;
    this.sortBy = prefs.sortBy;
    const scopeId: string = Machines.activeId();
    readCachedPreviews(scopeId, this.previewTextMap, this.previewCountMap);
    const memBackends: BackendInfo[] = Api.cachedBackends(scopeId);
    this.backends = memBackends.length > 0 ? sanitizeBackendList(memBackends) : readCachedBackends(scopeId, []);

    const isColdFirstMount: boolean = !SessionList.coldMountDone || Motion.isEnterSuppressed();
    SessionList.coldMountDone = true;

    const age: number = Date.now() - this.api.cachedSessionsUpdatedAt();
    if (this.api.cachedSessionsUpdatedAt() > 0 && age < 8000) {
      this.applyFetchedRows(this.api.cachedSessions(), false, scopeId);
      this.loading = false;
      if (isColdFirstMount) {
        this.listEntered = true;
        this.revealDone = true;
      } else {
        this.listEntered = false;
        this.triggerInitialReveal();
      }
    } else {
      const diskRows: SessionRow[] = readCachedSessionRows(scopeId);
      if (diskRows.length > 0) {
        this.loadStart = Date.now();
        this.applyFetchedRows(diskRows, false, scopeId);
        this.loading = false;
        if (isColdFirstMount) {
          // 冷启动已有本地快照时首帧直接呈现完整卡片，杜绝启动屏退场后 28ms 空白底板微闪
          this.listEntered = true;
          this.revealDone = true;
        } else {
          this.listEntered = false;
          this.triggerInitialReveal();
        }
        void this.load(true);
      } else {
        this.listEntered = false;
        void this.load(true);
      }
    }
    void this.loadBackends(true);
    void this.loadRdCapability();

    this.poll = setInterval(() => {
      if (AppStorage.get<boolean>('appFg') === false) {
        return;
      }
      // 每 30 秒刷新一次列表卡片相对时间标签（刚刚 -> 1 分钟前 -> …），防止停留首页时时间凝固
      const tickBucket: number = Math.floor(Date.now() / 30000);
      if (AppStorage.get<number>('clockMinTick') !== tickBucket) {
        AppStorage.setOrCreate('clockMinTick', tickBucket);
      }
      const tab: number | undefined = AppStorage.get<number>('shellTab');
      if (tab !== undefined && tab !== 0) {
        return;
      }
      if (Date.now() - this.api.cachedSessionsUpdatedAt() < 10000 && !this.loading) {
        return;
      }
      void this.pollRows();
    }, 10000);
  }

  private clearTransientTimers(): void {
    if (this.slowTimer !== -1) {
      clearTimeout(this.slowTimer);
      this.slowTimer = -1;
    }
    if (this.revealTimer !== -1) {
      clearTimeout(this.revealTimer);
      this.revealTimer = -1;
    }
    if (this.previewFlushTimer !== -1) {
      clearTimeout(this.previewFlushTimer);
      this.previewFlushTimer = -1;
    }
    if (this.backendsFlushTimer !== -1) {
      clearTimeout(this.backendsFlushTimer);
      this.backendsFlushTimer = -1;
    }
    if (this.rowsFlushTimer !== -1) {
      clearTimeout(this.rowsFlushTimer);
      this.rowsFlushTimer = -1;
    }
    if (this.pinAnimTimer !== -1) {
      clearTimeout(this.pinAnimTimer);
      this.pinAnimTimer = -1;
    }
    if (this.pinStartTimer !== -1) {
      clearTimeout(this.pinStartTimer);
      this.pinStartTimer = -1;
    }
  }

  aboutToDisappear(): void {
    if (this.poll !== 0) {
      clearInterval(this.poll);
      this.poll = 0;
    }
    this.clearTransientTimers();
    AppStorage.setOrCreate('sheetOpen', false);
  }

  private syncSheet(): void {
    AppStorage.setOrCreate('sheetOpen',
      this.selectOn || this.renameOn || this.machineRenameOn || this.wsSheetOn || this.headerSheetOn);
  }

  private onOpenReq(): void {
    const raw: string = this.openReq;
    if (raw === '') {
      return;
    }
    this.openReq = '';
    const cut: number = raw.lastIndexOf('|');
    const id: string = cut > 0 ? raw.substring(0, cut) : raw;
    if (id === '') {
      return;
    }
    Unread.markRead(id);
    const row: SessionRow | undefined = this.allRows.find((r: SessionRow) => r.id === id);
    const p: ChatParam = { id: id, title: row === undefined ? '' : row.title };
    this.stack.pushPathByName('chat', p);
  }

  /**
   * 切换配对电脑时严格隔离并重置会话、工作区筛选、引擎分类胶囊、半模态浮层与在途异步请求，
   * 立即切换为新主机作用域缓存并重拉 /api/sessions 与 /api/backends，彻底消除多设备串机与分类残留。
   */
  private async loadRdCapability(): Promise<void> {
    const epoch: number = this.machineEpoch;
    const scope: string = Machines.activeId();
    if (scope === '') {
      this.rdCapable = false;
      this.rdSyncedAt = 0;
      return;
    }
    try {
      const info = await this.api.info();
      if (epoch !== this.machineEpoch || scope !== Machines.activeId()) {
        return;
      }
      this.rdCapable = info.remoteDesktop === true;
      this.rdSyncedAt = Date.now();
    } catch (_e) {
      if (epoch === this.machineEpoch && scope === Machines.activeId()) {
        this.rdCapable = false;
      }
    }
  }

  private onOnlineChange(): void {
    if (this.online && this.rdSyncedAt === 0 && Machines.activeId() !== '') {
      void this.loadRdCapability();
    }
  }

  private activeFilterSummary(): string {
    const parts: string[] = [];
    if (this.backendFilter !== 'all') {
      let label: string = this.backendFilter;
      for (let i = 0; i < this.backends.length; i++) {
        if (this.backends[i].id === this.backendFilter && this.backends[i].label !== '') {
          label = this.backends[i].label;
          break;
        }
      }
      parts.push('引擎：' + label);
    }
    if (this.wsFilter !== '') {
      parts.push('工作区：' + (this.wsFilterLabel !== '' ? this.wsFilterLabel : this.wsFilter));
    }
    return '当前筛选：' + parts.join(' · ');
  }

  private onMachineEpoch(): void {
    this.lastMachineSwitchAt = Date.now();
    this.loadGen++;
    this.backendsGen++;
    this.backendsSyncedAt = 0;
    this.backendsLastAttemptAt = 0;
    this.backendsUnsupported = false;
    this.coldRevealInFlight = false;
    this.revealFinishAt = 0;
    this.clearTransientTimers();

    this.backendFilter = 'all';
    this.wsFilter = '';
    this.wsFilterLabel = '';
    this.wsOpts = [];
    this.archivedView = false;
    this.q = '';
    this.searching = false;
    this.selectOn = false;
    this.selected = [];
    this.wsSheetOn = false;
    this.renameOn = false;
    this.renameId = '';
    this.renameText = '';
    this.machineRenameOn = false;
    this.pinAnimId = '';
    this.listDiffAnim = false;
    this.err = '';
    this.timedOut = false;
    this.loadSlow = false;
    this.rowSig = '';
    this.previewTextMap.clear();
    this.previewCountMap.clear();

    const scopeId: string = Machines.activeId();
    readCachedPreviews(scopeId, this.previewTextMap, this.previewCountMap);
    const memBackends: BackendInfo[] = Api.cachedBackends(scopeId);
    this.backends = memBackends.length > 0 ? sanitizeBackendList(memBackends) : readCachedBackends(scopeId, []);

    const diskRows: SessionRow[] = readCachedSessionRows(scopeId);
    if (diskRows.length > 0) {
      this.loadStart = Date.now();
      this.applyFetchedRows(diskRows, false, scopeId);
      this.loading = false;
      this.listEntered = true;
      this.revealDone = true;
    } else {
      this.allRows = [];
      this.rows = [];
      this.rowCount = 0;
      this.dataSource.replaceAll([]);
      this.loading = scopeId !== '';
      this.listEntered = true;
      this.revealDone = true;
    }

    this.rdCapable = false;
    this.rdSyncedAt = 0;
    if (scopeId !== '') {
      void this.load(true, true);
      void this.loadBackends(true);
      void this.loadRdCapability();
    }
  }

  private onForegroundProbe(): void {
    if (Machines.activeId() === '') {
      return;
    }
    void this.loadBackends(false);
    void this.loadRdCapability();
  }

  private onListDirty(): void {
    if (Date.now() - this.lastMachineSwitchAt < 180) {
      return;
    }
    if (!this.loading) {
      void this.load(true);
    }
    void this.loadBackends(false);
  }

  private onSharedSessions(): void {
    if (this.sharedSessionsTick <= 0 || this.api.cachedSessionsUpdatedAt() <= 0 ||
      this.renameOn || this.machineRenameOn || this.creating) {
      return;
    }
    this.timedOut = false;
    this.err = '';
    const scopeId: string = Machines.activeId();
    if (this.backendsSyncedAt === 0 && !this.backendsUnsupported) {
      void this.loadBackends(false, BACKEND_RETRY_UNSYNCED_INTERVAL_MS);
    }
    if (this.rdSyncedAt === 0 && scopeId !== '') {
      void this.loadRdCapability();
    }
    if (this.loading) {
      void this.finishColdApply(this.api.cachedSessions(), false, this.machineEpoch, scopeId);
      return;
    }
    this.scheduleApplyFetchedAfterReveal(this.api.cachedSessions(), false, this.machineEpoch, scopeId);
    this.triggerInitialReveal();
  }

  private onMarksVer(): void {
    if (this.marksVer >= 0) {
      this.rebuildModels();
    }
  }

  private openFirstUnread(): void {
    Haptics.tap();
    const pool: SessionRow[] = this.archivedView ? this.allRows : this.rows;
    let target: SessionRow | undefined = pool.find((r: SessionRow) => r.archived !== true && Unread.has(r.id));
    if (target === undefined) {
      target = this.allRows.find((r: SessionRow) => Unread.has(r.id));
    }
    if (target !== undefined) {
      Unread.markRead(target.id);
      const p: ChatParam = { id: target.id, title: target.title };
      this.stack.pushPathByName('chat', p);
      return;
    }
    const ids: string[] = Unread.ids();
    if (ids.length > 0) {
      Unread.markRead(ids[0]);
      const p: ChatParam = { id: ids[0], title: '' };
      this.stack.pushPathByName('chat', p);
    } else {
      Unread.clearAll();
    }
  }

  private clearAllUnread(): void {
    Haptics.tap();
    Unread.clearAll();
    Toast.ok('已全部标为已读');
  }

  private triggerInitialReveal(): void {
    if (this.revealDone || this.loading) {
      return;
    }
    this.revealDone = true;
    if (this.rowCount === 0 || !Motion.isFlagship(this.motionMode)) {
      this.listEntered = true;
      this.revealFinishAt = 0;
      return;
    }
    const visN: number = this.rowCount > 14 ? 14 : this.rowCount;
    this.revealFinishAt = Date.now() + Motion.bloomTotalMsBySpan(
      this.wave.maxVisibleSpan(visN * Motion.BLOOM_FALLBACK_STEP_VP), 20);
    if (this.revealTimer !== -1) {
      clearTimeout(this.revealTimer);
    }
    this.revealTimer = setTimeout(() => {
      this.revealTimer = -1;
      this.listEntered = true;
    }, 28);
  }

  private scheduleRebuildAfterReveal(): void {
    const remain: number = this.revealFinishAt - Date.now();
    if (remain <= 0) {
      this.rebuildModels();
      return;
    }
    if (this.previewFlushTimer !== -1) {
      clearTimeout(this.previewFlushTimer);
    }
    this.previewFlushTimer = setTimeout(() => {
      this.previewFlushTimer = -1;
      this.rebuildModels();
    }, remain + 24);
  }

  private orderedActiveIds(fetched: SessionRow[], limit: number): string[] {
    const active: SessionRow[] = fetched.filter((r: SessionRow) => r.archived !== true);
    active.sort((a: SessionRow, b: SessionRow) => {
      const pa: number = a.pinned === true ? 0 : 1;
      const pb: number = b.pinned === true ? 0 : 1;
      if (pa !== pb) {
        return pa - pb;
      }
      return b.updatedAt - a.updatedAt;
    });
    const ids: string[] = [];
    for (let i = 0; i < active.length && ids.length < limit; i++) {
      const id: string = active[i].id;
      if (id !== '' && ids.indexOf(id) < 0) {
        ids.push(id);
      }
    }
    return ids;
  }

  private async prefetchInitialPreviews(
    fetched: SessionRow[],
    timeoutMs: number,
    reqEpoch: number,
    reqScope: string
  ): Promise<void> {
    const ordered: string[] = this.orderedActiveIds(fetched, 24);
    if (ordered.length === 0) {
      return;
    }
    const topCheck: number = ordered.length < 12 ? ordered.length : 12;
    let missingTop: number = 0;
    for (let i = 0; i < topCheck; i++) {
      if (!this.previewTextMap.has(ordered[i])) {
        missingTop++;
      }
    }
    if (missingTop === 0) {
      return;
    }
    const ids: string[] = [];
    for (let i = 0; i < ordered.length; i++) {
      if (!this.previewTextMap.has(ordered[i])) {
        ids.push(ordered[i]);
      }
    }
    if (ids.length === 0) {
      return;
    }
    let timer: number = -1;
    const timeoutPromise: Promise<PreviewRow[]> = new Promise<PreviewRow[]>((resolve) => {
      timer = setTimeout(() => {
        timer = -1;
        resolve([]);
      }, timeoutMs);
    });
    const fetchPromise: Promise<PreviewRow[]> = this.api.previews(ids).catch((): PreviewRow[] => []);
    try {
      const got: PreviewRow[] = await Promise.race([fetchPromise, timeoutPromise]);
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      for (let i = 0; i < got.length; i++) {
        const clean: string = plainPreview(got[i].preview);
        const cnt: number = got[i].count === undefined ? 0 : got[i].count;
        this.previewTextMap.set(got[i].id, clean);
        this.previewCountMap.set(got[i].id, cnt);
      }
      if (got.length > 0) {
        writeCachedPreviews(reqScope, this.previewTextMap, this.previewCountMap, this.orderedActiveIds(fetched, 80));
      }
    } catch (e) {
    } finally {
      if (timer !== -1) {
        clearTimeout(timer);
        timer = -1;
      }
    }
  }

  private async finishColdApply(
    fetched: SessionRow[],
    clearSig: boolean,
    reqEpoch: number = this.machineEpoch,
    reqScope: string = Machines.activeId()
  ): Promise<void> {
    if (!this.loading || this.coldRevealInFlight) {
      return;
    }
    this.coldRevealInFlight = true;
    try {
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      for (let i = 0; i < fetched.length; i++) {
        const r: SessionRow = fetched[i];
        if (r.preview !== undefined && r.preview !== '' && !this.previewTextMap.has(r.id)) {
          this.previewTextMap.set(r.id, plainPreview(r.preview));
        }
      }
      const timeoutMs: number = this.api.onWan() ? 1400 : 800;
      await this.prefetchInitialPreviews(fetched, timeoutMs, reqEpoch, reqScope);
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      if (clearSig) {
        this.rowSig = '';
      }
      this.applyFetchedRows(fetched, false, reqScope);
      this.loading = false;
      this.loadSlow = false;
      if (this.slowTimer !== -1) {
        clearTimeout(this.slowTimer);
        this.slowTimer = -1;
      }
      this.triggerInitialReveal();
    } finally {
      this.coldRevealInFlight = false;
    }
  }

  private scheduleApplyFetchedAfterReveal(
    fetched: SessionRow[],
    clearSig: boolean,
    reqEpoch: number = this.machineEpoch,
    reqScope: string = Machines.activeId()
  ): void {
    const remain: number = this.revealFinishAt - Date.now();
    if (remain <= 0) {
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      if (clearSig) {
        this.rowSig = '';
      }
      this.applyFetchedRows(fetched, false, reqScope);
      return;
    }
    if (this.rowsFlushTimer !== -1) {
      clearTimeout(this.rowsFlushTimer);
    }
    this.rowsFlushTimer = setTimeout(() => {
      this.rowsFlushTimer = -1;
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      if (clearSig) {
        this.rowSig = '';
      }
      this.applyFetchedRows(fetched, false, reqScope);
    }, remain + 28);
  }

  private applyFetchedRows(
    fetchedRaw: SessionRow[],
    animatedDiff: boolean = false,
    scopeId: string = Machines.activeId()
  ): void {
    const fetched: SessionRow[] = sanitizeSessionRows(fetchedRaw);
    const sig: string = sigOfSessionRows(fetched) + '|arch=' + (this.archivedView ? '1' : '0');
    this.allRows = fetched;
    if (!this.archivedView && fetched.length > 0) {
      writeCachedSessionRows(scopeId, fetched);
    }
    // 自愈校准：活跃列表出现未收录外部引擎会话时快速补拉；若本轮尚未成功拉通 /api/backends 则按退避间隔自愈
    if (!this.archivedView && hasUnlistedExternalSession(fetched, this.backends)) {
      void this.loadBackends(false, BACKEND_HEAL_MIN_INTERVAL_MS);
    } else if (this.backendsSyncedAt === 0 && !this.backendsUnsupported) {
      void this.loadBackends(false, BACKEND_RETRY_UNSYNCED_INTERVAL_MS);
    }
    if (sig === this.rowSig && !this.loading) {
      return;
    }
    this.rowSig = sig;
    const want: boolean = this.archivedView;
    const filtered: SessionRow[] = fetched.filter((r: SessionRow) => (r.archived === true) === want);
    filtered.sort((a: SessionRow, b: SessionRow) => b.updatedAt - a.updatedAt);
    this.rows = filtered;
    const wsRes: WsBuildResult = buildWsOptions(filtered, this.wsFilter);
    this.wsOpts = wsRes.opts;
    this.wsFilterLabel = wsRes.filterLabel;
    this.applyListState(false);
    this.rebuildModels(animatedDiff);
    if (!animatedDiff) {
      void this.loadPreviews();
    }
  }

  private async pollRows(): Promise<void> {
    if (this.loading) {
      const limitMs: number = this.api.onWan() ? 18000 : 10000;
      if (Date.now() - this.loadStart < limitMs) {
        return;
      }
      this.loading = false;
      this.loadSlow = false;
      this.timedOut = true;
    }
    if (this.renameOn || this.machineRenameOn || this.creating) {
      return;
    }
    const reqEpoch: number = this.machineEpoch;
    const reqRebaseGen: number = this.api.currentRebaseGen();
    const reqScope: string = Machines.activeId();
    try {
      const fetched: SessionRow[] = await this.api.sessions();
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      this.api.cacheSessions(fetched, reqRebaseGen);
      this.timedOut = false;
      this.applyFetchedRows(fetched, false, reqScope);
    } catch (e) {
    }
  }

  private async load(forceNetwork: boolean = true, clearSig: boolean = false): Promise<void> {
    const reqEpoch: number = this.machineEpoch;
    const reqRebaseGen: number = this.api.currentRebaseGen();
    const reqScope: string = Machines.activeId();
    if (!forceNetwork) {
      const age: number = Date.now() - this.api.cachedSessionsUpdatedAt();
      if (this.api.cachedSessionsUpdatedAt() > 0 && age < 6000) {
        this.err = '';
        this.timedOut = false;
        this.applyFetchedRows(this.api.cachedSessions(), false, reqScope);
        this.loading = false;
        this.loadSlow = false;
        this.triggerInitialReveal();
        return;
      }
    }
    this.loadGen++;
    const gen: number = this.loadGen;
    this.loadStart = Date.now();
    if (this.slowTimer !== -1) {
      clearTimeout(this.slowTimer);
    }
    this.slowTimer = setTimeout(() => {
      this.slowTimer = -1;
      if (gen === this.loadGen && reqEpoch === this.machineEpoch) {
        this.loadSlow = true;
      }
    }, 6000);

    try {
      this.err = '';
      const fetched: SessionRow[] = await this.api.sessions();
      if (gen !== this.loadGen || reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      this.api.cacheSessions(fetched, reqRebaseGen);
      this.timedOut = false;
      if (this.loading) {
        await this.finishColdApply(fetched, clearSig, reqEpoch, reqScope);
      } else {
        this.scheduleApplyFetchedAfterReveal(fetched, clearSig, reqEpoch, reqScope);
      }
    } catch (e) {
      if (gen !== this.loadGen || reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      this.err = (e as Error).message;
    } finally {
      if (gen === this.loadGen && reqEpoch === this.machineEpoch && this.loading && !this.coldRevealInFlight) {
        this.loading = false;
        this.loadSlow = false;
        if (this.slowTimer !== -1) {
          clearTimeout(this.slowTimer);
          this.slowTimer = -1;
        }
        this.triggerInitialReveal();
      }
    }
  }

  private async loadPreviews(): Promise<void> {
    const reqEpoch: number = this.machineEpoch;
    const reqScope: string = Machines.activeId();
    try {
      const ids: string[] = [];
      const total: number = this.dataSource.totalCount();
      for (let i = 0; i < total && ids.length < 60; i++) {
        const m: RowModel = this.dataSource.getData(i);
        if (m.kind === 'row' && ids.indexOf(m.row.id) < 0) {
          ids.push(m.row.id);
        }
      }
      if (ids.length === 0) {
        return;
      }
      const got: PreviewRow[] = await this.api.previews(ids);
      if (reqEpoch !== this.machineEpoch || reqScope !== Machines.activeId()) {
        return;
      }
      let changed: boolean = false;
      for (let i = 0; i < got.length; i++) {
        const clean: string = plainPreview(got[i].preview);
        const cnt: number = got[i].count === undefined ? 0 : got[i].count;
        if (this.previewTextMap.get(got[i].id) !== clean || this.previewCountMap.get(got[i].id) !== cnt) {
          this.previewTextMap.set(got[i].id, clean);
          this.previewCountMap.set(got[i].id, cnt);
          changed = true;
        }
      }
      if (changed) {
        writeCachedPreviews(reqScope, this.previewTextMap, this.previewCountMap, this.orderedActiveIds(this.allRows, 80));
        this.scheduleRebuildAfterReveal();
      }
    } catch (e) {
    }
  }

  private onBackendsDirty(): void {
    void this.loadBackends(true);
    void this.load(true);
  }

  private applyBackendsList(list: BackendInfo[]): void {
    const clean: BackendInfo[] = sanitizeBackendList(list);
    this.backends = clean;
    const nextFilter: string = reconcileBackendFilter(this.backendFilter, clean);
    if (nextFilter !== this.backendFilter) {
      this.backendFilter = nextFilter;
      this.rebuildModels();
    }
  }

  private async loadBackends(
    force: boolean = false,
    minIntervalMs: number = BACKEND_SYNC_MIN_INTERVAL_MS
  ): Promise<void> {
    const now: number = Date.now();
    if (!shouldAttemptBackendSync(
      this.backendsSyncedAt,
      this.backendsLastAttemptAt,
      now,
      minIntervalMs,
      force,
      this.backendsUnsupported
    )) {
      return;
    }
    const reqEpoch: number = this.machineEpoch;
    const reqScope: string = Machines.activeId();
    if (reqScope === '') {
      return;
    }
    this.backendsLastAttemptAt = now;
    const gen: number = ++this.backendsGen;
    try {
      const list: BackendInfo[] = await this.api.backends(false);
      if (isStaleBackendResponse(reqEpoch, this.machineEpoch, gen, this.backendsGen, reqScope, Machines.activeId())) {
        return;
      }
      this.backendsUnsupported = false;
      this.backendsSyncedAt = Date.now();
      const remain: number = this.revealFinishAt - Date.now();
      if (this.backends.length === 0 && remain > 0) {
        if (this.backendsFlushTimer !== -1) {
          clearTimeout(this.backendsFlushTimer);
        }
        this.backendsFlushTimer = setTimeout(() => {
          this.backendsFlushTimer = -1;
          if (isStaleBackendResponse(reqEpoch, this.machineEpoch, gen, this.backendsGen, reqScope, Machines.activeId())) {
            return;
          }
          this.applyBackendsList(list);
        }, remain + 24);
        return;
      }
      this.applyBackendsList(list);
    } catch (e) {
      if (isStaleBackendResponse(reqEpoch, this.machineEpoch, gen, this.backendsGen, reqScope, Machines.activeId())) {
        return;
      }
      const msg: string = (e as Error).message ?? '';
      if (msg.indexOf('HTTP 404') >= 0 || msg.indexOf('404') >= 0) {
        this.backendsUnsupported = true;
      }
    }
  }

  private enabledBackends(): BackendInfo[] {
    return selectEnabledBackends(this.backends);
  }

  private capsForRow(r: SessionRow): BackendCapabilities {
    const bid: string = (r.backend !== undefined && r.backend !== '') ? r.backend : backendIdOfSession(r.id);
    for (let i = 0; i < this.backends.length; i++) {
      if (this.backends[i].id === bid && this.backends[i].capabilities !== undefined) {
        return this.backends[i].capabilities;
      }
    }
    return defaultBackendCapabilities(bid);
  }

  private rebuildModels(animatedDiff: boolean = false): void {
    let previewUpdated: boolean = false;
    for (let i = 0; i < this.rows.length; i++) {
      const r: SessionRow = this.rows[i];
      if (r.preview !== undefined && r.preview !== '') {
        const clean: string = plainPreview(r.preview);
        if (clean !== '' && this.previewTextMap.get(r.id) !== clean) {
          this.previewTextMap.set(r.id, clean);
          previewUpdated = true;
        }
      }
    }
    if (previewUpdated) {
      writeCachedPreviews(
        Machines.activeId(),
        this.previewTextMap,
        this.previewCountMap,
        this.orderedActiveIds(this.allRows, 80)
      );
    }
    const filtered: SessionRow[] = this.backendFilter === 'all'
      ? this.rows
      : this.rows.filter((r: SessionRow): boolean => {
          const bid: string = (r.backend !== undefined && r.backend !== '') ? r.backend : backendIdOfSession(r.id);
          return bid === this.backendFilter;
        });
    const out: RowModel[] = buildSessionRowModels(
      filtered, this.q, this.wsFilter, this.sortBy, this.groupBy,
      this.archivedView, this.folded, this.selectOn, this.selected,
      this.previewTextMap, this.previewCountMap
    );
    this.rowCount = out.length;
    if (animatedDiff) {
      this.dataSource.replaceWithDiff(out);
    } else {
      this.dataSource.replaceAll(out);
    }
  }

  private applyListState(rebuild: boolean = true): void {
    if (this.listState === 'all') {
      this.folded = [];
    } else {
      const labels: string[] = collectGroupLabels(this.rows, this.groupBy, this.archivedView);
      this.folded = this.listState === 'none' ? labels : (labels.length > 1 ? labels.slice(1) : []);
    }
    if (rebuild) {
      this.rebuildModels();
    }
  }

  private isFolded(label: string): boolean {
    return this.folded.indexOf(label) >= 0;
  }

  private toggleFold(label: string): void {
    Haptics.tap();
    this.folded = this.isFolded(label)
      ? this.folded.filter((s: string) => s !== label)
      : this.folded.concat([label]);
    this.rebuildModels();
  }

  private setArchivedMode(want: boolean): void {
    if (this.archivedView === want) {
      return;
    }
    Haptics.tap();
    this.selectOn = false;
    this.selected = [];
    this.archivedView = want;
    this.rowSig = '';
    if (this.allRows.length > 0) {
      this.applyFetchedRows(this.allRows);
    } else {
      this.loading = true;
    }
    void this.load(true);
  }

  private async newSessionIn(dir: string, backend: string = 'dsh'): Promise<void> {
    if (this.creating) {
      return;
    }
    this.creating = true;
    try {
      const fallbackDir: string = resolveBaseCwd(this.wsOpts, this.wsFilter, this.allRows);
      const cwd: string = dir !== '' ? tidyCwd(dir) : fallbackDir;
      const targetBackend: string = backend !== '' ? backend : 'dsh';
      const id: string = await this.api.createSession(cwd, targetBackend);
      this.wsSheetOn = false;
      if (cwd !== '' && !this.archivedView && this.wsFilter !== '') {
        this.wsFilter = normCwdKey(cwd);
      }
      const bLabel: string = targetBackend !== 'dsh' ? (backendLabelOf(targetBackend) + ' ') : '';
      Toast.ok(cwd !== '' ? ('已在「' + wsLeafName(cwd) + '」新建 ' + bLabel + '会话') : ('已新建 ' + bLabel + '会话'));
      void this.load(true);
      if (id !== '') {
        const p: ChatParam = { id: id, title: targetBackend !== 'dsh' ? (backendLabelOf(targetBackend) + ' 新会话') : '新会话' };
        this.stack.pushPathByName('chat', p);
      }
    } catch (e) {
      Toast.err('新建失败：' + (e as Error).message);
    } finally {
      this.creating = false;
    }
  }

  /**
   * 统一执行置顶 / 取消置顶 / 归档 / 删除后的平滑弹簧重排：
   * 先在首帧给目标卡片挂上 geometryTransition 锚点，再于下一帧在 unifiedElastic 弹簧动画内派发
   * LazyForEach 增量增删，实现卡片顺滑飞升置顶与邻卡弹性让位。
   */
  private applyListMutationAnimated(nextAll: SessionRow[], flySessionId: string, scrollTopAfter: boolean): void {
    if (this.pinStartTimer !== -1) {
      clearTimeout(this.pinStartTimer);
      this.pinStartTimer = -1;
    }
    if (this.pinAnimTimer !== -1) {
      clearTimeout(this.pinAnimTimer);
      this.pinAnimTimer = -1;
    }
    this.pinAnimId = flySessionId;
    this.listDiffAnim = true;
    const commit = (): void => {
      try {
        this.getUIContext().animateTo(
          flySessionId !== '' ? Motion.baseElastic() : Motion.flagshipSpring(),
          () => {
            this.api.cacheSessions(nextAll);
            this.rowSig = '';
            this.applyFetchedRows(nextAll, true);
          }
        );
      } catch (_e) {
        this.rowSig = '';
        this.applyFetchedRows(nextAll);
      }
      if (scrollTopAfter) {
        try {
          const curY: number = this.scroller.currentOffset()?.yOffset ?? 0;
          if (curY > 72) {
            this.scroller.scrollTo({
              xOffset: 0,
              yOffset: 0,
              animation: {
                duration: 420,
                curve: Motion.unifiedElasticScroll,
                canOverScroll: false
              }
            });
          }
        } catch (_e) {
        }
      }
      this.pinAnimTimer = setTimeout(() => {
        this.pinAnimTimer = -1;
        this.pinAnimId = '';
        this.listDiffAnim = false;
      }, 560);
    };
    if (flySessionId !== '') {
      // 预留 16ms 让当前位置的卡片先完成 geometryTransition ID 绑定，再同步迁移到置顶/原位实现一镜到底飞升
      this.pinStartTimer = setTimeout(() => {
        this.pinStartTimer = -1;
        commit();
      }, 16);
    } else {
      commit();
    }
  }

  private async doPin(r: SessionRow): Promise<void> {
    const want: boolean = r.pinned !== true;
    Haptics.soft();
    try {
      await this.api.pin(r.id, want);
      const nextAll: SessionRow[] = this.allRows.map((x: SessionRow): SessionRow => {
        if (x.id !== r.id) {
          return x;
        }
        return {
          id: x.id, title: x.title, updatedAt: x.updatedAt, cwd: x.cwd,
          running: x.running, asking: x.asking, archived: x.archived,
          pinned: want, agents: x.agents, model: x.model, context: x.context,
          plan: x.plan, backend: x.backend, preview: x.preview
        };
      });
      this.applyListMutationAnimated(nextAll, r.id, want);
      Toast.ok(want ? '已置顶' : '已取消置顶');
    } catch (e) {
      Toast.err((want ? '置顶失败：' : '取消失败：') + (e as Error).message);
    }
  }

  private async doArchiveOrRestore(r: SessionRow, restore: boolean): Promise<void> {
    Haptics.soft();
    try {
      if (restore) {
        await this.api.unarchive(r.id);
      } else {
        await this.api.archive(r.id);
        Unread.markRead(r.id);
      }
      const nextAll: SessionRow[] = this.allRows.map((x: SessionRow): SessionRow => {
        if (x.id !== r.id) {
          return x;
        }
        return {
          id: x.id, title: x.title, updatedAt: x.updatedAt, cwd: x.cwd,
          running: x.running, asking: x.asking, archived: !restore,
          pinned: x.pinned, agents: x.agents, model: x.model, context: x.context,
          plan: x.plan, backend: x.backend, preview: x.preview
        };
      });
      this.applyListMutationAnimated(nextAll, '', false);
      Toast.ok((restore ? '已恢复「' : '已归档「') + (r.title === '' ? '(untitled)' : r.title) + '」');
    } catch (e) {
      Toast.err((restore ? '恢复失败：' : '归档失败：') + (e as Error).message);
    }
  }

  private async doFork(r: SessionRow): Promise<void> {
    Haptics.soft();
    try {
      const id: string = await this.api.fork(r.id);
      if (id === '') {
        Toast.err('分叉失败');
        return;
      }
      Toast.ok('已分叉「' + (r.title === '' ? '(untitled)' : r.title) + '」');
      void this.load(true);
    } catch (e) {
      Toast.err('分叉失败：' + (e as Error).message);
    }
  }

  private async doRename(nextTitle: string): Promise<void> {
    const title: string = nextTitle.trim();
    if (title === '') {
      Toast.err('标题不能为空');
      return;
    }
    try {
      await this.api.rename(this.renameId, title);
      this.renameOn = false;
      Toast.ok('已重命名');
      void this.load(true);
    } catch (e) {
      Toast.err('重命名失败：' + (e as Error).message);
    }
  }

  private async doDelete(r: SessionRow): Promise<void> {
    Haptics.soft();
    try {
      const ok: boolean = await this.api.deleteSession(r.id);
      if (!ok) {
        Toast.err('删除失败');
        return;
      }
      Unread.markRead(r.id);
      const nextAll: SessionRow[] = this.allRows.filter((x: SessionRow): boolean => x.id !== r.id);
      this.applyListMutationAnimated(nextAll, '', false);
      Toast.ok('已删除「' + (r.title === '' ? '(untitled)' : r.title) + '」');
    } catch (e) {
      Toast.err('删除失败：' + (e as Error).message);
    }
  }

  private enterSelect(initialId: string = ''): void {
    Haptics.tap();
    this.selectOn = true;
    this.selected = initialId !== '' ? [initialId] : [];
    this.rebuildModels();
  }

  private exitSelect(): void {
    Haptics.soft();
    this.selectOn = false;
    this.selected = [];
    this.rebuildModels();
  }

  private toggleOne(id: string): void {
    Haptics.tap();
    const at: number = this.selected.indexOf(id);
    if (at >= 0) {
      const next: string[] = this.selected.slice();
      next.splice(at, 1);
      this.selected = next;
    } else {
      this.selected = this.selected.concat([id]);
    }
    this.rebuildModels();
  }

  private selectAllVisible(): void {
    Haptics.tap();
    const ids: string[] = [];
    const total: number = this.dataSource.totalCount();
    for (let i = 0; i < total; i++) {
      const m: RowModel = this.dataSource.getData(i);
      if (m.kind === 'row') {
        ids.push(m.row.id);
      }
    }
    this.selected = (ids.length > 0 && this.selected.length === ids.length) ? [] : ids;
    this.rebuildModels();
  }

  private async batchArchiveOrRestore(): Promise<void> {
    if (this.selected.length === 0) {
      return;
    }
    const ids: string[] = this.selected.slice();
    const restore: boolean = this.archivedView;
    Haptics.tap();
    let ok: number = 0;
    for (let i = 0; i < ids.length; i++) {
      try {
        const done: boolean = restore ? await this.api.unarchive(ids[i]) : await this.api.archive(ids[i]);
        if (done) {
          if (!restore) {
            Unread.markRead(ids[i]);
          }
          ok++;
        }
      } catch (e) {
      }
    }
    this.exitSelect();
    Toast.ok((restore ? '已恢复 ' : '已归档 ') + String(ok) + ' 个会话');
    await this.load(true);
  }

  private onEmptyAction(): void {
    Haptics.tap();
    if (this.q.trim() !== '') {
      this.q = '';
      this.searching = false;
      this.rebuildModels();
    } else if (this.timedOut) {
      this.timedOut = false;
      this.loading = true;
      void this.load(true, true);
    } else if (this.archivedView) {
      this.setArchivedMode(false);
    } else if (this.rows.length > 0 && this.backendFilter !== 'all') {
      this.backendFilter = 'all';
      this.rebuildModels();
    } else if (this.rows.length > 0 && this.wsFilter !== '') {
      this.wsFilter = '';
      this.wsFilterLabel = '';
      this.rebuildModels();
      void this.loadPreviews();
    }
  }

  @Builder
  private swipeActions(r: SessionRow) {
    Row({ space: 8 }) {
      if (!this.archivedView) {
        Column({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.pin_fill'))
            .fontSize(17)
            .fontColor(['#FFFFFF'])
            .rotate({ angle: r.pinned === true ? 45 : 0 })
          Text(r.pinned === true ? '取消置顶' : '置顶')
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .maxLines(1)
        }
        .width(68)
        .height(74)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .borderRadius(Tokens.rRow)
        .backgroundColor(Tokens.accent)
        .border({ width: 0.5, color: '#33FFFFFF' })
        .shadow({ radius: 10, color: Tokens.accentGlow, offsetY: 2 })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
        .onClick(() => {
          Haptics.pinFly();
          void this.doPin(r);
        })
      }

      Column({ space: 5 }) {
        SymbolGlyph(this.archivedView ? $r('sys.symbol.arrow_clockwise') : $r('sys.symbol.externaldrive_fill'))
          .fontSize(17)
          .fontColor(['#FFFFFF'])
        Text(this.archivedView ? '恢复' : '归档')
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .maxLines(1)
      }
      .width(68)
      .height(74)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .borderRadius(Tokens.rRow)
      .backgroundColor(this.archivedView ? Tokens.accentStrong : Tokens.err)
      .border({ width: 0.5, color: '#33FFFFFF' })
      .shadow({ radius: 10, color: this.archivedView ? Tokens.accentGlow : '#40D4380D', offsetY: 2 })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
      .onClick(() => {
        Haptics.swipeTick();
        void this.doArchiveOrRestore(r, this.archivedView);
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 10, right: 2 })
  }

  private openActiveMachineRename(): void {
    const cur: Machine | null = Machines.active();
    if (cur === null) {
      return;
    }
    this.machineRenameId = cur.id;
    this.machineRenameName = cur.name;
    this.machineRenameDefault = Machines.defaultNameOf(cur);
    this.machineRenameAddr = Machines.primaryAddressOf(cur);
    this.machineRenameIsCustom = cur.customName === true;
    this.machineRenameOpenSeq += 1;
    this.machineRenameOn = true;
  }

  @Builder
  private machineRenameSheetBody() {
    MachineRenameSheet({
      machineId: this.machineRenameId,
      initialName: this.machineRenameName,
      openSeq: this.machineRenameOpenSeq,
      defaultName: this.machineRenameDefault,
      primaryAddr: this.machineRenameAddr,
      isCustom: this.machineRenameIsCustom,
      onCancel: () => {
        this.machineRenameOn = false;
      },
      onConfirm: (nextName: string) => {
        if (Machines.rename(this.machineRenameId, nextName)) {
          this.machineRenameOn = false;
          Toast.ok('已更新设备名称');
        }
      },
      onResetDefault: () => {
        if (Machines.resetName(this.machineRenameId) !== '') {
          this.machineRenameOn = false;
          Toast.ok('已恢复默认名称');
        }
      }
    })
  }

  @Builder
  private renameSheetBody() {
    SessionRenameSheet({
      initialTitle: this.renameText,
      onCancel: () => { this.renameOn = false; },
      onConfirm: (nextTitle: string) => { void this.doRename(nextTitle); }
    })
  }

  @Builder
  private wsSheetBody() {
    WorkspaceSheet({
      api: this.api,
      initialTab: this.wsSheetTab,
      wsChoices: collectRecentWsChoices(resolveBaseCwd(this.wsOpts, this.wsFilter, this.allRows), this.allRows),
      defaultDir: resolveBaseCwd(this.wsOpts, this.wsFilter, this.allRows),
      creating: this.creating,
      enabledBackends: this.enabledBackends(),
      onClose: () => { this.wsSheetOn = false; },
      onCreateInDir: (cwd: string, backend: string) => { void this.newSessionIn(cwd, backend); }
    })
  }

  @Builder
  private refreshArea() {
    Row({ space: 8 }) {
      if (this.refreshing || this.pullState === RefreshStatus.Drag || this.pullState === RefreshStatus.OverDrag) {
        LoadingProgress().width(20).height(20).color(Tokens.dim2)
        Text(this.refreshing ? '正在刷新' : '松开刷新').fontSize(Tokens.fsFoot).fontColor(Tokens.dim2)
      }
    }
    .width('100%').translate({ y: this.topInset + 70 }).justifyContent(FlexAlign.Center)
  }

  @Builder
  private headerBlock() {
    SessionHeaderBar({
      wsOpts: this.wsOpts,
      wsFilter: this.wsFilter,
      archivedView: this.archivedView,
      groupBy: this.groupBy,
      sortBy: this.sortBy,
      listState: this.listState,
      searching: this.searching,
      q: this.q,
      rdCapable: this.rdCapable,
      backends: this.backends,
      backendFilter: this.backendFilter,
      onSearchingChange: (v: boolean) => { this.searching = v; },
      onQueryChange: (v: string) => { this.q = v; this.rebuildModels(); },
      onSheetActiveChange: (active: boolean) => { this.headerSheetOn = active; },
      onPickWs: (o: WsOpt) => {
        this.wsFilter = o.id;
        this.wsFilterLabel = o.id === '' ? '' : o.name;
        this.rebuildModels();
        void this.loadPreviews();
      },
      onOpenNewWs: () => {
        this.wsSheetTab = 'browse';
        this.wsSheetOn = true;
        void this.loadBackends(false, BACKEND_HEAL_MIN_INTERVAL_MS);
      },
      onExitArchived: () => { this.setArchivedMode(false); },
      onPickMachine: (id: string) => { this.onPickMachine(id); },
      onRenameActiveMachine: () => { this.openActiveMachineRename(); },
      onOpenRemoteDesktop: () => { this.stack.pushPathByName('remote_desktop', null); },
      onSelectGroupBy: (g: string) => {
        Haptics.tap(); this.groupBy = g;
        writeListViewPrefs(this.groupBy, this.listState, this.sortBy); this.applyListState();
      },
      onSelectSortBy: (sb: string) => {
        Haptics.tap(); this.sortBy = sb;
        writeListViewPrefs(this.groupBy, this.listState, this.sortBy); this.applyListState();
      },
      onSetArchived: (want: boolean) => { this.setArchivedMode(want); },
      onSelectListState: (st: string) => {
        Haptics.tap(); this.listState = st;
        writeListViewPrefs(this.groupBy, this.listState, this.sortBy); this.applyListState();
      },
      onEnterSelect: () => { this.enterSelect(); },
      onPickBackend: (id: string) => {
        Haptics.tap();
        this.backendFilter = id;
        this.rebuildModels();
      },
      onMarkAllRead: () => {
        Unread.clearAll();
        Marks.clearAll();
        Toast.ok('已全部标为已读');
      }
    })
  }

  private hdsTitle(): HdsNavigationTitleBarOptions {
    const stack: CustomBuilder = (): void => { this.headerBlock(); };
    return buildTransparentHdsTitle(stack);
  }

  build() {
    HdsNavigation() {
      Stack({ alignContent: Alignment.Top }) {
      Column() {
        if (this.loading) {
          Column() {
            SessionLoadingBox({
              loadSlow: this.loadSlow,
              onRetry: () => {
                this.loading = true;
                this.loadSlow = false;
                void this.load(true, true);
              }
            })
          }
          .width('100%')
          .constraintSize({ maxWidth: 760 })
        } else if (this.err !== '') {
          Column() {
            EmptyState({
              icon: $r('app.media.ic_set_pc'),
              title: '读取会话失败',
              hint: Api.kind(this.err) === 'net'
                ? (this.err + '\n电脑可能更换了地址，可前往「设置 -> 连接」修改地址或重新扫码配对')
                : this.err,
              action: '重试',
              onAction: () => {
                this.loading = true;
                void this.load(true, true);
              }
            })
          }
          .width('100%')
          .constraintSize({ maxWidth: 760 })
          .padding({
            top: this.topInset + 76,
            left: this.wideScreen ? 28 : 16,
            right: this.wideScreen ? 28 : 16
          })
        } else {
          Refresh({ refreshing: $$this.refreshing, builder: this.refreshArea() }) {
            List({ space: 8, scroller: this.scroller }) {
              ListItem() {
                Row().width('100%').height(this.topInset + 72)
              }

              if (!this.online) {
                ListItem() {
                  Row() {
                    Text('当前离线').fontSize(Tokens.fsFoot).fontWeight(FontWeight.Medium).fontColor(Tokens.err)
                    Text('消息会暂存在手机，网络恢复后可在聊天页重发')
                      .fontSize(Tokens.fsFoot).fontColor(Tokens.dim).margin({ left: 8 }).layoutWeight(1)
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .width('100%').padding({ left: 14, right: 14, top: 9, bottom: 9 })
                  .backgroundColor(this.themeDark ? '#1FFF5C5C' : '#12FF3B30')
                  .borderRadius(Tokens.rMd).alignItems(VerticalAlign.Center)
                }
              }

              if (this.archivedView) {
                ListItem() {
                  Row() {
                    Text('正在查看已归档会话').fontSize(Tokens.fsFoot).fontColor(Tokens.accent).layoutWeight(1)
                    Text('返回正常列表')
                      .fontSize(Tokens.fsFoot).fontWeight(FontWeight.Medium).fontColor(Tokens.accent)
                      .onClick(() => { this.setArchivedMode(false); })
                  }
                  .width('100%').padding({ left: 14, right: 14, top: 9, bottom: 9 })
                  .backgroundColor(Tokens.accentSoft).borderRadius(Tokens.rMd)
                }
              }

              // 存在工作区或智能体引擎激活筛选时，展示可一键清除的轻量提示条，避免入口收拢后遗忘筛选态
              if (!this.archivedView && (this.wsFilter !== '' || this.backendFilter !== 'all')) {
                ListItem() {
                  Row() {
                    Text(this.activeFilterSummary())
                      .fontSize(Tokens.fsFoot)
                      .fontColor(Tokens.accent)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                    Text('清除筛选')
                      .fontSize(Tokens.fsFoot)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(Tokens.accent)
                      .margin({ left: 12 })
                      .onClick(() => {
                        Haptics.tap();
                        this.wsFilter = '';
                        this.wsFilterLabel = '';
                        this.backendFilter = 'all';
                        this.rebuildModels();
                      })
                  }
                  .width('100%').padding({ left: 14, right: 14, top: 9, bottom: 9 })
                  .backgroundColor(Tokens.accentSoft).borderRadius(Tokens.rMd)
                }
              }

              if (this.rowCount === 0) {
                ListItem() {
                  SessionListEmptyView({
                    hasQuery: this.q.trim() !== '',
                    archivedView: this.archivedView,
                    timedOut: this.timedOut,
                    hasWsFilterOnly: this.rows.length > 0 && this.wsFilter !== '',
                    hasBackendFilterOnly: this.rows.length > 0 && this.backendFilter !== 'all',
                    onAction: () => { this.onEmptyAction(); }
                  })
                }
                .width('100%')
              } else {
                LazyForEach(this.dataSource, (m: RowModel, idx: number) => {
                  if (m.kind === 'head') {
                    ListItem() {
                      Row() {
                        Text(m.label).fontSize(Tokens.fsFoot).fontColor(Tokens.dim2).letterSpacing(1.1)
                        Blank()
                        if (m.label !== '置顶') {
                          Path()
                            .commands('M0 0 L5 5 L10 0')
                            .stroke(Tokens.dim2).strokeWidth(1.6).strokeLineCap(LineCapStyle.Round)
                            .fill(Color.Transparent).width(11).height(6)
                            .rotate({ angle: this.isFolded(m.label) ? -90 : 0 })
                            .animation(Motion.fadeOpts(this.motionMode))
                        }
                      }
                      .width('100%').padding({ left: 6, right: 6, top: 10, bottom: 2 })
                      .onClick(() => {
                        if (m.label !== '置顶') {
                          this.toggleFold(m.label);
                        }
                      })
                    }
                    .onAreaChange((_old: Area, area: Area) => {
                      if (idx < 18) {
                        this.wave.record(m.key, area);
                      }
                    })
                    .animation(null)
                    .opacity(this.listEntered || idx >= 18 ? 1 : 0)
                    .animation(this.listEntered && idx < 18
                      ? Motion.bloomHeaderOpacityAnimByDist(this.wave.distanceOf(m.key, idx * 66), this.motionMode, 20)
                      : null)
                    .scale({
                      x: this.listEntered || idx >= 18 ? 1 : Motion.BLOOM_HEADER_SCALE_START,
                      y: this.listEntered || idx >= 18 ? 1 : Motion.BLOOM_HEADER_SCALE_START,
                      centerX: '0%',
                      centerY: '50%'
                    })
                    .animation(this.listEntered && idx < 18
                      ? Motion.bloomHeaderScaleAnimByDist(this.wave.distanceOf(m.key, idx * 66), this.motionMode, 20)
                      : null)
                    .transition(this.listDiffAnim
                      ? TransitionEffect.OPACITY.animation({ duration: 180, curve: Motion.std })
                      : TransitionEffect.IDENTITY)
                  } else {
                    ListItem() {
                      Column() {
                        SessionTile({
                          row: m.row,
                          preview: m.preview,
                          count: m.count,
                          archivedView: this.archivedView,
                          selectMode: this.selectOn,
                          checked: this.selected.indexOf(m.row.id) >= 0,
                          caps: this.capsForRow(m.row),
                          onToggle: () => { this.toggleOne(m.row.id); },
                          onLongSelect: () => { this.enterSelect(m.row.id); },
                          onTap: () => {
                            Haptics.tap();
                            Unread.markRead(m.row.id, undefined, m.row.title);
                            const p: ChatParam = { id: m.row.id, title: m.row.title };
                            this.stack.pushPathByName('chat', p);
                          },
                          onRename: () => {
                            this.renameId = m.row.id;
                            this.renameText = m.row.title;
                            this.renameOn = true;
                          },
                          onPin: () => { void this.doPin(m.row); },
                          onArchive: () => { void this.doArchiveOrRestore(m.row, this.archivedView); },
                          onDelete: () => { void this.doDelete(m.row); },
                          onCopyId: () => { void copyText(m.row.id, '已复制会话 ID'); },
                          onFork: () => { void this.doFork(m.row); }
                        })
                      }
                      .width('100%')
                      .geometryTransition(this.pinAnimId === m.row.id ? ('pin_fly_' + m.row.id) : '', { follow: true })
                    }
                    .onAreaChange((_old: Area, area: Area) => {
                      if (idx < 18) {
                        this.wave.record(m.key, area);
                      }
                    })
                    .animation(null)
                    .opacity(this.listEntered || idx >= 18 ? 1 : 0)
                    .animation(this.listEntered && idx < 18
                      ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf(m.key, idx * 82), this.motionMode, 20)
                      : null)
                    .scale({
                      x: this.listEntered || idx >= 18 ? 1 : Motion.BLOOM_SCALE_START,
                      y: this.listEntered || idx >= 18 ? 1 : Motion.BLOOM_SCALE_START,
                      centerX: '50%',
                      centerY: '50%'
                    })
                    .animation(this.listEntered && idx < 18
                      ? Motion.bloomScaleAnimByDist(this.wave.distanceOf(m.key, idx * 82), this.motionMode, 20)
                      : null)
                    .transition(this.listDiffAnim
                      ? (this.pinAnimId === m.row.id
                        ? TransitionEffect.OPACITY.animation({ duration: 200, curve: Motion.std })
                        : TransitionEffect.OPACITY.animation({ duration: 180, curve: Motion.std })
                          .combine(TransitionEffect.scale({ x: 0.94, y: 0.94 }).animation(Motion.flagshipSpring())))
                      : TransitionEffect.IDENTITY)
                    .swipeAction(this.capsForRow(m.row).archivePin
                      ? {
                          end: {
                            builder: () => {
                              this.swipeActions(m.row);
                            }
                          },
                          edgeEffect: SwipeEdgeEffect.Spring
                        }
                      : {
                          edgeEffect: SwipeEdgeEffect.None
                        })
                  }
                }, (m: RowModel) => m.key)
              }
            }
            .width('100%')
            .height('100%')
            .padding({
              left: this.wideScreen ? 28 : 16,
              right: this.wideScreen ? 28 : 16
            })
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)
            .cachedCount(8)
            .contentEndOffset(this.selectOn ? this.bottomInset + 96 : this.bottomInset + 164)
          }
          .width('100%')
          .layoutWeight(1)
          .constraintSize({ maxWidth: 760 })
          .onStateChange((st: RefreshStatus) => { this.pullState = st; })
          .onRefreshing(() => {
            this.refreshing = true;
            void this.loadBackends(true);
            this.load(true, true).finally(() => {
              this.refreshing = false;
              this.pullState = RefreshStatus.Inactive;
            });
          })
        }
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Center)

      if (!this.selectOn && !this.archivedView) {
        Column() {
          SessionNewFab({
            creating: this.creating,
            onTap: () => {
              this.wsSheetTab = 'pick';
              this.wsSheetOn = true;
              void this.loadBackends(false, BACKEND_HEAL_MIN_INTERVAL_MS);
            }
          })
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.Transparent)
        .transition(TransitionEffect.OPACITY.animation({ duration: Motion.fade, curve: Motion.std }))
      }

      if (this.selectOn) {
        Column() {
          Blank()
          SessionBatchBar({
            selectedCount: this.selected.length,
            archivedView: this.archivedView,
            onSelectAll: () => { this.selectAllVisible(); },
            onBatchAct: () => { void this.batchArchiveOrRestore(); },
            onCancel: () => { this.exitSelect(); }
          })
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.Transparent)
        .transition(
          TransitionEffect.OPACITY
            .combine(TransitionEffect.move(TransitionEdge.BOTTOM))
            .animation({ duration: Motion.move, curve: Motion.std })
        )
      }

      Row().width(0).height(0)
        .bindSheet($$this.wsSheetOn, this.wsSheetBody(),
          Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => { this.wsSheetOn = false; }))

      Row().width(0).height(0)
        .bindSheet($$this.renameOn, this.renameSheetBody(),
          Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => { this.renameOn = false; }))

      Row().width(0).height(0)
        .bindSheet($$this.machineRenameOn, this.machineRenameSheetBody(),
          machineRenameSheetOpts(this.hdsOn, () => { this.machineRenameOn = false; }))
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.themeBg)
    }
    .titleBar(this.hdsTitle())
    .titleMode(HdsNavigationTitleMode.MINI)
    .hideBackButton(true)
    .hideToolBar(true)
    .mode(NavigationMode.Stack)
    .bindToScrollable([this.scroller])
    .backgroundColor(this.themeBg)
    .width('100%')
    .height('100%')
    .onVisibleAreaChange([0.0, 1.0], (isVisible: boolean, ratio: number) => {
      if (isVisible && ratio > 0.5 && !this.loading && Date.now() - this.loadStart > 2200) {
        void this.load(false);
      }
    })
  }
}
