<#
.SYNOPSIS
  Builds an MSIX of D1V (Windows App SDK self-contained) for this developer's own machine, signed
  with the development certificate from new-dev-cert.ps1 (key in Cert:\CurrentUser\My, by
  thumbprint). Not a distribution format: releases use the Inno Setup installer (docs\RELEASE.md).

.EXAMPLE
  scripts\new-dev-cert.ps1                       # once
  scripts\package-msix.ps1 -Platform ARM64       # -> winui\artifacts\msix\D1V.App_0.1.0.0_arm64_Test\D1V.App_0.1.0.0_arm64.msix
  scripts\package-msix.ps1 -Daemon C:\src\d1v-cli\target\release\d1vd.exe

  Install (on this machine, after trusting %LOCALAPPDATA%\D1V-dev\certs\d1v-dev.cer, see new-dev-cert.ps1):
    Add-AppxPackage <path>.msix
  Remove:
    Get-AppxPackage D1V.Workbench.Dev | Remove-AppxPackage
#>
param(
    [ValidateSet('x64', 'ARM64', '')] [string] $Platform = '',
    [ValidateSet('Debug', 'Release')] [string] $Configuration = 'Release',
    [string] $ArtifactsPath = '',
    [string] $Daemon = ''
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $Platform) { $Platform = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'ARM64' } else { 'x64' } }
if (-not $ArtifactsPath) { $ArtifactsPath = Join-Path $root 'artifacts' }
$rid = if ($Platform -eq 'ARM64') { 'win-arm64' } else { 'win-x64' }

$thumbprintFile = Join-Path $env:LOCALAPPDATA 'D1V-dev\certs\d1v-dev.thumbprint.txt'
if (-not (Test-Path $thumbprintFile)) { & (Join-Path $PSScriptRoot 'new-dev-cert.ps1') }
$thumbprint = (Get-Content -Raw $thumbprintFile).Trim()
if (-not (Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Thumbprint -eq $thumbprint -and $_.HasPrivateKey })) {
    throw "The development certificate $thumbprint is not in Cert:\CurrentUser\My: run scripts\new-dev-cert.ps1 -Force"
}

$props = @(
    "-p:D1VPackaged=true", "-p:Platform=$Platform", "-p:RuntimeIdentifier=$rid", "-c", $Configuration,
    "--artifacts-path", $ArtifactsPath,
    "-p:AppxPackageDir=$(Join-Path $ArtifactsPath 'msix')\"
)
if ($Daemon) { $props += "-p:D1VDaemonPath=$Daemon" }
dotnet build (Join-Path $root 'src\D1V.App\D1V.App.csproj') @props
if ($LASTEXITCODE -ne 0) { throw "MSIX build failed ($LASTEXITCODE)" }
$msix = Get-ChildItem -Recurse -Filter *.msix (Join-Path $ArtifactsPath 'msix') | Sort-Object LastWriteTime -Descending | Select-Object -First 1

# Sign with signtool from the store certificate (the key is not exportable, so nothing secret is on disk).
$signtool = Get-ChildItem -Recurse -Filter signtool.exe "$env:USERPROFILE\.nuget\packages\microsoft.windows.sdk.buildtools", "${env:ProgramFiles(x86)}\Windows Kits\10\bin" -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\(x64|arm64)\\' } | Sort-Object FullName -Descending | Select-Object -First 1
if (-not $signtool) { throw 'signtool.exe not found (Windows SDK build tools)' }
& $signtool.FullName sign /fd SHA256 /sha1 $thumbprint /s My $msix.FullName | Out-Host
if ($LASTEXITCODE -ne 0) { throw "signing failed ($LASTEXITCODE)" }
Write-Host "Package: $($msix.FullName)"
