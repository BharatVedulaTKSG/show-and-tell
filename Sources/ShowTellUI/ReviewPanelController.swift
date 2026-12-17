import AppKit
import ShowTellCore
import SwiftUI

/// The review panel: one calm column with the session's moments (the selected screenshot large, what was said under
/// it), a composer to type the ask, and the `claude -p` run with its streamed reply (see `ReviewView`).
///
/// The panel never scrolls (docs/ARCHITECTURE.md, "Review panel: no scrolling"): its height follows the content's
/// ideal height (`ReviewSizer`), clamped to the screen's visible height, top edge fixed. Only the width can be dragged;
/// the hero screenshot shrinks to fit when the screen is short, and only Claude's reply region scrolls. Height changes
/// follow the `smooth` spring at the display's refresh (`MotionDisplayLink`); Reduce Motion sets them at once.
///
/// It is a floating, resizable, non-activating panel that becomes key when shown. Show & Tell is an LSUIElement app
/// and the panel usually opens from a global shortcut while another app is in front; macOS 14+ may refuse
/// `NSApp.activate()` then (cooperative activation). A non-activating panel takes the keyboard focus either way, so
/// typing the ask lands in the panel and not in the app behind it.
@MainActor
public final class ReviewPanelController: NSObject, NSWindowDelegate {
    private let viewModel: ShowTellViewModel
    private var panel: ReviewPanel?
    private let sizer = ReviewSizer()
    /// The window height the content wants (clamped to the screen), and the spring that follows it.
    private var targetHeight: CGFloat = 0
    private var recentTargets: [(height: CGFloat, time: CFTimeInterval)] = []
    private var springHeight: CGFloat = 0
    private var springVelocity: CGFloat = 0
    private var link: MotionDisplayLink?

    /// Whether the panel is on screen.
    public var isVisible: Bool { panel?.isVisible ?? false }

    /// The panel's window number, so screenshots can exclude it (0 before the first `show()`).
    public var windowNumber: Int { panel?.windowNumber ?? 0 }

    public init(viewModel: ShowTellViewModel) {
        self.viewModel = viewModel
        super.init()
    }

    /// Shows the panel on `viewModel.session`, activates the app and puts the keyboard focus in it.
    public func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // Lay out before ordering front, so the panel opens at its content's height instead of snapping to it.
        panel.contentView?.layoutSubtreeIfNeeded()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    /// Hides the panel without calling `reviewClosed`.
    public func hide() {
        panel?.orderOut(nil)
    }

    /// One calm column. The height is a first guess: the content sets it (`idealHeightChanged`).
    static let defaultSize = NSSize(width: 680, height: 720)
    /// The shortest the panel gets (header, a small hero and the composer).
    static let minHeight: CGFloat = 320
    private static let frameName = "ShowTellReviewPanel.column"

    private func makePanel() -> ReviewPanel {
        let panel = ReviewPanel(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                                styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.title = "Show & Tell"
        // The header says what this is; the title bar carries only the window buttons.
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.minSize = NSSize(width: 520, height: Self.minHeight)
        // The system's document-window zoom when it opens, so it grows in as the recording pill dissolves above it.
        // Reduce Motion: the system already turns it into a fade.
        panel.animationBehavior = .documentWindow
        panel.delegate = self
        let host = NSHostingController(rootView: ReviewView(viewModel: viewModel, sizer: sizer))
        // The window's size is ours (width: the person; height: `idealHeightChanged`), not the hosting view's.
        host.sizingOptions = []
        panel.contentViewController = host
        panel.setContentSize(Self.defaultSize)
        // Where the person left it last time (across launches); centred only the very first time. (A new name for the
        // one-column layout, so a frame saved for the old, wider panel doesn't carry over.)
        if !panel.setFrameUsingName(Self.frameName) { panel.center() }
        panel.setFrameAutosaveName(Self.frameName)
        sizer.onIdealHeight = { [weak self] in self?.idealHeightChanged($0) }
        return panel
    }

    public func windowWillClose(_ notification: Notification) {
        viewModel.reviewClosed()
    }

    /// Only the width follows the pointer; the height belongs to the content.
    public func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(width: frameSize.width, height: sender.frame.height)
    }

    // MARK: - Height follows the content

    private func idealHeightChanged(_ ideal: CGFloat) {
        guard let panel else { return }
        let visible = visibleFrame(of: panel)
        var target = min(max(ideal.rounded(.up), Self.minHeight), visible.height)
        // Flip-flop guard: content whose height depends on the window's (a hero scaled to fit) can ask for A, then B,
        // then A again. When a request comes back to a height asked for moments ago, settle on the larger one.
        let now = CACurrentMediaTime()
        recentTargets.removeAll { now - $0.time > 0.6 }
        if recentTargets.contains(where: { abs($0.height - target) <= 0.5 }), recentTargets.count >= 2 {
            target = max(target, recentTargets.map(\.height).max() ?? target)
            if abs(target - targetHeight) <= 0.5 { return }
        }
        recentTargets.append((target, now))
        guard abs(target - targetHeight) > 0.5 || abs(panel.frame.height - target) > 0.5 else { return }
        targetHeight = target
        if !panel.isVisible || panel.inLiveResize || Motion.prefersReducedMotion {
            link?.isPaused = true
            springVelocity = 0
            setHeight(target)
            return
        }
        if link?.isPaused ?? true {
            springHeight = panel.frame.height
            springVelocity = 0
        }
        if link == nil, let view = panel.contentView {
            link = MotionDisplayLink(view: view) { [weak self] dt in self?.step(dt) }
        }
        link?.isPaused = false
    }

    /// One frame of the `smooth` spring (critically damped, so the window never overshoots).
    private func step(_ dt: CFTimeInterval) {
        let omega = 2 * Double.pi / MotionToken.smooth.response
        let zeta = MotionToken.smooth.damping
        let steps = max(1, Int((dt / (1.0 / 240)).rounded(.up)))
        let h = dt / Double(steps)
        var x = Double(springHeight), v = Double(springVelocity)
        let target = Double(targetHeight)
        for _ in 0..<steps {
            let a = -omega * omega * (x - target) - 2 * zeta * omega * v
            v += a * h
            x += v * h
        }
        springHeight = CGFloat(x)
        springVelocity = CGFloat(v)
        if abs(x - target) < 0.5, abs(v) < 4 {
            springHeight = targetHeight
            springVelocity = 0
            link?.isPaused = true
        }
        setHeight(springHeight.rounded())
    }

    /// Top edge fixed; kept inside the screen's visible frame.
    private func setHeight(_ height: CGFloat) {
        guard let panel else { return }
        var frame = panel.frame
        guard abs(frame.height - height) > 0.25 else { return }
        let visible = visibleFrame(of: panel)
        let top = min(frame.maxY, visible.maxY)
        frame.size.height = height
        frame.origin.y = max(top - height, visible.minY)
        panel.setFrame(frame, display: true)
    }

    private func visibleFrame(of panel: NSWindow) -> NSRect {
        (panel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }
}

/// A panel that can become key and main so its text fields take typing.
final class ReviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Esc closes the panel (when no field consumed it).
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}
