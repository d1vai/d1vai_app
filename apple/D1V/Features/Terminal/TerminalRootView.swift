import SwiftUI

/// Terminal tab: shell sessions for the user's workspaces. Hosted in a navigation stack.
struct TerminalRootView: View {
    init() {}

    var body: some View {
        ComingSoonView("Terminal", systemImage: "terminal")
            .navigationTitle("Terminal")
    }
}
