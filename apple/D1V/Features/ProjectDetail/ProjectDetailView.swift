import SwiftUI

/// Project detail screen. Pushed onto the Projects stack; do not wrap in a `NavigationStack`.
struct ProjectDetailView: View {
    let project: Project

    init(project: Project) {
        self.project = project
    }

    var body: some View {
        // Placeholder until the project detail screen lands: go straight to the chat.
        ProjectChatView(project: project)
    }
}
