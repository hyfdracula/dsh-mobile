# CLAUDE.md

请先完整阅读并严格遵守根目录下的 [AGENTS.md](./AGENTS.md) 与 [docs/DEVELOPMENT.md](./docs/DEVELOPMENT.md)（近期版本状态见 [HANDOFF.md](./HANDOFF.md)）。

核心速记：
- **包名与端口**：鸿蒙客户端包名统一为 `com.agent.mobile`（`app-shell/`，HarmonyOS 6 / API 26 ArkTS），电脑端网关插件为 `dsh-mobile-connect`（`gateway/`，挂载于桌面端 DeepSeek Harness `8901` 端口）。
- **零 Emoji 与脱敏红线**：源码、UI 文案、注释、提交说明、文档与回复严禁使用任何 Emoji 或装饰符号，严禁泄露本机用户路径或任何密钥。
- **HarmonyOS 6 关键红线**：作用域外悬浮玻璃一律使用 `Mat.glassEffect` / `Mat.composerGlassEffect`（禁用 `systemMaterial`）；`NumericTextTransition` 仅挂纯正整数（`> 0`）独立 `Text`；聊天键盘与气泡保持 GPU `translate` 无限次物理耦合，流式尾部气泡独立于 `ForEach` 驻留防跳变，底部堆栈 `one by one` 依次弹簧跟随，已完成任务卡支持跟手右滑清除；`EntryAbility` 异步等待全屏/状态栏/安全区落定后再 `loadContent` 且 `Theme.applyTheme` 严格幂等消闪。
- **常驻文档必更铁律**：**每次完成任务验收后，必须同步更新 [docs/DEVELOPMENT.md](./docs/DEVELOPMENT.md) 与 [HANDOFF.md](./HANDOFF.md)**（记录架构变化、行为约定更新与新发现的避坑点；涉及项目红线变动时同步更新 [AGENTS.md](./AGENTS.md) 与本文件），绝不允许只改代码不更文档。
- **验收与发版**：网关修改执行 `npm run typecheck && npm run build` 并重启网关；客户端修改必须编译 HAP 装入模拟器 `127.0.0.1:5555` 抓屏核验且 `hilog` 零崩溃；日常小版本正常递增第三位版本号，`-dev` 仓推送（`scripts/push-dev.ps1`）遵从用户最新授权（`v3.3.4` 已获明确授权双推 `-dev` 仓），正式主仓与 npm 严禁未经明确指令推送。
