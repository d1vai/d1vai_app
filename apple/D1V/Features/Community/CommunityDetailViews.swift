import SwiftUI

/// A shared project: cover, description, author, like, share and the live app.
struct PostDetailView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AuthStore.self) private var auth
    let post: CommunityPost

    @State private var detail: CommunityPost?
    @State private var errorMessage: String?

    private var store: CommunityStore { environment.communityStore }

    /// List data (fresh like state) merged with the detail response (full content).
    private var current: CommunityPost {
        var merged = store.current(post)
        if let detail {
            if merged.content.isEmpty { merged.content = detail.content }
            if merged.embedURL == nil { merged.embedURL = detail.embedURL }
            if merged.tags.isEmpty { merged.tags = detail.tags }
            if store.posts.value?.contains(where: { $0.id == post.id }) != true {
                merged.likeCount = detail.likeCount
                merged.isLiked = detail.isLiked
            }
        }
        return merged
    }

    var body: some View {
        let post = current
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.l) {
                CoverImage(url: post.cover, seed: post.slug)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))

                VStack(alignment: .leading, spacing: DS.Spacing.s) {
                    Text(verbatim: post.title)
                        .font(.title.weight(.bold))
                    authorRow(post)
                }

                HStack(spacing: DS.Spacing.m) {
                    Button {
                        like(post)
                    } label: {
                        LikeLabel(count: post.likeCount, isLiked: post.isLiked)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint(Text(post.isLiked ? "Removes your like" : "Likes this post"))
                    if let live = post.liveURL {
                        Link(destination: live) {
                            Label("Open Live App", systemImage: "safari")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer(minLength: 0)
                }

                if !post.tags.isEmpty {
                    TagList(tags: post.tags)
                }

                if !post.summary.isEmpty {
                    Text(verbatim: post.summary)
                        .font(.body)
                        .textSelection(.enabled)
                }
                if !post.content.isEmpty, post.content != post.summary {
                    Divider()
                    Text(PostDetailView.markdown(post.content))
                        .textSelection(.enabled)
                }

                if let live = post.liveURL {
                    VStack(alignment: .leading, spacing: DS.Spacing.s) {
                        Text("Live Preview").font(.headline)
                        NavigationLink {
                            WebPreviewPane(content: previewContent(for: live))
                                .navigationTitle(Text(verbatim: post.title))
                                .inlineNavigationTitle()
                                .toolbar {
                                    ToolbarItem(placement: .primaryAction) {
                                        Link(destination: live) { Label("Open in Browser", systemImage: "safari") }
                                    }
                                }
                        } label: {
                            Label {
                                Text(verbatim: live.host ?? live.absoluteString).lineLimit(1)
                            } icon: {
                                Image(systemName: "macwindow")
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(DS.Spacing.l)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(Text(verbatim: post.title))
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: post.shareURL, subject: Text(verbatim: post.title), message: Text(verbatim: post.summary))
            }
        }
        .task {
            guard detail == nil else { return }
            detail = try? await environment.community.post(slug: post.slug)
        }
        .errorAlert("Something Went Wrong", message: $errorMessage)
    }

    private func authorRow(_ post: CommunityPost) -> some View {
        HStack(spacing: DS.Spacing.s) {
            if let author = post.author, let slug = author.slug, !slug.isEmpty {
                NavigationLink(value: PublicUserRoute(slug: slug)) {
                    HStack(spacing: DS.Spacing.s) {
                        AvatarView(url: CommunityLinks.url(author.picture), name: author.displayName, size: 28)
                        Text(verbatim: author.displayName).font(.subheadline.weight(.medium))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Opens the author's profile"))
            }
            if let date = post.publishedDate {
                Text(verbatim: "·").foregroundStyle(.secondary)
                Text(date, format: .dateTime.year().month().day())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func previewContent(for url: URL) -> WebPreviewContent {
        #if DEBUG
        if environment.isDemo { return .html(DemoPreviewHTML.page(title: current.title, subtitle: current.summary)) }
        #endif
        return .url(url)
    }

    private func like(_ post: CommunityPost) {
        Task {
            do {
                try await store.toggleLike(post)
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }

    static func markdown(_ text: String) -> AttributedString {
        let text = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let trimmed = line.drop { $0 == " " }
            return trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") ? "•\u{00A0}" + trimmed.dropFirst(2) : String(line)
        }.joined(separator: "\n")
        return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

/// A component with its interactive preview.
struct ComponentDetailView: View {
    @Environment(AppEnvironment.self) private var environment
    let component: CommunityComponent
    @State private var errorMessage: String?

    private var store: CommunityStore { environment.communityStore }

    var body: some View {
        let component = store.current(component)
        WebPreviewPane(content: previewContent)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: DS.Spacing.s) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: component.title).font(.headline)
                        if !component.category.isEmpty {
                            StatusPill(verbatim: component.category.replacingOccurrences(of: "-", with: " ").capitalized)
                        }
                        Spacer(minLength: DS.Spacing.s)
                        Button {
                            like(component)
                        } label: {
                            LikeLabel(count: component.likeCount, isLiked: component.isLiked)
                        }
                        .buttonStyle(.bordered)
                    }
                    Text(verbatim: component.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !component.dependencies.isEmpty {
                        Label {
                            Text(verbatim: component.dependencies.joined(separator: ", ")).font(.caption.monospaced())
                        } icon: {
                            Image(systemName: "shippingbox")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Dependencies: \(component.dependencies.joined(separator: ", "))"))
                    }
                }
                .padding(DS.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
            }
            .navigationTitle(Text(verbatim: component.title))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    ShareLink(item: component.previewURL)
                    Link(destination: component.previewURL) {
                        Label("Open in Browser", systemImage: "safari")
                    }
                }
            }
            .errorAlert("Something Went Wrong", message: $errorMessage)
    }

    private var previewContent: WebPreviewContent {
        #if DEBUG
        if environment.isDemo { return .html(DemoPreviewHTML.page(title: component.title, subtitle: component.summary)) }
        #endif
        return .url(component.previewURL)
    }

    private func like(_ component: CommunityComponent) {
        Task {
            do {
                try await store.toggleLike(component)
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}

/// A skill: what it does, who published it, what it may run, and its source.
struct SkillDetailView: View {
    let skill: CommunitySkill

    var body: some View {
        Form {
            Section {
                HStack(spacing: DS.Spacing.m) {
                    EmojiAvatar(emoji: nil, fallbackSystemImage: "wand.and.stars", size: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: skill.name).font(.title3.weight(.semibold))
                        if let publisher = skill.publisher, !publisher.displayName.isEmpty {
                            Text("By \(publisher.displayName)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Text(verbatim: skill.summary)
                    .textSelection(.enabled)
            }

            Section("Details") {
                if !skill.category.isEmpty {
                    LabeledContent("Category") { Text(verbatim: skill.category.capitalized) }
                }
                if let version = skill.version, !version.isEmpty {
                    LabeledContent("Version") { Text(verbatim: version).font(.body.monospaced()) }
                }
                if !(skill.riskLevel ?? "").isEmpty {
                    LabeledContent("Security Review") { SkillRisk(level: skill.riskLevel).pill }
                }
            }

            if !skill.sourceTags.isEmpty {
                Section("Tags") {
                    TagList(tags: skill.sourceTags)
                }
            }

            Section {
                if let url = skill.sourceURL {
                    Link(destination: url) {
                        Label("View Source on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }
                Button {
                    PlatformPasteboard.copy(skill.slug)
                } label: {
                    Label("Copy Skill ID", systemImage: "doc.on.doc")
                }
            } footer: {
                Text("To use a skill, ask the D1V agent in a project chat to install it by name.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Text(verbatim: skill.name))
        .inlineNavigationTitle()
        .toolbar {
            if let url = skill.sourceURL {
                ToolbarItem(placement: .primaryAction) { ShareLink(item: url) }
            }
        }
    }
}

#if DEBUG
/// A self-contained page shown in web previews while in demo mode.
enum DemoPreviewHTML {
    static func page(title: String, subtitle: String) -> String {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        }
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark">
        <style>
        body{margin:0;font:17px -apple-system,system-ui;display:flex;min-height:100vh;align-items:center;justify-content:center;
        background:radial-gradient(circle at 30% 20%,#7c5cff33,transparent 60%),radial-gradient(circle at 80% 80%,#00c2a833,transparent 55%);}
        main{max-width:560px;padding:32px;text-align:center}
        h1{font-size:40px;letter-spacing:-.02em;margin:12px 0}
        p{opacity:.7;line-height:1.5}
        .pill{display:inline-block;padding:6px 14px;border-radius:999px;border:1px solid #8884;font-size:13px}
        .row{display:flex;gap:12px;justify-content:center;margin-top:24px}
        .btn{padding:11px 20px;border-radius:12px;font-weight:600;border:1px solid #8885}
        .btn.primary{background:#6d4aff;color:#fff;border-color:transparent}
        </style></head><body><main>
        <span class="pill">Demo preview</span>
        <h1>\(escape(title))</h1><p>\(escape(subtitle))</p>
        <div class="row"><span class="btn primary">Get started</span><span class="btn">Learn more</span></div>
        </main></body></html>
        """
    }
}
#endif
