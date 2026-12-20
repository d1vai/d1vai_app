#if os(macOS)
import AppKit
import ImageIO
import Quartz
import UniformTypeIdentifiers

// Attachment files of the composer: images scaled and encoded off the main thread into an
// outbox the daemon copies from, thumbnails for the composer strip and the transcript, and Quick Look.

/// One file waiting in the composer.
struct ComposerAttachment: Identifiable, Equatable {
    enum State: Equatable {
        /// An image is being scaled and encoded.
        case preparing
        case ready
        case failed(String)
    }

    let id = UUID()
    var name: String
    var kind: LocalAttachmentKind
    var mime: String?
    /// The file sent: the original, or the encoded copy in the outbox.
    var url: URL
    var bytes: UInt64?
    var state: State
    /// The text of a long paste (sent as the `.txt` file at `url`), shown on its card and editable.
    var pastedText: String?

    var isReady: Bool { state == .ready }

    var wire: LocalAttachment {
        LocalAttachment(path: url.path, name: name, mime: mime, kind: kind)
    }
}

/// Where encoded images wait until the daemon copies them: `<daemon home>/attachments/outbox`.
enum ComposerOutbox {
    static func directory() -> URL {
        overrideDirectory ?? LocalDaemonPaths.root().appendingPathComponent("attachments/outbox", isDirectory: true)
    }

    /// Another folder for the outbox (tests, so they never write into the daemon's home).
    nonisolated(unsafe) static var overrideDirectory: URL?

    /// A new file name in the outbox.
    static func newFile(extension ext: String) throws -> URL {
        let folder = directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(UUID().uuidString.lowercased()).\(ext)")
    }

    /// Removes outbox files older than a week (the daemon has its own copies). Runs once per launch.
    @MainActor
    static func pruneOnce() {
        guard !pruned else { return }
        pruned = true
        Task.detached(priority: .background) {
            let folder = directory()
            let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files {
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantFuture
                if modified < cutoff { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    @MainActor private static var pruned = false
}

/// Scales and encodes images with ImageIO. Synchronous: call it off the main thread.
enum ComposerImageEncoder {
    struct Output: Equatable {
        var url: URL
        var mime: String
        var bytes: UInt64
        var pixelWidth: Int
        var pixelHeight: Int
    }

    enum Failure: Error, Equatable {
        case unreadable
        case encodeFailed
    }

    /// Pixel size and type of an image file, read from its header without decoding it.
    static func probe(_ url: URL) -> (width: Int, height: Int, type: String?)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        return (width, height, CGImageSourceGetType(source) as String?)
    }

    /// Encodes the image at `url` into the outbox.
    static func prepare(url: URL, into folder: URL? = nil) throws -> Output {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw Failure.unreadable }
        return try prepare(source: source, into: folder)
    }

    /// Encodes image data (a paste) into the outbox.
    static func prepare(data: Data, into folder: URL? = nil) throws -> Output {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw Failure.unreadable }
        return try prepare(source: source, into: folder)
    }

    /// Scales to `maxLongSide` (never up), keeps PNG for images with transparency or a PNG
    /// source that stays small (screenshots), and writes JPEG otherwise.
    static func prepare(source: CGImageSource, into folder: URL? = nil, maxLongSide: Int = ComposerImageRules.maxLongSide) throws -> Output {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxLongSide,
        ]
        guard CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw Failure.unreadable }
        let sourceType = CGImageSourceGetType(source) as String?
        // The source says whether it has transparency; thumbnails can carry an unused alpha channel.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let hasAlpha: Bool = (properties?[kCGImagePropertyHasAlpha] as? Bool) ?? {
            switch image.alphaInfo {
            case .none, .noneSkipFirst, .noneSkipLast: return false
            default: return true
            }
        }()
        if hasAlpha || sourceType == UTType.png.identifier {
            let png = try encode(image, type: .png, quality: nil)
            // Transparency keeps PNG, unless the PNG is over the size limit (a photo copied with an
            // unused alpha channel): then JPEG on white, rather than an image that cannot be sent.
            if png.count <= ComposerImageRules.maxPNGBytes || (hasAlpha && UInt64(png.count) <= LocalAttachment.maxInlineBytes) {
                return try write(png, ext: "png", mime: "image/png", image: image, folder: folder)
            }
        }
        let jpeg = try encode(hasAlpha ? flattened(image) : image, type: .jpeg, quality: ComposerImageRules.jpegQuality)
        return try write(jpeg, ext: "jpg", mime: "image/jpeg", image: image, folder: folder)
    }

    private static func encode(_ image: CGImage, type: UTType, quality: Double?) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { throw Failure.encodeFailed }
        var properties: [CFString: Any] = [:]
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.encodeFailed }
        return data as Data
    }

    /// The image on white, for JPEG, which has no transparency.
    private static func flattened(_ image: CGImage) -> CGImage {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    private static func write(_ data: Data, ext: String, mime: String, image: CGImage, folder: URL?) throws -> Output {
        let url: URL
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            url = folder.appendingPathComponent("\(UUID().uuidString.lowercased()).\(ext)")
        } else {
            url = try ComposerOutbox.newFile(extension: ext)
        }
        try data.write(to: url, options: .atomic)
        return Output(url: url, mime: mime, bytes: UInt64(data.count), pixelWidth: image.width, pixelHeight: image.height)
    }
}

/// Small thumbnails of image files, made off the main thread and cached; never a full decode.
@MainActor
final class ComposerThumbnails {
    static let shared = ComposerThumbnails()

    private let cache = NSCache<NSString, NSImage>()
    private var loading: [String: Task<NSImage?, Never>] = [:]

    private init() {
        cache.countLimit = 300
    }

    func cached(_ url: URL, size: Int) -> NSImage? {
        cache.object(forKey: key(url, size) as NSString)
    }

    /// A thumbnail whose long side is `size` points (drawn at 2x), or nil when the file is not an image.
    func thumbnail(for url: URL, size: Int, revision: UInt64? = nil) async -> NSImage? {
        let key = (revision.map { "read-\($0)|" } ?? "") + key(url, size)
        if let image = cache.object(forKey: key as NSString) { return image }
        if let task = loading[key] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { () -> NSImage? in
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: size * 2,
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
        }
        loading[key] = task
        let image = await task.value
        loading[key] = nil
        if let image { cache.setObject(image, forKey: key as NSString) }
        return image
    }

    private func key(_ url: URL, _ size: Int) -> String { "\(size)|\(url.path)" }
}

/// Shows files in the shared Quick Look panel.
@MainActor
final class ComposerQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = ComposerQuickLook()

    /// The files the panel shows, and the one it opened on.
    private(set) var urls: [URL] = []
    private(set) var selectedIndex = 0
    /// False keeps the panel closed and only records the files (tests).
    var showsPanel = true

    func preview(_ urls: [URL], selecting index: Int = 0) {
        guard !urls.isEmpty else { return }
        self.urls = urls
        selectedIndex = min(max(index, 0), urls.count - 1)
        guard showsPanel, let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = selectedIndex
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Toggles the panel (Space on a selected attachment).
    func toggle(_ urls: [URL], selecting index: Int = 0) {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible, panel.dataSource === self {
            panel.orderOut(nil)
        } else {
            preview(urls, selecting: index)
        }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { urls.indices.contains(index) ? urls[index] as NSURL : nil }
    }
}

/// Whether this build runs in the App Sandbox (no `screencapture` then).
enum ComposerSandbox {
    static var isSandboxed: Bool { ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil }
}

/// What a pasteboard (paste, drop) offers as attachments: file URLs, or image data.
enum ComposerPasteboard {
    static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, NSPasteboard.PasteboardType("public.jpeg"),
                                                             NSPasteboard.PasteboardType("public.heic")]

    /// File URLs on the pasteboard (Finder copies, drags).
    static func fileURLs(_ pasteboard: NSPasteboard) -> [URL] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return objects ?? []
    }

    /// Raw image data (a screenshot copied to the clipboard, an image copied from a browser).
    static func imageData(_ pasteboard: NSPasteboard) -> Data? {
        for type in imageTypes {
            if let data = pasteboard.data(forType: type) { return data }
        }
        return nil
    }

    static func hasAttachments(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || pasteboard.availableType(from: imageTypes) != nil
    }
}
#endif
