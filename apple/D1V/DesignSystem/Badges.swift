import SwiftUI

/// Capsule showing the plan name. Paid plans use the accent color.
public struct PlanBadge: View {
    private let plan: Plan

    public init(_ plan: Plan) {
        self.plan = plan
    }

    public var body: some View {
        Text(verbatim: plan.displayName)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(plan == .free ? Color.secondary : Color.white)
            .background(plan == .free ? AnyShapeStyle(.quaternary) : AnyShapeStyle(Color.accentColor), in: Capsule())
            .accessibilityLabel(Text("\(plan.displayName) plan"))
    }
}

/// Small tinted capsule for a status such as "Live" or "Archived".
public struct StatusPill: View {
    private let title: Text
    private let systemImage: String?
    private let tone: Tone

    public init(_ title: LocalizedStringKey, systemImage: String? = nil, tone: Tone = .neutral) {
        self.title = Text(title)
        self.systemImage = systemImage
        self.tone = tone
    }

    /// For text that is already localized or comes from the server.
    public init(verbatim title: String, systemImage: String? = nil, tone: Tone = .neutral) {
        self.title = Text(verbatim: title)
        self.systemImage = systemImage
        self.tone = tone
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage).imageScale(.small)
            }
            title
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .foregroundStyle(tone.color)
        .background(tone.color.opacity(0.14), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// Rounded tile showing a project's emoji, or a symbol when it has none.
public struct EmojiAvatar: View {
    private let emoji: String?
    private let fallbackSystemImage: String
    private let size: CGFloat

    public init(emoji: String?, fallbackSystemImage: String = "shippingbox.fill", size: CGFloat = 40) {
        self.emoji = emoji
        self.fallbackSystemImage = fallbackSystemImage
        self.size = size
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Color.accentColor.opacity(0.12))
            if let emoji, !emoji.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(verbatim: emoji).font(.system(size: size * 0.52))
            } else {
                Image(systemName: fallbackSystemImage)
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Inline notice with an icon, for form errors and session messages.
public struct InlineBanner: View {
    private let text: Text
    private let systemImage: String
    private let tone: Tone

    public init(_ text: LocalizedStringKey, systemImage: String = "info.circle.fill", tone: Tone = .info) {
        self.text = Text(text)
        self.systemImage = systemImage
        self.tone = tone
    }

    public init(verbatim text: String, systemImage: String = "exclamationmark.triangle.fill", tone: Tone = .danger) {
        self.text = Text(verbatim: text)
        self.systemImage = systemImage
        self.tone = tone
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.s) {
            Image(systemName: systemImage).foregroundStyle(tone.color)
            text.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(DS.Spacing.m)
        .background(tone.color.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
