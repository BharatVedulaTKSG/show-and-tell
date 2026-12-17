import AppKit
import QuartzCore
import SwiftUI

// The Show & Tell motion language as code. docs/MOTION.md explains when to use which token; this file is the only
// place spring values live, so every surface moves the same way.

/// A named motion token. Use the token, never a raw `.spring(...)`, so the whole app can be retuned in one place.
public enum MotionToken: Sendable, CaseIterable {
    /// Small, direct feedback: presses, toggles, a symbol swap, a counter ticking. Response 0.28 s, damping 0.86.
    case snappy
    /// Layout and shape changes: a capsule growing, a panel section opening, a width change. Response 0.42 s,
    /// damping 1.0 (critically damped: it never overshoots, so layout never wobbles).
    case smooth
    /// Arrivals that deserve a little life: a check landing, a moment card inserting. Response 0.38 s, damping 0.74
    /// (about 4 % overshoot, felt rather than seen).
    case bouncySubtle
    /// Things leaving: removals, dismissals. Ease-out 0.18 s, quicker than arrivals so the UI never waits on an exit.
    case exit

    /// The spring response (seconds) of the token, or the duration for `exit`.
    public var response: Double {
        switch self {
        case .snappy: return 0.28
        case .smooth: return 0.42
        case .bouncySubtle: return 0.38
        case .exit: return Motion.Duration.short - 0.02
        }
    }

    /// The damping fraction (1 = no overshoot). `exit` is not a spring and reports 1.
    public var damping: Double {
        switch self {
        case .snappy: return 0.86
        case .smooth: return 1.0
        case .bouncySubtle: return 0.74
        case .exit: return 1.0
        }
    }

    /// The token as an `Animation`, ignoring Reduce Motion. Prefer `animation(reduceMotion:)`.
    public var animation: Animation {
        switch self {
        case .exit: return .easeOut(duration: response)
        default: return .spring(response: response, dampingFraction: damping)
        }
    }

    /// The token as an `Animation`, or a short crossfade when Reduce Motion is on.
    public func animation(reduceMotion: Bool) -> Animation {
        reduceMotion ? Motion.reduced : animation
    }
}

/// Motion constants shared by every surface.
public enum Motion {
    /// Durations for the few things that are not springs (crossfades, shimmer cycles).
    public enum Duration {
        /// 0.12 s: hover highlights, a crossfade under Reduce Motion's quickest cases.
        public static let micro: Double = 0.12
        /// 0.20 s: exits, crossfades.
        public static let short: Double = 0.20
        /// 0.32 s: content crossfades between two different layouts.
        public static let medium: Double = 0.32
        /// 1.6 s: one shimmer sweep / one breathing cycle.
        public static let cycle: Double = 1.6
    }

    /// What every token becomes under Reduce Motion: a short ease-in-out, used only for opacity and colour (callers
    /// drop offsets, scales and blur when `reduceMotion` is true).
    public static let reduced: Animation = .easeInOut(duration: 0.15)

    /// The frame-rate range for Core Animation and display-link work: ask for the display's full refresh (120 Hz on
    /// ProMotion) and accept no less than 80 so it never settles at 60.
    public static let frameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)

    /// The system Reduce Motion setting, for code outside a view (AppKit controllers). Views read
    /// `@Environment(\.accessibilityReduceMotion)` instead.
    @MainActor public static var prefersReducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// The token's animation honouring the current system Reduce Motion setting.
    @MainActor public static func animation(_ token: MotionToken) -> Animation {
        token.animation(reduceMotion: prefersReducedMotion)
    }
}

/// Runs `body` in a transaction animated with `token`, or with a short crossfade when Reduce Motion is on.
///
/// Pass `reduceMotion` from `@Environment(\.accessibilityReduceMotion)` inside views; leave it nil elsewhere to use the
/// system setting.
@MainActor
@discardableResult
public func withMotion<Result>(_ token: MotionToken, reduceMotion: Bool? = nil,
                               _ body: () throws -> Result) rethrows -> Result {
    let reduce = reduceMotion ?? Motion.prefersReducedMotion
    return try withAnimation(token.animation(reduceMotion: reduce), body)
}

extension View {
    /// `.animation(token, value:)` that honours Reduce Motion.
    public func motion<V: Equatable>(_ token: MotionToken, value: V) -> some View {
        modifier(MotionAnimationModifier(token: token, value: value))
    }
}

private struct MotionAnimationModifier<V: Equatable>: ViewModifier {
    let token: MotionToken
    let value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(token.animation(reduceMotion: reduceMotion), value: value)
    }
}

/// A display link for AppKit / Core Animation work that must run per frame (a window frame that follows something,
/// a custom layer). It ticks at the display's full refresh (`Motion.frameRateRange`, 120 Hz on ProMotion) and follows
/// the view's screen. The link retains this object until `invalidate()`: call it when done. Never drive animation
/// from a `Timer`.
///
/// ```swift
/// link = MotionDisplayLink(view: panel.contentView!) { dt in … }
/// link.isPaused = false
/// ```
@MainActor
public final class MotionDisplayLink: NSObject {
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private let tick: (_ dt: CFTimeInterval) -> Void

    /// Creates a paused display link bound to `view`'s screen. `tick` receives the seconds since the previous frame.
    public init(view: NSView, tick: @escaping (_ dt: CFTimeInterval) -> Void) {
        self.tick = tick
        super.init()
        let link = view.displayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = Motion.frameRateRange
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Pauses or resumes ticking. Resuming resets the frame delta so the first tick is not a jump.
    public var isPaused: Bool {
        get { link?.isPaused ?? true }
        set {
            if !newValue { lastTimestamp = nil }
            link?.isPaused = newValue
        }
    }

    /// Stops for good.
    public func invalidate() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTimestamp.map { now - $0 } ?? link.duration
        lastTimestamp = now
        tick(max(0, min(dt, 0.1)))
    }
}
