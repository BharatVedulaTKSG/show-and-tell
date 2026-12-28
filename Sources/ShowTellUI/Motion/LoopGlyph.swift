import AppKit
import SwiftUI

// MARK: - Geometry (the mark's path data lives here and only here)

/// The Show & Tell mark's geometry in a unit square (0…1, y down): a hand-drawn open loop — the "circled voice" —
/// around a short waveform. When Design/ ships exact SVG paths, replace `loopPoint(_:close:)`, `barX` and `checkPoints`
/// here; every shape below reads only from this enum.
public enum LoopGlyphGeometry {
    /// Centre of the loop.
    public static let center = CGPoint(x: 0.5, y: 0.5)
    /// Horizontal and vertical radius of the loop (slightly wide, like a quick hand-drawn circle).
    public static let radius = CGSize(width: 0.395, height: 0.365)
    /// Where the pen starts, in radians (y down: −0.9 is up and to the right).
    public static let startAngle: Double = -0.9
    /// How far the pen goes round, in turns, when open (it overshoots its start a little, like circling something).
    public static let openTurns: Double = 1.06
    /// Samples along the loop. 96 keeps the curve smooth at 512 pt and cheap at 18 pt.
    public static let samples = 96
    /// Stroke width of the loop as a fraction of the glyph size.
    public static let lineWidth: Double = 0.075
    /// The waveform bars' centres (x), their width, and their tallest height, as fractions of the glyph size.
    public static let barX: [Double] = [0.335, 0.4175, 0.5, 0.5825, 0.665]
    public static let barWidth: Double = 0.056
    public static let barMaxHeight: Double = 0.40
    /// The check the loop closes into when a run succeeds.
    public static let checkPoints: [CGPoint] = [CGPoint(x: 0.335, y: 0.515), CGPoint(x: 0.452, y: 0.632),
                                                CGPoint(x: 0.675, y: 0.385)]

    /// The point at `t` (0…1 along the pen stroke). `close` (0…1) morphs the hand-drawn open loop into a clean,
    /// exactly closed ellipse: the wobble, the inward start and the outward tail all fade out.
    public static func loopPoint(_ t: Double, close: Double) -> CGPoint {
        let open = 1 - min(max(close, 0), 1)
        let turns = 1 + (openTurns - 1) * open
        let theta = startAngle + 2 * .pi * turns * t
        var r = 1.0
        r += 0.032 * open * sin(3 * theta + 0.7) // hand-drawn wobble
        if t < 0.12 { r -= 0.05 * open * pow(1 - t / 0.12, 2) } // pen lands a little inside
        if t > 0.78 { r += 0.11 * open * pow((t - 0.78) / 0.22, 2) } // tail swings out past the start
        let dx: Double = r * cos(theta), dy: Double = r * sin(theta)
        return CGPoint(x: center.x + radius.width * dx, y: center.y + radius.height * dy)
    }

    /// The loop as a path in `rect`, from `from` to `to` (0…1 along the stroke).
    static func loopPath(in rect: CGRect, close: Double, scale: Double, from: Double, to: Double) -> Path {
        var path = Path()
        let a = max(0, min(from, 1)), b = max(a, min(to, 1))
        guard b - a > 0.0005 else { return path }
        let steps = max(2, Int(Double(samples) * (b - a)))
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        func map(_ p: CGPoint) -> CGPoint {
            let x = center.x + (p.x - center.x) * scale, y = center.y + (p.y - center.y) * scale
            return CGPoint(x: origin.x + x * side, y: origin.y + y * side)
        }
        var points: [CGPoint] = []
        points.reserveCapacity(steps + 1)
        for i in 0...steps { points.append(map(loopPoint(a + (b - a) * Double(i) / Double(steps), close: close))) }
        // Catmull-Rom through the samples, as cubic Béziers: smooth at any size.
        path.move(to: points[0])
        for i in 0..<(points.count - 1) {
            let p0 = points[max(i - 1, 0)], p1 = points[i], p2 = points[i + 1], p3 = points[min(i + 2, points.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }
}

// MARK: - Pose

/// Every animatable number of the mark. `LoopGlyph` maps an `AppVisualState` to a pose and SwiftUI springs between
/// poses, so any state can morph into any other, and a new state mid-morph simply retargets.
public struct LoopGlyphPose: VectorArithmetic, Animatable, Sendable {
    /// Loop trim, 0…1 along the stroke.
    public var loopFrom: Double = 0, loopTo: Double = 1
    /// 0 = hand-drawn open loop, 1 = clean closed ellipse.
    public var close: Double = 0
    /// Loop size (1 = rest; armed tightens to ~0.88).
    public var loopScale: Double = 1
    /// Loop stroke weight multiplier.
    public var weight: Double = 1
    /// 0…1: how much the loop is a sweeping progress arc (sending).
    public var sweep: Double = 0
    /// Radius of the centre disk as a fraction of the glyph (idle dot ≈ 0.075, recording ≈ 0.16).
    public var dot: Double = 0.075
    /// 0…1: breathing amplitude of the centre disk.
    public var breathe: Double = 0
    /// 0…1: how much the waveform bars are there (they grow out of the centre).
    public var bars: Double = 0
    /// The bars' resting heights, 0…1 of `barMaxHeight`.
    public var b0: Double = 0.35, b1: Double = 0.65, b2: Double = 1, b3: Double = 0.65, b4: Double = 0.35
    /// 0…1: ripple amplitude of the bars (transcribing).
    public var ripple: Double = 0
    /// 0…1: how much of the check is drawn.
    public var check: Double = 0

    public init() {}

    private static let keys: [WritableKeyPath<LoopGlyphPose, Double>] = [
        \.loopFrom, \.loopTo, \.close, \.loopScale, \.weight, \.sweep, \.dot, \.breathe, \.bars,
        \.b0, \.b1, \.b2, \.b3, \.b4, \.ripple, \.check,
    ]

    public static var zero: LoopGlyphPose {
        var p = LoopGlyphPose()
        for k in keys { p[keyPath: k] = 0 }
        return p
    }

    public static func + (l: LoopGlyphPose, r: LoopGlyphPose) -> LoopGlyphPose {
        var p = l
        for k in keys { p[keyPath: k] += r[keyPath: k] }
        return p
    }

    public static func - (l: LoopGlyphPose, r: LoopGlyphPose) -> LoopGlyphPose {
        var p = l
        for k in keys { p[keyPath: k] -= r[keyPath: k] }
        return p
    }

    public mutating func scale(by rhs: Double) {
        for k in Self.keys { self[keyPath: k] *= rhs }
    }

    public var magnitudeSquared: Double {
        Self.keys.reduce(0) { $0 + self[keyPath: $1] * self[keyPath: $1] }
    }

    public var animatableData: LoopGlyphPose {
        get { self }
        set { self = newValue }
    }

    /// The bars' resting heights in order.
    var barLevels: [Double] { [b0, b1, b2, b3, b4] }

    /// The pose for a state.
    public static func pose(for state: AppVisualState) -> LoopGlyphPose {
        var p = LoopGlyphPose()
        switch state.kind {
        case .idle:
            break
        case .needsSetup:
            p.loopTo = 0.78; p.dot = 0.06
        case .armed:
            p.loopScale = 0.86; p.weight = 1.3; p.dot = 0.11
        case .quickShot:
            p.loopScale = 0.9; p.weight = 1.2; p.dot = 0; p.bars = 1; p.ripple = 0.6
        case .recording:
            if state.transcribing > 0 {
                p.dot = 0; p.bars = 1; p.ripple = 1
            } else {
                p.dot = 0.165; p.breathe = 1
            }
            if state.isHolding { p.loopScale = 0.86; p.weight = 1.3 }
        case .finishing:
            p.close = 0.6; p.dot = 0; p.bars = 1; p.ripple = 0.35
            (p.b0, p.b1, p.b2, p.b3, p.b4) = (0.25, 0.4, 0.5, 0.4, 0.25)
        case .reviewing:
            p.dot = 0; p.bars = 1; p.ripple = state.transcribing > 0 ? 1 : 0
        case .sending:
            p.close = 1; p.sweep = 1; p.dot = 0; p.bars = 1
            (p.b0, p.b1, p.b2, p.b3, p.b4) = (0.3, 0.5, 0.7, 0.5, 0.3)
        case .done:
            p.close = 1; p.dot = 0; p.bars = 0; p.check = 1; p.weight = 1.05
        case .failed:
            p.loopTo = 0.84; p.dot = 0; p.bars = 1
            (p.b0, p.b1, p.b2, p.b3, p.b4) = (0.12, 0.12, 0.12, 0.12, 0.12)
        }
        return p
    }
}

// MARK: - Shapes

/// The loop stroke (outlined, so it fills like the rest of the mark and scales with the glyph). While `sweep` > 0 the
/// loop becomes a progress arc: a window that sweeps round (indeterminate) or grows to `progress` (determinate).
public struct LoopStrokeShape: Shape {
    public var pose: LoopGlyphPose
    /// Where the sweeping window is, in turns (not wrapped: the shape wraps it). Not animated: it is set every frame
    /// by `TimelineView(.animation)`. It must start near 0 when the sweep begins (`LoopGlyph` counts it from the
    /// moment sending starts), because the window's start is `loopFrom + sweep * phase`: a phase that wrapped from 1
    /// to 0 while `sweep` is still springing would jump the arc part-way round the loop.
    public var phase: Double
    /// Determinate progress 0…1, or nil for an indeterminate sweep.
    public var progress: Double?

    /// The sweep rate, turns per second.
    public static let turnsPerSecond = 0.85

    public init(pose: LoopGlyphPose, phase: Double, progress: Double? = nil) {
        self.pose = pose; self.phase = phase; self.progress = progress
    }

    /// `time` is seconds since the sweep began.
    public init(pose: LoopGlyphPose, time: Double = 0, progress: Double? = nil) {
        self.init(pose: pose, phase: time * Self.turnsPerSecond, progress: progress)
    }

    public var animatableData: LoopGlyphPose {
        get { pose }
        set { pose = newValue }
    }

    public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let width = side * LoopGlyphGeometry.lineWidth * max(pose.weight, 0.1)
        let s = min(max(pose.sweep, 0), 1)
        // Static trim, blended toward the sweeping window by `sweep`.
        let window: Double
        var start: Double
        if let progress {
            window = 1 - s * (1 - max(0.02, min(progress, 1)))
            start = pose.loopFrom * (1 - s)
        } else {
            window = 1 - s * 0.7
            start = pose.loopFrom + s * max(phase, 0)
            start -= start.rounded(.down) // whole turns only: the same place on the loop
        }
        let end = start + (pose.loopTo - pose.loopFrom) * window
        var line = Path()
        func add(_ a: Double, _ b: Double) {
            line.addPath(LoopGlyphGeometry.loopPath(in: rect, close: pose.close, scale: pose.loopScale, from: a, to: b))
        }
        if end > 1 {
            add(start, 1); add(0, end - 1)
        } else {
            add(start, end)
        }
        return line.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}

/// The faint full loop drawn under the sweeping arc while sending.
public struct LoopTrackShape: Shape {
    public var pose: LoopGlyphPose
    public init(pose: LoopGlyphPose) { self.pose = pose }
    public var animatableData: LoopGlyphPose {
        get { pose }
        set { pose = newValue }
    }
    public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        return LoopGlyphGeometry.loopPath(in: rect, close: pose.close, scale: pose.loopScale, from: 0, to: 1)
            .strokedPath(StrokeStyle(lineWidth: side * LoopGlyphGeometry.lineWidth * max(pose.weight, 0.1),
                                     lineCap: .round))
    }
}

/// The centre: the dot / recording disk (breathing) and the waveform bars (rippling), in one filled path.
public struct LoopCentreShape: Shape {
    public var pose: LoopGlyphPose
    public var time: Double
    /// Live level 0…1 that lifts the bars (optional; 0 leaves the resting shape).
    public var level: Double

    public init(pose: LoopGlyphPose, time: Double = 0, level: Double = 0) {
        self.pose = pose; self.time = time; self.level = level
    }

    public var animatableData: LoopGlyphPose {
        get { pose }
        set { pose = newValue }
    }

    public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        let c = CGPoint(x: origin.x + LoopGlyphGeometry.center.x * side, y: origin.y + LoopGlyphGeometry.center.y * side)
        var path = Path()

        let breath = 1 + 0.09 * pose.breathe * sin(2 * .pi * time / Motion.Duration.cycle)
        let r = max(0, pose.dot) * side * breath
        if r > 0.2 { path.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)) }

        // The bars make way for the check: they are gone before it is a third drawn.
        let presence = min(max(pose.bars, 0), 1) * (1 - min(max(pose.check, 0), 1))
        guard presence > 0.001 else { return path }
        let w = LoopGlyphGeometry.barWidth * side * (0.35 + 0.65 * presence)
        for (i, x) in LoopGlyphGeometry.barX.enumerated() {
            let rest = pose.barLevels[i]
            let wave = 0.5 + 0.5 * sin(2 * .pi * (time * 1.35 - Double(i) * 0.17))
            let rippled = rest * (1 - 0.55 * pose.ripple) + pose.ripple * (0.25 + 0.6 * wave) * rest.squareRoot()
            let lifted = rippled + level * (1 - rippled) * 0.6
            let h = max(w, LoopGlyphGeometry.barMaxHeight * side * lifted * presence)
            // Bars gather toward the centre as they appear, so they grow out of the dot rather than popping in.
            let cx = c.x + (origin.x + x * side - c.x) * presence
            path.addRoundedRect(in: CGRect(x: cx - w / 2, y: c.y - h / 2, width: w, height: h),
                                cornerSize: CGSize(width: w / 2, height: w / 2))
        }
        return path
    }
}

/// The check the loop closes into.
public struct LoopCheckShape: Shape {
    public var pose: LoopGlyphPose
    public init(pose: LoopGlyphPose) { self.pose = pose }
    public var animatableData: LoopGlyphPose {
        get { pose }
        set { pose = newValue }
    }
    public func path(in rect: CGRect) -> Path {
        // The check starts drawing once the bars have mostly cleared (see LoopCentreShape).
        let amount = min(max((pose.check - 0.35) / 0.65, 0), 1)
        guard amount > 0.001 else { return Path() }
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        var line = Path()
        let pts = LoopGlyphGeometry.checkPoints.map { CGPoint(x: origin.x + $0.x * side, y: origin.y + $0.y * side) }
        line.move(to: pts[0])
        for p in pts.dropFirst() { line.addLine(to: p) }
        return line.trimmedPath(from: 0, to: amount)
            .strokedPath(StrokeStyle(lineWidth: side * LoopGlyphGeometry.lineWidth * 1.05, lineCap: .round,
                                     lineJoin: .round))
    }
}

// MARK: - View

/// The Show & Tell mark, alive: an open hand-drawn loop around a waveform that morphs with the app's state.
///
/// - idle: loop + small dot · armed: the loop tightens · recording: filled centre, breathing · transcribing: the bars
///   ripple · sending: the loop becomes a sweeping progress arc · done: it closes into a check · failed: a small shake.
///
/// Works at 18 pt (`style: .template`, one colour, for the menu bar) and at any large size (`style: .color`).
/// Continuous motion runs on `TimelineView(.animation)` at the display's refresh (120 Hz on ProMotion) and pauses
/// when the state is still or Reduce Motion is on; state changes spring between `LoopGlyphPose`s and retarget when
/// interrupted.
public struct LoopGlyph: View {
    /// How the mark is coloured.
    public enum Style: Sendable {
        /// One colour (the foreground style), for template use in the menu bar.
        case template
        /// Accent colours: red while recording, green check, red when failed.
        case color
    }

    private let state: AppVisualState
    private let style: Style
    private let progress: Double?
    private let level: Double
    /// When set, the live level is read from here inside the glyph's own timeline, so the view around the glyph
    /// never depends on it.
    private let mic: MicLevel?
    /// Renders one still frame (no continuous motion), for template images and snapshots.
    var frozen = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || frozen }

    /// When the current sweep began (sending started), so its phase starts at 0 (see `LoopStrokeShape.phase`).
    @State private var sweepEpoch = Date.timeIntervalSinceReferenceDate
    /// Sending ended: the arc's phase when it did and when, so it glides to a stop instead of freezing or wrapping.
    @State private var sweepExit: SweepExit?
    /// The continuous motion keeps running for one settle after a live state ends, so the spinner and the ripple
    /// fade out with their weights instead of stopping dead mid-morph.
    @State private var settling = false
    @State private var settleToken = 0
    /// The mic level smoothed at the display's refresh (fast attack, slower release), like `LiveLevelMeter`.
    @State private var smoothedLevel = GlyphLevelSmoother()

    private struct SweepExit { var phase: Double; var at: Double }

    /// - Parameters:
    ///   - state: what to show.
    ///   - style: `.template` (one colour) or `.color`.
    ///   - progress: determinate progress 0…1 while sending, or nil to sweep.
    ///   - level: live mic level 0…1 that lifts the bars (optional). Ignored when `mic` is set.
    ///   - mic: the live mic level, read inside the glyph's own timeline (only while recording or capturing).
    public init(state: AppVisualState, style: Style = .color, progress: Double? = nil, level: Double = 0,
                mic: MicLevel? = nil) {
        self.state = state; self.style = style; self.progress = progress; self.level = level; self.mic = mic
    }

    private var pose: LoopGlyphPose { LoopGlyphPose.pose(for: state) }

    /// Whether anything moves continuously in this state.
    private var isLive: Bool {
        let p = pose
        return p.breathe > 0 || p.ripple > 0 || (p.sweep > 0 && progress == nil)
    }

    /// Everything that changes the pose: a change starts a settle (and, under Reduce Motion, a crossfade).
    private var poseKey: String { "\(state.kind)|\(state.isHolding)|\(state.transcribing > 0)" }

    private var token: MotionToken {
        switch state.kind {
        case .done: return .bouncySubtle
        case .armed: return .snappy
        case .recording where state.isHolding: return .snappy
        default: return .smooth
        }
    }

    /// The level the caller wants shown now (0 outside recording / capturing, so the bars ease back down).
    private var targetLevel: Double {
        guard state.kind == .recording || state.kind == .quickShot else { return 0 }
        if let mic { return Double(min(max(mic.value, 0), 1)) }
        return min(max(level, 0), 1)
    }

    public var body: some View {
        Group {
            if reduceMotion {
                // Reduce Motion (and the still menu bar style): no scale, position or stroke morph; the whole mark
                // crossfades between still poses.
                ZStack {
                    mark(time: 0, phase: 0, level: 0)
                        .id(poseKey)
                        .transition(.opacity)
                }
                .animation(Motion.reduced, value: poseKey)
            } else {
                TimelineView(.animation(paused: !(isLive || settling))) { context in
                    let time = context.date.timeIntervalSinceReferenceDate
                    let lifted = smoothedLevel.step(to: targetLevel, at: time)
                    mark(time: time, phase: sweepPhase(at: time), level: lifted)
                }
                .animation(token.animation, value: state.kind)
                .animation(token.animation, value: state.isHolding)
                .animation(token.animation, value: state.transcribing > 0)
            }
        }
        .onChange(of: state.kind) { old, new in
            let now = Date.timeIntervalSinceReferenceDate
            if new == .sending, old != .sending {
                sweepEpoch = now
                sweepExit = nil
            } else if old == .sending, new != .sending {
                let turns = max(0, now - sweepEpoch) * LoopStrokeShape.turnsPerSecond
                sweepExit = SweepExit(phase: turns - turns.rounded(.down), at: now)
            }
        }
        .onChange(of: poseKey) { _, _ in
            settling = true
            settleToken += 1
        }
        .task(id: settleToken) {
            guard settling else { return }
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            settling = false
        }
        .modifier(ShakeOnFailure(failed: state.kind == .failed, reduceMotion: reduceMotion))
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(state.accessibilityLabel)
    }

    /// The sweeping arc's phase in turns: from 0 when sending starts; after it ends, it decelerates to a stop (about
    /// a fifth of a turn) while `sweep` springs back to 0. Never wrapped here (`LoopStrokeShape` wraps whole turns).
    private func sweepPhase(at now: Double) -> Double {
        let rate = LoopStrokeShape.turnsPerSecond
        if state.kind == .sending { return max(0, now - sweepEpoch) * rate }
        if let exit = sweepExit {
            let tau = 0.25
            return exit.phase + rate * tau * (1 - exp(-max(0, now - exit.at) / tau))
        }
        return 0
    }

    @ViewBuilder
    private func mark(time: Double, phase: Double, level: Double) -> some View {
        let p = pose
        ZStack {
            LoopTrackShape(pose: p)
                .fill(loopColor)
                .opacity(p.sweep * 0.22)
            LoopStrokeShape(pose: p, phase: phase, progress: progress)
                .fill(loopColor)
            LoopCentreShape(pose: p, time: time, level: level)
                .fill(centreColor)
            LoopCheckShape(pose: p)
                .fill(checkColor)
        }
    }

    private var loopColor: Color {
        guard style == .color else { return .primary }
        return state.kind == .failed ? .red : .primary
    }

    private var centreColor: Color {
        guard style == .color else { return .primary }
        switch state.kind {
        case .recording, .armed: return .red
        case .failed: return .red.opacity(0.8)
        default: return .accentColor
        }
    }

    private var checkColor: Color { style == .color ? .green : .primary }
}

/// The glyph's smoothed mic level. Reference type on purpose: it is advanced once per frame while the timeline
/// renders, without invalidating the view.
final class GlyphLevelSmoother {
    private var value = 0.0
    private var last: Double?

    func step(to target: Double, at time: Double) -> Double {
        let dt = last.map { min(max(time - $0, 0), 0.1) } ?? (1.0 / 120)
        last = time
        let rate = target > value ? 28.0 : 7.0 // fast attack, slower release
        value += (target - value) * (1 - exp(-rate * dt))
        if value < 0.001, target == 0 { value = 0 }
        return value
    }
}

/// A short horizontal shake (KeyframeAnimator) each time `failed` becomes true. None under Reduce Motion.
private struct ShakeOnFailure: ViewModifier {
    let failed: Bool
    let reduceMotion: Bool
    @State private var trigger = 0

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, x in
                // Keyframes are in glyph widths, so 18 pt and 256 pt shake alike.
                view.visualEffect { content, proxy in content.offset(x: x * proxy.size.width) }
            } keyframes: { _ in
                KeyframeTrack {
                    SpringKeyframe(0, duration: 0.01)
                    LinearKeyframe(-0.09, duration: 0.05)
                    LinearKeyframe(0.08, duration: 0.07)
                    LinearKeyframe(-0.05, duration: 0.07)
                    LinearKeyframe(0.025, duration: 0.07)
                    SpringKeyframe(0, duration: 0.18, spring: .snappy)
                }
            }
            .onChange(of: failed) { _, now in if now && !reduceMotion { trigger += 1 } }
    }
}

extension LoopGlyph {
    /// A still, template `NSImage` of the mark in `state` (for an `NSStatusItem` button that is not hosting SwiftUI).
    /// For a menu bar icon that morphs, host `LoopGlyph(state:style: .template)` in the button instead.
    @MainActor
    public static func templateImage(_ state: AppVisualState, size: CGFloat = 18) -> NSImage? {
        var glyph = LoopGlyph(state: state, style: .template)
        glyph.frozen = true
        let renderer = ImageRenderer(content: glyph.foregroundStyle(.black).frame(width: size, height: size))
        renderer.scale = 2
        guard let image = renderer.nsImage else { return nil }
        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        return image
    }
}
