<#
.SYNOPSIS
  Creates a self-signed code-signing certificate for local MSIX builds, for this developer's own
  machine only (once per machine).

  The certificate's subject must match the Publisher in src\D1V.App\Package.appxmanifest
  ("CN=D1V Development"). Its private key stays in this user's certificate store
  (Cert:\CurrentUser\My) and is not exportable: no .pfx and no password are written anywhere.
  signtool signs with the store certificate by thumbprint (/sha1 <thumbprint> /s My).

  Written to %LOCALAPPDATA%\D1V-dev\certs\ (outside the repository):
    d1v-dev.cer             public certificate, for trusting the package on this machine
    d1v-dev.thumbprint.txt  the certificate's thumbprint (not a secret)

  To install a package signed with it, the .cer must be trusted on this machine (elevated):
    Import-Certificate -FilePath "$env:LOCALAPPDATA\D1V-dev\certs\d1v-dev.cer" -CertStoreLocation Cert:\LocalMachine\TrustedPeople
  Remove it again with:
    Get-ChildItem Cert:\LocalMachine\TrustedPeople | Where-Object Subject -eq 'CN=D1V Development' | Remove-Item
    Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -eq 'CN=D1V Development' | Remove-Item

  Do not trust this certificate on any other machine, and do not hand out packages signed with it.
  Release builds are signed with the real certificate (or by the Store).

  An older version of this script left scripts\.certs\d1v-dev.pfx and a plaintext password file in
  the repository folder; they are deleted here.
#>
param([switch] $Force)
$ErrorActionPreference = 'Stop'
$subject = 'CN=D1V Development'
$dir = Join-Path $env:LOCALAPPDATA 'D1V-dev\certs'
$cer = Join-Path $dir 'd1v-dev.cer'
$thumbprintFile = Join-Path $dir 'd1v-dev.thumbprint.txt'

# Signing material from the old script must not stay in the repository folder.
$legacy = Join-Path $PSScriptRoot '.certs'
foreach ($name in 'd1v-dev.pfx', 'd1v-dev.password.txt') {
    $old = Join-Path $legacy $name
    if (Test-Path $old) { Remove-Item -Force $old; Write-Host "Deleted old $old" }
}

function Get-DevCertificate {
    Get-ChildItem Cert:\CurrentUser\My |
        Where-Object { $_.Subject -eq $subject -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date).AddDays(7) } |
        Sort-Object NotAfter -Descending | Select-Object -First 1
}

$cert = Get-DevCertificate
if ($cert -and -not $Force) {
    Write-Host "Exists: $subject (thumbprint $($cert.Thumbprint); use -Force to replace)"
}
else {
    if ($Force) {
        Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -eq $subject | Remove-Item -ErrorAction SilentlyContinue
    }
    # Non-exportable: the key never leaves this user's store, so there is no file or password to leak.
    $cert = New-SelfSignedCertificate -Type Custom -Subject $subject -KeyUsage DigitalSignature `
        -FriendlyName 'D1V Development (MSIX test signing, this machine only)' -CertStoreLocation 'Cert:\CurrentUser\My' `
        -KeyExportPolicy NonExportable `
        -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3', '2.5.29.19={text}') -NotAfter (Get-Date).AddYears(1)
    Write-Host "Created $subject in Cert:\CurrentUser\My (thumbprint $($cert.Thumbprint))"
}

New-Item -ItemType Directory -Force $dir | Out-Null
Export-Certificate -Cert $cert -FilePath $cer | Out-Null
Set-Content -NoNewline -Path $thumbprintFile -Value $cert.Thumbprint
Write-Host "Public certificate: $cer"
Write-Host "Sign with: signtool sign /fd SHA256 /sha1 $($cert.Thumbprint) /s My <package.msix>"
