# ccusage-all.ps1
# Run ccusage against a read-only snapshot of Antigravity's SQLite databases.
#
# Why: inside a sandboxed coding agent the home directory is read-only, so
# Antigravity's WAL-mode SQLite databases cannot be opened in place (SQLite
# needs write access to the -shm file even for read-only opens). ANTIGRAVITY_DATA_DIR
# is honored by ccusage and replaces the default Antigravity roots, so we point
# it at a writable temporary snapshot instead of faking the whole home directory.
#
# Companion files (keep them beside this script):
#   ccusage-pricing.json  pricing overrides for models missing from ccusage's
#                         price table. It is passed with --config unless the
#                         caller supplied --config/--config=... themselves.
#   ccusage-all.cmd       cmd.exe entry point.
# Without the pricing file, models such as big-pickle and
# gemini-4-hydrogen-tiered-high are reported as unpriced/free and ccusage logs
# "Missing pricing" warnings.
#
# Warnings: ccusage writes warnings to stderr. A Windows PowerShell 5.1 caller
# that redirects stderr (for example "ccusage-all --json 2>&1 | Out-String")
# would otherwise see NativeCommandError noise and a bogus non-zero status.
# This wrapper captures ccusage's stdout and stderr separately, replays stdout
# verbatim, and republishes stderr lines on stdout as notices prefixed with
# "[ccusage <tip>] " (U+63D0 U+793A). When --json (or -j) is passed and the exit code is 0 the
# notices are suppressed so the JSON output stays parseable. Notices are shown
# for text output and for any failing run. Wrapper diagnostics (snapshot
# warnings, fatal errors) still go to stderr.
#
# Compatible with Windows PowerShell 5.1. Keep this file pure ASCII.

$ErrorActionPreference = "Stop"

if (-not (Get-Command ccusage -ErrorAction SilentlyContinue)) {
    [Console]::Error.WriteLine("ccusage not found. Install it first: npm install -g ccusage")
    exit 1
}

$realHome = $env:USERPROFILE
if (-not $realHome) { $realHome = $env:HOME }

# Route arguments. --all is accepted for compatibility but every detected
# agent is already included by default in ccusage 20.x.
$cmdArgs = @()
$isPassthrough = $false
if ($args.Count -eq 0) {
    $cmdArgs = @("daily")
} else {
    $first = [string]$args[0]
    if ($first -cin @("-h", "--help", "-v", "-V", "--version")) {
        $cmdArgs = $args
        $isPassthrough = $true
    } elseif ($first.StartsWith("-")) {
        $cmdArgs = @("daily") + $args
    } else {
        $cmdArgs = $args
    }
}

# Notices use the same "[ccusage <tip>] " prefix (U+63D0 U+793A) as the local daily-report
# wrapper. The two CJK code points are built from numeric values so the
# script itself stays pure ASCII (safe for Windows PowerShell 5.1).
$noticePrefix = "[ccusage " + [char]0x63D0 + [char]0x793A + "] "

$oldAg = [Environment]::GetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", "Process")
$oldDnt = [Environment]::GetEnvironmentVariable("DO_NOT_TRACK", "Process")
$work = $null
$code = 0

function Add-Dir($path) {
    if (-not $path) { return }
    if (-not (Test-Path -LiteralPath $path -PathType Container)) { return }
    try {
        $full = (Resolve-Path -LiteralPath $path -ErrorAction Stop).ProviderPath
    } catch {
        return
    }
    # Only trim the trailing separator when it is not a drive root ("C:\").
    $driveRoot = ($full.Length -eq 3 -and $full[1] -eq ":")
    if (-not $driveRoot) { $full = $full.TrimEnd("\", "/") }
    [void]$dirs.Add($full)
}

try {
    if (-not $isPassthrough) {
    # Bundled pricing overrides for models absent from ccusage's built-in
    # price table. A caller-supplied --config wins; never pass two.
    $pricingFile = Join-Path $PSScriptRoot "ccusage-pricing.json"
    $pricingWarning = $null
    $isJson = $false
    $hasConfigArg = $false
    foreach ($a in $cmdArgs) {
        $s = [string]$a
        if ($s -match '^--config(=|$)') { $hasConfigArg = $true }
        if ($s -match '^(--json|-j)$') { $isJson = $true }
    }
    if (-not $hasConfigArg) {
        if (Test-Path -LiteralPath $pricingFile -PathType Leaf) {
            $cmdArgs = $cmdArgs + @("--config", $pricingFile)
        } else {
            $pricingWarning = "pricing overrides file not found at " + $pricingFile + "; models missing from ccusage's price table may be reported as free."
        }
    }

    # Pick a writable temp root: explicit override first, then the system temp
    # path, then a fallback to a tmp/ dir beside this script when a strict
    # workspace sandbox denies writes to the system temp path.
    $tmpBase = $null
    $overrideTmp = $env:CCUSAGE_ALL_TMPDIR
    if (-not [string]::IsNullOrWhiteSpace($overrideTmp)) {
        $tmpBase = $overrideTmp.Trim()
    } else {
        $sysTemp = [System.IO.Path]::GetTempPath()
        $probe = Join-Path $sysTemp ("ccusage-all-probe-" + [guid]::NewGuid().ToString("N"))
        try {
            # A file-write probe is more reliable than New-Item -Force, which
            # can swallow errors when the parent path is not a real directory.
            [System.IO.Directory]::CreateDirectory($sysTemp) | Out-Null
            [System.IO.File]::WriteAllText($probe, "x")
            try {
                [System.IO.File]::Delete($probe)
            } catch {
                # A lingering probe file is harmless; a delete failure must not
                # mark an otherwise writable temp path as unusable.
            }
            $tmpBase = $sysTemp
        } catch {
            if ($PSScriptRoot) {
                # Fallback beside the script; probe it the same way so a
                # read-only script directory fails with a useful hint instead
                # of an opaque New-Item error later.
                $fallback = Join-Path $PSScriptRoot "tmp"
                $fprobe = Join-Path $fallback ("ccusage-all-probe-" + [guid]::NewGuid().ToString("N"))
                try {
                    [System.IO.Directory]::CreateDirectory($fallback) | Out-Null
                    [System.IO.File]::WriteAllText($fprobe, "x")
                    try { [System.IO.File]::Delete($fprobe) } catch { }
                    $tmpBase = $fallback
                } catch {
                    [Console]::Error.WriteLine("script directory is not writable either; set CCUSAGE_ALL_TMPDIR to a writable, comma-free path")
                    $code = 1
                    exit $code
                }
            } else {
                [Console]::Error.WriteLine("could not determine a writable temp directory; set CCUSAGE_ALL_TMPDIR to a writable, comma-free path")
                $code = 1
                exit $code
            }
        }
    }
    # A comma in the snapshot path would be split by ccusage's comma-separated
    # ANTIGRAVITY_DATA_DIR syntax, silently dropping usage. Avoid it up front;
    # if the fallback script-directory path still contains one, fail loudly.
    if ($tmpBase.Contains(",")) {
        if (-not [string]::IsNullOrWhiteSpace($overrideTmp)) {
            [Console]::Error.WriteLine("CCUSAGE_ALL_TMPDIR contains a comma; set it to a comma-free path")
        } else {
            [Console]::Error.WriteLine("temp path contains a comma; set CCUSAGE_ALL_TMPDIR to a comma-free path")
        }
        $code = 1
        exit $code
    }
    $work = Join-Path $tmpBase ("ccusage-all-" + [guid]::NewGuid().ToString("N"))

    $dirs = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)
    $snapRoots = New-Object System.Collections.Generic.List[string]
    $dirErrors = 0

    if ($oldAg) {
        # Explicit ANTIGRAVITY_DATA_DIR overrides discovery, matching ccusage's
        # replacement semantics. Snapshot only those roots; do not scan the
        # default .gemini locations, or an isolation/empty override would be
        # silently polluted by the machine's real data.
        foreach ($p in $oldAg.Split(",")) {
            $p = $p.Trim()
            if (-not $p) { continue }
            if (Test-Path -LiteralPath (Join-Path $p "conversations") -PathType Container) {
                Add-Dir (Join-Path $p "conversations")
            } else {
                Add-Dir $p
            }
        }
    } elseif ($realHome) {
        # Dynamic discovery: antigravity, antigravity-cli, antigravity-ide, ...
        $gemini = Join-Path $realHome ".gemini"
        if (Test-Path -LiteralPath $gemini -PathType Container) {
            $agDirs = @()
            try {
                $agDirs = @(Get-ChildItem -LiteralPath $gemini -Directory -Filter "antigravity*" -ErrorAction Stop)
            } catch {
                $dirErrors++
                [Console]::Error.WriteLine("could not list " + $gemini + " (" + $_.Exception.Message + ")")
            }
            foreach ($d in $agDirs) {
                $c = Join-Path $d.FullName "conversations"
                if (Test-Path -LiteralPath $c -PathType Container) { Add-Dir $c }
            }
        }
        $alt = Join-Path $realHome ".config\antigravity\conversations"
        if (Test-Path -LiteralPath $alt -PathType Container) { Add-Dir $alt }
    }

    $failedFiles = 0
    $failedRoots = 0
    $skippedDbs = 0
    $index = 0

    foreach ($dir in $dirs) {
        $snap = Join-Path $work ("ag-" + $index)
        $conv = Join-Path $snap "conversations"
        New-Item -ItemType Directory -Force -Path $conv | Out-Null
        $index++

        $items = @()
        try {
            $items = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction Stop)
        } catch {
            $dirErrors++
            [Console]::Error.WriteLine("could not list " + $dir + " (" + $_.Exception.Message + ")")
            Remove-Item -LiteralPath $snap -Recurse -Force -ErrorAction SilentlyContinue
            continue
        }

        # Group files by SQLite database family: <stem>.db, <stem>.db-wal, <stem>.db-shm.
        $families = @{}
        foreach ($f in $items) {
            if ($f.Name -notmatch "\.(db|db-wal|db-shm)$") { continue }
            $stem = $f.Name -replace "\.(db|db-wal|db-shm)$", ""
            if (-not $families.ContainsKey($stem)) { $families[$stem] = @() }
            $families[$stem] += $f
        }

        if ($families.Count -eq 0) {
            Remove-Item -LiteralPath $snap -Recurse -Force -ErrorAction SilentlyContinue
            continue
        }

        # Copy each database family atomically: if any member fails, drop the
        # whole family (and only that family) to avoid feeding ccusage an
        # incomplete .db/.db-wal/.db-shm set.
        $rootKept = $false
        foreach ($stem in $families.Keys) {
            $familyOk = $true
            $copiedNow = @()
            foreach ($f in $families[$stem]) {
                try {
                    Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $conv $f.Name) -Force -ErrorAction Stop
                    $copiedNow += $f.Name
                } catch {
                    $familyOk = $false
                    $failedFiles++
                    [Console]::Error.WriteLine("could not copy " + $f.FullName + " (" + $_.Exception.Message + ")")
                }
            }
            if ($familyOk) {
                $rootKept = $true
            } else {
                $skippedDbs++
                foreach ($n in $copiedNow) {
                    Remove-Item -LiteralPath (Join-Path $conv $n) -Force -ErrorAction SilentlyContinue
                }
            }
        }

        if ($rootKept) {
            [void]$snapRoots.Add($snap)
        } else {
            $failedRoots++
            Remove-Item -LiteralPath $snap -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    if ($failedFiles -gt 0) {
        [Console]::Error.WriteLine("WARNING: skipped " + $failedFiles + " locked or unreadable file(s) across " + $skippedDbs + " database family(ies); those databases are excluded.")
    }
    if ($dirErrors -gt 0) {
        [Console]::Error.WriteLine("WARNING: could not read " + $dirErrors + " Antigravity source directory(ies); usage may be incomplete.")
    }

    if ($snapRoots.Count -gt 0) {
        [Environment]::SetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", ($snapRoots -join ","), "Process")
    } elseif ($failedRoots -gt 0 -or $dirErrors -gt 0) {
        # Some sources were discovered but nothing could be copied. Point
        # ccusage at an isolated empty root so it does not fall back to the
        # locked originals. ccusage 20.x treats ANTIGRAVITY_DATA_DIR as a
        # replacement, so this keeps Antigravity empty instead of re-reading it.
        $empty = Join-Path $work "empty"
        New-Item -ItemType Directory -Force -Path (Join-Path $empty "conversations") | Out-Null
        [Environment]::SetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", $empty, "Process")
    }
    if ([string]::IsNullOrEmpty($oldDnt)) {
        [Environment]::SetEnvironmentVariable("DO_NOT_TRACK", "1", "Process")
    }
    } # end if (-not $isPassthrough)

    # Resolve ccusage. Prefer the native .cmd shim over npm's .ps1 wrapper:
    # the wrapper re-wraps inner node stderr into nested error records, which
    # only adds noise. Use the .ps1 command when there is no sibling .cmd.
    $ccCmd = Get-Command ccusage -ErrorAction SilentlyContinue | Select-Object -First 1
    $ccPath = $null
    if ($ccCmd) {
        $ccPath = $ccCmd.Source
        if (-not $ccPath) { $ccPath = $ccCmd.Path }
        if (($ccCmd.CommandType -eq "ExternalScript") -and ($ccPath -like "*.ps1")) {
            $sibling = $ccPath.Substring(0, $ccPath.Length - 4) + ".cmd"
            if (Test-Path -LiteralPath $sibling -PathType Leaf) { $ccPath = $sibling }
        }
    }
    if (-not $ccPath) { throw "ccusage could not be resolved" }

    # PS 5.1 turns native stderr into ErrorRecord objects (or a terminating
    # error with ErrorActionPreference Stop) when the caller redirects it.
    # Relax ErrorActionPreference and merge stderr into the captured stream,
    # then split it back apart: stdout is replayed verbatim and stderr lines
    # are republished as notices on stdout.
    $stderrLines = New-Object System.Collections.Generic.List[string]
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $raw = & $ccPath @cmdArgs 2>&1
        $code = $LASTEXITCODE
        foreach ($item in @($raw)) {
            if ($item -is [System.Management.Automation.ErrorRecord]) {
                foreach ($ln in ($item.Exception.Message -split "`r?`n")) {
                    if ($ln.Trim().Length -gt 0) { $stderrLines.Add($ln.Trim()) }
                }
            } else {
                Write-Output ([string]$item)
            }
        }
    } finally {
        $ErrorActionPreference = $prevEap
    }
    if ($null -eq $code) { $code = 0 }
    if ((-not $isJson) -or ($code -ne 0)) {
        if ($pricingWarning) { Write-Output ($noticePrefix + $pricingWarning) }
        foreach ($ln in $stderrLines) { Write-Output ($noticePrefix + $ln) }
    }
} catch {
    [Console]::Error.WriteLine("ERROR: " + $_.Exception.Message)
    $code = 1
} finally {
    # Restore environment variables exactly. On PowerShell 7 passing $null to
    # SetEnvironmentVariable leaves an empty string behind, so delete the
    # variable explicitly when its original value was undefined.
    if ($null -eq $oldAg) {
        Remove-Item Env:ANTIGRAVITY_DATA_DIR -ErrorAction SilentlyContinue
    } else {
        [Environment]::SetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", $oldAg, "Process")
    }
    if ($null -eq $oldDnt) {
        Remove-Item Env:DO_NOT_TRACK -ErrorAction SilentlyContinue
    } else {
        [Environment]::SetEnvironmentVariable("DO_NOT_TRACK", $oldDnt, "Process")
    }
    if ($work -and (Test-Path -LiteralPath $work -ErrorAction SilentlyContinue)) {
        $removed = $false
        for ($attempt = 1; $attempt -le 3 -and -not $removed; $attempt++) {
            Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
            if (-not (Test-Path -LiteralPath $work)) { $removed = $true }
            elseif ($attempt -lt 3) { Start-Sleep -Milliseconds 150 }
        }
        if (-not $removed) {
            [Console]::Error.WriteLine("WARNING: could not remove snapshot directory; it may still contain private database copies: " + $work)
        }
        # If the fallback created an empty tmp/ beside the script, remove it.
        if ($tmpBase -and (Test-Path -LiteralPath $tmpBase) -and $tmpBase -eq (Join-Path $PSScriptRoot "tmp")) {
            try {
                if (-not (Get-ChildItem -LiteralPath $tmpBase -Force -ErrorAction Stop | Select-Object -First 1)) {
                    Remove-Item -LiteralPath $tmpBase -Force -ErrorAction SilentlyContinue
                }
            } catch { }
        }
    }
}

exit $code
