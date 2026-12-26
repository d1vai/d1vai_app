# D1V for Windows

The native Windows version of the D1V app: a WinUI 3 workbench for the local agent. It talks to the
same local daemon (`d1vd`, built from `../../d1v-cli`) as the macOS app in `../apple`, over a named
pipe instead of a Unix socket.

This file is the single entry point: layout, prerequisites, build, run, demo, tests, end-to-end
run, packaging, where the daemon comes from, how it differs from the Mac app, and what is missing.

## Layout

| Folder | What it is | Target |
| --- | --- | --- |
| `src/D1V.Core` | Platform-neutral core: wire types, client, transcript, store, composer, workbench models, demo daemon, strings | `net9.0` (trim/AOT safe) |
| `src/D1V.Platform` | Windows services: daemon supervisor and locator, settings, notifications, tray, jump list, hotkey, startup, Explorer verb, Windows Hello, ConPTY terminal, file pickers and drops | Windows |
| `src/D1V.Controls` | Shared WinUI 3 controls and helpers: Markdown, code and diff views, cards, action bars, tab strips, file preview, theme palette, `UI` helpers | Windows |
| `src/D1V.Controls.Gallery` | A gallery app for the controls (`--perf` runs the rendering benchmarks) | Windows |
| `src/D1V.Workbench` | The workbench views: conversation (transcript and composer), session sidebar, New Session, inspector (side panel with Changes, Files, Terminal, Background Tasks, Side Chat), Background Tasks page, Model Providers settings, entry screen and cloud placeholders | Windows |
| `src/D1V.App` | The app (`D1V.exe`): windows, title bar, activation, single instance, Settings window, tray and toasts; hosts the workbench views | Windows |
| `tests/D1V.Core.Tests` | xUnit tests of `D1V.Core`; run on any OS | `net9.0` |
| `tests/D1V.Controls.Tests`, `tests/D1V.Workbench.Tests` | Tests of the controls' and workbench's models (compiled for `net9.0`) | `net9.0` |
| `tests/D1V.Platform.Tests` | Tests of the Windows services | Windows |
| `tests/D1V.E2E` | End-to-end driver: fake model server plus UI Automation over the real app and daemon | Windows |
| `scripts/` | `build.ps1`, `release.ps1` (with `build-daemon.ps1`, `sign.ps1`, `third-party-notices.ps1`, `verify-install.ps1`, `measure-startup.ps1`), `package-msix.ps1`, `new-dev-cert.ps1`, `screenshots.ps1`, `e2e/run-e2e.ps1` | PowerShell |
| `installer/` | `D1V.iss`: the per-user Inno Setup installer | Inno Setup |

`Directory.Build.props` holds the shared settings: target frameworks, the one Windows App SDK
version (2.7.2), Win2D and the test package versions. Every project is in `D1V.sln`.

### How the app is put together

`D1V.App` builds its services in `Services/AppServices.cs`. `AppServices.Workbench.cs` registers
the workbench: a `LocalAgentStore` over the real daemon (started by the platform's
`DaemonSupervisor`), or with `--demo` over D1V.Core's `DemoLocalDaemon`. `Hosting/WorkbenchHost.cs`
hands the window the workbench views (`IWorkbenchHost`): the conversation, the side panel
(`InspectorView`, with the shell's ConPTY terminal as its Terminal pane), the session list, New
Session, Background Tasks, cloud placeholders, the Model Providers settings page and the entry
screen. `Shell/ShellWindow` arranges them and gives the views a way back (`IShellContext`: show a
session, open a pane, open Settings at a page, open a session in its own window).

### D1V.Core

`D1V.Core` is a port of the macOS app's local-workbench logic (`apple/D1V/Core/LocalAgent` and
`apple/D1V/Features/Workbench`). Every type names its Swift original in its comments, and the
Swift tests were ported one to one. Folders:

- `Json/`: `JsonValue`, `ValueList<T>` and the hand-written readers and writers (`IWire<T>`). No
  reflection, so the library stays trim and AOT safe. Unknown enum values and event types decode to
  `Unknown` instead of failing.
- `Protocol/`: the wire types of `d1v-cli/d1v-proto` (JSON-RPC 2.0 over NDJSON, protocol 1).
- `Transport/`: line framing, the named-pipe transport, `ScriptedLocalTransport` for tests, and
  `DaemonEndpoint` (the pipe name rule of `d1v-core/src/paths.rs`).
- `Client/LocalClient`: the version handshake (`hello`), request timeouts, reconnecting with backoff,
  subscriptions replayed from a cursor, and notifications on a channel.
- `Transcript/`, `Store/`, `Composer/`, `Workbench/`, `Options/`: the transcript reducer, the
  observable store, the composer without UI, and the workbench models.
- `Demo/DemoLocalDaemon`: a scripted daemon with the macOS demo scenario, for demo mode and tests.
- `Localization/L` and `Resources/Strings.*.json`: Core's strings in English and Simplified Chinese.

`LocalAgentStore` lives on the UI thread (an `IUiDispatcher`). Daemon notifications are queued from
any thread and applied together at most every 16 ms, so a view sees one change per batch.

### Strings

- Core: `L.T("English text {0}")`, Chinese in `Resources/Strings.zh-Hans.json` (`LocalizationTests`
  checks placeholders).
- Views: `Strings/<lang>/*.resw` in each project (`en-US` and `zh-Hans`). The app reads its own
  with MRT Core (`Loc`), the workbench's sidebar, panes, settings and entry strings are embedded
  (`ViewStrings`), the conversation's are `Conversation.resw`.
- `--lang` or Settings > General picks the language for all of them; otherwise Windows' display language.

## Prerequisites

- Windows 10 2004 (19041) or later, x64 or ARM64.
- .NET 9 SDK. Visual Studio is not needed: the Windows App SDK comes from NuGet and is bundled
  (self-contained), so the output folder runs on any machine.
- For the daemon: Rust (stable, MSVC target for the same architecture) and the `d1v-cli` checkout.
  On ARM64 the `ring` crate needs clang: set `CC_aarch64_pc_windows_msvc` to the `clang-cl.exe` of the
  VS Build Tools' LLVM component.
- `D1V.Core` and its tests also build on macOS and Linux.

## Build

```powershell
# The daemon (in ../../d1v-cli), once per change there:
cargo build --release -p d1v-daemon --bin d1vd            # add --target aarch64-pc-windows-msvc on ARM64

# The app, with d1vd.exe copied next to D1V.exe:
scripts\build.ps1 -Configuration Release -Daemon ..\..\d1v-cli\target\release\d1vd.exe
# or: $env:D1V_DAEMON_PATH = '...\d1vd.exe'; scripts\build.ps1 -Configuration Release

# Everything, as CI would:
dotnet build D1V.sln -c Release -p:Platform=ARM64          # or x64
```

Output: `artifacts\bin\D1V.App\<config>_win-<arch>\D1V.exe` (with `d1vd.exe` when one was given).
`D1V.App.csproj` bundles the daemon from the `D1VDaemonPath` property or the `D1V_DAEMON_PATH`
environment variable and warns if that path does not exist. Without a daemon the app still builds.

## Run

```powershell
artifacts\bin\D1V.App\release_win-arm64\D1V.exe
```

The first start shows the entry screen: sign in (cloud, not in this build) or **Use Local Workbench
Without an Account**, which starts `d1vd` and connects. The account row at the bottom of the sidebar
shows the daemon state ("Local daemon connected", "d1vd not found", …).

Useful arguments: `--session <id>`, `--new-session [--folder <path>]`, `--background-tasks`,
`--settings [general|appearance|notifications|providers|integrations|about]`, `--pane
changes|files|terminal|tasks|sidechat`, `--theme light|dark`, `--lang en-US|zh-Hans`,
`--isolated` (a separate instance that does not take over the running app's activations and leaves
Windows integration alone: no `d1v://` registration, jump list, tray, startup or Explorer verb).
One D1V runs per data root: a normal launch is handed to the running app; an isolated launch is
handed to the isolated instance with the same profile (`D1V_APP_DATA` plus `--data-root` or
`D1V_LOCAL_HOME`) and never to the normal app (`InstancePolicy`). Screenshot runs are always a
process of their own.

`--screenshot`, `--keep-open`, `--data-root` and the daemon override are accepted only with
`D1V_TEST_MODE=1` in the environment (scripts and the end-to-end run set it; a link cannot).

Environment: `D1V_APP_DATA` moves the app's settings and logs (default `%LOCALAPPDATA%\D1V`);
`D1V_LOCAL_HOME` moves the daemon's home (default `%LOCALAPPDATA%\ai.d1v\local`; the pipe name is
derived from it); in test mode only, `D1V_DAEMON_BIN` points at a `d1vd.exe` on a local drive;
`D1V_DAEMON_ENDPOINT` overrides the pipe.

## Demo mode

```powershell
D1V.exe --demo                 # the real workbench views over D1V.Core's scripted demo daemon
D1V.exe --demo --entry         # starts on the entry screen
```

Demo mode needs no daemon and no network. Its sessions live in folders that do not exist
(`C:\Users\avery\code\…`), so the Files pane shows in-memory demo files and the Terminal pane opens
a shell in your profile folder. `--plan` puts the docs session (`ses_docs`) into planning with a
proposed plan waiting.

## Tests

```powershell
dotnet test D1V.sln -c Release -p:Platform=ARM64
```

| Project | Tests |
| --- | --- |
| D1V.Core.Tests | 373 |
| D1V.Platform.Tests | 259 |
| D1V.Controls.Tests | 83 |
| D1V.Workbench.Tests | 113 |

On a non-Windows machine the Windows-only Platform tests (ConPTY, WIC, registry) return early. The
tests that read the sources (string tables, resource parity, async handlers, hard-coded text) find
the tree through the folder the build embedded (`tests/Shared/SourceTree.cs`; `D1V_SOURCE_ROOT`
overrides it); where the sources are not on the machine they are reported as skipped, not passed.

`LocalPerformanceTests` and `WorkbenchPerformanceTests` print `PERF <name> <value> <unit>` lines
(50,000-event transcripts, 200 deltas/s of streaming, 2,000 task changes/s). Shorten a run with
`PERF_EVENTS=5000` and `PERF_STORE_RUNS=1`.

### Screenshots

```powershell
scripts\screenshots.ps1 -Exe <D1V.exe> -Out C:\shots [-Only dark-zh-Hans]
```

Starts `D1V.exe --demo --screenshot <png>` for every main view (New Session, a session with each
side panel pane, a running session, a proposed plan, Background Tasks, Model Providers, the entry screen) in light
and dark, English and Simplified Chinese. Run it in a signed-in desktop session.

### End-to-end run

```powershell
scripts\e2e\run-e2e.ps1 -Daemon <d1vd.exe> -Root C:\scratch\d1v-e2e
```

Builds the app with the daemon bundled and `tests\D1V.E2E`, starts a fake keyless OpenAI-compatible
model server on 127.0.0.1, and drives the real app through UI Automation and SendInput, as the
logged-in user, with `D1V_LOCAL_HOME` and `D1V_APP_DATA` under `-Root` and `--isolated`:

1. entry screen, then the local workbench: `d1vd` starts and the app shows "Local daemon connected";
2. Settings > Model Providers > Server on My Network: the fake server is added without a key and its model listed;
3. New Session in a scratch folder, picking that model: the first message streams an answer;
4. a `write` tool call shows an approval card; Allow Once runs it and the file appears on disk;
5. the Changes pane shows the file and its diff; the Files pane browses the folder;
6. a `shell` call with `run_in_background` shows on the Background Tasks page;
7. a slow answer: a message queued with Ctrl+Enter shows Send now, which delivers it;
8. Stop (Ctrl+.) interrupts a turn;
9. Rewind, Fork from here and Edit from the message context menu.

Each step saves a screenshot of the app window and the run writes `report.txt` next to them.
The exit code is 0 only if every step passed and no request to the model carried a key. The run
stops the scratch daemon at the end.

## Packaging

### Release (installer)

```powershell
scripts\release.ps1 -Version 2.0.0 -Arch both -BuildDaemon      # unsigned; add -Sign with a certificate
```

Per architecture: the self-contained app with `d1vd.exe`, `D1V-Setup-<arch>.exe` (Inno Setup,
per-user, no admin rights), symbols, checksums, `build-manifest.json`, an update-feed entry and a
winget draft, in `artifacts\release\<version>\`. `D1V.exe --version` and `D1V.exe --self-check`
(starts the daemon, connects, prints both versions, no window) check a build. The checklist,
signing, updates, diagnostics and CI are in [docs/RELEASE.md](docs/RELEASE.md).

### Unpackaged

`scripts\build.ps1` output is a self-contained folder: zip it, copy it, run `D1V.exe`. It registers
`d1v://` under `HKCU\Software\Classes\d1v` at each start. Updates come only through the installer.

### MSIX (development only)

```powershell
scripts\new-dev-cert.ps1                                   # once: CN=D1V Development, key in Cert:\CurrentUser\My
scripts\package-msix.ps1 -Platform ARM64 -Daemon <d1vd.exe>
```

The development certificate is self-signed and only for the developer's own machine: its key is
not exportable and stays in `Cert:\CurrentUser\My`; `%LOCALAPPDATA%\D1V-dev\certs\` holds only the
public `.cer` and the thumbprint. Trust it on that machine before `Add-AppxPackage` accepts the
package (elevated: `Import-Certificate -FilePath "$env:LOCALAPPDATA\D1V-dev\certs\d1v-dev.cer"
-CertStoreLocation Cert:\LocalMachine\TrustedPeople`). Never hand out packages signed with it.
Releases use the installer above (docs/RELEASE.md explains why not MSIX).

| | Unpackaged (`D1V.exe`) | MSIX |
| --- | --- | --- |
| Toasts, Approve/Reject from a toast | Yes (the Windows App SDK registers the AUMID and COM activator at first run) | Yes (manifest) |
| `d1v://` links | `HKCU\Software\Classes\d1v`, written at each start | Manifest protocol |
| Explorer "Open in D1V" (opt-in, Settings > Integrations) | `HKCU\Software\Classes\{Directory,Directory\Background,Drive}\shell\D1V.Open`, removed when turned off | Same keys, removed when turned off |
| Start at sign-in (opt-in) | `HKCU\...\Run` value `D1V` | `StartupTask` `D1VStartup` |
| Share target | No (needs package identity) | Yes |
| `d1v-app` command alias | No | Yes |
| Updates | Installed with `D1V-Setup-<arch>.exe`: in-app check of the update feed, off until a feed is configured (docs/RELEASE.md) | App Installer file (`AppInstallerUpdateService` asks Windows from Settings > About) |

## The daemon

`d1vd.exe` comes from the `d1v-cli` repository (`d1v-daemon` crate); this folder never contains a
copy. The app starts only the `d1vd.exe` next to `D1V.exe` (or in `daemon\`); never one on PATH,
in the CLI's install folders, or `d1v daemon run`. In test mode (`D1V_TEST_MODE=1`)
`%D1V_DAEMON_BIN%` may name a `d1vd.exe` on a local drive. It asks the binary for its pipe name (`d1vd --print-endpoint` with
`D1V_LOCAL_HOME` set) and falls back to D1V.Core's rule (`\\.\pipe\d1vd-<key>`). It starts the
daemon detached, waits for the pipe, and brings it back with backoff if it dies. If no daemon is
found, the account row says "d1vd not found" and the workbench explains where to put it; demo mode
still works.

The `hello` reply carries the protocol version, daemon version, pid and, from daemons that have it,
`methods`: every method the daemon answers. `LocalClient.Supports`, `LocalAgentStore.Supports` and
`ComposerCenter.Supports` answer from that list, so rewind, edit, fork, side chat and pending-message
actions a daemon lacks are hidden from the first frame. A daemon without the list is learnt lazily: a
call that answers `method_not_found` hides the feature from then on (the composer then says "The
local agent on this PC is too old for …"). Both reset when the client reconnects.

## Security notes

- Links: `d1v://` and `d1vai://` are registered per user as `"<path>\D1V.exe" --uri "%1"`. A link's
  command line is reduced to the link alone (no other switch is honoured), and a link never carries
  a prompt: it can open a session or a page, not send text to an agent.
- Approvals from toasts: only low-risk calls (file edits the daemon did not flag) get Approve/Reject
  buttons, each bound to that approval by a ticket signed with a per-run key (a toast from an earlier
  run cannot approve); everything else opens the app on the card.
- No standing shell grants on Windows: shell calls run without a sandbox, so their card says "Runs
  without a sandbox — approved each time" and offers no Always Allow (nor does any card without a
  grant pattern).
- The Files pane previews or reveals risky file types (`.bat`, `.cmd`, `.ps1`, `.lnk`, `.url`, `.exe`,
  `.msi`, `.js`, `.vbs`, `.reg`, …) instead of opening them; opening one asks first and shows the
  full path.
- Terminal paste drops control characters other than tab and newline, and asks before pasting
  several lines when the program has not turned on bracketed paste.
- Markdown is parsed in linear time; one block shows at most 20,000 characters, with a line saying
  how many more there are (Copy copies all of it).
- Settings that decide what runs are sealed (HMAC with a DPAPI-protected key): Bypass acceptance
  and the default preset are believed only with a valid seal (otherwise Ask), and the terminal shell
  must be a system shell or one approved in Settings. An agent editing the settings file changes
  nothing.

## Differences from the macOS app

- New Session's first message starts the session with Enter (Shift+Enter adds a line; Enter while
  an input method composes commits the text), as on the Mac; Ctrl+Enter also starts it.
- Ctrl replaces ⌘ in every shortcut (Ctrl+N, Ctrl+K, Ctrl+J, Ctrl+Shift+D/F, Ctrl+., Ctrl+Enter to
  queue, Ctrl+W closes a side panel tab, Ctrl+Tab cycles sessions).
- The Terminal pane is a ConPTY shell (PowerShell 7, Windows PowerShell or cmd) in the session's
  folder, one per session, kept running when its tab closes. The agent's own shell tool uses Git Bash
  when it is installed (daemon side).
- Bypass Permissions asks for Windows Hello (face, fingerprint or PIN) instead of Touch ID, with a
  dialog when Hello is not set up.
- File Explorer replaces Finder ("Show in File Explorer", the Explorer verb); toasts replace
  notifications, with Approve/Reject buttons; the tray icon replaces the menu bar item; the taskbar
  shows progress and a badge.
- Cloud pages (Projects, Community, Chat) are placeholders that say so; sign-in is not wired yet.

## Known gaps

- Cloud: sign-in, projects, community and cloud chat are placeholders.
- New Session does not show the platform's folder hints yet (long paths off, Dev Drive, network
  share: `IFolderAdvisor` exists in D1V.Platform).
- Voice input is not ported.
- The end-to-end run covers the flows above; IME, drag-and-drop, Windows Hello, toast buttons,
  the tray, Narrator and high contrast are checked by hand (see the latest integration report).
