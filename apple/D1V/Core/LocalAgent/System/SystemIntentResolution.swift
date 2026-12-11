#if os(macOS)
import Foundation

/// Turns what Shortcuts, Spotlight or Siri pass to the app's intents into values the workbench
/// accepts. Pure apart from the file-system check, which takes the `FileManager` to use.
public enum SystemIntentResolution {
    public enum Failure: Error, Equatable, Sendable {
        case unavailable
        case noFolder
        case notAFolder(String)
        case sessionNotFound
    }

    /// The folder a session starts in: an existing directory, with `~` expanded.
    public static func folder(_ url: URL?, fileManager: FileManager = .default) throws -> URL {
        guard let url else { throw Failure.noFolder }
        return try folder(path: url.path, fileManager: fileManager)
    }

    public static func folder(path: String, fileManager: FileManager = .default) throws -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.noFolder }
        let expanded = (trimmed as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard expanded.hasPrefix("/"), fileManager.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw Failure.notAFolder(trimmed)
        }
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }

    /// The first message of a new session, nil when there is nothing to send.
    public static func prompt(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Sessions whose title, emoji, folder or branch contains `query` (all of them for an empty query),
    /// most recently updated first. Archived sessions are left out.
    public static func sessions(matching query: String, in sessions: [LocalSessionInfo]) -> [LocalSessionInfo] {
        let visible = sessions.filter { $0.state != .archived }
            .sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return visible }
        return visible.filter { session in
            [session.title, session.emoji ?? "", session.projectRoot ?? session.cwd, session.branch ?? "", session.id]
                .contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    /// Sessions for identifiers, in the identifiers' order, skipping unknown ones.
    public static func sessions(withIds ids: [LocalSessionID], in sessions: [LocalSessionInfo]) -> [LocalSessionInfo] {
        let byId = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byId[$0] }
    }

    /// Active tasks a "stop all" of `sessionId` will stop.
    public static func stoppableTasks(of sessionId: LocalSessionID, in tasks: [LocalTaskInfo]) -> [LocalTaskInfo] {
        tasks.filter { $0.origin.sessionId == sessionId && $0.state.isActive }
    }
}
#endif
