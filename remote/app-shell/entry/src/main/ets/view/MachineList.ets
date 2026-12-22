import { CardIcon } from '../common/CardIcon';
import { ago } from '../common/Format';
import { Haptics } from '../common/Haptics';
import { Machine, Machines } from '../common/Machines';
import { Mat } from '../common/Mat';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../common/Motion';
import { Tokens } from '../common/Tokens';

/**
 * 已配对的电脑列表（F08 / L6）：
 * - 清晰展示单台电脑已合并关联的通路标签（局域网 + 公网 / 局域网 / 公网）
 * - 支持端到端加密的电脑展示「端到端加密」微标
 * - 点一行切换、右侧编辑按钮/长按均可自定义名称、多设备时右侧 × 可移除；由 @StorageLink('machinesVer') 驱动刷新。
 */
@Component
export struct MachineList {
  @Prop entered: boolean = true;
  wave: BloomWaveTracker = new BloomWaveTracker();
  @StorageLink('machinesVer') ver: number = 0;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;
  onPick: (id: string) => void = () => {};
  onRemove: (id: string) => void = () => {};
  onRename: (id: string, name: string) => void = () => {};

  private rowKey(m: Machine): string {
    const lanCnt: number = m.lan !== undefined ? m.lan.length : 0;
    const pubFlag: string = Machines.hasE2ee(m) ? '1' : '0';
    const customFlag: string = m.customName === true ? '1' : '0';
    const rawHost: string = m.hostName !== undefined ? m.hostName : '';
    const chLabel: string = Machines.channelLabel(m);
    return m.id + '@' + String(m.at) + ':' + m.name + ':' + rawHost + ':' + customFlag + ':' + m.wan + ':' +
      String(lanCnt) + ':' + chLabel + ':' + pubFlag + ':' + String(this.ver);
  }

  @Builder
  rowMenu(m: Machine) {
    Menu() {
      MenuItem({ content: '重命名' })
        .onClick(() => {
          Haptics.tap();
          this.onRename(m.id, m.name);
        })
      MenuItem({ content: '忘记这台电脑' })
        .onClick(() => {
          Haptics.tap();
          this.onRemove(m.id);
        })
    }
  }

  @Builder
  row(m: Machine, idx: number) {
    Row() {
      CardIcon({
        symbol: $r('sys.symbol.display'),
        entered: this.entered,
        distanceVp: this.wave.distanceOf('mach:' + m.id, 56 + idx * 82)
      })
      .margin({ right: 12 })

      Column() {
        Row() {
          Text(m.name)
            .fontSize(Tokens.fsBodyLg)
            .fontWeight(m.id === Machines.activeId() ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(Tokens.fg)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (m.id === Machines.activeId()) {
            Text('当前')
              .fontSize(Tokens.fsCaption)
              .fontColor(Tokens.accent)
              .backgroundColor(Tokens.accentSoft)
              .borderRadius(Tokens.rPill)
              .padding({ left: 8, right: 8, top: 2, bottom: 2 })
              .margin({ left: 6 })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (Machines.channelLabel(m) !== '' || Machines.hasE2ee(m)) {
          Flex({ wrap: FlexWrap.Wrap }) {
            if (Machines.channelLabel(m) !== '') {
              Text(Machines.channelLabel(m))
                .fontSize(Tokens.fsCaption)
                .fontWeight(Machines.isDualChannel(m) ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(Machines.isDualChannel(m) ? Tokens.runInk : Tokens.dim)
                .backgroundColor(Machines.isDualChannel(m) ? Tokens.runBg : Tokens.surface2)
                .borderRadius(Tokens.rPill)
                .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                .margin({ right: 6, top: 4 })
            }
            if (Machines.hasE2ee(m)) {
              Text('端到端加密')
                .fontSize(Tokens.fsCaption)
                .fontColor(Tokens.doneInk)
                .backgroundColor(Tokens.doneBg)
                .borderRadius(Tokens.rPill)
                .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                .margin({ right: 6, top: 4 })
            }
          }
          .width('100%')
          .margin({ top: 2 })
        }

        Text(Machines.subInfoLine(m, ago(m.at)))
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.dim2)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 4 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Row({ space: 4 }) {
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.square_and_pencil'))
            .fontSize(15)
            .fontColor([m.id === Machines.activeId() ? Tokens.accent : Tokens.dim])
        }
        .id('machine_rename_btn_' + String(idx))
        .width(34)
        .height(34)
        .borderRadius(Tokens.rPill)
        .backgroundColor(Mat.subCardBg(this.hdsOn))
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
        .accessibilityText('自定义设备名称')
        .onClick(() => {
          Haptics.tap();
          this.onRename(m.id, m.name);
        })

        if (Machines.list().length > 1) {
          Text('×')
            .id('machine_remove_btn_' + String(idx))
            .fontSize(17)
            .fontColor(Tokens.dim2)
            .width(34)
            .height(34)
            .textAlign(TextAlign.Center)
            .borderRadius(Tokens.rPill)
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
            .accessibilityText('忘记这台电脑')
            .onClick(() => {
              Haptics.tap();
              this.onRemove(m.id);
            })
        }
      }
      .alignItems(VerticalAlign.Center)
      .margin({ left: 6 })
    }
    .width('100%')
    .padding({ left: 16, right: 10, top: 12, bottom: 12 })
    .alignItems(VerticalAlign.Center)
    .borderRadius(Tokens.rRow)
    .backgroundColor(m.id === Machines.activeId() ? Tokens.accentSoft : Mat.cardBg(this.hdsOn))
    .border({
      width: 1,
      color: m.id === Machines.activeId() ? Tokens.accent : Mat.cardBorderColor(this.hdsOn)
    })
    .shadow(Mat.rowShadow(this.hdsOn))
    .clip(true)
    .margin({ bottom: 9 })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
    .onAreaChange((_old: Area, area: Area) => {
      this.wave.record('mach:' + m.id, area);
    })
    .animation(null)
    .opacity(this.entered ? 1 : 0)
    .animation(this.entered
      ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('mach:' + m.id, 56 + idx * 82), this.motionMode)
      : null)
    .scale({
      x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      centerX: '50%',
      centerY: '50%'
    })
    .animation(this.entered
      ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('mach:' + m.id, 56 + idx * 82), this.motionMode)
      : null)
    .onClick(() => {
      Haptics.tap();
      this.onPick(m.id);
    })
    .bindContextMenu(this.rowMenu(m), ResponseType.LongPress)
  }

  build() {
    Column() {
      ForEach(Machines.list(), (m: Machine, idx: number) => {
        this.row(m, idx)
      }, (m: Machine) => this.rowKey(m))
    }
    .width('100%')
  }
}
