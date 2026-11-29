# ccusage-all

[中文说明](README.zh-CN.md) · [English](#ccusage-all)

A tiny Windows wrapper that makes [ccusage](https://github.com/ccusage/ccusage) report **all four** local coding-agent sources in one table — including Antigravity, whose SQLite conversation databases are locked by the running Antigravity background process on Windows.

```
ccusage-all.cmd
```

```
Coding (Agent) CLI Usage Report - Daily
Detected: Antigravity, Codex, DeepSeek Harness, OpenCode
...
```

## Why

`ccusage` auto-detects Codex, OpenCode, Gemini CLI, Antigravity, DeepSeek Harness and more. On Windows, `ccusage antigravity` often fails with:

```
WARN antigravity: skipped 6 inputs (unreadable)
```

The Antigravity hub keeps `conversation_summaries.db` and the per-conversation SQLite files open, and `ccusage` cannot read them in place. This wrapper:

1. copies `~/.gemini/antigravity*/conversations/*.db` into a temporary home directory,
2. points `CODEX_HOME`, `DSH_HOME` and `XDG_DATA_HOME` at the real locations so Codex / DeepSeek Harness / OpenCode still resolve,
3. runs `ccusage daily --all` against the merged view.

No data leaves the machine. The copied databases are read-only snapshots under the wrapper's `tmp/` folder.

## Requirements

- Windows 10/11, PowerShell 5.1+
- Node.js 18+
- `npm install -g ccusage` (tested with ccusage 20.1.2)
- Optional: Codex, DeepSeek Harness, OpenCode, Antigravity installed locally

## Usage

```powershell
.\ccusage-all.cmd                 # daily report, all sources
.\ccusage-all.cmd --since 2026-11-01
.\ccusage-all.cmd --json
```

Pass any `ccusage daily` flag; the wrapper forwards extra arguments.

## Notes and limits

- `Cost` in the report is a **list-price equivalent**, not what a flat subscription actually bills. Use it to compare intensity, not as an invoice.
- Antigravity is read from a snapshot, so a task that just finished appears after the next run.
- Remaining subscription quota (ChatGPT Plus, Google AI Pro, OpenCode Go) is **not** exposed by any public API; use each provider's own console for that. `ccusage` measures consumption, not remaining balance.
- The wrapper sets `DO_NOT_TRACK=1` for ccusage's optional telemetry.

## License

MIT
