<div align="center">

# D1V

**A small native coding-agent app for Mac, Windows and iPhone.**

The Mac app takes 26 MB on disk. The other desktop AI apps we measured take 373 MB to 1.6 GB.

[**Mac, Apple silicon**](https://github.com/d1vai/d1v-app/releases/download/v2.0.7/D1V-AppleSilicon.dmg) ·
[**Mac, Intel**](https://github.com/d1vai/d1v-app/releases/download/v2.0.7/D1V-Intel.dmg) ·
[**Windows preview**](https://github.com/d1vai/d1v-app/releases/tag/windows-v2.0.1) ·
[**iPhone and iPad**](https://apps.apple.com/us/app/d1v-ai-coding-workspace/id6760222863) ·
[**Android**](https://github.com/d1vai/d1v-app/releases/download/v2.0.7/D1V.apk)

[English](README.md) | [简体中文](README.zh-CN.md)

<img src="docs/readme-assets/mac-workbench.png" alt="D1V for Mac: sessions grouped by project on the left, an edit waiting for approval in the middle, and the Changes panel on the right" width="100%">

<sub>D1V for Mac with demo data.</sub>

</div>

On Mac and Windows, D1V runs coding-agent sessions on your computer. You pick a folder and a
model, and the agent reads, edits and runs commands there, asking for approval according to
the permission level you set.

- **Sessions outlive the window.** They run in `d1vd`, a Rust daemon from
  [d1v-cli](https://github.com/d1vai/d1v-cli) that ships inside the app and keeps working
  after you close it.
- **Any model.** Use your own key with a service that speaks the OpenAI or Anthropic API, or
  a local server such as Ollama or LM Studio. Local models need no D1V account.
- **Native code.** SwiftUI on Mac, iPhone and iPad; WinUI 3 on Windows.
- **The work in one window.** Changes, files, a terminal and background tasks sit beside the
  conversation.

On iPhone and iPad, D1V works with your cloud projects on [d1v.ai](https://www.d1v.ai) and
needs an account. It does not run local sessions.

## Performance

Measured on one machine (Apple M4, 24 GB, macOS 27.2, 2026-12-22).

| App | Installed size | Memory | Processes |
|---|---:|---:|---:|
| **D1V 2.0.2** | **26 MB** | 109 MB | 2 |
| OpenCode | 373 MB | 87 MB | 2 |
| Claude | 736 MB | 1.9 GB | 20 |
| WorkBuddy | 1.0 GB | 1.7 GB | 12 |
| ChatGPT | 1.6 GB | 1.2 GB | 18 |

**The memory column is not a like-for-like comparison.** D1V was measured right after launch
with one window. The other apps were already running with their own history, so their figures
are snapshots.

D1V showed its first window 1.8 s after a cold launch (one run). Its daemon uses 4 MB of
memory and no CPU while idle.

The next chart compares the agent inside D1V with other coding agents. Every agent talked to
the same scripted local model, so it shows each agent's own overhead, not answer quality.

With a real model the gap is much smaller. As an estimate (not measured), with a model that takes 3 s,
an answer arrives after about 3.0 s with d1vd, 3.25 s with Claude Code and 3.7 s with Codex.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme-assets/bench/agents-dark.svg">
  <img alt="Agent overhead per question (model time excluded), peak memory, fixed request size and long-session resume for d1vd, Claude Code, Codex, pi, OpenCode and CodeBuddy" src="docs/readme-assets/bench/agents-light.svg" width="100%">
</picture>

Method and raw numbers:
[d1v-cli bench/RESULTS.md](https://github.com/d1vai/d1v-cli/blob/main/bench/RESULTS.md).

## Platforms

| Platform | Client | Local agent sessions | Status |
|---|---|---|---|
| macOS 14 or later | SwiftUI, `apple/` | Yes | Released: [v2.0.7](https://github.com/d1vai/d1v-app/releases/tag/v2.0.7), Apple silicon and Intel |
| Windows 10 2004 or later | WinUI 3, `winui/` | Yes | [Unsigned preview 2.0.1](https://github.com/d1vai/d1v-app/releases/tag/windows-v2.0.1), x64 and ARM64 |
| iOS and iPadOS 17 or later | SwiftUI, `apple/` | No, cloud projects | [App Store](https://apps.apple.com/us/app/d1v-ai-coding-workspace/id6760222863) |
| Android | Flutter, `flutter/` | No, cloud projects | [APK](https://github.com/d1vai/d1v-app/releases/download/v2.0.7/D1V.apk) in the v2.0.7 release |
| Linux | None | In a terminal, with [d1v-cli](https://github.com/d1vai/d1v-cli) | No desktop app |

Windows may show a SmartScreen warning because the preview is not signed. It does not update
itself, and its cloud pages and sign-in are still placeholders.

## Build from source

### Mac

You need Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and Rust 1.95 or later.
Clone [d1v-cli](https://github.com/d1vai/d1v-cli) beside this repository, build the daemon,
then the app:

```bash
(cd ../d1v-cli && cargo build -p d1v-daemon --bin d1vd)

cd apple
xcodegen generate
xcodebuild -project D1V.xcodeproj -scheme D1V -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/dev \
  D1V_DISTRIBUTION_FLAGS=DIRECT_DISTRIBUTION \
  D1V_MACOS_ENTITLEMENTS=D1V/Resources/D1V-macOS-Direct.entitlements \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build

D1V_DAEMON_BIN="$PWD/../../d1v-cli/target/debug/d1vd" \
  build/dev/Build/Products/Debug/D1V.app/Contents/MacOS/D1V
```

The two `D1V_` build settings turn on local sessions, which the sandboxed App Store variant
does not have. The signing settings let you build without the project's Apple team.

### iPhone and iPad

From `apple/`, after `xcodegen generate`:

```bash
xcodebuild -project D1V.xcodeproj -scheme D1V -destination 'generic/platform=iOS Simulator' build
```

### Windows

You need the .NET 9 SDK and Rust with the MSVC toolchain. From `winui\`, with `d1v-cli`
beside this repository:

```powershell
cargo build --release -p d1v-daemon --bin d1vd --manifest-path ..\..\d1v-cli\Cargo.toml
scripts\build.ps1 -Configuration Release -Daemon ..\..\d1v-cli\target\release\d1vd.exe
```

ARM64 needs extra setup. See [winui/README.md](winui/README.md) for that, for tests and for
packaging.

## Flutter client

The older Flutter client is in [`flutter/`](flutter/README.md). It is kept there temporarily,
until the native clients cover its platforms.

## More

- [d1v-cli](https://github.com/d1vai/d1v-cli): the daemon and the `d1v` command line
- [Windows app guide](winui/README.md)
- [Working rules for contributors and agents](AGENTS.md)
- [d1v.ai documentation](https://www.d1v.ai/docs/overview)
- [All releases](https://github.com/d1vai/d1v-app/releases)
- [Issues](https://github.com/d1vai/d1v-app/issues)

## Licence

[MIT](LICENSE)
