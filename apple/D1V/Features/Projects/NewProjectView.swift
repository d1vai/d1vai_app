import SwiftUI

/// Sheet for creating a project from a prompt, optionally starting from a template.
struct NewProjectView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var prompt = ""
    @State private var templateRepo = ""
    @State private var templates: [ProjectTemplate] = []
    @State private var isCreating = false
    @State private var errorMessage: String?
    @State private var limitError: APIError?
    @FocusState private var promptFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("An online shop for my bakery with pickup times…", text: $prompt, prompt: Text("An online shop for my bakery with pickup times…"), axis: .vertical)
                        .titleAsPlaceholder()
                        .lineLimit(4...10)
                        .focused($promptFocused)
                        .accessibilityLabel(Text("Project description"))
                } header: {
                    Text("What do you want to build?")
                } footer: {
                    Text("D1V names the project and sets up the code, database and hosting from this description.")
                }

                Section {
                    Picker("Template", selection: $templateRepo) {
                        Text("Automatic").tag("")
                        ForEach(templates) { template in
                            Text(verbatim: template.name).tag(template.templateRepo)
                        }
                    }
                } footer: {
                    if let selected = templates.first(where: { $0.templateRepo == templateRepo }), !selected.summary.isEmpty {
                        Text(verbatim: selected.summary)
                    } else {
                        Text("D1V picks the best starting point for your idea.")
                    }
                }

                if let errorMessage {
                    Section {
                        InlineBanner(verbatim: errorMessage)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }

                if isCreating {
                    Section {
                        HStack(spacing: DS.Spacing.m) {
                            ProgressView()
                            Text("Setting up your project. This can take a minute…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(isCreating)
            .navigationTitle("New Project")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isCreating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create", action: create)
                        .disabled(!canCreate)
                }
            }
            .interactiveDismissDisabled(isCreating)
            .planLimitAlert(error: $limitError) { dismiss() }
            .task {
                promptFocused = true
                templates = ((try? await environment.projects.templates()) ?? [])
                    .filter { !$0.templateRepo.isEmpty }
                    .sorted { ($0.rank, $0.name) < ($1.rank, $1.name) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 400)
        #endif
    }

    private var trimmedPrompt: String {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canCreate: Bool {
        !isCreating && trimmedPrompt.count >= 3
    }

    private func create() {
        guard canCreate else { return }
        isCreating = true
        errorMessage = nil
        let request = CreateProjectRequest(prompt: trimmedPrompt, templateRepo: templateRepo)
        Task {
            defer { isCreating = false }
            do {
                let result = try await environment.projects.create(request)
                environment.projectList.upsert(result.project)
                await environment.membership.refresh()
                dismiss()
                environment.router.open(result.project)
            } catch {
                let apiError = error.asAPIError
                if apiError.isPlanLimit {
                    limitError = apiError
                    await environment.membership.refresh()
                } else if !apiError.isCancelled {
                    errorMessage = apiError.userMessage
                }
            }
        }
    }
}

#if DEBUG
#Preview {
    NewProjectView().appEnvironment(.demo())
}
#endif
