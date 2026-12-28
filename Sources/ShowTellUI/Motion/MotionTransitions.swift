import SwiftUI

// Transitions and small morphing pieces shared by every surface.

extension Motion {
    /// The transition for content that swaps in place (a label's text, an icon): blur-replace, or a plain crossfade
    /// under Reduce Motion. Pair it with `.id(key)` on the content and an animated change of `key`.
    public static func contentSwap(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : AnyTransition(.blurReplace)
    }
}

/// How a moment card (or any list row) enters and leaves: it fades and settles in from 96 % scale and 6 pt above, and
/// leaves by fading and shrinking to 92 % with a little blur. Only render-time effects (opacity, scale, offset, blur)
/// are used, so the card's layout frame is untouched: siblings close the gap with the list's own animation and a
/// `matchedGeometryEffect` on the card (or its thumbnail) keeps working. Reduce Motion: opacity only.
///
/// ```swift
/// ForEach(moments) { m in MomentCard(m).momentCardTransition() }
/// …
/// withMotion(.exit) { viewModel.removeMoment(id: m.id) }      // removals use the exit token
/// withMotion(.bouncySubtle) { … insert … }                     // arrivals the subtle bounce
/// ```
public struct MomentCardTransition: Transition {
    public var reduceMotion: Bool

    public init(reduceMotion: Bool = false) { self.reduceMotion = reduceMotion }

    public func body(content: Content, phase: TransitionPhase) -> some View {
        let moving = !reduceMotion && !phase.isIdentity
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .scaleEffect(moving ? (phase == .willAppear ? 0.96 : 0.92) : 1, anchor: .top)
            .offset(y: moving && phase == .willAppear ? -6 : 0)
            .blur(radius: moving ? 3 : 0)
    }
}

extension Transition where Self == MomentCardTransition {
    /// `MomentCardTransition()`; prefer `.momentCardTransition()`, which honours Reduce Motion.
    public static var momentCard: MomentCardTransition { MomentCardTransition() }
}

extension View {
    /// Applies `MomentCardTransition`, honouring Reduce Motion. Put it on each row of a `ForEach`.
    public func momentCardTransition() -> some View {
        modifier(MomentCardTransitionModifier())
    }

    /// Swaps this content with a blur-replace whenever `key` changes (a crossfade under Reduce Motion), animated with
    /// `token`. For text or icons that change meaning in place, e.g. "Ready to review" → "Sending".
    public func morphingContent<Key: Hashable>(key: Key, token: MotionToken = .smooth) -> some View {
        modifier(MorphingContentModifier(key: key, token: token))
    }
}

private struct MomentCardTransitionModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.transition(MomentCardTransition(reduceMotion: reduceMotion))
    }
}

private struct MorphingContentModifier<Key: Hashable>: ViewModifier {
    let key: Key
    let token: MotionToken
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        ZStack {
            content
                .id(key)
                .transition(Motion.contentSwap(reduceMotion: reduceMotion))
        }
        .animation(token.animation(reduceMotion: reduceMotion), value: key)
    }
}

/// Text with a soft highlight sweeping across it, for things still pending (a transcription, Claude thinking). The
/// sweep runs on `TimelineView(.animation)` at the display's refresh; under Reduce Motion it is plain secondary text.
public struct ShimmerText: View {
    private let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .overlay {
                if !reduceMotion {
                    TimelineView(.animation) { context in
                        let t = context.date.timeIntervalSinceReferenceDate / Motion.Duration.cycle
                        let x = -0.4 + 1.8 * (t - t.rounded(.down)) // -0.4 … 1.4, so the band enters and leaves
                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                               .init(color: .primary, location: 0.5),
                                               .init(color: .clear, location: 1)],
                                       startPoint: UnitPoint(x: x - 0.35, y: 0.5),
                                       endPoint: UnitPoint(x: x + 0.35, y: 0.5))
                            .mask { Text(text) }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(text)
    }
}

/// Mic level bars, smoothed (fast attack, slower release) and redrawn on `TimelineView(.animation)` at the display's
/// full refresh, so they glide at 120 Hz even though the level arrives at its own rate. Muted (or level 0) they settle
/// flat and the timeline pauses. Reduce Motion: no wobble, no smoothing, it follows the level directly.
///
/// Named `LiveLevelMeter` because `LevelMeter` (SharedViews.swift) already exists; it is a drop-in replacement.
public struct LiveLevelMeter: View {
    private let level: Float
    /// When set, the level is read from here (only this view observes it), not from `level`.
    private let mic: MicLevel?
    private let bars: Int
    private let muted: Bool
    private let barWidth: CGFloat
    @State private var smoother = LevelSmoother()
    /// Follow the level directly without smoothing or wobble (snapshots).
    var frozen = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || frozen }

    /// - Parameters:
    ///   - level: 0…1 (`viewModel.micLevel`).
    ///   - bars: number of bars.
    ///   - muted: flat and still.
    ///   - barWidth: width of one bar.
    public init(level: Float, bars: Int = 5, muted: Bool = false, barWidth: CGFloat = 3) {
        self.level = level; self.mic = nil; self.bars = max(1, bars); self.muted = muted; self.barWidth = barWidth
    }

    /// Reads the live level from `mic`, so only this meter re-renders when it changes (not the view around it).
    public init(mic: MicLevel, bars: Int = 5, muted: Bool = false, barWidth: CGFloat = 3) {
        self.level = 0; self.mic = mic; self.bars = max(1, bars); self.muted = muted; self.barWidth = barWidth
    }

    private var target: Double { muted ? 0 : Double(min(max(mic?.value ?? level, 0), 1)) }

    public var body: some View {
        let spacing = barWidth * 0.8
        TimelineView(.animation(paused: reduceMotion || (target < 0.001 && smoother.isSettled))) { context in
            let values = smoother.step(to: target, bars: bars, at: context.date.timeIntervalSinceReferenceDate,
                                       direct: reduceMotion)
            Canvas { gc, size in
                for i in 0..<values.count {
                    // A perceptual curve: quiet speech still visibly moves the bars.
                    let h = barWidth + (size.height - barWidth) * pow(min(max(values[i], 0), 1), 0.6)
                    let rect = CGRect(x: CGFloat(i) * (barWidth + spacing), y: (size.height - h) / 2,
                                      width: barWidth, height: h)
                    gc.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .style(.primary))
                }
            }
        }
        .frame(width: CGFloat(bars) * barWidth + CGFloat(bars - 1) * spacing, height: 14)
        .foregroundStyle(muted ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
        .accessibilityLabel(muted ? "Microphone muted" : "Microphone level")
        .accessibilityValue("\(Int(target * 100)) percent")
    }
}

/// Per-bar smoothing state for `LiveLevelMeter`. Reference type on purpose: it is advanced once per frame while the
/// timeline renders, without invalidating the view.
final class LevelSmoother {
    private var values: [Double] = []
    private var last: Double?
    /// Whether every bar has come to rest at 0.
    private(set) var isSettled = true

    /// Bars are taller in the middle.
    private static func profile(_ i: Int, of n: Int) -> Double {
        guard n > 1 else { return 1 }
        let x = Double(i) / Double(n - 1) * 2 - 1
        return 0.55 + 0.45 * cos(x * .pi / 2)
    }

    func step(to level: Double, bars: Int, at time: Double, direct: Bool) -> [Double] {
        if values.count != bars { values = Array(repeating: 0, count: bars) }
        let dt = last.map { min(max(time - $0, 0), 0.1) } ?? (1.0 / 120)
        last = time
        var settled = true
        for i in 0..<bars {
            let wobble = direct ? 1 : 0.78 + 0.22 * sin(time * 9 + Double(i) * 1.7)
            let goal = level * Self.profile(i, of: bars) * wobble
            if direct {
                values[i] = goal
            } else {
                let rate = goal > values[i] ? 28.0 : 7.0 // fast attack, slower release
                values[i] += (goal - values[i]) * (1 - exp(-rate * dt))
            }
            if values[i] > 0.002 { settled = false }
        }
        isSettled = settled
        return values
    }
}

// MARK: - Glass pieces

extension EnvironmentValues {
    /// Offscreen snapshots (ImageRenderer) can't draw Liquid Glass or controls: when true, glass pieces draw a flat
    /// stand-in and morphing buttons draw their label without a `Button`. Only `MotionSnapshots` sets it.
    @Entry var motionSnapshotMode: Bool = false
}

/// `GlassEffectContainer`, or its content alone in snapshot mode and on macOS 15.
struct MotionGlassContainer<Content: View>: View {
    let spacing: CGFloat?
    @ViewBuilder let content: Content
    @Environment(\.motionSnapshotMode) private var snapshot

    var body: some View {
        if snapshot {
            content
        } else if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {
    /// `.glassEffect(.regular.tint(tint)[.interactive()], in: shape)`, or a flat stand-in in snapshot mode.
    func motionGlass<S: Shape>(tint: Color? = nil, interactive: Bool = false, in shape: S) -> some View {
        modifier(MotionGlassModifier(tint: tint, interactive: interactive, shape: shape))
    }
}

private struct MotionGlassModifier<S: Shape>: ViewModifier {
    let tint: Color?
    let interactive: Bool
    let shape: S
    @Environment(\.motionSnapshotMode) private var snapshot

    func body(content: Content) -> some View {
        if snapshot {
            content.background {
                ZStack {
                    shape.fill(.white.opacity(0.62))
                    shape.fill(tint ?? .clear)
                    shape.stroke(.white.opacity(0.9), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            }
        } else {
            content.compatGlass(tint: tint, interactive: interactive, in: shape)
        }
    }
}
