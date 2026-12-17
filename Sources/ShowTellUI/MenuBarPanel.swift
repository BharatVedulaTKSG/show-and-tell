import AppKit
import SwiftUI

/// Whether the panel's card is shown; drives the open/close morph inside the SwiftUI content.
@MainActor
final class MenuBarPresentation: ObservableObject {
    @Published var shown = false
    /// The card's frame in the hosting view's coordinates (top-left origin), to tell clicks on the card from clicks on
    /// the transparent margin around it.
    var cardFrame: CGRect = .zero
    /// Called with the card's laid-out height (the target of its spring, not a mid-animation frame), so the window
    /// can hug it.
    var onCardHeight: ((CGFloat) -> Void)?
}

/// The borderless, transparent panel that holds the glass card under the status item.
///
/// The window hugs the card (StatusItemController sizes it from the card's height, top-anchored): it grows at once
/// when the card is about to grow and shrinks once the card has finished shrinking, while the card itself animates
/// its height with SwiftUI springs (120 Hz on ProMotion), so a size change is never a window-frame jump. Clicks on
/// the transparent margin close it like a menu.
final class MenuBarPanel: NSPanel {
    var onCancel: (() -> Void)?
    var onKeyEquivalent: ((NSEvent) -> Bool)?

    init(contentView: NSView, size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false // the glass draws its own
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = false
        self.contentView = contentView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyEquivalent?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// The panel's SwiftUI root: the card, top-anchored, with its open/close morph (it grows down from the menu bar
/// with a little scale and blur; Reduce Motion: a fade).
struct MenuBarRoot: View {
    @ObservedObject var viewModel: ShowTellViewModel
    @ObservedObject var presentation: MenuBarPresentation
    var actions: MenuBarActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = presentation.shown
        MenuBarView(viewModel: viewModel, actions: actions, shown: shown)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { presentation.cardFrame = $0 }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { presentation.onCardHeight?($0) }
            .scaleEffect(shown || reduceMotion ? 1 : 0.94, anchor: .top)
            .offset(y: shown || reduceMotion ? 0 : -6)
            .blur(radius: shown || reduceMotion ? 0 : 6)
            .opacity(shown ? 1 : 0)
            .padding(MenuBarMetrics.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// An `NSHostingView` that never takes the mouse: the status item button underneath gets every click.
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
}
