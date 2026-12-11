#if os(macOS)
import Foundation

/// When an answer to an approval must first be confirmed with Touch ID (or the login password).
///
/// With the setting on, two answers need it: "Allow Always" (it grants a lasting permission), and
/// allowing an approval that is dangerous: flagged `local_only` by the daemon, or about a path
/// outside the session's project.
public enum ApprovalAuthenticationPolicy {
    /// Paths that commands touch all the time and that are not "outside the project" in any sense that matters.
    static let harmlessPaths: Set<String> = ["/dev/null", "/dev/stdout", "/dev/stderr", "/dev/stdin", "/dev/tty"]

    public static func requiresAuthentication(decision: LocalDecision, approval: LocalApproval, session: LocalSessionInfo?,
                                              enabled: Bool, homeDirectory: String = NSHomeDirectory()) -> Bool {
        guard enabled, decision.allows else { return false }
        if decision == .allowAlways { return true }
        return isDangerous(approval, session: session, homeDirectory: homeDirectory)
    }

    /// True when the approval is flagged by the daemon, or names a path outside the project.
    public static func isDangerous(_ approval: LocalApproval, session: LocalSessionInfo?, homeDirectory: String = NSHomeDirectory()) -> Bool {
        if approval.localOnly { return true }
        guard let session else { return false }
        let root = session.projectRoot ?? session.cwd
        return outsidePaths(in: approval.subject, cwd: session.cwd, projectRoot: root, homeDirectory: homeDirectory).isEmpty == false
    }

    /// Absolute, `~` and `..` paths in a path or command line that resolve outside `projectRoot`
    /// (nor inside `cwd`, which may be a worktree elsewhere).
    public static func outsidePaths(in subject: String, cwd: String, projectRoot: String, homeDirectory: String) -> [String] {
        candidatePaths(in: subject).compactMap { token -> String? in
            let resolved = resolve(token, cwd: cwd, homeDirectory: homeDirectory)
            if harmlessPaths.contains(resolved) { return nil }
            if isInside(resolved, root: projectRoot) || isInside(resolved, root: cwd) { return nil }
            return resolved
        }
    }

    /// Tokens that look like paths: start with `/` or `~`, or climb with `..`.
    static func candidatePaths(in subject: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`;|&<>()=,"))
        return subject.components(separatedBy: separators).compactMap { raw in
            // `2>/dev/null` and `>>file` leave a leading digit or redirect behind; `--out=/x` the flag.
            var token = raw
            while let first = token.first, first.isNumber || first == ">" || first == "<" { token.removeFirst() }
            guard !token.isEmpty else { return nil }
            if token.hasPrefix("/") || token.hasPrefix("~") { return token }
            if token == ".." || token.hasPrefix("../") || token.contains("/../") || token.hasSuffix("/..") { return token }
            return nil
        }
    }

    static func resolve(_ token: String, cwd: String, homeDirectory: String) -> String {
        var path = token
        if path == "~" { path = homeDirectory } else if path.hasPrefix("~/") { path = homeDirectory + path.dropFirst() }
        if !path.hasPrefix("/") { path = (cwd as NSString).appendingPathComponent(path) }
        return standardize(path)
    }

    /// Removes `.`, `..` and repeated slashes without touching the file system.
    static func standardize(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    static func isInside(_ path: String, root: String) -> Bool {
        let root = standardize(root)
        if root == "/" { return true }
        return path == root || path.hasPrefix(root + "/")
    }
}
#endif
