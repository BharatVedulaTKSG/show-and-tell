import AppKit
import AVFoundation
import Combine
import Foundation
import ServiceManagement
import ShowTellClaude
import ShowTellCore
import ShowTellUI
import ShowTellVoice

/// The app's own settings, kept in `appSupport/settings.json` (0600).
///
/// Every field has a default and is decoded with `decodeIfPresent`, so older files (and files with values this version
/// doesn't know) still load; a value that doesn't decode falls back to its default alone.
struct AppSettings: Codable, Equatable {
    /// The folder `claude -p` runs in.
    var projectPath: String?
    /// The `--permission-mode` for `claude -p` ("acceptEdits", "default" = read only, or "plan").
    var permissionMode: String = "acceptEdits"
    /// The person picked `permissionMode` themselves. Older settings files saved "default" without anyone choosing it
    /// (it was the old default, wrongly labelled "Ask before edits"); those move to "acceptEdits".
    var permissionModeChosen: Bool = false
    /// The setup window has been shown once.
    var onboardingShown: Bool = false
    /// Accessibility / Screen Recording were asked for once already, so the next click opens System Settings instead.
    var askedAccessibility: Bool = false
    var askedScreenRecording: Bool = false

    // Settings window › General
    /// The recording pill shows while a session records.
    var showRecordingPill: Bool = true
    /// A sound when a session starts and ends.
    var playSounds: Bool = true
    var menuBarIconStyle: MenuBarIconStyle = .animated
    /// The pointer trail's width and colours, live and in the stills.
    var trail: TrailAppearance = .default

    // Settings window › Recording
    /// Sessions record the screen (off: moments still get screenshots).
    var recordVideo: Bool = true
    var recordingDisplay: RecordingDisplay = .underPointer
    var videoRetention: VideoRetention = .keep
    /// The pointer shows in session videos.
    var showCursor: Bool = true

    // Settings window › Voice
    /// `AVCaptureDevice.uniqueID` of the microphone to use; nil = the system default.
    var microphoneID: String?

    // Settings window › Storage
    /// The N of "Delete sessions older than N days".
    var cleanupDays: Int = 30

    // Settings window › Claude
    /// A quick shot with something said goes to Claude at once (what was said is the ask); the review panel opens
    /// showing the reply.
    var sendQuickShotsRightAway: Bool = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        projectPath = (try? c.decodeIfPresent(String.self, forKey: .projectPath)) ?? nil
        permissionModeChosen = value(.permissionModeChosen, false)
        let mode = (try? c.decodeIfPresent(String.self, forKey: .permissionMode)) ?? nil
        permissionMode = (mode == nil || (mode == "default" && !permissionModeChosen)) ? "acceptEdits" : mode!
        onboardingShown = value(.onboardingShown, false)
        askedAccessibility = value(.askedAccessibility, false)
        askedScreenRecording = value(.askedScreenRecording, false)
        showRecordingPill = value(.showRecordingPill, true)
        playSounds = value(.playSounds, true)
        menuBarIconStyle = value(.menuBarIconStyle, MenuBarIconStyle.animated)
        trail = value(.trail, TrailAppearance.default)
        recordVideo = value(.recordVideo, true)
        recordingDisplay = value(.recordingDisplay, RecordingDisplay.underPointer)
        videoRetention = value(.videoRetention, VideoRetention.keep)
        showCursor = value(.showCursor, true)
        microphoneID = (try? c.decodeIfPresent(String.self, forKey: .microphoneID)) ?? nil
        cleanupDays = min(max(value(.cleanupDays, 30), 1), 365)
        sendQuickShotsRightAway = value(.sendQuickShotsRightAway, false)
    }

    static var file: URL { SessionStore.appSupport.appendingPathComponent("settings.json") }

    /// Loads the settings, or the defaults when the file is missing or unreadable.
    static func load() -> AppSettings {
        guard let data = try? Data(contentsOf: file),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return settings
    }

    /// Writes the settings atomically with private permissions.
    func save() {
        do {
            try SessionStore.makeDirectory(SessionStore.appSupport)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try SessionStore.writeAtomically(try encoder.encode(self), to: Self.file)
        } catch {
            Log.error("couldn't save settings: \(error.localizedDescription)")
        }
    }
}

/// The one in-memory copy of the settings. `AppDelegate`, `SessionController` and the Settings window all read and
/// write this, so a save from one never overwrites another's change with a stale copy.
@MainActor
final class SettingsStore {
    static let shared = SettingsStore()
    var value = AppSettings.load()

    /// Changes the settings and saves them (only when something changed).
    func update(_ change: (inout AppSettings) -> Void) {
        var next = value
        change(&next)
        guard next != value else { return }
        value = next
        value.save()
    }
}

/// Start/stop sounds for sessions (Settings › General).
@MainActor
enum SessionSounds {
    enum Cue { case start, stop }

    static func play(_ cue: Cue) {
        guard SettingsStore.shared.value.playSounds else { return }
        let sound = NSSound(named: cue == .start ? "Tink" : "Pop")
        sound?.volume = 0.5
        sound?.play()
    }
}

/// Connects the Settings window (`SettingsModel`) to settings.json and to the parts of the app each setting drives.
@MainActor
final class SettingsCoordinator {
    let model = SettingsModel()
    private(set) var window: SettingsWindowController!

    private let viewModel: ShowTellViewModel
    private let store: SessionStore
    private let sessions: SessionController
    private let claude: ClaudeController
    private let pill: RecordingPillController
    private var cancellables: Set<AnyCancellable> = []
    private var storageCount: Task<Void, Never>?
    /// Re-applies "Delete after 7 days" while the app keeps running (a menu bar app runs for weeks). Hourly, not
    /// animation, so a Timer is right here.
    private var retentionTimer: Timer?

    private var settings: AppSettings { SettingsStore.shared.value }

    init(viewModel: ShowTellViewModel, store: SessionStore, sessions: SessionController, claude: ClaudeController,
         pill: RecordingPillController) {
        self.viewModel = viewModel
        self.store = store
        self.sessions = sessions
        self.claude = claude
        self.pill = pill
        window = SettingsWindowController(viewModel: viewModel, settings: model)
        load()
        apply()
        observe()
        wireActions()
        applyVideoRetention()
        scheduleVideoRetention()
    }

    private func scheduleVideoRetention() {
        retentionTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyVideoRetention() }
        }
        retentionTimer?.tolerance = 300
        // After sleep the hourly timer may be far behind: check on wake too.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyVideoRetention() }
        }
    }

    /// Shows the window (⌘,, the menu bar panel's gear, the setup window).
    func show(pane: SettingsPane? = nil) {
        refreshLoginItem()
        refreshMicrophones()
        refreshModel()
        refreshStorage()
        claude.refresh()
        window.show(pane: pane)
    }

    // MARK: - settings.json → model

    private func load() {
        let s = settings
        model.showRecordingPill = s.showRecordingPill
        model.playSounds = s.playSounds
        model.menuBarIconStyle = s.menuBarIconStyle
        model.trailAppearance = s.trail
        model.recordVideo = s.recordVideo
        model.recordingDisplay = s.recordingDisplay
        model.videoRetention = s.videoRetention
        model.showCursor = s.showCursor
        model.microphoneID = s.microphoneID
        model.cleanupDays = s.cleanupDays
        model.sendQuickShotsRightAway = s.sendQuickShotsRightAway
        model.sessionsFolder = store.root
        model.modelFolder = ParakeetModel.modelFolder
        model.mcpManualCommand = Self.manualMCPCommand()
        refreshLoginItem()
    }

    /// Pushes the settings that live outside this class into the app.
    private func apply() {
        viewModel.menuBarIconStyle = settings.menuBarIconStyle
        sessions.applyTrailAppearance(settings.trail)
        VoicePipeline.preferredInputUID = settings.microphoneID
    }

    // MARK: - model → settings.json and behaviour

    private func observe() {
        bind(model.$showRecordingPill) { $0.showRecordingPill = $1 }
        bind(model.$playSounds) { $0.playSounds = $1 }
        bind(model.$sendQuickShotsRightAway) { $0.sendQuickShotsRightAway = $1 }
        bind(model.$menuBarIconStyle) { $0.menuBarIconStyle = $1 }
        // Saved once a slider drag or colour pick settles (applied live below on every change).
        model.$trailAppearance.dropFirst().removeDuplicates()
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { value in SettingsStore.shared.update { $0.trail = value } }
            .store(in: &cancellables)
        bind(model.$recordVideo) { $0.recordVideo = $1 }
        bind(model.$recordingDisplay) { $0.recordingDisplay = $1 }
        bind(model.$videoRetention) { $0.videoRetention = $1 }
        bind(model.$showCursor) { $0.showCursor = $1 }
        bind(model.$microphoneID) { $0.microphoneID = $1 }
        bind(model.$cleanupDays) { $0.cleanupDays = $1 }

        model.$menuBarIconStyle.dropFirst().sink { [weak self] in self?.viewModel.menuBarIconStyle = $0 }
            .store(in: &cancellables)
        model.$trailAppearance.dropFirst().removeDuplicates()
            .sink { [weak self] in self?.sessions.applyTrailAppearance($0) }
            .store(in: &cancellables)
        model.$microphoneID.dropFirst().sink { VoicePipeline.preferredInputUID = $0 }
            .store(in: &cancellables)
        model.$videoRetention.dropFirst().sink { [weak self] _ in
            // The sink runs before the stored value changes; apply on the next turn.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.applyVideoRetention() } }
        }
        .store(in: &cancellables)

        // The recording pill: shown while a session records (and while it is saved, then it dissolves into the
        // review), when the setting is on. Turning the setting on or off during a recording shows or hides it at once.
        viewModel.$mode.combineLatest(viewModel.$isFinishing, model.$showRecordingPill)
            .receive(on: RunLoop.main)
            .sink { [weak self] mode, finishing, show in
                guard let self else { return }
                if show { self.pill.follow(mode: mode, isFinishing: finishing) } else { self.pill.hide() }
            }
            .store(in: &cancellables)

        // Things that change outside the app: the login item (approved in System Settings), mics plugged in.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.window.isVisible else { return }
                    self.refreshLoginItem()
                    self.refreshMicrophones()
                }
            }
            .store(in: &cancellables)
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refreshMicrophones() }
                .store(in: &cancellables)
        }
        viewModel.$speechModel.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshModel() }
            .store(in: &cancellables)
        viewModel.$recentSessions.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.window.isVisible else { return }
                self.refreshStorage()
            }
            .store(in: &cancellables)
    }

    private func bind<V: Equatable>(_ publisher: Published<V>.Publisher, _ write: @escaping (inout AppSettings, V) -> Void) {
        publisher.dropFirst().removeDuplicates()
            .sink { value in SettingsStore.shared.update { write(&$0, value) } }
            .store(in: &cancellables)
    }

    private func wireActions() {
        model.setLaunchAtLogin = { [weak self] on in self?.setLaunchAtLogin(on) }
        model.openLoginItems = { SMAppService.openSystemSettingsLoginItems() }
        model.refreshMicrophones = { [weak self] in self?.refreshMicrophones() }
        model.redownloadModel = { [weak self] in self?.deleteModel(thenDownload: true) }
        model.deleteModel = { [weak self] in self?.deleteModel(thenDownload: false) }
        model.revealModel = {
            NSWorkspace.shared.activateFileViewerSelecting([ParakeetModel.modelFolder])
        }
        model.signOut = { [weak self] in self?.signOut() }
        model.disconnectMCP = { [weak self] in self?.disconnectMCP() }
        model.revealSessions = { [weak self] in
            guard let self else { return }
            try? SessionStore.makeDirectory(self.store.root)
            NSWorkspace.shared.activateFileViewerSelecting([self.store.root])
        }
        model.refreshStorage = { [weak self] in self?.refreshStorage() }
        model.deleteSessionsOlderThan = { [weak self] days in
            guard let self else { return 0 }
            let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
            let n = self.sessions.deleteSessions { $0.startedAt < cutoff }
            self.refreshStorage()
            return n
        }
        model.deleteAllSessions = { [weak self] in
            guard let self else { return 0 }
            let n = self.sessions.deleteSessions { _ in true }
            self.refreshStorage()
            return n
        }
    }

    // MARK: - General: open at login

    private func refreshLoginItem() {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            model.loginItem = .unavailable(reason: "Only when Show & Tell runs from its app (scripts/build-app.sh).")
            return
        }
        switch SMAppService.mainApp.status {
        case .enabled: model.loginItem = .on
        case .requiresApproval: model.loginItem = .needsApproval
        case .notRegistered: model.loginItem = .off
        case .notFound: model.loginItem = .off
        @unknown default: model.loginItem = .off
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.error("open at login: \(error.localizedDescription)")
            refreshLoginItem()
            Alerts.show(on ? "Couldn't turn on Open at Login" : "Couldn't turn off Open at Login", error.localizedDescription)
            return
        }
        withMotion(.smooth) { refreshLoginItem() }
    }

    // MARK: - Voice

    private func refreshMicrophones() {
        // Listing devices never prompts; only opening one does.
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                                       position: .unspecified).devices
        let options = devices.map { MicrophoneOption(id: $0.uniqueID, name: $0.localizedName) }
        if model.microphones != options { model.microphones = options }
    }

    private func refreshModel() {
        let folder = ParakeetModel.modelFolder
        Task.detached(priority: .utility) {
            let bytes = FileManager.default.fileExists(atPath: folder.path) ? Self.size(of: folder) : nil
            await MainActor.run { [weak self] in
                guard let self, self.model.modelBytes != bytes else { return }
                self.model.modelBytes = bytes
            }
        }
    }

    /// Deletes the Parakeet files (and forgets the loaded model), then downloads them again when asked.
    private func deleteModel(thenDownload: Bool) {
        let model = ParakeetModel.shared
        guard !model.isPreparing else { return }
        if case .recording = viewModel.mode { return }
        model.unload()
        do {
            if FileManager.default.fileExists(atPath: ParakeetModel.modelFolder.path) {
                try FileManager.default.removeItem(at: ParakeetModel.modelFolder)
            }
        } catch {
            Alerts.show("Couldn't delete the speech model", error.localizedDescription)
        }
        withMotion(.smooth) { viewModel.speechModel = .notDownloaded }
        refreshModel()
        if thenDownload { viewModel.downloadSpeechModel() }
    }

    // MARK: - Claude Code

    private func signOut() {
        withCLI { cli in
            self.model.claudeWorking = true
            Task { @MainActor in
                await ClaudeAuth.signOut(cli: cli)
                self.claude.refresh { _ in self.model.claudeWorking = false }
            }
        }
    }

    /// `claude mcp remove show-and-tell --scope user`. Only ever called from the Disconnect button.
    private func disconnectMCP() {
        withCLI { cli in
            self.model.claudeWorking = true
            Task { @MainActor in
                let result = await Self.run(cli, ["mcp", "remove", MCPInstaller.serverName, "--scope", "user"])
                if let failure = result {
                    Alerts.show("Couldn't disconnect Claude Code", failure)
                }
                self.claude.refresh { _ in self.model.claudeWorking = false }
            }
        }
    }

    private func withCLI(_ body: @escaping @MainActor (URL) -> Void) {
        if let cli = claude.cli { body(cli); return }
        claude.refresh { _ in
            if let cli = self.claude.cli { body(cli) } else { Alerts.claudeMissing() }
        }
    }

    /// Runs the CLI off the main thread; nil on success, else what it said.
    private nonisolated static func run(_ cli: URL, _ arguments: [String]) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            let process = Process()
            process.executableURL = cli
            process.arguments = arguments
            process.environment = ClaudeCLI.environment()
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return error.localizedDescription }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus == 0 { return nil }
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "claude exited with status \(process.terminationStatus)" : text
        }.value
    }

    /// The exact command that registers this app's MCP server by hand.
    static func manualMCPCommand() -> String {
        let path = ClaudeController.mcpServerPath() ?? "/Applications/Show & Tell.app/Contents/MacOS/show-and-tell-mcp"
        return (["claude"] + MCPInstaller.installArguments(serverPath: path).dropLast())
            .joined(separator: " ") + " " + TerminalLauncher.shellQuote(path)
    }

    // MARK: - Storage

    private func refreshStorage() {
        let dates = sessions.storedSessions().map(\.startedAt)
        if model.storage.startDates != dates {
            model.storage = StorageSummary(startDates: dates, bytes: model.storage.bytes)
        }
        let root = store.root
        storageCount?.cancel()
        storageCount = Task.detached(priority: .utility) {
            let bytes = Self.size(of: root)
            if Task.isCancelled { return }
            await MainActor.run { [weak self] in
                guard let self, self.model.storage.bytes != bytes else { return }
                self.model.storage.bytes = bytes
            }
        }
    }

    /// Allocated bytes under `folder`.
    private nonisolated static func size(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// Recording › "Delete after 7 days": drops the videos of sessions older than a week. Runs at launch, when the
    /// setting changes, every hour and after the Mac wakes.
    private func applyVideoRetention() {
        guard settings.videoRetention == .week else { return }
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
        let n = sessions.deleteVideos { $0.startedAt < cutoff }
        if n > 0 { Log.info("deleted \(n) session video(s) older than 7 days") }
    }
}

/// Logging to stderr (visible in Console when launched from a terminal).
enum Log {
    static func info(_ message: String) {
        FileHandle.standardError.write(Data("[Show & Tell] \(message)\n".utf8))
    }
    static func error(_ message: String) {
        FileHandle.standardError.write(Data("[Show & Tell] error: \(message)\n".utf8))
    }
}
