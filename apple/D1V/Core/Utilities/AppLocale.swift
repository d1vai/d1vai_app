import Foundation

/// The language the UI is actually shown in, as a BCP-47 tag (for example `en`, `zh-Hans`).
public enum AppLocale {
    public static var languageTag: String {
        Bundle.main.preferredLocalizations.first ?? "en"
    }
}
