import SwiftUI

/// Full-area error with a retry button.
public struct ErrorStateView: View {
    private let error: APIError
    private let retry: (() -> Void)?

    public init(error: APIError, retry: (() -> Void)? = nil) {
        self.error = error
        self.retry = retry
    }

    public var body: some View {
        ContentUnavailableView {
            Label("Couldn't Load", systemImage: "wifi.exclamationmark")
        } description: {
            Text(verbatim: error.userMessage)
        } actions: {
            if let retry {
                Button("Try Again", action: retry)
                    .buttonStyle(.bordered)
            }
        }
    }
}

/// Placeholder body for a feature that has not been built yet.
public struct ComingSoonView: View {
    private let title: LocalizedStringKey
    private let systemImage: String

    public init(_ title: LocalizedStringKey, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    public var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text("Coming soon")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Presents an alert for an optional error message and clears it on dismissal.
extension View {
    public func errorAlert(_ title: LocalizedStringKey, message: Binding<String?>) -> some View {
        alert(title, isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: message.wrappedValue ?? "")
        }
    }
}
