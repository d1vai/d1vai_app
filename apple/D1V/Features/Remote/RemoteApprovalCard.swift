#if os(iOS)
import SwiftUI

/// What the agent asks to do, with the answers.
struct RemoteApprovalCard: View {
    let model: RemoteApprovalCardModel
    let computer: String
    let openDiff: (RemoteDiff) -> Void
    let respond: (LocalDecision) -> Void
    @State private var answered: String?
    @State private var allowed = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let approval = model.entry.approval
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.s) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text(verbatim: approval.summary)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if model.more > 0 {
                    Text("+\(model.more) more").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            RemoteCodeBox(text: approval.subject, maxHeight: 110)
            if let diff = approval.diff, !diff.isEmpty {
                let counts = LocalLineChanges(diff: diff)
                Button {
                    openDiff(RemoteDiff(path: approval.subject, diff: diff))
                } label: {
                    HStack(spacing: DS.Spacing.s) {
                        Label("View Changes", systemImage: "doc.text.magnifyingglass")
                        Spacer()
                        RemoteLineCounts(added: counts.added, removed: counts.removed)
                    }
                    .font(.subheadline)
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
            if model.localOnly {
                Label("This must be confirmed on \(computer).", systemImage: "desktopcomputer")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                buttons(approval)
                if let reason = model.disabledReason {
                    Text(verbatim: reason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(DS.Spacing.l)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.orange.opacity(0.45)))
        .sensoryFeedback(.success, trigger: allowed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Needs your answer"))
    }

    private func buttons(_ approval: LocalApproval) -> some View {
        let enabled = model.canAnswer && answered != approval.id
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: DS.Spacing.s))
            : AnyLayout(HStackLayout(spacing: DS.Spacing.m))
        return VStack(spacing: DS.Spacing.s) {
            layout {
                Button {
                    answer(.reject, approval)
                } label: {
                    Text("Don’t Allow").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button {
                    allowed += 1
                    answer(.allowOnce, approval)
                } label: {
                    Text(approval.isLasting ? "Allow" : "Allow Once").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            if model.showsAlwaysAllow, let pattern = approval.grantPattern {
                Button("Always Allow") {
                    allowed += 1
                    answer(.allowAlways, approval)
                }
                .font(.subheadline)
                .frame(minHeight: 32)
                .accessibilityHint(Text("Allows \(approval.tool) on \(pattern) without asking again"))
            }
        }
        .disabled(!enabled)
    }

    private func answer(_ decision: LocalDecision, _ approval: LocalApproval) {
        answered = approval.id
        respond(decision)
        // A refused answer leaves the card up: let it be tried again.
        Task {
            try? await Task.sleep(for: .seconds(4))
            answered = nil
        }
    }
}

/// The question a turn ended with.
struct RemoteQuestionCard: View {
    let question: RemoteQuestion
    let disabledReason: String?
    let dismiss: () -> Void
    let answer: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: question.ask)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DS.Spacing.s)
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .expandedHitArea(12)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Dismiss"))
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Spacing.s) { actions }
                VStack(alignment: .leading, spacing: DS.Spacing.s) { actions }
            }
            .disabled(disabledReason != nil)
            if let disabledReason {
                Text(verbatim: disabledReason).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(DS.Spacing.l)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private var actions: some View {
        ForEach(Array(question.actions.enumerated()), id: \.offset) { _, action in
            Button(action) { answer(action) }
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
    }
}
#endif
