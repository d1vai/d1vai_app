#if os(macOS)
import Foundation
import Observation

/// `ScheduleRule`: when a scheduled task runs, in this Mac's local time.
public enum LocalScheduleRule: Codable, Equatable, Sendable {
    case once(at: Int64)
    case every(minutes: Int)
    /// `weekdays`: 1 is Monday, 7 is Sunday; empty means every day.
    case daily(hour: Int, minute: Int, weekdays: [Int])

    private enum CodingKeys: String, CodingKey { case kind, at, minutes, hour, minute, weekdays }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "once": self = .once(at: try c.decode(Int64.self, forKey: .at))
        case "every": self = .every(minutes: try c.decode(Int.self, forKey: .minutes))
        case "daily":
            self = .daily(hour: try c.decode(Int.self, forKey: .hour), minute: try c.decode(Int.self, forKey: .minute),
                          weekdays: try c.decodeIfPresent([Int].self, forKey: .weekdays) ?? [])
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown rule \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .once(let at):
            try c.encode("once", forKey: .kind)
            try c.encode(at, forKey: .at)
        case .every(let minutes):
            try c.encode("every", forKey: .kind)
            try c.encode(minutes, forKey: .minutes)
        case let .daily(hour, minute, weekdays):
            try c.encode("daily", forKey: .kind)
            try c.encode(hour, forKey: .hour)
            try c.encode(minute, forKey: .minute)
            try c.encode(weekdays, forKey: .weekdays)
        }
    }

    public var summary: String {
        switch self {
        case .once(let at):
            return Date(timeIntervalSince1970: Double(at) / 1_000).formatted(date: .abbreviated, time: .shortened)
        case .every(let minutes):
            return minutes % 60 == 0 ? String(localized: "Every \(minutes / 60) hours") : String(localized: "Every \(minutes) minutes")
        case let .daily(hour, minute, weekdays):
            let time = String(format: "%02d:%02d", hour, minute)
            if weekdays.isEmpty { return String(localized: "Every day at \(time)") }
            let names = Calendar.current.shortWeekdaySymbols
            // Calendar counts from Sunday; the daemon from Monday.
            let days = weekdays.sorted().map { names[$0 % 7] }
            return "\(ListFormatter.localizedString(byJoining: days)) \(time)"
        }
    }
}

public enum LocalScheduleRunStatus: String, LocalWireEnum, CaseIterable {
    case running, succeeded, failed, skipped, unknown
}

public struct LocalScheduleRun: Codable, Equatable, Sendable {
    public var startedAt: Int64
    public var status: LocalScheduleRunStatus
    public var sessionId: LocalSessionID?
    public var finishedAt: Int64?
    /// Operations refused because the permissions chosen for the task do not cover them.
    public var denied: Int

    enum CodingKeys: String, CodingKey {
        case startedAt = "started_at"
        case status
        case sessionId = "session_id"
        case finishedAt = "finished_at"
        case denied
    }
}

/// What the user sets, and `schedules.save` params: without `id` a new task.
public struct LocalScheduleSpec: Codable, Equatable, Sendable {
    public var id: String?
    public var name: String
    public var prompt: String
    public var rule: LocalScheduleRule
    public var cwd: String
    public var preset: LocalPermissionPreset
    public var engine: LocalEngine
    public var provider: String?
    public var model: String?
    public var enabled: Bool

    public init(id: String? = nil, name: String = "", prompt: String = "",
                rule: LocalScheduleRule = .daily(hour: 9, minute: 0, weekdays: []), cwd: String = "",
                preset: LocalPermissionPreset = .readOnly, engine: LocalEngine = .native, provider: String? = nil,
                model: String? = nil, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.rule = rule
        self.cwd = cwd
        self.preset = preset
        self.engine = engine
        self.provider = provider
        self.model = model
        self.enabled = enabled
    }
}

public struct LocalSchedule: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var prompt: String
    public var rule: LocalScheduleRule
    public var cwd: String
    public var preset: LocalPermissionPreset
    public var engine: LocalEngine
    public var provider: String?
    public var model: String?
    public var enabled: Bool
    public var createdAt: Int64
    public var nextRunAt: Int64?
    public var runs: [LocalScheduleRun]

    enum CodingKeys: String, CodingKey {
        case id, name, prompt, rule, cwd, preset, engine, provider, model, enabled, runs
        case createdAt = "created_at"
        case nextRunAt = "next_run_at"
    }

    public var spec: LocalScheduleSpec {
        LocalScheduleSpec(id: id, name: name, prompt: prompt, rule: rule, cwd: cwd, preset: preset, engine: engine,
                          provider: provider, model: model, enabled: enabled)
    }
}

public struct LocalSchedulesList: Codable, Equatable, Sendable {
    public var schedules: [LocalSchedule]
}

struct LocalScheduleRef: Codable, Sendable {
    var id: String
}

/// A finished run the user should hear about.
public struct LocalScheduleOutcome: Equatable, Sendable {
    public var name: String
    public var run: LocalScheduleRun
}

/// The scheduled tasks of the daemon, as the page, notifications and voice control see them.
@MainActor @Observable
public final class LocalSchedules {
    public private(set) var all: [LocalSchedule] = []
    /// False once the daemon answered `method_not_found` (an older one).
    public private(set) var isSupported = true
    public private(set) var error: String?
    /// A new task asked for by voice: the page opens its form with it. Nothing is saved until
    /// the user chooses what it may do and saves.
    public var draft: LocalScheduleSpec?
    @ObservationIgnored var onFinished: (LocalScheduleOutcome) -> Void = { _ in }
    /// Nil until the first list: what had finished by then is not news.
    @ObservationIgnored private var running: Set<LocalSessionID>?
    /// Sessions of runs seen this launch: their own notification replaces "Turn finished".
    @ObservationIgnored public private(set) var sessions: Set<LocalSessionID> = []
    @ObservationIgnored private let client: LocalClient

    init(client: LocalClient) {
        self.client = client
    }

    public func refresh() async {
        do {
            apply(try await client.call("schedules.list", LocalEmpty(), as: LocalSchedulesList.self))
            isSupported = true
        } catch {
            if error.isMethodNotFound { isSupported = false }
        }
    }

    func apply(_ list: LocalSchedulesList) {
        let now = Set(list.schedules.flatMap(\.runs).filter { $0.status == .running }.compactMap(\.sessionId))
        sessions.formUnion(now)
        if let before = running {
            for schedule in list.schedules {
                for run in schedule.runs where run.status != .running && run.status != .skipped {
                    guard let id = run.sessionId else { continue }
                    // Also a run so short that it was never seen running.
                    let isNew = before.contains(id) || !all.flatMap(\.runs).contains { $0.sessionId == id }
                    if isNew {
                        sessions.insert(id)
                        onFinished(LocalScheduleOutcome(name: schedule.name, run: run))
                    }
                }
            }
        }
        running = now
        if all != list.schedules { all = list.schedules }
    }

    /// Saves a new or changed task; false when the daemon refused (`error` says why).
    @discardableResult
    public func save(_ spec: LocalScheduleSpec) async -> Bool {
        await change { _ = try await $0.call("schedules.save", spec, as: LocalSchedule.self) }
    }

    @discardableResult
    public func delete(_ id: String) async -> Bool {
        await change { _ = try await $0.call("schedules.delete", LocalScheduleRef(id: id), as: LocalEmpty.self) }
    }

    @discardableResult
    public func run(_ id: String) async -> Bool {
        await change { _ = try await $0.call("schedules.run", LocalScheduleRef(id: id), as: LocalScheduleRun.self) }
    }

    private func change(_ body: (LocalClient) async throws -> Void) async -> Bool {
        do {
            try await body(client)
            error = nil
            await refresh()
            return true
        } catch let failure {
            error = LocalAgentStore.message(for: failure)
            return false
        }
    }
}
#endif
