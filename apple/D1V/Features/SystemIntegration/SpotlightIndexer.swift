#if os(macOS)
import CoreSpotlight
import UniformTypeIdentifiers

/// Keeps the local sessions in Spotlight: title with emoji, folder and branch. Archived sessions
/// are removed; choosing a result opens the session (`CSSearchableItemActionType`).
@MainActor
final class SpotlightIndexer {
    private var indexed: [LocalSessionID: SpotlightSessionRecord] = [:]
    private var index: CSSearchableIndex { .default() }

    func update(_ sessions: [LocalSessionInfo]) {
        let changes = SpotlightSessionRecord.changes(indexed: indexed, sessions: sessions)
        if !changes.index.isEmpty {
            index.indexSearchableItems(changes.index.map(Self.item)) { _ in }
            for record in changes.index { indexed[record.sessionId] = record }
        }
        if !changes.remove.isEmpty {
            index.deleteSearchableItems(withIdentifiers: changes.remove) { _ in }
            for identifier in changes.remove {
                if let id = SpotlightSessionRecord.sessionId(fromIdentifier: identifier) { indexed[id] = nil }
            }
        }
    }

    func removeAll() {
        indexed = [:]
        index.deleteSearchableItems(withDomainIdentifiers: [SpotlightSessionRecord.domain]) { _ in }
    }

    static func item(_ record: SpotlightSessionRecord) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .item)
        attributes.title = record.title
        attributes.displayName = record.title
        attributes.contentDescription = record.contentDescription
        attributes.keywords = record.keywords
        attributes.lastUsedDate = record.lastUsed
        attributes.contentURL = URL(fileURLWithPath: record.folder, isDirectory: true)
        let item = CSSearchableItem(uniqueIdentifier: record.uniqueIdentifier, domainIdentifier: SpotlightSessionRecord.domain,
                                    attributeSet: attributes)
        item.expirationDate = .distantFuture
        return item
    }

    /// The session a Spotlight result was about, from the activity that continues it.
    static func sessionId(from activity: NSUserActivity) -> LocalSessionID? {
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return nil }
        return SpotlightSessionRecord.sessionId(fromIdentifier: identifier)
    }
}
#endif
