import SwiftUI

/// Personal API keys: list, create (the key is shown once) and delete.
struct APIKeysView: View {
    @Environment(AppEnvironment.self) private var environment

    @State private var state: LoadingState<[APIKey]> = .idle
    @State private var showCreate = false
    @State private var newName = ""
    @State private var created: CreatedAPIKey?
    @State private var pendingDelete: APIKey?
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            switch state {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            case .failed(let error):
                ErrorStateView(error: error) { Task { await load(force: true) } }
                    .listRowBackground(Color.clear)
            case .loaded(let keys):
                if keys.isEmpty {
                    ContentUnavailableView {
                        Label("No API Keys", systemImage: "key")
                    } description: {
                        Text("Create a key to use D1V from the CLI, scripts or other tools.")
                    } actions: {
                        Button("Create API Key") { startCreate() }
                            .buttonStyle(.borderedProminent)
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(keys) { key in
                            row(key)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) { pendingDelete = key } label: { Label("Delete", systemImage: "trash") }
                                }
                                .contextMenu {
                                    Button(role: .destructive) { pendingDelete = key } label: { Label("Delete", systemImage: "trash") }
                                }
                        }
                    } footer: {
                        Text("Keys give full access to your account. Delete any key you no longer use.")
                    }
                }
            }
        }
        .platformGroupedListStyle()
        .navigationTitle("API Keys")
        .inlineNavigationTitle()
        .refreshableOnCommand { await load(force: true) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: startCreate) {
                    Label("Create API Key", systemImage: "plus")
                }
                .disabled(isWorking)
            }
        }
        #if os(macOS)
        .safeAreaInset(edge: .bottom) {
            // The Settings window has no toolbar, so the action is repeated here.
            HStack {
                Spacer()
                Button("Create API Key…", action: startCreate).disabled(isWorking)
            }
            .padding(DS.Spacing.m)
        }
        #endif
        .task { await load(force: false) }
        .alert("New API Key", isPresented: $showCreate) {
            TextField("Name", text: $newName)
            Button("Create") { create() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Give the key a name that tells you where it's used.")
        }
        .sheet(item: $created) { created in
            CreatedKeySheet(created: created)
        }
        .confirmationDialog(
            Text("Delete “\(pendingDelete?.name ?? "")”?"),
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { key in
            Button("Delete Key", role: .destructive) { delete(key) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Anything using this key stops working right away. This can't be undone.")
        }
        .errorAlert("Something Went Wrong", message: $errorMessage)
    }

    private func row(_ key: APIKey) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(verbatim: key.name)
                    .font(.body.weight(.medium))
                if key.isRevoked {
                    StatusPill("Revoked", tone: .neutral)
                } else if let app = key.originAppName, !app.isEmpty {
                    StatusPill(verbatim: app, systemImage: "app.badge", tone: .info)
                }
            }
            Text(verbatim: key.keyPrefix + "••••••••")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                if let created = key.createdDate {
                    Text("Created \(PlanFormat.day(created))")
                }
                if let used = key.lastUsedDate {
                    Text(verbatim: "·").accessibilityHidden(true)
                    Text("Last used \(used.formatted(.relative(presentation: .named)))")
                } else {
                    Text(verbatim: "·").accessibilityHidden(true)
                    Text("Never used")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func startCreate() {
        newName = ""
        showCreate = true
    }

    private func load(force: Bool) async {
        #if DEBUG
        if DemoRoute.current == "apikeys-new", DemoRoute.once("apikeys-new") {
            newName = "Demo key"
            create()
        }
        #endif
        if !force, state.value != nil { return }
        if state.value == nil { state = .loading }
        do {
            state = .loaded(try await environment.account.apiKeys())
        } catch {
            let apiError = error.asAPIError
            if !apiError.isCancelled, state.value == nil { state = .failed(apiError) }
        }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                created = try await environment.account.createAPIKey(name: name)
                await load(force: true)
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }

    private func delete(_ key: APIKey) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await environment.account.deleteAPIKey(key)
                state = .loaded((state.value ?? []).filter { $0.id != key.id })
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
                await load(force: true)
            }
        }
    }
}

extension CreatedAPIKey: Identifiable {
    public var id: Int { item.id }
}

/// Shows a newly created key. This is the only time the full key can be copied.
private struct CreatedKeySheet: View {
    let created: CreatedAPIKey

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(verbatim: created.apiKey)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        Pasteboard.copy(created.apiKey)
                        Haptics.success()
                        copied = true
                    } label: {
                        if copied {
                            Label("Copied", systemImage: "checkmark")
                        } else {
                            Label("Copy Key", systemImage: "doc.on.doc")
                        }
                    }
                } header: {
                    Text(verbatim: created.item.name)
                } footer: {
                    Text("Copy this key now and keep it somewhere safe. You won't be able to see it again.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("API Key Created")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .interactiveDismissDisabled(!copied)
        #if os(macOS)
        .frame(width: 460, height: 260)
        #endif
    }
}

/// GitHub connection: status, connect in the browser, disconnect.
struct GitHubConnectionView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var state: LoadingState<GitHubConnection> = .idle
    @State private var isWorking = false
    @State private var awaitingReturn = false
    @State private var confirmDisconnect = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            switch state {
            case .idle, .loading:
                Section { ProgressView().frame(maxWidth: .infinity) }
            case .failed(let error):
                Section { ErrorStateView(error: error) { Task { await load() } } }
            case .loaded(let connection):
                Section {
                    HStack(spacing: DS.Spacing.m) {
                        UserAvatar(url: connection.avatarURL ?? "", name: connection.login ?? "G", size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "GitHub").font(.headline)
                            if let login = connection.login, !login.isEmpty, connection.connected {
                                Text(verbatim: "@" + login)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: DS.Spacing.s)
                        switch connection.state {
                        case .connected: StatusPill("Connected", systemImage: "checkmark", tone: .success)
                        case .needsReconnect: StatusPill("Reconnect needed", systemImage: "exclamationmark.triangle", tone: .warning)
                        case .notConnected: StatusPill("Not connected", tone: .neutral)
                        }
                    }
                    .padding(.vertical, DS.Spacing.xs)
                    .accessibilityElement(children: .combine)
                } footer: {
                    if !connection.configured {
                        Text("GitHub isn't available on this server.")
                    } else {
                        Text("Connect GitHub to import repositories and push your projects' code.")
                    }
                }

                if connection.configured {
                    Section {
                        switch connection.state {
                        case .connected:
                            Button("Disconnect GitHub", role: .destructive) { confirmDisconnect = true }
                        case .needsReconnect:
                            Button("Reconnect GitHub") { connect() }
                            Button("Disconnect GitHub", role: .destructive) { confirmDisconnect = true }
                        case .notConnected:
                            Button("Connect GitHub") { connect() }
                        }
                    } footer: {
                        if awaitingReturn {
                            Text("Finish connecting in your browser, then come back here.")
                        }
                    }
                    .disabled(isWorking)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Connected Accounts")
        .inlineNavigationTitle()
        .refreshableOnCommand { await load() }
        .task { await load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, awaitingReturn {
                awaitingReturn = false
                Task { await load() }
            }
        }
        .confirmationDialog("Disconnect GitHub?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { disconnect() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Projects keep their code, but D1V can no longer import from or push to your repositories.")
        }
        .errorAlert("Something Went Wrong", message: $errorMessage)
    }

    private func load() async {
        if state.value == nil { state = .loading }
        do {
            state = .loaded(try await environment.account.gitHubConnection())
        } catch {
            let apiError = error.asAPIError
            if !apiError.isCancelled, state.value == nil { state = .failed(apiError) }
        }
    }

    private func connect() {
        run {
            openURL(try await environment.account.gitHubConnectURL())
            awaitingReturn = true
        }
    }

    private func disconnect() {
        run {
            try await environment.account.disconnectGitHub()
            await load()
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await work()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}

/// The user's invite code, a share link and the people who joined with it.
struct InvitesView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AuthStore.self) private var auth

    @State private var state: LoadingState<[User]> = .idle
    @State private var copied = false

    private var code: String { auth.user?.inviteCode ?? "" }

    var body: some View {
        Form {
            if !code.isEmpty {
                Section {
                    LabeledContent("Invite code") {
                        Text(verbatim: code)
                            .font(.body.monospaced().weight(.semibold))
                            .textSelection(.enabled)
                    }
                    Button {
                        Pasteboard.copy(code)
                        Haptics.success()
                        copied = true
                    } label: {
                        if copied {
                            Label("Copied", systemImage: "checkmark")
                        } else {
                            Label("Copy Code", systemImage: "doc.on.doc")
                        }
                    }
                    ShareLink(item: AppLinks.invite(code: code)) {
                        Label("Share Invite Link", systemImage: "square.and.arrow.up")
                    }
                } footer: {
                    Text("People who sign up with your code or link are added to your invites.")
                }
            }

            Section {
                switch state {
                case .idle, .loading:
                    ProgressView().frame(maxWidth: .infinity)
                case .failed(let error):
                    ErrorStateView(error: error) { Task { await load(force: true) } }
                case .loaded(let people):
                    if people.isEmpty {
                        ContentUnavailableView {
                            Label("No Invites Yet", systemImage: "person.badge.plus")
                        } description: {
                            Text("Share your code to invite someone to D1V.")
                        }
                    } else {
                        ForEach(people) { person in
                            HStack(spacing: DS.Spacing.m) {
                                UserAvatar(url: person.picture, name: person.displayName, size: 32)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: person.displayName)
                                    if let email = person.email, !email.isEmpty, email != person.displayName {
                                        Text(verbatim: email)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            } header: {
                if let people = state.value, !people.isEmpty {
                    Text("\(people.count) people joined")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Invites")
        .inlineNavigationTitle()
        .refreshableOnCommand { await load(force: true) }
        .task { await load(force: false) }
    }

    private func load(force: Bool) async {
        if !force, state.value != nil { return }
        if state.value == nil { state = .loading }
        do {
            state = .loaded(try await environment.account.invitees())
        } catch {
            let apiError = error.asAPIError
            if !apiError.isCancelled, state.value == nil { state = .failed(apiError) }
        }
    }
}
