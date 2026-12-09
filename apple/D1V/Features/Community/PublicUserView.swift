import SwiftUI

/// A community member's public profile: who they are, how active they are and what they shared.
struct PublicUserView: View {
    @Environment(AppEnvironment.self) private var environment
    let slug: String

    @State private var user: LoadingState<PublicUser> = .idle
    @State private var activity: PromptActivity?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var columns: [GridItem] { CommunityLayout.columns(for: dynamicTypeSize) }

    var body: some View {
        ScrollView {
            switch user {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity, minHeight: 320)
            case .failed(let error):
                ErrorStateView(error: error) { Task { await load(force: true) } }
                    .frame(maxWidth: .infinity, minHeight: 320)
            case .loaded(let user):
                VStack(alignment: .leading, spacing: DS.Spacing.xl) {
                    header(user)
                    if let activity {
                        VStack(alignment: .leading, spacing: DS.Spacing.m) {
                            Text("Activity").font(.headline)
                            Text("\(activity.total) prompts on \(activity.activeDays) active days in the last 6 months")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            ActivityHeatmap(activity: activity)
                        }
                        .padding(DS.Spacing.l)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                    }
                    let shared = (environment.communityStore.posts.value ?? []).filter { $0.author?.slug == user.slug && $0.isPublished }
                    if !shared.isEmpty {
                        VStack(alignment: .leading, spacing: DS.Spacing.m) {
                            Text("Shared Projects").font(.headline)
                            LazyVGrid(columns: columns, spacing: DS.Spacing.l) {
                                ForEach(shared) { post in
                                    NavigationLink(value: post) { PostCard(post: post) }
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: 900, alignment: .leading)
                .padding(DS.Spacing.l)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color.groupedBackground)
        .navigationTitle(Text(verbatim: "@" + slug))
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: CommunityLinks.user(slug: slug))
            }
        }
        .refreshableOnCommand { await load(force: true) }
        .task { await load(force: false) }
    }

    private func header(_ user: PublicUser) -> some View {
        HStack(spacing: DS.Spacing.l) {
            AvatarView(url: CommunityLinks.url(user.picture), name: user.slug, size: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "@" + user.slug)
                    .font(.title2.weight(.bold))
                if user.isCompany, !user.companyName.isEmpty {
                    Label {
                        Text(verbatim: user.companyName)
                    } icon: {
                        Image(systemName: "building.2")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                if let site = CommunityLinks.url(user.companyWebsite) {
                    Link(destination: site) {
                        Text(verbatim: site.host ?? site.absoluteString).font(.subheadline)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func load(force: Bool) async {
        if !force, user.value != nil { return }
        if user.value == nil { user = .loading }
        do {
            user = .loaded(try await environment.community.publicUser(slug: slug))
        } catch {
            let apiError = error.asAPIError
            if !apiError.isCancelled, user.value == nil { user = .failed(apiError) }
            return
        }
        activity = try? await environment.community.promptActivity(slug: slug)
        await environment.communityStore.load(.posts, query: "")
    }
}

/// GitHub-style grid of daily activity: one column per week, darker for busier days.
struct ActivityHeatmap: View {
    let activity: PromptActivity
    private let cell: CGFloat = 12
    private let gap: CGFloat = 3

    var body: some View {
        let weeks = ActivityHeatmap.weeks(from: activity.counts)
        let peak = max(1, activity.counts.map(\.count).max() ?? 1)
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: gap) {
                    ForEach(weeks.indices, id: \.self) { index in
                        VStack(spacing: gap) {
                            ForEach(0..<7, id: \.self) { day in
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(color(for: weeks[index][day], peak: peak))
                                    .frame(width: cell, height: cell)
                            }
                        }
                    }
                }
            }
            .defaultScrollAnchor(.trailing)
            HStack(spacing: 4) {
                Text("Less").font(.caption2).foregroundStyle(.secondary)
                ForEach([0.0, 0.25, 0.5, 0.75, 1.0], id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(level == 0 ? AnyShapeStyle(.quaternary) : AnyShapeStyle(Color.accentColor.opacity(0.25 + 0.75 * level)))
                        .frame(width: 10, height: 10)
                }
                Text("More").font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(activity.total) prompts on \(activity.activeDays) active days in the last 6 months"))
    }

    private func color(for count: Int?, peak: Int) -> AnyShapeStyle {
        guard let count else { return AnyShapeStyle(Color.clear) }
        guard count > 0 else { return AnyShapeStyle(.quaternary) }
        let level = (Double(count) / Double(peak)).squareRoot()
        return AnyShapeStyle(Color.accentColor.opacity(0.25 + 0.75 * level))
    }

    /// Creating a `DateFormatter` is expensive, and `weeks(from:)` runs on every `body` pass.
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// Splits days into Sunday-first weeks; `nil` pads the first and last week.
    static func weeks(from days: [PromptActivity.Day]) -> [[Int?]] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let formatter = ActivityHeatmap.dayFormatter

        var weeks: [[Int?]] = []
        var current = [Int?](repeating: nil, count: 7)
        var filled = false
        for day in days {
            guard let date = formatter.date(from: day.date) else { continue }
            let weekday = calendar.component(.weekday, from: date) - 1
            if weekday == 0, filled {
                weeks.append(current)
                current = [Int?](repeating: nil, count: 7)
            }
            current[weekday] = day.count
            filled = true
        }
        if filled { weeks.append(current) }
        return weeks
    }
}
