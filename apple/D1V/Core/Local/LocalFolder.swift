import Foundation

/// `.d1v/project.toml`: binds a local folder to a D1V project. Written by the d1v CLI.
public struct D1VProjectFile: Equatable, Sendable {
    public var projectId: String
    public var workspaceId: String
    public var projectName: String?
    public var defaultBranch: String?
    public var remoteURL: String?
    public var backendBaseURL: String?

    public static let relativePath = ".d1v/project.toml"

    /// Reads the binding of a folder; nil when the folder is not bound.
    public static func read(in folder: URL) -> D1VProjectFile? {
        guard let text = try? String(contentsOf: folder.appendingPathComponent(relativePath), encoding: .utf8) else { return nil }
        return parse(text)
    }

    /// Parses the flat `key = value` subset of TOML the CLI writes. Returns nil without a project id.
    public static func parse(_ text: String) -> D1VProjectFile? {
        var values: [String: String] = [:]
        var inRootTable = true
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") {
                inRootTable = line == "[project]"
                continue
            }
            guard inRootTable, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") {
                value.removeFirst()
                var result = ""
                var escaped = false
                for character in value {
                    if escaped {
                        result.append(character == "n" ? "\n" : character)
                        escaped = false
                    } else if character == "\\" {
                        escaped = true
                    } else if character == "\"" {
                        break
                    } else {
                        result.append(character)
                    }
                }
                value = result
            } else if let comment = value.firstIndex(of: "#") {
                value = value[..<comment].trimmingCharacters(in: .whitespaces)
            }
            values[key] = value
        }
        guard let projectId = values["project_id"], !projectId.isEmpty else { return nil }
        func optional(_ key: String) -> String? {
            guard let value = values[key], !value.isEmpty else { return nil }
            return value
        }
        return D1VProjectFile(projectId: projectId, workspaceId: values["workspace_id"] ?? "", projectName: optional("project_name"),
                              defaultBranch: optional("default_branch"), remoteURL: optional("remote_url"), backendBaseURL: optional("backend_base_url"))
    }
}

/// Packs a local folder into a ZIP for `POST /api/projects/import-from-local`.
///
/// The rules mirror the server's import limits: dependency folders, build output and VCS data are
/// left out, as are secrets files, and the archive must stay within the server's size limits.
public enum FolderArchiver {
    public static let excludedDirectories: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", ".venv", "venv", "dist", "build", "target", "__pycache__", "__MACOSX",
        ".next", ".nuxt", ".turbo", ".cache", ".parcel-cache", ".vercel", ".wrangler", ".dart_tool", ".gradle", "Pods", "DerivedData", ".idea",
    ]
    public static let excludedFiles: Set<String> = [".DS_Store", "Thumbs.db"]
    public static let maxFiles = 10_000
    public static let maxFileBytes = 20 * 1024 * 1024
    public static let maxTotalBytes = 500 * 1024 * 1024
    public static let maxArchiveBytes = 200 * 1024 * 1024

    public struct Archive: Sendable {
        public let data: Data
        public let fileCount: Int
        /// Files left out because they are too large or look like secrets.
        public let skipped: [String]
    }

    public enum Failure: Error, Equatable, Sendable {
        case unreadable
        case empty
        case tooManyFiles
        case tooLarge
    }

    /// True when a path component (directory or file name) must not be uploaded.
    public static func isExcluded(name: String, isDirectory: Bool) -> Bool {
        if isDirectory { return excludedDirectories.contains(name) }
        if excludedFiles.contains(name) { return true }
        return isSecretsFile(name)
    }

    /// `.env`, `.env.local`, … but not the placeholder files meant to be shared.
    public static func isSecretsFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower == ".env" || lower.hasPrefix(".env.") else { return false }
        return !(lower.hasSuffix(".example") || lower.hasSuffix(".sample") || lower.hasSuffix(".template"))
    }

    /// Relative paths (with `/`) of the files that would be archived, sorted, plus the ones skipped.
    public static func collect(in folder: URL, fileManager: FileManager = .default) throws -> (files: [String], skipped: [String]) {
        let root = folder.standardizedFileURL
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else {
            throw Failure.unreadable
        }
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var files: [String] = []
        var skipped: [String] = []
        var total = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let name = url.lastPathComponent
            let relative = url.standardizedFileURL.path.hasPrefix(prefix) ? String(url.standardizedFileURL.path.dropFirst(prefix.count)) : name
            if values?.isDirectory == true {
                if isExcluded(name: name, isDirectory: true) { enumerator.skipDescendants() }
                continue
            }
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            if excludedFiles.contains(name) { continue }
            let size = values?.fileSize ?? 0
            if isSecretsFile(name) || size > maxFileBytes {
                skipped.append(relative)
                continue
            }
            total += size
            files.append(relative)
            if files.count > maxFiles { throw Failure.tooManyFiles }
            if total > maxTotalBytes { throw Failure.tooLarge }
        }
        return (files.sorted(), skipped.sorted())
    }

    /// Reads and compresses the folder. Entries are stored under the folder's own name, like the web uploader.
    public static func archive(folder: URL, fileManager: FileManager = .default) throws -> Archive {
        let (files, skipped) = try collect(in: folder, fileManager: fileManager)
        guard !files.isEmpty else { throw Failure.empty }
        let parent = folder.lastPathComponent
        var writer = ZipArchiveWriter()
        for relative in files {
            try Task.checkCancellation()
            let url = folder.appendingPathComponent(relative)
            guard let contents = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            writer.addFile(path: parent + "/" + relative, contents: contents, modified: modified)
            if writer.data.count > maxArchiveBytes { throw Failure.tooLarge }
        }
        let count = writer.entryCount
        guard count > 0 else { throw Failure.empty }
        return Archive(data: writer.finish(), fileCount: count, skipped: skipped)
    }

    /// A project name the server accepts, derived from a folder name.
    public static func projectName(for folder: URL) -> String {
        let cleaned = folder.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "local-project" : cleaned
    }
}

/// Folders the user opened recently, remembered across launches.
///
/// In the sandboxed build a folder is only readable again through its security-scoped bookmark.
public struct RecentFolders {
    public struct Item: Identifiable, Equatable, Sendable {
        public let url: URL
        public var id: String { url.path }
        public var name: String { url.lastPathComponent }
    }

    public static let defaultsKey = "localFolders.recentBookmarks"
    public static let limit = 8

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private static var creationOptions: URL.BookmarkCreationOptions {
        #if os(macOS)
        return [.withSecurityScope]
        #else
        return []
        #endif
    }

    private static var resolutionOptions: URL.BookmarkResolutionOptions {
        #if os(macOS)
        return [.withSecurityScope]
        #else
        return []
        #endif
    }

    /// Resolves the stored bookmarks, dropping folders that no longer exist.
    public func load() -> [Item] {
        var seen = Set<String>()
        var items: [Item] = []
        for bookmark in defaults.array(forKey: RecentFolders.defaultsKey) as? [Data] ?? [] {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: RecentFolders.resolutionOptions, relativeTo: nil, bookmarkDataIsStale: &stale),
                  seen.insert(url.path).inserted else { continue }
            items.append(Item(url: url))
        }
        return items
    }

    /// Puts a folder at the top of the list. Call while access to it is granted.
    public func remember(_ folder: URL) {
        guard let bookmark = try? folder.bookmarkData(options: RecentFolders.creationOptions, includingResourceValuesForKeys: nil, relativeTo: nil) else { return }
        var kept: [Data] = [bookmark]
        for existing in defaults.array(forKey: RecentFolders.defaultsKey) as? [Data] ?? [] {
            var stale = false
            let url = try? URL(resolvingBookmarkData: existing, options: RecentFolders.resolutionOptions, relativeTo: nil, bookmarkDataIsStale: &stale)
            if let url, url.path != folder.path, kept.count < RecentFolders.limit { kept.append(existing) }
        }
        defaults.set(kept, forKey: RecentFolders.defaultsKey)
    }

    public func clear() {
        defaults.removeObject(forKey: RecentFolders.defaultsKey)
    }
}

/// Upload of a local folder as a new project.
public struct LocalImportService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    /// Throws `APIError.projectLimitReached` (40301) when the plan's project limit is hit.
    public func importProject(archive: Data, name: String, isPrivate: Bool = true, summary: String = "") async throws -> Project {
        var fields = ["project_name": name.trimmingCharacters(in: .whitespacesAndNewlines), "private": isPrivate ? "true" : "false"]
        let description = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !description.isEmpty { fields["project_description"] = description }
        let form = MultipartForm(fields: fields, files: [
            .init(field: "archive", filename: "\(fields["project_name"] ?? "project").zip", contentType: "application/zip", data: archive),
        ])
        let result: CreateProjectResult = try await api.upload("/api/projects/import-from-local", form: form, timeout: 240)
        return result.project
    }
}
