import { Api } from '../common/Api';
import { AppCtx } from '../common/AppCtx';
import { CardIcon } from '../common/CardIcon';
import { Haptics } from '../common/Haptics';
import { Machine, Machines, MAX_MACHINE_NAME_LEN, sanitizeMachineName } from '../common/Machines';
import { Mat } from '../common/Mat';
import { BloomWaveTracker, Motion, MOTION_VIVID } from '../common/Motion';
import { Pairing } from '../common/Pairing';
import { PickerOption, PopupPicker } from '../common/PopupPicker';
import { Toast } from '../common/Toast';
import { Tokens } from '../common/Tokens';
import { HintLabel } from '../common/Widgets';
import { DeviceCard } from './DeviceCard';
import { MachineList } from './MachineList';
import { MachineRenameSheet, machineRenameSheetOpts } from './MachineRenameSheet';

const NET_MODE_OPTIONS: PickerOption[] = [
  { id: 'auto', label: '自动', sub: '同 Wi-Fi 优先局域网直连，出门自动切公网' },
  { id: 'lan', label: '仅局域网', sub: '不回退公网隧道入口' },
  { id: 'wan', label: '仅公网', sub: '始终走公网安全隧道' }
];

/**
 * 「连接与设备」面板：
 * 多电脑切换、网络策略（PopupPicker）、手动地址表单、
 * 外网访问双入口（统一让 AI 帮你配 & 手动向导）与当前设备概况。
 */
@Component
export struct ConnectPanel {
  api: Api = new Api('', '');
  @Link editBase: string;
  @Link editToken: string;
  @Prop saved: string = '';
  @Prop saveErr: string = '';
  @Prop saving: boolean = false;
  @Prop saveStage: number = 0;
  @Prop saveDetail: string = '';
  @Prop saveElapsed: number = 0;
  @Prop netMode: string = 'auto';
  @Prop machineName: string = '';
  @Prop currentBase: string = '';
  @Prop pluginVersion: string = '';
  @Prop sessionsCount: number = -1;
  @Prop connected: boolean = false;
  @Prop linkLoading: boolean = false;
  @Prop isLanLink: boolean = false;

  onSave: () => void = () => {};
  onNetMode: (mode: string) => void = () => {};
  onPickMachine: (id: string) => void = () => {};
  onRemoveMachine: (id: string) => void = () => {};
  onAddMachine: (wan: string, token: string, name: string) => void = () => {};
  onOpenPair: (entry: string) => void = () => {};
  onOpenGuide: (kind: string) => void = () => {};
  onOpenConnectForm: () => void = () => {};
  onReconnect: () => void = () => {};
  onRemoveCurrent: () => void = () => {};

  @StorageLink('bottomInset') bottomInset: number = 20;
  @StorageLink('hdsOn') hdsOn: boolean = true;
  @StorageLink('themeDark') themeDark: boolean = true;
  @StorageLink('motionMode') motionMode: string = MOTION_VIVID;
  @StorageLink('machineName') liveMachineName: string = '';
  @StorageLink('freeRelayActive') freeRelayActive: boolean = false;
  @StorageLink('freeRelayEnabled') freeRelayEnabled: boolean = false;
  @StorageLink('freeRelayConnected') freeRelayConnected: boolean = false;
  @StorageLink('freeRelayQuotaSummary') freeRelayQuotaSummary: string = '';
  @StorageLink('freeRelayDailyLimit') freeRelayDailyLimit: number = 0;

  @State private addOn: boolean = false;
  @State private addBase: string = '';
  @State private addToken: string = '';
  @State private addName: string = '';
  @State private addErr: string = '';

  @State private renameOn: boolean = false;
  @State private renameId: string = '';
  @State private renameName: string = '';
  @State private renameDefault: string = '';
  @State private renameAddr: string = '';
  @State private renameIsCustom: boolean = false;
  @State private renameOpenSeq: number = 0;
  @State private entered: boolean = true;
  private enterTimer: number = -1;
  private wave: BloomWaveTracker = new BloomWaveTracker();

  aboutToAppear(): void {
    if (Motion.isFlagship(this.motionMode) && !Motion.isEnterSuppressed()) {
      this.entered = false;
      this.enterTimer = setTimeout(() => {
        this.enterTimer = -1;
        this.entered = true;
      }, 24);
    } else {
      this.entered = true;
    }
  }

  aboutToDisappear(): void {
    if (this.enterTimer >= 0) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
  }

  private confirmRemoveMachine(id: string): void {
    Haptics.warn();
    AppCtx.confirm(
      '忘记这台电脑',
      '会从这台手机上删掉它的地址与令牌；电脑端不受影响。',
      '忘记',
      () => {
        this.onRemoveMachine(id);
      },
      true
    );
  }

  private submitAddMachine(): void {
    const rawBase: string = this.addBase.trim();
    const rawToken: string = this.addToken.trim();
    if (rawBase === '') {
      this.addErr = '请填写这台电脑的连接地址。';
      Haptics.error();
      return;
    }
    if (rawBase.indexOf('://') >= 0 && !/^https?:\/\//i.test(rawBase)) {
      this.addErr = '连接地址仅支持 http:// 或 https:// 协议。';
      Haptics.error();
      return;
    }
    const norm: string = Pairing.normalizeBase(rawBase);
    if (!/^https?:\/\/[^\s/]+/i.test(norm)) {
      this.addErr = '连接地址格式不正确，请检查域名或 IP 端口。';
      Haptics.error();
      return;
    }
    if (rawToken === '') {
      this.addErr = '请填写访问令牌。';
      Haptics.error();
      return;
    }
    Haptics.confirm();
    this.addErr = '';
    this.addOn = false;
    this.onAddMachine(norm, rawToken, sanitizeMachineName(this.addName));
    Toast.ok('已添加并切换');
  }

  private openRenameFor(id: string, fallbackName: string = ''): void {
    const m: Machine | null = Machines.getById(id);
    if (m !== null) {
      this.renameId = m.id;
      this.renameName = m.name !== '' ? m.name : fallbackName;
      this.renameDefault = Machines.defaultNameOf(m);
      this.renameAddr = Machines.primaryAddressOf(m);
      this.renameIsCustom = m.customName === true;
    } else {
      const targetId: string = id !== '' ? id : Machines.activeId();
      if (targetId === '') {
        return;
      }
      this.renameId = targetId;
      this.renameName = fallbackName !== '' ? fallbackName : (this.liveMachineName !== '' ? this.liveMachineName : this.machineName);
      this.renameDefault = '';
      this.renameAddr = this.currentBase;
      this.renameIsCustom = false;
    }
    this.renameOpenSeq += 1;
    this.renameOn = true;
  }

  private commitRenameMachine(nextName: string): void {
    if (Machines.rename(this.renameId, nextName)) {
      this.renameOn = false;
      Toast.ok('已更新设备名称');
    }
  }

  private resetRenameMachine(): void {
    const restored: string = Machines.resetName(this.renameId);
    if (restored !== '') {
      this.renameOn = false;
      Toast.ok('已恢复默认名称');
    }
  }

  @Builder
  sectionTitle(text: string, topMargin: number, waveKey: string, fallbackDistVp: number) {
    Text(text)
      .fontSize(Tokens.fsCaption)
      .fontColor(Tokens.dim2)
      .letterSpacing(1.4)
      .margin({ left: 6, top: topMargin, bottom: 8 })
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record(waveKey, area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomHeaderOpacityAnimByDist(this.wave.distanceOf(waveKey, fallbackDistVp), this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_HEADER_SCALE_START,
        centerX: '0%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomHeaderScaleAnimByDist(this.wave.distanceOf(waveKey, fallbackDistVp), this.motionMode)
        : null)
  }

  @Builder
  addMachineSheet() {
    Scroll() {
      Column() {
        Row() {
          Text('添加电脑')
            .fontSize(Tokens.fsTitle)
            .fontWeight(FontWeight.Bold)
            .fontColor(Tokens.fg)
          HintLabel({
            title: '',
            tipText: '填入另一台电脑的地址与访问令牌即可切换；同一台电脑无需重复添加。'
          })
          .margin({ left: 6 })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ bottom: 14 })

        TextInput({ text: this.addName, placeholder: '自定义设备名称（可选，如公司台式机）' })
          .id('add_machine_name_input')
          .height(44)
          .fontSize(Tokens.fsBody)
          .fontColor(Tokens.fg)
          .placeholderColor(Tokens.dim2)
          .maxLength(MAX_MACHINE_NAME_LEN)
          .cancelButton({ style: CancelButtonStyle.INPUT })
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.surface2)
          .margin({ bottom: 10 })
          .onChange((v: string) => {
            this.addName = v;
          })

        TextInput({ text: this.addBase, placeholder: 'https://dsh.example.com 或 192.168.1.3:8901' })
          .height(44)
          .fontSize(Tokens.fsBody)
          .fontColor(Tokens.fg)
          .placeholderColor(Tokens.dim2)
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.surface2)
          .margin({ bottom: 10 })
          .onChange((v: string) => {
            this.addBase = v;
            if (this.addErr !== '') {
              this.addErr = '';
            }
          })

        TextInput({ text: this.addToken, placeholder: '访问令牌' })
          .type(InputType.Password)
          .height(44)
          .fontSize(Tokens.fsBody)
          .fontColor(Tokens.fg)
          .placeholderColor(Tokens.dim2)
          .borderRadius(Tokens.rInput)
          .backgroundColor(Tokens.surface2)
          .onChange((v: string) => {
            this.addToken = v;
            if (this.addErr !== '') {
              this.addErr = '';
            }
          })

        if (this.addErr !== '') {
          Text(this.addErr)
            .fontSize(Tokens.fsFoot)
            .fontColor(Tokens.err)
            .lineHeight(18)
            .width('100%')
            .padding(10)
            .margin({ top: 10 })
            .backgroundColor(Tokens.intrBg)
            .borderRadius(Tokens.rSm)
        }

        Row() {
          Text('取消')
            .fontSize(Tokens.fsBody)
            .fontColor(Tokens.fg)
            .layoutWeight(1)
            .height(46)
            .textAlign(TextAlign.Center)
            .borderRadius(Tokens.rInput)
            .backgroundColor(Tokens.surface2)
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
            .onClick(() => {
              Haptics.soft();
              this.addOn = false;
            })
          Text('添加并切换')
            .fontSize(Tokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tokens.accentInk)
            .layoutWeight(1)
            .height(46)
            .textAlign(TextAlign.Center)
            .borderRadius(Tokens.rInput)
            .backgroundColor(Tokens.accent)
            .margin({ left: 10 })
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
            .onClick(() => {
              this.submitAddMachine();
            })
        }
        .width('100%')
        .margin({ top: 16 })
      }
      .width('100%')
      .padding({ left: 18, right: 18, top: 18, bottom: this.bottomInset + 20 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .scrollBar(BarState.Off)
  }

  @Builder
  renameMachineSheet() {
    MachineRenameSheet({
      machineId: this.renameId,
      initialName: this.renameName,
      openSeq: this.renameOpenSeq,
      defaultName: this.renameDefault,
      primaryAddr: this.renameAddr,
      isCustom: this.renameIsCustom,
      onCancel: () => {
        this.renameOn = false;
      },
      onConfirm: (nextName: string) => {
        this.commitRenameMachine(nextName);
      },
      onResetDefault: () => {
        this.resetRenameMachine();
      }
    })
  }

  @Builder
  guideEntryCard(title: string, sub: string, tag: string, kind: string, waveKey: string, fallbackDistVp: number,
    iconSymbol: Resource, iconTone: string) {
    Row() {
      CardIcon({
        symbol: iconSymbol,
        tone: iconTone,
        entered: this.entered,
        distanceVp: this.wave.distanceOf(waveKey, fallbackDistVp)
      })
      .margin({ right: 12 })

      Column() {
        Text(title)
          .fontSize(Tokens.fsBodyLg)
          .fontColor(Tokens.fg)
        Text(sub)
          .fontSize(Tokens.fsFoot)
          .fontColor(Tokens.dim2)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ right: 8 })

      Text(tag)
        .fontSize(Tokens.fsCaption)
        .fontColor(Tokens.accent)
        .backgroundColor(Tokens.accentSoft)
        .borderRadius(Tokens.rPill)
        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
        .margin({ right: 8 })

      if (Motion.isFlagship(this.motionMode)) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(14)
          .fontColor([Tokens.dim2])
      } else {
        Text('›')
          .fontSize(17)
          .fontColor(Tokens.dim2)
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 13, bottom: 13 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(Mat.cardBg(this.hdsOn))
    .border(Mat.cardBorder(this.hdsOn))
    .shadow(Mat.rowShadow(this.hdsOn))
    .borderRadius(Tokens.rRow)
    .clip(true)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
    .onAreaChange((_old: Area, area: Area) => {
      this.wave.record(waveKey, area);
    })
    .animation(null)
    .opacity(this.entered ? 1 : 0)
    .animation(this.entered
      ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf(waveKey, fallbackDistVp), this.motionMode)
      : null)
    .scale({
      x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
      centerX: '50%',
      centerY: '50%'
    })
    .animation(this.entered
      ? Motion.bloomScaleAnimByDist(this.wave.distanceOf(waveKey, fallbackDistVp), this.motionMode)
      : null)
    .onClick(() => {
      Haptics.tap();
      this.onOpenGuide(kind);
    })
  }

  build() {
    Column() {
      // 1. 多电脑管理（内部逐台电脑独立卡片，共享同一空间波纹追踪器）
      this.sectionTitle('电脑', 6, 'hdr:machines', 0)
      MachineList({
        entered: this.entered,
        wave: this.wave,
        onPick: (id: string) => {
          this.onPickMachine(id);
          Toast.ok('已切换电脑');
        },
        onRemove: (id: string) => {
          this.confirmRemoveMachine(id);
        },
        onRename: (id: string, name: string) => {
          this.openRenameFor(id, name);
        }
      })

      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.renameOn, this.renameMachineSheet(),
          machineRenameSheetOpts(this.hdsOn, () => {
            this.renameOn = false;
          }))

      // 精简醒目的添加电脑入口区：主按钮一键扫码/粘贴令牌，下方并列手动添加与首次配对引导，消除顶栏与多芯片重复
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.qrcode'))
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor(['#FFFFFF'])
          Text('扫码或粘贴令牌添加电脑')
            .fontSize(Tokens.fsBodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
        }
        .width('100%')
        .height(46)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .borderRadius(Tokens.rRow)
        .backgroundColor(Tokens.accent)
        .shadow({ radius: 14, color: Tokens.accentGlow, offsetY: 3 })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
        .onClick(() => {
          Haptics.confirm();
          this.onOpenPair('scan');
        })

        Row({ space: 8 }) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.plus_circle'))
              .fontSize(14)
              .fontColor([Tokens.accent])
            Text('手动填写地址')
              .fontSize(Tokens.fsFoot)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.fg)
          }
          .layoutWeight(1)
          .height(38)
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .borderRadius(Tokens.rMd)
          .backgroundColor(Mat.cardBg(this.hdsOn))
          .border(Mat.cardBorder(this.hdsOn))
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
          .onClick(() => {
            Haptics.tap();
            this.addBase = '';
            this.addToken = '';
            this.addName = '';
            this.addErr = '';
            this.addOn = true;
          })

          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.questionmark_circle'))
              .fontSize(14)
              .fontColor([Tokens.accent])
            Text('首次配对引导')
              .fontSize(Tokens.fsFoot)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tokens.fg)
          }
          .layoutWeight(1)
          .height(38)
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .borderRadius(Tokens.rMd)
          .backgroundColor(Mat.cardBg(this.hdsOn))
          .border(Mat.cardBorder(this.hdsOn))
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
          .onClick(() => {
            Haptics.tap();
            this.onOpenPair('guide');
          })
        }
        .width('100%')
      }
      .width('100%')
      .margin({ top: 4, bottom: 4 })
      .onAreaChange((_old: Area, area: Area) => {
        this.wave.record('conn:chips', area);
      })
      .animation(null)
      .opacity(this.entered ? 1 : 0)
      .animation(this.entered
        ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('conn:chips', 136), this.motionMode)
        : null)
      .scale({
        x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
        centerX: '50%',
        centerY: '50%'
      })
      .animation(this.entered
        ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('conn:chips', 136), this.motionMode)
        : null)

      Row()
        .width(0)
        .height(0)
        .bindSheet($$this.addOn, this.addMachineSheet(),
          Mat.sheetOpts(this.hdsOn, SheetSize.FIT_CONTENT, () => {
            this.addOn = false;
          }, true, true))

      // 2. 网络与地址（逐条独立卡片；地址与令牌输入框收进二级菜单「连接地址与外网」）
      this.sectionTitle('网络与连接地址', 16, 'hdr:net', 176)
      Column({ space: 9 }) {
        Row() {
          CardIcon({
            symbol: $r('sys.symbol.wifi'),
            tone: 'blue',
            entered: this.entered,
            distanceVp: this.wave.distanceOf('conn:net', 256)
          })
          .margin({ right: 12 })

          Row() {
            Text('连接优先策略')
              .fontSize(Tokens.fsBodyLg)
              .fontColor(Tokens.fg)
            HintLabel({
              title: '',
              tipText: '自动：同一 Wi-Fi 下优先走局域网直连，出门自动走公网隧道；仅局域网：不回退隧道；仅公网：强制走隧道入口。'
            })
            .margin({ left: 6 })
          }
          .layoutWeight(1)
          .alignItems(VerticalAlign.Center)

          PopupPicker({
            options: NET_MODE_OPTIONS,
            selected: this.netMode,
            title: '连接优先策略',
            popupWidth: 236,
            onSelect: (mode: string) => {
              this.onNetMode(mode);
            }
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
        .alignItems(VerticalAlign.Center)
        .backgroundColor(Mat.cardBg(this.hdsOn))
        .border(Mat.cardBorder(this.hdsOn))
        .shadow(Mat.rowShadow(this.hdsOn))
        .borderRadius(Tokens.rRow)
        .clip(true)
        .onAreaChange((_old: Area, area: Area) => {
          this.wave.record('conn:net', area);
        })
        .animation(null)
        .opacity(this.entered ? 1 : 0)
        .animation(this.entered
          ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('conn:net', 256), this.motionMode)
          : null)
        .scale({
          x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          centerX: '50%',
          centerY: '50%'
        })
        .animation(this.entered
          ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('conn:net', 256), this.motionMode)
          : null)

        // 连接地址与外网（隐藏进二级菜单）
        Row() {
          CardIcon({
            symbol: $r('sys.symbol.link'),
            tone: 'violet',
            entered: this.entered,
            distanceVp: this.wave.distanceOf('conn:form', 332)
          })
          .margin({ right: 12 })

          Column() {
            Text('连接地址与外网')
              .fontSize(Tokens.fsBodyLg)
              .fontColor(Tokens.fg)
            Text(this.currentBase !== '' ? this.currentBase : '手动修改电脑地址与访问令牌')
              .fontSize(Tokens.fsFoot)
              .fontColor(Tokens.dim2)
              .fontFamily(this.currentBase !== '' ? 'monospace' : 'sans-serif')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          .margin({ right: 8 })

          if (Motion.isFlagship(this.motionMode)) {
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(14)
              .fontColor([Tokens.dim2])
          } else {
            Text('›')
              .fontSize(17)
              .fontColor(Tokens.dim2)
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 13, bottom: 13 })
        .alignItems(VerticalAlign.Center)
        .backgroundColor(Mat.cardBg(this.hdsOn))
        .border(Mat.cardBorder(this.hdsOn))
        .shadow(Mat.rowShadow(this.hdsOn))
        .borderRadius(Tokens.rRow)
        .clip(true)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
        .onAreaChange((_old: Area, area: Area) => {
          this.wave.record('conn:form', area);
        })
        .animation(null)
        .opacity(this.entered ? 1 : 0)
        .animation(this.entered
          ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('conn:form', 332), this.motionMode)
          : null)
        .scale({
          x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
          centerX: '50%',
          centerY: '50%'
        })
        .animation(this.entered
          ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('conn:form', 332), this.motionMode)
          : null)
        .onClick(() => {
          Haptics.tap();
          this.onOpenConnectForm();
        })
      }
      .width('100%')

      // 4. 外网访问配置（逐条独立卡片）
      this.sectionTitle('外网访问配置', 16, 'hdr:guide', 416)
      Column({ space: 9 }) {
        if (this.freeRelayActive || this.freeRelayEnabled || this.freeRelayDailyLimit > 0) {
          Row() {
            CardIcon({
              symbol: $r('sys.symbol.cloud_fill'),
              tone: 'blue',
              entered: this.entered,
              distanceVp: this.wave.distanceOf('guide:relay', 442)
            })
            .margin({ right: 12 })

            Column() {
              Text('官方免费云通道（纯文本）')
                .fontSize(Tokens.fsBodyLg)
                .fontColor(Tokens.fg)
              Text(this.freeRelayQuotaSummary !== ''
                ? (this.freeRelayQuotaSummary + ' · 不支持发图')
                : '免配置直连 · 默认 15 MB/天、150 MB/月，不支持发图')
                .fontSize(Tokens.fsFoot)
                .fontColor(Tokens.dim2)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ top: 2 })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            .margin({ right: 8 })

            Text(this.freeRelayActive ? '使用中' : (this.freeRelayConnected ? '已就绪' : '免配置'))
              .fontSize(Tokens.fsCaption)
              .fontColor(this.freeRelayActive ? Tokens.doneInk : Tokens.accent)
              .backgroundColor(this.freeRelayActive ? Tokens.doneBg : Tokens.accentSoft)
              .borderRadius(Tokens.rPill)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 13, bottom: 13 })
          .alignItems(VerticalAlign.Center)
          .backgroundColor(Mat.cardBg(this.hdsOn))
          .border(Mat.cardBorder(this.hdsOn))
          .shadow(Mat.rowShadow(this.hdsOn))
          .borderRadius(Tokens.rRow)
          .clip(true)
          .onAreaChange((_old: Area, area: Area) => {
            this.wave.record('guide:relay', area);
          })
          .animation(null)
          .opacity(this.entered ? 1 : 0)
          .animation(this.entered
            ? Motion.bloomOpacityAnimByDist(this.wave.distanceOf('guide:relay', 442), this.motionMode)
            : null)
          .scale({
            x: this.entered ? 1 : Motion.BLOOM_SCALE_START,
            y: this.entered ? 1 : Motion.BLOOM_SCALE_START,
            centerX: '50%',
            centerY: '50%'
          })
          .animation(this.entered
            ? Motion.bloomScaleAnimByDist(this.wave.distanceOf('guide:relay', 442), this.motionMode)
            : null)
        }

        this.guideEntryCard('让 AI 帮你配', '配置自己的不限流外网通道（支持发图与远程桌面）', '自动方案', 'ai', 'guide:ai', 496,
          $r('sys.symbol.wand_and_stars'), 'violet')
        this.guideEntryCard('外网访问配置向导', '按 7 步手动命令配置 Cloudflare 安全隧道', '手动向导', 'tunnel', 'guide:tunnel', 568,
          $r('sys.symbol.cloud_fill'), 'blue')
      }
      .width('100%')

      // 7-12. 当前设备概况与断开/移除（内部逐条独立卡片，共享同一空间波纹追踪器）
      DeviceCard({
        name: this.liveMachineName !== '' ? this.liveMachineName : this.machineName,
        base: this.currentBase,
        pluginVersion: this.pluginVersion,
        sessions: this.sessionsCount,
        startIdx: 7,
        entered: this.entered,
        wave: this.wave,
        onRename: (): void => {
          const cur: Machine | null = Machines.active();
          if (cur !== null) {
            this.openRenameFor(cur.id, cur.name);
          }
        },
        onReconnect: (): void => {
          this.onReconnect();
        },
        onRemove: (): void => {
          this.onRemoveCurrent();
        }
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
