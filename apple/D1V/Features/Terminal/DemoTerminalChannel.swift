#if DEBUG
import Foundation

/// A local, scripted shell for demo mode: echoes typing and answers a handful of commands.
@MainActor
final class DemoTerminalChannel: TerminalChannel {
    var onEvent: ((TerminalTransportEvent) -> Void)?
    private(set) var isReady = false

    private let sessionId: String
    private let root: String
    private var cwd: String
    private var line = ""
    private var closed = false

    init(sessionId: String, cwd: String, target: ShellTarget) {
        self.sessionId = sessionId
        self.root = cwd
        self.cwd = cwd
    }

    func start() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !self.closed else { return }
            self.isReady = true
            self.onEvent?(.control(.ready(sessionId: self.sessionId, cwd: self.cwd)))
            self.write("\u{1B}[1;36mD1V cloud workspace\u{1B}[0m  \u{1B}[2mUbuntu 24.04 · Node 22 · Python 3.12\u{1B}[0m\r\n")
            self.write("\u{1B}[2mDemo shell: nothing here reaches a real machine.\u{1B}[0m\r\n\r\n")
            for command in ["git status -sb", "ls", "npm run dev"] {
                self.prompt()
                self.write(command + "\r\n")
                self.run(command)
            }
            self.prompt()
        }
    }

    func sendInput(_ data: Data) {
        guard isReady, !closed else { return }
        for scalar in String(decoding: data, as: UTF8.self).unicodeScalars {
            switch scalar.value {
            case 0x0D, 0x0A:
                write("\r\n")
                let command = line.trimmingCharacters(in: .whitespaces)
                line = ""
                if command == "exit" {
                    write("logout\r\n")
                    isReady = false
                    onEvent?(.control(.exit(code: 0, signal: nil)))
                    return
                }
                run(command)
                prompt()
            case 0x7F, 0x08:
                if !line.isEmpty {
                    line.removeLast()
                    write("\u{08} \u{08}")
                }
            case 0x03:
                line = ""
                write("^C\r\n")
                prompt()
            case 0x0C:
                write("\u{1B}[2J\u{1B}[H")
                prompt()
                write(line)
            case 0x1B, 0x09:
                break
            case 0x20...:
                line.unicodeScalars.append(scalar)
                write(String(scalar))
            default:
                break
            }
        }
    }

    func resize(columns: Int, rows: Int) {}

    func signal(_ signal: TerminalProtocol.Signal) {}

    func close(detach: Bool) {
        closed = true
        isReady = false
    }

    private func write(_ text: String) {
        onEvent?(.output(Data(text.utf8)))
    }

    private func prompt() {
        let shown = cwd.hasPrefix("/workspace") ? "~" + cwd.dropFirst("/workspace".count) : cwd
        write("\u{1B}[1;32mavery@d1v\u{1B}[0m:\u{1B}[1;34m\(shown)\u{1B}[0m$ ")
    }

    private func run(_ command: String) {
        let parts = command.split(separator: " ").map(String.init)
        switch parts.first {
        case nil:
            break
        case "ls":
            write("\u{1B}[1;34mapp\u{1B}[0m  \u{1B}[1;34mcomponents\u{1B}[0m  \u{1B}[1;34mlib\u{1B}[0m  \u{1B}[1;34mpublic\u{1B}[0m  next.config.ts  package.json  README.md  tsconfig.json\r\n")
        case "pwd":
            write(cwd + "\r\n")
        case "cd":
            let destination = parts.count > 1 ? parts[1] : "~"
            if destination == "~" || destination == "/workspace" {
                cwd = root
            } else if destination == ".." {
                cwd = cwd == "/" ? "/" : (cwd as NSString).deletingLastPathComponent
            } else {
                cwd = destination.hasPrefix("/") ? destination : (cwd as NSString).appendingPathComponent(destination)
            }
            onEvent?(.control(.cwd(path: cwd)))
        case "git":
            write("## \u{1B}[32mmain\u{1B}[0m...\u{1B}[31morigin/main\u{1B}[0m [ahead 1]\r\n \u{1B}[31mM\u{1B}[0m app/page.tsx\r\n\u{1B}[31m??\u{1B}[0m components/pickup-slots.tsx\r\n")
        case "npm", "pnpm", "bun":
            write("\r\n> dev\r\n> next dev --turbopack\r\n\r\n  \u{1B}[1;35m▲ Next.js 16.0\u{1B}[0m (Turbopack)\r\n  - Local:   http://localhost:3000\r\n\r\n \u{1B}[32m✓\u{1B}[0m Ready in 842ms\r\n")
        case "whoami":
            write("avery\r\n")
        case "clear":
            write("\u{1B}[3J\u{1B}[2J\u{1B}[H")
        case "echo":
            write(parts.dropFirst().joined(separator: " ") + "\r\n")
        case "help":
            write("Demo commands: ls, pwd, cd, git status, npm run dev, whoami, echo, clear, exit\r\n")
        case .some(let name):
            write("bash: \(name): command not found\r\n")
        }
    }
}
#endif
