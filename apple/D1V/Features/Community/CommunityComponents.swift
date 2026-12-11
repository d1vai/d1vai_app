import SwiftUI

enum CommunityLayout {
    /// Narrowest a card may get. Two columns fit next to the open sidebar on an 11-inch iPad in
    /// portrait (about 480 points of content); every iPhone in portrait still gets one column.
    static let cardMinWidth: CGFloat = 228

    /// Card grid columns. At accessibility text sizes a 228-point card breaks its pills and
    /// counts mid-word, so cards get wide enough to fall back to a single column on that iPad.
    static func columns(for size: DynamicTypeSize) -> [GridItem] {
        let minimum = size.isAccessibilitySize ? 340 : cardMinWidth
        return [GridItem(.adaptive(minimum: minimum, maximum: size.isAccessibilitySize ? 640 : 420), spacing: DS.Spacing.l, alignment: .top)]
    }
}

/// A remote cover image, or a tinted placeholder derived from the title while it loads or is missing.
struct CoverImage: View {
    let url: URL?
    let seed: String
    var systemImage = "sparkles.rectangle.stack"

    // The placeholder sets the size; the image is an overlay so its fill size (larger than the
    // frame whenever its aspect ratio differs) can't push the card wider than its grid column.
    var body: some View {
        placeholder
            .overlay {
                if let url {
                    AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        }
                    }
                }
            }
            .clipped()
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        let hue = Double(abs(seed.unicodeScalars.reduce(5381) { ($0 &* 33 &+ Int($1.value)) % 100_003 }) % 360) / 360
        return LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.85), Color(hue: (hue + 0.09).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.62)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.white.opacity(0.85))
            }
    }
}

/// Round avatar: the picture when there is one, otherwise the first letter of the name.
struct AvatarView: View {
    let url: URL?
    let name: String
    var size: CGFloat = 24

    var body: some View {
        ZStack {
            Circle().fill(Color.accentColor.opacity(0.18))
            Text(verbatim: String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    }
                }
                .clipShape(Circle())
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Heart with a count. Filled and tinted when liked.
struct LikeLabel: View {
    let count: Int
    let isLiked: Bool

    var body: some View {
        Label {
            Text(verbatim: count.formatted(.number.notation(.compactName)))
                .monospacedDigit()
        } icon: {
            Image(systemName: isLiked ? "heart.fill" : "heart")
                .foregroundStyle(isLiked ? Color.pink : Color.secondary)
        }
        .font(.subheadline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(count) likes"))
        .accessibilityAddTraits(isLiked ? .isSelected : [])
    }
}

/// Shared card chrome for the community grids, with a pointer highlight on iPad and Mac.
struct CommunityCard<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(hovering ? AnyShapeStyle(Color.accentColor.opacity(0.6)) : AnyShapeStyle(.quaternary))
            }
            .shadow(color: .black.opacity(hovering ? 0.12 : 0.04), radius: hovering ? 10 : 3, y: hovering ? 4 : 1)
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            #if os(iOS)
            .hoverEffect(.lift)
            #endif
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

struct PostCard: View {
    let post: CommunityPost

    var body: some View {
        CommunityCard {
            CoverImage(url: post.cover, seed: post.slug)
                .aspectRatio(16 / 9, contentMode: .fit)
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: post.title)
                        .font(.headline)
                        .lineLimit(1)
                    if !post.isPublished {
                        StatusPill("Draft", systemImage: "pencil", tone: .neutral)
                    }
                }
                Text(verbatim: post.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                HStack(spacing: 6) {
                    AvatarView(url: CommunityLinks.url(post.author?.picture), name: post.author?.displayName ?? "?", size: 22)
                    Text(verbatim: post.author?.displayName ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: DS.Spacing.s)
                    LikeLabel(count: post.likeCount, isLiked: post.isLiked)
                }
            }
            .padding(DS.Spacing.m)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ComponentCard: View {
    let component: CommunityComponent

    var body: some View {
        CommunityCard {
            CoverImage(url: component.previewImage, seed: component.slug, systemImage: "square.on.square.dashed")
                .aspectRatio(16 / 10, contentMode: .fit)
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                Text(verbatim: component.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(verbatim: component.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                HStack {
                    if !component.category.isEmpty {
                        StatusPill(verbatim: component.category.replacingOccurrences(of: "-", with: " ").capitalized)
                    }
                    Spacer(minLength: DS.Spacing.s)
                    LikeLabel(count: component.likeCount, isLiked: component.isLiked)
                }
            }
            .padding(DS.Spacing.m)
        }
        .accessibilityElement(children: .combine)
    }
}

struct SkillCard: View {
    let skill: CommunitySkill

    var body: some View {
        CommunityCard {
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                HStack(spacing: DS.Spacing.m) {
                    EmojiAvatar(emoji: nil, fallbackSystemImage: "wand.and.stars", size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: skill.name)
                            .font(.headline)
                            .lineLimit(1)
                        Text(verbatim: skill.publisher?.displayName ?? "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(verbatim: skill.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(3, reservesSpace: true)
                HStack(spacing: DS.Spacing.s) {
                    if !skill.category.isEmpty {
                        StatusPill(verbatim: skill.category.capitalized)
                    }
                    SkillRisk(level: skill.riskLevel).pill
                }
            }
            .padding(DS.Spacing.m)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What a skill is able to do once installed, as reported by the security scan.
struct SkillRisk {
    let level: String?

    @ViewBuilder
    var pill: some View {
        switch (level ?? "").lowercased() {
        case "": EmptyView()
        case "content_only", "safe": StatusPill("Instructions Only", systemImage: "checkmark.shield", tone: .success)
        case "scripts": StatusPill("Includes Scripts", systemImage: "exclamationmark.shield", tone: .warning)
        case "executes_code", "advanced": StatusPill("Runs Code", systemImage: "exclamationmark.shield", tone: .danger)
        default: StatusPill(verbatim: (level ?? "").replacingOccurrences(of: "_", with: " ").capitalized)
        }
    }
}

/// Wrapping row of small tags.
struct TagList: View {
    let tags: [String]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                    Text(verbatim: "#" + tag)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.quaternary.opacity(0.6), in: Capsule())
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
