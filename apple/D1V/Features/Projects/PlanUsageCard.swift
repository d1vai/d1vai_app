import SwiftUI

/// Compact plan summary for the top of the Projects list: plan, project count and workspace hours.
/// The hours bar turns amber at 85% and red when used up; Launch shows "Unlimited".
struct PlanUsageCard: View {
    let membership: Membership?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            HStack(spacing: DS.Spacing.s) {
                Text("Plan & Usage")
                    .font(.headline)
                PlanBadge(display.plan)
                Spacer(minLength: DS.Spacing.s)
                if display.plan == .free {
                    Text("Upgrade")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }

            UsageBar(
                "Projects",
                systemImage: "square.stack.3d.up",
                value: Text("\(display.usage.projects) of \(display.limits.maxProjects)"),
                fraction: display.projectsFraction
            )

            UsageBar(
                "Cloud workspace hours",
                systemImage: "clock",
                value: hoursText,
                fraction: display.workspaceFraction
            )

            if let notice {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").imageScale(.small)
                    Text(notice.text)
                }
                .font(.footnote)
                .foregroundStyle(notice.tone.color)
            }
        }
        .padding(.vertical, DS.Spacing.xs)
        .redacted(reason: membership == nil ? .placeholder : [])
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text("Opens Plan & Usage"))
    }

    /// Placeholder values keep the layout stable (and redacted) until the membership loads.
    private var display: Membership {
        membership ?? Membership(
            isMember: false, plan: .free, source: "free",
            limits: .init(maxProjects: 10, workspaceSecondsPerMonth: 3 * 3600),
            usage: .init(projects: 3, workspaceSeconds: 3600)
        )
    }

    private var hoursText: Text {
        guard let limit = display.workspaceHoursLimit else { return Text("Unlimited") }
        let used = min(display.workspaceHoursUsed, limit)
        return Text("\(Self.hours(used)) of \(Self.hours(limit)) h")
    }

    private var notice: (text: LocalizedStringKey, tone: Tone)? {
        guard membership != nil else { return nil }
        if let fraction = display.workspaceFraction, fraction >= 1 {
            return ("Cloud workspace hours are used up for this month.", .danger)
        }
        if display.projectsFraction >= 1 {
            return ("You've reached your plan's project limit.", .danger)
        }
        if let fraction = display.workspaceFraction, UsageLevel(fraction: fraction) == .warning {
            return ("Cloud workspace hours are running low.", .warning)
        }
        return nil
    }

    static func hours(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }
}

#if DEBUG
#Preview {
    List {
        Section { PlanUsageCard(membership: DemoData.membership(plan: .free, projects: 6)) }
        Section { PlanUsageCard(membership: DemoData.membership(plan: .launch, projects: 42)) }
        Section { PlanUsageCard(membership: nil) }
    }
}
#endif
