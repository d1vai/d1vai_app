import SwiftUI

/// Project detail screen. Pushed onto the Projects stack; do not wrap in a `NavigationStack`.
struct ProjectDetailView: View {
    let project: Project

    init(project: Project) {
        self.project = project
    }

    var body: some View {
        ComingSoonView("Project Details", systemImage: "shippingbox")
            .navigationTitle(Text(verbatim: project.name))
            .inlineNavigationTitle()
    }
}
