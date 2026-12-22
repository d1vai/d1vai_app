import AppKit

@main struct Probe {
    static func main() async throws {
        let driver = ComputerUseDriver()
        let app = ComputerUseDriver.AppTarget(pid: Int32(CommandLine.arguments[1])!, name: "Fixture", bundleId: nil)
        func read(_ full: Bool = true) async throws -> String {
            try await driver.snapshot(app, window: nil, query: nil, full: full).text
        }
        let text = try await read()
        func action(_ label: String) throws -> ComputerAction {
            guard let line = text.split(separator: "\n").first(where: { $0.contains(label) }),
                  let range = line.range(of: #"e\d+"#, options: .regularExpression) else { throw ComputerUseError.failed(text) }
            return ComputerAction(kind: .click, ref: String(line[range]))
        }
        func act(_ action: ComputerAction) async throws -> String {
            try await driver.perform(action, on: app, window: nil).output
        }
        let toggle = try action("Flag")
        let clipboard = NSPasteboard.general.changeCount
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for _ in 0..<20 {
            let result = try await act(toggle)
            precondition(result.hasPrefix("Verified"), result)
        }
        let patch = try await read(false)
        print("Verified 20 toggles. Full / incremental bytes:", text.utf8.count, patch.utf8.count)
        do { _ = try await act(action("Delete")); fatalError("Missing confirmation") }
        catch is ConfirmationRequired {}
        do { _ = try await act(action("pop up button")); fatalError("Opened a popup") }
        catch ComputerUseError.refused {}
        do {
            _ = try await ControlScope.$session.withValue("other") { try await act(toggle) }
            fatalError("Ref escaped its session")
        } catch ComputerUseError.invalid {}
        let click = ComputerAction(kind: .click, point: CGPoint(x: 120, y: 90))
        for _ in 0..<20 {
            do { _ = try await act(click) }
            catch let request as ConfirmationRequired {
                _ = try await ControlScope.$approved.withValue(request.identity) { try await act(click) }
            }
            try await Task.sleep(for: .milliseconds(90))
        }
        let info = try await driver.windowInfo(app, window: nil)
        print("Canvas events:", info.title, "of 20. Foreground / clipboard unchanged:",
              front == NSWorkspace.shared.frontmostApplication?.processIdentifier, clipboard == NSPasteboard.general.changeCount)
    }
}
