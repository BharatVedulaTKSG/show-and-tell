import SwiftUI

// The macOS 26-only SwiftUI modifiers the app uses, each with its macOS 15 fallback. `MotionGlassContainer` and `TrailThicknessSlider` hold the other two.

extension View {
    /// Liquid Glass; on macOS 15 a material with a hairline and a soft shadow.
    @ViewBuilder
    func compatGlass<S: Shape>(tint: Color? = nil, interactive: Bool = false, in shape: S) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background {
                ZStack {
                    shape.fill(.regularMaterial)
                    shape.fill(tint ?? .clear)
                    shape.stroke(.primary.opacity(0.12), lineWidth: 0.75)
                }
                .compositingGroup()
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            }
        }
    }

    /// Glass morphing between the pieces of one container; on macOS 15 pieces fade in and out (the default transition).
    @ViewBuilder
    func compatGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID, materialize: Bool = false) -> some View {
        if #available(macOS 26, *) {
            glassEffectID(id, in: namespace).glassEffectTransition(materialize ? .materialize : .matchedGeometry)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatProminentButton() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }

    @ViewBuilder
    func compatSoftScrollEdges() -> some View {
        if #available(macOS 26, *) { scrollEdgeEffectStyle(.soft, for: .vertical) } else { self }
    }
}
