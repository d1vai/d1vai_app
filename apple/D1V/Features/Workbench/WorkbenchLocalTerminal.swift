#if os(macOS)
import AppKit
import SwiftTerm
import SwiftUI

/// A login shell in a session's folder, shown in the side panel's Terminal tab.
///
/// One shell per session, kept alive while the user switches tabs or sessions, so a running
/// command or a half-typed line survives. Closing the window or quitting the app closes the
/// shell's terminal, which hangs it up.
@MainActor
@Observable
final class LocalTerminal: LocalProcessTerminalViewDelegate {
    let cwd: String
    let view: LocalProcessTerminalView
    private let command: String?
    /// Set when the shell has exited; the pane then offers to start a new one.
    private(set) var exitCode: Int32??
    /// Called when the command has ended, with whether it succeeded.
    @ObservationIgnored var onExit: ((Bool) -> Void)?

    var hasExited: Bool { exitCode != nil }

    init(cwd: String, command: String? = nil) {
        self.cwd = cwd
        self.command = command
        view = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 400))
        view.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        view.processDelegate = self
        view.optionAsMetaKey = true
        start()
    }

    /// Starts the user's login shell in the session's folder.
    func start() {
        exitCode = nil
        let shell = command == nil ? Self.loginShell : "/bin/zsh"
        view.startProcess(executable: shell,
                          args: command.map {
                              ["-lic", "export PATH=\"$PATH:$HOME/.local/bin:$HOME/.opencode/bin:$HOME/.gemini/bin:/opt/homebrew/bin:/usr/local/bin\"\n" + $0]
                          } ?? [],
                          environment: Self.environment(),
                          execName: "-" + (shell as NSString).lastPathComponent,
                          currentDirectory: FileManager.default.fileExists(atPath: cwd) ? cwd : NSHomeDirectory())
    }

    func restart() {
        view.getTerminal().resetToInitialState()
        start()
    }

    /// Ends the shell (the session went away).
    func close() {
        if !hasExited { view.terminate() }
    }

    func applyTheme(dark: Bool) {
        view.nativeBackgroundColor = dark ? NSColor(red: 0.09, green: 0.09, blue: 0.10, alpha: 1) : .white
        view.nativeForegroundColor = dark ? NSColor(red: 0.92, green: 0.92, blue: 0.94, alpha: 1) : NSColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
        view.caretColor = NSColor.controlAccentColor
    }

    // MARK: - LocalProcessTerminalViewDelegate

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        Task { @MainActor in
            self.exitCode = .some(exitCode)
            self.onExit?(exitCode == 0)
        }
    }

    /// What the terminal shows, scrollback included.
    var text: String { String(decoding: view.getTerminal().getBufferAsData(), as: UTF8.self) }

    // MARK: - Shell

    /// The user's shell from the account database, as Terminal.app picks it.
    static var loginShell: String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return "/bin/zsh"
    }

    /// The app's environment with what a terminal sets: the shell rebuilds PATH and the rest from
    /// its login files.
    static func environment() -> [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "D1V"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        // Not meant for the user's shell.
        for key in env.keys where key.hasPrefix("__XPC") || key.hasPrefix("XPC_") || key == "D1V_LOCAL_HOME" {
            env[key] = nil
        }
        return env.map { "\($0.key)=\($0.value)" }
    }
}

/// The open terminals, one per session.
@MainActor
enum LocalTerminalPool {
    private static var terminals: [LocalSessionID: LocalTerminal] = [:]

    static func terminal(for sessionId: LocalSessionID, cwd: String) -> LocalTerminal {
        if let existing = terminals[sessionId], existing.cwd == cwd { return existing }
        terminals[sessionId]?.close()
        let terminal = LocalTerminal(cwd: cwd)
        terminals[sessionId] = terminal
        return terminal
    }

    /// Closes the shells of sessions that no longer exist.
    static func keepOnly(_ sessionIds: Set<LocalSessionID>) {
        for (id, terminal) in terminals where !sessionIds.contains(id) {
            terminal.close()
            terminals[id] = nil
        }
    }
}

/// The Terminal tab: the session's shell, or a prompt to start another once it has exited.
struct LocalTerminalPane: View {
    let sessionId: LocalSessionID
    let cwd: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let terminal = LocalTerminalPool.terminal(for: sessionId, cwd: cwd)
        ZStack {
            LocalTerminalHost(terminal: terminal, dark: colorScheme == .dark)
                .padding(.leading, 6)
                .padding(.vertical, 4)
            if terminal.hasExited {
                VStack(spacing: DS.Spacing.s) {
                    Text("The shell has exited.")
                        .font(WorkbenchTheme.Fonts.caption)
                        .foregroundStyle(WorkbenchTheme.secondaryText)
                    Button("Restart Shell") { terminal.restart() }
                        .buttonStyle(WorkbenchOutlineButtonStyle())
                }
                .padding(DS.Spacing.m)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) {
                Button {
                    terminal.restart()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help(Text("Restart Shell"))
                .accessibilityLabel(Text("Restart Shell"))
                Button {
                    ExternalTerminal.open(cwd)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .help(Text("Open in Terminal"))
                .accessibilityLabel(Text("Open in Terminal"))
            }
            .buttonStyle(.ghost)
            .padding(2)
            .background(.regularMaterial, in: Capsule())
            .padding(6)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background(Color(nsColor: terminal.view.nativeBackgroundColor))
    }
}

/// Puts the session's terminal view in the pane. The view itself outlives the pane.
private struct LocalTerminalHost: NSViewRepresentable {
    let terminal: LocalTerminal
    let dark: Bool

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 400))
        container.autoresizesSubviews = true
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if terminal.view.superview !== container { attach(to: container) }
        terminal.applyTheme(dark: dark)
    }

    /// Takes whatever size the pane offers: the terminal reflows to it.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: proposal.height ?? 400)
    }

    private func attach(to container: NSView) {
        let view = terminal.view
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = [.width, .height]
        view.frame = container.bounds
        container.addSubview(view)
        terminal.applyTheme(dark: dark)
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }
}

enum ProviderLogin: String, Identifiable {
    case codex, claude, copilot, opencode, codebuddy, antigravity, dsh, mcode, zcode

    var id: Self { self }

    /// The name of its command.
    private var executable: String { self == .antigravity ? "agy" : rawValue }

    /// The vendor's own way to install it. The scripts put their command in the home folder, where
    /// the daemon looks, without administrator rights. DeepSeek only publishes an npm package,
    /// beside the desktop app that brings the command along. ZCode only comes as an app.
    var installer: String {
        if self == .zcode { return "https://zcode.z.ai" }
        let address = switch self {
        case .codex: "https://chatgpt.com/codex/install.sh"
        case .claude: "https://claude.ai/install.sh"
        case .copilot: "https://gh.io/copilot-install"
        case .opencode: "https://opencode.ai/install"
        case .codebuddy: "https://www.codebuddy.cn/cli/install.sh"
        case .antigravity: "https://antigravity.google/cli/install.sh"
        case .mcode: "https://filecdn.minimax.chat/public/install.sh"
        case .dsh, .zcode: ""
        }
        return self == .dsh ? "npm install -g @deepseek-ai/dsh" : "curl -fsSL \(address) | bash"
    }

    // These commands are fixed app values. Provider responses never supply shell input: `folder`
    // is where the daemon found the command, and is only ever quoted into PATH. It goes
    // first: a broken copy elsewhere on PATH, which the daemon passed over, must not run instead.
    //
    // An agent that is missing, or that is there and cannot start, is installed first. With
    // `reinstalling` that happens without looking: the sign-in just failed to start.
    func command(installing: Bool = false, foundIn folder: String? = nil, reinstalling: Bool = false) -> String {
        let path = folder.map { "PATH='\($0.replacingOccurrences(of: "'", with: "'\\''"))':\"$PATH\"\n" } ?? ""
        return path + script(installing: installing, reinstalling: reinstalling)
    }

    /// Whether D1V may install it again on its own when it cannot start: npm leaves these behind
    /// as a script without the program it starts.
    var repairs: Bool {
        switch self {
        case .codex, .claude, .copilot, .opencode: true
        default: false
        }
    }

    /// Whether what a failed sign-in printed says the command itself could not start, rather than
    /// that the user cancelled or the provider refused.
    static func couldNotStart(_ output: String) -> Bool {
        ["ENOENT", "MODULE_NOT_FOUND", "Cannot find module", "command not found", "Missing optional dependency",
         "bad CPU type", "native binary not", "bad interpreter", "no such file or directory"]
            .contains { output.localizedCaseInsensitiveContains($0) }
    }

    private func script(installing: Bool, reinstalling: Bool) -> String {
        // WorkBuddy has a CodeBuddy of its own, so another is only installed when asked for.
        guard self != .zcode, installing || self != .codebuddy else { return signIn }
        let install = installer
        let needsNode = self == .dsh ? """

            if ! command -v npm >/dev/null; then
                printf '%s\\n' 'DeepSeek Harness needs Node.js (https://nodejs.org), or its desktop app.'
                exit 1
            fi
        """ : ""
        let appOnly = self == .mcode ? """

            printf '%s\\n' 'The MiniMax Code desktop app does not include this command, so it is installed beside it.'
        """ : ""
        // A command that only fails counts as missing. The new one, in the home folder like every
        // installer's, goes before it.
        let missing = reinstalling ? "true" : "! command -v \(executable) >/dev/null"
            + (repairs ? " || ! \(executable) --version </dev/null >/dev/null 2>&1" : "")
        let broken = repairs ? """

            if command -v \(executable) >/dev/null; then
                printf '%s\\n' 'The installed \(executable) cannot start. Installing it again, then signing in.'
            fi
        """ : ""
        // Codex's installer would otherwise ask to start Codex, before it is signed in.
        return """
        if \(missing); then\(needsNode)\(appOnly)\(broken)
            set -o pipefail
            printf '%s\\n' '$ \(install)'
            export CODEX_NON_INTERACTIVE=1
            \(install) || exit 1
            PATH="$HOME/.local/bin:$HOME/.opencode/bin:$HOME/.minimax-code/bin:$PATH"
            rehash
        fi
        \(signIn)
        """
    }

    private var signIn: String {
        switch self {
        case .codex: "exec codex login"
        case .claude: "exec claude auth login"
        case .copilot: "exec copilot"
        case .opencode: "exec opencode auth login"
        case .antigravity: "exec agy login"
        // It has no sign-in command: its own page in the browser has one, and takes API keys.
        case .dsh:
            """
            printf '%s\\n' 'Sign in or add an API key under Settings > Models in the page that opens. Then close this terminal.'
            exec dsh web
            """
        // Accounts of the two sites are separate.
        case .mcode:
            """
            printf '%s\\n' '1) minimaxi.com (China)' '2) minimax.io (Global)'
            printf '%s' 'Account [1/2]: '
            read -r site
            if [ "$site" = 2 ]; then exec mcode login --region global; fi
            exec mcode login
            """
        // D1V can use the models it has an API key for, which are set up in the app.
        case .zcode:
            """
            if [ -d /Applications/ZCode.app ] || [ -d "$HOME/Applications/ZCode.app" ]; then
                printf '%s\\n' 'In the settings of ZCode, add a model provider with an API key. D1V uses its models.'
                printf '%s\\n' 'The plans of a Z.ai or BigModel account only work in ZCode itself.'
                exec open -a ZCode
            fi
            printf '%s\\n' 'Install ZCode from the page that opens (\(installer)).'
            exec open \(installer)
            """
        case .codebuddy:
            """
            if command -v codebuddy >/dev/null; then exec codebuddy; fi
            printf '%s\\n' 'Install the standalone CodeBuddy CLI to sign in here.'
            """
        }
    }

    var usesSlashLogin: Bool { self == .codebuddy || self == .copilot }
}

/// The sign-in terminal of the Model Providers page. `AgentUsageCenter` owns the process, so a
/// sign-in that sends the user to the browser is still there, code and all, when they come back.
struct ProviderLoginTerminal: View {
    let login: ProviderLogin
    let terminal: LocalTerminal
    let store: LocalAgentStore
    @Environment(\.colorScheme) private var colorScheme

    private var center: AgentUsageCenter { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                AgentIcon(id: login.rawValue).frame(width: 16, height: 16)
                Text("Sign In").font(.headline)
                Spacer()
                if terminal.hasExited {
                    if login == .codebuddy {
                        Button("Install and Sign In") { center.signIn(login, installing: true) }
                    } else {
                        Button("Try Again") { center.signIn(login, installing: true) }
                    }
                }
                Button("Close", systemImage: "xmark") { center.endSignIn() }
                    .labelStyle(.iconOnly)
            }
            if center.repairing, !terminal.hasExited {
                Label("The installed command could not start. D1V is installing it again, then signs in.", systemImage: "wrench.and.screwdriver")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if login.usesSlashLogin, !terminal.hasExited {
                HStack {
                    Text("Enter /login at the CLI prompt.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("/login") { terminal.view.send(data: Array("/login".utf8)[...]) }
                        .help(Text("Enter /login at the CLI prompt."))
                }
            }
            LocalTerminalHost(terminal: terminal, dark: colorScheme == .dark)
                .id(ObjectIdentifier(terminal))
        }
        .padding(12)
        // Back from the browser, or the command finished: see whether the sign-in worked.
        // The command can take a few seconds to notice, so look twice.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            check()
            Task {
                try? await Task.sleep(for: .seconds(5))
                if center.login == login { check() }
            }
        }
        .onChange(of: terminal.hasExited) { _, exited in if exited { check() } }
    }

    private func check() {
        NewSessionCenter.shared.invalidateCatalogs()
        Task { await center.refresh(store) }
    }
}

/// Opens the folder in Terminal.app.
enum ExternalTerminal {
    static func open(_ cwd: String) {
        let folder = URL(fileURLWithPath: cwd, isDirectory: true)
        if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
#endif
