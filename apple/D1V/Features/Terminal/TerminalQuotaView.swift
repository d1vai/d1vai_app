import SwiftUI

/// Shown instead of a terminal when this month's cloud workspace hours are used up (code 40302).
struct TerminalQuotaView: View {
    @Environment(MembershipStore.self) private var membership
    @Environment(AppRouter.self) private var router
    var onClose: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.l) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 46))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("Cloud Workspace Hours Used Up")
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(TerminalQuotaView.explanation(for: membership.membership))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if let current = membership.membership, let limit = current.workspaceHoursLimit {
                    UsageBar("Cloud workspace hours", systemImage: "clock",
                             value: Text("\(TerminalQuotaView.hours(max(current.workspaceHoursUsed, limit))) of \(TerminalQuotaView.hours(limit)) h"),
                             fraction: 1)
                        .padding(DS.Spacing.l)
                        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                }

                VStack(spacing: DS.Spacing.m) {
                    Button {
                        router.open(.plan)
                    } label: {
                        Text("View Plans").frame(minWidth: 160)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)

                    if let onClose {
                        Button("Close", action: onClose)
                    }
                }
                Text("You can keep developing on your own computer with the d1v CLI at no extra cost.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: DS.readableWidth)
            .padding(DS.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .background(Color.groupedBackground)
    }

    static func hours(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }

    static func explanation(for membership: Membership?) -> String {
        guard let membership, let limit = membership.workspaceHoursLimit else {
            return String(localized: "You've used this month's cloud workspace hours. Upgrade your plan to keep working in the cloud.")
        }
        let plan = membership.plan.displayName
        if let reset = membership.periodEndDate {
            let date = reset.formatted(date: .long, time: .omitted)
            return String(localized: "You've used all \(hours(limit)) hours included in the \(plan) plan this month. Your hours reset on \(date), or upgrade now to keep working in the cloud.")
        }
        return String(localized: "You've used all \(hours(limit)) hours included in the \(plan) plan this month. Upgrade to keep working in the cloud.")
    }
}

/// Compact version for the top of the session list.
struct TerminalQuotaBanner: View {
    @Environment(MembershipStore.self) private var membership
    @Environment(AppRouter.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            Label("Cloud Workspace Hours Used Up", systemImage: "clock.badge.exclamationmark")
                .font(.headline)
                .foregroundStyle(.orange)
            Text(TerminalQuotaView.explanation(for: membership.membership))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("View Plans") { router.open(.plan) }
                .buttonStyle(.borderedProminent)
                .padding(.top, 2)
        }
        .padding(.vertical, DS.Spacing.xs)
    }
}
