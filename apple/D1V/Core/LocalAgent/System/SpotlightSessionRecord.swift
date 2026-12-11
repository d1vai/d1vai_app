#if os(macOS)
import Foundation

/// What Spotlight learns about one session. Built from `LocalSessionInfo` by a pure function;
/// `SpotlightIndexer` turns it into a `CSSearchableItem`.
public struct SpotlightSessionRecord: Equatable, Sendable {
    public static let domain = "ai.d1v.local.sessions"
    static let prefix = "ai.d1v.session:"

    public var uniqueIdentifier: String
    public var sessionId: LocalSessionID
    public var title: String
    public var emoji: String?
    /// The project folder (`project_root`, else `cwd`).
    public var folder: String
    public var branch: String?
    /// `folder · branch`, shown under the title.
    public var contentDescription: String
    public var keywords: [String]
    public var lastUsed: Date

    public init(_ session: LocalSessionInfo) {
        let folder = session.projectRoot ?? session.cwd
        let folderName = SystemSessionLabel.folderName(session)
        let branch = session.branch?.isEmpty == false ? session.branch : nil
        uniqueIdentifier = Self.identifier(for: session.id)
        sessionId = session.id
        title = SystemSessionLabel.text(session)
        emoji = session.emoji?.isEmpty == false ? session.emoji : nil
        self.folder = folder
        self.branch = branch
        contentDescription = [(folder as NSString).abbreviatingWithTildeInPath, branch].compactMap { $0 }.joined(separator: " · ")
        var keywords = ["D1V", folderName]
        if let branch { keywords.append(branch) }
        if let emoji { keywords.append(emoji) }
        self.keywords = keywords
        lastUsed = session.updatedAt.localDate
    }

    /// Equal apart from `lastUsed`, which moves with every event and is not worth re-indexing for.
    public func hasSameContent(as other: SpotlightSessionRecord) -> Bool {
        var other = other
        other.lastUsed = lastUsed
        return self == other
    }

    public static func identifier(for sessionId: LocalSessionID) -> String { prefix + sessionId }

    /// The session id in a Spotlight item identifier, nil for anything else.
    public static func sessionId(fromIdentifier identifier: String) -> LocalSessionID? {
        guard identifier.hasPrefix(prefix) else { return nil }
        let id = String(identifier.dropFirst(prefix.count))
        return id.isEmpty ? nil : id
    }

    /// Records to (re)index and identifiers to remove, given what was indexed before.
    /// Archived sessions are removed; unchanged records are skipped.
    public static func changes(indexed: [LocalSessionID: SpotlightSessionRecord], sessions: [LocalSessionInfo])
        -> (index: [SpotlightSessionRecord], remove: [String]) {
        var index: [SpotlightSessionRecord] = []
        var keep = Set<LocalSessionID>()
        for session in sessions where session.state != .archived {
            keep.insert(session.id)
            let record = SpotlightSessionRecord(session)
            if indexed[session.id]?.hasSameContent(as: record) != true { index.append(record) }
        }
        let remove = indexed.keys.filter { !keep.contains($0) }.sorted().map(identifier(for:))
        return (index, remove)
    }
}
#endif
