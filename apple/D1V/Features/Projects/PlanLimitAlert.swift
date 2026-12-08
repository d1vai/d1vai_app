import SwiftUI

extension View {
    /// The upgrade prompt for plan-limit errors (business codes 40301 and 40302).
    ///
    /// Usage: catch an `APIError` where `isPlanLimit` is true, store it, and bind it here.
    /// "View Plans" opens Plan & Usage through the router; `onUpgrade` runs first (dismiss a sheet there).
    func planLimitAlert(error: Binding<APIError?>, onUpgrade: (() -> Void)? = nil) -> some View {
        modifier(PlanLimitAlert(error: error, onUpgrade: onUpgrade))
    }

    /// Variant for a known limit that is checked before calling the server.
    func planLimitAlert(isPresented: Binding<Bool>, error: APIError, onUpgrade: (() -> Void)? = nil) -> some View {
        planLimitAlert(
            error: Binding(get: { isPresented.wrappedValue ? error : nil }, set: { if $0 == nil { isPresented.wrappedValue = false } }),
            onUpgrade: onUpgrade
        )
    }
}

private struct PlanLimitAlert: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Binding var error: APIError?
    let onUpgrade: (() -> Void)?

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { error?.isPlanLimit == true }, set: { if !$0 { error = nil } })) {
            Button("View Plans") {
                onUpgrade?()
                router.open(.plan)
            }
            .keyboardShortcut(.defaultAction)
            Button("Not Now", role: .cancel) {}
        } message: {
            message
        }
    }

    private var title: LocalizedStringKey {
        if case .workspaceHoursExhausted = error { return "Cloud Workspace Hours Used Up" }
        return "Project Limit Reached"
    }

    /// The server's message is English only, so the app shows its own localized text.
    private var message: Text {
        if case .workspaceHoursExhausted = error {
            return Text("You've used this month's cloud workspace hours. Upgrade your plan for more, or keep developing locally with the d1v CLI.")
        }
        return Text("You've reached the number of projects your plan allows. Upgrade your plan to create more.")
    }
}
