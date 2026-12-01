import { Haptics } from '../common/Haptics';
import { Mat } from '../common/Mat';
import { Motion, MOTION_VIVID } from '../common/Motion';
import { Tokens } from '../common/Tokens';

export interface PendRow {
  key: string;
  kind: string;
  idx: number;
  id: string;
  title: string;
  sub: string;
  thumb: string;
  thumbs?: string[];
  imageCount?: number;
}

/**
 * 待发送与排队消息的可回收高可读抽屉（收起仅占 40vp 把手条，向上展开最多 4 行并可滚）：
 * - 展开/收起及新增入列项具备 one-by-one 依次排排队物理弹簧动效；
 * - 队列数量徽标支持原生数字翻滚与新项入列微弹反馈；
 * - 统一采用 Rosen GPU 实时玻璃背景模糊与非对称面板转场，与底部输入堆栈耦合运动。
 */
@Component
export struct PendingBoard {
  @Prop @Watch('onRowsChange') rows: PendRow[] = [];
  @Prop cardH: number = 0;
  onFire: (r: PendRow) => void = () => {};
  onEdit: (r: PendRow) => void = () => {};
  onRemove: (r: PendRow) => void = () => {};
  onMove: (from: number, to: number) => void = () => {};
  onHeight: (h: number) => void = () => {};
  onPreviewImage: (url: string) => void = () => {};

  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;

  @State private expanded: boolean = false;
  @State private rowsEntered: boolean = true;
  @State private badgePulse: boolean = false;
  private lastCount: number = 0;
  private enterTimer: number = -1;
  private pulseTimer: number = -1;

  aboutToAppear(): void {
    this.lastCount = this.rows.length;
    this.expanded = false;
    this.rowsEntered = true;
  }

  aboutToDisappear(): void {
    if (this.enterTimer >= 0) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
    if (this.pulseTimer >= 0) {
      clearTimeout(this.pulseTimer);
      this.pulseTimer = -1;
    }
    this.onHeight(0);
  }

  private triggerOneByOneCascade(): void {
    if (this.enterTimer >= 0) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
    this.rowsEntered = false;
    this.enterTimer = setTimeout(() => {
      this.enterTimer = -1;
      this.rowsEntered = true;
    }, 18);
  }

  private triggerBadgePulse(): void {
    if (this.pulseTimer >= 0) {
      clearTimeout(this.pulseTimer);
      this.pulseTimer = -1;
    }
    this.getUIContext().animateTo(Motion.flagshipSnappy(), () => {
      this.badgePulse = true;
    });
    this.pulseTimer = setTimeout(() => {
      this.pulseTimer = -1;
      this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
        this.badgePulse = false;
      });
    }, 150);
  }

  private onRowsChange(): void {
    const count: number = this.rows.length;
    if (count === 0) {
      this.expanded = false;
    } else if (this.lastCount === 0 && count > 0) {
      // 队列从空变成有数据时默认保持收起状态，避免遮挡对话正文
      this.expanded = false;
      this.triggerBadgePulse();
    } else if (count > this.lastCount) {
      this.triggerBadgePulse();
    }
    this.lastCount = count;
  }

  private toggleExpand(): void {
    Haptics.tap();
    const nextExpanded: boolean = !this.expanded;
    if (nextExpanded) {
      this.rowsEntered = false;
    }
    this.getUIContext().animateTo(Motion.flagshipSpring(), () => {
      this.expanded = nextExpanded;
    });
    if (nextExpanded) {
      this.triggerOneByOneCascade();
    }
  }

  private queueCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.rows.length; i++) {
      if (this.rows[i].kind === 'queue') {
        n++;
      }
    }
    return n;
  }

  private badgePrefix(): string {
    const q: number = this.queueCount();
    const total: number = this.rows.length;
    if (q > 0 && q === total) {
      return '排队 ';
    }
    return '待发 ';
  }

  private previewText(): string {
    if (this.rows.length === 0) {
      return '';
    }
    const first: string = this.rows[0].title.replace(/\s+/g, ' ').trim();
    return first;
  }

  private totalImageCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.rows.length; i++) {
      const cnt: number = this.rows[i].imageCount !== undefined ? (this.rows[i].imageCount as number) : 0;
      n += cnt;
    }
    return n;
  }

  private firstCollapsedThumbs(): string[] {
    const out: string[] = [];
    for (let i = 0; i < this.rows.length && out.length < 3; i++) {
      const list: string[] | undefined = this.rows[i].thumbs;
      if (list !== undefined && list.length > 0) {
        for (let k = 0; k < list.length && out.length < 3; k++) {
          if (list[k] !== '') {
            out.push(list[k]);
          }
        }
      } else if (this.rows[i].thumb !== '') {
        out.push(this.rows[i].thumb);
      }
    }
    return out;
  }

  private rowHasThumbs(r: PendRow): boolean {
    if (r.thumbs !== undefined && r.thumbs.length > 0) {
      return true;
    }
    return r.thumb !== '';
  }

  private thumbsOf(r: PendRow): string[] {
    if (r.thumbs !== undefined && r.thumbs.length > 0) {
      return r.thumbs;
    }
    if (r.thumb !== '') {
      return [r.thumb];
    }
    return [];
  }

  private imageCountOf(r: PendRow): number {
    const c: number = r.imageCount !== undefined ? (r.imageCount as number) : 0;
    if (c > 0) {
      return c;
    }
    return this.thumbsOf(r).length;
  }

  private listHeight(): number {
    let rawH: number = 10;
    const lim: number = Math.min(this.rows.length, 4);
    for (let i = 0; i < lim; i++) {
      rawH += this.rowHasThumbs(this.rows[i]) ? 84 : 46;
    }
    if (this.cardH > 50) {
      return Math.min(rawH, Math.max(this.cardH, 168));
    }
    return rawH;
  }

  @Builder
  dragChip(r: PendRow) {
    Row({ space: 6 }) {
      if (r.kind !== 'queue') {
        SymbolGlyph($r('sys.symbol.doc_text_fill'))
          .fontSize(13)
          .fontColor([Tokens.accent])
      }
      Text(r.title)
        .fontSize(Tokens.fsBody)
        .fontColor(Tokens.fg)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 220 })
    }
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .borderRadius(Tokens.rMd)
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn))
    .shadow(Mat.cardShadow(this.hdsOn))
  }

  @Builder
  rowView(r: PendRow) {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Text('≡')
          .fontSize(14)
          .fontColor(Tokens.dim2)
          .width(16)
          .textAlign(TextAlign.Center)

        if (r.kind !== 'queue') {
          SymbolGlyph($r('sys.symbol.doc_text_fill'))
            .fontSize(13)
            .fontColor([Tokens.dim])
        }

        Column({ space: 2 }) {
          Row({ space: 6 }) {
            Text(r.title)
              .fontSize(Tokens.fsFoot)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.fg)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1)
            if (this.imageCountOf(r) > 0) {
              Row({ space: 3 }) {
                SymbolGlyph($r('sys.symbol.picture'))
                  .fontSize(10.5)
                  .fontColor([Tokens.accent])
                Text(String(this.imageCountOf(r)) + ' 张图')
                  .fontSize(10)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Tokens.accent)
              }
              .padding({ left: 6, right: 6, top: 1.5, bottom: 1.5 })
              .borderRadius(Tokens.rPill)
              .backgroundColor(Tokens.accentSoft)
              .flexShrink(0)
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (r.sub !== '') {
            Text(r.sub)
              .fontSize(10.5)
              .fontColor(Tokens.dim2)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (r.kind === 'queue') {
          Stack({ alignContent: Alignment.Center }) {
            SymbolGlyph($r('sys.symbol.square_and_pencil'))
              .fontSize(13)
              .fontColor([Tokens.dim])
          }
          .width(26)
          .height(26)
          .borderRadius(Tokens.rPill)
          .backgroundColor(Mat.subCardBg(this.hdsOn))
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
          .accessibilityText('编辑')
          .onClick(() => {
            Haptics.tap();
            this.onEdit(r);
          })

          Stack({ alignContent: Alignment.Center }) {
            SymbolGlyph($r('sys.symbol.paperplane_fill'))
              .fontSize(12)
              .fontColor([Tokens.accent])
          }
          .width(26)
          .height(26)
          .borderRadius(Tokens.rPill)
          .backgroundColor(Tokens.accentSoft)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
          .accessibilityText('立即发送')
          .onClick(() => {
            Haptics.sendPop();
            this.onFire(r);
          })
        }

        Stack({ alignContent: Alignment.Center }) {
          Image($r('app.media.ic_close'))
            .width(11)
            .height(11)
            .fillColor(Tokens.dim)
            .objectFit(ImageFit.Contain)
        }
        .width(26)
        .height(26)
        .borderRadius(Tokens.rPill)
        .backgroundColor(Mat.subCardBg(this.hdsOn))
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
        .accessibilityText('移除')
        .onClick(() => {
          Haptics.tap();
          this.onRemove(r);
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.thumbsOf(r).length > 0) {
        Scroll() {
          Row({ space: 6 }) {
            ForEach(this.thumbsOf(r), (src: string, tIdx: number) => {
              Image(src)
                .width(36)
                .height(36)
                .borderRadius(Tokens.rSm)
                .objectFit(ImageFit.Cover)
                .border({ width: 0.5, color: Tokens.line })
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
                .onClick(() => {
                  Haptics.tap();
                  this.onPreviewImage(src);
                })
            }, (src: string, tIdx: number) => r.key + '_th_' + String(tIdx) + '_' + String(src.length))
            if (this.imageCountOf(r) > this.thumbsOf(r).length) {
              Text('+' + String(this.imageCountOf(r) - this.thumbsOf(r).length))
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tokens.accent)
                .width(36)
                .height(36)
                .textAlign(TextAlign.Center)
                .borderRadius(Tokens.rSm)
                .backgroundColor(Tokens.accentSoft)
            }
          }
          .alignItems(VerticalAlign.Center)
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .padding({ left: 22 })
      }
    }
    .width('100%')
    .padding({ left: 8, right: 6, top: 7, bottom: 7 })
    .borderRadius(Tokens.rMd)
    .backgroundColor(this.hdsOn
      ? (this.themeDark ? '#26FFFFFF' : '#B8FFFFFF')
      : Tokens.surface2)
    .border({
      width: 0.5,
      color: this.hdsOn
        ? (this.themeDark ? '#26FFFFFF' : '#CCF0F4FA')
        : Tokens.lineSoft
    })
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      if (this.expanded) {
        List({ space: 4 }) {
          ForEach(this.rows, (r: PendRow, idx: number) => {
            ListItem() {
              this.rowView(r)
            }
            .animation(null)
            .opacity(this.rowsEntered ? 1 : 0)
            .animation(this.rowsEntered ? Motion.oneByOneAnim(idx, this.motionMode, 36, 10) : null)
            .translate({ y: this.rowsEntered ? 0 : 12 })
            .animation(this.rowsEntered ? Motion.oneByOneAnim(idx, this.motionMode, 36, 10) : null)
            .scale({ x: this.rowsEntered ? 1 : 0.95, y: this.rowsEntered ? 1 : 0.95 })
            .animation(this.rowsEntered ? Motion.oneByOneAnim(idx, this.motionMode, 36, 10) : null)
            .transition(Motion.panelTransition(this.motionMode))
          }, (r: PendRow) => r.key)
        }
        .width('100%')
        .height(this.listHeight())
        .scrollBar(BarState.Off)
        .padding({ left: 6, right: 6, top: 6, bottom: 4 })
        .transition(Motion.panelTransition(this.motionMode))
        .onItemDragStart((_event: ItemDragInfo, itemIndex: number): CustomBuilder => {
          const item: PendRow | undefined = this.rows[itemIndex];
          return () => {
            if (item !== undefined) {
              this.dragChip(item);
            }
          };
        })
        .onItemDrop((_event: ItemDragInfo, itemIndex: number, insertIndex: number, isSuccess: boolean) => {
          if (!isSuccess || itemIndex < 0 || insertIndex < 0 || itemIndex === insertIndex) {
            return;
          }
          const to: number = insertIndex > itemIndex ? insertIndex - 1 : insertIndex;
          if (to !== itemIndex && to >= 0 && to < this.rows.length) {
            this.onMove(itemIndex, to);
          }
        })

        Divider()
          .color(this.hdsOn ? (this.themeDark ? '#24FFFFFF' : '#260F172A') : Tokens.lineSoft)
      }

      // 抽屉底部常驻把手条（极简无冗余提示文案：仅保留数量徽标、收起态首条预览与展开箭头）
      Row({ space: 8 }) {
        Row({ space: 0 }) {
          Text(this.badgePrefix())
            .fontSize(Tokens.fsCaption)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.accentInk)
          Text(String(this.rows.length))
            .fontSize(Tokens.fsCaption)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.accentInk)
            .contentTransition(this.rows.length > 0 ? Motion.numTransition(this.motionMode) : undefined)
        }
        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
        .borderRadius(Tokens.rPill)
        .backgroundColor(Tokens.accent)
        .scale({ x: this.badgePulse ? 1.08 : 1, y: this.badgePulse ? 1.08 : 1 })

        if (!this.expanded) {
          if (this.firstCollapsedThumbs().length > 0) {
            Row({ space: 3 }) {
              ForEach(this.firstCollapsedThumbs(), (src: string, idx: number) => {
                Image(src)
                  .width(22)
                  .height(22)
                  .borderRadius(5)
                  .objectFit(ImageFit.Cover)
                  .border({ width: 0.5, color: Tokens.line })
              }, (src: string, idx: number) => 'cth_' + String(idx) + '_' + String(src.length))
            }
            .alignItems(VerticalAlign.Center)
          }
          Text(this.previewText())
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.fg)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.totalImageCount() > 0) {
            Text(String(this.totalImageCount()) + '图')
              .fontSize(10.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.accent)
              .backgroundColor(Tokens.accentSoft)
              .borderRadius(Tokens.rPill)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          }
        } else {
          Blank()
        }

        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.chevron_down'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor([Tokens.accent])
            .rotate({ angle: this.expanded ? 0 : 180 })
            .animation(Motion.flagshipSpring())
        }
        .width(26)
        .height(26)
        .borderRadius(Tokens.rPill)
        .backgroundColor(Tokens.accentSoft)
        .accessibilityText(this.expanded ? '收起' : '展开')
      }
      .width('100%')
      .height(38)
      .padding({ left: 10, right: 8 })
      .alignItems(VerticalAlign.Center)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.985 })
      .onClick(() => {
        this.toggleExpand();
      })
    }
    .width('100%')
    .backgroundColor(this.hdsOn ? Color.Transparent : Tokens.surface)
    .backgroundEffect(Mat.glassEffect(this.hdsOn, this.expanded))
    .borderRadius(Tokens.rCard)
    .border(Mat.glassRimBorder(this.hdsOn))
    .shadow(Mat.glassFloatShadow(this.hdsOn))
    .clip(true)
    .margin({ left: 0, right: 0, bottom: 8 })
    .transition(Motion.panelTransition(this.motionMode))
    .onAreaChange((_oldValue: Area, newValue: Area) => {
      const h: number = Number(newValue.height);
      this.onHeight(h >= 0 ? h : 0);
    })
  }
}
