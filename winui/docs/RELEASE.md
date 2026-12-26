# Releasing D1V for Windows

How the native Windows app (`winui/`) goes from a clean checkout to a build users can install, and
what the owner still has to supply. Nothing in this folder publishes anything: the scripts build
and check, a person uploads.

- [What a release is](#what-a-release-is)
- [Checklist: clean checkout to published build](#checklist-clean-checkout-to-published-build)
- [Manual verification](#manual-verification)
- [Rollback](#rollback)
- [What the owner must supply or decide](#what-the-owner-must-supply-or-decide)
- [Signing](#signing)
- [Installer: why Inno Setup, not MSIX](#installer-why-inno-setup-not-msix)
- [Updates](#updates)
- [Diagnostics](#diagnostics)
- [Build choices: ReadyToRun, trimming, single file, Windows App SDK components](#build-choices)
- [Size, startup and memory budget](#size-startup-and-memory-budget)
- [Licences](#licences)
- [CI](#ci)

## Releases

Merging to `main` publishes by itself (`.github/workflows/windows-native.yml`) when the version in
`winui/version.json` has no `windows-v<version>` release yet. So to release:

- Raise `version` in `winui/version.json`.
- Write what is new in `ReleaseTour/pages.json` (shared with macOS; `media` may name an image, GIF or MP4 next to
  it). The app shows the titles before an update and the whole tour, with its media, after it.
- `"required": true` makes the update required: older apps must install it. Set it back to `false` for the next
  release; the older one stays required.

Installed apps ask `https://api.d1v.ai/api/desktop/updates/windows`, which the backend builds from those releases.
The backend also copies the installers to D1V Storage for mainland China. The installers are unsigned, so an app
accepts them by the feed's SHA-256 and only from D1V's GitHub releases or storage. Version 2.0.1 has no update check
and must be updated by hand once.

## What a release is

`scripts\release.ps1 -Version x.y.z` builds, for each architecture (`-Arch x64|arm64|both`):

| Output (in `artifacts\release\<version>\`, git-ignored) | What |
| --- | --- |
| `D1V-Setup-<arch>.exe` | Per-user installer (Inno Setup). `-unsigned` is appended when it is not signed |
| `D1V-Symbols-<arch>.zip` | PDBs of D1V and `d1vd.pdb`, kept out of the installer |
| `licenses-<arch>.json` | Licence inventory and review list (the text version ships as `THIRD-PARTY-NOTICES.txt`) |
| `update-manifest.json` | The entry for the update feed (see [Updates](#updates)) |
| `winget\` | A winget manifest draft (not submitted) |
| `build-manifest.json` | Version, both repositories' commits, tool versions, per-file hashes, test counts, self-check output |
| `SHA256SUMS.txt` | Checksums of everything above |
| `UNSIGNED.txt` | Only when unsigned: says so, so the build cannot be mistaken for a release |

Inside the installer: the self-contained app (.NET 9 and the Windows App SDK, no prerequisites),
`d1vd.exe` built from `d1v-cli` for the same architecture, and `THIRD-PARTY-NOTICES.txt`.

Version stamping: `-Version 2.0.0 -BuildNumber 17` gives file version `2.0.0.17`, product and
informational version `2.0.0+<commit>`, the installer's `AppVersion` `2.0.0`, the uninstall
entry's `DisplayVersion` `2.0.0`, and Settings > About shows `2.0.0 (<short commit>)` plus the
running `d1vd` version, which comes from the daemon's hello (`d1vd` has no `--version` switch yet).
In CI the build number is the run number.

`D1V.exe --version` prints the version, architecture, channel and commit without opening a window.
`D1V.exe --self-check` starts the bundled daemon, connects, prints both versions and timings, stops
the daemon again if it started it, and exits 0 (2 = daemon not found, 3 = failed, 4 = incompatible
protocol). Neither opens a window, and neither registers anything.

## Checklist: clean checkout to published build

On a Windows 11 machine with the Visual Studio 2022 Build Tools (C++ workload; for ARM64 also
"C++ Clang tools"), the .NET 9 SDK (`global.json`), rustup and Inno Setup 6.3+ (or 7).

1. **Sources.** Clean checkouts of `d1vai_app` (the release commit) and `d1v-cli` at the commit the
   release bundles (CI pins it as `D1V_CLI_REF` in `.github/workflows/windows-native.yml`; bump it
   on purpose). `release.ps1` refuses a dirty `d1vai_app`; `build-daemon.ps1` refuses a dirty `d1v-cli`.
2. **Version.** Pick `x.y.z` (the macOS app is 2.0.0 in `apple/project.yml`; keep the two in step
   unless there is a reason not to). Pre-releases: `x.y.z-beta.1` (channel `beta`).
3. **Signing set up** (see [Signing](#signing)): `scripts\sign.ps1 -Describe` prints the method
   that will be used. `none` means an unsigned build.
4. **Build:**
   ```powershell
   scripts\release.ps1 -Version 2.0.0 -Arch both -BuildDaemon -CliRepo C:\src\d1v-cli -Sign
   # or with daemons built elsewhere: -Daemon C:\daemons\{arch}\d1vd.exe
   # optional: -UpdateFeed https://<host>/windows/stable.json  (overrides the signed build default)
   ```
   It runs the unit tests for both architectures (x64 under emulation on an Arm64 machine),
   `--version` and `--self-check` against a scratch daemon root, and stops on any failure.
5. **Installer check:** `scripts\verify-install.ps1 -Installer <new setup> -Upgrade <...> -Scratch C:\scratch\verify`
   on a test machine or VM (see [Manual verification](#manual-verification) for the order).
6. **Manual verification** below, on at least one x64 and one Arm64 machine.
7. **Publish** (manual, by the owner): create the GitHub release `windows-v<version>`, upload the
   two installers under their stable names (`D1V-Setup-x64.exe`, `D1V-Setup-arm64.exe`) and
   `SHA256SUMS.txt`. Keep the symbols zip and `build-manifest.json` with the release or in private
   storage (symbols are needed to read crash dumps from that exact build).
8. **Update feed** Check the API after publishing the stable release. For a custom feed, upload
   `update-manifest.json` after the installers are downloadable.
9. **Download page / winget:** point the website's Windows download at the new assets; submit the
   winget draft from `winget\` with `wingetcreate` or a PR to `microsoft/winget-pkgs` if you use winget.
10. **Tag** the `d1vai_app` commit `windows-v<version>`.

## Manual verification

Automated (`verify-install.ps1`, headless, scratch data only):
silent install -> files, Start menu shortcut, `d1v://` and `d1vai://`, the Explorer verb when chosen,
uninstall entry -> installed `--version` and `--self-check` -> upgrade over it while the daemon runs
(daemon stopped, stale files removed, user data kept, version changed) -> downgrade refused ->
uninstall leaves only user data (`%LOCALAPPDATA%\D1V`, `%LOCALAPPDATA%\ai.d1v`).

By hand, on a clean x64 and a clean Arm64 machine (or VM snapshots), with the downloaded installer:

- [ ] SmartScreen: what the download and first run show (signed: publisher name; unsigned: "Windows protected your PC").
- [ ] Interactive install: no UAC prompt; the D1V entry in Start; "Launch D1V" at the end opens it.
- [ ] First run: sign in (the `d1vai://` callback returns to the app), open a folder, run a turn.
- [ ] `d1v://` from a browser or `Win+R` opens the app; Explorer "Open in D1V" when it was chosen.
- [ ] Toast on a finished turn; Approve/Reject from a toast.
- [ ] Settings > About: version, `d1vd` version, "Unsigned build" label only on unsigned builds,
      Open logs folder, Copy diagnostics (paste it: no tokens, paths under `%USERPROFILE%` shortened),
      Third-party notices opens.
- [ ] Upgrade while D1V runs with an active turn: the installer asks first; after "Yes" D1V closes,
      the daemon stops, the new version starts with the old sessions.
- [ ] In-app update (when a feed is configured): "Update available" -> "Install and restart";
      with a turn running it asks before closing anything.
- [ ] Settings > Apps > Installed apps > D1V > Uninstall: no window left, Start entry gone,
      `d1v://` unregistered, user data still there.
- [ ] Startup time and memory (see the [budget](#size-startup-and-memory-budget)).

## Rollback

- **A bad release that is published:** take the assets down from the GitHub release (or mark it
  pre-release so `releases/latest` points at the previous one), and point the update feed back at
  the previous version's `update-manifest.json`. Installed copies that already updated stay on the
  bad version: the installer refuses downgrades, so the fix is a new, higher version
  (`x.y.z+1`) with the revert. Ship that rather than asking users to downgrade.
- **One user who needs the previous version now:** uninstall (user data stays), then install the
  older installer, or run it with `/ALLOWDOWNGRADE`, which skips the downgrade check. The daemon's
  database is forward-migrated by `d1vd`; an older `d1vd` refuses a newer schema, so check
  `d1v-cli`'s changelog before telling a user to downgrade across a schema change.
- **Bad update feed entry:** replace the feed file. Clients check at startup and every four hours (and on
  "Check for updates") and verify size, SHA-256 and the signature before running anything, so a
  wrong entry fails verification rather than installing something else.

## What the owner must supply or decide

| Item | Why | Notes |
| --- | --- | --- |
| **Code-signing certificate or Artifact Signing account** | Unsigned installers get SmartScreen's "Windows protected your PC" and are blocked by some corporate policies | [Signing](#signing). Until then builds are labelled unsigned |
| **Download page** | The website currently offers the macOS DMG | Point a Windows button at `https://github.com/d1vai/d1v-app/releases/latest/download/D1V-Setup-x64.exe` (and `-arm64`), like `d1vai/app/lib/app-downloads.ts` does for `D1V.dmg` |
| **winget** | Optional discovery and `winget install d1vai.D1V` | Review `winget\` (identifier `d1vai.D1V`, schema 1.28.0, `InstallerType: inno`, `Scope: user`) and submit, after the first signed release |
| **Version line** | Windows starts at 2.0.0 next to macOS 2.0.0, or at 1.0.0 | One decision, then keep it |
| **Native crash dumps** | The in-app crash reporter covers .NET exceptions; a crash in native code (WinUI, WebView2, the GPU driver) goes to Windows Error Reporting | Optional: document `HKCU\Software\Microsoft\Windows\Windows Error Reporting\LocalDumps\D1V.exe` for support cases |
| **The licence review** | See [Licences](#licences) | Two items need a look before the first public release |

## Signing

`scripts\sign.ps1` signs with SHA-256 and an RFC 3161 timestamp (so signatures outlive the
certificate), retries a flaky timestamp server, and checks each result with
`Get-AuthenticodeSignature`. `release.ps1 -Sign` signs `D1V.exe`, our `D1V.*.dll`, `d1vd.exe`, the
installer and its uninstaller (Inno's `SignTool`). Third-party binaries keep their own signatures.
No key, password or token is ever passed on a command line, written to the repository or printed.

Methods, in the order `sign.ps1` picks them:

1. **Certificate store:** `-Thumbprint <sha1>` or `D1V_SIGN_THUMBPRINT`. For an OV or EV
   certificate on a USB token or HSM whose certificate is in `Cert:\CurrentUser\My` or `LocalMachine\My`.
   Since 1 June 2023 the private keys of publicly trusted code-signing certificates must live in
   hardware (FIPS 140-2 level 2 / Common Criteria EAL4+), so there is no `.pfx` to put in CI
   ([CA/Browser Forum code-signing requirements](https://cabforum.org/working-groups/code-signing/requirements/)).
2. **Microsoft Artifact Signing** (formerly Trusted Signing): `D1V_SIGN_ARTIFACT_ENDPOINT`,
   `D1V_SIGN_ARTIFACT_ACCOUNT`, `D1V_SIGN_ARTIFACT_PROFILE`, `D1V_SIGN_ARTIFACT_DLIB` (path to
   `Azure.CodeSigning.Dlib.dll` from the NuGet package `Microsoft.ArtifactSigning.Client`), with
   Azure credentials from the environment (in GitHub Actions: `azure/login` with OIDC, no stored secret)
   ([signing integrations](https://learn.microsoft.com/en-us/azure/artifact-signing/how-to-signing-integrations)).
3. **Any other signer:** `D1V_SIGN_COMMAND` with `{file}`, for a cloud HSM's own tool.

`D1V_SIGN_TIMESTAMP_URL` overrides the timestamp server (default DigiCert's; Artifact Signing uses
`http://timestamp.acs.microsoft.com`).

The development certificate from `new-dev-cert.ps1` is not a signing method here: it is
self-signed, its key never leaves the developer's `Cert:\CurrentUser\My`, and it is only for local
MSIX tests on that developer's own machine.

### What to buy: OV, EV or Artifact Signing

SmartScreen decides by reputation, which builds up per file hash and per certificate as people
download and run the app without incident. **EV certificates no longer skip that**: Microsoft
removed EV's instant reputation, and OV and EV certificates are treated the same
([SmartScreen reputation for Windows app developers](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/smartscreen-reputation)).
A new certificate of any kind starts with the warning until reputation builds; signing still
matters because reputation then accumulates on the publisher rather than on each new file.

| Option | Cost (approx.) | Fits D1V? |
| --- | --- | --- |
| **Artifact Signing** (Azure) | Basic US$9.99/month (5,000 signatures), Premium US$99.99/month; needs a paid Azure subscription | Recommended if eligible: no hardware, signs from CI, certificates are short-lived (3 days) and timestamped. Public trust is available to **organizations** in the US, Canada, the EU, the UK, Australia, New Zealand, Japan, South Korea, Singapore, Switzerland, Norway and Israel, and to **individuals** in the US and Canada only, after identity validation ([quickstart](https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart), [FAQ](https://learn.microsoft.com/en-us/azure/artifact-signing/faq)). The GitHub Action `azure/artifact-signing-action` runs on x64 Windows runners only, so sign the Arm64 build from the x64 job |
| **OV certificate** from a CA (DigiCert, Sectigo, SSL.com, ...) | roughly US$200-500/year plus a hardware token or the CA's cloud HSM | Works anywhere; the key is in hardware, so CI signing needs the CA's cloud signing service (`D1V_SIGN_COMMAND`) or a self-hosted runner with the token |
| **EV certificate** | more, same hardware constraint | No SmartScreen advantage any more; only if a customer requires EV |

The owner provides one of these. Nothing else in the pipeline changes.

## Installer: why Inno Setup, not MSIX

Requirements: works without the Store, no administrator rights, Start menu entry, uninstaller,
`d1v://` registered and removed, optional Explorer verb, in-place upgrade keeping user data,
closing the running app and daemon safely, refusing downgrades, fewest warnings.

| | Inno Setup (chosen) | MSIX + .appinstaller | WiX (MSI) |
| --- | --- | --- | --- |
| Install without admin | Yes (`PrivilegesRequired=lowest`, per user) | Yes | Per-user MSI is possible but awkward |
| Outside the Store | Any download; unsigned still installs (with SmartScreen) | **Must** be signed by a certificate the machine trusts; unsigned or self-signed will not install. The `ms-appinstaller:` web protocol has been off by default since December 2023, so the .appinstaller "click to install" flow needs a download and a double-click anyway | Any download |
| Updates | In-app check of a JSON feed, runs the new installer | App Installer checks the hosted .appinstaller | Your own |
| Closing the app and daemon | `[Code]`: asks D1V to quit (event), `d1vd --stop`, then Restart Manager | Windows closes the app; the daemon is not part of the package model | Custom actions |
| Toasts, protocol, Explorer verb | Registered by the app and the installer in HKCU | From the manifest (share target too) | Like Inno |
| Licence | Free, including commercial use | Free | WiX v7 asks commercial users above US$10k revenue to pay the Open Source Maintenance Fee |

Inno Setup gives the fewest warnings for a download from the website, works unsigned for
testing, and needs nothing from the owner. MSIX stays available for development and a possible
future Store listing: `scripts\package-msix.ps1` builds one (signed with the local development
certificate; a public MSIX needs the real certificate, and the Store signs its own). A
`d1v-app.exe` execution alias and the share target exist only in the MSIX.

What the installer does (`installer\D1V.iss`):

- installs to `%LOCALAPPDATA%\Programs\D1V Desktop` (not `...\d1v`, where the d1v CLI installs and
  where `DaemonLocator` looks for it), for the current user;
- Start menu shortcut with the app's AppUserModelID (toasts are attributed correctly), optional
  desktop shortcut;
- `d1v://` and `d1vai://` (sign-in callback) as `"...\D1V.exe" --uri "%1"`, the exact form the app
  writes itself at each start; optional "Open in D1V" in Explorer, written by the app
  (`D1V.exe --integrations explorer-on`) as `"...\D1V.exe" --open-folder "%V\."`, so the setting and
  the menu agree;
- before replacing files: asks a running D1V to quit (event `Local\D1V.App.Quit`; the app finishes
  like a normal exit and the installer waits for the mutex `Local\D1V.App.Running`), asking the
  user first when it runs interactively, then `d1vd --stop`, then Restart Manager for anything left;
- removes the previous version's program files first, so nothing stale survives an upgrade; never
  touches `%LOCALAPPDATA%\D1V`, `%LOCALAPPDATA%\ai.d1v` or `%USERPROFILE%\.d1v`;
- refuses to install an older version over a newer one (`/ALLOWDOWNGRADE` overrides);
- wizard in English or Simplified Chinese, following the Windows display language. Inno Setup 7
  ships `ChineseSimplified.isl`; for Inno Setup 6, where it is an unofficial translation, an
  unchanged copy from the Inno Setup repository (tag `is-6_7_4`) is kept in `installer\Languages`
  with the Inno Setup licence;
- on uninstall: quits the app, stops the daemon, `D1V.exe --integrations remove` (protocol handlers,
  Explorer verb, start-at-sign-in value and toast registration, only where they point at this
  install), and removes the files. User data stays; the uninstall does not ask about it.
  The toast registration is what the Windows App SDK wrote under HKCU: `--integrations remove`
  sets D1V's AppUserModelID first and calls `AppNotificationManager.UnregisterAll`, then deletes
  `Software\Classes\AppUserModelId\ai.d1v.D1V.Windows` (kept if its icon or activator belong to
  another copy of D1V), the key under the id Windows derives from the exe's path (for example
  `C:.Users.ada.AppData.Local.Programs.D1V Desktop.D1V.exe`) and the activator
  `Software\Classes\CLSID\{...}` they name, only when its `LocalServer32` starts this exe. The
  uninstaller repeats the registry part itself afterwards, in case the app could not run.
  Windows' own per-app notification switch (Settings > System > Notifications) is the user's
  choice and is left alone.

Silent use: `D1V-Setup-x64.exe /VERYSILENT /SUPPRESSMSGBOXES /NORESTART [/DIR=...] [/TASKS=explorerverb]`.
The in-app updater runs `/SILENT /SUPPRESSMSGBOXES /NORESTART /D1VUPDATE=1`, which starts D1V again
afterwards.

## Updates

`D1V.Platform/Update` (`InstallerUpdateService`), used by installer builds. MSIX builds keep using
App Installer.

- Signed builds use https://api.d1v.ai/api/desktop/updates/windows by default. Override with
  `release.ps1 -UpdateFeed https://...` or per machine with `D1V_UPDATE_FEED` (`off` disables).
  Unsigned builds have no default feed. Only HTTPS URLs are accepted.
- **Feed format** (`update-manifest.json`, written by `release.ps1`):
  ```json
  { "schema": 1, "product": "d1v-windows", "version": "2.0.1", "released": "...", "notesUrl": "...",
    "minimumVersion": null,
    "installers": [ { "arch": "x64", "url": "https://...", "sha256": "...", "size": 123 } ] }
  ```
- **Checks:** 30 seconds after startup, then every four hours, and on "Check for updates".
  "Check for updates automatically" in Settings > About turns background checking off (stored in
  `%LOCALAPPDATA%\D1V\update.json`). A version can be skipped.
- **Verification before anything runs:** size and SHA-256 from the feed; the Authenticode signature
  must not be invalid; when the running app is signed, the installer must be validly signed **by
  the same subject**. Verification is repeated right before launch, so a file swapped after the
  download is refused.
- **"Update available" -> "Install and restart":** downloads to `%LOCALAPPDATA%\D1V\updates`, then,
  if a turn is running or background tasks are active, **asks first** ("Install anyway" / "Later").
  It never interrupts a turn on its own. The sidebar offers a verified download for restart and can wait until work finishes.
- Tests (`tests\D1V.Platform.Tests\UpdateTests.cs`) use a local fake feed and fake verifier and
  launcher; no real URL is contacted (all URLs are `*.invalid`).

## Diagnostics

All local; nothing is uploaded, and nothing in the app sends logs or reports anywhere.

- **Logs:** `%LOCALAPPDATA%\D1V\logs\app.log`, rolled at 1 MB, 4 files kept (at most 5 MB). Every
  line goes through the redactor. The daemon's own log is `%LOCALAPPDATA%\ai.d1v\local\logs\d1vd.log`;
  the app rolls it to `d1vd.1.log` at start when it is over 5 MB.
- **Crashes:** unhandled .NET exceptions (AppDomain, unobserved tasks, XAML) write
  `%LOCALAPPDATA%\D1V\crashes\crash-<time>.txt` (redacted: version, OS, exception chain, recent log
  lines) and, for fatal ones, a minidump (`.dmp`, thread and module data, no full heap). At most
  10 reports are kept, at most 3 written per run. Minidumps contain process memory by nature; they
  stay on the machine unless the user sends one.
- **Redaction** (`D1V.Platform/Diagnostics/Redactor.cs`): API keys and tokens of known shapes
  (Anthropic, OpenAI, GitHub, GitLab, Slack, AWS, Google, Hugging Face, d1v, Stripe), JWTs, bearer and
  basic credentials, `password=`/`secret=`/`token=`-style pairs, credentials in URLs, signed-URL
  parameters, PEM blocks, e-mail addresses, long opaque strings, and the user's profile path and
  name. The app log never contains prompts or file contents in the first place; the redactor is the
  second line. `DiagnosticsTests.cs` checks that none of eleven secret shapes survive.
- **Settings > About:** "Open logs folder", the daemon's log folder, and "Copy diagnostics" (version,
  build, signature, OS, daemon state and version, update state, the last log lines of both, all
  redacted) for pasting into a support request.

## Build choices

Measured on the Arm64 VM (Windows 11 26200, 4 vCPU), same commit, self-contained:

| Variant | Size | Files | `--version` cold / warm | `--self-check` connect |
| --- | --- | --- | --- | --- |
| Whole Windows App SDK + ReadyToRun (before) | 330.8 MB | 525 | 195 / 45 ms | ~1.0-1.4 s |
| **Used components + ReadyToRun (release default)** | **267.4 MB** | **463** | 203 / 44 ms | ~1.0 s |
| Used components, IL only | 207.1 MB | 463 | 318 / 50 ms | ~1.0-1.2 s |

- **Windows App SDK components:** the `Microsoft.WindowsAppSDK` metapackage also brings the AI/ML
  (`onnxruntime.dll`, `DirectML.dll`), Search and Widgets runtimes, about 63 MB D1V never loads.
  With `-p:D1VSlimWindowsAppSdk=true` (release default; `release.ps1 -FullWindowsAppSdk` turns it
  off) D1V.App, D1V.Workbench and D1V.Controls reference only WinUI, Foundation,
  InteractiveExperiences, DWrite, Base and Runtime (`Directory.Build.targets`). Development builds
  are unchanged.
- **ReadyToRun:** on. It costs about 60 MB; on the desktop session the first frame came about 4%
  sooner with it (3218 ms against 3342 ms, median of 5) and the headless `--version` cold start is
  about 35% faster. Turn it off with `-NoReadyToRun`.
- **Trimming / Native AOT:** not used. WinUI supports trimming since Windows App SDK 1.6, but needs
  CsWinRT-friendly code and roots for reflection
  ([release notes](https://learn.microsoft.com/en-us/windows/apps/windows-app-sdk/release-notes/windows-app-sdk-1-6));
  D1V uses reflection-based `System.Text.Json` settings and DI, so trimming risks runtime failures
  in rarely used paths for a saving that the installer's LZMA compression already shrinks.
- **Single file:** not used. A WinUI single-file app extracts its native parts to a temporary folder
  on first launch ([docs](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/unpackage-winui-app#single-file-exe)),
  which is slower and confuses antivirus; the installer gives one file to download anyway.

## Size, startup and memory budget

Numbers for 2.0.0 (unsigned, ReadyToRun, used Windows App SDK components) from an Arm64 Windows 11
VM (4 vCPU); x64 ran there under emulation, so its timings are pessimistic:

| | x64 | arm64 |
| --- | --- | --- |
| Installer (`D1V-Setup-<arch>.exe`, LZMA2) | 58.6 MB | 54.5 MB |
| Installed (`%LOCALAPPDATA%\Programs\D1V Desktop`) | 245.7 MB, 465 files | 271.8 MB, 465 files |
| of which `d1vd.exe` | 13.8 MB | 12.5 MB |
| Symbols zip | 13.6 MB | 13.1 MB |
| Silent install / upgrade | 13 s / 12 s | 9 s / 9 s |
| Installed `--version`, first run after install | 1.0 s | 1.0 s |
| Installed `--self-check`: daemon up / connected / whole command | 1.7 / 1.8 / 3.0 s | 0.9 / 1.0 / 2.0 s |
| Unit tests (all projects) | 804 passed (x64 test hosts, emulated) | 804 passed |

Budget (to hold releases to):

- installer at most 110 MB, installed at most 300 MB per architecture;
- `--self-check` connected within 3 s on a cold machine;
- first window visible within 2 s warm and 4 s cold on a mid-range x64 laptop;
- idle memory after the first window at most 250 MB private working set for D1V.exe, at most
  100 MB for `d1vd.exe` with no session running.

First window, measured on the Arm64 VM's desktop session (`scripts\measure-startup.ps1 -Runs 5`,
`D1V.exe --demo --isolated --screenshot`, time until the first frame is captured, median of 5):

| Variant | First frame | Peak working set |
| --- | --- | --- |
| Whole Windows App SDK + ReadyToRun | 3223 ms | about 345 MB |
| **Used components + ReadyToRun (release default)** | **3218 ms** | **about 357 MB** |
| Used components, IL only | 3342 ms | about 356 MB |

The VM is slower than the budget's reference laptop and the demo opens a populated workbench, so
these are upper bounds; the peak working set is not the idle private set the budget names. Still to
measure on real hardware: first window warm and cold on a mid-range x64 laptop, and idle private
memory after the first window.

## Licences

The repository is MIT. `scripts\third-party-notices.ps1` (run by `release.ps1`) collects every NuGet
package in the app's restore graph and every Rust crate `d1vd` links for that target, with their
licence texts, into `THIRD-PARTY-NOTICES.txt` next to `D1V.exe` (Settings > About > Third-party
notices opens it), plus a JSON report with a review list.

Result for 2.0.0 (x64; Arm64 differs only by a few target-specific crates): 13 NuGet packages that
ship (build-only tools such as `Microsoft.Windows.SDK.BuildTools` are left out) and 178 Rust crates
(181 on Arm64). **No GPL, LGPL, AGPL, MPL or other copyleft licence anywhere.** The crates are MIT,
Apache-2.0, BSD-2/3-Clause, ISC, Zlib, `Unlicense OR MIT` (ripgrep's crates, used under MIT),
`Apache-2.0 OR BSL-1.0` (`ryu`) and Unicode-3.0 (the ICU4X crates). All of these allow
redistribution in an MIT-licensed product as long as the notices ship, which they do.

To review once before the first public release (none is a conflict with MIT, but they are not
open-source licences):

- **Windows App SDK** (`Microsoft.WindowsAppSDK.*`) and **WebView2**: Microsoft licence terms that
  permit redistributing the runtime with an application. Shipping them in a self-contained app is
  the documented use.
- **Win2D** (`Microsoft.Graphics.Win2D`): the package names only a Microsoft EULA URL
  (`http://www.microsoft.com/web/webpi/eula/eula_win2d_10012014.htm`), so the script marks it
  `unknown`. Confirm the redistribution terms at that URL (Win2D's source is MIT on GitHub).

`-FailOnCopyleft` makes the script fail the build if a strong copyleft licence appears.

## CI

`.github/workflows/windows-native.yml` (`d1vai_app`):

- pull requests and pushes touching `winui/**`: x64 (`windows-latest`) and Arm64 (`windows-11-arm`,
  free for public repositories) in parallel. Restore, build `d1vd` from `d1v-cli` at the pinned
  `D1V_CLI_REF`, all unit tests (TRX results uploaded), then build the app with that `d1vd` and run
  the headless `--self-check`. No secrets used.
- manual runs (`workflow_dispatch`, input `version`): also the unsigned release folder, uploaded as
  a workflow artifact for 14 days. The UI Automation end-to-end run is opt-in there
  (`ui_e2e`), because it needs an interactive desktop.
- Nothing signs, publishes, tags or creates a release. Signing is a later, separate job in a
  protected environment (notes at the end of the workflow).
