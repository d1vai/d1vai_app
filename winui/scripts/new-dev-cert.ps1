<#
.SYNOPSIS
  Creates a self-signed code-signing certificate for local MSIX builds (once per machine).

  The certificate's subject must match the Publisher in src\D1V.App\Package.appxmanifest
  ("CN=D1V Development"). Output, all git-ignored under scripts\.certs\:
    d1v-dev.pfx           private key + certificate, protected by a random password
    d1v-dev.password.txt  that password (DPAPI would tie it to one user; this folder never leaves the machine)
    d1v-dev.cer           public certificate, for trusting the package on a test machine

  To install a package signed with it, the .cer must be trusted on that machine (elevated):
    Import-Certificate -FilePath scripts\.certs\d1v-dev.cer -CertStoreLocation Cert:\LocalMachine\TrustedPeople
  Remove it again with:
    Get-ChildItem Cert:\LocalMachine\TrustedPeople | Where-Object Subject -eq 'CN=D1V Development' | Remove-Item

  Release builds are signed with the real certificate (or by the Store); never commit either.
#>
param([switch] $Force)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $PSScriptRoot '.certs'
$pfx = Join-Path $dir 'd1v-dev.pfx'
$passwordFile = Join-Path $dir 'd1v-dev.password.txt'
if ((Test-Path $pfx) -and -not $Force) { Write-Host "Exists: $pfx (use -Force to replace)"; return }
New-Item -ItemType Directory -Force $dir | Out-Null

$cert = New-SelfSignedCertificate -Type Custom -Subject 'CN=D1V Development' -KeyUsage DigitalSignature `
    -FriendlyName 'D1V Development (MSIX test signing)' -CertStoreLocation 'Cert:\CurrentUser\My' `
    -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3', '2.5.29.19={text}') -NotAfter (Get-Date).AddYears(2)
try {
    $bytes = New-Object byte[] 24
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $plain = [Convert]::ToBase64String($bytes)
    Set-Content -NoNewline -Path $passwordFile -Value $plain
    $secure = ConvertTo-SecureString $plain -AsPlainText -Force
    Export-PfxCertificate -Cert $cert -FilePath $pfx -Password $secure | Out-Null
    Export-Certificate -Cert $cert -FilePath (Join-Path $dir 'd1v-dev.cer') | Out-Null
}
finally {
    # Keep the key only in the pfx, not in the user's certificate store.
    Remove-Item "Cert:\CurrentUser\My\$($cert.Thumbprint)" -ErrorAction SilentlyContinue
}
Write-Host "Created $pfx (thumbprint $($cert.Thumbprint))"
