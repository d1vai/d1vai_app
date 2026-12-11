#if os(macOS)
import LocalAuthentication

/// Touch ID, or the login password on a Mac without it (`.deviceOwnerAuthentication`).
enum DeviceOwnerAuthenticator {
    /// Shows the system sheet ("D1V is trying to <reason>"). False when cancelled, failed or unavailable.
    @MainActor
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }

    /// True when Touch ID is enrolled (otherwise the login password is asked for).
    static var hasBiometrics: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }
}
#endif
