import { HdsNavDestination, HdsNavigationTitleBarOptions } from '@kit.UIDesignKit';
import { PageHeader, buildTransparentHdsTitle } from '../../common/Chrome';
import { copyText } from '../../common/Clipboard';
import { DeskClient } from '../../common/DeskClient';
import { Haptics } from '../../common/Haptics';
import { Mat } from '../../common/Mat';
import { MdBlock, parseMd } from '../../common/Md';
import { SegmentOption, SlidingSegment } from '../../common/SlidingSegment';
import { Toast } from '../../common/Toast';
import { Tokens } from '../../common/Tokens';
import { DeskDetailParam } from '../../common/Types';
import { MdBody } from '../MdBody';
import {
  DeskBadgeStyle,
  DeskBodyParts,
  DeskBootstrap,
  DeskCfDispatchResp,
  DeskCfReply,
  DeskCfTicket,
  DeskGhComment,
  DeskGhIssue,
  DeskImageRef,
  DeskIssueDetailResp,
  DeskLogFold,
  QUICK_DISPATCH_CHIPS,
  QUICK_REPLY_CHIPS,
  deskAgentBadge,
  deskAppLabel,
  deskCfStatusBadge,
  deskCleanTitle,
  deskExtractImages,
  deskFullTime,
  deskIsUserReply,
  deskSplitBodyAndLogs
} from './DeskModels';

const MODE_OPTIONS: SegmentOption[] = [
  { id: 'fix', label: '修复并编译' },
  { id: 'investigate', label: '仅排查原因' }
];

const APP_OPTIONS: SegmentOption[] = [
  { id: 'balabala', label: 'BalaBala' },
  { id: 'agent-mobile', label: 'Agent Mobile' }
];

const PRIO_OPTIONS: SegmentOption[] = [
  { id: 'high', label: '高优' },
  { id: 'medium', label: '中' },
  { id: 'low', label: '低' }
];

const REPLY_STATUS_OPTIONS: SegmentOption[] = [
  { id: 'doing', label: '处理中' },
  { id: 'done', label: '已解决' },
  { id: '', label: '不改状态' }
];

const CF_STATUS_OPTIONS: SegmentOption[] = [
  { id: 'open', label: '待处理' },
  { id: 'doing', label: '处理中' },
  { id: 'done', label: '已解决' },
  { id: 'wontfix', label: '不处理' }
];

/**
 * 原生开发者工单详情页（同时支持 GitHub Issue 与 CF 应用内工单）：
 * - 截图横向画廊（带鉴权缓存到本地后直连原生大屏预览 bigImg）
 * - 正文与 AGY 修复报告复用 MdBody 全量 GFM 渲染，诊断日志默认折叠并支持一键复制
 * - 底部拇指操作栏 + 统一单通道 .bindSheet（派给 AGY 修 / 回复 App 用户 / 写评论 / 更多）
 */
@Component
export struct DeskDetailPage {
  @Consume('stack') rootStack: NavPathStack;
  param: DeskDetailParam = { kind: 'gh', issueNum: 0, cfId: '', title: '' };

  @StorageLink('topInset') topInset: number = 40;
  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('themeBg') themeBg: string = Tokens.bg;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('wideScreen') wideScreen: boolean = false;

  @State private issue: DeskGhIssue | null = null;
  @State private linkedCf: DeskCfTicket[] = [];
  @State private cfTicket: DeskCfTicket | null = null;
  @State private loading: boolean = true;
  @State private errText: string = '';

  @State private bodyBlocks: MdBlock[] = [];
  @State private logFolds: DeskLogFold[] = [];
  @State private openLogs: number[] = [];
  @State private galleryRefs: DeskImageRef[] = [];
  @State private resolvedImgs: Record<string, string> = {};
  @State private imgRev: number = 0;

  // Single unified bottom sheet state
  @State private sheetOpen: boolean = false;
  @State private sheetKind: string = ''; // 'dispatch' | 'reply' | 'comment' | 'more'
  @State private sheetBusy: boolean = false;

  // Dispatch form
  @State private dispMode: string = 'fix';
  @State private dispApp: string = 'balabala';
  @State private dispNote: string = '';

  // Reply CF form
  @State private replyStatus: string = 'doing';
  @State private replyText: string = '';

  // GH Comment form
  @State private commentText: string = '';

  private owner: string = 'hyfdracula';
  private repo: string = 'feedback-hub';
  private loadSeq: number = 0;

  aboutToAppear(): void {
    const cached: DeskBootstrap | null = DeskClient.loadCached();
    if (cached !== null) {
      if (cached.config !== undefined) {
        if (cached.config.github_owner !== '') {
          this.owner = cached.config.github_owner;
        }
        if (cached.config.github_repo !== '') {
          this.repo = cached.config.github_repo;
        }
      }
      if (this.param.kind === 'gh' && this.param.issueNum > 0) {
        for (let i = 0; i < cached.github_issues.length; i++) {
          if (cached.github_issues[i].number === this.param.issueNum) {
            this.issue = cached.github_issues[i];
            this.dispApp = this.issue.app !== '' ? this.issue.app : 'balabala';
            break;
          }
        }
      } else if (this.param.kind === 'cf' && this.param.cfId !== '') {
        for (let i = 0; i < cached.cf_tickets.length; i++) {
          if (cached.cf_tickets[i].id === this.param.cfId) {
            this.cfTicket = cached.cf_tickets[i];
            this.dispApp = this.cfTicket.app !== '' ? this.cfTicket.app : 'balabala';
            this.rebuildCfMedia(this.cfTicket);
            break;
          }
        }
      }
    }
    void this.loadDetail(false);
  }

  private async loadDetail(forceRefresh: boolean): Promise<void> {
    this.loading = true;
    this.errText = '';
    const seq: number = ++this.loadSeq;
    try {
      if (this.param.kind === 'gh' && this.param.issueNum > 0) {
        const res: DeskIssueDetailResp = await DeskClient.getIssueDetail(this.param.issueNum, forceRefresh);
        if (seq !== this.loadSeq) {
          return;
        }
        this.applyGhDetail(res.issue, res.linked_cf_tickets);
      } else if (this.param.kind === 'cf' && this.param.cfId !== '') {
        const t: DeskCfTicket = await DeskClient.getCfTicket(this.param.cfId);
        if (seq !== this.loadSeq) {
          return;
        }
        this.cfTicket = t;
        this.dispApp = t.app !== '' ? t.app : 'balabala';
        this.rebuildCfMedia(t);
      }
    } catch (e) {
      if (seq !== this.loadSeq) {
        return;
      }
      const msg: string = (e as Error).message;
      this.errText = msg !== '' ? msg : '加载工单详情失败';
      Toast.err(this.errText);
    } finally {
      if (seq === this.loadSeq) {
        this.loading = false;
      }
    }
  }

  private applyGhDetail(it: DeskGhIssue, linked: DeskCfTicket[]): void {
    this.issue = it;
    this.linkedCf = linked;
    this.dispApp = it.app !== '' ? it.app : 'balabala';
    const rawBody: string = it.body !== '' ? it.body : (it.body_preview !== undefined ? it.body_preview : '');
    const parts: DeskBodyParts = deskSplitBodyAndLogs(rawBody);
    this.bodyBlocks = parts.cleanMd !== '' ? parseMd(parts.cleanMd) : [];
    this.logFolds = parts.logs;
    this.galleryRefs = deskExtractImages(rawBody, linked, this.owner, this.repo);
    void this.resolveGalleryImages(this.galleryRefs);
  }

  private rebuildCfMedia(t: DeskCfTicket): void {
    this.bodyBlocks = t.body !== '' ? parseMd(t.body) : [];
    this.logFolds = [];
    this.galleryRefs = deskExtractImages('', [t], this.owner, this.repo);
    void this.resolveGalleryImages(this.galleryRefs);
  }

  private async resolveGalleryImages(refs: DeskImageRef[]): Promise<void> {
    for (let i = 0; i < refs.length; i++) {
      const ref: DeskImageRef = refs[i];
      if (this.resolvedImgs[ref.key] !== undefined && this.resolvedImgs[ref.key] !== '') {
        continue;
      }
      const uri: string = await DeskClient.downloadAuthImage(ref.apiPath);
      if (uri !== '') {
        this.resolvedImgs[ref.key] = uri;
        this.imgRev += 1;
      }
    }
  }

  private headerTitle(): string {
    if (this.param.kind === 'gh') {
      return '#' + String(this.param.issueNum);
    }
    return this.param.cfId !== '' ? this.param.cfId : '工单详情';
  }

  private headerSub(): string {
    if (this.param.kind === 'gh' && this.issue !== null) {
      if (this.issue.state === 'closed') {
        return '已关闭';
      }
      const ag: DeskBadgeStyle | null = deskAgentBadge(this.issue.agent_status);
      return ag !== null ? ag.text : '待处理';
    }
    if (this.param.kind === 'cf' && this.cfTicket !== null) {
      return deskCfStatusBadge(this.cfTicket.status).text;
    }
    return '';
  }

  private hasBeenDispatched(): boolean {
    if (this.issue === null) {
      return false;
    }
    if (this.issue.agent_status !== '') {
      return true;
    }
    const comments: DeskGhComment[] = this.issue.comments !== undefined ? this.issue.comments : [];
    for (let i = 0; i < comments.length; i++) {
      if (comments[i].body.indexOf('<!-- agent-mandate:') >= 0) {
        return true;
      }
    }
    return false;
  }

  private primaryCfTicket(): DeskCfTicket | null {
    if (this.param.kind === 'cf') {
      return this.cfTicket;
    }
    return this.linkedCf.length > 0 ? this.linkedCf[0] : null;
  }

  private openSheet(kind: string): void {
    Haptics.tap();
    this.sheetKind = kind;
    this.sheetBusy = false;
    if (kind === 'dispatch') {
      this.dispMode = 'fix';
      this.dispNote = '';
      if (this.issue !== null && this.issue.app !== '') {
        this.dispApp = this.issue.app;
      } else if (this.cfTicket !== null && this.cfTicket.app !== '') {
        this.dispApp = this.cfTicket.app;
      }
    } else if (kind === 'reply') {
      const cf: DeskCfTicket | null = this.primaryCfTicket();
      this.replyStatus = cf !== null && cf.status === 'done' ? 'done' : 'doing';
      this.replyText = '';
    } else if (kind === 'comment') {
      this.commentText = '';
    }
    this.sheetOpen = true;
  }

  private closeSheet(): void {
    this.sheetOpen = false;
    this.sheetBusy = false;
  }

  private async submitDispatch(): Promise<void> {
    if (this.sheetBusy) {
      return;
    }
    this.sheetBusy = true;
    try {
      if (this.param.kind === 'gh' && this.issue !== null) {
        const res: DeskIssueDetailResp = await DeskClient.dispatchIssue(
          this.issue.number,
          this.dispNote.trim(),
          this.dispMode,
          this.dispApp
        );
        this.applyGhDetail(res.issue, res.linked_cf_tickets);
        this.closeSheet();
        Haptics.success();
        Toast.ok('已派单给 AGY (#' + String(res.issue.number) + ')');
      } else if (this.param.kind === 'cf' && this.cfTicket !== null) {
        const res: DeskCfDispatchResp = await DeskClient.dispatchCfTicket(
          this.cfTicket.id,
          this.dispNote.trim(),
          this.dispMode,
          this.cfTicket.app
        );
        this.closeSheet();
        Haptics.success();
        Toast.ok('已建单并派给 AGY (#' + String(res.issue_number) + ')');
        if (res.issue_number > 0) {
          this.param = {
            kind: 'gh',
            issueNum: res.issue_number,
            cfId: '',
            title: this.cfTicket.title
          };
          void this.loadDetail(false);
        }
      }
    } catch (e) {
      const msg: string = (e as Error).message;
      Toast.err(msg !== '' ? msg : '派单失败');
    } finally {
      this.sheetBusy = false;
    }
  }

  private async submitCfReply(): Promise<void> {
    const cf: DeskCfTicket | null = this.primaryCfTicket();
    if (cf === null || this.sheetBusy) {
      return;
    }
    const text: string = this.replyText.trim();
    if (text === '') {
      Toast.err('请输入回复内容');
      return;
    }
    this.sheetBusy = true;
    try {
      const updated: DeskCfTicket = await DeskClient.replyCfTicket(cf.id, text, this.replyStatus);
      if (this.param.kind === 'cf') {
        this.cfTicket = updated;
      } else {
        const nextLinked: DeskCfTicket[] = [];
        for (let i = 0; i < this.linkedCf.length; i++) {
          nextLinked.push(this.linkedCf[i].id === updated.id ? updated : this.linkedCf[i]);
        }
        this.linkedCf = nextLinked;
      }
      this.closeSheet();
      Haptics.success();
      Toast.ok('已发送回复给 App 用户');
    } catch (e) {
      const msg: string = (e as Error).message;
      Toast.err(msg !== '' ? msg : '发送失败');
    } finally {
      this.sheetBusy = false;
    }
  }

  private async submitGhComment(): Promise<void> {
    if (this.issue === null || this.sheetBusy) {
      return;
    }
    const text: string = this.commentText.trim();
    if (text === '') {
      Toast.err('请输入评论内容');
      return;
    }
    this.sheetBusy = true;
    try {
      const res: DeskIssueDetailResp = await DeskClient.addIssueComment(this.issue.number, text);
      this.applyGhDetail(res.issue, res.linked_cf_tickets);
      this.closeSheet();
      Haptics.success();
      Toast.ok('评论已发布');
    } catch (e) {
      const msg: string = (e as Error).message;
      Toast.err(msg !== '' ? msg : '发布失败');
    } finally {
      this.sheetBusy = false;
    }
  }

  private async updateGhPriority(prio: string): Promise<void> {
    if (this.issue === null) {
      return;
    }
    const nextLabels: string[] = [];
    for (let i = 0; i < this.issue.labels.length; i++) {
      if (!this.issue.labels[i].startsWith('priority:')) {
        nextLabels.push(this.issue.labels[i]);
      }
    }
    nextLabels.push('priority:' + prio);
    this.closeSheet();
    try {
      const upd: DeskGhIssue = await DeskClient.setIssueLabels(this.issue.number, nextLabels);
      upd.comments = this.issue.comments;
      this.applyGhDetail(upd, this.linkedCf);
      Haptics.success();
      Toast.ok('优先级已更新');
    } catch (e) {
      Toast.err((e as Error).message || '更新失败');
    }
  }

  private async updateGhApp(appSlug: string): Promise<void> {
    if (this.issue === null) {
      return;
    }
    const nextLabels: string[] = [];
    for (let i = 0; i < this.issue.labels.length; i++) {
      if (!this.issue.labels[i].startsWith('app:')) {
        nextLabels.push(this.issue.labels[i]);
      }
    }
    nextLabels.push('app:' + appSlug);
    this.closeSheet();
    try {
      const upd: DeskGhIssue = await DeskClient.setIssueLabels(this.issue.number, nextLabels);
      upd.comments = this.issue.comments;
      this.applyGhDetail(upd, this.linkedCf);
      Haptics.success();
      Toast.ok('所属应用已更新');
    } catch (e) {
      Toast.err((e as Error).message || '更新失败');
    }
  }

  private async toggleGhState(): Promise<void> {
    if (this.issue === null) {
      return;
    }
    const nextState: string = this.issue.state === 'closed' ? 'open' : 'closed';
    this.closeSheet();
    try {
      const upd: DeskGhIssue = await DeskClient.setIssueState(this.issue.number, nextState);
      upd.comments = this.issue.comments;
      this.applyGhDetail(upd, this.linkedCf);
      Haptics.success();
      Toast.ok(nextState === 'closed' ? '工单已关闭' : '工单已重新打开');
    } catch (e) {
      Toast.err((e as Error).message || '操作失败');
    }
  }

  private async updateCfStatus(st: string): Promise<void> {
    if (this.cfTicket === null) {
      return;
    }
    this.closeSheet();
    try {
      const upd: DeskCfTicket = await DeskClient.setCfStatus(this.cfTicket.id, st);
      this.cfTicket = upd;
      Haptics.success();
      Toast.ok('状态已更新');
    } catch (e) {
      Toast.err((e as Error).message || '更新失败');
    }
  }

  private isLogExpanded(idx: number): boolean {
    return this.openLogs.indexOf(idx) >= 0;
  }

  private toggleLogFold(idx: number): void {
    Haptics.tap();
    const pos: number = this.openLogs.indexOf(idx);
    const next: number[] = [];
    for (let i = 0; i < this.openLogs.length; i++) {
      if (this.openLogs[i] !== idx) {
        next.push(this.openLogs[i]);
      }
    }
    if (pos < 0) {
      next.push(idx);
    }
    this.openLogs = next;
  }

  private panelMaxWidth(): number {
    return this.wideScreen ? 720 : 540;
  }

  @Builder
  headerStack() {
    Column() {
      PageHeader({
        title: this.headerTitle(),
        subtitle: this.headerSub(),
        padTop: true,
        immersive: true,
        rightKind: 'glyph',
        rightGlyph: '\u21bb',
        rightBusy: this.loading,
        hasRight2: false,
        onBack: () => {
          this.rootStack.pop();
        },
        onRight: () => {
          void this.loadDetail(true);
        }
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
  }

  private hdsTitle(): HdsNavigationTitleBarOptions {
    const builder: CustomBuilder = (): void => {
      this.headerStack();
    };
    return buildTransparentHdsTitle(builder);
  }

  @Builder
  gallerySection() {
    if (this.galleryRefs.length > 0) {
      Column({ space: 10 }) {
        Row() {
          Text('截图附件 (' + String(this.galleryRefs.length) + ')')
            .fontSize(Tokens.fsCaption)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.dim2)
            .letterSpacing(0.8)
          Blank()
          Text('点击查看大图')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
        }
        .width('100%')

        Scroll() {
          Row({ space: 10 }) {
            ForEach(this.galleryRefs, (g: DeskImageRef) => {
              Stack({ alignContent: Alignment.Center }) {
                if (this.resolvedImgs[g.key] !== undefined && this.resolvedImgs[g.key] !== '') {
                  Image(this.resolvedImgs[g.key])
                    .width(106)
                    .height(106)
                    .borderRadius(Tokens.rMd)
                    .objectFit(ImageFit.Cover)
                    .border({ width: 0.5, color: Tokens.line })
                    .onClick(() => {
                      Haptics.tap();
                      AppStorage.setOrCreate('bigImg', this.resolvedImgs[g.key]);
                    })
                } else {
                  LoadingProgress()
                    .width(20)
                    .height(20)
                    .color(Tokens.accent)
                }
              }
              .width(106)
              .height(106)
              .borderRadius(Tokens.rMd)
              .backgroundColor(Tokens.surface2)
            }, (g: DeskImageRef) => g.key + ':' + String(this.imgRev))
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
      }
      .width('100%')
      .padding(14)
      .borderRadius(Tokens.rRow)
      .backgroundColor(Mat.cardBg(this.hdsOn))
      .border(Mat.cardBorder(this.hdsOn))
      .shadow(Mat.rowShadow(this.hdsOn))
    }
  }

  @Builder
  logsSection() {
    if (this.logFolds.length > 0) {
      Column({ space: 8 }) {
        ForEach(this.logFolds, (log: DeskLogFold, idx: number) => {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.doc_text_fill'))
                .fontSize(15)
                .fontColor([Tokens.accent])
              Text(log.summary)
                .fontSize(Tokens.fsBody)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.fg)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text('复制')
                .fontSize(Tokens.fsCaption)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.accent)
                .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                .borderRadius(Tokens.rPill)
                .backgroundColor(Tokens.accentSoft)
                .onClick(() => {
                  void copyText(log.content, '诊断日志已复制');
                })
              SymbolGlyph(this.isLogExpanded(idx) ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
                .fontSize(13)
                .fontColor([Tokens.dim2])
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .onClick(() => {
              this.toggleLogFold(idx);
            })

            if (this.isLogExpanded(idx)) {
              Text(log.content)
                .fontSize(11.5)
                .fontFamily('monospace')
                .fontColor(Tokens.dim)
                .lineHeight(17)
                .width('100%')
                .padding(10)
                .borderRadius(Tokens.rSm)
                .backgroundColor(Tokens.surface2)
                .copyOption(CopyOptions.LocalDevice)
            }
          }
          .width('100%')
          .padding(13)
          .borderRadius(Tokens.rRow)
          .backgroundColor(Mat.cardBg(this.hdsOn))
          .border(Mat.cardBorder(this.hdsOn))
        }, (log: DeskLogFold, idx: number) => 'log_' + String(idx) + '_' + log.summary)
      }
      .width('100%')
    }
  }

  @Builder
  cfRepliesCard(cf: DeskCfTicket, cardTitle: string) {
    Column({ space: 10 }) {
      Row() {
        Text(cardTitle)
          .fontSize(Tokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.dim2)
        Blank()
        Text(deskCfStatusBadge(cf.status).text)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(deskCfStatusBadge(cf.status).ink)
          .backgroundColor(deskCfStatusBadge(cf.status).bg)
          .borderRadius(Tokens.rPill)
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
      }
      .width('100%')

      if (cf.app_version !== '' || cf.env !== '') {
        Text([cf.app_version, cf.env].filter((s: string) => s !== '').join(' · '))
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim2)
          .width('100%')
      }

      if (cf.replies !== undefined && cf.replies.length > 0) {
        Column({ space: 8 }) {
          ForEach(cf.replies, (r: DeskCfReply, idx: number) => {
            Column({ space: 4 }) {
              Row() {
                Text(deskIsUserReply(r) ? '用户' : '开发者回复')
                  .fontSize(Tokens.fsCaption)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(deskIsUserReply(r) ? Tokens.fg : Tokens.accent)
                Blank()
                Text(deskFullTime(r.at))
                  .fontSize(Tokens.fsCaption)
                  .fontColor(Tokens.dim2)
              }
              .width('100%')
              Text(r.text)
                .fontSize(Tokens.fsBody)
                .fontColor(Tokens.fg)
                .lineHeight(20)
                .width('100%')
            }
            .width('100%')
            .padding(11)
            .borderRadius(Tokens.rSm)
            .backgroundColor(Tokens.surface2)
          }, (r: DeskCfReply, idx: number) => 'cfr_' + String(idx) + '_' + String(r.at))
        }
        .width('100%')
      } else {
        Text('尚未回复该用户，点下方「回复用户」即可直达对方应用内反馈页。')
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.dim)
          .width('100%')
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(Tokens.rRow)
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border({ width: 1, color: Tokens.accentSoft })
    .shadow(Mat.rowShadow(this.hdsOn))
  }

  @Builder
  commentCard(c: DeskGhComment) {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Text(c.author !== '' ? c.author : 'developer')
          .fontSize(Tokens.fsFoot)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.fg)
        if (c.body.indexOf('<!-- agent-mandate:') >= 0) {
          Text('派单指令')
            .fontSize(10.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.runInk)
            .backgroundColor(Tokens.runBg)
            .borderRadius(Tokens.rPill)
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
        } else if (c.body.indexOf('AGY') >= 0 || c.body.indexOf('修复报告') >= 0) {
          Text('AGY 报告')
            .fontSize(10.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.doneInk)
            .backgroundColor(Tokens.doneBg)
            .borderRadius(Tokens.rPill)
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
        }
        Blank()
        Text(deskFullTime(c.created_at))
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim2)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      MdBody({ blocks: parseMd(c.body.replace(/<!--[\s\S]*?-->/g, '').trim()) })
    }
    .width('100%')
    .padding(14)
    .borderRadius(Tokens.rRow)
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn))
    .shadow(Mat.rowShadow(this.hdsOn))
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  thumbBar() {
    Row({ space: 8 }) {
      // Primary CTA: Dispatch / Follow-up to AGY
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.wand_and_stars'))
          .fontSize(16)
          .fontColor([Tokens.accentInk])
        Text(this.hasBeenDispatched() ? '追评继续修' : '派给 AGY 修')
          .fontSize(Tokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tokens.accentInk)
      }
      .layoutWeight(1.35)
      .height(44)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .borderRadius(Tokens.rInput)
      .backgroundColor(Tokens.accent)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
      .onClick(() => {
        this.openSheet('dispatch');
      })

      // Secondary CTA: Reply App user (if linked CF) OR Add GH Comment
      if (this.primaryCfTicket() !== null) {
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.ellipsis_message_fill'))
            .fontSize(15)
            .fontColor([Tokens.fg])
          Text('回复用户')
            .fontSize(Tokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.fg)
        }
        .layoutWeight(1)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .borderRadius(Tokens.rInput)
        .backgroundColor(Tokens.surface2)
        .border({ width: 1, color: Tokens.line })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
        .onClick(() => {
          this.openSheet('reply');
        })
      } else {
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.ellipsis_message_fill'))
            .fontSize(15)
            .fontColor([Tokens.fg])
          Text('写评论')
            .fontSize(Tokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.fg)
        }
        .layoutWeight(1)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .borderRadius(Tokens.rInput)
        .backgroundColor(Tokens.surface2)
        .border({ width: 1, color: Tokens.line })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
        .onClick(() => {
          this.openSheet('comment');
        })
      }

      // More actions trigger
      Stack() {
        SymbolGlyph($r('sys.symbol.ellipsis_circle'))
          .fontSize(20)
          .fontColor([Tokens.fg])
      }
      .width(44)
      .height(44)
      .borderRadius(Tokens.rInput)
      .backgroundColor(Tokens.surface2)
      .border({ width: 1, color: Tokens.line })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
      .onClick(() => {
        this.openSheet('more');
      })
    }
    .width('100%')
    .constraintSize({ maxWidth: this.panelMaxWidth() + 32 })
    .padding({ left: 16, right: 16, top: 10, bottom: Math.max(12, this.bottomInset + 6) })
    .backgroundColor(this.hdsOn ? Tokens.glassBar : Tokens.surface)
    .border({ width: { top: 0.5 }, color: Tokens.line })
  }

  @Builder
  activeSheetBuilder() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.sheetKind === 'dispatch') {
          Text(this.hasBeenDispatched() ? '追评返工 · 派给 AGY' : '派给本机 AGY 自动修复')
            .fontSize(Tokens.fsBodyLg + 1)
            .fontWeight(FontWeight.Bold)
            .fontColor(Tokens.fg)
            .width('100%')

          Row() {
            Text('处理模式')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim)
            Blank()
            SlidingSegment({
              options: MODE_OPTIONS,
              selected: this.dispMode,
              compact: true,
              onSelect: (id: string) => {
                this.dispMode = id;
              }
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.param.kind === 'gh') {
            Row() {
              Text('目标应用')
                .fontSize(Tokens.fsFoot)
                .fontColor(Tokens.dim)
              Blank()
              SlidingSegment({
                options: APP_OPTIONS,
                selected: this.dispApp,
                compact: true,
                onSelect: (id: string) => {
                  this.dispApp = id;
                }
              })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }

          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(QUICK_DISPATCH_CHIPS, (chip: string) => {
              Text(chip)
                .fontSize(Tokens.fsFoot)
                .fontColor(Tokens.fg)
                .padding({ left: 11, right: 11, top: 6, bottom: 6 })
                .margin({ right: 6, bottom: 6 })
                .borderRadius(Tokens.rPill)
                .backgroundColor(Tokens.surface2)
                .border({ width: 0.5, color: Tokens.line })
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
                .onClick(() => {
                  Haptics.tap();
                  this.dispNote = this.dispNote.trim() !== '' ? (this.dispNote.trim() + '\n' + chip) : chip;
                })
            }, (chip: string) => chip)
          }
          .width('100%')

          TextArea({ placeholder: '补充你的复现心得或修改要求（选填，留空则让 AGY 直接按工单排查）', text: this.dispNote })
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .placeholderColor(Tokens.dim2)
            .backgroundColor(Tokens.surface2)
            .borderRadius(Tokens.rInput)
            .border({ width: 1, color: Tokens.line })
            .height(96)
            .padding(12)
            .onChange((v: string) => {
              this.dispNote = v;
            })

          Text('串联自动接单 · 上限 60 分钟 · 验证通过后自动 Git 提交并递增第 3 位版本号。')
            .fontSize(Tokens.fsCaption)
            .fontColor(Tokens.dim2)
            .width('100%')

          Row({ space: 8 }) {
            if (this.sheetBusy) {
              LoadingProgress().width(16).height(16).color(Tokens.accentInk)
            }
            Text(this.sheetBusy ? '正在派单…' : '确认派单给 AGY')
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
            void this.submitDispatch();
          })
        } else if (this.sheetKind === 'reply') {
          Text('回复应用内用户')
            .fontSize(Tokens.fsBodyLg + 1)
            .fontWeight(FontWeight.Bold)
            .fontColor(Tokens.fg)
            .width('100%')

          Row() {
            Text('工单状态')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim)
            Blank()
            SlidingSegment({
              options: REPLY_STATUS_OPTIONS,
              selected: this.replyStatus,
              compact: true,
              onSelect: (id: string) => {
                this.replyStatus = id;
              }
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(QUICK_REPLY_CHIPS, (chip: string) => {
              Text(chip)
                .fontSize(Tokens.fsFoot)
                .fontColor(Tokens.fg)
                .padding({ left: 11, right: 11, top: 6, bottom: 6 })
                .margin({ right: 6, bottom: 6 })
                .borderRadius(Tokens.rPill)
                .backgroundColor(Tokens.surface2)
                .border({ width: 0.5, color: Tokens.line })
                .onClick(() => {
                  Haptics.tap();
                  this.replyText = chip;
                })
            }, (chip: string) => chip)
          }
          .width('100%')

          TextArea({ placeholder: '输入给用户的回复（用户在 App 反馈页即可实时看到）', text: this.replyText })
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .placeholderColor(Tokens.dim2)
            .backgroundColor(Tokens.surface2)
            .borderRadius(Tokens.rInput)
            .border({ width: 1, color: Tokens.line })
            .height(96)
            .padding(12)
            .onChange((v: string) => {
              this.replyText = v;
            })

          Row({ space: 8 }) {
            if (this.sheetBusy) {
              LoadingProgress().width(16).height(16).color(Tokens.accentInk)
            }
            Text(this.sheetBusy ? '发送中…' : '发送给用户')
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
            void this.submitCfReply();
          })
        } else if (this.sheetKind === 'comment') {
          Text('添加备注评论')
            .fontSize(Tokens.fsBodyLg + 1)
            .fontWeight(FontWeight.Bold)
            .fontColor(Tokens.fg)
            .width('100%')

          TextArea({ placeholder: '写下排查备注或结论（支持 Markdown，同步到 GitHub Issue）', text: this.commentText })
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .placeholderColor(Tokens.dim2)
            .backgroundColor(Tokens.surface2)
            .borderRadius(Tokens.rInput)
            .border({ width: 1, color: Tokens.line })
            .height(106)
            .padding(12)
            .onChange((v: string) => {
              this.commentText = v;
            })

          Row({ space: 8 }) {
            if (this.sheetBusy) {
              LoadingProgress().width(16).height(16).color(Tokens.accentInk)
            }
            Text(this.sheetBusy ? '发布中…' : '发布评论')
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
            void this.submitGhComment();
          })
        } else if (this.sheetKind === 'more') {
          Text('更多操作')
            .fontSize(Tokens.fsBodyLg + 1)
            .fontWeight(FontWeight.Bold)
            .fontColor(Tokens.fg)
            .width('100%')

          if (this.param.kind === 'gh' && this.issue !== null) {
            Row() {
              Text('优先级')
                .fontSize(Tokens.fsFoot)
                .fontColor(Tokens.dim)
              Blank()
              SlidingSegment({
                options: PRIO_OPTIONS,
                selected: this.issue.priority,
                compact: true,
                onSelect: (id: string) => {
                  void this.updateGhPriority(id);
                }
              })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Row() {
              Text('所属应用')
                .fontSize(Tokens.fsFoot)
                .fontColor(Tokens.dim)
              Blank()
              SlidingSegment({
                options: APP_OPTIONS,
                selected: this.issue.app,
                compact: true,
                onSelect: (id: string) => {
                  void this.updateGhApp(id);
                }
              })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Row() {
              Text('写内部评论')
                .fontSize(Tokens.fsBodyLg)
                .fontColor(Tokens.fg)
              Blank()
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([Tokens.dim2])
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 13, bottom: 13 })
            .borderRadius(Tokens.rInput)
            .backgroundColor(Tokens.surface2)
            .onClick(() => {
              this.openSheet('comment');
            })

            Row() {
              Text('复制工单直达链接')
                .fontSize(Tokens.fsBodyLg)
                .fontColor(Tokens.fg)
              Blank()
              SymbolGlyph($r('sys.symbol.rectangle_on_rectangle')).fontSize(15).fontColor([Tokens.dim2])
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 13, bottom: 13 })
            .borderRadius(Tokens.rInput)
            .backgroundColor(Tokens.surface2)
            .onClick(() => {
              const link: string = DeskClient.baseUrl() + '/#gh/' + String(this.issue!.number);
              void copyText(link, '已复制工单链接');
              this.closeSheet();
            })

            Row() {
              Text(this.issue.state === 'closed' ? '重新打开工单' : '关闭工单（标记已完成）')
                .fontSize(Tokens.fsBodyLg)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.issue.state === 'closed' ? Tokens.accent : Tokens.err)
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .padding({ top: 13, bottom: 13 })
            .borderRadius(Tokens.rInput)
            .backgroundColor(this.issue.state === 'closed' ? Tokens.accentSoft : Tokens.intrBg)
            .onClick(() => {
              void this.toggleGhState();
            })
          } else if (this.param.kind === 'cf' && this.cfTicket !== null) {
            Text('修改工单状态')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim)
              .width('100%')

            SlidingSegment({
              options: CF_STATUS_OPTIONS,
              selected: this.cfTicket.status,
              compact: true,
              onSelect: (id: string) => {
                void this.updateCfStatus(id);
              }
            })

            if (this.cfTicket.linked_issue_numbers !== undefined && this.cfTicket.linked_issue_numbers.length > 0) {
              Row() {
                Text('前往关联 Issue #' + String(this.cfTicket.linked_issue_numbers[0]))
                  .fontSize(Tokens.fsBodyLg)
                  .fontColor(Tokens.accent)
                Blank()
                SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([Tokens.accent])
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 13, bottom: 13 })
              .borderRadius(Tokens.rInput)
              .backgroundColor(Tokens.accentSoft)
              .onClick(() => {
                const targetNum: number = this.cfTicket!.linked_issue_numbers![0];
                this.closeSheet();
                this.param = { kind: 'gh', issueNum: targetNum, cfId: '', title: this.cfTicket!.title };
                void this.loadDetail(false);
              })
            }
          }
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 8, bottom: Math.max(24, this.bottomInset + 18) })
    }
    .scrollBar(BarState.Off)
  }

  build() {
    HdsNavDestination() {
      Stack({ alignContent: Alignment.Bottom }) {
        Scroll() {
          Column({ space: 12 }) {
            // Hero Card
            Column({ space: 10 }) {
              Text(this.param.kind === 'gh' && this.issue !== null
                ? deskCleanTitle(this.issue.title, this.issue.app)
                : (this.cfTicket !== null && this.cfTicket.title !== '' ? this.cfTicket.title : this.param.title))
                .fontSize(18)
                .fontWeight(FontWeight.Bold)
                .fontColor(Tokens.fg)
                .lineHeight(25)
                .width('100%')

              if (this.param.kind === 'gh' && this.issue !== null) {
                Flex({ wrap: FlexWrap.Wrap }) {
                  if (this.issue.app !== '') {
                    Text(deskAppLabel(this.issue.app))
                      .fontSize(11)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.issue.app === 'balabala' ? Tokens.bucket1 : Tokens.accent)
                      .backgroundColor(this.issue.app === 'balabala' ? Tokens.intrBg : Tokens.accentSoft)
                      .borderRadius(Tokens.rPill)
                      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                      .margin({ right: 6, bottom: 6 })
                  }
                  if (deskAgentBadge(this.issue.agent_status) !== null) {
                    Text((deskAgentBadge(this.issue.agent_status) as DeskBadgeStyle).text)
                      .fontSize(11)
                      .fontWeight(FontWeight.Medium)
                      .fontColor((deskAgentBadge(this.issue.agent_status) as DeskBadgeStyle).ink)
                      .backgroundColor((deskAgentBadge(this.issue.agent_status) as DeskBadgeStyle).bg)
                      .borderRadius(Tokens.rPill)
                      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                      .margin({ right: 6, bottom: 6 })
                  }
                  Text(this.issue.priority === 'high' ? '高优先' : (this.issue.priority === 'low' ? '低优先' : '中优先'))
                    .fontSize(11)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.issue.priority === 'high' ? Tokens.err : Tokens.dim)
                    .backgroundColor(this.issue.priority === 'high' ? Tokens.intrBg : Tokens.surface2)
                    .borderRadius(Tokens.rPill)
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .margin({ right: 6, bottom: 6 })
                  ForEach(this.issue.linked_cf_ids, (cid: string) => {
                    Text(cid)
                      .fontSize(11)
                      .fontFamily('monospace')
                      .fontColor(Tokens.accent)
                      .backgroundColor(Tokens.accentSoft)
                      .borderRadius(Tokens.rPill)
                      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                      .margin({ right: 6, bottom: 6 })
                  }, (cid: string) => cid)
                }
                .width('100%')

                Text('更新于 ' + deskFullTime(this.issue.updated_at !== '' ? this.issue.updated_at : this.issue.created_at) +
                  (this.issue.affected_count > 1 ? ' · ' + String(this.issue.affected_count) + ' 人反馈' : ''))
                  .fontSize(Tokens.fsCaption)
                  .fontColor(Tokens.dim2)
                  .width('100%')
              } else if (this.cfTicket !== null) {
                Row({ space: 6 }) {
                  Text(deskAppLabel(this.cfTicket.app))
                    .fontSize(11)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.cfTicket.app === 'balabala' ? Tokens.bucket1 : Tokens.accent)
                    .backgroundColor(this.cfTicket.app === 'balabala' ? Tokens.intrBg : Tokens.accentSoft)
                    .borderRadius(Tokens.rPill)
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  Text(deskCfStatusBadge(this.cfTicket.status).text)
                    .fontSize(11)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(deskCfStatusBadge(this.cfTicket.status).ink)
                    .backgroundColor(deskCfStatusBadge(this.cfTicket.status).bg)
                    .borderRadius(Tokens.rPill)
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                }
                .width('100%')

                Text(deskFullTime(this.cfTicket.created_at) +
                  (this.cfTicket.contact !== '' ? ' · 联系：' + this.cfTicket.contact : ''))
                  .fontSize(Tokens.fsCaption)
                  .fontColor(Tokens.dim2)
                  .width('100%')
              }
            }
            .width('100%')
            .padding(16)
            .borderRadius(Tokens.rCard)
            .backgroundColor(Mat.cardBg(this.hdsOn))
            .border(Mat.cardBorder(this.hdsOn))
            .shadow(Mat.cardShadow(this.hdsOn))

            // Horizontal Screenshots Gallery
            this.gallerySection()

            // Description Body Card
            Column({ space: 8 }) {
              Text('问题描述')
                .fontSize(Tokens.fsCaption)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.dim2)
                .letterSpacing(0.8)
                .width('100%')
              if (this.bodyBlocks.length > 0) {
                MdBody({ blocks: this.bodyBlocks })
              } else if (this.loading) {
                Row({ space: 8 }) {
                  LoadingProgress().width(16).height(16).color(Tokens.accent)
                  Text('加载正文中…').fontSize(Tokens.fsFoot).fontColor(Tokens.dim)
                }
              } else {
                Text('（无正文描述）').fontSize(Tokens.fsBody).fontColor(Tokens.dim)
              }
            }
            .width('100%')
            .padding(16)
            .borderRadius(Tokens.rRow)
            .backgroundColor(Mat.cardBg(this.hdsOn))
            .border(Mat.cardBorder(this.hdsOn))
            .shadow(Mat.rowShadow(this.hdsOn))
            .alignItems(HorizontalAlign.Start)

            // Collapsible Diagnostic Logs
            this.logsSection()

            // Inline Linked In-App User Card
            if (this.param.kind === 'gh' && this.linkedCf.length > 0) {
              this.cfRepliesCard(this.linkedCf[0], '关联应用内工单 · ' + this.linkedCf[0].id)
            } else if (this.param.kind === 'cf' && this.cfTicket !== null) {
              this.cfRepliesCard(this.cfTicket, '与用户的对话')
            }

            // Timeline Comments (for GH Issue)
            if (this.param.kind === 'gh' && this.issue !== null) {
              Row() {
                Text('处理动态与 AGY 报告 (' +
                  String(this.issue.comments !== undefined ? this.issue.comments.length : this.issue.comments_count) + ')')
                  .fontSize(Tokens.fsCaption)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Tokens.dim2)
                  .letterSpacing(0.8)
              }
              .width('100%')
              .padding({ left: 4, top: 4 })

              if (this.issue.comments !== undefined && this.issue.comments.length > 0) {
                ForEach(this.issue.comments, (c: DeskGhComment) => {
                  this.commentCard(c)
                }, (c: DeskGhComment) => String(c.id) + ':' + c.updated_at)
              } else if (!this.loading) {
                Text('暂无评论，点下方「派给 AGY 修」即可一键安排本机自动排查修复。')
                  .fontSize(Tokens.fsFoot)
                  .fontColor(Tokens.dim)
                  .width('100%')
                  .padding(14)
                  .borderRadius(Tokens.rRow)
                  .backgroundColor(Mat.cardBg(this.hdsOn))
                  .border(Mat.cardBorder(this.hdsOn))
              }
            }
          }
          .width('100%')
          .constraintSize({ maxWidth: this.panelMaxWidth() + 32 })
          .padding({
            left: 16,
            right: 16,
            top: this.topInset + 64,
            bottom: this.bottomInset + 96
          })
          .alignItems(HorizontalAlign.Center)
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .align(Alignment.Top)

        // Sticky Bottom Thumb Bar
        this.thumbBar()
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.themeBg)
      .bindSheet($$this.sheetOpen, this.activeSheetBuilder(),
        Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => {
          this.sheetOpen = false;
        }))
    }
    .titleBar(this.hdsTitle())
    .hideBackButton(true)
    .backgroundColor(this.themeBg)
    .onBackPressed(() => {
      const openImg: string | undefined = AppStorage.get<string>('bigImg');
      if (openImg !== undefined && openImg !== '') {
        AppStorage.setOrCreate('bigImg', '');
        AppStorage.setOrCreate('bigImgGeoId', '');
        return true;
      }
      if (this.sheetOpen) {
        this.closeSheet();
        return true;
      }
      this.rootStack.pop();
      return true;
    })
  }
}
