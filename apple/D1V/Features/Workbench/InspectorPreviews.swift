#if os(macOS)
import AppKit
import SwiftUI

/// Capture only on minimize. Never persist a terminal, diff or private chat image to disk.
@MainActor
final class InspectorCapture {
    weak var anchor: NSView?
    private static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        cache.countLimit = 40
        return cache
    }()

    static func key(_ id: LocalSessionID, _ pane: WorkbenchInspector.Pane) -> NSString {
        "\(id)/\(pane.rawValue)" as NSString
    }

    static func preview(_ id: LocalSessionID, _ pane: WorkbenchInspector.Pane) -> NSImage? {
        images.object(forKey: key(id, pane))
    }

    func save(_ id: LocalSessionID, _ pane: WorkbenchInspector.Pane) {
        let key = Self.key(id, pane)
        Self.images.removeObject(forKey: key)
        guard pane != .simulator, let anchor, let root = anchor.window?.contentView else { return }
        let rect = root.convert(anchor.bounds, from: anchor).intersection(root.bounds)
        guard rect.width > 2, rect.height > 2,
              let bitmap = root.bitmapImageRepForCachingDisplay(in: rect) else { return }
        root.cacheDisplay(in: rect, to: bitmap)
        guard let cg = bitmap.cgImage else { return }
        let scale = min(480 / rect.width, 320 / rect.height)
        let size = CGSize(width: rect.width * scale, height: rect.height * scale)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(origin: .zero, size: size))
        if let result = context.makeImage() {
            Self.images.setObject(NSImage(cgImage: result, size: size), forKey: key, cost: result.bytesPerRow * result.height)
        }
    }
}

struct InspectorAnchor: NSViewRepresentable {
    let capture: InspectorCapture
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        capture.anchor = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { capture.anchor = view }
}

struct PreviewBar: View {
    let title: String
    let symbol: String
    let expand: () -> Void
    let restore: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(verbatim: title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Button("Expand", systemImage: "viewfinder", action: expand).help(Text("Expand"))
            Button("Open in Side Panel", systemImage: "arrow.up.right.and.arrow.down.left", action: restore)
                .help(Text("Open in Side Panel"))
            Button("Close", systemImage: "xmark", action: close).help(Text("Close"))
        }
        .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 12))
        .frame(height: 22)
    }
}

struct InspectorPreviewStack: View {
    let id: LocalSessionID
    let transcript: LocalTranscript
    let tabs: InspectorTabs
    var working = false
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        GeometryReader { area in
            ScrollView {
                VStack(alignment: .trailing, spacing: 8) {
                    AndroidEmulatorTrigger(sessionID: id, transcript: transcript, tabs: tabs, working: working)
                    if !tabs.tabs.contains(.simulator) {
                        SimulatorPreview(sessionID: id, transcript: transcript, tabs: tabs, working: working)
                    }
                    ForEach(tabs.minimized.filter { $0 != .simulator }) { pane in
                        PanePreview(id: id, pane: pane)
                    }
                }
                .padding(10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDisabled(contentHeight <= area.size.height)
            .frame(width: 238, height: min(contentHeight, area.size.height))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
    }
}

private struct PanePreview: View {
    let id: LocalSessionID
    let pane: WorkbenchInspector.Pane
    @State private var hovering = false
    private var store: InspectorTabStore { .shared }

    var body: some View {
        VStack(spacing: 4) {
            PreviewBar(title: pane.title, symbol: pane.systemImage,
                           expand: { store.restore(pane, in: id, expanded: true) },
                           restore: { store.restore(pane, in: id, expanded: false) },
                           close: { store.close(pane, in: id) })
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
            Button { store.restore(pane, in: id, expanded: false) } label: {
                if let image = InspectorCapture.preview(id, pane) {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 202, height: 94)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Label(pane.title, systemImage: pane.systemImage).frame(width: 202, height: 34)
                }
            }
            .buttonStyle(.plain).accessibilityLabel(Text(verbatim: pane.title))
            .accessibilityAction(named: Text("Expand")) { store.restore(pane, in: id, expanded: true) }
            .accessibilityAction(named: Text("Close")) { store.close(pane, in: id) }
        }
        .frame(width: 202).padding(7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.10)))
        .shadow(color: .black.opacity(0.13), radius: 6, y: 2)
        .onHover { hovering = $0 }
    }
}
#endif
