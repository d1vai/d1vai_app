#if os(iOS)
import SwiftUI

/// A file and its unified diff, as shown in the sheet.
struct RemoteDiff: Identifiable, Equatable {
    var path: String
    var diff: String
    var id: String { path + diff }
}

/// "+48 −12".
struct RemoteLineCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 6) {
            if added > 0 { Text(verbatim: "+\(added)").foregroundStyle(.green) }
            if removed > 0 { Text(verbatim: "−\(removed)").foregroundStyle(.red) }
        }
        .font(.footnote.monospacedDigit())
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(added) lines added, \(removed) removed"))
    }
}

/// Consecutive file edits: the latest file and the lines changed; open, one row per edit.
struct RemoteEditGroupRow: View {
    let items: ArraySlice<LocalTranscriptItem>
    let openDiff: (RemoteDiff) -> Void

    private var calls: [LocalToolCallEntry] {
        items.compactMap { item in
            if case .tool(let call) = item.kind { return call }
            return nil
        }
    }

    var body: some View {
        let calls = calls
        VStack(alignment: .leading, spacing: 0) {
            ForEach(calls, id: \.callId) { call in
                if call.callId != calls.first?.callId { Divider() }
                Button {
                    if let diff = call.diff, !diff.isEmpty { openDiff(RemoteDiff(path: call.path ?? "", diff: diff)) }
                } label: {
                    HStack(spacing: DS.Spacing.s) {
                        Group {
                            switch call.result?.status {
                            case nil: ProgressView().controlSize(.small)
                            case .ok?: Image(systemName: "pencil.line").foregroundStyle(.secondary)
                            case .denied?: Image(systemName: "hand.raised").foregroundStyle(.orange)
                            default: Image(systemName: "xmark.circle").foregroundStyle(.red)
                            }
                        }
                        .frame(minWidth: 20)
                        .accessibilityHidden(true)
                        Text(verbatim: RemoteTurnText.edit(call))
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: DS.Spacing.s)
                        if let lines = call.result?.lines, !call.hasFailed {
                            RemoteLineCounts(added: lines.added, removed: lines.removed)
                        }
                        if call.diff?.isEmpty == false {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.subheadline)
                    .padding(.horizontal, DS.Spacing.m)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
            }
        }
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
    }
}

struct RemoteDiffSheet: View {
    let diff: RemoteDiff
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let lines = diff.diff.split(separator: "\n", omittingEmptySubsequences: false)
            .drop { $0.hasPrefix("---") || $0.hasPrefix("+++") }
        let counts = LocalLineChanges(diff: diff.diff)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: diff.path).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        RemoteLineCounts(added: counts.added, removed: counts.removed)
                    }
                    .padding(DS.Spacing.l)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line.isEmpty ? " " : String(line))
                                .font(.footnote.monospaced())
                                .foregroundStyle(line.hasPrefix("@@") ? Color.secondary : Color.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, DS.Spacing.m)
                                .padding(.vertical, 1)
                                .background(line.hasPrefix("+") ? Color.green.opacity(0.16)
                                            : line.hasPrefix("-") ? Color.red.opacity(0.16) : Color.clear)
                        }
                    }
                }
            }
            .navigationTitle(Text(verbatim: (diff.path as NSString).lastPathComponent))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
#endif
