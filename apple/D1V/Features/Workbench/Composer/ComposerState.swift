#if os(macOS)
import AppKit
import Observation

/// One row of the composer's `/` or `@` menu.
struct ComposerMenuItem: Identifiable, Equatable {
    enum Action: Equatable {
        case builtin(ComposerBuiltin)
        case custom(LocalCustomCommand)
        case session(LocalSessionID, title: String)
        case file(LocalFileHit)
        case model(LocalModelChoice)
        case effort(LocalEffort)
        case preset(LocalPermissionPreset)
    }

    var id: String
    /// Header of the section the row belongs to; rows of one section are adjacent.
    var section: String
    var title: String
    var detail: String?
    var hint: String?
    var systemImage: String
    var isCurrent = false
    var isEnabled = true
    /// A model PAI offers free of charge: drawn with a "Free" tag.
    var isFree = false
    var action: Action
}

/// The open menu: its rows and the highlighted one.
struct ComposerMenu: Equatable {
    enum Mode: Equatable {
        case slash, mention
        /// Second-level lists of `/model`, `/effort` and `/mode`.
        case model, effort, mode
    }

    var mode: Mode
    var items: [ComposerMenuItem]
    var selection = 0
    /// File results are on their way.
    var isSearching = false
    /// A title above the rows for second-level lists.
    var title: String?

    var selectedItem: ComposerMenuItem? { items.indices.contains(selection) ? items[selection] : nil }

    /// Moves the highlight by `delta`, wrapping, skipping disabled rows.
    mutating func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        var next = selection
        for _ in items.indices {
            next = (next + delta + items.count) % items.count
            if items[next].isEnabled { break }
        }
        selection = next
    }

    /// Replaces the rows, keeping the highlighted row when it is still there.
    mutating func replaceItems(_ newItems: [ComposerMenuItem]) {
        let selectedId = selectedItem?.id
        items = newItems
        selection = selectedId.flatMap { id in newItems.firstIndex { $0.id == id } } ?? 0
        if let first = items.indices.first(where: { items[$0].isEnabled }), !(items.indices.contains(selection) && items[selection].isEnabled) {
            selection = first
        }
    }
}

/// A short line above the field after a command: what happened, and a session to open.
struct ComposerNotice: Equatable, Identifiable {
    let id = UUID()
    var text: String
    var sessionId: LocalSessionID?
    var systemImage = "checkmark.circle"
}

/// Which pane of the side panel a command asked for.
struct WorkbenchPaneRequest: Equatable {
    let sessionId: LocalSessionID
    let pane: WorkbenchInspector.Pane
    let nonce: Int
}

/// A composer without a session: the New Session page's first message. The page owns the
/// options `/model`, `/effort` and `/mode` change, and starting the session.
@MainActor
protocol ComposerDraftHost: AnyObject {
    /// The folder `@` searches and custom commands come from.
    var composerFolder: String? { get }
    var composerCatalog: LocalModelsListResult? { get }
    var composerChoice: LocalModelChoice? { get }
    var composerPreset: LocalPermissionPreset { get }
    /// The session starts by planning (`/plan`).
    var composerPlan: Bool { get set }
    func composerPick(_ choice: LocalModelChoice)
    func composerPick(_ preset: LocalPermissionPreset)
    /// ⇧⇥ in the field.
    func composerCyclePreset()
    /// The text or the attachments changed.
    func composerDraftChanged(_ state: ComposerSessionState)
    /// Return in the field, with a message to start the session with.
    func composerSubmit()
    /// A folder dropped on the field.
    func composerDroppedFolder(_ url: URL)
}

/// A draft made ready to send: custom command expanded, images encoded.
struct ComposerOutgoingMessage {
    var text: String
    /// What the user typed, when a custom command expanded to `text`.
    var typed: String?
    var attachments: [LocalAttachment]
    var mentions: [LocalMention]
}

/// What the composers share: one state per session (drafts survive switching sessions), what the
/// connected daemon supports, custom commands per folder, side panel requests and side chats.
@MainActor
@Observable
final class ComposerCenter {
    static let shared = ComposerCenter()

    @ObservationIgnored private var states: [LocalSessionID: ComposerSessionState] = [:]
    /// Methods the connected daemon answered with `method_not_found`.
    private(set) var unsupported: Set<String> = []
    /// Custom commands by folder.
    private(set) var commands: [String: [LocalCustomCommand]] = [:]
    /// The last pane a command asked the side panel to show.
    private(set) var paneRequest: WorkbenchPaneRequest?
    /// The side chat shown for a session.
    var sideSelection: [LocalSessionID: LocalSessionID] = [:]
    /// Sessions with a side question on its way.
    private(set) var openingSide: Set<LocalSessionID> = []
    /// Sessions whose Side Chat pane shows the field for a new side question ("New Side Chat").
    var composingSide: Set<LocalSessionID> = []
    /// Messages sent from the composer per session, for the prompt history.
    @ObservationIgnored var sent: [LocalSessionID: [String]] = [:]
    /// What the user typed (`/review src/`) for the text a custom command expanded to, per
    /// session, for this run of the app: the transcript and the prompt history show the typed form.
    @ObservationIgnored private var typedCommands: [LocalSessionID: [String: String]] = [:]
    /// The pasteboard `/copy` writes and Paste reads: the general one, or a private one in tests.
    @ObservationIgnored var pasteboard: NSPasteboard = .general
    /// Saves `/export`'s Markdown (text, suggested file name, window). Nil shows a Save panel.
    @ObservationIgnored var exportHandler: ((String, String, NSWindow?) -> Void)?

    @ObservationIgnored private var daemonVersion: String?
    @ObservationIgnored private var loadingCommands: [String: Task<Bool, Never>] = [:]
    @ObservationIgnored private var paneNonce = 0

    private init() {}

    func state(for sessionId: LocalSessionID, store: LocalAgentStore) -> ComposerSessionState {
        // A state belongs to one store (a second store, as in tests, starts afresh).
        if let state = states[sessionId], state.store === store { return state }
        let state = ComposerSessionState(sessionId: sessionId, store: store, center: self)
        states[sessionId] = state
        return state
    }

    /// The key of the New Session page's draft among the states (never a session's id).
    static let newSessionDraftId: LocalSessionID = "composer.new-session-draft"

    /// The composer of the New Session page, writing its options into `host`.
    func draftState(store: LocalAgentStore, host: ComposerDraftHost) -> ComposerSessionState {
        if let state = draftStates[ObjectIdentifier(store)] {
            if state.draftHost !== host { state.draftHost = host }
            return state
        }
        let state = ComposerSessionState(sessionId: Self.newSessionDraftId, store: store, center: self, font: .systemFont(ofSize: 16))
        state.draftHost = host
        draftStates[ObjectIdentifier(store)] = state
        return state
    }

    /// The New Session drafts, one per store (one in the app; tests make their own stores).
    @ObservationIgnored private var draftStates: [ObjectIdentifier: ComposerSessionState] = [:]

    /// The state of a session if one was made (tests, side chats).
    func existingState(for sessionId: LocalSessionID) -> ComposerSessionState? { states[sessionId] }

    // MARK: Custom commands as typed

    func rememberTyped(_ typed: String, expandedTo text: String, in sessionId: LocalSessionID) {
        typedCommands[sessionId, default: [:]][text.trimmingCharacters(in: .whitespacesAndNewlines)] = typed
    }

    /// The command the user typed for a message the app sent as its expansion, if any.
    func typedCommand(for text: String, in sessionId: LocalSessionID) -> String? {
        guard let typed = typedCommands[sessionId], !typed.isEmpty else { return nil }
        return typed[text.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    // MARK: Capabilities

    func noteConnection(_ state: LocalConnectionState) {
        guard case .connected(let version) = state, version != daemonVersion else { return }
        daemonVersion = version
        unsupported = []
        commands = [:]
    }

    func supports(_ method: String) -> Bool { !unsupported.contains(method) }

    /// Records a failed call: true when it failed because the daemon does not know the method.
    @discardableResult
    func noteFailure(_ error: Error, method: String) -> Bool {
        guard error.isMethodNotFound else { return false }
        unsupported.insert(method)
        return true
    }

    // MARK: Custom commands

    func customCommands(cwd: String) -> [LocalCustomCommand] { commands[cwd] ?? [] }

    /// Reads a folder's custom commands again (each time a `/` menu opens). Returns whether the list changed.
    /// A call while the folder's list is already being read waits for that read.
    @discardableResult
    func refreshCommands(cwd: String, store: LocalAgentStore) async -> Bool {
        noteConnection(store.connection)
        if let loading = loadingCommands[cwd] { return await loading.value }
        guard supports(LocalMethod.commandsList), store.connection.isConnected else { return false }
        let task = Task { [weak self] () -> Bool in
            do {
                let list = try await store.listCommands(cwd: cwd)
                guard let self, list != self.commands[cwd] else { return false }
                self.commands[cwd] = list
                return true
            } catch {
                self?.noteFailure(error, method: LocalMethod.commandsList)
                return false
            }
        }
        loadingCommands[cwd] = task
        defer { loadingCommands[cwd] = nil }
        return await task.value
    }

    // MARK: Side panel

    private(set) var providerLoginSession: LocalSessionID?

    /// Signs in to an agent in the Terminal tab of the session that needs it.
    func openLogin(_ login: ProviderLogin, installing: Bool, for sessionId: LocalSessionID) {
        providerLoginSession = sessionId
        AgentUsageCenter.shared.signIn(login, installing: installing)
        showPane(.terminal, for: sessionId)
    }

    func showPane(_ pane: WorkbenchInspector.Pane, for sessionId: LocalSessionID) {
        paneNonce += 1
        paneRequest = WorkbenchPaneRequest(sessionId: sessionId, pane: pane, nonce: paneNonce)
    }

    /// "New Side Chat": shows the Side Chat pane with a field for the first question.
    func startSideChat(for sessionId: LocalSessionID) {
        composingSide.insert(sessionId)
        showPane(.sideChat, for: sessionId)
    }

    func setOpeningSide(_ opening: Bool, for sessionId: LocalSessionID) {
        if opening { openingSide.insert(sessionId) } else { openingSide.remove(sessionId) }
    }
}

/// The composer of one session: the draft (text with mention chips, attachments), the open
/// menu, the prompt history and what the last command reported. Lives as long as the app, so a
/// draft survives switching sessions.
@MainActor
@Observable
final class ComposerSessionState {
    let sessionId: LocalSessionID
    @ObservationIgnored let store: LocalAgentStore
    @ObservationIgnored unowned let center: ComposerCenter
    /// The draft text. The text view edits it in place; it outlives the view.
    @ObservationIgnored let textStorage = NSTextStorage()
    @ObservationIgnored weak var textView: ComposerNSTextView?
    @ObservationIgnored let font: NSFont
    /// Set for the New Session page's composer, which has no session yet.
    @ObservationIgnored weak var draftHost: ComposerDraftHost?

    private(set) var isEmpty = true
    private(set) var attachments: [ComposerAttachment] = [] {
        didSet { draftHost?.composerDraftChanged(self) }
    }
    /// A problem to show under the field (a limit, a failed command).
    var error: String?
    var notice: ComposerNotice?
    /// How a message sent while a turn runs is delivered: Return steers, Cmd+Return queues.
    var delivery: LocalDelivery = .steer
    private(set) var menu: ComposerMenu?
    /// Height of the text, for the field's frame.
    private(set) var textHeight: CGFloat = 17
    var dropTargeted = false
    /// Waiting for images to finish encoding before sending.
    var isSending = false
    /// Bumped to put the focus in the field.
    private(set) var focusRequest = 0
    /// Bypass Permissions was picked from `/mode` and needs the user's confirmation.
    var confirmingBypass = false

    @ObservationIgnored private var tracker = ComposerTriggerTracker()
    @ObservationIgnored private var history = ComposerHistory()
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var commandsTask: Task<Void, Never>?
    @ObservationIgnored private var encodes: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    /// True while the composer replaces the text itself (history), so it is not taken as typing.
    @ObservationIgnored private var replacingText = false
    /// The last file results, kept while newer ones load (filtered to the new query).
    @ObservationIgnored private var fileHits: [LocalFileHit] = []

    init(sessionId: LocalSessionID, store: LocalAgentStore, center: ComposerCenter, font: NSFont = .systemFont(ofSize: WorkbenchTheme.Fonts.Size.body)) {
        self.sessionId = sessionId
        self.store = store
        self.center = center
        self.font = font
    }

    var session: LocalSessionInfo? { isDraft ? nil : store.session(sessionId) }

    /// True for the New Session page's composer.
    var isDraft: Bool { draftHost != nil }

    /// The folder of the session, or the one the New Session page has picked.
    var cwd: String? { draftHost?.composerFolder ?? session?.cwd }

    func typingAttributes(font: NSFont) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor.labelColor]
    }

    var hasPendingEncodes: Bool { attachments.contains { $0.state == .preparing } }

    /// Whether Send is possible now (encodes in progress still count: Send waits for them).
    var canSend: Bool {
        store.connection.isConnected && !isSending && (!isEmpty || !attachments.isEmpty)
            && !attachments.contains { if case .failed = $0.state { return true }; return false }
    }

    func requestFocus() { focusRequest += 1 }

    // MARK: Text

    /// The draft as it would be sent.
    var exported: ComposerTextExport.Result { ComposerTextExport.export(textStorage) }

    /// Replaces the whole draft. Not undoable; used for clearing after a send and restoring a draft.
    func setText(_ text: NSAttributedString) {
        replacingText = true
        defer { replacingText = false }
        if let textView, let storage = textView.textStorage {
            // Through the text view's change protocol, so Undo stays consistent.
            let all = NSRange(location: 0, length: storage.length)
            if textView.shouldChangeText(in: all, replacementString: text.string) {
                storage.replaceCharacters(in: all, with: text)
                textView.typingAttributes = typingAttributes(font: font)
                textView.setSelectedRange(NSRange(location: text.length, length: 0))
                textView.didChangeText()
            }
        } else {
            textStorage.setAttributedString(text)
            textChanged(isComposing: false)
        }
    }

    func setPlainText(_ text: String) {
        setText(NSAttributedString(string: text, attributes: typingAttributes(font: font)))
    }

    /// Takes a typed command off the front of the message, whose mentions stay.
    func removeCommand(_ command: String) {
        let range = (textStorage.string as NSString).range(of: command)
        if range.location != NSNotFound { replace(range, with: NSAttributedString()) }
    }

    /// Replaces `range` with `replacement` through the text view, so it can be undone.
    private func replace(_ range: NSRange, with replacement: NSAttributedString) {
        guard NSMaxRange(range) <= textStorage.length else { return }
        if let textView {
            textView.insertText(replacement, replacementRange: range)
            textView.typingAttributes = typingAttributes(font: font)
        } else {
            textStorage.replaceCharacters(in: range, with: replacement)
            textChanged(isComposing: false)
        }
    }

    fileprivate func textChanged(isComposing: Bool) {
        let empty = textStorage.length == 0
        if empty != isEmpty { isEmpty = empty }
        ComposerCommandToken.validate(textStorage)
        if !replacingText, !isComposing { history.reset() }
        updateTrigger(isComposing: isComposing)
        draftHost?.composerDraftChanged(self)
    }

    fileprivate func heightChanged(_ height: CGFloat) {
        if abs(height - textHeight) > 0.5 { textHeight = height }
    }

    private var selection: NSRange {
        textView?.selectedRange() ?? NSRange(location: textStorage.length, length: 0)
    }

    // MARK: Menus

    private func updateTrigger(isComposing: Bool) {
        let previous = tracker.current
        let trigger = tracker.update(text: textStorage.string as NSString, selection: selection, isComposing: isComposing)
        if isComposing { return }
        // A selection change after an edit reports the same trigger again: nothing to do.
        if trigger == previous, trigger != nil, menu != nil { return }
        guard let trigger else {
            // Second-level lists have no trigger; any edit closes them, like the menus.
            if menu != nil { closeMenu() }
            return
        }
        let reopened = previous?.location != trigger.location || previous?.kind != trigger.kind || menu == nil
        switch trigger.kind {
        case .slash: showSlashMenu(query: trigger.query, refreshCommands: reopened)
        case .mention: showMentionMenu(query: trigger.query)
        }
    }

    func closeMenu() {
        searchTask?.cancel()
        searchTask = nil
        if menu != nil { menu = nil }
    }

    /// Esc on an open menu.
    func dismissMenu() {
        tracker.dismiss()
        closeMenu()
    }

    func moveSelection(_ delta: Int) {
        menu?.move(delta)
    }

    func select(_ index: Int) {
        guard var menu, menu.items.indices.contains(index) else { return }
        menu.selection = index
        self.menu = menu
    }

    private func setMenu(mode: ComposerMenu.Mode, items: [ComposerMenuItem], isSearching: Bool = false, title: String? = nil) {
        if var menu, menu.mode == mode {
            menu.replaceItems(items)
            menu.isSearching = isSearching
            menu.title = title
            self.menu = menu
        } else {
            var menu = ComposerMenu(mode: mode, items: [], isSearching: isSearching, title: title)
            menu.replaceItems(items)
            self.menu = menu
        }
    }

    // MARK: `/` menu

    /// Built-in commands the connected daemon can run.
    private var availableBuiltins: [ComposerBuiltin] {
        // Before the session exists, only its options can change.
        if isDraft { return [.plan, .model, .effort, .mode] }
        return ComposerBuiltin.allCases.filter { builtin in
            switch builtin {
            case .btw: return center.supports(LocalMethod.sessionsSide)
            case .fork: return center.supports(LocalMethod.sessionsFork)
            case .compact: return center.supports(LocalMethod.sessionsCompact)
            default: return true
            }
        }
    }

    nonisolated static func slashItems(query: String, builtins: [ComposerBuiltin], custom: [LocalCustomCommand]) -> [ComposerMenuItem] {
        let builtinSection = String(localized: "Commands")
        let projectSection = String(localized: "Project Commands")
        let userSection = String(localized: "Your Commands")
        let ranked = ComposerFuzzy.rank(builtins, query: query) { [$0.name, $0.summary] }
        var items = ranked.map { builtin in
            ComposerMenuItem(id: "builtin:\(builtin.name)", section: builtinSection, title: "/" + builtin.name, detail: builtin.summary,
                             hint: builtin.argumentHint, systemImage: builtin.systemImage, action: .builtin(builtin))
        }
        let builtinNames = Set(builtins.map(\.name))
        // A custom command with a built-in's name never runs (the built-in wins): leave it out.
        let customs = ComposerFuzzy.rank(custom.filter { !builtinNames.contains($0.name) }, query: query) { [$0.name, $0.description] }
        for source in [LocalCustomCommand.Source.project, .user, .unknown] {
            for command in customs where command.source == source {
                items.append(ComposerMenuItem(id: "custom:\(command.name)", section: source == .project ? projectSection : userSection,
                                              title: "/" + command.name, detail: command.description.isEmpty ? nil : command.description,
                                              hint: command.argumentHint, systemImage: source == .project ? "folder" : "person", action: .custom(command)))
            }
        }
        return items
    }

    private func showSlashMenu(query: String, refreshCommands: Bool) {
        guard let cwd else { return }
        let items = Self.slashItems(query: query, builtins: availableBuiltins, custom: center.customCommands(cwd: cwd))
        if items.isEmpty { closeMenu() } else { setMenu(mode: .slash, items: items) }
        guard refreshCommands else { return }
        // Custom commands are cached per folder and read again each time the menu opens.
        commandsTask?.cancel()
        commandsTask = Task { [weak self] in
            // Shown again even when this call found the list unchanged: a read already under
            // way (from an earlier `/`) may have brought the commands this menu lacks.
            guard let self else { return }
            await self.center.refreshCommands(cwd: cwd, store: self.store)
            // Not when the menu was closed meanwhile (Esc).
            guard !Task.isCancelled, self.menu?.mode == .slash, let trigger = self.tracker.current, trigger.kind == .slash else { return }
            self.showSlashMenu(query: trigger.query, refreshCommands: false)
        }
    }

    // MARK: `@` menu

    /// Other sessions to mention: not this one, not side questions; the current folder's first.
    nonisolated static func sessionItems(query: String, sessions: [LocalSessionInfo], current: LocalSessionInfo?, limit: Int = 5) -> [ComposerMenuItem] {
        let section = String(localized: "Sessions")
        let candidates = sessions.filter { $0.id != current?.id && $0.sideOf == nil }
        let folder = current?.folder
        let ordered = candidates.filter { $0.folder == folder } + candidates.filter { $0.folder != folder }
        return ComposerFuzzy.rank(ordered, query: query) { [$0.title] }.prefix(limit).map { session in
            ComposerMenuItem(id: "session:\(session.id)", section: section, title: session.title,
                             detail: SessionSidebarModel.folderTitle(session.folder), systemImage: "bubble.left.and.bubble.right",
                             action: .session(session.id, title: session.title))
        }
    }

    nonisolated static func fileItems(_ hits: [LocalFileHit]) -> [ComposerMenuItem] {
        let section = String(localized: "Files")
        return hits.map { hit in
            ComposerMenuItem(id: "file:\(hit.path)", section: section, title: hit.isDirectory ? hit.name + "/" : hit.name,
                             detail: hit.parent.isEmpty ? nil : hit.parent, systemImage: hit.isDirectory ? "folder" : "doc",
                             action: .file(hit))
        }
    }

    /// File hits from an earlier query that still fit `query`, shown until the new results arrive.
    nonisolated static func carriedOver(_ hits: [LocalFileHit], query: String) -> [LocalFileHit] {
        if query.isEmpty { return hits.filter { !$0.path.dropLast($0.isDirectory ? 1 : 0).contains("/") } }
        if query.hasSuffix("/") { return hits.filter { $0.path.hasPrefix(query) && $0.path != query } }
        return ComposerFuzzy.rank(hits, query: query) { [$0.name, $0.path] }
    }

    private func showMentionMenu(query: String) {
        guard let cwd else { return }
        // A query naming a folder (`src/`) is a drill-down: sessions do not match it.
        let sessions = query.contains("/") ? [] : Self.sessionItems(query: query, sessions: store.sessions, current: session)
        let canSearch = center.supports(LocalMethod.filesSearch) && store.connection.isConnected
        fileHits = Self.carriedOver(fileHits, query: query)
        setMenu(mode: .mention, items: sessions + Self.fileItems(fileHits), isSearching: canSearch)
        searchTask?.cancel()
        guard canSearch else {
            if menu?.items.isEmpty == true { closeMenu() }
            return
        }
        searchTask = Task { [weak self] in
            // Debounced: fast typing sends one search, and a cancelled one never shows.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self else { return }
            do {
                let result = try await self.store.searchFiles(cwd: cwd, query: query)
                guard !Task.isCancelled, self.tracker.current?.kind == .mention, self.tracker.current?.query == query else { return }
                self.fileHits = result.items
                let sessions = query.contains("/") ? [] : Self.sessionItems(query: query, sessions: self.store.sessions, current: self.session)
                let items = sessions + Self.fileItems(result.items)
                if items.isEmpty { self.closeMenu() } else { self.setMenu(mode: .mention, items: items) }
            } catch {
                guard !Task.isCancelled else { return }
                self.center.noteFailure(error, method: LocalMethod.filesSearch)
                if var menu = self.menu, menu.mode == .mention {
                    menu.isSearching = false
                    self.menu = menu.items.isEmpty ? nil : menu
                }
            }
        }
    }

    // MARK: Second-level lists

    /// The model and effort of the session, or the ones the New Session page has picked.
    private var currentChoice: LocalModelChoice? {
        if let draftHost { return draftHost.composerChoice }
        guard let session else { return nil }
        return LocalModelChoice(provider: session.provider, model: session.model, effort: session.effort)
    }

    private var currentPreset: LocalPermissionPreset? { draftHost?.composerPreset ?? session?.preset }

    private var currentCatalog: LocalModelsListResult? {
        if let draftHost { return draftHost.composerCatalog }
        return session.flatMap { NewSessionCenter.shared.catalog(for: $0.cwd, store: store) }
    }

    func showOptionList(_ mode: ComposerMenu.Mode) {
        guard session != nil || isDraft else { return }
        let current = currentChoice
        tracker.reset()
        switch mode {
        case .model:
            let catalog = currentCatalog
            var items: [ComposerMenuItem] = []
            for provider in catalog?.providers ?? [] {
                for model in provider.models {
                    // Keeps the effort for a model that has one (medium when there was none); drops it otherwise.
                    let choice = ModelChoiceMemory.withEffort(LocalModelChoice(provider: provider.id, model: model.id, effort: current?.effort),
                                                              model: model, remembered: nil)
                    items.append(ComposerMenuItem(id: "model:\(provider.id ?? "")/\(model.id)", section: provider.name, title: model.displayName,
                                                  detail: provider.available ? nil : provider.reason, systemImage: "cpu",
                                                  isCurrent: current?.provider == provider.id && current?.model == model.id,
                                                  isEnabled: provider.available, isFree: model.free, action: .model(choice)))
                }
            }
            if items.isEmpty {
                error = String(localized: "The local agent did not list any models.")
                return
            }
            setMenu(mode: .model, items: items, title: String(localized: "Model"))
            if let current = items.firstIndex(where: \.isCurrent) { select(current) }
        case .effort:
            // Only models that take a reasoning effort offer one, as in the model menu.
            if let catalog = currentCatalog, let current,
               let model = catalog.provider(current.provider)?.model(current.model), !model.supportsEffort {
                error = String(localized: "\(model.displayName) has no reasoning effort to change.")
                return
            }
            let items = LocalEffort.offered.map { effort in
                ComposerMenuItem(id: "effort:\(effort.rawValue)", section: String(localized: "Effort"), title: effort.title,
                                 systemImage: "gauge.with.dots.needle.50percent", isCurrent: current?.effort == effort, action: .effort(effort))
            }
            setMenu(mode: .effort, items: items, title: String(localized: "Effort"))
            if let current = items.firstIndex(where: \.isCurrent) { select(current) }
        case .mode:
            let items = LocalPermissionPreset.offered.map { preset in
                ComposerMenuItem(id: "mode:\(preset.rawValue)", section: String(localized: "Permission Mode"), title: PermissionPresetStyle.title(preset),
                                 detail: PermissionPresetStyle.detail(preset), systemImage: PermissionPresetStyle.systemImage(preset),
                                 isCurrent: currentPreset == preset, action: .preset(preset))
            }
            setMenu(mode: .mode, items: items, title: String(localized: "Permission Mode"))
            if let current = items.firstIndex(where: \.isCurrent) { select(current) }
        case .slash, .mention:
            break
        }
        requestFocus()
    }

    // MARK: Accepting a row

    func acceptSelection() {
        guard let item = menu?.selectedItem, item.isEnabled else { return }
        accept(item)
    }

    func accept(_ item: ComposerMenuItem) {
        guard item.isEnabled else { return }
        let trigger = tracker.current
        switch item.action {
        case .builtin(let builtin):
            if builtin.takesArguments {
                replaceTrigger(trigger, withCommand: builtin.name)
                closeMenu()
            } else {
                replaceTrigger(trigger, with: "")
                closeMenu()
                run(builtin, arguments: "")
            }
        case .custom(let command):
            // On the New Session page the command is the first message: it runs on Send.
            if (command.argumentHint ?? "").isEmpty, !isDraft {
                replaceTrigger(trigger, with: "")
                closeMenu()
                runCustom(command, arguments: "", attachments: [], mentions: [])
            } else {
                replaceTrigger(trigger, withCommand: command.name)
                closeMenu()
            }
        case let .session(id, title):
            insertChip(.session(sessionId: id, title: title), display: title, replacing: trigger)
        case .file(let hit):
            if hit.isDirectory {
                // Drill into the folder: the menu stays open on its entries.
                replaceTrigger(trigger, with: "@" + hit.path)
            } else {
                insertChip(.file(path: hit.path), display: hit.name, replacing: trigger)
            }
        case .model(let choice):
            closeMenu()
            if let draftHost { return draftHost.composerPick(choice) }
            ModelChoiceMemory().remember(choice)
            store.setModel(choice, for: sessionId)
        case .effort(let effort):
            closeMenu()
            guard let current = currentChoice else { return }
            let choice = LocalModelChoice(provider: current.provider, model: current.model, effort: effort)
            if let draftHost { return draftHost.composerPick(choice) }
            store.setModel(choice, for: sessionId)
        case .preset(let preset):
            closeMenu()
            if let draftHost { return draftHost.composerPick(preset) }
            switch PermissionPresetMemory().choose(preset, forNewSession: false) {
            case .apply(let applied): store.setPreset(applied, for: sessionId)
            case .confirmBypass: confirmingBypass = true
            }
        }
        requestFocus()
    }

    /// Replaces the `/query` with the accepted command's tinted token.
    private func replaceTrigger(_ trigger: ComposerTrigger?, withCommand name: String) {
        guard let trigger else { return }
        replace(trigger.range, with: ComposerCommandToken.token(name, attributes: typingAttributes(font: font)))
    }

    private func replaceTrigger(_ trigger: ComposerTrigger?, with text: String) {
        guard let trigger else { return }
        replace(trigger.range, with: NSAttributedString(string: text, attributes: typingAttributes(font: font)))
    }

    private func insertChip(_ mention: LocalMention, display: String, replacing trigger: ComposerTrigger?) {
        guard let trigger else { return }
        closeMenu()
        replace(trigger.range, with: ComposerTextExport.chip(mention, display: display, attributes: typingAttributes(font: font)))
    }

    // MARK: History

    private var historyEntries: [String] {
        let transcript = store.userMessages(of: sessionId).map { center.typedCommand(for: $0, in: sessionId) ?? $0 }
        return ComposerHistory.entries(transcript: transcript, sent: center.sent[sessionId] ?? [])
    }

    /// Up at the first line: the previous message. Returns false when there is none.
    func recallPrevious() -> Bool {
        guard let text = history.previous(in: historyEntries, current: exported.text) else { return false }
        replacingText = true
        setPlainText(text)
        replacingText = false
        return true
    }

    /// Down at the last line while browsing: the next message, then the draft.
    func recallNext() -> Bool {
        guard history.isBrowsing, let text = history.next(in: historyEntries) else { return false }
        setPlainText(text)
        return true
    }

    // MARK: Notices

    func show(_ notice: ComposerNotice) {
        self.notice = notice
        noticeTask?.cancel()
        let id = notice.id
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, self?.notice?.id == id else { return }
            self?.notice = nil
        }
    }

    // MARK: Attachments

    var canAddAttachments: Bool { attachments.count < LocalAttachment.maxCount }

    /// Adds files (Open panel, paste, drop). Images are scaled and encoded in the background.
    func addFiles(_ urls: [URL], screenshot: Bool = false) {
        guard !urls.isEmpty else { return }
        let accepted = ComposerAttachmentLimits.accepted(existing: attachments.count, incoming: urls.count)
        error = accepted < urls.count ? ComposerAttachmentLimits.tooManyError : nil
        for url in urls.prefix(accepted) {
            let kind = ComposerFileKind.classify(url)
            let name = screenshot ? String(localized: "Screenshot.png") : url.lastPathComponent
            var attachment = ComposerAttachment(name: name, kind: kind.kind, mime: kind.mime, url: url, state: .preparing)
            if kind.kind == .file {
                attachment.state = .ready
                attachment.bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value
                attachments.append(attachment)
                continue
            }
            attachments.append(attachment)
            prepare(attachment.id, kind: kind.kind) {
                if kind.kind == .pdf {
                    let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
                    return (url, "application/pdf", bytes)
                }
                let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
                if let probe = ComposerImageEncoder.probe(url),
                   ComposerFileKind.imageIsSendableAsIs(mime: kind.mime, bytes: bytes, longSide: max(probe.width, probe.height)) {
                    return (url, kind.mime ?? "image/png", bytes)
                }
                let output = try ComposerImageEncoder.prepare(url: url)
                return (output.url, output.mime, output.bytes)
            }
        }
    }

    /// Adds pasted image data.
    func addImageData(_ data: Data) {
        guard canAddAttachments else {
            error = ComposerAttachmentLimits.tooManyError
            return
        }
        error = nil
        let attachment = ComposerAttachment(name: String(localized: "Pasted Image"), kind: .image, mime: "image/png",
                                            url: URL(fileURLWithPath: "/dev/null"), state: .preparing)
        attachments.append(attachment)
        prepare(attachment.id, kind: .image) {
            let output = try ComposerImageEncoder.prepare(data: data)
            return (output.url, output.mime, output.bytes)
        }
    }

    /// Adds a long paste as a text file attachment.
    func addLongText(_ text: String) {
        guard canAddAttachments else {
            error = ComposerAttachmentLimits.tooManyError
            return
        }
        do {
            let url = try ComposerOutbox.newFile(extension: "txt")
            try text.write(to: url, atomically: true, encoding: .utf8)
            attachments.append(ComposerAttachment(name: String(localized: "Pasted Text.txt"), kind: .file, mime: "text/plain", url: url,
                                                  bytes: UInt64(text.utf8.count), state: .ready, pastedText: text))
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Replaces the text of a pasted-text card (edited in its sheet); the file sent changes with it.
    func updatePastedText(_ id: UUID, to text: String) {
        guard let index = attachments.firstIndex(where: { $0.id == id }), attachments[index].pastedText != nil else { return }
        do {
            try text.write(to: attachments[index].url, atomically: true, encoding: .utf8)
            attachments[index].pastedText = text
            attachments[index].bytes = UInt64(text.utf8.count)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Runs `work` off the main thread and records its file, or the error.
    private func prepare(_ id: UUID, kind: LocalAttachmentKind, _ work: @escaping @Sendable () throws -> (URL, String, UInt64)) {
        let task = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Result { try work() } }.value
            guard let self, let index = self.attachments.firstIndex(where: { $0.id == id }) else { return }
            switch result {
            case .success(let (url, mime, bytes)):
                if let sizeError = ComposerAttachmentLimits.sizeError(name: self.attachments[index].name, kind: kind, bytes: bytes) {
                    self.attachments[index].state = .failed(sizeError)
                    self.error = sizeError
                } else {
                    self.attachments[index].url = url
                    self.attachments[index].mime = mime
                    self.attachments[index].bytes = bytes
                    self.attachments[index].state = .ready
                }
            case .failure:
                let message = String(localized: "\(self.attachments[index].name) could not be read as an image.")
                self.attachments[index].state = .failed(message)
                self.error = message
            }
            self.encodes[id] = nil
        }
        encodes[id] = task
    }

    func removeAttachment(_ id: UUID) {
        encodes.removeValue(forKey: id)?.cancel()
        attachments.removeAll { $0.id == id }
        if !attachments.contains(where: { if case .failed = $0.state { return true }; return false }) { error = nil }
    }

    /// Takes the pasteboard's files or image as attachments. False when it has neither.
    func acceptPasteboard(_ pasteboard: NSPasteboard) -> Bool {
        let urls = ComposerPasteboard.fileURLs(pasteboard)
        if !urls.isEmpty {
            addFiles(urls)
            return true
        }
        if let data = ComposerPasteboard.imageData(pasteboard) {
            addImageData(data)
            return true
        }
        return false
    }

    /// `screencapture -i` into the outbox; adds the picture unless the user cancelled.
    func takeScreenshot() {
        guard !ComposerSandbox.isSandboxed, canAddAttachments else { return }
        Task { [weak self] in
            let url = try? ComposerOutbox.newFile(extension: "png")
            guard let url else { return }
            let captured = await Task.detached(priority: .userInitiated) { () -> Bool in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = ["-i", "-x", url.path]
                do {
                    try process.run()
                    process.waitUntilExit()
                } catch {
                    return false
                }
                return FileManager.default.fileExists(atPath: url.path)
            }.value
            guard captured, let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.addFiles([url], screenshot: true)
            self.requestFocus()
        }
    }

    // MARK: Sending

    /// Cmd+Return: while a turn runs, the message waits until it ends.
    func submitQueued() {
        let usual = delivery
        delivery = .queue
        defer { delivery = usual }
        submit()
    }

    func submit() {
        closeMenu()
        guard store.connection.isConnected, !isSending else { return }
        let draft = exported
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let line = ComposerCommandLine.parse(text) {
            // On the New Session page, built-ins other than the options are sent as text.
            if let builtin = ComposerBuiltin(rawValue: line.name), !isDraft || availableBuiltins.contains(builtin) {
                guard availableBuiltins.contains(builtin) else {
                    error = String(localized: "The local agent on this Mac is too old for /\(builtin.name). Update D1V to use it.")
                    return
                }
                if builtin == .plan, !line.arguments.isEmpty || !attachments.isEmpty { return submitPlanning() }
                rememberSent(text)
                setPlainText("")
                run(builtin, arguments: line.arguments)
                return
            }
            if let session, !isDraft, let command = center.customCommands(cwd: session.cwd).first(where: { $0.name == line.name }) {
                let attachments = attachments
                if session.preset == .fullAccess { BypassSystemAccess.shared.offer() }
                rememberSent(text)
                clearDraft()
                runCustom(command, arguments: line.arguments, attachments: attachments, mentions: draft.mentions, typed: text)
                return
            }
        }
        guard !text.isEmpty || !attachments.isEmpty else { return }
        if let failed = attachments.first(where: { if case .failed = $0.state { return true }; return false }), case .failed(let message) = failed.state {
            error = message
            return
        }
        if !isDraft, session?.preset == .fullAccess { BypassSystemAccess.shared.offer() }
        // The New Session page starts the session (and its environment) first.
        if let draftHost { return draftHost.composerSubmit() }
        send(text: text, mentions: draft.mentions, restoring: NSAttributedString(attributedString: textStorage))
    }

    // MARK: The New Session page

    /// The draft made ready to start a session with: waits for images to be encoded, and expands
    /// a custom command (`/review src/`) of `cwd`. Throws with a message to show.
    func outgoingMessage(cwd: String) async throws -> ComposerOutgoingMessage {
        isSending = true
        defer { isSending = false }
        for task in Array(encodes.values) { await task.value }
        if let failed = attachments.first(where: { !$0.isReady }), case .failed(let message) = failed.state {
            throw ComposerDraftError(message: message)
        }
        let draft = exported
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var message = ComposerOutgoingMessage(text: text, attachments: attachments.filter(\.isReady).map(\.wire), mentions: draft.mentions)
        if let line = ComposerCommandLine.parse(text), ComposerBuiltin(rawValue: line.name) == nil {
            if center.customCommands(cwd: cwd).isEmpty { await center.refreshCommands(cwd: cwd, store: store) }
            if let command = center.customCommands(cwd: cwd).first(where: { $0.name == line.name }) {
                do {
                    message.text = try await store.expandCommand(cwd: cwd, name: command.name, arguments: line.arguments)
                    message.typed = text
                } catch {
                    if center.noteFailure(error, method: LocalMethod.commandsExpand) {
                        throw ComposerDraftError(message: String(localized: "The local agent on this Mac cannot run custom commands. Update D1V to use them."))
                    }
                    throw ComposerDraftError(message: LocalAgentStore.message(for: error))
                }
            }
        }
        return message
    }

    /// The session started with the draft: the transcript shows the typed command, Up recalls
    /// the message, and the field is cleared.
    func draftStarted(_ message: ComposerOutgoingMessage, in sessionId: LocalSessionID) {
        if let typed = message.typed { center.rememberTyped(typed, expandedTo: message.text, in: sessionId) }
        rememberSent(message.typed ?? message.text)
        clearDraft()
    }

    /// Takes over another composer's draft (the first message of a session that could not be sent).
    func adoptDraft(of other: ComposerSessionState) {
        setText(NSAttributedString(attributedString: other.textStorage))
        attachments = other.attachments
        other.clearDraft()
    }

    /// Empties the field and the attachments.
    func clear() {
        clearDraft()
    }

    /// Puts a cancelled pending message back into the field to edit ("Cancel and edit"). A draft
    /// the user has started stays: the message goes before it, a blank line between, as it was
    /// written first. Its files are added after the draft's own (as far as the limit allows), and a
    /// custom command comes back as typed. Undoable when the field is on screen.
    func restoreCancelled(_ item: LocalInboxEntry) {
        let text = center.typedCommand(for: item.text, in: sessionId) ?? item.text
        if !text.isEmpty {
            if isEmpty {
                setPlainText(text)
            } else {
                let restored = NSAttributedString(string: text + "\n\n", attributes: typingAttributes(font: font))
                replace(NSRange(location: 0, length: 0), with: restored)
                textView?.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            }
        }
        let files = item.attachments.map { URL(fileURLWithPath: $0.path) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        addFiles(files)
        requestFocus()
    }

    private func rememberSent(_ text: String) {
        center.sent[sessionId, default: []].append(text)
        history.reset()
    }

    private func clearDraft() {
        setPlainText("")
        attachments = []
        encodes.values.forEach { $0.cancel() }
        encodes = [:]
        error = nil
    }

    /// Sends the draft once every image is encoded; gives it back if the daemon refuses it.
    private func send(text: String, mentions: [LocalMention], restoring draft: NSAttributedString) {
        isSending = true
        let pending = Array(encodes.values)
        let delivery = delivery
        Task { [weak self] in
            for task in pending { await task.value }
            guard let self else { return }
            defer { self.isSending = false }
            let sending = self.attachments
            if let failed = sending.first(where: { !$0.isReady }), case .failed(let message) = failed.state {
                self.error = message
                return
            }
            self.rememberSent(text)
            self.setPlainText("")
            self.attachments = []
            self.error = nil
            let isRunning = self.isTurnRunning
            do {
                try await self.store.sendMessage(text, attachments: sending.map(\.wire), mentions: mentions, to: self.sessionId,
                                                 delivery: isRunning ? delivery : .queue)
            } catch {
                // Give the draft back unless the user has started a new one.
                if self.isEmpty, self.attachments.isEmpty {
                    self.setText(draft)
                    self.attachments = sending
                }
                self.error = LocalAgentStore.message(for: error)
            }
        }
    }

    var isTurnRunning: Bool {
        guard let session else { return false }
        return session.state == .running || session.state == .waiting || store.runningTurn(of: sessionId)
    }

    /// Expands a custom command and sends the result.
    func runCustom(_ command: LocalCustomCommand, arguments: String, attachments: [ComposerAttachment], mentions: [LocalMention],
                   typed: String? = nil) {
        guard let session else { return }
        let delivery = isTurnRunning ? delivery : .queue
        let typed = typed ?? "/\(command.name)" + (arguments.isEmpty ? "" : " \(arguments)")
        Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await self.store.expandCommand(cwd: session.cwd, name: command.name, arguments: arguments)
                self.center.rememberTyped(typed, expandedTo: text, in: self.sessionId)
                try await self.store.sendMessage(text, attachments: attachments.filter(\.isReady).map(\.wire), mentions: mentions,
                                                 to: self.sessionId, delivery: delivery)
            } catch {
                if self.center.noteFailure(error, method: LocalMethod.commandsExpand) {
                    self.error = String(localized: "The local agent on this Mac cannot run custom commands. Update D1V to use them.")
                } else {
                    self.error = LocalAgentStore.message(for: error)
                }
            }
        }
    }
}

// MARK: - Text view events

extension ComposerSessionState: ComposerTextViewHandler {
    func composerTextDidChange(_ textView: ComposerNSTextView, isComposing: Bool) {
        textChanged(isComposing: isComposing)
    }

    func composerSelectionDidChange(_ textView: ComposerNSTextView, isComposing: Bool) {
        guard !replacingText else { return }
        updateTrigger(isComposing: isComposing)
    }

    func composerHandle(_ command: ComposerKeyCommand, in textView: ComposerNSTextView) -> Bool {
        switch command {
        case .submit:
            if menu != nil {
                acceptSelection()
            } else {
                submit()
            }
            return true
        case .forceSubmit:
            submitQueued()
            return true
        case .up(let atBoundary):
            if menu != nil {
                moveSelection(-1)
                return true
            }
            return atBoundary && recallPrevious()
        case .down(let atBoundary):
            if menu != nil {
                moveSelection(1)
                return true
            }
            return atBoundary && recallNext()
        case .tab:
            if menu != nil {
                acceptSelection()
            } else {
                textView.window?.selectNextKeyView(nil)
            }
            return true
        case .backtab:
            // ⇧⇥ cycles the permission mode, as in Claude.
            if let draftHost {
                draftHost.composerCyclePreset()
                return true
            }
            guard let session else { return false }
            store.setPreset(session.preset.next(bypassAllowed: PermissionPresetMemory().bypassAccepted), for: sessionId)
            return true
        case .cancel:
            if menu != nil { dismissMenu() }
            // Esc never starts AppKit's word completion in the composer.
            return true
        }
    }

    func composerAccept(pasteboard: NSPasteboard, in textView: ComposerNSTextView, isDrop: Bool) -> Bool {
        // A folder dropped on the New Session page's field picks the folder.
        if isDrop, let draftHost, let folder = ComposerPasteboard.fileURLs(pasteboard).first(where: LocalSessionActions.isFolder) {
            draftHost.composerDroppedFolder(folder)
            return true
        }
        return acceptPasteboard(pasteboard)
    }

    func composerAcceptLongText(_ text: String, in textView: ComposerNSTextView) -> Bool {
        addLongText(text)
        return true
    }

    func composerDropTargeted(_ targeted: Bool) {
        if dropTargeted != targeted { dropTargeted = targeted }
    }

    func composerHeightDidChange(_ height: CGFloat) {
        heightChanged(height)
    }

    var composerPasteboard: NSPasteboard { center.pasteboard }
}

/// Why the New Session page's draft could not be made ready to send.
struct ComposerDraftError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension LocalAgentStore {
    /// Whether the session's transcript shows a running turn.
    func runningTurn(of sessionId: LocalSessionID) -> Bool {
        transcriptStates[sessionId]?.transcript.runningTurnId != nil
    }
}
#endif
