<#
.SYNOPSIS
  Measures size, headless start and first-window time of one or more published D1V folders, for
  docs\RELEASE.md's budget and the ReadyToRun / Windows App SDK choices.

.DESCRIPTION
  For each folder under -Root that contains D1V.exe (or -Root itself):
    size and file count; D1V.exe --version wall time (first run = cold-ish, then warm);
    D1V.exe --demo --isolated --screenshot <png> with D1V_TEST_MODE=1: time until the PNG of the
    first frame exists, and peak working set of D1V.exe meanwhile.
  The screenshot runs open a window, so run this in an interactive desktop session only (session 0
  cannot draw WinUI). Every run uses scratch data folders under -Scratch (D1V_APP_DATA,
  D1V_LOCAL_HOME); --demo uses the in-process demo daemon, so no d1vd starts.

.EXAMPLE
  scripts\measure-startup.ps1 -Root C:\build\variants -Runs 5
  scripts\measure-startup.ps1 -Root "$env:LOCALAPPDATA\Programs\D1V Desktop" -Runs 3 -NoWindow
#>
param(
    [Parameter(Mandatory)] [string] $Root,
    [int] $Runs = 5,
    [string] $Scratch = (Join-Path $env:TEMP 'd1v-measure'),
    [int] $TimeoutSeconds = 60,
    # Only size and --version (for a session without a desktop).
    [switch] $NoWindow
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Scratch | Out-Null
$folders = if (Test-Path (Join-Path $Root 'D1V.exe')) { @(Get-Item $Root) } else { @(Get-ChildItem $Root -Directory | Where-Object { Test-Path (Join-Path $_.FullName 'D1V.exe') }) }
if (-not $folders) { throw "No D1V.exe in $Root or its subfolders" }

$saved = @{}; foreach ($n in 'D1V_TEST_MODE', 'D1V_APP_DATA', 'D1V_LOCAL_HOME') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
$report = @()
try {
    foreach ($folder in $folders) {
        $exe = Join-Path $folder.FullName 'D1V.exe'
        $files = Get-ChildItem $folder.FullName -Recurse -File
        $row = [ordered]@{ variant = $folder.Name; sizeMB = [math]::Round(($files | Measure-Object Length -Sum).Sum / 1MB, 1); files = $files.Count }

        $env:D1V_APP_DATA = Join-Path $Scratch "$($folder.Name)\app"; $env:D1V_LOCAL_HOME = Join-Path $Scratch "$($folder.Name)\local"
        $times = @()
        foreach ($i in 1..$Runs) { $sw = [Diagnostics.Stopwatch]::StartNew(); & $exe --version | Out-Null; $times += $sw.ElapsedMilliseconds }
        $row.versionMs = $times

        if (-not $NoWindow) {
            $env:D1V_TEST_MODE = '1'
            $first = @(); $peak = @()
            foreach ($i in 1..$Runs) {
                $png = Join-Path $Scratch "$($folder.Name)-$i.png"
                Remove-Item $png, "$png.error.txt" -ErrorAction SilentlyContinue
                $sw = [Diagnostics.Stopwatch]::StartNew()
                $p = Start-Process $exe -ArgumentList @('--demo', '--isolated', '--screenshot', "`"$png`"") -PassThru
                $max = 0
                while (-not $p.HasExited -and -not (Test-Path $png) -and $sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
                    try { $p.Refresh(); $max = [math]::Max($max, $p.PeakWorkingSet64) } catch { }
                    Start-Sleep -Milliseconds 15
                }
                $first += $(if (Test-Path $png) { $sw.ElapsedMilliseconds } else { -1 })
                try { $p.Refresh(); $max = [math]::Max($max, $p.PeakWorkingSet64) } catch { }
                $peak += [int]($max / 1MB)
                if (-not $p.WaitForExit($TimeoutSeconds * 1000)) { Stop-Process -Id $p.Id -Force }
                if (Test-Path "$png.error.txt") { Write-Warning "$($folder.Name) run $i`: $(Get-Content -Raw "$png.error.txt")" }
            }
            $row.firstFrameMs = $first; $row.peakWorkingSetMB = $peak
            Remove-Item Env:\D1V_TEST_MODE
        }
        $report += [pscustomobject]$row
        $line = "{0}: {1} MB, {2} files; --version ms {3}" -f $row.variant, $row.sizeMB, $row.files, ($row.versionMs -join ', ')
        if (-not $NoWindow) { $line += "; first frame ms $($row.firstFrameMs -join ', '); peak WS MB $($row.peakWorkingSetMB -join ', ')" }
        Write-Host $line
    }
}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
}
$report | ConvertTo-Json -Depth 3 | Set-Content -Encoding UTF8 (Join-Path $Scratch 'measure-startup.json')
Write-Host "Details: $(Join-Path $Scratch 'measure-startup.json')"
