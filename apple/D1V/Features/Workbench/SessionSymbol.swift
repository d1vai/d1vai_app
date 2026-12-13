#if os(macOS)
import AppKit
import SwiftUI

/// A session's gitmoji drawn as a line symbol, so the sidebar reads like Finder's and sits
/// quietly in dark mode. The emoji stays the stored value (the daemon, Spotlight and the
/// pickers use it); only the drawing changes. An emoji without a symbol is drawn as it is.
enum SessionSymbol {
    /// gitmoji (gitmoji.dev and the daemon's list) → SF Symbol available on macOS 14.
    /// Keys carry no variation selector; `name(for:)` strips them before the lookup.
    static let table: [String: String] = [
        // The daemon's list (d1v-agent/src/title.rs), in its order.
        "✨": "sparkles",
        "🐛": "ladybug",
        "♻": "arrow.triangle.2.circlepath",
        "📝": "doc.text",
        "🎨": "paintpalette",
        "⚡": "bolt",
        "✅": "checkmark.circle",
        "🔧": "wrench.adjustable",
        "🚀": "paperplane",
        "🔒": "lock",
        "🔥": "flame",
        "🚑": "cross.case",
        "💄": "paintbrush",
        "🏗": "building.2",
        "📦": "shippingbox",
        "🔍": "magnifyingglass",
        "💬": "bubble.left",
        "🗃": "cylinder.split.1x2",
        "🌐": "globe",
        "🧪": "testtube.2",
        "🩹": "bandage",
        "👷": "gearshape.2",
        "📈": "chart.line.uptrend.xyaxis",
        "🧹": "bubbles.and.sparkles",
        "🔀": "arrow.triangle.merge",
        "🚚": "arrow.left.arrow.right",
        "💡": "lightbulb",
        "🧑‍💻": "laptopcomputer",
        "♿": "accessibility",
        "🤖": "cpu",
        // The rest of gitmoji.dev.
        "🎉": "party.popper",
        "🔐": "key",
        "🔖": "bookmark",
        "🚨": "exclamationmark.triangle",
        "🚧": "hammer",
        "💚": "checkmark.seal",
        "⬇": "arrow.down.circle",
        "⬆": "arrow.up.circle",
        "📌": "pin",
        "➕": "plus.circle",
        "➖": "minus.circle",
        "🔨": "hammer",
        "✏": "pencil",
        "💩": "hand.thumbsdown",
        "⏪": "arrow.uturn.backward",
        "👽": "antenna.radiowaves.left.and.right",
        "📄": "doc.plaintext",
        "💥": "burst",
        "🍱": "photo.on.rectangle",
        "🍻": "wineglass",
        "🔊": "speaker.wave.2",
        "🔇": "speaker.slash",
        "👥": "person.2",
        "🚸": "figure.walk",
        "📱": "iphone",
        "🤡": "theatermasks",
        "🥚": "gift",
        "🙈": "eye.slash",
        "📸": "camera",
        "⚗": "flask",
        "🏷": "tag",
        "🌱": "leaf",
        "🚩": "flag",
        "🥅": "exclamationmark.shield",
        "💫": "wand.and.stars",
        "🗑": "trash",
        "🛂": "person.badge.key",
        "🧐": "doc.text.magnifyingglass",
        "⚰": "archivebox",
        "👔": "briefcase",
        "🩺": "stethoscope",
        "🧱": "square.stack.3d.up",
        "💸": "dollarsign.circle",
        "🧵": "arrow.triangle.branch",
        "🦺": "checkmark.shield",
        "✈": "airplane",
        "🦖": "clock.arrow.circlepath",
        // Common ones people pick that gitmoji does not list.
        "🛒": "cart",
        "🔑": "key",
        "📊": "chart.bar",
        "📚": "books.vertical",
        "📅": "calendar",
        "🗂": "folder",
        "📁": "folder",
        "🧭": "safari",
        "🧠": "brain",
        "🎯": "target",
        "❓": "questionmark.circle",
        "⚠": "exclamationmark.triangle",
        "❌": "xmark.circle",
        "🔔": "bell",
        "📣": "megaphone",
        "✉": "envelope",
        "📧": "envelope",
        "🖼": "photo",
        "🎵": "music.note",
        "🎮": "gamecontroller",
        "🧩": "puzzlepiece",
        "🗺": "map",
        "⭐": "star",
        "❤": "heart",
        "🏠": "house",
        "⏱": "stopwatch",
        "🔗": "link",
        "📋": "list.clipboard",
        "📎": "paperclip",
        "🖥": "desktopcomputer",
        "💻": "laptopcomputer",
        "☁": "cloud",
        "🐳": "shippingbox",
        "🔄": "arrow.triangle.2.circlepath",
        "🔁": "repeat",
        "🧰": "wrench.and.screwdriver",
        "🛠": "wrench.and.screwdriver",
        "⚙": "gearshape",
    ]

    /// The symbol for `emoji`, ignoring variation selectors and surrounding whitespace.
    static func name(for emoji: String) -> String? {
        let key = String(emoji.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars
            .filter { $0 != "\u{FE0E}" && $0 != "\u{FE0F}" }
            .map(Character.init))
        return table[key]
    }

    /// The symbol to draw, when this Mac has it; nil draws the emoji instead.
    static func drawable(for emoji: String) -> String? {
        guard let name = name(for: emoji) else { return nil }
        return available(name) ? name : nil
    }

    private static var availability: [String: Bool] = [:]

    private static func available(_ name: String) -> Bool {
        if let known = availability[name] { return known }
        let found = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        availability[name] = found
        return found
    }
}

/// A session's icon: its gitmoji as a line symbol in the secondary color (the list's selection
/// makes it white), or the emoji itself when there is no symbol for it.
struct SessionIcon: View {
    let emoji: String
    var size: CGFloat = 13

    var body: some View {
        Group {
            if let symbol = SessionSymbol.drawable(for: emoji) {
                Image(systemName: symbol)
                    .font(.system(size: size - 1, weight: .regular))
                    .foregroundStyle(.secondary)
            } else {
                Text(verbatim: emoji)
                    .font(.system(size: size))
            }
        }
        .accessibilityHidden(true)
    }
}
#endif
