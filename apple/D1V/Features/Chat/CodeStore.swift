import Foundation
import Observation
import SwiftUI

/// A file opened in the code viewer.
struct OpenFile: Equatable {
    var node: ProjectFileNode
    var content: ProjectFileContent
    /// Highlighted lines of a text file.
    var lines: [AttributedString]
}

/// File tree and the open file of a project's cloud workspace.
@MainActor
@Observable
final class CodeStore {
    let projectId: String

    private(set) var tree: LoadingState<ProjectFileNode> = .idle
    /// The workspace cannot start because this month's hours are used up.
    private(set) var hoursExhausted = false
    private(set) var selected: ProjectFileNode?
    private(set) var file: LoadingState<OpenFile> = .idle
    private(set) var isSaving = false
    var query = ""
    var isEditing = false
    var editText = ""
    var notice: String?

    @ObservationIgnored private let service: ProjectFilesService
    @ObservationIgnored private var openTask: Task<Void, Never>?

    init(projectId: String, api: APIClient) {
        self.projectId = projectId
        self.service = ProjectFilesService(api: api)
    }

    var isDirty: Bool {
        isEditing && editText != (file.value?.content.content ?? "")
    }

    /// Every file under the root, for searching by name.
    var matches: [ProjectFileNode] {
        guard let root = tree.value else { return [] }
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return [] }
        return Array(CodeStore.files(in: root).filter { $0.path.localizedCaseInsensitiveContains(needle) }.prefix(200))
    }

    static func files(in node: ProjectFileNode) -> [ProjectFileNode] {
        node.isDirectory ? (node.children ?? []).flatMap(files(in:)) : [node]
    }

    func loadTree(force: Bool = false) async {
        if !force, tree.value != nil { return }
        if tree.value == nil { tree = .loading }
        do {
            tree = .loaded(try await service.structure(projectId: projectId))
            hoursExhausted = false
        } catch {
            let apiError = error.asAPIError
            if case .workspaceHoursExhausted = apiError {
                hoursExhausted = true
                tree = .failed(apiError)
            } else if apiError.isCancelled {
                if tree.value == nil { tree = .idle }
            } else if tree.value == nil {
                tree = .failed(apiError)
            }
        }
    }

    func open(_ node: ProjectFileNode) {
        guard !node.isDirectory else { return }
        openTask?.cancel()
        selected = node
        isEditing = false
        file = .loading
        openTask = Task {
            do {
                let content = try await service.file(projectId: projectId, path: node.path)
                let lines = await CodeStore.highlight(content, node: node)
                guard !Task.isCancelled else { return }
                file = .loaded(OpenFile(node: node, content: content, lines: lines))
            } catch {
                let apiError = error.asAPIError
                guard !apiError.isCancelled, !Task.isCancelled else { return }
                if case .workspaceHoursExhausted = apiError { hoursExhausted = true }
                file = .failed(apiError)
            }
        }
    }

    func close() {
        openTask?.cancel()
        selected = nil
        isEditing = false
        file = .idle
    }

    func beginEditing() {
        guard let open = file.value, open.content.isEditable else { return }
        editText = open.content.content
        isEditing = true
    }

    func cancelEditing() {
        isEditing = false
        editText = ""
    }

    func save() async {
        guard isEditing, !isSaving, var open = file.value else { return }
        guard isDirty else {
            isEditing = false
            return
        }
        isSaving = true
        defer { isSaving = false }
        let text = editText
        do {
            try await service.save(projectId: projectId, path: open.node.path, data: Data(text.utf8))
            open.content.content = text
            open.content.size = text.utf8.count
            open.lines = await CodeStore.highlight(open.content, node: open.node)
            file = .loaded(open)
            isEditing = false
        } catch {
            let apiError = error.asAPIError
            if !apiError.isCancelled { notice = apiError.userMessage }
        }
    }

    /// Highlighting runs off the main thread; large files can take a moment.
    private static func highlight(_ content: ProjectFileContent, node: ProjectFileNode) async -> [AttributedString] {
        guard !content.isBinary else { return [] }
        let text = content.content
        let language = node.fileExtension.isEmpty ? node.name : node.fileExtension
        return await Task.detached(priority: .userInitiated) {
            CodeHighlighting.lines(text, language: language)
        }.value
    }
}
