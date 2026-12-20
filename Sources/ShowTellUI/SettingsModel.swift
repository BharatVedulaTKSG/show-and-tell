import Foundation
import ShowTellCore
import SwiftUI

// What the Settings window shows and the actions it can trigger. Like `ShowTellViewModel`, the app owns the real
// behaviour: it writes these values (from settings.json and the system) and sets the action closures. The window only
// reads values and calls actions. Claude sign-in, MCP, the project folder, the permission mode and the speech model are
// not repeated here: the window reads them from `ShowTellViewModel`.

/// The panes of the Settings window, in sidebar order.
public enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general, shortcuts, recording, voice, claude, storage

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "General"
        case .shortcuts: return "Shortcuts"
        case .recording: return "Recording"
        case .voice: return "Voice"
        case .claude: return "Claude Code"
        case .storage: return "Storage"
        }
    }

    /// SF Symbol for the sidebar.
    public var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "command"
        case .recording: return "record.circle"
        case .voice: return "waveform"
        case .claude: return "sparkle"
        case .storage: return "internaldrive"
        }
    }
}

/// How the menu bar icon behaves.
public enum MenuBarIconStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The mark breathes while recording and morphs between states.
    case animated
    /// A still icon that only changes its symbol.
    case still = "static"

    public var id: String { rawValue }
    public var title: String { self == .animated ? "Animated" : "Static" }
}

/// Which display a session records.
public enum RecordingDisplay: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The display under the pointer when the session starts.
    case underPointer = "pointer"
    /// The main display (the one with the menu bar).
    case main

    public var id: String { rawValue }
    public var title: String { self == .underPointer ? "Display under the pointer" : "Main display" }
}

/// What happens to a session's screen.mp4.
public enum VideoRetention: String, CaseIterable, Identifiable, Codable, Sendable {
    case keep
    /// Videos of sessions older than 7 days are deleted (stills and transcripts stay).
    case week
    /// The video is deleted once Claude Code has answered (stills and transcripts stay).
    case afterSend

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .keep: return "Keep"
        case .week: return "Delete after 7 days"
        case .afterSend: return "Delete after sending"
        }
    }
}

/// `SMAppService.mainApp` as the window shows it.
public enum LoginItemState: Equatable, Sendable {
    case off
    case on
    /// Registered, but the person has to allow it in System Settings › General › Login Items.
    case needsApproval
    /// Can't be registered (e.g. the app runs outside its bundle). `reason` says why.
    case unavailable(reason: String)

    public var isOn: Bool { self == .on || self == .needsApproval }
}

/// One microphone the person can pick.
public struct MicrophoneOption: Identifiable, Hashable, Sendable {
    /// `AVCaptureDevice.uniqueID`.
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// The session store as the Storage pane shows it.
public struct StorageSummary: Equatable, Sendable {
    /// When each stored session started (the one recording is left out).
    public var startDates: [Date]
    /// Bytes on disk, nil while counting.
    public var bytes: Int64?
    public init(startDates: [Date] = [], bytes: Int64? = nil) { self.startDates = startDates; self.bytes = bytes }

    public var sessionCount: Int { startDates.count }

    /// Sessions that started more than `days` days before `now`.
    public func count(olderThan days: Int, now: Date = Date()) -> Int {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return startDates.filter { $0 < cutoff }.count
    }

    /// "1.2 GB", or "Counting…".
    public var sizeText: String {
        guard let bytes else { return "Counting…" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// The state of the MCP registration, from `ShowTellViewModel`.
public enum MCPConnection: Equatable, Sendable {
    case connected, stale, disconnected, working
}

/// Everything the Settings window shows that `ShowTellViewModel` doesn't.
@MainActor
public final class SettingsModel: ObservableObject {
    // General
    @Published public var loginItem: LoginItemState = .off
    @Published public var showRecordingPill: Bool = true
    @Published public var playSounds: Bool = true
    /// Claude › send a quick shot as soon as it's captured, with what was said as the ask.
    @Published public var sendQuickShotsRightAway: Bool = false
    @Published public var menuBarIconStyle: MenuBarIconStyle = .animated
    /// The pointer trail's width and colours (General › Pointer trail).
    @Published public var trailAppearance: TrailAppearance = .default

    // Recording
    @Published public var recordVideo: Bool = true
    @Published public var recordingDisplay: RecordingDisplay = .underPointer
    @Published public var videoRetention: VideoRetention = .keep
    @Published public var showCursor: Bool = true

    // Voice
    /// Nil = the system default input.
    @Published public var microphoneID: String?
    @Published public var microphones: [MicrophoneOption] = []
    /// Size of the Parakeet files on disk, nil when there are none.
    @Published public var modelBytes: Int64?
    /// Where the model files live.
    @Published public var modelFolder: URL?

    // Claude Code
    /// An MCP connect/disconnect or sign-in/out is in flight.
    @Published public var claudeWorking: Bool = false
    /// The exact command to register the MCP server by hand.
    @Published public var mcpManualCommand: String = "claude mcp add --scope user show-and-tell -- \"/Applications/Show & Tell.app/Contents/MacOS/show-and-tell-mcp\""

    // Storage
    @Published public var sessionsFolder: URL?
    @Published public var storage = StorageSummary()
    @Published public var cleanupDays: Int = 30

    /// The pane on screen.
    @Published public var pane: SettingsPane = .general

    // MARK: - Actions (set by the app)

    public var setLaunchAtLogin: (Bool) -> Void = { _ in }
    /// Opens System Settings › General › Login Items.
    public var openLoginItems: () -> Void = {}
    /// Re-reads the microphone list (also done when the Voice pane appears).
    public var refreshMicrophones: () -> Void = {}
    /// Deletes the model files and downloads them again.
    public var redownloadModel: () -> Void = {}
    /// Deletes the model files (asks first in the window).
    public var deleteModel: () -> Void = {}
    public var revealModel: () -> Void = {}
    /// `claude auth logout` (asks first in the window).
    public var signOut: () -> Void = {}
    /// `claude mcp remove show-and-tell --scope user`, only from a click.
    public var disconnectMCP: () -> Void = {}
    public var revealSessions: () -> Void = {}
    /// Re-counts the store.
    public var refreshStorage: () -> Void = {}
    /// Deletes sessions older than the given number of days; returns how many went (asks first in the window).
    public var deleteSessionsOlderThan: (Int) -> Int = { _ in 0 }
    /// Deletes every session (asks first in the window); returns how many went.
    public var deleteAllSessions: () -> Int = { 0 }

    public init() {}
}
