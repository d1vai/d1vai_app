#if os(macOS)
import Foundation
import UniformTypeIdentifiers

// The pure rules of the session composer, kept apart from the views so they can be tested:
// when the `/` and `@` menus open, slash-command parsing and ranking, prompt history, and how
// attachments are classified and limited.

// MARK: - Triggers

/// An open `/` or `@` menu: the trigger character and what was typed after it, up to the caret.
struct ComposerTrigger: Equatable {
    enum Kind: Equatable { case slash, mention }

    var kind: Kind
    /// UTF-16 offset of the `/` or `@`.
    var location: Int
    /// The text after the trigger character, up to the caret.
    var query: String

    /// The trigger character and the query: what accepting an item replaces.
    var range: NSRange { NSRange(location: location, length: 1 + (query as NSString).length) }
}

enum ComposerTriggerParser {
    /// The trigger the caret is in, if any.
    ///
    /// The caret's word (back to whitespace or the start) must begin with the trigger:
    /// - `@` opens anywhere a word starts (`mail@example.com` does not open it);
    /// - `/` opens only at the start of the message, after nothing but whitespace, and its query
    ///   cannot contain another `/` (`/Users/…` is a path, not a command).
    /// A selection (not a bare caret) never opens a menu.
    static func detect(in text: NSString, selection: NSRange) -> ComposerTrigger? {
        guard selection.length == 0, selection.location <= text.length else { return nil }
        let caret = selection.location
        var start = caret
        while start > 0, !isSeparator(text.character(at: start - 1)) { start -= 1 }
        guard start < caret else { return nil }
        let first = text.character(at: start)
        let query = text.substring(with: NSRange(location: start + 1, length: caret - start - 1))
        switch first {
        case UInt16(UInt8(ascii: "@")):
            return ComposerTrigger(kind: .mention, location: start, query: query)
        case UInt16(UInt8(ascii: "/")):
            guard !query.contains("/") else { return nil }
            let before = text.substring(to: start)
            guard before.allSatisfy(\.isWhitespace) else { return nil }
            return ComposerTrigger(kind: .slash, location: start, query: query)
        default:
            return nil
        }
    }

    private static func isSeparator(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}

/// Follows the trigger as the user types, and remembers one the user dismissed with Esc so it
/// does not open again until that trigger is gone.
struct ComposerTriggerTracker: Equatable {
    private(set) var current: ComposerTrigger?
    /// Location of a trigger the user closed; it stays closed while it lasts.
    private var dismissedAt: Int?

    /// Updates from the text and selection. While an input method is composing (marked text),
    /// nothing changes: the half-typed syllables are not a query yet, and Return belongs to the
    /// input method.
    @discardableResult
    mutating func update(text: NSString, selection: NSRange, isComposing: Bool) -> ComposerTrigger? {
        if isComposing { return current }
        let detected = ComposerTriggerParser.detect(in: text, selection: selection)
        if let dismissedAt {
            if detected?.location == dismissedAt {
                current = nil
                return nil
            }
            self.dismissedAt = nil
        }
        current = detected
        return detected
    }

    /// Esc: closes the menu and keeps it closed for this trigger.
    mutating func dismiss() {
        dismissedAt = current?.location
        current = nil
    }

    /// Forgets everything (the field was cleared or replaced).
    mutating func reset() {
        current = nil
        dismissedAt = nil
    }
}

// MARK: - Slash commands

/// A typed `/name arguments` message.
struct ComposerCommandLine: Equatable {
    var name: String
    var arguments: String

    /// Parses a message that starts with `/name`. Names are letters, digits and `-_:.`; a
    /// message like `/Users/me/file` or `/ hello` is not a command.
    static func parse(_ text: String) -> ComposerCommandLine? {
        let trimmed = text.drop(while: \.isWhitespace)
        guard trimmed.first == "/" else { return nil }
        let body = trimmed.dropFirst()
        let name = body.prefix { !$0.isWhitespace }
        guard !name.isEmpty, name.allSatisfy(isNameCharacter) else { return nil }
        let arguments = body.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return ComposerCommandLine(name: String(name), arguments: arguments)
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || "-_:.".contains(character)
    }
}

/// The commands built into the app.
enum ComposerBuiltin: String, CaseIterable, Equatable, Sendable {
    case btw, plan, fork, subtask, new, compact, model, effort, mode, tasks, changes, terminal, rename, copy, export, interrupt, archive

    var name: String { rawValue }

    /// Commands that need text after the name; picking one from the menu waits for it.
    var takesArguments: Bool {
        switch self {
        case .btw, .subtask, .rename: return true
        default: return false
        }
    }

    var argumentHint: String? {
        switch self {
        case .btw: return String(localized: "<question>")
        case .plan: return String(localized: "[task]")
        case .subtask: return String(localized: "<prompt>")
        case .rename: return String(localized: "<title>")
        default: return nil
        }
    }

    var summary: String {
        switch self {
        case .btw: return String(localized: "Ask a side question without adding it to this session")
        case .plan: return String(localized: "Have a plan to approve before any work is done")
        case .fork: return String(localized: "Continue in a copy of this session")
        case .subtask: return String(localized: "Start a linked session that reports back here")
        case .new: return String(localized: "Start a new session in this folder")
        case .compact: return String(localized: "Summarize the history to free up context")
        case .model: return String(localized: "Change the model")
        case .effort: return String(localized: "Change the reasoning effort")
        case .mode: return String(localized: "Change the permission mode")
        case .tasks: return String(localized: "Show this session's tasks")
        case .changes: return String(localized: "Show the files this session changed")
        case .terminal: return String(localized: "Show the terminal")
        case .rename: return String(localized: "Rename this session")
        case .copy: return String(localized: "Copy the last reply")
        case .export: return String(localized: "Save the conversation as Markdown")
        case .interrupt: return String(localized: "Stop the running turn")
        case .archive: return String(localized: "Archive this session")
        }
    }

    var systemImage: String {
        switch self {
        case .btw: return "bubble.left.and.text.bubble.right"
        case .plan: return PlanStyle.symbol
        case .fork: return "arrow.triangle.branch"
        case .subtask: return "arrow.turn.down.right"
        case .new: return "plus.bubble"
        case .compact: return "rectangle.compress.vertical"
        case .model: return "cpu"
        case .effort: return "gauge.with.dots.needle.50percent"
        case .mode: return "hand.raised"
        case .tasks: return "list.bullet.rectangle"
        case .changes: return "doc.badge.plus"
        case .terminal: return "terminal"
        case .rename: return "pencil"
        case .copy: return "doc.on.doc"
        case .export: return "square.and.arrow.down"
        case .interrupt: return "stop.circle"
        case .archive: return "archivebox"
        }
    }
}

/// Fuzzy matching for the menus: prefix matches first, then substrings, then subsequences
/// (letters in order), tighter ones higher.
enum ComposerFuzzy {
    /// A score (higher is better), or nil when `query` does not match `candidate`.
    static func score(_ query: String, _ candidate: String) -> Int? {
        let needle = query.lowercased()
        guard !needle.isEmpty else { return 0 }
        let hay = candidate.lowercased()
        if hay.hasPrefix(needle) { return 3000 - min(hay.count, 999) }
        if let range = hay.range(of: needle) {
            let offset = hay.distance(from: hay.startIndex, to: range.lowerBound)
            // A match at a word start (after `-`, `_`, `:`, `/`, `.` or a space) ranks above one inside a word.
            let boundary = range.lowerBound > hay.startIndex && " -_:/.".contains(hay[hay.index(before: range.lowerBound)])
            return (boundary ? 2500 : 2000) - min(offset, 999)
        }
        var gaps = 0
        var index = hay.startIndex
        var started = false
        for character in needle {
            guard let found = hay[index...].firstIndex(of: character) else { return nil }
            if started { gaps += hay.distance(from: index, to: found) }
            started = true
            index = hay.index(after: found)
        }
        return 1000 - min(gaps * 10 + hay.count, 999)
    }

    /// The elements that match, best first; ties keep their order.
    static func rank<T>(_ elements: [T], query: String, keys: (T) -> [String]) -> [T] {
        guard !query.isEmpty else { return elements }
        var scored: [(score: Int, offset: Int, element: T)] = []
        for (offset, element) in elements.enumerated() {
            // The first key (the name) counts fully; later ones (a description) only as a fallback.
            var best: Int?
            for (position, key) in keys(element).enumerated() {
                guard let score = score(query, key) else { continue }
                let weighted = position == 0 ? score : score / 10
                best = max(best ?? weighted, weighted)
            }
            if let best { scored.append((best, offset, element)) }
        }
        return scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.offset < $1.offset }.map(\.element)
    }
}

// MARK: - Prompt history

/// Up and Down through the messages sent in a session, like a shell. The text being written is
/// kept aside and comes back after the newest entry.
struct ComposerHistory: Equatable {
    /// Index into the entries while browsing; nil while editing the draft.
    private(set) var index: Int?
    private var stash = ""

    var isBrowsing: Bool { index != nil }

    /// The previous (older) entry, or nil when there is none.
    mutating func previous(in entries: [String], current: String) -> String? {
        guard !entries.isEmpty else { return nil }
        let next: Int
        if let index {
            guard index > 0 else { return nil }
            next = index - 1
        } else {
            stash = current
            next = entries.count - 1
        }
        index = next
        return entries[next]
    }

    /// The next (newer) entry, then the stashed draft; nil when not browsing.
    mutating func next(in entries: [String]) -> String? {
        guard let index else { return nil }
        if index + 1 < entries.count {
            self.index = index + 1
            return entries[index + 1]
        }
        self.index = nil
        return stash
    }

    /// Back to editing (the user typed, or sent).
    mutating func reset() {
        index = nil
        stash = ""
    }

    /// The entries to browse: the user's messages in the transcript, then any sent from here
    /// that have not come back yet, without repeating the same message twice in a row.
    static func entries(transcript: [String], sent: [String]) -> [String] {
        var result: [String] = []
        let pending = sent.filter { !transcript.suffix(sent.count + 5).contains($0) }
        for text in transcript + pending {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, result.last != trimmed else { continue }
            result.append(trimmed)
        }
        return result
    }
}

// MARK: - Attachments

/// What an attachment is, from its file name.
struct ComposerFileKind: Equatable {
    var kind: LocalAttachmentKind
    var mime: String?

    static func classify(_ url: URL) -> ComposerFileKind {
        if url.hasDirectoryPath { return ComposerFileKind(kind: .file, mime: nil) }
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return ComposerFileKind(kind: .file, mime: nil) }
        if type.conforms(to: .pdf) { return ComposerFileKind(kind: .pdf, mime: "application/pdf") }
        if type.conforms(to: .image) { return ComposerFileKind(kind: .image, mime: type.preferredMIMEType) }
        return ComposerFileKind(kind: .file, mime: type.preferredMIMEType)
    }

    /// True when an image can go as it is: a type the model reads, small enough, not too large in pixels.
    static func imageIsSendableAsIs(mime: String?, bytes: UInt64, longSide: Int) -> Bool {
        guard let mime, LocalAttachment.imageMimes.contains(mime) else { return false }
        return bytes <= ComposerImageRules.keepOriginalBytes && longSide <= ComposerImageRules.maxLongSide
    }
}

enum ComposerImageRules {
    /// Images are scaled so their long side is at most this many pixels.
    static let maxLongSide = 2048
    /// A PNG (screenshots, transparency) is kept as PNG when it stays under this; else it becomes JPEG.
    static let maxPNGBytes = 2 * 1024 * 1024
    /// An image file in a sendable format is passed as it is when it is this small and not too large.
    static let keepOriginalBytes: UInt64 = 5 * 1024 * 1024
    static let jpegQuality = 0.85
}

/// Why a set of attachments cannot be sent, as a sentence for the composer.
enum ComposerAttachmentLimits {
    /// How many of `incoming` fit next to `existing` attachments.
    static func accepted(existing: Int, incoming: Int) -> Int {
        max(0, min(incoming, LocalAttachment.maxCount - existing))
    }

    /// The error for an image or PDF of `bytes`, or nil when it is within the limit.
    static func sizeError(name: String, kind: LocalAttachmentKind, bytes: UInt64) -> String? {
        guard kind == .image || kind == .pdf, bytes > LocalAttachment.maxInlineBytes else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return String(localized: "\(name) is \(size); images and PDFs can be at most 10 MB.")
    }

    static var tooManyError: String {
        String(localized: "A message can have at most \(LocalAttachment.maxCount) attachments.")
    }
}
#endif
