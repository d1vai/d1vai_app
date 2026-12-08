import Foundation
import Observation

/// Community lists, shared by the grid and the detail screens so a like shows up everywhere.
@MainActor
@Observable
final class CommunityStore {
    enum Section: String, CaseIterable, Identifiable {
        case posts, components, skills, mine
        var id: String { rawValue }
    }

    enum PostSort: String, CaseIterable, Identifiable {
        case latest, mostLiked
        var id: String { rawValue }
    }

    private(set) var posts: LoadingState<[CommunityPost]> = .idle
    private(set) var components: LoadingState<[CommunityComponent]> = .idle
    private(set) var skills: LoadingState<[CommunitySkill]> = .idle
    var sort: PostSort = .latest
    /// Component category filter; empty means all.
    var category = ""

    @ObservationIgnored private let service: CommunityService
    @ObservationIgnored private var loadedQuery: [Section: String] = [:]

    init(api: APIClient) {
        service = CommunityService(api: api)
    }

    func reset() {
        posts = .idle
        components = .idle
        skills = .idle
        loadedQuery = [:]
    }

    /// Loads a section unless it already holds the result for this search.
    func load(_ section: Section, query: String, force: Bool = false) async {
        let key = section == .mine ? Section.posts : section
        let needle = section == .mine ? "" : query.trimmingCharacters(in: .whitespacesAndNewlines)
        let signature = key == .components ? needle + "\u{1}" + category : needle
        if !force, loadedQuery[key] == signature, hasValue(key) { return }
        do {
            switch key {
            case .posts, .mine:
                if posts.value == nil { posts = .loading }
                posts = .loaded(try await service.posts(limit: 60, query: needle))
            case .components:
                if components.value == nil { components = .loading }
                components = .loaded(try await service.components(query: needle, category: category))
            case .skills:
                if skills.value == nil { skills = .loading }
                skills = .loaded(try await service.skills(query: needle))
            }
            loadedQuery[key] = signature
        } catch {
            let apiError = error.asAPIError
            guard !apiError.isCancelled else { return }
            switch key {
            case .posts, .mine: if posts.value == nil { posts = .failed(apiError) }
            case .components: if components.value == nil { components = .failed(apiError) }
            case .skills: if skills.value == nil { skills = .failed(apiError) }
            }
        }
    }

    private func hasValue(_ section: Section) -> Bool {
        switch section {
        case .posts, .mine: return posts.value != nil
        case .components: return components.value != nil
        case .skills: return skills.value != nil
        }
    }

    func sortedPosts(_ list: [CommunityPost]) -> [CommunityPost] {
        switch sort {
        case .latest: return list.sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }
        case .mostLiked: return list.sorted { ($0.likeCount, $0.id) > ($1.likeCount, $1.id) }
        }
    }

    /// The freshest copy of a post (likes change it after the detail screen was pushed).
    func current(_ post: CommunityPost) -> CommunityPost {
        posts.value?.first { $0.id == post.id } ?? post
    }

    func current(_ component: CommunityComponent) -> CommunityComponent {
        components.value?.first { $0.id == component.id } ?? component
    }

    var componentCategories: [String] {
        Array(Set((components.value ?? []).map(\.category).filter { !$0.isEmpty })).sorted()
    }

    // MARK: - Likes (optimistic)

    func toggleLike(_ post: CommunityPost) async throws {
        let before = current(post)
        var after = before
        after.isLiked.toggle()
        after.likeCount = max(0, after.likeCount + (after.isLiked ? 1 : -1))
        replace(after)
        do {
            let state = try await service.toggleLike(postId: post.id)
            after.isLiked = state.isLiked
            if let count = state.likeCount { after.likeCount = count }
            replace(after)
        } catch {
            replace(before)
            throw error
        }
    }

    func toggleLike(_ component: CommunityComponent) async throws {
        let before = current(component)
        var after = before
        after.isLiked.toggle()
        after.likeCount = max(0, after.likeCount + (after.isLiked ? 1 : -1))
        replace(after)
        do {
            let state = try await service.toggleLike(componentId: component.id)
            after.isLiked = state.isLiked
            if let count = state.likeCount { after.likeCount = count }
            replace(after)
        } catch {
            replace(before)
            throw error
        }
    }

    func setPublished(_ post: CommunityPost, _ published: Bool) async throws {
        if published {
            try await service.publish(postId: post.id)
        } else {
            try await service.unpublish(postId: post.id)
        }
        var updated = current(post)
        updated.status = published ? "published" : "draft"
        replace(updated)
    }

    private func replace(_ post: CommunityPost) {
        guard var list = posts.value, let index = list.firstIndex(where: { $0.id == post.id }) else { return }
        list[index] = post
        posts = .loaded(list)
    }

    private func replace(_ component: CommunityComponent) {
        guard var list = components.value, let index = list.firstIndex(where: { $0.id == component.id }) else { return }
        list[index] = component
        components = .loaded(list)
    }
}

/// Navigation value for a public profile.
struct PublicUserRoute: Hashable {
    let slug: String
}
