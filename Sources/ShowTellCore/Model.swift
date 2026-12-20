import CoreGraphics
import Foundation

// The shared shape of a Show & Tell recording. Every module reads and writes these; the MCP server and `claude -p`
// hand them to Claude Code. All times are seconds on the session clock (0 = when the session or quick shot began),
// all points and rects are global display points with the origin at the top left of the main display.

public enum SessionKind: String, Codable, Sendable {
    /// One ⌃⌥ hold, let go: a single moment, no video.
    case quickShot
    /// Started and ended with ⌃⌥S (or the menu): many moments, the mic on throughout, the screen recorded.
    case session
}

public struct STPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public init(_ point: CGPoint) { x = Double(point.x); y = Double(point.y) }
    public var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

public struct STRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public init(_ rect: CGRect) {
        x = Double(rect.minX); y = Double(rect.minY); width = Double(rect.width); height = Double(rect.height)
    }
    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

public struct STApp: Codable, Equatable, Sendable {
    public var name: String
    public var bundleId: String?
    public init(name: String, bundleId: String?) { self.name = name; self.bundleId = bundleId }
}

/// What Accessibility found under the pointer. `value` is never set for typed or secure fields.
public struct STElement: Codable, Equatable, Sendable {
    public var role: String?
    public var subrole: String?
    public var title: String?
    public var label: String?
    public var value: String?
    public var rect: STRect
    public init(role: String?, subrole: String?, title: String?, label: String?, value: String?, rect: STRect) {
        self.role = role; self.subrole = subrole; self.title = title; self.label = label; self.value = value; self.rect = rect
    }
}

/// One point of a trail, `t` in seconds on the session clock.
public struct STPathPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var t: Double
    public init(x: Double, y: Double, t: Double) { self.x = x; self.y = y; self.t = t }
}

public enum MomentKind: String, Codable, Sendable {
    /// Held still.
    case spot
    /// Moved: circled, underlined, dragged from one place to another.
    case trail
    /// A box dragged with ⌃⌥⌘.
    case area
}

/// One thing pointed at: a ⌃⌥ hold let go, or a box dragged.
public struct Moment: Codable, Equatable, Identifiable, Sendable {
    /// 1, 2, 3… in the order made. Kept when earlier moments are deleted, so references stay stable.
    public var id: Int
    /// When the hold began and was let go.
    public var start: Double
    public var end: Double
    public var kind: MomentKind
    /// Where the gesture ended (for an area: its middle).
    public var point: STPoint
    /// Simplified trail, at most 64 points. Empty for a spot or an area.
    public var path: [STPathPoint]
    public var area: STRect?
    /// The display the gesture ended on.
    public var display: STRect
    public var app: STApp?
    public var windowTitle: String?
    /// What was under the pointer where the gesture ended.
    public var element: STElement?
    /// What was under it where a trail began, when that differs.
    public var startElement: STElement?
    /// File name inside the session folder of the annotated screenshot (trail or pointer mark drawn on it), if taken.
    public var screenshot: String?
    /// A note the person typed for this moment in the review panel.
    public var note: String
    /// Page URL, DOM id/classes, accessibility identifier, open document: what finds the project and the code.
    public var clues: SourceClues?
    /// Where in the project this probably lives (`SourceLocator`), best first.
    public var sources: [SourceMatch]?
    public init(id: Int, start: Double, end: Double, kind: MomentKind, point: STPoint, path: [STPathPoint] = [], area: STRect? = nil,
                display: STRect, app: STApp? = nil, windowTitle: String? = nil, element: STElement? = nil, startElement: STElement? = nil,
                screenshot: String? = nil, note: String = "", clues: SourceClues? = nil, sources: [SourceMatch]? = nil) {
        self.id = id; self.start = start; self.end = end; self.kind = kind; self.point = point; self.path = path; self.area = area
        self.display = display; self.app = app; self.windowTitle = windowTitle; self.element = element; self.startElement = startElement
        self.screenshot = screenshot; self.note = note; self.clues = clues; self.sources = sources
    }
}

public struct Word: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
}

/// One stretch of speech between pauses, as Parakeet heard it.
public struct Phrase: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var start: Double
    public var end: Double
    /// What is sent: the heard text, or the person's correction.
    public var text: String
    public var words: [Word]
    /// The moment this phrase belongs to (Aligner), nil for narration between moments.
    public var momentId: Int?
    /// The person changed the text in the review panel; words then no longer match it.
    public var edited: Bool
    public init(id: Int, start: Double, end: Double, text: String, words: [Word], momentId: Int? = nil, edited: Bool = false) {
        self.id = id; self.start = start; self.end = end; self.text = text; self.words = words; self.momentId = momentId; self.edited = edited
    }
}

public struct VideoInfo: Codable, Equatable, Sendable {
    /// File name inside the session folder, e.g. "screen.mp4".
    public var file: String
    /// The session-clock time of the video's first frame: video time = session time - offset.
    public var offset: Double
    public var duration: Double
    /// The display recorded, in points.
    public var display: STRect
    public var pixelWidth: Int
    public var pixelHeight: Int
    public init(file: String, offset: Double, duration: Double, display: STRect, pixelWidth: Int, pixelHeight: Int) {
        self.file = file; self.offset = offset; self.duration = duration; self.display = display
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
    }
}

/// A still pulled from the video, kept in the session's frames/ folder.
public struct Frame: Codable, Equatable, Sendable {
    public var file: String
    public var time: Double
    public var momentId: Int?
    public init(file: String, time: Double, momentId: Int?) { self.file = file; self.time = time; self.momentId = momentId }
}

public struct Session: Codable, Equatable, Identifiable, Sendable {
    public static let formatVersion = 1
    public var version: Int
    /// Also the folder name: "2026-12-16_23-41-05".
    public var id: String
    public var kind: SessionKind
    public var startedAt: Date
    /// Session-clock seconds when it ended; nil while running.
    public var duration: Double?
    public var moments: [Moment]
    public var phrases: [Phrase]
    public var video: VideoInfo?
    public var frames: [Frame]
    /// What the person typed in the review panel: the ask itself.
    public var ask: String
    /// Set once sent to Claude Code with `claude -p`: its session id, for `claude --resume`.
    public var claudeSessionId: String?
    /// The project folder `claude -p` ran in.
    public var projectPath: String?
    /// The project the pointed-at things belong to, found by `ProjectDetector` (nil when it couldn't tell).
    public var detectedProject: String?
    public init(id: String, kind: SessionKind, startedAt: Date, duration: Double? = nil, moments: [Moment] = [], phrases: [Phrase] = [],
                video: VideoInfo? = nil, frames: [Frame] = [], ask: String = "", claudeSessionId: String? = nil, projectPath: String? = nil) {
        version = Self.formatVersion
        self.id = id; self.kind = kind; self.startedAt = startedAt; self.duration = duration; self.moments = moments; self.phrases = phrases
        self.video = video; self.frames = frames; self.ask = ask; self.claudeSessionId = claudeSessionId; self.projectPath = projectPath
    }

    /// A folder-safe id from a date, local time.
    public static func makeId(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }
}

/// The session clock. Mic buffers and video frames carry host times (mach absolute time); both convert to session
/// seconds here, so moments, words and frames line up.
public struct SessionClock: Sendable {
    /// Host time in seconds (CACurrentMediaTime / mach) when the session began.
    public let origin: Double
    public init(origin: Double) { self.origin = origin }

    public static func hostSeconds() -> Double { seconds(fromHostTime: mach_absolute_time()) }

    public static func seconds(fromHostTime ticks: UInt64) -> Double {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(ticks) * Double(info.numer) / Double(info.denom) / 1_000_000_000
    }

    public static func now() -> SessionClock { SessionClock(origin: hostSeconds()) }

    /// Session seconds for a host time in seconds (CACurrentMediaTime, CMTime on the host clock).
    public func time(hostSeconds: Double) -> Double { hostSeconds - origin }
    public func time(hostTime ticks: UInt64) -> Double { Self.seconds(fromHostTime: ticks) - origin }
    public var elapsed: Double { Self.hostSeconds() - origin }
}
