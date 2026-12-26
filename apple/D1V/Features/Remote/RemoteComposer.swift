#if os(iOS)
import SwiftUI

/// The message field, the model and permission chips, and send or stop.
struct RemoteComposer: View {
    let session: RemoteComputerSession
    let sessionId: LocalSessionID
    /// Bumped to put the cursor in the message field.
    var focusRequest = 0
    /// A message left: bring the end into view.
    let didSend: () -> Void

    @FocusState private var focused: Bool
    @State private var catalog: LocalModelsListResult?
    @State private var commands: [LocalCustomCommand] = []
    @State private var showsModels = false
    @State private var showsPermissions = false
    @State private var sending = false
    @State private var sends = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    private var store: LocalAgentStore { session.store }
    private var info: LocalSessionInfo? { store.session(sessionId) }
    private var choice: LocalModelChoice? { info.map { LocalModelChoice(provider: $0.provider, model: $0.model, effort: $0.effort) } }
    private var running: Bool { store.isWorking(sessionId) }

    private var draft: Binding<String> {
        Binding(get: { session.drafts[sessionId] }, set: { session.drafts[sessionId] = $0 })
    }

    var body: some View {
        let sendReason = session.reason(for: .send, in: sessionId)
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            if let query = RemoteSlash.query(draft.wrappedValue) { commandList(query) }
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                TextField(text: draft, prompt: Text("Message"), axis: .vertical) {
                    Text("Message")
                }
                .textFieldStyle(.plain)
                .lineLimit(typeSize.isAccessibilitySize ? 1...3 : 1...6)
                .focused($focused)
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.m))
                    : AnyLayout(HStackLayout(spacing: DS.Spacing.s))
                HStack(alignment: .bottom, spacing: DS.Spacing.s) {
                    // The Planning marker takes its own line rather than squeeze the others.
                    ViewThatFits(in: .horizontal) {
                        layout { chips; planningChip }
                        VStack(alignment: .leading, spacing: DS.Spacing.m) {
                            planningChip
                            layout { chips }
                        }
                    }
                    Spacer(minLength: 0)
                    buttons(sendReason)
                }
                // The controls stop growing before they crowd out the conversation.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 9)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            if let sendReason, session.isConnected {
                Label(sendReason, systemImage: "lock")
                    .labelStyle(RemoteTightLabelStyle())
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DS.Spacing.s)
            }
        }
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.s)
        .sensoryFeedback(.impact(weight: .light), trigger: sends)
        .onChange(of: focusRequest) { _, _ in focused = true }
        .task(id: session.isConnected) {
            guard session.isConnected, let cwd = info?.cwd else { return }
            catalog = try? await store.listModels(cwd: cwd)
            if session.may(.send) { commands = (try? await store.listCommands(cwd: cwd)) ?? [] }
        }
        .sheet(isPresented: $showsModels) {
            RemoteModelSheet(catalog: catalog, choice: choice,
                             disabledReason: session.reason(for: .changeSettings, in: sessionId)) {
                store.setModel($0, for: sessionId)
            }
        }
        .sheet(isPresented: $showsPermissions) {
            RemotePermissionSheet(current: info?.preset ?? .ask, computer: session.name,
                                  options: RemotePermissionOption.all { session.reason(forUsing: $0, in: sessionId) }) {
                store.setPreset($0, for: sessionId)
            }
        }
        #if DEBUG
        .task {
            switch RemoteDemoScreen.take(.composer) {
            case "models": showsModels = true
            case "permissions", "bypass": showsPermissions = true
            case "commands": session.drafts[sessionId] = "/"
            case "keyboard": focused = true
            default: break
            }
        }
        #endif
    }

    @ViewBuilder
    private var chips: some View {
        RemoteChip(symbol: "cpu", title: RemoteModels.title(choice, in: catalog)) { showsModels = true }
            .accessibilityLabel(Text("Model"))
            .accessibilityValue(Text(verbatim: RemoteModels.title(choice, in: catalog)))
        let preset = info?.preset ?? .ask
        RemoteChip(symbol: RemotePermissionOption.symbol(preset), title: RemotePermissionOption.title(preset),
                   tint: preset == .fullAccess ? .orange : .secondary) { showsPermissions = true }
            .accessibilityLabel(Text("Permission Mode"))
            .accessibilityValue(Text(verbatim: RemotePermissionOption.title(preset)))
    }

    @ViewBuilder
    private var planningChip: some View {
        if info?.plan == true {
            RemotePlanningChip {
                Task { await session.endPlanning(in: sessionId) }
            }
            .disabled(!session.may(.changeSettings, in: sessionId) || running)
        }
    }

    private func buttons(_ sendReason: String?) -> some View {
        let empty = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canSend = !empty && sendReason == nil && !sending
        return HStack(spacing: DS.Spacing.m) {
            if running {
                Button {
                    store.interrupt(sessionId)
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: 32, height: 32)
                        .background(Color.primary.opacity(0.85), in: Circle())
                        .expandedHitArea(6)
                }
                .buttonStyle(.plain)
                .disabled(!session.may(.interrupt, in: sessionId))
                .opacity(session.may(.interrupt, in: sessionId) ? 1 : 0.35)
                .keyboardShortcut(".", modifiers: .command)
                .accessibilityLabel(Text("Stop"))
            }
            if !running || !empty {
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(canSend ? Color.accentColor : Color.secondary.opacity(0.35), in: Circle())
                        .expandedHitArea(6)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel(Text("Send"))
                .accessibilityHint(Text(verbatim: sendReason ?? ""))
            }
        }
    }

    private func commandList(_ query: String) -> some View {
        let found = RemoteSlash.matches(commands, query: query)
        return Group {
            if !found.isEmpty {
                let rows = VStack(alignment: .leading, spacing: 0) {
                        ForEach(found) { command in
                            Button {
                                session.drafts[sessionId] = "/\(command.name) "
                                focused = true
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: "/\(command.name)").font(.body.monospaced())
                                    if !command.description.isEmpty {
                                        Text(verbatim: command.description).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal, 14)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if command.id != found.last?.id { Divider().padding(.leading, 14) }
                        }
                    }
                    .padding(.vertical, DS.Spacing.xs)
                RemoteCappedScroll(maxHeight: 220) { rows }
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("Commands"))
            }
        }
    }

    private func send() {
        guard session.may(.send, in: sessionId), !sending else { return }
        sending = true
        sends += 1
        let cwd = info?.cwd ?? ""
        Task {
            defer { sending = false }
            let failure = await session.drafts.submit(sessionId) { text in
                var message = text
                if let call = RemoteSlash.call(text, commands: commands) {
                    message = try await store.expandCommand(cwd: cwd, name: call.name, arguments: call.arguments)
                }
                didSend()
                try await store.sendMessage(message, to: sessionId)
            }
            if let failure { store.lastError = failure }
        }
    }
}
#endif
