import SwiftUI

/// Sheet for sharing one of the user's projects with the community, or updating its post.
struct PublishPostSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ProjectListStore.self) private var projects
    @Environment(\.dismiss) private var dismiss

    var onSaved: () -> Void = {}

    @State private var projectId = ""
    @State private var title = ""
    @State private var summary = ""
    @State private var publish = true
    @State private var existing: CommunityPost?
    @State private var isLoadingPost = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var available: [Project] {
        projects.projects.filter { $0.status.lowercased() != "archived" }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Project", selection: $projectId) {
                        Text("Choose a Project").tag("")
                        ForEach(available) { project in
                            Text(verbatim: project.name.isEmpty ? project.id : project.name).tag(project.id)
                        }
                    }
                } footer: {
                    if isLoadingPost {
                        Text("Checking whether this project is already shared…")
                    } else if let existing {
                        Text(existing.isPublished ? "This project is already shared. Saving updates its post." : "This project has an unpublished draft.")
                    }
                }

                Section {
                    TextField("Title", text: $title, prompt: Text("Title"))
                        .titleAsPlaceholder()
                    TextField("What does it do, and who is it for?", text: $summary, prompt: Text("What does it do, and who is it for?"), axis: .vertical)
                        .titleAsPlaceholder()
                        .lineLimit(3...8)
                        .accessibilityLabel(Text("Summary"))
                } header: {
                    Text("Post")
                }

                Section {
                    Toggle("Visible to Everyone", isOn: $publish)
                } footer: {
                    Text("Published posts appear in the community with your public name and a link to the project's live app.")
                }

                if let errorMessage {
                    Section {
                        InlineBanner(verbatim: errorMessage)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(isSaving)
            .navigationTitle("Share a Project")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Save", action: save).disabled(!canSave)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
            .task { await projects.load() }
            .task(id: projectId) { await loadExisting() }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 420)
        #endif
    }

    private var canSave: Bool {
        !projectId.isEmpty && !isLoadingPost && title.trimmingCharacters(in: .whitespaces).count >= 2
    }

    private func loadExisting() async {
        existing = nil
        guard !projectId.isEmpty else { return }
        isLoadingPost = true
        defer { isLoadingPost = false }
        let project = available.first { $0.id == projectId }
        let post = try? await environment.community.post(forProject: projectId)
        guard !Task.isCancelled else { return }
        existing = post
        title = post?.title ?? project?.name ?? ""
        summary = post?.summary ?? project?.summary ?? ""
        publish = post?.isPublished ?? true
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        errorMessage = nil
        Task {
            defer { isSaving = false }
            do {
                try await environment.community.upsertPost(
                    projectId: projectId, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                    summary: summary.trimmingCharacters(in: .whitespacesAndNewlines), publish: publish
                )
                onSaved()
                dismiss()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}
