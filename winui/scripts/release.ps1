<#
.SYNOPSIS
  Builds a D1V for Windows release from a clean checkout: per architecture a self-contained app
  with d1vd.exe, its installer, symbols, checksums, a build manifest, an update-feed entry, a
  winget manifest draft and the third-party notices. Publishes nothing.

.DESCRIPTION
  For each architecture (x64, arm64):
    1. d1vd.exe: -Daemon <path> (may contain {arch}), or -BuildDaemon from -CliRepo (build-daemon.ps1)
    2. dotnet publish of D1V.App, Release, self-contained, ReadyToRun, version-stamped
       (file version x.y.z.<build>, InformationalVersion x.y.z+<commit>, channel, update feed)
    3. PDBs moved out of the app into D1V-Symbols-<arch>.zip (with d1vd.pdb)
    4. THIRD-PARTY-NOTICES.txt (NuGet + Rust crates) next to D1V.exe, licence check
    5. -Sign: our exes and dlls signed (sign.ps1: certificate store, Artifact Signing or a custom HSM command)
    6. checks: version resources, D1V.exe --version, D1V.exe --self-check against a scratch daemon
       root (prints the daemon's version from its hello) - when this machine can run that architecture
    7. installer\D1V.iss compiled with Inno Setup -> D1V-Setup-<arch>.exe (signed with -Sign)
  Then SHA256SUMS.txt, build-manifest.json, update-manifest.json and winget\ for the lot.

  Unsigned builds are still produced, named D1V-Setup-<arch>-unsigned.exe, with "signed": false in
  the manifests and an UNSIGNED.txt next to them.

  Output: winui\artifacts\release\<version>\ (git-ignored). Scratch: winui\artifacts\release-work\.

.EXAMPLE
  scripts\release.ps1 -Version 2.0.0 -Arch both -BuildDaemon
  scripts\release.ps1 -Version 2.0.0 -Arch arm64 -Daemon C:\d1v-cli\target\aarch64-pc-windows-msvc\release\d1vd.exe
  scripts\release.ps1 -Version 2.0.1 -Arch both -Daemon C:\daemons\{arch}\d1vd.exe -Sign -Thumbprint 0123ABCD...
#>
param(
    [Parameter(Mandatory)] [string] $Version,
    [ValidateSet('x64', 'arm64', 'both')] [string] $Arch = $(if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }),
    [string] $Daemon = '',
    [switch] $BuildDaemon,
    [string] $CliRepo = '',
    [int] $BuildNumber = $(if ($env:GITHUB_RUN_NUMBER) { [int]$env:GITHUB_RUN_NUMBER } else { 0 }),
    [string] $Channel = '',
    # The update feed this build checks; signed builds default to the D1V desktop feed.
    [string] $UpdateFeed = '',
    # Where the installers will be downloadable, for update-manifest.json and winget.
    [string] $DownloadBaseUrl = '',
    [switch] $Sign,
    [string] $Thumbprint = '',
    # Measurement switches (switches, because powershell -File cannot pass $false to a [bool]):
    # -NoReadyToRun publishes IL only; -FullWindowsAppSdk ships the whole Windows App SDK metapackage
    # (AI/ML, Search, Widgets) instead of the components D1V uses (Directory.Build.targets).
    [switch] $NoReadyToRun,
    [switch] $FullWindowsAppSdk,
    [switch] $SkipTests,
    [switch] $SkipInstaller,
    [switch] $AllowDirty,
    [string] $OutDir = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$ReadyToRun = -not $NoReadyToRun
$SlimWindowsAppSdk = -not $FullWindowsAppSdk
$started = Get-Date
$winui = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $winui
if (-not $CliRepo) { $CliRepo = Join-Path (Split-Path -Parent $repoRoot) 'd1v-cli' }
$archs = if ($Arch -eq 'both') { @('x64', 'arm64') } else { @($Arch) }
$hostArch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }

function Step([string] $text) { Write-Host ''; Write-Host "==> $text ($([int]((Get-Date) - $started).TotalSeconds) s)" -ForegroundColor Cyan }
function Invoke-Checked([string] $what, [scriptblock] $block) { & $block; if ($LASTEXITCODE -ne 0) { throw "$what failed ($LASTEXITCODE)" } }
function Get-DirSize([string] $dir) { (Get-ChildItem $dir -Recurse -File | Measure-Object Length -Sum).Sum }
function Get-TestSummary([string] $dir) {
    $sum = [ordered]@{ total = 0; passed = 0; failed = 0; notExecuted = 0; assemblies = @() }
    foreach ($trx in Get-ChildItem $dir -Filter *.trx -ErrorAction SilentlyContinue) {
        [xml] $x = Get-Content -Raw -Encoding UTF8 $trx.FullName
        $c = $x.TestRun.ResultSummary.Counters
        $sum.total += [int]$c.total; $sum.passed += [int]$c.passed; $sum.failed += [int]$c.failed; $sum.notExecuted += [int]$c.notExecuted
        $sum.assemblies += [ordered]@{ trx = $trx.Name; outcome = $x.TestRun.ResultSummary.outcome; total = [int]$c.total; passed = [int]$c.passed }
    }
    $sum
}
function Sha256([string] $file) { (Get-FileHash -Algorithm SHA256 $file).Hash.ToLowerInvariant() }

# --- Inputs ------------------------------------------------------------------------------------
if ($Version -notmatch '^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$') { throw "Version must be x.y.z or x.y.z-pre, not '$Version'" }
$numeric = ($Version -split '-')[0]
$fileVersion = "$numeric.$BuildNumber"
if (-not $Channel) { $Channel = if ($Version -match '-') { 'beta' } else { 'stable' } }
if (-not $DownloadBaseUrl) { $DownloadBaseUrl = "https://github.com/d1vai/d1vai_app/releases/download/windows-v$Version" }
if ($UpdateFeed -and $UpdateFeed -notmatch '^https://') { throw '-UpdateFeed must be an https URL' }
if (-not $Daemon -and -not $BuildDaemon) { throw 'Pass -Daemon <path to d1vd.exe> (may contain {arch}) or -BuildDaemon' }
if ($Arch -eq 'both' -and $Daemon -and $Daemon -notmatch '\{arch\}') { throw 'With -Arch both, -Daemon must contain {arch} (one d1vd.exe per architecture)' }
if ($Thumbprint) { $env:D1V_SIGN_THUMBPRINT = $Thumbprint }
$signMethod = & (Join-Path $PSScriptRoot 'sign.ps1') -Describe
if ($Sign -and $signMethod -eq 'none') { throw '-Sign was given but no signing method is configured (see scripts\sign.ps1)' }
if (-not $Sign) { $signMethod = 'none' }
$signed = $signMethod -ne 'none'
if ($signed -and !$UpdateFeed) { $UpdateFeed = 'https://api.d1v.ai/api/desktop/updates/windows' }
$suffix = if ($signed) { '' } else { '-unsigned' }

function Get-GitState([string] $dir) {
    $ErrorActionPreference = 'Continue' # git's stderr must not stop Windows PowerShell 5.1
    if (-not (Get-Command git -ErrorAction SilentlyContinue) -or -not (Test-Path $dir)) { return [ordered]@{ commit = $null; dirty = $null } }
    $commit = & git -C $dir rev-parse HEAD 2>$null
    if ($LASTEXITCODE -ne 0) { return [ordered]@{ commit = $null; dirty = $null } }
    $changes = & git -C $dir status --porcelain --untracked-files=no
    return [ordered]@{ commit = $commit; dirty = [bool]$changes; describe = (& git -C $dir describe --always --dirty 2>$null) }
}
$appGit = Get-GitState $repoRoot
if (-not $appGit.commit -and $env:D1V_APP_COMMIT) { $appGit = [ordered]@{ commit = $env:D1V_APP_COMMIT; dirty = $null; describe = 'from D1V_APP_COMMIT' } }
if ($appGit.dirty -and -not $AllowDirty) { throw "d1vai_app has uncommitted changes; commit them or pass -AllowDirty for a test build" }
$cliGit = Get-GitState $CliRepo

$iscc = $null
if (-not $SkipInstaller) {
    $iscc = @($env:ISCC, "${env:ProgramFiles(x86)}\Inno Setup 7\ISCC.exe", "$env:ProgramFiles\Inno Setup 7\ISCC.exe", "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe", "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe") |
        Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if (-not $iscc) { throw 'Inno Setup (ISCC.exe) not found: install Inno Setup 6.3+ or set ISCC' }
}

if (-not $OutDir) { $OutDir = Join-Path $winui "artifacts\release\$Version" }
$work = Join-Path $winui "artifacts\release-work\$Version"
foreach ($d in @($OutDir, $work)) { if (Test-Path $d) { Remove-Item -Recurse -Force $d } ; New-Item -ItemType Directory -Force $d | Out-Null }
$OutDir = (Resolve-Path $OutDir).Path; $work = (Resolve-Path $work).Path

$tools = [ordered]@{
    dotnetSdk = (& dotnet --version)
    windowsAppSdk = ([xml](Get-Content -Raw (Join-Path $winui 'Directory.Build.props'))).Project.PropertyGroup | ForEach-Object { if ($_.PSObject.Properties['D1VWindowsAppSdkVersion']) { $_.D1VWindowsAppSdkVersion } } | Select-Object -First 1
    innoSetup = $(if ($iscc) { (Get-Item $iscc).VersionInfo.ProductVersion } else { $null })
    powershell = $PSVersionTable.PSVersion.ToString()
    os = [Environment]::OSVersion.VersionString
    hostArch = $hostArch
}
Write-Host "D1V $Version (file $fileVersion, $Channel) for $($archs -join ', '); signing: $signMethod; ReadyToRun: $ReadyToRun; slim Windows App SDK: $SlimWindowsAppSdk"
Write-Host "d1vai_app $($appGit.commit) dirty=$($appGit.dirty); d1v-cli $($cliGit.commit) dirty=$($cliGit.dirty)"

$perArch = [ordered]@{}
foreach ($a in $archs) {
    $platform = if ($a -eq 'arm64') { 'ARM64' } else { 'x64' }
    $rid = "win-$a"
    $triple = if ($a -eq 'arm64') { 'aarch64-pc-windows-msvc' } else { 'x86_64-pc-windows-msvc' }
    $app = Join-Path $work "app\$a"
    $symbols = Join-Path $work "symbols\$a"
    New-Item -ItemType Directory -Force $symbols | Out-Null
    $info = [ordered]@{ rid = $rid }

    # 1. The daemon
    Step "[$a] d1vd.exe"
    $daemonDir = Join-Path $work "daemon\$a"
    if ($BuildDaemon) {
        $daemonArgs = @{ CliRepo = $CliRepo; Arch = $a; OutDir = $daemonDir }
        if ($AllowDirty) { $daemonArgs.AllowDirty = $true }
        if ($env:D1V_CARGO_TARGET_DIR) { $daemonArgs.TargetDir = $env:D1V_CARGO_TARGET_DIR }
        & (Join-Path $PSScriptRoot 'build-daemon.ps1') @daemonArgs
        $daemonExe = Join-Path $daemonDir 'd1vd.exe'
        $info.daemonBuild = Get-Content -Raw (Join-Path $daemonDir 'daemon-build.json') | ConvertFrom-Json
    } else {
        $daemonExe = $Daemon.Replace('{arch}', $a)
        if (-not (Test-Path $daemonExe)) { throw "d1vd.exe for $a not found at $daemonExe" }
        New-Item -ItemType Directory -Force $daemonDir | Out-Null
        Copy-Item $daemonExe $daemonDir
        $pdb = [IO.Path]::ChangeExtension($daemonExe, '.pdb')
        if (Test-Path $pdb) { Copy-Item $pdb $daemonDir }
        $daemonExe = Join-Path $daemonDir 'd1vd.exe'
        $info.daemonBuild = [ordered]@{ source = $Daemon.Replace('{arch}', $a); sha256 = (Sha256 $daemonExe); size = (Get-Item $daemonExe).Length }
    }
    # The PE machine type must match: an x64 d1vd in an ARM64 build would run emulated.
    $bytes = [IO.File]::ReadAllBytes($daemonExe)
    $pe = [BitConverter]::ToInt32($bytes, 0x3C)
    $machine = [BitConverter]::ToUInt16($bytes, $pe + 4)
    $expected = if ($a -eq 'arm64') { 0xAA64 } else { 0x8664 }
    if ($machine -ne $expected) { throw ("d1vd.exe for {0} has machine type 0x{1:X4}, expected 0x{2:X4}" -f $a, $machine, $expected) }

    # 2. The app
    Step "[$a] dotnet publish"
    $publishArgs = @(
        'publish', (Join-Path $winui 'src\D1V.App\D1V.App.csproj'), '-c', 'Release', '-r', $rid, "-p:Platform=$platform", '--self-contained', 'true',
        '-o', $app, '--artifacts-path', (Join-Path $work "build\$a"),
        "-p:Version=$Version", "-p:D1VBuildNumber=$BuildNumber", "-p:D1VChannel=$Channel", '-p:D1VRelease=true',
        "-p:D1VDaemonPath=$daemonExe", "-p:PublishReadyToRun=$ReadyToRun", '-p:DebugType=portable', '-nologo'
    )
    if ($appGit.commit) { $publishArgs += "-p:D1VCommit=$($appGit.commit)" }
    if ($UpdateFeed) { $publishArgs += "-p:D1VUpdateFeedUrl=$UpdateFeed" }
    if ($SlimWindowsAppSdk) { $publishArgs += '-p:D1VSlimWindowsAppSdk=true' }
    Invoke-Checked 'dotnet publish' { & dotnet @publishArgs }
    if (-not (Test-Path (Join-Path $app 'd1vd.exe'))) { throw 'd1vd.exe did not reach the publish folder' }

    # 3. Symbols out of the app
    Get-ChildItem $app -Recurse -Filter *.pdb | ForEach-Object { Move-Item $_.FullName (Join-Path $symbols $_.Name) -Force }
    if (Test-Path (Join-Path $daemonDir 'd1vd.pdb')) { Copy-Item (Join-Path $daemonDir 'd1vd.pdb') $symbols }

    # 4. Third-party notices
    Step "[$a] third-party notices"
    $assetsFile = Join-Path $work "build\$a\obj\D1V.App\project.assets.json"
    $noticeArgs = @{ AssetsFile = $assetsFile; Rid = $rid; Out = (Join-Path $app 'THIRD-PARTY-NOTICES.txt') }
    if (Test-Path (Join-Path $CliRepo 'Cargo.toml')) { $noticeArgs.CliRepo = $CliRepo; $noticeArgs.Triple = $triple }
    & (Join-Path $PSScriptRoot 'third-party-notices.ps1') @noticeArgs
    Move-Item (Join-Path $app 'THIRD-PARTY-NOTICES.json') (Join-Path $OutDir "licenses-$a.json") -Force

    # 5. Signing our own binaries (Microsoft's are signed by Microsoft)
    if ($signed) {
        Step "[$a] signing ($signMethod)"
        $ours = @(Get-ChildItem $app -File | Where-Object { $_.Name -eq 'D1V.exe' -or $_.Name -eq 'd1vd.exe' -or $_.Name -match '^D1V(\..+)?\.dll$' } | ForEach-Object { $_.FullName })
        & (Join-Path $PSScriptRoot 'sign.ps1') -Files $ours | Out-Null
    }

    # 6. Checks
    Step "[$a] checks"
    $exe = Join-Path $app 'D1V.exe'
    $vi = (Get-Item $exe).VersionInfo
    if ($vi.FileVersion -ne $fileVersion) { throw "D1V.exe file version is $($vi.FileVersion), expected $fileVersion" }
    if (-not $vi.ProductVersion.StartsWith($Version)) { throw "D1V.exe product version is $($vi.ProductVersion), expected $Version" }
    $info.productVersion = $vi.ProductVersion
    $info.appSize = Get-DirSize $app
    $info.appFiles = @(Get-ChildItem $app -Recurse -File).Count
    $canRun = ($a -eq $hostArch) -or ($hostArch -eq 'arm64' -and $a -eq 'x64')
    if ($canRun) {
        $scratch = Join-Path $work "selfcheck\$a"
        New-Item -ItemType Directory -Force $scratch | Out-Null
        $savedHome = $env:D1V_LOCAL_HOME; $savedData = $env:D1V_APP_DATA
        try {
            $env:D1V_LOCAL_HOME = Join-Path $scratch 'local'; $env:D1V_APP_DATA = Join-Path $scratch 'app'
            $p = Start-Process -FilePath $exe -ArgumentList '--version' -Wait -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $scratch 'version.txt')
            # [string] drops the PSPath/ReadCount notes Windows PowerShell 5.1 would serialise into the manifest.
            $versionLine = ([string](Get-Content (Join-Path $scratch 'version.txt') -Raw)).Trim()
            if ($p.ExitCode -ne 0 -or $versionLine -notmatch [regex]::Escape($Version)) { throw "D1V.exe --version printed '$versionLine' (exit $($p.ExitCode))" }
            $watch = [Diagnostics.Stopwatch]::StartNew()
            $checkArgs = @('--self-check')
            if ($env:D1V_TEST_MODE -eq '1') { $checkArgs += '--allow-elevated' }
            $p = Start-Process -FilePath $exe -ArgumentList $checkArgs -Wait -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $scratch 'self-check.txt')
            $watch.Stop()
            $selfCheck = @(Get-Content (Join-Path $scratch 'self-check.txt') | ForEach-Object { [string]$_ })
            $selfCheck | ForEach-Object { Write-Host "  $_" }
            if ($p.ExitCode -ne 0) { throw "D1V.exe --self-check failed (exit $($p.ExitCode))" }
            $daemonLine = $selfCheck | Where-Object { $_ -like 'daemon: d1vd *' } | Select-Object -First 1
            $info.daemonVersion = if ($daemonLine -match 'd1vd (\S+)') { $Matches[1] } else { $null }
            $info.selfCheck = [ordered]@{ exitCode = $p.ExitCode; milliseconds = $watch.ElapsedMilliseconds; output = $selfCheck }
            $info.versionOutput = $versionLine
        } finally {
            $env:D1V_LOCAL_HOME = $savedHome; $env:D1V_APP_DATA = $savedData
        }
    } else {
        Write-Warning "This $hostArch machine cannot run the $a build: --version and --self-check skipped."
        $info.selfCheck = 'skipped: cannot run this architecture on the build machine'
    }

    # 7. Installer
    if (-not $SkipInstaller) {
        Step "[$a] installer"
        $isccArgs = @("/DAppVersion=$Version", "/DFileVersion=$fileVersion", "/DArch=$a", "/DSourceDir=$app", "/DOutputDir=$OutDir", "/DOutputSuffix=$suffix", '/Qp')
        if ($signed) {
            $signScript = Join-Path $PSScriptRoot 'sign.ps1'
            $isccArgs += '/DSigned=1'
            $isccArgs += "/Sd1vsign=powershell.exe -NoProfile -ExecutionPolicy Bypass -File `$q$signScript`$q -Files `$f"
        }
        $isccArgs += (Join-Path $winui 'installer\D1V.iss')
        Invoke-Checked 'ISCC' { & $iscc @isccArgs }
        $setup = Join-Path $OutDir "D1V-Setup-$a$suffix.exe"
        if (-not (Test-Path $setup)) { throw "Installer not produced at $setup" }
        $info.installer = [ordered]@{ file = (Split-Path -Leaf $setup); size = (Get-Item $setup).Length; sha256 = (Sha256 $setup); signature = (Get-AuthenticodeSignature $setup).Status.ToString() }
    }

    # Symbols artifact
    $symbolsZip = Join-Path $OutDir "D1V-Symbols-$a$suffix.zip"
    Compress-Archive -Path (Join-Path $symbols '*') -DestinationPath $symbolsZip -CompressionLevel Optimal -Force
    $info.symbols = [ordered]@{ file = (Split-Path -Leaf $symbolsZip); size = (Get-Item $symbolsZip).Length; files = @(Get-ChildItem $symbols -File).Count }
    $perArch[$a] = $info
}

# --- Tests -----------------------------------------------------------------------------------------
if (-not $SkipTests) {
    foreach ($a in $archs) {
        $platform = if ($a -eq 'arm64') { 'ARM64' } else { 'x64' }
        if (-not (($a -eq $hostArch) -or ($hostArch -eq 'arm64' -and $a -eq 'x64'))) { Write-Warning "tests for $a skipped on $hostArch"; continue }
        Step "[$a] unit tests"
        # --arch makes every test host that architecture (AnyCPU test projects would otherwise run
        # natively); on an Arm64 machine the x64 hosts run under emulation with an x64 .NET runtime.
        $testArgs = @('test', (Join-Path $winui 'D1V.sln'), '-c', 'Release', "-p:Platform=$platform", '--arch', $a,
            '--artifacts-path', (Join-Path $work "test\$a"),
            '--logger', "trx;LogFilePrefix=$a", '--results-directory', (Join-Path $work "test-results\$a"), '-nologo')
        if ($a -ne $hostArch -and -not $env:DOTNET_ROOT_X64 -and (Test-Path "$env:ProgramFiles\dotnet\x64\dotnet.exe")) {
            $env:DOTNET_ROOT_X64 = "$env:ProgramFiles\dotnet\x64"
        }
        Remove-Item -Recurse -Force (Join-Path $work "test-results\$a") -ErrorAction SilentlyContinue
        & dotnet @testArgs
        $testExit = $LASTEXITCODE
        $perArch[$a].tests = Get-TestSummary (Join-Path $work "test-results\$a")
        Write-Host ("  {0}: {1} tests, {2} passed, {3} failed, {4} not run" -f $a, $perArch[$a].tests.total, $perArch[$a].tests.passed, $perArch[$a].tests.failed, $perArch[$a].tests.notExecuted)
        if ($testExit -ne 0) { throw "dotnet test ($a) failed ($testExit)" }
    }
}

# --- Release metadata ---------------------------------------------------------------------------
Step 'checksums and manifests'
$installers = @()
foreach ($a in $archs) {
    if ($perArch[$a].Contains('installer')) {
        $i = $perArch[$a].installer
        $installers += [ordered]@{ arch = $a; url = "$DownloadBaseUrl/$($i.file)"; sha256 = $i.sha256; size = $i.size }
    }
}
if ($installers.Count -gt 0) {
    [ordered]@{
        schema = 1; product = 'd1v-windows'; version = $Version; released = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        notesUrl = "https://github.com/d1vai/d1vai_app/releases/tag/windows-v$Version"; minimumVersion = $null; installers = $installers
    } | ConvertTo-Json -Depth 5 | Set-Content -Encoding utf8 (Join-Path $OutDir 'update-manifest.json')

    # winget draft (not submitted): https://github.com/microsoft/winget-pkgs
    $wg = Join-Path $OutDir 'winget'; New-Item -ItemType Directory -Force $wg | Out-Null
    $schema = '1.28.0'; $id = 'd1vai.D1V'
    @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.version.$schema.schema.json
PackageIdentifier: $id
PackageVersion: $Version
DefaultLocale: en-US
ManifestType: version
ManifestVersion: $schema
"@ | Set-Content -Encoding utf8 (Join-Path $wg "$id.yaml")
    $lines = @("# yaml-language-server: `$schema=https://aka.ms/winget-manifest.installer.$schema.schema.json", "PackageIdentifier: $id", "PackageVersion: $Version",
        'InstallerType: inno', 'Scope: user', 'UpgradeBehavior: install', "ProductCode: '{5DFC10AD-DB79-40FA-91C0-B43A441AEA1D}_is1'",
        'MinimumOSVersion: 10.0.19041.0', 'Protocols:', '- d1v', 'Installers:')
    foreach ($i in $installers) { $lines += @("- Architecture: $($i.arch)", "  InstallerUrl: $($i.url)", "  InstallerSha256: $($i.sha256.ToUpperInvariant())") }
    $lines += @('ManifestType: installer', "ManifestVersion: $schema")
    $lines | Set-Content -Encoding utf8 (Join-Path $wg "$id.installer.yaml")
    @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.defaultLocale.$schema.schema.json
PackageIdentifier: $id
PackageVersion: $Version
PackageLocale: en-US
Publisher: d1vai
PublisherUrl: https://d1v.ai/
PublisherSupportUrl: https://github.com/d1vai/d1vai_app/issues
PackageName: D1V
PackageUrl: https://d1v.ai/download
License: MIT
LicenseUrl: https://github.com/d1vai/d1vai_app/blob/main/LICENSE
ShortDescription: A local coding agent workbench for Windows.
Moniker: d1v
Tags:
- ai
- agent
- coding
ReleaseNotesUrl: https://github.com/d1vai/d1vai_app/releases/tag/windows-v$Version
ManifestType: defaultLocale
ManifestVersion: $schema
"@ | Set-Content -Encoding utf8 (Join-Path $wg "$id.locale.en-US.yaml")
}

if (-not $signed) {
    @"
UNSIGNED BUILD - not for publishing.
These installers and binaries carry no Authenticode signature. Windows SmartScreen will warn
anyone who runs them. Build a release with scripts\release.ps1 -Sign (docs\RELEASE.md).
"@ | Set-Content -Encoding utf8 (Join-Path $OutDir 'UNSIGNED.txt')
}

$manifest = [ordered]@{
    product = 'D1V for Windows'
    version = $Version; fileVersion = $fileVersion; buildNumber = $BuildNumber; channel = $Channel
    signed = $signed; signingMethod = $signMethod; readyToRun = $ReadyToRun; slimWindowsAppSdk = $SlimWindowsAppSdk; updateFeed = $(if ($UpdateFeed) { $UpdateFeed } else { $null })
    builtAtUtc = (Get-Date).ToUniversalTime().ToString('o'); buildSeconds = [int]((Get-Date) - $started).TotalSeconds
    sources = [ordered]@{ d1vai_app = $appGit; d1v_cli = $cliGit }
    tools = $tools
    architectures = $perArch
}
$manifest | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8 (Join-Path $OutDir 'build-manifest.json')

$sums = Get-ChildItem $OutDir -Recurse -File | Where-Object { $_.Name -ne 'SHA256SUMS.txt' } | Sort-Object FullName | ForEach-Object {
    "{0} *{1}" -f (Sha256 $_.FullName), $_.FullName.Substring($OutDir.Length + 1).Replace('\', '/')
}
[IO.File]::WriteAllText((Join-Path $OutDir 'SHA256SUMS.txt'), (($sums -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))

Step 'done'
Get-ChildItem $OutDir -File | ForEach-Object { Write-Host ("  {0,-40} {1,8:N1} MB" -f $_.Name, ($_.Length / 1MB)) }
foreach ($a in $archs) { Write-Host ("  {0}: app {1:N1} MB in {2} files; daemon {3}" -f $a, ($perArch[$a].appSize / 1MB), $perArch[$a].appFiles, $perArch[$a]['daemonVersion']) }
if (-not $signed) { Write-Warning 'UNSIGNED build (see UNSIGNED.txt)' }
Write-Host "Release folder: $OutDir"
