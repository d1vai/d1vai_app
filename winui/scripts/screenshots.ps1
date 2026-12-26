<#
.SYNOPSIS
  Takes screenshots of D1V in demo mode (the real workbench views over D1V.Core's demo daemon):
  every main view in light and dark, English and Simplified Chinese.
  Run it in an interactive user session (GUI apps cannot render from a service/SYSTEM session).

  Each shot starts D1V with `--demo --screenshot <png> --theme <t> [--lang <l>]`: the
  app renders its window to a PNG with RenderTargetBitmap and exits. Screenshot runs use in-memory
  settings, so they never move your windows or change integrations.

.EXAMPLE
  scripts\screenshots.ps1 -Exe C:\build\bin\D1V.App\debug_win-arm64\D1V.exe -Out C:\shots
#>
param(
    [Parameter(Mandatory)] [string] $Exe,
    [Parameter(Mandatory)] [string] $Out,
    [int] $TimeoutSeconds = 60,
    [string] $Only = ''
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null

# Every view of the workbench, in light and dark, English and Simplified Chinese. `-Only` filters by name.
$views = @(
    @{ Name = 'new-session'; Args = @() },
    @{ Name = 'session-changes'; Args = @('--session', 'ses_checkout', '--pane', 'changes') },
    @{ Name = 'session-files'; Args = @('--session', 'ses_checkout', '--pane', 'files') },
    @{ Name = 'session-terminal'; Args = @('--session', 'ses_checkout', '--pane', 'terminal') },
    @{ Name = 'session-tasks'; Args = @('--session', 'ses_checkout', '--pane', 'tasks') },
    @{ Name = 'session-sidechat'; Args = @('--session', 'ses_checkout', '--pane', 'sidechat') },
    @{ Name = 'session-running'; Args = @('--session', 'ses_release') },
    @{ Name = 'session-plan'; Args = @('--session', 'ses_docs', '--plan') },
    @{ Name = 'background-tasks'; Args = @('--background-tasks') },
    @{ Name = 'settings-providers'; Args = @('--settings', 'providers') },
    @{ Name = 'entry'; Args = @('--entry') }
)
$shots = foreach ($view in $views) {
    foreach ($theme in 'light', 'dark') {
        foreach ($lang in 'en-US', 'zh-Hans') {
            $name = "$($view.Name)-$theme-$lang"
            if ($Only -and $name -notlike "*$Only*") { continue }
            @{ Name = $name; Args = @('--theme', $theme, '--lang', $lang) + $view.Args }
        }
    }
}
$failed = 0
foreach ($shot in $shots) {
    $png = Join-Path $Out "$($shot.Name).png"
    Remove-Item -ErrorAction SilentlyContinue $png, "$png.error.txt"
    $arguments = @('--demo', '--screenshot', "`"$png`"") + $shot.Args
    # --screenshot is a test-only switch: the app honours it only with D1V_TEST_MODE=1.
    $env:D1V_TEST_MODE = '1'
    $process = Start-Process -FilePath $Exe -ArgumentList $arguments -PassThru
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        # Only the process this script started is stopped.
        Stop-Process -Id $process.Id -Force
        Write-Warning "$($shot.Name): timed out"
        $failed++
        continue
    }
    if (Test-Path $png) { Write-Host "$($shot.Name): $png" }
    else {
        Write-Warning "$($shot.Name): no image (exit $($process.ExitCode))"
        if (Test-Path "$png.error.txt") { Get-Content "$png.error.txt" | Write-Warning }
        $failed++
    }
}
exit $failed
