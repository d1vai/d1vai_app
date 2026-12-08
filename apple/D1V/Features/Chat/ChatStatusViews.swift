import SwiftUI

/// Thin strip above the transcript: workspace state on the left, run and connection state on the right.
struct ChatStatusBar: View {
    let store: ChatStore

    var body: some View {
        HStack(spacing: 8) {
            workspaceLabel
            Spacer(minLength: 8)
            if store.connection == .lost {
                Button {
                    store.reconnect()
                } label: {
                    Label("Connection lost. Reconnect", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.orange)
            } else if store.connection == .reconnecting {
                Label("Reconnecting…", systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.secondary)
            } else if store.isStopping {
                Text("Stopping…").foregroundStyle(.secondary)
            } else if store.isRunning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Agent is working")
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
        }
        .font(.caption)
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private var workspaceLabel: some View {
        switch store.workspacePhase {
        case .ready:
            status("Ready", color: .green)
        case .hoursExhausted:
            status("Paused", color: .orange)
        case .error:
            HStack(spacing: 8) {
                status("Offline", color: .red)
                Button("Try Again") { store.retryWorkspace() }
                    .buttonStyle(.borderless)
            }
        case .standby, .archived:
            if store.isWorkspaceStarting {
                status("Starting…", color: .orange, pulsing: true)
            } else {
                status("Sleeping", color: .secondary)
            }
        case .starting, .syncing, .unknown:
            status("Starting…", color: .orange, pulsing: true)
        }
    }

    private func status(_ title: LocalizedStringKey, color: Color, pulsing: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "circle.fill")
                .font(.system(size: 7))
                .foregroundStyle(color)
                .symbolEffect(.pulse, isActive: pulsing)
                .accessibilityHidden(true)
            Text("Workspace")
                .foregroundStyle(.secondary)
            Text(title)
                .fontWeight(.medium)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Explains that this month's cloud workspace hours are used up, when they reset, and how to get more.
struct WorkspaceLimitCard: View {
    @Environment(MembershipStore.self) private var membership
    @Environment(AppRouter.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "hourglass.bottomhalf.filled")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cloud Workspace Hours Used Up")
                        .font(.subheadline.weight(.semibold))
                    usage
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 12) {
                Button("View Plans") { router.open(.plan) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Text("You can still read this conversation.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 28)
        }
        .padding(DS.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(Color.orange.opacity(0.25))
        }
        .accessibilityElement(children: .contain)
    }

    private var usage: Text {
        let plan = membership.plan.displayName
        guard let details = membership.membership, let limit = details.workspaceHoursLimit else {
            return Text("The agent runs in your cloud workspace, and this month's hours are used up. Upgrade your plan to keep building.")
        }
        let hours = limit.formatted(.number.precision(.fractionLength(0...1)))
        if let reset = details.periodEndDate {
            return Text("The \(plan) plan includes \(hours) hours a month and you've used them all. Hours reset on \(reset.formatted(date: .abbreviated, time: .omitted)). Upgrade to keep building now.")
        }
        return Text("The \(plan) plan includes \(hours) hours a month and you've used them all. Upgrade to keep building now.")
    }
}

/// Prompts waiting for the workspace or for the current run to finish.
struct OutboxList: View {
    let store: ChatStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "clock")
                if store.hoursExhausted {
                    Text("Not sent")
                } else if store.workspacePhase != .ready {
                    Text("Sends when the workspace is ready")
                } else {
                    Text("Sends when the agent finishes")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            ForEach(store.outbox) { item in
                HStack(spacing: 8) {
                    if !item.attachments.isEmpty {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("\(item.attachments.count) images attached"))
                    }
                    Text(verbatim: item.text.isEmpty ? "—" : item.text)
                        .font(.subheadline)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        store.editQueued(item.id)
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Edit queued message"))
                    Button {
                        store.cancelQueued(item.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Remove queued message"))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            }
        }
    }
}

/// First-run state: what the chat is for, and prompts that fill the composer.
struct ChatEmptyState: View {
    let projectName: String
    var disabled = false
    var choose: (String) -> Void

    private enum Suggestion: CaseIterable {
        case restyle, signIn, fix, explain

        var symbol: String {
            switch self {
            case .restyle: return "paintbrush"
            case .signIn: return "person.badge.key"
            case .fix: return "ladybug"
            case .explain: return "map"
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case .restyle: return "Refresh the look"
            case .signIn: return "Add sign-in"
            case .fix: return "Fix a problem"
            case .explain: return "Explain the project"
            }
        }

        var prompt: String {
            switch self {
            case .restyle: return String(localized: "Give the home page a cleaner, more modern look. Keep the existing content.")
            case .signIn: return String(localized: "Add email sign-in with a simple account page.")
            case .fix: return String(localized: "The preview shows an error. Find the cause and fix it.")
            case .explain: return String(localized: "Explain how this project is organized and where the main pages live.")
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.xl) {
                VStack(spacing: DS.Spacing.s) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 34))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    Text("What should we build?")
                        .font(.title3.weight(.semibold))
                    Text("Describe a change to \(projectName) and the agent edits the code, commits it and deploys a preview.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: DS.Spacing.m)], spacing: DS.Spacing.m) {
                    ForEach(Array(Suggestion.allCases.enumerated()), id: \.offset) { _, suggestion in
                        Button {
                            choose(suggestion.prompt)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: suggestion.symbol)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(suggestion.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(verbatim: suggestion.prompt)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(DS.Spacing.m)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .chatCardChrome()
                            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(disabled)
                    }
                }
            }
            .frame(maxWidth: 560)
            .padding(DS.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
