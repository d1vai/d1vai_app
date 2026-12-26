#if os(iOS)
import SwiftUI

/// One session: the transcript, what it is asking, and the composer.
struct RemoteConversationView: View {
    let session: RemoteComputerSession
    let sessionId: LocalSessionID
    /// Beside the sessions list: the title is drawn here, not in the navigation bar.
    let embedded: Bool

    @State private var diff: RemoteDiff?
    @State private var sent = 0
    @State private var dismissedQuestion: String?
    /// Bumped by "Change the Plan".
    @State private var focusRequest = 0
    @State private var height: CGFloat = 700

    private var store: LocalAgentStore { session.store }
    private var info: LocalSessionInfo? { store.session(sessionId) }

    var body: some View {
        VStack(spacing: 0) {
            if embedded {
                header
            } else {
                RemoteConnectionBar(session: session)
            }
            RemoteTranscriptView(session: session, sessionId: sessionId, sent: sent, openDiff: { diff = $0 }) { text in
                session.drafts.restore(text, to: sessionId)
            }
            card
            RemoteComposer(session: session, sessionId: sessionId, focusRequest: focusRequest) { sent += 1 }
        }
        .background {
            GeometryReader { geometry in
                Color.clear.onChange(of: geometry.size.height, initial: true) { _, value in height = value }
            }
        }
        .modifier(RemoteConversationChrome(embedded: embedded, info: info, computer: session.name))
        .onAppear { store.selectedSessionId = sessionId }
        .sheet(item: $diff) { RemoteDiffSheet(diff: $0) }
        #if DEBUG
        .task { await openDemoScreen() }
        #endif
        .errorAlert("Something Went Wrong", message: Binding(get: { store.lastError }, set: { store.lastError = $0 }))
    }

    #if DEBUG
    private func openDemoScreen() async {
        switch RemoteDemoScreen.take(.conversation) {
        case "diff":
            for _ in 0..<50 where store.transcriptStates[sessionId]?.pendingApprovals.isEmpty != false {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if let approval = store.transcriptStates[sessionId]?.pendingApprovals.first?.approval, let text = approval.diff {
                diff = RemoteDiff(path: approval.subject, diff: text)
            }
        case "plan":
            // The scripted agent answers a planning session with a plan.
            for _ in 0..<50 where !store.isLoaded(sessionId) { try? await Task.sleep(for: .milliseconds(100)) }
            try? await store.setPlanning(true, for: sessionId)
            store.send("Let returning customers save a card.", to: sessionId)
        default:
            break
        }
    }
    #endif

    private var header: some View {
        VStack(spacing: 0) {
            if let info {
                HStack(spacing: DS.Spacing.s) {
                    Text(verbatim: info.emoji ?? "💬").accessibilityHidden(true)
                    Text(verbatim: info.title).font(.headline).lineLimit(1)
                    Text(verbatim: (info.folder as NSString).lastPathComponent)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, DS.Spacing.l)
                .padding(.vertical, DS.Spacing.m)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Divider()
            }
            RemoteConnectionBar(session: session)
        }
    }

    /// An approval first; then the open plan; else the question the last turn ended with.
    private var pinnedCard: RemotePinnedCard? {
        let state = store.transcriptStates[sessionId]
        let question = RemoteQuestion(state?.latestWrapUp, state: info?.state)
        return RemotePinnedCard(
            approval: RemoteApprovalCardModel(pending: state?.pendingApprovals ?? [],
                                              approveReason: session.reason(for: .approve, in: sessionId),
                                              mayAlwaysAllow: session.may(.alwaysAllow, in: sessionId)),
            plan: RemotePlanActionsModel(session: info, items: store.transcriptItems(for: sessionId),
                                         running: store.runningTurnId(for: sessionId) != nil,
                                         sendReason: session.reason(for: .send, in: sessionId),
                                         settingsReason: session.reason(for: .changeSettings, in: sessionId)),
            question: question?.ask == dismissedQuestion ? nil : question)
    }

    @ViewBuilder
    private var card: some View {
        switch pinnedCard {
        case .approval(let model):
            pinned {
                RemoteApprovalCard(model: model, computer: session.name, openDiff: { diff = $0 }) { decision in
                    store.respond(to: model.entry.approval, in: sessionId, with: decision)
                }
            }
        case .plan(let model):
            pinned {
                RemotePlanActions(model: model, starting: session.startingPlans.contains(sessionId),
                                  change: { focusRequest += 1 }) {
                    Task {
                        sent += 1
                        await session.carryOutPlan(in: sessionId)
                    }
                }
            }
        case .question(let question):
            pinned {
                RemoteQuestionCard(question: question, disabledReason: session.reason(for: .send, in: sessionId),
                                   dismiss: { dismissedQuestion = question.ask }) { answer in
                    store.send(answer, to: sessionId)
                    sent += 1
                }
            }
        case nil:
            EmptyView()
        }
    }

    /// A card over the composer, never taller than half the screen.
    private func pinned<Card: View>(@ViewBuilder _ card: @escaping () -> Card) -> some View {
        RemoteCappedScroll(maxHeight: height * 0.55, content: card)
            // Keeps the answers within reach at the largest sizes.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(.horizontal, DS.Spacing.m)
            .padding(.top, DS.Spacing.s)
    }
}

private struct RemoteConversationChrome: ViewModifier {
    let embedded: Bool
    let info: LocalSessionInfo?
    let computer: String

    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content
                .navigationTitle(Text(verbatim: info?.title ?? ""))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.hidden, for: .tabBar)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(verbatim: [info?.emoji, info?.title].compactMap { $0 }.joined(separator: " "))
                                .font(.headline)
                                .lineLimit(1)
                            Text(verbatim: computer)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                    }
                }
        }
    }
}
#endif
