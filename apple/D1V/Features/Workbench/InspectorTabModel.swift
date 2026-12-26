#if os(macOS)
import Foundation
import Observation

/// The tabs of a session's side panel, like a browser's: which panes are open, in order, and
/// which one is shown. Nil `selected` only when no tab is open.
struct InspectorTabs: Equatable {
    enum Mode: String, Codable { case hidden, split, expanded }
    private(set) var mode: Mode = .split
    private(set) var minimized: [WorkbenchInspector.Pane] = []
    // Do not bring back a dismissed device on the next transcript redraw.
    private(set) var dismissedSimulator: UInt64?
    /// The Android tab was closed by hand, so it does not open by itself again.
    private(set) var dismissedAndroid = false
    private(set) var tabs: [WorkbenchInspector.Pane]
    private(set) var selected: WorkbenchInspector.Pane?

    init(tabs: [WorkbenchInspector.Pane], selected: WorkbenchInspector.Pane?) {
        // One tab per pane, in the order given.
        var unique: [WorkbenchInspector.Pane] = []
        for tab in tabs where !unique.contains(tab) { unique.append(tab) }
        self.tabs = unique
        self.selected = selected.flatMap { unique.contains($0) ? $0 : nil } ?? unique.first
    }

    /// What a session starts with: no side panel until something opens it in that session, then
    /// these tabs.
    static let initial = {
        var tabs = InspectorTabs(tabs: [.changes, .terminal], selected: .changes)
        tabs.show(.hidden)
        return tabs
    }()

    /// Selects `pane`'s tab, or adds it after the selected tab and selects it.
    mutating func open(_ pane: WorkbenchInspector.Pane) {
        minimized.removeAll { $0 == pane }
        if mode == .hidden { mode = .split }
        if !tabs.contains(pane) {
            let index = selected.flatMap { tabs.firstIndex(of: $0) }.map { $0 + 1 } ?? tabs.count
            tabs.insert(pane, at: index)
        }
        selected = pane
    }

    /// Selects an open tab; does nothing for a pane that has none.
    mutating func select(_ pane: WorkbenchInspector.Pane) {
        if tabs.contains(pane) { selected = pane }
    }

    mutating func show(_ next: Mode) {
        mode = next == .expanded && selected == nil ? .split : next
    }

    mutating func minimize() {
        guard let pane = selected else { return }
        close(pane)
        minimized.append(pane)
        mode = tabs.isEmpty ? .hidden : .split
    }

    mutating func dismissSimulator(through seq: UInt64) {
        dismissedSimulator = max(seq, dismissedSimulator ?? 0)
    }

    /// Closes `pane`'s tab. Closing the selected tab selects the one after it, or the one before
    /// when it was the last.
    mutating func close(_ pane: WorkbenchInspector.Pane) {
        if pane == .android { dismissedAndroid = true }
        minimized.removeAll { $0 == pane }
        guard let index = tabs.firstIndex(of: pane) else { return }
        tabs.remove(at: index)
        if tabs.isEmpty && mode == .expanded { mode = .split }
        if selected == pane {
            selected = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)]
        }
    }
}

extension InspectorTabs: Codable {
    private enum CodingKeys: String, CodingKey { case tabs, selected, mode, minimized, dismissedSimulator, dismissedAndroid }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Panes this version does not know (written by a later one) are left out.
        let tabs = try c.decode([String].self, forKey: .tabs).compactMap(WorkbenchInspector.Pane.init(rawValue:))
        let selected = try c.decodeIfPresent(String.self, forKey: .selected).flatMap(WorkbenchInspector.Pane.init(rawValue:))
        self.init(tabs: tabs, selected: selected)
        let small = try c.decodeIfPresent([String].self, forKey: .minimized) ?? []
        for pane in small.compactMap(WorkbenchInspector.Pane.init(rawValue:)) where !tabs.contains(pane) && !minimized.contains(pane) {
            minimized.append(pane)
        }
        dismissedSimulator = try c.decodeIfPresent(UInt64.self, forKey: .dismissedSimulator)
        dismissedAndroid = try c.decodeIfPresent(Bool.self, forKey: .dismissedAndroid) ?? false
        show((try c.decodeIfPresent(String.self, forKey: .mode)).flatMap(Mode.init) ?? .split)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tabs.map(\.rawValue), forKey: .tabs)
        try c.encodeIfPresent(selected?.rawValue, forKey: .selected)
        try c.encode(mode.rawValue, forKey: .mode)
        try c.encode(minimized.map(\.rawValue), forKey: .minimized)
        try c.encodeIfPresent(dismissedSimulator, forKey: .dismissedSimulator)
        if dismissedAndroid { try c.encode(true, forKey: .dismissedAndroid) }
    }
}

/// The side panel tabs of every session, kept in the user defaults so they survive relaunches.
@MainActor
@Observable
final class InspectorTabStore {
    static let shared = InspectorTabStore(defaults: .standard)

    /// The defaults key: a JSON list of sessions' tabs, the most recently changed last.
    static let defaultsKey = "localWorkbench.inspectorTabs"
    /// Sessions remembered at most; the least recently changed are forgotten first.
    static let limit = 300

    private struct Entry: Codable {
        var id: LocalSessionID
        var tabs: InspectorTabs
    }

    @ObservationIgnored private let defaults: UserDefaults
    private var sessions: [LocalSessionID: InspectorTabs] = [:]
    /// Session ids, least recently changed first.
    @ObservationIgnored private var order: [LocalSessionID] = []

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let entries = try? JSONDecoder().decode([Entry].self, from: data) {
            for entry in entries where sessions[entry.id] == nil {
                sessions[entry.id] = entry.tabs
                order.append(entry.id)
            }
        }
    }

    func tabs(for sessionId: LocalSessionID) -> InspectorTabs {
        sessions[sessionId] ?? .initial
    }

    func open(_ pane: WorkbenchInspector.Pane, in sessionId: LocalSessionID) {
        update(sessionId) { $0.open(pane) }
    }

    func show(_ mode: InspectorTabs.Mode, in id: LocalSessionID) {
        update(id) { $0.show(mode) }
    }

    func restore(_ pane: WorkbenchInspector.Pane, in id: LocalSessionID, expanded: Bool) {
        update(id) { $0.open(pane); $0.show(expanded ? .expanded : .split) }
    }

    func minimize(in id: LocalSessionID) {
        update(id) { $0.minimize() }
    }

    func dismissSimulator(in id: LocalSessionID, through seq: UInt64) {
        update(id) { $0.dismissSimulator(through: seq) }
    }

    func select(_ pane: WorkbenchInspector.Pane, in sessionId: LocalSessionID) {
        update(sessionId) { $0.select(pane) }
    }

    func closeVisibleTab(in id: LocalSessionID, store: LocalAgentStore) {
        let current = tabs(for: id)
        guard current.mode != .hidden, let pane = current.selected else { return }
        closeTab(pane, in: id, store: store)
    }

    func closeTab(_ pane: WorkbenchInspector.Pane, in id: LocalSessionID, store: LocalAgentStore) {
        let seq = pane == .simulator ? store.transcript(for: id).items.last?.seq ?? 0 : nil
        update(id) { tabs in
            if let seq { tabs.dismissSimulator(through: seq) }
            tabs.close(pane)
        }
    }

    func close(_ pane: WorkbenchInspector.Pane, in sessionId: LocalSessionID) {
        update(sessionId) { $0.close(pane) }
    }

    /// Back to the tabs a new session starts with.
    func forget(_ sessionId: LocalSessionID) {
        guard sessions.removeValue(forKey: sessionId) != nil else { return }
        order.removeAll { $0 == sessionId }
        save()
    }

    /// A slash command (`/tasks`, `/btw` …) asked for a pane: open its tab.
    func apply(_ request: WorkbenchPaneRequest) {
        open(request.pane, in: request.sessionId)
    }

    private func update(_ sessionId: LocalSessionID, _ change: (inout InspectorTabs) -> Void) {
        var tabs = tabs(for: sessionId)
        let before = tabs
        change(&tabs)
        guard tabs != before || sessions[sessionId] == nil else { return }
        sessions[sessionId] = tabs
        order.removeAll { $0 == sessionId }
        order.append(sessionId)
        if order.count > Self.limit {
            for id in order.prefix(order.count - Self.limit) { sessions[id] = nil }
            order.removeFirst(order.count - Self.limit)
        }
        save()
    }

    private func save() {
        let entries = order.compactMap { id in sessions[id].map { Entry(id: id, tabs: $0) } }
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
#endif
