#if os(macOS)
import AppKit
import SwiftUI

/// Scheduled tasks: what runs when, how the last run went, and the form for a new one.
struct SchedulesView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var editing: LocalScheduleSpec?
    @State private var deleting: LocalSchedule?

    var body: some View {
        let store = environment.localAgent
        let schedules = store.schedules
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DS.Spacing.s) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.l) {
                    Text("Tasks run while the D1V background service is running. Times missed while the Mac was asleep run once.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        editing = newSpec()
                    } label: {
                        Label("New Scheduled Task", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!schedules.isSupported)
                }
                .padding(.bottom, DS.Spacing.s)
                if let error = schedules.error {
                    Text(verbatim: error).font(.callout).foregroundStyle(.red)
                }
                if schedules.all.isEmpty {
                    PaneEmptyState(systemImage: "clock",
                                   text: schedules.isSupported ? Text("No scheduled tasks yet. You can also say “每天早上九点帮我看一下报错”.")
                                       : Text("Update the D1V background service to use scheduled tasks."))
                        .frame(minHeight: 240)
                }
                ForEach(schedules.all) { schedule in
                    card(schedule, schedules)
                }
            }
            .frame(maxWidth: 760)
            .padding(DS.Spacing.l)
            .frame(maxWidth: .infinity)
        }
        .task {
            await schedules.refresh()
            openDraft()
        }
        .onChange(of: schedules.draft) { openDraft() }
        .sheet(item: Binding(get: { editing.map(EditedSchedule.init) }, set: { editing = $0?.spec })) { edited in
            ScheduleForm(spec: edited.spec, store: store) { editing = nil }
        }
        .confirmationDialog("Delete this scheduled task?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { schedule in
            Button("Delete", role: .destructive) { Task { await schedules.delete(schedule.id) } }
        } message: { schedule in
            Text("“\(schedule.name)” will not run again. Its past sessions are kept.")
        }
    }

    private func card(_ schedule: LocalSchedule, _ schedules: LocalSchedules) -> some View {
        ScheduleCard(
            schedule: schedule,
            setEnabled: { on in
                var spec = schedule.spec
                spec.enabled = on
                Task { await schedules.save(spec) }
            },
            openRun: { SystemIntegrationCenter.shared.openSession($0) },
            run: { Task { await schedules.run(schedule.id) } },
            edit: { editing = schedule.spec },
            delete: { deleting = schedule })
    }

    private func openDraft() {
        guard let draft = environment.localAgent.schedules.draft else { return }
        environment.localAgent.schedules.draft = nil
        var spec = newSpec()
        spec.name = String(draft.prompt.prefix(20))
        spec.prompt = draft.prompt
        spec.rule = draft.rule
        editing = spec
    }

    /// Folder and model of the latest session that has one.
    private func newSpec() -> LocalScheduleSpec {
        let latest = environment.localAgent.sessions
            .filter { !$0.model.isEmpty && $0.state != .archived && FileManager.default.fileExists(atPath: $0.cwd) }
            .max { $0.updatedAt < $1.updatedAt }
        return LocalScheduleSpec(cwd: latest?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path,
                                 engine: latest?.engine ?? .native, provider: latest?.provider, model: latest?.model)
    }
}

/// One scheduled task: what it is and when it runs on the left, its actions and, at the far
/// right, its switch.
struct ScheduleCard: View {
    let schedule: LocalSchedule
    let setEnabled: (Bool) -> Void
    let openRun: (LocalSessionID) -> Void
    let run: () -> Void
    let edit: () -> Void
    let delete: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: DS.Spacing.s) {
                    Text(verbatim: schedule.name).font(.headline).lineLimit(1)
                    if let last = schedule.runs.last { status(last) }
                }
                Text(verbatim: [schedule.rule.summary, schedule.preset.scheduleTitle,
                                URL(fileURLWithPath: schedule.cwd).lastPathComponent].joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                if let next = schedule.nextRunAt, schedule.enabled {
                    Text("Next run: \(Date(timeIntervalSince1970: Double(next) / 1_000).formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .opacity(schedule.enabled ? 1 : 0.55)
            Spacer(minLength: DS.Spacing.m)
            HStack(spacing: 2) {
                action("play.fill", "Run Now", run)
                    .disabled(schedule.runs.contains { $0.status == .running })
                action("pencil", "Edit", edit)
                action("trash", "Delete", delete)
            }
            Toggle("Enabled", isOn: Binding(get: { schedule.enabled }, set: setEnabled))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.m)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hovered ? 0.075 : 0.045))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        }
        .onHover { inside in
            withAnimation(reduceMotion ? nil : SidebarMotion.hover) { hovered = inside }
        }
    }

    private func status(_ last: LocalScheduleRun) -> some View {
        let tone: Color = last.status == .failed || last.denied > 0 ? .orange
            : last.status == .succeeded ? .green : .secondary
        return Button {
            if let id = last.sessionId { openRun(id) }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(tone).frame(width: 6, height: 6)
                Text(verbatim: last.label).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(tone.opacity(0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(last.sessionId == nil)
    }

    private func action(_ systemImage: String, _ title: LocalizedStringKey, _ perform: @escaping () -> Void) -> some View {
        CardIconButton(systemImage: systemImage, title: title, action: perform)
    }
}

private struct CardIconButton: View {
    let systemImage: String
    let title: LocalizedStringKey
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .foregroundStyle(hovered && isEnabled ? Color.primary : Color.secondary)
                .frame(width: 30, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(hovered && isEnabled ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarPressStyle())
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { inside in
            withAnimation(reduceMotion ? nil : SidebarMotion.hover) { hovered = inside }
        }
        .help(Text(title))
        .accessibilityLabel(Text(title))
    }
}

private struct EditedSchedule: Identifiable {
    var spec: LocalScheduleSpec
    var id: String { spec.id ?? "new" }
}

private struct ScheduleModel: Hashable {
    var engine: LocalEngine
    var provider: String?
    var model: String
}

private enum ScheduleKind: Hashable { case once, every, daily }

private struct ScheduleForm: View {
    @State var spec: LocalScheduleSpec
    let store: LocalAgentStore
    let close: () -> Void
    @State private var kind: ScheduleKind = .daily
    @State private var date = Date().addingTimeInterval(3_600)
    @State private var time = Date()
    @State private var minutes = 60
    @State private var weekdays: Set<Int> = []
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("Name", text: $spec.name)
                TextField("What to do", text: $spec.prompt, axis: .vertical).lineLimit(3...8)
                Picker("Repeat", selection: $kind) {
                    Text("Every day or week").tag(ScheduleKind.daily)
                    Text("At an interval").tag(ScheduleKind.every)
                    Text("Once").tag(ScheduleKind.once)
                }
                switch kind {
                case .daily:
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    LabeledContent("Days (none means every day)") {
                        HStack(spacing: 4) {
                            ForEach(1...7, id: \.self) { day in
                                Toggle(Calendar.current.veryShortWeekdaySymbols[day % 7], isOn: Binding(
                                    get: { weekdays.contains(day) },
                                    set: { if $0 { weekdays.insert(day) } else { weekdays.remove(day) } }))
                                    .toggleStyle(.button)
                            }
                        }
                    }
                case .every:
                    Stepper(value: $minutes, in: 5...10_080, step: 5) { Text("Every \(minutes) minutes") }
                case .once:
                    DatePicker("Time", selection: $date, in: Date()...)
                }
                LabeledContent("Folder") {
                    HStack {
                        Text(verbatim: spec.cwd).lineLimit(1).truncationMode(.middle)
                        Button("Choose…", action: chooseFolder)
                    }
                }
                Picker("Model", selection: modelChoice) {
                    ForEach(models, id: \.self) { choice in
                        Text(verbatim: [choice.engine == .native ? nil : choice.engine.rawValue,
                                        choice.provider.map(Self.providerName), choice.model]
                            .compactMap { $0 }.joined(separator: " · ")).tag(choice)
                    }
                }
                Picker("Permissions", selection: $spec.preset) {
                    ForEach([LocalPermissionPreset.readOnly, .acceptEdits, .fullAccess], id: \.self) { preset in
                        Text(verbatim: preset.scheduleTitle).tag(preset)
                    }
                }
                Text("Chosen now and never asked while it runs: anything beyond it is refused.")
                    .font(.caption).foregroundStyle(.secondary)
                if spec.preset == .fullAccess {
                    Text("It will change files and run commands on this Mac without anyone watching.")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let error = store.schedules.error {
                    Text(verbatim: error).font(.callout).foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || spec.name.trimmingCharacters(in: .whitespaces).isEmpty || spec.prompt.isEmpty)
            }
            .padding()
        }
        .frame(width: 520, height: 560)
        .onAppear(perform: load)
    }

    /// Installed agents are stored as `agent:<id>`; show their names.
    private static func providerName(_ id: String) -> String {
        guard id.hasPrefix("agent:") else { return id }
        let names = ["claude": "Claude Code", "codex": "Codex", "copilot": "GitHub Copilot", "codebuddy": "CodeBuddy",
                     "opencode": "OpenCode", "antigravity": "Antigravity", "zcode": "ZCode", "minimax": "MiniMax Code",
                     "deepseek": "DeepSeek"]
        let agent = String(id.dropFirst("agent:".count))
        return names[agent] ?? agent
    }

    private var models: [ScheduleModel] {
        var seen = Set<ScheduleModel>()
        var result: [ScheduleModel] = []
        let current = spec.model.map { ScheduleModel(engine: spec.engine, provider: spec.provider, model: $0) }
        let used = store.sessions.sorted { $0.updatedAt > $1.updatedAt }.filter { !$0.model.isEmpty }
            .map { ScheduleModel(engine: $0.engine, provider: $0.provider, model: $0.model) }
        for choice in (current.map { [$0] } ?? []) + used where seen.insert(choice).inserted {
            result.append(choice)
        }
        return result
    }

    private var modelChoice: Binding<ScheduleModel> {
        Binding(get: { ScheduleModel(engine: spec.engine, provider: spec.provider, model: spec.model ?? "") },
                set: { spec.engine = $0.engine; spec.provider = $0.provider; spec.model = $0.model })
    }

    private func load() {
        switch spec.rule {
        case .once(let at):
            kind = .once
            date = Date(timeIntervalSince1970: Double(at) / 1_000)
        case .every(let value):
            kind = .every
            minutes = value
        case let .daily(hour, minute, days):
            kind = .daily
            time = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
            weekdays = Set(days)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: spec.cwd)
        if panel.runModal() == .OK, let url = panel.url { spec.cwd = url.path }
    }

    private func save() {
        var saved = spec
        switch kind {
        case .once: saved.rule = .once(at: Int64(date.timeIntervalSince1970 * 1_000))
        case .every: saved.rule = .every(minutes: minutes)
        case .daily:
            let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
            saved.rule = .daily(hour: parts.hour ?? 9, minute: parts.minute ?? 0, weekdays: weekdays.sorted())
        }
        // A one-off that already ran is switched off; saving it again switches it on.
        if saved.id != nil, case .once = saved.rule { saved.enabled = true }
        saving = true
        Task {
            if await store.schedules.save(saved) { close() }
            saving = false
        }
    }
}

extension LocalPermissionPreset {
    /// What a scheduled task may do, as the user chooses it.
    var scheduleTitle: String {
        switch self {
        case .readOnly: return String(localized: "Read only")
        case .acceptEdits: return String(localized: "Can edit files")
        case .fullAccess: return String(localized: "Full access")
        default: return rawValue
        }
    }
}

extension LocalScheduleRun {
    var label: String {
        let status: String
        switch self.status {
        case .running: status = String(localized: "Running")
        case .succeeded: status = String(localized: "Succeeded")
        case .failed: status = String(localized: "Failed")
        case .skipped: status = String(localized: "Skipped, still running")
        case .unknown: status = String(localized: "Unknown")
        }
        return denied > 0 ? "\(status) · \(String(localized: "\(denied) refused"))" : status
    }
}
#endif
