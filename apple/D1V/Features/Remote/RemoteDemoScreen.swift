#if os(iOS) && DEBUG
import Foundation

/// `-demoRemoteScreen <name>` with `-demoMode 1 -demoRoute computers` opens a screen directly, for
/// screenshots: `list`, `pair`, `offline-alert`, `offline`, `sessions`, `new`, `chat`, `docs`,
/// `release`, `diff`, `plan`, `models`, `permissions`, `bypass`, `commands`, `keyboard`, and with one
/// computer the plan pauses `paused` (the dialog), `paused-list`, `paused-sessions`. `-demoRemoteAuth 1`
/// stands in for Face ID; `-demoRemoteAccess view|full` changes the level.
@MainActor
enum RemoteDemoScreen {
    /// The screens that open something, outermost first; each takes its step once.
    enum Step: CaseIterable { case computers, sessions, conversation, composer, permissions }

    private static var taken: Set<Step> = []

    static func take(_ step: Step) -> String? {
        guard DemoMode.isEnabled, let screen = UserDefaults.standard.string(forKey: "demoRemoteScreen"),
              !taken.contains(step) else { return nil }
        taken.insert(step)
        return screen
    }

    static var fakesOwner: Bool { DemoMode.isEnabled && UserDefaults.standard.bool(forKey: "demoRemoteAuth") }
}

struct RemoteDemoOwner: RemoteOwnerAuthenticating {
    var canAuthenticate: Bool { true }
    func authenticate(reason: String) async -> Bool { true }
}
#endif
