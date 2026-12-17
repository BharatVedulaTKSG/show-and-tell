import AppKit
import Combine
import SwiftUI

/// The Settings window: a standard macOS 26 window (unified toolbar, Liquid Glass sidebar) hosting `SettingsView`.
/// One instance; `show(pane:)` brings it forward (the app is an accessory app, so it activates itself first).
@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let viewModel: ShowTellViewModel
    private let settings: SettingsModel
    private var window: NSWindow?
    private var paneTitle: AnyCancellable?

    /// Called when the window closes (e.g. to stop refreshing things only the window shows).
    public var onClose: () -> Void = {}

    public init(viewModel: ShowTellViewModel, settings: SettingsModel) {
        self.viewModel = viewModel
        self.settings = settings
        super.init()
    }

    public var isVisible: Bool { window?.isVisible ?? false }

    /// Shows the window, on `pane` when given.
    public func show(pane: SettingsPane? = nil) {
        if let pane { settings.pane = pane }
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    public func close() {
        window?.performClose(nil)
    }

    private func makeWindow() -> NSWindow {
        let host = NSHostingController(rootView: SettingsView(viewModel: viewModel, settings: settings))
        host.sceneBridgingOptions = [.toolbars]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.title = settings.pane.title
        window.setContentSize(NSSize(width: 720, height: 540))
        window.contentMinSize = NSSize(width: 660, height: 460)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.tabbingMode = .disallowed
        // Where the person left it last time (across launches); centred only the very first time.
        if !window.setFrameUsingName("ShowTellSettings") { window.center() }
        window.setFrameAutosaveName("ShowTellSettings")
        window.delegate = self
        // The title follows the pane, like System Settings.
        paneTitle = settings.$pane.sink { [weak window] pane in window?.title = pane.title }
        return window
    }

    public func windowWillClose(_ notification: Notification) {
        onClose()
    }
}
