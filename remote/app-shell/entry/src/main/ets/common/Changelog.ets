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
