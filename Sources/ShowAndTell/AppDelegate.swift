import AppKit
import Combine
import ShowTellCapture
import ShowTellCore
import ShowTellInput
import ShowTellUI
import ShowTellVoice

/// Builds every piece at launch and connects the view model's actions to them. Never asks macOS for a permission at
/// launch: only the setup window's buttons do.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let viewModel = ShowTellViewModel()
    private let store = SessionStore()
    /// settings.json, shared with the Settings window and SessionController (`SettingsStore`).
    private var settings: AppSettings {
        get { SettingsStore.shared.value }
        set { SettingsStore.shared.value = newValue }
    }
    private let gestures = GestureInput()

    private var statusItem: StatusItemController!
    private var pill: RecordingPillController!
    private var reviewPanel: ReviewPanelController!
    private var onboarding: OnboardingWindowController!
    private var claude: ClaudeController!
    private var sessions: SessionController!
    private var settingsWindow: SettingsCoordinator!

    private var permissionTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    private var readyToQuit = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        if let out = ProcessInfo.processInfo.environment["SHOW_AND_TELL_SHOWCASE"], !out.isEmpty {
            NSApp.setActivationPolicy(.regular)
            Showcase.run(to: URL(fileURLWithPath: out))
            return
        }
        try? SessionStore.makeDirectory(SessionStore.appSupport)

        claude = ClaudeController(viewModel: viewModel)
        reviewPanel = ReviewPanelController(viewModel: viewModel)
        // The Settings coordinator shows and hides the pill (Settings › General › Show the recording pill).
        pill = RecordingPillController(viewModel: viewModel, followsMode: false)
        onboarding = OnboardingWindowController(viewModel: viewModel)
        sessions = SessionController(viewModel: viewModel, store: store, claude: claude, reviewPanel: reviewPanel, gestures: gestures)
        statusItem = StatusItemController(viewModel: viewModel)
        settingsWindow = SettingsCoordinator(viewModel: viewModel, store: store, sessions: sessions, claude: claude, pill: pill)
        statusItem.openSettings = { [weak self] in self?.settingsWindow.show() }

        // Settings.
        if let path = settings.projectPath, FileManager.default.fileExists(atPath: path) {
            viewModel.projectFolder = URL(fileURLWithPath: path, isDirectory: true)
        }
        viewModel.permissionMode = ShowTellViewModel.PermissionMode(rawValue: settings.permissionMode) ?? .acceptEdits
        viewModel.$permissionMode
            .dropFirst()
            .sink { [weak self] mode in
                guard let self, self.settings.permissionMode != mode.rawValue else { return }
                self.settings.permissionMode = mode.rawValue
                self.settings.permissionModeChosen = true
                self.settings.save()
            }
            .store(in: &cancellables)

        wireActions()

        // Permissions (read only, never prompts) and the gesture tap.
        gestures.onAccessLost = { [weak self] in
            // The tap stopped mid-hold: no .captured / .cancelled will come, so the hold ends here.
            if self?.viewModel.holdActive == true { self?.viewModel.holdActive = false }
            self?.checkPermissions()
        }
        checkPermissions()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPermissions() }
        }

        // Parakeet: load it in the background when it is already downloaded; otherwise wait for a click or a recording.
        if ParakeetModel.shared.isReady {
            viewModel.speechModel = .ready
        } else if ParakeetModel.shared.isDownloaded {
            prepareSpeechModel()
        }
        sessions.ensureSpeechModel = { [weak self] in self?.prepareSpeechModel() }

        // Claude Code: CLI, sign-in, MCP.
        claude.refresh()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.claude.refresh() }
        }

        // Setup window on first run or when the essentials are missing.
        let p = viewModel.permissions
        if !settings.onboardingShown || !p.accessibility || !p.microphone {
            settings.onboardingShown = true
            settings.save()
            onboarding.show()
        }
        Log.info("ready (sessions in \(store.root.path))")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if readyToQuit { return .terminateNow }
        if !relaunchScheduled, isSystemQuitForScreenRecording() {
            relaunchScheduled = true
            scheduleRelaunch()
        }
        Task { @MainActor in
            await self.sessions.prepareToQuit()
            self.readyToQuit = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: - Relaunch after a Screen Recording grant

    private var relaunchScheduled = false

    /// System Settings' "Quit & Reopen" sends a quit Apple Event, but often does not reopen an
    /// app that delays its quit (we save open sessions first). True when this quit came as an
    /// Apple Event (not our menu, not logout/restart/shutdown) while a Screen Recording grant
    /// is waiting for a relaunch to take effect.
    private func isSystemQuitForScreenRecording() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEQuitApplication) else { return false }
        if event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil { return false }
        return settings.askedScreenRecording && !viewModel.permissions.screenRecording
    }

    /// Reopens this bundle once this process has exited.
    private func scheduleRelaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while /bin/kill -0 \(getpid()) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"",
                             Bundle.main.bundlePath]
        do { try process.run(); Log.info("will relaunch after quit (Screen Recording grant)") }
        catch { Log.error("relaunch: \(error.localizedDescription)") }
    }

    func applicationWillTerminate(_ notification: Notification) {
        gestures.stop()
    }

    // MARK: - Wiring

    private func wireActions() {
        let vm = viewModel
        vm.chooseProject = { [weak self] in self?.chooseProject(then: { _ in }) }
        sessions.chooseProject = { [weak self] done in self?.chooseProject(then: done) }
        vm.signIn = { [weak self] in self?.claude.signIn() }
        vm.refreshClaude = { [weak self] in self?.claude.refresh() }
        vm.installMCP = { [weak self] in self?.claude.installMCP() }
        vm.connectDesktopMCP = { [weak self] in self?.claude.connectDesktopMCP() }
        vm.disconnectDesktopMCP = { [weak self] in self?.claude.disconnectDesktopMCP() }
        vm.requestPermission = { [weak self] kind in
            guard let self else { return }
            // Work on a copy: `done` can run synchronously, and checkPermissions() reads
            // self.settings, which would overlap the inout access and abort (exclusivity).
            var settings = self.settings
            PermissionsAdapter.request(kind, settings: &settings) { [weak self] in
                Task { @MainActor in self?.checkPermissions() }
            }
            self.settings = settings
            self.settings.save()
        }
        vm.downloadSpeechModel = { [weak self] in self?.prepareSpeechModel() }
        vm.showOnboarding = { [weak self] in self?.onboarding.show() }
        vm.showSettings = { [weak self] pane in self?.settingsWindow.show(pane: pane) }
        vm.quit = { NSApp.terminate(nil) }
    }

    private func checkPermissions() {
        var asked: Set<ShowTellViewModel.PermissionKind> = []
        if settings.askedAccessibility { asked.insert(.accessibility) }
        if settings.askedScreenRecording { asked.insert(.screenRecording) }
        if viewModel.permissionsAsked != asked { viewModel.permissionsAsked = asked }
        let current = PermissionsAdapter.current()
        if viewModel.permissions != current { viewModel.permissions = current }
        if current.accessibility, !gestures.isRunning {
            if gestures.start() { Log.info("gesture keys on") }
        }
        if !gestures.isRunning, viewModel.holdActive { viewModel.holdActive = false }
    }

    private func prepareSpeechModel() {
        let model = ParakeetModel.shared
        if model.isReady { viewModel.speechModel = .ready; return }
        if case .downloading = viewModel.speechModel { return }
        viewModel.speechModel = .downloading(progress: 0)
        Task { @MainActor in
            do {
                try await model.prepare { progress in
                    MainActor.assumeIsolated {
                        guard case .downloading = self.viewModel.speechModel else { return }
                        self.viewModel.speechModel = .downloading(progress: min(max(progress, 0), 1))
                    }
                }
                self.viewModel.speechModel = .ready
                self.sessions.speechModelBecameReady()
            } catch {
                Log.error("speech model: \(error.localizedDescription)")
                self.viewModel.speechModel = .failed(message: error.localizedDescription)
            }
        }
    }

    /// Asks for the project folder `claude -p` runs in, and remembers it.
    private func chooseProject(then done: @escaping @MainActor (URL?) -> Void) {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.title = "Choose the project folder"
        panel.message = "Claude Code runs in this folder when you send a session."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let current = viewModel.projectFolder { panel.directoryURL = current }
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, let url = panel.url else { done(nil); return }
                self.viewModel.projectFolder = url
                self.settings.projectPath = url.path
                self.settings.save()
                done(url)
            }
        }
    }

    @objc private func openSettings(_ sender: Any?) {
        settingsWindow.show()
    }

    /// An accessory app still needs a main menu for ⌘C/⌘V/⌘A/⌘Z in its text fields.
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let settingsItem = appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Show & Tell", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }
}
