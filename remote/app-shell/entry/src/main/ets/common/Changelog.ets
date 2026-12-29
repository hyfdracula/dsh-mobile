/**
 * 应用历史版本更新说明数据（供「设置 -> 关于与协议 -> 更新说明」展示）：
 * - 正式版（channel === 'release'，版本号第三位为 0，如 3.1.0 / 3.2.0）：仅展示跨中版本 / 大版本汇总说明；
 * - 开发版（channel === 'dev'，版本号第三位 > 0，如 3.1.19）：完整展示每一个独立小版本与历史正式里程碑。
 */

export type ChangelogChannel = 'release' | 'dev';

export interface ChangelogEntry {
  version: string;
  date: string;
  channel: ChangelogChannel;
  summary: string;
  items: string[];
}

/** 根据应用版本号判断是否为开发版小版本（x.y.z 中 z > 0 为 dev，z === 0 为正式版）。 */
export function isDevVersionName(versionName: string): boolean {
  const clean: string = versionName.trim().replace(/^v/i, '');
  const parts: string[] = clean.split('.');
  if (parts.length < 3) {
    return false;
  }
  const patch: number = Number(parts[2]);
  return Number.isFinite(patch) && patch > 0;
}

/** 按运行通道筛选可展示的更新说明列表。 */
export function filterChangelogEntries(includeDev: boolean): ChangelogEntry[] {
  if (includeDev) {
    return CHANGELOG_ENTRIES;
  }
  const out: ChangelogEntry[] = [];
  for (let i = 0; i < CHANGELOG_ENTRIES.length; i++) {
    if (CHANGELOG_ENTRIES[i].channel === 'release') {
      out.push(CHANGELOG_ENTRIES[i]);
    }
  }
  return out;
}

export const CHANGELOG_ENTRIES: ChangelogEntry[] = [
  {
    version: 'v3.6.1',
    date: '2026-12-29',
    channel: 'release',
    summary: 'v3.6.0 -> v3.6.1 正式版汇总：switch default app icon to light white ceramic layered icon',
    items: [
      'switch default app icon to light white ceramic layered icon',
    ],
  },
  {
    version: 'v3.6.0',
    date: '2026-12-29',
    channel: 'release',
    summary: 'v3.5.9 -> v3.6.0 正式版汇总：add official free text-only cloud relay across server, gatew',
    items: [
      'add official free text-only cloud relay across server, gateway, and HarmonyOS client',
    ],
  },
  {
    version: 'v3.5.9',
    date: '2026-12-28',
    channel: 'release',
    summary: 'v3.5.8 -> v3.5.9 正式版汇总：插件与最新版 DSH 不兼容，功能无法正常使用（#745）',
    items: [
      '插件与最新版 DSH 不兼容，功能无法正常使用（#745）',
    ],
  },
  {
    version: 'v3.5.8',
    date: '2026-12-26',
    channel: 'release',
    summary: 'v3.5.7 -> v3.5.8 正式版汇总：unify session home header and tabbed control panel (PR #2)',
    items: [
      'unify session home header and tabbed control panel (PR #2)',
    ],
  },
  {
    version: 'v3.5.7',
    date: '2026-12-24',
    channel: 'release',
    summary: 'v3.5.6 -> v3.5.7 正式版汇总：我在一台设备上安装并启用DevEco Code后，切换到其他设备时发现所有设备都显示该功能；此外，其分类显示有时会消失，',
    items: [
      '我在一台设备上安装并启用DevEco Code后，切换到其他设备时发现所有设备都显示该功能；此外，其分类显示有时会消失，（#595）',
    ],
  },
  {
    version: 'v3.5.6',
    date: '2026-12-22',
    channel: 'release',
    summary: 'v3.5.5 -> v3.5.6 正式版汇总：建议支持自定义设备名称，便于区分多台设备（#524）',
    items: [
      '建议支持自定义设备名称，便于区分多台设备（#524）',
      '网段被误判为外网，实际为局域网（#559）',
      'chunk D1 IN queries at 80 variables to avoid SQLITE_ERROR',
    ],
  },
  {
    version: 'v3.5.5',
    date: '2026-12-15',
    channel: 'release',
    summary: 'v3.5.5 正式版（客户端与桌面网关插件版本号统一）：全面统一设置全层级卡片波纹飞入与纯蓝图标、桌面网关插件适配 DSH v0.3.0-rc.1 与 SQLite 存储，并加固会话缓存冷启动容错',
    items: [
      '全面统一设置全层级子页的 BloomWaveTracker 卡片距离波纹飞入动效与纯品牌蓝 CardIcon 视觉规范（覆盖连接与设备、已配对电脑列表、智能体引擎、预设与权限、电脑端插件、自动化任务、数据与存储、存储空间、关于与协议、更新说明及反馈全流程子页）',
      '桌面端网关插件 dsh-mobile-connect@3.5.5 全面适配官方 DeepSeek Harness v0.3.0-rc.1（兼容 0.2.x），放宽 engines.dsh 与 React 19 peerDependencies 声明，支持新模型目录/冷会话唤醒/投影接口与 SQLite 会话事件透明历史回退',
      '加固会话列表本地缓存与接口返回字段归一化（SessionModels / SessionApi），彻底杜绝缺失 cwd/title 字段导致的冷启动闪退隐患，并优化长地址断行与存储空间缓存行紧凑排布',
      '同步适配华为应用市场 AGC 托管隐私合规流程，统一鸿蒙客户端与桌面网关插件版本号至 3.5.5'
    ]
  },
  {
    version: 'v3.5.2',
    date: '2026-12-11',
    channel: 'release',
    summary: 'v3.5.1 -> v3.5.2 正式版汇总：enable Hvigor performance strategy and incremental cache opt',
    items: [
      'enable Hvigor performance strategy and incremental cache optimizations',
    ],
  },
  {
    version: 'v3.5.1',
    date: '2026-12-10',
    channel: 'release',
    summary: 'v3.5.0 -> v3.5.1 正式版汇总：add R2 admin media upload, Range streaming, and single ticke',
    items: [
      'add R2 admin media upload, Range streaming, and single ticket lookup',
    ],
  },
  {
    version: 'v3.5.0',
    date: '2026-12-04',
    channel: 'release',
    summary: 'v3.4 -> v3.5 正式版汇总：原生适配 ZCode 引擎、桌面端插件一键在线自更新、Windows/macOS 安装兜底与镜像加速，以及开发者工单台全链路升级',
    items: [
      '原生适配 ZCode 智能体引擎：直连官方 ZCode Protocol（app-server --surface desktop），支持只读双 SQLite 历史回溯、GLM-5.3 / GLM-5.3-Flash / GLM-5-Turbo 模型与思考深度档位切换、/plan 与 /compact 指令、会话分支（Fork）、多模态图片附件、双向权限/提问交互及「ZCode 增强桥接 Hook」一键安装',
      '桌面端 DSH 控制面板新增插件一键检查与在线自更新：支持正式版 / 开发版通道切换、国内镜像重试与无 PATH 绝对路径兜底命令，并彻底修复从 3.2.0 升级后的包名与界面依赖兼容问题（#31）',
      '首次配对「电脑端准备」全面加固：主命令升级为安装与覆盖更新通用指令，新增「兜底与加速命令」独立半模态卡片，提供 Windows 3 级自动寻址安装（进程 / 默认目录 / 卸载注册表）、一键修复用户 PATH、macOS 自动寻址安装与国内镜像加速',
      '开发者原生工单台旗舰进化（默认隐藏，开发者按需解锁）：落地四阶段真机验收闭环、阔折叠横屏真双栏对照、全链路健康自检灯板、本机 AGY Worker 实时心跳与远程中止、0ms 预取秒开、视频预览、悬浮新建与 QQ 群精简更新播报'
    ]
  },
  {
    version: 'v3.4.8',
    date: '2026-12-04',
    channel: 'dev',
    summary: '完善新手电脑端安装兜底与加速指引：解决 Windows/macOS 提示找不到 dsh 命令与国内下载慢痛点',
    items: [
      '首次配对「电脑端准备」主命令升级为 dsh plugin --profile desktop add dsh-mobile-connect@latest（安装与覆盖更新通用），Windows 终端指引切换为 PowerShell / DSH 内置终端',
      '新增「兜底与加速命令」独立半模态卡片：提供 Windows 3 级自动寻址（进程 / 默认目录 / 卸载注册表，兼容 PowerShell 5.1/7）一键安装与国内镜像安装、永久修复用户 PATH、macOS 自动寻址安装及国内镜像加速复制',
      '桌面端网关自更新服务（self-update.ts）在系统 PATH 缺失 dsh 时自动生成带绝对路径的手动兜底命令，避免复制后仍报找不到命令'
    ]
  },
  {
    version: 'v3.4.7',
    date: '2026-12-04',
    channel: 'dev',
    summary: '原生适配 ZCode 引擎：接入 ZCode Protocol、双 SQLite 历史回溯、模型与思考档位切换及增强桥接 Hook',
    items: [
      '网关新增原生 ZCode 引擎驱动（zcode-backend.ts + zcode-store.ts），直连 ZCode Protocol（app-server --surface desktop），支持流式输出、思考链与工具轨迹、/plan 与 /compact 指令、会话分支（Fork）、多模态图片附件与双向权限/问答交互',
      '支持直接只读解析 ZCode 双 SQLite 数据库（db.sqlite 与 tasks-index.sqlite）及 v2 提供商配置，自动呈现历史会话、Token 与上下文窗口占用、以及 GLM-5.3 / GLM-5.3-Flash / GLM-5-Turbo 模型与思考深度档位',
      '配套插件管理新增 ZCode 增强桥接 Hook（~/.zcode/cli/config.json 无损合并 hooks.events），支持 ZCode 桌面端运行期间的实时进度、审批与完成推送',
      '鸿蒙客户端引擎配置页、能力元数据与提示文案全面接入 ZCode，开箱即用'
    ]
  },
  {
    version: 'v3.4.6',
    date: '2026-12-04',
    channel: 'dev',
    summary: '修复桌面端网关插件升级无法启动问题、新增桌面面板一键自更新并优化聊天与反馈细节',
    items: [
      '修复桌面端插件 dsh-mobile-connect 从 3.2.0 升级后因配置名称与界面依赖错位导致无法启用的问题（#31）',
      '桌面端控制面板新增插件一键检查更新与在线升级能力，支持正式版与开发版通道切换',
      '优化聊天图片预览返回手势、待发图片栏左对齐以及相机取消时的空值兜底处理'
    ]
  },
  {
    version: 'v3.4.3',
    date: '2026-12-03',
    channel: 'dev',
    summary: '统一双端工单台体验：阔折叠横屏真双栏对照、一键播报简化版更新至 QQ 群并补齐与 Web 端全功能对齐',
    items: [
      '阔折叠真双栏主从视图（DeskTabPage.ets + DeskDetailPage.ets）：当窗口宽度 >= 600vp（阔折叠横屏/展开态或平板）时自动切换为左侧列表 + 右侧实时详情的双栏布局，支持 0ms 点击秒切与一键收起/展开左侧列表，与 Web 端体验保持完全统一',
      '一键播报简化版更新到 QQ 群（DeskModels.ets + DeskClient.ets + DeskDetailPage.ets）：在「验收通过」弹窗与已完结/待验收工单底部新增 QQ 群播报能力，自动将 AGY 技术报告提炼为去掉文件名与 Token 的群友易懂版本说明，确认微调后经云端队列发往粉丝群 1131519744',
      '阅读细节对齐（DeskModels.ets + DeskDetailPage.ets）：修复已完结工单残留待验收标签问题，并将 AGY 报告中本地 file:/// 链接渲染为清晰行内代码',
    ],
  },
  {
    version: 'v3.4.2',
    date: '2026-12-03',
    channel: 'dev',
    summary: '开发者工单台新增全链路健康自检灯板与顶部异常横幅，实时感知 NAS 采集、云端同步与本机 Worker 链路状态',
    items: [
      '全链路故障横幅（DeskModels.ets + DeskTabPage.ets）：仅当 NAS 采集掉线/超时、云端同步异常或本机 AGY Worker 出现卡单时在工单列表顶部亮起醒目红色异常条，电脑正常关机零误报打扰，点击直达自检灯板',
      '全链路自检灯板（DeskTabPage.ets）：在工单台「更多」底部面板内新增绿色/红色自检状态灯板，直观展示 NapCat QQ、轻启商店、GitHub、应用内 API 与云端同步各通道状态、详细报错及最近上报时间',
    ],
  },
  {
    version: 'v3.4.1',
    date: '2026-12-03',
    channel: 'dev',
    summary: '旗舰重构原生开发者工单台：四阶段真机验收闭环、本机 AGY Worker 实时心跳与远程中止、左滑快办、0ms 预取秒开、视频预览与悬浮新建工单',
    items: [
      '真实四阶段工作流与一键验收闭环（DeskModels.ets + DeskTabPage.ets + DeskDetailPage.ets）：将工单阶段升级为「待处理 / 修单中 / 待验收 / 已完结」，AGY 自动发版后的工单稳稳停留在「待验收」不再直接消失；详情页置顶验收决策卡展示测试版本号与直达下载按钮，底部拇指栏支持一键「验收通过 · 回复关单」串联回复应用内用户与关闭 Issue',
      '本机 AGY Worker 实时心跳与远程中止（DeskClient.ets + DeskTabPage.ets + DeskDetailPage.ets）：顶栏单行集成应用筛选胶囊与 Worker 在线/修单状态灯，修单期间顶部展示实时阶段与耗时横幅，详情页与列表左滑支持手机远程下发中止指令',
      '极致精简阅读、0ms 预取、视频预览与悬浮新建（DeskTabPage.ets + DeskDetailPage.ets）：后台自动预取前 5 条活跃工单详情与首图实现秒开；自动剥离元数据样板头并将派单指令转为紧凑气泡；支持列表项左滑一键派单/验收/关闭；新增关联视频附件带鉴权下载与内置原生 Video 播放；右下角新增液态玻璃悬浮「+」按钮支持手机选图新建工单并自动派给 AGY',
    ],
  },
  {
    version: 'v3.4.0',
    date: '2026-12-03',
    channel: 'release',
    summary: 'v3.3 -> v3.4 正式版汇总：内嵌开发者原生工单台、根治局域网配对后公网蜂窝断连、彻底消除 Antigravity 幽灵思考气泡与聊天长文/全屏看图体验全面加固',
    items: [
      '内嵌鸿蒙原生开发者工单台（默认隐藏，普通用户底部栏保持两栏）：开发者在「设置 -> 关于与协议 -> 开发者工单台」或长按底部版本号验证密码后开启底部「工单」栏及未读红点，支持按应用筛选、四阶段切换、私有截图画廊直连全屏看图、折叠诊断日志一键复制、底部拇指栏半模态一键派单给 AGY 或直接回复应用内用户',
      '根治局域网配对丢失公网入口与裸 IPv6 劫持（FB-261202-3775）：网关配对与 /api/info 统一回传公网隧道地址并过滤裸 IPv6，客户端引入公网入口优先级评分并支持已配对设备零重配自动自愈',
      '彻底消除 Antigravity 任务完成后幽灵思考气泡残留：移除占位助手气泡、双端接入权威 lastSeq 超尾裁剪与本地缓存自动自愈',
      '独立统一工单系统适配：移除 DSH 桌面端冗余反馈面板，鸿蒙客户端上报应用标识隔离并修复开发者回复徽标',
      '聊天交互与全屏看图打磨：长气泡展开/收起按钮统一为居中全宽大胶囊无裁切，全屏看图优先拦截系统返回键不误退聊天页，补齐下滑关闭手势与输入框缩略图左对齐',
    ],
  },
  {
    version: 'v3.3.5',
    date: '2026-12-03',
    channel: 'dev',
    summary: '内嵌开发者原生工单台（默认隐藏，验证密码后开启底部「工单」栏），支持手机秒开工单、查看私有截图/折叠日志、一键派给本机 AGY 修复与直接回复应用内用户',
    items: [
      '开发者工单台原生客户端（DeskClient.ets + DeskModels.ets）：直连云端 Feedback Desk，使用 Bearer 令牌鉴权并将凭据加密存入鸿蒙系统 Asset Store（401 自动静默续登），内置本地 preferences 秒开缓存及私有截图带鉴权缓存到本地 file://',
      '原生工单列表与详情页（DeskTabPage.ets + DeskDetailPage.ets + DeskLoginSheet.ets）：顶部按应用筛选与四阶段分段（待处理 / AGY 中 / 已完成 / 应用内）、原生下拉刷新与搜索、截图横向画廊直连全屏看图、MdBody 渲染正文与 AGY 报告、诊断日志默认折叠并支持一键复制、底部拇指栏半模态抽屉一键派单给 AGY 或回复 App 用户',
      '无打扰按需解锁（ShellPage.ets + SettingsPage.ets + AboutPanel.ets + Index.ets）：普通用户底部栏保持「会话 | 设置」两栏；开发者可在「设置 -> 关于与协议 -> 开发者工单台」或长按设置底部版本号验证后解锁第三栏「工单」及未读角标',
    ],
  },
  {
    version: 'v3.3.4',
    date: '2026-12-02',
    channel: 'dev',
    summary: '修复长消息展开后底部「收起长文」按钮右侧裁切并统一为双态全宽大胶囊，修复全屏预览聊天框导入图片时系统返回直接退出上一级的问题',
    items: [
      '聊天长气泡按钮重塑（ChatBubbleItem.ets）：用户与助手长文本气泡的「展开全文 / 收起长文」统一为等宽居中大长胶囊按钮（用户气泡精确锁宽 270vp 对齐 300vp 容器与 15vp 两侧留白），彻底根治展开后右侧「收起长文」被裁切的问题',
      '全屏看图返回拦截与交互完善（ChatPage.ets + Index.ets + SettingsPage.ets + FeedbackPage.ets）：在所有 HdsNavDestination 的 onBackPressed() 首位优先拦截 bigImg 全屏预览（修复 HarmonyOS Navigation 顶层子页优先吞掉系统返回导致退出聊天页而非关图的问题）；点击输入框导入缩略图预览前自动收起软键盘，大图补齐 height(100%) 防长截图溢出、右上角关闭圆钮与下滑关闭手势',
    ],
  },
  {
    version: 'v3.3.3',
    date: '2026-12-02',
    channel: 'dev',
    summary: '适配独立统一工单平台：移除 DSH 桌面端冗余的「用户反馈」面板与代理路由，并修复手机端工单应用隔离及开发者回复徽标',
    items: [
      '电脑端网关（client/index.ts + panel.ts）：删除原内嵌在 DSH 设置中的「用户反馈」面板（FeedbackSection.tsx）及 4 条 /api/dsh-mobile/panel/feedback/* 代理路由，工单审核与回复全部收敛至独立统一工单系统',
      '鸿蒙客户端（Feedback.ets + FeedbackDetailView.ets）：提交工单显式附带 app: agent-mobile，拉取「我的反馈」追加 ?app=agent-mobile 实现多应用隔离；新增 isDevReply() 统一兼容 author/from 为 dev 与 admin，修复统一工单系统回复在手机端误显示为「用户」徽标的问题',
    ],
  },
  {
    version: 'v3.3.2',
    date: '2026-12-02',
    channel: 'dev',
    summary: '根治 Antigravity 任务完成后底部永久残留「正在桌面端处理你的消息…」幽灵思考气泡的缺陷，并补齐双端权威尾 seq 截断与本地缓存自愈',
    items: [
      '桌面端网关（antigravity-backend.ts + openclaw-backend.ts）：移除手机等待落盘窗口期人为合成的「正在桌面端处理你的消息… / 正在桌面端启动新会话…」占位助手气泡（避免临时抬高 seq 污染后续对齐），改为由客户端运行态 TypingBubble 原生展示；phoneTurnBuffer 升级为每次读取即时淘汰已匹配、已被新落盘回合超越或超时的条目并兼容剥离图片尾标比对',
      '双端权威尾号同步协议（routes/backends.ts + routes/sessions.ts + ApiTypes.ets + SessionApi.ets）：所有会话的 /messages 接口与 SSE 推送统一回传权威 lastSeq（完整兼容 DSH 非连续 seq 与外部引擎连续 seq）',
      '鸿蒙端消息合并与缓存自愈（ChatHelpers.ets + ChatPage.ets）：mergeMessageList、load、refreshSoft、pollOnce 与 SSE 更新全面接入权威 lastSeq 超尾裁剪，并在非运行态及冷启动读取 ChatCache 时自动剔除历史残留的桌面占位思考气泡，已污染的本地会话首次进入即可原地自愈清除',
    ],
  },
  {
    version: 'v3.3.1',
    date: '2026-12-02',
    channel: 'dev',
    summary: '根治局域网扫码配对后公网蜂窝网络连不上（裸 IPv6 劫持公网入口）的关键缺陷，并支持已配对设备自动自愈公网隧道地址（FB-261202-3775）',
    items: [
      '电脑端网关（gateway/src/index.ts）：/api/pair/claim、/api/pair/remote/poll 与 /api/info 统一回传已配置的公网隧道地址 publicUrl，同时过滤掉家用路由器默认拦截入站的裸 IPv6 地址，避免局域网配对丢失公网隧道入口（同时向下兼容旧版客户端）',
      '鸿蒙端地址合并与配对保存（ApiUtil.ets + Machines.ets + PairPage.ets）：引入公网入口优先级评分（HTTPS 隧道 > 公网域名/IPv4 > 裸 IPv6），彻底禁止从局域网地址列表 lan[] 中提拔裸 IPv6（如 2409:...）冒充公网入口；扫码或口令配对命中局域网时自动保留网关回传或二维码携带的 HTTPS 隧道地址',
      '已配对设备零重配自动自愈与链路状态同步（Index.ets + ApiTransport.ets）：syncHostMeta 在每次读取 /api/info 时自动校验并自愈更新电脑公网隧道地址（原地替换不中断当前局域网连接），同时补齐 poke 切回公网后的链路状态徽标同步与蜂窝失联即刻降级',
    ],
  },
  {
    version: 'v3.3.0',
    date: '2026-12-02',
    channel: 'release',
    summary: 'v3.2 -> v3.3 跨中版本汇总：多 Agent 桥接与自定义 ACP、OpenClaw/DevEco Code 接入、E2EE 远程桌面、25 组合原生 Canvas 思考流光、消息地图与全链路可靠性加固',
    items: [
      '多 Agent 桥接平台与新引擎全面拓展：解除引擎数量限制，新增 OpenClaw、DevEco Code 与通用自定义 ACP 智能体（内置 Gemini CLI / Qwen Code / Goose / Kimi CLI 模板）；新增本机回环 Bridge 总线、远程高危工具审批及四大引擎配套插件一键管理；打通 Antigravity 官方 UI Sidecar + agentapi / ConversationService 实时双向同步与后台命令行实时进度显示，全面开放外部引擎待发队列与会话生命周期管理。',
      '新增零依赖 E2EE 远程桌面控制：电脑端默认关闭且不开放关机/强杀高危操作，首页顶栏与聊天页菜单直达；网关一次预编译缓存原生 .NET 4.x 双线程助手，支持多显示器切换、64 位像素哈希静帧零流量跳过、双向剪贴板与顶层窗口切前台；鸿蒙端支持默认锁定防误触、触控板/直触双模、双指缩放、真横屏全屏与 2 分钟空闲自动退出。',
      '聊天交互与旗舰视觉动效深度重塑：基于原生 Canvas + displaySync 30fps 重构 5 套清新淡彩 × 5 种液态动效 = 25 组合思考流光（附独立开关与 LTPO 省电锁帧）；新增原地液态玻璃长文编辑、聊天顶栏横扫切会话、消息地图搜索跳转与全量离线历史缓存管理；升级深浅模式 GPU 帧快照平滑溶解切换、全站移除顶部发雾遮罩、首帧零顶闪置底、键盘气泡无限次物理耦合及已完成任务卡右滑清除。',
      '严格终结态通知与动态上下文窗口：引入结构化终结态校验与确定性 turnKey 去重根治中间步骤误推，修复远程推送进入聊天后状态栏图标与桌面角标残留，网关推送目标实行双重去重、30 天僵尸清理与并行投递；实时读取模型动态上下文上限（原生支持 1M 上下文窗口）。',
      '发送零丢草稿、大图智能压缩与公网隧道抗抖动：仅在服务端受理后清空草稿与附件并将 Outbox 扩至 24 MB、附件通道扩至 36 MB；超 600 KB 非 GIF 原图自动智能压缩并按负载放宽读超时；过滤 Clash/Mihomo 等虚拟 TUN 网卡与 IPv6 ULA 死地址，客户端配对与 E2EE 通道遇到瞬时 502/503/504 或断流自动退避自愈重试。',
    ],
  },
  {
    version: 'v3.2.19',
    date: '2026-12-02',
    channel: 'dev',
    summary: '加固公网隧道配对抗抖动自动重试、过滤虚拟网卡 IPv6 ULA 死地址，并治理后台推送多目标重复发送',
    items: [
      '客户端配对通道抗抖动升级（Pairing）：公网 HTTPS 入口连接超时放宽至 8 秒、读取超时放宽至 10 秒，遇隧道重连窗口期的瞬时 502/503/504/530 或超时后自动退避 1.5 秒重试一次（覆盖扫码/6 位码配对、手动探测与远程申请审批全链路）',
      '电脑端网关网卡枚举过滤升级（lanAddresses）：主动剔除 Clash/Mihomo/WSL/VM 等虚拟 TUN 网卡名，以及 fc00::/7（如 fdfe:dcba:9876::1）ULA 私有 IPv6 与 fe80::/10 链路本地地址，防止死地址占用配对二维码备选槽位并拖慢首次连接',
      '电脑端后台推送目标去重与并行分发（NotifyMonitor / state）：按 deviceId 与 pushToken 双重去重并自动清理超 30 天僵尸注册记录，多目标改为并行投递并记录短设备标识，收到中继 401/403/410 或凭据/令牌失效响应时自动剔除陈旧目标',
    ],
  },
  {
    version: 'v3.2.18',
    date: '2026-12-01',
    channel: 'dev',
    summary: '新增首页顶栏直达的远程桌面控制（阶段一 E2EE 增强版）并同步展示 Antigravity 后台命令行实时运行状态',
    items: [
      '新增零依赖 E2EE 远程桌面控制（电脑端默认关闭，需在电脑端 DSH 设置 -> Agent Mobile 中显式开启「允许远程桌面」，不开放重启电脑与强杀进程）：首页会话列表顶栏新增直达圆钮，聊天页右上角「··· -> 远控工作台」同步开放全引擎入口',
      '电脑端网关采用一次预编译缓存的原生 .NET 4.x 双线程助手（独立抓帧线程与 STA 控制线程并发解耦），支持 Per-Monitor DPI v2 多显示器切换、64 位采样哈希静帧零流量跳过、交互期自适应爆发提速、双向剪贴板同步与顶层可见窗口一键切前台',
      '鸿蒙端远程桌面支持默认锁定防误触、触控板指针模式与直接触控模式双模切换、双指缩放与滚轮互斥、真横屏全屏与可折叠悬浮工具胶囊、锁屏/UAC 安全桌面提示、2 分钟空闲自动退出及 LTPO 零拉档安全更新',
      '修复 Antigravity 桌面端存在后台下载或长耗时命令行任务（桌面显示「N tasks running」）时手机端误显静止空闲的问题：全表扫描 SQLite 运行中步骤、取消误覆盖并实时回传后台命令行任务摘要与最新日志输出尾行',
    ],
  },
  {
    version: 'v3.2.17',
    date: '2026-12-01',
    channel: 'dev',
    summary: '修复反复点击输入框「+」错位、流光全面调清新并新增独立开关、根治旧会话误显「刚刚」',
    items: [
      '修复反复点击输入框「+」号时内部空间与文字错乱的问题：为流光画布改用零高度溢出容器彻底消除与 Stack 高度互相撑开的反馈环，移除附加菜单冲突的双重进出场转场并固定文本域 flexShrink(0)，展开附加菜单时不再污染静息态列表底距',
      '全面重调 5 套思考流光配色为清透清新色系（冰川晴空 / 薄荷青柠 / 晨曦蜜桃 / 晴岚薰衣草 / 淡樱微风）并柔和降低内层浓度，保持玻璃轻盈通透感',
      '在「设置 -> 外观与交互」新增「思考流光」独立开关，支持零重启随时开启或关闭输入框思考流光动效并持久化保存',
      '根治会话列表大量历史卡片误显「刚刚」的缺陷：修复网关扫描空闲 Antigravity 会话时 SQLite 只读访问刷新 -wal 文件 mtime 导致 updatedAt 被污染为当前时刻的问题，同时为会话列表接入每 30 秒轻量时钟同步自动推进相对时间标签',
    ],
  },
  {
    version: 'v3.2.16',
    date: '2026-12-01',
    channel: 'dev',
    summary: '基于原生 Canvas + displaySync 30fps 重构输入框 25 组合思考流光，彻底根治流光静止不动缺陷',
    items: [
      '彻底定位并根治输入框思考流光静止不动的双层根因：此前挂载于 .overlay(CustomBuilder) 内的 animateTo(iterations: -1) 会在聊天页高频刷新状态（如思考跳点与上下文更新）时被父节点属性重写中途打断并永久锁死在终态',
      'AiFlowGlow 升级为原生 Canvas + ArkGraphics2D displaySync（锁定 30fps / 最高 60Hz，LTPO 省电安全）帧同步渲染并移入输入框真实 Stack 底层，完整实现 5 套深浅双标定配色 × 5 种液态流体动效（双边游弋极光 / 同心水波涟漪 / 斜向焦散扫光 / 液态极光波浪 / 双轨环绕追光）+ 旋转棱彩流光描边，切后台自动停帧、回前台即时续播',
    ],
  },
  {
    version: 'v3.2.15',
    date: '2026-12-01',
    channel: 'dev',
    summary: '接入 DevEco Code 智能体、重写 25 组合思考流光、严格仅会话终结通知、顶栏横扫切会话、进页零顶闪落底与 LTPO 帧率锁死修复',
    items: [
      '新增 DevEco Code（华为原生研发智能体）完整后端接入，支持 deveco serve + ACP v1 双通道、多项目会话聚合、模型目录与上下文窗口统计',
      '彻底重写输入框 25 组合（5 套配色方案 × 5 种流体动效）思考流光引擎：全数值 GPU 变换替代不可插值百分比条件、双生命周期自启动、高对比渐变与柔光描边、帧率上限锁定 60Hz',
      '通知升级为严格终结态校验（结构化验证零运行中工具 + 最终非空助手回复 + 确定性 turnKey 去重），杜绝中间步骤误推与重复弹窗',
      '新增聊天顶栏标题胶囊左右轻扫快捷切换相邻会话（支持实时预览下一会话标题与阻尼刻度震感），原地替换页面不堆积返回栈',
      '移除重进会话恢复旧滚动位置逻辑，改为同步预水合本地缓存 + List(initialIndex) 首帧直达底部淡入，首次与再次进页均零顶闪直接置底',
      '修复思考中跳动三点触发 LTPO 屏幕飙升 72Hz/90Hz 的刷新率跃迁问题，并统一为发送中三点波浪与思考流光锁定最高 60Hz 期望帧率',
      '大幅增强消息发送稳定性与回包对账：带幂等键发送自动 4 次容错（失效局域网首轮即切公网 + E2EE 握手/断流自愈重试 + 35s 读超时）、网关增加在途请求同键合并去重（5 分钟窗口）与 Antigravity 桌面投递瞬时重试、发送异常前自动核对服务端是否已送达、并修复带图消息尾标导致「未发出 1」误报条滞留',
      '调整设置页标题飞入动效起点与延迟与会话页右上角按键对齐，同时在云端反馈服务接入新工单实时 MeoW 推送通知',
    ],
  },
  {
    version: 'v3.2.14',
    date: '2026-12-01',
    channel: 'dev',
    summary: '根治 Antigravity 已完成会话卡在「进行中」的网关状态自锁缺陷，并接入桌面端权威运行态校验',
    items: [
      '修复网关 Antigravity 会话列表把桌面运行态回写进 ACP 内存缓存导致 super.isRunning() 永久自锁为「进行中」、且偶发误标「已中断」的核心缺陷',
      '桌面端在线时直接通过官方 ConversationService/GetConversation 校验置顶与活跃会话的真实 runState（RUN_STATE_RUNNING / RUN_STATE_IDLE），彻底消除已完结会话残留「进行中」',
      '优化 Bridge Hook 对 PostInvocation 的租期处理与通知监控状态同步，避免任务结束后继续延长运行态或被历史状态覆写',
    ],
  },
  {
    version: 'v3.2.13',
    date: '2026-12-01',
    channel: 'dev',
    summary: '全量体验深度打磨：新增「消息地图」、25 种多色流光特效、按会话缓存管理与整段历史离线下载，根治气泡底栏跳变、点击蓝绿甜甜圈光效、无名会话残留与桌面角标不消问题',
    items: [
      '聊天流光与交互精修（AiFlowGlow.ets + ChatPage.ets + ChatComposerWidgets.ets）：重制 5 种精选多色方案 × 5 种液态动效 = 25 种纯 GPU 思考流光（根除纯色糊屏与残影）；彻底消除输入框与附带面板按压蓝绿甜甜圈点光源；修复导图后最下气泡与输入框之间多余 74vp 空白；长草稿重进自动定位末行；发送中按钮升级为三点轮回浮动波浪；顶部模型胶囊独立呈现不截断的推理强度微标',
      '消息阅读、消息地图与待发图片（MessageMapSheet.ets + ChatBubbleItem.ets + TrajectoryCard.ets + PendingBoard.ets）：右上角菜单新增「消息地图」（支持搜索、总数统计、当前位置蓝条标识、轻点跳转与长按管理）；记忆每条会话退出前的浏览位置；自己发送的超长消息默认折叠；思考过程展开后正文默认折叠按需点开；气泡耗时支持「X小时X分X秒」格式；待发送队列完整展示已附图片缩略图与张数',
      '会话列表、通知与离线缓存闭环（antigravity-backend.ts + notify-monitor.ts + Unread.ets + Notifier.ets + StoragePage.ets）：彻底剔除非用户创建的无名 CLI 测试会话；前后端双重稳态防抖根治任务运行中气泡底栏反复跳变、单任务触发多条步级通知及「进行中/已完成」状态滞后；未读圆点改为红点并重做左滑卡片双按钮；修剪废弃主机作用域并在前后台严格串行校准系统桌面角标归零；大幅扩容本地消息缓存（300 会话 / 3000 条），支持存储空间逐条查看删除与单会话全量历史下载',
      '设置与触感细节升级（ConnectPanel.ets + PresetsPage.ets + SettingsPage.ets + Haptics.ets）：精简「连接与设备」重复配对入口；美化「预设与权限」并将选中与提示由绿改蓝；切换至设置页时标题改为由右侧滑入；细化发送、展开、地图跳转、左滑与切栏等多种线性马达触感反馈'
    ]
  },
  {
    version: 'v3.2.12',
    date: '2026-12-01',
    channel: 'dev',
    summary: '根治消息发送失败丢失待发文字与附件的问题（FB-261130-1297），新增大图自动智能压缩、上传超时按体积动态放宽，并消除反代复用连接触发随机 HTTP 502',
    items: [
      '彻底保护待发送草稿不丢失（ChatPage.ets + Outbox.ets）：仅在服务端明确受理成功后再清空输入框草稿与附件，发送失败或超时时完整保留原文字、待发图片/文件与幂等键，并同步持久化至本地草稿箱，支持一键直接重试；同时将 Outbox 本地暂存上限由 6 MB 提升至 24 MB 并修复超限时静默丢弃最新消息的缺陷',
      '大幅提升移动网络公网发图成功率（Images.ets + SessionApi.ets + ApiTransport.ets）：对大于 600 KB 的非 GIF 相册/相机原图自动按长边 2048px 与 JPEG 质量智能压缩（将 4~10 MB 原图压至 300~800 KB，上传提速 10 倍以上），并将附件上传与大负载 E2EE 请求读超时按体积动态放宽至 45~180 秒',
      '根治反代隧道随机 HTTP 502（gateway/src/index.ts + E2ee.ets + ApiUtil.ets）：电脑端网关将 HTTP keepAliveTimeout 放宽至 65 秒并取消总请求超时（匹配 Caddy / Nginx / Cloudflare 反代连接池），客户端 E2EE 遇到瞬时 502/503/504 时对幂等请求自动重握手重试一次'
    ]
  },
  {
    version: 'v3.2.11',
    date: '2026-11-30',
    channel: 'dev',
    summary: '升级跨引擎上下文窗口为实时动态识别（修复 Gemini 4 Neon 显示 512K 问题，同步 1M 及最新模型容量），并移除设置/控制台加载动效底层圆盘底色',
    items: [
      '升级上下文窗口解析器（context-usage.ts + Antigravity/OpenCode/OpenClaw 驱动）：优先直读 Antigravity SQLite gen_metadata 权威上下文窗口上限（如 Gemini 4 Neon 1M = 1,048,576）、各引擎动态模型目录（limit.context / contextWindow）及后台按天静默更新的公开模型能力缓存（~/.dsh/model-context-cache.json），并更新 2026 主流模型兜底表，确保上下文上限自动跟随最新模型规格',
      '优化全站设置、预设与控制台的统一页面加载态（PageLoadingState）：移除旋转加载球下方的圆盘底色与边框，保持纯粹通透的品牌蓝原生加载动效'
    ]
  },
  {
    version: 'v3.2.10',
    date: '2026-11-30',
    channel: 'dev',
    summary: '内置接入 OpenClaw 引擎、重写原地液态玻璃展开编辑输入框、统一设置与控制台加载动效及原生图标，并将思考过程折叠切换为平滑贝塞尔曲线',
    items: [
      '新增 OpenClaw 内置引擎驱动（openclaw acp 实时流式主通道 + ~/.openclaw 本地会话与 .jsonl 转录直读 + openclaw gateway call 兜底管理）：在「Agent 引擎与控制台」中一键启停，同步跨渠道会话与上下文/Token 统计',
      '重写聊天页输入框展开编辑体验：由生硬全屏遮罩升级为原地平滑展开的液态玻璃长文编辑卡（TextArea 不卸载、不丢键盘焦点与光标，展开态自动回车换行、支持字数行数统计/清空/下拉跟手收起，并完整保留附件、+ 菜单、排队/插队发送与 AI 流光），待发送队列编辑同步升级为悬浮玻璃卡',
      '全站统一设置、预设与控制台的加载动画与原生图标体系：新增统一 PageLoadingState 与 InlineLoadingPill，将预设与权限、插件管理、自动化任务、电脑完整控制台、存储空间、智能体引擎与反馈工单的加载指示器、空态徽章、顶栏刷新钮及设置一级入口图标全部对齐至 HarmonyOS 原生 SymbolGlyph 视觉语言',
      '将聊天页「思考过程 / 正在思考」折叠卡片的展开与收回高度动画切换为全站主力三次贝塞尔曲线 Motion.std（cubicBezierCurve(0.2, 0.72, 0.32, 1)，220ms），收回利落顺滑不再回弹'
    ]
  },
  {
    version: 'v3.2.9',
    date: '2026-11-30',
    channel: 'dev',
    summary: '全站完全移除顶部渐变遮罩，让滚动卡片与聊天气泡在顶栏与状态栏下方保持通透无遮挡',
    items: [
      '彻底移除 Chrome.ets TopFade、ChatTopBackdrop 以及会话列表、聊天页、设置页、反馈页、存储空间、配对页、预设页和扩展工具页的全部顶部渐变遮罩层，消除顶部发雾并减少冗余渲染节点'
    ]
  },
  {
    version: 'v3.2.8',
    date: '2026-11-30',
    channel: 'dev',
    summary: '全站沉浸态顶部渐变遮罩统一对齐聊天页高度，并修复手动进入对应聊天页后华为 Push 推送状态栏图标未自动移除的问题',
    items: [
      '重构 TopFade 顶部同色渐隐组件为全站响应式统一高度：沉浸光感态下会话列表、设置及全部子页与聊天页统一对齐为 topInset + 18vp，彻底消除列表与设置页顶部过长遮罩发雾并实时响应沉浸开关切换；经典实色态统一使用 topInset + 68vp',
      '修复收到华为 Push Kit 推送后手动打开应用进入对应聊天页（非点击通知横幅直达）时顶部状态栏通知图标残留的问题：撤回会话通知时自动扫描存量活跃通知并按真实 (id, label) 双参重载精准撤回，同时结合 HarmonyOS API 24+ getNotificationParameters 匹配 sessionId 与会话标题兜底',
      '修复后台 Push 推送到达后手动进入聊天页时因本地未读集合尚未入账导致桌面角标未清零的问题，全部已读且无其他会话残留时自动清扫状态栏并同步角标归零',
      '优化配对连接失败时的通道诊断提示：多通道均不可达时明确透出公网隧道离线（如 HTTP 530）或网络错误原因，并修正失败卡片仍残留「正在尝试第 N/N 条通道」文案的问题'
    ]
  },
  {
    version: 'v3.2.7',
    date: '2026-11-30',
    channel: 'dev',
    summary: '根治系统深浅色切换后底栏/顶栏材质反色错位并升级为快照平滑溶解切换，修复任务步骤/排队抽屉展开收起气泡跳变、精简排队抽屉文案、补齐置顶平滑飞升动画并修复 Antigravity 完成态误标已中断',
    items: [
      '修复跟随系统深浅色切换时 Theme.applyTheme 被旧 ctx.config.colorMode 覆写导致正文底板与 HdsTabs 悬浮岛/顶栏胶囊反色错位（黑底白玻璃或白底黑玻璃）的根因，并在回前台时自动校准系统色彩模式',
      '升级深浅主题切换为 GPU 帧快照平滑溶解过渡：等待原生 Ace 色彩配置落定后再在幕布后无感重建并 260ms 柔和淡出，切换时保留当前所在 Tab 与设置子页栈、不再踢回设置根目录或重播卡片绽放，同时修复切换后首页搜索圆钮叠压错位问题',
      '修复聊天页展开/收起任务步骤卡与排队待发抽屉时上方消息气泡跳变问题：列表底部占位改为按折叠静息高度确定性计算，移除抽屉尺寸变化触发的突变滚动',
      '精简排队待发抽屉与输入框交互：抽屉移除冗余文字与长提示改用纯图标操作与纯箭头折叠，输入框运行中的「排队」「插队」按钮同步升级为对称图标圆钮',
      '会话列表置顶/取消置顶升级为 LazyForEach 增量差异更新 + unifiedElastic 物理弹簧一镜到底飞升动画，邻卡平滑避让不再硬跳；移除顶部冗余「N 条新回复未读」横条，保留卡片蓝点与右上角视图菜单全部已读入口',
      '修复会话列表卡片最近消息摘要停留在旧缓存的问题：网关按文件时间戳校验并增量刷新所有置顶及活跃 Antigravity 会话转录（同步打通 /api/sessions/previews），客户端收到更新摘要后实时覆写缓存',
      '修复 Antigravity 及外部引擎回合正常结束后因网关返回 lastTurn 为 null 被客户端误判为「已中断」的问题，网关与客户端同步精确区分正常完成与主动中断'
    ]
  },
  {
    version: 'v3.2.6',
    date: '2026-11-30',
    channel: 'dev',
    summary: '修复 Antigravity 桌面端侧栏常驻显示 1 task running 的问题，升级 mobile-relay 为标准 UI Plugin Sidecar',
    items: [
      '将 Antigravity 配套桥接 Sidecar（mobile-relay）升级为声明 has_web_ui 并接入官方 sidecar_sdk 的标准插件 Sidecar，不再被桌面端误计为持续运行中的后台任务（消除 1 task running 提示）',
      '同步在 Sidecar 辅助视图中提供极简连接状态页，保持每 15 秒本机回环心跳与桌面/手机实时双向同步'
    ]
  },
  {
    version: 'v3.2.5',
    date: '2026-11-30',
    channel: 'dev',
    summary: 'Antigravity 桌面与手机端实时双向同步（官方 Plugin Sidecar + agentapi 直通）及根治桌面端 CLI Project 幽灵项目重建',
    items: [
      '为 Antigravity 增强桥接插件新增官方常驻 Sidecar（mobile-relay）与 PostInvocation 钩子，随桌面端自动上报实时 Language Server 连接句柄，并在桌面离线时自动降级至本地 ACP',
      '手机端在已有 Antigravity 桌面会话发消息（含文字与图片）时直通官方 agentapi send-message 注入桌面 Language Server，新建会话直通 ConversationService/CreateConversation 并自动归入对应项目，彻底消除双进程脑裂，桌面窗口与手机实时同步显示且退出重进零丢失',
      '支持手机端一键中止桌面端正在运行的 Antigravity 回合（经官方 PreInvocation / PostInvocation / PreToolUse 钩子优雅截停），转录读取器自动将手机投递消息还原为干净的用户气泡',
      '网关 Antigravity 拉取模型目录改由磁盘缓存 + ACP 轻量 session/resume 提供，不再反复调用 agy models，彻底根治桌面端侧栏反复冒出 CLI Project 的问题'
    ]
  },
  {
    version: 'v3.2.4',
    date: '2026-11-29',
    channel: 'dev',
    summary: 'Antigravity 排队/模型与推理强度切换/消息持久化与大图 413 全面修复、流式底部防跳变、已完成任务右滑清除、待发图片草稿留存及冷启动彻底消闪',
    items: [
      '网关为 Antigravity 及全部外部引擎补齐完整待发送队列（支持运行中排队、插队、重排、编辑、撤回与回合结束自动续发），解除手机端外部引擎排队限制',
      '将外部引擎消息/图片/文件投递体积上限与 E2EE 信道同步提升至 36MB，彻底修复带图带文发送触发 HTTP 413 body too large 的问题',
      'Antigravity 优先读取未截断全量转录消除正文中的 <truncated> 片段，并增强 Markdown 解析对 GFM 自动链接、<br> 换行与 HTML 实体的渲染支持',
      '重构聊天流底部活跃气泡为独立驻留项、补齐 Antigravity 运行态防抖与 Hook 单源合并，彻底消除运行期间底部气泡跳变及上方气泡闪现',
      '修复 Antigravity 手机端发送与回复在退出重进后因磁盘延迟丢失的问题，并将模型列表收敛为基础模型 + 推理强度分段切换且不再被历史磁盘模型覆盖',
      '调整已完成任务步骤卡默认保留并新增跟手右滑清除手势（支持持久化记忆至新任务出现），并按会话持久化未发送的待发图片与文件草稿',
      '在 EntryAbility 加载首帧前等待全屏与安全区落定、实现主题与系统栏幂等去重、首屏顶栏与缓存列表单帧协同呈现，彻底消除冷启动细微闪烁'
    ]
  },
  {
    version: 'v3.2.3',
    date: '2026-11-29',
    channel: 'dev',
    summary: '冷启动底色与首帧零跳变稳态化、键盘与气泡无限次物理耦合、任务步骤完结自动退场及底部堆栈依次弹簧跟随',
    items: [
      '补齐深色启动背景资源并在页面挂载前同步应用主题底色、顶栏加密徽标与智能体筛选栏缓存，消除冷启动细微闪烁与首帧下跳',
      '重构聊天页软键盘与气泡物理耦合机制，改用零重排 Rosen GPU 位移配合滚动帧边界承接，连续任意次开合键盘均保持 1:1 紧密跟随',
      '优化 DSH 与外部引擎任务步骤实时同步及回合收尾归档，全部完成后短暂展示绿色完成提示随即平滑收回，不再滞留遮挡输入区',
      '为底部输入框、计划横幅、任务步骤卡、待发送抽屉与沉底悬浮按钮接入方向感知的依次排排队弹簧跟随及抽屉行级联入列动效'
    ]
  },
  {
    version: 'v3.2.2',
    date: '2026-11-29',
    channel: 'dev',
    summary: '多 Agent 桥接平台二期：OpenCode 守护服务、Claude 与 Codex 桥接 Hook 及全引擎会话管理',
    items: [
      '配套增强插件全覆盖：新增 OpenCode（v1/v2 双兼容插件）、Claude Code（settings.json 无损 Hook）与 Codex（hooks.json 增强桥接）一键安装、更新、卸载与远程工具审批开关。',
      'OpenCode 守护服务接入：自动拉起并复用本机 opencode serve 无头守护进程，开放真实模型列表及会话重命名、置顶、归档、分支与删除。',
      'Codex 守护连接池与原生全能力：接入 WebSocket capability-token 守护连接池热复用与断线自愈，打通会话重命名、置顶、归档、分支、上下文压缩与删除。',
      'Claude Code 深度桥接：实时同步桌面终端运行状态与工具调用，并支持手机端重命名、置顶、归档、删除会话与远程工具审批。'
    ]
  },
  {
    version: 'v3.2.1',
    date: '2026-11-29',
    channel: 'dev',
    summary: '多 Agent 桥接平台一期：动态引擎注册表、自定义 ACP 智能体、本地 Bridge 总线与 Antigravity 增强插件',
    items: [
      '动态多引擎注册中心与通用自定义 ACP 引擎：解除固定 4 引擎限制，支持零代码填写任意支持 ACP v1 的 CLI 命令接入，并内置 Gemini CLI、Qwen Code、Goose、Kimi CLI 一键预设模板。',
      '本地回环 Bridge 回调总线：新增严格绑定 127.0.0.1 与独立密钥鉴权的 /api/bridge/event 与 /api/bridge/approve 通道，支持毫秒级生命周期事件推送与非只读工具手机远程拦截审批（离线或超时自动放行，零阻塞桌面端）。',
      'Antigravity 配套增强插件（agent-mobile-bridge）与会话全生命周期管理：支持桌面与手机端一键安装、更新、卸载及远程审批开关；打通官方 ConversationService 与本地 .pbtxt 注释双通道，手机端支持对 Antigravity 会话重命名、置顶、归档/恢复与删除。',
      '桌面 DSH 设置面板与鸿蒙客户端同步升级：新增多智能体引擎与增强插件卡片、自定义 ACP 智能体半模态配置面板，以及按后端能力动态展开的会话卡片菜单。'
    ]
  },
  {
    version: 'v3.2.0',
    date: '2026-11-29',
    channel: 'release',
    summary: 'v3.1 -> v3.2 跨中版本汇总：多引擎任务步骤与上下文明细、极简两步配对、华为推送打通与全链路加固',
    items: [
      '全引擎任务步骤与实时上下文窗口：5 大引擎（DSH / Antigravity / Codex / Claude Code / OpenCode）统一接入可折叠任务步骤清单与实时上下文构成明细（多色分段占比条、双列分类表与真实累计 Token）。',
      'Antigravity 深度同步与多外部引擎加固：实时同步桌面端消息、思考/工具状态、真实时间戳与未归档会话列表；完成多引擎端到端压测，修复流式越界闪退、并发发送冲突、状态僵死与缓存提速。',
      '极简两步配对与华为 Push Kit 打通：未配对首屏聚焦「电脑端准备 -> 扫码或粘贴连接令牌」两步流程；统一主/子仓包名为 com.agent.mobile，打通华为系统后台推送通道与错误码诊断。',
      '设置与交互全面精修：纯蓝无底色欠阻尼弹簧 180 度旋正图标体系、独立二级「连接地址与外网」与「更新说明」页面（正式版仅展示跨中版本汇总）、修复引擎开关刷新/预设权限读取/深浅模式同步，并支持交流群自动复制并跳转 QQ。',
      '桌面端设置与网关同步升级至 3.2.0：重构极简分层桌面面板、支持提问一键电脑端接管、过滤虚拟网卡地址并补齐全局默认预设与权限接口。'
    ]
  },
  {
    version: 'v3.1.20',
    date: '2026-11-29',
    channel: 'dev',
    summary: '修复引擎开关刷新、预设权限读取、深浅模式同步与 QQ 群跳转',
    items: [
      '电脑端智能体引擎列表拆分为独立响应子组件并加入乐观更新，点击切换引擎后开关与已开启状态立即生效。',
      '修复「智能体预设与权限」全局入口与空闲会话读不出当前选项的问题，支持直接读取并保存电脑端全局默认预设与权限策略。',
      '移除「插件管理」与「自动化任务」顶部的横向切换栏，保持各自页面独立简洁。',
      '外观页「主题」更名为「深浅模式」并展示当前生效状态，修复切换深/浅色与切回跟随系统时的状态同步与重入异常。',
      '反馈页点击「交流群 1131519744」在自动复制群号的同时通过 HarmonyOS openLink 尝试直达 QQ 群资料卡片，未安装 QQ 时自动提示已复制。'
    ]
  },
  {
    version: 'v3.1.19',
    date: '2026-11-29',
    channel: 'dev',
    summary: '「关于与协议」新增历史版本更新说明页面',
    items: [
      '在「设置 -> 关于与协议」新增「更新说明」入口与二级浏览页，支持按版本展开/收起与一键全部展开。',
      '自动按版本类型区分展示：正式版仅展示跨中版本汇总说明，开发版完整展示每一个独立小版本并支持切换预览正式版视图。'
    ]
  },
  {
    version: 'v3.1.18',
    date: '2026-11-29',
    channel: 'dev',
    summary: '全引擎实时上下文窗口构成明细与累计 Token 统计',
    items: [
      '网关新增统一上下文窗口与构成明细计算引擎，覆盖 Antigravity、DSH、Claude Code 与 Codex，实时输出已用/窗口容量、分类占比与累计 Token。',
      '所有智能体会话底部输入框均开放上下文圆环进度胶囊，高占用自动琥珀/红色预警。',
      '「上下文与统计」面板升级为多色分段上下文窗口占比条与双列分类明细表，并展示真实累计 Token 与缓存命中率。'
    ]
  },
  {
    version: 'v3.1.17',
    date: '2026-11-29',
    channel: 'dev',
    summary: '5 大 Agent 引擎统一任务/步骤清单实时同步',
    items: [
      '网关统一解析 DSH、Antigravity、Codex、Claude Code 与 OpenCode 的任务步骤清单并经 REST 与 SSE 实时推送。',
      '聊天页输入框上方新增可折叠任务步骤卡片，默认单行展示当前进行中步骤与完成进度，点击平滑展开完整有序清单。'
    ]
  },
  {
    version: 'v3.1.16',
    date: '2026-11-29',
    channel: 'dev',
    summary: '多外部智能体全链路压测与 10 项核心缺陷修复',
    items: [
      '修复聊天消息列表快速刷新时的边界闪退隐患，外部引擎运行中发送消息不再丢失草稿。',
      '修复 Antigravity 新建空会话消失、中断后运行状态僵死、未绑定会话切换模型失败与工具回合重复助手气泡。',
      '修复 Codex 时间戳覆盖与公网流式增量缺失、Claude Code 工具结果状态刷新，并打通外部会话工作区文件、Git 差异与远程终端。'
    ]
  },
  {
    version: 'v3.1.15',
    date: '2026-11-29',
    channel: 'dev',
    summary: '隐藏未分项目 Antigravity 会话主目录名并补齐最新摘要',
    items: [
      '对未分配项目的 Antigravity 会话隐藏系统主目录名，修复 Windows 文件 URI 路径解码与时间戳覆盖问题。',
      '为前排活跃 Antigravity 会话实时预读最新转录摘要，会话卡片不再停留在首句。'
    ]
  },
  {
    version: 'v3.1.14',
    date: '2026-11-29',
    channel: 'dev',
    summary: 'Antigravity 会话列表对齐桌面活跃记录与真实活跃时间',
    items: [
      '联合读取桌面端归档标记与会话摘要索引，准确过滤已归档旧会话、子智能体与空占位会话。',
      '还原每条 Antigravity 会话的真实最后活跃时间，解决旧会话误显示为十余分钟前的问题。'
    ]
  },
  {
    version: 'v3.1.13',
    date: '2026-11-29',
    channel: 'dev',
    summary: 'Antigravity 实时消息/思考状态同步与桌面设置页极简重构',
    items: [
      '增量读取桌面转录与只读会话库，实时同步最新消息、正在思考与正在执行的工具状态，公网加密轮询补齐尾部防漏。',
      '电脑端 Agent Mobile 与用户反馈设置页重构为极简分层布局，新增反馈状态筛选。'
    ]
  },
  {
    version: 'v3.1.12',
    date: '2026-11-28',
    channel: 'dev',
    summary: '连接页精简、Push Kit 诊断加固与 Antigravity 桌面目录对齐',
    items: [
      '移除「连接与设备」顶部冗余状态卡，首屏直达电脑列表；通知页支持自动重试获取推送 Token、完整错误码说明与一键复制诊断。',
      'Antigravity 自动对齐桌面数据目录并支持外部会话向上分页加载。'
    ]
  },
  {
    version: 'v3.1.11',
    date: '2026-11-28',
    channel: 'dev',
    summary: 'CardIcon 切换欠阻尼弹簧旋正回弹并保持应用图标端正',
    items: [
      '设置页矢量图标旋正动效切换为欠阻尼弹簧曲线（带轻微回弹过冲），并保持顶部与配对页应用图标端正不旋转。'
    ]
  },
  {
    version: 'v3.1.10',
    date: '2026-11-28',
    channel: 'dev',
    summary: '精简连接页一次性令牌卡片并优化 180 度图标旋正可见弧度',
    items: [
      '移除「连接与设备」页冗余的一次性配对令牌区与远程审批轮询，微调图标旋正延迟以呈现完整流畅弧度。'
    ]
  },
  {
    version: 'v3.1.9',
    date: '2026-11-28',
    channel: 'dev',
    summary: '全站设置图标统一为纯蓝无底色风格与原位旋正编排',
    items: [
      '将设置页图标统一升级为纯品牌蓝无底色矢量槽位，对齐全站左基线与 180 度原位绽放旋正动效。'
    ]
  },
  {
    version: 'v3.1.8',
    date: '2026-11-28',
    channel: 'dev',
    summary: '手动连接表单独立为二级子页「连接地址与外网」',
    items: [
      '将地址与令牌编辑表单收口至二级子页「连接地址与外网」，新增设置页矢量图标飞入动效。'
    ]
  },
  {
    version: 'v3.1.7',
    date: '2026-11-28',
    channel: 'dev',
    summary: '新手两步极简配对与统一「扫一扫 + 连接令牌」通道',
    items: [
      '重构未配对引导为清晰两步流程，手机端与电脑端统一为「扫一扫二维码 + 复制连接令牌」双通道，白话化排障提示。'
    ]
  },
  {
    version: 'v3.1.6',
    date: '2026-11-28',
    channel: 'dev',
    summary: '加固多地址回退与过滤虚拟网卡地址',
    items: [
      '配对与探活遇到 HTTP 530 或非 JSON 响应时继续尝试后续可用地址，过滤 198.18 虚拟网卡与链路本地地址。'
    ]
  },
  {
    version: 'v3.1.5',
    date: '2026-11-28',
    channel: 'dev',
    summary: '调整首次配对引导顺序并新增一次性连接令牌',
    items: [
      '未配对首屏默认从「电脑端准备」起步，支持 5 分钟一次性连接令牌跨局域网与外网通用配对。'
    ]
  },
  {
    version: 'v3.1.4',
    date: '2026-11-28',
    channel: 'dev',
    summary: '正式启用华为 AGC Push Kit 后台系统推送通道',
    items: [
      '统一应用包名为 com.agent.mobile，配置 AGC client_id、调试 Profile 签名与云端推送中继。'
    ]
  },
  {
    version: 'v3.1.3',
    date: '2026-11-28',
    channel: 'dev',
    summary: '修复聊天输入法偏移、双网探测与反馈自动附带日志',
    items: [
      '修复聊天输入法弹起时的漂移与遮挡，优化双网局域网探测判断，提交反馈支持一键附带脱敏诊断日志。'
    ]
  },
  {
    version: 'v3.1.2',
    date: '2026-11-28',
    channel: 'dev',
    summary: '按距离绽放动效、统一弹性曲线与悬浮阅读卡性能优化',
    items: [
      '设置卡片改为按距顶真实位置计算错峰绽放，消除页面切换闪烁并移除悬浮阅读卡实时全屏模糊提升帧率。'
    ]
  },
  {
    version: 'v3.1.1',
    date: '2026-11-27',
    channel: 'dev',
    summary: '冷启动平滑衔接、多题作答切题修复与电脑端一键接管',
    items: [
      '首帧同步读取配置与主题消除启动闪烁；修复多题提问切题刷新并在电脑端新增一键接管提问弹窗。',
      '统一顶栏入场动效并降低配对页点击校验响应延迟。'
    ]
  },
  {
    version: 'v3.1.0',
    date: '2026-11-27',
    channel: 'release',
    summary: 'v3.0 -> v3.1 跨中版本汇总：双模式交互动效、精准通知推送、在线反馈与视觉定稿',
    items: [
      '双模式交互动效引擎（灵动 / 经典）：全设置页重构为独立单条圆角卡片与欠阻尼弹簧绽放，支持右向左横扫顶栏、锚点下拉选择器与液态玻璃 Toast。',
      '聊天交互与列表体验升级：修复键盘双重避让并加入气泡惯性推拉、输入框 5 变体液态水波纹与高通透玻璃、会话列表首屏摘要本地缓存无跳变揭示。',
      '精准通知与华为 Push Kit 推送基础：回合去重提醒、隐私门控延后初始化、Asset Store Kit 防刷凭据绑定与桌面网关 3.1.0 同步升级。',
      '恢复应用内在线反馈工单（支持截图/录屏/脱敏日志）、新增默认曜黑分层图标、统一配对与反馈原生路由栈并修复电脑完整网页控制台 ArkWeb 兼容。'
    ]
  },
  {
    version: 'v3.0.16',
    date: '2026-11-27',
    channel: 'dev',
    summary: '修复键盘双重避让、气泡惯性推拉与 5 变体输入水波纹',
    items: [
      '以引用计数令牌管理键盘避让模式，新增输入框带动气泡惯性推拉、5 套同色系液态水波纹与高通透输入框玻璃。'
    ]
  },
  {
    version: 'v3.0.15',
    date: '2026-11-27',
    channel: 'dev',
    summary: '校准旗舰欠阻尼弹簧曲线、中心绽放与顶栏横扫',
    items: [
      '统一全站欠阻尼弹簧参数，卡片改用纯中心轴缩放生长并校准顶栏控件右向左横扫时序。'
    ]
  },
  {
    version: 'v3.0.14',
    date: '2026-11-27',
    channel: 'dev',
    summary: '二级页顶栏联动横扫与会话首屏摘要无跳变揭示',
    items: [
      '新增本地首屏摘要持久缓存与预取合流，消除公网冷启动时会话卡片两行跳三行的高度抖动。'
    ]
  },
  {
    version: 'v3.0.13',
    date: '2026-11-27',
    channel: 'dev',
    summary: '统一弹性顶栏、瀑布错峰节奏与单次列表揭示',
    items: [
      '优化顶栏滑入节奏与会话列表单次完整揭示，减少首屏二次重排闪动。'
    ]
  },
  {
    version: 'v3.0.12',
    date: '2026-11-27',
    channel: 'dev',
    summary: '像素级卡片绽放、顶栏控件弹出与配对/反馈路由统一',
    items: [
      '配对页与反馈页改用原生 Navigation + HdsNavDestination 推拉路由栈，消除多步切换元素重合。'
    ]
  },
  {
    version: 'v3.0.11',
    date: '2026-11-27',
    channel: 'dev',
    summary: '设置页独立单条圆角卡片重构与瀑布绽放调优',
    items: [
      '全设置根页与二级面板重构为独立单条圆角卡片（取消组内分隔线），优化错峰入场与页面切换防重叠。'
    ]
  },
  {
    version: 'v3.0.10',
    date: '2026-11-27',
    channel: 'dev',
    summary: '推送隐私门控与中继凭据防刷鉴权加固',
    items: [
      '将 Push Kit 初始化严格延后至同意隐私政策之后，引入单机随机防刷凭据与 Asset Store Kit 安全存储。'
    ]
  },
  {
    version: 'v3.0.9',
    date: '2026-11-27',
    channel: 'dev',
    summary: '回合去重精准通知与 Push Kit 中继接入',
    items: [
      '桌面网关新增回合完成去重监测，消除重命名误报与回前台延迟倒灌横幅，接入系统推送通道框架。'
    ]
  },
  {
    version: 'v3.0.8',
    date: '2026-11-27',
    channel: 'dev',
    summary: '锚点下拉选择器、多档触感与聊天菜单控制台入口',
    items: [
      '设置项切换为锚点下拉卡（PopupPicker），扩展 9 种语义化触感反馈，开放聊天菜单全部 4 项预设与控制台入口。'
    ]
  },
  {
    version: 'v3.0.7',
    date: '2026-11-26',
    channel: 'dev',
    summary: '旗舰空间设置动效与液态玻璃 Toast',
    items: [
      '引入设置页景深虚化阅读卡、二级页面视差推拉与顶层液态玻璃弹簧提示条。'
    ]
  },
  {
    version: 'v3.0.6',
    date: '2026-11-26',
    channel: 'dev',
    summary: '补齐 AI 流光、共享元素一镜到底与矢量图标形变',
    items: [
      '新增 AI 思考双边流光、图片与搜索栏共享元素转场以及 SymbolGlyph 矢量图标形变动效。'
    ]
  },
  {
    version: 'v3.0.5',
    date: '2026-11-26',
    channel: 'dev',
    summary: '新增「灵动 / 经典」双模式交互动效引擎',
    items: [
      '在「外观与交互」开放双档交互动效实时切换，接入物理弹簧曲线、首屏错峰瀑布流与数字翻滚。'
    ]
  },
  {
    version: 'v3.0.4',
    date: '2026-11-26',
    channel: 'dev',
    summary: '补充电脑端 DSH 宿主运行提示气泡',
    items: [
      '在智能体引擎页与新建会话工作区面板补充提示气泡，说明电脑端宿主网关保持运行的必要性。'
    ]
  },
  {
    version: 'v3.0.3',
    date: '2026-11-26',
    channel: 'dev',
    summary: '恢复应用内在线反馈工单与电脑端反馈管理页',
    items: [
      '接入 Cloudflare Worker + D1 + R2 在线反馈工单（含截图/录屏/日志附件）、交流群入口与桌面端管理面板。'
    ]
  },
  {
    version: 'v3.0.2',
    date: '2026-11-26',
    channel: 'dev',
    summary: '合规文档阅读卡迁移与半屏玻璃材质统一',
    items: [
      '统一隐私政策、用户协议与开源许可半屏材质，修复沉浸光感下的透明透字问题。'
    ]
  },
  {
    version: 'v3.0.1',
    date: '2026-11-26',
    channel: 'dev',
    summary: '默认曜黑分层图标与网页控制台 ArkWeb 兼容修复',
    items: [
      '默认启用曜黑分层应用图标，修复电脑完整网页控制台在 ArkWeb 下的白屏与侧栏抽屉布局异常。'
    ]
  },
  {
    version: 'v3.0.0',
    date: '2026-11-26',
    channel: 'release',
    summary: 'v2.0 -> v3.0 跨大版本汇总：多 Agent 后端接入、端到端加密与沉浸光感双皮肤',
    items: [
      '桌面网关与客户端全面支持 DSH、Codex、Claude Code、OpenCode 与 Antigravity 多智能体引擎统一发现、对话与模型切换。',
      '新增 Noise_IK（X25519 + ChaCha20-Poly1305 + SHA-256）端到端加密协议，保障局域网与公网通信安全。',
      '确立 HarmonyOS 6 沉浸光感液态玻璃与经典实色双皮肤视觉体系，全面加固局域网择优连接与 ACP 稳定性。'
    ]
  },
  {
    version: 'v2.0.0',
    date: '2026-11-24',
    channel: 'release',
    summary: 'v1.1 -> v2.0 跨大版本汇总：架构组件化拆分、深浅令牌加固与离线待发箱',
    items: [
      '完成聊天页、会话列表与设置页模块化组件拆分，建立深浅色完全对称的设计令牌体系。',
      '新增离线草稿持久化、断网待发箱自动重发救援以及电脑端独立设置面板模块。'
    ]
  },
  {
    version: 'v1.1.0',
    date: '2026-11-22',
    channel: 'release',
    summary: '首个 HarmonyOS 远程协同控制台正式版本系列',
    items: [
      '支持扫码配对与局域网/外网多地址自动回退连接、实时流式对话、Markdown 渲染与文本选择复制。',
      '支持图片/文件收发、工作区文件浏览、Git 差异查看、远程交互终端与上下文 Token 占用统计。'
    ]
  }
];
