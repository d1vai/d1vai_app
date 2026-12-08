import SwiftUI

/// Upgrade screen listing the paid plans. Present it as a sheet; it provides its own navigation stack.
struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss

    init() {}

    var body: some View {
        NavigationStack {
            ComingSoonView("Upgrade", systemImage: "sparkles")
                .navigationTitle("Upgrade")
                .inlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
        }
    }
}
