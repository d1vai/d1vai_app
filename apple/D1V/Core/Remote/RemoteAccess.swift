import Foundation

/// What a computer lets this device do (section 4 of the contract).
public enum RemoteAccess: String, Codable, Sendable, CaseIterable, Comparable {
    case view, control, full

    public static func < (a: RemoteAccess, b: RemoteAccess) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }

    public func may(_ action: RemoteAction, in session: LocalSessionInfo? = nil) -> Bool {
        reason(for: action, in: session) == nil
    }

    /// Whether a session may be started in, or switched to, `preset`.
    public func may(use preset: LocalPermissionPreset) -> Bool { reason(forUsing: preset) == nil }

    /// Why `action` is not allowed, in words to show beside the disabled control; nil when it is.
    public func reason(for action: RemoteAction, in session: LocalSessionInfo? = nil) -> String? {
        if action == .read { return nil }
        if self == .view { return String(localized: "This computer only lets you view sessions.") }
        guard self != .full else { return nil }
        if session?.preset == .fullAccess {
            return String(localized: "This session is in Bypass Permissions mode. Only Full Control can act in it.")
        }
        if action == .alwaysAllow { return String(localized: "“Always allow” needs Full Control.") }
        return nil
    }

    public func reason(forUsing preset: LocalPermissionPreset) -> String? {
        if self == .view { return String(localized: "This computer only lets you view sessions.") }
        if preset == .fullAccess, self != .full { return String(localized: "Bypass Permissions mode needs Full Control.") }
        return nil
    }
}

/// Things a screen offers that a level may forbid.
public enum RemoteAction: Sendable, CaseIterable {
    case read
    case send
    case interrupt
    /// Allow once, or reject.
    case approve
    case alwaysAllow
    case createSession
    /// Model, permission mode, title, archive, compact.
    case changeSettings
}

/// The answer of `remote.self` and the params of `remote.access_changed`.
public struct RemoteSelfInfo: Codable, Equatable, Sendable {
    public var access: RemoteAccess
    public var name: String
    public var platform: String
}
