#if os(macOS)
import SwiftUI

/// What the agent is doing now, on one line: a live mark, "Thinking" or the running step, the
/// time, and the latest finished sentence of the thought.
///
/// A fast model starts and ends several thoughts and tools a second. The line is the same one
/// throughout and always as tall, so nothing under or above it moves, and its texts change at a
/// readable pace instead of with every delta.
struct LiveLine: View {
    let label: String
    /// "1 failed", after the label.
    var note: String?
    let since: LocalMillis?
    /// Nil when the line does not open.
    var expanded: Bool?
    /// Whose thought to tell of, while there is one.
    var thought: LocalTranscriptState?
    var thoughtKey: LocalLiveStream.Key?

    var body: some View {
        HStack(spacing: 6) {
            LiveActivityIndicator()
            PacedText(text: label)
                .foregroundStyle(WorkbenchTheme.secondaryText)
                .truncationMode(.middle)
                .layoutPriority(1)
            if let note {
                Text(verbatim: "(\(note))").foregroundStyle(WorkbenchTheme.secondaryText).fixedSize()
            }
            if let since { ElapsedLabel(since: since) }
            if let expanded { RowChevron(expanded: expanded) }
            if let thought { LiveThoughtHeadline(state: thought, key: thoughtKey) }
        }
        .lineLimit(1)
        .font(WorkbenchTheme.Fonts.step)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct RowChevron: View {
    let expanded: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(WorkbenchTheme.Fonts.chevron)
            .foregroundStyle(WorkbenchTheme.tertiaryText)
            .rotationEffect(.degrees(expanded ? 90 : 0))
    }
}

/// A line of text that stays long enough to be read: a newer one waits its turn, and those that
/// were replaced meanwhile are left out.
struct PacedText: View {
    let text: String
    var hold: TimeInterval = 0.6
    @State private var shown: String?
    @State private var shownAt = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(verbatim: shown ?? text)
            .contentTransition(.opacity)
            .task(id: text) {
                guard shown != text else { return }
                let wait = hold - Date().timeIntervalSince(shownAt)
                if shown != nil, wait > 0 {
                    do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                }
                withAnimation(shown == nil || reduceMotion ? nil : .easeInOut(duration: 0.18)) { shown = text }
                shownAt = Date()
            }
    }
}

/// The latest finished sentence of a streaming thought. It looks at the text a few times a second
/// rather than being drawn with each delta, and says nothing of a thought that ends at once.
private struct LiveThoughtHeadline: View {
    let state: LocalTranscriptState
    let key: LocalLiveStream.Key?
    @State private var headline = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(verbatim: headline)
            .foregroundStyle(WorkbenchTheme.tertiaryText)
            .truncationMode(.tail)
            .contentTransition(.opacity)
            .accessibilityHidden(true)
            .task {
                while true {
                    do { try await Task.sleep(for: .milliseconds(headline.isEmpty ? 800 : 1_600)) } catch { return }
                    guard let text = state.liveThought(key), let next = LiveReasoningPreview.headline(of: text), next != headline else { continue }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { headline = next }
                }
            }
    }
}

/// A thought as it streams when no step group shows it: the line, which opens to the text. When
/// the thought ends, a step group takes the same place, as tall.
struct LiveReasoningRow: View {
    let state: LocalTranscriptState?
    let key: LocalLiveStream.Key
    var since: LocalMillis?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.15)) { expanded.toggle() }
            } label: {
                LiveLine(label: String(localized: "Thinking"), since: since, expanded: expanded,
                         thought: expanded ? nil : state, thoughtKey: key)
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
            if expanded, let state { LiveThoughtText(state: state, key: key) }
        }
    }
}

/// The last lines of a streaming thought in a box that keeps its height.
struct LiveThoughtText: View {
    let state: LocalTranscriptState
    let key: LocalLiveStream.Key?
    @State private var tail = ""

    var body: some View {
        Text(verbatim: Array(repeating: " ", count: LiveReasoningPreview.lineCount).joined(separator: "\n"))
            .hidden()
            .frame(maxWidth: .infinity)
            .overlay {
                // From the top while it fits, then its end.
                GeometryReader { box in
                    Text(verbatim: tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: box.size.height, alignment: .topLeading)
                        .frame(height: box.size.height, alignment: .bottom)
                }
            }
            .clipped()
            .font(WorkbenchTheme.Fonts.caption)
            .foregroundStyle(WorkbenchTheme.secondaryText)
            .padding(.leading, 24)
            .task {
                while !Task.isCancelled {
                    if let text = state.liveThought(key) { tail = String(LiveReasoningPreview.tail(of: text)) }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
    }
}

/// The end of a streaming thought. Only the tail is read, however long the thought grows.
enum LiveReasoningPreview {
    /// Lines the opened box shows.
    static let lineCount = 5
    /// At most this many characters, enough to fill the box at the widest transcript.
    static let maxCharacters = 900
    /// At most this many newline-separated lines (each may wrap).
    static let maxLines = 6

    /// The last `maxLines` lines of `text`, at most `maxCharacters` long, without trailing
    /// blank lines. Walks back from the end only.
    static func tail(of text: some StringProtocol) -> Substring {
        var end = text.endIndex
        while end > text.startIndex, text[text.index(before: end)].isNewline { end = text.index(before: end) }
        let start = text.index(end, offsetBy: -maxCharacters, limitedBy: text.startIndex) ?? text.startIndex
        var cut = start
        var newlines = 0
        var index = end
        while index > start {
            let previous = text.index(before: index)
            if text[previous].isNewline {
                newlines += 1
                if newlines == maxLines { cut = index; break }
            }
            index = previous
        }
        return Substring(text[cut..<end])
    }

    /// The latest finished sentence or line, without Markdown marks; nil before there is one.
    static func headline(of text: String) -> String? {
        let characters = Array(text.suffix(maxCharacters))
        var sentences: [String] = []
        var current = ""
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if !character.isNewline { current.append(character) }
            // A full stop ends a sentence before a space only: "main.dart", "2.0.7".
            let ends = character.isNewline || "。！？".contains(character)
                || (".!?".contains(character) && next?.isWhitespace == true)
            guard ends else { continue }
            let sentence = current.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t#-*>"))
            // Not the "1." of a list.
            if sentence.count >= 6 { sentences.append(sentence) }
            current = ""
        }
        return sentences.last
    }
}
#endif
