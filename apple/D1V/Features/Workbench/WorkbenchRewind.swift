#if os(macOS)
import SwiftUI

/// What the user is about to go back for: "Rewind" on a message, or saving an edited one.
enum RewindPurpose: Equatable {
    case rewind
    case edit
}

/// What the rewind confirmation offers and says, from what is known about files. Plain values, so
/// tests read exactly what the sheet shows.
struct RewindOptions: Equatable, Identifiable {
    enum Files: Equatable {
        case checking
        case known(LocalFileRestoreReport)
        /// The daemon predates restoring files: only the conversation can go back.
        case unsupported
        /// The check failed; nothing is known, so only the conversation is offered.
        case failed(String)
    }

    var purpose: RewindPurpose
    var files: Files

    /// The same while the files are filled in, so the open sheet updates in place.
    var id: RewindPurpose { purpose }

    /// The choices to show: an older daemon has one, so there is nothing to choose.
    var scopes: [LocalRewindScope] { files == .unsupported ? [.conversation] : LocalRewindScope.allCases }

    func isAvailable(_ scope: LocalRewindScope) -> Bool {
        guard scope.includesFiles else { return true }
        if case .known(let report) = files { return !report.files.isEmpty }
        return false
    }

    var report: LocalFileRestoreReport? {
        if case .known(let report) = files { return report }
        return nil
    }

    /// Why files cannot be chosen, or nil when they can.
    var filesUnavailable: String? {
        switch files {
        case .checking: return String(localized: "Checking which files can go back…")
        case .unsupported: return nil
        case .failed(let message): return String(localized: "Files could not be checked: \(message)")
        case .known(let report):
            guard report.files.isEmpty else { return nil }
            return report.skipped.isEmpty
                ? String(localized: "The agent's editing tools changed no files after this point.")
                : String(localized: "None of the files changed after this point can be restored.")
        }
    }

    static func title(_ scope: LocalRewindScope) -> String {
        switch scope {
        case .conversation: return String(localized: "Conversation only")
        case .files: return String(localized: "Files only")
        case .both: return String(localized: "Conversation and files")
        }
    }

    func detail(_ scope: LocalRewindScope) -> String {
        switch (scope, purpose) {
        case (.conversation, .rewind):
            return String(localized: "The conversation goes back to just before this message, and the message is put back in the message field. Files the agent changed stay as they are.")
        case (.conversation, .edit):
            return String(localized: "The conversation goes back to just before this message, and the edited message is sent. Files the agent changed stay as they are.")
        case (.files, .rewind):
            return String(localized: "Files go back to how they were before this message. The conversation stays as it is.")
        case (.files, .edit):
            return String(localized: "Files go back to how they were before this message. The conversation stays, and the edited text is sent as a new message.")
        case (.both, .rewind):
            return String(localized: "Both go back to just before this message, and the message is put back in the message field.")
        case (.both, .edit):
            return String(localized: "Both go back to just before this message, and the edited message is sent.")
        }
    }
}

/// The words for a file restore, planned or done.
enum FileRestoreText {
    /// "Restore 3 · Move 1 to the Trash · Leave 2 as they are", before anything happens.
    static func planned(_ report: LocalFileRestoreReport) -> String {
        var parts: [String] = []
        let restore = report.count(.restore), recreate = report.count(.recreate), delete = report.count(.delete)
        if restore > 0 { parts.append(String(localized: "Restore \(restore)")) }
        if recreate > 0 { parts.append(String(localized: "Recreate \(recreate)")) }
        if delete > 0 { parts.append(String(localized: "Move \(delete) to the Trash")) }
        if !report.skipped.isEmpty { parts.append(String(localized: "Leave \(report.skipped.count) as is")) }
        return parts.joined(separator: " · ")
    }

    static func done(_ report: LocalFileRestoreReport) -> String {
        var parts: [String] = []
        if !report.files.isEmpty || report.skipped.isEmpty { parts.append(String(localized: "\(report.files.count) files went back")) }
        if !report.skipped.isEmpty { parts.append(String(localized: "\(report.skipped.count) files left as they were")) }
        return parts.joined(separator: " · ")
    }

    static func action(_ action: LocalFileRestoreAction) -> String {
        switch action {
        case .restore: return String(localized: "Earlier content")
        case .delete: return String(localized: "Moved to the Trash")
        case .recreate: return String(localized: "Written again")
        case .unknown: return String(localized: "Changed")
        }
    }

    static func symbol(_ action: LocalFileRestoreAction) -> String {
        switch action {
        case .restore, .unknown: return "arrow.counterclockwise"
        case .delete: return "trash"
        case .recreate: return "doc.badge.plus"
        }
    }

    static func reason(_ skip: LocalFileSkip) -> String {
        switch skip.reason {
        case .changedSince: return String(localized: "Changed by something else since the agent last wrote it")
        case .changedBetween: return String(localized: "Also changed by something else between the agent's edits")
        case .splitTurn: return String(localized: "Changed both before and after this point in the same turn")
        case .contentMissing: return String(localized: "Its earlier content is no longer stored")
        case .outsideRoot: return String(localized: "Outside the session's folder")
        case .symlink: return String(localized: "The path now goes through a symbolic link")
        case .notAFile: return String(localized: "No longer a regular file")
        case .inUse: return String(localized: "Another session is changing it")
        case .failed: return skip.message ?? String(localized: "Could not be read or written")
        case .unknown: return String(localized: "Cannot be restored")
        }
    }

    /// What ran and left no record of the files it changed; nil when nothing did.
    static func unrecorded(_ report: LocalFileRestoreReport) -> String? {
        var parts: [String] = []
        if report.shellCommands > 0 { parts.append(String(localized: "\(report.shellCommands) shell commands")) }
        if report.backgroundTasks > 0 { parts.append(String(localized: "\(report.backgroundTasks) background commands")) }
        if report.otherTools > 0 { parts.append(String(localized: "\(report.otherTools) calls to other tools")) }
        guard !parts.isEmpty else { return nil }
        return String(localized: "Ran after this point: \(parts.formatted(.list(type: .and))). Files they changed are not recorded, so those changes stay.")
    }

    /// `path` as shown: relative to the session's folder when it is inside.
    static func shown(_ path: String, in folder: String?) -> String {
        guard let folder, !folder.isEmpty else { return path }
        // The daemon reports resolved paths; a session's folder may be written through a link.
        for root in [folder, (folder as NSString).resolvingSymlinksInPath, "/private" + folder] {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if path.hasPrefix(prefix) { return String(path.dropFirst(prefix.count)) }
        }
        return path
    }
}

/// The confirmation before going back to a message: what goes back, what happens to each file,
/// and what cannot be taken back.
struct RewindSheet: View {
    let options: RewindOptions
    let folder: String?
    let onConfirm: (LocalRewindScope) -> Void
    let onCancel: () -> Void

    @State private var scope: LocalRewindScope = .conversation

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rewind to before this message?")
                .font(.headline)
            if options.scopes.count > 1 {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(options.scopes, id: \.self) { choice($0) }
                }
            } else {
                Text(verbatim: options.detail(.conversation))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("This version of the local agent cannot restore files.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let unavailable = options.filesUnavailable {
                HStack(spacing: 6) {
                    if options.files == .checking { ProgressView().controlSize(.small) }
                    Text(verbatim: unavailable)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let report = options.report {
                FileRestoreList(report: report, folder: folder, summary: FileRestoreText.planned(report))
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Rewind") { onConfirm(scope) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!options.isAvailable(scope))
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func choice(_ value: LocalRewindScope) -> some View {
        let available = options.isAvailable(value)
        return Button {
            scope = value
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: scope == value ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(scope == value ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: RewindOptions.title(value))
                    Text(verbatim: options.detail(value))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .opacity(available ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!available)
        // Read in full: what stays as it is matters as much as the title.
        .accessibilityLabel(Text(verbatim: "\(RewindOptions.title(value)). \(options.detail(value))"))
        .accessibilityAddTraits(scope == value ? .isSelected : [])
    }
}

/// The files of a restore with what happens to each, those left alone with the reason, and the
/// notice about commands whose changes are not recorded.
struct FileRestoreList: View {
    let report: LocalFileRestoreReport
    let folder: String?
    let summary: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !report.files.isEmpty || !report.skipped.isEmpty {
                if !summary.isEmpty {
                    Text(verbatim: summary)
                        .font(.callout.weight(.medium))
                }
                let rows = LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(report.files, id: \.path) { file in
                        row(symbol: FileRestoreText.symbol(file.action), path: file.path, note: FileRestoreText.action(file.action))
                    }
                    ForEach(report.skipped, id: \.path) { skip in
                        row(symbol: "minus.circle", path: skip.path, note: FileRestoreText.reason(skip))
                    }
                }
                .padding(10)
                Group {
                    // A short list takes its own height; a long one scrolls.
                    if report.files.count + report.skipped.count <= 4 { rows } else { ScrollView { rows }.frame(height: 170) }
                }
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            if let notice = FileRestoreText.unrecorded(report) {
                Label {
                    Text(verbatim: notice).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(WorkbenchTheme.Status.waiting)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func row(symbol: String, path: String, note: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: FileRestoreText.shown(path, in: folder))
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(Text(verbatim: path))
                Text(verbatim: note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Files were taken back: one quiet line in the transcript; the files, the reasons and Undo fold
/// out on click.
struct FilesRestoredRow: View {
    let store: LocalAgentStore
    let sessionId: LocalSessionID
    let seq: UInt64
    let restored: LocalFilesRestored
    let canUndo: Bool

    @State private var expanded = false
    @State private var undoing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
                Button {
                    expanded.toggle()
                } label: {
                    Label { Text(verbatim: FileRestoreText.done(restored.report)) } icon: { Image(systemName: "arrow.counterclockwise") }
                        .font(WorkbenchTheme.Fonts.caption)
                }
                .buttonStyle(.ghost)
                .fixedSize()
                Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
            }
            if expanded {
                FileRestoreList(report: restored.report, folder: store.session(sessionId)?.cwd, summary: "")
                if canUndo, !restored.report.files.isEmpty {
                    Button("Undo File Restore", action: undo)
                        .controlSize(.small)
                        .disabled(undoing || store.isWorking(sessionId) || !store.connection.isConnected)
                        .help(Text("Puts the files back as they were just before. Files changed since then are left alone. The conversation stays as it is."))
                }
            }
        }
    }

    /// The restore is journaled like any change: going back to just before its event undoes it.
    private func undo() {
        guard !undoing, seq > 0 else { return }
        undoing = true
        Task {
            defer { undoing = false }
            do {
                try await store.rewindSession(sessionId, throughSeq: seq - 1, scope: .files)
            } catch {
                ComposerCenter.shared.state(for: sessionId, store: store).error = LocalAgentStore.message(for: error)
            }
        }
    }
}
#endif
