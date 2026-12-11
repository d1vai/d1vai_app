// App Intents of the local workbench: Shortcuts, Spotlight and Siri. Compiled into the direct
// (Developer ID) build only, the one that has the workbench, so the App Store build offers none.
#if os(macOS) && DIRECT_DISTRIBUTION
import AppIntents
import UniformTypeIdentifiers

/// A local agent session, as Shortcuts sees it.
struct LocalSessionEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "D1V Session"
    static let defaultQuery = LocalSessionQuery()

    let id: String
    let label: String
    let folder: String

    init(_ session: LocalSessionInfo) {
        id = session.id
        label = SystemSessionLabel.text(session)
        folder = [((session.projectRoot ?? session.cwd) as NSString).abbreviatingWithTildeInPath, session.branch]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: label), subtitle: LocalizedStringResource(stringLiteral: folder))
    }
}

/// Looks sessions up in the running app (connecting to the daemon if it is already running).
struct LocalSessionQuery: EntityStringQuery {
    @MainActor
    private func sessions() async -> [LocalSessionInfo] {
        guard let environment = SystemIntegrationCenter.shared.environment, LocalWorkbench.isAvailable else { return [] }
        let store = environment.localAgent
        _ = await store.waitUntilConnected(launchDaemon: false, timeout: .seconds(3))
        return Array(store.directory.byId.values)
    }

    @MainActor
    func entities(for identifiers: [String]) async throws -> [LocalSessionEntity] {
        SystemIntentResolution.sessions(withIds: identifiers, in: await sessions()).map(LocalSessionEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [LocalSessionEntity] {
        SystemIntentResolution.sessions(matching: string, in: await sessions()).map(LocalSessionEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [LocalSessionEntity] {
        Array(SystemIntentResolution.sessions(matching: "", in: await sessions()).prefix(12)).map(LocalSessionEntity.init)
    }
}

/// Errors shown by Shortcuts.
enum LocalWorkbenchIntentError: Error, CustomLocalizedStringResourceConvertible {
    case noFolder
    case notAFolder(String)
    case notRunning

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noFolder: return "Choose a folder for the session."
        case .notAFolder(let path): return "“\(path)” is not a folder."
        case .notRunning: return "The local agent could not be started."
        }
    }

    init(_ failure: SystemIntentResolution.Failure) {
        switch failure {
        case .notAFolder(let path): self = .notAFolder(path)
        case .noFolder, .sessionNotFound: self = .noFolder
        case .unavailable: self = .notRunning
        }
    }
}

struct StartLocalSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Start a D1V Session"
    static let description = IntentDescription("Starts a local agent session in a folder, with an optional first message.")
    static let openAppWhenRun = true

    @Parameter(title: "Folder", supportedTypeIdentifiers: ["public.folder"])
    var folder: IntentFile

    @Parameter(title: "Prompt", inputOptions: String.IntentInputOptions(multiline: true))
    var prompt: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Start a D1V session in \(\.$folder) with \(\.$prompt)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let url: URL
        do {
            url = try SystemIntentResolution.folder(folder.fileURL)
        } catch let failure as SystemIntentResolution.Failure {
            throw LocalWorkbenchIntentError(failure)
        }
        do {
            try await SystemIntegrationCenter.shared.startSession(in: url, prompt: SystemIntentResolution.prompt(prompt))
        } catch {
            throw LocalWorkbenchIntentError.notRunning
        }
        return .result()
    }
}

struct ShowBackgroundTasksIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Background Tasks"
    static let description = IntentDescription("Shows the running background tasks of every local session.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        SystemIntegrationCenter.shared.showBackgroundTasks()
        return .result()
    }
}

struct StopSessionTasksIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Background Tasks of a Session"
    static let description = IntentDescription("Stops every running background task a local session started.")

    @Parameter(title: "Session")
    var session: LocalSessionEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Stop all background tasks of \(\.$session)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let count = SystemIntegrationCenter.shared.stopAllTasks(of: session.id)
        return .result(dialog: "Stopped \(count) background tasks.")
    }
}

struct LocalWorkbenchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartLocalSessionIntent(),
                    phrases: ["Start a session in \(.applicationName)", "Start a new \(.applicationName) session"],
                    shortTitle: "Start Session", systemImageName: "plus.bubble")
        AppShortcut(intent: ShowBackgroundTasksIntent(),
                    phrases: ["Show background tasks in \(.applicationName)", "Show \(.applicationName) background tasks"],
                    shortTitle: "Background Tasks", systemImageName: "list.bullet.rectangle.portrait")
        AppShortcut(intent: StopSessionTasksIntent(),
                    phrases: ["Stop the background tasks of \(\.$session) in \(.applicationName)",
                              "Stop \(\.$session) tasks in \(.applicationName)"],
                    shortTitle: "Stop Session Tasks", systemImageName: "stop.circle")
    }
}
#endif
