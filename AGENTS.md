# AGENTS.md — Agent Mobile 项目工程总纲

欢迎接手 **Agent Mobile**（应用名：`Agent远程控制台`，包名：`com.agent.mobile`，协议：`Apache-2.0`）。在修改任何代码前，请先通读本页守则；涉及具体模块设计、物理动效曲线或疑难杂症时，请查阅完整开发文档 [docs/DEVELOPMENT.md](./docs/DEVELOPMENT.md) 与近期版本进度 [HANDOFF.md](./HANDOFF.md)。

---

## 1. 项目一句话概览

**Agent Mobile** 由三部分组成：
1. **`app-shell/`（HarmonyOS 6 / API 26 ArkTS 客户端）**：面向手机与折叠屏的原生远程控制中心，支持局域网 SSE 直连与公网 `Noise_IK`（X25519 + ChaCha20-Poly1305）端到端加密通道。
2. **`gateway/`（桌面端网关插件 `dsh-mobile-connect`）**：运行在 DeepSeek Harness（端口 `8901`）内的 Cordis 插件，统一桥接 **DSH、Antigravity、Codex、Claude Code、OpenCode、OpenClaw、DevEco Code、ZCode** 及任意**自定义 ACP 智能体**，提供本地回环 Bridge 总线（`/api/bridge/*`）、实时任务步骤与上下文窗口统计、工作区文件/Git/终端访问与 HMS Push 通知触发。
3. **`feedback-worker/`（Cloudflare Worker + D1 + R2）**：在线问题反馈服务与隐私安全的华为 Push Kit 推送中继。

---

## 2. 不可违背的工程与视觉铁律

1. **全局零 Emoji 禁令**：源码、UI 文案、注释、日志、Git 提交、Release 说明与回复中**严禁包含任何 Emoji 或装饰性符号（`U+2600..U+27BF` 及代理对）**；图标统一使用 `SymbolGlyph` 或 `ic_*.svg` 矢量资源。
2. **双皮肤与高审美一致性（`Mat.ets` / `Tokens.ets`）**：
   - 所有组件必须同时适配 `hdsOn = true`（沉浸光感液态玻璃）与 `hdsOn = false`（经典实色高对比）以及深浅色模式（深色底 `#0A0C10` / 浅色底 `#E9EDF4`）。
   - **HarmonyOS 6 材质白名单**：`systemMaterial(ImmersiveMaterial)` 仅在 `titleBar`、`TabBar`、`bindPopup`、`bindSheet` 内生效；页面正文上方的悬浮层（输入框、任务步骤卡、待发抽屉、沉底键）必须使用 `.backgroundEffect(Mat.glassEffect(...))` 或 `Mat.composerGlassEffect(...)`。
   - 设置与管理全层级子页统一采用**独立单条圆角卡片**（`rRow = 16vp`、`space = 9vp`、零组内分割线、左侧纯品牌蓝无底块 `CardIcon` 随卡片距离波纹同步 `180°` 弹簧旋入，异步加载列表采用顶部即入 + 数据到达动态延时波纹绽放的双段入场）；多选一设置统一用 `PopupPicker` 锚点下拉卡；输入框独占 25 组合（5 套多色方案 × 5 种流体动效）纯 ArkUI GPU 思考流光（严禁挂 `pointLight`/`pressShadow` 甜甜圈点击光效）。
3. **物理弹簧与聊天底部耦合铁律（`Motion.ets` / `ChatPage.ets`）**：
   - 全站空间弹性动效统一收口至 `Motion.unifiedElastic = curves.springMotion(0.44, 0.82)`，支持「灵动 / 经典」双档零重启切换。
   - **键盘与气泡无限次物理耦合**：`ChatPage` 的 `List` 底部占位固定使用静息边距 `padForKb(0)`，严禁随键盘开合动态伸缩列表占位高度触发重排；聊天气泡通过 Rosen GPU `.translate({ y: -kbVisualLift })` + `onScrollFrameBegin` 与键盘保持无限次 1:1 物理耦合。
   - **流式尾部气泡独立驻留**：`ChatPage` 将已落定历史消息放于 `ForEach`，当前流式尾部气泡挂载为 `ForEach` 之外的独立常驻 `ListItem`，就地更新 `@Prop`，严禁流式增量触发尾部 `ListItem` 销毁重建导致底部跳变或上方气泡闪现。
   - **底部堆栈 `one by one` 依次跟随与任务卡右滑清除**：输入框、计划横幅、任务步骤卡、待发送抽屉与沉底按钮按运动方向错拍弹簧耦合（上推时上层先行避让，回落时下层先行归位），抽屉与步骤清单展开行使用 `Motion.oneByOneAnim` 依次入列；已完成的 `TaskStepsCard` 默认保留在输入框上方，支持跟手右滑清除并按签名持久化记忆（`Drafts`）。
4. **ArkTS 严格模式与高频避坑**：
   - 禁 `any` / `unknown`、禁对象展开 `{ ...x }` 与解构、禁裸 `throw e`；
   - `NumericTextTransition` 仅允许绑定在**纯正整数（`> 0`）**独立 `Text` 节点上，严禁混入 `0`、`%`、`/` 或汉字；
   - 多个 `bindSheet` 必须分别挂载在各自独立的 `0x0` 锚点 `Row` 上；
   - 冷启动必须在 `EntryAbility` 的 `loadContent` 前异步等待全屏/状态栏与持久化安全区落定并保持 `Theme.applyTheme` 严格幂等（严禁首帧重复触发 `setColorMode` 造成合成器闪烁），且用户同意隐私政策前严禁调用 `pushService.getToken()`；
   - 聊天待发图片与文件草稿必须经 `Drafts.ets` 按会话持久化，跨所有引擎退出重进不丢失。
5. **Windows 网关与配套 Hook 铁律**：
   - 外部 CLI 统一经 `process-util.ts`（`resolveCliCommand` + `spawnCli` + `killProcessTree`）拉起与回收；
   - 外部引擎消息/附件投递（`routes/backends.ts`）与 E2EE RPC 通道（`routes/e2ee.ts`）体积上限统一为 `36 MiB`（`MAX_UPLOAD_BYTES`），且全部外部引擎均通过网关统一待发队列提供运行中排队、重排、编辑、插队与自动续发；
   - Antigravity 桌面端在线时通过配套插件常驻 Sidecar（`mobile-relay`）+ 官方 `agentapi send-message` / `ConversationService/CreateConversation` 实现桌面与手机真·实时双向同步（离线自动降级 `agy acp`），拉取模型优先读磁盘缓存与 ACP `session/resume`（绝不常规触发 `agy models` 重建 `default-cli-project.json`），转录优先读取 `transcript_full.jsonl` 并还原手机消息为用户气泡；
   - 安装到外部 CLI/IDE 的配套 Hook 与 Sidecar 必须无损合并用户已有配置，且离线/超时一律 **fail-open** 自动放行，绝不阻塞桌面端。
6. **常驻开发文档必更铁律（每次完成任务必做）**：
   - **每完成一项开发、修复或重构任务，必须在收尾交付前同步更新 [docs/DEVELOPMENT.md](./docs/DEVELOPMENT.md) 与 [HANDOFF.md](./HANDOFF.md)**（记录新增模块、行为约定变化与新发现的工程避坑点；若涉及全局工程红线或发版流程变更，须同步更新本文件 [AGENTS.md](./AGENTS.md) 与 [CLAUDE.md](./CLAUDE.md)），确保后续接手的任何 Agent 始终掌握最新、完整的一手上下文。

---

## 3. 构建、真机截屏验收与发版规程

1. **改网关必过类型检查与构建**：在 `gateway/` 执行 `npm run typecheck && npm run build`，并运行 `scripts/restart-now.ps1` 热重启本机网关（端口 `8901`）。
2. **改客户端必过编译 + 模拟器抓屏 + 零崩溃校验**：
   - 在 `app-shell/` 使用 `hvigorw.bat assembleHap --mode module -p module=entry@default -p product=dev -p buildMode=debug --no-daemon` 编译；
   - 通过 `hdc -t 127.0.0.1:5555` 安装并启动 `com.agent.mobile`，截屏目视检查排版与动效落位，并检查 `hilog -x` 确认 `CRASH_HITS=0`。
3. **每完成任务必更新常驻文档**：
   - 同步更新 `docs/DEVELOPMENT.md`（架构/约定/避坑录）、`HANDOFF.md`（版本记录与交付信息），必要时同步 `AGENTS.md` 与 `CLAUDE.md`，且确保同步到公开开发仓的文档同样严格零 Emoji、零本机路径与密钥。
4. **发版边界（严守）**：
   - **开发仓推送以用户明确授权为准**：日常迭代正常统一递增 App（`AppScope/app.json5`、`Changelog.ets` `channel: 'dev'`）与网关（`gateway/package.json`、`gateway/src/state.ts`）第三位小版本号、完成本地构建/热重启与模拟器验收并更新常驻文档；`v3.3.4` 已按用户明确指令经 `scripts/push-dev.ps1` 推送至 `hyfdracula/dsh-mobile-dev` 与 `hyfdracula/dsh-mobile-connect-dev`，后续小版本是否自动推送 `-dev` 仓须遵从用户最新指示。
   - **未经用户明确指令，严禁推送正式主仓（`dsh-mobile` / `dsh-mobile-connect`）或发布 npm，严禁向桌面复制 `.hap` 文件，严禁在任何提交物中带入本机用户目录名或密钥。**

完整架构细节、多引擎协议差异与 68 项前后端避坑详解请参阅 [docs/DEVELOPMENT.md](./docs/DEVELOPMENT.md)。
