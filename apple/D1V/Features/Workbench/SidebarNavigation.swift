#if os(macOS)
import SwiftUI

/// Motion of the sidebar and the pages it opens: short, without overshoot, and off when the
/// user asks for reduced motion.
enum SidebarMotion {
    static let selection = Animation.snappy(duration: 0.24, extraBounce: 0)
    static let hover = Animation.easeOut(duration: 0.12)
}

/// One destination at the top of the sidebar.
struct SidebarNavigationItem: Identifiable {
    let id: String
    let title: LocalizedStringKey
    let systemImage: String
    var badge = 0
    var help: LocalizedStringKey?
    let action: () -> Void
}

/// New Session, Background Tasks and Voice Control, drawn as one list row so that a single
/// selection pill can slide between them. The system's own selection restyles the text after
/// the page has been built, which looks like a stutter; here the weight never changes.
struct SidebarNavigationRows: View {
    let items: [SidebarNavigationItem]
    let selected: String?
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 2) {
            ForEach(items) { item in
                SidebarNavigationRow(item: item, isSelected: item.id == selected, pill: pill)
            }
        }
        .animation(reduceMotion ? nil : SidebarMotion.selection, value: selected)
    }
}

private struct SidebarNavigationRow: View {
    let item: SidebarNavigationItem
    let isSelected: Bool
    let pill: Namespace.ID
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var bounces = 0

    var body: some View {
        Button {
            bounces += 1
            item.action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.systemImage)
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.bounce.down, options: .speed(1.6), value: reduceMotion ? 0 : bounces)
                    .frame(width: 20)
                Text(item.title)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if item.badge > 0 {
                    Text(verbatim: "\(item.badge)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            .background {
                ZStack {
                    shape.fill(Color.primary.opacity(hovered && !isSelected ? (scheme == .dark ? 0.07 : 0.05) : 0))
                    if isSelected {
                        shape.fill(Color.primary.opacity(scheme == .dark ? 0.15 : 0.11))
                            .matchedGeometryEffect(id: "selection", in: pill)
                    }
                }
                .padding(.horizontal, -7)
            }
        }
        .buttonStyle(SidebarPressStyle())
        .onHover { inside in
            withAnimation(reduceMotion ? nil : SidebarMotion.hover) { hovered = inside }
        }
        .help(item.help.map { Text($0) } ?? Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 7, style: .continuous) }
}

/// A slight give while the mouse button is down.
struct SidebarPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// A two or three way switch of a page, with a thumb that slides to the choice.
struct SlidingSegments<Value: Hashable>: View {
    let options: [(value: Value, title: LocalizedStringKey)]
    @Binding var selection: Value
    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    Text(option.title)
                        .foregroundStyle(option.value == selection ? Color.primary : Color.secondary)
                        .frame(minWidth: 92, minHeight: 24)
                        .contentShape(Rectangle())
                        .background {
                            if option.value == selection {
                                Capsule().fill(Color.primary.opacity(0.13))
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                }
                .buttonStyle(SidebarPressStyle())
                .accessibilityAddTraits(option.value == selection ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .animation(reduceMotion ? nil : SidebarMotion.selection, value: selection)
    }
}
#endif
