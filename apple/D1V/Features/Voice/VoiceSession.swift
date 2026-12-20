#if os(macOS)
import Foundation

/// The one session that voice requests go to.
///
/// Requests the Mac cannot do itself are handed to an agent. They used to start a new
/// "Voice Control" session after a restart or half an hour of quiet, in whichever project was
/// used last, so they ended up spread over many folders. Now they all go to one session, kept
/// across restarts, which the sidebar shows on its own row instead of under a project.
enum VoiceSession {
    static func initialPreset(memory: PermissionPresetMemory, confirm: () -> Bool) -> LocalPermissionPreset {
        switch memory.choose(.fullAccess, forNewSession: false) {
        case .apply(let preset): return preset
        case .confirmBypass:
            guard confirm() else { return .ask }
            memory.confirmBypass(updateDefault: false)
            return .fullAccess
        }
    }

    static let storageKey = "local.voice.sessionId"
    /// Titles voice sessions were given (English and the Chinese translation), to find the
    /// ones made before the session was remembered.
    static let titles: Set<String> = ["Voice Control", "语音控制"]

    static var storedId: LocalSessionID? {
        get { UserDefaults.standard.string(forKey: storageKey) }
        set { UserDefaults.standard.set(newValue, forKey: storageKey) }
    }

    /// The voice session: the remembered one while it lives, else the latest older voice
    /// session (so its history carries on), else none.
    static func current(in sessions: [LocalSessionInfo], storedId: LocalSessionID? = storedId) -> LocalSessionInfo? {
        // "" means the remembered session could not answer: start a new one.
        if storedId == "" { return nil }
        if let storedId, let session = sessions.first(where: { $0.id == storedId }), session.state != .archived {
            return session
        }
        return sessions
            .filter { $0.parentId == nil && $0.state != .archived && titles.contains($0.title) }
            .max { $0.updatedAt < $1.updatedAt }
    }

    /// Sessions listed under their projects: all but voice sessions and the sessions they started.
    static func listed(_ sessions: [LocalSessionInfo], storedId: LocalSessionID? = storedId) -> [LocalSessionInfo] {
        let voice = Set(sessions.filter { $0.id == storedId || ($0.parentId == nil && titles.contains($0.title)) }.map(\.id))
        guard !voice.isEmpty else { return sessions }
        let parents = Dictionary(sessions.map { ($0.id, $0.parentId) }, uniquingKeysWith: { first, _ in first })
        func underVoice(_ id: LocalSessionID) -> Bool {
            var seen = Set<LocalSessionID>()
            var next: LocalSessionID? = id
            while let current = next, seen.insert(current).inserted {
                if voice.contains(current) { return true }
                next = parents[current] ?? nil
            }
            return false
        }
        return sessions.filter { !underVoice($0.id) }
    }
}
#endif
