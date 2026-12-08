import SwiftUI

/// What the list shows as a project's state.
enum ProjectDisplayStatus: Equatable {
    case live, preview, draft, settingUp, failed, archived
    case other(String)

    init(project: Project) {
        switch project.status.lowercased() {
        case "archived": self = .archived
        case "creating", "initializing", "pending", "provisioning": self = .settingUp
        case "failed", "error": self = .failed
        case "", "active":
            if project.isLive {
                self = .live
            } else if project.preferredPreviewURL != nil {
                self = .preview
            } else {
                self = .draft
            }
        default: self = .other(project.status)
        }
    }

    @ViewBuilder
    var pill: some View {
        switch self {
        case .live: StatusPill("Live", systemImage: "globe", tone: .success)
        case .preview: StatusPill("Preview", systemImage: "eye", tone: .info)
        case .draft: StatusPill("Draft", systemImage: "pencil", tone: .neutral)
        case .settingUp: StatusPill("Setting Up", systemImage: "hourglass", tone: .warning)
        case .failed: StatusPill("Failed", systemImage: "exclamationmark.triangle", tone: .danger)
        case .archived: StatusPill("Archived", systemImage: "archivebox", tone: .neutral)
        case .other(let raw): StatusPill(verbatim: raw.capitalized)
        }
    }
}

struct ProjectRow: View {
    let project: Project

    var body: some View {
        HStack(alignment: .top, spacing: DS.Spacing.m) {
            EmojiAvatar(emoji: project.emoji)
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text(verbatim: project.name.isEmpty ? project.id : project.name)
                    .font(.headline)
                    .lineLimit(1)
                if !project.summary.isEmpty {
                    Text(verbatim: project.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: DS.Spacing.s) {
                    ProjectDisplayStatus(project: project).pill
                    if let updated = project.updatedDate {
                        Text("Updated \(updated, format: .relative(presentation: .named))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, DS.Spacing.xs)
        .accessibilityElement(children: .combine)
    }
}
