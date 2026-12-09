import SwiftUI

/// Read-only repository history: branches and their recent commits.
struct RepositoryView: View {
    let store: ProjectDetailStore

    @Environment(\.openURL) private var openURL
    @State private var branch = ""
    @State private var commits = Loader<[RepoCommit]>()

    private var repositoryURL: URL? {
        guard let name = store.project.repositoryFullName, !name.isEmpty else { return nil }
        return URL(string: "https://github.com/\(name)")
    }

    var body: some View {
        LoadStateView(state: store.branches.state, retry: { Task { await store.loadBranches(force: true) } }) { branches in
            if branches.isEmpty {
                ContentUnavailableView {
                    Label("No Repository Yet", systemImage: "arrow.triangle.branch")
                } description: {
                    Text("Commits show up here once D1V has saved code for this project.")
                }
            } else {
                List {
                    Section {
                        if let name = store.project.repositoryFullName, !name.isEmpty {
                            LabeledContent("Repository") {
                                Text(verbatim: name).textSelection(.enabled)
                            }
                        }
                        Picker(selection: $branch) {
                            ForEach(branches) { item in
                                Text(verbatim: item.name).tag(item.name)
                            }
                        } label: {
                            Label("Branch", systemImage: "arrow.triangle.branch")
                        }
                    }

                    Section("Commits") {
                        switch commits.state {
                        case .idle, .loading:
                            ForEach(0..<5, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                                    Text(verbatim: "Placeholder commit message")
                                    Text(verbatim: "abc1234 · author · 2 hours ago").font(.caption)
                                }
                                .redacted(reason: .placeholder)
                            }
                        case .failed(let error):
                            ErrorStateView(error: error) { Task { await loadCommits(force: true) } }
                        case .loaded(let list):
                            if list.isEmpty {
                                Label("No commits on this branch", systemImage: "clock")
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(list) { commit in
                                    NavigationLink(value: ProjectDetailRoute.commit(commit)) {
                                        commitRow(commit)
                                    }
                                    .contextMenu {
                                        Button {
                                            store.copy(commit.sha)
                                        } label: {
                                            Label("Copy Commit Hash", systemImage: "number")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .platformGroupedListStyle()
                .refreshableOnCommand {
                    await store.loadBranches(force: true)
                    await loadCommits(force: true)
                }
            }
        }
        .toolbar {
            if let repositoryURL {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        openURL(repositoryURL)
                    } label: {
                        Label("Open on GitHub", systemImage: "arrow.up.forward.square")
                    }
                }
            }
        }
        .task {
            await store.loadBranches()
            if branch.isEmpty, let list = store.branches.value {
                let preferred = store.currentBranch
                branch = list.first { $0.name == preferred }?.name ?? list.first?.name ?? ""
            }
        }
        .task(id: branch) {
            guard !branch.isEmpty else { return }
            await loadCommits(force: false)
            #if DEBUG
            if DemoLaunch.take("commit"), let first = commits.value?.first {
                router.projectsPath.append(ProjectDetailRoute.commit(first))
            }
            #endif
        }
    }

    @Environment(AppRouter.self) private var router

    private func commitRow(_ commit: RepoCommit) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text(verbatim: commit.title)
                .lineLimit(2)
            HStack(spacing: DS.Spacing.s) {
                Text(verbatim: commit.shortSha).font(.caption.monospaced())
                if let author = commit.authorName, !author.isEmpty {
                    Text(verbatim: author).lineLimit(1)
                }
                if let when = Format.relative(commit.date) {
                    Text(verbatim: when).lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func loadCommits(force: Bool) async {
        let branch = branch
        await commits.load(key: branch, force: force) { [service = store.service, id = store.project.id] in
            try await service.commits(projectId: id, branch: branch)
        }
    }
}

/// The files a commit changed, with their diffs.
struct CommitDiffView: View {
    let store: ProjectDetailStore
    let commit: RepoCommit

    static let maxLinesPerFile = 400

    @State private var loader = Loader<CommitDiff>()
    @State private var collapsed: Set<String> = []

    var body: some View {
        LoadStateView(state: loader.state, retry: { Task { await load(force: true) } }) { diff in
            List {
                Section {
                    VStack(alignment: .leading, spacing: DS.Spacing.s) {
                        Text(verbatim: commit.title).font(.headline)
                        if let body = commit.body {
                            Text(verbatim: body)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: DS.Spacing.m) {
                            Text(verbatim: commit.shortSha).font(.caption.monospaced())
                            if let author = commit.authorName { Text(verbatim: author) }
                            if let when = Format.relative(commit.date) { Text(verbatim: when) }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        HStack(spacing: DS.Spacing.m) {
                            Text("\(diff.files.count) files changed")
                            Text(verbatim: "+\(diff.additions)").foregroundStyle(.green)
                            Text(verbatim: "−\(diff.deletions)").foregroundStyle(.red)
                        }
                        .font(.footnote.monospacedDigit())
                    }
                    .padding(.vertical, DS.Spacing.xs)
                }

                ForEach(diff.files) { file in
                    Section {
                        if !collapsed.contains(file.id) {
                            patch(file)
                                .listRowInsets(EdgeInsets())
                        }
                    } header: {
                        fileHeader(file)
                    }
                }
            }
            .platformGroupedListStyle()
        }
        .navigationTitle(Text(verbatim: commit.shortSha))
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.copy(commit.sha)
                } label: {
                    Label("Copy Commit Hash", systemImage: "number")
                }
            }
        }
        .task { await load(force: false) }
    }

    private func fileHeader(_ file: CommitFile) -> some View {
        Button {
            if collapsed.contains(file.id) { collapsed.remove(file.id) } else { collapsed.insert(file.id) }
        } label: {
            HStack(spacing: DS.Spacing.s) {
                Image(systemName: collapsed.contains(file.id) ? "chevron.forward" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .frame(width: 12)
                Text(verbatim: file.filename)
                    .font(.footnote.monospaced())
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: DS.Spacing.s)
                Text(verbatim: "+\(file.additions)").foregroundStyle(.green)
                Text(verbatim: "−\(file.deletions)").foregroundStyle(.red)
            }
            .font(.caption.monospacedDigit())
            .textCase(nil)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: file.filename))
        .accessibilityValue(Text(collapsed.contains(file.id) ? "Collapsed" : "Expanded"))
    }

    @ViewBuilder
    private func patch(_ file: CommitFile) -> some View {
        if let text = file.patch, !text.isEmpty {
            let all = DiffLine.parse(text)
            let lines = all.prefix(CommitDiffView.maxLinesPerFile)
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        Text(verbatim: line.text.isEmpty ? " " : line.text)
                            .font(.caption.monospaced())
                            .foregroundStyle(CommitDiffView.foreground(line.kind))
                            .padding(.horizontal, DS.Spacing.m)
                            .padding(.vertical, 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CommitDiffView.background(line.kind))
                    }
                    if all.count > lines.count {
                        Text("Showing the first \(lines.count) of \(all.count) lines")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(DS.Spacing.m)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .containerRelativeFrame(.horizontal, alignment: .leading) { length, _ in length }
                .padding(.vertical, DS.Spacing.xs)
            }
            .textSelection(.enabled)
        } else {
            Text("No text changes to show (binary or renamed file).")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(DS.Spacing.m)
        }
    }

    private static func foreground(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .addition: return .green
        case .deletion: return .red
        case .hunk: return .secondary
        case .context: return .primary
        }
    }

    private static func background(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .addition: return Color.green.opacity(0.10)
        case .deletion: return Color.red.opacity(0.10)
        case .hunk: return Color.secondary.opacity(0.08)
        case .context: return .clear
        }
    }

    private func load(force: Bool) async {
        await loader.load(force: force) { [service = store.service, id = store.project.id] in
            try await service.commitDiff(projectId: id, sha: commit.sha)
        }
    }
}
