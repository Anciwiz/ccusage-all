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

    function Add-Dir($path) {
        if (-not $path) { return }
        if (-not (Test-Path -LiteralPath $path)) { return }
        $full = [System.IO.Path]::GetFullPath($path).TrimEnd("\", "/")
        [void]$dirs.Add($full)
    }

    # User-provided ANTIGRAVITY_DATA_DIR: snapshot it too instead of dropping it.
    if ($oldAg) {
        foreach ($p in $oldAg.Split(@(",", ";"), [System.StringSplitOptions]::RemoveEmptyEntries)) {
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
            Get-ChildItem -LiteralPath $gemini -Directory -Filter "antigravity*" -ErrorAction SilentlyContinue | ForEach-Object {
                $c = Join-Path $_.FullName "conversations"
                if (Test-Path -LiteralPath $c) { Add-Dir $c }
            }
        }
        $alt = Join-Path $realHome ".config\antigravity\conversations"
        if (Test-Path -LiteralPath $alt) { Add-Dir $alt }
    }

    $copied = 0
    $failed = 0
    $dirErrors = 0
    $index = 0

    foreach ($dir in $dirs) {
        $snap = Join-Path $work ("ag-" + $index)
        $conv = Join-Path $snap "conversations"
        New-Item -ItemType Directory -Force -Path $conv | Out-Null
        $index++
        $found = 0
        $items = $null
        try {
            $items = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction Stop)
        } catch {
            $dirErrors++
            [Console]::Error.WriteLine("WARN: could not list " + $dir + " (" + $_.Exception.Message + ")")
            continue
        }
        foreach ($f in $items) {
            if ($f.Name -notmatch "\.(db|db-wal|db-shm)$") { continue }
            $found++
            try {
                Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $conv $f.Name) -Force -ErrorAction Stop
                $copied++
            } catch {
                $failed++
                [Console]::Error.WriteLine("WARN: could not copy " + $f.FullName + " (" + $_.Exception.Message + ")")
            }
        }
        # Keep one snapshot root per source directory so same-named files and
        # their WAL/SHM sets never get mixed across roots.
        if ($found -gt 0 -and (Test-Path -LiteralPath $conv)) {
            [void]$snapRoots.Add($snap)
        } else {
            Remove-Item -LiteralPath $snap -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    if ($failed -gt 0) {
        Write-Warning ("Skipped " + $failed + " locked or unreadable database file(s); usage may be incomplete.")
    }
    if ($dirErrors -gt 0) {
        Write-Warning ("Could not read " + $dirErrors + " Antigravity source directory(ies); usage may be incomplete.")
    }

    if ($snapRoots.Count -gt 0) {
        [Environment]::SetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", ($snapRoots -join ","), "Process")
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
    }
}

exit $code
