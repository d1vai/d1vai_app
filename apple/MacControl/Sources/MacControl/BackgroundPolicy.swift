#if os(macOS)
import AppKit
import ApplicationServices

/// One driver can serve multiple independent sessions. The scope follows async child tasks.
public enum ControlScope {
    @TaskLocal public static var session = "local"
    @TaskLocal public static var approved: String?
    @TaskLocal public static var indicate: (@Sendable (CGPoint, Bool) -> Void)?
}

public struct ConfirmationRequired: Error, Sendable {
    public let action: String
    public let identity: String
}

enum BackgroundPolicy {
    static func sensitive(_ label: String) -> Bool {
        label.range(of: #"(?i)\b(send|submit|publish|post|delete|trash|erase|remove|purchase|buy|pay|transfer|checkout|order|subscribe|confirm payment)\b|发送|提交|发布|删除|废纸篓|清空|移除|支付|付款|购买|下单|转账|订阅"#,
                    options: .regularExpression) != nil
    }

    static func requireApproval(_ label: String, pid: pid_t, context: String) throws {
        let id = "\(pid):\(context):\(label)"
        guard ControlScope.approved == id else { throw ConfirmationRequired(action: label, identity: id) }
    }

    static func check(_ pid: pid_t) throws {
        try Task.checkCancellation()
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            throw ComputerUseError.failed("The target application exited.")
        }
        guard !app.isActive else {
            throw ComputerUseError.refused("Paused: the user is using this app. Wait for them to leave it before retrying.")
        }
    }

    /// A single contiguous replacement. Linear space/time even for repeated identical lines.
    static func changes(from old: String?, to new: String) -> String {
        guard let old else { return new }
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        guard a.first == b.first else { return new }
        if old == new { return "\(b[0])\nUnchanged." }
        var start = 1, end = 0
        let count = min(a.count,b.count)
        while start < count && a[start] == b[start] { start += 1 }
        while end < count - start && a[a.count-1-end] == b[b.count-1-end] { end += 1 }
        let edits = a[start..<(a.count-end)].map { "- " + $0 } + b[start..<(b.count-end)].map { "+ " + $0 }
        let patch = "\(b[0])\nChanges at line \(start+1) (- old, + current):\n" + edits.joined(separator: "\n")
        return patch.utf8.count < new.utf8.count ? patch : new
    }
}
#endif
