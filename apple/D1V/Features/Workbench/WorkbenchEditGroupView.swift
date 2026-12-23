#if os(macOS)
import SwiftUI

/// Consecutive file edits in one card. Closed, it shows the latest file, how many edits there
/// were and the lines they changed; open, every edit with its diff. The card stays the same one
/// while edits are added, so a run of them does not push the page down.
struct EditGroupRow: View {
    let items: ArraySlice<LocalTranscriptItem>
    @State var expanded = false

    private var calls: [LocalToolCallEntry] {
        items.compactMap { item in
            if case .tool(let call) = item.kind { return call }
            return nil
        }
    }

    var body: some View {
        let calls = calls
        VStack(alignment: .leading, spacing: 4) {
            if let first = items.first, first.isFromSubagent { AgentTag(path: first.agentPath) }
            if let latest = calls.last {
                VStack(alignment: .leading, spacing: 0) {
                    header(latest, calls: calls)
                    if expanded {
                        Rectangle().fill(WorkbenchTheme.divider).frame(height: 1)
                        if calls.count == 1 {
                            EditDetail(call: latest).padding(10)
                        } else {
                            ForEach(calls, id: \.callId) { EditRow(call: $0) }
                                .padding(.vertical, 2)
                        }
                    }
                }
                .background(WorkbenchTheme.fill.opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: WorkbenchTheme.Metrics.cornerRadius, style: .continuous))
            }
        }
    }

    private func header(_ latest: LocalToolCallEntry, calls: [LocalToolCallEntry]) -> some View {
        let failed = calls.dropLast().filter(\.hasFailed).count
        return Button {
            withAnimation(.snappy(duration: 0.18)) { expanded.toggle() }
        } label: {
            HStack(spacing: 8) {
                EditStatusIcon(call: latest)
                PacedText(text: EditText.title(latest), hold: 0.4)
                    .font(WorkbenchTheme.Fonts.toolTitle)
                    .foregroundStyle(WorkbenchTheme.text)
                    .truncationMode(.middle)
                if calls.count > 1 {
                    Text("\(calls.count) edits")
                        .font(WorkbenchTheme.Fonts.caption.monospacedDigit())
                        .foregroundStyle(WorkbenchTheme.tertiaryText)
                        .contentTransition(.numericText())
                        .animation(.snappy(duration: 0.2), value: calls.count)
                        .fixedSize()
                }
                if failed > 0 {
                    Text("\(failed) failed")
                        .font(WorkbenchTheme.Fonts.caption)
                        .foregroundStyle(WorkbenchTheme.Status.failure)
                        .fixedSize()
                }
                Spacer(minLength: 4)
                EditLineCounts(calls: calls)
                RowChevron(expanded: expanded)
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 0)
        .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
        .help(Text(verbatim: latest.path ?? EditText.title(latest)))
    }
}

/// One edit in the open card.
private struct EditRow: View {
    let call: LocalToolCallEntry
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    EditStatusIcon(call: call)
                    Text(verbatim: EditText.name(call) ?? EditText.title(call))
                        .foregroundStyle(WorkbenchTheme.text)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    if let folder = EditText.folder(call) {
                        Text(verbatim: folder)
                            .foregroundStyle(WorkbenchTheme.tertiaryText)
                            .truncationMode(.head)
                    }
                    Spacer(minLength: 4)
                    EditLineCounts(calls: [call])
                    RowChevron(expanded: expanded)
                }
                .font(WorkbenchTheme.Fonts.caption)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverHighlight(cornerRadius: 0)
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
            .help(Text(verbatim: call.path ?? ""))
            if expanded {
                EditDetail(call: call).padding(.horizontal, 10).padding(.bottom, 8)
            }
        }
    }
}

/// The diff says it all; without one, what any tool call shows.
private struct EditDetail: View {
    let call: LocalToolCallEntry

    var body: some View {
        if let diff = call.diff, !diff.isEmpty, !call.hasFailed {
            UnifiedDiffView(diff: diff)
        } else {
            ToolCallDetail(call: call)
        }
    }
}

private struct EditStatusIcon: View {
    let call: LocalToolCallEntry

    var body: some View {
        Group {
            switch call.result?.status {
            case nil: ProgressView().controlSize(.mini)
            case .ok?: Image(systemName: "checkmark").foregroundStyle(WorkbenchTheme.Status.success)
            case .denied?: Image(systemName: "hand.raised").foregroundStyle(WorkbenchTheme.Status.waiting)
            default: Image(systemName: "xmark").foregroundStyle(WorkbenchTheme.Status.failure)
            }
        }
        .font(.system(size: 10, weight: .bold))
        .frame(width: 14, height: 14)
    }
}

/// "+48 −12", nothing before a diff is known.
private struct EditLineCounts: View {
    let calls: [LocalToolCallEntry]

    var body: some View {
        // An edit that failed changed nothing.
        let lines = calls.lazy.filter { !$0.hasFailed }.compactMap { $0.result?.lines }
        let added = lines.reduce(0) { $0 + $1.added }
        let removed = lines.reduce(0) { $0 + $1.removed }
        HStack(spacing: 5) {
            if added > 0 { Text(verbatim: "+\(added)").foregroundStyle(WorkbenchTheme.Status.success) }
            if removed > 0 { Text(verbatim: "−\(removed)").foregroundStyle(WorkbenchTheme.Status.failure) }
        }
        .font(WorkbenchTheme.Fonts.caption.monospacedDigit())
        .fixedSize()
    }
}

enum EditText {
    /// "Edited home_page.dart", "Editing home_page.dart".
    static func title(_ call: LocalToolCallEntry) -> String {
        let name = name(call) ?? String(localized: "files")
        return call.isRunning ? String(localized: "Editing \(name)") : String(localized: "Edited \(name)")
    }

    static func name(_ call: LocalToolCallEntry) -> String? {
        guard let path = call.path, !path.isEmpty else { return nil }
        return (path as NSString).lastPathComponent
    }

    static func folder(_ call: LocalToolCallEntry) -> String? {
        let folder = ((call.path ?? "") as NSString).deletingLastPathComponent
        return folder.isEmpty ? nil : folder
    }
}
#endif
