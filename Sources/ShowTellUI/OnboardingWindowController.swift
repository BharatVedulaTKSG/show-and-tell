import AppKit
import ShowTellCore
import SwiftUI

/// The setup checklist: permissions, the Parakeet model, Claude Code sign-in, the MCP connection, and how to use it.
@MainActor
public final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let viewModel: ShowTellViewModel
    private var window: NSWindow?

    /// Called when the person closes the window (e.g. to re-check permissions or stop polling).
    public var onClose: () -> Void = {}

    /// Whether the window is on screen.
    public var isVisible: Bool { window?.isVisible ?? false }

    public init(viewModel: ShowTellViewModel) {
        self.viewModel = viewModel
        super.init()
    }

    /// Shows the checklist and activates the app.
    public func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate()
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    /// Closes the window.
    public func close() {
        window?.close()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Set Up Show & Tell"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: OnboardingView(viewModel: viewModel) { [weak self] in
            self?.close()
        })
        return window
    }

    public func windowWillClose(_ notification: Notification) {
        onClose()
    }
}

/// The setup checklist. Rows morph live from "needed" to "granted ✓" as the app's permission poll, the model download
/// and the sign-in check report in; the Parakeet download shows a progress ring; when everything required is done the
/// header's mark closes into a check and it says "You're set".
struct OnboardingView: View {
    @ObservedObject var viewModel: ShowTellViewModel
    /// Closes the window ("Done" in the finished state).
    var onDone: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                section("Permissions") {
                    ForEach(ShowTellViewModel.PermissionKind.allCases, id: \.self) { kind in
                        permissionRow(kind)
                    }
                }
                section("Speech") { speechRow }
                section("Claude Code") {
                    claudeRow
                    mcpRow
                }
                section("How to use it") { howTo }
                HStack {
                    Spacer()
                    Button("Settings…") { viewModel.showSettings(nil) }
                        .buttonStyle(.link)
                        .font(.callout)
                }
            }
            .padding(24)
            .padding(.top, 12)
        }
        .frame(width: 520)
        .frame(minHeight: 560, idealHeight: 660)
    }

    // MARK: Progress

    /// The required steps: three permissions, the speech model, the Claude sign-in. (MCP is optional.)
    private var steps: [Bool] {
        ShowTellViewModel.PermissionKind.allCases.map { viewModel.permissions.granted($0) }
            + [viewModel.speechModel == .ready, viewModel.isSignedIn]
    }

    private var doneCount: Int { steps.filter { $0 }.count }
    private var complete: Bool { viewModel.setupComplete }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            // The app mark: open while setup is unfinished, it closes into a check when everything is done.
            LoopGlyph(state: complete ? .done(ok: true, message: nil) : .needsSetup(missing: ""))
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(complete ? "You’re set" : "Set up Show & Tell")
                    .font(.title.weight(.semibold))
                    .morphingContent(key: complete)
                Group {
                    if complete {
                        Text("Hold ⌃⌥ and point at something while you talk, or press ⌃⌥S to record a session.")
                    } else {
                        Text("Point at things and talk; Claude Code sees what you showed and hears what you said.")
                    }
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .morphingContent(key: complete)
                if !complete {
                    StepProgress(done: doneCount, total: steps.count)
                        .padding(.top, 4)
                        .transition(.opacity)
                }
            }
            Spacer(minLength: 0)
            if complete {
                Button("Done", action: onDone)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .motion(.smooth, value: complete)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(complete ? "You’re set" : "Setup, \(doneCount) of \(steps.count) done")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.headline).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading) // every card spans the same width
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background.secondary))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
        }
    }

    // MARK: Rows

    private func permissionRow(_ kind: ShowTellViewModel.PermissionKind) -> some View {
        let granted = viewModel.permissions.granted(kind)
        var detail = kind.reason
        if !granted, viewModel.permissionsAsked.contains(kind), kind != .microphone {
            detail += " Already switched on in System Settings? A rebuilt copy of the app needs a fresh entry: select "
                + "Show & Tell there, remove it with −, then add it again (or turn it off and on)."
        }
        return ChecklistRow(symbol: kind.symbol, title: kind.title, detail: detail, done: granted, stateKey: "\(granted)") {
            if granted {
                GrantedBadge()
            } else {
                Button("Grant…") { viewModel.requestPermission(kind) }
                    .accessibilityLabel("Grant \(kind.title)")
            }
        }
    }

    private var speechRow: some View {
        let detail: String
        let key: String
        switch viewModel.speechModel {
        case .notDownloaded: detail = "Parakeet TDT v3 transcribes on this Mac. Downloaded once."; key = "none"
        case .downloading: detail = "Downloading Parakeet TDT v3…"; key = "downloading"
        case .ready: detail = "Parakeet TDT v3 is ready. Nothing you say leaves this Mac."; key = "ready"
        case .failed(let message): detail = "Download failed: \(message)"; key = "failed"
        }
        return ChecklistRow(symbol: "waveform", title: "Speech model", detail: detail,
                            done: viewModel.speechModel == .ready, stateKey: key) {
            switch viewModel.speechModel {
            case .ready:
                GrantedBadge(text: "Ready")
            case .downloading(let progress):
                // Until the first bytes arrive the ring spins; then it fills, the percentage rolling.
                ProgressRing(progress: progress > 0.005 ? progress : nil, size: 32, lineWidth: 3)
                    .accessibilityLabel("Downloading speech model")
            case .notDownloaded:
                Button("Download") { viewModel.downloadSpeechModel() }
            case .failed:
                Button("Try Again") { viewModel.downloadSpeechModel() }
            }
        }
    }

    private var claudeRow: some View {
        let detail: String
        let key: String
        switch viewModel.claudeStatus {
        case .unknown: detail = "Checking for the claude command…"; key = "unknown"
        case .cliMissing: detail = "Install Claude Code (claude.com/claude-code), then check again."; key = "missing"
        case .signedOut: detail = viewModel.claudeAuthNote.map { "\($0). No API key needed." }
            ?? "Claude Code is installed. Sign in with your Claude account; no API key needed."; key = "out"
        case .signedIn(let label): detail = label.isEmpty ? "Signed in." : "Signed in as \(label)."; key = "in"
        }
        return ChecklistRow(symbol: "terminal", title: "Claude Code", detail: detail, done: viewModel.isSignedIn,
                            stateKey: key) {
            switch viewModel.claudeStatus {
            case .signedIn:
                GrantedBadge(text: "Signed in")
            case .signedOut:
                HStack(spacing: 6) {
                    // An icon keeps the row's detail text from squeezing into a narrow column.
                    Button { viewModel.refreshClaude() } label: { Image(systemName: "arrow.clockwise") }
                        .help("Check again")
                        .accessibilityLabel("Check again")
                    Button("Sign in with Claude") { viewModel.signIn() }.buttonStyle(.borderedProminent)
                }
            case .cliMissing:
                Button("Check Again") { viewModel.refreshClaude() }
            case .unknown:
                SpinnerArc(lineWidth: 2).frame(width: 16, height: 16).foregroundStyle(.secondary)
            }
        }
    }

    private var mcpRow: some View {
        ChecklistRow(symbol: "point.3.connected.trianglepath.dotted", title: "Connect MCP",
                     detail: "Lets any Claude Code session read your sessions: “look at my latest Show & Tell session”. Optional.",
                     done: viewModel.mcpInstalled, stateKey: "\(viewModel.mcpInstalled)\(viewModel.mcpStale)", last: true) {
            if viewModel.mcpInstalled {
                GrantedBadge(text: "Connected")
            } else {
                Button(viewModel.mcpStale ? "Reconnect" : "Connect") { viewModel.installMCP() }
                    .disabled(viewModel.claudeStatus == .cliMissing || viewModel.claudeStatus == .unknown)
                    .accessibilityLabel("Connect the MCP server to Claude Code")
            }
        }
    }

    private var howTo: some View {
        VStack(alignment: .leading, spacing: 10) {
            HowToLine(keys: "⌃⌥", text: "Hold, point or circle something while you talk, let go. One quick shot.")
            HowToLine(keys: "⌃⌥S", text: "Start a session: the screen is recorded and every hold adds a moment. Press again to stop.")
            HowToLine(keys: "⌃⌥⌘", text: "Hold and drag a box to capture an area.")
            HowToLine(keys: "⌃⌥Z", text: "During a session, drops the last moment.")
            HowToLine(keys: "⌘↩", text: "In the review, type what you want and send it to Claude Code.")
        }
        .padding(.vertical, 12)
    }
}

/// "3 of 5 done" with a slim bar that springs forward as steps complete; the count rolls.
private struct StepProgress: View {
    let done: Int
    let total: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(Color.accentColor)
                        .frame(width: max(6, geo.size.width * CGFloat(done) / CGFloat(max(total, 1))))
                }
            }
            .frame(width: 120, height: 5)
            Text("\(done) of \(total) done")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText(value: Double(done)))
        }
        .motion(.smooth, value: done)
        .accessibilityHidden(true)
    }
}

/// A checklist row: status icon, title, detail and a trailing control. When `done` flips the icon calms and bounces,
/// the trailing control blur-replaces into "✓ Granted" (or whatever comes next) and the detail text reflows with a
/// spring, all retargetable if the state flips back.
private struct ChecklistRow<Trailing: View>: View {
    let symbol: String
    let title: String
    let detail: String
    let done: Bool
    /// Identifies what the trailing control shows; a change swaps it with a blur-replace.
    var stateKey: String = ""
    var last = false
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                // Needed: the accent colour draws the eye. Done: it calms to secondary with a small bounce, and the
                // trailing control becomes the green "✓ Granted".
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(done ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
                    .symbolEffect(.bounce, value: reduceMotion ? false : done)
                    .frame(width: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium))
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 8)
                trailing()
                    .fixedSize()
                    .morphingContent(key: stateKey, token: .snappy)
            }
            .padding(.vertical, 10)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(title), \(done ? "done" : "not done")")
            if !last { Divider() }
        }
        .motion(done ? .bouncySubtle : .smooth, value: done)
        .motion(.smooth, value: detail)
        .motion(.snappy, value: stateKey)
    }
}

private struct GrantedBadge: View {
    var text = "Granted"
    var body: some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .foregroundStyle(.green)
            .font(.callout.weight(.medium))
    }
}

private struct HowToLine: View {
    let keys: String
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            KeyHint(keys: keys).frame(width: 52, alignment: .leading)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
