import { DeskClient } from '../../common/DeskClient';
import { Haptics } from '../../common/Haptics';
import { ImagePart, pickImages } from '../../common/Images';
import { Mat } from '../../common/Mat';
import { SegmentOption, SlidingSegment } from '../../common/SlidingSegment';
import { Toast } from '../../common/Toast';
import { Tokens } from '../../common/Tokens';
import { DeskDetailParam } from '../../common/Types';
import { DeskDetailView } from './DeskDetailPage';
import {
  DeskBadgeStyle,
  DeskBootstrap,
  DeskCfTicket,
  DeskCreateImgPayload,
  DeskGhIssue,
  DeskHealthCheck,
  DeskSystemHealth,
  DeskWorkerActiveJob,
  DeskWorkerStatus,
  deskAccentColor,
  deskAgentBadge,
  deskAppLabel,
  deskCfStatusBadge,
  deskClassifyBucket,
  deskCleanTitle,
  deskFormatDuration,
  deskFullTime,
  deskRelTime
} from './DeskModels';

const WF_STAGE_OPTIONS: SegmentOption[] = [
  { id: 'todo', label: '待处理' },
  { id: 'running', label: '修单中' },
  { id: 'accept', label: '待验收' },
  { id: 'done', label: '已完结' }
];

const APP_FILTER_OPTIONS: SegmentOption[] = [
  { id: 'all', label: '全部' },
  { id: 'balabala', label: 'BalaBala' },
  { id: 'agent-mobile', label: 'Agent' }
];

const NEW_APP_OPTIONS: SegmentOption[] = [
  { id: 'balabala', label: 'BalaBala' },
  { id: 'agent-mobile', label: 'Agent Mobile' }
];

const NEW_KIND_OPTIONS: SegmentOption[] = [
  { id: 'bug', label: '缺陷' },
  { id: 'feature', label: '需求' },
  { id: 'question', label: '疑问' }
];

const NEW_PRIO_OPTIONS: SegmentOption[] = [
  { id: 'high', label: '高优' },
  { id: 'medium', label: '中' },
  { id: 'low', label: '低' }
];

/**
 * 旗舰原生开发者工单台主 Tab：
 * - 单行极简顶栏：应用筛选胶囊 + 本机 AGY Worker 实时在线/修单状态灯 + 搜索/刷新/更多；
 * - 四段真实闭环流程（待处理 / 修单中 / 待验收 / 已完结），无拥挤数字角标；
 * - 实时 Worker 进度横幅 + 待验收直达提醒 + 列表项左滑快捷操作（派给 AGY / 一键验收 / 关闭 / 中止）；
 * - 后台静默预取 Top 5 活跃工单详情与首图，点击秒开；
 * - 右下角液态玻璃悬浮「+」新建工单并支持选图与创建后自动派单。
 */
@Component
export struct DeskTabPage {
  @Consume('stack') rootStack: NavPathStack;
  @StorageLink('topInset') topInset: number = 40;
  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('themeBg') themeBg: string = Tokens.bg;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('wideScreen') wideScreen: boolean = false;
  @StorageLink('winWidthVp') winWidthVp: number = 360;
  @StorageLink('deskDirty') @Watch('onDeskDirty') deskDirty: number = 0;
  @StorageLink('fgProbe') @Watch('onFgProbe') fgProbe: number = 0;
  @StorageLink('shellTab') @Watch('onShellTab') shellTab: number = 0;

  @State private issues: DeskGhIssue[] = [];
  @State private cfTickets: DeskCfTicket[] = [];
  @State private worker: DeskWorkerStatus | null = null;
  @State private health: DeskSystemHealth | null = null;
  @State private lastSyncAt: number = 0;
  @State private appFilter: string = 'all';
  @State private wfTab: string = 'todo'; // 'todo' | 'running' | 'accept' | 'done' | 'cf'
  @State private searching: boolean = false;
  @State private query: string = '';
  @State private syncing: boolean = false;
  @State private pullRefreshing: boolean = false;
  @State private loadedOnce: boolean = false;
  @State private errText: string = '';

  // Single unified bottom sheet ('create' | 'more')
  @State private sheetOpen: boolean = false;
  @State private sheetKind: string = '';
  @State private sheetBusy: boolean = false;

  // Create Ticket form state
  @State private newApp: string = 'balabala';
  @State private newKind: string = 'bug';
  @State private newPrio: string = 'medium';
  @State private newTitle: string = '';
  @State private newBody: string = '';
  @State private newDispatch: boolean = true;
  @State private newImgs: ImagePart[] = [];

  // Wide-foldable Master-Detail split selection state
  @State private selKind: string = '';
  @State private selIssueNum: number = 0;
  @State private selCfId: string = '';
  @State private selTitle: string = '';
  @State private listCollapsed: boolean = false;

  private bootDone: boolean = false;
  private pollTimer: number = -1;

  aboutToAppear(): void {
    const cached: DeskBootstrap | null = DeskClient.loadCached();
    if (cached !== null) {
      this.applyBootstrap(cached);
      this.loadedOnce = true;
    }
    void this.refreshBootstrap(true);
    this.startLivePoll();
  }

  aboutToDisappear(): void {
    if (this.pollTimer !== -1) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private startLivePoll(): void {
    if (this.pollTimer !== -1) {
      return;
    }
    this.pollTimer = setInterval(() => {
      if (this.shellTab === 1 && !this.syncing) {
        void this.pollWorkerLite();
      }
    }, 20000);
  }

  private async pollWorkerLite(): Promise<void> {
    try {
      const data: DeskBootstrap = await DeskClient.bootstrap(true, true);
      this.applyBootstrap(data);
    } catch (_e) {
    }
  }

  private onDeskDirty(): void {
    const cached: DeskBootstrap | null = DeskClient.loadCached();
    if (cached !== null) {
      this.applyBootstrap(cached);
    }
  }

  private onFgProbe(): void {
    if (this.shellTab === 1) {
      void this.refreshBootstrap(false);
    }
  }

  private onShellTab(): void {
    if (this.shellTab === 1 && !this.syncing) {
      const ageSec: number = Math.floor(Date.now() / 1000) - this.lastSyncAt;
      if (!this.bootDone || ageSec > 45) {
        void this.refreshBootstrap(false);
      }
    }
  }

  private applyBootstrap(data: DeskBootstrap): void {
    this.issues = data.github_issues !== undefined ? data.github_issues : [];
    this.cfTickets = data.cf_tickets !== undefined ? data.cf_tickets : [];
    this.worker = data.worker !== undefined ? data.worker : null;
    this.health = data.health !== undefined ? data.health : null;
    this.lastSyncAt = data.sync !== undefined ? data.sync.last_sync_at : 0;
    this.loadedOnce = true;
    this.errText = '';
    DeskClient.prefetchTopIssues(this.issues, 5);
  }

  private async refreshBootstrap(allowAutoSync: boolean): Promise<void> {
    if (this.syncing) {
      return;
    }
    this.syncing = true;
    try {
      const data: DeskBootstrap = await DeskClient.bootstrap(true, false);
      this.applyBootstrap(data);
      this.bootDone = true;
      const ageSec: number = Math.floor(Date.now() / 1000) - this.lastSyncAt;
      if (allowAutoSync && (this.lastSyncAt === 0 || ageSec > 120)) {
        const synced: DeskBootstrap = await DeskClient.syncNow();
        this.applyBootstrap(synced);
      }
    } catch (e) {
      const msg: string = (e as Error).message;
      if (!this.loadedOnce) {
        this.errText = msg !== '' ? msg : '拉取工单失败';
      }
    } finally {
      this.syncing = false;
      this.pullRefreshing = false;
    }
  }

  private async doFullSync(showOkToast: boolean): Promise<void> {
    if (this.syncing) {
      return;
    }
    this.syncing = true;
    try {
      const data: DeskBootstrap = await DeskClient.syncNow();
      this.applyBootstrap(data);
      if (showOkToast) {
        Haptics.success();
        Toast.ok('已同步最新工单');
      }
    } catch (e) {
      const msg: string = (e as Error).message;
      Toast.err(msg !== '' ? msg : '同步失败');
    } finally {
      this.syncing = false;
      this.pullRefreshing = false;
    }
  }

  private matchesApp(app: string): boolean {
    return this.appFilter === 'all' || app === this.appFilter;
  }

  private matchesQuery(fields: string[]): boolean {
    const q: string = this.query.trim().toLowerCase();
    if (q === '') {
      return true;
    }
    for (let i = 0; i < fields.length; i++) {
      if (fields[i].toLowerCase().indexOf(q) >= 0) {
        return true;
      }
    }
    return false;
  }

  private countBucket(bucket: string): number {
    let n: number = 0;
    for (let i = 0; i < this.issues.length; i++) {
      const it: DeskGhIssue = this.issues[i];
      if (this.matchesApp(it.app) && deskClassifyBucket(it) === bucket) {
        n += 1;
      }
    }
    return n;
  }

  private countUnlinkedCf(): number {
    let n: number = 0;
    for (let i = 0; i < this.cfTickets.length; i++) {
      const t: DeskCfTicket = this.cfTickets[i];
      const linked: boolean = t.linked_issue_numbers !== undefined && t.linked_issue_numbers.length > 0;
      if (!linked && (t.status === 'open' || t.status === 'doing')) {
        n += 1;
      }
    }
    return n;
  }

  private activeWorkerJob(): DeskWorkerActiveJob | null {
    if (this.worker === null || !this.worker.online) {
      return null;
    }
    if (this.worker.active_jobs === undefined || this.worker.active_jobs.length === 0) {
      return null;
    }
    return this.worker.active_jobs[0];
  }

  private workerDotColor(): string {
    if (this.syncing) {
      return Tokens.accent;
    }
    const job: DeskWorkerActiveJob | null = this.activeWorkerJob();
    if (job !== null) {
      return Tokens.askInk;
    }
    if (this.worker !== null && this.worker.online) {
      return Tokens.ok;
    }
    return Tokens.dim2;
  }

  private workerPillLabel(): string {
    if (this.syncing) {
      return '同步中';
    }
    const job: DeskWorkerActiveJob | null = this.activeWorkerJob();
    if (job !== null) {
      return '修 #' + String(job.issue_number);
    }
    if (this.worker !== null && this.worker.online) {
      return '在线';
    }
    return '离线';
  }

  private hasHealthError(): boolean {
    return this.health !== null && this.health.overall === 'error';
  }

  private healthHeadline(): string {
    if (this.health === null || this.health.headline === '') {
      return '请检查采集与同步服务';
    }
    return this.health.headline;
  }

  private healthOverallLabel(): string {
    if (this.health === null) {
      return '待加载';
    }
    if (this.health.overall === 'error') {
      return '存在异常';
    }
    if (this.health.overall === 'warn') {
      return '可选告警';
    }
    return '全链路正常';
  }

  private healthOverallInk(): string {
    if (this.health === null) {
      return Tokens.dim;
    }
    if (this.health.overall === 'error') {
      return Tokens.err;
    }
    if (this.health.overall === 'warn') {
      return Tokens.askInk;
    }
    return Tokens.doneInk;
  }

  private healthOverallBg(): string {
    if (this.health === null) {
      return Tokens.surface;
    }
    if (this.health.overall === 'error') {
      return Tokens.intrBg;
    }
    if (this.health.overall === 'warn') {
      return Tokens.askBg;
    }
    return Tokens.doneBg;
  }

  private collectorChecks(): DeskHealthCheck[] {
    if (this.health === null || this.health.collector === undefined) {
      return [];
    }
    const raw: DeskHealthCheck[] = this.health.collector.checks;
    return raw !== undefined ? raw : [];
  }

  private healthFailedLines(): string[] {
    const out: string[] = [];
    if (this.health === null) {
      return out;
    }
    const col = this.health.collector;
    if (col !== undefined && col.configured && !col.online) {
      out.push('NAS 采集心跳超时（已 ' + String(col.stale_minutes) + ' 分钟未上报）');
    }
    const checks: DeskHealthCheck[] = this.collectorChecks();
    for (let i = 0; i < checks.length; i++) {
      const c: DeskHealthCheck = checks[i];
      if (!c.ok) {
        const tag: string = c.optional === true ? '（可选）' : '';
        out.push((c.label !== '' ? c.label : c.id) + tag + '：' + (c.detail !== '' ? c.detail : '检测失败'));
      }
    }
    const cs = this.health.cloud_sync;
    if (cs !== undefined && !cs.ok) {
      if (cs.github_ok === false) {
        out.push('GitHub 同步异常：' + (cs.github_error !== '' ? cs.github_error : '请求失败'));
      }
      if (cs.cf_ok === false) {
        out.push('应用内同步异常：' + (cs.cf_error !== '' ? cs.cf_error : '请求失败'));
      }
      if (cs.github_ok !== false && cs.cf_ok !== false) {
        out.push('云端同步延迟 ' + String(cs.stale_minutes) + ' 分钟');
      }
    }
    const wk = this.health.worker;
    if (wk !== undefined && wk.stuck_issues !== undefined && wk.stuck_issues.length > 0) {
      const nums: string[] = [];
      for (let i = 0; i < wk.stuck_issues.length; i++) {
        nums.push('#' + String(wk.stuck_issues[i]));
      }
      out.push('AGY 修单超时卡住：' + nums.join(', '));
    }
    return out;
  }

  private healthChipInk(c: DeskHealthCheck): string {
    if (c.ok) {
      return Tokens.doneInk;
    }
    return c.optional === true ? Tokens.askInk : Tokens.err;
  }

  private healthChipBg(c: DeskHealthCheck): string {
    if (c.ok) {
      return Tokens.doneBg;
    }
    return c.optional === true ? Tokens.askBg : Tokens.intrBg;
  }

  private healthNasTimeText(): string {
    if (this.health === null || this.health.collector === undefined || this.health.collector.received_at <= 0) {
      return '尚未上报';
    }
    return deskRelTime(this.health.collector.received_at) + '前（' + deskFullTime(this.health.collector.received_at) + '）';
  }

  private cycleAppFilter(): void {
    Haptics.tap();
    if (this.appFilter === 'all') {
      this.appFilter = 'balabala';
    } else if (this.appFilter === 'balabala') {
      this.appFilter = 'agent-mobile';
    } else {
      this.appFilter = 'all';
    }
  }

  private currentAppPillText(): string {
    if (this.appFilter === 'balabala') {
      return 'BalaBala';
    }
    if (this.appFilter === 'agent-mobile') {
      return 'Agent Mobile';
    }
    return '全部应用';
  }

  private filteredIssues(): DeskGhIssue[] {
    const out: DeskGhIssue[] = [];
    for (let i = 0; i < this.issues.length; i++) {
      const it: DeskGhIssue = this.issues[i];
      if (!this.matchesApp(it.app)) {
        continue;
      }
      if (deskClassifyBucket(it) !== this.wfTab) {
        continue;
      }
      const preview: string = it.body_preview !== undefined ? it.body_preview : it.body;
      const fields: string[] = [
        '#' + String(it.number),
        it.title,
        preview,
        it.labels.join(' '),
        it.linked_cf_ids.join(' ')
      ];
      if (this.matchesQuery(fields)) {
        out.push(it);
      }
    }
    return out;
  }

  private filteredCf(): DeskCfTicket[] {
    const out: DeskCfTicket[] = [];
    for (let i = 0; i < this.cfTickets.length; i++) {
      const t: DeskCfTicket = this.cfTickets[i];
      if (!this.matchesApp(t.app)) {
        continue;
      }
      const fields: string[] = [t.id, t.title, t.body, t.app_version, t.contact];
      if (this.matchesQuery(fields)) {
        out.push(t);
      }
    }
    return out;
  }

  private isSplitLayout(): boolean {
    return this.winWidthVp >= 600;
  }

  private selectedKey(): string {
    if (this.selKind === 'gh' && this.selIssueNum > 0) {
      return 'gh:' + String(this.selIssueNum);
    }
    if (this.selKind === 'cf' && this.selCfId !== '') {
      return 'cf:' + this.selCfId;
    }
    return '';
  }

  private isGhSelected(num: number): boolean {
    return this.isSplitLayout() && this.selKind === 'gh' && this.selIssueNum === num;
  }

  private isCfSelected(id: string): boolean {
    return this.isSplitLayout() && this.selKind === 'cf' && this.selCfId === id;
  }

  private openGhIssue(it: DeskGhIssue): void {
    Haptics.tap();
    if (it.unread) {
      it.unread = false;
      DeskClient.mergeIssueIntoCache(it);
    }
    const cleanT: string = deskCleanTitle(it.title, it.app);
    if (this.isSplitLayout()) {
      this.selKind = 'gh';
      this.selIssueNum = it.number;
      this.selCfId = '';
      this.selTitle = cleanT;
      return;
    }
    const p: DeskDetailParam = {
      kind: 'gh',
      issueNum: it.number,
      cfId: '',
      title: cleanT
    };
    this.rootStack.pushPathByName('desk_detail', p);
  }

  private openIssueByNumber(num: number, fallbackTitle: string): void {
    Haptics.tap();
    if (this.isSplitLayout()) {
      this.selKind = 'gh';
      this.selIssueNum = num;
      this.selCfId = '';
      this.selTitle = fallbackTitle;
      return;
    }
    const p: DeskDetailParam = {
      kind: 'gh',
      issueNum: num,
      cfId: '',
      title: fallbackTitle
    };
    this.rootStack.pushPathByName('desk_detail', p);
  }

  private openCfTicket(t: DeskCfTicket): void {
    Haptics.tap();
    if (t.unread === true) {
      t.unread = false;
      DeskClient.mergeCfIntoCache(t);
    }
    const titleT: string = t.title !== '' ? t.title : t.id;
    if (this.isSplitLayout()) {
      this.selKind = 'cf';
      this.selIssueNum = 0;
      this.selCfId = t.id;
      this.selTitle = titleT;
      return;
    }
    const p: DeskDetailParam = {
      kind: 'cf',
      issueNum: 0,
      cfId: t.id,
      title: titleT
    };
    this.rootStack.pushPathByName('desk_detail', p);
  }

  private async quickDispatchIssue(it: DeskGhIssue): Promise<void> {
    Haptics.tap();
    try {
      const appSlug: string = it.app !== '' ? it.app : 'balabala';
      await DeskClient.dispatchIssue(it.number, '', 'fix', appSlug);
      Haptics.success();
      Toast.ok('已派单给 AGY (#' + String(it.number) + ')');
    } catch (e) {
      Toast.err((e as Error).message || '派单失败');
    }
  }

  private async quickAcceptIssue(it: DeskGhIssue): Promise<void> {
    Haptics.tap();
    try {
      const ver: string = it.release_version !== undefined && it.release_version !== ''
        ? it.release_version + ' 测试版' : '最新版本';
      const reply: string = it.linked_cf_ids.length > 0
        ? '问题已修复并发布 ' + ver + '，欢迎更新体验，如有其他问题随时反馈！'
        : '';
      await DeskClient.acceptIssue(it.number, reply, true, 'done');
      Haptics.success();
      Toast.ok('工单 #' + String(it.number) + ' 已验收完结');
    } catch (e) {
      Toast.err((e as Error).message || '验收失败');
    }
  }

  private async quickCloseIssue(it: DeskGhIssue): Promise<void> {
    Haptics.tap();
    try {
      await DeskClient.setIssueState(it.number, 'closed');
      Haptics.success();
      Toast.ok('已关闭工单 #' + String(it.number));
    } catch (e) {
      Toast.err((e as Error).message || '关闭失败');
    }
  }

  private async quickCancelIssue(it: DeskGhIssue): Promise<void> {
    Haptics.tap();
    try {
      await DeskClient.cancelWorkerIssue(it.number);
      Haptics.success();
      Toast.ok('已下发远程中止指令 (#' + String(it.number) + ')');
    } catch (e) {
      Toast.err((e as Error).message || '发送中止失败');
    }
  }

  private openTabSheet(kind: string): void {
    Haptics.tap();
    this.sheetKind = kind;
    this.sheetBusy = false;
    if (kind === 'create') {
      this.newApp = this.appFilter === 'agent-mobile' ? 'agent-mobile' : 'balabala';
      this.newKind = 'bug';
      this.newPrio = 'medium';
      this.newTitle = '';
      this.newBody = '';
      this.newDispatch = true;
      this.newImgs = [];
    }
    this.sheetOpen = true;
  }

  private closeTabSheet(): void {
    this.sheetOpen = false;
    this.sheetBusy = false;
  }

  private async pickNewTicketImages(): Promise<void> {
    const remain: number = 3 - this.newImgs.length;
    if (remain <= 0) {
      return;
    }
    try {
      const picked: ImagePart[] = await pickImages(remain);
      if (picked.length > 0) {
        const next: ImagePart[] = [];
        for (let i = 0; i < this.newImgs.length; i++) {
          next.push(this.newImgs[i]);
        }
        for (let i = 0; i < picked.length && next.length < 3; i++) {
          next.push(picked[i]);
        }
        this.newImgs = next;
      }
    } catch (_e) {
      Toast.err('选择图片失败');
    }
  }

  private removeNewImg(idx: number): void {
    const next: ImagePart[] = [];
    for (let i = 0; i < this.newImgs.length; i++) {
      if (i !== idx) {
        next.push(this.newImgs[i]);
      }
    }
    this.newImgs = next;
  }

  private async submitCreateTicket(): Promise<void> {
    if (this.sheetBusy) {
      return;
    }
    const title: string = this.newTitle.trim();
    if (title === '') {
      Toast.err('请输入工单标题');
      return;
    }
    this.sheetBusy = true;
    try {
      const imgs: DeskCreateImgPayload[] = [];
      for (let i = 0; i < this.newImgs.length; i++) {
        const p: ImagePart = this.newImgs[i];
        const item: DeskCreateImgPayload = { name: p.name, base64: p.data };
        imgs.push(item);
      }
      const created: DeskGhIssue = await DeskClient.createIssue(
        this.newApp,
        this.newKind,
        this.newPrio,
        title,
        this.newBody.trim(),
        imgs,
        this.newDispatch
      );
      this.wfTab = deskClassifyBucket(created);
      this.closeTabSheet();
      Haptics.success();
      Toast.ok(this.newDispatch
        ? '已创建 #' + String(created.number) + ' 并派给 AGY'
        : '已创建工单 #' + String(created.number));
      this.openGhIssue(created);
    } catch (e) {
      Toast.err((e as Error).message || '创建工单失败');
    } finally {
      this.sheetBusy = false;
    }
  }

  private async doMarkAllRead(): Promise<void> {
    this.closeTabSheet();
    try {
      await DeskClient.markAllRead();
      Haptics.success();
      Toast.ok('已全部标为已读');
    } catch (e) {
      Toast.err((e as Error).message || '操作失败');
    }
  }

  private panelMaxWidth(): number {
    return this.wideScreen ? 720 : 540;
  }

  @Builder
  topHeader() {
    Row({ space: 8 }) {
      Text('工单')
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
        .fontColor(Tokens.fg)

      // Sleek App Filter Pill (tap to cycle All / BalaBala / Agent Mobile)
      Row({ space: 4 }) {
        Text(this.currentAppPillText())
          .fontSize(Tokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.appFilter === 'all' ? Tokens.fg : Tokens.accent)
        SymbolGlyph($r('sys.symbol.chevron_down'))
          .fontSize(10)
          .fontColor([this.appFilter === 'all' ? Tokens.dim2 : Tokens.accent])
      }
      .padding({ left: 10, right: 8, top: 5, bottom: 5 })
      .borderRadius(Tokens.rPill)
      .backgroundColor(this.appFilter === 'all' ? Mat.cardBg(this.hdsOn) : Tokens.accentSoft)
      .border(this.appFilter === 'all' ? Mat.cardBorder(this.hdsOn) : { width: 0, color: Color.Transparent })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
      .onClick(() => {
        this.cycleAppFilter();
      })

      // Live Worker Status Dot Pill
      Row({ space: 5 }) {
        Row()
          .width(6)
          .height(6)
          .borderRadius(Tokens.rPill)
          .backgroundColor(this.workerDotColor())
        Text(this.workerPillLabel())
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim)
      }
      .padding({ left: 8, right: 8, top: 5, bottom: 5 })
      .borderRadius(Tokens.rPill)
      .backgroundColor(Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
      .onClick(() => {
        this.openTabSheet('more');
      })

      Blank()

      Stack() {
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(16)
          .fontColor([this.searching ? Tokens.accent : Tokens.fg])
      }
      .width(34)
      .height(34)
      .borderRadius(Tokens.rPill)
      .backgroundColor(this.searching ? Tokens.accentSoft : Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
      .onClick(() => {
        Haptics.tap();
        this.searching = !this.searching;
        if (!this.searching) {
          this.query = '';
        }
      })

      Stack() {
        if (this.syncing) {
          LoadingProgress()
            .width(15)
            .height(15)
            .color(Tokens.accent)
        } else {
          SymbolGlyph($r('sys.symbol.arrow_clockwise'))
            .fontSize(16)
            .fontColor([Tokens.fg])
        }
      }
      .width(34)
      .height(34)
      .borderRadius(Tokens.rPill)
      .backgroundColor(Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
      .onClick(() => {
        Haptics.tap();
        void this.doFullSync(true);
      })

      Stack() {
        SymbolGlyph($r('sys.symbol.ellipsis_circle'))
          .fontSize(17)
          .fontColor([Tokens.fg])
      }
      .width(34)
      .height(34)
      .borderRadius(Tokens.rPill)
      .backgroundColor(Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
      .onClick(() => {
        this.openTabSheet('more');
      })
    }
    .width('100%')
    .constraintSize({ maxWidth: this.panelMaxWidth() + 32 })
    .padding({ left: 16, right: 16, top: this.topInset + 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  ghSwipeActions(it: DeskGhIssue) {
    Row({ space: 8 }) {
      if (deskClassifyBucket(it) === 'todo') {
        Column({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.wand_and_stars'))
            .fontSize(16)
            .fontColor(['#FFFFFF'])
          Text('派 AGY')
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
        }
        .width(66)
        .height(74)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .borderRadius(Tokens.rRow)
        .backgroundColor(Tokens.accent)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
        .onClick(() => {
          void this.quickDispatchIssue(it);
        })

        Column({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
            .fontSize(16)
            .fontColor(['#FFFFFF'])
          Text('关闭')
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
        }
        .width(62)
        .height(74)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .borderRadius(Tokens.rRow)
        .backgroundColor(Tokens.err)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
        .onClick(() => {
          void this.quickCloseIssue(it);
        })
      } else if (deskClassifyBucket(it) === 'accept') {
        Column({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
            .fontSize(16)
            .fontColor(['#FFFFFF'])
          Text('一键验收')
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
        }
        .width(72)
        .height(74)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .borderRadius(Tokens.rRow)
        .backgroundColor(Tokens.ok)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
        .onClick(() => {
          void this.quickAcceptIssue(it);
        })

        Column({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
            .fontSize(16)
            .fontColor(['#FFFFFF'])
          Text('关单')
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
        }
        .width(60)
        .height(74)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .borderRadius(Tokens.rRow)
        .backgroundColor(Tokens.dim)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
        .onClick(() => {
          void this.quickCloseIssue(it);
        })
      } else if (deskClassifyBucket(it) === 'running') {
        Column({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
            .fontSize(16)
            .fontColor(['#FFFFFF'])
          Text('远程中止')
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
        }
        .width(72)
        .height(74)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .borderRadius(Tokens.rRow)
        .backgroundColor(Tokens.err)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
        .onClick(() => {
          void this.quickCancelIssue(it);
        })
      }
    }
    .padding({ left: 8 })
  }

  @Builder
  ghCard(it: DeskGhIssue) {
    Row() {
      Row()
        .width(3.5)
        .height(48)
        .borderRadius(2)
        .backgroundColor(deskAccentColor(it))
        .margin({ right: 10 })

      Column({ space: 6 }) {
        Row({ space: 6 }) {
          if (it.unread) {
            Row()
              .width(7)
              .height(7)
              .borderRadius(Tokens.rPill)
              .backgroundColor(Tokens.accent)
              .margin({ top: 6 })
          }
          Text(deskCleanTitle(it.title, it.app))
            .fontSize(Tokens.fsBodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.fg)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .lineHeight(21)
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)

        if (it.body_preview !== undefined && it.body_preview !== '') {
          Text(it.body_preview)
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.dim)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }

        Row({ space: 6 }) {
          Text('#' + String(it.number))
            .fontSize(Tokens.fsCaption)
            .fontFamily('monospace')
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.dim2)

          if (it.app !== '') {
            Text(deskAppLabel(it.app))
              .fontSize(10.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(it.app === 'balabala' ? Tokens.bucket1 : Tokens.accent)
              .backgroundColor(it.app === 'balabala' ? Tokens.intrBg : Tokens.accentSoft)
              .borderRadius(Tokens.rPill)
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          }

          if (deskClassifyBucket(it) === 'accept' && it.release_version !== undefined && it.release_version !== '') {
            Text(it.release_version + ' 待验')
              .fontSize(10.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.doneInk)
              .backgroundColor(Tokens.doneBg)
              .borderRadius(Tokens.rPill)
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          } else if (deskAgentBadge(it.agent_status) !== null) {
            Text((deskAgentBadge(it.agent_status) as DeskBadgeStyle).text)
              .fontSize(10.5)
              .fontWeight(FontWeight.Medium)
              .fontColor((deskAgentBadge(it.agent_status) as DeskBadgeStyle).ink)
              .backgroundColor((deskAgentBadge(it.agent_status) as DeskBadgeStyle).bg)
              .borderRadius(Tokens.rPill)
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          }

          if (it.priority === 'high' && it.state === 'open') {
            Text('高优')
              .fontSize(10.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.err)
              .backgroundColor(Tokens.intrBg)
              .borderRadius(Tokens.rPill)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          }

          if (it.has_images === true) {
            SymbolGlyph($r('sys.symbol.picture'))
              .fontSize(12)
              .fontColor([Tokens.dim2])
          }

          if (it.comments_count > 0) {
            Row({ space: 3 }) {
              SymbolGlyph($r('sys.symbol.ellipsis_message_fill'))
                .fontSize(11)
                .fontColor([Tokens.dim2])
              Text(String(it.comments_count))
                .fontSize(10.5)
                .fontColor(Tokens.dim2)
            }
            .alignItems(VerticalAlign.Center)
          }

          Blank()

          Text(deskRelTime(it.updated_at !== '' ? it.updated_at : it.created_at))
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 6, right: 14, top: 13, bottom: 13 })
    .backgroundColor(this.isGhSelected(it.number) ? Tokens.accentSoft : Mat.cardBg(this.hdsOn))
    .border(this.isGhSelected(it.number) ? { width: 1.2, color: Tokens.accent } : Mat.cardBorder(this.hdsOn))
    .shadow(Mat.rowShadow(this.hdsOn))
    .borderRadius(Tokens.rRow)
    .clip(true)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
    .onClick(() => {
      this.openGhIssue(it);
    })
  }

  @Builder
  cfCard(t: DeskCfTicket) {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        if (t.unread === true) {
          Row()
            .width(7)
            .height(7)
            .borderRadius(Tokens.rPill)
            .backgroundColor(Tokens.accent)
            .margin({ top: 6 })
        }
        Text(t.title !== '' ? t.title : (t.body !== '' ? t.body : t.id))
          .fontSize(Tokens.fsBodyLg)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.fg)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .lineHeight(21)
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      if (t.body !== '') {
        Text(t.body)
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.dim)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }

      Row({ space: 6 }) {
        Text(t.id)
          .fontSize(Tokens.fsCaption)
          .fontFamily('monospace')
          .fontColor(Tokens.dim2)

        Text(deskAppLabel(t.app))
          .fontSize(10.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(t.app === 'balabala' ? Tokens.bucket1 : Tokens.accent)
          .backgroundColor(t.app === 'balabala' ? Tokens.intrBg : Tokens.accentSoft)
          .borderRadius(Tokens.rPill)
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })

        Text(deskCfStatusBadge(t.status).text)
          .fontSize(10.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(deskCfStatusBadge(t.status).ink)
          .backgroundColor(deskCfStatusBadge(t.status).bg)
          .borderRadius(Tokens.rPill)
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })

        if (t.linked_issue_numbers !== undefined && t.linked_issue_numbers.length > 0) {
          Text('#' + String(t.linked_issue_numbers[0]))
            .fontSize(10.5)
            .fontColor(Tokens.accent)
            .backgroundColor(Tokens.accentSoft)
            .borderRadius(Tokens.rPill)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        }

        Blank()

        Text(deskRelTime(t.updated_at > 0 ? t.updated_at : t.created_at))
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim2)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding({ left: 15, right: 15, top: 13, bottom: 13 })
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn))
    .shadow(Mat.rowShadow(this.hdsOn))
    .borderRadius(Tokens.rRow)
    .clip(true)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
    .onClick(() => {
      this.openCfTicket(t);
    })
  }

  @Builder
  tabSheetBuilder() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.sheetKind === 'create') {
          Text('新建工单')
            .fontSize(Tokens.fsBodyLg + 1)
            .fontWeight(FontWeight.Bold)
            .fontColor(Tokens.fg)
            .width('100%')

          Row() {
            Text('所属应用')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim)
            Blank()
            SlidingSegment({
              options: NEW_APP_OPTIONS,
              selected: this.newApp,
              compact: true,
              onSelect: (id: string) => {
                this.newApp = id;
              }
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Row() {
            Text('类型')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim)
            Blank()
            SlidingSegment({
              options: NEW_KIND_OPTIONS,
              selected: this.newKind,
              compact: true,
              onSelect: (id: string) => {
                this.newKind = id;
              }
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Row() {
            Text('优先级')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim)
            Blank()
            SlidingSegment({
              options: NEW_PRIO_OPTIONS,
              selected: this.newPrio,
              compact: true,
              onSelect: (id: string) => {
                this.newPrio = id;
              }
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          TextInput({ placeholder: '一句话概括问题或需求（必填）', text: this.newTitle })
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .placeholderColor(Tokens.dim2)
            .backgroundColor(Tokens.surface2)
            .borderRadius(Tokens.rInput)
            .border({ width: 1, color: Tokens.line })
            .height(44)
            .padding({ left: 12, right: 12 })
            .maxLength(80)
            .onChange((v: string) => {
              this.newTitle = v;
            })

          TextArea({ placeholder: '详细描述复现步骤、现象或预期效果（选填）', text: this.newBody })
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .placeholderColor(Tokens.dim2)
            .backgroundColor(Tokens.surface2)
            .borderRadius(Tokens.rInput)
            .border({ width: 1, color: Tokens.line })
            .height(92)
            .padding(12)
            .onChange((v: string) => {
              this.newBody = v;
            })

          // Optional screenshot picker (max 3)
          Row({ space: 8 }) {
            ForEach(this.newImgs, (img: ImagePart, idx: number) => {
              Row({ space: 5 }) {
                SymbolGlyph($r('sys.symbol.picture'))
                  .fontSize(13)
                  .fontColor([Tokens.accent])
                Text('图 ' + String(idx + 1))
                  .fontSize(Tokens.fsCaption)
                  .fontColor(Tokens.fg)
                SymbolGlyph($r('sys.symbol.xmark'))
                  .fontSize(11)
                  .fontColor([Tokens.dim])
              }
              .padding({ left: 10, right: 8, top: 7, bottom: 7 })
              .borderRadius(Tokens.rPill)
              .backgroundColor(Tokens.accentSoft)
              .onClick(() => {
                Haptics.tap();
                this.removeNewImg(idx);
              })
            }, (img: ImagePart, idx: number) => img.name + '_' + String(idx))

            if (this.newImgs.length < 3) {
              Row({ space: 5 }) {
                SymbolGlyph($r('sys.symbol.plus'))
                  .fontSize(13)
                  .fontColor([Tokens.dim])
                Text('添加截图 (' + String(this.newImgs.length) + '/3)')
                  .fontSize(Tokens.fsCaption)
                  .fontColor(Tokens.dim)
              }
              .padding({ left: 12, right: 12, top: 7, bottom: 7 })
              .borderRadius(Tokens.rPill)
              .backgroundColor(Tokens.surface2)
              .border({ width: 1, color: Tokens.line })
              .onClick(() => {
                void this.pickNewTicketImages();
              })
            }
          }
          .width('100%')

          Row() {
            Text('创建后立即派给 AGY 自动修复')
              .fontSize(Tokens.fsBody)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.fg)
            Blank()
            Toggle({ type: ToggleType.Switch, isOn: this.newDispatch })
              .selectedColor(Tokens.accent)
              .onChange((on: boolean) => {
                this.newDispatch = on;
              })
          }
          .width('100%')
          .padding({ left: 14, right: 12, top: 10, bottom: 10 })
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.surface2)

          Row({ space: 8 }) {
            if (this.sheetBusy) {
              LoadingProgress().width(16).height(16).color(Tokens.accentInk)
            }
            Text(this.sheetBusy ? '提交中…' : (this.newDispatch ? '创建并派给 AGY' : '创建工单'))
              .fontSize(Tokens.fsBodyLg)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.accentInk)
          }
          .width('100%')
          .height(46)
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.accent)
          .opacity(this.sheetBusy ? 0.65 : 1)
          .onClick(() => {
            void this.submitCreateTicket();
          })
        } else if (this.sheetKind === 'more') {
          Text('工单台状态与选项')
            .fontSize(Tokens.fsBodyLg + 1)
            .fontWeight(FontWeight.Bold)
            .fontColor(Tokens.fg)
            .width('100%')

          // Full-Chain Health Lightboard Card
          Column({ space: 8 }) {
            Row() {
              Text('全链路自检灯板')
                .fontSize(Tokens.fsBody)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.fg)
              Blank()
              Text(this.healthOverallLabel())
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.healthOverallInk())
                .backgroundColor(this.healthOverallBg())
                .borderRadius(Tokens.rPill)
                .padding({ left: 8, right: 8, top: 2, bottom: 2 })
            }
            .width('100%')

            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
              if (this.collectorChecks().length > 0) {
                ForEach(this.collectorChecks(), (chk: DeskHealthCheck) => {
                  Row({ space: 5 }) {
                    Row()
                      .width(6)
                      .height(6)
                      .borderRadius(Tokens.rPill)
                      .backgroundColor(this.healthChipInk(chk))
                    Text(chk.label !== '' ? chk.label : chk.id)
                      .fontSize(11)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.healthChipInk(chk))
                  }
                  .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                  .margin({ right: 6, bottom: 6 })
                  .borderRadius(Tokens.rPill)
                  .backgroundColor(this.healthChipBg(chk))
                }, (chk: DeskHealthCheck) => chk.id + ':' + (chk.ok ? '1' : '0'))
              } else {
                Row({ space: 5 }) {
                  Row()
                    .width(6)
                    .height(6)
                    .borderRadius(Tokens.rPill)
                    .backgroundColor(Tokens.dim2)
                  Text('NAS 待首次自检上报')
                    .fontSize(11)
                    .fontColor(Tokens.dim)
                }
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .margin({ right: 6, bottom: 6 })
                .borderRadius(Tokens.rPill)
                .backgroundColor(Tokens.surface)
              }

              Row({ space: 5 }) {
                Row()
                  .width(6)
                  .height(6)
                  .borderRadius(Tokens.rPill)
                  .backgroundColor(this.health !== null && this.health.cloud_sync !== undefined && !this.health.cloud_sync.ok
                    ? Tokens.err : Tokens.doneInk)
                Text('云端同步')
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.health !== null && this.health.cloud_sync !== undefined && !this.health.cloud_sync.ok
                    ? Tokens.err : Tokens.doneInk)
              }
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .margin({ right: 6, bottom: 6 })
              .borderRadius(Tokens.rPill)
              .backgroundColor(this.health !== null && this.health.cloud_sync !== undefined && !this.health.cloud_sync.ok
                ? Tokens.intrBg : Tokens.doneBg)
            }
            .width('100%')

            if (this.healthFailedLines().length > 0) {
              Column({ space: 4 }) {
                ForEach(this.healthFailedLines(), (line: string, idx: number) => {
                  Text(line)
                    .fontSize(Tokens.fsCaption)
                    .fontColor(Tokens.err)
                    .width('100%')
                    .lineHeight(17)
                }, (line: string, idx: number) => String(idx) + ':' + line)
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }

            Text('NAS 上报：' + this.healthNasTimeText() + ' · 云端同步：' +
              (this.lastSyncAt > 0 ? deskFullTime(this.lastSyncAt) : '尚未同步'))
              .fontSize(Tokens.fsCaption)
              .fontColor(Tokens.dim2)
              .width('100%')
          }
          .width('100%')
          .padding(14)
          .borderRadius(Tokens.rInput)
          .backgroundColor(this.hasHealthError() ? Tokens.intrBg : Tokens.surface2)
          .border(this.hasHealthError() ? { width: 0.8, color: Tokens.err } : { width: 0 })

          // Live Worker Status Card
          Column({ space: 6 }) {
            Row() {
              Text('本机 AGY Worker')
                .fontSize(Tokens.fsBody)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.fg)
              Blank()
              Text(this.worker !== null && this.worker.online ? '在线' : '离线')
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.worker !== null && this.worker.online ? Tokens.doneInk : Tokens.dim)
                .backgroundColor(this.worker !== null && this.worker.online ? Tokens.doneBg : Tokens.surface)
                .borderRadius(Tokens.rPill)
                .padding({ left: 8, right: 8, top: 2, bottom: 2 })
            }
            .width('100%')

            Text(this.worker !== null && this.worker.online
              ? '模型：' + (this.worker.model !== '' ? this.worker.model : '默认') +
                ' · 活跃 ' + String(this.worker.active_jobs.length) + ' 单 · 上次心跳 ' + deskRelTime(this.worker.received_at)
              : '电脑关机离线属正常状态，开机运行 agy_worker 自动连接')
              .fontSize(Tokens.fsCaption)
              .fontColor(Tokens.dim)
              .width('100%')
          }
          .width('100%')
          .padding(14)
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.surface2)

          Row() {
            Text('按应用筛选')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim)
            Blank()
            SlidingSegment({
              options: APP_FILTER_OPTIONS,
              selected: this.appFilter,
              compact: true,
              onSelect: (id: string) => {
                this.appFilter = id;
              }
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Row() {
            Text(this.wfTab === 'cf' ? '返回主流程（四阶段）' : '查看应用内原始工单')
              .fontSize(Tokens.fsBodyLg)
              .fontColor(Tokens.fg)
            Blank()
            Text(this.wfTab === 'cf'
              ? ''
              : (this.countUnlinkedCf() > 0 ? String(this.countUnlinkedCf()) + ' 条待转' : String(this.cfTickets.length) + ' 条'))
              .fontSize(Tokens.fsCaption)
              .fontColor(Tokens.dim2)
              .margin({ right: 6 })
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([Tokens.dim2])
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 13, bottom: 13 })
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.surface2)
          .onClick(() => {
            this.wfTab = this.wfTab === 'cf' ? 'todo' : 'cf';
            this.closeTabSheet();
          })

          Row() {
            Text('全部工单标为已读')
              .fontSize(Tokens.fsBodyLg)
              .fontColor(Tokens.accent)
            Blank()
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(16).fontColor([Tokens.accent])
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 13, bottom: 13 })
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.accentSoft)
          .onClick(() => {
            void this.doMarkAllRead();
          })
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 8, bottom: Math.max(24, this.bottomInset + 18) })
    }
    .scrollBar(BarState.Off)
  }

  @Builder
  listPaneContent() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Column() {
        this.topHeader()

        if (this.searching) {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.magnifyingglass'))
              .fontSize(15)
              .fontColor([Tokens.dim2])
            TextInput({ placeholder: '搜标题、#编号、FB工单号…', text: this.query })
              .fontSize(Tokens.fsBody)
              .fontColor(Tokens.fg)
              .placeholderColor(Tokens.dim2)
              .backgroundColor(Color.Transparent)
              .layoutWeight(1)
              .height(36)
              .padding({ left: 0, right: 0 })
              .onChange((v: string) => {
                this.query = v;
              })
            if (this.query !== '') {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(14)
                .fontColor([Tokens.dim])
                .padding(6)
                .onClick(() => {
                  this.query = '';
                })
            }
          }
          .width('calc(100% - 32vp)')
          .constraintSize({ maxWidth: this.panelMaxWidth() })
          .padding({ left: 12, right: 8 })
          .margin({ bottom: 8 })
          .borderRadius(Tokens.rInput)
          .backgroundColor(Mat.cardBg(this.hdsOn))
          .border(Mat.cardBorder(this.hdsOn))
        }

        // Clean 4-Stage Workflow Segment (no cramped numbers)
        if (this.wfTab !== 'cf') {
          Row() {
            SlidingSegment({
              options: WF_STAGE_OPTIONS,
              selected: this.wfTab,
              compact: true,
              onSelect: (id: string) => {
                this.wfTab = id;
              }
            })
          }
          .width('100%')
          .constraintSize({ maxWidth: this.panelMaxWidth() + 32 })
          .padding({ left: 16, right: 16, bottom: 8 })
        } else {
          Row() {
            Text('应用内原始工单 (' + String(this.cfTickets.length) + ')')
              .fontSize(Tokens.fsFoot)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.fg)
            Blank()
            Text('返回主流程')
              .fontSize(Tokens.fsCaption)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.accent)
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              .borderRadius(Tokens.rPill)
              .backgroundColor(Tokens.accentSoft)
              .onClick(() => {
                Haptics.tap();
                this.wfTab = 'todo';
              })
          }
          .width('100%')
          .constraintSize({ maxWidth: this.panelMaxWidth() + 32 })
          .padding({ left: 16, right: 16, bottom: 8 })
          .alignItems(VerticalAlign.Center)
        }

        // System Health Fault Banner (ONLY shown when overall === 'error')
        if (this.hasHealthError()) {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle_fill'))
              .fontSize(15)
              .fontColor([Tokens.err])
            Column({ space: 2 }) {
              Text('链路异常：' + this.healthHeadline())
                .fontSize(Tokens.fsFoot)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.err)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text('点击查看全链路自检灯板与排查详情')
                .fontSize(Tokens.fsCaption)
                .fontColor(Tokens.dim)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(13)
              .fontColor([Tokens.err])
          }
          .width('calc(100% - 32vp)')
          .constraintSize({ maxWidth: this.panelMaxWidth() })
          .padding({ left: 12, right: 12, top: 9, bottom: 9 })
          .margin({ bottom: 8 })
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.intrBg)
          .border({ width: 0.8, color: Tokens.err })
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
          .onClick(() => {
            this.openTabSheet('more');
          })
        }

        // Live Worker Active Running Banner
        if (this.activeWorkerJob() !== null) {
          Row({ space: 10 }) {
            Row()
              .width(8)
              .height(8)
              .borderRadius(Tokens.rPill)
              .backgroundColor(Tokens.askInk)
            Column({ space: 2 }) {
              Text('AGY 正在修 #' + String((this.activeWorkerJob() as DeskWorkerActiveJob).issue_number) +
                ' · ' + deskCleanTitle((this.activeWorkerJob() as DeskWorkerActiveJob).title, (this.activeWorkerJob() as DeskWorkerActiveJob).app))
                .fontSize(Tokens.fsFoot)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.fg)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text((this.activeWorkerJob() as DeskWorkerActiveJob).phase + ' · 已耗时 ' +
                deskFormatDuration((this.activeWorkerJob() as DeskWorkerActiveJob).elapsed_sec))
                .fontSize(Tokens.fsCaption)
                .fontColor(Tokens.dim)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(13)
              .fontColor([Tokens.askInk])
          }
          .width('calc(100% - 32vp)')
          .constraintSize({ maxWidth: this.panelMaxWidth() })
          .padding({ left: 12, right: 12, top: 9, bottom: 9 })
          .margin({ bottom: 8 })
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.askBg)
          .border({ width: 0.8, color: Tokens.askInk })
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
          .onClick(() => {
            const job: DeskWorkerActiveJob | null = this.activeWorkerJob();
            if (job !== null) {
              this.openIssueByNumber(job.issue_number, job.title);
            }
          })
        }

        // Subtle Acceptance Reminder Pill (when user has ready-to-verify builds while viewing another tab)
        if (this.wfTab !== 'accept' && this.wfTab !== 'cf' && this.countBucket('accept') > 0) {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(14)
              .fontColor([Tokens.doneInk])
            Text('有 ' + String(this.countBucket('accept')) + ' 条已修好待验收，点击去真机确认')
              .fontSize(Tokens.fsCaption)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.doneInk)
              .layoutWeight(1)
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(12)
              .fontColor([Tokens.doneInk])
          }
          .width('calc(100% - 32vp)')
          .constraintSize({ maxWidth: this.panelMaxWidth() })
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .margin({ bottom: 8 })
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.doneBg)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
          .onClick(() => {
            Haptics.tap();
            this.wfTab = 'accept';
          })
        }

        // Pull-to-refresh list
        Refresh({ refreshing: $$this.pullRefreshing }) {
          List({ space: 9 }) {
            if (this.errText !== '' && !this.loadedOnce) {
              ListItem() {
                Column({ space: 10 }) {
                  Text(this.errText)
                    .fontSize(Tokens.fsBody)
                    .fontColor(Tokens.err)
                  Text('重试')
                    .fontSize(Tokens.fsBody)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(Tokens.accentInk)
                    .padding({ left: 18, right: 18, top: 8, bottom: 8 })
                    .borderRadius(Tokens.rPill)
                    .backgroundColor(Tokens.accent)
                    .onClick(() => {
                      void this.doFullSync(false);
                    })
                }
                .width('100%')
                .padding({ top: 56, bottom: 56 })
                .alignItems(HorizontalAlign.Center)
              }
            } else if (this.wfTab === 'cf') {
              if (this.filteredCf().length === 0) {
                ListItem() {
                  Column({ space: 6 }) {
                    SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
                      .fontSize(30)
                      .fontColor([Tokens.dim2])
                    Text(this.query !== '' ? '没有匹配的应用内工单' : '暂无应用内工单')
                      .fontSize(Tokens.fsBody)
                      .fontColor(Tokens.dim)
                  }
                  .width('100%')
                  .padding({ top: 64, bottom: 64 })
                  .alignItems(HorizontalAlign.Center)
                }
              } else {
                ForEach(this.filteredCf(), (t: DeskCfTicket) => {
                  ListItem() {
                    this.cfCard(t)
                  }
                }, (t: DeskCfTicket) => t.id + ':' + t.status + ':' + String(t.updated_at) + ':' + (t.unread === true ? '1' : '0'))
              }
            } else {
              if (this.filteredIssues().length === 0) {
                ListItem() {
                  Column({ space: 6 }) {
                    SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
                      .fontSize(30)
                      .fontColor([Tokens.ok])
                    Text(this.query !== ''
                      ? '没有匹配的工单'
                      : (this.wfTab === 'todo'
                        ? '当前没有待处理工单'
                        : (this.wfTab === 'running'
                          ? '当前没有正在修复中的工单'
                          : (this.wfTab === 'accept' ? '暂无待验收工单' : '暂无已完结工单'))))
                      .fontSize(Tokens.fsBody)
                      .fontColor(Tokens.dim)
                  }
                  .width('100%')
                  .padding({ top: 64, bottom: 64 })
                  .alignItems(HorizontalAlign.Center)
                }
              } else {
                ForEach(this.filteredIssues(), (it: DeskGhIssue) => {
                  ListItem() {
                    this.ghCard(it)
                  }
                  .swipeAction(deskClassifyBucket(it) !== 'done'
                    ? {
                        end: {
                          builder: () => {
                            this.ghSwipeActions(it);
                          }
                        },
                        edgeEffect: SwipeEdgeEffect.Spring
                      }
                    : {
                        edgeEffect: SwipeEdgeEffect.None
                      })
                }, (it: DeskGhIssue) => String(it.number) + ':' + it.state + ':' + it.agent_status + ':' +
                  (it.release_version !== undefined ? it.release_version : '') + ':' + it.updated_at + ':' + (it.unread ? '1' : '0'))
              }
            }

            ListItem() {
              Row().height(this.bottomInset + 140)
            }
          }
          .width('100%')
          .height('100%')
          .constraintSize({ maxWidth: this.panelMaxWidth() + 32 })
          .padding({ left: 16, right: 16, top: 4 })
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        }
        .layoutWeight(1)
        .width('100%')
        .onRefreshing(() => {
          void this.doFullSync(false);
        })
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Center)

      // Floating + Create Ticket FAB (matches SessionOverlays flagship glass FAB)
      Stack({ alignContent: Alignment.Center }) {
        if (this.hdsOn) {
          Column()
            .width('100%')
            .height('100%')
            .borderRadius(Tokens.rXl)
            .linearGradient({
              angle: 168,
              colors: [[this.themeDark ? '#38FFFFFF' : '#B8FFFFFF', 0.0], ['#00FFFFFF', 0.62]]
            })
            .hitTestBehavior(HitTestMode.None)
        }
        SymbolGlyph($r('sys.symbol.plus'))
          .fontSize(24)
          .fontWeight(FontWeight.Medium)
          .fontColor([this.hdsOn ? (this.themeDark ? '#F8FAFC' : Tokens.fg) : Tokens.accentInk])
      }
      .width(54)
      .height(54)
      .borderRadius(Tokens.rXl)
      .backgroundColor(this.hdsOn
        ? (Mat.isNativeSupported() ? Color.Transparent : (this.themeDark ? '#EB1C2333' : '#F5FFFFFF'))
        : Tokens.accent)
      .backdropBlur(this.hdsOn && !Mat.isNativeSupported() ? (this.themeDark ? 20 : 26) : 0)
      .systemMaterial(Mat.fab(this.hdsOn))
      .border({
        width: this.hdsOn ? 1 : 0,
        color: this.hdsOn ? (this.themeDark ? '#47FFFFFF' : '#D9FFFFFF') : Color.Transparent
      })
      .shadow(this.hdsOn
        ? { radius: 22, color: this.themeDark ? '#66000000' : '#261C2C4D', offsetY: 8 }
        : { radius: 10, color: Tokens.accentGlow, offsetY: 4 })
      .margin({ right: 20, bottom: this.bottomInset + 92 })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
      .accessibilityText('新建工单')
      .onClick(() => {
        this.openTabSheet('create');
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.themeBg)
  }

  build() {
    Column() {
      if (this.isSplitLayout()) {
        Row() {
          if (!this.listCollapsed) {
            Column() {
              this.listPaneContent()
            }
            .width('38%')
            .constraintSize({ minWidth: 276, maxWidth: 360 })
            .height('100%')
            .border({ width: { right: 0.5 }, color: Tokens.line })
          }

          Column() {
            if (this.selectedKey() !== '') {
              DeskDetailView({
                detailKey: this.selectedKey(),
                kind: this.selKind,
                issueNum: this.selIssueNum,
                cfId: this.selCfId,
                initialTitle: this.selTitle,
                embedded: true,
                listCollapsed: this.listCollapsed,
                onToggleList: () => {
                  this.listCollapsed = !this.listCollapsed;
                }
              })
            } else {
              Column({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
                  .fontSize(34)
                  .fontColor([Tokens.accent])
                Text('选择一条工单开始处理')
                  .fontSize(Tokens.fsBodyLg + 1)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Tokens.fg)
                Text('支持一键派给本机 AGY 自动修单、真机验收关单与一键播报简化版更新至 QQ 群')
                  .fontSize(Tokens.fsFoot)
                  .fontColor(Tokens.dim)
                  .textAlign(TextAlign.Center)
                  .constraintSize({ maxWidth: 320 })
                  .lineHeight(20)
              }
              .width('100%')
              .height('100%')
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
              .padding(24)
            }
          }
          .layoutWeight(1)
          .height('100%')
          .backgroundColor(this.themeBg)
        }
        .width('100%')
        .height('100%')
      } else {
        this.listPaneContent()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.themeBg)
    .bindSheet($$this.sheetOpen, this.tabSheetBuilder(),
      Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => {
        this.sheetOpen = false;
      }))
  }
}
