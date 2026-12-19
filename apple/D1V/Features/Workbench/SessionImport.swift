#if os(macOS)
import SwiftUI

/// Importing sessions from other coding agents (Claude Code, Codex) into the local workbench.
///
/// For now this only shows what was found on this Mac: the import itself is not built yet.
@MainActor
@Observable
final class SessionImportCenter {
    static let shared = SessionImportCenter()
    var isPresented = false
}

/// The entry point, in the sidebar's Sessions header and on the New Session page.
struct SessionImportButton: View {
    var showsTitle = false

    var body: some View {
        Button {
            SessionImportCenter.shared.isPresented = true
        } label: {
            if showsTitle {
                Label("Import Sessions", systemImage: "square.and.arrow.down")
                    .labelStyle(.titleAndIcon)
            } else {
                Image(systemName: "square.and.arrow.down")
            }
        }
        .buttonStyle(.borderless)
        .help(Text("Import sessions from Claude Code or Codex"))
        .accessibilityLabel(Text("Import Sessions"))
    }
}

/// A source of sessions on this Mac and how many it holds.
struct SessionImportSource: Identifiable, Equatable {
    let id: String
    let name: String
    let folder: URL
    var count: Int?

    static func onThisMac(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [SessionImportSource] {
        [
            SessionImportSource(id: "claude-code", name: "Claude Code", folder: home.appendingPathComponent(".claude/projects")),
            SessionImportSource(id: "codex", name: "Codex", folder: home.appendingPathComponent(".codex/sessions")),
        ]
    }

    /// Transcript files (`.jsonl`) under the folder. Claude Code keeps a session's subagents
    /// in a `subagents` folder next to it: those are not sessions of their own.
    static func countSessions(in folder: URL) -> Int? {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return nil }
        var count = 0
        for case let url as URL in walker {
            if url.lastPathComponent == "subagents" { walker.skipDescendants(); continue }
            if url.pathExtension == "jsonl" { count += 1 }
        }
        return count
    }
}

struct SessionImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var sources = SessionImportSource.onThisMac()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Import Sessions")
                .font(.title2.weight(.semibold))
            Text("Bring conversations from other coding agents into D1V, to read them here and continue them.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(sources) { source in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: source.name)
                            Text(verbatim: source.folder.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Group {
                            if let count = source.count {
                                count > 0 ? Text("\(count) sessions") : Text("None found")
                            } else {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 10)
                    if source != sources.last { Divider() }
                }
            }
            Label("Importing is coming in a later version.", systemImage: "info.circle")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .task {
            for index in sources.indices {
                let folder = sources[index].folder
                let count = await Task.detached(priority: .userInitiated) { SessionImportSource.countSessions(in: folder) ?? 0 }.value
                sources[index].count = count
            }
        }
    }
}
#endif
