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
            if sides.count > 1 || (composing && !sides.isEmpty) {
                tabs(sides, selected: composing ? nil : selected?.id)
                Divider()
            } else if let only = sides.first {
                // One side chat needs no tabs: its title and the two actions.
                singleHeader(only)
            }
            if composing || (selected == nil && !opening) {
                NewSideChatField(store: store, parent: parent, canCancel: !sides.isEmpty || opening, takesFocus: composing)
            } else if let selected {
                SideChatSession(store: store, side: selected)
                    .id(selected.id)
            } else {
                VStack(spacing: DS.Spacing.m) {
                    ThinkingDots()
                    Text("Asking…")
                        .font(WorkbenchTheme.Fonts.caption)
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func singleHeader(_ side: LocalSessionInfo) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: side.title)
                .font(WorkbenchTheme.Fonts.caption.weight(.medium))
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button {
                center.composingSide.insert(parent.id)
            } label: {
                Image(systemName: "plus").frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text("New Side Chat"))
            .accessibilityLabel(Text("New Side Chat"))
            Button {
                close(side, remaining: 0)
            } label: {
                Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text("Close and archive this side chat"))
            .accessibilityLabel(Text("Close \(side.title)"))
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(WorkbenchTheme.tertiaryText)
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, 6)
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
            SideComposer(prompt: "Ask a side question…", label: "Side question", text: $text, canSend: canSend,
                         focused: $focused, send: send, cancel: canCancel ? { center.composingSide.remove(parent.id) } : nil)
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
            SideComposer(prompt: "Ask a follow-up…", label: "Follow-up question", text: $text, canSend: canSend,
                         focused: $focused, send: send, cancel: nil)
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
/// A side chat's conversation: the question and what follows, in the main transcript's own rows
/// with quiet steps folded into one line. The note the daemon starts a side session with (the
/// digest of where the parent stands) is for the model only.
private struct SideChatTranscript: View {
    let store: LocalAgentStore
    let side: LocalSessionInfo

    var body: some View {
        let transcript = store.transcript(for: side.id)
        let items = transcript.items
        let hiddenThrough = side.originNoteSeq ?? 0
        let running = store.runningTurnId(for: side.id)
        let segments = transcript.segments.filter { items[$0.range.lowerBound].seq > hiddenThrough && !items[$0.range.lowerBound].isFromSubagent }
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: guessed row heights and the bottom anchor keep moving each other.
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(segments) { segment in
                        let first = items[segment.range.lowerBound]
                        if segment.isStepGroup {
                            StepGroupRow(items: items[segment.range],
                                         previousAt: segment.range.lowerBound > 0 ? items[segment.range.lowerBound - 1].at : nil,
                                         isLive: segment.range.upperBound == items.count && running != nil,
                                         state: store.transcriptStates[side.id],
                                         sessionTitle: { store.session($0)?.title })
                        } else if segment.kind == .edits {
                            EditGroupRow(items: items[segment.range])
                        } else {
                            TranscriptItemContent(store: store, sessionId: side.id, item: first, runningTurnId: running)
                        }
                    }
                    ForEach(transcript.live.filter { $0.key.channel == .text }) { stream in
                        MarkdownView(text: stream.text)
                    }
                    if running != nil, transcript.live.isEmpty, transcript.pendingApprovals.isEmpty, !transcript.endsWithLiveStepGroup {
                        ThinkingDots().padding(.vertical, 2)
                    }
                    Color.clear.frame(height: 1).id("side-bottom")
                }
                .markdownStyle(.workbench)
                .padding(.horizontal, DS.Spacing.m)
                .padding(.vertical, DS.Spacing.m)
            }
            .defaultScrollAnchor(.bottom)
            .onAppear { proxy.scrollTo("side-bottom", anchor: .bottom) }
            .onChange(of: transcript.lastSeq) { _, _ in proxy.scrollTo("side-bottom", anchor: .bottom) }
            .onChange(of: transcript.live.map(\.text.count).reduce(0, +)) { _, _ in proxy.scrollTo("side-bottom", anchor: .bottom) }
        }
    }
}

/// Three dots that rise and fall in turn: the wait for an answer.
struct ThinkingDots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    let phase = sin(time * 5 - Double(index) * 0.9)
                    Circle()
                        .fill(WorkbenchTheme.tertiaryText)
                        .frame(width: 5, height: 5)
                        .opacity(0.45 + 0.55 * (phase + 1) / 2)
                        .offset(y: -2.5 * (phase + 1) / 2)
                }
            }
        }
        .frame(height: 14)
        .accessibilityElement()
        .accessibilityLabel(Text("Thinking"))
    }
}

/// The question field of a side chat: a rounded field with the send button inside it.
private struct SideComposer: View {
    let prompt: LocalizedStringKey
    let label: LocalizedStringKey
    @Binding var text: String
    let canSend: Bool
    var focused: FocusState<Bool>.Binding
    let send: () -> Void
    /// Escape goes back to the side chats already open.
    let cancel: (() -> Void)?

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(prompt, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(WorkbenchTheme.Fonts.body)
                .lineLimit(1...5)
                .focused(focused)
                .onSubmit(send)
                .onExitCommand { cancel?() }
                .padding(.vertical, 3)
                .accessibilityLabel(Text(label))
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(canSend ? Color.white : WorkbenchTheme.tertiaryText)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(canSend ? WorkbenchTheme.accent : WorkbenchTheme.fill))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel(Text("Send"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(WorkbenchTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(focused.wrappedValue ? WorkbenchTheme.accent.opacity(0.5) : WorkbenchTheme.divider))
        .padding(DS.Spacing.m)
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
