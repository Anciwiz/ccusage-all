# ccusage-all.ps1
# Run ccusage against a read-only snapshot of Antigravity's SQLite databases.
#
# Why: on Windows the Antigravity hub keeps its conversation databases open,
# so ccusage cannot read them in place. ANTIGRAVITY_DATA_DIR is honored by
# ccusage and replaces the default Antigravity roots, so we point it at
# temporary per-root snapshots instead of faking the whole home directory.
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
if ($args.Count -eq 0) {
    $cmdArgs = @("daily")
} else {
    $first = [string]$args[0]
    if ($first -cin @("-h", "--help", "-V", "--version")) {
        $cmdArgs = $args
    } elseif ($first.StartsWith("-")) {
        $cmdArgs = @("daily") + $args
    } else {
        $cmdArgs = $args
    }
}

$oldAg = [Environment]::GetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", "Process")
$oldDnt = [Environment]::GetEnvironmentVariable("DO_NOT_TRACK", "Process")
$work = $null
$code = 0

try {
    $tempRoot = [System.IO.Path]::GetTempPath()
    $work = Join-Path $tempRoot ("ccusage-all-" + [guid]::NewGuid().ToString("N"))

    $dirs = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)
    $snapRoots = New-Object System.Collections.Generic.List[string]
    $dirErrors = 0

    function Add-Dir($path) {
        if (-not $path) { return }
        if (-not (Test-Path -LiteralPath $path)) { return }
        $full = [System.IO.Path]::GetFullPath($path).TrimEnd("\", "/")
        [void]$dirs.Add($full)
    }

    # User-provided ANTIGRAVITY_DATA_DIR uses ccusage's comma-separated syntax.
    # Snapshot those roots too instead of dropping them.
    if ($oldAg) {
        foreach ($p in $oldAg.Split(",")) {
            $p = $p.Trim()
            if (-not $p) { continue }
            if (Test-Path -LiteralPath (Join-Path $p "conversations")) {
                Add-Dir (Join-Path $p "conversations")
            } else {
                Add-Dir $p
            }
        }
    }

    # Dynamic discovery: antigravity, antigravity-cli, antigravity-ide, ...
    if ($realHome) {
        $gemini = Join-Path $realHome ".gemini"
        if (Test-Path -LiteralPath $gemini) {
            $agDirs = @()
            try {
                $agDirs = @(Get-ChildItem -LiteralPath $gemini -Directory -Filter "antigravity*" -ErrorAction Stop)
            } catch {
                $dirErrors++
                [Console]::Error.WriteLine("WARN: could not list " + $gemini + " (" + $_.Exception.Message + ")")
            }
            foreach ($d in $agDirs) {
                $c = Join-Path $d.FullName "conversations"
                if (Test-Path -LiteralPath $c) { Add-Dir $c }
            }
        }
        $alt = Join-Path $realHome ".config\antigravity\conversations"
        if (Test-Path -LiteralPath $alt) { Add-Dir $alt }
    }

    $copied = 0
    $failedFiles = 0
    $failedRoots = 0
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
            [Console]::Error.WriteLine("WARN: could not list " + $dir + " (" + $_.Exception.Message + ")")
            Remove-Item -LiteralPath $snap -Recurse -Force -ErrorAction SilentlyContinue
            continue
        }

        $group = @($items | Where-Object { $_.Name -match "\.(db|db-wal|db-shm)$" })
        if ($group.Count -eq 0) {
            Remove-Item -LiteralPath $snap -Recurse -Force -ErrorAction SilentlyContinue
            continue
        }

        # Copy the whole .db/.db-wal/.db-shm group for one root; if any member
        # cannot be copied, exclude the root instead of feeding ccusage an
        # incomplete database.
        $rootOk = $true
        foreach ($f in $group) {
            try {
                Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $conv $f.Name) -Force -ErrorAction Stop
                $copied++
            } catch {
                $rootOk = $false
                $failedFiles++
                [Console]::Error.WriteLine("WARN: could not copy " + $f.FullName + " (" + $_.Exception.Message + ")")
            }
        }
        if ($rootOk) {
            [void]$snapRoots.Add($snap)
        } else {
            $failedRoots++
            Remove-Item -LiteralPath $snap -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    if ($failedFiles -gt 0) {
        Write-Warning ("Skipped " + $failedFiles + " locked or unreadable database file(s) in " + $failedRoots + " source root(s); those roots are excluded.")
    }
    if ($dirErrors -gt 0) {
        Write-Warning ("Could not read " + $dirErrors + " Antigravity source directory(ies); usage may be incomplete.")
    }

    if ($snapRoots.Count -gt 0) {
        [Environment]::SetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", ($snapRoots -join ","), "Process")
        if ($snapRoots.Count -gt 1 -and $tempRoot.Contains(",")) {
            Write-Warning "System temp path contains a comma; the ANTIGRAVITY_DATA_DIR list may be ambiguous."
        }
    }
    if ([string]::IsNullOrEmpty($oldDnt)) {
        [Environment]::SetEnvironmentVariable("DO_NOT_TRACK", "1", "Process")
    }

    # PS 5.1 turns native stderr into a terminating error when the caller
    # redirects it and ErrorActionPreference is Stop. Relax it around the call.
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & ccusage @cmdArgs
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    if ($null -eq $code) { $code = 0 }
} catch {
    [Console]::Error.WriteLine("ERROR: " + $_.Exception.Message)
    $code = 1
} finally {
    [Environment]::SetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", $oldAg, "Process")
    [Environment]::SetEnvironmentVariable("DO_NOT_TRACK", $oldDnt, "Process")
    if ($work -and (Test-Path -LiteralPath $work)) {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $work) {
            [Console]::Error.WriteLine("WARN: could not remove snapshot directory; it may still contain private database copies: " + $work)
        }
    }
}

exit $code
