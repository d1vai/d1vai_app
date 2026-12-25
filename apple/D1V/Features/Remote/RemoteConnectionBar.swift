#if os(iOS)
import SwiftUI

/// Under the title while the computer is not connected.
struct RemoteConnectionBar: View {
    let session: RemoteComputerSession
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let model = RemoteConnectionBarModel(session.state) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.s))
                : AnyLayout(HStackLayout(spacing: DS.Spacing.s))
            layout {
                HStack(spacing: DS.Spacing.s) {
                    if model.isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: model.message)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.canRetry {
                    Button("Retry") { session.retry() }
                        .fontWeight(.semibold)
                        .buttonStyle(.borderless)
                }
            }
            .font(.subheadline)
            .padding(.horizontal, DS.Spacing.l)
            .padding(.vertical, DS.Spacing.m)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .contain)
        }
    }
}
#endif
