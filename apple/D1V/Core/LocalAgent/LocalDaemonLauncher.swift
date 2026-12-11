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
    }

    public var socketPath: String
    public var timeout: Duration

    public init(socketPath: String = LocalDaemonPaths.socket().path, timeout: Duration = .seconds(10)) {
        self.socketPath = socketPath
        self.timeout = timeout
    }

    /// The bundled helper (`Contents/Helpers/d1vd`) first, then `d1v daemon run` from the installed CLI.
    public static func command(bundle: Bundle = .main, fileManager: FileManager = .default,
                               cli: () -> URL? = { D1VCLI.locate() }) -> Command? {
        let helper = bundle.bundleURL.appendingPathComponent("Contents/Helpers/d1vd")
        if fileManager.isExecutableFile(atPath: helper.path) {
            return Command(executable: helper, arguments: [])
        }
        if let cli = cli() {
            return Command(executable: cli, arguments: ["daemon", "run"])
        }
        return nil
    }

    /// Returns once the socket answers, starting the daemon first if needed.
    public func ensureRunning() async throws {
        if UnixSocketTransport.isListening(path: socketPath) { return }
        guard let command = Self.command() else { throw LaunchError.notInstalled }
        try Self.spawnDetached(command)
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
            if UnixSocketTransport.isListening(path: socketPath) { return }
        }
        throw LaunchError.socketTimeout
    }

    /// Starts the command in a new session, so it is not tied to the app, with output appended to the log.
    static func spawnDetached(_ command: Command) throws {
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
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))

        let argv = ([command.executable.path] + command.arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, command.executable.path, &actions, &attributes, argv, environ)
        guard status == 0 else { throw LaunchError.spawnFailed(status) }
        // Still our child: reap it if it exits while the app runs, so it leaves no zombie.
        DispatchQueue.global(qos: .utility).async {
            var exitStatus: Int32 = 0
            waitpid(pid, &exitStatus, 0)
        }
    }
}
#endif
