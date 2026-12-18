<#
.SYNOPSIS
  One-command end-to-end run: builds D1V (with d1vd.exe bundled) and the UI Automation driver,
  then runs the real app against the real daemon and a fake keyless model server.

.DESCRIPTION
  Run it in the logged-in user's desktop session (UI Automation and SendInput need one). Everything
  the run creates lives under -Root: the daemon's home (D1V_LOCAL_HOME), the app's data
  (D1V_APP_DATA), the session's project folder and the screenshots. The app runs with --isolated,
  so it does not register d1v://, touch the jump list, the tray or startup, and does not take over a
  D1V you have open. The scratch daemon is stopped at the end.

  Steps and what each proves are written to <Shots>\report.txt; every step saves a screenshot of
  the app window. Exit code 0 means every step passed and no request to the model carried a key.

.EXAMPLE
  scripts\e2e\run-e2e.ps1 -Daemon C:\src\d1v-cli\target\release\d1vd.exe -Root C:\scratch\d1v-e2e
#>
param(
    # d1vd.exe built from the d1v-cli repo (cargo build --release -p d1v-daemon --bin d1vd). Defaults to $env:D1V_DAEMON_PATH.
    [string] $Daemon = $env:D1V_DAEMON_PATH,
    [Parameter(Mandatory)] [string] $Root,
    [string] $Shots = '',
    [ValidateSet('x64', 'ARM64')] [string] $Platform = $(if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'ARM64' } else { 'x64' }),
    [string] $Configuration = 'Release',
    [switch] $NoBuild
)
$ErrorActionPreference = 'Stop'
if (-not $Daemon -or -not (Test-Path $Daemon)) { throw "d1vd.exe not found: pass -Daemon or set D1V_DAEMON_PATH" }
$winui = Resolve-Path (Join-Path $PSScriptRoot '..\..')
$out = Join-Path $Root 'build'
if (-not $Shots) { $Shots = Join-Path $Root 'shots' }

if (-not $NoBuild) {
    dotnet build (Join-Path $winui 'src\D1V.App\D1V.App.csproj') -c $Configuration -p:Platform=$Platform "-p:D1VDaemonPath=$Daemon" --artifacts-path $out -nologo -v q
    if ($LASTEXITCODE) { throw 'building D1V failed' }
    dotnet build (Join-Path $winui 'tests\D1V.E2E\D1V.E2E.csproj') -c $Configuration --artifacts-path $out -nologo -v q
    if ($LASTEXITCODE) { throw 'building the e2e driver failed' }
}
$rid = if ($Platform -eq 'ARM64') { 'win-arm64' } else { 'win-x64' }
$app = Join-Path $out "bin\D1V.App\$($Configuration.ToLowerInvariant())_$rid\D1V.exe"
$driver = Join-Path $out "bin\D1V.E2E\$($Configuration.ToLowerInvariant())\D1V.E2E.exe"
if (-not (Test-Path $app)) { throw "D1V.exe not found at $app" }
if (-not (Test-Path (Join-Path (Split-Path $app) 'd1vd.exe'))) { Write-Warning 'd1vd.exe was not copied next to D1V.exe; the run uses -Daemon through D1V_DAEMON_BIN (honoured because the driver sets D1V_TEST_MODE=1)' }

& $driver --app $app --daemon $Daemon --root $Root --shots $Shots
exit $LASTEXITCODE
