#if os(macOS)
import AppKit
import SwiftUI

/// The `/` and `@` menu above the composer. One view; rows are diffed by id, so file results
/// replace the rows in place.
struct ComposerMenuView: View {
    let menu: ComposerMenu
    let onSelect: (Int) -> Void
    let onAccept: (ComposerMenuItem) -> Void
    /// Taller lists scroll.
    var maxHeight: CGFloat = 300

    private let rowHeight: CGFloat = 30
    @State private var contentHeight: CGFloat = 0
    @State private var hoverGate = ComposerHoverGate()
    @State private var rowFrames: [String: CGRect] = [:]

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
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(menu.items.enumerated()), id: \.element.id) { index, item in
                        // A list whose only section repeats the menu title needs no second heading.
                        if item.section != menu.title, index == 0 || menu.items[index - 1].section != item.section {
                            sectionHeader(item.section, first: index == 0)
                        }
                        row(item, index: index)
                            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(Self.contentSpace)) }) {
                                rowFrames[item.id] = $0
                            }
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
                .coordinateSpace(.named(Self.contentSpace))
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { contentHeight = $0 }
                .background(ComposerMenuScrollTarget(target: selectionRect, contentHeight: contentHeight))
            }
            // A definite height: the rows' own, up to `maxHeight`, then it scrolls.
            .frame(height: min(max(contentHeight, rowHeight), maxHeight))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WorkbenchTheme.divider))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Suggestions"))
    }

    private static let contentSpace = "composerMenuContent"

    /// Where the highlighted row is, in the content's top-down coordinates. The first row also
    /// shows the heading above it, and the last the padding below it.
    private var selectionRect: CGRect? {
        guard menu.items.indices.contains(menu.selection) else { return nil }
        let index = menu.selection
        if index == 0 { return CGRect(x: 0, y: 0, width: 1, height: rowHeight) }
        guard let frame = rowFrames[menu.items[index].id] else { return nil }
        return index == menu.items.count - 1 ? frame.insetBy(dx: 0, dy: -4) : frame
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
        // The highlighted row is filled with the accent colour (the colour of an accepted
        // command's token in the field), its text white.
        let primary: Color = selected ? .white : (item.isEnabled ? WorkbenchTheme.text : WorkbenchTheme.tertiaryText)
        let secondary: Color = selected ? .white.opacity(0.8) : WorkbenchTheme.secondaryText
        let tertiary: Color = selected ? .white.opacity(0.7) : WorkbenchTheme.tertiaryText
        return HStack(spacing: 8) {
            Image(systemName: item.systemImage)
                .font(.system(size: 12))
                .foregroundStyle(selected ? .white : WorkbenchTheme.secondaryText)
                .frame(width: 18)
            Text(verbatim: item.title)
                .font(WorkbenchTheme.Fonts.rowTitle)
                .foregroundStyle(primary)
                .lineLimit(1)
                .layoutPriority(1)
            if item.isFree {
                Text("Free")
                    .font(WorkbenchTheme.Fonts.rowTitle)
                    .foregroundStyle(selected ? .white.opacity(0.85) : WorkbenchTheme.accent)
                    .lineLimit(1)
                    .fixedSize()
            }
            if let hint = item.hint {
                Text(verbatim: hint)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(tertiary)
                    .lineLimit(1)
            }
            if let detail = item.detail {
                Text(verbatim: detail)
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if item.isCurrent {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(selected ? .white : WorkbenchTheme.accent)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: rowHeight)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? WorkbenchTheme.accent : .clear)
            .padding(.horizontal, 4))
        .contentShape(Rectangle())
        // Only a pointer that moves takes the highlight: rows that appear or move under a resting
        // pointer (the list narrowing as the user types) keep the keyboard's best match.
        .onContinuousHover(coordinateSpace: .global) { phase in
            guard case .active(let location) = phase, hoverGate.pointerMoved(to: location), !selected else { return }
            onSelect(index)
        }
        .onTapGesture { onAccept(item) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [item.title, item.isFree ? String(localized: "Free") : nil, item.hint, item.detail].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onAccept(item) }
    }
}

/// The pending attachments above the text, as cards: an image fills its card, a long paste
/// shows its first lines (and can be edited), any other file its icon, name and size.
struct ComposerAttachmentStrip: View {
    let attachments: [ComposerAttachment]
    let onRemove: (UUID) -> Void
    /// Saves an edited pasted text.
    var onEdit: ((UUID, String) -> Void)?

    @State private var editing: ComposerAttachment?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(attachments) { attachment in
                    ComposerAttachmentCard(attachment: attachment, onRemove: { onRemove(attachment.id) },
                                           onEdit: onEdit == nil || attachment.pastedText == nil ? nil : { editing = attachment }) {
                        let ready = attachments.filter(\.isReady)
                        let selected = ready.firstIndex { $0.id == attachment.id } ?? 0
                        ComposerQuickLook.shared.toggle(ready.map(\.url), selecting: selected)
                    }
                }
            }
            .padding(.top, 1)
            .padding(.bottom, 2)
            .padding(.trailing, 1)
        }
        .sheet(item: $editing) { attachment in
            ComposerPastedTextEditor(text: attachment.pastedText ?? "") { onEdit?(attachment.id, $0) }
        }
    }
}

/// One attachment's card. Hover (or keyboard focus) shows its remove button; a click or Space
/// opens Quick Look; Delete removes it.
struct ComposerAttachmentCard: View {
    let attachment: ComposerAttachment
    let onRemove: () -> Void
    var onEdit: (() -> Void)?
    let onOpen: () -> Void
    @State private var hovering = false
    @FocusState private var focused: Bool

    static let side: CGFloat = 120
    /// How far the remove button sticks out of the card's top-right corner.
    static let overhang: CGFloat = 7
    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                // A button, not a tap gesture: it takes the first click in an inactive window and
                // VoiceOver's press, like any other control.
                Button(action: onOpen) {
                    card
                        .contentShape(Self.shape)
                }
                .buttonStyle(.plain)
                if let onEdit {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(WorkbenchTheme.text)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(.thickMaterial))
                        .overlay(Circle().strokeBorder(WorkbenchTheme.divider))
                }
                .buttonStyle(.plain)
                .padding(6)
                .frame(width: Self.side, height: Self.side, alignment: .bottomTrailing)
                .help(Text("Edit Pasted Text"))
                .accessibilityLabel(Text("Edit Pasted Text"))
                }
            }
            // The remove button overlaps the card's corner; the room it sticks out into is part
            // of this view, so all of the button takes clicks.
            .padding(.top, Self.overhang)
            .padding(.trailing, Self.overhang)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(WorkbenchTheme.text)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(.thickMaterial))
                    .overlay(Circle().strokeBorder(WorkbenchTheme.divider))
                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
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
        .overlay(alignment: .bottomLeading) {
            Self.shape.strokeBorder(focused ? WorkbenchTheme.accent : .clear, lineWidth: 2)
                .frame(width: Self.side, height: Self.side)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: attachment.name))
        .accessibilityHint(Text("Press Space to preview"))
        .accessibilityAction(named: Text("Remove"), onRemove)
    }

    private var card: some View {
        content
            .frame(width: Self.side, height: Self.side)
            .background(Self.shape.fill(WorkbenchTheme.fill))
            .clipShape(Self.shape)
            .overlay(Self.shape.strokeBorder(WorkbenchTheme.divider))
            .help(Text(verbatim: attachment.pastedText == nil ? attachment.url.path : attachment.name))
    }

    @ViewBuilder
    private var content: some View {
        if let text = attachment.pastedText {
            pastedText(text)
        } else if attachment.kind == .image {
            ZStack {
                if attachment.isReady {
                    ComposerThumbnailView(url: attachment.url, size: Int(Self.side))
                } else if case .failed = attachment.state {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(WorkbenchTheme.Status.failure)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        } else {
            file
        }
    }

    private func pastedText(_ text: String) -> some View {
        ZStack(alignment: .bottomLeading) {
            // The first lines, each cut at the card's edge rather than wrapped.
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).prefix(8).enumerated()), id: \.offset) { _, line in
                    Text(verbatim: String(line.prefix(80)))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
                .font(.system(size: 9))
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .padding(9)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // The lines fade out towards the label.
                .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
            Text("PASTED")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(WorkbenchTheme.surface))
                .overlay(Capsule().strokeBorder(WorkbenchTheme.divider))
                .padding(8)
        }
    }

    private var file: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: attachment.url.path))
                .resizable()
                .frame(width: 34, height: 34)
            Spacer(minLength: 0)
            Text(verbatim: attachment.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WorkbenchTheme.text)
                .lineLimit(2)
                .truncationMode(.middle)
            if case .failed(let message) = attachment.state {
                Text(verbatim: message).font(.system(size: 10)).foregroundStyle(WorkbenchTheme.Status.failure).lineLimit(2)
            } else if attachment.state == .preparing {
                Text("Preparing…").font(.system(size: 10)).foregroundStyle(WorkbenchTheme.tertiaryText)
            } else {
                Text(verbatim: subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
                    .lineLimit(1)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// "CSV · 12 KB".
    private var subtitle: String {
        let type = attachment.kind == .pdf ? "PDF" : attachment.url.pathExtension.uppercased()
        let parts = [type.isEmpty ? nil : type, attachment.bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }]
        let joined = parts.compactMap { $0 }.joined(separator: " · ")
        return joined.isEmpty ? String(localized: "File") : joined
    }
}

/// Edits a long paste's text before it is sent.
struct ComposerPastedTextEditor: View {
    @State var text: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    init(text: String, onSave: @escaping (String) -> Void) {
        _text = State(initialValue: text)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pasted Text")
                .font(.headline)
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WorkbenchTheme.fill))
                .accessibilityLabel(Text("Pasted Text"))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(text)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 560, height: 420)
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
/// Scrolls the AppKit scroll view the menu's rows are in so the highlighted row is in view.
/// (`ScrollViewReader.scrollTo` measured from the wrong origin in a menu that hangs above its
/// layout frame, and left the first or the last rows out of view.)
private struct ComposerMenuScrollTarget: NSViewRepresentable {
    /// The row to show, in the content's top-down coordinates.
    let target: CGRect?
    /// Passed so a change in the content's height scrolls again.
    let contentHeight: CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard let target else { return }
        // Once this update is laid out, so the scroll view has its new size.
        DispatchQueue.main.async { [weak view] in
            guard let scrollView = view?.enclosingScrollView else { return }
            Self.reveal(target, in: scrollView)
        }
    }

    @MainActor
    static func reveal(_ rect: CGRect, in scrollView: NSScrollView) {
        guard let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let visible = clip.bounds.height
        let height = document.bounds.height
        guard visible > 0, height > visible else { return }
        // The top of the visible part, measured from the content's top.
        var top = document.isFlipped ? clip.bounds.minY : height - clip.bounds.maxY
        if rect.minY < top {
            top = rect.minY
        } else if rect.maxY > top + visible {
            top = rect.maxY - visible
        } else {
            return
        }
        top = min(max(top, 0), height - visible)
        let y = document.isFlipped ? top : height - visible - top
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }
}
/// Tells a pointer that moved from one that rests while the rows under it change: the first
/// position seen only sets the reference, and a position equal to the last one is no move.
struct ComposerHoverGate: Equatable {
    private var last: CGPoint?

    /// True when `location` (window coordinates) differs from the last one seen.
    mutating func pointerMoved(to location: CGPoint) -> Bool {
        defer { last = location }
        guard let last else { return false }
        return last != location
    }
}
#endif
