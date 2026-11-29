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
$dntFile = Join-Path $root "dnt.txt"
$filesFile = Join-Path $root "files.txt"
$env:CCUSAGE_ARGS_FILE = $argsFile
$env:CCUSAGE_AG_FILE = $agFile
$env:CCUSAGE_AG_EXIST = $agExist
$env:CCUSAGE_DNT_FILE = $dntFile
$env:CCUSAGE_FILES = $filesFile

$stub = @'
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest)
Set-Content -LiteralPath $env:CCUSAGE_ARGS_FILE -Value (($Rest -join " "))
Set-Content -LiteralPath $env:CCUSAGE_AG_FILE -Value ([string]$env:ANTIGRAVITY_DATA_DIR)
Set-Content -LiteralPath $env:CCUSAGE_DNT_FILE -Value ([string]$env:DO_NOT_TRACK)
if ($env:ANTIGRAVITY_DATA_DIR -and (Test-Path -LiteralPath $env:ANTIGRAVITY_DATA_DIR)) {
    Set-Content -LiteralPath $env:CCUSAGE_AG_EXIST -Value "exists"
}
$names = @()
$ag = [string]$env:ANTIGRAVITY_DATA_DIR
if ($ag) {
    foreach ($p in $ag.Split(",")) {
        $c = Join-Path $p "conversations"
        if (Test-Path -LiteralPath $c) {
            $names += @(Get-ChildItem -LiteralPath $c -File | ForEach-Object { $_.Name })
        }
    }
}
Set-Content -LiteralPath $env:CCUSAGE_FILES -Value ($names -join ",")
if ($env:CCUSAGE_EXIT) { exit [int]$env:CCUSAGE_EXIT }
exit 0
'@
Set-Content -LiteralPath (Join-Path $bin "ccusage.ps1") -Value $stub -Encoding ASCII

# Save and override the environment the script is expected to use.
$saved = @{}
foreach ($name in @("USERPROFILE", "HOME", "ANTIGRAVITY_DATA_DIR", "DO_NOT_TRACK", "TMP", "TEMP", "PATH",
                    "CCUSAGE_ARGS_FILE", "CCUSAGE_AG_FILE", "CCUSAGE_AG_EXIST", "CCUSAGE_DNT_FILE", "CCUSAGE_FILES", "CCUSAGE_EXIT")) {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
}
$env:USERPROFILE = $fakeHome
$env:HOME = $fakeHome
$env:TMP = $tmp
$env:TEMP = $tmp
$env:PATH = $bin + ";" + $saved["PATH"]
Remove-Item Env:ANTIGRAVITY_DATA_DIR -ErrorAction SilentlyContinue
Remove-Item Env:DO_NOT_TRACK -ErrorAction SilentlyContinue
Remove-Item Env:CCUSAGE_EXIT -ErrorAction SilentlyContinue

function Reset-Results {
    foreach ($f in @($argsFile, $agFile, $agExist, $dntFile, $filesFile)) {
        Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
    }
}
function Invoke-Script([object[]]$scriptArgs) {
    Reset-Results
    $out = & $script @scriptArgs *>&1
    return ,@($out)
}
function Temp-Roots {
    return @(Get-ChildItem -LiteralPath $tmp -Directory -Filter "ccusage-all-*" -ErrorAction SilentlyContinue)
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
    Assert-That ((Temp-Roots).Count -eq 0) "no ccusage-all temp dir left behind"
    Assert-That (-not (Test-Path -LiteralPath (Join-Path $scriptDir "tmp"))) "no tmp/ created in repo"

    # 2. environment does not leak
    $leak = $false
    $expect = @{ USERPROFILE = $fakeHome; HOME = $fakeHome; ANTIGRAVITY_DATA_DIR = $null; DO_NOT_TRACK = $null }
    foreach ($name in $expect.Keys) {
        $now = [Environment]::GetEnvironmentVariable($name, "Process")
        if ($now -ne $expect[$name]) { $leak = $true; Write-Host ("      leaked: " + $name + "=" + $now) }
    }
    Assert-That (-not $leak) "no environment variable leak"

    # 3. argument routing
    $cases = @(
        @{ Args = @("--json"); Expect = "daily --json" },
        @{ Args = @("monthly", "--json"); Expect = "monthly --json" },
        @{ Args = @("--since", "2026-11-01"); Expect = "daily --since 2026-11-01" },
        @{ Args = @("--version"); Expect = "--version" },
        @{ Args = @("--help"); Expect = "--help" },
        @{ Args = @("-h"); Expect = "-h" },
        @{ Args = @("-V"); Expect = "-V" },
        @{ Args = @("-v"); Expect = "daily -v" },
        @{ Args = @("-r"); Expect = "daily -r" },
        @{ Args = @("weekly"); Expect = "weekly" },
        @{ Args = @("antigravity", "daily"); Expect = "antigravity daily" }
    )
    foreach ($case in $cases) {
        $out = Invoke-Script $case.Args
        $actual = (Get-Content -LiteralPath $argsFile -Raw).Trim()
        Assert-That ($actual -eq $case.Expect) ("routes " + ($case.Args -join " ") + " -> " + $case.Expect)
    }

    # 4. exit code passthrough (.ps1 and .cmd) and cleanup after failure
    $env:CCUSAGE_EXIT = "2"
    $out = Invoke-Script @()
    Assert-That ($LASTEXITCODE -eq 2) "ps1 passes exit code 2"
    Assert-That ((Temp-Roots).Count -eq 0) "temp cleaned after non-zero exit"
    Reset-Results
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
    Assert-That ($text -match "Skipped 1") "locked file triggers 'Skipped 1' warning"

    # 6. user ANTIGRAVITY_DATA_DIR (comma separated) is snapshotted and restored
    $ua1 = Join-Path $root "ua1"
    $ua2 = Join-Path $root "ua2"
    New-Item -ItemType Directory -Force -Path (Join-Path $ua1 "conversations"), (Join-Path $ua2 "conversations") | Out-Null
    Set-Content -LiteralPath (Join-Path $ua2 "conversations\b.db") -Value "db" -NoNewline
    $env:ANTIGRAVITY_DATA_DIR = ($ua1 + "," + $ua2)
    $out = Invoke-Script @()
    $files = Get-Content -LiteralPath $filesFile -Raw
    Assert-That ($files -match "b\.db") "user ANTIGRAVITY_DATA_DIR directories are snapshotted"
    Assert-That ([Environment]::GetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", "Process") -eq ($ua1 + "," + $ua2)) "user ANTIGRAVITY_DATA_DIR restored"
    Remove-Item Env:ANTIGRAVITY_DATA_DIR -ErrorAction SilentlyContinue

    # 7. DO_NOT_TRACK=0 is respected
    $env:DO_NOT_TRACK = "0"
    $out = Invoke-Script @()
    Assert-That ((Get-Content -LiteralPath $dntFile -Raw).Trim() -eq "0") "DO_NOT_TRACK=0 reaches ccusage"
    Assert-That ([Environment]::GetEnvironmentVariable("DO_NOT_TRACK", "Process") -eq "0") "DO_NOT_TRACK=0 restored"
    Remove-Item Env:DO_NOT_TRACK -ErrorAction SilentlyContinue

    # 8. missing ccusage fails cleanly without temp leftovers
    $savedPath = $env:PATH
    $env:PATH = "$env:SystemRoot\system32;$env:SystemRoot"
    $out = Invoke-Script @()
    $code = $LASTEXITCODE
    $env:PATH = $savedPath
    Assert-That ($code -eq 1) "missing ccusage exits 1"
    Assert-That ((Temp-Roots).Count -eq 0) "no temp dir when ccusage is missing"

    # 9. empty conversations directory does not warn or fail
    $emptyHome = Join-Path $root "emptyhome"
    New-Item -ItemType Directory -Force -Path (Join-Path $emptyHome ".gemini\antigravity-cli\conversations") | Out-Null
    $env:USERPROFILE = $emptyHome
    $env:HOME = $emptyHome
    $out = Invoke-Script @()
    Assert-That ($LASTEXITCODE -eq 0) "empty Antigravity dir exits 0"
    Assert-That (-not (($out -join "`n") -match "No Antigravity")) "no misleading empty-dir warning"
    $env:USERPROFILE = $fakeHome
    $env:HOME = $fakeHome

    # 10. no Antigravity directory at all
    $noneHome = Join-Path $root "nonehome"
    New-Item -ItemType Directory -Force -Path $noneHome | Out-Null
    $env:USERPROFILE = $noneHome
    $env:HOME = $noneHome
    $out = Invoke-Script @()
    Assert-That ($LASTEXITCODE -eq 0) "no Antigravity dir exits 0"
    Assert-That ([string]::IsNullOrEmpty((Get-Content -LiteralPath $agFile -Raw).Trim())) "no empty ANTIGRAVITY_DATA_DIR override"
    $env:USERPROFILE = $fakeHome
    $env:HOME = $fakeHome

    # 11. cmd entry point with normal arguments
    Reset-Results
    & $cmd weekly *>&1 | Out-Null
    Assert-That ($LASTEXITCODE -eq 0) "cmd normal run exits 0"
    Assert-That ((Get-Content -LiteralPath $argsFile -Raw).Trim() -eq "weekly") "cmd passes weekly through"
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
