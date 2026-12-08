import SwiftUI

/// Plan & Usage screen: current plan, limits, usage and the entry point to upgrading.
/// Shown from the sidebar on iPad / Mac and as a sheet on iPhone; hosted in a navigation stack.
struct PlanUsageView: View {
    init() {}

    var body: some View {
        ComingSoonView("Plan & Usage", systemImage: "chart.bar.doc.horizontal")
            .navigationTitle("Plan & Usage")
    }
}
