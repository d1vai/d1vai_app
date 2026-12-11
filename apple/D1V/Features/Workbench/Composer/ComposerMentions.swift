#if os(macOS)
import AppKit

/// A mention in the composer's text: one attachment character drawn as a chip, so it is
/// selected, moved and deleted as a unit. The message text gets `@label` in its place.
final class ComposerMentionAttachment: NSTextAttachment {
    let mention: LocalMention
    /// What the chip shows: a file's name or a session's title.
    let display: String

    init(mention: LocalMention, display: String? = nil, font: NSFont) {
        self.mention = mention
        self.display = display ?? ComposerMentionAttachment.defaultDisplay(mention)
        super.init(data: nil, ofType: nil)
        let chip = ComposerMentionAttachment.chipImage(text: self.display, symbol: ComposerMentionAttachment.symbol(mention), font: font)
        image = chip
        // From the descender to the ascender of the text around it: the chip's label shares its
        // baseline, and the line does not grow.
        bounds = CGRect(x: 0, y: font.descender, width: chip.size.width, height: chip.size.height)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The text that stands for the mention in the message.
    var token: String { "@" + mention.label }

    static func defaultDisplay(_ mention: LocalMention) -> String {
        switch mention {
        case .file(let path, _, _):
            let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
            let name = (trimmed as NSString).lastPathComponent
            return path.hasSuffix("/") ? name + "/" : name
        default:
            return mention.label
        }
    }

    static func symbol(_ mention: LocalMention) -> String {
        switch mention {
        case .file(let path, _, _): return path.hasSuffix("/") ? "folder" : "doc"
        case .session: return "bubble.left.and.bubble.right"
        case .unknown: return "at"
        }
    }

    /// A rounded chip with a symbol and the text. Drawn on demand, so it follows light and dark mode.
    static func chipImage(text: String, symbol: String, font: NSFont) -> NSImage {
        let chipFont = NSFont.systemFont(ofSize: max(font.pointSize - 1, 10), weight: .medium)
        let label = text.count > 40 ? String(text.prefix(18)) + "…" + String(text.suffix(18)) : text
        let textSize = (label as NSString).size(withAttributes: [.font: chipFont])
        let symbolSize: CGFloat = chipFont.pointSize
        let height = ceil(font.ascender - font.descender)
        // The baseline of the surrounding text, from the chip's bottom edge.
        let baseline = -font.descender
        let width = ceil(6 + symbolSize + 4 + textSize.width + 7)
        return NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
            NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
            path.fill()
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: symbolSize - 2, weight: .medium)) {
                let tinted = image.tinted(NSColor.controlAccentColor)
                let y = (rect.height - tinted.size.height) / 2
                tinted.draw(in: NSRect(x: 6, y: y, width: tinted.size.width, height: tinted.size.height))
            }
            // `draw(at:)` places the line's bottom (the descender) at `y`.
            (label as NSString).draw(at: NSPoint(x: 6 + symbolSize + 4, y: baseline + chipFont.descender),
                                     withAttributes: [.font: chipFont, .foregroundColor: NSColor.labelColor])
            return true
        }
    }
}

private extension NSImage {
    func tinted(_ color: NSColor) -> NSImage {
        let copy = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return copy
    }
}

/// Turns the composer's attributed text into what is sent.
enum ComposerTextExport {
    struct Result: Equatable {
        var text: String
        var mentions: [LocalMention]
    }

    /// The plain text, with each mention chip written as `@label`, and the mentions in order
    /// of appearance (each once).
    static func export(_ text: NSAttributedString, range: NSRange? = nil) -> Result {
        let range = range ?? NSRange(location: 0, length: text.length)
        var output = ""
        var mentions: [LocalMention] = []
        let string = text.string as NSString
        text.enumerateAttribute(.attachment, in: range) { value, run, _ in
            if let chip = value as? ComposerMentionAttachment {
                // An attachment run can span several attachment characters; each is one chip.
                for _ in 0..<run.length {
                    output += chip.token
                }
                if !mentions.contains(chip.mention) { mentions.append(chip.mention) }
            } else if value is NSTextAttachment {
                // Another attachment (pasted rich text): drop the placeholder character.
                output += string.substring(with: run).replacingOccurrences(of: "\u{FFFC}", with: "")
            } else {
                output += string.substring(with: run)
            }
        }
        return Result(text: output, mentions: mentions)
    }

    /// A mention chip followed by a space, ready to insert.
    static func chip(_ mention: LocalMention, display: String? = nil, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let font = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let attachment = ComposerMentionAttachment(mention: mention, display: display, font: font)
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttributes(attributes, range: NSRange(location: 0, length: result.length))
        result.append(NSAttributedString(string: " ", attributes: attributes))
        return result
    }
}
#endif
