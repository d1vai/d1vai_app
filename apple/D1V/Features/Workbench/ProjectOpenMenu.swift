#if os(macOS)
import SwiftUI

struct ProjectOpenMenu: View {
    let folder: String
    @State private var editors: [URL] = []

    var body: some View {
        Menu {
            ForEach(editors, id: \.self) { app in
                Button { open(app) } label: {
                    Label {
                        Text("Open with \(app.deletingPathExtension().lastPathComponent)")
                    } icon: {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                            .resizable().frame(width: 18, height: 18)
                    }
                }
            }
            if !editors.isEmpty { Divider() }
            Button { NSWorkspace.shared.open(URL(fileURLWithPath: folder, isDirectory: true)) } label: {
                Label("Show in Finder", systemImage: "folder")
            }
        } label: {
            Image(systemName: "folder").frame(width: 23, height: 23)
        }
        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
        .help(Text(verbatim: (folder as NSString).abbreviatingWithTildeInPath))
        .accessibilityLabel(Text("Open project with…"))
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private func open(_ app: URL) {
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        NSWorkspace.shared.open([directory], withApplicationAt: app, configuration: .init()) { _, error in
            if let error { DispatchQueue.main.async { NSApp.presentError(error) } }
        }
    }

    // Launch Services lookup is shared across sessions and kept off the main thread.
    private func refresh() async {
        let urls = await EditorCatalog.shared.installed()
        if !Task.isCancelled && urls != editors { editors = urls }
    }
}

private actor EditorCatalog {
    static let shared = EditorCatalog()
    private var cache: [URL] = []
    private var expiry = ContinuousClock.now

    func installed() -> [URL] {
        guard ContinuousClock.now >= expiry else { return cache }
        let identifiers = [
            "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.google.antigravity-ide",
            "com.google.antigravity", "dev.zed.Zed", "com.apple.dt.Xcode", "com.jetbrains.intellij",
            "com.jetbrains.intellij.ce", "com.jetbrains.WebStorm", "com.jetbrains.pycharm",
            "com.jetbrains.pycharm.ce", "com.jetbrains.goland", "com.jetbrains.CLion",
            "com.jetbrains.rider", "com.jetbrains.PhpStorm", "com.google.android.studio",
            "com.exafunction.windsurf", "com.microsoft.VSCodeInsiders", "com.sublimetext.4"
        ]
        var seen = Set<URL>()
        cache = identifiers.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .filter { seen.insert($0).inserted }
        expiry = .now + .seconds(60)
        return cache
    }
}
#endif
