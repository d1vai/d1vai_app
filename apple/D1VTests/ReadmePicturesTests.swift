#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import D1V

/// Draws the app's own views with sample data for the README. Skipped unless
/// `TEST_RUNNER_README_PICTURES_DIR` names a folder; see `docs/readme-assets/hero/README.md`.
@MainActor
final class ReadmePicturesTests: XCTestCase {
    private let usage = """
    [{"id":"claude","name":"Claude Code","status":"ok","account":"default","accounts":["default"],
      "windows":[{"label":"5h","used":34},{"label":"7d","used":61}]},
     {"id":"codex","name":"Codex · ChatGPT","status":"ok","account":"default","accounts":["default"],
      "windows":[{"label":"5h","used":12},{"label":"7d","used":47}]},
     {"id":"copilot","name":"GitHub Copilot","status":"ok","account":"default","accounts":["default"],
      "windows":[{"label":"AI","used":23}]},
     {"id":"antigravity","name":"Google Antigravity","status":"ok","account":"default","accounts":["default"],
      "windows":[{"label":"5h","used":18,"group":"Gemini"},{"label":"7d","used":38,"group":"Gemini"}]},
     {"id":"codebuddy","name":"CodeBuddy · WorkBuddy","status":"ok","account":"default","accounts":["default"],
      "windows":[{"label":"credits","used":31,"left":1449,"total":2100}]}]
    """

    private var catalog: LocalModelsListResult {
        func agent(_ id: String, _ name: String, _ models: [(String, String)]) -> LocalModelProvider {
            LocalModelProvider(id: "agent:\(id)", name: name, kind: .agent, protocol: .chat,
                               models: models.map { LocalModelInfo(id: $0.0, name: $0.1) })
        }
        return LocalModelsListResult(providers: [
            agent("claude", "Claude Code", [("opus", "Opus 5.6"), ("sonnet", "Sonnet 5.6")]),
            agent("codex", "Codex · ChatGPT", [("gpt-6.3-astra", "gpt-6.3-astra")]),
            agent("copilot", "GitHub Copilot", [("auto", "auto")]),
            agent("antigravity", "Antigravity", [("gemini-helium-high", "Gemini Helium (High)")]),
            agent("codebuddy", "CodeBuddy", [("qwen4-max", "qwen4-max")]),
            agent("dsh", "DeepSeek Harness", [("deepseek-v4-flash", "deepseek-v4-flash")]),
            LocalModelProvider(id: "openrouter", name: "OpenRouter", kind: .profile, protocol: .chat,
                               models: [LocalModelInfo(id: "qwen/qwen3-coder", name: "Qwen3 Coder")]),
            LocalModelProvider(id: "ollama", name: "Ollama", kind: .profile, protocol: .chat,
                               models: [LocalModelInfo(id: "gpt-oss:20b", name: "gpt-oss:20b")]),
        ], default: nil)
    }

    func testDrawsReadmePictures() throws {
        guard let folder = ProcessInfo.processInfo.environment["README_PICTURES_DIR"], !folder.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_README_PICTURES_DIR to a folder for the pictures.")
        }
        let agents = try JSONDecoder().decode([AgentUsage].self, from: Data(usage.utf8))
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        for dark in [true, false] {
            let suffix = dark ? "dark" : "light"
            let card = LocalUsageCard(providers: agents, loading: false, signIn: { _ in }, openSettings: {})
            try write(card.environment(\.locale, locale), to: "\(folder)/usage-\(suffix).png", dark: dark)
            let browser = ModelBrowser(catalog: catalog, choice: LocalModelChoice(provider: "agent:claude", model: "opus"),
                                       online: true, pick: { _, _ in }) { EmptyView() }
            try write(browser.environment(\.locale, locale), to: "\(folder)/models-\(suffix).png", dark: dark)
        }
    }

    private func write<V: View>(_ view: V, to path: String, dark: Bool) throws {
        let background = dark ? Color(red: 0.12, green: 0.12, blue: 0.13) : Color.white
        let host = NSHostingView(rootView: view.background(background).environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let size = host.bounds.size
        let scale = 3
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}
#endif
