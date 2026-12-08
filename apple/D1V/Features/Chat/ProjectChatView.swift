import SwiftUI

/// AI chat for a project. Hosted inside an existing navigation stack.
struct ProjectChatView: View {
    let project: Project

    init(project: Project) {
        self.project = project
    }

    var body: some View {
        ComingSoonView("Chat", systemImage: "bubble.left.and.text.bubble.right")
            .navigationTitle(Text(verbatim: project.name))
            .inlineNavigationTitle()
    }
}
