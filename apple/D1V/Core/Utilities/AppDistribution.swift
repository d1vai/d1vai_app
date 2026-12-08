import Foundation

/// How this build reaches users.
public enum AppDistribution {
    /// True for the macOS Developer ID (dmg) build, compiled with `DIRECT_DISTRIBUTION`.
    /// That build has no StoreKit: purchases go through web checkout.
    public static let isDirect: Bool = {
        #if DIRECT_DISTRIBUTION
        return true
        #else
        return false
        #endif
    }()

    /// True when in-app purchases through the App Store are available.
    public static var usesStoreKit: Bool { !isDirect }
}
