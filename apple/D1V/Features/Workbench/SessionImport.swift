#if os(macOS)
import SwiftUI

/// Importing conversations from other coding agents (Claude Code, Codex) into the local
/// workbench. The daemon reads their files and writes the last 20 messages of each as a
/// session that can continue; importing again adds only what is new since.
@MainActor
@Observable
final class SessionImportCenter {
    static let shared = SessionImportCenter()
    var isPresented = false

    /// Reading `~/.claude` and `~/.codex` needs the Developer ID build: the App Store build is
    /// sandboxed and its daemon cannot see them.
    static var isAvailable: Bool { AppDistribution.isDirect }
}

/// The entry point, in the sidebar's Sessions header and on the New Session page.
struct SessionImportButton: View {
    var showsTitle = false
    @State private var hovering = false

    var body: some View {
        if SessionImportCenter.isAvailable {
            Button {
                SessionImportCenter.shared.isPresented = true
            } label: {
                if showsTitle {
                    Label("Import Sessions", systemImage: "tray.and.arrow.down")
                        .labelStyle(.titleAndIcon)
                } else {
                    // Sized like the header text next to it, with a hover plate like the
                    // sidebar's own header buttons.
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(hovering ? .primary : .secondary)
                        .frame(width: 20, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(hovering ? 0.1 : 0))
                        )
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.borderless)
            .onHover { hovering = $0 }
            .help(Text("Import sessions from Claude Code or Codex"))
            .accessibilityLabel(Text("Import Sessions"))
        }
    }
}

/// Selection and progress of the import sheet.
@MainActor
@Observable
final class SessionImportModel {
    enum Phase: Equatable {
        case loading
        case ready
        case importing(done: Int, total: Int)
        case finished(SessionImportSummary)
    }

    var source: LocalImportSource = .claudeCode
    var candidates: [LocalImportSource: [LocalImportCandidate]] = [:]
    var failures: [LocalImportSource: String] = [:]
    var selected: Set<String> = []
    var query = ""
    var phase: Phase = .loading
    /// Conversations per call: progress moves while a long list imports.
    static let batch = 5

    /// The agents installed on this Mac: those with conversations to import (or that failed to list).
    var detected: [LocalImportSource] {
        LocalImportSource.allCases.filter { !(candidates[$0] ?? []).isEmpty || failures[$0] != nil }
    }

    var shown: [LocalImportCandidate] {
        let all = candidates[source] ?? []
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return all }
        return all.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.cwd.localizedCaseInsensitiveContains(query) }
    }

    /// Not imported yet, or imported with new messages since.
    var wanted: [LocalImportCandidate] { shown.filter(\.wantsImport) }
    var updates: Int { (candidates[source] ?? []).filter(\.hasNew).count }

    /// What "Import All" takes: everything new in every agent found, whichever tab is shown.
    var everythingNew: [(source: LocalImportSource, ids: [String])] {
        LocalImportSource.allCases.compactMap { source in
            let ids = (candidates[source] ?? []).filter(\.wantsImport).map(\.id)
            return ids.isEmpty ? nil : (source, ids)
        }
    }

    var everythingNewCount: Int { everythingNew.reduce(0) { $0 + $1.ids.count } }

    /// One agent's answer to the scan.
    private struct Scan: Sendable {
        let agent: LocalImportSource
        let found: [LocalImportCandidate]?
        let error: String?
        /// The daemon does not know this agent (an older one): nothing to list, nothing wrong.
        let unsupported: Bool
    }

    private static func scan(_ agent: LocalImportSource, client: LocalClient) async -> Scan {
        do {
            return Scan(agent: agent, found: try await client.scanImports(agent), error: nil, unsupported: false)
        } catch {
            var unsupported = false
            if case LocalClientError.rpc(let rpc) = error, rpc.code == .invalidParams || rpc.code == .notFound { unsupported = true }
            return Scan(agent: agent, found: nil, error: LocalAgentStore.message(for: error), unsupported: unsupported)
        }
    }

    func load(store: LocalAgentStore) async {
        phase = .loading
        let client = store.client
        // Every agent at once: only the ones that are installed answer with conversations.
        let scans = await withTaskGroup(of: Scan.self, returning: [Scan].self) { group in
            for agent in LocalImportSource.allCases {
                group.addTask { await Self.scan(agent, client: client) }
            }
            var all: [Scan] = []
            for await scan in group { all.append(scan) }
            return all
        }
        for scan in scans {
            candidates[scan.agent] = scan.found ?? []
            failures[scan.agent] = scan.found == nil && !scan.unsupported ? scan.error : nil
        }
        if (candidates[source] ?? []).isEmpty, let first = detected.first { source = first }
        // Conversations with something new are picked from the start.
        selected = Set((candidates[source] ?? []).filter(\.hasNew).map(\.id))
        phase = .ready
    }

    func switchSource(to source: LocalImportSource) {
        guard source != self.source else { return }
        self.source = source
        selected = Set((candidates[source] ?? []).filter(\.hasNew).map(\.id))
    }

    func toggle(_ candidate: LocalImportCandidate) {
        if selected.contains(candidate.id) { selected.remove(candidate.id) } else { selected.insert(candidate.id) }
    }

    /// Imports the selection of the agent shown.
    func run(store: LocalAgentStore) async {
        let ids = (candidates[source] ?? []).map(\.id).filter(selected.contains)
        guard !ids.isEmpty else { return }
        await run(store: store, plan: [(source, ids)])
    }

    /// Imports everything new from every agent found.
    func runAll(store: LocalAgentStore) async {
        let plan = everythingNew
        guard !plan.isEmpty else { return }
        await run(store: store, plan: plan)
    }

    /// Imports `plan`, a few conversations at a time, then lists again so the badges are current.
    private func run(store: LocalAgentStore, plan: [(source: LocalImportSource, ids: [String])]) async {
        let memory = ModelChoiceMemory()
        let choice = memory.lastProvider.flatMap { memory.last(forProvider: $0) }
        var summary = SessionImportSummary()
        let total = plan.reduce(0) { $0 + $1.ids.count }
        var done = 0
        phase = .importing(done: 0, total: total)
        for (source, ids) in plan {
            var start = 0
            while start < ids.count {
                let part = Array(ids[start..<min(start + Self.batch, ids.count)])
                do {
                    let outcomes = try await store.client.importSessions(
                        LocalSessionsImportParams(source: source, sourceIds: part, provider: choice?.provider,
                                                  model: choice?.model, effort: choice?.effort))
                    summary.add(outcomes)
                } catch {
                    summary.failed += part.count
                    summary.lastError = LocalAgentStore.message(for: error)
                }
                start += part.count
                done += part.count
                phase = .importing(done: done, total: total)
            }
        }
        await store.adoptImported(summary.sessions)
        selected = []
        phase = .finished(summary)
        for (source, _) in plan {
            if let candidates = try? await store.client.scanImports(source) { self.candidates[source] = candidates }
        }
    }
}

extension LocalAgentStore {
    /// Adds sessions an import created or changed to the sidebar, one by one like a fork: a
    /// whole reload while the sheet is up left the sidebar's outline blank.
    func adoptImported(_ ids: [LocalSessionID]) async {
        for id in ids {
            guard let session = try? await client.getSession(id).session else { continue }
            directory.upsert(session)
        }
        refreshDerived()
    }
}

struct SessionImportSummary: Equatable {
    var created = 0
    var updated = 0
    var unchanged = 0
    var failed = 0
    var newMessages = 0
    var lastError: String?
    var firstSession: LocalSessionID?
    /// Sessions created or updated, in order.
    var sessions: [LocalSessionID] = []

    mutating func add(_ outcomes: [LocalImportOutcome]) {
        for outcome in outcomes {
            switch outcome.status {
            case .created: created += 1
            case .updated: updated += 1
            case .unchanged: unchanged += 1
            case .failed, .unknown:
                failed += 1
                lastError = outcome.error ?? lastError
            }
            if outcome.status == .updated { newMessages += Int(outcome.messages) }
            if outcome.status == .created || outcome.status == .updated, let id = outcome.sessionId {
                if firstSession == nil { firstSession = id }
                sessions.append(id)
            }
        }
    }
}

struct SessionImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: LocalAgentStore
    @State private var model = SessionImportModel()

    private var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 620, height: 560)
        .task { await model.load(store: store) }
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Import Sessions")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button {
                    Task { await model.runAll(store: store) }
                } label: {
                    Label(model.everythingNewCount > 0 ? "Import All (\(model.everythingNewCount))" : "Import All", systemImage: "square.and.arrow.down.on.square")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.everythingNewCount == 0 || isBusy)
                .help(Text("Import every new conversation from every agent found on this Mac"))
            }
            sourceChips
            Text("The last 20 messages of each conversation, what you and the assistant wrote, become a D1V session you can continue. Importing again adds only what is new.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search titles and folders", text: $model.query)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.quaternary.opacity(0.6)))
                Button("Select New") { model.selected = Set(model.wanted.map(\.id)) }
                    .disabled(model.wanted.isEmpty || isBusy)
                    .help(Text("Conversations not imported yet, and those with new messages"))
                Button("Clear") { model.selected = [] }
                    .disabled(model.selected.isEmpty || isBusy)
            }
            .controlSize(.regular)
        }
        .padding(20)
    }

    /// The agents found on this Mac, each with how many conversations it has.
    private var sourceChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.detected, id: \.self) { source in
                    let selected = source == model.source
                    Button {
                        model.switchSource(to: source)
                    } label: {
                        HStack(spacing: 5) {
                            Text(verbatim: source.name)
                            Text(verbatim: "\((model.candidates[source] ?? []).count)")
                                .foregroundStyle(selected ? Color.white.opacity(0.75) : Color.secondary)
                        }
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.07)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }
                if model.phase == .loading {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if model.phase == .loading && (model.candidates[model.source] ?? []).isEmpty {
            VStack(spacing: 8) {
                ProgressView()
                Text("Looking for conversations on this Mac…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let failure = model.failures[model.source] {
            ContentUnavailableView {
                Label("Could Not List Conversations", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: failure)
            }
        } else if model.shown.isEmpty {
            ContentUnavailableView {
                Label(model.query.isEmpty ? "None Found" : "No Matches", systemImage: "tray")
            } description: {
                if model.query.isEmpty {
                    Text("\(model.source.name) has no conversations on this Mac.")
                }
            }
        } else {
            List {
                if model.updates > 0 && model.query.isEmpty {
                    Label("\(model.updates) imported conversations have new messages.", systemImage: "arrow.triangle.2.circlepath")
                        .font(.callout)
                        .foregroundStyle(Color.accentColor)
                        .listRowSeparator(.hidden)
                }
                ForEach(model.shown) { candidate in
                    SessionImportRow(candidate: candidate, home: home, selected: model.selected.contains(candidate.id)) {
                        model.toggle(candidate)
                    }
                    .disabled(isBusy)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            switch model.phase {
            case .importing(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .frame(width: 160)
                Text("Importing \(done) of \(total)…").foregroundStyle(.secondary)
            case .finished(let summary):
                Label {
                    Text(summaryText(summary))
                } icon: {
                    Image(systemName: summary.failed > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(summary.failed > 0 ? Color.orange : Color.green)
                }
                .help(Text(verbatim: summary.lastError ?? ""))
            default:
                if !model.selected.isEmpty {
                    Text("\(model.selected.count) selected").foregroundStyle(.secondary)
                }
            }
            Spacer()
            if case .finished(let summary) = model.phase, let first = summary.firstSession {
                Button("Open") {
                    store.selectedSessionId = first
                    dismiss()
                }
            }
            Button(isFinished ? "Done" : "Cancel") { dismiss() }
                .keyboardShortcut(isFinished ? .defaultAction : .cancelAction)
                .disabled(isBusy)
            if !isFinished || !model.selected.isEmpty {
                Button {
                    Task { await model.run(store: store) }
                } label: {
                    Text("Import")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.selected.isEmpty || isBusy)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var isBusy: Bool {
        if case .importing = model.phase { return true }
        return false
    }

    private var isFinished: Bool {
        if case .finished = model.phase { return true }
        return false
    }

    private func summaryText(_ summary: SessionImportSummary) -> String {
        var parts: [String] = []
        if summary.created > 0 { parts.append(String(localized: "\(summary.created) imported")) }
        if summary.updated > 0 { parts.append(String(localized: "\(summary.updated) updated with \(summary.newMessages) new messages")) }
        if summary.unchanged > 0 { parts.append(String(localized: "\(summary.unchanged) had nothing new")) }
        if summary.failed > 0 { parts.append(String(localized: "\(summary.failed) failed")) }
        return parts.isEmpty ? String(localized: "Nothing to import") : parts.joined(separator: String(localized: ", "))
    }
}

/// One conversation: a checkbox, its title, folder and age, and whether it was imported.
struct SessionImportRow: View {
    let candidate: LocalImportCandidate
    let home: String
    let selected: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: candidate.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    HStack(spacing: 4) {
                        Image(systemName: "folder").imageScale(.small)
                        Text(verbatim: folder)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                badge
                Text(Date(timeIntervalSince1970: TimeInterval(candidate.updatedAt) / 1000), format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(width: 92, alignment: .trailing)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var folder: String {
        candidate.cwd.hasPrefix(home) ? "~" + candidate.cwd.dropFirst(home.count) : candidate.cwd
    }

    @ViewBuilder private var badge: some View {
        if candidate.hasNew {
            Text("\(Int(candidate.newMessages ?? 0)) new")
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
        } else if candidate.isImported {
            Text("Imported")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(.quaternary.opacity(0.7)))
        }
    }
}
#endif
