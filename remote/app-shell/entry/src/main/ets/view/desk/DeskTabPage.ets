import { DeskClient } from '../../common/DeskClient';
import { Haptics } from '../../common/Haptics';
import { Mat } from '../../common/Mat';
import { SegmentOption, SlidingSegment } from '../../common/SlidingSegment';
import { Toast } from '../../common/Toast';
import { Tokens } from '../../common/Tokens';
import { DeskDetailParam } from '../../common/Types';
import {
  DeskBadgeStyle,
  DeskBootstrap,
  DeskCfTicket,
  DeskGhIssue,
  deskAccentColor,
  deskAgentBadge,
  deskAppLabel,
  deskCfStatusBadge,
  deskClassifyBucket,
  deskCleanTitle,
  deskRelTime
} from './DeskModels';

interface AppTabOpt {
  id: string;
  label: string;
}

const APP_FILTERS: AppTabOpt[] = [
  { id: 'all', label: '全部' },
  { id: 'balabala', label: 'BalaBala' },
  { id: 'agent-mobile', label: 'Agent Mobile' }
];

/**
 * 原生开发者工单台主 Tab：
 * - 秒开本地 preferences SWR 缓存，后台静默刷新；
 * - 顶部 1 行应用切换 + 4 段工作流（待处理 / AGY 中 / 已完成 / 应用内）；
 * - 支持下拉刷新、实时搜索、一键全部标已读，点击任意卡片推入原生详情页。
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
  @StorageLink('deskDirty') @Watch('onDeskDirty') deskDirty: number = 0;
  @StorageLink('fgProbe') @Watch('onFgProbe') fgProbe: number = 0;
  @StorageLink('shellTab') @Watch('onShellTab') shellTab: number = 0;

  @State private issues: DeskGhIssue[] = [];
  @State private cfTickets: DeskCfTicket[] = [];
  @State private lastSyncAt: number = 0;
  @State private appFilter: string = 'all';
  @State private wfTab: string = 'todo';
  @State private searching: boolean = false;
  @State private query: string = '';
  @State private syncing: boolean = false;
  @State private pullRefreshing: boolean = false;
  @State private loadedOnce: boolean = false;
  @State private errText: string = '';

  private bootDone: boolean = false;

  aboutToAppear(): void {
    const cached: DeskBootstrap | null = DeskClient.loadCached();
    if (cached !== null) {
      this.applyBootstrap(cached);
      this.loadedOnce = true;
    }
    void this.refreshBootstrap(true);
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
      if (!this.bootDone || ageSec > 60) {
        void this.refreshBootstrap(false);
      }
    }
  }

  private applyBootstrap(data: DeskBootstrap): void {
    this.issues = data.github_issues !== undefined ? data.github_issues : [];
    this.cfTickets = data.cf_tickets !== undefined ? data.cf_tickets : [];
    this.lastSyncAt = data.sync !== undefined ? data.sync.last_sync_at : 0;
    this.loadedOnce = true;
    this.errText = '';
  }

  private async refreshBootstrap(allowAutoSync: boolean): Promise<void> {
    if (this.syncing) {
      return;
    }
    this.syncing = true;
    try {
      const data: DeskBootstrap = await DeskClient.bootstrap(true);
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

  private countOpenForApp(appId: string): number {
    let n: number = 0;
    for (let i = 0; i < this.issues.length; i++) {
      const it: DeskGhIssue = this.issues[i];
      if (deskClassifyBucket(it) === 'done') {
        continue;
      }
      if (appId === 'all' || it.app === appId) {
        n += 1;
      }
    }
    return n;
  }

  private countBucket(bucket: string): number {
    if (bucket === 'cf') {
      let n: number = 0;
      for (let i = 0; i < this.cfTickets.length; i++) {
        const t: DeskCfTicket = this.cfTickets[i];
        if (this.matchesApp(t.app) && (t.status === 'open' || t.status === 'doing')) {
          n += 1;
        }
      }
      return n;
    }
    let n: number = 0;
    for (let i = 0; i < this.issues.length; i++) {
      const it: DeskGhIssue = this.issues[i];
      if (this.matchesApp(it.app) && deskClassifyBucket(it) === bucket) {
        n += 1;
      }
    }
    return n;
  }

  private wfSegmentOptions(): SegmentOption[] {
    const opts: SegmentOption[] = [
      { id: 'todo', label: '待处理 ' + String(this.countBucket('todo')) },
      { id: 'agy', label: 'AGY ' + String(this.countBucket('agy')) },
      { id: 'done', label: '完成 ' + String(this.countBucket('done')) },
      { id: 'cf', label: '应用内 ' + String(this.countBucket('cf')) }
    ];
    return opts;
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

  private openGhIssue(it: DeskGhIssue): void {
    Haptics.tap();
    if (it.unread) {
      it.unread = false;
      DeskClient.mergeIssueIntoCache(it);
    }
    const p: DeskDetailParam = {
      kind: 'gh',
      issueNum: it.number,
      cfId: '',
      title: deskCleanTitle(it.title, it.app)
    };
    this.rootStack.pushPathByName('desk_detail', p);
  }

  private openCfTicket(t: DeskCfTicket): void {
    Haptics.tap();
    if (t.unread === true) {
      t.unread = false;
      DeskClient.mergeCfIntoCache(t);
    }
    const p: DeskDetailParam = {
      kind: 'cf',
      issueNum: 0,
      cfId: t.id,
      title: t.title !== '' ? t.title : t.id
    };
    this.rootStack.pushPathByName('desk_detail', p);
  }

  private panelMaxWidth(): number {
    return this.wideScreen ? 720 : 540;
  }

  @Builder
  topHeader() {
    Row() {
      Column({ space: 2 }) {
        Row({ space: 8 }) {
          Text('工单台')
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(Tokens.fg)
          Row({ space: 5 }) {
            Row()
              .width(6)
              .height(6)
              .borderRadius(Tokens.rPill)
              .backgroundColor(this.syncing ? Tokens.accent : Tokens.ok)
            Text(this.syncing ? '同步中' : (this.lastSyncAt > 0 ? deskRelTime(this.lastSyncAt) + '同步' : '已连接'))
              .fontSize(Tokens.fsCaption)
              .fontColor(Tokens.dim)
          }
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(Tokens.rPill)
          .backgroundColor(Mat.cardBg(this.hdsOn))
          .border(Mat.cardBorder(this.hdsOn))
        }
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Row({ space: 8 }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(17)
            .fontColor([this.searching ? Tokens.accent : Tokens.fg])
        }
        .width(38)
        .height(38)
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
              .width(16)
              .height(16)
              .color(Tokens.accent)
          } else {
            SymbolGlyph($r('sys.symbol.arrow_clockwise'))
              .fontSize(17)
              .fontColor([Tokens.fg])
          }
        }
        .width(38)
        .height(38)
        .borderRadius(Tokens.rPill)
        .backgroundColor(Mat.cardBg(this.hdsOn))
        .border(Mat.cardBorder(this.hdsOn))
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
        .onClick(() => {
          Haptics.tap();
          void this.doFullSync(true);
        })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: this.topInset + 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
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

          if (deskAgentBadge(it.agent_status) !== null) {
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
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn))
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

  build() {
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

      // App Switcher Row
      Row({ space: 8 }) {
        ForEach(APP_FILTERS, (opt: AppTabOpt) => {
          Row({ space: 5 }) {
            Text(opt.label)
              .fontSize(Tokens.fsFoot)
              .fontWeight(this.appFilter === opt.id ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.appFilter === opt.id ? Tokens.accentInk : Tokens.fg)
            Text(String(this.countOpenForApp(opt.id)))
              .fontSize(11)
              .fontColor(this.appFilter === opt.id ? Tokens.accentInk : Tokens.dim2)
              .opacity(this.appFilter === opt.id ? 0.85 : 1)
          }
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .borderRadius(Tokens.rPill)
          .backgroundColor(this.appFilter === opt.id ? Tokens.accent : Mat.cardBg(this.hdsOn))
          .border(this.appFilter === opt.id ? { width: 0, color: Color.Transparent } : Mat.cardBorder(this.hdsOn))
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
          .onClick(() => {
            Haptics.tap();
            this.appFilter = opt.id;
          })
        }, (opt: AppTabOpt) => opt.id)
      }
      .width('100%')
      .constraintSize({ maxWidth: this.panelMaxWidth() + 32 })
      .padding({ left: 16, right: 16, bottom: 8 })

      // 4 Workflow Segments
      Row() {
        SlidingSegment({
          options: this.wfSegmentOptions(),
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
                  Text(this.query !== '' ? '没有匹配的工单' : (this.wfTab === 'todo' ? '太棒了，当前没有待处理工单' : '暂无该阶段工单'))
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
              }, (it: DeskGhIssue) => String(it.number) + ':' + it.state + ':' + it.agent_status + ':' + it.updated_at + ':' + (it.unread ? '1' : '0'))
            }
          }

          ListItem() {
            Row().height(this.bottomInset + 88)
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
    .backgroundColor(this.themeBg)
    .alignItems(HorizontalAlign.Center)
  }
}
