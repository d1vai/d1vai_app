#if os(macOS)
import SwiftUI

/// The Side Chat pane: side questions asked with `/btw`, one tab each, with the selected one's
/// transcript (streaming) and a field for follow-ups. Closing a tab archives that side session.
struct SideChatPane: View {
    let store: LocalAgentStore
    let parent: LocalSessionInfo
    /// The last side chat was closed.
    let onEmpty: () -> Void

    private var center: ComposerCenter { .shared }

    var body: some View {
        let sides = store.directory.sideSessions(of: parent.id)
        let selected = sides.first { $0.id == center.sideSelection[parent.id] } ?? sides.last
        let opening = center.openingSide.contains(parent.id)
        let composing = center.composingSide.contains(parent.id)
        VStack(spacing: 0) {
            if !sides.isEmpty {
                tabs(sides, selected: composing ? nil : selected?.id)
                Divider()
            }
            if composing || (selected == nil && !opening) {
                NewSideChatField(store: store, parent: parent, canCancel: !sides.isEmpty || opening, takesFocus: composing)
            } else if let selected {
                SideChatSession(store: store, side: selected)
                    .id(selected.id)
            } else {
                VStack(spacing: DS.Spacing.s) {
                    ProgressView().controlSize(.small)
                    Text("Asking…")
                        .font(WorkbenchTheme.Fonts.caption)
                        .foregroundStyle(WorkbenchTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func tabs(_ sides: [LocalSessionInfo], selected: LocalSessionID?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(sides) { side in
                    let isSelected = side.id == selected
                    HStack(spacing: 4) {
                        Button {
                            center.sideSelection[parent.id] = side.id
                            center.composingSide.remove(parent.id)
                        } label: {
                            Text(verbatim: side.title)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? WorkbenchTheme.text : WorkbenchTheme.secondaryText)
                                .lineLimit(1)
                                .frame(maxWidth: 140)
                        }
                        .buttonStyle(.plain)
                        .help(Text(verbatim: side.title))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        Button {
                            close(side, remaining: sides.count - 1)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(WorkbenchTheme.tertiaryText)
                        }
                        .buttonStyle(.plain)
                        .help(Text("Close and archive this side chat"))
                        .accessibilityLabel(Text("Close \(side.title)"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(isSelected ? WorkbenchTheme.fill : .clear))
                }
                Button {
                    center.composingSide.insert(parent.id)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(WorkbenchTheme.secondaryText)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("New Side Chat"))
                .accessibilityLabel(Text("New Side Chat"))
            }
            .padding(.horizontal, DS.Spacing.s)
            .padding(.vertical, 6)
        }
    }

    private func close(_ side: LocalSessionInfo, remaining: Int) {
        if center.sideSelection[parent.id] == side.id { center.sideSelection[parent.id] = nil }
        // Hidden at once; the daemon's `session.changed` confirms the archive.
        store.directory.patch(side.id) { $0.state = .archived }
        store.refreshDerived()
        store.archive(side.id)
        if remaining == 0 { onEmpty() }
    }
}

/// The first question of a new side chat ("New Side Chat" in the side panel's + menu, or the
/// pane before any side chat): asked as `/btw` would.
private struct NewSideChatField: View {
    let store: LocalAgentStore
    let parent: LocalSessionInfo
    /// There is a side chat to go back to.
    let canCancel: Bool
    /// Asked for with "New Side Chat": the field takes the focus.
    let takesFocus: Bool

    @State private var text = ""
    @FocusState private var focused: Bool

    private var center: ComposerCenter { .shared }

    var body: some View {
        VStack(spacing: 0) {
            PaneEmptyState(systemImage: "bubble.left.and.text.bubble.right",
                           text: Text("Type /btw and a question to ask something on the side, without adding it to this session."))
            Spacer(minLength: 0)
            Divider()
            HStack(spacing: 6) {
                TextField("Ask a side question…", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(WorkbenchTheme.Fonts.caption)
                    .lineLimit(1...4)
                    .focused($focused)
                    .onSubmit(send)
                    .onExitCommand { if canCancel { center.composingSide.remove(parent.id) } }
                    .accessibilityLabel(Text("Side question"))
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(canSend ? WorkbenchTheme.accent : WorkbenchTheme.tertiaryText)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel(Text("Send"))
            }
            .padding(DS.Spacing.s)
        }
        .task(id: parent.id) {
            guard takesFocus else { return }
            // After the pane is in its window, so the field can take the focus.
            try? await Task.sleep(for: .milliseconds(50))
            focused = true
        }
    }

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.connection.isConnected
            && center.supports(LocalMethod.sessionsSide)
    }

    private func send() {
        guard canSend else { return }
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        center.composingSide.remove(parent.id)
        center.state(for: parent.id, store: store).askSide(question, in: parent)
    }
}

/// One side chat: its transcript and a follow-up field.
private struct SideChatSession: View {
    let store: LocalAgentStore
    let side: LocalSessionInfo

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            SideChatTranscript(store: store, side: side)
            Divider()
            HStack(spacing: 6) {
                TextField("Ask a follow-up…", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(WorkbenchTheme.Fonts.caption)
                    .lineLimit(1...4)
                    .focused($focused)
                    .onSubmit(send)
                    .accessibilityLabel(Text("Follow-up question"))
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(canSend ? WorkbenchTheme.accent : WorkbenchTheme.tertiaryText)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel(Text("Send"))
            }
            .padding(DS.Spacing.s)
        }
        .task(id: side.id) { store.open(side.id) }
    }

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.connection.isConnected
    }

    private func send() {
        guard canSend else { return }
        store.send(text, to: side.id)
        text = ""
    }
}
/// A side chat's conversation: the question and what follows. The parent's history copied into
/// the side session (`seeded_through`) and the system note after it are for the model only.
private struct SideChatTranscript: View {
    let store: LocalAgentStore
    let side: LocalSessionInfo

    var body: some View {
        let transcript = store.transcript(for: side.id)
        let hiddenThrough = side.originNoteSeq ?? 0
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(transcript.items.filter { $0.seq > hiddenThrough && !$0.isFromSubagent }) { item in
                        row(item)
                    }
                    ForEach(transcript.live.filter { $0.key.channel == .text }) { stream in
                        MarkdownView(text: stream.text)
                            .font(WorkbenchTheme.Fonts.caption)
                    }
                    if transcript.runningTurnId != nil, transcript.live.isEmpty, transcript.pendingApprovals.isEmpty {
                        ProgressView().controlSize(.small)
                    }
                    Color.clear.frame(height: 1).id("side-bottom")
                }
                .padding(DS.Spacing.s)
            }
            .onAppear { proxy.scrollTo("side-bottom", anchor: .bottom) }
            .onChange(of: transcript.lastSeq) { _, _ in proxy.scrollTo("side-bottom", anchor: .bottom) }
            .onChange(of: transcript.live.map(\.text.count).reduce(0, +)) { _, _ in proxy.scrollTo("side-bottom", anchor: .bottom) }
        }
    }

    @ViewBuilder
    private func row(_ item: LocalTranscriptItem) -> some View {
        switch item.kind {
        case let .message(source, text) where source == .user || source == .remoteUser:
            Text(verbatim: text)
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.text)
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WorkbenchTheme.fill))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 24)
        case let .assistant(_, text):
            MarkdownView(text: text)
                .textSelection(.enabled)
        case .tool(let call):
            Label {
                Text(verbatim: [call.name, call.subject].compactMap { $0 }.joined(separator: " "))
                    .lineLimit(1)
                    .truncationMode(.middle)
            } icon: {
                Image(systemName: call.isRunning ? "ellipsis" : "wrench.and.screwdriver")
            }
            .font(WorkbenchTheme.Fonts.chip)
            .foregroundStyle(WorkbenchTheme.tertiaryText)
        case .approval(let entry):
            ApprovalCard(entry: entry) { decision, feedback in
                Task { _ = await store.respondAuthenticated(to: entry.approval, in: side.id, with: decision, feedback: feedback) }
            }
        case let .error(message):
            InlineBanner(verbatim: message)
        default:
            EmptyView()
        }
    }
}

/// The note a fork or a linked subtask starts with, shown as a divider that links to its origin.
struct SessionOriginRow: View {
    let session: LocalSessionInfo
    let origin: LocalSessionInfo?
    /// The note the daemon wrote for the model, shown on hover.
    let note: String
    let open: () -> Void

    var body: some View {
        let originId = session.forkedFrom ?? session.reportTo ?? ""
        let title = LocalAgentStyle.sessionTitle(originId, session: origin, fallback: nil)
        HStack(spacing: 8) {
            Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
            Button(action: open) {
                Label {
                    Text(session.forkedFrom != nil ? "Forked from \(title)" : "Subtask of \(title)")
                        .lineLimit(1)
                } icon: {
                    Image(systemName: session.forkedFrom != nil ? "arrow.triangle.branch" : "arrow.turn.down.right")
                }
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.secondaryText)
            }
            .buttonStyle(.plain)
            .help(Text(verbatim: note))
            .fixedSize()
            Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
