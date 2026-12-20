import AppKit
import ShowTellCore
import SwiftUI

/// The Settings window's content: a sidebar of panes and a grouped form per pane. State comes from `ShowTellViewModel`
/// (Claude, MCP, project, permission mode, speech model, permissions) and `SettingsModel` (everything else); every
/// control calls an action the app wired. Pane switches and rows that appear or go animate with the motion tokens.
public struct SettingsView: View {
    @ObservedObject var viewModel: ShowTellViewModel
    @ObservedObject var settings: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(viewModel: ShowTellViewModel, settings: SettingsModel) {
        self.viewModel = viewModel
        self.settings = settings
    }

    public var body: some View {
        NavigationSplitView {
            List(SettingsPane.allCases, selection: paneSelection) { pane in
                Label(pane.title, systemImage: pane.symbol)
                    .badge(badge(for: pane))
                    .tag(pane)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 196, max: 240)
        } detail: {
            ZStack {
                SettingsPaneView(pane: settings.pane, viewModel: viewModel, settings: settings)
                    .id(settings.pane)
                    .transition(Motion.contentSwap(reduceMotion: reduceMotion))
            }
            .navigationTitle(settings.pane.title)
        }
        .frame(minWidth: 660, minHeight: 460)
    }

    private var paneSelection: Binding<SettingsPane?> {
        Binding(get: { settings.pane }, set: { pane in
            guard let pane, pane != settings.pane else { return }
            withMotion(.smooth, reduceMotion: reduceMotion) { settings.pane = pane }
        })
    }

    /// A small count on a pane that needs attention.
    private func badge(for pane: SettingsPane) -> Int {
        switch pane {
        case .claude:
            return (viewModel.isSignedIn ? 0 : 1) + (viewModel.mcpInstalled ? 0 : 1)
        case .voice:
            return viewModel.speechModel == .ready ? 0 : 1
        default:
            return 0
        }
    }
}

/// One pane's form. Public so a pane can be shown (or snapshotted) on its own.
public struct SettingsPaneView: View {
    public let pane: SettingsPane
    @ObservedObject var viewModel: ShowTellViewModel
    @ObservedObject var settings: SettingsModel

    public init(pane: SettingsPane, viewModel: ShowTellViewModel, settings: SettingsModel) {
        self.pane = pane
        self.viewModel = viewModel
        self.settings = settings
    }

    public var body: some View {
        Group {
            switch pane {
            case .general: GeneralPane(settings: settings)
            case .shortcuts: ShortcutsPane()
            case .recording: RecordingPane(viewModel: viewModel, settings: settings)
            case .voice: VoicePane(viewModel: viewModel, settings: settings)
            case .claude: ClaudePane(viewModel: viewModel, settings: settings)
            case .storage: StoragePane(settings: settings)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - General

private struct GeneralPane: View {
    @ObservedObject var settings: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { settings.loginItem.isOn }, set: { settings.setLaunchAtLogin($0) })) {
                    Text("Open at login")
                    Text(loginCaption)
                        .contentTransition(.interpolate)
                }
                .disabled(isUnavailable)
                if settings.loginItem == .needsApproval {
                    HStack {
                        Label("Allow Show & Tell in Login Items", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Open Login Items…") { settings.openLoginItems() }
                    }
                    .transition(.settingsRow(reduceMotion: reduceMotion))
                }
            }
            .motion(.smooth, value: settings.loginItem)

            Section {
                Toggle(isOn: $settings.showRecordingPill.animation(MotionToken.snappy.animation(reduceMotion: reduceMotion))) {
                    Text("Show the recording pill")
                    Text("The small bar at the top of the screen with the timer, moments and Stop.")
                }
                Toggle(isOn: $settings.playSounds) {
                    Text("Play start and stop sounds")
                    Text("A soft tick when a session starts and when it ends.")
                }
            }

            Section("Menu bar icon") {
                MenuBarStylePicker(style: $settings.menuBarIconStyle)
            }

            TrailSettingsSection(appearance: $settings.trailAppearance)
        }
    }

    private var isUnavailable: Bool {
        if case .unavailable = settings.loginItem { return true }
        return false
    }

    private var loginCaption: String {
        switch settings.loginItem {
        case .off: return "Show & Tell starts when you log in, in the menu bar."
        case .on: return "Starts when you log in."
        case .needsApproval: return "Waiting for your approval in System Settings."
        case .unavailable(let reason): return reason
        }
    }
}

/// Two tiles, Animated and Static, each previewing the icon; the selection ring slides between them.
private struct MenuBarStylePicker: View {
    @Binding var style: MenuBarIconStyle
    @Namespace private var ring
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The Animated preview breathes only while the pointer is over its tile, so an open Settings window on this
    /// (default) pane doesn't redraw at the display's refresh forever.
    @State private var hovering: MenuBarIconStyle?
    /// The Static preview, rendered once (not on every re-evaluation of the picker).
    @State private var stillImage: NSImage?

    private static let previewState = AppVisualState.recording(started: Date(), moments: 2, transcribing: 0,
                                                                holding: false)

    var body: some View {
        HStack(spacing: 12) {
            ForEach(MenuBarIconStyle.allCases) { option in
                Button {
                    withMotion(.snappy, reduceMotion: reduceMotion) { style = option }
                } label: {
                    VStack(spacing: 8) {
                        preview(option)
                            .frame(width: 26, height: 26)
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
                            .overlay {
                                if style == option {
                                    RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(Color.accentColor, lineWidth: 2)
                                        .matchedGeometryEffect(id: "ring", in: ring)
                                }
                            }
                        Text(option.title)
                            .font(.callout)
                            .foregroundStyle(style == option ? .primary : .secondary)
                        Text(option == .animated ? "Breathes while recording" : "Changes only its symbol")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovering = option } else if hovering == option { hovering = nil }
                }
                .accessibilityAddTraits(style == option ? .isSelected : [])
                .accessibilityLabel("\(option.title) menu bar icon")
            }
        }
        .padding(.vertical, 4)
        .task { if stillImage == nil { stillImage = LoopGlyph.templateImage(Self.previewState, size: 22) } }
    }

    private var animatedPreview: LoopGlyph {
        var glyph = LoopGlyph(state: Self.previewState, style: .template, level: 0.5)
        glyph.frozen = hovering != .animated
        return glyph
    }

    @ViewBuilder
    private func preview(_ option: MenuBarIconStyle) -> some View {
        if option == .animated {
            animatedPreview
        } else if let stillImage {
            Image(nsImage: stillImage)
        } else {
            Color.clear
        }
    }
}

// MARK: - Shortcuts

private struct ShortcutsPane: View {
    private struct Shortcut: Identifiable {
        let id: String
        let keys: [String]
        let action: String?
        let title: String
        let detail: String
    }

    private let shortcuts: [Shortcut] = [
        Shortcut(id: "hold", keys: ["⌃", "⌥"], action: "hold", title: "Quick shot",
                 detail: "Hold, point or circle something while you talk, then let go."),
        Shortcut(id: "session", keys: ["⌃", "⌥", "S"], action: nil, title: "Start or end a session",
                 detail: "Records the screen and your voice; every ⌃⌥ hold adds a moment."),
        Shortcut(id: "area", keys: ["⌃", "⌥", "⌘"], action: "drag", title: "Point at an area",
                 detail: "Add ⌘ to the hold and drag a rectangle."),
        Shortcut(id: "drop", keys: ["⌃", "⌥", "Z"], action: nil, title: "Drop the last moment",
                 detail: "During a session only."),
    ]

    var body: some View {
        Form {
            Section {
                ForEach(shortcuts) { s in
                    HStack(alignment: .center, spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title)
                            Text(s.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        HStack(spacing: 4) {
                            ForEach(s.keys, id: \.self) { KeyCap(key: $0) }
                            // A fixed column, so every row's keycaps end at the same edge.
                            Text(s.action ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .leading)
                                .padding(.leading, 2)
                        }
                    }
                    .padding(.vertical, 3)
                    .accessibilityElement(children: .combine)
                }
            } footer: {
                Text("Shortcuts work in any app once Accessibility is allowed. They can't be changed yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One key, drawn as a keycap.
struct KeyCap: View {
    let key: String
    var body: some View {
        Text(key)
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .frame(minWidth: 26, minHeight: 24)
            .padding(.horizontal, key.count > 1 ? 6 : 0)
            .background(.background.secondary, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator, lineWidth: 1))
            .shadow(color: .black.opacity(0.08), radius: 0, y: 1)
    }
}

// MARK: - Recording

private struct RecordingPane: View {
    @ObservedObject var viewModel: ShowTellViewModel
    @ObservedObject var settings: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.recordVideo.animation(MotionToken.smooth.animation(reduceMotion: reduceMotion))) {
                    Text("Record the screen during sessions")
                    Text("Claude gets stills taken from the video at each moment. Quick shots always take a screenshot.")
                }
                if settings.recordVideo {
                    Picker("Display", selection: $settings.recordingDisplay) {
                        ForEach(RecordingDisplay.allCases) { Text($0.title).tag($0) }
                    }
                    .transition(.settingsRow(reduceMotion: reduceMotion))
                    Toggle("Show the pointer in the video", isOn: $settings.showCursor)
                        .transition(.settingsRow(reduceMotion: reduceMotion))
                }
                if !viewModel.permissions.screenRecording {
                    HStack {
                        Label("Screen Recording isn't allowed yet", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Open Setup…") { viewModel.showOnboarding() }
                    }
                    .transition(.settingsRow(reduceMotion: reduceMotion))
                }
            }
            .motion(.smooth, value: viewModel.permissions.screenRecording)

            Section {
                Picker("Session videos", selection: $settings.videoRetention) {
                    ForEach(VideoRetention.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text(retentionFooter)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .morphingContent(key: settings.videoRetention, token: .snappy)
            }
        }
    }

    private var retentionFooter: String {
        switch settings.videoRetention {
        case .keep: return "Videos stay until you delete the session. Stills and transcripts always stay."
        case .week: return "Videos of sessions older than 7 days are deleted. Stills and transcripts stay."
        case .afterSend: return "A session's video is deleted once Claude Code has answered. Stills and transcripts stay."
        }
    }
}

// MARK: - Voice

private struct VoicePane: View {
    @ObservedObject var viewModel: ShowTellViewModel
    @ObservedObject var settings: SettingsModel
    @State private var confirmDelete = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section {
                Picker(selection: Binding(get: { settings.microphoneID ?? "" },
                                          set: { settings.microphoneID = $0.isEmpty ? nil : $0 })) {
                    Text("System default").tag("")
                    if let id = settings.microphoneID, !settings.microphones.contains(where: { $0.id == id }) {
                        Text("Saved microphone (not connected)").tag(id)
                    }
                    Divider()
                    ForEach(settings.microphones) { Text($0.name).tag($0.id) }
                } label: {
                    Text("Microphone")
                    Text("Used from the next hold or session.")
                }
                if !viewModel.permissions.microphone {
                    HStack {
                        Label("Microphone isn't allowed yet", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Open Setup…") { viewModel.showOnboarding() }
                    }
                    .transition(.settingsRow(reduceMotion: reduceMotion))
                }
            }
            .motion(.smooth, value: viewModel.permissions.microphone)
            .onAppear { settings.refreshMicrophones() }

            Section {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: modelSymbol)
                        .font(.title2)
                        .foregroundStyle(modelTint)
                        .symbolRenderingMode(.hierarchical)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Parakeet v3")
                        Text(modelCaption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                            .lineLimit(2)
                    }
                    Spacer()
                    modelActions
                }
                .padding(.vertical, 2)
                .motion(.snappy, value: modelKey)
                if case .downloading(let progress) = viewModel.speechModel {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .transition(.settingsRow(reduceMotion: reduceMotion))
                        .motion(.smooth, value: progress)
                }
            } header: {
                Text("Speech model")
            } footer: {
                Text("Transcribes on this Mac with the Neural Engine. Nothing you say leaves the Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .motion(.smooth, value: modelKey)
        }
        .confirmationDialog("Delete the speech model?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { settings.deleteModel() }
        } message: {
            Text("What you say won't be transcribed until it is downloaded again (about \(sizeText ?? "500 MB")).")
        }
    }

    private var busyRecording: Bool {
        if case .recording = viewModel.mode { return true }
        return viewModel.transcribingCount > 0 || viewModel.mode == .quickShot
    }

    @ViewBuilder
    private var modelActions: some View {
        HStack(spacing: 8) {
            switch viewModel.speechModel {
            case .notDownloaded:
                Button("Download") { viewModel.downloadSpeechModel() }
            case .failed:
                Button("Try Again") { viewModel.downloadSpeechModel() }
            case .downloading:
                EmptyView()
            case .ready:
                Menu {
                    Button("Show in Finder") { settings.revealModel() }
                    Button("Download Again") { settings.redownloadModel() }
                    Divider()
                    Button("Delete…", role: .destructive) { confirmDelete = true }
                } label: {
                    Text("Manage")
                }
                .menuStyle(.button)
                .fixedSize()
                .disabled(busyRecording)
            }
        }
    }

    private var sizeText: String? {
        settings.modelBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    }

    private var modelKey: String {
        switch viewModel.speechModel {
        case .notDownloaded: return "none"
        case .downloading: return "down"
        case .ready: return "ready"
        case .failed: return "failed"
        }
    }

    private var modelSymbol: String {
        switch viewModel.speechModel {
        case .notDownloaded: return "arrow.down.circle"
        case .downloading: return "arrow.down.circle.dotted"
        case .ready: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var modelTint: Color {
        switch viewModel.speechModel {
        case .ready: return .green
        case .failed: return .orange
        default: return .secondary
        }
    }

    private var modelCaption: String {
        switch viewModel.speechModel {
        case .notDownloaded: return "Not downloaded · about 500 MB"
        case .downloading(let p): return "Downloading · \(Int((p * 100).rounded())) %"
        case .ready: return "Ready" + (sizeText.map { " · \($0) on disk" } ?? "")
        case .failed(let message): return "Couldn't load: \(message)"
        }
    }
}

// MARK: - Claude Code

private struct ClaudePane: View {
    @ObservedObject var viewModel: ShowTellViewModel
    @ObservedObject var settings: SettingsModel
    @State private var confirmSignOut = false
    @State private var confirmDisconnect = false
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section("Sending") {
                LabeledContent {
                    HStack(spacing: 8) {
                        Text(viewModel.projectFolder.map { abbreviate($0.path) } ?? "None")
                            .foregroundStyle(viewModel.projectFolder == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .morphingContent(key: viewModel.projectFolder, token: .snappy)
                        Button("Choose…") { viewModel.chooseProject() }
                    }
                } label: {
                    Text("Default project folder")
                    Text("Where `claude -p` runs when you send.")
                }
                Picker(selection: $viewModel.permissionMode) {
                    ForEach(ShowTellViewModel.PermissionMode.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text("Permission mode")
                    Text(viewModel.permissionMode.detail)
                        .morphingContent(key: viewModel.permissionMode, token: .snappy)
                }
                Toggle(isOn: $settings.sendQuickShotsRightAway) {
                    Text("Send quick shots right away")
                    Text("Let go of ⌃⌥ and what you said goes straight to Claude, in the project you pointed at. Silent quick shots still open for typing.")
                }
            }

            Section {
                HStack(spacing: 12) {
                    StatusDot(color: accountColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(accountTitle).morphingContent(key: accountTitle, token: .snappy)
                        if let note = viewModel.claudeAuthNote {
                            Text(note).font(.caption).foregroundStyle(.orange)
                                .transition(.settingsRow(reduceMotion: reduceMotion))
                        }
                    }
                    Spacer()
                    if settings.claudeWorking { ProgressView().controlSize(.small) }
                    accountButtons
                }
                .padding(.vertical, 2)
            } header: {
                Text("Claude account")
            } footer: {
                Text("Show & Tell uses your own Claude sign-in through Claude Code. It never sees a key or token.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .motion(.smooth, value: accountTitle)

            Section {
                HStack(spacing: 12) {
                    StatusDot(color: mcpColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mcpTitle).morphingContent(key: mcpTitle, token: .snappy)
                        Text("Lets any Claude Code session pull your sessions.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    mcpButtons
                }
                .padding(.vertical, 2)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Or run this yourself:").font(.caption).foregroundStyle(.secondary)
                    HStack(alignment: .top, spacing: 8) {
                        Text(settings.mcpManualCommand)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 6))
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(settings.mcpManualCommand, forType: .string)
                            withMotion(.snappy, reduceMotion: reduceMotion) { copied = true }
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.6))
                                withMotion(.snappy, reduceMotion: reduceMotion) { copied = false }
                            }
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .help("Copy the command")
                    }
                }
            } header: {
                Text("MCP server")
            }
            .motion(.smooth, value: mcpTitle)

            Section {
                HStack(spacing: 12) {
                    StatusDot(color: desktopColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Claude app")
                        Text(desktopTitle).font(.caption).foregroundStyle(.secondary)
                            .morphingContent(key: desktopTitle, token: .snappy)
                        if viewModel.desktopMCPNeedsRestart, viewModel.desktopMCP == .connected {
                            Text("Restart the Claude app to pick it up").font(.caption).foregroundStyle(.orange)
                                .transition(.settingsRow(reduceMotion: reduceMotion))
                        }
                    }
                    Spacer()
                    desktopButtons
                }
                .padding(.vertical, 2)
            } footer: {
                Text("Then in any Claude chat: “look at my latest Show & Tell session”.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .motion(.smooth, value: desktopTitle)
        }
        .confirmationDialog("Sign out of Claude Code?", isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) { settings.signOut() }
        } message: {
            Text("This signs Claude Code out on this Mac (`claude auth logout`), for Terminal too.")
        }
        .confirmationDialog("Disconnect Claude Code from Show & Tell?", isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) { settings.disconnectMCP() }
        } message: {
            Text("Runs `claude mcp remove show-and-tell --scope user`. Sending from the review panel keeps working.")
        }
    }

    @ViewBuilder
    private var accountButtons: some View {
        HStack(spacing: 8) {
            switch viewModel.claudeStatus {
            case .signedIn:
                Button("Sign Out…") { confirmSignOut = true }
            case .signedOut:
                Button("Sign In…") { viewModel.signIn() }
            case .cliMissing:
                Link("Get Claude Code", destination: URL(string: "https://claude.com/claude-code")!)
            case .unknown:
                EmptyView()
            }
            Button { viewModel.refreshClaude() } label: { Image(systemName: "arrow.clockwise") }
                .help("Check again")
                .accessibilityLabel("Check again")
        }
        .disabled(settings.claudeWorking)
    }

    @ViewBuilder
    private var mcpButtons: some View {
        HStack(spacing: 8) {
            if viewModel.mcpInstalled {
                Button("Disconnect…") { confirmDisconnect = true }
            } else if viewModel.mcpStale {
                Button("Update") { viewModel.installMCP() }
                Button("Disconnect…") { confirmDisconnect = true }
            } else {
                Button("Connect") { viewModel.installMCP() }
                    .disabled(viewModel.claudeStatus == .cliMissing)
            }
        }
        .disabled(settings.claudeWorking)
    }

    private var accountTitle: String {
        switch viewModel.claudeStatus {
        case .unknown: return "Checking…"
        case .cliMissing: return "Claude Code isn't installed"
        case .signedOut: return "Not signed in"
        case .signedIn(let label): return label
        }
    }

    private var accountColor: Color {
        switch viewModel.claudeStatus {
        case .signedIn: return .green
        case .unknown: return .secondary
        default: return .orange
        }
    }

    private var mcpTitle: String {
        if viewModel.mcpInstalled { return "Connected" }
        if viewModel.mcpStale { return "Needs updating (the app moved)" }
        return "Not connected"
    }

    private var mcpColor: Color {
        viewModel.mcpInstalled ? .green : (viewModel.mcpStale ? .orange : .secondary)
    }

    @ViewBuilder
    private var desktopButtons: some View {
        switch viewModel.desktopMCP {
        case .connected:
            Button("Disconnect") { viewModel.disconnectDesktopMCP() }
        case .stale:
            HStack(spacing: 8) {
                Button("Update") { viewModel.connectDesktopMCP() }
                Button("Disconnect") { viewModel.disconnectDesktopMCP() }
            }
        case .disconnected:
            Button("Connect") { viewModel.connectDesktopMCP() }
        case .notInstalled:
            Link("Get the Claude app", destination: URL(string: "https://claude.ai/download")!)
        case .unknown:
            EmptyView()
        }
    }

    private var desktopTitle: String {
        switch viewModel.desktopMCP {
        case .unknown: return "Checking…"
        case .notInstalled: return "Claude app not installed"
        case .disconnected: return "Not connected"
        case .connected: return "Connected"
        case .stale: return "Needs updating (the app moved)"
        }
    }

    private var desktopColor: Color {
        switch viewModel.desktopMCP {
        case .connected: return .green
        case .stale: return .orange
        default: return .secondary
        }
    }
}

/// A small status light whose colour cross-fades.
private struct StatusDot: View {
    let color: Color
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

// MARK: - Storage

private struct StoragePane: View {
    @ObservedObject var settings: SettingsModel
    @State private var confirmOlder = false
    @State private var confirmAll = false
    @State private var result: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    HStack(spacing: 8) {
                        Text(settings.sessionsFolder.map { abbreviate($0.path) } ?? "–")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Show in Finder") { settings.revealSessions() }
                    }
                } label: {
                    Text("Sessions folder")
                }
                LabeledContent("Used") {
                    Text("\(settings.storage.sessionCount) \(settings.storage.sessionCount == 1 ? "session" : "sessions") · \(settings.storage.sizeText)")
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .motion(.snappy, value: settings.storage)
                }
            }

            Section {
                HStack {
                    Stepper(value: $settings.cleanupDays, in: 1...365) {
                        Text("Delete sessions older than \(settings.cleanupDays) \(settings.cleanupDays == 1 ? "day" : "days")")
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(settings.cleanupDays)))
                            .motion(.snappy, value: settings.cleanupDays)
                    }
                    Spacer()
                    Button("Delete…") { confirmOlder = true }
                        .disabled(settings.storage.count(olderThan: settings.cleanupDays) == 0)
                }
                HStack {
                    Text("Delete all sessions")
                    Spacer()
                    Button("Delete All…", role: .destructive) { confirmAll = true }
                        .disabled(settings.storage.sessionCount == 0)
                }
                if let result {
                    Label(result, systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                        .transition(.settingsRow(reduceMotion: reduceMotion))
                }
            } footer: {
                Text("A session being recorded is never deleted. Deleted sessions can't be recovered.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .motion(.smooth, value: result)
        }
        .onAppear { settings.refreshStorage() }
        .confirmationDialog(olderTitle, isPresented: $confirmOlder) {
            Button("Delete", role: .destructive) {
                report(settings.deleteSessionsOlderThan(settings.cleanupDays))
            }
        } message: {
            Text("Their screenshots, videos and transcripts are deleted for good.")
        }
        .confirmationDialog("Delete all \(settings.storage.sessionCount) sessions?", isPresented: $confirmAll) {
            Button("Delete All", role: .destructive) { report(settings.deleteAllSessions()) }
        } message: {
            Text("Every screenshot, video and transcript is deleted for good.")
        }
    }

    private var olderTitle: String {
        let n = settings.storage.count(olderThan: settings.cleanupDays)
        return "Delete \(n) \(n == 1 ? "session" : "sessions") older than \(settings.cleanupDays) days?"
    }

    private func report(_ count: Int) {
        withMotion(.smooth, reduceMotion: reduceMotion) {
            result = count == 1 ? "Deleted 1 session" : "Deleted \(count) sessions"
        }
        settings.refreshStorage()
    }
}

// MARK: - Helpers

/// "~/Developer/app" for paths in the home folder.
private func abbreviate(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}

private extension AnyTransition {
    /// A form row appearing or going: it fades and drops in 4 pt (opacity only under Reduce Motion). The section's
    /// own animation moves the rows below.
    static func settingsRow(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4))
    }
}
