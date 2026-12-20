#if os(macOS)
import Foundation

/// A single tool edit. Reversal uses exact positions and byte equality, never fuzzy matching.
struct ReviewPatch: Sendable {
    struct Line: Sendable {
        let mark: Character
        let old: Int?
        let new: Int?
        let text: String
    }
    struct Hunk: Sendable {
        let start: Int
        var before: [String] = []
        var after: [String] = []
    }
    var lines: [Line] = []
    var hunks: [Hunk] = []
    var paths: [String] = []
    var valid = true

    init(_ diff: String) {
        var old = 0, new = 0, left = 0, right = 0
        var last: Character = "?"
        for raw in diff.components(separatedBy: "\n").dropLast(diff.hasSuffix("\n") ? 1 : 0) {
            if raw.hasPrefix("@@ ") {
                let parts = raw.split(separator: " ")
                func span(_ part: Substring, _ sign: Character) -> (Int, Int)? {
                    let pair = part.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
                    guard part.first == sign, (1...2).contains(pair.count),
                          let start = Int32(pair[0]), start >= 0,
                          let count = Int32(pair.count == 1 ? "1" : pair[1]), count >= 0,
                          count == 0 || start > 0 else { return nil }
                    return (Int(start), Int(count))
                }
                guard parts.count >= 4, parts[3] == "@@", let a = span(parts[1], "-"),
                      let b = span(parts[2], "+") else { valid = false; continue }
                if left != 0 || right != 0 { valid = false }
                (old, left) = a
                (new, right) = b
                hunks.append(Hunk(start: right == 0 ? new : new - 1))
                last = "?"
                lines.append(Line(mark: "@", old: nil, new: nil, text: raw))
            } else if raw == "\\ No newline at end of file", !hunks.isEmpty {
                let i = hunks.count - 1
                if last == "?" { valid = false; continue }
                if last != "+" { hunks[i].before[hunks[i].before.count - 1].removeLast() }
                if last != "-" { hunks[i].after[hunks[i].after.count - 1].removeLast() }
                last = "?"
            } else if left == 0 && right == 0 && (raw.hasPrefix("--- ") || raw.hasPrefix("+++ ")) {
                paths.append(String(raw.dropFirst(4)))
                last = "?"
            } else if let mark = raw.first, " +-".contains(mark), !hunks.isEmpty, left > 0 || right > 0 {
                let text = String(raw.dropFirst())
                lines.append(Line(mark: mark, old: mark == "+" ? nil : old, new: mark == "-" ? nil : new, text: text))
                last = mark
                let i = hunks.count - 1
                if mark != "+" { hunks[i].before.append(text + "\n"); old += 1; left -= 1 }
                if mark != "-" { hunks[i].after.append(text + "\n"); new += 1; right -= 1 }
                if left < 0 || right < 0 { valid = false }
            } else {
                valid = false
                lines.append(Line(mark: raw.first ?? " ", old: nil, new: nil, text: raw))
            }
        }
        valid = valid && left == 0 && right == 0 && !hunks.isEmpty && paths.count == 2
    }

    enum Failure: LocalizedError {
        case conflict
        var errorDescription: String? {
            String(localized: "Cannot safely undo this edit. Check the file path and later changes.")
        }
    }

    func reverse(_ data: Data) throws -> Data {
        let bom = data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        guard valid, !data.contains(0), String(data: data, encoding: .utf8) != nil else { throw Failure.conflict }
        var lines = data.dropFirst(bom).split(separator: 10, omittingEmptySubsequences: false).map { Data($0) }
        for index in lines.indices.dropLast() { lines[index].append(10) }
        if lines.last?.isEmpty == true { lines.removeLast() }
        var end = lines.count
        for hunk in hunks.reversed() {
            let stop = hunk.start + hunk.after.count
            guard stop <= end, (!hunk.after.isEmpty || lines.isEmpty),
                  lines[hunk.start..<stop].elementsEqual(hunk.after.map { Data($0.utf8) })
            else { throw Failure.conflict }
            lines.replaceSubrange(hunk.start..<stop, with: hunk.before.map { Data($0.utf8) })
            end = hunk.start
        }
        var result = Data(data.prefix(bom))
        for line in lines { result.append(line) }
        guard result != data else { throw Failure.conflict }
        return result
    }

    static func undo(_ change: LocalFileChange, cwd: String) throws {
        let patch = ReviewPatch(change.diff)
        let root = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let file = URL(fileURLWithPath: change.path, relativeTo: root).standardizedFileURL
        guard patch.paths == ["a/" + change.path, "b/" + change.path],
              file.path.hasPrefix(root.path + "/"), file.resolvingSymlinksInPath().path == file.path
        else { throw Failure.conflict }
        var coordinationError: NSError?
        var result: Result<Void, Error> = .failure(Failure.conflict)
        NSFileCoordinator().coordinate(writingItemAt: file, options: [], error: &coordinationError) { url in
            result = Result {
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true,
                      let bytes = info.fileSize, bytes <= 8_388_608 else { throw Failure.conflict }
                let original = try Data(contentsOf: url)
                let restored = try patch.reverse(original)
                guard try Data(contentsOf: url) == original else { throw Failure.conflict }
                try restored.write(to: url, options: .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
    }
}
#endif
