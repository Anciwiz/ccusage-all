# ccusage-all（中文说明）

[English README](README.md)

一个 Windows 小工具：让 [ccusage](https://github.com/ccusage/ccusage) 在一次报告里同时统计 **Codex、DeepSeek Harness、OpenCode、Antigravity** 四个来源。它主要解决 Antigravity 在 Windows 上的一个坑——会话数据库被后台进程锁住，导致 `ccusage antigravity` 报 `skipped 6 inputs (unreadable)`。

## 为什么需要它

`ccusage` 本身能自动识别多个编码 Agent，但在 Windows 上，Antigravity 的后台进程会一直占用 `conversation_summaries.db` 和每个会话的 SQLite 文件，`ccusage` 直接读取会失败。

这个包装脚本做了三件事：

1. 把 `~/.gemini/antigravity*/conversations/*.db` 复制到临时家目录（只读快照）；
2. 把 `CODEX_HOME`、`DSH_HOME`、`XDG_DATA_HOME` 指回真实位置，保证 Codex / DeepSeek Harness / OpenCode 仍能被找到；
3. 在合并后的环境里执行 `ccusage daily --all`。

所有数据都留在本机，不会上传；复制出来的数据库放在脚本目录下的 `tmp/` 里。

## 环境要求

- Windows 10/11，PowerShell 5.1+
- Node.js 18+
- 先安装 ccusage：`npm install -g ccusage`（实测 20.1.2）
- 可选：本机装有 Codex、DeepSeek Harness、OpenCode、Antigravity

## 用法

```powershell
.\ccusage-all.cmd                  # 按天汇总四个来源
.\ccusage-all.cmd --since 2026-11-01
.\ccusage-all.cmd --json
```

额外参数会原样传给 `ccusage daily`。

## 注意事项

- 报告里的 `Cost` 是**按 API 列表价折算的参考值**，不是包月订阅的实际扣费，只适合比较用量强度，别当账单。
- Antigravity 读的是数据库快照，刚跑完的任务要等下一次运行才会出现。
- ChatGPT Plus、Google AI Pro、OpenCode Go 的**剩余额度**没有任何公开接口可以读；ccusage 只能统计“用了多少”，剩余额度请去各家控制台看。
- 脚本默认设置 `DO_NOT_TRACK=1`，关闭 ccusage 的可选遥测。

## 许可证

MIT
