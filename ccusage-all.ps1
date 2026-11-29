# ccusage-all.ps1
# Report Codex / DeepSeek Harness / OpenCode / Antigravity usage in one ccusage run.
# Antigravity's SQLite databases are locked by its background hub on Windows,
# so this wrapper copies them into a temporary home before reading.
#
# Usage:
#   .\ccusage-all.ps1
#   .\ccusage-all.ps1 --json
#   .\ccusage-all.ps1 --since 2026-11-01

param(
  [Parameter(ValueFromRemainingArguments = $true)]
  [string[]]$Rest
)

$ErrorActionPreference = "Stop"

if (-not (Get-Command ccusage -ErrorAction SilentlyContinue)) {
  Write-Error "ccusage not found. Install it first: npm install -g ccusage"
  exit 1
}

$root = Split-Path -Parent $PSScriptRoot
$realHome = $env:USERPROFILE
$workHome = Join-Path $root "tmp\ccusage-home"

$pairs = @(
  @{ Src = Join-Path $realHome ".gemini\antigravity-cli\conversations"; Dst = Join-Path $workHome ".gemini\antigravity-cli\conversations" },
  @{ Src = Join-Path $realHome ".gemini\antigravity\conversations"; Dst = Join-Path $workHome ".gemini\antigravity\conversations" }
)

foreach ($p in $pairs) {
  if (Test-Path $p.Src) {
    New-Item -ItemType Directory -Force -Path $p.Dst | Out-Null
    Copy-Item (Join-Path $p.Src "*.db") $p.Dst -Force -ErrorAction SilentlyContinue
  }
}

$env:USERPROFILE = $workHome
$env:HOME = $workHome
$env:HOMEDRIVE = ""
$env:HOMEPATH = ""
$env:CODEX_HOME = Join-Path $realHome ".codex"
$env:DSH_HOME = Join-Path $realHome ".dsh"
$env:XDG_DATA_HOME = Join-Path $realHome ".local\share"
$env:DO_NOT_TRACK = "1"

& ccusage daily --all @Rest
