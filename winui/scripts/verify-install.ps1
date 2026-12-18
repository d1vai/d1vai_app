<#
.SYNOPSIS
  Checks the installer end to end without opening a window: silent install -> files, Start menu
  shortcut and registry as designed -> the installed D1V.exe --version and --self-check -> upgrade
  over it (with a running daemon) -> downgrade refused -> uninstall leaves only user data.

.DESCRIPTION
  Every run of the app and the daemon uses a scratch daemon root (D1V_LOCAL_HOME) and app data
  folder (D1V_APP_DATA) under -Scratch, so the user's own D1V data is never read or changed. The
  installers run with /VERYSILENT, which skips the "Launch D1V" step, so no window opens.

  The installer asks a running D1V to quit (event Local\D1V.App.Quit), so this refuses to run while
  D1V.exe or d1vd.exe is running. -Force is safe when the only running copies are --isolated test
  instances (they neither hold the mutex nor listen for the event) with their own daemon roots.

  Exit code 0 when every check passed; the results are also written to <Scratch>\verify-install.json.

.EXAMPLE
  scripts\verify-install.ps1 -Installer artifacts\release\2.0.0\D1V-Setup-arm64-unsigned.exe `
      -Upgrade artifacts\release\2.0.1\D1V-Setup-arm64-unsigned.exe -Scratch C:\scratch\verify
#>
param(
    [Parameter(Mandatory)] [string] $Installer,
    # A newer installer to upgrade with; the first installer is then also run again as a downgrade.
    [string] $Upgrade = '',
    [Parameter(Mandatory)] [string] $Scratch,
    # Install folder; default: a folder under -Scratch (the installer's own default is %LOCALAPPDATA%\Programs\D1V Desktop).
    [string] $InstallDir = '',
    [switch] $DefaultDir,
    [switch] $Force
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Installer = (Resolve-Path $Installer).Path
if ($Upgrade) { $Upgrade = (Resolve-Path $Upgrade).Path }
New-Item -ItemType Directory -Force $Scratch | Out-Null
$Scratch = (Resolve-Path $Scratch).Path
if ($DefaultDir) { $InstallDir = Join-Path $env:LOCALAPPDATA 'Programs\D1V Desktop' }
elseif (-not $InstallDir) { $InstallDir = Join-Path $Scratch 'install\D1V Desktop' }

$guid = '{5DFC10AD-DB79-40FA-91C0-B43A441AEA1D}'
$uninstallKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\${guid}_is1"
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'D1V.lnk'
$desktopShortcut = Join-Path ([Environment]::GetFolderPath('Desktop')) 'D1V.lnk'
$verbKeys = 'Directory', 'Directory\Background', 'Drive' | ForEach-Object { "HKCU:\Software\Classes\$_\shell\D1V.Open" }
$schemeKeys = 'd1v', 'd1vai' | ForEach-Object { "HKCU:\Software\Classes\$_" }

$results = New-Object System.Collections.Generic.List[object]
function Check([string] $step, [string] $what, [bool] $ok, [string] $detail = '') {
    $results.Add([pscustomobject]@{ step = $step; check = $what; ok = $ok; detail = $detail })
    $mark = if ($ok) { 'ok  ' } else { 'FAIL' }
    Write-Host ("  [{0}] {1}{2}" -f $mark, $what, $(if ($detail) { ": $detail" } else { '' })) -ForegroundColor $(if ($ok) { 'Gray' } else { 'Red' })
}
function Step([string] $text) { Write-Host ''; Write-Host "==> $text" -ForegroundColor Cyan }
function Get-Default([string] $key) { if (Test-Path -LiteralPath $key) { (Get-Item -LiteralPath $key).GetValue('') } else { $null } }

# Scratch roots for everything the app or the daemon does here, inherited by the installers too,
# so their "d1vd --stop" addresses the scratch daemon.
$env:D1V_LOCAL_HOME = Join-Path $Scratch 'local'
$env:D1V_APP_DATA = Join-Path $Scratch 'app-data'
Remove-Item Env:\D1V_TEST_MODE -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $env:D1V_LOCAL_HOME, $env:D1V_APP_DATA | Out-Null

$running = @(Get-Process D1V, d1vd -ErrorAction SilentlyContinue)
if ($running.Count -and -not $Force) {
    throw "D1V or d1vd is running ($(($running | ForEach-Object { "$($_.Name) $($_.Id)" }) -join ', ')); the installer would close it. Close it first, or -Force on a machine nobody uses."
}
if (Test-Path $uninstallKey) {
    throw "D1V is already installed for this user ($((Get-ItemProperty $uninstallKey).DisplayVersion)); uninstall it first so this run starts clean."
}
$before = [pscustomobject]@{
    d1v = Get-Default 'HKCU:\Software\Classes\d1v\shell\open\command'
    d1vai = Get-Default 'HKCU:\Software\Classes\d1vai\shell\open\command'
    verb = Test-Path $verbKeys[0]
    shortcut = Test-Path $shortcut
}
if ($before.d1v -or $before.d1vai -or $before.verb -or $before.shortcut) {
    Write-Warning "Integrations exist before the install (an unpackaged D1V ran here?): $($before | ConvertTo-Json -Compress). Checks still run, but 'removed at uninstall' then means removed by the uninstaller."
}

function Run-Setup([string] $exe, [string] $log, [string[]] $extra = @()) {
    $arguments = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$log`"") + $extra
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath $exe -ArgumentList $arguments -PassThru -Wait
    [pscustomobject]@{ exit = $p.ExitCode; seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1) }
}
function Run-App([string[]] $arguments) {
    $out = Join-Path $Scratch "app-$([guid]::NewGuid().ToString('N')).txt"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath (Join-Path $InstallDir 'D1V.exe') -ArgumentList $arguments -PassThru -Wait -NoNewWindow -RedirectStandardOutput $out
    $text = if (Test-Path $out) { [string](Get-Content -Raw $out) } else { '' }
    Remove-Item $out -ErrorAction SilentlyContinue
    [pscustomobject]@{ exit = $p.ExitCode; ms = $sw.ElapsedMilliseconds; text = $text.Trim() }
}
function Check-Installed([string] $step, [string] $expectVersion) {
    $exe = Join-Path $InstallDir 'D1V.exe'
    Check $step 'D1V.exe installed' (Test-Path $exe) $exe
    Check $step 'd1vd.exe next to D1V.exe' (Test-Path (Join-Path $InstallDir 'd1vd.exe'))
    Check $step 'THIRD-PARTY-NOTICES.txt' (Test-Path (Join-Path $InstallDir 'THIRD-PARTY-NOTICES.txt'))
    Check $step 'uninstaller' (Test-Path (Join-Path $InstallDir 'unins000.exe'))
    Check $step 'no PDBs shipped' (-not (Get-ChildItem $InstallDir -Filter *.pdb -Recurse -ErrorAction SilentlyContinue))
    $files = Get-ChildItem $InstallDir -Recurse -File
    Check $step 'install size' $true ('{0:N1} MB in {1} files' -f (($files | Measure-Object Length -Sum).Sum / 1MB), $files.Count)
    $u = Get-ItemProperty $uninstallKey -ErrorAction SilentlyContinue
    Check $step 'uninstall entry (HKCU)' ($null -ne $u -and $u.DisplayVersion -eq $expectVersion) $(if ($u) { "$($u.DisplayName) $($u.DisplayVersion)" } else { 'missing' })
    Check $step 'Start menu shortcut' (Test-Path $shortcut) $shortcut
    if (Test-Path $shortcut) {
        $lnk = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
        Check $step 'shortcut target' ($lnk.TargetPath -eq $exe) $lnk.TargetPath
    }
    Check $step 'no desktop shortcut (task unchecked)' (-not (Test-Path $desktopShortcut))
    $expected = "`"$exe`" --uri `"%1`""
    foreach ($scheme in 'd1v', 'd1vai') {
        $cmd = Get-Default "HKCU:\Software\Classes\$scheme\shell\open\command"
        Check $step "${scheme}:// command" ($cmd -eq $expected) $cmd
        $proto = (Test-Path -LiteralPath "HKCU:\Software\Classes\$scheme") -and ($null -ne (Get-Item -LiteralPath "HKCU:\Software\Classes\$scheme").GetValue('URL Protocol'))
        Check $step "$scheme URL Protocol value" $proto
    }
    $verbExpected = "`"$exe`" --open-folder `"%V\.`""
    foreach ($k in $verbKeys) {
        $cmd = Get-Default "$k\command"
        Check $step "Explorer verb $($k.Substring($k.IndexOf('Classes\') + 8))" ($cmd -eq $verbExpected) $cmd
    }
}

# --- 1. Install -----------------------------------------------------------------------------
Step "Install $(Split-Path -Leaf $Installer) into $InstallDir (/TASKS=explorerverb)"
$r = Run-Setup $Installer (Join-Path $Scratch 'install.log') @("/DIR=`"$InstallDir`"", '/TASKS=explorerverb')
Check 'install' 'setup exit code 0' ($r.exit -eq 0) "exit $($r.exit), $($r.seconds) s"
$version1 = (Get-ItemProperty $uninstallKey -ErrorAction SilentlyContinue).DisplayVersion
Check-Installed 'install' $version1
function Get-InstalledProcesses { @(Get-Process D1V, d1vd -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($InstallDir, [StringComparison]::OrdinalIgnoreCase) }) }
Check 'install' 'no D1V started by the silent install' (@(Get-InstalledProcesses).Count -eq 0)

$v = Run-App @('--version')
Check 'install' 'D1V.exe --version' ($v.exit -eq 0 -and $v.text -match [regex]::Escape($version1)) "$($v.text) ($($v.ms) ms)"
$s = Run-App @('--self-check')
Check 'install' 'D1V.exe --self-check' ($s.exit -eq 0) "exit $($s.exit), $($s.ms) ms"
$s.text -split "`r?`n" | ForEach-Object { Write-Host "         $_" }
$daemonLine = ($s.text -split "`r?`n" | Where-Object { $_ -like 'daemon:*' } | Select-Object -First 1)

# User data that must survive upgrades and the uninstall.
$marker = Join-Path $env:D1V_APP_DATA 'verify-install-marker.txt'
Set-Content $marker 'user data'

# --- 2. Upgrade (and downgrade) -------------------------------------------------------------
$version2 = $null
if ($Upgrade) {
    Step "Upgrade with $(Split-Path -Leaf $Upgrade) while the daemon runs"
    $daemon = Start-Process -FilePath (Join-Path $InstallDir 'd1vd.exe') -PassThru -WindowStyle Hidden
    Start-Sleep -Seconds 2
    Check 'upgrade' 'scratch daemon running before the upgrade' (-not $daemon.HasExited) "pid $($daemon.Id)"
    # A stale file from the old version must not survive the upgrade.
    $stale = Join-Path $InstallDir 'stale-from-old-version.dll'
    Set-Content $stale 'x'
    $r = Run-Setup $Upgrade (Join-Path $Scratch 'upgrade.log') @("/DIR=`"$InstallDir`"")
    Check 'upgrade' 'setup exit code 0' ($r.exit -eq 0) "exit $($r.exit), $($r.seconds) s"
    Check 'upgrade' 'daemon stopped by the installer (d1vd --stop)' ($daemon.HasExited -or $daemon.WaitForExit(5000))
    $version2 = (Get-ItemProperty $uninstallKey -ErrorAction SilentlyContinue).DisplayVersion
    Check 'upgrade' 'version changed' ($version2 -and $version2 -ne $version1) "$version1 -> $version2"
    Check 'upgrade' 'old program files removed' (-not (Test-Path $stale))
    Check 'upgrade' 'user data kept' (Test-Path $marker)
    Check 'upgrade' 'Explorer verb kept (task remembered)' (Test-Path $verbKeys[0])
    Check-Installed 'upgrade' $version2
    $v = Run-App @('--version')
    Check 'upgrade' 'D1V.exe --version' ($v.exit -eq 0 -and $v.text -match [regex]::Escape($version2)) $v.text
    $s = Run-App @('--self-check')
    Check 'upgrade' 'D1V.exe --self-check' ($s.exit -eq 0) "exit $($s.exit), $($s.ms) ms"

    Step "Downgrade to $(Split-Path -Leaf $Installer) (must be refused)"
    $r = Run-Setup $Installer (Join-Path $Scratch 'downgrade.log') @("/DIR=`"$InstallDir`"")
    Check 'downgrade' 'setup refused (non-zero exit)' ($r.exit -ne 0) "exit $($r.exit)"
    $after = (Get-ItemProperty $uninstallKey -ErrorAction SilentlyContinue).DisplayVersion
    Check 'downgrade' 'installed version unchanged' ($after -eq $version2) $after
    $v = Run-App @('--version')
    Check 'downgrade' 'D1V.exe still the newer version' ($v.text -match [regex]::Escape($version2)) $v.text
}

# --- 3. Uninstall ---------------------------------------------------------------------------
Step 'Uninstall'
$uninstaller = Join-Path $InstallDir 'unins000.exe'
$r = Run-Setup $uninstaller (Join-Path $Scratch 'uninstall.log')
# The uninstaller copies itself to %TEMP% and returns at once; wait for the entry to go.
$deadline = (Get-Date).AddSeconds(60)
while ((Test-Path $uninstallKey) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
Start-Sleep -Seconds 2
Check 'uninstall' 'uninstaller exit code 0' ($r.exit -eq 0) "exit $($r.exit)"
Check 'uninstall' 'uninstall entry removed' (-not (Test-Path $uninstallKey))
$left = @(Get-ChildItem $InstallDir -Recurse -Force -ErrorAction SilentlyContinue)
Check 'uninstall' 'install folder removed' (-not (Test-Path $InstallDir)) $(if ($left.Count) { ($left | Select-Object -First 5 | ForEach-Object Name) -join ', ' } else { '' })
Check 'uninstall' 'Start menu shortcut removed' (-not (Test-Path $shortcut))
foreach ($k in $schemeKeys) { Check 'uninstall' "$(Split-Path -Leaf $k):// removed" (-not (Test-Path -LiteralPath $k)) }
foreach ($k in $verbKeys) { Check 'uninstall' "Explorer verb removed ($($k.Substring($k.IndexOf('Classes\') + 8)))" (-not (Test-Path -LiteralPath $k)) }
Check 'uninstall' 'Run value absent' ($null -eq (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name D1V -ErrorAction SilentlyContinue))
Check 'uninstall' 'user data kept' (Test-Path $marker)
Check 'uninstall' 'daemon data kept' (Test-Path (Join-Path $env:D1V_LOCAL_HOME 'd1vd.sqlite'))
Check 'uninstall' 'no D1V or d1vd left running' (@(Get-InstalledProcesses).Count -eq 0)

$failed = @($results | Where-Object { -not $_.ok })
$summary = [pscustomobject]@{
    installer = $Installer; upgrade = $Upgrade; installDir = $InstallDir
    versions = @($version1, $version2) | Where-Object { $_ }
    daemon = $daemonLine
    passed = $results.Count - $failed.Count; failed = $failed.Count
    results = $results
}
$summary | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 (Join-Path $Scratch 'verify-install.json')
Write-Host ''
Write-Host ("{0} checks, {1} failed. Details: {2}" -f $results.Count, $failed.Count, (Join-Path $Scratch 'verify-install.json'))
exit $(if ($failed.Count) { 1 } else { 0 })
