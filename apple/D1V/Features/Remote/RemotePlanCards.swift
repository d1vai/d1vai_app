#if os(iOS)
import SwiftUI

/// The plan a planning session proposes, in the transcript. Its buttons are above the composer.
struct RemoteProposedPlanCard: View {
    let plan: String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            Label("Proposed Plan", systemImage: PlanStyle.symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            MarkdownView(text: plan)
                .textSelection(.enabled)
        }
        .padding(DS.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
        .accessibilityElement(children: .contain)
    }
}

/// Start the open plan, or ask for another.
struct RemotePlanActions: View {
    let model: RemotePlanActionsModel
    let starting: Bool
    let change: () -> Void
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Spacing.s) { buttons }
                VStack(spacing: DS.Spacing.s) { buttons }
            }
            .controlSize(.large)
            .disabled(model.disabledReason != nil || starting)
            Label(RemotePermissionOption.title(model.mode), systemImage: RemotePermissionOption.symbol(model.mode))
                .labelStyle(RemoteTightLabelStyle())
                .font(.footnote)
                .foregroundStyle(model.mode == .fullAccess ? Color.orange : Color.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Permission Mode"))
                .accessibilityValue(Text(verbatim: RemotePermissionOption.title(model.mode)))
            if let reason = model.disabledReason {
                Text(verbatim: reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DS.Spacing.l)
        .frame(maxWidth: 760, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Proposed Plan"))
    }

    @ViewBuilder
    private var buttons: some View {
        Button(action: start) {
            Text("Start Working").lineLimit(1).fixedSize().frame(maxWidth: .infinity, minHeight: 24)
        }
        .buttonStyle(.borderedProminent)
        Button(action: change) {
            Text("Change the Plan").lineLimit(1).fixedSize().frame(maxWidth: .infinity, minHeight: 24)
        }
        .buttonStyle(.bordered)
        .accessibilityHint(Text("Write what to change. The agent answers with a new plan."))
    }
}

/// Beside the composer's options while the session plans; a tap ends planning.
struct RemotePlanningChip: View {
    let end: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: end) {
            HStack(spacing: 5) {
                Image(systemName: PlanStyle.symbol).imageScale(.small)
                Text("Planning").lineLimit(1)
                Image(systemName: "xmark").imageScale(.small).opacity(0.6)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.11), in: Capsule())
            .opacity(isEnabled ? 1 : 0.45)
            .expandedHitArea(8)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(Text("Turn off planning"))
    }
}
#endif
