import Foundation
import ShowTellCore
import SwiftUI

/// Everything the Show & Tell windows show, plus the actions they can trigger.
///
/// The app (`SessionController`) owns the real state machine: it writes the `@Published` properties and sets the
/// action closures. The views only read state and call actions; they never talk to capture, voice or Claude directly.
/// All action closures default to no-ops so the UI can be previewed or run before it is wired.
@MainActor
public final class ShowTellViewModel: ObservableObject {

    // MARK: - State types

    /// What the app is doing right now.
    public enum Mode: Equatable, Sendable {
        /// Waiting. Hold ⌃⌥ for a quick shot, ⌃⌥S for a session.
        case idle
        /// A ⌃⌥ hold is in progress without a session.
        case quickShot
        /// A session is recording the screen and the mic.
        case recording(started: Date, moments: Int)
        /// The review panel is open on a finished session or quick shot.
        case reviewing
        /// `claude -p` is running for the session under review.
        case sending
    }

    /// Whether the `claude` CLI is present and signed in.
    public enum ClaudeStatus: Equatable, Sendable {
        /// Not checked yet.
        case unknown
        /// No `claude` executable was found.
        case cliMissing
        /// The CLI exists but `claude auth status` says nobody is signed in.
        case signedOut
        /// Signed in; `label` is something to show, e.g. "you@example.com · Max".
        case signedIn(label: String)
    }

    /// The macOS privacy permissions Show & Tell needs.
    public enum PermissionKind: String, CaseIterable, Sendable {
        case accessibility
        case screenRecording
        case microphone

        /// A human readable name.
        public var title: String {
            switch self {
            case .accessibility: return "Accessibility"
            case .screenRecording: return "Screen Recording"
            case .microphone: return "Microphone"
            }
        }

        /// Why the app needs it, shown in the setup checklist.
        public var reason: String {
            switch self {
            case .accessibility: return "Sees the ⌃⌥ shortcut and what is under the pointer."
            case .screenRecording: return "Takes the screenshots and records sessions."
            case .microphone: return "Hears what you say, transcribed on this Mac by Parakeet."
            }
        }

        /// SF Symbol name.
        public var symbol: String {
            switch self {
            case .accessibility: return "accessibility"
            case .screenRecording: return "rectangle.dashed.badge.record"
            case .microphone: return "mic"
            }
        }
    }

    /// Which permissions are granted.
    public struct Permissions: Equatable, Sendable {
        public var accessibility: Bool
        public var screenRecording: Bool
        public var microphone: Bool
        public init(accessibility: Bool = false, screenRecording: Bool = false, microphone: Bool = false) {
            self.accessibility = accessibility; self.screenRecording = screenRecording; self.microphone = microphone
        }
        /// Whether `kind` is granted.
        public func granted(_ kind: PermissionKind) -> Bool {
            switch kind {
            case .accessibility: return accessibility
            case .screenRecording: return screenRecording
            case .microphone: return microphone
            }
        }
        /// All three granted.
        public var all: Bool { accessibility && screenRecording && microphone }
    }

    /// The on-device Parakeet TDT v3 speech model.
    public enum SpeechModelState: Equatable, Sendable {
        case notDownloaded
        /// `progress` is 0…1.
        case downloading(progress: Double)
        case ready
        case failed(message: String)
    }

    /// The `--permission-mode` handed to `claude -p`.
    ///
    /// `claude -p` runs without a terminal, so nothing can be asked during a run: in `default` mode every edit or
    /// command is simply refused. That is why it is offered as "Read only", and `acceptEdits` is the app's default.
    public enum PermissionMode: String, CaseIterable, Identifiable, Sendable {
        case acceptEdits = "acceptEdits"
        case `default` = "default"
        case plan = "plan"

        public var id: String { rawValue }

        /// A short label for the picker.
        public var title: String {
            switch self {
            case .acceptEdits: return "Allow edits"
            case .default: return "Read only (no edits)"
            case .plan: return "Plan only"
            }
        }

        /// One line on what the mode does, for help text.
        public var detail: String {
            switch self {
            case .acceptEdits: return "Claude may edit files in the project folder. Shell commands are still refused."
            case .default: return "Claude reads and answers; any edit or command is refused (nothing can be asked during a run)."
            case .plan: return "Claude only plans what it would change."
            }
        }
    }

    /// The state of the `claude -p` run for the session under review.
    public enum RunState: Equatable, Sendable {
        case idle
        /// Streaming: the reply text so far and one line per tool call.
        case running(text: String, tools: [String])
        /// Done. `cost` is in US dollars when Claude reported it.
        case finished(text: String, isError: Bool, cost: Double?)
        /// The run could not start or crashed.
        case failed(message: String)
    }

    // MARK: - Published state

    /// What the app is doing.
    @Published public var mode: Mode = .idle
    /// The session being recorded or reviewed.
    @Published public var session: Session?
    /// The folder of `session` (holds moment-<n>.jpg, screen.mp4, …).
    @Published public var sessionFolder: URL?
    /// Phrases still waiting for Parakeet.
    @Published public var transcribingCount: Int = 0
    /// The live mic level. Not `@Published`: it changes 20 times a second during every hold and recording, and
    /// publishing it re-ran the body of every view observing the view model (the menu card, the review, Settings).
    /// Only the leaf views that draw it (`LiveLevelMeter(mic:)`, `LoopGlyph(mic:)`) observe it.
    public let mic = MicLevel()
    /// The display the running session records (set by the app when a session starts), so the recording pill shows
    /// on that display. Not published: read when the pill is placed.
    public var recordingDisplayID: CGDirectDisplayID?
    /// The mic level, 0…1 (forwards to `mic.value`; writing it doesn't publish a view-model change).
    public var micLevel: Float {
        get { mic.value }
        set { if mic.value != newValue { mic.value = newValue } }
    }
    /// Whether `claude` is installed and signed in.
    @Published public var claudeStatus: ClaudeStatus = .unknown
    /// Whether the Show & Tell MCP server is registered with Claude Code (and points at this app's server).
    @Published public var mcpInstalled: Bool = false
    /// A server named "show-and-tell" is registered, but its command is not this app's server (the app moved or was
    /// rebuilt elsewhere): `installMCP` re-registers it.
    @Published public var mcpStale: Bool = false
    /// The Show & Tell MCP server in the Claude desktop app's config (`claude_desktop_config.json`).
    public enum DesktopMCPState: Equatable, Sendable {
        case unknown
        /// The Claude app isn't installed.
        case notInstalled
        case disconnected
        case connected
        /// Our entry runs another command (the app moved): Connect rewrites it.
        case stale(command: String?)
    }
    /// Whether the Claude desktop app runs this app's MCP server.
    @Published public var desktopMCP: DesktopMCPState = .unknown
    /// Set after Connect / Update in this run of the app: the Claude app only reads its config at launch.
    @Published public var desktopMCPNeedsRestart: Bool = false
    /// Why the sign-in shown is not usable as is, e.g. "Using an API key; sign in with Claude instead". Nil when fine.
    @Published public var claudeAuthNote: String?
    /// A `claude -p` run is in flight, for whichever session (not only the one on screen).
    @Published public var claudeBusy: Bool = false
    /// A stopped session is being finished (video closed, frames taken): starting another or opening one waits.
    @Published public var isFinishing: Bool = false
    /// Which privacy permissions are granted.
    @Published public var permissions = Permissions()
    /// Permissions asked for once already, so a missing one is likely a stale System Settings entry (an ad-hoc signed
    /// rebuild no longer matches it) rather than one never granted.
    @Published public var permissionsAsked: Set<PermissionKind> = []
    /// The Parakeet model's state.
    @Published public var speechModel: SpeechModelState = .notDownloaded
    /// The folder `claude -p` runs in.
    @Published public var projectFolder: URL?
    /// The permission mode for `claude -p`. Changed by the picker in the review panel; observe `$permissionMode` to
    /// persist it.
    @Published public var permissionMode: PermissionMode = .acceptEdits
    /// The `claude -p` run for the session under review.
    @Published public var run: RunState = .idle
    /// Recent sessions, newest first, for the menu.
    @Published public var recentSessions: [Session] = []
    /// ⌃⌥ is physically held right now (a quick shot or a session moment in progress). Optional: the app sets it on
    /// `.holdBegan` and clears it on `.captured` / `.cancelled`; `visualState` (Motion/AppVisualState.swift) shows
    /// `.armed` / a holding session from it. Left false, the UI simply never shows the armed look.
    @Published public var holdActive: Bool = false
    /// Settings › General › Menu bar icon: animate the menu bar mark, or keep it still (Reduce Motion also keeps it
    /// still). Set by the app from settings.json; the status item reads it.
    @Published public var menuBarIconStyle: MenuBarIconStyle = .animated
    /// A short note after Open in Claude / Copy folder path ("Preparing…", "Copied — press ⌘V in a new Claude chat"),
    /// for the review panel to show briefly. Nil when there is nothing to say.
    @Published public var chatExportStatus: String?

    // MARK: - Actions (set by the app)

    /// Start a session (menu button). ⌃⌥S is handled by the app directly.
    public var startSession: () -> Void = {}
    /// Stop the running session (pill or menu); the app then opens the review panel.
    public var stopSession: () -> Void = {}
    /// Throw away the session under review (deletes its folder) and close the panel.
    public var discard: () -> Void = {}
    /// Delete the moment with this id. `session` has already been updated in place; persist it.
    public var deleteMoment: (Int) -> Void = { _ in }
    /// The person edited phrase `id` to `text`. `session` has already been updated in place; persist it.
    public var updatePhrase: (Int, String) -> Void = { _, _ in }
    /// The person edited the note of moment `momentId`. `session` has already been updated in place; persist it.
    public var updateNote: (Int, String) -> Void = { _, _ in }
    /// The person edited the ask. `session` has already been updated in place; persist it.
    public var updateAsk: (String) -> Void = { _ in }
    /// Show an open panel to pick the project folder, then set `projectFolder`.
    public var chooseProject: () -> Void = {}
    /// Send the session to Claude Code with `claude -p` in `projectFolder` using `permissionMode`.
    public var send: () -> Void = {}
    /// Send a follow-up message, resuming the Claude session (`--resume`).
    public var sendFollowUp: (String) -> Void = { _ in }
    /// Stop the running `claude -p`.
    public var cancelRun: () -> Void = {}
    /// Open Terminal on `claude --resume <id>` in the project folder.
    public var continueInTerminal: () -> Void = {}
    /// Open an earlier session (by id) in the review panel.
    public var openSession: (String) -> Void = { _ in }
    /// Reveal the session folder in Finder.
    public var openSessionFolder: () -> Void = {}
    /// Open the session's screen.mp4.
    public var openVideo: () -> Void = {}
    /// Open in Claude: copy the session under review (ask, timeline, transcript as text + key images) to the pasteboard
    /// and open the Claude app (or claude.ai). Sets `chatExportStatus` ("Copied — press ⌘V in a new Claude chat").
    public var openInClaude: () -> Void = {}
    /// Copy the session folder's path to the pasteboard (for Claude Code or Cowork). Sets `chatExportStatus`.
    public var copyFolderPath: () -> Void = {}
    /// The Claude Code sessions open right now, for "Send to Open Session".
    public var listOpenSessions: () -> [OpenSessionChoice] = { [] }
    /// Hand the session under review to the open Claude Code session with this id: pushed straight in when it listens
    /// on the show-and-tell channel, else copied for a paste. Sets `chatExportStatus`.
    public var sendToOpenSession: (String) -> Void = { _ in }
    /// After a reply: capture each moment's place on screen as it is now and ask Claude, as a follow-up, whether it
    /// matches the ask.
    public var checkResult: () -> Void = {}
    /// Write `bug-report/` (Markdown + a GIF or still per moment), reveal it and copy the Markdown. Sets `chatExportStatus`.
    public var exportBugReport: () -> Void = {}
    /// Start `claude auth login --claudeai` (opens Terminal).
    public var signIn: () -> Void = {}
    /// Re-check the CLI and sign-in state.
    public var refreshClaude: () -> Void = {}
    /// Register the MCP server with Claude Code (`claude mcp add --scope user …`), replacing a stale registration.
    public var installMCP: () -> Void = {}
    /// Add the MCP server to the Claude desktop app's config (backs it up first). Only from a click.
    public var connectDesktopMCP: () -> Void = {}
    /// Remove only our server from the Claude desktop app's config. Only from a click.
    public var disconnectDesktopMCP: () -> Void = {}
    /// Ask macOS for a permission. Only ever called from a button the person clicked.
    public var requestPermission: (PermissionKind) -> Void = { _ in }
    /// Download the Parakeet model.
    public var downloadSpeechModel: () -> Void = {}
    /// Open the setup checklist window.
    public var showOnboarding: () -> Void = {}
    /// Open the Settings window (⌘, from the app, the gear in the menu bar panel, the setup window). Optionally on a
    /// pane, e.g. `.claude`.
    public var showSettings: (SettingsPane?) -> Void = { _ in }
    /// The review panel was closed by the person (close button or Esc). The session stays on disk.
    public var reviewClosed: () -> Void = {}
    /// Quit the app.
    public var quit: () -> Void = {}

    public init() {}

    /// Moment deletes in the review that can still be undone (ReviewView's Undo bar).
    let pendingDeletions = PendingDeletions()

    /// Commits deletes still waiting for Undo to the session on screen. The app calls this before it replaces
    /// `session` (another session or quick shot, a recent opened from the menu) and before quitting, so a deleted
    /// moment never comes back.
    public func commitPendingEdits() {
        pendingDeletions.commit(to: self)
    }

    // MARK: - Edits that keep `session` in step with the UI

    /// Changes a phrase's text locally (marking it edited) and reports it through `updatePhrase`.
    public func editPhrase(id: Int, text: String) {
        guard var s = session, let i = s.phrases.firstIndex(where: { $0.id == id }) else { return }
        guard s.phrases[i].text != text else { return }
        s.phrases[i].text = text
        s.phrases[i].edited = true
        session = s
        updatePhrase(id, text)
    }

    /// Changes a moment's note locally and reports it through `updateNote`.
    public func editNote(momentId: Int, text: String) {
        guard var s = session, let i = s.moments.firstIndex(where: { $0.id == momentId }) else { return }
        guard s.moments[i].note != text else { return }
        s.moments[i].note = text
        session = s
        updateNote(momentId, text)
    }

    /// Changes the ask locally and reports it through `updateAsk`.
    public func editAsk(_ text: String) {
        guard var s = session, s.ask != text else { return }
        s.ask = text
        session = s
        updateAsk(text)
    }

    /// Removes a moment locally (its phrases become narration) and reports it through `deleteMoment`.
    public func removeMoment(id: Int) {
        guard var s = session else { return }
        s.moments.removeAll { $0.id == id }
        s.frames.removeAll { $0.momentId == id }
        for i in s.phrases.indices where s.phrases[i].momentId == id { s.phrases[i].momentId = nil }
        session = s
        deleteMoment(id)
    }

    // MARK: - Derived

    /// Whether a `claude -p` run is in flight for the session on screen.
    public var isRunning: Bool {
        if case .running = run { return true }
        return false
    }

    /// Whether the run on screen can be sent again: it failed, or finished with an error.
    public var canRetry: Bool {
        switch run {
        case .failed: return true
        case .finished(_, let isError, _): return isError
        default: return false
        }
    }

    /// Whether the person is signed in to Claude.
    public var isSignedIn: Bool {
        if case .signedIn = claudeStatus { return true }
        return false
    }

    /// Phrases waiting for Parakeet that will actually be transcribed: 0 when the model is not downloaded or failed
    /// (the phrases wait indefinitely then), so the "transcribing" look never animates without end.
    public var activeTranscribingCount: Int {
        switch speechModel {
        case .ready, .downloading: return transcribingCount
        case .notDownloaded, .failed: return 0
        }
    }

    /// Why Send is disabled, or nil when it can be pressed.
    public var sendBlocker: String? {
        guard let session else { return "No session" }
        if isRunning { return "Claude is working" }
        if claudeBusy { return "Claude is still working on another session" }
        if isFinishing { return "Saving the session…" }
        switch claudeStatus {
        case .cliMissing: return "Install Claude Code first"
        case .signedOut: return "Sign in with Claude first"
        default: break
        }
        if transcribingCount > 0 {
            // Wait for what was said, unless the model can't come (not downloaded, or it failed).
            switch speechModel {
            case .ready, .downloading: return "Still transcribing what you said…"
            default: break
            }
        }
        if session.ask.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Type what Claude should do" }
        if projectFolder == nil { return "Choose a project folder" }
        return nil
    }

    /// Whether Send can be pressed.
    public var canSend: Bool { sendBlocker == nil }

    /// Claude answered without an error and can be asked to check its work against the screen.
    public var canCheckResult: Bool {
        guard session?.claudeSessionId != nil, case .finished(_, let isError, _) = run else { return false }
        return !isError
    }

    /// Whether every setup item is done.
    public var setupComplete: Bool {
        permissions.all && speechModel == .ready && isSignedIn
    }

    /// The Claude Code tools (MCP server) need the person: Claude Code is there, but our server is not registered or
    /// its registration points at an old copy of the app. False while Claude is still being checked.
    public var mcpNeedsAction: Bool {
        switch claudeStatus {
        case .unknown, .cliMissing: return false
        case .signedOut, .signedIn: return mcpStale || !mcpInstalled
        }
    }
}

/// The live mic level 0…1, observed (Observation) only by the views that read it, so a 20 Hz meter never invalidates
/// anything else.
@MainActor
@Observable
public final class MicLevel {
    public var value: Float = 0
    public init() {}
}

/// One open Claude Code session in the "Send to Open Session" menu.
public struct OpenSessionChoice: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    /// Its folder, abbreviated.
    public var detail: String
    /// Pushed straight in (it listens on the show-and-tell channel); otherwise copied for a paste.
    public var direct: Bool
    public init(id: String, title: String, detail: String, direct: Bool) {
        self.id = id; self.title = title; self.detail = detail; self.direct = direct
    }
}
