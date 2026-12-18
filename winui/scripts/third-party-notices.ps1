<#
.SYNOPSIS
  Writes THIRD-PARTY-NOTICES.txt for one build: the NuGet packages D1V.exe ships and the Rust
  crates compiled into d1vd.exe, with their licence texts, plus licenses.json with a licence check.

.DESCRIPTION
  NuGet: the packages resolved for the app's runtime identifier (project.assets.json of D1V.App
  after restore), each with the licence expression or file from its .nuspec, plus the .NET and
  Windows App SDK runtimes that a self-contained app carries.
  Rust: `cargo metadata --filter-platform <triple>` from the d1v-cli checkout, walked from the
  d1v-daemon package along normal (non-dev, non-build) dependencies; each crate's LICENSE*,
  COPYING* and NOTICE* files from the Cargo registry. Identical texts are printed once.
  This is what cargo-about does, without installing another tool.

  The check sorts every licence into permissive / weak copyleft / strong copyleft / proprietary /
  unknown; anything but permissive is listed under "review" in licenses.json and on the console,
  and -FailOnCopyleft makes strong copyleft or unknown licences fail the build.

.EXAMPLE
  scripts\third-party-notices.ps1 -AssetsFile artifacts\obj\D1V.App\project.assets.json -Rid win-arm64 `
    -CliRepo ..\..\d1v-cli -Triple aarch64-pc-windows-msvc -Out artifacts\release\THIRD-PARTY-NOTICES.txt
#>
param(
    [Parameter(Mandatory)] [string] $AssetsFile,
    [Parameter(Mandatory)] [ValidateSet('win-x64', 'win-arm64')] [string] $Rid,
    [string] $CliRepo = '',
    [string] $Triple = '',
    [Parameter(Mandatory)] [string] $Out,
    [switch] $FailOnCopyleft
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$winui = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $winui

$permissive = @('MIT', 'MIT-0', 'Apache-2.0', 'Apache-2.0 WITH LLVM-exception', 'BSD-2-Clause', 'BSD-3-Clause', 'ISC', 'Zlib', '0BSD', 'CC0-1.0',
    'Unlicense', 'BSL-1.0', 'Unicode-3.0', 'Unicode-DFS-2016', 'OpenSSL', 'CDLA-Permissive-2.0', 'MS-PL', 'X11', 'NCSA', 'bzip2-1.0.6', 'Python-2.0')
$weak = @('MPL-2.0', 'LGPL-2.1', 'LGPL-2.1-only', 'LGPL-2.1-or-later', 'LGPL-3.0', 'LGPL-3.0-only', 'LGPL-3.0-or-later', 'EPL-2.0', 'CDDL-1.0', 'MS-RL')
$strong = @('GPL-2.0', 'GPL-2.0-only', 'GPL-2.0-or-later', 'GPL-3.0', 'GPL-3.0-only', 'GPL-3.0-or-later', 'AGPL-3.0', 'AGPL-3.0-only', 'AGPL-3.0-or-later', 'SSPL-1.0')

# The most permissive reading of an SPDX expression: OR picks the best side, AND the worst.
function Get-LicenseClass([string] $expression) {
    if (-not $expression) { return 'unknown' }
    $e = $expression.Trim() -replace '\s*/\s*', ' OR '
    $rank = @{ permissive = 0; weak = 1; proprietary = 2; strong = 3; unknown = 4 }
    $best = 'unknown'
    foreach ($alt in ($e -split '\s+OR\s+')) {
        $worst = 'permissive'
        foreach ($part in ($alt -split '\s+AND\s+')) {
            $id = $part.Trim().Trim('(', ')').Trim()
            $c = if ($permissive -contains $id) { 'permissive' } elseif ($weak -contains $id) { 'weak' } elseif ($strong -contains $id) { 'strong' } else { 'unknown' }
            if ($rank[$c] -gt $rank[$worst]) { $worst = $c }
        }
        if ($rank[$worst] -lt $rank[$best]) { $best = $worst }
    }
    return $best
}

$components = New-Object System.Collections.Generic.List[object]
$texts = @{}   # sha256 -> text
function Add-Text([string] $text) {
    $norm = ($text -replace "`r`n", "`n").Trim()
    $sha = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($norm))).Replace('-', '').Substring(0, 12)
    if (-not $texts.ContainsKey($sha)) { $texts[$sha] = $norm }
    return $sha
}

# --- NuGet -------------------------------------------------------------------------------------
$assets = Get-Content -Raw $AssetsFile | ConvertFrom-Json
$folders = @($assets.packageFolders.PSObject.Properties.Name)
$targetName = @($assets.targets.PSObject.Properties.Name | Where-Object { $_ -like "*/$Rid" }) | Select-Object -First 1
if (-not $targetName) { throw "No target for $Rid in $AssetsFile (restore with -r $Rid first)" }
foreach ($entry in $assets.targets.$targetName.PSObject.Properties) {
    if ($entry.Value.type -ne 'package') { continue }
    $name, $version = $entry.Name.Split('/')
    # Build-time tools (makepri, the MSIX tooling): nothing of theirs ships in the app.
    if ($name -like 'Microsoft.Windows.SDK.BuildTools*') { continue }
    $library = $assets.libraries.$($entry.Name)
    $dir = $null
    foreach ($f in $folders) { $p = Join-Path $f $library.path; if (Test-Path $p) { $dir = $p; break } }
    $expression = $null; $url = $null; $fileSha = $null; $projectUrl = $null; $authors = $null; $copyright = $null
    if ($dir) {
        $nuspec = Get-ChildItem $dir -Filter *.nuspec | Select-Object -First 1
        if ($nuspec) {
            [xml] $x = Get-Content -Raw $nuspec.FullName
            $m = $x.package.metadata
            $authors = $m.authors
            if ($m.PSObject.Properties['copyright']) { $copyright = $m.copyright }
            if ($m.PSObject.Properties['projectUrl']) { $projectUrl = $m.projectUrl }
            if ($m.PSObject.Properties['licenseUrl']) { $url = $m.licenseUrl }
            if ($m.PSObject.Properties['license']) {
                $lic = $m.license
                if ($lic.type -eq 'expression') { $expression = $lic.'#text' }
                elseif ($lic.type -eq 'file') {
                    $lf = Join-Path $dir $lic.'#text'
                    if (Test-Path $lf) { $fileSha = Add-Text (Get-Content -Raw $lf) }
                }
            }
        }
        if (-not $fileSha) {
            $lf = Get-ChildItem $dir -File | Where-Object { $_.Name -match '^(LICEN[CS]E|EULA)(\.txt|\.md)?$' } | Select-Object -First 1
            if ($lf) { $fileSha = Add-Text (Get-Content -Raw $lf.FullName) }
        }
    }
    $class = if ($expression) { Get-LicenseClass $expression } elseif ($name -like 'Microsoft.WindowsAppSDK*' -or $name -like 'Microsoft.Windows.SDK.BuildTools*' -or $name -eq 'Microsoft.Web.WebView2') { 'proprietary' } elseif ($fileSha -and $texts[$fileSha] -match '(?i)MIT License|Permission is hereby granted, free of charge') { 'permissive' } else { 'unknown' }
    if ($name -like 'Microsoft.WindowsAppSDK*' -and -not $expression) { $expression = 'Microsoft Software License Terms (redistributable)' }
    $components.Add([pscustomobject]@{ ecosystem = 'nuget'; name = $name; version = $version; license = $expression; licenseUrl = $url; textId = $fileSha; class = $class; url = $projectUrl; authors = $authors; copyright = $copyright })
}
# Self-contained: the .NET runtime itself ships inside the app.
$runtimeVersion = $null
if ($assets.project.frameworks) {
    foreach ($fw in $assets.project.frameworks.PSObject.Properties) {
        if ($fw.Value.PSObject.Properties['downloadDependencies']) {
            foreach ($d in $fw.Value.downloadDependencies) {
                if ($d.name -like "Microsoft.NETCore.App.Runtime.$Rid" -or $d.name -like "Microsoft.WindowsDesktop.App.Runtime.$Rid") {
                    # "[9.0.23, 9.0.23]": the lower bound is the version that is downloaded.
                    $v = (($d.version -replace '[\[\]\( \)]', '') -split ',')[0]
                    $text = $null
                    foreach ($f in $folders) {
                        $p = Join-Path $f "$($d.name.ToLowerInvariant())\$v"
                        $lf = Get-ChildItem $p -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(LICENSE|THIRD-PARTY-NOTICES)' }
                        foreach ($l in $lf) { $text = Add-Text (Get-Content -Raw $l.FullName); $components.Add([pscustomobject]@{ ecosystem = 'nuget'; name = "$($d.name) ($($l.Name))"; version = $v; license = 'MIT'; licenseUrl = $null; textId = $text; class = 'permissive'; url = 'https://github.com/dotnet/runtime'; authors = 'Microsoft'; copyright = '.NET Foundation and Contributors' }) }
                    }
                    if (-not $text) { $components.Add([pscustomobject]@{ ecosystem = 'nuget'; name = $d.name; version = $v; license = 'MIT'; licenseUrl = 'https://github.com/dotnet/runtime/blob/main/LICENSE.TXT'; textId = $null; class = 'permissive'; url = 'https://github.com/dotnet/runtime'; authors = 'Microsoft'; copyright = '.NET Foundation and Contributors' }) }
                }
            }
        }
    }
}

# --- Rust ----------------------------------------------------------------------------------------
if ($CliRepo) {
    if (-not $Triple) { throw '-Triple is required with -CliRepo' }
    Push-Location $CliRepo
    try {
        $json = & cargo metadata --format-version 1 --locked --filter-platform $Triple
        if ($LASTEXITCODE -ne 0) { throw 'cargo metadata failed' }
    } finally { Pop-Location }
    $meta = $json | ConvertFrom-Json
    $byId = @{}; foreach ($p in $meta.packages) { $byId[$p.id] = $p }
    $nodes = @{}; foreach ($n in $meta.resolve.nodes) { $nodes[$n.id] = $n }
    $root = ($meta.packages | Where-Object { $_.name -eq 'd1v-daemon' } | Select-Object -First 1).id
    $seen = @{}; $queue = New-Object System.Collections.Generic.Queue[string]; $queue.Enqueue($root)
    while ($queue.Count -gt 0) {
        $id = $queue.Dequeue()
        if ($seen.ContainsKey($id)) { continue }
        $seen[$id] = $true
        foreach ($dep in $nodes[$id].deps) {
            $normal = @($dep.dep_kinds | Where-Object { $_.kind -eq $null }).Count -gt 0
            if ($normal) { $queue.Enqueue($dep.pkg) }
        }
    }
    foreach ($id in $seen.Keys) {
        $p = $byId[$id]
        if ($p.source -eq $null) { continue } # our own workspace crates (MIT, d1v-cli's LICENSE)
        $dir = Split-Path -Parent $p.manifest_path
        $ids = @()
        $files = Get-ChildItem $dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(LICEN[CS]E|COPYING|NOTICE|COPYRIGHT)([-_.].*)?$' } | Sort-Object Name
        foreach ($f in $files) { $ids += Add-Text (Get-Content -Raw $f.FullName) }
        $isProcMacro = @($p.targets | Where-Object { $_.kind -contains 'proc-macro' }).Count -gt 0
        $components.Add([pscustomobject]@{ ecosystem = 'cargo'; name = $p.name; version = $p.version; license = $p.license; licenseUrl = $null; textId = ($ids -join ','); class = (Get-LicenseClass $p.license); url = $p.repository; authors = ($p.authors -join ', '); copyright = $null; buildOnly = $isProcMacro })
    }
}

# --- Write ---------------------------------------------------------------------------------------
$sorted = $components | Sort-Object ecosystem, name, version
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine('D1V for Windows - third-party notices')
[void]$sb.AppendLine('======================================')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('D1V is distributed under the MIT License (below). It includes the components listed here,')
[void]$sb.AppendLine('each under its own licence. Licence texts follow the list; identical texts are printed once.')
[void]$sb.AppendLine('Generated by scripts\third-party-notices.ps1 for ' + $Rid + '.')
[void]$sb.AppendLine('')
foreach ($lic in @((Join-Path $repoRoot 'LICENSE'))) { if (Test-Path $lic) { [void]$sb.AppendLine((Get-Content -Raw $lic).Trim()); [void]$sb.AppendLine('') } }
if ($CliRepo) {
    $cliNotices = Join-Path $CliRepo 'docs\local-daemon\THIRD_PARTY_NOTICES.md'
    if (Test-Path $cliNotices) {
        [void]$sb.AppendLine('---- Code ported into the local daemon (d1v-cli docs/local-daemon/THIRD_PARTY_NOTICES.md) ----')
        [void]$sb.AppendLine((Get-Content -Raw $cliNotices).Trim()); [void]$sb.AppendLine('')
    }
}
foreach ($group in @(@{ k = 'nuget'; t = 'Packages in D1V.exe (NuGet)' }, @{ k = 'cargo'; t = 'Crates in d1vd.exe (Rust)' })) {
    $items = @($sorted | Where-Object { $_.ecosystem -eq $group.k })
    if ($items.Count -eq 0) { continue }
    [void]$sb.AppendLine("==== $($group.t): $($items.Count) ====")
    foreach ($c in $items) {
        $line = "- $($c.name) $($c.version): $($c.license)"
        if ($c.licenseUrl) { $line += " <$($c.licenseUrl)>" }
        if ($c.textId) { $line += " [text $($c.textId)]" }
        if ($c.url) { $line += " - $($c.url)" }
        [void]$sb.AppendLine($line)
    }
    [void]$sb.AppendLine('')
}
[void]$sb.AppendLine('==== Licence texts ====')
foreach ($k in ($texts.Keys | Sort-Object)) {
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("---- [text $k] ----")
    [void]$sb.AppendLine($texts[$k])
}
New-Item -ItemType Directory -Force (Split-Path -Parent $Out) | Out-Null
[IO.File]::WriteAllText($Out, ($sb.ToString() -replace "`r?`n", "`r`n"), (New-Object Text.UTF8Encoding($false)))

$review = @($sorted | Where-Object { $_.class -ne 'permissive' })
$report = [ordered]@{
    rid = $Rid
    triple = $Triple
    counts = [ordered]@{ nuget = @($sorted | Where-Object { $_.ecosystem -eq 'nuget' }).Count; cargo = @($sorted | Where-Object { $_.ecosystem -eq 'cargo' }).Count }
    review = $review | Select-Object ecosystem, name, version, license, class, licenseUrl
    components = $sorted | Select-Object ecosystem, name, version, license, class
}
$report | ConvertTo-Json -Depth 5 | Set-Content -Encoding utf8 ([IO.Path]::ChangeExtension($Out, '.json'))
Write-Host "Notices: $Out ($($report.counts.nuget) NuGet, $($report.counts.cargo) crates, $($texts.Count) licence texts)"
foreach ($r in $review) { Write-Host ("  review: {0} {1} {2} -> {3}" -f $r.ecosystem, $r.name, $r.license, $r.class) }
if ($FailOnCopyleft -and @($review | Where-Object { $_.class -in @('strong', 'unknown') -and -not ($_.PSObject.Properties['buildOnly'] -and $_.buildOnly) }).Count -gt 0) {
    throw 'Strong-copyleft or unknown licences found (see the review list)'
}
