#if os(macOS)
import SwiftUI

extension LocalRemoteAccess {
    var title: String {
        switch self {
        case .view: String(localized: "View Only")
        // "Control" alone is already the name of the keyboard key in the catalog.
        case .control: String(localized: "remote.access.control", defaultValue: "Control")
        case .full: String(localized: "Full Control")
        case .unknown: String(localized: "Unknown")
        }
    }

    var explanation: String {
        switch self {
        case .view: String(localized: "See sessions and progress. Cannot send or approve.")
        case .control: String(localized: "Send messages, start sessions, approve once.")
        case .full: String(localized: "Also Bypass Permissions mode and Always Allow.")
        case .unknown: String(localized: "Set by a newer version of D1V.")
        }
    }
}

enum CloudComputerDevice {
    /// The symbol of a device, by what it says it is.
    static func symbol(platform: String, model: String) -> String {
        if platform == "ipados" || model.hasPrefix("iPad") { return "ipad" }
        if platform == "ios" { return "iphone" }
        return "smartphone"
    }

    /// Asks the user to compare the code with the one on that device.
    static func compare(platform: String, model: String) -> String {
        let name: String
        switch symbol(platform: platform, model: model) {
        case "iphone": name = "iPhone"
        case "ipad": name = "iPad"
        default: return String(localized: "Check that your phone shows the same code")
        }
        return String(localized: "Check that your \(name) shows the same code")
    }

    /// "482 193".
    static func code(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }

    static func seen(_ device: LocalRemoteDevice, now: Date = Date()) -> String {
        if device.online { return String(localized: "Connected now") }
        guard device.lastSeenAt > 0 else { return String(localized: "Never connected") }
        let date = min(Date(timeIntervalSince1970: Double(device.lastSeenAt) / 1_000), now.addingTimeInterval(-60))
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        formatter.dateTimeStyle = .named
        let when = formatter.localizedString(for: date, relativeTo: now)
        return String(localized: "Last seen \(when)")
    }
}
#endif
