import SwiftUI

/// Whether a control that needs the D1V server is usable, and how to say why not.
public enum OnlineGate: Equatable, Sendable {
    case enabled
    /// No connection: dimmed, with a `wifi.slash` badge on hover.
    case offline
    /// Online but nobody is signed in (local workbench without an account).
    case needsAccount

    public static func make(requiresCloud: Bool, availability: CloudAvailability) -> OnlineGate {
        guard requiresCloud else { return .enabled }
        switch availability {
        case .available: return .enabled
        case .offline: return .offline
        case .signedOut: return .needsAccount
        }
    }

    public var isBlocked: Bool { self != .enabled }

    /// The badge shown on hover (always on touch screens).
    public var systemImage: String? {
        switch self {
        case .enabled: nil
        case .offline: "wifi.slash"
        case .needsAccount: "person.crop.circle.badge.exclamationmark"
        }
    }

    /// The tooltip and accessibility hint.
    public var message: LocalizedStringKey? {
        switch self {
        case .enabled: nil
        case .offline: "Needs an internet connection"
        case .needsAccount: "Sign in to D1V to use this"
        }
    }

    /// The same as a plain string (menus take strings).
    public var messageString: String? {
        switch self {
        case .enabled: nil
        case .offline: String(localized: "Needs an internet connection")
        case .needsAccount: String(localized: "Sign in to D1V to use this")
        }
    }

    /// Icon for a menu item: the badge when blocked, else the item's own.
    public func menuIcon(_ systemImage: String) -> String {
        self.systemImage ?? systemImage
    }
}

extension View {
    /// Marks a control that needs the D1V server. While offline (or with no account) it is
    /// dimmed and disabled; hovering shows a `wifi.slash` badge and the tooltip "Needs an
    /// internet connection". It enables itself again when the connection comes back.
    ///
    /// Pass `false` to keep a control enabled when only some of its kind need the server.
    public func requiresOnline(_ requiresCloud: Bool = true) -> some View {
        modifier(RequiresOnlineModifier(requiresCloud: requiresCloud))
    }
}

struct RequiresOnlineModifier: ViewModifier {
    let requiresCloud: Bool
    @Environment(\.cloudAvailability) private var availability
    @State private var hovering: Bool

    /// `hovering` starts the pointer over the control (snapshots of the hover badge).
    init(requiresCloud: Bool, hovering: Bool = false) {
        self.requiresCloud = requiresCloud
        _hovering = State(initialValue: hovering)
    }

    static let dimmedOpacity = 0.42

    func body(content: Content) -> some View {
        let gate = OnlineGate.make(requiresCloud: requiresCloud, availability: availability)
        if gate.isBlocked {
            content
                .disabled(true)
                .opacity(Self.dimmedOpacity)
                .overlay(alignment: .trailing) {
                    if showsBadge, let symbol = gate.systemImage {
                        Image(systemName: symbol)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 6)
                            .transition(.opacity)
                            .accessibilityHidden(true)
                    }
                }
                // Hover and the tooltip sit outside `disabled`, so they still work.
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .help(Text(gate.message ?? ""))
                .accessibilityHint(Text(gate.message ?? ""))
        } else {
            content
        }
    }

    private var showsBadge: Bool {
        #if os(macOS)
        hovering
        #else
        true
        #endif
    }
}

/// A one-line notice over a cloud screen while offline: what is shown is the last saved data.
struct OfflineBanner: View {
    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: "wifi.slash")
                .foregroundStyle(.orange)
            Text("You're offline. Showing saved data; changes need an internet connection.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.s)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }
}
