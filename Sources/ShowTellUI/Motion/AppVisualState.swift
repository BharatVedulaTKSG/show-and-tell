import Foundation
import SwiftUI

/// The one visual state every Show & Tell surface (menu bar icon, status capsule, pill, review footer) renders.
///
/// It is derived from `ShowTellViewModel` by `visualState`, so all surfaces agree and morph at the same moment. Views
/// animate on `kind` (payload-free) for shape changes and on the payload for content changes (counters, text).
public enum AppVisualState: Equatable, Sendable {
    /// Setup is not finished (permissions, speech model or Claude sign-in). `missing` names what is left.
    case needsSetup(missing: String)
    /// Waiting. Hold ⌃⌥ for a quick shot, ⌃⌥S for a session.
    case idle
    /// ⌃⌥ is held outside a session: the pointer is being followed and the mic is listening.
    case armed
    /// A quick shot is being captured (the hold ended, the screenshot and transcript are being made).
    case quickShot
    /// A session is recording. Elapsed time is `elapsed(at:)` from `started` (it changes every second, so it is not
    /// stored); `transcribing` is the number of phrases still waiting for Parakeet; `holding` is true while ⌃⌥ is held
    /// to add a moment.
    case recording(started: Date, moments: Int, transcribing: Int, holding: Bool)
    /// The session was stopped and is being finished (video closed, frames taken).
    case finishing
    /// The review panel is open. `transcribing` phrases are still on their way.
    case reviewing(transcribing: Int)
    /// `claude -p` is running; `progress` is a one-line status ("Thinking…", the last tool call).
    case sending(progress: String)
    /// The run ended. `ok` is false when it failed or Claude reported an error; `message` says why.
    case done(ok: Bool, message: String?)

    /// The state without its payload: animate shape changes on this.
    public enum Kind: Hashable, Sendable, CaseIterable {
        case needsSetup, idle, armed, quickShot, recording, finishing, reviewing, sending, done, failed
    }

    /// The payload-free kind. A failed `done` is its own kind because it looks different.
    public var kind: Kind {
        switch self {
        case .needsSetup: return .needsSetup
        case .idle: return .idle
        case .armed: return .armed
        case .quickShot: return .quickShot
        case .recording: return .recording
        case .finishing: return .finishing
        case .reviewing: return .reviewing
        case .sending: return .sending
        case .done(let ok, _): return ok ? .done : .failed
        }
    }

    /// Seconds recorded at `date` while recording, else 0.
    public func elapsed(at date: Date = .now) -> TimeInterval {
        if case .recording(let started, _, _, _) = self { return max(0, date.timeIntervalSince(started)) }
        return 0
    }

    /// Moments captured so far while recording, else 0.
    public var moments: Int {
        if case .recording(_, let n, _, _) = self { return n }
        return 0
    }

    /// Phrases still being transcribed (recording or reviewing), else 0.
    public var transcribing: Int {
        switch self {
        case .recording(_, _, let n, _), .reviewing(let n): return n
        default: return 0
        }
    }

    /// Whether ⌃⌥ is held (armed, or holding during a session).
    public var isHolding: Bool {
        switch self {
        case .armed: return true
        case .recording(_, _, _, let holding): return holding
        default: return false
        }
    }

    /// A short label for accessibility and tooltips.
    public var accessibilityLabel: String {
        switch self {
        case .needsSetup(let missing): return "Show & Tell needs setup: \(missing)"
        case .idle: return "Show & Tell, ready"
        case .armed: return "Listening"
        case .quickShot: return "Capturing"
        case .recording(_, let moments, _, _): return "Recording, \(Format.moments(moments))"
        case .finishing: return "Saving the session"
        case .reviewing: return "Ready to review"
        case .sending(let progress): return "Sending to Claude: \(progress)"
        case .done(let ok, let message): return ok ? "Sent to Claude" : "Failed: \(message ?? "the run failed")"
        }
    }
}

extension ShowTellViewModel {
    /// The visual state every surface renders, derived from `mode`, `run`, `isFinishing`, setup and `holdActive`.
    public var visualState: AppVisualState {
        if isFinishing { return .finishing }
        switch mode {
        case .recording(let started, let moments):
            return .recording(started: started, moments: moments, transcribing: activeTranscribingCount,
                              holding: holdActive)
        case .quickShot:
            return holdActive ? .armed : .quickShot
        case .sending:
            return runVisualState ?? .sending(progress: "Starting…")
        case .reviewing:
            return runVisualState ?? .reviewing(transcribing: activeTranscribingCount)
        case .idle:
            if holdActive { return .armed }
            // Don't flash "needs setup" at launch before the first check has come back.
            if claudeStatus != .unknown, !setupComplete { return .needsSetup(missing: setupMissing) }
            return .idle
        }
    }

    /// The run's state when it is not idle.
    private var runVisualState: AppVisualState? {
        switch run {
        case .idle: return nil
        case .running(let text, let tools):
            if let last = tools.last { return .sending(progress: last) }
            return .sending(progress: text.isEmpty ? "Thinking…" : "Writing…")
        case .finished(_, let isError, _):
            return .done(ok: !isError, message: isError ? "Claude reported an error" : nil)
        case .failed(let message):
            return .done(ok: false, message: message)
        }
    }

    /// What setup still lacks, in a few words.
    private var setupMissing: String {
        var missing: [String] = []
        for kind in PermissionKind.allCases where !permissions.granted(kind) { missing.append(kind.title) }
        if speechModel != .ready { missing.append("speech model") }
        if !isSignedIn { missing.append("Claude sign-in") }
        return missing.isEmpty ? "setup" : missing.joined(separator: ", ")
    }
}
