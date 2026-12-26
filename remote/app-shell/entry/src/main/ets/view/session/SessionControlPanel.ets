import { Tokens } from '../../common/Tokens';
import { Mat } from '../../common/Mat';
import { Haptics } from '../../common/Haptics';
import { PopupItem, PopupSection } from '../../common/UnifiedPopup';
import { BackendInfo } from '../../common/Api';
import { selectEnabledBackends } from '../../common/BackendScopeLogic';
import { WsOpt } from './SessionModels';

/**
 * 会话首页统一三页签控制面板（F05）：
 * 整合「智能体引擎 / 选择工作区 / 分组排序」，与 UnifiedPopupCard 共用原生液态玻璃底色和选中态规范。
 */
@Component
export struct SessionControlPanel {
  @Prop wsOpts: WsOpt[] = [];
  @Prop wsFilter: string = '';
  @Prop archivedView: boolean = false;
  @Prop groupBy: string = 'time';
  @Prop sortBy: string = 'recent';
  @Prop listState: string = 'all';
  @Prop backends: BackendInfo[] = [];
  @Prop backendFilter: string = 'all';

  onPickWs: (opt: WsOpt) => void = () => {};
  onOpenNewWs: () => void = () => {};
  onExitArchived: () => void = () => {};
  onPickBackend: (id: string) => void = () => {};
  onSelectGroupBy: (g: string) => void = () => {};
  onSelectSortBy: (sb: string) => void = () => {};
  onSetArchived: (want: boolean) => void = () => {};
  onSelectListState: (st: string) => void = () => {};
  onEnterSelect: () => void = () => {};
  onMarkAllRead: () => void = () => {};
  onClose: () => void = () => {};

  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @State private tab: string = 'engine';

  private enabledBackends(): BackendInfo[] {
    return selectEnabledBackends(this.backends);
  }

  private showEngineTab(): boolean {
    return !this.archivedView && this.enabledBackends().length >= 2;
  }

  private effectiveTab(): string {
    if (this.tab === 'engine' && !this.showEngineTab()) {
      return 'ws';
    }
    return this.tab;
  }

  private sections(): PopupSection[] {
    const cur: string = this.effectiveTab();
    if (cur === 'engine') {
      const items: PopupItem[] = [
        { id: 'engine:all', label: '全部引擎', checked: this.backendFilter === 'all' }
      ];
      const list: BackendInfo[] = this.enabledBackends();
      for (let i = 0; i < list.length; i++) {
        const b: BackendInfo = list[i];
        items.push({ id: 'engine:' + b.id, label: b.label, checked: this.backendFilter === b.id });
      }
      return [{ title: '智能体引擎', items: items }];
    }
    if (cur === 'ws') {
      if (this.archivedView) {
        const archItems: PopupItem[] = [
          { id: '__exit_archived__', label: '返回正常会话列表', sub: '退出已归档视图' }
        ];
        return [{ title: '归档视图', items: archItems }];
      }
      const wsItems: PopupItem[] = [];
      for (let i = 0; i < this.wsOpts.length; i++) {
        const o: WsOpt = this.wsOpts[i];
        wsItems.push({
          id: 'ws:' + o.id,
          label: o.name,
          sub: String(o.count) + ' 个会话',
          checked: this.wsFilter === o.id
        });
      }
      const actItems: PopupItem[] = [
        { id: '__new_ws__', label: '浏览 / 新建工作区...', sub: '选择电脑目录并开始新对话' }
      ];
      return [{ title: '工作区', items: wsItems }, { title: '操作', items: actItems }];
    }
    const groupItems: PopupItem[] = [
      { id: 'group:time', label: '按时间排列', sub: '今天 / 昨天 / 更早', checked: this.groupBy === 'time' },
      { id: 'group:ws', label: '按工作区', checked: this.groupBy === 'ws' }
    ];
    const sortItems: PopupItem[] = [
      { id: 'sort:recent', label: '最近活动优先', checked: this.sortBy === 'recent' },
      { id: 'sort:title', label: '标题 A-Z', checked: this.sortBy === 'title' }
    ];
    const viewItems: PopupItem[] = [
      { id: 'arch:normal', label: '正常会话列表', checked: !this.archivedView },
      { id: 'arch:archived', label: '查看已归档会话', checked: this.archivedView },
      { id: 'state:all', label: '分组默认全展开', checked: this.listState === 'all' },
      { id: 'state:first', label: '分组仅展开第一组', checked: this.listState === 'first' },
      { id: 'state:none', label: '分组默认全收起', checked: this.listState === 'none' }
    ];
    const actionItems: PopupItem[] = [
      { id: 'act:select', label: '多选管理会话' },
      { id: 'act:readall', label: '全部标为已读' }
    ];
    return [
      { title: '分组方式', items: groupItems },
      { title: '排序方式', items: sortItems },
      { title: '视图', items: viewItems },
      { title: '快捷操作', items: actionItems }
    ];
  }

  private handleSelect(id: string): void {
    if (id === 'engine:all') {
      this.onPickBackend('all');
      this.onClose();
    } else if (id.startsWith('engine:')) {
      this.onPickBackend(id.substring(7));
      this.onClose();
    } else if (id === '__exit_archived__') {
      this.onExitArchived();
      this.onClose();
    } else if (id === '__new_ws__') {
      this.onOpenNewWs();
      this.onClose();
    } else if (id.startsWith('ws:')) {
      const targetId: string = id.substring(3);
      for (let i = 0; i < this.wsOpts.length; i++) {
        if (this.wsOpts[i].id === targetId) {
          this.onPickWs(this.wsOpts[i]);
          this.onClose();
          return;
        }
      }
    } else if (id === 'group:time') {
      this.onSelectGroupBy('time');
      this.onClose();
    } else if (id === 'group:ws') {
      this.onSelectGroupBy('ws');
      this.onClose();
    } else if (id === 'sort:recent') {
      this.onSelectSortBy('recent');
      this.onClose();
    } else if (id === 'sort:title') {
      this.onSelectSortBy('title');
      this.onClose();
    } else if (id === 'arch:normal') {
      this.onSetArchived(false);
      this.onClose();
    } else if (id === 'arch:archived') {
      this.onSetArchived(true);
      this.onClose();
    } else if (id === 'state:all') {
      this.onSelectListState('all');
      this.onClose();
    } else if (id === 'state:first') {
      this.onSelectListState('first');
      this.onClose();
    } else if (id === 'state:none') {
      this.onSelectListState('none');
      this.onClose();
    } else if (id === 'act:select') {
      this.onEnterSelect();
      this.onClose();
    } else if (id === 'act:readall') {
      this.onMarkAllRead();
      this.onClose();
    }
  }

  private labelColor(item: PopupItem): string {
    if (item.danger === true) {
      return Tokens.err;
    }
    if (item.checked === true) {
      return Tokens.accent;
    }
    return Tokens.fg;
  }

  @Builder
  private tabItem(id: string, label: string) {
    Text(label)
      .fontSize(Tokens.fsFoot)
      .fontWeight(this.effectiveTab() === id ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.effectiveTab() === id ? Tokens.accentInk : Tokens.dim)
      .backgroundColor(this.effectiveTab() === id ? Tokens.accent : Color.Transparent)
      .borderRadius(Tokens.rPill)
      .padding({ left: 10, right: 10, top: 5, bottom: 5 })
      .maxLines(1)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick(() => {
        Haptics.tap();
        this.tab = id;
      })
  }

  build() {
    Column() {
      Row({ space: 4 }) {
        if (this.showEngineTab()) {
          this.tabItem('engine', '智能体引擎')
        }
        this.tabItem('ws', '选择工作区')
        this.tabItem('view', '分组排序')
      }
      .width('100%')
      .padding({ left: 8, right: 8, top: 8, bottom: 6 })
      .justifyContent(FlexAlign.Center)

      Divider().color(Tokens.lineSoft).margin({ left: 10, right: 10 })

      Scroll() {
        Column() {
          ForEach(this.sections(), (sec: PopupSection, sIdx: number) => {
            Column() {
              if (sIdx > 0) {
                Divider().color(Tokens.lineSoft).margin({ left: 10, right: 10, top: 4, bottom: 4 })
              }
              if (sec.title !== '') {
                Text(sec.title)
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Tokens.dim2)
                  .letterSpacing(0.8)
                  .width('100%')
                  .padding({ left: 12, right: 12, top: 6, bottom: 4 })
              }
              ForEach(sec.items, (item: PopupItem) => {
                Row() {
                  Column() {
                    Text(item.label)
                      .fontSize(13.5)
                      .fontWeight(item.checked === true ? FontWeight.Medium : FontWeight.Normal)
                      .fontColor(this.labelColor(item))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    if (item.sub !== undefined && item.sub !== '') {
                      Text(item.sub)
                        .fontSize(11)
                        .fontColor(Tokens.dim2)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .margin({ top: 1 })
                    }
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  if (item.checked === true) {
                    SymbolGlyph($r('sys.symbol.checkmark'))
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor([Tokens.accent])
                      .margin({ left: 8 })
                  }
                }
                .width('100%')
                .constraintSize({ minHeight: 40 })
                .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                .alignItems(VerticalAlign.Center)
                .borderRadius(Tokens.rSm)
                .backgroundColor(item.checked === true ? Tokens.accentSoft : Color.Transparent)
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
                .onClick(() => {
                  Haptics.tick();
                  this.handleSelect(item.id);
                })
              }, (item: PopupItem) => sec.title + '|' + item.id + '|' + (item.checked === true ? '1' : '0') + '|' + item.label)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }, (sec: PopupSection, sIdx: number) => String(sIdx) + '|' + sec.title + '|' + String(sec.items.length))
        }
        .width('100%')
        .padding({ left: 6, right: 6, top: 6, bottom: 6 })
      }
      .width('100%')
      .constraintSize({ maxHeight: 360 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width(268)
    .backgroundColor(this.hdsOn ? Color.Transparent : Tokens.surface)
    .border(this.hdsOn
      ? { width: 1, color: Mat.floatBorderColor(true) }
      : { width: 1, color: Tokens.line })
    .borderRadius(Tokens.rCard)
    .clip(true)
  }
}
