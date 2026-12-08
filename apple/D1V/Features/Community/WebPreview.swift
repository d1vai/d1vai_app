import SwiftUI
import WebKit

/// What a `WebPreview` shows.
enum WebPreviewContent: Equatable {
    case url(URL)
    /// Inline markup, used for demo mode so no page is fetched.
    case html(String)
}

/// A web view for live previews of components and shared apps.
@MainActor
struct WebPreview {
    let content: WebPreviewContent
    @Binding var isLoading: Bool
    @Binding var failed: Bool
    /// Change to reload the page.
    var reloadToken = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    private func makeView(_ coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = coordinator
        view.allowsBackForwardNavigationGestures = false
        #if os(iOS)
        view.isOpaque = false
        view.backgroundColor = .clear
        #endif
        load(in: view, coordinator: coordinator)
        return view
    }

    @MainActor
    private func update(_ view: WKWebView, _ coordinator: Coordinator) {
        coordinator.parent = self
        if coordinator.loaded != content || coordinator.reloadToken != reloadToken {
            load(in: view, coordinator: coordinator)
        }
    }

    @MainActor
    private func load(in view: WKWebView, coordinator: Coordinator) {
        coordinator.loaded = content
        coordinator.reloadToken = reloadToken
        switch content {
        case .url(let url): view.load(URLRequest(url: url, timeoutInterval: 30))
        case .html(let html): view.loadHTMLString(html, baseURL: nil)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: WebPreview
        var loaded: WebPreviewContent?
        var reloadToken = 0

        init(_ parent: WebPreview) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
            parent.failed = false
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finish(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finish(error)
        }

        private func finish(_ error: Error) {
            parent.isLoading = false
            if (error as NSError).code != NSURLErrorCancelled { parent.failed = true }
        }
    }
}

#if os(iOS)
extension WebPreview: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeView(context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) { update(view, context.coordinator) }
}
#else
extension WebPreview: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeView(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) { update(view, context.coordinator) }
}
#endif

/// A web preview with loading and failure states, a reload button and an "open in browser" link.
struct WebPreviewPane: View {
    let content: WebPreviewContent
    @State private var isLoading = true
    @State private var failed = false
    @State private var reloadToken = 0

    var body: some View {
        ZStack {
            WebPreview(content: content, isLoading: $isLoading, failed: $failed, reloadToken: reloadToken)
                .opacity(failed ? 0 : 1)
            if failed {
                ContentUnavailableView {
                    Label("Preview Unavailable", systemImage: "rectangle.slash")
                } description: {
                    Text("The preview couldn't be loaded. Check your connection and try again.")
                } actions: {
                    Button("Try Again") { reloadToken += 1 }
                        .buttonStyle(.bordered)
                }
            } else if isLoading {
                ProgressView()
                    .padding(DS.Spacing.l)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            }
        }
    }
}
