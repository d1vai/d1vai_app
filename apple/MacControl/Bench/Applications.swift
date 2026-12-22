import AppKit

/// Opt-in comparison on real windows. The suffix should be unique to a disposable test directory.
/// No document contents or titles are written to the log.
@main struct ApplicationProbe {
    static func main() async throws {
        let tag = CommandLine.arguments[1]
        guard tag.hasPrefix("D1VProbe-"), UUID(uuidString: String(tag.dropFirst(9))) != nil else { exit(2) }
        let driver = ComputerUseDriver()
        for id in ["com.microsoft.VSCode", "com.apple.TextEdit", "com.apple.finder"] {
            let editor = id == "com.apple.TextEdit"
            let finder = id == "com.apple.finder"
            let selector = editor ? tag + ".txt" : tag
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                let target = ComputerUseDriver.AppTarget(pid: app.processIdentifier, name: id, bundleId: id)
                func read() async throws -> [String] {
                    let snapshot = try await driver.snapshot(target, window: selector, query: nil)
                    return snapshot.text.components(separatedBy: "\n")
                }
                guard var lines = try? await read(), !app.isActive else { continue }
                let clipboard = NSPasteboard.general.changeCount
                let mouse = NSEvent.mouseLocation
                let observer = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
                ) { note in
                    if (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier == target.pid {
                        print(id, "target activated")
                    }
                }
                defer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
                var passed = 0, times: [Int] = []
                for i in 0..<20 {
                    let first = finder ? i.isMultiple(of: 2) : lines[0].contains(tag + "-A.txt")
                    let name = tag + (first ? "-B.txt" : "-A.txt")
                    guard let match = lines.firstIndex(where: { $0.contains("[e") && $0.contains(editor ? "text area" : name) }),
                          let row = finder ? lines[..<match].lastIndex(where: { $0.contains("] row") }) : match,
                          let ref = lines[row].range(of: #"e\d+"#, options: .regularExpression) else { break }
                    let value = tag + (i.isMultiple(of: 2) ? " 中文" : "")
                    let action = ComputerAction(kind: editor ? .setValue : .click, ref: String(lines[row][ref]), text: editor ? value : nil)
                    let start = ContinuousClock.now
                    _ = try await driver.perform(action, on: target, window: selector)
                    try await Task.sleep(for: .milliseconds(80))
                    lines = try await read()
                    let ok: Bool
                    if editor {
                        ok = lines.contains { $0.contains("text area") && $0.contains("“" + value + "”") }
                    } else if finder {
                        ok = lines.indices.contains(row) && lines[row].contains("selected") && lines.dropFirst(row).prefix(8).contains { $0.contains(name) }
                    } else {
                        ok = lines[0].contains(name) && lines.contains { $0.contains(name) && $0.contains("selected") }
                    }
                    if ok { passed += 1 }
                    times.append(Int((ContinuousClock.now - start) / .milliseconds(1)))
                }
                print(id, passed, "of", times.count, "median ms", times.sorted().dropFirst(times.count / 2).first ?? 0,
                      "pointer / clipboard unchanged", mouse == NSEvent.mouseLocation, clipboard == NSPasteboard.general.changeCount)
            }
        }
    }
}
