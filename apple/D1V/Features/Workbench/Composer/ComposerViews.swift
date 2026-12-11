#if os(macOS)
import AppKit
import SwiftUI

/// The `/` and `@` menu above the composer. One view; rows are diffed by id, so file results
/// replace the rows in place.
struct ComposerMenuView: View {
    let menu: ComposerMenu
    let onSelect: (Int) -> Void
    let onAccept: (ComposerMenuItem) -> Void

    private let rowHeight: CGFloat = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = menu.title {
                Text(verbatim: title)
                    .font(WorkbenchTheme.Fonts.sectionLabel)
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(menu.items.enumerated()), id: \.element.id) { index, item in
                            // A list whose only section repeats the menu title needs no second heading.
                            if item.section != menu.title, index == 0 || menu.items[index - 1].section != item.section {
                                sectionHeader(item.section, first: index == 0)
                            }
                            row(item, index: index)
                                .id(item.id)
                        }
                        if menu.isSearching {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("Searching files…")
                                    .font(WorkbenchTheme.Fonts.caption)
                                    .foregroundStyle(WorkbenchTheme.tertiaryText)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 300)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: menu.selection) { _, selection in
                    guard menu.items.indices.contains(selection) else { return }
                    proxy.scrollTo(menu.items[selection].id)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WorkbenchTheme.divider))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Suggestions"))
    }

    private func sectionHeader(_ title: String, first: Bool) -> some View {
        Text(verbatim: title)
            .font(WorkbenchTheme.Fonts.sectionLabel)
            .foregroundStyle(WorkbenchTheme.tertiaryText)
            .padding(.horizontal, 10)
            .padding(.top, first ? 2 : 8)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ item: ComposerMenuItem, index: Int) -> some View {
        let selected = index == menu.selection
        return HStack(spacing: 8) {
            Image(systemName: item.systemImage)
                .font(.system(size: 12))
                .foregroundStyle(selected ? WorkbenchTheme.text : WorkbenchTheme.secondaryText)
                .frame(width: 18)
            Text(verbatim: item.title)
                .font(WorkbenchTheme.Fonts.rowTitle)
                .foregroundStyle(item.isEnabled ? WorkbenchTheme.text : WorkbenchTheme.tertiaryText)
                .lineLimit(1)
                .layoutPriority(1)
            if let hint = item.hint {
                Text(verbatim: hint)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
                    .lineLimit(1)
            }
            if let detail = item.detail {
                Text(verbatim: detail)
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(WorkbenchTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if item.isCurrent {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkbenchTheme.accent)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: rowHeight)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? WorkbenchTheme.accent.opacity(0.16) : .clear)
            .padding(.horizontal, 4))
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering, !selected { onSelect(index) }
        }
        .onTapGesture { onAccept(item) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [item.title, item.hint, item.detail].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onAccept(item) }
    }
}

/// The pending attachments above the text: thumbnails for images, icon and name for files.
struct ComposerAttachmentStrip: View {
    let attachments: [ComposerAttachment]
    let onRemove: (UUID) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(attachments.enumerated()), id: \.element.id) { index, attachment in
                    ComposerAttachmentChip(attachment: attachment, onRemove: { onRemove(attachment.id) }) {
                        let ready = attachments.filter(\.isReady)
                        let selected = ready.firstIndex { $0.id == attachment.id } ?? 0
                        ComposerQuickLook.shared.toggle(ready.map(\.url), selecting: selected)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

private struct ComposerAttachmentChip: View {
    let attachment: ComposerAttachment
    let onRemove: () -> Void
    let onOpen: () -> Void
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            content
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.black.opacity(0.65))
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: -5)
            .opacity(hovering || focused ? 1 : 0)
            .help(Text("Remove"))
            .accessibilityLabel(Text("Remove \(attachment.name)"))
        }
        .onHover { hovering = $0 }
        .focusable()
        .focused($focused)
        .onKeyPress(.space) {
            onOpen()
            return .handled
        }
        .onKeyPress(.delete) {
            onRemove()
            return .handled
        }
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(focused ? WorkbenchTheme.accent : .clear, lineWidth: 2))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: attachment.name))
        .accessibilityHint(Text("Press Space to preview"))
        .accessibilityAction(named: Text("Remove"), onRemove)
    }

    @ViewBuilder
    private var content: some View {
        switch attachment.kind {
        case .image:
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WorkbenchTheme.fill)
                if attachment.isReady {
                    ComposerThumbnailView(url: attachment.url, size: 48)
                } else if case .failed = attachment.state {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(WorkbenchTheme.Status.failure)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .help(Text(verbatim: attachment.name))
        default:
            HStack(spacing: 6) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: attachment.url.path))
                    .resizable()
                    .frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: attachment.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(WorkbenchTheme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if case .failed(let message) = attachment.state {
                        Text(verbatim: message).font(.system(size: 10)).foregroundStyle(WorkbenchTheme.Status.failure).lineLimit(1)
                    } else if attachment.state == .preparing {
                        Text("Preparing…").font(.system(size: 10)).foregroundStyle(WorkbenchTheme.tertiaryText)
                    } else {
                        Text(verbatim: attachment.kind == .pdf ? "PDF" : (attachment.url.pathExtension.uppercased().isEmpty ? String(localized: "File") : attachment.url.pathExtension.uppercased()))
                            .font(.system(size: 10))
                            .foregroundStyle(WorkbenchTheme.tertiaryText)
                    }
                }
                .frame(maxWidth: 160, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WorkbenchTheme.fill))
            .help(Text(verbatim: attachment.url.path))
        }
    }
}

/// An image file's thumbnail, made off the main thread and cached.
struct ComposerThumbnailView: View {
    let url: URL
    let size: Int
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image = image ?? ComposerThumbnails.shared.cached(url, size: size) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Color.clear
            }
        }
        .frame(width: CGFloat(size), height: CGFloat(size))
        .clipped()
        .task(id: url) {
            image = await ComposerThumbnails.shared.thumbnail(for: url, size: size)
        }
    }
}

/// The attachments and mentions of a sent message, in the transcript.
struct MessageExtrasView: View {
    let extras: LocalMessageExtras
    var alignment: HorizontalAlignment = .trailing

    var body: some View {
        let images = extras.attachments.filter { $0.kind == .image }
        let files = extras.attachments.filter { $0.kind != .image }
        VStack(alignment: alignment, spacing: 6) {
            if !images.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(images.enumerated()), id: \.offset) { index, attachment in
                        Button {
                            ComposerQuickLook.shared.preview(images.map { URL(fileURLWithPath: $0.path) }, selecting: index)
                        } label: {
                            ComposerThumbnailView(url: URL(fileURLWithPath: attachment.path), size: 72)
                                .background(WorkbenchTheme.fill)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(Text(verbatim: attachment.name))
                        .accessibilityLabel(Text("Image \(attachment.name)"))
                    }
                }
            }
            if !files.isEmpty || !extras.mentions.isEmpty {
                FlowChips(spacing: 6) {
                    ForEach(Array(files.enumerated()), id: \.offset) { _, attachment in
                        Button {
                            ComposerQuickLook.shared.preview([URL(fileURLWithPath: attachment.path)])
                        } label: {
                            chip(symbol: attachment.kind == .pdf ? "doc.richtext" : "doc", text: attachment.name)
                        }
                        .buttonStyle(.plain)
                        .help(Text(verbatim: attachment.path))
                        .accessibilityLabel(Text("Attachment \(attachment.name)"))
                    }
                    ForEach(Array(extras.mentions.enumerated()), id: \.offset) { _, mention in
                        chip(symbol: ComposerMentionAttachment.symbol(mention), text: "@" + ComposerMentionAttachment.defaultDisplay(mention))
                            // A file the daemon did not find is dimmed; the hover shows where it looked.
                            .opacity(Self.isMissing(mention) ? 0.5 : 1)
                            .help(Text(verbatim: Self.detail(mention)))
                            .accessibilityLabel(Text("Mentions \(mention.label)"))
                    }
                }
            }
        }
    }

    static func isMissing(_ mention: LocalMention) -> Bool {
        if case .file(_, _, let exists) = mention { return exists == false }
        return false
    }

    static func detail(_ mention: LocalMention) -> String {
        switch mention {
        case let .file(path, resolved, _): return resolved ?? path
        case let .session(sessionId, title, state):
            return [title ?? sessionId, state.map { LocalAgentStyle.title($0) }].compactMap { $0 }.joined(separator: " · ")
        case .unknown(let kind): return kind
        }
    }

    private func chip(symbol: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10))
            Text(verbatim: text).font(WorkbenchTheme.Fonts.chip).lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(WorkbenchTheme.accent)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(WorkbenchTheme.accent.opacity(0.12)))
        .frame(maxWidth: 220)
    }
}

/// Lays chips out in rows, wrapping to the width it is given.
struct FlowChips: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxX, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
#endif
