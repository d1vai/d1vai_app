import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Formatting shared by the Plan, paywall and account screens.
enum PlanFormat {
    /// Wallet credit is always held in US dollars.
    static func usd(_ value: Double, fraction: ClosedRange<Int> = 2...2) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(fraction)))
    }

    static func usd(_ value: Decimal) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(0...2)))
    }

    static func day(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    static func tokens(_ count: Int) -> String {
        count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }

    /// "Basic", "Standard" or "Performance" for a `workspace_profile` value.
    static func profileName(_ profile: String) -> LocalizedStringKey {
        switch profile.lowercased() {
        case "performance": return "Performance"
        case "standard": return "Standard"
        default: return "Basic"
        }
    }

    /// One line describing where the plan comes from and how long it lasts.
    static func sourceLine(for membership: Membership) -> Text {
        if membership.plan == .free {
            return Text("AI usage is paid from your wallet as you go.")
        }
        if membership.source == "grant" {
            if let date = membership.expirationDate {
                return Text("Granted by D1V · until \(day(date))")
            }
            return Text("Granted by D1V · no end date")
        }
        if let date = membership.expirationDate {
            return Text("Current period ends \(day(date))")
        }
        return Text("Active subscription")
    }
}

/// Small capsule marking an allowance as a limited-time offer.
struct LimitedTimeTag: View {
    var body: some View {
        Text("Limited-time")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(Color.orange)
            .background(Color.orange.opacity(0.15), in: Capsule())
            .accessibilityLabel(Text("Limited-time offer"))
    }
}

enum Haptics {
    @MainActor
    static func success() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    @MainActor
    static func warning() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        #endif
    }
}

enum Pasteboard {
    @MainActor
    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

#if DEBUG
/// `-demoRoute <name>` opens a deep screen directly, for screenshots.
enum DemoRoute {
    static var current: String? {
        guard DemoMode.isEnabled else { return nil }
        return UserDefaults.standard.string(forKey: "demoRoute")?.lowercased()
    }

    /// Returns true once for the given route name.
    @MainActor
    static func consume(_ name: String) -> Bool {
        guard current == name, !consumed.contains(name) else { return false }
        consumed.insert(name)
        return true
    }

    /// Returns true the first time it is called with `key`.
    @MainActor
    static func once(_ key: String) -> Bool {
        consumed.insert(key).inserted
    }

    @MainActor private static var consumed = Set<String>()
}
#endif

/// App-wide hooks owned by the Plan and Settings features: applies the chosen appearance, keeps
/// App Store entitlements in step with the server, and opens `-demoRoute` screens in demo mode.
struct CommerceLifecycle: ViewModifier {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system.rawValue
    @State private var lastEntitlementSync = Date.distantPast

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(AppAppearance(rawValue: appearance)?.colorScheme)
            .task { environment.purchases.start() }
            .task(id: environment.auth.phase) {
                guard environment.auth.phase == .signedIn else { return }
                lastEntitlementSync = Date()
                await environment.purchases.syncEntitlements()
                #if DEBUG
                openDemoRoute()
                #endif
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, environment.auth.isSignedIn else { return }
                // A Mac window becomes active every time it is clicked or switched to, and each
                // sync reports to the server, so it runs at most once a minute.
                guard Date().timeIntervalSince(lastEntitlementSync) >= 60 else { return }
                lastEntitlementSync = Date()
                Task { await environment.purchases.syncEntitlements() }
            }
    }

    #if DEBUG
    private func openDemoRoute() {
        guard let route = DemoRoute.current else { return }
        switch route {
        case "plan", "paywall", "usage", "credits", "orders":
            environment.router.open(.plan)
        case "settings":
            environment.router.open(.settings)
        case "apikeys-new":
            environment.router.open(.account)
        default:
            // Account sub-screens (`profile`, `apikeys`, `apikeys-new` …) belong here. `chat`,
            // `terminal-…`, `community-…` and the shell sheets are opened by their own features
            // and must not be sent to Settings.
            let name = route.split(separator: "-").first.map(String.init) ?? route
            if route == "account" || AccountDestination(rawValue: route) != nil || AccountDestination(rawValue: name) != nil {
                environment.router.open(.account)
            } else if let destination = AppRoute(rawValue: route) {
                environment.router.open(destination)
            }
        }
    }
    #endif
}

/// Light, dark or system appearance, stored in user defaults.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "app_appearance"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}
