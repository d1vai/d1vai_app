import SwiftUI

/// App settings. Sidebar destination on iPad / Mac, sheet on iPhone; hosted in a navigation stack.
struct SettingsView: View {
    init() {}

    var body: some View {
        ComingSoonView("Settings", systemImage: "gearshape")
            .navigationTitle("Settings")
    }
}
