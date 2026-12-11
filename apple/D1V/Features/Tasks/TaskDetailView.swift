#if os(macOS)
import AppKit
import SwiftUI

/// Detail of one task: command and folder, the live output tail (read with `tasks.tail` while
/// the pane is visible, searchable), and its timeline.
struct TaskDetailView: View {
    @Environment(AppRouter.self) private var router
    let store: LocalAgentStore
    let task: LocalTaskInfo

    @State private var output = TaskOutputBuffer()
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.l) {
                    facts
                    outputSection
                    timeline
                }
                .padding(DS.Spacing.l)
            }
        }
        .task(id: task.id) { await pollOutput() }
    }

    /// Reads new output every second until the pane goes away or the task changes. Skips reads
    /// while no window of the app is visible (hidden, minimized or covered); the next read after
    /// that picks up everything from the last offset.
    private func pollOutput() async {
        output = TaskOutputBuffer()
        while !Task.isCancelled {
            if output.nextOffset != nil, !NSApp.occlusionState.contains(.visible) {
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            if let result = await store.tail(task.id, offset: output.nextOffset) {
                if !result.text.isEmpty || output.nextOffset == nil { output.append(result) }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatusDot(LocalAgentStyle.color(task.state), active: task.state == .running)
                Text(verbatim: task.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(WorkbenchTheme.text)
                    .lineLimit(2)
                Spacer()
                Button {
                    store.selectedTaskId = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.ghost)
                .help(Text("Close"))
            }
            HStack(spacing: 4) {
                TagChip(verbatim: TaskBoardModel.stateTitle(task.state), color: LocalAgentStyle.color(task.state))
                TagChip(verbatim: TaskBoardModel.kindTitle(task.kind), color: WorkbenchTheme.secondaryText, systemImage: TaskBoardModel.kindSymbol(task.kind), filled: false)
                SessionTag(session: store.session(task.origin.sessionId), sessionId: task.origin.sessionId) {
                    store.selectedSessionId = task.origin.sessionId
                    router.selection = .workbench
                }
                AgentTag(path: task.origin.agentPath)
            }
            HStack(spacing: 8) {
                if task.state.isActive {
                    Button("Stop") { store.stopTask(task.id) }
                        .buttonStyle(WorkbenchOutlineButtonStyle())
                }
                Button("Restart") { store.restartTask(task.id) }
                    .buttonStyle(WorkbenchOutlineButtonStyle())
                Button {
                    store.setPinned(task.lifetime != .pinned, taskId: task.id)
                } label: {
                    task.lifetime == .pinned ? Text("Unpin") : Text("Pin")
                }
                .buttonStyle(WorkbenchOutlineButtonStyle())
                ForEach(task.ports, id: \.self) { port in
                    TagChip(verbatim: "localhost:\(port)", color: WorkbenchTheme.accent, systemImage: "arrow.up.right") {
                        LocalAgentStyle.openPort(port)
                    }
                }
            }
        }
        .padding(DS.Spacing.l)
    }

    private var facts: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            if let command = task.command {
                fact("Command", command, mono: true)
            }
            if let cwd = task.cwd {
                fact("Folder", cwd, mono: true)
            }
            if let pid = task.pid {
                fact("Process", "\(pid)", mono: true)
            }
            if task.state.isActive, task.pid != nil {
                fact("CPU · Memory", "\(TaskBoardModel.cpu(task.cpu)) · \(TaskBoardModel.memory(task.rss))", mono: false)
            }
            fact("Kept", lifetimeText, mono: false)
            fact("When it ends", TaskBoardModel.wakeText(task.wake, sessions: store.directory.byId), mono: false)
        }
    }

    private var lifetimeText: String {
        switch task.lifetime {
        case .turn: return String(localized: "Until the turn ends")
        case .session: return String(localized: "Until the session ends")
        case .pinned: return String(localized: "Until you stop it")
        case .unknown: return ""
        }
    }

    private func fact(_ label: LocalizedStringKey, _ value: String, mono: Bool) -> some View {
        GridRow {
            Text(label)
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.tertiaryText)
                .gridColumnAlignment(.trailing)
            Text(verbatim: value)
                .font(mono ? WorkbenchTheme.Fonts.mono : WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.text)
                .textSelection(.enabled)
        }
    }

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Output")
                    .font(WorkbenchTheme.Fonts.sectionLabel)
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                Spacer()
                TextField("Search output", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)
            }
            let lines = output.lines(matching: search)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if lines.isEmpty {
                            outputPlaceholder
                                .font(WorkbenchTheme.Fonts.caption)
                                .foregroundStyle(WorkbenchTheme.tertiaryText)
                        }
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            Text(verbatim: line.isEmpty ? " " : line)
                                .font(WorkbenchTheme.Fonts.mono)
                                .foregroundStyle(WorkbenchTheme.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(8)
                }
                .frame(minHeight: 160, maxHeight: 320)
                .background(RoundedRectangle(cornerRadius: WorkbenchTheme.Metrics.cornerRadius).fill(WorkbenchTheme.fill))
                .onChange(of: lines.count) { _, count in
                    if search.isEmpty, count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
                }
            }
        }
    }

    private var outputPlaceholder: Text {
        if output.nextOffset == nil { return Text("Reading output…") }
        return search.isEmpty ? Text("No output yet.") : Text("No matching lines.")
    }

    private var timeline: some View {
        let entries = TaskTimeline.entries(for: task, sessions: store.directory.byId,
                                           notes: Self.notes(for: task.id, in: store.transcriptItems(for: task.origin.sessionId)))
        return VStack(alignment: .leading, spacing: 8) {
            Text("Timeline")
                .font(WorkbenchTheme.Fonts.sectionLabel)
                .foregroundStyle(WorkbenchTheme.secondaryText)
            ForEach(entries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: symbol(entry.kind))
                        .font(.system(size: 10))
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                        .frame(width: 14)
                    Text(entry.at.localDate, format: .dateTime.hour().minute().second())
                        .font(WorkbenchTheme.Fonts.caption.monospacedDigit())
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                    Text(verbatim: entry.text)
                        .font(WorkbenchTheme.Fonts.caption)
                        .foregroundStyle(WorkbenchTheme.text)
                }
            }
        }
    }

    /// `LocalTranscript.notes(for:)` over the rows alone, which live text does not invalidate.
    private static func notes(for taskId: LocalTaskID, in items: [LocalTranscriptItem]) -> [LocalTranscriptItem] {
        items.filter { item in
            if case .taskNote(let id, _) = item.kind { return id == taskId }
            return false
        }
    }

    private func symbol(_ kind: TaskTimelineEntry.Kind) -> String {
        switch kind {
        case .created: return "plus.circle"
        case .started: return "play.circle"
        case .note: return "text.bubble"
        case .ended: return "flag.checkered"
        case .woke: return "bell"
        }
    }
}
#endif
