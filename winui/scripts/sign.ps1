<#
.SYNOPSIS
  Signs files with Authenticode (SHA-256, RFC 3161 timestamp) using whichever signing method is
  configured. Used by release.ps1 for D1V.exe, our own D1V.*.dll, d1vd.exe, the installer and its
  uninstaller; usable by hand.

.DESCRIPTION
  Exactly one method is picked, in this order. Nothing secret is ever passed on the command line
  of this script, written to disk outside $env:TEMP, or printed.

  1. Certificate store (an OV/EV certificate on a hardware token or HSM whose certificate is in
     the Windows store, or any certificate in CurrentUser\My / LocalMachine\My):
       -Thumbprint <sha1>  or  $env:D1V_SIGN_THUMBPRINT
     The private key stays where it is (token, HSM, KSP); signtool asks the provider to sign.

  2. Microsoft Artifact Signing (formerly Trusted Signing), e.g. in CI after azure/login:
       $env:D1V_SIGN_ARTIFACT_ENDPOINT   https://<region>.codesigning.azure.net
       $env:D1V_SIGN_ARTIFACT_ACCOUNT    the Artifact Signing account name
       $env:D1V_SIGN_ARTIFACT_PROFILE    the certificate profile name
       $env:D1V_SIGN_ARTIFACT_DLIB       path to Azure.CodeSigning.Dlib.dll (NuGet Microsoft.ArtifactSigning.Client)
     Authentication is Azure's DefaultAzureCredential (environment, workload identity / OIDC, az login).

  3. Any other signtool-compatible HSM or cloud signer:
       $env:D1V_SIGN_COMMAND  a command line with {file} where the file goes, e.g.
       'smctl sign --keypair-alias=d1v --input "{file}"'  or  'jsign --storetype ... "{file}"'

  None configured: nothing is signed and the script says so (release.ps1 labels the build "unsigned").

  The development certificate from new-dev-cert.ps1 is deliberately not one of these: it is for
  local MSIX tests only.

.EXAMPLE
  scripts\sign.ps1 -Describe                          # which method would be used
  scripts\sign.ps1 -Files D1V.exe,d1vd.exe -Thumbprint 0123...ABCD
#>
param(
    [string[]] $Files = @(),
    [string] $Thumbprint = $env:D1V_SIGN_THUMBPRINT,
    [string] $TimestampUrl = $(if ($env:D1V_SIGN_TIMESTAMP_URL) { $env:D1V_SIGN_TIMESTAMP_URL } else { 'http://timestamp.digicert.com' }),
    [string] $Description = 'D1V',
    [string] $DescriptionUrl = 'https://d1v.ai/',
    [switch] $Describe
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Get-SigningMethod {
    if ($Thumbprint) { return 'certstore' }
    if ($env:D1V_SIGN_ARTIFACT_ENDPOINT -and $env:D1V_SIGN_ARTIFACT_ACCOUNT -and $env:D1V_SIGN_ARTIFACT_PROFILE) { return 'artifact-signing' }
    if ($env:D1V_SIGN_COMMAND) { return 'command' }
    return 'none'
}

function Find-SignTool {
    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
    $roots = @("${env:ProgramFiles(x86)}\Windows Kits\10\bin", "$env:USERPROFILE\.nuget\packages\microsoft.windows.sdk.buildtools")
    $all = Get-ChildItem $roots -Recurse -Filter signtool.exe -ErrorAction SilentlyContinue
    # Artifact Signing's dlib needs signtool 10.0.22621.755+; prefer the newest, this machine's architecture first.
    $pick = $all | Where-Object { $_.FullName -match "\\$arch\\" } | Sort-Object { [version]$_.VersionInfo.FileVersion.Split(' ')[0] } -Descending | Select-Object -First 1
    if (-not $pick) { $pick = $all | Where-Object { $_.FullName -match '\\x64\\' } | Sort-Object { [version]$_.VersionInfo.FileVersion.Split(' ')[0] } -Descending | Select-Object -First 1 }
    if (-not $pick) { throw 'signtool.exe not found (install the Windows 10/11 SDK, or restore Microsoft.Windows.SDK.BuildTools)' }
    return $pick.FullName
}

$method = Get-SigningMethod
if ($Describe) { Write-Output $method; return }
if ($method -eq 'none') { Write-Warning 'No signing method configured: files stay unsigned.'; Write-Output 'none'; return }
if (-not $Files -or $Files.Count -eq 0) { Write-Output $method; return }

$signtool = if ($method -ne 'command') { Find-SignTool } else { $null }
$metadata = $null
try {
    if ($method -eq 'artifact-signing') {
        if (-not $env:D1V_SIGN_ARTIFACT_DLIB -or -not (Test-Path $env:D1V_SIGN_ARTIFACT_DLIB)) { throw 'D1V_SIGN_ARTIFACT_DLIB must point at Azure.CodeSigning.Dlib.dll' }
        $metadata = Join-Path ([IO.Path]::GetTempPath()) "d1v-artifact-signing-$([guid]::NewGuid().ToString('N')).json"
        [ordered]@{
            Endpoint               = $env:D1V_SIGN_ARTIFACT_ENDPOINT
            CodeSigningAccountName = $env:D1V_SIGN_ARTIFACT_ACCOUNT
            CertificateProfileName = $env:D1V_SIGN_ARTIFACT_PROFILE
        } | ConvertTo-Json | Set-Content -Encoding utf8 $metadata
    }

    foreach ($file in $Files) {
        $full = (Resolve-Path $file).Path
        $name = Split-Path -Leaf $full
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            switch ($method) {
                'certstore' {
                    & $signtool sign /q /fd SHA256 /sha1 $Thumbprint /tr $TimestampUrl /td SHA256 /d $Description /du $DescriptionUrl $full | Out-Null
                }
                'artifact-signing' {
                    & $signtool sign /q /fd SHA256 /tr 'http://timestamp.acs.microsoft.com' /td SHA256 /d $Description /du $DescriptionUrl `
                        /dlib $env:D1V_SIGN_ARTIFACT_DLIB /dmdf $metadata $full | Out-Null
                }
                'command' {
                    $line = $env:D1V_SIGN_COMMAND.Replace('{file}', $full)
                    & cmd.exe /d /s /c $line | Out-Null
                }
            }
            if ($LASTEXITCODE -eq 0) { break }
            # Timestamp servers fail now and then; try again before giving up.
            Write-Warning "signing $name failed (attempt $attempt, exit $LASTEXITCODE)"
            Start-Sleep -Seconds (5 * $attempt)
        }
        if ($LASTEXITCODE -ne 0) { throw "signing $name failed" }
        $sig = Get-AuthenticodeSignature $full
        if ($sig.Status -ne 'Valid') { throw "$name is not validly signed after signing ($($sig.Status))" }
        if (-not $sig.TimeStamperCertificate) { throw "$name has no timestamp" }
        Write-Host "signed $name ($method, $($sig.SignerCertificate.Subject))"
    }
} finally {
    if ($metadata) { Remove-Item $metadata -ErrorAction SilentlyContinue }
}
Write-Output $method
