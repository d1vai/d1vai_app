import SwiftUI

private struct ScrollMetrics: Equatable {
    var offset: CGFloat = 0
    var contentHeight: CGFloat = 0
}

private struct ScrollMetricsKey: PreferenceKey {
    static let defaultValue = ScrollMetrics()
    static func reduce(value: inout ScrollMetrics, nextValue: () -> ScrollMetrics) {
        value = nextValue()
    }
}

/// The message list. Follows the bottom while a reply streams in, unless the reader scrolled up;
/// then a "jump to latest" button appears instead of stealing the scroll position.
struct ChatTranscriptView: View {
    let store: ChatStore
    var openPreview: () -> Void

    /// True while the list should stick to the newest message.
    @State private var pinned = true
    @State private var lastMetrics = ScrollMetrics()
    @State private var selectableText: String?

    private static let bottomID = "chat-bottom"
    private static let space = "chat-scroll"

    var body: some View {
        let rows = ChatRow.rows(from: store.messages)
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if store.hasMoreHistory {
                            earlierButton(proxy: proxy, firstID: rows.first?.id)
                        }
                        ForEach(rows) { row in
                            ChatRowView(row: row, localImages: localImages(for: row), actions: actions)
                                .equatable()
                                .id(row.id)
                        }
                        if store.isRunning {
                            WorkingIndicator()
                                .transition(.opacity)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id(ChatTranscriptView.bottomID)
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, DS.Spacing.l)
                    .padding(.vertical, DS.Spacing.m)
                    .background {
                        GeometryReader { content in
                            Color.clear.preference(
                                key: ScrollMetricsKey.self,
                                value: ScrollMetrics(offset: content.frame(in: .named(ChatTranscriptView.space)).minY, contentHeight: content.size.height)
                            )
                        }
                    }
                }
                .coordinateSpace(name: ChatTranscriptView.space)
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .onPreferenceChange(ScrollMetricsKey.self) { metrics in
                    update(metrics, viewportHeight: viewport.size.height, proxy: proxy)
                }
                .onChange(of: store.revision) {
                    if pinned { scrollToBottom(proxy, animated: false) }
                }
                .onChange(of: viewport.size.height) {
                    // The keyboard or the composer changed the visible area.
                    if pinned { scrollToBottom(proxy, animated: false) }
                }
                .overlay(alignment: .bottom) {
                    if !pinned {
                        Button {
                            pinned = true
                            scrollToBottom(proxy, animated: true)
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.body.weight(.semibold))
                                .frame(width: 36, height: 36)
                                .background(.regularMaterial, in: Circle())
                                .overlay { Circle().strokeBorder(.quaternary) }
                                // 44pt touch target around the 36pt circle.
                                .padding(4)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, DS.Spacing.s)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                        .accessibilityLabel(Text("Jump to latest message"))
                    }
                }
                .animation(.snappy(duration: 0.2), value: pinned)
            }
        }
        .sheet(item: Binding(get: { selectableText.map(SelectableText.init) }, set: { selectableText = $0?.text })) { item in
            SelectTextSheet(text: item.text)
        }
    }

    private var actions: ChatRowActions {
        ChatRowActions(openPreview: openPreview, retry: { store.retry(messageID: $0) }, selectText: { selectableText = $0 })
    }

    private func localImages(for row: ChatRow) -> [Data] {
        if case .user(let message) = row { return store.localImages[message.id] ?? [] }
        return []
    }

    private func earlierButton(proxy: ScrollViewProxy, firstID: String?) -> some View {
        HStack {
            Spacer()
            if store.isLoadingMore {
                ProgressView().controlSize(.small)
            } else {
                Button("Load Earlier Messages") {
                    Task {
                        await store.loadMoreHistory()
                        // Keep the message that was on top in place.
                        if let firstID { proxy.scrollTo(firstID, anchor: .top) }
                    }
                }
                .buttonStyle(.borderless)
                .font(.footnote)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(ChatTranscriptView.bottomID, anchor: .bottom) }
        } else {
            proxy.scrollTo(ChatTranscriptView.bottomID, anchor: .bottom)
        }
    }

    /// Scrolling by hand moves the offset while the content height stays the same; new content
    /// changes the height. Only the former may unpin the list.
    private func update(_ metrics: ScrollMetrics, viewportHeight: CGFloat, proxy: ScrollViewProxy) {
        let previous = lastMetrics
        lastMetrics = metrics
        let distance = metrics.contentHeight + metrics.offset - viewportHeight
        if abs(metrics.contentHeight - previous.contentHeight) < 0.5 {
            let nowPinned = distance < 60
            if nowPinned != pinned { pinned = nowPinned }
        } else if pinned {
            scrollToBottom(proxy, animated: false)
        }
    }
}

private struct SelectableText: Identifiable {
    let text: String
    var id: String { text }
}

/// A sheet where any part of a message can be selected and copied.
private struct SelectTextSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                #if os(iOS)
                SelectableTextView(text: text)
                    .padding(.horizontal, DS.Spacing.m)
                #else
                ScrollView {
                    Text(verbatim: text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                #endif
            }
            .navigationTitle("Select Text")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Copy All") {
                        ChatPasteboard.copy(text)
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 360)
        #endif
    }
}

#if os(iOS)
/// `Text` only offers "copy everything" on iOS; a text view allows selecting a range.
private struct SelectableTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 12, left: 0, bottom: 12, right: 0)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }
}
#endif
