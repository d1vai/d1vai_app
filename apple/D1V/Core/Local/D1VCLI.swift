#if os(macOS)
import Foundation

/// The locally installed `d1v` command-line tool. Only usable from the non-sandboxed (direct) build.
public enum D1VCLI {
    public struct Result: Equatable, Sendable {
        public let exitCode: Int32
        public let stdout: String
        public let stderr: String
    }

    /// What `d1v workspace status <path> --format json` reported.
    public struct WorkspaceStatus: Equatable, Sendable {
        public var ok: Bool
        public var code: String
        public var message: String
        /// Flattened `data` object, sorted by key, for display.
        public var details: [Detail]

        public struct Detail: Equatable, Identifiable, Sendable {
            public let key: String
            public let value: String
            public var id: String { key }
        }
    }

    /// Where installers put the binary, in the order they are checked.
    public static func candidatePaths(home: String = NSHomeDirectory(), environmentPath: String? = ProcessInfo.processInfo.environment["PATH"]) -> [String] {
        var paths = ["\(home)/.d1v/bin/d1v", "\(home)/.local/bin/d1v", "/usr/local/bin/d1v", "/opt/homebrew/bin/d1v", "\(home)/.cargo/bin/d1v"]
        for directory in (environmentPath ?? "").split(separator: ":") where !directory.isEmpty {
            let candidate = "\(directory)/d1v"
            if !paths.contains(candidate) { paths.append(candidate) }
        }
        return paths
    }

    /// The installed binary, or nil when the CLI is missing (or this is the sandboxed build).
    public static func locate(fileManager: FileManager = .default) -> URL? {
        guard AppDistribution.isDirect else { return nil }
        return candidatePaths().first { fileManager.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    public static func run(_ executable: URL, arguments: [String], timeout: TimeInterval = 20) async -> Result {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                var environment = ProcessInfo.processInfo.environment
                environment["NO_COLOR"] = "1"
                process.environment = environment
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: Result(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                    return
                }
                let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
                let stdout = out.fileHandleForReading.readDataToEndOfFile()
                let stderr = err.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                watchdog.cancel()
                continuation.resume(returning: Result(exitCode: process.terminationStatus,
                                                      stdout: String(decoding: stdout, as: UTF8.self),
                                                      stderr: String(decoding: stderr, as: UTF8.self)))
            }
        }
    }

    public static func version(_ executable: URL) async -> String? {
        let result = await run(executable, arguments: ["--version"], timeout: 8)
        let text = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.exitCode == 0 && !text.isEmpty ? text : nil
    }

    public static func workspaceStatus(_ executable: URL, folder: URL) async -> WorkspaceStatus {
        let result = await run(executable, arguments: ["workspace", "status", folder.path, "--format", "json"])
        return parseWorkspaceStatus(result)
    }

    /// Interprets the CLI's output: a JSON object `{ok, code, message, data}` on stdout.
    public static func parseWorkspaceStatus(_ result: Result) -> WorkspaceStatus {
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.exitCode != 0 {
            if stderr.contains("unrecognized subcommand") {
                return WorkspaceStatus(ok: false, code: "workspace_cli_unsupported", message: "", details: [])
            }
            return WorkspaceStatus(ok: false, code: "workspace_cli_failed", message: stderr, details: [])
        }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8))) as? [String: Any] else {
            return WorkspaceStatus(ok: false, code: "workspace_cli_invalid_json", message: "", details: [])
        }
        var details: [WorkspaceStatus.Detail] = []
        func flatten(_ value: Any, prefix: String) {
            if let dictionary = value as? [String: Any] {
                for (key, nested) in dictionary { flatten(nested, prefix: prefix.isEmpty ? key : "\(prefix).\(key)") }
            } else if let array = value as? [Any] {
                details.append(.init(key: prefix, value: array.map { "\($0)" }.joined(separator: ", ")))
            } else if !(value is NSNull) {
                let text: String
                if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                    text = number.boolValue ? "true" : "false"
                } else {
                    text = "\(value)"
                }
                details.append(.init(key: prefix, value: text))
            }
        }
        if let data = object["data"] { flatten(data, prefix: "") }
        return WorkspaceStatus(ok: object["ok"] as? Bool ?? false, code: "\(object["code"] ?? "workspace_cli_unknown")",
                               message: "\(object["message"] ?? "")", details: details.sorted { $0.key < $1.key })
    }
}
#endif
