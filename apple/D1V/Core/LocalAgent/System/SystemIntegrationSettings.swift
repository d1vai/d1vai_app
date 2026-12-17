#if os(macOS)
import Foundation
import ServiceManagement

/// User defaults keys of the "Local Workbench" settings section.
public enum SystemIntegrationSettings {
    public static let showMenuBarExtra = "local.system.menuBarExtra"
    public static let notifications = "local.system.notifications"
    public static let requireTouchID = "local.system.requireTouchID"
    public static let onDeviceTitles = "local.system.onDeviceTitles"
    public static let spotlight = "local.system.spotlight"
    /// Offer the agent the computer_* tools (operating other apps in the background).
    public static let computerUse = "local.system.computerUse"

    /// Hold a key and speak to operate the Mac.
    public static let voiceControl = "local.voice.enabled"
    /// `VoiceHotkey` raw value.
    public static let voiceHotkey = "local.voice.hotkey"
    /// Speech language identifier, or "auto".
    public static let voiceLanguage = "local.voice.language"
    /// Hand sentences that are not known commands to an agent session.
    public static let voiceAgent = "local.voice.agent"

    /// Values before the user changes anything.
    public static let defaults: [String: Any] = [
        showMenuBarExtra: true,
        notifications: true,
        requireTouchID: false,
        onDeviceTitles: true,
        spotlight: true,
        computerUse: true,
        voiceControl: false,
        voiceHotkey: "fn",
        voiceLanguage: "auto",
        voiceAgent: true,
    ]

    public static func register(in defaults: UserDefaults = .standard) {
        defaults.register(defaults: Self.defaults)
    }

    public static func bool(_ key: String, in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? (Self.defaults[key] as? Bool ?? false)
    }
}

/// The launch agent that keeps `d1vd` running when D1V is closed (`SMAppService.agent`).
///
/// The bundle must contain `Contents/Library/LaunchAgents/ai.d1v.d1vd.plist` and the helper
/// it names, `Contents/Helpers/d1vd`; scripts/build_dmg.sh copies both, a development build has
/// neither and the setting says so.
public enum DaemonLoginItem {
    public static let plistName = "ai.d1v.d1vd.plist"
    public static let helperPath = "Contents/Helpers/d1vd"

    /// What the setting shows.
    public enum State: Equatable, Sendable {
        /// This build does not contain the launch agent or the helper.
        case notPackaged
        case off
        case on
        /// Registered, but the user has to allow it in System Settings > Login Items.
        case needsApproval
    }

    public static func state(status: SMAppService.Status, isPackaged: Bool) -> State {
        guard isPackaged else { return .notPackaged }
        switch status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        case .notRegistered, .notFound: return .off
        @unknown default: return .off
        }
    }

    /// True when the bundle contains the launch agent plist and the helper.
    public static func isPackaged(bundle: Bundle = .main, fileManager: FileManager = .default) -> Bool {
        let contents = bundle.bundleURL
        let plist = contents.appendingPathComponent("Contents/Library/LaunchAgents/\(plistName)")
        let helper = contents.appendingPathComponent(helperPath)
        return fileManager.fileExists(atPath: plist.path) && fileManager.isExecutableFile(atPath: helper.path)
    }

    public static var service: SMAppService { .agent(plistName: plistName) }

    public static var currentState: State { state(status: service.status, isPackaged: isPackaged()) }

    /// Registers or unregisters the agent. Registering may leave it waiting for approval.
    public static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try service.register()
        } else {
            try service.unregister()
        }
    }

    /// Opens System Settings > General > Login Items.
    public static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
#endif
