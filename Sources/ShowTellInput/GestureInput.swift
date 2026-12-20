// Ported from OpenMausBot native/pointer/Sources/Pointer/Pointer.swift (Apache 2.0), without its pipe, recorder,
// access chip, menu crosshair, development paths and timing logs.
import AppKit
import ApplicationServices
import PointerCore
import QuartzCore
import ShowTellCore

/// Keys in, the drawn pointer and trail out, and a `GestureCapture` at each let-go; with ⌃⌥⌘, a crosshair and a
/// capture of the box dragged. It never clicks, types or moves anything; the only input it keeps from other apps is
/// ⌃⌥S, ⌃⌥Z during a session, and the mouse press that drags a box.
///
/// - Hold ⌃⌥: the pointer (and, once it moves, the trail) shows; let go → `.captured` (spot or trail). Let go too soon
///   without moving, or press another key or modifier → `.cancelled`.
/// - ⌃⌥⌘: a crosshair; drag a box → `.captured` (area).
/// - ⌃⌥S → `.sessionToggle` (a hold in progress ends quietly).
/// - ⌃⌥Z while `undoMomentEnabled` → `.undoMoment` (a hold in progress ends quietly).
/// - A bare Esc is never taken: it belongs to the app in front.
///
/// Use it from the main thread; `onEvent` fires on the main thread.
@MainActor
public final class GestureInput {
    private static let trustCheckSeconds = 3.0
    /// A capture is delivered this long after the keys are let go at the latest: Accessibility that answers later is
    /// left out.
    private static let releaseDeadline = 0.1

    /// Every gesture, on the main thread.
    public var onEvent: ((GestureEvent) -> Void)?
    /// Accessibility was taken away while running: the tap is already removed (a filtering tap left in place without
    /// Accessibility can hold up every key press). Call `start()` again once it is granted.
    public var onAccessLost: (() -> Void)?
    /// The pointer, crosshair, box and pill colour, 0xRRGGBB.
    public var accent: UInt32 = 0x1084FE {
        didSet { overlay?.setAccent(accent) }
    }
    /// The trail's width and colours (Settings › General › Pointer trail). Applies at once, to a trail on screen too.
    public var trailAppearance: TrailAppearance = .default {
        didSet { overlay?.setTrailAppearance(trailAppearance) }
    }
    /// The words in the pill beside the drawn pointer (e.g. "Show & Tell" or "Recording"); empty hides the pill.
    public var pillText: String = "" {
        didSet { overlay?.setPillText(pillText) }
    }
    /// Whether the key tap is in place.
    public var isRunning: Bool { tap != nil }

    /// The overlay panels' window ids (one per display), so a screen recording that leaves this app out can keep the
    /// drawn pointer and trail in. Empty before `start()`.
    public var overlayWindowIDs: [CGWindowID] { (overlay?.windowNumbers ?? []).filter { $0 > 0 }.map { CGWindowID($0) } }
    /// Called when the overlay panels were made again (a display was added or removed): `overlayWindowIDs` changed.
    public var onOverlayWindowsChanged: (() -> Void)?

    /// While true, ⌃⌥Z is Show & Tell's (kept from the app in front) and sends `.undoMoment`. Set it while a session
    /// records; otherwise ⌃⌥Z goes to the app in front as usual.
    /// Asked right after `.sessionToggle` is sent: true when a session has just started, so a hold begins at once if
    /// ⌃⌥ are still held.
    public var rearmAfterSessionToggle: (() -> Bool)?

    public var undoMomentEnabled: Bool = false {
        didSet { tap?.swallowUndo = undoMomentEnabled }
    }

    private var machine = HoldMachine()
    private var overlay: Overlay?
    private let hits = HitTester(skipped: [getpid()])
    private var tap: EventTapWatch?
    private var trustWatch: Timer?
    private let clock = FrameClock()
    private var trail = TrailRecorder()
    private var lastMove: CGPoint?
    private var holding = false
    private var holdStartHost: Double = 0
    /// Where the hold began, asked of Accessibility once in the background while the hold goes on.
    private var startTarget: PointTarget?
    private var startClues: SourceClues?
    private var startPoint: CGPoint?
    /// The crosshair showing: where its box began once the button went down, the display it is kept on, and when the
    /// area keys went down.
    private var area: (start: CGPoint?, display: CGRect, beganHost: Double)?
    private var areaTap: AreaTap?
    private var captureSerial = 0
    private var pending: [Int: PendingCapture] = [:]

    private struct PendingCapture {
        var kind: MomentKind
        var startHost: Double
        var endHost: Double
        var point: CGPoint
        var path: [(point: CGPoint, host: Double)]
        var area: CGRect?
        var display: CGRect
        /// What was found where a trail began, when it began far enough away to matter.
        var begin: PointTarget?
        var beginClues: SourceClues? = nil
    }

    public init() {}

    /// Whether this process may use Accessibility (and so make the event taps). Never prompts.
    public nonisolated static var accessibilityTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system's Accessibility prompt (it opens System Settings). Call only from an explicit user action.
    public nonisolated static func promptForAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Puts the key tap in place and the (empty, click-through) overlay on screen. Returns false, and does nothing,
    /// without Accessibility; it never prompts. Calling it again while running returns true.
    @discardableResult
    public func start() -> Bool {
        if tap != nil { return true }
        guard AXIsProcessTrusted() else { return false }
        let inbox = KeyInbox { [weak self] events in self?.handle(events) }
        guard let watch = EventTapWatch.start(inbox: inbox) else { return false }
        tap = watch
        machine = HoldMachine()
        tap?.swallowUndo = undoMomentEnabled
        if overlay == nil {
            overlay = Overlay(accent: accent, pillText: pillText)
            overlay?.setTrailAppearance(trailAppearance)
            overlay?.onPanelsChanged = { [weak self] in self?.onOverlayWindowsChanged?() }
        }
        overlay?.show()
        // The display link is made ahead and left paused, so a hold's first frame is the display's next one.
        clock.start(on: NSScreen.main) { _ in }
        clock.stop()
        trustWatch = Timer.scheduledTimer(withTimeInterval: Self.trustCheckSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.tap != nil, !AXIsProcessTrusted() else { return }
                self.stop()
                self.onAccessLost?()
            }
        }
        return true
    }

    /// Removes every tap, ends any hold or crosshair without an event, and takes the overlay off screen. Captures still
    /// waiting on Accessibility are dropped.
    public func stop() {
        trustWatch?.invalidate()
        trustWatch = nil
        tap?.stop()
        tap = nil
        _ = machine.reset()
        holding = false
        startTarget = nil
        startPoint = nil
        pending.removeAll()
        endArea()
        followPointer(false)
        overlay?.hide()
    }

    // MARK: - Keys

    private func handle(_ events: [KeyEvent]) {
        guard tap != nil else { return }
        for event in events {
            if event.kind == .key, GestureShortcuts.isSessionToggle(keyCode: event.keyCode, modifiers: event.modifiers) {
                // The machine still sees the key, so a hold showing ends and waits for every modifier to be let go.
                apply(machine.handle(.key(code: event.keyCode, at: event.time)), at: event.time, quiet: true)
                endArea()
                emit(.sessionToggle)
                // Starting a session with ⌃⌥ still down: the next thing is pointing, so a hold starts right away.
                if rearmAfterSessionToggle?() ?? false {
                    apply(machine.rearm(at: event.time, point: Screens.pointer()), at: event.time)
                }
                continue
            }
            if event.kind == .key, undoMomentEnabled,
               GestureShortcuts.isUndoMoment(keyCode: event.keyCode, modifiers: event.modifiers) {
                apply(machine.handle(.key(code: event.keyCode, at: event.time)), at: event.time, quiet: true)
                endArea()
                emit(.undoMoment)
                continue
            }
            // A key ends a box still being dragged after the area keys were let go, and does nothing else here.
            if event.kind == .key, area != nil, !machine.isArea {
                endArea()
                continue
            }
            switch event.kind {
            case .flags, .disabled:
                apply(machine.handle(.modifiers(event.modifiers, at: event.time, point: event.location)), at: event.time)
            case .key:
                apply(machine.handle(.key(code: event.keyCode, at: event.time)), at: event.time)
            }
        }
    }

    /// `time`: host seconds of the input that made these outputs. `quiet`: a hold cancelled here sends no `.cancelled`.
    private func apply(_ outputs: [HoldOutput], at time: Double, quiet: Bool = false) {
        for output in outputs {
            switch output {
            case .began(let point):
                holding = true
                holdStartHost = time
                trail.begin(at: point, time: time)
                lastMove = point
                startPoint = point
                startTarget = nil
                hits.resolve(point) { [weak self] found, clues in
                    MainActor.assumeIsolated {
                        guard let self, self.holding, self.startPoint == point else { return }
                        self.startTarget = found
                        self.startClues = clues
                    }
                }
                overlay?.draw(pointer: point, trail: [])
                // Committed now rather than at the end of this turn of the run loop: the pointer makes the next frame.
                CATransaction.flush()
                emit(.holdBegan(at: point, hostTime: time))
            case .moved(let point):
                if let area {
                    overlay?.area(at: point, from: area.start)
                    continue
                }
                guard holding else { continue }
                trail.add(point, time: time)
                overlay?.draw(pointer: point, trail: trail.isTrail ? trail.drawn : [])
            case .released(let point):
                guard holding else { continue }
                holding = false
                trail.add(point, time: time)
                overlay?.fade()
                // A moment was taken: a brief ring contracts onto where it was let go.
                overlay?.snap(at: point)
                releaseHold(at: point, endHost: time)
            case .cancelled:
                guard holding else { continue }
                holding = false
                overlay?.fade()
                if !quiet { emit(.cancelled) }
            case .escape:
                // A bare Esc belongs to the app in front (closing a dialog, leaving insert mode…). It is not a
                // Show & Tell command: dropping a moment is ⌃⌥Z.
                break
            case .tripleTap:
                break
            case .areaBegan(let point):
                beginArea(at: point, time: time)
            case .areaReleased:
                // A box being dragged carries on until the button is let go.
                if area?.start == nil { endArea() }
            case .areaCancelled:
                endArea()
            }
        }
        followPointer(tap != nil && (machine.wantsMoves || area != nil))
    }

    private func emit(_ event: GestureEvent) {
        onEvent?(event)
    }

    // MARK: - Area

    private func beginArea(at point: CGPoint, time: Double) {
        guard area == nil else { return }
        guard let tap = AreaTap.start({ [weak self] event in
            MainActor.assumeIsolated { self?.areaMouse(event) }
        }) else { return }
        areaTap = tap
        area = (start: nil, display: Screens.display(containing: point), beganHost: time)
        overlay?.area(at: point, from: nil)
        CATransaction.flush()
    }

    private func areaMouse(_ event: AreaTap.Event) {
        switch event {
        case .down(let point):
            guard let current = area else { return }
            area = (start: point, display: Screens.display(containing: point), beganHost: current.beganHost)
            overlay?.area(at: point, from: point)
        case .drag(let point):
            guard let area, area.start != nil else { return }
            overlay?.area(at: point, from: area.start)
        case .up(let point):
            guard let area, let start = area.start else { return }
            let box = PointGeometry.area(from: start, to: point, in: area.display)
            endArea()
            guard let box else { return }
            overlay?.snap(at: point)
            let middle = CGPoint(x: box.midX, y: box.midY)
            deliver(PendingCapture(kind: .area, startHost: area.beganHost, endHost: CACurrentMediaTime(), point: middle, path: [],
                                   area: box, display: Screens.display(containing: middle), begin: nil))
        }
    }

    private func endArea() {
        guard area != nil else { return }
        area = nil
        areaTap?.disarm()
        areaTap = nil
        overlay?.clearArea()
        followPointer(tap != nil && machine.wantsMoves)
    }

    // MARK: - Captures

    /// A hold let go: a spot or a trail. Where a trail began was asked of Accessibility when the hold began.
    private func releaseHold(at point: CGPoint, endHost: Double) {
        let samples = trail.simplified()
        let startedAt = trail.startedAt
        let path = samples.map { (point: $0.point, host: startedAt + Double($0.ms) / 1000) }
        let begin = samples.first.flatMap {
            hypot($0.point.x - point.x, $0.point.y - point.y) > TrailRecorder.threshold ? startTarget : nil
        }
        deliver(PendingCapture(kind: path.isEmpty ? .spot : .trail, startHost: holdStartHost, endHost: endHost, point: point, path: path,
                               area: nil, display: Screens.display(containing: point), begin: begin,
                               beginClues: startClues))
    }

    /// What is under the end point is asked of Accessibility; the capture goes out when it answers or after
    /// `releaseDeadline`, whichever comes first.
    private func deliver(_ capture: PendingCapture) {
        captureSerial += 1
        let id = captureSerial
        pending[id] = capture
        hits.resolve(capture.point) { [weak self] found, clues in
            MainActor.assumeIsolated { self?.finish(id, end: found, clues: clues) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.releaseDeadline) { [weak self] in
            MainActor.assumeIsolated { self?.finish(id, end: nil, clues: nil) }
        }
    }

    private func finish(_ id: Int, end: PointTarget?, clues: SourceClues?) {
        guard let capture = pending.removeValue(forKey: id) else { return }
        let begin = capture.begin
        let app = end?.app ?? begin?.app ?? Screens.app(at: capture.point, skipping: getpid())
        let startElement = begin?.element == end?.element ? nil : begin?.element
        emit(.captured(GestureCapture(
            kind: capture.kind,
            startHost: capture.startHost,
            endHost: capture.endHost,
            point: capture.point,
            path: capture.path,
            area: capture.area,
            display: capture.display,
            app: app.map(STApp.init),
            windowTitle: end?.windowTitle ?? begin?.windowTitle,
            element: end?.element.map(STElement.init),
            startElement: startElement.map(STElement.init),
            clues: clues ?? capture.beginClues ?? end?.app.map { SourceClues(pid: $0.pid) }
        )))
    }

    // MARK: - Pointer

    /// While a hold or the crosshair shows, the pointer is read once per frame of the display it is on, so the drawn
    /// pointer and the trail keep up with the hand; nothing is read between holds.
    private func followPointer(_ wanted: Bool) {
        guard wanted else {
            clock.stop()
            lastMove = nil
            return
        }
        clock.start(on: Screens.screen(containing: Screens.pointer())) { [weak self] _ in
            guard let self else { return }
            let point = Screens.pointer()
            guard point != self.lastMove else { return }
            self.lastMove = point
            let now = CACurrentMediaTime()
            self.apply(self.machine.handle(.moved(point, at: now)), at: now)
        }
    }
}

/// A display link on one screen, at that screen's full refresh rate, calling back on the main thread with the time the next
/// frame shows.
@MainActor
final class FrameClock: NSObject {
    private var link: CADisplayLink?
    private var tick: ((CFTimeInterval) -> Void)?
    private var screen: NSScreen?

    /// Made once per screen and paused between holds, so a hold's first frame is the display's next one.
    func start(on screen: NSScreen?, _ tick: @escaping (CFTimeInterval) -> Void) {
        self.tick = tick
        guard let screen else { return }
        if link == nil || self.screen != screen {
            link?.invalidate()
            let made = screen.displayLink(target: self, selector: #selector(step(_:)))
            // The display's full refresh (120 Hz on ProMotion), never settling below 80, so the drawn pointer keeps up
            // with the hand frame for frame.
            made.preferredFrameRateRange = OverlayMotion.frameRange(for: screen)
            made.add(to: .main, forMode: .common)
            link = made
            self.screen = screen
        }
        link?.isPaused = false
    }

    func stop() {
        link?.isPaused = true
        tick = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        tick?(link.targetTimestamp)
    }
}
