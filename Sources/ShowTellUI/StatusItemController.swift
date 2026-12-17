import AppKit
import Combine
import ShowTellCore
import SwiftUI

/// The menu-bar item and its panel.
///
/// The button shows the live `LoopGlyph` (MenuBarStatusIcon.swift), which morphs with `viewModel.visualState`; it is
/// one colour like a template image and turns its centre red only while recording. Clicking it opens a Liquid Glass
/// panel (MenuBarView.swift) under the item: a borderless panel that closes on a click elsewhere, Esc, or when it
/// loses key, like a menu.
@MainActor
public final class StatusItemController: NSObject {
    private let viewModel: ShowTellViewModel
    private let statusItem: NSStatusItem
    private let presentation = MenuBarPresentation()
    private var panel: MenuBarPanel!
    private var hosting: NSHostingView<MenuBarRoot>!
    private var cancellables: Set<AnyCancellable> = []
    private var monitors: [Any] = []
    private var isOpen = false
    /// When the panel last closed because it lost key: a click on the status item that caused it must not reopen it.
    private var closedAt: Date = .distantPast
    private var lastLabel = ""
    /// The card's latest laid-out height; the window is this plus the margins.
    private var cardHeight: CGFloat = 420
    private var shrinkWork: DispatchWorkItem?

    /// Opens the Settings window. When nil, "Settings…" calls `viewModel.showSettings(nil)`.
    public var openSettings: (() -> Void)?

    /// Creates the status item and shows it in the menu bar.
    public init(viewModel: ShowTellViewModel) {
        self.viewModel = viewModel
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.image = nil
            let icon = PassthroughHostingView(rootView: MenuBarStatusIcon(viewModel: viewModel))
            icon.sizingOptions = []
            icon.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(icon)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                icon.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                icon.topAnchor.constraint(equalTo: button.topAnchor),
                icon.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            ])
        }
        updateLabel()

        let actions = MenuBarActions(close: { [weak self] in self?.closePopover() },
                                     openSettings: { [weak self] in self?.showSettings() },
                                     showMore: { [weak self] frame in self?.showMoreMenu(at: frame) })
        let root = MenuBarRoot(viewModel: viewModel, presentation: presentation, actions: actions)
        hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        let size = windowSize(forCard: cardHeight)
        hosting.frame = NSRect(origin: .zero, size: size)
        panel = MenuBarPanel(contentView: hosting, size: size)
        presentation.onCardHeight = { [weak self] height in self?.cardHeightChanged(height) }
        panel.onCancel = { [weak self] in self?.closePopover() }
        panel.onKeyEquivalent = { [weak self] event in self?.handleKeyEquivalent(event) ?? false }

        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: panel)
            .sink { [weak self] _ in
                guard let self, self.isOpen else { return }
                self.closedAt = .now
                self.closePopover()
            }
            .store(in: &cancellables)

        // The button's VoiceOver label and tooltip follow the state.
        viewModel.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateLabel() }
            .store(in: &cancellables)
    }

    /// Opens the panel under the status item.
    public func showPopover() {
        guard let button = statusItem.button, let buttonWindow = button.window, !isOpen else { return }
        isOpen = true
        position(below: buttonWindow.frame, screen: buttonWindow.screen)
        presentation.shown = false
        // No NSApp.activate(): the panel is non-activating and can become key on its own, so the app in front stays
        // active and gets its keys back the moment the panel closes, like a real menu.
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(hosting)
        button.highlight(true)
        // Next turn: the hidden pose has been drawn once (the first open of a deferred panel has never rendered), so
        // the entrance animates from it instead of popping in.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen else { return }
            withMotion(.smooth) { self.presentation.shown = true }
        }
        installMonitors()
    }

    /// Closes the panel.
    public func closePopover() {
        guard isOpen else { return }
        isOpen = false
        removeMonitors()
        statusItem.button?.highlight(false)
        withAnimation(MotionToken.exit.animation(reduceMotion: Motion.prefersReducedMotion)) {
            presentation.shown = false
        } completion: { [weak self] in
            guard let self, !self.isOpen else { return }
            self.panel.orderOut(nil)
        }
    }

    /// Removes the item from the menu bar.
    public func remove() {
        closePopover()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    @objc private func togglePanel(_ sender: Any?) {
        if isOpen { closePopover(); return }
        // The mouse-down on this button made the panel resign key a moment ago: that click meant "close".
        if Date.now.timeIntervalSince(closedAt) < 0.25 { return }
        showPopover()
    }

    private func showSettings() {
        if let openSettings { openSettings() } else { viewModel.showSettings(nil) }
    }

    // MARK: - Placement and size

    private func windowSize(forCard height: CGFloat) -> NSSize {
        NSSize(width: MenuBarMetrics.cardWidth + 2 * MenuBarMetrics.margin,
               height: ceil(height) + 2 * MenuBarMetrics.margin)
    }

    /// The window hugs the card, top-anchored. Growing happens at once (the card then springs open inside the room);
    /// shrinking waits until the card's own `smooth` spring has settled, so the glass is never clipped mid-animation.
    /// The window is transparent, so its frame changes are invisible: all visible motion is the card's, at 120 Hz.
    private func cardHeightChanged(_ height: CGFloat) {
        guard height > 1, abs(height - cardHeight) > 0.5 || panel.frame.height != windowSize(forCard: height).height
        else { return }
        cardHeight = height
        shrinkWork?.cancel()
        shrinkWork = nil
        let target = windowSize(forCard: height)
        if target.height >= panel.frame.height || !isOpen {
            resizePanel(to: target)
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.resizePanel(to: self.windowSize(forCard: self.cardHeight))
            }
            shrinkWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
    }

    private func resizePanel(to size: NSSize) {
        var frame = panel.frame
        guard frame.size != size else { return }
        let top = frame.maxY
        frame.size = size
        frame.origin.y = top - size.height
        panel.setFrame(frame, display: true)
    }

    /// Puts the card's top edge just under the menu bar, centred on the item and kept on screen.
    private func position(below itemFrame: NSRect, screen: NSScreen?) {
        let size = windowSize(forCard: cardHeight)
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let gap: CGFloat = 5
        var x = itemFrame.midX - size.width / 2
        let edge: CGFloat = 6 - MenuBarMetrics.margin
        x = min(max(x, visible.minX + edge), visible.maxX - size.width - edge)
        let top = min(itemFrame.minY, visible.maxY) - gap + MenuBarMetrics.margin
        panel.setFrame(NSRect(x: x, y: top - size.height, width: size.width, height: size.height), display: false)
    }

    // MARK: - More menu

    /// The ellipsis button's menu: Settings and Quit, plus Claude sign-in, the Claude Code tools (MCP) and the setup
    /// checklist ONLY while they need action (signed out or on an API key, MCP missing or stale, setup unfinished).
    /// Finished setup is not shown here: Settings has it. A real `NSMenu`, popped up under the button (frame in the
    /// hosting view's top-left coordinates).
    private func showMoreMenu(at frame: CGRect) {
        let menu = NSMenu()
        menu.autoenablesItems = false

        switch viewModel.claudeStatus {
        case .unknown, .signedIn: break
        case .cliMissing:
            menu.addItem(ClosureMenuItem(title: "Claude Code not found", enabled: false))
            menu.addItem(ClosureMenuItem(title: "Check Again") { [weak self] in self?.viewModel.refreshClaude() })
        case .signedOut:
            menu.addItem(ClosureMenuItem(title: viewModel.claudeAuthNote == nil ? "Signed out of Claude"
                                                                                 : "Claude Code is using an API key",
                                         enabled: false))
            menu.addItem(ClosureMenuItem(title: "Sign In with Claude…") { [weak self] in
                self?.closePopover(); self?.viewModel.signIn()
            })
        }
        if viewModel.mcpNeedsAction {
            menu.addItem(ClosureMenuItem(title: viewModel.mcpStale ? "Reconnect Claude Code Tools"
                                                                    : "Connect Claude Code Tools") { [weak self] in
                self?.viewModel.installMCP()
            })
        }
        if !viewModel.setupComplete || viewModel.mcpNeedsAction {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(ClosureMenuItem(title: "Setup Checklist…") { [weak self] in
                self?.closePopover(); self?.viewModel.showOnboarding()
            })
        }
        menu.addItem(ClosureMenuItem(title: "Settings…", key: ",") { [weak self] in
            self?.closePopover(); self?.showSettings()
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Quit Show & Tell", key: "q") { [weak self] in
            self?.closePopover(); self?.viewModel.quit()
        })

        // SwiftUI's global space here is the hosting view's top-left space.
        var p = NSPoint(x: frame.minX, y: frame.maxY + 4)
        if !hosting.isFlipped { p.y = hosting.bounds.height - p.y }
        menu.popUp(positioning: nil, at: p, in: hosting)
    }

    // MARK: - Clicks elsewhere and keys

    private func installMonitors() {
        removeMonitors()
        // Clicks in other apps (no permission needed for mouse events).
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
                                                         handler: { [weak self] _ in
                                                             MainActor.assumeIsolated { self?.closePopover() }
                                                         }) {
            monitors.append(global)
        }
        // Clicks on the panel's transparent margin, outside the card.
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            // Local monitors run on the main thread.
            nonisolated(unsafe) let event = event
            let swallow = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.window === self.panel else { return false }
                var p = self.hosting.convert(event.locationInWindow, from: nil)
                if !self.hosting.isFlipped { p.y = self.hosting.bounds.height - p.y }
                guard !self.presentation.cardFrame.insetBy(dx: -2, dy: -2).contains(p) else { return false }
                self.closePopover()
                return true
            }
            return swallow ? nil : event
        }) {
            monitors.append(local)
        }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    /// ⌘, opens Settings and ⌘Q quits while the panel is key (the panel has no menu of its own).
    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return false }
        switch event.charactersIgnoringModifiers {
        case ",": closePopover(); showSettings(); return true
        case "q": closePopover(); viewModel.quit(); return true
        default: return false
        }
    }

    // MARK: - Accessibility

    private func updateLabel() {
        let label = viewModel.visualState.accessibilityLabel
        guard label != lastLabel, let button = statusItem.button else { return }
        lastLabel = label
        button.setAccessibilityLabel(label)
        button.toolTip = label
    }
}

/// An `NSMenuItem` that runs a closure.
private final class ClosureMenuItem: NSMenuItem {
    private let handler: (() -> Void)?

    init(title: String, key: String = "", enabled: Bool = true, handler: (() -> Void)? = nil) {
        self.handler = handler
        super.init(title: title, action: handler == nil ? nil : #selector(run), keyEquivalent: key)
        target = self
        isEnabled = enabled && handler != nil
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler?() }
}
