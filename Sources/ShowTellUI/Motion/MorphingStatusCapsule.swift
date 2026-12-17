import SwiftUI

/// A Liquid Glass status capsule that grows and reshapes with the app's state.
///
/// It is up to three glass pieces in one `GlassEffectContainer`, each with a `glassEffectID`, so pieces appear,
/// disappear, merge and split by glass morphing instead of popping:
///
/// - **mark** — `LoopGlyph`, always there (idle: just this compact dot).
/// - **label** — `● 0:42 · 3 moments` with `numericText` counters and a live level meter while recording;
///   "Transcribing…" (shimmering); "Saving…"; "Ready to review"; Claude's progress while sending; "Sent" / the error.
/// - **stop** — a red glass button, recording only (when `onStop` is set).
///
/// Shape changes spring with `MotionToken.smooth` (critically damped: the width never wobbles); text inside the label
/// swaps with a blur-replace, counters roll with `.numericText()`. Everything retargets when the state changes
/// mid-morph. Reduce Motion: pieces crossfade in place, counters change without rolling.
public struct MorphingStatusCapsule: View {
    private let state: AppVisualState
    private let level: Double
    private let mic: MicLevel?
    private let onStop: (() -> Void)?
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// - Parameters:
    ///   - state: usually `viewModel.visualState`.
    ///   - level: the mic level 0…1 (`viewModel.micLevel`) for the meter while recording.
    ///   - mic: the live mic level; when set it is read only by the meter and the glyph (so the capsule's own body
    ///     doesn't re-run at the meter's rate) and `level` is ignored.
    ///   - onStop: shows a Stop button while recording when set.
    public init(state: AppVisualState, level: Double = 0, mic: MicLevel? = nil, onStop: (() -> Void)? = nil) {
        self.state = state; self.level = level; self.mic = mic; self.onStop = onStop
    }

    private enum Piece: Hashable, Sendable { case mark, label, stop }

    /// The label's content identity: a change here swaps the content (blur-replace) while the glass reshapes.
    /// One key per state kind: inside a state, details change in place (the "Transcribing" tag inserts beside the
    /// clock, sending progress lines interpolate), so the clock, counters and meter keep their identity and the
    /// meter's smoothing state.
    private var labelKey: String { "\(state.kind)" }

    private var transcribingTag: Bool {
        if case .recording(_, _, let t, _) = state { return t > 0 }
        return false
    }

    private var progress: String {
        if case .sending(let p) = state { return p }
        return ""
    }

    private var showsLabel: Bool { state.kind != .idle }
    private var showsStop: Bool { state.kind == .recording && onStop != nil }

    public var body: some View {
        MotionGlassContainer(spacing: 10) {
            HStack(spacing: 6) {
                LoopGlyph(state: state, level: state.kind == .recording ? level : 0, mic: mic)
                    .frame(width: 20, height: 20)
                    .padding(8)
                    .motionGlass(tint: markTint, in: .circle)
                    .glassEffectID(Piece.mark, in: glass)

                if showsLabel {
                    label
                        .font(.system(.callout, design: .rounded).weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .motionGlass(tint: labelTint, in: .capsule)
                        .glassEffectID(Piece.label, in: glass)
                        .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
                }

                if showsStop, let onStop {
                    SnapshotSafeButton(action: onStop) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .contentShape(.circle)
                    }
                    .motionGlass(tint: .red.opacity(0.85), interactive: true, in: .circle)
                    .glassEffectID(Piece.stop, in: glass)
                    .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
                    .help("Stop the session (⌃⌥S)")
                    .accessibilityLabel("Stop")
                    .accessibilityHint("Ends the session and opens the review")
                }
            }
        }
        .animation(MotionToken.smooth.animation(reduceMotion: reduceMotion), value: state.kind)
        .animation(MotionToken.smooth.animation(reduceMotion: reduceMotion), value: labelKey)
        .animation(MotionToken.snappy.animation(reduceMotion: reduceMotion), value: state.moments)
        .animation(MotionToken.smooth.animation(reduceMotion: reduceMotion), value: transcribingTag)
        .animation(MotionToken.smooth.animation(reduceMotion: reduceMotion), value: progress)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(state.accessibilityLabel)
    }

    // MARK: Label content

    @ViewBuilder
    private var label: some View {
        ZStack {
            labelContent
                .id(labelKey)
                .transition(Motion.contentSwap(reduceMotion: reduceMotion))
        }
    }

    @ViewBuilder
    private var labelContent: some View {
        switch state {
        case .needsSetup:
            Text("Finish setup")
        case .idle:
            EmptyView()
        case .armed:
            HStack(spacing: 8) {
                Text("Listening")
                meter
            }
        case .quickShot:
            ShimmerText("Capturing…")
        case .recording(let started, let moments, let transcribing, _):
            HStack(spacing: 8) {
                RecordingClock(started: started)
                Text("·").foregroundStyle(.secondary)
                MomentCount(moments: moments)
                meter
                if transcribing > 0 {
                    ShimmerText("Transcribing")
                        .font(.caption.weight(.medium))
                        .transition(Motion.contentSwap(reduceMotion: reduceMotion))
                }
            }
        case .finishing:
            ShimmerText("Saving…")
        case .reviewing(let transcribing):
            if transcribing > 0 { ShimmerText("Transcribing…") } else { Text("Ready to review") }
        case .sending(let progress):
            ShimmerText(Self.short(progress))
                .contentTransition(reduceMotion ? .opacity : .interpolate)
        case .done(let ok, let message):
            if ok {
                Text("Sent")
            } else {
                Text(Self.short(message ?? "Failed")).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder private var meter: some View {
        if let mic { LiveLevelMeter(mic: mic, bars: 4) } else { LiveLevelMeter(level: Float(level), bars: 4) }
    }

    /// Long progress or error lines are cut to keep the capsule compact (the full text is in the review panel).
    static func short(_ text: String, max: Int = 36) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count <= max ? line : String(line.prefix(max - 1)) + "…"
    }

    private var markTint: Color? {
        switch state.kind {
        case .failed: return .red.opacity(0.18)
        case .done: return .green.opacity(0.15)
        default: return nil
        }
    }

    private var labelTint: Color? {
        state.kind == .failed ? .red.opacity(0.12) : nil
    }
}

/// "0:42", ticking once a second on the recording's own start (so it turns over exactly on the second), digits
/// rolling with `.numericText()`.
struct RecordingClock: View {
    let started: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: started, by: 1)) { context in
            let seconds = Int(max(0, context.date.timeIntervalSince(started)).rounded(.down))
            Text(Format.clock(Double(seconds)))
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText(countsDown: false))
                .animation(MotionToken.snappy.animation(reduceMotion: reduceMotion), value: seconds)
                .accessibilityLabel("Recording for \(Format.clock(Double(seconds)))")
        }
    }
}

/// "3 moments", the number rolling with `.numericText(value:)`.
struct MomentCount: View {
    let moments: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            Text("\(moments)")
                .monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText(value: Double(moments)))
            Text(moments == 1 ? " moment" : " moments")
                .contentTransition(.interpolate)
        }
        // Rolls wherever it is shown, even when the surrounding view doesn't animate the change.
        .animation(MotionToken.snappy.animation(reduceMotion: reduceMotion), value: moments)
        .accessibilityElement(children: .combine)
    }
}
