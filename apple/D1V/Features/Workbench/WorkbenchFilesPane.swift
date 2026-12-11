#if os(macOS)
import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A file or folder in the Files pane, relative to the session's folder.
struct FileNode: Identifiable, Hashable, Sendable {
    let url: URL
    /// Relative to the session's folder, `/`-separated; empty for the folder itself.
    let relativePath: String
    let name: String
    let isDirectory: Bool
    /// In bytes; nil for folders.
    let size: Int64?

    var id: String { relativePath }

    /// A folder of dependencies or build output: listed, but left out of searches.
    var isHeavy: Bool { isDirectory && FilesBrowserModel.heavyDirectories.contains(name) }
}

/// What the Files pane shows for a selected file.
enum FilePreview: Equatable {
    case loading
    case text(String)
    case image(Data)
    case tooLarge(Int64)
    /// Not text and not an image.
    case binary(Int64)
    case failed(String)
}

/// The Files pane of one session: the folder's tree (loaded a folder at a time, off the main
/// thread), the filter, and the selected file's preview. Kept per session for the app's run, so
/// expanded folders survive switching tabs.
@MainActor
@Observable
final class FilesBrowserModel {
    /// Never listed.
    nonisolated static let hiddenNames: Set<String> = [".git", ".DS_Store"]
    /// Listed, but not searched into.
    nonisolated static let heavyDirectories: Set<String> = [
        "node_modules", ".build", "target", "DerivedData", "Pods", ".next", ".nuxt", ".svelte-kit",
        ".venv", "venv", "__pycache__", ".gradle", ".turbo", ".cache",
    ]
    /// Text previews read at most this much.
    nonisolated static let previewLimit: Int64 = 512 * 1024
    /// A filter lists at most this many files.
    nonisolated static let searchLimit = 500

    let root: URL
    /// Children by folder (relative path; "" is the root), once listed.
    private(set) var children: [String: [FileNode]] = [:]
    private(set) var expanded: Set<String> = []
    private(set) var failed: Set<String> = []
    var query = "" {
        didSet { if query != oldValue { runSearch() } }
    }
    /// Files matching `query`; nil while there is no query.
    private(set) var results: [FileNode]?
    private(set) var isSearching = false
    private(set) var selected: FileNode?
    private(set) var preview: FilePreview?

    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    // MARK: Per session

    private static var models: [LocalSessionID: FilesBrowserModel] = [:]

    static func model(for sessionId: LocalSessionID, cwd: String) -> FilesBrowserModel {
        let root = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        if let existing = models[sessionId], existing.root == root { return existing }
        let model = FilesBrowserModel(root: root)
        models[sessionId] = model
        return model
    }

    static func keepOnly(_ sessionIds: Set<LocalSessionID>) {
        models = models.filter { sessionIds.contains($0.key) }
    }

    // MARK: Tree

    /// The rows the tree shows: the root's children, and the children of every expanded folder
    /// under them, with their depth.
    var visibleRows: [(node: FileNode, depth: Int)] {
        Self.flatten(children: children, expanded: expanded)
    }

    nonisolated static func flatten(children: [String: [FileNode]], expanded: Set<String>, under folder: String = "",
                                    depth: Int = 0) -> [(node: FileNode, depth: Int)] {
        var rows: [(node: FileNode, depth: Int)] = []
        for node in children[folder] ?? [] {
            rows.append((node, depth))
            if node.isDirectory, expanded.contains(node.relativePath) {
                rows += flatten(children: children, expanded: expanded, under: node.relativePath, depth: depth + 1)
            }
        }
        return rows
    }

    var isRootLoaded: Bool { children[""] != nil }

    func loadRootIfNeeded() {
        if children[""] == nil { load("") }
    }

    func toggle(_ node: FileNode) {
        guard node.isDirectory else { return }
        if expanded.contains(node.relativePath) {
            expanded.remove(node.relativePath)
        } else {
            expanded.insert(node.relativePath)
            if children[node.relativePath] == nil { load(node.relativePath) }
        }
    }

    /// A folder picked in the filter's results: the filter is cleared and the tree opened down to it.
    func showInTree(_ node: FileNode) {
        let parts = node.relativePath.split(separator: "/").map(String.init)
        var path = ""
        for part in parts {
            path = path.isEmpty ? part : path + "/" + part
            expanded.insert(path)
            if children[path] == nil { load(path) }
        }
        query = ""
    }

    /// Lists the root and every expanded folder again, and reloads the filter and the preview.
    func refresh() {
        let folders = [""] + expanded.sorted()
        for folder in folders { load(folder) }
        runSearch()
        if let selected { select(selected) }
    }

    private func load(_ folder: String) {
        let root = root
        Task {
            let listed = await Task.detached(priority: .userInitiated) {
                try? Self.listDirectory(root: root, relativePath: folder)
            }.value
            if let listed {
                children[folder] = listed
                failed.remove(folder)
            } else {
                children[folder] = []
                failed.insert(folder)
            }
        }
    }

    /// The entries of a folder under `root`: folders first, then by name as Finder sorts, without
    /// `.git` and `.DS_Store`.
    nonisolated static func listDirectory(root: URL, relativePath: String, fileManager: FileManager = .default) throws -> [FileNode] {
        let folder = relativePath.isEmpty ? root : root.appendingPathComponent(relativePath, isDirectory: true)
        let urls = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                                                       options: [])
        let nodes = urls.compactMap { url -> FileNode? in
            let name = url.lastPathComponent
            guard !hiddenNames.contains(name) else { return nil }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDirectory = values?.isDirectory ?? false
            return FileNode(url: url, relativePath: relativePath.isEmpty ? name : relativePath + "/" + name, name: name,
                            isDirectory: isDirectory, size: isDirectory ? nil : values?.fileSize.map(Int64.init))
        }
        return sorted(nodes)
    }

    nonisolated static func sorted(_ nodes: [FileNode]) -> [FileNode] {
        nodes.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    // MARK: Filter

    private func runSearch() {
        searchTask?.cancel()
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            results = nil
            isSearching = false
            return
        }
        isSearching = true
        let root = root
        searchTask = Task {
            // Typing settles first.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) {
                Self.search(root: root, query: query, limit: Self.searchLimit)
            }.value
            guard !Task.isCancelled else { return }
            results = found
            isSearching = false
        }
    }

    /// Whether a file matches the filter: its name contains the query, ignoring case and
    /// diacritics; a query with a `/` is matched against the whole relative path.
    nonisolated static func matches(_ relativePath: String, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        let subject = query.contains("/") ? relativePath : (relativePath as NSString).lastPathComponent
        return subject.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Files and folders under `root` matching `query`, in the order they are found (a folder
    /// before its contents, siblings sorted), skipping hidden entries and not entering heavy
    /// folders, at most `limit`.
    nonisolated static func search(root: URL, query: String, limit: Int, fileManager: FileManager = .default) -> [FileNode] {
        var found: [FileNode] = []
        var queue: [String] = [""]
        // Breadth first: files near the top of the folder come first.
        while !queue.isEmpty, found.count < limit {
            let folder = queue.removeFirst()
            guard let nodes = try? listDirectory(root: root, relativePath: folder, fileManager: fileManager) else { continue }
            for node in nodes {
                if matches(node.relativePath, query: query) {
                    found.append(node)
                    if found.count >= limit { break }
                }
                if node.isDirectory, !node.isHeavy { queue.append(node.relativePath) }
            }
        }
        return found
    }

    // MARK: Preview

    func select(_ node: FileNode) {
        selected = node
        previewTask?.cancel()
        guard !node.isDirectory else {
            preview = nil
            return
        }
        preview = .loading
        let url = node.url
        previewTask = Task {
            let loaded = await Task.detached(priority: .userInitiated) { Self.loadPreview(url) }.value
            guard !Task.isCancelled, selected?.id == node.id else { return }
            preview = loaded
        }
    }

    func clearSelection() {
        previewTask?.cancel()
        selected = nil
        preview = nil
    }

    nonisolated static func loadPreview(_ url: URL, limit: Int64 = previewLimit) -> FilePreview {
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
            let size = Int64(values.fileSize ?? 0)
            if let type = values.contentType ?? UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
                // Images are shown scaled; a very large one is still too much to decode here.
                guard size <= limit * 40 else { return .tooLarge(size) }
                return .image(try Data(contentsOf: url))
            }
            guard size <= limit else { return .tooLarge(size) }
            let data = try Data(contentsOf: url)
            if let text = text(from: data) { return .text(text) }
            return .binary(size)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// The text of `data`, or nil when it does not look like text (a NUL byte, or not UTF-8).
    nonisolated static func text(from data: Data) -> String? {
        if data.prefix(8192).contains(0) { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Views

/// The Files tab: the session folder's tree with a filter field, and a preview of the selected file.
struct FilesPane: View {
    let sessionId: LocalSessionID
    let cwd: String

    var body: some View {
        let model = FilesBrowserModel.model(for: sessionId, cwd: cwd)
        VStack(spacing: 0) {
            FilesFilterBar(model: model)
            Divider()
            if model.selected.map({ !$0.isDirectory }) == true {
                VSplitView {
                    FilesTree(model: model)
                        .frame(minHeight: 100, maxHeight: .infinity)
                    FilePreviewView(model: model)
                        .frame(minHeight: 140, idealHeight: 280, maxHeight: .infinity)
                }
            } else {
                FilesTree(model: model)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .task(id: model.root) { model.loadRootIfNeeded() }
    }
}

private struct FilesFilterBar: View {
    @Bindable var model: FilesBrowserModel

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 11))
                .foregroundStyle(WorkbenchTheme.tertiaryText)
            TextField("Filter Files", text: $model.query)
                .textFieldStyle(.plain)
                .font(WorkbenchTheme.Fonts.caption)
                .accessibilityLabel(Text("Filter Files"))
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(WorkbenchTheme.tertiaryText)
                .help(Text("Clear Filter"))
                .accessibilityLabel(Text("Clear Filter"))
            }
            Button {
                model.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
            }
            .buttonStyle(.ghost)
            .help(Text("Refresh"))
            .accessibilityLabel(Text("Refresh"))
        }
        .padding(.leading, DS.Spacing.s)
        .padding(.trailing, 4)
        .frame(minHeight: 30)
    }
}

/// The folder's tree, or the filter's results.
private struct FilesTree: View {
    let model: FilesBrowserModel

    var body: some View {
        if let results = model.results {
            if results.isEmpty, !model.isSearching {
                PaneEmptyState(systemImage: "magnifyingglass", text: Text("No files match."))
                Spacer(minLength: 0)
            } else {
                rows(results.map { ($0, 0) }, showsFolder: true)
            }
        } else if !model.isRootLoaded {
            ProgressView().controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.failed.contains("") {
            PaneEmptyState(systemImage: "exclamationmark.triangle", text: Text("This folder can't be read."))
            Spacer(minLength: 0)
        } else if model.visibleRows.isEmpty {
            PaneEmptyState(systemImage: "folder", text: Text("This folder is empty."))
            Spacer(minLength: 0)
        } else {
            rows(model.visibleRows, showsFolder: false)
        }
    }

    private func rows(_ rows: [(node: FileNode, depth: Int)], showsFolder: Bool) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows, id: \.node.id) { row in
                    FileRow(model: model, node: row.node, depth: row.depth, showsFolder: showsFolder)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
        }
    }
}

private struct FileRow: View {
    let model: FilesBrowserModel
    let node: FileNode
    let depth: Int
    /// In filter results: the folder the file is in, after its name.
    let showsFolder: Bool

    var body: some View {
        let isExpanded = model.expanded.contains(node.relativePath)
        let isSelected = model.selected?.id == node.id
        Button(action: click) {
            HStack(spacing: 4) {
                Group {
                    if node.isDirectory, !showsFolder {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(WorkbenchTheme.tertiaryText)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 10)
                Image(systemName: node.isDirectory ? "folder" : FileRow.symbol(for: node.name))
                    .font(.system(size: 12))
                    .foregroundStyle(node.isDirectory ? WorkbenchTheme.accent : WorkbenchTheme.secondaryText)
                    .frame(width: 16)
                Text(verbatim: node.name)
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(node.isHeavy ? WorkbenchTheme.tertiaryText : WorkbenchTheme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if showsFolder {
                    let folder = (node.relativePath as NSString).deletingLastPathComponent
                    if !folder.isEmpty {
                        Text(verbatim: folder)
                            .font(.system(size: 11))
                            .foregroundStyle(WorkbenchTheme.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 12 + 2)
            .padding(.trailing, 4)
            .frame(minHeight: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(selected: isSelected, cornerRadius: 4)
        .help(Text(verbatim: node.relativePath))
        .accessibilityLabel(Text(verbatim: node.name))
        .accessibilityValue(node.isDirectory ? (isExpanded ? Text("Expanded") : Text("Collapsed")) : Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .contextMenu {
            if !node.isDirectory {
                Button("Open") { FileActions.open(node.url) }
            }
            Button("Reveal in Finder") { FileActions.reveal(node.url) }
            Button("Copy Path") { FileActions.copyPath(node.url) }
        }
    }

    private func click() {
        // A double-click opens a file with its app; a folder's second click does nothing more.
        let isDoubleClick = (NSApp.currentEvent?.clickCount ?? 1) >= 2
        if isDoubleClick {
            if !node.isDirectory { FileActions.open(node.url) }
            return
        }
        if node.isDirectory {
            if showsFolder {
                model.showInTree(node)
            } else {
                model.toggle(node)
            }
        } else {
            model.select(node)
        }
    }

    static func symbol(for name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .image) { return "photo" }
            if type.conforms(to: .sourceCode) || type.conforms(to: .script) { return "chevron.left.forwardslash.chevron.right" }
            if type.conforms(to: .json) || type.conforms(to: .xml) || type.conforms(to: .yaml) { return "curlybraces" }
            if type.conforms(to: .archive) { return "doc.zipper" }
            if type.conforms(to: .text) { return "doc.text" }
        }
        return "doc"
    }
}

/// The selected file: its text, its image, or what it is and how to open it.
private struct FilePreviewView: View {
    let model: FilesBrowserModel

    var body: some View {
        if let node = model.selected {
            VStack(spacing: 0) {
                header(node)
                Divider()
                content(node)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(WorkbenchTheme.page)
        }
    }

    private func header(_ node: FileNode) -> some View {
        HStack(spacing: 4) {
            Image(systemName: FileRow.symbol(for: node.name))
                .font(.system(size: 11))
                .foregroundStyle(WorkbenchTheme.secondaryText)
            Text(verbatim: node.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WorkbenchTheme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(Text(verbatim: node.relativePath))
            Spacer(minLength: 2)
            Group {
                Button {
                    FileActions.open(node.url)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .help(Text("Open"))
                .accessibilityLabel(Text("Open"))
                Button {
                    FileActions.reveal(node.url)
                } label: {
                    Image(systemName: "folder")
                }
                .help(Text("Reveal in Finder"))
                .accessibilityLabel(Text("Reveal in Finder"))
                Button {
                    model.clearSelection()
                } label: {
                    Image(systemName: "xmark")
                }
                .help(Text("Close Preview"))
                .accessibilityLabel(Text("Close Preview"))
            }
            .font(.system(size: 11))
            .buttonStyle(.ghost)
        }
        .padding(.leading, DS.Spacing.s)
        .padding(.trailing, 2)
        .frame(minHeight: 28)
    }

    @ViewBuilder
    private func content(_ node: FileNode) -> some View {
        switch model.preview {
        case .loading, nil:
            ProgressView().controlSize(.small)
        case .text(let text):
            ReadOnlyCodeView(text: text)
        case .image(let data):
            if let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(DS.Spacing.s)
                    .accessibilityLabel(Text(verbatim: node.name))
            } else {
                notice(node, Text("No preview available."))
            }
        case .tooLarge(let size):
            notice(node, Text("Too large to preview (\(Self.format(size)))."))
        case .binary(let size):
            notice(node, Text(verbatim: Self.format(size)))
        case .failed(let message):
            notice(node, Text(verbatim: message))
        }
    }

    private func notice(_ node: FileNode, _ detail: Text) -> some View {
        VStack(spacing: DS.Spacing.s) {
            Image(systemName: FileRow.symbol(for: node.name))
                .font(.system(size: 22))
                .foregroundStyle(WorkbenchTheme.tertiaryText)
            Text(verbatim: node.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WorkbenchTheme.text)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            detail
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .multilineTextAlignment(.center)
            HStack(spacing: DS.Spacing.s) {
                Button("Open") { FileActions.open(node.url) }
                Button("Reveal in Finder") { FileActions.reveal(node.url) }
            }
            .buttonStyle(WorkbenchOutlineButtonStyle())
        }
        .padding(DS.Spacing.m)
    }

    static func format(_ size: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

/// Text in a monospaced, selectable, non-wrapping scroll view (an NSTextView: fast for long files).
private struct ReadOnlyCodeView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.isRichText = false
            textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            textView.textColor = .labelColor
            textView.textContainerInset = NSSize(width: 6, height: 6)
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = [.height]
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.setAccessibilityLabel(String(localized: "File Contents"))
        }
        update(scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        update(scrollView)
    }

    private func update(_ scrollView: NSScrollView) {
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
        textView.sizeToFit()
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

/// What the Files pane does with a file through the Finder.
@MainActor
enum FileActions {
    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func copyPath(_ url: URL, pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
    }
}
#endif
