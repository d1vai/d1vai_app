import Foundation
import Observation
import SwiftUI

/// The open shell sessions and the terminal preferences.
@MainActor
@Observable
final class TerminalStore {
    static let fontSizeKey = "terminal.fontSize"
    static let fontSizeRange: ClosedRange<CGFloat> = 9...24
    #if os(iOS)
    static let defaultFontSize: CGFloat = 13
    #else
    static let defaultFontSize: CGFloat = 12
    #endif

    private(set) var sessions: [TerminalSession] = []
    var selectedID: TerminalSession.ID?
    private(set) var fontSize: CGFloat

    @ObservationIgnored private let service: ShellSessionService
    @ObservationIgnored private let isDemo: Bool

    init(api: APIClient, isDemo: Bool) {
        service = ShellSessionService(api: api)
        self.isDemo = isDemo
        let stored = UserDefaults.standard.double(forKey: TerminalStore.fontSizeKey)
        fontSize = stored > 0 ? min(max(CGFloat(stored), TerminalStore.fontSizeRange.lowerBound), TerminalStore.fontSizeRange.upperBound) : TerminalStore.defaultFontSize
    }

    var selected: TerminalSession? {
        sessions.first { $0.id == selectedID } ?? sessions.last
    }

    /// Opens a session. With `replacing` (iPhone) any existing session is ended first.
    @discardableResult
    func open(_ target: ShellTarget, replacing: Bool = false) -> TerminalSession {
        if replacing { closeAll() }
        let session = TerminalSession(target: target, service: service, isDemo: isDemo, fontSize: fontSize)
        sessions.append(session)
        selectedID = session.id
        session.start()
        return session
    }

    func close(_ session: TerminalSession) {
        session.end()
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions.remove(at: index)
        if selectedID == session.id {
            selectedID = sessions.indices.contains(index) ? sessions[index].id : sessions.last?.id
        }
    }

    func closeAll() {
        sessions.forEach { $0.end() }
        sessions.removeAll()
        selectedID = nil
    }

    func adjustFontSize(by delta: CGFloat) {
        setFontSize(fontSize + delta)
    }

    func resetFontSize() {
        setFontSize(TerminalStore.defaultFontSize)
    }

    private func setFontSize(_ size: CGFloat) {
        fontSize = min(max(size, TerminalStore.fontSizeRange.lowerBound), TerminalStore.fontSizeRange.upperBound)
        UserDefaults.standard.set(Double(fontSize), forKey: TerminalStore.fontSizeKey)
        sessions.forEach { $0.setFontSize(fontSize) }
    }

    func resumeAll() {
        sessions.forEach { $0.resumeIfNeeded() }
    }
}

extension ShellTarget {
    /// Tab and navigation title.
    var displayName: String {
        switch self {
        case .workspace: return String(localized: "Workspace")
        case .project(let id, let name): return name.isEmpty ? id : name
        }
    }

    var systemImage: String {
        switch self {
        case .workspace: return "cloud"
        case .project: return "shippingbox"
        }
    }
}
