#if os(macOS)
import Foundation
import UserNotifications

/// Posts the local-workbench notifications and routes clicks and buttons back to the app.
///
/// Categories are registered once at launch; permission is asked the first time a
/// notification would be shown, not before.
@MainActor
final class SystemNotificationController: NSObject, UNUserNotificationCenterDelegate {
    private enum Authorization { case unknown, allowed, denied }

    private var authorization: Authorization = .unknown
    private var installed = false
    /// Called with what a click or button asks for.
    var onResponse: ((SystemNotificationResponse) -> Void)?

    private var center: UNUserNotificationCenter { .current() }

    func install() {
        guard !installed else { return }
        installed = true
        center.delegate = self
        center.setNotificationCategories(Self.categories)
    }

    nonisolated static var categories: Set<UNNotificationCategory> {
        let allow = UNNotificationAction(identifier: SystemNotificationAction.allowOnce, title: String(localized: "Allow Once"), options: [])
        let reject = UNNotificationAction(identifier: SystemNotificationAction.reject, title: String(localized: "Reject"), options: [.destructive])
        let rejectWithNote = UNTextInputNotificationAction(
            identifier: SystemNotificationAction.rejectWithNote, title: String(localized: "Reject with Note…"), options: [],
            textInputButtonTitle: String(localized: "Send"),
            textInputPlaceholder: String(localized: "Tell the agent what to do instead…"))
        return Set(SystemNotificationKind.allCases.map { kind in
            UNNotificationCategory(identifier: kind.rawValue, actions: kind == .approval ? [allow, reject, rejectWithNote] : [],
                                   intentIdentifiers: [], options: [])
        })
    }

    func post(_ requests: [SystemNotificationRequest]) {
        guard !requests.isEmpty else { return }
        Task {
            guard await authorize() else { return }
            for request in requests {
                try? await center.add(Self.notificationRequest(request))
            }
        }
    }

    /// Takes back delivered notifications (an approval answered elsewhere).
    func remove(_ identifiers: [String]) {
        guard !identifiers.isEmpty, authorization == .allowed else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private func authorize() async -> Bool {
        switch authorization {
        case .allowed: return true
        case .denied: return false
        case .unknown: break
        }
        let settings = await center.notificationSettings()
        let granted: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional: granted = true
        case .notDetermined: granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        default: granted = false
        }
        authorization = granted ? .allowed : .denied
        return granted
    }

    /// Lets the next notification check permission again (the user may have changed it in System Settings).
    func resetAuthorizationCache() {
        if authorization == .denied { authorization = .unknown }
    }

    static func notificationRequest(_ request: SystemNotificationRequest) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = request.title
        if let subtitle = request.subtitle { content.subtitle = subtitle }
        content.body = request.body
        content.threadIdentifier = request.threadIdentifier
        content.categoryIdentifier = request.kind.rawValue
        content.userInfo = request.payload.userInfo
        content.sound = request.kind == .approval ? .default : nil
        return UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil)
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Only posted when the policy allowed it, so show it even while D1V is frontmost.
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let payload = SystemNotificationPayload(userInfo: response.notification.request.content.userInfo)
        let userText = (response as? UNTextInputNotificationResponse)?.userText
        let result = SystemNotificationPolicy.response(actionIdentifier: action, payload: payload, userText: userText)
        completionHandler()
        Task { @MainActor in self.onResponse?(result) }
    }
}
#endif
