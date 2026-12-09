import SwiftUI

/// Project files: a searchable tree and a viewer with simple editing.
struct CodePane: View {
    @Bindable var store: CodeStore

    @Environment(AppRouter.self) private var router
    @State private var pendingNode: ProjectFileNode?
    @State private var confirmDiscard = false

    var body: some View {
        GeometryReader { geometry in
            Group {
                if store.hoursExhausted, store.tree.value == nil {
                    limitState
                } else if geometry.size.width >= 620 {
                    HStack(spacing: 0) {
                        FileTreeView(store: store, select: select)
                            .frame(width: min(280, geometry.size.width * 0.36))
                        Divider()
                        viewer(showsBack: false)
                    }
                } else if store.selected != nil {
                    viewer(showsBack: true)
                } else {
                    FileTreeView(store: store, select: select)
                }
            }
        }
        .task { await store.loadTree() }
        .confirmationDialog(Text("Discard your changes?"), isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) {
                store.cancelEditing()
                if let node = pendingNode {
                    store.open(node)
                } else {
                    store.close()
                }
                pendingNode = nil
            }
            Button("Keep Editing", role: .cancel) { pendingNode = nil }
        }
        .errorAlert("Couldn't Save", message: $store.notice)
    }

    private func select(_ node: ProjectFileNode?) {
        if store.isDirty {
            pendingNode = node
            confirmDiscard = true
        } else if let node {
            store.open(node)
        } else {
            store.close()
        }
    }

    private func viewer(showsBack: Bool) -> some View {
        FileViewer(store: store, back: showsBack ? { select(nil) } : nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var limitState: some View {
        ContentUnavailableView {
            Label("Cloud Workspace Hours Used Up", systemImage: "hourglass.bottomhalf.filled")
        } description: {
            Text("Files live in your cloud workspace, which is paused until your hours reset or you upgrade.")
        } actions: {
            Button("View Plans") { router.open(.plan) }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Tree

private struct FileTreeView: View {
    @Bindable var store: CodeStore
    let select: (ProjectFileNode?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(text: $store.query, prompt: Text("Search files")) {
                        Text("Search files")
                    }
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    if !store.query.isEmpty {
                        Button {
                            store.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Clear search"))
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                Button {
                    Task { await store.loadTree(force: true) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                        .expandedHitArea(10)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, DS.Spacing.m)
            .padding(.vertical, 8)
            .background(.bar)

            Divider()
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.tree {
        case .idle, .loading:
            List {
                ForEach(0..<8, id: \.self) { _ in
                    Label { Text(verbatim: "placeholder-file.tsx") } icon: { Image(systemName: "doc") }
                }
                .redacted(reason: .placeholder)
            }
            .listStyle(.plain)
            .accessibilityHidden(true)
        case .failed(let error):
            ErrorStateView(error: error) { Task { await store.loadTree(force: true) } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let root):
            if !store.query.trimmingCharacters(in: .whitespaces).isEmpty {
                let matches = store.matches
                if matches.isEmpty {
                    ContentUnavailableView.search(text: store.query)
                } else {
                    List(matches) { node in
                        row(node, showsPath: true)
                    }
                    .listStyle(.plain)
                }
            } else if (root.children ?? []).isEmpty {
                ContentUnavailableView {
                    Label("No Files Yet", systemImage: "folder")
                } description: {
                    Text("Files appear here once the agent creates them.")
                }
            } else {
                List {
                    OutlineGroup(root.children ?? [], children: \.children) { node in
                        row(node, showsPath: false)
                    }
                }
                .listStyle(.plain)
                .refreshableOnCommand { await store.loadTree(force: true) }
            }
        }
    }

    @ViewBuilder
    private func row(_ node: ProjectFileNode, showsPath: Bool) -> some View {
        if node.isDirectory {
            Label {
                Text(verbatim: node.name)
            } icon: {
                Image(systemName: "folder.fill").foregroundStyle(Color.accentColor.opacity(0.8))
            }
        } else {
            Button {
                select(node)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: node.name)
                            .foregroundStyle(.primary)
                        if showsPath, node.path != node.name {
                            Text(verbatim: node.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                } icon: {
                    Image(systemName: FileTreeView.symbol(for: node)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(store.selected?.path == node.path ? Color.accentColor.opacity(0.16) : nil)
            .contextMenu {
                Button {
                    ChatPasteboard.copy(node.path)
                } label: {
                    Label("Copy Path", systemImage: "doc.on.doc")
                }
            }
        }
    }

    static func symbol(for node: ProjectFileNode) -> String {
        if node.isImage { return "photo" }
        switch node.fileExtension {
        case "md", "txt": return "doc.plaintext"
        case "json", "yml", "yaml", "toml", "env": return "gearshape"
        case "css", "scss": return "paintbrush"
        case "sql": return "cylinder"
        case "ts", "tsx", "js", "jsx", "swift", "py", "go", "rs", "html": return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }
}

// MARK: - Viewer

private struct FileViewer: View {
    @Bindable var store: CodeStore
    /// Shown in compact width, where the viewer replaces the tree.
    let back: (() -> Void)?

    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            if store.selected != nil {
                header
                Divider()
            }
            content
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let back {
                Button(action: back) {
                    Label("Files", systemImage: "chevron.left")
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: store.selected?.name ?? "")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if let path = store.selected?.path, path.contains("/") {
                    Text(verbatim: path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 8)
            if let open = store.file.value, !open.content.isBinary {
                if store.isEditing {
                    Button("Cancel") { store.cancelEditing() }
                        .disabled(store.isSaving)
                    Button {
                        Task { await store.save() }
                    } label: {
                        if store.isSaving {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Save").fontWeight(.semibold)
                        }
                    }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(store.isSaving || !store.isDirty)
                } else {
                    Button {
                        ChatPasteboard.copy(open.content.content)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Label {
                            Text("Copy")
                        } icon: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        }
                        .labelStyle(.iconOnly)
                    }
                    if open.content.isEditable {
                        Button("Edit") { store.beginEditing() }
                            .keyboardShortcut("e", modifiers: .command)
                    }
                }
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder
    private var content: some View {
        switch store.file {
        case .idle:
            ContentUnavailableView {
                Label("Select a File", systemImage: "doc.text.magnifyingglass")
            } description: {
                Text("Choose a file to view its contents.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let error):
            ErrorStateView(error: error) {
                if let node = store.selected { store.open(node) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let open):
            if open.node.isImage, let data = open.content.binaryData, let image = Image(chatImageData: data) {
                ScrollView([.horizontal, .vertical]) {
                    image
                        .interpolation(.high)
                        .padding(DS.Spacing.xl)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.groupedBackground)
            } else if open.content.isBinary {
                ContentUnavailableView {
                    Label("Can't Show This File", systemImage: "doc.zipper")
                } description: {
                    Text("This is a binary file.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.isEditing {
                TextEditor(text: $store.editText)
                    .font(.system(.footnote, design: .monospaced))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.asciiCapable)
                    #endif
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 6)
            } else {
                VStack(spacing: 0) {
                    if !open.content.isEditable {
                        InlineBanner("This file is larger than 1 MB, so it opens read-only.", systemImage: "lock.doc")
                            .padding(DS.Spacing.s)
                    }
                    CodeLinesView(lines: open.lines)
                }
            }
        }
    }
}

/// Line-numbered code. Lines are laid out lazily and wrap, so long files and long lines stay cheap.
private struct CodeLinesView: View {
    let lines: [AttributedString]

    var body: some View {
        let digits = max(2, String(lines.count).count)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(lines.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: String(index + 1))
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                            .frame(width: CGFloat(digits) * 8.5, alignment: .trailing)
                            .accessibilityHidden(true)
                        Text(lines[index])
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .font(.system(.footnote, design: .monospaced))
            .textSelection(.enabled)
            .padding(.horizontal, DS.Spacing.m)
            .padding(.vertical, DS.Spacing.s)
        }
    }
}
