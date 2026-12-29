# Agent Mobile 开发架构、视觉动效规范与工程避坑指南

本文档面向所有参与或接手 **Agent Mobile** 项目的开发者与 AI 编码智能体。阅读本文档即可完整掌握项目的核心目标、全栈架构、视觉与物理动效语言、编码铁律、历史高频深坑以及构建发版规程。

> 版本进度与近期变更流水请参阅根目录 [HANDOFF.md](../HANDOFF.md)；本文档聚焦长期稳定的工程设计与避坑准则。
>
> **常驻维护铁律（所有 Agent 必守）**：每完成一项功能迭代、问题修复或架构重构任务后，**必须**同步更新本文档（补充新增模块职责、产品/交互约定变更与新踩到的工程深坑）以及根目录 `HANDOFF.md`；如涉及项目级铁律变化，同步更新 `AGENTS.md` 与 `CLAUDE.md`，确保后续接手的任何 Agent 都能完整继承上下文、不重复踩坑。

---

## 1. 项目定位与产品哲学

### 1.1 我们解决什么问题
**Agent Mobile（应用展示名：Agent远程控制台，包名：`com.agent.mobile`）** 是一套原生 HarmonyOS 6 移动端远程控制中心与桌面端多智能体统一网关系统。它让开发者离开电脑桌后，依然可以在手机上以 120fps 原生体验随时查看、操控、审批并接力电脑上正在运行的各类 AI 编程智能体：

- **原生宿主引擎**：DeepSeek Harness（DSH，含长期目标 Goal、计划模式 Plan、AgentTeams 多智能体协作、排队/插队发件箱、预设与权限档位）。
- **七大内置外部引擎**：Antigravity、Codex、Claude Code、OpenCode、OpenClaw、DevEco Code、ZCode（支持桌面端与手机端历史会话双向同步、流式思考与工具轨迹、任务步骤清单、上下文窗口分类统计、全生命周期会话管理及配套 Hook 远程高危审批）。
- **任意自定义 ACP 引擎**：支持通过标准 Agent Client Protocol（JSON-RPC 2.0 over stdio）热插拔挂载 Gemini CLI、Qwen Code、Goose、Kimi CLI 等任意命令行智能体。

### 1.2 核心设计原则
1. **小白零门槛连接**：首次使用严格收敛为「电脑端准备 -> 扫一扫或粘贴一次性连接令牌」两步流；5 分钟一次性 `dshmobile://pair?...` 令牌同时携带局域网地址与外网加密参数，自动并发探测择优，严禁把局域网/公网切换心智抛给普通用户。
2. **原生鸿蒙 6 旗舰质感**：拒绝生硬 Web 套壳感，全面采用 HarmonyOS 6 液态玻璃折射层级与欠阻尼物理弹簧曲线，每一处弹出、收回、键盘推起与列表展开均保持统一物理节奏。
3. **绝对不阻塞桌面端（Fail-Open）**：所有注入到外部 CLI/IDE 的配套桥接插件（Hook）必须无损合并用户原有配置；当网关未启动、手机离线或审批超时，必须自动放行或优雅降级，绝不卡死桌面端正常工作流。
4. **隐私安全与开源合规**：外网通道强制启用 `Noise_IK`（X25519 + ChaCha20-Poly1305）端到端加密；HMS Push Kit 严格在用户同意隐私政策后才初始化取 Token；全栈遵循 **Apache-2.0** 协议原创实现，严禁抄录任何 GPL 代码。

---

## 2. 系统总体架构与数据流

```text
+-------------------------------------------------------------------+
|  HarmonyOS 6 Client (app-shell / ArkTS API 26)                    |
|  - HdsNavigation + HdsTabs + Dual Skin (Mat.ets) + Motion.ets     |
|  - LAN Direct HTTP/SSE  <--->  WAN Noise_IK E2EE (/api/e2ee)      |
+---------------------------------+---------------------------------+
                                  |
                                  v
+-------------------------------------------------------------------+
|  Desktop Gateway Plugin (gateway / dsh-mobile-connect, Port 8901) |
|  - Cordis plugin inside DeepSeek Harness desktop runtime          |
|  - sessionRoutes (DSH native Zstd transcript + live projections)  |
|  - backendRoutes + BackendRegistry (Antigravity / Codex / Claude /|
|    OpenCode / OpenClaw / DevEco Code / ZCode / Custom ACP)         |
|  - BridgeBus (127.0.0.1 loopback + bridge-secret.key auth)        |
|  - NotifyMonitor ---> Cloudflare Worker Push Relay (HMS Push Kit) |
+---------------------------------+---------------------------------+
                                  |
                                  v
+-------------------------------------------------------------------+
|  Cloudflare Worker (feedback-worker / D1 + R2)                    |
|  - Online Bug Feedback & Admin Console API                        |
|  - Privacy-safe HMS Push Relay (stores SHA-256 binding digest)    |
+-------------------------------------------------------------------+
```

### 2.1 三大子工程职责
| 目录 | 技术栈 | 核心职责 |
| :--- | :--- | :--- |
| `app-shell/` | HarmonyOS 6 / API 26 ArkTS | 手机/折叠屏客户端：会话流、聊天页、多引擎面板、工作区文件/Git/终端查看器、配对与诊断、Push 接收 |
| `gateway/` | TypeScript / Node.js (ESM) | 电脑端 DSH 插件（npm 包名 `dsh-mobile-connect`）：REST + SSE 网关、Noise_IK 加密层、5+N 多引擎驱动、桌面端 React 设置面板（`src/client/`）、本地 Bridge 总线与配套 Hook 安装器 |
| `feedback-worker/` | Cloudflare Worker + D1 + R2 | 多应用共享（`agent-mobile` / `balabala`）的在线用户反馈收集与附件存储（由独立统一工单系统管理，DSH 桌面端不再内嵌反馈页）、HMS Push Kit 服务端签名鉴权中继 |
| `cloud-relay/` | TypeScript / Node.js 22+（零运行时依赖 + `node:sqlite`） | 官方免费纯文本云通道盲中继服务（默认域名 `relay.agentmobile.top`）：桌面端出站 WSS 长连接聚合、TOFU 主机密钥哈希绑定、仅透传配对与 `Noise_IK` 密文信封、单请求 96 KiB / 响应 512 KiB 禁图硬限、东八区日/月单机与全站 80 GiB 月度流量熔断及华为云一键部署脚本 |
| `scripts/` | PowerShell | 本地网关热重启（`restart-now.ps1`）、开发子仓自动双推与脱敏扫描（`push-dev.ps1`） |

### 2.2 多引擎适配机制一览
| 引擎 ID | 发现与历史读取方式 | 实时执行与管理通道 | 配套增强桥接（可选） |
| :--- | :--- | :--- | :--- |
| `dsh` | 增量解压 `~/.dsh/sessions/**/session.v4.jsonl.zstd` + `ctl.list()` 内存投影 | DSH `sessionController` 原生接口 + `220ms` SSE 增量推送 | 原生内置，无需外部 Hook |
| `antigravity` | 优先增量读取 `~/.gemini/antigravity/brain/<id>/.system_generated/logs/transcript_full.jsonl`（24 MiB 窗口，识别 `[Agent Mobile 手机消息]` 还原用户气泡）+ 只读 SQLite `conversations/<id>.db`（3.5s 运行态防抖）+ `annotations/*.pbtxt` | 桌面在线时直通官方 `agentapi send-message`（续聊）与 `ConversationService/CreateConversation`（草稿别名建会话归入对应 Project）+ Hook 远程中止；桌面离线自动降级 `agy acp --app-data-dir antigravity`；模型目录走 `~/.dsh/antigravity-models-cache.json` + ACP `session/resume` | `~/.gemini/config/plugins/agent-mobile-bridge/`（常驻 Sidecar `mobile-relay` 心跳上报 `LS_ADDRESS`/`CSRF`/`agentApiExe` + `PreInvocation`/`PostInvocation`/`PreToolUse`/`PostToolUse`/`Stop` 钩子） |
| `codex` | `thread/list`（含已归档）+ `thread/read` + rollout token 统计 | 优先池化复用 `codex --enable codex_hooks app-server --listen ws://127.0.0.1:0 --ws-auth capability-token`（`/healthz` 探活，回退 `stdio`） | `~/.codex/hooks.json` 无损合并（实时事件 + 手机远程审批） |
| `claude` | 扫描 `~/.claude/projects/**/*.jsonl`（按 `mtime:size` 缓存摘要）+ `externalSessionMeta` | `claude -p --output-format stream-json --verbose --include-partial-messages --resume <id>` | `~/.claude/settings.json` 无损合并 `hooks`（桌面终端同步 + 远程审批） |
| `opencode` | 优先调 `opencode serve` REST `/session`，回退 CLI/ACP | 按需拉起复用 `opencode serve --port 0 --hostname 127.0.0.1 --pure`（Basic 随机密码 + 15 分钟空闲回收，回退 ACP） | `~/.config/opencode/plugins/agent-mobile-bridge.js`（兼容 v1/v2 插件签名） |
| `openclaw` | JSON5 解析 `~/.openclaw/openclaw.json` 并按 `mtime:size` 缓存直读 `~/.openclaw/agents/<agentId>/sessions/sessions.json` 与 `*.jsonl` 转录 + `openclaw gateway call sessions.list --json` | 优先通过官方 `openclaw acp`（ACP v1 over stdio，复用本机已鉴权 OpenClaw Gateway，零额外设备配对）流式对话；对已有跨渠道会话与重命名/切模型/删除/中止自动结合 `openclaw gateway call` CLI 兜底 | 无需外部 Hook（直连本机 OpenClaw Gateway `127.0.0.1:18789`） |
| `deveco` | 优先调 `deveco serve` REST `/session`（聚合 `/project` 多工作区）与 `/config/providers`（并注册模型上下文窗口），回退 ACP | 按需拉起复用 `deveco serve --port 0 --hostname 127.0.0.1 --pure`（Basic 随机密码 `deveco:<pw>` + 15 分钟空闲回收）+ `deveco acp --pure` 双通道；可选 `~/.dsh/deveco-acp.json` / `DEVECO_ACP_URL` 直连外部端点 | 无需外部 Hook（需用户先在电脑端执行一次 `deveco auth login` 登录华为账号） |
| `zcode` | 只读 `node:sqlite` 直读 `~/.zcode/cli/db/db.sqlite`（`session` / `message` / `part` / `model_usage`）与 `~/.zcode/v2/tasks-index.sqlite`（置顶/归档/标题元数据），解析 `~/.zcode/v2/config.json`（与 `coding-plan-cache.json`）注册模型上下文窗口 | 常驻原生 **ZCode Protocol** 守护进程（`node <ZCode>/resources/glm/zcode.cjs app-server --surface desktop`，15 分钟空闲回收），严格无 `jsonrpc` 键 NDJSON 通信，支持 `workspace/updateProviderRegistry`、`session/create`、`session/subscribe`、`session/send`、`session/setModel`、`session/setThoughtLevel`、`session/setMode`、`session/fork`、`session/compact`、`session/stop` 与双向权限/提问交互 | `~/.zcode/cli/config.json` 无损合并 `hooks: { enabled: true, events: { SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, PostToolUseFailure, Stop } }`（实时桌面运行态/工具同步 + 可选远程审批，离线 fail-open） |
| 自定义 ACP | ACP `session/list` + `session/load` 串行队列 | `custom-acp-backend.ts` 通用 JSON-RPC 2.0 over stdio | 视具体 CLI 而定 |

### 2.3 跨引擎统一队列、大附件投递与草稿持久化
- **外部引擎统一待发送队列**：`gateway/src/routes/backends.ts` 为全部外部引擎（Antigravity / Codex / Claude / OpenCode / OpenClaw / DevEco Code / ZCode / 自定义 ACP）维护会话级 `externalQueues`（支持运行中 `queue` 排队 / `steer` 插队、幂等去重、重排、编辑、撤回、立即插发，并在回合 `done` 与 `900ms` 巡检时自动续发），与 DSH 队列协议及手机端 `PendingBoard` 完全对齐。
- **36 MiB 附件投递通道**：外部引擎 `/messages`、`/send`、`/outbox` 与公网 E2EE `/api/e2ee` 统一采用 `36 MiB`（`MAX_UPLOAD_BYTES` / `MAX_RPC_BODY_BYTES`）请求体上限，支持携带多张高分辨率图片与文字直接投递或排队。
- **按会话持久化附件草稿**：客户端 `Drafts.ets` 除纯文本草稿外，还通过内存即时缓存 + `filesDir/draft_att/` 会话 JSON 文件（LRU 保留最近 12 个会话，单会话上限 22 MiB）持久化未发送的图片与文件附件，跨所有引擎退出重进聊天页均不丢失。

---

## 3. 视觉设计语言与 UI 规范

### 3.1 零 Emoji 铁律
- **全仓库硬性禁令**：所有 ArkTS/TS/TSX 源码、UI 界面文案、Toast 提示、代码注释、日志、Git 提交信息、Release Notes 与工程文档中**严禁出现任何 Emoji 或 Unicode 装饰符号（`U+2600..U+27BF` 及代理对表情）**。
- 图标统一使用 HarmonyOS 系统矢量符号 `SymbolGlyph($r('sys.symbol.xxx'))` 或 `entry/src/main/resources/base/media/ic_*.svg` 纯矢量资源。

### 3.2 双皮肤材质体系（`Mat.ets` + `Tokens.ets`）
应用支持实时零重启切换两套皮肤，所有新增组件必须同时适配深色/浅色主题与双皮肤：
1. **沉浸光感（`hdsOn = true`，默认）**：
   - 深色主背景 `#0A0C10`，浅色主背景 `#E9EDF4`；品牌强调色深色 `#5B8CFF`、浅色 `#2F6BFF`。
   - 顶栏与底栏在系统白名单容器内使用 `ImmersiveMaterial`（会话/对话顶栏胶囊统一 `ULTRA_THIN`）；弹窗与半模态统一走 `Mat.popupOpts` / `Mat.sheetOpts`（`THIN`）。
   - 页面正文上方的悬浮层（聊天输入框、任务步骤卡、待发送抽屉、沉底按钮、多选栏）统一使用 Rosen GPU 实时背景模糊：`Mat.composerGlassEffect`（输入框高通透玻璃）与 `Mat.glassEffect` + `Mat.glassRimBorder` + `Mat.glassFloatShadow`。
2. **经典实色（`hdsOn = false`）**：
   - 零背景模糊，退回高对比度实色表面 `Tokens.surface` / `Tokens.surface2` + `1px` `Tokens.line` 清晰边框。

### 3.3 页面与组件版式准则
- **设置与二级管理页**：统一采用**独立单条圆角卡片**（圆角 `Tokens.rRow = 16vp`、行间距 `space: 9vp`、`Mat.rowShadow`、**严禁组内画 `Divider` 分割线**）。设置根页与所有管理子页行首图标统一使用基于 HarmonyOS 原生 `SymbolGlyph` 的 `CardIcon`（`24x24vp` 槽位、`22vp` 实心纯品牌蓝字形、无彩色底块、距卡左内边距 `16vp` 对齐）；所有子页（预设与权限、插件管理、自动化任务、电脑完整控制台、存储空间、智能体引擎、反馈工单及扩展视图）的整页加载态、后台刷新态、空态徽章及顶栏刷新钮统一收口至 `Widgets.ets` 的 `PageLoadingState`（54vp 柔光圆环 + 28vp `LoadingProgress`）、`InlineLoadingPill`、`EmptyState(useSymbol: true)` 与 `Chrome.ets` 的 `arrow_clockwise` 原生矢量图标（含 `rightBusy` 统一加载反馈）。
- **选择器交互**：多选一配置项（深浅模式、交互动效、字号、连接策略等）一律使用锚点悬浮下拉卡 `PopupPicker`，不再使用横向分段滑块。
- **路由层级**：普通二级/三级页面一律接入原生 `Navigation` + `HdsNavDestination` 右推路由；仅「隐私政策 / 用户协议 / 开源许可」与「外网访问配置向导」保留为底部悬浮阅读卡。
- **对话流气泡与原地长文展开输入**：短用户消息按内容自适应短气泡，长消息默认折叠（超过 12 行或 340 字显示半透明展开/收起按钮）；气泡正文保持纯净中性色（不把普通正文染成蓝色）；气泡完成耗时统一格式化为 `X小时X分X秒`；展开 `TrajectoryCard` 思考过程卡片时默认折叠长篇思考正文并保留独立展开按钮；顶栏 `HeaderTitleCapsule` 将推理强度（`Extra`/`High`/`Med`/`Low`）拆分为独立 `flexShrink(0)` 胶囊防止被长模型名截断，并支持水平左右轻扫直接预览并切换相邻会话（原地 `replacePathByName` 替换路由栈顶、零堆积）；聊天 `···` 菜单内置「消息地图」（`MessageMapSheet`，搜索 + 总条数 + 交替缩略气泡 + 当前阅读位置蓝条 + 轻点跳转/长按管理）与「下载全部历史缓存」；AI 流光 `AiFlowGlow`（**5 套多色配色方案 × 5 种全数值 GPU 流体动效 = 25 种组合**，高对比渐变 + 柔光描边，帧率上限锁定 `60Hz`，仅在 `running === true` 期间激活并按轮次切换不同配色与不同动效）**仅挂载在底部输入框上**，输入框及附加浮层已彻底移除 `pointLight`/`pressShadow` 甜甜圈点击光环；宽屏/折叠屏对话流与输入区统一居中限宽 `760vp`；聊天输入框点击展开时在原地平滑撑开为液态玻璃长文编辑卡（保留同一 `TextArea` 实例、键盘焦点、附件与发送工具栏），长文草稿重进自动置底光标；首次及再次进入聊天页一律经 `aboutToAppear` 同步预水合本地缓存 + `List({ initialIndex })` 首帧直达底部零顶闪落位；会话列表未读圆点统一为醒目红色，左滑操作采用圆角浮卡按钮，「设置」根页切入时标题自最右侧（`+280vp`、`10ms` 延迟，对齐会话页右上角按钮）横扫进入。

---

## 4. 物理动效规范（`Motion.ets`）

应用提供「灵动 `vivid`（默认）」与「经典 `classic`」双档实时切换，所有动画参数必须从 `Motion.ets` 取用，禁止在业务组件手写散乱曲线：

1. **全站统一欠阻尼物理弹簧与主力平滑贝塞尔曲线**：
   - 核心空间弹性曲线统一为 `Motion.unifiedElastic = curves.springMotion(0.44, 0.82)`（容器形变与短交互使用利落短弹簧 `Motion.springPhysics = curves.springMotion(0.34, 0.88)`，轻快弹层使用 `Motion.springSnappy = curves.springMotion(0.24, 0.84)`）。
   - 对于需要利落收起、严禁末尾回弹的展开/折叠高度动画（如 `TrajectoryCard` 思考过程卡片折叠与 `ChatPage` 原地长文展开输入框切换），统一采用全站高频主力三次贝塞尔曲线 `Motion.std = curves.cubicBezierCurve(0.2, 0.72, 0.32, 1)`（`Motion.move = 220ms` / `Motion.emph = 280ms`）。
2. **顶栏横扫与卡片按空间距离绽放（灵动档）**：
   - 顶栏控件不缩放，按右向左阶梯延迟横扫滑入（`HEADER_DELAY_*` + `unifiedElastic`）。
   - 页内卡片通过 `BloomWaveTracker` 记录真实纵向中心坐标，按每 `vp` 距离动态换算错峰起播延时，执行**纯中心等比绽放**（`scale: 0.04 -> 1.0`，不叠加纵向位移），卡片内 `CardIcon` 滞后 `64ms` 放大显形并错拍 `24ms` 完成 `+180° -> 0°` 欠阻尼旋正回弹。
3. **聊天页软键盘物理耦合与底部堆栈 `one by one` 排排队动效**：
   - **气泡无限次物理耦合**：`ChatPage` 的 `List` 底部占位高度固定使用静息安全边距 `padForKb(0)`（绝不随键盘高度变化触发列表重排），聊天气泡通过 Rosen GPU `.translate({ y: -this.kbVisualLift })` 跟随键盘升降，并配合 `List.onScrollFrameBegin` 在键盘展开态平滑消费顶部下拉/底部上推余量，确保连续点击输入框与收起键盘任意多次均 1:1 物理耦合、零锚点丢失、零累积漂移。
   - **底部堆栈方向感知依次跟随（`one by one`）**：底部从上到下依次为 `沉底按钮 ScrollBottomFab -> 待发送抽屉 PendingBoard -> 任务步骤卡 TaskStepsCard -> 计划模式横幅 PlanModeBanner -> 输入框 Composer`。键盘弹起上推时，上层先行避让、下层紧随推进（`0ms -> 10ms -> 18ms -> 34ms -> 48ms -> 60ms`）；键盘收起回落时，下层先行归位、上层依次轻落（`0ms -> 16ms -> 32ms -> 48ms -> 58ms -> 72ms`），全程零卡片重叠且任意半途帧可平滑打断反向。
   - **容器显隐、已完成任务卡右滑清除与队列行级联**：切换计划模式、更新待发队列/附件、展示或清除任务步骤卡均须包裹在 `animateTo(Motion.flagshipSpring(), ...)` 中；`ScrollBottomFab` 固定 `baseBottom` 并通过 `.translate({ y: -liftY }).animation(Motion.kbSlotAnim(34))` 自动弹性跟随堆栈高度变化；展开 `PendingBoard` 或 `TaskStepsCard` 时，内部行项通过 `Motion.oneByOneAnim(idx, ...)` 依次错拍入列；已完成的 `TaskStepsCard` 默认保留在输入框上方，用户可通过水平右滑 `PanGesture` 跟手渐隐清除（滑动过 `92vp` 触发震动反馈并切换「松手清除任务卡片」提示，清除结果按步骤签名经 `Drafts` 持久化记忆至出现新任务；任务仍在运行时右滑仅给 `28vp` 弹性阻尼回弹以防误清）。

---

## 5. 血泪避坑录（必读）

### 5.1 HarmonyOS 6 / ArkTS 三十大深坑

1. **`systemMaterial(ImmersiveMaterial)` 作用域白名单坑**
   - **现象**：在普通 `Column` / `Stack` / 自定义浮层上调用 `.systemMaterial(...)` 完全无模糊、变成透明底或死黑块。
   - **根因与解法**：HarmonyOS 6 原生 `ImmersiveMaterial` 仅在 `HdsNavigation.titleBar`、`HdsTabs` 底栏、`bindPopup`、`bindSheet` 及系统弹窗作用域内由系统合成器激活；作用域外的页面悬浮控件（输入框、沉底键、任务步骤卡、待发抽屉等）**必须**改用 `.backgroundEffect(Mat.glassEffect(...))`。

2. **冷启动微闪与首帧布局跳变七连坑**
   - **现象**：深色模式下冷启动瞬间闪白/灰底，或进入首页时出现轻微合成器闪烁、顶栏晚到 170ms 弹入、会话列表向下猛跳一截。
   - **根因与解法**：
     - 必须同时提供 `resources/base/element/color.json`（`#E9EDF4`）与 `resources/dark/element/color.json`（`#0A0C10`）中的 `start_window_background`；
     - `EntryAbility.setupWindowAndLoad` 必须为 `async`：先同步读取主题并调用 `Theme.applyTheme(...)`、`win.setWindowBackgroundColor(Tokens.bg)`、`SafeArea.preloadSavedInsets(ctx)`、`SafeArea.attach(win)`，再 `await Promise.all([setWindowLayoutFullScreen(true), setWindowSystemBarEnable(['status']), SafeArea.syncSystemBarAsync(...)])` 并调用 `SafeArea.refreshInsets(win)` 与 `Adaptive.attach(win)`，**全部完成后再调用 `windowStage.loadContent('pages/Index')`**（特别注意 `SafeArea.attach(win)` 必须在 `syncSystemBarAsync` 之前执行，否则后者会因 `mainWin` 未绑定而提前返回）；
     - `Theme.applyTheme` 必须严格幂等（记录 `hasAppliedColorMode` / `lastAppliedColorMode` / `lastAppliedMode` / `lastAppliedDark`），避免 `Index.aboutToAppear` 重复调用 `setColorMode` / `Mat.invalidate` / `setWindowBackgroundColor` 触发窗口合成器二次重绘微闪，且仅在深浅态真正翻转（`prevDark !== undefined && prevDark !== dark`）时递增 `themeRev`；
     - `Index.ets` 最外层根 `Stack` 显式绑定 `.backgroundColor(this.themeBg)` 防止页面过渡空帧透底；
     - `SessionHeaderBar` 与 `SessionList` 维护 `coldMountDone` 标志，冷启动首帧跳过 28ms 空白等待与 170ms 顶栏错峰横扫（保持单帧协同渲染，同时保留切 Tab 时的灵动动效）；
     - 首屏顶栏加密状态（`linkEncrypted`）与会话列表智能体筛选栏（`dsh_mobile_previews` 中的 `cached_backends_v1`）必须在首帧同步水合，杜绝异步返回后插入 `42vp` 筛选条把列表整体往下顶。

3. **软键盘双重避让与 `isAtEnd()` 竞态毒化坑**
   - **现象**：键盘弹出时输入框飞到屏幕上半截，或气泡只在第一次点输入框时跟随、第二次起彻底卡死在底部。
   - **根因与解法**：进入 `ChatPage` 必须通过 `SafeArea.holdKeyboardNone` 引用计数令牌锁死 `KeyboardAvoidMode.NONE` 并用 `clampKeyboardByContainer` 校验窗口几何；严禁通过动态缩放 `List` 底部 Spacer 高度加延时定时器同帧读取 `scroller.isAtEnd()`（ArkUI 尚未完成重排会返回旧高度的 `false` 永久毒化 `atBottom`），统一走固定底部占位 + GPU `kbVisualLift` 方案。

4. **`NumericTextTransition` 崩溃与乱码坑**
   - **现象**：带百分号、斜杠、中文单位或 `0`/负数的 `Text` 绑定 `contentTransition(Motion.numTransition(...))` 导致渲染异常或崩溃。
   - **根因与解法**：`NumericTextTransition` **仅允许绑定在纯正整数（`> 0` 纯阿拉伯数字字符串）的独立 `Text` 节点上**；如 `3/5` 或 `68%` 必须拆成 `[Text('3').contentTransition(...), Text('/'), Text('5').contentTransition(...)]`。

5. **ArkTS 严格静态类型编译红线**
   - 严禁使用 `any`、`unknown`、未声明接口字面量类型、对象展开 `{ ...obj }`、对象解构 `const { a } = b`；
   - `catch (e)` 块重新抛出异常必须写 `throw new Error(...)`（严禁裸 `throw e`）；
   - 注意区分标准集合 `Map.size` / `Set.size`（属性）与路由栈 `NavPathStack.size()`（方法）。

6. **`ForEach` 稳定性与 `@Observed` 嵌套刷新坑**
   - 在 `ForEach` 渲染闭包中访问相邻元素（如 `this.msgs[i - 1]`）必须封装带上下界与 `undefined` 守卫的辅助方法，防止流式增删瞬间越界闪退；
   - 行内开关/徽标局部状态更新若不触发 `ForEach` 键值变化，子项不会重绘，应使用 `@Observed` 视图模型配合独立 `@Component` + `@ObjectLink`。

7. **多 `bindSheet` 链式挂载失效坑**
   - 同一组件节点上链式调用多个 `.bindSheet(...)` 会互相覆盖失灵；如 `ChatPage.ets` 底部所示，每个半模态必须挂载在各自独立的 `0x0` 零尺寸锚点 `Row` 上。

8. **ArkWeb 电脑网页控制台样式隔离坑**
   - `WebConsolePage.ets` 内置的 `MutationObserver`（隔离宿主 `dsh-web-mobile` 冲突样式）与 `ARKWEB_COMPAT_CSS` 默认开启（`wcMobileCompat = true`），切勿关闭或删减，否则桌面 Web 控制台在手机窄屏下会出现布局坍塌。

9. **应用商店隐私合规机审红线**
   - `EntryAbility` 启动阶段仅允许挂接 Ability 引用，**绝对禁止**在用户点击同意隐私政策前调用 `pushService.getToken()` 或读取设备敏感标识；必须由 `Index.ets` 在 `privacyAccepted === true` 后调用 `PushBridge.activateAfterPrivacy()`。

10. **HMS Push Kit 签名与代理错误码坑**
    - 错误码 `1000900010`：调试或发布 Profile（`.p7b`）未勾选 Push Kit 权益或被无权益证书重签；
    - 错误码 `1000900013`：设备或模拟器开启了跨区系统代理导致连接华为推送网关被拒。

11. **流式回复底部气泡跳变与上方气泡闪现坑**
    - **现象**：Antigravity 等引擎流式输出或工具轮次频繁刷新时，聊天流最底端气泡剧烈上下跳变，甚至瞬间露出上方历史气泡正文。
    - **根因与解法**：ArkUI `ForEach` 若使用包含 `text.length` / `tools` 摘要的键值，每次文本增长都会导致尾部 `ListItem` 被销毁并重新创建，产生约 40ms 高度塌陷把上方气泡顶入视口；解法是将已落定历史消息放于 `ForEach`（`historyMsgs()`），将活跃尾部消息拆出为 `ForEach` 之外的**独立常驻 `ListItem()`** 原地更新 `@Prop`，并配合 `ChatHelpers.mergeMessageList(base, incoming, isRunning)` 拦截流式期间的瞬时正文置空回退。

12. **待发图片退出丢失与 Markdown 残缺 `<>` 渲染坑**
    - **现象**：聊天输入框导入图片后退出对话再重进，待发图片全部消失；部分回复中出现裸露的 `<https://...>`、`<br>`、`&lt;` 或 `<truncated N bytes>`。
    - **根因与解法**：`ChatPage` 的 `pendImgs` / `pendFiles` 必须接入 `Drafts.ets`（内存即时缓存 + `filesDir/draft_att/` 按会话 JSON 落盘，LRU 上限 12 会话），跨全部引擎退出重进自动恢复、发送成功后清空；`Md.ets` 必须补齐 GFM 自动链接（`<https://...>` / `<mailto:...>`）、`<br>`/`<br/>` 换行、行内代码外 HTML 实体解码及 `<truncated N bytes>` 兜底清理。

13. **系统深浅色切换反色错位（黑底白玻璃 / 白底黑玻璃）与硬跳闪烁坑**
    - **现象**：跟随系统切换深浅模式时，页面背景与卡片仍停留在旧主题，而底部 `HdsTabs` 悬浮岛与顶栏 `ImmersiveMaterial` 胶囊已切为新主题（出现黑底白玻璃或白底黑玻璃）；切换主题时硬重建外壳会把用户从「设置 -> 外观与交互」踢回根目录、重播卡片绽放动画，且首页搜索圆钮因 `.geometryTransition` 与 `.translate` 挂在同一节点导致离屏切 Tab 卡位叠压。
    - **根因与解法**：
      - HarmonyOS Stage Model 回调 `EntryAbility.onConfigurationUpdate(newConfig)` 时，`this.context.config.colorMode` 尚未同步刷新仍保留旧值；`Theme.applyTheme` 若无条件读取 `ctx.config.colorMode` 会把新鲜的 `newConfig` 覆写回旧值并触发幂等早退，导致 JS 调色板卡死而原生 `Ace UpdateConfiguration`（滞后约 46ms）已切色；解法是引入 `trustSystemDark` 与 `colorModeChanged` 保护，严禁在 `onConfigurationUpdate` 或刚调 `setColorMode` 后用旧 `ctx.config.colorMode` 覆写，并在 `Index.onPageShow()` 兜底校准；
      - `Index.ets` 实现 `performThemeSwitch` GPU 帧快照平滑溶解：前台换肤前先通过 `getComponentSnapshot().getSync('app_theme_root')` 抓取旧帧铺满顶层，下发 `setColorMode` 并等待原生 Ace 落定（约 60ms）后再经 `bumpThemeRevNow()` 重建外壳与导航栈，随后 `260ms` `EaseInOut` 柔和淡出旧帧；同步通过 `Motion.isEnterSuppressed()` 抑制全部页面/顶栏重播入场动画，通过 `HdsTabs({ controller, index: this.idx })` 与 `SettingsPage` `settingsSubStack` 无损保留用户当前停留的子页；
      - `SessionHeaderBar.ets` 搜索圆钮将横扫 `.translate`/`.opacity` 与内层 `.geometryTransition` 拆分到父子节点，根除切 Tab 后搜索圆钮卡在左上角叠压工作区胶囊的问题。

14. **聊天页展开/收起任务步骤卡或排队抽屉引发上方消息跳变坑**
    - **现象**：展开/收起 `TaskStepsCard`（尤其收起时）与 `PendingBoard`（展开与收起双向）会导致上方聊天气泡瞬间跳变。
    - **根因与解法**：若 `ChatPage.listBottomSpacerHeight()` 绑定动态测量的 `bottomStackH`，抽屉收起时 `List` 底部占位瞬间缩小会触发 ArkUI 强制无动画截断 `scrollOffset` 跳变；且 `PendingBoard.onHeight` 内的 `scrollEdge(Edge.Bottom)` 会进一步引发硬跳。解法是将 `listBottomSpacerHeight()` 与 `computeTargetBubbleLift()` 改为按折叠静息态确定性计算的 `restingDockHeight()`，彻底移除抽屉尺寸变化驱动的 `scrollEdge` / `scrollTo`；抽屉仅作为悬浮液态玻璃层在对话上方平滑展开/收起，实现 0px 上方气泡跳变。

15. **`LazyForEach` 置顶/归档硬跳坑（必须用增量差异而非 `onDataReloaded`）**
    - **现象**：会话列表点击「置顶 / 取消置顶」时卡片瞬间硬跳到顶部或下方，无过渡动画。
    - **根因与解法**：`SessionDataSource.replaceAll` 直接调用 `onDataReloaded()` 会令 `LazyForEach` 放弃逐项动画；新增 `SessionDataSource.replaceWithDiff(next)` 精确派发 `onDataDelete` 与 `onDataAdd`，在 `SessionList.applyListMutationAnimated` 中先为目标卡片绑定 `.geometryTransition('pin_fly_' + id, { follow: true })`，再于下一帧在 `animateTo(Motion.baseElastic())` 内执行增量差异更新，实现卡片弹性飞升与邻卡顺滑让位。

16. **全站取消顶部同色渐隐遮罩（原 `TopFade` / `ChatTopBackdrop`）约定**
    - **背景**：早先会话列表、设置页与聊天页分别挂载不同高度的 `TopFade` 顶部同色渐隐遮罩，导致顶栏附近观感割裂与发雾。
    - **最终定稿（`v3.2.9`）**：全站所有页面（会话列表、聊天页、设置根页及全部二级子页、反馈页、存储空间、配对页、预设页、扩展工具页）均**彻底移除顶部渐变遮罩**（已删除 `Chrome.ets` `TopFade` 与 `ChatComposerWidgets.ets` `ChatTopBackdrop`），滚动内容在透明 HDS 浮动顶栏与状态栏下方保持通透无遮挡；勿再重新引入顶部发雾遮罩（仅聊天页底部输入总成下方保留原有底部渐隐衬托）。

17. **华为 Push Kit 远程通知手动进入聊天页后状态栏图标未清除坑**
    - **现象**：收到华为 Push Kit 后台推送后，用户不点击通知横幅而是手动点桌面图标进入应用再点进对应聊天页，手机顶部状态栏的通知图标及角标仍残留未移除。
    - **根因与解法**：Push Kit（`push-type: 0`）代发的远程通知在 HarmonyOS 通知服务（ANS）中常带有非空 `label`（或系统映射 ID），仅调用单参 `notificationManager.cancel(id)` 按空标签匹配会静默失败（`1600007`）；同时后台推送到达时应用未运行，桌面角标已被 Push Kit `badge.addNum: 1` 累加但本地 `Unread.set` 尚未记入该会话。解法是在 `Notifier.cancelSession(sessionId, titleHint, remainingUnread)` 中先尝试本地空标签撤回，再调用 `notificationManager.getActiveNotifications()` 扫描全部存量通知，结合 `id === noteId(sessionId)`、HarmonyOS API 24+ `getNotificationParameters(id, label)` 解析 `wantParameters.sessionId`、`extraInfo` 与标题片段匹配后以真实 `(id, label)` 双参重载精准撤回；当 `remainingUnread === 0` 且无其他已知会话通知残留时自动执行 `notificationManager.cancelAll()` 兜底清扫；同时 `Unread.markRead` 即使在 `!dirty` 路径也强制调用 `Notifier.syncBadge(remainingTotal)` 将桌面角标归零，所有进入/活跃浏览聊天页入口均传入 `titleHint`。

18. **聊天输入框展开编辑切全屏丢键盘焦点、标题栏闪跳与列表跳变坑**
    - **现象**：旧版 `BigEditorOverlay` 展开长文输入时用全屏实色遮罩覆盖页面并切换 `.hideTitleBar(this.bigEditOn)`，导致键盘焦点丢失/闪降、光标与输入法组合态中断、附件与排队/插队按钮消失、顶栏跳动；若直接撑高输入框并让 `onAreaChange` 更新 `inputH`/`bottomStackH`，又会触发聊天列表 `listBottomSpacerHeight()` 跳变。
    - **根因与解法**：`ChatPage` 采用**原地液态玻璃展开（`composerExpanded`）**，全程保持同一个 `TextArea` 实例不卸载，仅经 `Motion.std` 贝塞尔动画平滑调整 `constraintSize`（按 `pageH - kbH - topInset` 动态避让顶栏与键盘）并叠放暗化遮罩、顶部拖拽条/字数行数统计/清空/收起头栏；展开态自动切换 `EnterKeyType.NEW_LINE` 防止误触「回车发送」，`onAreaChange` 在 `composerExpanded === true` 时冻结 `inputH`/`bottomStackH` 确保列表零跳变，且 `.hideTitleBar` 不再绑定编辑态；待发送队列编辑保留 `BigEditorOverlay.ets` 但重写为同款悬浮液态玻璃卡并自动聚焦 `TextArea`。

19. **发送失败丢失待发文字、大图移动网络超时与 Outbox 静默截断坑（FB-261130-1297）**
    - **现象**：移动网络下经公网带多张高清原图发消息时，请求在约 26 秒被超时中止（`Operation timeout`），并且用户刚码好的输入框文字全部消失、待重发卡也未出现。
    - **根因与解法**：
      - ① `ChatPage.send()` 此前在 `await dispatchOnlineSend(...)` 前就提前清空了 `this.draft` 与 `Drafts`，且 `catch` 分支未还原草稿，转而交给 `Outbox.remember()`；而 `Outbox.ets` 的 `MAX_BYTES` 仅 `6 MiB`，当 10+ MB 带图消息写入时 `Outbox.save()` 静默 `splice` 删掉了刚压入的消息却仍返回 `true`，导致文字与图片双双凭空消失；现改为**仅在服务端明确受理成功后再清空 `this.draft`、`Drafts` 与附件**，发送失败时原样保留输入框文字、待发图片/文件与幂等键并刷新本地草稿箱；同时将 `Outbox.MAX_BYTES` 扩至 `24 MiB` 并禁止静默删掉最新一条；
      - ② `Images.ets` 此前直接把最高 `12 MiB` 的相册/相机原图裸转 Base64 再套一层 E2EE Base64，体积膨胀至 `11+ MB`；现接入 `@kit.ImageKit` 对大于 `600 KB` 的非 GIF 图片按长边 `2048px` 与 JPEG `84/72` 质量智能压缩（降至 `300~800 KB`）；同时 `SessionApi.sendOutbox` 与 `ApiTransport.rawPostJsonOn`/`once` 按负载体积动态放宽读超时至 `45~180s`，杜绝移动网络上传大图误杀。

20. **HDS `AiFlowGlow` 实色覆屏与输入框 `pointLight`/`pressShadow` 蓝绿甜甜圈光环坑**
    - **现象**：旧版基于 `HdsVisualComponent` 着色器的思考流光在部分帧出现整块蓝色实色覆屏并在发送图片瞬间误触发；点击输入框及其上方弹出的附加面板时，底层浮现偏移的蓝绿甜甜圈光环。
    - **根因与解法**：彻底重写 `AiFlowGlow.ets` 为纯 ArkUI GPU 渲染的 **5 套多色配色方案 × 5 种流体动效 = 25 种组合**（每次思考轮次同步切换不同配色与不同动效），且 `ChatPage.isComposerFlowActive()` 严格收紧为仅在 `this.running === true` 期间开启（发送/上传中展示三点波浪 `SendingDotsWave` 替代静态符号）；同时彻底移除 `ChatPage.ets` 中的 `.pointLight`/`.pressShadow(BLEND_GRADIENT)` 与按压径向叠层。

21. **聊天输入框附带图片底部留白翻倍与长草稿重进置顶坑**
    - **现象**：打字时导入图片后，最下方消息气泡与输入框上沿之间多出约 `74vp` 空白；输入长文草稿退出再重进对话，输入框停留在第一行而非末尾。
    - **根因与解法**：`ChatPage.restingDockHeight()` 此前在已包含图片预览条的实测 `inputH` 上又额外叠加了 `if (this.pendImgs.length > 0) h += 74`，删除重复累加即可使末条气泡与静息态一致贴合；为 `TextArea` 绑定 `TextAreaController`（`draftAreaCtrl`），在恢复草稿与聚焦时调用 `caretPosition(draft.length)` 自动滚动置底；同步在 `Drafts.ets` 持久化按会话 `ScrollBookmark`，记忆用户上滑阅读位置并在重进时恢复（离开前在底部才自动滚底）。

22. **桌面角标红点残留（孤儿作用域 + 取消通知异步竞态）与状态栏图标显示机制坑**
    - **现象**：收到推送后手动点击应用图标进入聊天页，通知栏卡片已清除，退出回桌面却仍残留应用角标红点；部分真机收到远程推送时顶部状态栏不显示通知图标。
    - **根因与解法**：
      - ① 多机重配或清理旧配对后，旧 `scope` 的未读 ID 滞留在持久化 `Unread.set` 中，导致回写桌面角标时 `Unread.set.size > 0`；且 `Notifier.cancelSession` 未 `await` ANS 撤回完成就并行 `setBadgeNumber(0)` 易被系统后到状态覆盖。现由 `Unread.pruneOrphanScopes()` 清理孤儿条目并仅按活跃作用域汇总角标，`Notifier.cancelSession`/`cancelAll` 改为串行 `await cancel -> syncBadge`，`Index.onPageShow/onPageHide` 调用 `Unread.syncBadgeNow()` -> `Notifier.reconcileBadge()` 兜底归零；
      - ② 客户端在 `Notifier.ets` 注册 `SOCIAL_COMMUNICATION` + `SERVICE_INFORMATION` 渠道并设 `isAlertOnce: false`（新增 `inspectSocialSlotLevel()` 诊断）；但 HarmonyOS 远程 Push Kit 能否在状态栏常亮图标，还强依赖华为 AGC 后台审批通过 `WORK`/`IM` 自分类权益并在生产关闭 `HW_PUSH_TEST_MODE`（测试态或未获权益时系统可能降级静默收纳）。

23. **聊天全量离线缓存、单会话清理与消息地图独立 `bindSheet` 锚点坑**
    - **现象**：旧版快照缓存容量偏小、无法查看或按单条对话删除缓存，且缺少大对话快速导航工具。
    - **根因与解法**：`Cache.ets` 扩容至 `KEEP = 300` 会话、`MAX_MSGS = 3000` 常规消息与 `MAX_FULL_MSGS = 12000` 完整离线缓存，并落盘 `title`/`backend`/`fullCached` 元数据；`StoragePage.ets` 新增「按会话管理缓存」展示每条对话的引擎、离线标记、消息数与体积并支持单条删除；`ChatPage.ets` 顶栏菜单新增「下载全部历史缓存」（自动向前分页拉满）与「消息地图」（`MessageMapSheet.ets`，必须挂载在独立 `0x0` `Row` 的 `.bindSheet` 锚点上防链式覆盖）。

24. **`.overlay(CustomBuilder)` + `animateTo(iterations: -1)` 导致思考流光锁死静止与连点 `+` 撑爆输入框坑**
    - **现象**：① 将 `AiFlowGlow` 挂在输入框 `.overlay(this.composerGlowOverlay())` 内并使用 `animateTo({ iterations: -1 })` 驱动时，聊天页在思考期间高频刷态（`dotOn`、上下文百分比、任务步骤更新等）会导致父节点重算 `.overlay()` 并把子组件终态 `@State` 重新推给 FrameNode，直接打断无限循环动画并永久锁死在终态（甚至 `opacity: 0` 消失，实测帧差 `0.0`）；② 若直接把 `AiFlowGlow.height(this.composerH)` 放进 `Stack`，在快速连点 `+` 展开/收起工具面板时，旧 `composerH` 与 `Column.onAreaChange` 形成高度反馈回路，再叠加 `ComposerPlusMenu` 的 `.transition(Motion.panelTransition)` 与外层 `animateTo` 双重转场冲突以及 `inputH` 被展开高度污染，会导致输入框高度卡死、空间异常与文字错位。
    - **根因与解法**：彻底废除 `.overlay()` 与 `animateTo(iterations: -1)`，将 `AiFlowGlow.ets` 升级为原生 `Canvas` + `@kit.ArkGraphics2D` `displaySync` 帧同步渲染（显式绑定 `setExpectedFrameRateRange({ min: 0, max: 60, expected: 30 })`，切后台 `appFg === false` 自动 `stop()` 停帧、回前台续播），并在 `ChatPage.ets` 中包入 `.height(0).clip(false).hitTestBehavior(HitTestMode.None)` 零高度容器挂载于输入框 `Stack` 底层（由外层 `Stack` `.clip(true).borderRadius(Tokens.rCard)` 裁剪），对 `Stack` 测量高度贡献恒为 `0vp`；同步仅在 `!this.composerExpanded && !this.attachOn` 时更新 `inputH`、移除 `ComposerPlusMenu.ets` 冗余 `.transition(...)`、对 `+` / `/` 切换采用无过冲 `Motion.std`（`190ms`）并为 `TextArea` 行加 `.flexShrink(0)`；5 套深浅双标定配色全面校准为清新通透淡彩（冰川晴空 / 薄荷青柠 / 晨曦蜜桃 / 晴岚薰衣草 / 淡樱微风）× 5 种液态流体动效，并在「设置 -> 外观与交互」提供独立开关 `思考流光`（持久化键 `flowGlowOn`，经 `AppStorage` 零重启实时生效）。

25. **思考跳动三点触发 LTPO 屏幕飙升 72Hz/90Hz 刷新率跃迁坑**
    - **现象**：对话思考期间 `TypingBubble` 每 `280ms` 切换亮起的三个圆点导致 LTPO 屏幕反复拉高至 `72Hz/90Hz`，增加耗电与刷新率抖动。
    - **根因与解法**：`TypingBubble.ets` 此前给三点绑定了 `.animation(Motion.moveOpts())`，使 RenderService 将其识别为连续弹簧动画并强制提频；移除该属性动画改为离散硬切后彻底消除提频，同时为 `ChatComposerWidgets.ets` 中的 `SendingDot` 与 `AiFlowGlow.ets` 全部无限循环动画锁定 `expectedFrameRateRange: { min: 0, max: 60, expected: 30 }`（注意鸿蒙 API 字段名为 `expectedFrameRateRange` 而非 `frameRateRange`）。

26. **首次与再次进聊天页闪现顶部再跳底部的首帧抖动坑**
    - **现象**：打开已有较长历史的对话时，首帧先渲染顶部第一条消息，随后 `30~80ms` 定时器再滚到底部，出现明显视觉闪跳；且恢复旧滚动位置反而让用户找不到最新回复。
    - **根因与解法**：移除重进恢复旧滚动位置逻辑，改为在 `ChatPage.aboutToAppear()` 内（首次 `build()` 之前）同步调用 `ChatCache.read(id)` 预水合缓存消息并计算末位索引 `initListIdx`，直接传入 `List({ space: 0, initialIndex: this.initListIdx, scroller })`，配合 `.animation(null).opacity(this.listReady ? 1 : 0).animation({ duration: 90, curve: Motion.std })` 与 `revealAtBottomNow()`（先非动画双落底 `scrollToIndex + scrollEdge(Edge.Bottom)`，待 32ms 布局稳定后再淡入），首次及再次进页均零顶闪直接落底；顶栏 `HeaderTitleCapsule` 同步接入水平 `PanGesture` 实时预览并以 `replacePathByName('chat', nextParam, false)` + `themeSuppressUntil` 原地切换相邻会话。

27. **弱网/切网发消息失败、回包丢失误报「发送失败」及带图消息「未发出 1」假警报滞留坑**
    - **现象**：离家切网或移动网络波动时发消息偶发失败；部分消息实际已送达且助手已在思考，客户端仍弹发送失败或下方长期滞留 `未发出 1 | 重发 | 忽略` 卡片。
    - **根因与解法**：
      - ① `ApiTransport.call()` 此前对带 `idem` 的 POST 仅允许 `attempts = 2`，且局域网失败需连续 2 次才降级公网，导致失效局域网耗尽全部 2 次重试后刚切到公网就直接退出报错；现将带幂等键 POST 重试上限提至 `4` 次，遇到蜂窝网络或明确不可达首轮即刻降级公网；
      - ② `E2ee.ets` 此前未在 `handshake` 的 `502/503/504` 及 `callRpc` 隧道断流/EOF 异常上做幂等自愈重试，且 `SessionApi.send()` 读超时偏短；现双端补齐握手 5xx 重试、RPC 断流重握手重试并将 `SessionApi.send()` 读超时放宽 `35s`；
      - ③ `ChatPage.send()` 在捕获非 4xx 传输/超时异常后、弹出失败提示前，先静默等待 `550ms` 拉取服务端最新消息与队列做送达对账（`hasDeliveredMessageInSnapshot`），已送达则静默按成功落盘；
      - ④ 外部引擎（如 Antigravity）在用户气泡末尾附加 `\n[已附带 N 张图片]` 且不填 `images[]`，导致 `Outbox.settle()` 精确字符串比对永远失败并滞留 `未发出 1`；现由 `normalizeOutboxCompareText()` 剥离手机头与附件尾标做归一化前缀对账，并由 `reconcileOutboxItems()` 解析 `[已附带 N 张图片]` 计数补全纯图消息核销。

28. **长用户气泡展开态「收起长文」按键右侧裁切坑（`v3.3.4`）**
    - **现象**：用户长消息气泡折叠时底部「展开全文」居中正常，但点击展开后底部「收起长文」小胶囊向右漂移并在气泡右边缘被硬裁切。
    - **根因与解法**：`ChatBubbleItem.ets` 外层用户气泡 `Column()` 仅设置了 `.constraintSize({ maxWidth: 300 })`（左右内边距各 `15vp`，有效内容宽 `270vp`）而未固定 `.width(...)`；在 HarmonyOS ArkUI 测量阶段，其内部使用 `.width('100%')` 的子 `Row()` 会按外层满屏容器（约 `380vp`）完成测宽再在 `300vp` 处裁切，导致 `FlexAlign.End` 右对齐的按钮直接被挤出右界。现将用户气泡内折叠与展开按钮统一为固定 `.width(270)`（`300 - 15 * 2`）、`Tokens.rPill` 圆角、居中排版的对称大长胶囊，并同步对称化助手气泡展开/收起长胶囊，彻底杜绝任何裁切。

29. **全屏看图（`bigImg`）手势返回退出聊天页、长截图撞顶栏、导入缩略图居中及无相机空指针坑（`v3.3.4`）**
    - **现象**：在聊天页点击输入框导入的待发图片进入全屏预览后，侧滑或按系统返回键不但关不掉图片，反而把底层 `ChatPage` 弹出退回会话列表；另长截图全屏预览时与状态栏时钟重叠、单张待发缩略图在横向 `Scroll` 中默认水平居中、无摄像头设备上点击拍照可能收到 `cameraPicker.pick` 返回 `undefined` 报错。
    - **根因与解法**：在 HarmonyOS ArkUI `Navigation` 体系中，栈顶活跃 `HdsNavDestination.onBackPressed()` 的触发优先级高于根页面 `@Entry Index.onBackPress()`；此前仅在 `Index.onBackPress()` 中拦截了 `this.bigImg !== ''`，`ChatPage.onBackPressed()` 未作检查而直接执行 `this.stack.pop()`。现已在 `ChatPage.ets`、`Index.ets`（`rd`）、`SettingsPage.ets` 与 `FeedbackPage.ets` 全部 `HdsNavDestination.onBackPressed()` 首位优先拦截 `bigImg`（`ChatPage.aboutToDisappear()` 增补清理兜底）；`openBigImg()` 预览前自动收起软键盘；`Index.ets` 大图浮层补齐 `.height('100%')`、`.padding({ top: this.topInset, bottom: this.bottomInset })` 安全区留白、`.zIndex(999)`、显式右上角关闭圆钮（`big_img_close`）与垂直下滑关闭手势；`PendingImages.ets` 横向 `Scroll()` 补齐 `.align(Alignment.Start)` 左对齐；`ChatHelpers.ets` `captureCameraParts()` 增补 `res === undefined || res === null` 判空保护。

30. **设置多层级子页异步列表漏飞入、卡片图标不统一与 `Text` 默认断词截断长 URL 坑（`v3.5.4`）**
    - **现象**：① 「预设与权限」「电脑端插件」「自动化任务」「已配对电脑列表」与「存储空间 -> 按会话管理缓存」缺失 `BloomWaveTracker` 距离波纹飞入或整块同动，「反馈与支持」内部子页仍用旧版 `Motion.bloomCard(idx)` 转场；② 「关于与协议 -> 版本与环境」「连接与设备 -> 这台电脑」「数据与存储 -> 数据说明」「连接地址与外网」「更新说明」「智能体引擎 -> ACP 模板」「存储空间 -> 会话缓存/手机存储容量」及反馈子页缺少左侧纯品牌蓝 `CardIcon`；③ 异步拉取数据的子页若复用单一 `entered` 布尔态，当页面进场 `24ms` 后 `entered` 已置 `true`，随后接口返回挂载的列表卡片将直接以 `scale=1` 静默闪现、完全丢失波纹绽放；④ 单行右对齐等宽 URL 在加入左侧 `CardIcon` 后，因 HarmonyOS `Text` 默认 `WordBreak.NORMAL` 会在 `http://` 处整段断词，导致 `http://127.0.0.1:8901` 在仍有大量留白时误截断成 `http://...`。
    - **根因与解法**：① 设置全层级二级/三级子页统一接入 `BloomWaveTracker` 距离波纹绽放（`Motion.bloomOpacityAnimByDist` + `Motion.bloomScaleAnimByDist`，`0.04 -> 1.0`）与纯品牌蓝无底块 `CardIcon`（同步滞后 `64ms` 完成 `180°` 弹簧旋入），同时保留「存储空间」环形图与彩色分类图例语义；② 异步列表页（`PresetsPage`、`PluginsView`、`SchedulesView`、`AgentEnginesPanel`、`StoragePage`、`FeedbackMineView`）采用「首屏已就绪区域用 `entered` 进页即飞入 + 异步列表独立用 `listEntered`/`rowsEntered` + 动态剩余延时 `Math.max(16, BLOOM_SUB_BASE_DELAY - elapsed)` 首次落盘触发波纹、后续刷新/开关状态变更保持 `hasBloomed = true` 绝不重播」的双段式方案；③ `DeviceCard.ets` 取消固定宽标签限制（改为 `constraintSize({ minWidth: 52 })`）并为单行 URL 补齐 `.wordBreak(WordBreak.BREAK_ALL)`，彻底消除长地址误截断；④ `ConnectPanel.ets` 中两个 `bindSheet`（重命名与手动添加电脑）收口至独立 `0x0` 锚点 `Row`，避免与动画容器耦合。

### 5.2 Windows 电脑端网关与多引擎三十七大深坑

1. **Windows CLI 子进程派生与进程树清理坑**
   - Windows 下 npm 全局命令多为 `.cmd` / `.ps1` 批处理包装，直接 `child_process.spawn('claude', ...)` 会报 `ENOENT` 或 `EINVAL`；所有外部 CLI 必须经 `gateway/src/backends/process-util.ts` 的 `resolveCliCommand` 解析真实入口并经 `spawnCli` 启动，中断或超时回收必须调用 `killProcessTree`（`taskkill /T /F`）清理整棵子进程树。

2. **Codex Windows `app-server proxy` 命名套接字挂起坑**
   - Windows 下 `codex app-server proxy` 在控制套接字上易无限挂起；`codex-backend.ts` 采用 `codex --enable codex_hooks app-server --listen ws://127.0.0.1:0 --ws-auth capability-token --ws-token-file <path>` 守护模式，落盘状态至 `~/.dsh/codex-daemon.json` 并通过 `/healthz` 热复用连接池，旧版 CLI 自动回退 `stdio`。

3. **OpenCode 守护服务复用与非 ASCII 工作目录坑**
   - 逐条消息冷启 `opencode` CLI 极慢；`opencode-backend.ts` 优先拉起 `opencode serve --port 0 --hostname 127.0.0.1 --pure`（内存随机密码 Basic 鉴权 + 15 分钟空闲回收）。注意 HTTP 请求头不可直接裸放中文路径，工作区路径必须经 `x-opencode-directory: encodeURIComponent(cwd)` 传递；配套插件须同时兼容 OpenCode v1 `(input, output)` 与 v2 `{ event }` 钩子协议。

4. **Antigravity 桌面端会话对齐、模型切换、全量转录与双轨同步坑**
   - **会话目录对齐与 `agy models` 参数差异**：启动 `agy acp` 必须检测 `~/.gemini/antigravity` 并自动传入 `--app-data-dir antigravity`，否则手机新建或续聊会落入空白默认目录；但 **`agy models` 不接受 `--app-data-dir` 参数**（传入会直接退出码 1 返回空列表），拉取模型目录时必须仅执行 `agy models`。
   - **优先读取全量转录 `transcript_full.jsonl`**：紧凑版 `transcript.jsonl` 会在长回复正文里写入字面量 `<truncated N bytes>` 导致手机端显示残缺 `<>` 片段；`antigravity-transcript.ts` 必须优先读取 `transcript_full.jsonl`（窗口 `24 MiB`，中段定位后跳至首个换行符防断行），同时避免了上下文统计与消息读取双份扫盘。
   - **运行态防抖与 Hook 单源合并**：只读 SQLite `conversations/<id>.db`（`status=2` 区分 `step_type=15` 思考与 `step_type=132` 工具执行）必须加 `RUNNING_HYSTERESIS_MS = 3500` 滞回防抖防止步骤切换瞬间锁竞争导致 `running` 闪烁；`agent-mobile-bridge` 的 `PreToolUse`/`PostToolUse` 必须通过 `setAntigravityBridgeLiveHint` 合并进磁盘主快照，**严禁**再为桌面端回合发独立 `tool` 事件制造第二个竞争的 `liveAssistant` 气泡；工作区 URI `file:///d%3A/...` 必须解码还原为标准 `D:\...` 盘符路径。
   - **模型分组与用户选型防覆盖**：模型目录优先读取 `~/.dsh/antigravity-models-cache.json` 与 ACP `session/resume`（详见坑 12，不再常规触发 `agy models`），将 27 个展平 `model-effort` 变体聚合为 11 个基础模型 + `efforts: [low, medium, high, xhigh]` 推理强度选项；`AcpSessionCache` 记录 `pinnedModel` / `pinnedEffort` / `pinnedModelAt` / `appliedProcessModel` 防止历史 `disk.model` 倒灌覆盖；桌面直连模式下新建草稿会话支持自由指定模型，已有会话则沿用桌面端选定模型（因官方 `agentapi send-message` 无切模型参数）。
   - **桌面直通双向实时同步与离线兜底**：桌面在线时，通过官方 Plugin Sidecar（`mobile-relay`）与 Hook 上报的 `ANTIGRAVITY_LS_ADDRESS`/`ANTIGRAVITY_CSRF_TOKEN`/`ANTIGRAVITY_AGENTAPI_EXE`，手机消息经 `agentapi send-message` / `ConversationService/CreateConversation` 直入桌面端 Language Server，双端实时同步且退出重进零丢失（详见坑 13）；桌面离线时自动降级 `agy acp` 并配合 `phoneTurnBuffer` 兜底。

5. **任务步骤清单收尾归档与右滑清除坑**
   - 许多大模型在完成最后一个步骤直接输出总结时，会省略最后一次把 `in_progress` 改为 `done` 的工具调用；网关各引擎统一在回合无错正常结束时调用 `settleTasksOnTurnEnd(tasks, true)`（仅当存在 `in_progress` 且无 `pending`/`failed` 时自动归档为 `done`），并在下一轮真实用户提问到达时通过 `shouldResetTasksOnNewUserTurn(tasks)` 自动清空已终结的旧步骤；手机端 `ChatPage` 保留已完成的 `TaskStepsCard` 供用户查阅，并通过 `Drafts.setDismissedTaskSig` 持久化用户右滑清除的清单指纹，避免后续 SSE/轮询帧将其反复拉回。

6. **DSH Zstd 日志半帧边界与实时性坑**
   - DSH 会话日志 `session.v4.jsonl.zstd` 由连续 Zstd 压缩帧拼接而成。`transcript.ts` 的 `decodeZstdFrames` 在遇到末尾正在写入的半帧时必须将 `consumedBytes` 停在该半帧起始偏移等待下一轮补齐；同时 `routes/sessions.ts` 在运行态优先合并 `ctl.list()` 的内存投影（`liveTasks` / `agents.tasks` / `context`）并以 `220ms` 周期推送 SSE，避免等待磁盘刷帧造成前端感知滞后。

7. **虚拟网卡污染配对地址坑**
   - Windows 开启代理软件时常生成 `198.18.0.0/15`（TUN）或 `169.254.0.0/16` 网卡地址，手机扫码连此类 IP 必超时；网关生成配对信息时必须过滤虚拟网段，且手机端 `Pairing.ets` 遇到单个候选地址 `5xx`/非 JSON 响应时必须继续尝试其余候选地址而非直接中断。

8. **本地 Bridge 安全边界**
   - `/api/bridge/*` 路由仅允许本机回环套接字（`127.0.0.1` / `::1`）且拒绝含代理转发头（`X-Forwarded-For` 等）的请求，强制校验 `~/.dsh/bridge-secret.key`（权限 `0600`）常量时间比对，严禁将 Bridge 接口暴露到局域网或公网隧道。

9. **外部引擎图文投递 HTTP 413 体积上限坑**
   - **现象**：在 Antigravity 或其他外部引擎带图片加文字发送消息时报错 `HTTP 413 body too large (limit 1048576 bytes)`。
   - **根因与解法**：`readJson(req)` 未传上限参数时默认仅 `1 MiB`（`1048576` 字节），单张手机相册图片转 Base64 即可超过 1 MiB；`routes/backends.ts` 的 `POST /messages`、`/send`、`/outbox` 必须显式传入 `MAX_UPLOAD_BYTES`（`36 MiB`），且 `routes/e2ee.ts` 的 `MAX_RPC_BODY_BYTES` 必须同步提升至 `36 MiB`，同时 `/outbox` 须调用 `saveMobileFiles` 落盘附件。

10. **外部引擎运行中排队与自动续发坑**
    - **现象**：外部引擎运行中发送消息被客户端拦截或报 409，无法像 DSH 一样使用待发送队列。
    - **根因与解法**：`routes/backends.ts` 维护会话级 `externalQueues`、`queueSubscribers` 与 `900ms` 自动续发巡检（外加 `done` 事件即时续发），完整对齐 DSH 的 `/queue`、`reorder`、`drop`、`edit`、`fire` 路由与 `queue`/`steer` 模式，并将真实 `queue` 随 `GET /messages` 和 SSE `event: update` 推送给客户端；客户端 `ChatPage.ets` 不再按引擎类型拦截排队发送。

11. **SSE 运行态瞬时收缩保护坑**
    - **现象**：外部引擎运行期间磁盘重写或瞬时读取异常导致 `GET /messages` 返回的条数短时缩水或尾部文本变空，引发客户端闪烁。
    - **根因与解法**：`routes/backends.ts` 的 `loadBase()` 在 `driver.isRunning(rawId)` 期间禁止用条数变少或尾部非空文本变空的瞬时快照覆写已稳定的 `baseMessages`，保底消息流单调递增不倒退。

12. **`agy models` 反复重建桌面端 `CLI Project` 坑**
    - **现象**：在 Antigravity 桌面端删掉侧栏里的 `CLI Project` 后，过一段时间自动复活。
    - **根因与解法**：每次运行 `agy models` 都会执行 CLI 启动初始化并检查 `~/.gemini/config/projects/default-cli-project.json`，发现缺失就自动重建；而 `agy acp --app-data-dir antigravity` 不会触发该行为。解法是 `AntigravityBackend.listModels()` 优先读取本地磁盘缓存 `~/.dsh/antigravity-models-cache.json`，无缓存时通过常驻/按需 `agy acp` 对已有会话调用轻量 `session/resume`（不重放历史、不改时间戳，冷启最多重试 5 次等待 OAuth 刷新）直接提取全部 27 个模型并落盘缓存；仅在零历史会话极端降级调用 `agy models` 时，记录调用前 `default-cli-project.json` 存在性并在退出后清理副产物。

13. **Antigravity 桌面直通 0 轮空会话与 `SYSTEM_MESSAGE` 气泡还原坑**
    - **现象**：① 调用 `ConversationService/CreateConversation` 不带 `prompt` 创建的 0 轮空会话无法被 `agentapi send-message` 唤醒；② `agentapi send-message` 写入 `transcript_full.jsonl` 的记录类型为 `SYSTEM_MESSAGE`（若直接忽略会导致手机重进看不到自己发的话）；③ Windows 直接调用 `agentapi.bat` 经 `cmd.exe` 会破坏多行文本/引号。
    - **根因与解法**：
      - 手机点击新建会话在桌面在线时先返回轻量草稿 ID（`draft-*`），首次发消息时携带用户选定的模型、工作区匹配的 `projectId`（解析 `~/.gemini/config/projects/*.json`）与首条 `prompt` 调用 `CreateConversation` 并建立 `draft <-> realCid` 内存别名映射，后续第 2+ 轮统一走 `agentapi send-message`；
      - `bridge-bus.ts` 解析 `ANTIGRAVITY_AGENTAPI_EXE` 或 `agentapi.bat` 内的真实 `language_server.exe` 通过 `execFile(..., ['agentapi', ...args])` 无壳直调，零转义损坏；
      - 投递正文以 `[Agent Mobile 手机消息]` 前缀标记（图片先落盘 `~/.dsh/mobile-uploads/` 并附 `[Agent Mobile 附件]` 指示 `read_file` 查看），`antigravity-transcript.ts` 仅对带该标记的 `SYSTEM_MESSAGE` 剥离封装并还原为原生 `role: 'user'` 气泡，普通系统通知仍保持隐藏；
      - 手机点击停止时通过 `BridgeBus.requestAbort` 配合 `PreInvocation`/`PostInvocation` 返回 `terminationBehavior: 'terminate'` 与 `PreToolUse` 返回 `decision: 'deny'` 优雅叫停桌面回合；
      - **Sidecar 必设 `has_web_ui: true` 坑**：Antigravity 桌面端会将未声明 `"has_web_ui": true` 的常驻 Sidecar 归类为“正在运行的后台任务/自动化”，导致侧栏一直显示 `1 task running`；`mobile-relay/sidecar.json` 必须声明 `"has_web_ui": true` 与 `ui_config`（`SIDECAR_UI_ENTRYPOINT_AUX_PANE`）并在 `main.mjs` 中接入官方 `sidecar_sdk` 的 `SidecarApp`，才能归入标准 UI 插件而非运行中任务。

14. **外部引擎回合正常结束误标「已中断」与会话卡片最近消息陈旧坑**
    - **现象**：① Antigravity 或其他外部引擎正常完成回复后，手机端会话卡片偶发显示「已中断」而非「已完成」；② 会话列表卡片底部的最近消息摘要长期停留在几小时前的旧消息，与点进去后的真实最新回复不一致。
    - **根因与解法**：
      - 此前 `routes/backends.ts` 的 `/messages` 与 SSE 载荷固定返回 `lastTurn: null`，且客户端 `ShellPage.markOutcome` 仅判断 `r.lastTurn === undefined` 而未兜底 `null`，导致 `null !== 'completed'` 被直接落入 `Marks.set(id, 'interrupted')`。现由 `AgentBackend.getLastTurnStatus?(rawId)` 与 `AntigravityBackend` 精确返回 `completed` / `interrupted`（仅显式 `abort()`）/ `error`，且客户端 `ShellPage.ets` 严格兜底 `null` / `undefined` / 空串；
      - 此前 `probeAntigravityDiskActivity` 返回内存旧 `cached.preview` 时未校验 `trMtime <= cached.mtimeMs`，且 `listSessions` 命中 `disk.preview` 后直接 `continue` 跳过了增量 `readAntigravityTranscript`，同时 `/api/sessions/previews` 跳过外部会话、客户端 `SessionList.ets` 又用 `!this.previewTextMap.has(r.id)` 禁止覆写已有缓存；现已四处同步根治：按 `mtimeMs` 判新鲜、所有置顶与前 12 条活跃会话走增量转录刷新、`/api/sessions/previews` 支持 `antigravity:*` 增量摘要，客户端收到更新的 `r.preview` 实时覆写并落盘。

15. **OpenClaw 本地接入协议选择与 JSON5 / 多冒号会话键坑**
    - **现象**：直接用裸 WebSocket 客户端连接 OpenClaw Gateway（`ws://127.0.0.1:18789`）需要完整实现 V3/V4 Ed25519 设备签名并触发人工 `openclaw devices approve` 审批；此外 `~/.openclaw/openclaw.json` 使用 JSON5 语法（带 `//` 注释、尾随逗号、无引号键名），标准 `JSON.parse` 直接报错；且 OpenClaw 会话键形如 `agent:main:main` 含多个冒号。
    - **根因与解法**：
      - `openclaw-backend.ts` 优先走官方 `openclaw acp`（ACP v1 over stdio）复用宿主机已授权设备凭据实现流式对话与免配对零摩擦接入；对无法经 ACP `session/load` 绑定的已有跨渠道会话（如 Telegram / 飞书 / 主会话）及重命名、切模型、删除、中止，自动结合官方 `openclaw gateway call <method> --params ... --json` CLI 兜底并探测 `127.0.0.1:<gateway.port>` 存活状态；
      - `openclaw-store.ts` 内置 JSON5 容错解析器读取 `~/.openclaw/openclaw.json`（支持 `OPENCLAW_STATE_DIR` 覆盖），并按 `mtimeMs:size` 缓存直读 `~/.openclaw/agents/<agentId>/sessions/sessions.json` 与 `*.jsonl` 转录，精确聚合 `toolCall`/`toolResult`、上下文窗口与累计统计；`parseSessionId('openclaw:agent:main:main')` 按首个冒号切分，无损保留含多冒号的原始会话键。

16. **跨引擎模型上下文窗口硬编码过时坑（四层实时动态解析体系）**
    - **现象**：新模型或升级后的模型（如 `Gemini 4 Neon` 实际已升级至 1M / `1,048,576` tokens）若仅靠 `context-usage.ts` 里的静态 `if/else` 规则映射，会长期停留在旧值（如 `512K`）导致手机端上下文占用百分比虚高。
    - **根因与解法**：
      - `context-usage.ts` 升级为**四层实时自更新解析体系**：① 会话/引擎原生实测权威值 `explicitWindow`（最高优先级）——对 Antigravity，`antigravity-transcript.ts` 内置零依赖选择性 Protobuf 解析器 `parseGenMetaContextWindow`，按 `db+wal mtime:size` 缓存直读 `conversations/<id>.db` 表 `gen_metadata` 最新行的字段 `3.13.2.22`（`maxContextTokens`，实测 `1,048,576`）与 `3.28`（`model`）；② 运行期各引擎动态目录注册表 `registerModelContextWindow`（已接入 Antigravity `gen_metadata`、OpenCode `/config/providers` `limit.context`、OpenClaw `openclaw.json` `contextWindow`）；③ 每日后台非阻塞静默同步公开模型能力目录 `https://models.dev/api.json` 并原子落盘 `~/.dsh/model-context-cache.json`（24h 节流、6s 超时、无网静默降级）；④ 更新至 2026 主流系列的启发式兜底规则（`gemini-4`/`neon`/`carbon`/`argon`/`hydrogen`/`gemini` -> `1,048,576`，`claude 4.6+/5` -> `1,000,000`，`gpt-5.4+`/`4.1` -> `1,000,000`）加 `usedTokens > win` 阶梯晋升；
      - 鸿蒙端 `Widgets.ets` 的 `PageLoadingState` 移除 `LoadingProgress` 外层的圆盘底色与边框，统一呈现无底色 `32vp` 纯品牌蓝原生加载动效。

17. **Node.js 默认 5 秒 `keepAliveTimeout` 导致反代隧道随机 `HTTP 502 EOF` 坑**
    - **现象**：网关前置 Caddy / Nginx / frp 反向代理时，常规 `POST /api/e2ee/rpc` 偶发在 `80~400ms` 内返回 `HTTP 502`（反代日志报错 `EOF`），频繁触发客户端 E2EE 重新握手，甚至在发消息瞬间导致投递失败。
    - **根因与解法**：Node.js `http.Server` 默认 `keepAliveTimeout` 仅 `5000ms`，远低于反代默认连接池空闲存活时间（如 Caddy `120s`）；反代复用超过 5 秒的半关 TCP 连接写入非幂等 `POST` 时立即撞上 `EOF` 并返回 `502`；现于 `gateway/src/index.ts` 显式设置 `server.keepAliveTimeout = 65_000`、`server.headersTimeout = 70_000`、`server.requestTimeout = 0`（反代侧空闲池保持 `< 60s` 即可彻底零 `EOF`），同时客户端 `E2ee.ets` 对携带 `idem` 或 `GET` 的幂等请求遇到瞬时 `502/503/504` 自动重置通道并重握手重试一次，`ApiUtil.ets` 将无体 `502/503/504` 归类为可重试的隧道瞬断提示。

18. **Antigravity 步骤间隔运行态闪断、`AcpSessionCache.running` 自锁卡「进行中」与单任务连发通知坑**
    - **现象**：复杂任务多轮工具调用期间，气泡底部运行态/耗时行反复显隐导致气泡跳变；单个任务每完成一步就弹一条推送；已完结的桌面 Antigravity 会话长期卡在「进行中」甚至偶发被 `acp-backend` 关闭回调误标「已中断」。
    - **根因与解法**：
      - ① **严禁把桌面端运行态回写进 `AcpSessionCache.running`**：`AcpSessionBackend.isRunning(rawId)` 读取的是 `this.sessions.get(rawId)?.running`（专属于 `agy acp` 子进程 `prompt()` 生命周期）；若 `AntigravityBackend.listSessions()` 把桌面 `disk.running`/`bridgeRunning` 回写进 `cache.running`，会导致 `super.isRunning()` 永久返回 `true` 形成死锁，且 `agy acp` 空闲退出时 `onClose` 会将其全部误判为 `interrupted`；
      - ② **接入桌面 `ConversationService/GetConversation` 权威 `runState` 校验**：桌面在线时，`AntigravityBackend` 的 `listSessions()`（覆盖全部置顶、疑似运行中与前 12 条活跃会话）与 `getMessages()` 直接查询短时缓存（`1.0~1.5s`）的 `GetConversation` 权威状态（`RUN_STATE_RUNNING` / `RUN_STATE_IDLE`）；回报 `RUN_STATE_IDLE` 时立即调用 `clearAntigravityLiveGrace` 与 `bridgeBus.markSessionIdle` 清除残留滞回与 Hook 提示；`bridge-bus.ts` 不再对 `PostInvocation` 续租 45s `running` 态；
      - ③ `antigravity-transcript.ts` 将 `RUNNING_HYSTERESIS_MS` 提至 `9000ms` 并新增 `18000ms` 步骤切换宽限（终态 `PLANNER_RESPONSE DONE` 立即清理过期 `bridgeLiveHints`）；`antigravity-backend.ts` 引入 `3.5s` `scheduleConfirmedDone` 静默复核与 `watchDesktopTurnCompletion` 连续 3 次空闲判定；`notify-monitor.ts` 修复 `onExternalEvent` 时间戳绕过去重缺陷、增加单会话冷却（`done` 25s / `asking` 15s）、在 `enrichRows` 禁止向运行中会话倒灌旧 `lastTurnStatus` 并在 `observeRows` 同步外部引擎完成态。

19. **Antigravity 底部残留无名 `Antigravity 会话` 孤儿条目坑**
    - **现象**：Antigravity 会话列表底部反复出现若干标题为 `Antigravity 会话` 的测试或已丢失/未标注系统条目。
    - **根因与解法**：`antigravity-transcript.ts` `readAntigravitySessionIndex()` 收紧 `isOrphanStub` 判定，剔除无标题无用户标注、归属 `default-cli-project` 且无人工标题、以及 `stepCount <= 0` 的空占位会话；对存在用户标注但标题缺失的会话自动从 `preview` 恢复可读标题；`antigravity-backend.ts` 同步过滤不在非空 `index` 中且非本机新建/运行中的 ACP 残留行。

20. **外部引擎待发送队列图片缩略图与全量离线拉取上限坑**
    - **现象**：带图消息进入外部引擎待发送队列后，客户端 `PendingBoard` 无法显示发了哪些图片和张数；拉取超长外部对话全量缓存受单页 200 条上限限制较慢。
    - **根因与解法**：`routes/backends.ts` 与 `outbox.ts` 在 `publicQueueView` / `hostImages` 中随队列项回传紧凑图片缩略图（单张 `<= 220KB`、每项最多 4 张），客户端 `ChatPage.ets` + `PendingBoard.ets` 结合本地即时缩略图缓存展示可点预览小图与张数徽标；外部 `GET /messages` 单页 `limit` 上限提升至 `500`。

21. **严格仅终结态通知校验（杜绝中间步骤误推与重复弹窗）坑**
    - **现象**：多步骤工具执行或长思考间隙，仅靠静止时间防抖仍可能误判回合结束并在单次对话中多次弹出完成通知。
    - **根因与解法**：不能仅依赖时间窗口判定完成。`antigravity-transcript.ts` 新增 `isAntigravityStructurallyComplete(rawId)`，必须同时满足四项结构化条件：（1）SQLite 零 `status=2` 运行步骤，（2）最新步骤为 `step_type=15`（`PLANNER_RESPONSE`）且 `status=3`（`DONE`），非工具步骤 `132` 或用户步骤 `14`，（3）转录 `terminalSettled === true`，（4）尾部为助手消息且正文非空、零运行中工具，并生成确定性 `turnKey = ag:<maxStepIdx>:<msgCount>:<textLen>`；`antigravity-backend.ts` 联合桌面 `GetConversation === RUN_STATE_IDLE` 与 `lastNotifiedTurnKey` 去重；`notify-monitor.ts` 与客户端 `ShellPage.ets` 移除无校验 `stoppedRunning` 兜底，统一要求结构化终结态验证后才触发通知。

22. **Windows npm 无 `.js` 后缀 CLI shim 解析与网关在途幂等合并坑**
    - **现象**：全局安装 `@deveco/deveco-code` 后，`deveco.cmd` 指向无扩展名脚本 `"%dp0%\node_modules\@deveco\deveco-code\bin\deveco"`，旧版 `parseWindowsCmdShim` 仅匹配 `.exe/.js/.mjs/.cjs` 导致网关误判 `DevEco Code` 未安装；另若客户端在首条发送仍处于在途状态时携相同 `Idempotency-Key` 重试，旧版 `recentIdemKeys` 尚未落表可能造成重复投递，且 `AntigravityBackend` 在桌面 LS 短暂繁忙时直接降级拉起 `agy acp` 会与桌面端竞争 SQLite 锁。
    - **根因与解法**：`process-util.ts` `parseWindowsCmdShim` 增补匹配 `"%_prog%" "%dp0%\<path>"` 无后缀 Node 脚本；`routes/backends.ts` 引入 `inflightIdemPromises` 合并并发同键请求并将 `recentIdemKeys` 窗口扩至 `5` 分钟；`antigravity-backend.ts` 在桌面在线且非断连失败时原地延迟 `350ms` 重试 `agentapi send-message`（20s 超时）一次，仅确认 `disconnected` 或桌面离线后才降级 `agy acp`。

23. **Cloudflare `feedback-worker` 多应用共享与回复角色字段及 MeoW `category` 长度上限坑**
    - **现象**：① 在 `feedback-worker/src/worker.ts` 异步调用 MeoW 接口推送新工单提醒时，传入较长英文分类名（如 19 字符）返回 `HTTP 400: 分类名不能超过10个字`；② 统一工单后端写库与回传的开发者回复 `author` 为 `'dev'`，客户端旧逻辑仅判断 `r.author === 'admin'` 会将开发者回复误显为「用户」。
    - **根因与解法**：MeoW `category` 严格使用不超过 10 字符的中文分类（如 `'用户反馈'`），密钥严格走 Worker Secrets；`agent-mobile` 已接入独立统一工单系统，`v3.3.3` 移除 DSH 桌面端冗余的 `FeedbackSection.tsx` 面板与 `/api/dsh-mobile/panel/feedback/*` 代理路由，鸿蒙客户端 `Feedback.ets` 显式上报与查询 `app=agent-mobile` 并在 `Feedback.ets` / `FeedbackDetailView.ets` 通过 `isDevReply()` 同时兼容 `author` / `from` 为 `dev` 与 `admin`。

24. **Antigravity 只读打开 SQLite WAL 污染空闲会话时间戳导致卡片误显「刚刚」坑**
    - **现象**：部分已结束数小时甚至数天的 Antigravity 历史会话，在手机会话列表上卡片时间反复显示为「刚刚」。
    - **根因与解法**：在 SQLite WAL 模式下，网关只读打开历史会话的 `conversations/<id>.db` 时，系统会刷新伴生 `-wal` 文件的 `mtime` 至当前时刻；此前 `antigravity-transcript.ts` 的 `probeAntigravityDiskActivity()` 与 `readAntigravityTranscript()` 无条件将 `live.walMtimeMs` 纳入 `Math.max(...)` 计算 `updatedAt`，导致旧空闲会话每次被探测都被刷成「刚刚」。现严格限定仅在 `live.running === true`（或 `effectiveRunning === true`）的真实活跃运行态才纳入 `live.walMtimeMs`，空闲会话一律使用真实转录与历史事件时间戳；客户端 `SessionList.ets` 与 `SessionTile.ets` 同步新增前台每 `30s` 刷新的 `clockMinTick` 时钟键，保证停留列表页时相对时间标签（`刚刚 -> 1 分钟前 -> ...`）自动推进。

25. **Antigravity 后台长耗时命令运行期间（`N tasks running`）手机端误判空闲看似卡住坑**
    - **现象**：桌面端 Antigravity 启动后台下载/编译命令（`run_command` 后台化，桌面端显示 `N tasks running` 与命令行图标）后，LLM 回合暂时休眠等待任务结束，导致手机端显示空闲发送箭头且完全看不出后台仍在跑什么，易被误认为卡死。
    - **根因与解法**：三重根因叠加——① 桌面 LLM 休眠等待后台任务时 `ConversationService/GetConversation` 返回 `RUN_STATE_IDLE`，此前 `antigravity-backend.ts` 无条件将 `running` 覆写为 `false`；② `antigravity-transcript.ts` 仅查询最新 8 步（`ORDER BY idx DESC LIMIT 8`）且对 `wal` 静止超过 5 分钟直接跳过 SQLite，导致步号较早的长耗时后台任务（`step_type=132, status=2`）被彻底漏检；③ `routes/backends.ts` SSE 指纹仅校验 `t.summary.length`，日志行等长刷新不会推送。现改为全表查询 `SELECT ... FROM steps WHERE status = 2`，结合 `.system_generated/tasks/task-<idx>.log` 目录与日志尾行每 `1.2s` 实时提取命令摘要与最新进度行挂入 `后台命令行` 运行态工具轨迹，`antigravity-backend.ts` 在 `lsState === 'idle'` 时尊重真实 `snap.sqliteActive === true` 保持运行态（同时确保无 `status=2` 的已结束会话依旧立即归闲不自锁），SSE 指纹纳入运行中工具尾部切片实现进度实时滚动。

26. **零依赖 E2EE 远程桌面安全边界、防误报与双线程解耦设计要点**
    - **安全默认闭环**：`state.ts` 中 `allowRemoteDesktop()` 严格默认为 `false`（仅在电脑端 DSH 设置面板显式开启「允许远程桌面」后放行，关闭瞬间立即回收采集助手），且刻意不开放远程重启电脑、强杀进程或任意 `Start-Process` 等高危系统指令，聚焦屏幕观看/操控、双向剪贴板与顶层可见窗口切换。
    - **一次预编译缓存 + 双线程解耦 + 静帧跳过**：`routes/remote-desktop.ts` 在首次启用时将原创 C# .NET 4.x 源码按内容 SHA-256 一次性编译缓存至 `~/.dsh/cache/rd-helper-<hash>.exe`（避开 PowerShell `-EncodedCommand` 现场编译慢与杀软误报，后续 `< 100ms` 秒启）；助手内部拆分独立抓帧线程与 STA 控制/剪贴板/窗口线程并按请求 `id` 并发复用，避免鼠标点击/按键被截屏编码堵塞；抓帧前先计算 `64×40` 网格 64 位 FNV-1a 像素采样哈希，静帧返回 `unchanged: true` 跳过 JPEG 编码与 Base64 传输（零流量），客户端交互期间进入 `2s` 爆发提速并在空闲 `2 分钟` 自动退出；客户端 `RemoteDesktopView.ets` 叠绘矢量光标采用离散直设坐标（严禁无界 `animateTo` 触发 LTPO 提频），横屏全屏退出与 `aboutToDisappear` 双重兜底恢复窗口方向与系统栏。

27. **Clash/Mihomo 虚拟 TUN IPv6 ULA 污染配对入口与跨境公网隧道瞬时 `HTTP 502` 配对失败坑**
    - **现象**：桌面端开启 Clash Verge / Mihomo TUN 时，网关 `lanAddresses()` 仅过滤了 IPv4 `198.18.0.0/15` 与 IPv6 `fe80`，漏放了虚拟网卡的 ULA 私有 IPv6 地址（如 `fdfe:dcba:9876::1`），导致其占用二维码备选通道槽位并拖慢首次配对探测；另在跨境高延迟时段自建 `frpc` 隧道发生 1~2 秒重连窗口或握手耗时长于 `4s` 时，客户端 `Pairing.ets` 命中 `HTTP 502` 或连接超时后立即宣告全部通道失败。
    - **根因与解法**：`gateway/src/http-util.ts` 的 `lanAddresses()` 升级为按网卡名剔除代理 TUN 与本机虚拟交换机（`Meta` / `Mihomo` / `Clash` / `sing-box` / `vEthernet (WSL|Default Switch|NAT)` / `VMware` / `VirtualBox`），并过滤全部非全局 IPv6（`fe80::/10`、`fc00::/7` ULA、`ff00::/8` 组播及 `::`）；客户端 `Pairing.ets` 将公网 `https://` 通道连接超时放宽至 `8000ms`、读超时放宽至 `10000ms`，并在 `claimAny`、`info` 与 `requestRemotePair` 命中瞬时 `502/503/504/530` 或超时/断流后自动退避 `1500ms` 重试一次（因 502 未抵达桌面网关，6 位一次性配对码不会被误消耗）。另若使用 PowerShell 修改 `frpc.toml`，严禁使用会写入 UTF-8 BOM 的 `Set-Content -Encoding UTF8`（Go TOML 解析器会拒认），必须无 BOM 写入并经 `frpc verify` 校验。

28. **历史重装残留僵尸 `pushTargets` 引发单回合多次串行推送与配额浪费坑**
    - **现象**：单次对话回合完成时，网关日志连续打印多条间隔 ~1 秒的 `push sent` 记录，拖慢异步推送且成倍消耗中继每日配额。
    - **根因与解法**：测试期反复卸载重装客户端会更换 `installId` 与华为 Push Token，旧条目长期滞留在 `dsh-mobile.json` 的 `pushTargets` 数组中（旧上限 16 条且无过期淘汰），`NotifyMonitor.dispatchPush()` 逐条串行 `await postToRelay` 且仅在收到 `invalid_token` 时清理。现由 `state.ts` 将 `pushTargets` 按 `deviceId` 与 `pushToken` 双重去重、自动剔除超过 30 天的僵尸记录并收紧上限至 8 条；`notify-monitor.ts` 改为 `Promise.allSettled` 并行投递、在推送日志记录 8 位短 `dev=` 标识便于溯源，并在中继返回 `invalid_token` / `invalid_relay_secret` / `bad_token` / `missing_relay_secret` 或 HTTP `401/403/410` 时立即自动移除失效目标。

29. **局域网扫码配对丢失 `publicUrl` 且家用宽带裸 IPv6 劫持公网入口导致切蜂窝后公网连不上坑（FB-261202-3775）**
    - **现象**：手机在家庭 Wi-Fi 下扫码或粘贴连接令牌配对成功，切到蜂窝移动网络后所有 E2EE 握手与接口请求全部 `Operation timeout`，诊断日志显示 `rebase wan=http://[2409:...]:8901 lan=http://192.168.1.5:8901`（真正的 `https://` 公网隧道地址未被保存）。
    - **根因与解法**：三重缺陷叠加——① 网关 `index.ts` 的 `/api/pair/claim`、`/api/pair/remote/poll` 与 `/api/info` 均未回传 `publicUrl`，却把本机全局 IPv6 放进 `lan[]`；② 客户端 `PairPage.ets` 配对命中局域网时丢弃了二维码里自带的 `https://` 备选地址；③ `Machines.ets` `mergeUrlsInto()` 扫描 `lan[]` 寻找首个 `!isLanUrl(u)` 写入 `target.wan`，而中国宽带运营商分配的全局 IPv6（`2408:/2409:/240e:`）不命中 `fe80/fc/fd` 被误判为公网地址并劫持了 `wan`，但家用路由器/光猫默认开启 IPv6 SPI 防火墙丢弃一切入站 8901 连接。现由网关在 `/api/pair/claim`、`/api/pair/remote/poll`、`/api/info` 统一回传 `publicUrl` 并在 `claimLan` 剔除裸 IPv6（同时尾附 `tunnelUrl` 向下兼容 `<= 3.3.0` 旧客户端）；客户端 `ApiUtil.ets` 新增 `isRawIpv6Url()`，`Machines.ets` 按 `wanPriority`（`HTTPS=3 > 公网域名/IPv4=2 > 裸 IPv6=1 > 局域网=0`）合并地址且严禁从 `lan[]` 提拔裸 IPv6 冒充公网入口；`PairPage.ets` 优先保存 `res.publicUrl` 或二维码中的 `https://` 地址；`Index.ets` `syncHostMeta()` 结合 `DeviceApi.info()` 与 `ApiTransport.updateWanBase()` 在每次连通 `/api/info` 时自动自愈已配对设备的 `wan`，`ApiTransport.poke()` 切回公网同步刷新 `linkMode`。

30. **Antigravity 任务完成后底部永久残留「正在桌面端处理你的消息…」幽灵思考气泡坑（`v3.3.2`）**
    - **现象**：Antigravity 桌面直连会话任务早已完成（输入框显示发送箭头、已出最终回复），但最终回复下方仍永久挂着一条空的助手思考气泡（`思考过程 · 12 字 · 正在桌面端处理你的消息…`），即使多次退出重进聊天仍无法消除。
    - **根因与解法**：双端叠加缺陷——① 网关 `antigravity-backend.ts` 在手机发消息等待落盘期间人为在末尾合成了一条虚假助手气泡（`thinking: '正在桌面端处理你的消息…'`）将 `seq` 临时抬高 1 位（且 `phoneTurnBuffer` 仅在 `!running` 时才整体清空，运行中已落盘条目易滑出窗口再次复活）；② 客户端 `ChatHelpers.ets` `mergeMessageList()` 与 `ChatPage.ets` `load()`/`refreshSoft()`/`pollOnce()`/SSE 更新只做按 `seq` 覆盖与追加、从不截断超出服务端权威尾号的超尾残留，导致本地持有 >60 条缓存时即便重新拉取 `limit=60`，`seq = N+1` 的占位气泡仍被保留并反复写回 `ChatCache`，且 `pollOnce(?since=N)` 永远收到空数组。现彻底根治：① `antigravity-backend.ts` 移除虚假桌面占位助手气泡（`running=true` 且尾条为 user 时客户端原生 `TypingBubble` 已自动展示），`antigravity-backend.ts` 与 `openclaw-backend.ts` 对 `phoneTurnBuffer` 改为每次读取即时淘汰已匹配（剥离图片尾标比对）、已被更晚落盘回合超越或超时的条目；② `routes/backends.ts` 与 `routes/sessions.ts` 在所有 `/messages` 与 SSE `event: update` 中统一回传权威 `lastSeq`（精准区分 DSH 非连续 `seq` 与外部引擎连续 `seq`）；③ 客户端 `ChatHelpers.ets` 与 `ChatPage.ets` 新增 `trimMessagesAfterSeq()` 与 `stripStaleDesktopPlaceholders()`，在冷启读缓存、`load()`、`refreshSoft()`、`pollOnce()` 与 SSE 全链路按权威 `lastSeq` 裁剪超尾残留并清理非运行态占位气泡，已污染的本地会话首次进入即可原地自愈。

31. **DSH 桌面控制面板在线自更新：`connection.fetch` 同路径重复注册与 `dsh.cmd` Electron 启动参数坑（`v3.4.4`）**
    - **现象**：① 在 `panel.ts` 中对同一 `path` 分别注册 `GET` 与 `POST` 两条路由时，DSH 宿主日志报错 `exact Fetch route "/api/dsh-mobile/panel/self-update" is already registered`，导致第二条 POST 路由静默失效；② `dsh.cmd` 并非普通 npm Node shim，其内部通过 `ELECTRON_RUN_AS_NODE=1` 拉起 `"DeepSeek Harness.exe" --expose-internals <app.asar>/dsh/node_modules/@deepseek-ai/dsh-desktop-host/lib/cli.js`，若走会剥离 `ELECTRON_RUN_AS_NODE` 的 `spawnCli` 将无法执行。
    - **根因与解法**：① DSH `connection.fetch.register()` 按精确路径去重，读/写路由必须拆成独立路径（`GET /api/dsh-mobile/panel/self-update` 检查、`POST /api/dsh-mobile/panel/self-update/run` 执行更新）；② 新增 `gateway/src/self-update.ts`（`PluginSelfUpdater`），优先直接调用宿主 `process.execPath` + `--expose-internals <resourcesPath>/app.asar/.../cli.js` 并显式保留 `ELECTRON_RUN_AS_NODE=1`（`shell: false`、`windowsHide: true`），并行探测 npmmirror / npm / GitHub Releases（支持正式版 `stable` 与开发版 `dev` 切换，回退镜像通过 `--registry=https://registry.npmmirror.com` 参数传入），对白名单版本号与配置集名做正则校验，并对本地开发软链（`link:` / `file:` / 非 `.pnpm` Junction）强制只读保护防止误覆盖源码。

32. **开发者工单台全链路自检灯板与零误报故障横幅（`v3.4.2`）**
    - **约定**：云端工单台 `/api/bootstrap` 同步返回 `health: DeskSystemHealth`（由 NAS `feedback_cli.py doctor` / `pull` 心跳、云端 5 分钟同步状态与本机 AGY Worker 卡单检测联合计算）。客户端 `DeskModels.ets` 与 `DeskTabPage.ets` 仅在 `health.overall === 'error'` 时在列表顶部亮起红色故障横幅（电脑正常关机导致 Worker 离线绝不报红），点击直达「更多」底部面板内的绿色/红色全链路自检灯板，展示各通道细项、具体报错与 NAS/云端最近上报时间。

33. **阔折叠双端工单台统一与 QQ 群精简更新播报（`v3.4.3`）**
    - **架构与交互**：`DeskDetailPage.ets` 拆分为可内嵌复用的 `DeskDetailView`（按 `detailKey` 响应切换）与薄路由包装 `DeskDetailPage`。`DeskTabPage.ets` 按 `winWidthVp >= 600` 在阔折叠横屏/展开态或平板上自动切换为左侧列表（`38%`, `276~360vp`）+ 右侧内嵌 `DeskDetailView` 真双栏主从布局（内嵌态底部拇指栏自动预留底部浮胶囊避让高度 `Math.max(82, bottomInset + 76)` 并提供收起/展开左栏按钮），与 Web 端 `desk.juo.de5.net` 保持 100% 统一；同步接入云端 `/api/qq/announce` 与 `/api/github/issues/:num/accept` 联动的 QQ 群简化版更新播报，自动去除 AGY 技术报告中的文件名/Token/日志并清理 `file:///` 死链。

34. **网关插件 `cordis.patch.yml` / `lib/client.js` 包名错位与缺失 `dsh-client-ui-slots` 导致升级后无法启用坑（#31 / `v3.4.6`）**
    - **现象**：用户从 `3.2.0` 升级至 `3.4.4`/`3.4.5` 后 DSH 启用失败，报错 `ERR_MODULE_NOT_FOUND: Cannot find package 'agent-mobile-gateway'`。
    - **根因与解法**：① `gateway/cordis.patch.yml` 残留旧内部名 `id: mobile` 与 `name: 'agent-mobile-gateway'`，同步发布至 `dsh-mobile-connect` 时覆盖了 `3.2.0`~`3.4.0` 使用的 `id: mobile-connect` + `name: 'dsh-mobile-connect'`；② `gateway/tsdown.config.ts` 硬编码 `PLUGIN_ID = 'agent-mobile-gateway'`，致使 `lib/client.js` 首行向 `window.__ModuleLoader__.load` 注册错位 ID；③ `gateway/package.json` 的 `dsh.client.inject` 漏声明 `@deepseek-ai/dsh-client-ui-slots`（而 `src/client/index.ts` 显式调用 `ctx.slots.inject(...)`）。现已将 `gateway/package.json` 包名统一为 `dsh-mobile-connect` 并补齐 `@deepseek-ai/dsh-client-ui-slots`，`gateway/cordis.patch.yml` 恢复 `id: mobile-connect` 与 `name: 'dsh-mobile-connect'`（兼容 `3.2.0` 原配置平滑升级），`gateway/tsdown.config.ts` 改为直读 `package.json` 的 `name`，`routes/host-extras.ts` 扩展 `isSelfMobilePlugin` 保护 `dsh-mobile-connect`/`mobile-connect`，并在 `scripts/push-dev.ps1` 与 `agy_worker/release_manager.py` 增加发版前置一致性校验。

35. **ZCode 原生接入协议（ZCode Protocol）严格无 `jsonrpc` 键、服务端反向回调超时与 Hooks 结构差异坑（`v3.4.7`）**
    - **现象与实测深坑**：
      1. Windows 端 ZCode Desktop 默认不把 `zcode` 加入 `PATH`，核心运行时为 `<ZCode安装目录>/resources/glm/zcode.cjs`（需支持环境变量 `ZCODE_CLI_PATH`/`ZCODE_APP_DIR`、常见安装目录及 Windows 卸载注册表自动发现）；
      2. ZCode 原生 `app-server --surface desktop` 采用纯 NDJSON over stdio，但其 Zod 严格校验**严禁包含 `"jsonrpc": "2.0"` 字段**（传入即报 `-32600 Unrecognized key: "jsonrpc"`），请求必须严格发送 `{ id, method, params }`；
      3. 独立拉起 `app-server` 时初始 `modelCatalog` 为空，必须由客户端读取 `~/.zcode/v2/config.json` 主动下发 `workspace/updateProviderRegistry`；且模型条目中的 `reasoning` 字段为复杂对象而非布尔值，省略 `reasoning` 即可由 ZCode 自动推导精确思考档位（如 `GLM-5.3` / `GLM-5.3-Flash` 的 `low/high/max`、`GLM-5-Turbo` 的 `enabled/disabled`）；
      4. `session/create` 与 `session/send` 期间服务端会反向发起 `session/requestRuntimePreferences`（不回复将阻塞 15s 报 `-32022` 超时），对 Start Plan 模型（`builtin:bigmodel-start-plan` / `builtin:zai-start-plan`）在请求前还会回调 `interaction/requestProviderRuntimeHeaders`（回复 `{ headersApplied: false }` 会直接以 `Provider runtime headers were not applied` 失败）；
      5. `session/create` 返回的会话 ID 位于 `result.session.sessionId`，`session/fork` 返回 `result.forkedSessionId`，`turn.failed` 的 `payload.error` 为嵌套对象 `{ code, message, detail, attribution }` 而非字符串；
      6. `~/.zcode/cli/config.json` 的 Hooks 结构与 Claude/Codex 不同，必须嵌套在 `hooks: { enabled: true, events: { SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, PostToolUseFailure, Stop } }` 下且每条命令使用 `timeoutMs`。
    - **解法**：新增 `gateway/src/backends/zcode-store.ts`（跨平台运行时发现、v2 提供商安全解析与只读双 SQLite `db.sqlite` + `tasks-index.sqlite` 历史/上下文/统计回读）、`gateway/src/backends/zcode-backend.ts`（常驻 `app-server --surface desktop` 守护与全部反向回调即时应答，含 `session/requestRuntimePreferences`、`interaction/requestProviderRuntimeHeaders`、`interaction/requestOfficialMcpAuthHeaders` 及权限/提问卡片），并在 `bridge/plugin-manager.ts` 新增 `mergeZCodeHooksBlock` 无损合并 ZCode 配套 Hook。

36. **Windows 首次安装插件提示找不到 `dsh` 命令坑（`v3.4.8`）**
    - **现象**：部分 Windows 用户安装 DSH 桌面端后，系统 `PATH` 未包含 `<DSH安装目录>\resources\runtime\cli\bin`（或终端未重启刷新环境变量、管理员与普通用户环境变量上下文不一致），直接运行 `dsh plugin --profile desktop add dsh-mobile-connect` 会报 `无法将“dsh”项识别为 cmdlet、函数、脚本文件或可运行程序的名称`。
    - **根因与解法**：① 鸿蒙端 `PairPage.ets` 将第 1 步主命令升级为 `dsh plugin --profile desktop add dsh-mobile-connect@latest`，Windows 终端指引切换为 PowerShell / DSH 内置终端，并在独立 `0x0` 锚点挂载「安装命令兜底与加速」半模态（`installHelpSheet`）：提供严格兼容 Windows PowerShell 5.1/7 的 3 级自动寻址命令（运行中 `DeepSeek Harness` 进程 -> `%LOCALAPPDATA%\Programs` / `%ProgramFiles%` -> 卸载注册表 `InstallLocation`/`DisplayIcon`，支持官方源与 `npmmirror` 国内镜像）、幂等去重修复用户 `PATH` 命令、macOS 自动寻址命令及镜像加速命令；② 桌面端网关 `self-update.ts` 在生成 `manualCommand` 时检测 `dsh` 是否在 `PATH` 中，缺失时自动输出带绝对路径的 `& "<dsh.cmd>" plugin ...`（macOS/Linux 输出 `"<dsh>" plugin ...`），避免手动兜底命令同样报找不到 `dsh`。

37. **官方 DeepSeek Harness `v0.3.0-rc.1` 插件引擎拦截、React 19、模型目录迁移、`resolveAgent` 联合返回与可选 SQLite 持久化坑（`v3.5.3`）**
    - **现象与 6 处破坏性变更**：
      1. **引擎版本强拦截**：DSH `0.3.0-rc.1` 的 `plugin-compatibility.ts` 通过 `semver.satisfies(runtimeVersion, range, { includePrerelease: true })` 校验插件 `engines.dsh`，旧范围 `^0.2.1-rc.1` 会直接判定 `incompatible-version` 并自动禁用插件行；
      2. **客户端运行环境升至 React 19.3**：DSH `0.3.0` 彻底放弃 React 18 并向浏览器模块表提供 React 19.3，插件必须保持 `react` / `react/jsx-runtime` / `react-dom` 外部化且不得使用 React 18 已移除 API，同时 `peerDependencies.react` 需放宽至 `^18.2.0 || ^19.0.0`；
      3. **`modelCatalog` 从 `SessionController` 移至 `ModelController`**：DSH `0.3.0` 将模型目录独立为新 Cordis 服务 `ctx.modelController.catalog()`（`models` Remote namespace），返回 `{ default, routableProviders, groups, failures }`（不再带单会话 `current` 与布尔 `routable`），`sessionController.modelCatalog` 已移除；
      4. **`sessionController.resolveAgent(sid)` 返回联合包装对象**：DSH `0.3.0` 返回 `{ agent: Agent } | { error: ApiSessionAgentError }` 而非裸 `Agent`，若直接透传给 `planMode` / `goals` / `agentTeams` / `permissionPresets` 会在冷会话唤醒时崩溃；
      5. **`sessionProjections.snapshot()` 已弃用**：`0.3.0` 改为首选 `sessionProjections.getProjections(live)`；另 `workspaceController` 的 `archiveSession` / `unarchiveSession` / `pinSession` / `unpinSession` 统一接受 `{ sessionId }` 对象入参；
      6. **可选 SQLite 会话持久化无磁盘 `.jsonl.zstd` 文件**：用户启用 `@deepseek-ai/dsh-session-persistence-sqlite` 后不再生成 `session.v4.jsonl.zstd`，直接按文件读取会报 404。
    - **解法**：① `gateway/package.json` 将 `engines.dsh` 扩展为 `^0.2.1-rc.1 || ^0.3.0-alpha.1`、`peerDependencies.react` 扩展为 `^18.2.0 || ^19.0.0`（同步在 `scripts/push-dev.ps1` 自动同步两项字段至 `-dev` 发布仓避免漂移）；② `gateway/src/projections.ts` 新增 `readSessionProjections()`（优先 `getProjections` 回退 `snapshot`）并升级 `normalizeCatalog(raw, sessionCurrent?)` 兼容 `default` / `routableProviders` 与单会话当前模型叠加；③ `gateway/src/transcript.ts` 抽离 `foldEventObject()` 并新增 `historyOfEvents()` / `teamOfEvents()` / `rawEventsJsonl()` 及 `session.v5.jsonl.zstd` 候选探测；④ `gateway/src/routes/sessions.ts` 落地 `unwrapResolvedAgent()`、`GET /api/models` 优先调 `modelController.catalog()` 并回退 `ctl.modelCatalog`、统一修复 `workspaceController` 对象入参，并在消息历史、SSE 实时流、列表预览、团队看板与 ZIP/Markdown 导出全链路接入 `sessionController.events()` 反向分页回退（`notify-monitor.ts` 同步补齐无盘 JSONL 时的异步回合检查），实现 DSH `0.2.x` 与 `0.3.0-rc.1+` 零感知双向兼容。

38. **官方 DeepSeek Harness `v0.4.0-rc.1` `engines.dsh` 次版本拦截、投影错误联合体、排队带图编辑限制与 `continued` 限时提问作答坑（#745）**
    - **现象**：用户升级桌面端 DeepSeek Harness 至 `0.4.0-rc.1` 后，`dsh-mobile-connect` 插件在启动期被 DSH 宿主 `@deepseek-ai/dsh-app-boot`（`plugin-compatibility.ts`）判定为 `incompatible-version` 并跳过加载（`skippedBundles`），端口 `8901` 未启动、桌面设置页 `Agent Mobile` 入口消失，运行 `dsh plugin --profile desktop add dsh-mobile-connect` 也被版本门禁直接拒绝；此外 DSH `0.4.0` 在 `sessionController.updateQueue(edit)` 中禁止携带非 `text` 块（抛 `QUEUE_EDIT_NON_TEXT`，且排队图片已转为 `sha256` 持久化 `attachment` 引用），`sessionProjections.getProjections()` 在投影单元异常时返回 `{ error }` 联合体。
    - **根因与解法**：① `gateway/package.json` 原 `engines.dsh` 为 `^0.2.1-rc.1 || ^0.3.0-alpha.1`（按 SemVer `0.x` caret 规则上界为 `<0.4.0-0`），现扩展为 `^0.2.1-rc.1 || ^0.3.0-alpha.1 || ^0.4.0-alpha.1`（`scripts/push-dev.ps1` 自动同步该字段至 `-dev` 发布仓），同时覆盖 `0.2.x`、`0.3.x` 与 `0.4.x` 全系预发布与正式版；② `gateway/src/projections.ts` 加固 `readSessionProjections()`，识别 `{ error }` 无 `values` 联合返回并安全降级为 `undefined`；③ `gateway/src/outbox.ts` 与 `gateway/src/routes/sessions.ts` 新增 `extractQueuedImagePayload()`、`rehydrateQueueContentForPrompt()` 与 `hostEditQueueItem()`，从持久化附件库回读排队图片元数据/字节并在命中 `QUEUE_EDIT_NON_TEXT` 时按原序无损重建队列（同步修复 `GET /queue-image` 与 `POST /queue/reorder` 对持久化附件引用的兼容），同时在 `POST /questions/answer` 增补 `userQuestions.answer()` 回退以支持 `continued` 限时提问作答，并新增 `gateway/test/dsh-compat.test.ts` 锁定全套契约。

---

## 6. 日常开发、模拟器真机验收与发版 SOP

### 6.1 编译与重启电脑端网关
```powershell
Set-Location "D:\project\agent-mobile\gateway"
npm run typecheck
npm run build
powershell -ExecutionPolicy Bypass -File "D:\project\agent-mobile\scripts\restart-now.ps1"
```

### 6.2 编译鸿蒙客户端 HAP 并装机验收
每次涉及 UI、动效或客户端逻辑修改，**必须**安装到鸿蒙模拟器（`127.0.0.1:5555`）抓屏核验视觉效果，并确认 `hilog` 零崩溃：

```powershell
Set-Location "D:\project\agent-mobile\app-shell"
$env:DEVECO_SDK_HOME = "D:\software\DevEco Studio\sdk"
& "D:\software\DevEco Studio\tools\hvigor\bin\hvigorw.bat" assembleHap --mode module -p module=entry@default -p product=dev -p buildMode=debug --no-daemon

$hdc = "D:\software\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
$hap = "D:\project\agent-mobile\app-shell\entry\build\dev\outputs\default\entry-default-signed.hap"
& $hdc -t 127.0.0.1:5555 install -r $hap
& $hdc -t 127.0.0.1:5555 shell "aa force-stop com.agent.mobile"
& $hdc -t 127.0.0.1:5555 shell "aa start -a EntryAbility -b com.agent.mobile"

# 校验零运行时异常（输出行数必须为 0）
& $hdc -t 127.0.0.1:5555 shell "hilog -x" | Select-String -Pattern "com\.agent\.mobile.*(JsError|CppCrash|FATAL|TypeError|ReferenceError)"
```

### 6.3 版本号规则与四仓发版红线
1. **版本号对齐**：`app-shell/AppScope/app.json5`（`versionName` 与 `versionCode = major * 1000000 + minor * 1000 + patch`）、`gateway/package.json`（`version`）、`gateway/src/state.ts`（`VERSION`）以及 `app-shell/entry/src/main/ets/common/Changelog.ets` 顶部的版本说明必须严格保持一致。
2. **日常开发版自动双推（`patch > 0`，`channel: 'dev'`）**：
   - 每次改动经模拟器验收无误后，统一递增第三位补丁号（如 `3.2.2 -> 3.2.3`），运行 `scripts/push-dev.ps1`（若已手动改好版本号并编好包则加 `-SkipBump`）自动完成脱敏扫描（拦截密钥、本机用户名路径与 Emoji）并同步推送至两个公开开发子仓：
     - App 与网关源码开发仓：`hyfdracula/dsh-mobile-dev`（附签名 `.hap` Release 资产与 SHA-256）
     - 网关插件构建产物开发仓：`hyfdracula/dsh-mobile-connect-dev`（附 `.tgz` Release 资产，不发 npm）
3. **正式主仓与 npm 禁令（`patch === 0`，`channel: 'release'`）**：
   - **除非用户明确下达发布中/大正式版（如 `3.3.0`）的指令**，任何 Agent 严禁触碰正式主仓 `hyfdracula/dsh-mobile`、`hyfdracula/dsh-mobile-connect` 或执行 `npm publish`。
   - **严禁在桌面存放或复制任何 `.hap` 安装包**（临时上传文件统一走系统临时目录并在脚本内清理）。

### 6.4 常驻文档同步义务（每次完成任务必做）
每完成一项功能迭代、问题修复或架构改造任务，在执行 `push-dev.ps1` 或收尾交付前，**必须**完成以下文档维护闭环：
1. 更新 `docs/DEVELOPMENT.md`：同步最新模块职责、协议/UI 约定变更，并将本次新排查出的根因与避坑准则追加至第 5 节避坑录；
2. 更新 `HANDOFF.md`：记录最新版本号、提交 SHA、安装包体积与 SHA-256 及改动摘要；
3. 如本次任务变更了全项目工程红线、构建命令或发版流程，同步更新根目录 `AGENTS.md` 与 `CLAUDE.md`；
4. 所有同步至公开开发仓的文档同样严守零 Emoji、零密钥、零本机用户路径铁律。

### 6.5 会话首页统一控制面板与顶栏精简（SessionControlPanel，合入社区 PR #2 并精修）
- 原列表顶部引擎筛选胶囊条、左上角工作区胶囊与原顶栏分组视图弹层（已移除旧 `SessionViewMenu.ets`）统一整合为 `view/session/SessionControlPanel.ets`，由顶栏 `ic_group` 圆钮（`session_header_panel_btn`，搜索按钮左侧）点击打开；面板与 `UnifiedPopupCard` 保持完全一致的原生液态玻璃透明底色（`hdsOn ? Color.Transparent : Tokens.surface`，宽 `268vp`），顶部包含三个居中页签：智能体引擎（非归档且已启用引擎 >= 2 时显示）、选择工作区、分组排序。
- 筛选态可见性保护：当存在工作区或智能体引擎激活筛选时，顶栏 `ic_group` 图标自动着品牌色 `Tokens.accent`，同时列表顶部显示一行与归档提示条风格一致的轻量「当前筛选：... / 清除筛选」横幅（无筛选时零占位）。
- 顶栏「切换电脑」入口移至最左侧并扩展为胶囊（`session_header_dev_btn`）：保留 `ic_pc` 图标并用其颜色直接表达链路状态（局域网绿 / 公网蓝 / 离线红，移除状态小圆点），主标题显示当前电脑名（`15vp` Medium，窄屏文本限宽 `108vp` / 胶囊限宽 `182vp` 并设 `.clip(true)` 确保右侧下拉箭头永不溢出），副标题为 `9vp` 连接状态文字，点击从左侧展开选择电脑菜单并互斥关闭控制面板。
- 顶栏远程桌面按钮（`session_header_rd_btn`）按 `/api/info` 的 `remoteDesktop` 能力字段显隐，并在进首页、切电脑、回前台、离线重连恢复在线（`onOnlineChange` / `onSharedSessions`）时自动刷新，严格以 `machineEpoch` + `scope` 隔离防串机。

### 6.6 官方免费纯文本云通道（`cloud-relay/` + `gateway/src/cloud-relay.ts` + 客户端适配）
- **定位与隐私红线**：让未自建域名/隧道的免费用户实现「开箱即用、零配置远程连回电脑」，同时通过严格禁图与额度硬上限保护 2C2G2M 轻量云主机（默认域名 `relay.agentmobile.top`）不超频、不超额扣费。
- **零明文盲转发架构**：
  1. `cloud-relay/` 仅放行配对接口（`/api/pair/*`）、`/api/info` 与 `Noise_IK` 端到端加密信封（`/api/e2ee/handshake`、`/api/e2ee/rpc`），显式拒绝明文业务路由、明文 SSE 流（`/api/sessions/*/stream`）及一切媒体/二进制路径（`/api/attachments/*`、`/api/rd/*`、`/api/sessions/*/outbox`、`/api/sessions/*/fs/raw`、`/api/sessions/*/fs/upload`、`/api/sessions/*/export`、`/api/web-console/*`、`/api/loopback/*`、`/api/bridge/*`）；云端不保存密钥、不接触明文消息。
  2. 桌面网关首次启动自动生成 32 字节 `cloudRelaySecret` 落盘 `dsh-mobile.json`，通过 Node 22+/24+ 原生 `WebSocket` 主动出站连至 `wss://relay.agentmobile.top/tunnel`，云端 SQLite WAL 仅存 `SHA-256(secret)` 做 TOFU 绑定防抢注 `hostId`。
  3. **自建外网自动让位**：仅在 `allowRemote === true && customPublicUrl === '' && cloudRelayEnabled === true` 时建立出站连接；用户一旦填写自己的公网地址（Cloudflare Tunnel / 自建 frp）或关闭开关，网关立即断开免费云通道，零干扰、零占用公共额度。
- **三层禁图与额度边界**（面向 2C2G2M / 100 GiB 月套餐）：
  - **边缘层（Caddy + `cloud-relay`）**：单请求上限 `96 KiB`（超限直返 `413 FREE_RELAY_MEDIA_BLOCKED`）、单响应上限 `512 KiB`；东八区单台电脑默认 **`15 MiB/天`**、**`150 MiB/月`**、**`2,400 次请求/天`**、`45 次/分钟`（单 IP `60 次/分钟`），全站并发上限 `500 台`、全站月度总流量硬熔断 **`80 GiB`**（留足 20 GiB 安全余量，达标返回 `503 RELAY_GLOBAL_BUDGET_REACHED`）。
  - **网关层（`gateway/src/cloud-relay.ts`、`index.ts`、`routes/sessions.ts`、`routes/backends.ts`）**：出站隧道注入内部标记头 `x-agentmobile-relay: free-text-only` 并穿透 `dispatchInternal` 进入 E2EE 内部路由，对免费云通道请求自动拦截携带图片/文件的发送（`403 FREE_RELAY_MEDIA_BLOCKED`）、拦截远程桌面/文件上传/日志导出/附件下载，并在 `/api/info` 声明 `images: false`、`files: false`、`remoteDesktop: false` 与实时 `cloudRelay` 额度快照；`/api/attachments/sign` 静默返回空列表。
  - **客户端层（`ApiTransport.ets`、`ApiUtil.ets`、`SessionHeaderBar.ets`、`ComposerPlusMenu.ets`、`ChatPage.ets`、`MessageImages.ets`、`ConnectPanel.ets`）**：从 URL 与 `x-agentmobile-relay` / `x-agentmobile-relay-quota` 响应头实时感知免费云通道与剩余额度；顶栏展示「免费云 · 加密」，`+` 菜单图片/拍照/文件按钮自动置灰提示，发消息前置拦截已带附件草稿，原图占位区改为「免费云通道不加载图片 · 局域网可查看」，聊天轮询空闲态仅拉新消息（`since = lastSeq`、`8s` 间隔，运行中 `1.6s`、首屏分页 `30` 条）大幅延长免费额度；「连接与设备」新增单条圆角卡片展示实时日/月用量。
  - **防踩坑提示**：严禁在 `cloud-relay` 中开放未加密的 SSE 流或将 `Tokens.okBg`（不存在，应使用 `Tokens.doneBg` / `Tokens.doneInk`）引入 ArkTS UI；在免费云通道下 `ChatPage.ets` 必须把 `HTTP 429` 和 `请求受限` 归入 `isHardReject`，避免额度耗尽或禁图拦截时重复触发回包对账请求。
