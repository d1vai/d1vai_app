<div align="center">

# D1V

**Claude Code、Codex、Copilot 等编程 Agent，都在一个小巧的 Mac 和 Windows 原生应用里。**

[**Mac（Apple 芯片）**](https://github.com/d1vai/d1v-app/releases/download/v2.0.9/D1V-AppleSilicon.dmg) ·
[**Mac（Intel）**](https://github.com/d1vai/d1v-app/releases/download/v2.0.9/D1V-Intel.dmg) ·
[**Windows 预览版**](https://github.com/d1vai/d1v-app/releases/tag/windows-v2.0.1) ·
[**iPhone 和 iPad**](https://apps.apple.com/us/app/d1v-ai-coding-workspace/id6760222863) ·
[**Android**](https://github.com/d1vai/d1v-app/releases/download/v2.0.9/D1V.apk)

[English](README.md) | [简体中文](README.zh-CN.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme-assets/hero-zh-dark.png">
  <img src="docs/readme-assets/hero-zh-light.png" alt="D1V：安装后 30 MB，每个问题自身开销 20 毫秒（不含模型时间），一个应用用上九种编程 Agent" width="100%">
</picture>

</div>

在 Mac 和 Windows 上，D1V 直接在你的电脑里运行编程 Agent 会话。选好文件夹和模型，Agent 就在那里读
代码、改文件、跑命令，并按你设定的权限级别请求审批。

## 一个应用，用上你所有的编程 Agent

D1V 会找到电脑上已经安装的 Agent，直接用你原有的登录。每个 Agent 都用自己的工具跑完整个回合，而窗口、
审批、改动面板和终端都是同一套。

| Agent | 在 D1V 里运行 | 能看到的用量 |
|---|:---:|---|
| Claude Code | ✓ | 5 小时和 7 天额度 |
| Codex · ChatGPT | ✓ | 5 小时和 7 天额度 |
| GitHub Copilot | ✓ | 高级请求 |
| Google Antigravity | ✓ | 按模型分组的额度 |
| CodeBuddy · WorkBuddy | ✓ | 剩余积分 |
| OpenCode | ✓ | OpenCode Go 套餐额度，或最近 7 天的 token 用量 |
| DeepSeek Harness | ✓ | 仅登录状态 |
| MiniMax Code | ✓ | 仅登录状态 |
| ZCode | ✓ | 仅登录状态 |

D1V 不附带这些 Agent 的套餐，需要你自己有对应的账号。Windows 预览版目前还没有最后三个
Agent。

### 每个套餐用了多少，一眼看清

点开侧边栏的用量圆环，所有 Agent 的额度都在一张卡片上。开始之前就知道哪个套餐还有余量。

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme-assets/usage-zh-dark.png">
  <img src="docs/readme-assets/usage-zh-light.png" alt="用量卡片：Claude Code 和 Codex 的 5 小时、7 天额度圆环，下面是 Copilot、Antigravity 和 CodeBuddy" width="372">
</picture>
</p>

### 对话中途也能切换模型

各个 Agent 的模型、你自己的 API key 和本地服务，都在同一个可搜索的列表里。随时可以换，换到另一个 Agent
也行，下一回合会接着同一段对话继续。

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme-assets/models-zh-dark.png">
  <img src="docs/readme-assets/models-zh-light.png" alt="模型列表：左侧是各个 Agent 和服务商，右侧是它们的模型，当前选中 Opus 5.6" width="488">
</picture>
</p>

<sub>图为 Mac 版的真实界面，数据是示例。</sub>

没装任何 Agent 也能用：用自己的 key 连接兼容 OpenAI 或 Anthropic 接口的服务，或者连 Ollama、LM Studio
这样的本地服务。用本地模型不需要 D1V 账号。

## 用起来不碍事

- **关掉窗口，会话照常运行。** 会话跑在 `d1vd` 里。这是一个来自
  [d1v-cli](https://github.com/d1vai/d1v-cli) 的 Rust 守护进程，随应用一起安装，应用关闭后仍会继续
  工作。
- **原生代码。** Mac、iPhone 和 iPad 用 SwiftUI，Windows 用 WinUI 3。
- **一个窗口看全。** 改动、文件、终端和后台任务就在对话旁边。

在 iPhone 和 iPad 上，D1V 用来处理 [d1v.ai](https://www.d1v.ai) 上的云端项目，需要登录账号，不运行本地
会话。

## 性能

在同一台机器上测得（Apple M4、24 GB、macOS 27.2，2026-12-22）。

| 应用 | 安装后体积 | 内存 | 进程数 |
|---|---:|---:|---:|
| **D1V** | **30 MB**（2.0.8） | 109 MB（2.0.2） | 2 |
| OpenCode | 373 MB | 87 MB | 2 |
| Claude | 736 MB | 1.9 GB | 20 |
| WorkBuddy | 1.0 GB | 1.7 GB | 12 |
| ChatGPT | 1.6 GB | 1.2 GB | 18 |

**内存这一列不是同条件对比。** D1V 是刚启动、只开一个窗口时测的；其他应用当时已经在运行，带着各自的
历史记录，数字只是现场快照。

D1V 冷启动到出现第一个窗口用了 1.8 秒（只测了一次）。守护进程空闲时占 4 MB 内存，不用 CPU。

下图比较 D1V 内置的 Agent 和其他编程 Agent。所有 Agent 都连同一个脚本化的本地模型，所以反映的是各自的
开销，不代表回答质量。

接真实模型时差距会小很多。按估算（未实测），模型回复需要 3 秒时，d1vd 约 3.0 秒得到回答，Claude Code 约 3.25 秒，Codex 约 3.7 秒。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme-assets/bench/agents-dark.svg">
  <img alt="d1vd、Claude Code、Codex、pi、OpenCode、CodeBuddy 的每个问题自身开销（不含模型时间）、峰值内存、每次请求固定体积和长会话恢复对比" src="docs/readme-assets/bench/agents-light.svg" width="100%">
</picture>

方法和原始数据见
[d1v-cli bench/RESULTS.md](https://github.com/d1vai/d1v-cli/blob/main/bench/RESULTS.md)。

## 平台

| 平台 | 客户端 | 本地 Agent 会话 | 状态 |
|---|---|---|---|
| macOS 14 及以上 | SwiftUI，`apple/` | 支持 | 已发布：[v2.0.9](https://github.com/d1vai/d1v-app/releases/tag/v2.0.9)，Apple 芯片和 Intel |
| Windows 10 2004 及以上 | WinUI 3，`winui/` | 支持 | [未签名预览版 2.0.1](https://github.com/d1vai/d1v-app/releases/tag/windows-v2.0.1)，x64 和 ARM64 |
| iOS 和 iPadOS 17 及以上 | SwiftUI，`apple/` | 不支持，使用云端项目 | [App Store](https://apps.apple.com/us/app/d1v-ai-coding-workspace/id6760222863) |
| Android | Flutter，`flutter/` | 不支持，使用云端项目 | v2.0.9 发布页里的 [APK](https://github.com/d1vai/d1v-app/releases/download/v2.0.9/D1V.apk) |
| Linux | 无 | 在终端里用 [d1v-cli](https://github.com/d1vai/d1v-cli) | 没有桌面应用 |

Windows 预览版没有签名，系统可能弹出 SmartScreen 警告。它不会自动更新，云端页面和登录目前还是占位。

## 从源码构建

### Mac

需要 Xcode、[XcodeGen](https://github.com/yonaskolb/XcodeGen) 和 Rust 1.95 或更高版本。把
[d1v-cli](https://github.com/d1vai/d1v-cli) 克隆到本仓库旁边，先构建守护进程，再构建应用：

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

两个 `D1V_` 构建设置用来开启本地会话，App Store 的沙盒版没有这项功能。签名相关的设置让你不加入项目的
Apple 开发团队也能构建。

### iPhone 和 iPad

在 `apple/` 目录下，执行过 `xcodegen generate` 之后：

```bash
xcodebuild -project D1V.xcodeproj -scheme D1V -destination 'generic/platform=iOS Simulator' build
```

### Windows

需要 .NET 9 SDK 和使用 MSVC 工具链的 Rust。在 `winui\` 目录下执行，`d1v-cli` 同样放在本仓库旁边：

```powershell
cargo build --release -p d1v-daemon --bin d1vd --manifest-path ..\..\d1v-cli\Cargo.toml
scripts\build.ps1 -Configuration Release -Daemon ..\..\d1v-cli\target\release\d1vd.exe
```

ARM64 还需要额外配置。相关说明以及测试、打包方法见 [winui/README.md](winui/README.md)。

## 原生 Android 客户端

[Kotlin/Compose 原生工程](native/android/README.md) 可独立构建，无需 Flutter；提供云端项目和已配对电脑的编程会话。上方 APK 链接仍指向已发布的 Flutter 版，两者不会因本次迁移自动切换。

## Flutter 客户端

较早的 Flutter 客户端在 [`flutter/`](flutter/README.md)。它暂时保留在那里，直到原生客户端覆盖它支持的
平台。

## 更多

- [d1v-cli](https://github.com/d1vai/d1v-cli)：守护进程和 `d1v` 命令行
- [Windows 应用说明](winui/README.md)
- [贡献者和 Agent 的工作规则](AGENTS.md)
- [d1v.ai 文档](https://www.d1v.ai/docs/overview)
- [全部发布版](https://github.com/d1vai/d1v-app/releases)
- [Issues](https://github.com/d1vai/d1v-app/issues)

## 许可证

[MIT](LICENSE)
