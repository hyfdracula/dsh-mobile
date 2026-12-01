import { Message } from '../../common/Api';
import { Haptics } from '../../common/Haptics';
import { Mat } from '../../common/Mat';
import { Tokens } from '../../common/Tokens';

interface MapItem {
  msg: Message;
  preview: string;
  isLong: boolean;
  isUser: boolean;
  metaHint: string;
}

function summarizeMapText(m: Message): MapItem {
  const isUser: boolean = m.role === 'user';
  const raw: string = m.text.replace(/\r/g, '').trim();
  const imgCount: number = m.images !== undefined ? m.images.length : 0;
  const toolCount: number = m.tools !== undefined ? m.tools.length : 0;
  let preview: string = '';
  let isLong: boolean = false;
  if (raw !== '') {
    const cleanLines: string[] = [];
    const split: string[] = raw.split('\n');
    for (let i = 0; i < split.length; i++) {
      const line: string = split[i].trim();
      if (line !== '') {
        cleanLines.push(line);
      }
    }
    const joined: string = cleanLines.join(' ');
    if (joined.length > 52 || cleanLines.length > 2) {
      preview = joined.slice(0, 52).trimEnd();
      isLong = true;
    } else {
      preview = joined;
    }
  } else if (imgCount > 0) {
    preview = '[图片 ' + String(imgCount) + ' 张]';
  } else if (toolCount > 0) {
    preview = '思考与工具执行 · ' + String(toolCount) + ' 步';
    isLong = true;
  } else {
    preview = '思考中…';
  }
  let metaHint: string = '';
  if (imgCount > 0 && raw !== '') {
    metaHint = String(imgCount) + ' 图';
  } else if (toolCount > 0 && raw !== '') {
    metaHint = String(toolCount) + ' 步工具';
  }
  return {
    msg: m,
    preview: preview,
    isLong: isLong,
    isUser: isUser,
    metaHint: metaHint
  };
}

/**
 * 消息地图半模态面板（#22）：
 * - 顶部「消息地图」标题 + 关闭键；
 * - 内置实时搜索栏（右侧展示消息总数 / 匹配数）与操作提示「轻点跳转 · 长按管理消息」；
 * - 左右交错紧凑微缩气泡还原完整对话脉络，左侧蓝色竖条高亮当前浏览位置；
 * - 轻点直接定位跳转至对应气泡，长按唤起消息管理面板。
 */
@Component
export struct MessageMapSheet {
  @Prop msgs: Message[] = [];
  @Prop total: number = 0;
  @Prop currentSeq: number = 0;
  @Prop hasMore: boolean = false;
  onJump: (m: Message) => void = () => {};
  onManage: (m: Message) => void = () => {};
  onLoadAll: () => void = () => {};
  onClose: () => void = () => {};

  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;

  @State private query: string = '';
  private listScroller: Scroller = new Scroller();
  private initTimer: number = -1;

  aboutToAppear(): void {
    this.initTimer = setTimeout(() => {
      this.initTimer = -1;
      this.scrollToCurrent();
    }, 90);
  }

  aboutToDisappear(): void {
    if (this.initTimer >= 0) {
      clearTimeout(this.initTimer);
      this.initTimer = -1;
    }
  }

  private filteredItems(): MapItem[] {
    const q: string = this.query.trim().toLowerCase();
    const out: MapItem[] = [];
    for (let i = 0; i < this.msgs.length; i++) {
      const m: Message = this.msgs[i];
      if (q !== '') {
        const hitText: boolean = m.text.toLowerCase().indexOf(q) >= 0;
        const hitThink: boolean = m.thinking !== undefined && m.thinking.toLowerCase().indexOf(q) >= 0;
        if (!hitText && !hitThink) {
          continue;
        }
      }
      out.push(summarizeMapText(m));
    }
    return out;
  }

  private scrollToCurrent(): void {
    if (this.query.trim() !== '') {
      return;
    }
    const items: MapItem[] = this.filteredItems();
    if (items.length === 0) {
      return;
    }
    let targetIdx: number = items.length - 1;
    if (this.currentSeq > 0) {
      for (let i = 0; i < items.length; i++) {
        if (items[i].msg.seq >= this.currentSeq) {
          targetIdx = i;
          break;
        }
      }
    }
    try {
      this.listScroller.scrollToIndex(targetIdx, false, ScrollAlign.CENTER);
    } catch (_e) {}
  }

  private isCurrentItem(m: Message): boolean {
    if (this.currentSeq <= 0) {
      return this.msgs.length > 0 && m.seq === this.msgs[this.msgs.length - 1].seq;
    }
    return m.seq === this.currentSeq;
  }

  private countBadgeText(shown: number): string {
    if (this.query.trim() !== '') {
      return String(shown);
    }
    const effTotal: number = this.total > this.msgs.length ? this.total : this.msgs.length;
    return String(effTotal);
  }

  private userBubbleBg(): string {
    return this.themeDark ? '#403B6EF6' : '#303B6EF6';
  }

  private assistantBubbleBg(): string {
    if (this.hdsOn) {
      return this.themeDark ? '#24FFFFFF' : '#B8EAEFF7';
    }
    return Tokens.surface2;
  }

  build() {
    Column() {
      // 顶部标题行
      Row() {
        Text('消息地图')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(Tokens.fg)
          .layoutWeight(1)

        Stack({ alignContent: Alignment.Center }) {
          Image($r('app.media.ic_close'))
            .width(13)
            .height(13)
            .fillColor(Tokens.dim)
            .objectFit(ImageFit.Contain)
        }
        .width(34)
        .height(34)
        .borderRadius(Tokens.rPill)
        .backgroundColor(Mat.subCardBg(this.hdsOn))
        .border(Mat.subCardBorder(this.hdsOn))
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
        .accessibilityText('关闭消息地图')
        .onClick(() => {
          Haptics.soft();
          this.onClose();
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 12 })

      // 圆角搜索框（右侧内嵌总数）
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(15)
          .fontColor([Tokens.dim2])

        TextInput({ text: this.query, placeholder: '搜索消息内容' })
          .fontSize(Tokens.fsBody)
          .fontColor(Tokens.fg)
          .placeholderColor(Tokens.dim2)
          .backgroundColor(Color.Transparent)
          .padding({ left: 0, right: 0 })
          .layoutWeight(1)
          .height(38)
          .onChange((v: string) => {
            this.query = v;
          })

        if (this.query !== '') {
          Stack({ alignContent: Alignment.Center }) {
            Image($r('app.media.ic_close'))
              .width(10)
              .height(10)
              .fillColor(Tokens.dim2)
              .objectFit(ImageFit.Contain)
          }
          .width(22)
          .height(22)
          .borderRadius(Tokens.rPill)
          .backgroundColor(Tokens.surface3)
          .onClick(() => {
            Haptics.tick();
            this.query = '';
          })
        }

        Text(this.countBadgeText(this.filteredItems().length))
          .fontSize(Tokens.fsFoot)
          .fontWeight(FontWeight.Medium)
          .fontFamily('monospace')
          .fontColor(Tokens.dim)
      }
      .width('100%')
      .height(42)
      .padding({ left: 14, right: 14 })
      .borderRadius(Tokens.rPill)
      .backgroundColor(this.hdsOn
        ? (this.themeDark ? '#24FFFFFF' : '#96E5ECF6')
        : Tokens.surface2)
      .border(Mat.subCardBorder(this.hdsOn))
      .alignItems(VerticalAlign.Center)

      // 副标题与历史补齐提示
      Row() {
        Text('轻点跳转 · 长按管理消息')
          .fontSize(Tokens.fsCaption)
          .fontColor(Tokens.dim2)
          .layoutWeight(1)
        if (this.hasMore) {
          Text('加载全部历史')
            .fontSize(Tokens.fsCaption)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.accent)
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
            .onClick(() => {
              Haptics.tap();
              this.onLoadAll();
            })
        }
      }
      .width('100%')
      .padding({ left: 4, right: 4, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)

      if (this.filteredItems().length === 0) {
        Column({ space: 6 }) {
          Text(this.query.trim() !== '' ? '没有匹配的消息' : '暂无对话消息')
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.dim)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        List({ space: 10, scroller: this.listScroller }) {
          ForEach(this.filteredItems(), (item: MapItem) => {
            ListItem() {
              Row({ space: 8 }) {
                if (!item.isUser && this.isCurrentItem(item.msg)) {
                  Row()
                    .width(3)
                    .height(22)
                    .borderRadius(2)
                    .backgroundColor(Tokens.accent)
                }

                if (item.isUser) {
                  Blank()
                }

                Column({ space: 3 }) {
                  Text(item.preview)
                    .fontSize(Tokens.fsBody)
                    .lineHeight(20)
                    .fontColor(item.isUser
                      ? (this.themeDark ? '#EAF1FF' : '#133172')
                      : Tokens.fg)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })

                  if (item.isLong || item.metaHint !== '') {
                    Row({ space: 6 }) {
                      if (item.isLong) {
                        Text('···')
                          .fontSize(12)
                          .fontColor(item.isUser
                            ? (this.themeDark ? '#B8D0FF' : '#3B6EF6')
                            : Tokens.dim2)
                      }
                      if (item.metaHint !== '') {
                        Text(item.metaHint)
                          .fontSize(10.5)
                          .fontColor(item.isUser
                            ? (this.themeDark ? '#C8DCFF' : '#2563EB')
                            : Tokens.dim2)
                      }
                    }
                    .alignItems(VerticalAlign.Center)
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .padding({ left: 13, right: 13, top: 9, bottom: 9 })
                .constraintSize({ maxWidth: item.isUser ? '68%' : '76%' })
                .borderRadius(15)
                .backgroundColor(item.isUser ? this.userBubbleBg() : this.assistantBubbleBg())
                .border({
                  width: this.isCurrentItem(item.msg) ? 1 : 0.5,
                  color: this.isCurrentItem(item.msg)
                    ? Tokens.accent
                    : (item.isUser ? '#283B6EF6' : Mat.subCardBorderColor(this.hdsOn))
                })
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
                .onClick(() => {
                  Haptics.mapJump();
                  this.onJump(item.msg);
                })
                .gesture(LongPressGesture({ repeat: false, duration: 360 }).onAction(() => {
                  Haptics.long();
                  this.onManage(item.msg);
                }))

                if (item.isUser && this.isCurrentItem(item.msg)) {
                  Row()
                    .width(3)
                    .height(22)
                    .borderRadius(2)
                    .backgroundColor(Tokens.accent)
                }

                if (!item.isUser) {
                  Blank()
                }
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
            }
          }, (item: MapItem) => String(item.msg.seq) + '_' + String(item.preview.length) + '_' + (this.isCurrentItem(item.msg) ? '1' : '0'))
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .padding({ bottom: this.bottomInset + 16 })
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 18, right: 18, top: 10 })
    .alignItems(HorizontalAlign.Start)
  }
}
