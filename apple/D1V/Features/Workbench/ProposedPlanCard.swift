import SwiftUI

enum PlanStyle {
    static let symbol = "list.bullet.clipboard"
}

#if os(macOS)

/// The plan a planning session proposes, with the buttons to have it carried out or changed
/// while it is the latest.
struct ProposedPlanCard: View {
    let store: LocalAgentStore
    let sessionId: LocalSessionID
    let seq: UInt64
    let plan: String

    @State private var starting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("Proposed Plan")
            } icon: {
                Image(systemName: PlanStyle.symbol)
            }
            .font(WorkbenchTheme.Fonts.sectionLabel)
            .foregroundStyle(WorkbenchTheme.secondaryText)
            MarkdownView(text: plan)
                .textSelection(.enabled)
            if let session = store.session(sessionId), isOpen(session) {
                Divider()
                HStack(spacing: 8) {
                    Button { start(session) } label: { Text("Start Working") }
                        .buttonStyle(WorkbenchFilledButtonStyle())
                    Button {
                        ComposerCenter.shared.state(for: sessionId, store: store).requestFocus()
                    } label: { Text("Change the Plan") }
                        .buttonStyle(WorkbenchOutlineButtonStyle())
                        .help(Text("Write what to change. The agent answers with a new plan."))
                    Spacer(minLength: 0)
                    Label(PermissionPresetStyle.title(session.presetAfterPlan),
                          systemImage: PermissionPresetStyle.systemImage(session.presetAfterPlan))
                        .font(WorkbenchTheme.Fonts.caption)
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                        .help(Text(verbatim: PermissionPresetStyle.detail(session.presetAfterPlan)))
                        .accessibilityLabel(Text("Permission Mode"))
                        .accessibilityValue(Text(verbatim: PermissionPresetStyle.title(session.presetAfterPlan)))
                }
                .disabled(starting || !store.connection.isConnected)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WorkbenchTheme.divider))
    }

    private func isOpen(_ session: LocalSessionInfo) -> Bool {
        session.plan && session.state == .idle && !store.runningTurn(of: sessionId)
            && store.transcriptItems(for: sessionId).openPlanSeq == seq
    }

    private func start(_ session: LocalSessionInfo) {
        starting = true
        if session.presetAfterPlan == .fullAccess { BypassSystemAccess.shared.offer() }
        Task {
            defer { starting = false }
            await store.carryOutPlan(in: sessionId)
        }
    }
}

/// In the option bars while the session plans; a click ends planning.
struct PlanChip: View {
    let end: () -> Void

    var body: some View {
        Button(action: end) {
            HStack(spacing: 5) {
                Image(systemName: PlanStyle.symbol)
                Text("Planning")
                Image(systemName: "xmark").font(.caption2)
            }
            .foregroundStyle(WorkbenchTheme.accent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(Text("Planning: the agent only reads until you approve its plan. Click to turn off."))
        .accessibilityLabel(Text("Turn off planning"))
    }
}
#endif
