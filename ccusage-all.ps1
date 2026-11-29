# ccusage-all.ps1
# Run ccusage against a read-only snapshot of Antigravity's SQLite databases.
#
# Why: on Windows the Antigravity hub keeps its conversation databases open,
# so ccusage cannot read them in place. ANTIGRAVITY_DATA_DIR is respected by
# ccusage and replaces the default Antigravity roots, so we point it at a
# temporary copy instead of faking the whole home directory.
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
} elseif ($args[0] -in @("-h", "--help", "-V", "--version")) {
    $cmdArgs = $args
} elseif ($args[0].ToString().StartsWith("-")) {
    $cmdArgs = @("daily") + $args
} else {
    $cmdArgs = $args
}

$oldAg = [Environment]::GetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", "Process")
$oldDnt = [Environment]::GetEnvironmentVariable("DO_NOT_TRACK", "Process")
$work = $null
$code = 0

try {
    $tempRoot = [System.IO.Path]::GetTempPath()
    $work = Join-Path $tempRoot ("ccusage-all-" + [guid]::NewGuid().ToString("N"))
    $agRoot = Join-Path $work "antigravity"
    $conv = Join-Path $agRoot "conversations"
    New-Item -ItemType Directory -Force -Path $conv | Out-Null

    $roots = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)

    # User-provided ANTIGRAVITY_DATA_DIR: snapshot it too instead of dropping it.
    if ($oldAg) {
        foreach ($p in $oldAg.Split(@(",", ";"), [System.StringSplitOptions]::RemoveEmptyEntries)) {
            $p = $p.Trim()
            if (-not $p) { continue }
            if (Test-Path (Join-Path $p "conversations")) {
                [void]$roots.Add((Join-Path $p "conversations"))
            } elseif (Test-Path $p) {
                [void]$roots.Add($p)
            }
        }
    }

    # Dynamic discovery: antigravity, antigravity-cli, antigravity-ide, ...
    $gemini = Join-Path $realHome ".gemini"
    if (Test-Path $gemini) {
        Get-ChildItem -LiteralPath $gemini -Directory -Filter "antigravity*" -ErrorAction SilentlyContinue | ForEach-Object {
            $c = Join-Path $_.FullName "conversations"
            if (Test-Path $c) { [void]$roots.Add($c) }
        }
    }
    $alt = Join-Path $realHome ".config\antigravity\conversations"
    if (Test-Path $alt) { [void]$roots.Add($alt) }

    $copied = 0
    $failed = 0
    foreach ($dir in $roots) {
        foreach ($f in Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue) {
            if ($f.Name -notmatch "\.(db|db-wal|db-shm)$") { continue }
            try {
                Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $conv $f.Name) -Force -ErrorAction Stop
                $copied++
            } catch {
                $failed++
                [Console]::Error.WriteLine("WARN: could not copy " + $f.FullName + " (" + $_.Exception.Message + ")")
            }
        }
    }

    if ($failed -gt 0) {
        Write-Warning ("Skipped " + $failed + " locked or unreadable database file(s); usage may be incomplete.")
    }
    if ($copied -eq 0 -and $roots.Count -gt 0) {
        Write-Warning "No Antigravity database files could be copied; Antigravity usage will be missing."
    }

    [Environment]::SetEnvironmentVariable("ANTIGRAVITY_DATA_DIR", $agRoot, "Process")
    if (-not $oldDnt) {
        [Environment]::SetEnvironmentVariable("DO_NOT_TRACK", "1", "Process")
    }

    & ccusage @cmdArgs
    $code = $LASTEXITCODE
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
