import SwiftUI

/// Places that draw a scene behind their content. Each window or panel declares its slot, so
/// an animated scene package can be plugged in later without touching those views.
public enum SceneBackdropSlot: String, CaseIterable, Hashable, Sendable {
    /// The local workbench (sessions, transcript, panes).
    case workbench
    /// The global background-tasks page.
    case tasks
    /// The menu bar popover.
    case menuBar
    /// The floating approval panel.
    case approval
}

/// Draws the backdrop of a slot. The default draws the flat page colour; a later adapter over
/// the yuyan `YuyanScenes` package provides animated scenes through this same protocol.
public protocol SceneBackdropProviding: Sendable {
    @MainActor func backdrop(for slot: SceneBackdropSlot) -> AnyView
}

/// The flat page colour of the workbench theme.
public struct FlatSceneBackdrop: SceneBackdropProviding {
    public init() {}

    @MainActor public func backdrop(for slot: SceneBackdropSlot) -> AnyView {
        switch slot {
        case .workbench, .tasks, .approval: return AnyView(WorkbenchTheme.page)
        case .menuBar: return AnyView(WorkbenchTheme.surface)
        }
    }
}

/// Which provider draws each slot.
public struct SceneBackdropRegistry: Sendable {
    private var providers: [SceneBackdropSlot: any SceneBackdropProviding] = [:]
    /// Used for slots without their own provider.
    public var fallback: any SceneBackdropProviding

    public init(fallback: any SceneBackdropProviding = FlatSceneBackdrop()) {
        self.fallback = fallback
    }

    /// Sets the provider of one slot.
    public mutating func register(_ provider: any SceneBackdropProviding, for slot: SceneBackdropSlot) {
        providers[slot] = provider
    }

    public func provider(for slot: SceneBackdropSlot) -> any SceneBackdropProviding {
        providers[slot] ?? fallback
    }
}

extension EnvironmentValues {
    /// Backdrop providers for the scene slots; set it at the root to replace the flat default.
    @Entry public var sceneBackdrops = SceneBackdropRegistry()
}

extension View {
    /// Draws the backdrop registered for `slot` behind this view.
    public func sceneBackdrop(slot: SceneBackdropSlot) -> some View {
        modifier(SceneBackdropModifier(slot: slot))
    }
}

private struct SceneBackdropModifier: ViewModifier {
    let slot: SceneBackdropSlot
    @Environment(\.sceneBackdrops) private var registry

    func body(content: Content) -> some View {
        content.background {
            registry.provider(for: slot).backdrop(for: slot)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }
}
