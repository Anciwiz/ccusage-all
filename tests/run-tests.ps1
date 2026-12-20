# Lightweight tests for ccusage-all. No Pester, no network, no real user data.
# Compatible with Windows PowerShell 5.1. Keep this file pure ASCII.

$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $PSScriptRoot
$script = Join-Path $scriptDir "ccusage-all.ps1"
$cmd = Join-Path $scriptDir "ccusage-all.cmd"
$pricingCfg = Join-Path $scriptDir "ccusage-pricing.json"
# Trailing arguments the wrapper appends when the caller did not pass --config.
$cfgArgs = " --config " + $pricingCfg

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

# Save the caller environment before injecting anything.
$saved = @{}
foreach ($name in @("USERPROFILE", "HOME", "ANTIGRAVITY_DATA_DIR", "DO_NOT_TRACK", "TMP", "TEMP", "PATH",
                    "CCUSAGE_ALL_TMPDIR",
                    "CCUSAGE_ARGS_FILE", "CCUSAGE_AG_FILE", "CCUSAGE_AG_EXIST", "CCUSAGE_DNT_FILE",
                    "CCUSAGE_FILES", "CCUSAGE_ROOTS_FILE", "CCUSAGE_EXIT")) {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
}

$argsFile = Join-Path $root "args.txt"
$agFile = Join-Path $root "agdir.txt"
$agExist = Join-Path $root "agexist.txt"
$dntFile = Join-Path $root "dnt.txt"
$filesFile = Join-Path $root "files.txt"
$rootsFile = Join-Path $root "roots.txt"
$env:CCUSAGE_ARGS_FILE = $argsFile
$env:CCUSAGE_AG_FILE = $agFile
$env:CCUSAGE_AG_EXIST = $agExist
$env:CCUSAGE_DNT_FILE = $dntFile
$env:CCUSAGE_FILES = $filesFile
$env:CCUSAGE_ROOTS_FILE = $rootsFile

$stub = @'
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest)
Set-Content -LiteralPath $env:CCUSAGE_ARGS_FILE -Value (($Rest -join " "))
Set-Content -LiteralPath $env:CCUSAGE_AG_FILE -Value ([string]$env:ANTIGRAVITY_DATA_DIR)
Set-Content -LiteralPath $env:CCUSAGE_DNT_FILE -Value ([string]$env:DO_NOT_TRACK)
if ($env:ANTIGRAVITY_DATA_DIR -and (Test-Path -LiteralPath $env:ANTIGRAVITY_DATA_DIR)) {
    Set-Content -LiteralPath $env:CCUSAGE_AG_EXIST -Value "exists"
}
$names = @()
$rootLines = @()
$ag = [string]$env:ANTIGRAVITY_DATA_DIR
if ($ag) {
    foreach ($p in $ag.Split(",")) {
        $c = Join-Path $p "conversations"
        if (Test-Path -LiteralPath $c) {
            $files = @(Get-ChildItem -LiteralPath $c -File)
            $fileNames = @($files | ForEach-Object { $_.Name })
            $hashes = @($files | ForEach-Object { $_.Name + "=" + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.Substring(0, 8) })
            $names += $fileNames
            $rootLines += ($p + "|" + ($fileNames -join ",") + "|" + ($hashes -join ","))
        }
    }
}
Set-Content -LiteralPath $env:CCUSAGE_FILES -Value ($names -join ",")
Set-Content -LiteralPath $env:CCUSAGE_ROOTS_FILE -Value ($rootLines -join "`n")
if ($env:CCUSAGE_EXIT) { exit [int]$env:CCUSAGE_EXIT }
exit 0
'@
Set-Content -LiteralPath (Join-Path $bin "ccusage.ps1") -Value $stub -Encoding ASCII

# A native .cmd stub that writes to stderr and exits 2, for the PS 5.1 path.
$binNative = Join-Path $root "bin-native"
New-Item -ItemType Directory -Force -Path $binNative | Out-Null
$nativeStub = @"
@echo off
echo native-stderr 1>&2
exit /b 2
"@
Set-Content -LiteralPath (Join-Path $binNative "ccusage.cmd") -Value $nativeStub -Encoding ASCII

# Native stubs that succeed with one JSON line on stdout and a warning on
# stderr (plus a failing variant) for the notice / JSON-purity tests.
$binWarn = Join-Path $root "bin-warn"
$binWarnFail = Join-Path $root "bin-warn-fail"
New-Item -ItemType Directory -Force -Path $binWarn, $binWarnFail | Out-Null
$warnStub = @"
@echo off
echo {"totals":{"totalCost":0}}
echo stderr-warning-line 1>&2
exit /b 0
"@
Set-Content -LiteralPath (Join-Path $binWarn "ccusage.cmd") -Value $warnStub -Encoding ASCII
$warnFailStub = $warnStub -replace 'exit /b 0', 'exit /b 3'
Set-Content -LiteralPath (Join-Path $binWarnFail "ccusage.cmd") -Value $warnFailStub -Encoding ASCII

$env:USERPROFILE = $fakeHome
$env:HOME = $fakeHome
$env:TMP = $tmp
$env:TEMP = $tmp
$env:PATH = $bin + ";" + $saved["PATH"]
Remove-Item Env:ANTIGRAVITY_DATA_DIR -ErrorAction SilentlyContinue
Remove-Item Env:DO_NOT_TRACK -ErrorAction SilentlyContinue
Remove-Item Env:CCUSAGE_EXIT -ErrorAction SilentlyContinue

function Reset-Results {
    foreach ($f in @($argsFile, $agFile, $agExist, $dntFile, $filesFile, $rootsFile)) {
        Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
    }
}
function Invoke-Script([object[]]$scriptArgs) {
    Reset-Results
    # The wrapper writes diagnostics to [Console]::Error (real process stderr),
    # which PowerShell's *>&1 stream merge does not capture in-process. Redirect
    # it to a StringWriter so tests can assert on those messages.
    $sw = New-Object System.IO.StringWriter
    $oldErr = [Console]::Error
    [Console]::SetError($sw)
    try {
        $out = & $script @scriptArgs *>&1
    } finally {
        [Console]::SetError($oldErr)
    }
    $script:consoleErr = $sw.ToString()
    return ,@($out)
}
function Temp-Roots {
    return @(Get-ChildItem -LiteralPath $tmp -Directory -Filter "ccusage-all-*" -ErrorAction SilentlyContinue)
}
function Names-Of($line) {
    $parts = $line.Split("|")
    if ($parts.Count -lt 2) { return @() }
    return @($parts[1].Split(",") | Where-Object { $_ })
}

try {
    # 1. snapshot under system temp, complete WAL set, cleaned afterwards
    $out = Invoke-Script @()
    Assert-That ($LASTEXITCODE -eq 0) "no-arg run exits 0"
    Assert-That ((Get-Content -LiteralPath $argsFile -Raw).Trim() -eq ("daily" + $cfgArgs)) "no args routes to daily"
    $agDir = (Get-Content -LiteralPath $agFile -Raw).Trim()
    Assert-That ($agDir.StartsWith($tmp, [System.StringComparison]::OrdinalIgnoreCase)) "snapshot root is under TMP"
    Assert-That ((Get-Content -LiteralPath $agExist -Raw).Trim() -eq "exists") "snapshot exists while ccusage runs"
    $rootLines = @(Get-Content -LiteralPath $rootsFile | Where-Object { $_ })
    Assert-That ($rootLines.Count -eq 1) "exactly one snapshot root for one source"
    $names = @(Names-Of $rootLines[0])
    Assert-That (($names -join ",") -eq "a.db,a.db-shm,a.db-wal") "exact SQLite file set copied"
    Assert-That (-not (Test-Path -LiteralPath $agDir)) "snapshot removed after exit"
    Assert-That ((Temp-Roots).Count -eq 0) "no ccusage-all temp dir left behind"
    Assert-That (-not (Test-Path -LiteralPath (Join-Path $scriptDir "tmp"))) "no tmp/ created in repo"
    $parentTmp = Join-Path (Split-Path $scriptDir -Parent) "tmp"
    Assert-That (-not (Test-Path -LiteralPath (Join-Path $parentTmp "ccusage-home"))) "no legacy tmp/ccusage-home in parent"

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
        @{ Args = @("-j"); Expect = "daily -j" },
        @{ Args = @("monthly", "--json"); Expect = "monthly --json" },
        @{ Args = @("--since", "2026-11-01"); Expect = "daily --since 2026-11-01" },
        @{ Args = @("--version"); Expect = "--version"; Passthrough = $true },
        @{ Args = @("--help"); Expect = "--help"; Passthrough = $true },
        @{ Args = @("-h"); Expect = "-h"; Passthrough = $true },
        @{ Args = @("-V"); Expect = "-V"; Passthrough = $true },
        @{ Args = @("-v"); Expect = "-v"; Passthrough = $true },
        @{ Args = @("-r"); Expect = "daily -r" },
        @{ Args = @("weekly"); Expect = "weekly" },
        @{ Args = @("antigravity", "daily"); Expect = "antigravity daily" }
    )
    foreach ($case in $cases) {
        $out = Invoke-Script $case.Args
        $actual = (Get-Content -LiteralPath $argsFile -Raw).Trim()
        $expected = $case.Expect
        if (-not $case.Passthrough) { $expected += $cfgArgs }
        Assert-That ($actual -ceq $expected) ("routes " + ($case.Args -join " ") + " -> " + $expected)
    }

    # 3b. help/version passthrough must not build a snapshot or override
    #     ANTIGRAVITY_DATA_DIR (short-circuit before any temp/copy work).
    $out = Invoke-Script @("--version")
    Assert-That ([string]::IsNullOrEmpty((Get-Content -LiteralPath $agFile -Raw).Trim())) "passthrough does not set ANTIGRAVITY_DATA_DIR"
    Assert-That ((Temp-Roots).Count -eq 0) "passthrough creates no temp snapshot"

    # 3c. bundled pricing overrides are injected; a caller --config always wins
    Assert-That (Test-Path -LiteralPath $pricingCfg -PathType Leaf) "bundled pricing overrides file exists beside the script"
    $pbytes = [IO.File]::ReadAllBytes($pricingCfg)
    $pbom = ($pbytes.Length -ge 3) -and ($pbytes[0] -eq 239) -and ($pbytes[1] -eq 187) -and ($pbytes[2] -eq 191)
    Assert-That (-not $pbom) "pricing overrides file has no BOM"
    $pjson = $null
    try { $pjson = (Get-Content -LiteralPath $pricingCfg -Raw) | ConvertFrom-Json } catch { }
    Assert-That (($null -ne $pjson) -and ($null -ne $pjson.defaults.pricingOverrides.'big-pickle') -and ($null -ne $pjson.defaults.pricingOverrides.'gemini-4-hydrogen-tiered-high')) "pricing overrides cover big-pickle and gemini-4-hydrogen-tiered-high"
    $out = Invoke-Script @("--since", "2026-11-01")
    $actual = (Get-Content -LiteralPath $argsFile -Raw).Trim()
    Assert-That ($actual -ceq ("daily --since 2026-11-01 --config " + $pricingCfg)) "pricing config appended to routed args"
    $out = Invoke-Script @("daily", "--config", "C:\custom\ccusage.json")
    $actual = (Get-Content -LiteralPath $argsFile -Raw).Trim()
    Assert-That ($actual -ceq "daily --config C:\custom\ccusage.json") "caller --config wins and is not duplicated"
    $out = Invoke-Script @("daily", "--config=C:\custom\ccusage.json")
    $actual = (Get-Content -LiteralPath $argsFile -Raw).Trim()
    Assert-That ($actual -ceq "daily --config=C:\custom\ccusage.json") "caller --config=value wins and is not duplicated"

    # 4. exit code passthrough (.ps1 and .cmd) and cleanup after failure
    $env:CCUSAGE_EXIT = "2"
    $out = Invoke-Script @()
    Assert-That ($LASTEXITCODE -eq 2) "ps1 passes exit code 2"
    Assert-That ((Temp-Roots).Count -eq 0) "temp cleaned after non-zero exit"
    Reset-Results
    & $cmd *>&1 | Out-Null
    Assert-That ($LASTEXITCODE -eq 2) "cmd passes exit code 2"
    Remove-Item Env:CCUSAGE_EXIT -ErrorAction SilentlyContinue

    # 5. a locked database family is excluded but healthy families in the
    #    same source root are still snapshotted (per-family exclusion).
    $locked = Join-Path $ant "locked.db"
    Set-Content -LiteralPath $locked -Value "locked" -NoNewline
    $handle = [System.IO.File]::Open($locked, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
    try {
        $out = Invoke-Script @()
    } finally {
        $handle.Close()
        Remove-Item -LiteralPath $locked -Force -ErrorAction SilentlyContinue
    }
    $text = ($out -join "`n") + "`n" + $script:consoleErr
    Assert-That ($text -match "skipped 1 locked or unreadable") "locked file reports skipped count"
    Assert-That ($text -match "1 database famil") "locked file reports the excluded family"
    # The healthy family "a" must still be present in the snapshot root.
    $rootLines = @(Get-Content -LiteralPath $rootsFile | Where-Object { $_ })
    Assert-That ($rootLines.Count -eq 1) "one snapshot root survives"
    $names = @(Names-Of $rootLines[0])
    Assert-That (($names -join ",") -eq "a.db,a.db-shm,a.db-wal") "healthy family kept while locked family dropped"

    # 6. two roots with same DB name are kept apart (no WAL mix)
    $r1 = Join-Path $root "r1"
    $r2 = Join-Path $root "r2"
    New-Item -ItemType Directory -Force -Path (Join-Path $r1 "conversations"), (Join-Path $r2 "conversations") | Out-Null
    $noAgHome = Join-Path $root "noag"
    New-Item -ItemType Directory -Force -Path $noAgHome | Out-Null
    $env:USERPROFILE = $noAgHome
    $env:HOME = $noAgHome
    Set-Content -LiteralPath (Join-Path $r1 "conversations\same.db") -Value "content-one" -NoNewline
    Set-Content -LiteralPath (Join-Path $r2 "conversations\same.db") -Value "content-two" -NoNewline
    Set-Content -LiteralPath (Join-Path $r1 "conversations\same.db-wal") -Value "wal-one" -NoNewline
    $env:ANTIGRAVITY_DATA_DIR = ($r1 + "," + $r2)
    $out = Invoke-Script @()
    $rootLines = @(Get-Content -LiteralPath $rootsFile | Where-Object { $_ })
    Assert-That ($rootLines.Count -eq 2) "two user roots produce two snapshots"
    $r1Names = @(Names-Of $rootLines[0])
    $r2Names = @(Names-Of $rootLines[1])
    # HashSet enumeration order is not guaranteed, so identify roots by content.
    $lineWithWal = $null
    $lineNoWal = $null
    foreach ($line in $rootLines) {
        if ($line -match "same\.db-wal") { $lineWithWal = $line } else { $lineNoWal = $line }
    }
    Assert-That ($null -ne $lineWithWal) "one snapshot contains the WAL pair"
    Assert-That ($null -ne $lineNoWal) "the other snapshot has only the db"
    $withWalNames = @(Names-Of $lineWithWal)
    $noWalNames = @(Names-Of $lineNoWal)
    Assert-That (($withWalNames -join ",") -eq "same.db,same.db-wal") "root with WAL keeps its pair"
    Assert-That (($noWalNames -join ",") -eq "same.db") "root without WAL keeps only its own db"
    # Verify each snapshot's same.db hash matches its distinct source content.
    $srcOne = (Get-FileHash -LiteralPath (Join-Path $r1 "conversations\same.db") -Algorithm SHA256).Hash.Substring(0, 8)
    $srcTwo = (Get-FileHash -LiteralPath (Join-Path $r2 "conversations\same.db") -Algorithm SHA256).Hash.Substring(0, 8)
    Assert-That ($srcOne -ne $srcTwo) "two same-named DBs have different source content"
    $snapHashes = @()
    foreach ($line in $rootLines) {
        $parts = @($line.Split("|"))
        if ($parts.Count -lt 3) { continue }
        $h = @($parts[2].Split(",") | Where-Object { $_ -match "^same\.db=" })
        foreach ($item in $h) { $snapHashes += ($item -replace "^same\.db=", "") }
    }
    $snapHashes = @($snapHashes | Sort-Object)
    $srcSorted = @($srcOne, $srcTwo) | Sort-Object
    Assert-That (($snapHashes -join ",") -eq ($srcSorted -join ",")) "snapshot db hashes match distinct sources"
    Assert-That ([Environment]::GetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", "Process") -eq ($r1 + "," + $r2)) "user ANTIGRAVITY_DATA_DIR restored"
    Remove-Item Env:ANTIGRAVITY_DATA_DIR -ErrorAction SilentlyContinue
    $env:USERPROFILE = $fakeHome
    $env:HOME = $fakeHome

    # 6b. explicit ANTIGRAVITY_DATA_DIR overrides discovery: even when the
    #     home still contains the default Antigravity data, only the explicit
    #     roots are snapshotted (matching ccusage's replacement semantics).
    $overrideOnly = Join-Path $root "override-only"
    New-Item -ItemType Directory -Force -Path (Join-Path $overrideOnly "conversations") | Out-Null
    Set-Content -LiteralPath (Join-Path $overrideOnly "conversations\explicit.db") -Value "explicit" -NoNewline
    # $fakeHome still has .gemini\antigravity-cli\conversations\a.db from setup.
    $env:ANTIGRAVITY_DATA_DIR = $overrideOnly
    $out = Invoke-Script @()
    $rootLines = @(Get-Content -LiteralPath $rootsFile | Where-Object { $_ })
    Assert-That ($rootLines.Count -eq 1) "explicit override produces exactly one snapshot root"
    $names = @(Names-Of $rootLines[0])
    Assert-That (($names -join ",") -eq "explicit.db") "explicit override excludes discovered default roots"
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

    # 9. native stderr + non-zero exit under PS 5.1 must not abort the wrapper
    $env:PATH = $binNative + ";" + $saved["PATH"]
    $out = Invoke-Script @()
    $text = ($out -join "`n")
    Assert-That ($LASTEXITCODE -eq 2) "native stderr stub exit code 2 is preserved"
    Assert-That ($text -match "native-stderr") "native stderr is visible to the caller"
    Assert-That ($text -notmatch "ERROR:") "native stderr did not trigger the wrapper catch"
    Assert-That ((Temp-Roots).Count -eq 0) "temp cleaned after native failure"
    $env:PATH = $savedPath

    # 9d. ccusage stderr warnings become stdout notices; successful --json/-j
    #     runs stay pure JSON and suppress notices; failing runs keep both.
    $env:PATH = $binWarn + ";" + $saved["PATH"]
    $out = Invoke-Script @("--json")
    $exitWarn = $LASTEXITCODE
    $text = ($out -join "`n")
    $jsonOk = $false
    try { $null = ($text | ConvertFrom-Json); $jsonOk = $true } catch { Write-Host ("      json parse error: " + $_.Exception.Message) }
    Assert-That ($exitWarn -eq 0) "warn stub --json run exits 0"
    Assert-That ($jsonOk) "successful --json output stays parseable"
    Assert-That ($text -notmatch "stderr-warning-line") "warning suppressed for successful --json"
    $out = Invoke-Script @("-j")
    $text = ($out -join "`n")
    Assert-That (($LASTEXITCODE -eq 0) -and ($text -notmatch "stderr-warning-line")) "-j is recognized as JSON mode"
    $out = Invoke-Script @()
    $text = ($out -join "`n")
    Assert-That ($LASTEXITCODE -eq 0) "warn stub text run exits 0"
    Assert-That ($text -match '\[ccusage [^\]]+\]\s+stderr-warning-line') "text mode republishes stderr warning on stdout with notice prefix"
    Assert-That ($text -notmatch "NativeCommandError") "captured warning produces no NativeCommandError"
    $env:PATH = $binWarnFail + ";" + $saved["PATH"]
    $out = Invoke-Script @("--json")
    $text = ($out -join "`n")
    Assert-That ($LASTEXITCODE -eq 3) "failing --json run preserves exit code 3"
    Assert-That ($text -match '\[ccusage [^\]]+\]\s+stderr-warning-line') "failing --json run still shows notices"
    $env:PATH = $savedPath

    # 9b. when every source fails, ANTIGRAVITY_DATA_DIR must point at an
    #     isolated empty root, not fall back to the locked originals.
    $onlyLocked = Join-Path $root "onlylocked"
    New-Item -ItemType Directory -Force -Path (Join-Path $onlyLocked ".gemini\antigravity-cli\conversations") | Out-Null
    Set-Content -LiteralPath (Join-Path $onlyLocked ".gemini\antigravity-cli\conversations\only.db") -Value "locked" -NoNewline
    $env:USERPROFILE = $onlyLocked
    $env:HOME = $onlyLocked
    $h2 = [System.IO.File]::Open((Join-Path $onlyLocked ".gemini\antigravity-cli\conversations\only.db"), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
    try {
        $out = Invoke-Script @()
    } finally {
        $h2.Close()
    }
    $agDir = (Get-Content -LiteralPath $agFile -Raw).Trim()
    Assert-That ($agDir -match "empty") "isolated empty root used instead of falling back"
    # The empty root must expose no snapshot files to ccusage.
    $rootLines = @(Get-Content -LiteralPath $rootsFile | Where-Object { $_ })
    $allNames = @()
    foreach ($line in $rootLines) { $allNames += @(Names-Of $line) }
    Assert-That ($allNames.Count -eq 0) "no snapshot files when the only source is locked"
    $env:USERPROFILE = $fakeHome
    $env:HOME = $fakeHome
    Remove-Item -LiteralPath $onlyLocked -Recurse -Force -ErrorAction SilentlyContinue

    # 9c. a comma-containing temp path must fail loudly (ccusage splits
    #     ANTIGRAVITY_DATA_DIR on commas, so a comma path would silently drop
    #     usage). Verify exit 1 and the CCUSAGE_ALL_TMPDIR hint on stderr.
    $commaTmp = Join-Path $root "tmp,withcomma"
    New-Item -ItemType Directory -Force -Path $commaTmp | Out-Null
    $env:TMP = $commaTmp
    $env:TEMP = $commaTmp
    $out = Invoke-Script @()
    $text = ($out -join "`n") + "`n" + $script:consoleErr
    Assert-That ($LASTEXITCODE -eq 1) "comma temp path fails with exit 1"
    Assert-That ($text -match "comma-free path") "comma temp path hints CCUSAGE_ALL_TMPDIR"
    $env:TMP = $tmp
    $env:TEMP = $tmp

    # 10. empty conversations directory does not warn or fail
    $emptyHome = Join-Path $root "emptyhome"
    New-Item -ItemType Directory -Force -Path (Join-Path $emptyHome ".gemini\antigravity-cli\conversations") | Out-Null
    $env:USERPROFILE = $emptyHome
    $env:HOME = $emptyHome
    $out = Invoke-Script @()
    Assert-That ($LASTEXITCODE -eq 0) "empty Antigravity dir exits 0"
    Assert-That (-not (($out -join "`n") -match "No Antigravity")) "no misleading empty-dir warning"
    $env:USERPROFILE = $fakeHome
    $env:HOME = $fakeHome

    # 11. no Antigravity directory at all
    $noneHome = Join-Path $root "nonehome"
    New-Item -ItemType Directory -Force -Path $noneHome | Out-Null
    $env:USERPROFILE = $noneHome
    $env:HOME = $noneHome
    $out = Invoke-Script @()
    Assert-That ($LASTEXITCODE -eq 0) "no Antigravity dir exits 0"
    Assert-That ([string]::IsNullOrEmpty((Get-Content -LiteralPath $agFile -Raw).Trim())) "no empty ANTIGRAVITY_DATA_DIR override"
    $env:USERPROFILE = $fakeHome
    $env:HOME = $fakeHome

    # 12. cmd entry point with normal arguments
    Reset-Results
    & $cmd weekly *>&1 | Out-Null
    Assert-That ($LASTEXITCODE -eq 0) "cmd normal run exits 0"
    Assert-That ((Get-Content -LiteralPath $argsFile -Raw).Trim() -eq ("weekly" + $cfgArgs)) "cmd passes weekly through"

    # 13. CCUSAGE_ALL_TMPDIR overrides the system temp location
    $customTmp = Join-Path $root "custom-tmp"
    New-Item -ItemType Directory -Force -Path $customTmp | Out-Null
    $env:CCUSAGE_ALL_TMPDIR = $customTmp
    $out = Invoke-Script @()
    $agDir = (Get-Content -LiteralPath $agFile -Raw).Trim()
    Assert-That ($agDir.StartsWith($customTmp, [System.StringComparison]::OrdinalIgnoreCase)) "CCUSAGE_ALL_TMPDIR is honored"
    Assert-That ((Get-ChildItem -LiteralPath $customTmp -Directory -Filter "ccusage-all-*" -ErrorAction SilentlyContinue).Count -eq 0) "custom tmp dir cleaned"
    Remove-Item Env:CCUSAGE_ALL_TMPDIR -ErrorAction SilentlyContinue

    # 14. sandbox fallback: when %TEMP% is not writable, snapshot goes under
    #     the script directory's tmp/ instead.
    # Point the script's own PSScriptRoot tmp at a controlled location by
    # invoking with a writable-but-not-the-system-temp path blocked. Instead of
    # fighting ACLs, simulate by making TMP point at a file (not a directory),
    # which forces GetTempPath + probe to fail.
    $blockFile = Join-Path $root "not-a-dir"
    Set-Content -LiteralPath $blockFile -Value "x" -NoNewline
    $env:TMP = $blockFile
    $env:TEMP = $blockFile
    # Record any pre-existing fallback dirs so cleanup only removes the ones
    # this test creates (never a concurrent instance's snapshot).
    $scriptTmp = Join-Path $scriptDir "tmp"
    $preExisting = @{}
    if (Test-Path -LiteralPath $scriptTmp) {
        foreach ($d in @(Get-ChildItem -LiteralPath $scriptTmp -Directory -Filter "ccusage-all-*" -ErrorAction SilentlyContinue)) {
            $preExisting[$d.Name] = $true
        }
    }
    $out = Invoke-Script @()
    $agDir = (Get-Content -LiteralPath $agFile -Raw).Trim()
    Assert-That ($agDir -match "tmp") "fallback uses a tmp/ directory"
    Assert-That (-not $agDir.StartsWith($blockFile, [System.StringComparison]::OrdinalIgnoreCase)) "fallback does not use the blocked temp"
    $env:TMP = $tmp
    $env:TEMP = $tmp
    # Remove only the fallback tmp/ dir created by this test, then drop the
    # parent if it became empty.
    if (Test-Path -LiteralPath $scriptTmp) {
        foreach ($d in @(Get-ChildItem -LiteralPath $scriptTmp -Directory -Filter "ccusage-all-*" -ErrorAction SilentlyContinue)) {
            if (-not $preExisting.ContainsKey($d.Name)) {
                Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        if (-not (Get-ChildItem -LiteralPath $scriptTmp -Force -ErrorAction SilentlyContinue)) {
            Remove-Item -LiteralPath $scriptTmp -Force -ErrorAction SilentlyContinue
        }
    }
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
