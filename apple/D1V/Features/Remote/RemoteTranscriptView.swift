#if os(iOS)
import SwiftUI

/// A session's conversation. Opens at the newest message, loads earlier pages on the way up and
/// stays put while the reader is away from the end.
struct RemoteTranscriptView: View {
    let session: RemoteComputerSession
    let sessionId: LocalSessionID
    /// Bumped when the user sends: their message brings the end back.
    let sent: Int
    let openDiff: (RemoteDiff) -> Void
    let edit: (String) -> Void

    @State private var following = true
    @State private var jump = 0
    @State private var window = RemoteTranscriptWindow()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var store: LocalAgentStore { session.store }

    var body: some View {
        if store.isLoaded(sessionId) {
            transcript
        } else {
            VStack(spacing: DS.Spacing.m) {
                if let error = store.transcriptStates[sessionId]?.loadError {
                    Text(verbatim: error).foregroundStyle(.secondary)
                    Button("Retry") { store.open(sessionId) }.buttonStyle(.bordered)
                } else {
                    ProgressView("Loading…")
                }
            }
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var transcript: some View {
        let state = store.transcriptStates[sessionId]
        let items = state?.items ?? []
        let segments = state?.segments ?? []
        let ids = segments.map(\.id)
        let start = window.start(in: ids)
        let hasEarlier = state?.hasEarlier ?? false
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if start > 0 || hasEarlier {
                    Group {
                        if state?.earlierError != nil {
                            Button("Load Earlier Messages") { store.loadEarlier(sessionId) }
                        } else {
                            ProgressView()
                        }
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity, minHeight: 32)
                }
                if items.isEmpty, store.runningTurnId(for: sessionId) == nil {
                    Text("Ask the agent to do something in this folder.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, DS.Spacing.xxl)
                }
                rows(segments[start...], items: items, running: state?.runningTurnId)
                RemoteLiveSection(session: session, sessionId: sessionId)
                RemotePendingMessages(session: session, sessionId: sessionId, edit: edit)
            }
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, DS.Spacing.l)
            .padding(.vertical, DS.Spacing.m)
            .markdownStyle(.remote(typeSize))
            .background(RemoteScrollKeeper(following: $following, jump: jump, topId: ids.indices.contains(start) ? ids[start] : nil,
                                           animated: !reduceMotion) { addRowsAbove() })
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: ids.count, initial: true) { _, _ in window.pin(in: ids) }
        .onChange(of: sent) { _, _ in jump += 1 }
        .overlay(alignment: .bottom) {
            if !following {
                Button {
                    jump += 1
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(.regularMaterial, in: Circle())
                        .overlay { Circle().strokeBorder(.quaternary) }
                        .padding(4)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, DS.Spacing.s)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity))
                .accessibilityLabel(Text("Jump to latest message"))
            }
        }
        .animation(.snappy(duration: 0.2), value: following)
    }

    private func addRowsAbove() {
        let ids = store.transcriptSegments(for: sessionId).map(\.id)
        if window.start(in: ids) > 0 {
            window.extend(in: ids)
        } else if store.transcriptStates[sessionId]?.earlierError == nil {
            store.loadEarlier(sessionId)
        }
    }

    private func rows(_ segments: ArraySlice<LocalTranscriptSegment>, items: [LocalTranscriptItem],
                      running: LocalTurnID?) -> some View {
        ForEach(segments) { segment in
            let first = items[segment.range.lowerBound]
            Group {
                if segment.isStepGroup {
                    let isLive = segment.range.upperBound == items.count && running != nil
                        && (first.stepKind == .message || items[segment.range].lastStepTurnId == running)
                    RemoteStepGroupRow(items: items[segment.range],
                                       previousAt: segment.range.lowerBound > 0 ? items[segment.range.lowerBound - 1].at : nil,
                                       isLive: isLive, sessionTitle: { store.session($0)?.title })
                } else if segment.kind == .edits {
                    RemoteEditGroupRow(items: items[segment.range], openDiff: openDiff)
                } else {
                    RemoteTranscriptRow(session: session, sessionId: sessionId, item: first,
                                        isLast: segment.range.upperBound == items.count, openDiff: openDiff)
                }
            }
            .padding(.leading, first.isFromSubagent ? DS.Spacing.l : 0)
        }
    }
}

/// The text streaming in and the line that says the agent is at work. Only this redraws with
/// every delta.
private struct RemoteLiveSection: View {
    let session: RemoteComputerSession
    let sessionId: LocalSessionID

    var body: some View {
        if let state = session.store.transcriptStates[sessionId] {
            let transcript = state.transcript
            ForEach(transcript.live.filter { $0.key.channel == .text }) { stream in
                if stream.settledLength > 0 {
                    VStack(alignment: .leading, spacing: 12) {
                        MarkdownView(text: LocalProposedPlan.plain(String(stream.settledText))).equatable()
                        MarkdownView(text: LocalProposedPlan.plain(String(stream.unsettledText))).equatable()
                    }
                } else {
                    MarkdownView(text: LocalProposedPlan.plain(stream.text))
                }
            }
            if transcript.runningTurnId != nil, state.pendingApprovals.isEmpty, !transcript.endsWithLiveStepGroup {
                RemoteRunningLine(label: state.livePhase == .writing ? String(localized: "Writing")
                    : state.livePhase == .thinking ? String(localized: "Thinking") : String(localized: "Working"),
                                  since: transcript.runningTurnStartedAt)
            }
        }
    }
}

/// A spinner, what is happening, and for how long.
struct RemoteRunningLine: View {
    let label: String
    let since: LocalMillis?

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            ProgressView().controlSize(.small)
            Text(verbatim: label).lineLimit(2)
            if let since {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(verbatim: LocalDurationFormat.compact(LocalDurationFormat.millis(context.date) - since))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Messages the session has not taken yet.
private struct RemotePendingMessages: View {
    let session: RemoteComputerSession
    let sessionId: LocalSessionID
    let edit: (String) -> Void

    var body: some View {
        let store = session.store
        ForEach(store.pendingMessages(for: sessionId)) { item in
            VStack(alignment: .trailing, spacing: DS.Spacing.xs) {
                Label(item.delivery == .steer ? "Sending…" : "Queued",
                      systemImage: item.delivery == .steer ? "arrow.up.circle" : "clock")
                    .labelStyle(RemoteTightLabelStyle())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(verbatim: item.text)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                HStack(spacing: DS.Spacing.l) {
                    if item.delivery == .queue, store.isWorking(sessionId) {
                        Button("Send now") {
                            Task { _ = try? await store.promotePending(item.id, in: sessionId) }
                        }
                        .disabled(!session.may(.send, in: sessionId))
                    }
                    Button("Cancel and edit") {
                        Task {
                            if case .done(let entry)? = try? await store.cancelPending(item.id, in: sessionId) { edit(entry.text) }
                        }
                    }
                    .disabled(!session.may(.send, in: sessionId))
                }
                .font(.footnote.weight(.medium))
                .buttonStyle(.borderless)
                .frame(minHeight: 32)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Not sent yet"))
        }
    }
}

extension MarkdownStyle {
    /// The chat's look at the current text size.
    static func remote(_ size: DynamicTypeSize) -> MarkdownStyle {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let points = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize
        let chat = MarkdownStyle.chat
        return MarkdownStyle(id: "remote-\(points)", bodySize: points, text: chat.text, secondaryText: chat.secondaryText,
                             tertiaryText: chat.tertiaryText, link: chat.link, codeBackground: chat.codeBackground,
                             inlineCodeBackground: chat.inlineCodeBackground, border: chat.border, quoteBar: chat.quoteBar,
                             tableHeader: chat.tableHeader, tableStripe: chat.tableStripe, checkbox: chat.checkbox)
    }
}
#endif
