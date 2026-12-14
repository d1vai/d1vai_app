import Foundation

/// Small JSON files kept so a signed-in user who launches offline still sees their plan and
/// project list. Holds no secrets: never put tokens or keys in it. Cleared on sign-out.
public final class OfflineCache: @unchecked Sendable {
    private let directory: URL
    private let lock = NSLock()

    public init(directory: URL) {
        self.directory = directory
    }

    /// `Library/Caches/ai.d1v.offline` (inside the container for sandboxed builds).
    public static let standard: OfflineCache = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return OfflineCache(directory: base.appendingPathComponent("ai.d1v.offline", isDirectory: true))
    }()

    public func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url(key)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    public func save<T: Encodable>(_ value: T, key: String) {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url(key), options: .atomic)
    }

    public func remove(key: String) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url(key))
    }

    private func url(_ key: String) -> URL {
        directory.appendingPathComponent("\(key).json")
    }
}
