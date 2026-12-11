import SwiftUI

/// Home screen: plan summary card, searchable project list, create and delete.
/// Hosted in the Projects navigation stack (`AppRouter.projectsPath`).
struct ProjectsView: View {
    @Environment(ProjectListStore.self) private var store
    @Environment(MembershipStore.self) private var membership
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router

    @State private var query = ""
    @State private var showNewProject = false
    @State private var showLimitAlert = false
    @State private var pendingDelete: Project?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                Button {
                    router.open(.plan)
                } label: {
                    PlanUsageCard(membership: membership.membership)
                        #if os(macOS)
                        // The inset list has no grouped background on the Mac, so draw the card here.
                        .padding(DS.Spacing.l)
                        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(.quaternary)
                        }
                        .frame(maxWidth: 560, alignment: .leading)
                        #endif
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .listRowSeparator(.hidden)
                #endif
            }

            Section {
                projectRows
            } header: {
                if !store.projects.isEmpty {
                    Text("\(store.projects.count) projects")
                }
            }
        }
        .platformGroupedListStyle()
        .navigationTitle("Projects")
        .navigationDestination(for: Project.self) { project in
            ProjectDetailView(project: project)
        }
        .searchable(text: $query, prompt: Text("Search projects"))
        .refreshable { await reload() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: startNewProject) {
                    Label("New Project", systemImage: "plus")
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            #if os(macOS)
            ToolbarItem {
                Button {
                    Task { await reload() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
            }
            #endif
        }
        .task { await store.load() }
        .sheet(isPresented: $showNewProject) {
            NewProjectView()
        }
        .confirmationDialog(
            Text("Delete “\(pendingDelete?.name ?? "")”?"),
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { project in
            Button("Delete Project", role: .destructive) { delete(project) }
            Button("Cancel", role: .cancel) {}
        } message: { project in
            ProjectDeleteMessage(project: project)
        }
        .planLimitAlert(isPresented: $showLimitAlert, error: .projectLimitReached(message: ""))
        .errorAlert("Something Went Wrong", message: $errorMessage)
    }

    @ViewBuilder
    private var projectRows: some View {
        switch store.state {
        case .idle, .loading:
            ForEach(ProjectsView.placeholders) { project in
                ProjectRow(project: project)
            }
            .redacted(reason: .placeholder)
            .accessibilityHidden(true)
        case .failed(let error):
            ErrorStateView(error: error) { Task { await store.load(force: true) } }
                .listRowBackground(Color.clear)
        case .loaded(let all):
            let visible = store.filtered(by: query)
            if all.isEmpty {
                ContentUnavailableView {
                    Label("No Projects Yet", systemImage: "square.stack.3d.up")
                } description: {
                    Text("Describe what you want to build and D1V sets up the code, database and hosting.")
                } actions: {
                    Button("New Project", action: startNewProject)
                        .buttonStyle(.borderedProminent)
                }
                .listRowBackground(Color.clear)
            } else if visible.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(visible) { project in
                    NavigationLink(value: project) {
                        ProjectRow(project: project)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDelete = project
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            pendingDelete = project
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private func reload() async {
        async let projects: Void = store.load(force: true)
        async let plan: Void = membership.refresh()
        _ = await (projects, plan)
    }

    private func startNewProject() {
        if membership.canCreateProject {
            showNewProject = true
        } else {
            showLimitAlert = true
        }
    }

    private func delete(_ project: Project) {
        Task {
            do {
                try await store.delete(project)
                environment.projectDeleted(project)
                await membership.refresh()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }

    private static let placeholders: [Project] = (1...5).map {
        Project(id: "placeholder-\($0)", name: "Project name", summary: "A short description of what this project does.", updatedAt: "2026-01-01T00:00:00Z", emoji: "📦")
    }
}

#if DEBUG
#Preview {
    NavigationStack { ProjectsView() }
        .appEnvironment(.demo())
}
#endif
