# Lightweight tests for ccusage-all. No Pester, no network, no real user data.
# Compatible with Windows PowerShell 5.1. Keep this file pure ASCII.

$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $PSScriptRoot
$script = Join-Path $scriptDir "ccusage-all.ps1"
$cmd = Join-Path $scriptDir "ccusage-all.cmd"

$failures = 0
function Assert-That($condition, $message) {
    if ($condition) {
        Write-Host ("PASS  " + $message)
    } else {
        Write-Host ("FAIL  " + $message)
        $script:failures++
    }
}

$root = Join-Path ([System.IO.Path]::GetTempPath()) ("ccusage-all-tests-" + [guid]::NewGuid().ToString("N"))
$fakeHome = Join-Path $root "home"
$bin = Join-Path $root "bin"
$tmp = Join-Path $root "tmp"
$ant = Join-Path $fakeHome ".gemini\antigravity-cli\conversations"

New-Item -ItemType Directory -Force -Path $ant, $bin, $tmp | Out-Null
Set-Content -LiteralPath (Join-Path $ant "a.db") -Value "db" -NoNewline
Set-Content -LiteralPath (Join-Path $ant "a.db-wal") -Value "wal" -NoNewline
Set-Content -LiteralPath (Join-Path $ant "a.db-shm") -Value "shm" -NoNewline

$argsFile = Join-Path $root "args.txt"
$agFile = Join-Path $root "agdir.txt"
$agExist = Join-Path $root "agexist.txt"
$filesFile = Join-Path $root "files.txt"
$env:CCUSAGE_ARGS_FILE = $argsFile
$env:CCUSAGE_AG_FILE = $agFile
$env:CCUSAGE_AG_EXIST = $agExist
$env:CCUSAGE_FILES = $filesFile

$stub = @"
@echo off
>"%CCUSAGE_ARGS_FILE%" echo %*
>"%CCUSAGE_AG_FILE%" echo %ANTIGRAVITY_DATA_DIR%
if exist "%ANTIGRAVITY_DATA_DIR%\conversations" (echo exists>"%CCUSAGE_AG_EXIST%") else (echo missing>"%CCUSAGE_AG_EXIST%")
if exist "%ANTIGRAVITY_DATA_DIR%\conversations" dir /b "%ANTIGRAVITY_DATA_DIR%\conversations" > "%CCUSAGE_FILES%"
if defined CCUSAGE_EXIT exit /b %CCUSAGE_EXIT%
exit /b 0
"@
Set-Content -LiteralPath (Join-Path $bin "ccusage.cmd") -Value $stub -Encoding ASCII

# Save and override the environment the script is expected to use.
$saved = @{}
foreach ($name in @("USERPROFILE", "HOME", "ANTIGRAVITY_DATA_DIR", "DO_NOT_TRACK", "TMP", "TEMP", "PATH")) {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
}
$env:USERPROFILE = $fakeHome
$env:HOME = $fakeHome
$env:TMP = $tmp
$env:TEMP = $tmp
$env:PATH = $bin + ";" + $saved["PATH"]
Remove-Item Env:ANTIGRAVITY_DATA_DIR -ErrorAction SilentlyContinue
Remove-Item Env:DO_NOT_TRACK -ErrorAction SilentlyContinue

function Invoke-Script([object[]]$scriptArgs) {
    $out = & $script @scriptArgs *>&1
    return ,@($out)
}

try {
    # 1. snapshot under system temp, complete WAL set, cleaned afterwards
    $out = Invoke-Script @()
    Assert-That ($LASTEXITCODE -eq 0) "no-arg run exits 0"
    Assert-That ((Get-Content -LiteralPath $argsFile -Raw).Trim() -eq "daily") "no args routes to daily"
    $agDir = (Get-Content -LiteralPath $agFile -Raw).Trim()
    Assert-That ($agDir.StartsWith($tmp, [System.StringComparison]::OrdinalIgnoreCase)) "snapshot root is under TMP"
    Assert-That ((Get-Content -LiteralPath $agExist -Raw).Trim() -eq "exists") "snapshot exists while ccusage runs"
    $files = Get-Content -LiteralPath $filesFile -Raw
    Assert-That ($files -match "a\.db") "copied a.db"
    Assert-That ($files -match "a\.db-wal") "copied a.db-wal"
    Assert-That ($files -match "a\.db-shm") "copied a.db-shm"
    Assert-That (-not (Test-Path -LiteralPath $agDir)) "snapshot removed after exit"
    $left = @(Get-ChildItem -LiteralPath $tmp -Directory -Filter "ccusage-all-*" -ErrorAction SilentlyContinue)
    Assert-That ($left.Count -eq 0) "no ccusage-all temp dir left behind"

    # 2. environment does not leak
    $leak = $false
    foreach ($name in @("USERPROFILE", "HOME", "ANTIGRAVITY_DATA_DIR", "DO_NOT_TRACK")) {
        $now = [Environment]::GetEnvironmentVariable($name, "Process")
        $was = $saved[$name]
        if ($name -eq "USERPROFILE" -or $name -eq "HOME") { $was = $fakeHome }
        if ($now -ne $was) { $leak = $true; Write-Host ("      leaked: " + $name + "=" + $now) }
    }
    Assert-That (-not $leak) "no environment variable leak"
    Assert-That (-not (Test-Path -LiteralPath (Join-Path $scriptDir "tmp"))) "no tmp/ created in repo"

    # 3. argument routing
    $cases = @(
        @{ Args = @("--json"); Expect = "daily --json" },
        @{ Args = @("monthly", "--json"); Expect = "monthly --json" },
        @{ Args = @("--since", "2026-11-01"); Expect = "daily --since 2026-11-01" },
        @{ Args = @("--version"); Expect = "--version" },
        @{ Args = @("--help"); Expect = "--help" }
    )
    foreach ($case in $cases) {
        $out = Invoke-Script $case.Args
        $actual = (Get-Content -LiteralPath $argsFile -Raw).Trim()
        Assert-That ($actual -eq $case.Expect) ("routes " + ($case.Args -join " ") + " -> " + $case.Expect)
    }

    # 4. exit code passthrough (.ps1 and .cmd)
    $env:CCUSAGE_EXIT = "2"
    $out = Invoke-Script @()
    Assert-That ($LASTEXITCODE -eq 2) "ps1 passes exit code 2"
    & $cmd *>&1 | Out-Null
    Assert-That ($LASTEXITCODE -eq 2) "cmd passes exit code 2"
    Remove-Item Env:CCUSAGE_EXIT -ErrorAction SilentlyContinue

    # 5. locked database produces a warning, not silence
    $locked = Join-Path $ant "locked.db"
    Set-Content -LiteralPath $locked -Value "locked" -NoNewline
    $handle = [System.IO.File]::Open($locked, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
    try {
        $out = Invoke-Script @()
    } finally {
        $handle.Close()
        Remove-Item -LiteralPath $locked -Force -ErrorAction SilentlyContinue
    }
    $text = ($out -join "`n")
    Assert-That ($text -match "Skipped|WARN") "locked file triggers a warning"
} finally {
    foreach ($name in $saved.Keys) {
        [Environment]::SetEnvironmentVariable($name, $saved[$name], "Process")
    }
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) {
    Write-Host ("FAILED: " + $failures + " assertion(s)")
    exit 1
}
Write-Host "ALL TESTS PASSED"
exit 0
