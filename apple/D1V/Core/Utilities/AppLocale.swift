import Foundation

/// The language the UI is actually shown in, as a BCP-47 tag (for example `en`, `zh-Hans`).
public enum AppLocale {
    public static var languageTag: String {
        Bundle.main.preferredLocalizations.first ?? "en"
    }
}

#if os(macOS)
import AppKit

/// The language picked in Settings, stored the way the system's own per-app language setting
/// stores it (`AppleLanguages` in the app's defaults), so the two stay one choice.
public enum AppLanguage {
    /// The picker's tag for "follow the system".
    public static let system = ""
    private static let key = "AppleLanguages"

    /// Languages the app is translated into, the development language first.
    public static var available: [String] {
        let codes = Bundle.main.localizations.filter { $0 != "Base" }
        let development = Bundle.main.developmentLocalization ?? "en"
        return codes.sorted { ($0 != development ? 1 : 0, $0) < ($1 != development ? 1 : 0, $1) }
    }

    /// The language's name in that language, such as "简体中文".
    public static func name(of code: String) -> String {
        Locale(identifier: code).localizedString(forIdentifier: code)?.localizedCapitalized ?? code
    }

    /// The language set for this app alone, or nil while it follows the system.
    public static var override: String? {
        get {
            let own = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[key] as? [String]
            return own?.first.flatMap { code in available.first { $0 == code } ?? available.first { code.hasPrefix($0) } }
        }
        set {
            if let newValue {
                UserDefaults.standard.set([newValue], forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    /// Opens a fresh copy of the app and quits this one, so the new language takes effect.
    public static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
#endif
