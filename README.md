# ccusage-all

[![CI](https://github.com/Anciwiz/ccusage-all/actions/workflows/ci.yml/badge.svg)](https://github.com/Anciwiz/ccusage-all/actions/workflows/ci.yml)
[![release](https://img.shields.io/github/v/release/Anciwiz/ccusage-all)](https://github.com/Anciwiz/ccusage-all/releases)

[中文说明](README.zh-CN.md)

A tiny Windows wrapper for running [ccusage](https://github.com/ccusage/ccusage) inside **sandboxed coding agents** (such as DeepSeek Harness or Codex), where Antigravity's WAL-mode SQLite databases cannot be opened in place under a read-only/restricted home sandbox.

## When you need it

- **In a normal (non-sandboxed) Windows terminal**, running `ccusage daily` directly already aggregates every source — including Antigravity — without this wrapper. You do not need it there.
- **Inside a sandboxed coding agent**, the home directory is read-only. SQLite in WAL mode still needs write access to the `-shm` file even for a read-only open, so `ccusage` fails with `WARN antigravity: skipped N inputs (unreadable)`. This wrapper copies the databases into a writable temporary directory and points `ccusage` at that snapshot.

## Why it works

`ccusage` 20.x honors `ANTIGRAVITY_DATA_DIR`, and that variable **replaces** the default Antigravity roots instead of adding to them. The wrapper:

1. discovers every Antigravity data root (`~/.gemini/antigravity*/conversations`, `~/.config/antigravity/conversations`, plus any `ANTIGRAVITY_DATA_DIR` the user already set; user-supplied roots are **merged** with the discovered defaults, never dropped);
2. copies the full SQLite set (`*.db`, `*.db-wal`, `*.db-shm`) into **one temporary directory per source root**, so same-named files and their WAL/SHM pairs never get mixed across roots; a database family (`<stem>.db` + `-wal` + `-shm`) with any unreadable member is excluded as a whole, while healthy families in the same root are kept;
3. points `ANTIGRAVITY_DATA_DIR` at the comma-joined list of those snapshot roots and runs `ccusage` (ccusage 20.x accepts multiple roots). If every discovered source failed to copy, it points `ccusage` at an isolated empty root so it does **not** fall back to the locked originals;
4. restores every environment variable it touched and attempts to delete the snapshots in a `finally` block. If a file is still locked and the snapshot cannot be removed, the wrapper prints the leftover path to stderr instead of hiding it.

No data leaves the machine, and no private database is left behind. Every other source is detected by ccusage itself, so Claude Code, Gemini CLI, Copilot and friends are picked up automatically.

## Requirements

- Windows 10/11, Windows PowerShell 5.1+ (PowerShell 7 is used automatically when installed)
- Node.js 18+
- `npm install -g ccusage` (tested with ccusage 20.1.2)

## Install

```powershell
git clone https://github.com/Anciwiz/ccusage-all.git
```

Add the cloned folder to `PATH`, or copy `ccusage-all.cmd` and `ccusage-all.ps1` into a folder that is already on `PATH`. Then:

```powershell
ccusage-all
```

## Usage

```powershell
ccusage-all                      # daily report, all sources
ccusage-all monthly
ccusage-all weekly
ccusage-all session
ccusage-all blocks
ccusage-all --json
ccusage-all --since 2026-11-01
ccusage-all antigravity daily    # any ccusage subcommand is passed through
```

No argument means `daily`; a leading option such as `--json` or `--since` is applied to `daily`; `--help`/`--version` (and `-h`/`-V`/`-v`) and any explicit subcommand are forwarded as-is. Other short flags such as `-r` are kept as `daily` options so PowerShell never swallows them.

The snapshot directory is chosen in this order: `CCUSAGE_ALL_TMPDIR` if set, otherwise the system temp path, otherwise a `tmp/` directory beside the script when the sandbox denies writes to the system temp path.

The test suite runs under both Windows PowerShell 5.1 and PowerShell 7 in CI.

## Tests and CI

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

The suite builds a fake home and a stub `ccusage`, then checks snapshot location and cleanup, WAL file copying, locked-file warnings, environment isolation, argument routing and exit-code passthrough. GitHub Actions runs it on `windows-latest` together with PSScriptAnalyzer (errors only).

## Notes and limits

- `Cost` is a **list-price equivalent**, not what a flat subscription actually bills. Use it to compare intensity, not as an invoice.
- Antigravity is read from a snapshot taken at launch; a task that finishes during the run appears on the next run.
- Remaining subscription quota (ChatGPT Plus, Google AI Pro, OpenCode Go) is not exposed by any public API; use each provider's own console. `ccusage` measures consumption, not remaining balance.
- The wrapper sets `DO_NOT_TRACK=1` only when it is not already defined, and restores the previous value afterwards.

## License

MIT
