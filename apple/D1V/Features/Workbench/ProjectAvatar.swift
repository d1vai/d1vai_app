#if os(macOS)
import AppKit
import ImageIO
import SwiftUI

/// A small, local-only identity. A recycled row never displays the previous project's artwork.
struct ProjectAvatar: View {
    let folder: String
    @State private var loaded: (path: String, image: CGImage)?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        ZStack {
            if let loaded, loaded.path == folder {
                Image(decorative: loaded.image, scale: 2).resizable().scaledToFit()
            } else {
                let hue = ProjectArtwork.hue(folder)
                LinearGradient(colors: [Color(hue: hue, saturation: 0.54, brightness: 0.84),
                                        Color(hue: (hue + 0.075).truncatingRemainder(dividingBy: 1),
                                              saturation: 0.78, brightness: 0.53)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Text(verbatim: ProjectArtwork.initial(folder))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(width: 18, height: 18)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.10), lineWidth: 0.5))
        .accessibilityHidden(true)
        .task(id: folder, priority: .utility) {
            let image = await ProjectArtwork.shared.thumbnail(folder)
            if !Task.isCancelled { loaded = image.map { (folder, $0) } }
        }
    }
}

/// Serial discovery coalesces simultaneous requests from multiple windows. Cache misses too.
actor ProjectArtwork {
    static let shared = ProjectArtwork()
    private var cache: [String: (expires: ContinuousClock.Instant, image: CGImage?)] = [:]

    func thumbnail(_ path: String) -> CGImage? {
        if let entry = cache[path], entry.expires > .now { return entry.image }
        guard !Task.isCancelled else { return nil }
        let image = Self.find(path)
        guard !Task.isCancelled else { return nil }
        if cache.count >= 128, let oldest = cache.min(by: { $0.value.expires < $1.value.expires }) {
            cache.removeValue(forKey: oldest.key)
        }
        cache[path] = (.now + .seconds(image == nil ? 120 : 600), image)
        return image
    }

    // Stable across process launches, unlike Swift's randomized hashValue.
    static func hue(_ path: String) -> Double {
        let seed = path.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        return Double(seed % 360) / 360
    }

    static func initial(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return String(name.first(where: { $0.isLetter || $0.isNumber }) ?? "·").uppercased()
    }

    private static let ignored: Set<String> = [
        "node_modules","target","dist","out","deriveddata","pods","vendor","third_party","artifacts",
        "examples","fixtures","test","tests","coverage","tmp","research","tools","library","__pycache__",
        "file_icons","venv","packages-cache","bin","obj","dependencies","carthage"
    ]
    private static let resources: Set<String> = ["public","static","assets","icons","packaging","resources","art","app","site","web","website","build"]

    static func rank(_ name: String, parent: String, depth: Int) -> (Int, Int, Int)? {
        if parent == "appicon.appiconset", name.hasSuffix(".png") {
            let size = ["64","128","256","512","1024"].firstIndex { name.contains($0) } ?? 5
            return (0, depth, size + (name.contains("dark") || name.contains("tint") ? 8 : 0))
        }
        if name.hasSuffix(".icns") { return (0, depth, 2) }
        if name == "apple-touch-icon.png" { return (1, depth, 0) }
        if parent == "assets", name == "square44x44logo.png" || name == "square44x44logo.targetsize-48_altform-unplated.png" {
            return (0, depth, name.contains("targetsize") ? 0 : 1)
        }
        let parts = name.split(separator: ".")
        guard parts.count == 2, let format = ["svg","png","ico"].firstIndex(of: String(parts[1])) else { return nil }
        switch parts[0] {
        case "app-icon", "appicon": return (0, depth, 3 + format)
        case "128x128@2x" where parent == "icons": return (0, depth, 4)
        case "icon" where ["resources","icons","packaging","build","windows"].contains(parent): return (0, depth, 3 + format)
        case "icon" where depth == 0 || resources.contains(parent): return (format == 0 ? 2 : 3, depth, 1)
        case "favicon": return (format == 0 ? 2 : 3, depth, format)
        case "logo": return (4, depth, format)
        default: return nil
        }
    }

    static func find(_ path: String) -> CGImage? {
        guard path.hasPrefix("/"), path != "/", path != NSHomeDirectory() else { return nil }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        guard (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else { return nil }
        var queue = [(root, 0)]
        var candidates: [(key: (Int, Int, Int, String), url: URL)] = []
        var remaining = 8000
        var index = 0
        var nextLevel = 1
        while index < queue.count, index < 400, remaining > 0, !Task.isCancelled {
            let (dir, depth) = queue[index]
            index += 1
            let parent = dir.lastPathComponent.lowercased()
            // APFS supplies the type in the directory record. Avoid URL resource lookups
            // and file metadata reads for thousands of unrelated source files.
            if let files = opendir(dir.path) {
                defer { closedir(files) }
                while remaining > 0, !Task.isCancelled, let entry = readdir(files) {
                    remaining -= 1
                    var kind = Int32(entry.pointee.d_type)
                    if kind == DT_UNKNOWN {
                        var info = stat()
                        let result = withUnsafeBytes(of: &entry.pointee.d_name) {
                            fstatat(dirfd(files), $0.baseAddress!.assumingMemoryBound(to: CChar.self), &info, AT_SYMLINK_NOFOLLOW)
                        }
                        guard result == 0 else { continue }
                        switch info.st_mode & S_IFMT {
                        case S_IFDIR: kind = DT_DIR
                        case S_IFREG: kind = DT_REG
                        default: continue
                        }
                    }
                    guard kind == DT_DIR || kind == DT_REG, entry.pointee.d_name.0 != 0x2E else { continue }
                    let length = Int(entry.pointee.d_namlen)
                    let original = withUnsafeBytes(of: &entry.pointee.d_name) {
                        String(decoding: $0.prefix(length), as: UTF8.self)
                    }
                    let name = original.lowercased()
                    if kind == DT_REG {
                        guard let rank = rank(name, parent: parent, depth: depth) else { continue }
                        let url = dir.appendingPathComponent(original, isDirectory: false)
                        candidates.append(((rank.0, rank.1, rank.2, url.path), url))
                        continue
                    }
                    let catalog = name == "appicon.appiconset" && parent.hasSuffix(".xcassets")
                    guard queue.count < 400, parent != "build", !ignored.contains(name),
                          depth < 4 || catalog, !parent.hasSuffix(".xcassets") || catalog else { continue }
                    queue.append((dir.appendingPathComponent(original, isDirectory: true), depth + 1))
                }
            }
            // No deeper directory can beat a native icon on this level.
            if index == nextLevel {
                // Look in platform and asset folders first when a wide tree exceeds the budget.
                queue[index...].sort { priority($0.0) < priority($1.0) }
                nextLevel = queue.count
                for candidate in candidates.filter({ $0.key.0 == 0 }).sorted(by: { $0.key < $1.key }).prefix(6) {
                    if let image = decode(candidate.url) { return image }
                }
                candidates.removeAll { $0.key.0 == 0 }
            }
        }
        for candidate in candidates.sorted(by: { $0.key < $1.key }).prefix(8) where !Task.isCancelled {
            if let image = decode(candidate.url) { return image }
        }
        return nil
    }

    private static func priority(_ url: URL) -> Int {
        switch url.lastPathComponent.lowercased() {
        case "appicon.appiconset", "assets.xcassets", "icons", "resources", "src-tauri", "build": return 0
        case "macos", "apple", "ios", "runner", "public", "web", "assets": return 1
        default: return 2
        }
    }

    private static func decode(_ url: URL) -> CGImage? {
        guard !Task.isCancelled, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= 4_194_304,
              let data = try? Data(contentsOf: url), !Task.isCancelled else { return nil }
        if url.pathExtension.lowercased() == "svg" {
            guard size <= 65_536 else { return nil }
            return AvatarSVG.render(data, pixels: 48)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 48,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}

/// Decode self-contained SVGs without a web view or access to external resources.
enum AvatarSVG {
    static func render(_ data: Data, pixels: Int) -> CGImage? {
        guard data.count <= 524_288, let xml = String(data: data, encoding: .utf8)?.lowercased(),
              xml.contains("<svg"), !["<!entity", "<script", "<image", "<foreignobject", "@import", "<!doctype"].contains(where: xml.contains),
              xml.range(of: #"(href\s*=\s*|url\(\s*)["']?[^#"'\s]"#, options: .regularExpression) == nil,
              let image = NSImage(data: data), image.size.width > 0, image.size.height > 0,
              let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let side = CGFloat(pixels)
        let scale = side / max(image.size.width, image.size.height)
        let w = image.size.width * scale, h = image.size.height * scale
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: CGRect(x: (side - w)/2, y: (side - h)/2, width: w, height: h))
        return ctx.makeImage()
    }
}
#endif
