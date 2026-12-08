import SwiftTerm
import SwiftUI

/// Hosts a session's emulator view. Each session keeps its own view, so this only re-parents it.
#if os(iOS)
struct TerminalSurface: UIViewRepresentable {
    let session: TerminalSession
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        let terminal = session.view
        terminal.removeFromSuperview()
        terminal.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -2),
            terminal.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        context.coordinator.installKeyBar(for: session)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        let dark = colorScheme == .dark
        session.applyTheme(dark: dark)
        container.backgroundColor = session.view.nativeBackgroundColor
        context.coordinator.keyBarHost?.overrideUserInterfaceStyle = dark ? .dark : .light
    }

    @MainActor
    final class Coordinator {
        var keyBarHost: UIHostingController<TerminalKeyBar>?

        func installKeyBar(for session: TerminalSession) {
            let host = UIHostingController(rootView: TerminalKeyBar(session: session))
            host.view.backgroundColor = .clear
            host.view.translatesAutoresizingMaskIntoConstraints = false
            let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 46), inputViewStyle: .keyboard)
            bar.addSubview(host.view)
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
                host.view.topAnchor.constraint(equalTo: bar.topAnchor),
                host.view.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            ])
            keyBarHost = host
            session.view.inputAccessoryView = bar
        }
    }
}
#else
struct TerminalSurface: NSViewRepresentable {
    let session: TerminalSession
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        let terminal = session.view
        terminal.removeFromSuperview()
        terminal.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            terminal.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
        ])
        DispatchQueue.main.async { terminal.window?.makeFirstResponder(terminal) }
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        session.applyTheme(dark: colorScheme == .dark)
        container.layer?.backgroundColor = session.view.nativeBackgroundColor.cgColor
    }
}
#endif

#if os(iOS)
/// Keys a touch keyboard lacks, shown above it: Esc, Tab, sticky Ctrl, arrows and shell symbols.
struct TerminalKeyBar: View {
    let session: TerminalSession

    private static let symbols = ["|", "/", "~", "-", "_", "$", "&", "*", ":", ";", "\"", "'", "<", ">", "{", "}", "[", "]", "\\", "`"]

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    key("esc", label: "Escape") { session.send(EscapeSequences.cmdEsc) }
                    key("tab", label: "Tab") { session.send(EscapeSequences.cmdTab) }
                    Button {
                        session.controlArmed.toggle()
                        session.view.controlModifier = session.controlArmed
                    } label: {
                        Text(verbatim: "ctrl").keyCap(active: session.controlArmed)
                    }
                    .accessibilityLabel(Text("Control"))
                    .accessibilityAddTraits(session.controlArmed ? .isSelected : [])
                    arrow("arrow.left", label: "Left", normal: EscapeSequences.moveLeftNormal, app: EscapeSequences.moveLeftApp)
                    arrow("arrow.down", label: "Down", normal: EscapeSequences.moveDownNormal, app: EscapeSequences.moveDownApp)
                    arrow("arrow.up", label: "Up", normal: EscapeSequences.moveUpNormal, app: EscapeSequences.moveUpApp)
                    arrow("arrow.right", label: "Right", normal: EscapeSequences.moveRightNormal, app: EscapeSequences.moveRightApp)
                    ForEach(TerminalKeyBar.symbols, id: \.self) { symbol in
                        Button {
                            session.send(text: symbol)
                        } label: {
                            Text(verbatim: symbol).keyCap()
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            Divider().frame(height: 24)
            Button {
                _ = session.view.resignFirstResponder()
            } label: {
                Image(systemName: "keyboard.chevron.compact.down")
                    .frame(width: 44, height: 34)
            }
            .accessibilityLabel(Text("Hide Keyboard"))
        }
        .buttonStyle(.plain)
        .frame(height: 46)
    }

    private func key(_ title: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title).keyCap()
        }
        .accessibilityLabel(Text(label))
    }

    private func arrow(_ systemImage: String, label: LocalizedStringKey, normal: [UInt8], app: [UInt8]) -> some View {
        Button {
            session.send(session.view.getTerminal().applicationCursor ? app : normal)
        } label: {
            Image(systemName: systemImage).keyCap()
        }
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(Text(label))
    }
}

private extension View {
    func keyCap(active: Bool = false) -> some View {
        font(.system(size: 15, weight: .medium, design: .monospaced))
            .frame(minWidth: 34, minHeight: 34)
            .padding(.horizontal, 4)
            .foregroundStyle(active ? Color.white : Color.primary)
            .background(active ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.background.secondary), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 0, y: 1)
            .contentShape(Rectangle())
    }
}
#endif
