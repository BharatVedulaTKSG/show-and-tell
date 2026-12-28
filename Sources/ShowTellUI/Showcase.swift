import AppKit
import ScreenCaptureKit
import ShowTellCore
import SwiftUI

/// README screenshots: opens the real windows (menu bar panel, review panel, Settings) on demo data over a plain
/// backdrop, and captures only this app's own windows with ScreenCaptureKit, in light and dark.
///
/// Run with `SHOW_AND_TELL_SHOWCASE=<output folder>` (and `SHOW_AND_TELL_HOME` pointed somewhere disposable). The app
/// quits when done. Needs Screen Recording, which the app already has.
@MainActor
public enum Showcase {
    public static func run(to output: URL) {
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        Task { @MainActor in
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                NSApp.appearance = NSAppearance(named: appearance)
                let suffix = appearance == .aqua ? "light" : "dark"
                await shoot(output, "menu-\(suffix)", showMenu)
                await shoot(output, "review-\(suffix)", showReview)
                await shoot(output, "settings-\(suffix)", showSettings)
            }
            NSApp.terminate(nil)
        }
    }

    // MARK: Shots

    private static var keep: [AnyObject] = []

    private static func shoot(_ folder: URL, _ name: String, _ show: () -> NSWindow) async {
        let screen = NSScreen.main!
        let backdrop = makeBackdrop(screen.frame)
        backdrop.orderFront(nil)
        let window = show()
        NSApp.activate()
        try? await Task.sleep(nanoseconds: 1_600_000_000)
        let margin: CGFloat = 36
        let rect = window.frame.insetBy(dx: -margin, dy: -margin)
        await capture(rect: rect, screen: screen, to: folder.appendingPathComponent(name + ".png"))
        window.orderOut(nil)
        backdrop.orderOut(nil)
        keep.removeAll()
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    private static func capture(rect: NSRect, screen: NSScreen, to file: URL) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let pid = ProcessInfo.processInfo.processIdentifier
            let ours = content.windows.filter { $0.owningApplication?.processID == pid }
            guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) ?? content.displays.first
            else { return }
            let filter = SCContentFilter(display: display, including: ours)
            let config = SCStreamConfiguration()
            // Display points, top-left origin.
            let top = screen.frame.maxY - rect.maxY
            config.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: top, width: rect.width, height: rect.height)
            let scale = screen.backingScaleFactor
            config.width = Int(rect.width * scale)
            config.height = Int(rect.height * scale)
            config.showsCursor = false
            config.captureResolution = .best
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try data?.write(to: file)
            print("[Show & Tell] showcase wrote \(file.lastPathComponent)")
        } catch {
            print("[Show & Tell] showcase capture failed: \(error.localizedDescription)")
        }
    }

    private static func makeBackdrop(_ frame: NSRect) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .normal
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Backdrop())
        keep.append(window)
        return window
    }

    private struct Backdrop: View {
        @Environment(\.colorScheme) private var scheme
        var body: some View {
            LinearGradient(colors: scheme == .dark
                           ? [Color(red: 0.09, green: 0.11, blue: 0.19), Color(red: 0.19, green: 0.11, blue: 0.19)]
                           : [Color(red: 0.80, green: 0.87, blue: 0.97), Color(red: 0.96, green: 0.86, blue: 0.87)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private static func centre(_ window: NSWindow) {
        let visible = NSScreen.main!.visibleFrame
        window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2, y: visible.midY - window.frame.height / 2))
    }

    private static func showMenu() -> NSWindow {
        let vm = demoModel()
        let host = NSHostingView(rootView: MenuBarView(viewModel: vm, actions: MenuBarActions()))
        let size = host.fittingSize
        let panel = MenuBarPanel(contentView: host, size: size)
        panel.setContentSize(size)
        centre(panel)
        panel.orderFrontRegardless()
        keep.append(panel); keep.append(vm)
        return panel
    }

    private static func showReview() -> NSWindow {
        let vm = demoModel()
        vm.mode = .reviewing
        vm.session = demoSession()
        vm.sessionFolder = demoFolder()
        let controller = ReviewPanelController(viewModel: vm)
        controller.show()
        keep.append(controller); keep.append(vm)
        let window = NSApp.windows.last { $0.isVisible && $0 is ReviewPanel }!
        centre(window)
        return window
    }

    private static func showSettings() -> NSWindow {
        let vm = demoModel()
        let settings = SettingsModel()
        settings.pane = .general
        settings.sessionsFolder = URL(fileURLWithPath: "/Users/you/Library/Application Support/Show & Tell/sessions")
        let controller = SettingsWindowController(viewModel: vm, settings: settings)
        controller.show(pane: .general)
        keep.append(controller); keep.append(vm); keep.append(settings)
        let window = NSApp.windows.last { $0.isVisible && $0.title == settings.pane.title }!
        window.setContentSize(NSSize(width: 760, height: min(1000, NSScreen.main!.visibleFrame.height - 120)))
        centre(window)
        return window
    }

    // MARK: Demo data

    static func demoModel() -> ShowTellViewModel {
        let vm = ShowTellViewModel()
        vm.permissions = .init(accessibility: true, screenRecording: true, microphone: true)
        vm.speechModel = .ready
        vm.claudeStatus = .signedIn(label: "you@example.com · Max")
        vm.mcpInstalled = true
        vm.projectFolder = URL(fileURLWithPath: "/Users/you/Code/acme-web")
        let now = Date.now
        var a = Session(id: "2026-12-17_10-41-05", kind: .session, startedAt: now.addingTimeInterval(-1800))
        a.ask = "The login button jumps when the error appears. Make it stay put."
        a.moments = demoSession().moments
        var b = Session(id: "2026-12-16_18-02-11", kind: .quickShot, startedAt: now.addingTimeInterval(-86400))
        b.ask = "Why does the chart legend overlap the axis labels on narrow windows?"
        b.moments = [demoSession().moments[0]]
        var c = Session(id: "2026-12-14_09-12-44", kind: .session, startedAt: now.addingTimeInterval(-3 * 86400))
        c.ask = "Tighten the spacing in the pricing table."
        c.moments = Array(demoSession().moments.prefix(2))
        vm.recentSessions = [a, b, c]
        return vm
    }

    static func demoSession() -> Session {
        var s = Session(id: "2026-12-17_10-41-05", kind: .session, startedAt: .now.addingTimeInterval(-60))
        s.duration = 24
        s.ask = "Keep the button from jumping when the error shows, and make the copy shorter."
        let display = STRect(x: 0, y: 0, width: 1440, height: 900)
        let app = STApp(name: "Safari", bundleId: "com.apple.Safari")
        let texts = [
            (1, 1.2, 6.8, "When this error shows up, the whole form jumps down."),
            (2, 8.0, 14.5, "This button should stay exactly where it is."),
            (3, 16.0, 22.0, "And these two lines are way too wordy. Make them one short sentence."),
        ]
        s.moments = texts.map { id, start, end, _ in
            Moment(id: id, start: start, end: end, kind: .trail, point: STPoint(x: 700, y: 400), display: display, app: app,
                   windowTitle: "Sign in · Acme", screenshot: "moment-\(id).jpg")
        }
        s.phrases = texts.map { id, start, end, text in
            let words = text.split(separator: " ").enumerated().map { i, w in
                Word(text: String(w), start: start + Double(i) * 0.4, end: start + Double(i) * 0.4 + 0.3)
            }
            return Phrase(id: id, start: start, end: end, text: text, words: words, momentId: id)
        }
        return s
    }

    /// A folder with the three moment screenshots: a made-up sign-in page with a trail on each.
    static func demoFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("show-and-tell-showcase")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for id in 1...3 {
            let renderer = ImageRenderer(content: MockPage(highlight: id).environment(\.colorScheme, .light))
            renderer.scale = 2
            if let image = renderer.cgImage,
               let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.9]) {
                try? data.write(to: folder.appendingPathComponent("moment-\(id).jpg"))
            }
        }
        return folder
    }

    private struct MockPage: View {
        let highlight: Int
        var body: some View {
            ZStack {
                Color(red: 0.96, green: 0.96, blue: 0.97)
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 6).fill(Color.indigo).frame(width: 24, height: 24)
                        Text("Acme").font(.system(size: 18, weight: .bold))
                    }
                    Text("Sign in to your account").font(.system(size: 22, weight: .semibold))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("We couldn't find an account with that email address.")
                        Text("Please check the address or create a new account to continue.")
                    }
                    .font(.system(size: 13)).foregroundStyle(Color.red)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    field("Email", "dana@acme.co")
                    field("Password", "••••••••••")
                    Text("Sign in").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(Color.indigo, in: RoundedRectangle(cornerRadius: 9))
                }
                .padding(28).frame(width: 420)
                .background(.white, in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.08), radius: 20, y: 8)
                Trail(highlight: highlight)
            }
            .frame(width: 960, height: 600)
        }

        func field(_ label: String, _ value: String) -> some View {
            VStack(alignment: .leading, spacing: 5) {
                Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Text(value).font(.system(size: 14)).padding(.horizontal, 10).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.gray.opacity(0.35)))
            }
        }
    }

    /// A hand-drawn-looking loop around the thing pointed at.
    private struct Trail: View {
        let highlight: Int
        var body: some View {
            let (centre, size): (CGPoint, CGSize) = switch highlight {
            case 1: (CGPoint(x: 490, y: 243), CGSize(width: 262, height: 50))
            case 2: (CGPoint(x: 480, y: 424), CGSize(width: 245, height: 40))
            default: (CGPoint(x: 470, y: 196), CGSize(width: 235, height: 46))
            }
            Path { p in
                let steps = 90
                for i in 0...steps {
                    let progress = Double(i) / Double(steps)
                    let t: Double = progress * 2.15 * .pi
                    let wobble: Double = 1 + 0.06 * sin(t * 3)
                    let dx: Double = wobble * cos(t), dy: Double = wobble * sin(t)
                    let pt = CGPoint(x: centre.x + size.width * dx - 30 * progress, y: centre.y + size.height * dy)
                    i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                }
            }
            .stroke(LinearGradient(colors: [Color(red: 1, green: 0.55, blue: 0.2), Color(red: 1, green: 0.3, blue: 0.35)],
                                   startPoint: .leading, endPoint: .trailing),
                    style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            .shadow(color: Color.orange.opacity(0.35), radius: 6)
        }
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
}
