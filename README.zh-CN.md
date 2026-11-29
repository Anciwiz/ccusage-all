# ccusage-all（中文说明）

[English README](README.md)

一个 Windows 小工具：让 [ccusage](https://github.com/ccusage/ccusage) 在一次报告里汇总它支持的**全部本地编码 Agent 来源**——Antigravity、Claude Code、Codex、DeepSeek Harness、OpenCode、Gemini CLI 等。

它存在的原因是：Windows 下 Antigravity 后台进程会一直占用 SQLite 会话数据库，导致 `ccusage antigravity` 报 `skipped N inputs (unreadable)`。

## 原理

`ccusage` 20.x 会读取 `ANTIGRAVITY_DATA_DIR`，而且这个变量是**覆盖**默认 Antigravity 路径，不是追加。包装脚本因此：

1. 动态发现所有 Antigravity 数据目录（`~/.gemini/antigravity*/conversations`、`~/.config/antigravity/conversations`，以及用户已设置的 `ANTIGRAVITY_DATA_DIR`；用户指定的目录会与默认目录**合并**，不会被丢弃）；
2. 把完整的 SQLite 文件集（`*.db`、`*.db-wal`、`*.db-shm`）按来源目录分别复制到临时目录下的独立子目录，保证同名文件及其 WAL/SHM 不会跨目录错配；某个数据库族（`<stem>.db` + `-wal` + `-shm`）只要有文件读不了，就整体排除该库族，同目录下的健康库族仍保留；
3. 把 `ANTIGRAVITY_DATA_DIR` 设为这些快照目录的逗号列表，再运行 `ccusage`（ccusage 20.x 支持多路径）。如果所有来源都复制失败，就把 `ccusage` 指向一个隔离的空目录，避免它回退去读被锁的原库；
4. 在 `finally` 中精确还原所有动过的环境变量，并尝试递归删除快照；如果文件仍被占用导致删除失败，会向 stderr 输出残留路径，而不是静默掩盖。

数据不会离开本机，也不会残留隐私数据库。其他来源由 ccusage 自身识别，所以 Claude Code、Gemini CLI、Copilot 等会被正常发现。

## 环境要求

- Windows 10/11，Windows PowerShell 5.1+（装了 PowerShell 7 会自动优先使用）
- Node.js 18+
- 先安装 ccusage：`npm install -g ccusage`（实测 20.1.2）

## 安装

```powershell
git clone https://github.com/Anciwiz/ccusage-all.git
```

把克隆下来的目录加入 `PATH`，或把 `ccusage-all.cmd`、`ccusage-all.ps1` 复制到一个已在 `PATH` 中的目录。之后即可：

```powershell
ccusage-all
```

## 用法

```powershell
ccusage-all                      # 按天汇总全部来源
ccusage-all monthly
ccusage-all weekly
ccusage-all session
ccusage-all blocks
ccusage-all --json
ccusage-all --since 2026-11-01
ccusage-all antigravity daily    # 任意 ccusage 子命令都会透传
```

无参数等价于 `daily`；以 `-` 开头的选项（如 `--json`、`--since`）默认作用于 `daily`；`--help`/`--version`（以及 `-h`/`-V`）和显式子命令原样透传；`-v`、`-r` 等其他短选项会保留为 `daily` 的选项，避免被 PowerShell 截胡。

测试在 CI 中同时跑 Windows PowerShell 5.1 和 PowerShell 7。

## 测试与 CI

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

测试会构造假的用户目录与桩 `ccusage`，检查：快照位置与清理、WAL 文件是否完整复制、锁定文件是否给出警告、环境变量是否零泄漏、参数路由、退出码透传。GitHub Actions 在 `windows-latest` 上运行该测试，并执行 PSScriptAnalyzer（仅错误级）。

## 注意事项

- 报告里的 `Cost` 是**按 API 列表价折算的参考值**，不是包月订阅的实际扣费，只适合比较用量强度，别当账单。
- Antigravity 读的是启动时生成的快照，运行期间刚结束的任务会在下一次运行出现。
- ChatGPT Plus、Google AI Pro、OpenCode Go 的**剩余额度**没有公开接口可以读，请去各家控制台看；ccusage 只能统计“用了多少”。
- 仅在 `DO_NOT_TRACK` 未定义时默认设为 `1`，结束后恢复原值。

## 许可证

MIT
