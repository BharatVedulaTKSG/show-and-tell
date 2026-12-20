import CoreGraphics
import Foundation
import PointerCore
import ShowTellCore

/// What the person did with the keys and the pointer. Delivered on the main thread by `GestureInput.onEvent`.
public enum GestureEvent: Sendable {
    /// Exactly Control and Option went down: the drawn pointer shows at `at` (global top-left points). `hostTime` is
    /// CACurrentMediaTime() seconds. Followed by `.captured`, `.cancelled`, or (for ⌃⌥S) `.sessionToggle`.
    case holdBegan(at: CGPoint, hostTime: Double)
    /// A hold let go (spot or trail), or a box dragged with ⌃⌥⌘ (area).
    case captured(GestureCapture)
    /// A hold ended without a capture: another key or modifier came, or ⌃⌥ was let go too soon without moving.
    case cancelled
    /// ⌃⌥S: key code 1 while exactly Control and Option are held. A hold in progress ends quietly (no `.cancelled`,
    /// no capture), so a receiver that showed something on `.holdBegan` should clear it here too.
    case sessionToggle
    /// Not sent any more: a bare Esc belongs to the app in front. Kept so existing switches still compile.
    case escape
    /// ⌃⌥Z while `GestureInput.undoMomentEnabled`: drop the last moment of the session. The key is kept from the app in
    /// front; a hold in progress ends quietly.
    case undoMoment
}

/// One gesture's result. Points and rects are global display points, origin top left of the main display. Hosts are
/// CACurrentMediaTime() seconds; convert with `SessionClock.time(hostSeconds:)`.
public struct GestureCapture: Sendable {
    /// `.spot` (held still), `.trail` (moved), or `.area` (box dragged with ⌃⌥⌘).
    public var kind: MomentKind
    /// When the hold began (for an area: when the area keys went down).
    public var startHost: Double
    /// When the keys were let go (for an area: when the mouse button was let go).
    public var endHost: Double
    /// Where the gesture ended; for an area, its middle.
    public var point: CGPoint
    /// The simplified trail (at most 64 points) with each point's host time. Empty for a spot or an area.
    public var path: [(point: CGPoint, host: Double)]
    /// The box dragged, for an area.
    public var area: CGRect?
    /// The display the gesture ended on.
    public var display: CGRect
    public var app: STApp?
    public var windowTitle: String?
    /// What Accessibility found where the gesture ended (nil when it did not answer within 100 ms).
    public var element: STElement?
    /// What it found where a trail began, when that differs from `element`.
    public var startElement: STElement?
    /// Page URL, DOM id/classes, accessibility identifier, open document, pid: to find the project and the code.
    public var clues: SourceClues?

    public init(kind: MomentKind, startHost: Double, endHost: Double, point: CGPoint, path: [(point: CGPoint, host: Double)],
                area: CGRect?, display: CGRect, app: STApp?, windowTitle: String?, element: STElement?, startElement: STElement?,
                clues: SourceClues? = nil) {
        self.kind = kind; self.startHost = startHost; self.endHost = endHost; self.point = point; self.path = path
        self.area = area; self.display = display; self.app = app; self.windowTitle = windowTitle
        self.element = element; self.startElement = startElement; self.clues = clues
    }
}

extension STApp {
    /// From what the hit test found.
    init(_ app: PointedApp) {
        self.init(name: app.name, bundleId: app.bundleId)
    }
}

extension STElement {
    /// From what the hit test found: the label is the AX description. The value was already left out for typed and
    /// secure fields (and anything inside an editable ancestor) by the hit test and `PointedElement`; it is checked
    /// again here.
    init(_ element: PointedElement) {
        self.init(role: element.role, subrole: element.subrole, title: element.title, label: element.description,
                  value: PointedElement.isTyped(role: element.role, subrole: element.subrole) ? nil : element.value,
                  rect: STRect(element.rect))
    }
}
