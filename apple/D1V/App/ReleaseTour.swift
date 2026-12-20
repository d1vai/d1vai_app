#if os(macOS)
import SwiftUI
import AVKit

struct ReleasePage: Decodable {
    let title, zhTitle, body, zhBody, symbol: String
    let media: String?

    static let directory = Bundle.main.resourceURL!.appendingPathComponent("ReleaseTour")
    static let all: [ReleasePage] = {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("pages.json")) else { return [] }
        return (try? JSONDecoder().decode([ReleasePage].self, from: data)) ?? []
    }()
}

struct ReleaseTour: View {
    let version: String
    let finish: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var index = 0
    private var pages: [ReleasePage] { ReleasePage.all }

    var body: some View {
        let zh = locale.language.languageCode?.identifier == "zh"
        let last = index == pages.count
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("What’s New").font(.headline)
                Text(verbatim: "D1V  " + version).foregroundStyle(.secondary)
                Spacer()
                Text(verbatim: "\(index + 1) / \(pages.count + 1)").monospacedDigit().foregroundStyle(.secondary)
            }
            let page = index == 0 ? nil : pages[index - 1]
            ZStack {
                LinearGradient(colors: [Color(red: 0.12, green: 0.11, blue: 0.30), .indigo, .teal],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                ForEach(1...4, id: \.self) { ring in
                    Ellipse().stroke(.white.opacity(0.17), lineWidth: 1)
                        .frame(width: CGFloat(190 + ring * 70), height: CGFloat(72 + ring * 30))
                        .rotationEffect(.degrees(-23))
                }
                Image(systemName: page?.symbol ?? "sparkles")
                    .font(.system(size: 48, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 104, height: 104).background(.white.opacity(0.15), in: .rect(cornerRadius: 28))
                if let name = page?.media, name == (name as NSString).lastPathComponent {
                    let file = ReleasePage.directory.appendingPathComponent(name)
                    if FileManager.default.fileExists(atPath: file.path) {
                        if ["mp4", "mov", "m4v"].contains(file.pathExtension.lowercased()) {
                            TourVideo(url: file, autoplay: !reduced)
                        } else if let image = NSImage(contentsOf: file) {
                            TourImage(image: image, animate: !reduced).frame(width: 456, height: 232)
                        }
                    }
                }
            }
            .frame(width: 456, height: 232).clipShape(.rect(cornerRadius: 18))
            .id(index).transition(.opacity)
            VStack(alignment: .leading, spacing: 8) {
                if let page {
                    Text(verbatim: zh ? page.zhTitle : page.title).font(.title.bold())
                    Text(verbatim: zh ? page.zhBody : page.body).foregroundStyle(.secondary)
                } else {
                    Text("Welcome to the new D1V").font(.title.bold())
                    ForEach(pages.indices, id: \.self) { i in
                        Button { advance(i + 1) } label: {
                            Label(zh ? pages[i].zhTitle : pages[i].title, systemImage: pages[i].symbol)
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(minHeight: 110, alignment: .topLeading)
            HStack {
                ForEach(0...pages.count, id: \.self) { i in
                    Capsule().fill(i == index ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: i == index ? 20 : 6, height: 6)
                }
                Spacer()
                if index > 0 { Button("Back") { advance(index - 1) } }
                Button { if last { finish() } else { advance(index + 1) } } label: {
                    Group { if last { Text("Get Started") } else { Text("Next") } }.frame(minWidth: 74)
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }.controlSize(.large)
        }
        .padding(26).frame(width: 508).interactiveDismissDisabled()
    }

    private func advance(_ step: Int) {
        withAnimation(reduced ? nil : .easeInOut(duration: 0.2)) { index = step }
    }
}

private struct TourImage: NSViewRepresentable {
    let image: NSImage
    let animate: Bool

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.image = image
        return view
    }
    func updateNSView(_ view: NSImageView, context: Context) { view.animates = animate }
}

// Use AVKit directly. The SwiftUI VideoPlayer overlay can abort during
// metadata initialization in a release build on macOS 27.
struct TourVideo: NSViewRepresentable {
    let url: URL
    let autoplay: Bool

    func makeNSView(context: Context) -> AVPlayerView { makePlayerView() }

    func makePlayerView() -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        let player = AVPlayer(url: url)
        player.isMuted = true
        view.player = player
        if autoplay { player.play() }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if !autoplay { view.player?.pause() }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

struct ReleasePresentation: ViewModifier {
    @AppStorage("desktop.release.seen") private var seen = ""
    @State private var showing = false
    private let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    func body(content: Content) -> some View {
        content.onAppear {
            guard !ReleasePage.all.isEmpty, !version.isEmpty else { return }
            if seen.isEmpty { seen = version }
            else if seen != version { showing = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showReleaseTour)) { _ in showing = true }
        .sheet(isPresented: $showing) {
            ReleaseTour(version: version) { seen = version; showing = false }
        }
    }
}

extension Notification.Name {
    static let showReleaseTour = Notification.Name("D1V.ShowReleaseTour")
}
#endif
