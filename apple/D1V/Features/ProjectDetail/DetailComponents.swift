import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif


extension ProjectDetailStore {
    /// Copies text and confirms it with a toast.
    func copy(_ text: String) {
        Pasteboard.copy(text)
        toast = String(localized: "Copied")
    }
}

/// Renders a `LoadingState`: skeleton rows while loading, an error with retry, or the content.
struct LoadStateView<Value, Content: View>: View {
    let state: LoadingState<Value>
    let retry: () -> Void
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        switch state {
        case .idle, .loading:
            SkeletonList()
        case .failed(let error):
            ErrorStateView(error: error, retry: retry)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let value):
            content(value)
        }
    }
}

/// Placeholder rows shown before the first result arrives.
struct SkeletonList: View {
    var rows = 6

    var body: some View {
        List {
            ForEach(0..<rows, id: \.self) { _ in
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Text(verbatim: "Placeholder title text")
                        .font(.headline)
                    Text(verbatim: "Secondary placeholder line with details")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, DS.Spacing.xs)
            }
        }
        .platformGroupedListStyle()
        .redacted(reason: .placeholder)
        .disabled(true)
        .accessibilityHidden(true)
    }
}

/// A number with a caption, used in grids of key figures.
struct MetricTile: View {
    let title: LocalizedStringKey
    let value: String
    var systemImage: String?
    var tone: Tone = .neutral

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.xs) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .imageScale(.small)
                        .foregroundStyle(tone.color)
                }
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Spacing.m)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(.quaternary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Lays four metric tiles out in one row when they fit, otherwise two by two. (An adaptive grid
/// leaves a single tile on its own row at in-between widths, such as an iPad with the sidebar open.)
struct MetricGrid<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var width: CGFloat = 0

    private static var minTileWidth: CGFloat { 132 }
    private static var spacing: CGFloat { DS.Spacing.m }

    private var columns: [GridItem] {
        let fitsFour = width >= MetricGrid.minTileWidth * 4 + MetricGrid.spacing * 3
        return Array(repeating: GridItem(.flexible(minimum: 0), spacing: MetricGrid.spacing), count: fitsFour ? 4 : 2)
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: MetricGrid.spacing) {
            content
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// A web address with open, copy and share actions.
struct LinkRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let url: URL
    let store: ProjectDetailStore
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(verbatim: url.host() ?? url.absoluteString)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } icon: {
                Image(systemName: systemImage)
            }
            Spacer(minLength: DS.Spacing.s)
            Menu {
                actions
            } label: {
                Image(systemName: "ellipsis.circle")
                    .imageScale(.large)
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(Text("Link Actions"))
        }
        .contextMenu { actions }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var actions: some View {
        Button {
            openURL(url)
        } label: {
            Label("Open in Browser", systemImage: "safari")
        }
        Button {
            store.copy(url.absoluteString)
        } label: {
            Label("Copy Link", systemImage: "doc.on.doc")
        }
        ShareLink(item: url) {
            Label("Share…", systemImage: "square.and.arrow.up")
        }
    }
}

/// A small symbol tight against its text, for metadata lines.
struct IconText: View {
    private let text: Text
    private let systemImage: String

    init(_ title: LocalizedStringKey, systemImage: String) {
        self.text = Text(title)
        self.systemImage = systemImage
    }

    init(verbatim title: String, systemImage: String) {
        self.text = Text(verbatim: title)
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage).imageScale(.small)
            text
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// Status pill for a deployment.
struct DeploymentStatusPill: View {
    let status: ProjectDeployment.Status

    var body: some View {
        switch status {
        case .pending: StatusPill("Queued", systemImage: "clock", tone: .warning)
        case .building: StatusPill("Building", systemImage: "hammer", tone: .warning)
        case .deploying: StatusPill("Deploying", systemImage: "arrow.up.circle", tone: .warning)
        case .success: StatusPill("Ready", systemImage: "checkmark.circle", tone: .success)
        case .failed: StatusPill("Failed", systemImage: "exclamationmark.triangle", tone: .danger)
        case .cancelled: StatusPill("Cancelled", systemImage: "xmark.circle", tone: .neutral)
        case .other(let raw): StatusPill(verbatim: raw.capitalized)
        }
    }
}

/// "Production" or "Preview".
struct EnvironmentPill: View {
    let isProduction: Bool

    var body: some View {
        if isProduction {
            StatusPill("Production", systemImage: "globe", tone: .info)
        } else {
            StatusPill("Preview", systemImage: "eye", tone: .neutral)
        }
    }
}

/// An integration that has not been switched on yet, with the button that does it.
struct ActivationView: View {
    let title: LocalizedStringKey
    let systemImage: String
    let message: LocalizedStringKey
    let actionTitle: LocalizedStringKey
    let isWorking: Bool
    let action: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            if isWorking {
                ProgressView()
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Row that sends the user to the website for something the app does not do.
struct WebOnlyRow: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let url: URL
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            openURL(url)
        } label: {
            HStack(spacing: DS.Spacing.m) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .foregroundStyle(Color.primary)
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                } icon: {
                    Image(systemName: "safari")
                }
                Spacer(minLength: DS.Spacing.s)
                Image(systemName: "arrow.up.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Opens the website"))
    }
}

/// Byte counts, money and compact numbers formatted for display.
enum Format {
    static func bytes(_ value: Double) -> String {
        Int64(value).formatted(.byteCount(style: .file))
    }

    static func count(_ value: Int) -> String {
        value.formatted(.number.notation(.compactName))
    }

    static func money(_ amount: Double, currency: String) -> String {
        amount.formatted(.currency(code: currency.isEmpty ? "USD" : currency))
    }

    static func relative(_ date: Date?) -> String? {
        date.map { $0.formatted(.relative(presentation: .named)) }
    }

    static func duration(seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
}

private struct ToastModifier: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let message {
                    Label {
                        Text(verbatim: message)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, DS.Spacing.l)
                    .padding(.vertical, DS.Spacing.s)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                    .padding(.bottom, DS.Spacing.xl)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityAddTraits(.isStaticText)
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(1.8))
                        if !Task.isCancelled { self.message = nil }
                    }
                }
            }
            .animation(.snappy, value: message)
            .sensoryFeedback(.success, trigger: message) { _, new in new != nil }
    }
}

/// Several screens of one project are on the navigation stack at once and share a store, so only
/// the screen that is currently visible presents the store's toast and alerts.
private struct DetailChrome: ViewModifier {
    @Bindable var store: ProjectDetailStore
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .modifier(ToastModifier(message: isVisible ? $store.toast : .constant(nil)))
            .errorAlert("Something Went Wrong", message: isVisible ? $store.errorMessage : .constant(nil))
            .planLimitAlert(error: isVisible ? $store.limitError : .constant(nil))
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
    }
}

extension View {
    /// Toast, error alert and plan-limit prompt for a screen backed by a `ProjectDetailStore`.
    func detailChrome(_ store: ProjectDetailStore) -> some View {
        modifier(DetailChrome(store: store))
    }

    /// Keeps forms and lists from stretching across a wide window.
    func readableContentWidth(_ width: CGFloat = 720) -> some View {
        frame(maxWidth: width).frame(maxWidth: .infinity)
    }
}

/// Readable name for the hosting provider's build state while a preview deploys.
enum PreviewStage {
    static func text(_ stage: String) -> Text {
        switch stage.uppercased() {
        case "QUEUED": return Text("Queued")
        case "BUILDING": return Text("Building")
        case "INITIALIZING": return Text("Starting")
        default: return Text(verbatim: stage.capitalized)
        }
    }
}

/// Width thresholds. Layout follows the measured width, not the size class: an iPad with the app
/// sidebar open, or a narrow Mac window, has less room than "regular" suggests.
enum DetailLayout {
    /// From here the section column sits next to the section.
    static let sideColumnMinWidth: CGFloat = 700
    /// From here lists become multi-column tables.
    static let tableMinWidth: CGFloat = 560
}
