# ccusage-all（中文说明）

[English README](README.md)

一个轻量级 Windows 包装脚本：用于在**沙箱化智能体**（如 DeepSeek Harness、Codex 等）内运行 [ccusage](https://github.com/ccusage/ccusage)，解决沙箱环境下 Antigravity 的 SQLite WAL 数据库无法原地读取的问题。

## 什么时候需要它

- **在普通非沙箱 Windows 终端里**，直接运行 `ccusage daily` 就能正常汇总全部来源（包括 Antigravity），**不需要本脚本**。
- **在沙箱化智能体内**，家目录是只读的。SQLite 在 WAL 模式下即使只读打开，也仍需要对同目录的 `-shm` 文件有写权限，于是 `ccusage` 报 `WARN antigravity: skipped N inputs (unreadable)`。本脚本把数据库复制到可写临时目录，再让 `ccusage` 读这份快照。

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

把克隆下来的目录加入 `PATH`，或把 `ccusage-all.cmd`、`ccusage-all.ps1`、`ccusage-pricing.json` 复制到一个已在 `PATH` 中的目录。之后即可：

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

无参数等价于 `daily`；以 `-` 开头的选项（如 `--json`、`--since`）默认作用于 `daily`；`--help`/`--version`（以及 `-h`/`-V`/`-v`）和显式子命令原样透传；`-r` 等其他短选项会保留为 `daily` 的选项，避免被 PowerShell 截胡。

快照目录按以下顺序选择：先看 `CCUSAGE_ALL_TMPDIR`（若设置），否则用系统临时目录，若沙箱禁止写系统临时目录则回退到脚本所在目录下的 `tmp/`。

## 价格覆盖（ccusage-pricing.json）

ccusage 内置价格表里缺少部分模型（目前是 `big-pickle` 与 `gemini-4-hydrogen-tiered-high`），不处理会把它们计成免费，并让 `--json` 输出 `unpricedModels`。

脚本旁的 `ccusage-pricing.json`（UTF-8 无 BOM）通过 ccusage 的 `--config` 提供覆盖：只要你自己没传 `--config` / `--config=...`，包装脚本就会自动加上 `--config <该文件>`；你自己传了就以你的为准，不会重复追加。数值是按列表价估算的（`inputCostPerToken`、`outputCostPerToken`、`cacheReadInputTokenCost`），实际价格不同直接改这个文件即可。

## 警告与 JSON 输出

ccusage 的告警（例如某个模型缺少定价）写在 stderr。Windows PowerShell 5.1 在重定向 stderr（`2>&1`）时，会把原生 stderr 变成 `NativeCommandError` 噪音并冒出错误的非零退出码。包装脚本因此把 stdout 与 stderr 分开捕获：stdout 原样输出，stderr 的每一行加上 `[ccusage 提示] ` 前缀，作为提示重新发到 stdout。

传入了 `--json`（或 `-j`）且退出码为 0 时，提示会被抑制，保证输出仍是可解析的 JSON。文本报告和失败退出时仍会显示提示，并保留 ccusage 的退出码。脚本自身的诊断（跳过锁定文件、快照警告、致命错误）仍然走 stderr。

测试在 CI 中同时跑 Windows PowerShell 5.1 和 PowerShell 7。

## 测试与 CI

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

测试会构造假的用户目录与桩 `ccusage`，检查：快照位置与清理、WAL 文件是否完整复制、锁定文件是否给出警告、环境变量是否零泄漏、参数路由、退出码透传、内置定价覆盖的注入（调用方自带 `--config` 时优先）、告警处理（文本模式带提示前缀、成功的 `--json`/`-j` 输出保持纯 JSON、失败时退出码保留）。GitHub Actions 在 `windows-latest` 上运行该测试，并执行 PSScriptAnalyzer（仅错误级）。

## 注意事项

- 报告里的 `Cost` 是**按 API 列表价折算的参考值**，不是包月订阅的实际扣费，只适合比较用量强度，别当账单；由 `ccusage-pricing.json` 覆盖的模型按该文件里的费率计算。
- Antigravity 读的是启动时生成的快照，运行期间刚结束的任务会在下一次运行出现。
- ChatGPT Plus、Google AI Pro、OpenCode Go 的**剩余额度**没有公开接口可以读，请去各家控制台看；ccusage 只能统计“用了多少”。
- 仅在 `DO_NOT_TRACK` 未定义时默认设为 `1`，结束后恢复原值。

## 许可证

MIT
