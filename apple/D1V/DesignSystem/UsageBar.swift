import SwiftUI

/// How close a metered resource is to its limit.
public enum UsageLevel: Equatable, Sendable {
    case normal
    /// 85% or more used.
    case warning
    /// Nothing left.
    case exhausted

    public static let warningThreshold = 0.85

    public init(fraction: Double) {
        if fraction >= 1 {
            self = .exhausted
        } else if fraction >= UsageLevel.warningThreshold {
            self = .warning
        } else {
            self = .normal
        }
    }

    public var tone: Tone {
        switch self {
        case .normal: return .info
        case .warning: return .warning
        case .exhausted: return .danger
        }
    }
}

/// A labeled meter: title, "used of limit" text and a bar that turns amber at 85% and red when used up.
/// Pass `fraction: nil` for an unlimited resource; the bar is replaced by the value text alone.
public struct UsageBar: View {
    private let title: LocalizedStringKey
    private let systemImage: String?
    private let value: Text
    private let fraction: Double?

    public init(_ title: LocalizedStringKey, systemImage: String? = nil, value: Text, fraction: Double?) {
        self.title = title
        self.systemImage = systemImage
        self.value = value
        self.fraction = fraction
    }

    private var level: UsageLevel { UsageLevel(fraction: fraction ?? 0) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 6) {
                    if let systemImage {
                        Image(systemName: systemImage).imageScale(.small)
                    }
                    Text(title)
                }
                .foregroundStyle(.secondary)
                Spacer(minLength: DS.Spacing.s)
                value
                    .monospacedDigit()
                    .foregroundStyle(level == .normal ? Color.primary : level.tone.color)
            }
            .font(.subheadline)

            if let fraction {
                ProgressView(value: min(1, max(0, fraction)))
                    .progressViewStyle(.linear)
                    .tint(level.tone.color)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(value)
    }
}

#Preview {
    VStack(spacing: 20) {
        UsageBar("Projects", systemImage: "square.stack.3d.up", value: Text(verbatim: "3 of 10"), fraction: 0.3)
        UsageBar("Cloud workspace hours", systemImage: "clock", value: Text(verbatim: "2.6 of 3"), fraction: 0.87)
        UsageBar("Cloud workspace hours", systemImage: "clock", value: Text(verbatim: "3 of 3"), fraction: 1)
        UsageBar("Cloud workspace hours", systemImage: "clock", value: Text("Unlimited"), fraction: nil)
    }
    .padding()
}
