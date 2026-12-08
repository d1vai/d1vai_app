import SwiftUI

/// Community tab: shared projects, components and skills. Hosted in a navigation stack.
struct CommunityView: View {
    init() {}

    var body: some View {
        ComingSoonView("Community", systemImage: "person.2")
            .navigationTitle("Community")
    }
}
