# Agent Mobile Gateway (`dsh-mobile-connect`)

桌面端网关插件：在自选端口（默认 `8901`）暴露统一的多 Agent 远程交互与工作区接口，供 **Agent Mobile** 鸿蒙客户端直接连接。

## 核心能力

- **多引擎调度**：内置 DSH 引擎，并原生支持 `Antigravity`、`Codex`、`Claude Code`、`OpenCode`、`OpenClaw`、`DevEco Code`、`ZCode` 以及任意自定义 ACP 智能体。
- **端到端加密**：支持标准 `Noise_IK_25519_ChaChaPoly_SHA256` 握手与密文信封传输，全部密码原语基于 Node 原生 `node:crypto`。
- **二维码与一次性配对码**：桌面设置面板提供二维码、6 位 15 分钟有效配对码、已授权设备管理（支持即时撤销）及插件在线一键自更新。
- **工作区代理**：受安全边界约束的工作区文件浏览、Git 状态查看、交互式终端与本机开发端口白名单预览。

## 安装与更新

```bash
# 常规安装 / 覆盖更新到最新版
dsh plugin --profile desktop add dsh-mobile-connect@latest

# 国内镜像加速
dsh plugin --profile desktop add dsh-mobile-connect@latest --registry=https://registry.npmmirror.com
```

如在 Windows 终端提示找不到 `dsh` 命令（DSH 未加入系统 `PATH`），请保持 DSH 桌面端处于打开状态，在 **PowerShell** 或 **DSH 内置终端** 执行：

```powershell
$d=(Get-Process 'DeepSeek Harness' -EA 0|?{$_.Path}|Select -First 1).Path;if($d){& (Join-Path (Split-Path $d) 'resources\runtime\cli\bin\dsh.cmd') plugin --profile desktop add dsh-mobile-connect@latest}else{Write-Host '请先打开 DeepSeek Harness 桌面端后再重试'}
```

## 本地构建

```bash
npm run typecheck
npm run build
```

## 开源许可

本模块采用 Apache-2.0 许可证，第三方依赖声明见 [THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md)。
