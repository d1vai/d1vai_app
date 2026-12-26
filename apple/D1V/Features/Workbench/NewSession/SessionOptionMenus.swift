#if os(macOS)
import SwiftUI

/// Titles, symbols and one-line descriptions of the permission modes.
enum PermissionPresetStyle {
    static func title(_ preset: LocalPermissionPreset) -> String {
        switch preset {
        case .readOnly: return String(localized: "Read Only")
        case .ask: return String(localized: "Ask")
        case .acceptEdits: return String(localized: "Accept Edits")
        case .fullAccess: return String(localized: "Bypass Permissions")
        case .unknown: return String(localized: "Custom")
        }
    }

    static func detail(_ preset: LocalPermissionPreset) -> String {
        switch preset {
        case .readOnly: return String(localized: "Reads and searches; never edits files or runs commands that change things.")
        case .ask: return String(localized: "Asks before editing files or running commands.")
        case .acceptEdits: return String(localized: "Edits files without asking; asks before running commands.")
        case .fullAccess: return String(localized: "Edits files and runs commands without asking.")
        case .unknown: return String(localized: "A mode this app does not know.")
        }
    }

    static func systemImage(_ preset: LocalPermissionPreset) -> String {
        switch preset {
        case .readOnly: return "eye"
        case .ask: return "hand.raised"
        case .acceptEdits: return "pencil.line"
        case .fullAccess: return "exclamationmark.shield"
        case .unknown: return "questionmark.circle"
        }
    }
}

/// Permission mode menu of the New Session page and of a session's composer.
struct PermissionModeMenu: View {
    let preset: LocalPermissionPreset
    /// A local agent's running turn keeps the permissions it started with.
    var appliesNextTurn = false
    let planning: Bool
    let onPlan: () -> Void
    let onPick: (LocalPermissionPreset) -> Void

    var body: some View {
        SessionOptionMenu(title: PermissionPresetStyle.title(preset),
                          tint: preset == .fullAccess ? AnyShapeStyle(WorkbenchTheme.Status.waiting) : AnyShapeStyle(.secondary)) {
            ForEach(LocalPermissionPreset.offered, id: \.self) { option in
                Button {
                    onPick(option)
                } label: {
                    Label {
                        Text(verbatim: PermissionPresetStyle.title(option))
                        Text(verbatim: PermissionPresetStyle.detail(option))
                    } icon: {
                        Image(systemName: option == preset ? "checkmark" : PermissionPresetStyle.systemImage(option))
                    }
                }
                .accessibilityLabel(Text(verbatim: PermissionPresetStyle.title(option)))
                .accessibilityHint(Text(verbatim: PermissionPresetStyle.detail(option)))
                .accessibilityAddTraits(option == preset ? .isSelected : [])
            }
            Divider()
            Button(action: onPlan) {
                Label {
                    Text("Plan First")
                    Text("Reads and proposes a plan; works in the mode above once you approve it.")
                } icon: {
                    Image(systemName: planning ? "checkmark" : PlanStyle.symbol)
                }
            }
            .accessibilityAddTraits(planning ? .isSelected : [])
            if appliesNextTurn {
                Divider()
                Text("Changes apply from the next turn")
            }
        } icon: {
            Image(systemName: PermissionPresetStyle.systemImage(preset))
        }
        .help(Text(verbatim: PermissionPresetStyle.detail(preset)))
        .accessibilityLabel(Text("Permission Mode"))
        .accessibilityValue(Text(verbatim: PermissionPresetStyle.title(preset)))
    }
}

/// Model and effort menu: models grouped by provider (unavailable providers disabled, with the
/// reason), and an Effort submenu for models that support one. Without a catalogue (an older
/// daemon) it only shows the current model.
struct ModelEffortMenu: View {
    let catalog: LocalModelsListResult?
    let choice: LocalModelChoice?
    /// Shown when there is no catalogue or no choice yet.
    let fallbackModel: String?
    var onOpen: () -> Void = {}
    /// Reads which agents are signed in again, for the sign-in it shows instead of their models.
    var onNeedsUsage: () -> Void = {}
    let onPick: (LocalModelChoice) -> Void

    @State private var showing = false
    private let memory = ModelChoiceMemory()
    @Environment(\.openSettings) private var openSettings
    @Environment(\.isOnline) private var isOnline

    var body: some View {
        if let catalog, !catalog.providers.isEmpty {
            Button {
                showing = true
                onOpen()
                onNeedsUsage()
            } label: {
                SessionOptionLabel(title: title(catalog)) { Image(systemName: "cpu") }
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showing, arrowEdge: .top) {
                ModelBrowser(catalog: catalog, choice: choice, online: isOnline, agents: AgentUsageCenter.shared.providers) { provider, model in
                    showing = false
                    onPick(memory.pick(model, of: provider, current: choice?.effort))
                } signIn: { agent, login in
                    showing = false
                    AgentUsageCenter.shared.signIn(login, installing: !agent.isInstalled)
                    SettingsTabRequest.providers()
                    openSettings()
                } footer: {
                    HStack {
                        if currentModel(catalog)?.supportsEffort == true {
                            Picker("Effort", selection: effortBinding(catalog)) {
                                if choice?.effort == nil { Text("Default").tag(nil as LocalEffort?) }
                                ForEach(LocalEffort.offered, id: \.self) { effort in
                                    Text(verbatim: effort.title).tag(Optional(effort))
                                }
                            }.fixedSize()
                        }
                        Spacer()
                        Button {
                            showing = false
                            SettingsTabRequest.providers()
                            openSettings()
                        } label: { Label("Add Model Provider…", systemImage: "plus") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                    }.font(.callout).padding(.horizontal, 14).frame(height: 40)
                }
            }
            .help(Text("Model and effort"))
            .accessibilityLabel(Text("Model"))
            .accessibilityValue(Text(verbatim: title(catalog)))
        } else if let fallbackModel {
            SessionOptionLabel(title: fallbackModel, isMenu: false) { Image(systemName: "cpu") }
            .help(Text("Model"))
            .accessibilityLabel(Text("Model"))
            .accessibilityValue(Text(verbatim: fallbackModel))
        }
    }

    /// D1V's own models (PAI) are in the cloud: they cannot answer while offline. Provider
    /// profiles stay enabled, since they may be on this Mac or the local network.
    static func isUnreachable(_ provider: LocalModelProvider, isOnline: Bool) -> Bool {
        !isOnline && provider.kind == .pai
    }

    private func currentModel(_ catalog: LocalModelsListResult) -> LocalModelInfo? {
        guard let choice else { return nil }
        return catalog.provider(choice.provider)?.model(choice.model)
    }

    /// "kimi-k2.6 · Medium", or the model alone when it has no effort.
    private func title(_ catalog: LocalModelsListResult) -> String {
        guard let choice else { return fallbackModel ?? String(localized: "Default Model") }
        // A session that never chose a model runs on the daemon's default: name that one.
        guard !choice.model.isEmpty else {
            let fallback = catalog.default?.model ?? ""
            return fallback.isEmpty ? String(localized: "Default Model") : fallback
        }
        let name = currentModel(catalog)?.displayName ?? choice.model
        guard let effort = choice.effort, currentModel(catalog)?.supportsEffort == true else { return name }
        return "\(name) · \(effort.title)"
    }

    private func effortBinding(_ catalog: LocalModelsListResult) -> Binding<LocalEffort?> {
        Binding(get: { choice?.effort }, set: { effort in
            guard var next = choice, let effort else { return }
            next.effort = effort
            onPick(next)
        })
    }
}

struct ModelSearch {
    private let terms: [Substring]

    init(_ query: String) {
        terms = query.lowercased().split(whereSeparator: \.isWhitespace)
    }

    func matches(_ model: LocalModelInfo, of provider: LocalModelProvider) -> Bool {
        if terms.isEmpty { return true }
        let text = "\(provider.name) \(provider.id ?? "") \(model.displayName) \(model.id)".lowercased()
        return terms.allSatisfy { text.contains($0) }
    }
}

/// Route navigation through the field editor so that composing text keeps its own arrow keys.
private struct ModelSearchField: NSViewRepresentable {
    @Binding var query: String
    let focusRequest: Int
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ModelSearchField
        var lastRequest = -1
        init(_ parent: ModelSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { parent.query = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.insertNewline(_:)): parent.submit()
            case #selector(NSResponder.cancelOperation(_:)): parent.cancel()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = String(localized: "Search models and providers")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if field.stringValue != query && (field.currentEditor() as? NSTextView)?.hasMarkedText() != true { field.stringValue = query }
        if coordinator.lastRequest != focusRequest {
            coordinator.lastRequest = focusRequest
            DispatchQueue.main.async { [weak field] in
                if let field { field.window?.makeFirstResponder(field) }
            }
        }
    }
}

struct ModelBrowser<Footer: View>: View {
    let catalog: LocalModelsListResult
    let choice: LocalModelChoice?
    let online: Bool
    var agents: [AgentUsage] = []
    let pick: (LocalModelProvider, LocalModelInfo) -> Void
    var signIn: (AgentUsage, ProviderLogin) -> Void = { _, _ in }
    @ViewBuilder var footer: () -> Footer

    @State private var query = ""
    @State private var scope: Int?
    @State private var cursor = 0
    @State private var focusRequest = 0
    /// Agents whose models the user wants to see all the same.
    @State private var shown: Set<String> = []
    @Environment(\.dismiss) private var dismiss

    private struct Entry {
        let channel: Int
        let model: LocalModelInfo
        let enabled: Bool
        let current: Bool
    }

    private var results: [Entry] {
        let search = ModelSearch(query)
        return catalog.providers.enumerated().flatMap { index, provider -> [Entry] in
            guard scope == nil || scope == index, signedOut(provider) == nil else { return [] }
            let enabled = provider.available && !ModelEffortMenu.isUnreachable(provider, isOnline: online)
            return provider.models.compactMap { model in
                guard search.matches(model, of: provider) else { return nil }
                return Entry(channel: index, model: model, enabled: enabled,
                             current: choice?.provider == provider.id && choice?.model == model.id)
            }
        }
    }

    private func signedOut(_ provider: LocalModelProvider) -> AgentUsage? {
        shown.contains(provider.key) ? nil : AgentUsage.signedOut(provider, in: agents)
    }

    /// The agent to sign in to, when the picked channel is one that cannot answer yet.
    private var pendingSignIn: (agent: AgentUsage, login: ProviderLogin)? {
        guard let scope, catalog.providers.indices.contains(scope), let agent = signedOut(catalog.providers[scope]),
              let login = ProviderLogin(rawValue: agent.id) else { return nil }
        return (agent, login)
    }

    var body: some View {
        let rows = results
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                ModelSearchField(query: $query, focusRequest: focusRequest) { step in
                    var i = cursor + step
                    while rows.indices.contains(i) {
                        if rows[i].enabled { cursor = i; break }
                        i += step
                    }
                } submit: {
                    if rows.indices.contains(cursor) { choose(rows[cursor]) }
                } cancel: { dismiss() }
                .frame(maxWidth: .infinity)
                Text(verbatim: String(rows.count)).monospacedDigit().foregroundStyle(.tertiary)
                if !query.isEmpty {
                    Button { query = ""; focusRequest += 1 } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 14).frame(height: 44)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 3) {
                        channel(nil, String(localized: "All Models"), "square.grid.2x2")
                        ForEach(catalog.providers.indices, id: \.self) { i in
                            let p = catalog.providers[i]
                            channel(i, p.kind == .pai ? "D1V · PAI" : p.name, p.kind == .pai ? "cloud" : p.kind == .agent ? "terminal" : "server.rack")
                                .help(p.reason ?? p.name)
                        }
                    }.padding(6)
                }.frame(width: 161).background(.primary.opacity(0.035))
                Divider()
                VStack(spacing: 0) {
                    if let scope, catalog.providers.indices.contains(scope) {
                        let p = catalog.providers[scope]
                        if ModelEffortMenu.isUnreachable(p, isOnline: online) {
                            Text("Needs an internet connection").padding(8)
                        } else if !p.available {
                            Text(verbatim: p.reason ?? String(localized: "Unavailable")).padding(8)
                        } else if p.usesAccountDefault {
                            Text("Using your default D1V project").font(.caption).foregroundStyle(.secondary).padding(6)
                        }
                    }
                    if let pending = pendingSignIn {
                        signInPrompt(pending.agent, pending.login)
                    } else if rows.isEmpty {
                        Text("No matching models").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 2) {
                                    ForEach(rows.indices, id: \.self) { i in
                                        modelRow(rows[i], active: cursor == i).id(i)
                                    }
                                }.padding(6)
                            }
                            .onAppear { proxy.scrollTo(cursor, anchor: .center) }
                            .onChange(of: cursor) { _, i in proxy.scrollTo(i) }
                            .onChange(of: query) { _, _ in proxy.scrollTo(0, anchor: .top) }
                            .onChange(of: scope) { _, _ in proxy.scrollTo(0, anchor: .top) }
                        }
                    }
                }
            }.frame(height: 306)
            Divider()
            footer()
        }
        .frame(width: 488)
        .onAppear {
            focusRequest += 1
            // The session's own agent is signed out: that comes first.
            if let current = catalog.providers.firstIndex(where: { $0.id == choice?.provider }),
               signedOut(catalog.providers[current]) != nil { scope = current }
            cursor = rows.firstIndex(where: { $0.current && $0.enabled }) ?? rows.firstIndex(where: \.enabled) ?? 0
        }
        .onChange(of: query) { _, _ in cursor = rows.firstIndex(where: \.enabled) ?? 0 }
        .onChange(of: scope) { _, _ in cursor = rows.firstIndex(where: \.enabled) ?? 0 }
        .onChange(of: catalog) { _, _ in scope = nil; cursor = 0 }
    }

    @ViewBuilder
    private func channelIcon(_ index: Int?, fallback: String) -> some View {
        let id = index.flatMap { catalog.providers[$0].id }
        if let index, catalog.providers[index].kind == .pai {
            Image("BrandLogo").resizable().scaledToFit()
        } else {
        switch id {
        case let id? where id.hasPrefix("agent:"): AgentIcon(id: String(id.dropFirst("agent:".count)), fallback: fallback)
        default: Image(systemName: fallback)
        }
        }
    }

    /// In place of models that could not be used.
    private func signInPrompt(_ agent: AgentUsage, _ login: ProviderLogin) -> some View {
        // Signed in as far as its usage goes, yet its models did not come: offer a fresh login.
        let again = !agent.requiresSignIn && scope.map { AgentUsage.isUnlisted(catalog.providers[$0]) } == true
        return VStack(spacing: 0) {
            AgentIcon(id: agent.id).frame(width: 30, height: 30).accessibilityHidden(true)
            Text(again ? "Couldn’t get the \(agent.name) models" : "Sign in to use \(agent.name)")
                .font(.headline).padding(.top, 12)
            Text(again ? "Sign in again to list them." : "Its models appear here once you are signed in.")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 4)
            Button { signIn(agent, login) } label: {
                Text(!agent.isInstalled ? "Install and Sign In" : again ? "Sign In Again" : agent.signInTitle).frame(minWidth: 96)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 16)
            // It may have a key D1V does not know about.
            Button(again ? "Use its default model" : "Show its models anyway") {
                if let scope { shown.insert(catalog.providers[scope].key) }
            }
            .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).padding(.top, 12)
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func channel(_ index: Int?, _ name: String, _ symbol: String) -> some View {
        Button {
            scope = index
            focusRequest += 1
        } label: {
            HStack(spacing: 7) {
                channelIcon(index, fallback: symbol).frame(width: 17, height: 17).accessibilityHidden(true)
                Text(verbatim: name).lineLimit(1)
                if let index, signedOut(catalog.providers[index]) != nil {
                    Spacer(minLength: 0)
                    Image(systemName: "person.crop.circle.badge.exclamationmark").font(.caption).foregroundStyle(.tertiary)
                        .accessibilityLabel(Text("Signed out"))
                }
            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).frame(height: 31)
                .background(Color.primary.opacity(scope == index ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).hoverHighlight()
    }

    private func choose(_ row: Entry) {
        if row.enabled { pick(catalog.providers[row.channel], row.model) }
    }

    private func modelRow(_ row: Entry, active: Bool) -> some View {
        let provider = catalog.providers[row.channel]
        return Button { choose(row) } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.model.displayName).lineLimit(1).truncationMode(.middle)
                    if scope == nil {
                        Text(verbatim: provider.kind == .pai ? "D1V · PAI" : provider.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if row.model.free { Text("Free").font(.caption).foregroundStyle(.green) }
                if row.current { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }.padding(.horizontal, 9).frame(height: scope == nil ? 43 : 32)
                .background(Color.accentColor.opacity(active ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).hoverHighlight().disabled(!row.enabled)
            .help(row.enabled ? row.model.id : provider.reason ?? String(localized: "Unavailable"))
    }
}

/// What every option in the composer bars shows: icon, title and chevron, drawn here so that
/// they all match. The font comes from the bar.
struct SessionOptionLabel<Icon: View>: View {
    let title: String
    var tint = AnyShapeStyle(.secondary)
    var isMenu = true
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 5) {
            icon()
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
            if isMenu { Image(systemName: "chevron.down").font(.caption2) }
        }
        .foregroundStyle(tint)
        .contentShape(Rectangle())
    }
}

/// An option menu of the composer bars, looking like the model button: the system's borderless
/// menu style draws its own font, icon size and arrow, so this one is a plain button.
struct SessionOptionMenu<Content: View, Icon: View>: View {
    let title: String
    var tint = AnyShapeStyle(.secondary)
    @ViewBuilder let content: () -> Content
    @ViewBuilder let icon: () -> Icon

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Menu(content: content) { SessionOptionLabel(title: title, tint: tint, icon: icon) }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
    }
}

extension View {
    /// The confirmation shown the first time the user picks Bypass Permissions.
    func bypassPermissionsConfirmation(isPresented: Binding<Bool>, onConfirm: @escaping () -> Void) -> some View {
        alert(Text("Allow Bypass Permissions?"), isPresented: isPresented) {
            Button("Bypass Permissions", role: .destructive, action: onConfirm)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The agent will edit files, run commands and use tools without asking you first, with your user's access to this Mac. Only use it in folders you trust. You won't be asked again, and new sessions will start in this mode until you pick another.")
        }
    }
}

/// The model and permission menus of a running session's composer. Changes apply at once
/// (optimistically, rolled back if the daemon refuses); the daemon uses them from the next
/// model request or tool call, even while a turn runs.
struct SessionOptionControls: View {
    let store: LocalAgentStore
    let session: LocalSessionInfo

    @State private var confirmingBypass = false
    private var center: NewSessionCenter { .shared }

    var body: some View {
        HStack(spacing: 10) {
            ModelEffortMenu(catalog: center.catalog(for: session.cwd, store: store),
                            choice: LocalModelChoice(provider: session.provider, model: session.model, effort: session.effort),
                            fallbackModel: session.model,
                            onOpen: {
                // Also ask again for a list that did not come, say after a sign-in elsewhere.
                guard session.provider == "agent:codebuddy"
                    || center.catalog(for: session.cwd, store: store)?.providers.contains(where: AgentUsage.isUnlisted) == true
                else { return }
                Task { await center.loadCatalog(cwd: session.cwd, store: store, force: true) }
            }, onNeedsUsage: { Task { await AgentUsageCenter.shared.refresh(store) } }) { choice in
                ModelChoiceMemory().remember(choice)
                store.setModel(choice, for: session.id)
            }
            let plan = { ComposerCenter.shared.state(for: session.id, store: store).togglePlanning() }
            if session.plan { PlanChip(end: plan) }
            PermissionModeMenu(preset: session.preset,
                               appliesNextTurn: session.provider?.hasPrefix("agent:") == true
                                   && (session.state == .running || session.state == .waiting),
                               planning: session.plan, onPlan: plan) { preset in
                switch PermissionPresetMemory().choose(preset, forNewSession: false) {
                case .apply(let applied): store.setPreset(applied, for: session.id)
                case .confirmBypass: confirmingBypass = true
                }
            }
        }
        .font(WorkbenchTheme.Fonts.chip)
        .bypassPermissionsConfirmation(isPresented: $confirmingBypass) {
            PermissionPresetMemory().confirmBypass()
            center.draft.refreshDefaultPreset()
            store.setPreset(.fullAccess, for: session.id)
        }
        .task(id: "\(session.cwd)|\(store.connection.isConnected)|\(center.catalogRevision)") {
            await center.loadCatalog(cwd: session.cwd, store: store)
            // PAI is usable but only its default model came back: the daemon could not read
            // PAI's model list. Ask again until the full list arrives, instead of keeping the
            // one-model catalogue for the rest of the session.
            while !Task.isCancelled, store.connection.isConnected,
                  center.catalog(for: session.cwd, store: store)?.isPAIDefaultOnly == true {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, store.connection.isConnected else { return }
                await center.loadCatalog(cwd: session.cwd, store: store, force: true)
            }
        }
    }
}
#endif
