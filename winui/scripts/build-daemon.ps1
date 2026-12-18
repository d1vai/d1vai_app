<#
.SYNOPSIS
  Builds the local daemon (d1vd.exe) for one architecture from a d1v-cli checkout, with a PDB.

.DESCRIPTION
  Runs the release build described in d1v-cli/docs/local-daemon/ARCHITECTURE.md ("Windows"):
    cargo build --release --locked -p d1v-daemon --bin d1vd --target <triple>
  ARM64 needs clang-cl for the C parts of the TLS stack (ring, aws-lc-sys): the script points
  CC_aarch64_pc_windows_msvc at the clang-cl.exe of the Visual Studio LLVM component (or LLVM on
  PATH) unless that variable is already set.

  d1v-cli's release profile strips symbols. On Windows the symbols live in a separate PDB, so the
  script asks Cargo for line tables and no stripping through CARGO_PROFILE_RELEASE_* variables: the
  exe is the same size, and the PDB goes into the symbols artifact. /PDBALTPATH keeps the build
  folder out of the exe and --remap-path-prefix keeps it out of panic messages, so two builds of
  one commit on different machines differ only where the toolchain itself is not reproducible.

  Output in -OutDir: d1vd.exe, d1vd.pdb (when produced) and daemon-build.json (commit, toolchain,
  triple, SHA-256). Nothing in d1v-cli is modified.

.EXAMPLE
  scripts\build-daemon.ps1 -CliRepo ..\..\d1v-cli -Arch arm64 -OutDir artifacts\daemon\arm64
#>
param(
    [Parameter(Mandatory)] [string] $CliRepo,
    [Parameter(Mandatory)] [ValidateSet('x64', 'arm64')] [string] $Arch,
    [Parameter(Mandatory)] [string] $OutDir,
    # Cargo's target folder; default <CliRepo>\target. CI caches it.
    [string] $TargetDir = '',
    [switch] $AllowDirty
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$CliRepo = (Resolve-Path $CliRepo).Path
if (-not (Test-Path (Join-Path $CliRepo 'Cargo.toml'))) { throw "No Cargo.toml in $CliRepo" }
$triple = if ($Arch -eq 'arm64') { 'aarch64-pc-windows-msvc' } else { 'x86_64-pc-windows-msvc' }
$tripleVar = $triple.ToUpperInvariant().Replace('-', '_')
if (-not $TargetDir) { $TargetDir = Join-Path $CliRepo 'target' }

# The commit being built. A dirty tree is refused for releases unless -AllowDirty.
$commit = $null; $dirty = $null
$ErrorActionPreference = 'Continue' # git's stderr must not stop Windows PowerShell 5.1
if (Get-Command git -ErrorAction SilentlyContinue) {
    $commit = (& git -C $CliRepo rev-parse HEAD 2>$null)
    if ($LASTEXITCODE -eq 0) {
        $dirty = [bool](& git -C $CliRepo status --porcelain --untracked-files=no)
        if ($dirty -and -not $AllowDirty) { $ErrorActionPreference = 'Stop'; throw "d1v-cli at $CliRepo has uncommitted changes (pass -AllowDirty for a test build)" }
    } else { $commit = $null }
}
$ErrorActionPreference = 'Stop'

function Find-ClangCl {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        foreach ($vs in & $vswhere -all -products * -property installationPath) {
            $hit = Get-ChildItem (Join-Path $vs 'VC\Tools\Llvm') -Recurse -Filter clang-cl.exe -ErrorAction SilentlyContinue |
                Sort-Object { $_.FullName -notmatch '\\ARM64\\' } | Select-Object -First 1
            if ($hit) { return $hit.FullName }
        }
    }
    $onPath = Get-Command clang-cl.exe -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }
    foreach ($p in "$env:ProgramFiles\LLVM\bin\clang-cl.exe") { if (Test-Path $p) { return $p } }
    return $null
}

$saved = @{}
function Set-BuildEnv([string] $name, [string] $value) {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $value)
}
try {
    if ($Arch -eq 'arm64' -and -not [Environment]::GetEnvironmentVariable('CC_aarch64_pc_windows_msvc')) {
        $clang = Find-ClangCl
        if (-not $clang) { throw 'clang-cl.exe not found: install the "C++ Clang Compiler for Windows" component of Visual Studio Build Tools, or set CC_aarch64_pc_windows_msvc' }
        Set-BuildEnv 'CC_aarch64_pc_windows_msvc' $clang
        Write-Host "CC_aarch64_pc_windows_msvc=$clang"
    }
    Set-BuildEnv 'CARGO_PROFILE_RELEASE_STRIP' 'none'
    Set-BuildEnv 'CARGO_PROFILE_RELEASE_DEBUG' 'line-tables-only'
    Set-BuildEnv "CARGO_TARGET_$($tripleVar)_RUSTFLAGS" "--remap-path-prefix=$CliRepo=d1v-cli -Clink-arg=/PDBALTPATH:%_PDB%"
    Set-BuildEnv 'CARGO_TARGET_DIR' $TargetDir

    Push-Location $CliRepo
    try {
        # Native tools write progress to stderr; Windows PowerShell 5.1 would turn that into errors under 'Stop'.
        $ErrorActionPreference = 'Continue'
        & rustup target add $triple
        $started = Get-Date
        & cargo build --release --locked -p d1v-daemon --bin d1vd --target $triple
        if ($LASTEXITCODE -ne 0) { throw "cargo build failed ($LASTEXITCODE)" }
        $seconds = [int]((Get-Date) - $started).TotalSeconds
        $rustc = (& rustc --version)
        $cargo = (& cargo --version)
    } finally { Pop-Location; $ErrorActionPreference = 'Stop' }
} finally {
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
}

$built = Join-Path $TargetDir "$triple\release"
New-Item -ItemType Directory -Force $OutDir | Out-Null
Copy-Item (Join-Path $built 'd1vd.exe') $OutDir -Force
$pdb = Join-Path $built 'd1vd.pdb'
if (Test-Path $pdb) { Copy-Item $pdb $OutDir -Force } else { Write-Warning 'cargo produced no d1vd.pdb' }

$version = (Select-String -Path (Join-Path $CliRepo 'Cargo.toml') -Pattern '^\s*version\s*=\s*"([^"]+)"' | Select-Object -First 1).Matches[0].Groups[1].Value
$exe = Join-Path $OutDir 'd1vd.exe'
$info = [ordered]@{
    version        = $version
    commit         = $commit
    dirty          = $dirty
    target         = $triple
    rustc          = $rustc
    cargo          = $cargo
    buildSeconds   = $seconds
    sha256         = (Get-FileHash -Algorithm SHA256 $exe).Hash.ToLowerInvariant()
    size           = (Get-Item $exe).Length
}
$info | ConvertTo-Json | Set-Content -Encoding utf8 (Join-Path $OutDir 'daemon-build.json')
Write-Host "d1vd $version ($triple) -> $exe ($([math]::Round($info.size / 1MB, 1)) MB, $seconds s)"
