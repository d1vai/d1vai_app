<#
.SYNOPSIS
  Builds the unpackaged, self-contained D1V app, with the local daemon (d1vd.exe) next to D1V.exe,
  and optionally runs every test project in D1V.sln.

  The daemon comes from the d1v-cli repository (cargo build --release -p d1v-daemon --bin d1vd,
  for the same architecture). Pass it with -Daemon or the D1V_DAEMON_PATH environment variable;
  the build copies it to the output as d1vd.exe. Without it the app still builds and runs: it shows
  "d1vd not found" with what to do, and --demo works without any daemon.

.EXAMPLE
  scripts\build.ps1                         # Debug, this machine's architecture
  scripts\build.ps1 -Configuration Release -Platform x64
  scripts\build.ps1 -Test                   # also runs dotnet test D1V.sln
  scripts\build.ps1 -Daemon C:\src\d1v-cli\target\release\d1vd.exe   # bundle d1vd.exe next to D1V.exe

  Output: <ArtifactsPath>\bin\D1V.App\<config>_win-<arch>\D1V.exe (default ArtifactsPath: winui\artifacts).
#>
param(
    [ValidateSet('Debug', 'Release')] [string] $Configuration = 'Debug',
    [ValidateSet('x64', 'ARM64', '')] [string] $Platform = '',
    [string] $ArtifactsPath = '',
    [string] $Daemon = $env:D1V_DAEMON_PATH,
    [switch] $Test
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $Platform) { $Platform = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'ARM64' } else { 'x64' } }
if (-not $ArtifactsPath) { $ArtifactsPath = Join-Path $root 'artifacts' }
$rid = if ($Platform -eq 'ARM64') { 'win-arm64' } else { 'win-x64' }

$props = @("-p:Platform=$Platform", "-p:RuntimeIdentifier=$rid", "--artifacts-path", $ArtifactsPath, "-c", $Configuration)
if ($Daemon) {
    if (-not (Test-Path $Daemon)) { throw "d1vd.exe not found at $Daemon" }
    $props += "-p:D1VDaemonPath=$((Resolve-Path $Daemon).Path)"
}

dotnet build (Join-Path $root 'src\D1V.App\D1V.App.csproj') @props
if ($LASTEXITCODE -ne 0) { throw "build failed ($LASTEXITCODE)" }

if ($Test) {
    dotnet test (Join-Path $root 'D1V.sln') "-p:Platform=$Platform" --artifacts-path $ArtifactsPath -c $Configuration
    if ($LASTEXITCODE -ne 0) { throw "tests failed ($LASTEXITCODE)" }
}

$exe = Get-ChildItem -Recurse -Filter D1V.exe (Join-Path $ArtifactsPath 'bin\D1V.App') | Sort-Object LastWriteTime -Descending | Select-Object -First 1
Write-Host "Built $($exe.FullName)"
if (Test-Path (Join-Path $exe.DirectoryName 'd1vd.exe')) { Write-Host 'd1vd.exe is bundled next to it.' }
else { Write-Warning 'No d1vd.exe bundled (pass -Daemon or set D1V_DAEMON_PATH): the app will report "d1vd not found" unless D1V_DAEMON_BIN or an installed d1v CLI provides one.' }
