import SwiftUI

/// Community tab: showcase posts, components and skills. Hosted in a navigation stack.
struct CommunityView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AuthStore.self) private var auth
    @Environment(AppRouter.self) private var router

    @State private var section: CommunityStore.Section
    @State private var query = ""
    @State private var showPublish = false
    @State private var errorMessage: String?
    @State private var demoPath: AnyHashable?
    #if os(macOS)
    @State private var pickerFitsToolbar = true
    /// Detail-column width from which title, section picker, action and search field fit the toolbar.
    private static let toolbarPickerMinWidth: CGFloat = 800
    #endif

    init() {
        #if DEBUG
        switch DemoMode.route {
        case "community-components", "community-component": _section = State(initialValue: .components)
        case "community-skills", "community-skill": _section = State(initialValue: .skills)
        case "community-mine", "community-publish": _section = State(initialValue: .mine)
        default: _section = State(initialValue: .posts)
        }
        #else
        _section = State(initialValue: .posts)
        #endif
    }

    private var store: CommunityStore { environment.communityStore }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var columns: [GridItem] { CommunityLayout.columns(for: dynamicTypeSize) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.l) {
                #if os(iOS)
                sectionPicker
                #else
                if !pickerFitsToolbar {
                    sectionPicker
                        .frame(maxWidth: 420)
                        .frame(maxWidth: .infinity)
                }
                #endif
                content
            }
            .padding(.horizontal, DS.Spacing.l)
            .padding(.bottom, DS.Spacing.xl)
            #if os(macOS)
            .padding(.top, DS.Spacing.l)
            #endif
        }
        .background(Color.groupedBackground)
        #if os(macOS)
        .onGeometryChange(for: Bool.self) { $0.size.width >= CommunityView.toolbarPickerMinWidth } action: { pickerFitsToolbar = $0 }
        #endif
        .navigationTitle("Community")
        .searchable(text: $query, prompt: searchPrompt)
        .toolbar { toolbar }
        .refreshable { await store.load(section, query: query, force: true) }
        .task(id: TaskKey(section: section, query: query, category: store.category)) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            await store.load(section, query: query)
        }
        .onChange(of: router.refreshToken) { _, _ in
            Task { await store.load(section, query: query, force: true) }
        }
        .navigationDestination(for: CommunityPost.self) { PostDetailView(post: $0) }
        .navigationDestination(for: CommunityComponent.self) { ComponentDetailView(component: $0) }
        .navigationDestination(for: CommunitySkill.self) { SkillDetailView(skill: $0) }
        .navigationDestination(for: PublicUserRoute.self) { PublicUserView(slug: $0.slug) }
        .navigationDestination(item: $demoPath) { value in
            if let post = value.base as? CommunityPost {
                PostDetailView(post: post)
            } else if let component = value.base as? CommunityComponent {
                ComponentDetailView(component: component)
            } else if let skill = value.base as? CommunitySkill {
                SkillDetailView(skill: skill)
            } else if let user = value.base as? PublicUserRoute {
                PublicUserView(slug: user.slug)
            }
        }
        .sheet(isPresented: $showPublish) {
            PublishPostSheet { Task { await store.load(.posts, query: "", force: true) } }
        }
        .errorAlert("Something Went Wrong", message: $errorMessage)
        #if DEBUG
        .task { openDemoRoute() }
        #endif
    }

    private struct TaskKey: Hashable {
        let section: CommunityStore.Section
        let query: String
        let category: String
    }

    private var searchPrompt: Text {
        switch section {
        case .posts, .mine: return Text("Search posts")
        case .components: return Text("Search components")
        case .skills: return Text("Search skills")
        }
    }

    private var sectionPicker: some View {
        Picker("Section", selection: $section) {
            Text("Posts").tag(CommunityStore.Section.posts)
            Text("Components").tag(CommunityStore.Section.components)
            Text("Skills").tag(CommunityStore.Section.skills)
            Text("My Posts").tag(CommunityStore.Section.mine)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        #if os(macOS)
        // In a narrow window the toolbar would push the picker into its overflow menu, hiding the
        // screen's main navigation. Below this width the picker moves into the content instead.
        if pickerFitsToolbar {
            ToolbarItem(placement: .principal) {
                sectionPicker.frame(minWidth: 320)
            }
        }
        #endif
        ToolbarItem(placement: .primaryAction) {
            switch section {
            case .posts:
                @Bindable var store = store
                Menu {
                    Picker("Sort", selection: $store.sort) {
                        Label("Newest", systemImage: "clock").tag(CommunityStore.PostSort.latest)
                        Label("Most Liked", systemImage: "heart").tag(CommunityStore.PostSort.mostLiked)
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
            case .components:
                @Bindable var store = store
                Menu {
                    Picker("Category", selection: $store.category) {
                        Text("All Categories").tag("")
                        ForEach(store.componentCategories, id: \.self) { category in
                            Text(verbatim: category.replacingOccurrences(of: "-", with: " ").capitalized).tag(category)
                        }
                    }
                } label: {
                    Label("Category", systemImage: store.category.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
            case .mine:
                Button {
                    showPublish = true
                } label: {
                    Label("Share a Project", systemImage: "square.and.arrow.up.on.square")
                }
            case .skills:
                EmptyView()
            }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch section {
        case .posts:
            postGrid(mineOnly: false)
        case .mine:
            postGrid(mineOnly: true)
        case .components:
            grid(store.components, placeholder: CommunityView.placeholderComponents, card: { ComponentCard(component: $0) }, empty: {
                ContentUnavailableView("No Components", systemImage: "square.on.square.dashed", description: Text("Reusable interface pieces shared by the community appear here."))
            }, menu: { component in
                Button {
                    like(component)
                } label: {
                    Label(component.isLiked ? "Unlike" : "Like", systemImage: component.isLiked ? "heart.slash" : "heart")
                }
                ShareLink(item: component.previewURL)
            })
        case .skills:
            grid(store.skills, placeholder: CommunityView.placeholderSkills, card: { SkillCard(skill: $0) }, empty: {
                ContentUnavailableView("No Skills", systemImage: "wand.and.stars", description: Text("Skills teach the D1V agent new tricks. Published skills appear here."))
            }, menu: { skill in
                if let url = skill.sourceURL {
                    Link(destination: url) { Label("View Source", systemImage: "chevron.left.forwardslash.chevron.right") }
                }
            })
        }
    }

    @ViewBuilder
    private func postGrid(mineOnly: Bool) -> some View {
        let state: LoadingState<[CommunityPost]> = {
            guard let all = store.posts.value else { return store.posts }
            let visible = mineOnly ? all.filter { $0.userId == auth.user?.id } : all.filter(\.isPublished)
            return .loaded(store.sortedPosts(visible))
        }()
        grid(state, placeholder: CommunityView.placeholderPosts, card: { PostCard(post: $0) }, empty: {
            if mineOnly {
                ContentUnavailableView {
                    Label("Nothing Shared Yet", systemImage: "square.and.arrow.up.on.square")
                } description: {
                    Text("Share one of your projects so others can try it and get inspired.")
                } actions: {
                    Button("Share a Project") { showPublish = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ContentUnavailableView("No Posts Yet", systemImage: "person.2", description: Text("Projects shared by the community appear here."))
            }
        }, menu: { post in
            Button {
                like(post)
            } label: {
                Label(post.isLiked ? "Unlike" : "Like", systemImage: post.isLiked ? "heart.slash" : "heart")
            }
            ShareLink(item: post.shareURL)
            if let live = post.liveURL {
                Link(destination: live) { Label("Open Live App", systemImage: "safari") }
            }
            if post.userId == auth.user?.id {
                Divider()
                Button {
                    setPublished(post, !post.isPublished)
                } label: {
                    Label(post.isPublished ? "Unpublish" : "Publish", systemImage: post.isPublished ? "eye.slash" : "eye")
                }
            }
        })
    }

    /// One adaptive grid for every section: skeleton, error, empty, no search results or cards.
    @ViewBuilder
    private func grid<Item: Identifiable & Hashable, Card: View, Empty: View, MenuItems: View>(
        _ state: LoadingState<[Item]>, placeholder: [Item], @ViewBuilder card: @escaping (Item) -> Card,
        @ViewBuilder empty: () -> Empty, @ViewBuilder menu: @escaping (Item) -> MenuItems
    ) -> some View {
        switch state {
        case .idle, .loading:
            LazyVGrid(columns: columns, spacing: DS.Spacing.l) {
                ForEach(placeholder) { card($0) }
            }
            .redacted(reason: .placeholder)
            .accessibilityHidden(true)
        case .failed(let error):
            ErrorStateView(error: error) { Task { await store.load(section, query: query, force: true) } }
                .frame(maxWidth: .infinity, minHeight: 320)
        case .loaded(let items):
            if items.isEmpty {
                Group {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        empty()
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 320)
            } else {
                LazyVGrid(columns: columns, spacing: DS.Spacing.l) {
                    ForEach(items) { item in
                        NavigationLink(value: item) { card(item) }
                            .buttonStyle(.plain)
                            .contextMenu { menu(item) }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func like(_ post: CommunityPost) {
        Task {
            do { try await store.toggleLike(post) } catch { report(error) }
        }
    }

    private func like(_ component: CommunityComponent) {
        Task {
            do { try await store.toggleLike(component) } catch { report(error) }
        }
    }

    private func setPublished(_ post: CommunityPost, _ published: Bool) {
        Task {
            do { try await store.setPublished(post, published) } catch { report(error) }
        }
    }

    private func report(_ error: Error) {
        let apiError = error.asAPIError
        if !apiError.isCancelled { errorMessage = apiError.userMessage }
    }

    private static let placeholderPosts = (1...6).map {
        CommunityPost(id: -$0, slug: "placeholder-\($0)", title: "Project title", summary: "A short description of what this project does for its users.", author: .init(slug: "author"))
    }
    private static let placeholderComponents = (1...6).map {
        CommunityComponent(id: "placeholder-\($0)", slug: "placeholder-\($0)", title: "Component", summary: "A short description of this component and what it is for.", category: "category")
    }
    private static let placeholderSkills = (1...6).map {
        CommunitySkill(id: -$0, slug: "placeholder-\($0)", name: "Skill name", summary: "A short description of what this skill teaches the agent to do well.", category: "category", publisher: .init(name: "Publisher"))
    }

    #if DEBUG
    private static var didOpenDemoRoute = false

    private func openDemoRoute() {
        guard !CommunityView.didOpenDemoRoute, let route = DemoMode.route, route.hasPrefix("community-") else { return }
        CommunityView.didOpenDemoRoute = true
        switch route {
        case "community-post": demoPath = AnyHashable(DemoCommunityFixtures.posts[0])
        case "community-component": demoPath = AnyHashable(DemoCommunityFixtures.components[0])
        case "community-skill": demoPath = AnyHashable(DemoCommunityFixtures.skills[0])
        case "community-user": demoPath = AnyHashable(PublicUserRoute(slug: "mika"))
        case "community-publish": showPublish = true
        default: break
        }
    }
    #endif
}

#if DEBUG
#Preview {
    NavigationStack { CommunityView() }
        .appEnvironment(.demo())
}
#endif
