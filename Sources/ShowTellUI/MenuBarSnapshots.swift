#if DEBUG
import AppKit
import ShowTellCore
import SwiftUI

/// Offscreen renders of the menu bar panel and icon in every state (DEBUG). `renderAll(to:)` writes PNGs; glass is
/// drawn by the snapshot stand-in (ImageRenderer can't draw Liquid Glass or controls).
@MainActor
public enum MenuBarSnapshots {
    /// A view model in a named state, filled with plausible data.
    public static func viewModel(_ name: String) -> ShowTellViewModel {
        let vm = ShowTellViewModel()
        vm.permissions = .init(accessibility: true, screenRecording: true, microphone: true)
        vm.speechModel = .ready
        vm.claudeStatus = .signedIn(label: "dana@example.com · Max")
        vm.mcpInstalled = true
        vm.recentSessions = sampleSessions()
        let session = vm.recentSessions.first
        switch name {
        case "idle": break
        case "needsSetup":
            vm.permissions = .init(accessibility: true, screenRecording: false, microphone: false)
            vm.permissionsAsked = [.screenRecording]
            vm.speechModel = .downloading(progress: 0.42)
            vm.claudeStatus = .signedOut
            vm.mcpInstalled = false
            vm.recentSessions = []
        case "signedOut":
            vm.claudeStatus = .signedOut
        case "mcp":
            vm.mcpInstalled = false
        case "mcpStale":
            vm.mcpInstalled = false; vm.mcpStale = true
        case "apiKey":
            vm.claudeStatus = .signedOut
            vm.claudeAuthNote = "Claude Code is using an API key; sign in with Claude instead"
        case "downloading":
            vm.speechModel = .downloading(progress: 0.42)
        case "empty":
            vm.recentSessions = []
        case "armed":
            vm.mode = .quickShot; vm.holdActive = true; vm.micLevel = 0.6
        case "quickShot":
            vm.mode = .quickShot
        case "recording":
            vm.mode = .recording(started: .now.addingTimeInterval(-42), moments: 3); vm.micLevel = 0.55
        case "recording-transcribing":
            vm.mode = .recording(started: .now.addingTimeInterval(-125), moments: 7); vm.transcribingCount = 2
        case "recording-long":
            vm.mode = .recording(started: .now.addingTimeInterval(-3725), moments: 128); vm.transcribingCount = 2
        case "finishing":
            vm.isFinishing = true
        case "reviewing":
            vm.mode = .reviewing; vm.session = session
        case "sending":
            vm.mode = .sending; vm.session = session; vm.claudeBusy = true
            vm.run = .running(text: "", tools: ["Read Sources/App/LoginView.swift and the session"])
        case "done":
            vm.mode = .reviewing; vm.session = session; vm.run = .finished(text: "Done", isError: false, cost: 0.04)
        case "failed":
            vm.mode = .reviewing; vm.session = session; vm.run = .failed(message: "claude exited with status 1")
        default: break
        }
        return vm
    }

    public static let stateNames = ["idle", "needsSetup", "signedOut", "apiKey", "mcp", "mcpStale", "downloading", "empty", "armed",
                                    "quickShot", "recording", "recording-transcribing", "recording-long", "finishing",
                                    "reviewing", "sending", "done", "failed"]

    static func sampleSessions() -> [Session] {
        let now = Date.now
        var a = Session(id: "2026-12-17_10-41-05", kind: .session, startedAt: now.addingTimeInterval(-1800))
        a.ask = "The login button jumps when the error appears. Make it stay put."
        a.moments = (1...4).map { sampleMoment($0) }
        var b = Session(id: "2026-12-16_18-02-11", kind: .quickShot, startedAt: now.addingTimeInterval(-86400))
        b.ask = "Why is this chart's legend overlapping the axis labels on narrow windows?"
        b.moments = [sampleMoment(1)]
        var c = Session(id: "2026-12-14_09-12-44", kind: .session, startedAt: now.addingTimeInterval(-3 * 86400))
        c.moments = (1...2).map { sampleMoment($0) }
        return [a, b, c]
    }

    static func sampleMoment(_ id: Int) -> Moment {
        Moment(id: id, start: Double(id), end: Double(id) + 1, kind: .spot, point: STPoint(x: 10, y: 10), path: [],
               display: STRect(x: 0, y: 0, width: 1440, height: 900))
    }

    /// A quiet desktop to sit on, like the reference screenshots.
    struct Desktop: View {
        let scheme: ColorScheme
        var body: some View {
            LinearGradient(colors: scheme == .dark
                           ? [Color(red: 0.10, green: 0.13, blue: 0.22), Color(red: 0.20, green: 0.12, blue: 0.20)]
                           : [Color(red: 0.80, green: 0.86, blue: 0.95), Color(red: 0.93, green: 0.85, blue: 0.86)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    static func panel(_ name: String, scheme: ColorScheme = .light) -> some View {
        MenuBarView(viewModel: viewModel(name), actions: MenuBarActions())
            .padding(24)
            .background(Desktop(scheme: scheme))
    }

    /// Writes every state, light and dark, plus the menu bar icon strip.
    public static func renderAll(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in stateNames {
            write(panel(name, scheme: .light), "menubar-\(name)-light", scheme: .light, to: folder)
            write(panel(name, scheme: .dark), "menubar-\(name)-dark", scheme: .dark, to: folder)
        }
        // Contact sheets: every state side by side, per scheme, to compare against the reference at a glance.
        for scheme in [ColorScheme.light, .dark] {
            let rows = stride(from: 0, to: stateNames.count, by: 4).map { Array(stateNames[$0..<min($0 + 4, stateNames.count)]) }
            let sheet = VStack(alignment: .leading, spacing: 0) {
                ForEach(rows, id: \.self) { row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(row, id: \.self) { name in
                            VStack(spacing: 0) {
                                MenuBarView(viewModel: viewModel(name), actions: MenuBarActions()).padding(20)
                                Text(name).font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
                            }
                        }
                    }
                }
            }
            .background(Desktop(scheme: scheme))
            write(sheet, "menubar-sheet-\(scheme == .dark ? "dark" : "light")", scheme: scheme, to: folder, scale: 1)
        }
        // The icon at menu bar size in each state, on light and dark bars (scaled up to inspect).
        for scheme in [ColorScheme.light, .dark] {
            let strip = HStack(spacing: 14) {
                ForEach(stateNames, id: \.self) { name in
                    VStack(spacing: 4) {
                        frozenIcon(viewModel(name).visualState).frame(width: 17, height: 17).frame(width: 30, height: 24)
                        Text(name).font(.system(size: 6)).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.93))
            write(strip, "menubar-icons-\(scheme == .dark ? "dark" : "light")", scheme: scheme, to: folder, scale: 4)
        }
    }

    static func frozenIcon(_ state: AppVisualState) -> LoopGlyph {
        var glyph = LoopGlyph(state: state, style: state.kind == .recording ? .color : .template, level: 0.5)
        glyph.frozen = true
        return glyph
    }

    static func write<V: View>(_ view: V, _ name: String, scheme: ColorScheme, to folder: URL, scale: CGFloat = 2) {
        let renderer = ImageRenderer(content: view
            .environment(\.colorScheme, scheme)
            .environment(\.motionSnapshotMode, true))
        renderer.scale = scale
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            print("render failed: \(name)"); return
        }
        try? data.write(to: folder.appendingPathComponent(name + ".png"))
    }
}
#endif
