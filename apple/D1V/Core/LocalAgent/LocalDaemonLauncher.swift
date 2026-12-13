#if os(macOS)
import Darwin
import Foundation

/// Where the daemon keeps its state and socket.
public enum LocalDaemonPaths {
    /// `$D1V_LOCAL_HOME`, or `~/Library/Application Support/ai.d1v/local`.
    public static func root(environment: [String: String] = ProcessInfo.processInfo.environment,
                            home: String = NSHomeDirectory()) -> URL {
        if let override = environment["D1V_LOCAL_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library/Application Support/ai.d1v/local", isDirectory: true)
    }

    /// `<root>/run/d1vd.sock`.
    public static func socket(environment: [String: String] = ProcessInfo.processInfo.environment,
                              home: String = NSHomeDirectory()) -> URL {
        root(environment: environment, home: home).appendingPathComponent("run/d1vd.sock")
    }

    /// `<root>/logs/d1vd.log`: output of a daemon this app started.
    public static func log(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        root(environment: environment).appendingPathComponent("logs/d1vd.log")
    }
}

/// Finds the daemon and starts it when its socket does not answer. No LaunchAgent yet: a
/// daemon started here runs in its own session and outlives the app.
public struct LocalDaemonLauncher: Sendable {
    /// How to start the daemon.
    public struct Command: Equatable, Sendable {
        public var executable: URL
        public var arguments: [String]
    }

    public enum LaunchError: Error, Equatable, Sendable {
        /// Neither a bundled `d1vd` nor the `d1v` CLI was found.
        case notInstalled
        case spawnFailed(Int32)
        /// The daemon was started but its socket did not answer in time.
        case socketTimeout
        /// The started process exited before its socket answered (status from `waitpid`),
        /// for example a `d1v` CLI too old to have `daemon run`.
        case exitedEarly(executable: String, status: Int32)
    }

    public var socketPath: String
    public var timeout: Duration

    public init(socketPath: String = LocalDaemonPaths.socket().path, timeout: Duration = .seconds(10)) {
        self.socketPath = socketPath
        self.timeout = timeout
    }

    /// The bundled helper (`Contents/Helpers/d1vd`) first, then `$D1V_DAEMON_BIN`, then a standalone
    /// `d1vd` installed in one of the places the CLI is looked for, then `d1v daemon run` from
    /// the installed CLI.
    public static func command(bundle: Bundle = .main, fileManager: FileManager = .default,
                               environment: [String: String] = ProcessInfo.processInfo.environment,
                               home: String = NSHomeDirectory(),
                               cli: () -> URL? = { D1VCLI.locate() }) -> Command? {
        let helper = bundle.bundleURL.appendingPathComponent("Contents/Helpers/d1vd")
        if fileManager.isExecutableFile(atPath: helper.path) {
            return Command(executable: helper, arguments: [])
        }
        if let override = environment["D1V_DAEMON_BIN"], !override.isEmpty,
           fileManager.isExecutableFile(atPath: (override as NSString).expandingTildeInPath) {
            return Command(executable: URL(fileURLWithPath: (override as NSString).expandingTildeInPath), arguments: [])
        }
        let cliURL = cli()
        var directories = ["\(home)/.d1v/bin", "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.cargo/bin"]
        if let cliURL { directories.insert(cliURL.deletingLastPathComponent().path, at: 0) }
        for directory in directories {
            let daemon = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("d1vd")
            if fileManager.isExecutableFile(atPath: daemon.path) {
                return Command(executable: daemon, arguments: [])
            }
        }
        if let cliURL {
            return Command(executable: cliURL, arguments: ["daemon", "run"])
        }
        return nil
    }

    /// Returns once the socket answers, starting the daemon first if needed. Polls every 20 ms for
    /// the first second (a daemon is usually up in well under that), then every 100 ms, and gives
    /// up at once when the started process exits instead of waiting for the timeout.
    public func ensureRunning() async throws {
        if UnixSocketTransport.isListening(path: socketPath) { return }
        guard let command = Self.command() else { throw LaunchError.notInstalled }
        // Two connection attempts can overlap (the badge's, then the workbench's): the later one
        // waits for the daemon the earlier one started instead of starting a second one.
        if Self.starting.claim(socketPath: socketPath) {
            defer { Self.starting.release(socketPath: socketPath) }
            try await Self.waitForSocket(path: socketPath, timeout: timeout, process: try Self.spawnDetached(command),
                                         executable: command.executable.path)
        } else {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
                if UnixSocketTransport.isListening(path: socketPath) { return }
                if !Self.starting.isStarting(socketPath: socketPath) { break }
            }
            if UnixSocketTransport.isListening(path: socketPath) { return }
            throw LaunchError.socketTimeout
        }
    }

    /// Sockets whose daemon this app is starting right now.
    private static let starting = StartingSockets()

    private final class StartingSockets: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: Set<String> = []

        /// True when the caller should start the daemon (nobody else is).
        func claim(socketPath: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return paths.insert(socketPath).inserted
        }

        func release(socketPath: String) {
            lock.lock(); paths.remove(socketPath); lock.unlock()
        }

        func isStarting(socketPath: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return paths.contains(socketPath)
        }
    }

    /// Waits for `path` to accept connections while `process` runs. Reaps the process if it exits.
    static func waitForSocket(path: String, timeout: Duration, process: pid_t, executable: String) async throws {
        let start = ContinuousClock.now
        let deadline = start + timeout
        while ContinuousClock.now < deadline {
            let elapsed = ContinuousClock.now - start
            try await Task.sleep(for: elapsed < .seconds(1) ? .milliseconds(20) : .milliseconds(100))
            if UnixSocketTransport.isListening(path: path) {
                reapInBackground(process)
                return
            }
            var status: Int32 = 0
            if waitpid(process, &status, WNOHANG) == process {
                // A daemon that found another one already serving the socket exits too.
                if UnixSocketTransport.isListening(path: path) { return }
                throw LaunchError.exitedEarly(executable: executable, status: status)
            }
        }
        reapInBackground(process)
        throw LaunchError.socketTimeout
    }

    /// Still our child: reap it if it exits while the app runs, so it leaves no zombie.
    private static func reapInBackground(_ process: pid_t) {
        DispatchQueue.global(qos: .utility).async {
            var exitStatus: Int32 = 0
            waitpid(process, &exitStatus, 0)
        }
    }

    /// Starts the command in a new session, so it is not tied to the app, with output appended to the log.
    @discardableResult
    static func spawnDetached(_ command: Command) throws -> pid_t {
        let log = LocalDaemonPaths.log()
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Called from a GCD thread, which blocks most signals; a child keeps its parent's mask
        // and dispositions, so the daemon would never see SIGTERM. Start it with none blocked
        // and every signal at its default.
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))

        let argv = ([command.executable.path] + command.arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, command.executable.path, &actions, &attributes, argv, environ)
        guard status == 0 else { throw LaunchError.spawnFailed(status) }
        return pid
    }
}
#endif
