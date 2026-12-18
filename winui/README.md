# D1V for Windows

The native Windows version of the D1V app: a WinUI 3 workbench for the local agent. It talks to the
same local daemon (`d1vd`, built from `../../d1v-cli`) as the macOS app in `../apple`, over a named
pipe instead of a Unix socket. `../windows/` is the old Flutter runner and is not part of this.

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
| `scripts/` | `build.ps1`, `package-msix.ps1`, `new-dev-cert.ps1`, `screenshots.ps1`, `e2e/run-e2e.ps1` | PowerShell |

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

Environment: `D1V_APP_DATA` moves the app's settings and logs (default `%LOCALAPPDATA%\D1V`);
`D1V_LOCAL_HOME` moves the daemon's home (default `%LOCALAPPDATA%\ai.d1v\local`; the pipe name is
derived from it); `D1V_DAEMON_BIN` points at a `d1vd.exe` to use; `D1V_DAEMON_ENDPOINT` overrides
the pipe.

## Demo mode

```powershell
D1V.exe --demo                 # the real workbench views over D1V.Core's scripted demo daemon
D1V.exe --demo --entry         # starts on the entry screen
```

Demo mode needs no daemon and no network. Its sessions live in folders that do not exist
(`C:\Users\avery\code\…`), so the Files pane shows in-memory demo files and the Terminal pane opens
a shell in your profile folder.

## Tests

```powershell
dotnet test D1V.sln -c Release -p:Platform=ARM64
```

| Project | Tests |
| --- | --- |
| D1V.Core.Tests | 290 |
| D1V.Platform.Tests | 147 |
| D1V.Controls.Tests | 72 |
| D1V.Workbench.Tests | 42 |

`LocalPerformanceTests` and `WorkbenchPerformanceTests` print `PERF <name> <value> <unit>` lines
(50,000-event transcripts, 200 deltas/s of streaming, 2,000 task changes/s). Shorten a run with
`PERF_EVENTS=5000` and `PERF_STORE_RUNS=1`.

### Screenshots

```powershell
scripts\screenshots.ps1 -Exe <D1V.exe> -Out C:\shots [-Only dark-zh-Hans]
```

Starts `D1V.exe --demo --screenshot <png>` for every main view (New Session, a session with each
side panel pane, a running session, Background Tasks, Model Providers, the entry screen) in light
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

### Unpackaged

`scripts\build.ps1` output is a self-contained folder: zip it, copy it, run `D1V.exe`. It registers
`d1v://` under `HKCU\Software\Classes\d1v` at each start and never updates itself.

### MSIX

```powershell
scripts\new-dev-cert.ps1                                   # once: CN=D1V Development in scripts\.certs\ (git-ignored)
scripts\package-msix.ps1 -Platform ARM64 -Daemon <d1vd.exe>
```

The dev certificate is self-signed: a machine has to trust it before `Add-AppxPackage` accepts the
package (elevated: `Import-Certificate -FilePath scripts\.certs\d1v-dev.cer -CertStoreLocation
Cert:\LocalMachine\TrustedPeople`). Never commit `.certs\`, a `.pfx` or the password file. A
release needs a real code-signing certificate.

| | Unpackaged (`D1V.exe`) | MSIX |
| --- | --- | --- |
| Toasts, Approve/Reject from a toast | Yes (the Windows App SDK registers the AUMID and COM activator at first run) | Yes (manifest) |
| `d1v://` links | `HKCU\Software\Classes\d1v`, written at each start | Manifest protocol |
| Explorer "Open in D1V" (opt-in, Settings > Integrations) | `HKCU\Software\Classes\{Directory,Directory\Background,Drive}\shell\D1V.Open`, removed when turned off | Same keys, removed when turned off |
| Start at sign-in (opt-in) | `HKCU\...\Run` value `D1V` | `StartupTask` `D1VStartup` |
| Share target | No (needs package identity) | Yes |
| `d1v` command alias | No | Yes |
| Updates | None | App Installer file or winget (`AppInstallerUpdateService` asks Windows from Settings > About) |

## The daemon

`d1vd.exe` comes from the `d1v-cli` repository (`d1v-daemon` crate); this folder never contains a
copy. The app looks for it next to `D1V.exe` (or in `daemon\`), then `%D1V_DAEMON_BIN%`, then the
CLI's install folders (`%USERPROFILE%\.d1v\bin`, `%LOCALAPPDATA%\Programs\d1v`, `%USERPROFILE%\.cargo\bin`),
then `d1v daemon run`. It asks the binary for its pipe name (`d1vd --print-endpoint` with
`D1V_LOCAL_HOME` set) and falls back to D1V.Core's rule (`\\.\pipe\d1vd-<key>`). It starts the
daemon detached, waits for the pipe, and brings it back with backoff if it dies. If no daemon is
found, the account row says "d1vd not found" and the workbench explains where to put it; demo mode
still works.

The `hello` reply carries the protocol version, daemon version and pid but no list of methods, so
the app finds out what an older daemon cannot do when a call answers `method_not_found` (the
composer then says "The local agent on this PC is too old for …").

## Differences from the macOS app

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
