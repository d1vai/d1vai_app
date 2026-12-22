import AppKit

// No documents or real services. Even the destructive-looking button just increments a counter.
final class Canvas: NSView {
    var count = 0
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { count += 1; window?.title = "Canvas-\(count)" }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let window = NSWindow(contentRect: CGRect(x: 60, y: 90, width: 330, height: 220),
                      styleMask: [.titled], backing: .buffered, defer: false)
window.title = "Canvas-0"
let canvas = Canvas()
window.contentView = canvas
let popup = NSPopUpButton()
popup.addItems(withTitles: ["Green", "Blue"])
let controls = NSStackView(views: [NSButton(checkboxWithTitle: "Flag", target: nil, action: nil),
                                   NSButton(checkboxWithTitle: "Delete", target: nil, action: nil), popup])
controls.frame = CGRect(x: 10, y: 10, width: 310, height: 40)
canvas.addSubview(controls)
window.orderBack(nil)
app.run()
