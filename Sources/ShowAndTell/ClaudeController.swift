import AppKit
import ShowTellClaude
import ShowTellCore
import ShowTellUI

/// Adapts ShowTellClaude to the view model: the CLI and sign-in state, the MCP server registration, and the
/// `claude -p` runs (send, follow-up, stop, Continue in Terminal).
@MainActor
final class ClaudeController {
    private let viewModel: ShowTellViewModel
    private let runner = ClaudeRunner()
    /// The claude executable once found.
    private(set) var cli: URL?
    private var signInPoll: Timer?
    private var refreshing = false
    /// The run in flight, and the Show & Tell session it belongs to.
    private var current: (run: ClaudeRun, sessionId: String)?
    /// The last run state of each session, so reopening a session shows its reply.
    private var runStates: [String: ShowTellViewModel.RunState] = [:]

    /// Persists a change to a session (by id), whether or not it is the one on screen.
    var mutateSession: (String, (inout Session) -> Void) -> Void = { _, _ in }
    /// Called when a run ends, so the app can update its mode.
    var runEnded: () -> Void = {}

    init(viewModel: ShowTellViewModel) {
        self.viewModel = viewModel
    }

    // MARK: - CLI and sign-in

    /// Finds the CLI and checks its sign-in and whether the MCP server is registered. Runs the CLI off the main thread.
    func refresh(completion: (@MainActor (Bool) -> Void)? = nil) {
        refreshDesktopMCP()
        guard !refreshing else { completion?(viewModel.isSignedIn); return }
        refreshing = true
        Task.detached(priority: .userInitiated) {
            let cli = ClaudeCLI.locate()
            let server = await MainActor.run { Self.mcpServerPath() }
            let (status, mcp): (ClaudeAuthStatus?, MCPInstaller.Registration)
            if let cli {
                (status, mcp) = (await ClaudeAuth.status(cli: cli), await MCPInstaller.registration(cli: cli, serverPath: server))
            } else {
                (status, mcp) = (nil, .missing)
            }
            await MainActor.run {
                self.refreshing = false
                self.cli = cli
                self.viewModel.claudeAuthNote = nil
                if cli == nil {
                    self.viewModel.claudeStatus = .cliMissing
                } else if let status, status.usesClaudeAccount {
                    self.viewModel.claudeStatus = .signedIn(label: status.summary)
                } else {
                    // An API key or Console login is not a Claude sign-in: runs would bill it. Ask for the real one.
                    if let status, status.loggedIn {
                        self.viewModel.claudeAuthNote = "Claude Code is using an API key; sign in with Claude instead"
                    }
                    self.viewModel.claudeStatus = .signedOut
                }
                self.viewModel.mcpInstalled = mcp == .current
                if case .stale = mcp { self.viewModel.mcpStale = true } else { self.viewModel.mcpStale = false }
                completion?(self.viewModel.isSignedIn)
            }
        }
    }

    /// Opens Terminal on `claude auth login`, then checks every 2 s for up to 3 minutes until signed in.
    func signIn() {
        withCLI { cli in
            do {
                try ClaudeAuth.signIn(cli: cli)
            } catch {
                Alerts.show("Couldn't open Terminal", error.localizedDescription)
                return
            }
            self.signInPoll?.invalidate()
            let deadline = Date().addingTimeInterval(180)
            self.signInPoll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { timer in
                MainActor.assumeIsolated {
                    if Date() > deadline { timer.invalidate(); self.signInPoll = nil; return }
                    self.refresh { signedIn in
                        if signedIn { timer.invalidate(); self.signInPoll = nil }
                    }
                }
            }
        }
    }

    /// Registers the bundled `show-and-tell-mcp` with Claude Code (`claude mcp add --scope user …`).
    func installMCP() {
        guard let server = Self.mcpServerPath() else {
            Alerts.show("MCP server not found", "show-and-tell-mcp should sit next to the app's executable. Rebuild with scripts/build-app.sh.")
            return
        }
        withCLI { cli in
            Task {
                do {
                    switch await MCPInstaller.registration(cli: cli, serverPath: server) {
                    case .current: break
                    case .missing: try await MCPInstaller.install(cli: cli, serverPath: server)
                    case .stale: try await MCPInstaller.reinstall(cli: cli, serverPath: server)
                    }
                } catch {
                    Alerts.show("Couldn't connect Claude Code", error.localizedDescription)
                }
                self.refresh()
            }
        }
    }

    // MARK: - Claude desktop app

    private let desktopMCP = ClaudeDesktopMCP()

    /// Reads the Claude app's config (a small local file) and updates `viewModel.desktopMCP`.
    func refreshDesktopMCP() {
        let state: ShowTellViewModel.DesktopMCPState
        switch desktopMCP.status(serverPath: Self.mcpServerPath()) {
        case .notInstalled: state = .notInstalled
        case .disconnected: state = .disconnected
        case .connected: state = .connected
        case .stale(let command): state = .stale(command: command)
        }
        if viewModel.desktopMCP != state { viewModel.desktopMCP = state }
    }

    /// Adds the bundled server to the Claude app's config. Only from the person's click.
    func connectDesktopMCP() {
        guard let server = Self.mcpServerPath() else {
            Alerts.show("MCP server not found", "show-and-tell-mcp should sit next to the app's executable. Rebuild with scripts/build-app.sh.")
            return
        }
        do {
            try desktopMCP.connect(serverPath: server)
            viewModel.desktopMCPNeedsRestart = true
        } catch {
            Alerts.show("Couldn't connect the Claude app", error.localizedDescription)
        }
        refreshDesktopMCP()
    }

    /// Removes only Show & Tell's server from the Claude app's config. Only from the person's click.
    func disconnectDesktopMCP() {
        do {
            try desktopMCP.disconnect()
            viewModel.desktopMCPNeedsRestart = false
        } catch {
            Alerts.show("Couldn't disconnect the Claude app", error.localizedDescription)
        }
        refreshDesktopMCP()
    }

    /// Runs `body` with the CLI, finding it first if needed; tells the person how to install it when it is missing.
    private func withCLI(_ body: @escaping @MainActor (URL) -> Void) {
        if let cli { body(cli); return }
        refresh { _ in
            if let cli = self.cli { body(cli) } else { Alerts.claudeMissing() }
        }
    }

    /// The bundled MCP server: next to the app's executable (Contents/MacOS in the bundle, or the SwiftPM build folder
    /// when running unbundled).
    static func mcpServerPath() -> String? {
        let fm = FileManager.default
        if let url = Bundle.main.url(forAuxiliaryExecutable: "show-and-tell-mcp"), fm.isExecutableFile(atPath: url.path) {
            return url.path
        }
        let sibling = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            .deletingLastPathComponent().appendingPathComponent("show-and-tell-mcp")
        if fm.isExecutableFile(atPath: sibling.path) { return sibling.path }
        if let exe = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("show-and-tell-mcp"),
           fm.isExecutableFile(atPath: exe.path) {
            return exe.path
        }
        return nil
    }

    // MARK: - Runs

    var isRunning: Bool { current != nil }

    /// The run state to show for a session being opened.
    func runState(for sessionId: String) -> ShowTellViewModel.RunState {
        runStates[sessionId] ?? .idle
    }

    /// Sends `session` (its prompt.md content) to `claude -p` in `project`.
    func send(session: Session, folder: URL, project: URL) {
        let prompt = PromptBuilder.claudePrompt(session: session, folder: folder)
        start(prompt: prompt, resume: nil, session: session, folder: folder, project: project)
    }

    /// Sends a follow-up message, resuming the Claude session.
    func followUp(_ text: String, session: Session, folder: URL, project: URL) {
        guard let resume = session.claudeSessionId else { return }
        start(prompt: text, resume: resume, session: session, folder: folder, project: project)
    }

    private func start(prompt: String, resume: String?, session: Session, folder: URL, project: URL) {
        guard current == nil else { return }
        let request = ClaudeRequest(prompt: prompt, cwd: project, addDirs: [folder], resumeSessionId: resume,
                                    permissionMode: viewModel.permissionMode.rawValue,
                                    mcpServerPath: Self.mcpServerPath())
        let sessionId = session.id
        var text = ""
        var tools: [String] = []
        setRun(.running(text: "", tools: []), for: sessionId)
        mutateSession(sessionId) { $0.projectPath = project.path }

        let run = runner.run(request) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch event {
                case .started(let claudeId):
                    self.mutateSession(sessionId) { $0.claudeSessionId = claudeId }
                case .textDelta(let delta):
                    text += delta
                    self.setRun(.running(text: text, tools: tools), for: sessionId)
                case .toolUse(let name, let summary):
                    tools.append(summary.isEmpty ? name : "\(name): \(summary)")
                    self.setRun(.running(text: text, tools: tools), for: sessionId)
                case .result(let resultText, let isError, let cost, let claudeId):
                    if let claudeId { self.mutateSession(sessionId) { $0.claudeSessionId = claudeId } }
                    let shown = resultText.isEmpty ? text : resultText
                    self.setRun(.finished(text: shown, isError: isError, cost: cost), for: sessionId)
                    self.finish()
                case .failed(let message):
                    self.setRun(.failed(message: message), for: sessionId)
                    self.finish()
                }
            }
        }
        current = (run, sessionId)
        viewModel.claudeBusy = true
    }

    /// Stops the run in flight (SIGINT, then SIGTERM).
    func cancel() {
        current?.run.cancel()
    }

    private func finish() {
        current = nil
        viewModel.claudeBusy = false
        runEnded()
    }

    private func setRun(_ state: ShowTellViewModel.RunState, for sessionId: String) {
        runStates[sessionId] = state
        if viewModel.session?.id == sessionId { viewModel.run = state }
    }

    /// Forgets a deleted session's run state.
    func forget(sessionId: String) {
        if current?.sessionId == sessionId { cancel() }
        runStates[sessionId] = nil
    }

    /// Opens Terminal on `claude --resume <id>` in the project folder.
    func continueInTerminal(claudeSessionId: String, project: URL?) {
        withCLI { cli in
            do {
                try TerminalLauncher.open(command: TerminalLauncher.shellCommand([cli.path, "--resume", claudeSessionId]), in: project)
            } catch {
                Alerts.show("Couldn't open Terminal", error.localizedDescription)
            }
        }
    }
}

/// Small alerts shown from the menu-bar app (which has to activate itself first).
@MainActor
enum Alerts {
    static func show(_ title: String, _ message: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    static func claudeMissing() {
        show("Claude Code isn't installed",
             "Show & Tell sends to Claude Code with your own Claude sign-in. Install it (https://claude.com/claude-code), " +
             "run `claude auth login` once, then choose Check Again.")
    }
}
