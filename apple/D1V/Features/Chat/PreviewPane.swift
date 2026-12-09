import Observation
import SwiftUI
import WebKit

/// Owns the web view of the preview and mirrors its navigation state.
@MainActor
@Observable
final class WebPageModel: NSObject, WKNavigationDelegate {
    @ObservationIgnored let webView: WKWebView
    private(set) var isLoading = false
    private(set) var failure: String?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        #if os(iOS)
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
    }

    func load(_ url: URL) {
        failure = nil
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    func loadHTML(_ html: String) {
        failure = nil
        webView.loadHTMLString(html, baseURL: nil)
    }

    func reload() {
        failure = nil
        if webView.url == nil { return }
        webView.reloadFromOrigin()
    }

    nonisolated func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        Task { @MainActor in self.isLoading = true }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.isLoading = false }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.finish(with: error) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.finish(with: error) }
    }

    private func finish(with error: Error) {
        isLoading = false
        if (error as NSError).code == NSURLErrorCancelled { return }
        failure = error.localizedDescription
    }
}

#if os(iOS)
private struct PlatformWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
private struct PlatformWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif

/// Viewport widths for checking a responsive layout.
enum PreviewWidth: String, CaseIterable, Identifiable {
    case phone, tablet, desktop

    var id: String { rawValue }

    var points: CGFloat? {
        switch self {
        case .phone: return 390
        case .tablet: return 820
        case .desktop: return nil
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .phone: return "Phone"
        case .tablet: return "Tablet"
        case .desktop: return "Desktop"
        }
    }

    var symbol: String {
        switch self {
        case .phone: return "iphone"
        case .tablet: return "ipad"
        case .desktop: return "desktopcomputer"
        }
    }
}

/// The project's deployed preview in a web view, with a read-only address bar.
struct PreviewPane: View {
    let store: ChatStore
    var isDemo = false
    /// Asks the agent to deploy (fills the composer and returns to the chat).
    var askToDeploy: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var page = WebPageModel()
    @State private var width: PreviewWidth = .desktop
    @State private var loadedURL: URL?

    var body: some View {
        Group {
            if let url = store.previewURL {
                VStack(spacing: 0) {
                    GeometryReader { geometry in
                        VStack(spacing: 0) {
                            addressBar(url: url, showsWidths: geometry.size.width >= 560)
                            Divider()
                            webContent(available: geometry.size.width)
                        }
                    }
                }
                .task(id: url) { load(url) }
                .onChange(of: store.previewRevision) { page.reload() }
            } else {
                ContentUnavailableView {
                    Label("No Preview Yet", systemImage: "safari")
                } description: {
                    Text("The preview appears here after the agent deploys the project.")
                } actions: {
                    Button("Ask the Agent to Deploy", action: askToDeploy)
                        .buttonStyle(.bordered)
                        .disabled(!store.canCompose)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func load(_ url: URL) {
        guard loadedURL != url else { return }
        loadedURL = url
        #if DEBUG
        if isDemo {
            page.loadHTML(DemoChat.previewHTML)
            return
        }
        #endif
        page.load(url)
    }

    private func addressBar(url: URL, showsWidths: Bool) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                if page.isLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: url.scheme == "https" ? "lock.fill" : "globe")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: (url.host ?? url.absoluteString) + (url.path == "/" ? "" : url.path))
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("Address"))
            .accessibilityValue(Text(verbatim: url.absoluteString))

            if showsWidths {
                Picker(selection: $width) {
                    ForEach(PreviewWidth.allCases) { option in
                        Label(option.title, systemImage: option.symbol).tag(option)
                    }
                } label: {
                    Text("Width")
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .labelsHidden()
                .fixedSize()
                .help(Text("Preview width"))
            }

            Button {
                page.reload()
            } label: {
                Label("Reload", systemImage: "arrow.clockwise")
                    .expandedHitArea(10)
            }
            .keyboardShortcut("r", modifiers: .command)

            Menu {
                Button {
                    openURL(url)
                } label: {
                    Label("Open in Browser", systemImage: "safari")
                }
                ShareLink(item: url) {
                    Label("Share…", systemImage: "square.and.arrow.up")
                }
                Button {
                    ChatPasteboard.copy(url.absoluteString)
                } label: {
                    Label("Copy Link", systemImage: "link")
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
                    .expandedHitArea(10)
            }
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder
    private func webContent(available: CGFloat) -> some View {
        let target = width.points.map { min($0, available) }
        ZStack {
            if target != nil {
                Color.groupedBackground
            }
            PlatformWebView(webView: page.webView)
                .frame(width: target)
                .frame(maxHeight: .infinity)
                .overlay {
                    if target != nil, (target ?? 0) < available {
                        Rectangle().strokeBorder(.quaternary)
                    }
                }
            if let failure = page.failure {
                ContentUnavailableView {
                    Label("Couldn't Load the Preview", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(verbatim: failure)
                } actions: {
                    Button("Try Again") {
                        if let url = store.previewURL { page.load(url) }
                    }
                    .buttonStyle(.bordered)
                }
                .background(Color.groupedBackground)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
