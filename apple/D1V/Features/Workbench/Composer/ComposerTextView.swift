#if os(macOS)
import AppKit
import SwiftUI

/// What the composer's text view asks of its owner. Every key decision goes through here, so
/// the view itself only knows AppKit.
@MainActor
protocol ComposerTextViewHandler: AnyObject {
    /// The text or the selection changed. `isComposing` is true while an input method has marked text.
    func composerTextDidChange(_ textView: ComposerNSTextView, isComposing: Bool)
    func composerSelectionDidChange(_ textView: ComposerNSTextView, isComposing: Bool)
    /// A key command the composer may take over; return true when handled.
    func composerHandle(_ command: ComposerKeyCommand, in textView: ComposerNSTextView) -> Bool
    /// Files or image data were pasted or dropped. Return true when they were taken as attachments.
    func composerAccept(pasteboard: NSPasteboard, in textView: ComposerNSTextView, isDrop: Bool) -> Bool
    /// Pasted text too long for the field (over `ComposerNSTextView.longPasteLimit` characters).
    func composerAcceptLongText(_ text: String, in textView: ComposerNSTextView) -> Bool
    func composerDropTargeted(_ targeted: Bool)
    /// The text height changed (points, without insets).
    func composerHeightDidChange(_ height: CGFloat)
    /// The pasteboard Paste reads (the general one; tests give their own).
    var composerPasteboard: NSPasteboard { get }
}

/// The keys the composer handles beyond plain editing.
enum ComposerKeyCommand: Equatable {
    /// Return.
    case submit
    /// Cmd+Return: always sends, even with a menu open.
    case forceSubmit
    /// Up / Down arrow. `atBoundary` is true when the caret is on the first (up) or last (down) line.
    case up(atBoundary: Bool)
    case down(atBoundary: Bool)
    case tab
    /// Shift+Tab.
    case backtab
    /// Esc.
    case cancel
}

/// The composer's NSTextView: TextKit 1 (mention chips are attachments), plain-text pastes,
/// files and images taken as attachments, and Return handled with the input method in mind.
final class ComposerNSTextView: NSTextView {
    weak var handler: (any ComposerTextViewHandler)?
    var placeholder: String = "" { didSet { needsDisplay = true } }
    /// Pasted text longer than this many characters becomes a pasted-text card (a `.txt` attachment).
    static let longPasteLimit = 1_000
    /// ... and so does pasted text of more lines than this.
    static let longPasteLineLimit = 20

    /// Whether a paste is long enough to go as a card instead of into the field.
    static func isLongPaste(_ text: String) -> Bool {
        text.count > longPasteLimit || text.reduce(1) { $1 == "\n" ? $0 + 1 : $0 } > longPasteLineLimit
    }

    /// The key event being handled, so key commands read its modifiers even when it did not come
    /// through the application's event loop (`NSApp.currentEvent` is that loop's event).
    private var handlingKeyEvent: NSEvent?

    private var dropTargeted = false {
        didSet { if dropTargeted != oldValue { handler?.composerDropTargeted(dropTargeted) } }
    }

    // MARK: Keys

    override func doCommand(by selector: Selector) {
        // While an input method composes (Chinese, Japanese ...), Return, arrows and Esc belong
        // to it: they commit or move within the candidates. Never send then.
        if hasMarkedText() {
            if selector == #selector(insertNewline(_:)) {
                // An input method that lets Return through: commit what it composed, nothing more.
                unmarkText()
            } else {
                super.doCommand(by: selector)
            }
            return
        }
        if let command = command(for: selector), handler?.composerHandle(command, in: self) == true { return }
        switch selector {
        case #selector(insertNewlineIgnoringFieldEditor(_:)), #selector(insertLineBreak(_:)):
            // Option+Return / Ctrl+Return: a newline.
            insertNewlineIgnoringFieldEditor(nil)
        default:
            super.doCommand(by: selector)
        }
    }

    /// The composer command for an editing selector, if it is one the composer may take over.
    func command(for selector: Selector) -> ComposerKeyCommand? {
        switch selector {
        case #selector(insertNewline(_:)):
            // Shift+Return arrives as insertNewline: too; it inserts a newline.
            if (handlingKeyEvent ?? NSApp.currentEvent)?.modifierFlags.contains(.shift) == true { return nil }
            return .submit
        case #selector(moveUp(_:)): return .up(atBoundary: caretIsOnFirstLine)
        case #selector(moveDown(_:)): return .down(atBoundary: caretIsOnLastLine)
        case #selector(insertTab(_:)): return .tab
        case #selector(insertBacktab(_:)): return .backtab
        case #selector(cancelOperation(_:)): return .cancel
        default: return nil
        }
    }

    override func insertNewline(_ sender: Any?) {
        // Reached for Shift+Return (see `command(for:)`): a plain newline, never a field-editor end.
        insertNewlineIgnoringFieldEditor(sender)
    }

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn, event.modifierFlags.contains(.command), !hasMarkedText() {
            if handler?.composerHandle(.forceSubmit, in: self) == true { return }
        }
        handlingKeyEvent = event
        defer { handlingKeyEvent = nil }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Cmd+Return belongs to the field while it has focus (the Send button carries the same
        // shortcut for when it does not); during composition it is left to the input method.
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn, event.modifierFlags.contains(.command), window?.firstResponder === self {
            if hasMarkedText() { return true }
            if handler?.composerHandle(.forceSubmit, in: self) == true { return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// The line fragment the caret is on.
    private var caretLineRect: NSRect? {
        guard let layoutManager, let storage = textStorage, storage.length > 0 else { return nil }
        let caret = selectedRange().location
        if caret >= storage.length {
            // After a trailing newline the caret sits on the extra, empty line.
            if !layoutManager.extraLineFragmentRect.isEmpty { return layoutManager.extraLineFragmentRect }
            return layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: storage.length - 1), effectiveRange: nil)
        }
        return layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: caret), effectiveRange: nil)
    }

    var caretIsOnFirstLine: Bool {
        guard let layoutManager, let line = caretLineRect else { return true }
        let first = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        return line.minY <= first.minY + 0.5
    }

    var caretIsOnLastLine: Bool {
        guard let layoutManager, let textContainer, let line = caretLineRect else { return true }
        var bottom = layoutManager.usedRect(for: textContainer).maxY
        if !layoutManager.extraLineFragmentRect.isEmpty { bottom = max(bottom, layoutManager.extraLineFragmentRect.maxY) }
        return line.maxY >= bottom - 0.5
    }

    // MARK: Text changes

    override func didChangeText() {
        super.didChangeText()
        handler?.composerTextDidChange(self, isComposing: hasMarkedText())
        reportHeight()
        needsDisplay = true
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        reportHeight()
        needsDisplay = true
    }

    override func unmarkText() {
        super.unmarkText()
        handler?.composerTextDidChange(self, isComposing: false)
    }

    /// Backspace after a `/command` token removes the whole token, as for a mention chip.
    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, !hasMarkedText(), let storage = textStorage,
           let token = ComposerCommandToken.range(endingAt: selection.location, in: storage),
           shouldChangeText(in: token, replacementString: "") {
            storage.replaceCharacters(in: token, with: "")
            didChangeText()
            return
        }
        super.deleteBackward(sender)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        // Text typed next to a token is plain text, never more of the token.
        if typingAttributes[.composerCommand] != nil {
            typingAttributes = ComposerCommandToken.plain(typingAttributes)
        }
        if !stillSelecting { handler?.composerSelectionDidChange(self, isComposing: hasMarkedText()) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { reportHeight() }
    }

    /// The height of the laid-out text.
    var contentHeight: CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer).height
        let lineHeight = layoutManager.defaultLineHeight(for: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize))
        return max(ceil(used), ceil(lineHeight))
    }

    func reportHeight() {
        handler?.composerHeightDidChange(contentHeight)
    }

    // MARK: Placeholder

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.placeholderTextColor,
        ]
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0), y: textContainerInset.height)
        (placeholder as NSString).draw(at: origin, withAttributes: attributes)
    }

    // MARK: Pasteboard

    override func paste(_ sender: Any?) {
        let pasteboard = handler?.composerPasteboard ?? .general
        if ComposerPasteboard.hasAttachments(pasteboard), handler?.composerAccept(pasteboard: pasteboard, in: self, isDrop: false) == true { return }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return }
        if Self.isLongPaste(text), handler?.composerAcceptLongText(text, in: self) == true { return }
        // Rich text from other apps pastes as plain text in the composer's own style.
        insertText(NSAttributedString(string: text, attributes: typingAttributes), replacementRange: selectedRange())
    }

    /// A text view that imports no graphics turns Paste off when the clipboard holds only a
    /// picture, and with the menu item off Cmd+V does nothing.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let pastes: [Selector] = [#selector(paste(_:)), #selector(pasteAsPlainText(_:)), #selector(pasteAsRichText(_:))]
        if let action = item.action, pastes.contains(action), isEditable,
           ComposerPasteboard.hasAttachments(handler?.composerPasteboard ?? .general) { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        paste(sender)
    }

    override func pasteAsRichText(_ sender: Any?) {
        paste(sender)
    }

    /// Copies chips as their `@label` text, so a copy pastes anywhere.
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let textStorage, selectedRange().length > 0 else { return super.writeSelection(to: pboard, type: type) }
        let text = ComposerTextExport.export(textStorage, range: selectedRange()).text
        return pboard.setString(text, forType: .string)
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    // MARK: Drag and drop

    private func offersAttachments(_ sender: any NSDraggingInfo) -> Bool {
        ComposerPasteboard.hasAttachments(sender.draggingPasteboard)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if offersAttachments(sender) {
            dropTargeted = true
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if offersAttachments(sender) { return .copy }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropTargeted = false
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropTargeted = false
        if offersAttachments(sender) {
            return handler?.composerAccept(pasteboard: sender.draggingPasteboard, in: self, isDrop: true) ?? false
        }
        return super.performDragOperation(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        dropTargeted = false
        super.concludeDragOperation(sender)
    }
}

/// The composer's text field: an `NSTextView` that grows from one line to `maxLines`, then scrolls.
/// The text lives in the session's `ComposerSessionState.textStorage`, so a draft survives
/// switching sessions without being copied.
struct ComposerTextView: NSViewRepresentable {
    let state: ComposerSessionState
    let placeholder: String
    let font: NSFont
    var focusRequest: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = state.textStorage
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(containerSize: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)

        let textView = ComposerNSTextView(frame: .zero, textContainer: container)
        textView.handler = state
        textView.placeholder = placeholder
        textView.font = font
        textView.textColor = .labelColor
        textView.typingAttributes = state.typingAttributes(font: font)
        textView.drawsBackground = false
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = .zero
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.registerForDraggedTypes([.fileURL, .png, .tiff, .string])
        textView.setAccessibilityLabel(String(localized: "Message"))
        textView.setAccessibilityPlaceholderValue(placeholder)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.layoutManager = layoutManager
        state.textView = textView
        // The caret goes to the end of a restored draft.
        textView.setSelectedRange(NSRange(location: storage.length, length: 0))
        DispatchQueue.main.async {
            textView.reportHeight()
            // A double click may already have started editing a sidebar title.
            guard let window = textView.window,
                  (window.firstResponder as? NSTextView)?.isFieldEditor != true else { return }
            window.makeFirstResponder(textView)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }
        if textView.placeholder != placeholder {
            textView.placeholder = placeholder
            textView.setAccessibilityPlaceholderValue(placeholder)
        }
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        // The storage outlives the view (it is the draft): detach this view's layout manager.
        if let layoutManager = coordinator.layoutManager {
            layoutManager.textStorage?.removeLayoutManager(layoutManager)
        }
        if let textView = coordinator.textView {
            textView.handler = nil
            MainActor.assumeIsolated {
                if let state = textView.composerState, state.textView === textView { state.textView = nil }
            }
        }
    }

    final class Coordinator {
        var textView: ComposerNSTextView?
        var layoutManager: NSLayoutManager?
        var focusRequest = 0
    }
}

extension ComposerNSTextView {
    /// The state this view edits.
    var composerState: ComposerSessionState? { handler as? ComposerSessionState }
}
#endif
