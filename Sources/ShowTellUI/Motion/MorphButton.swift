import SwiftUI

/// One button that morphs through a send: **Send** → a spinner inside the same capsule (the width springs down) →
/// a check ("Sent") → an error with **Retry**. It is a single view whose glass capsule changes width, tint and content,
/// so nothing pops and the footer never jumps; a phase change mid-morph retargets the spring.
///
/// Taps only do something meaningful for the phase on screen: `.ready` sends, `.failed` retries, `.working` cancels
/// (only if `cancel` is set), `.done` does nothing. A send can't fire twice.
public struct MorphButton: View {
    /// What the button shows.
    public enum Phase: Equatable, Sendable {
        /// Ready to send; `enabled` false greys it out (see `ShowTellViewModel.sendBlocker` for the reason).
        case ready(enabled: Bool)
        /// Working; the optional text is for accessibility / help (the button itself stays compact).
        case working(String?)
        /// Finished well.
        case done
        /// Failed; the message is for help / accessibility.
        case failed(String?)

        /// The phase for the view model's `run` and `canSend`.
        @MainActor public init(run: ShowTellViewModel.RunState, canSend: Bool) {
            switch run {
            case .idle: self = .ready(enabled: canSend)
            case .running(_, let tools): self = .working(tools.last)
            case .finished(_, let isError, _): self = isError ? .failed("Claude reported an error") : .done
            case .failed(let message): self = .failed(message)
            }
        }

        fileprivate var key: Int {
            switch self {
            case .ready: return 0
            case .working: return 1
            case .done: return 2
            case .failed: return 3
            }
        }
    }

    private let title: String
    private let systemImage: String
    private let phase: Phase
    private let action: () -> Void
    private let retry: (() -> Void)?
    private let cancel: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// - Parameters:
    ///   - title: the ready label, "Send" by default.
    ///   - systemImage: the ready symbol.
    ///   - phase: what to show.
    ///   - action: send.
    ///   - retry: retry after a failure (defaults to `action`).
    ///   - cancel: when set, tapping while working cancels.
    public init(_ title: String = "Send", systemImage: String = "paperplane.fill", phase: Phase,
                action: @escaping () -> Void, retry: (() -> Void)? = nil, cancel: (() -> Void)? = nil) {
        self.title = title; self.systemImage = systemImage; self.phase = phase
        self.action = action; self.retry = retry; self.cancel = cancel
    }

    @Environment(\.motionSnapshotMode) private var snapshot

    public var body: some View {
        Group {
            if snapshot {
                content.motionGlass(tint: tint, in: .capsule)
            } else {
                Button(action: tap) { content }
                    .buttonStyle(MorphButtonStyle(tint: tint, reduceMotion: reduceMotion))
                    .disabled(isDisabled)
            }
        }
        .animation(token.animation(reduceMotion: reduceMotion), value: phase.key)
        .animation(token.animation(reduceMotion: reduceMotion), value: phase)
        .help(help)
        .accessibilityLabel(accessibilityText)
    }

    private var content: some View {
        HStack(spacing: 6) {
            icon
                .frame(width: 16, height: 16)
            if let text = labelText {
                Text(text)
                    .lineLimit(1)
                    .fixedSize()
                    .id(text)
                    .transition(Motion.contentSwap(reduceMotion: reduceMotion))
            }
        }
        .font(.system(.body, design: .rounded).weight(.semibold))
        .foregroundStyle(foreground)
        .padding(.horizontal, labelText == nil ? 9 : 14)
        .frame(height: 32)
        .contentShape(.capsule)
    }

    // MARK: Content

    @ViewBuilder
    private var icon: some View {
        if case .working = phase {
            SpinnerArc()
                .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
        } else {
            Image(systemName: symbol)
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
        }
    }

    private var symbol: String {
        switch phase {
        case .ready, .working: return systemImage
        case .done: return "checkmark"
        case .failed: return "arrow.clockwise"
        }
    }

    private var labelText: String? {
        switch phase {
        case .ready: return title
        case .working: return nil // the capsule shrinks to a circle around the spinner
        case .done: return "Sent"
        case .failed: return "Retry"
        }
    }

    private var tint: Color? {
        switch phase {
        case .ready(let enabled): return enabled ? .accentColor : nil
        case .working: return .accentColor.opacity(0.55)
        case .done: return .green
        case .failed: return .red
        }
    }

    private var foreground: Color {
        if case .ready(false) = phase { return .secondary }
        return .white
    }

    private var isDisabled: Bool {
        switch phase {
        case .ready(let enabled): return !enabled
        case .working: return cancel == nil
        case .done: return true
        case .failed: return false
        }
    }

    private var token: MotionToken {
        switch phase {
        case .done: return .bouncySubtle
        case .working: return .smooth
        default: return .snappy
        }
    }

    private var help: String {
        switch phase {
        case .ready: return title
        case .working(let t): return cancel == nil ? (t ?? "Working…") : "Stop"
        case .done: return "Sent"
        case .failed(let m): return m.map { "\($0). Click to retry." } ?? "Click to retry."
        }
    }

    private var accessibilityText: String {
        switch phase {
        case .ready: return title
        case .working(let t): return "Sending" + (t.map { ", \($0)" } ?? "")
        case .done: return "Sent"
        case .failed(let m): return "Failed" + (m.map { ", \($0)" } ?? "") + ". Retry"
        }
    }

    private func tap() {
        switch phase {
        case .ready(true): action()
        case .failed: (retry ?? action)()
        case .working: cancel?()
        default: break
        }
    }
}

/// The glass capsule behind `MorphButton`: tinted glass that reacts to the pointer, a slight press-in.
private struct MorphButtonStyle: ButtonStyle {
    let tint: Color?
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .motionGlass(tint: tint, interactive: true, in: .capsule)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(MotionToken.snappy.animation(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// An indeterminate spinner: a rotating arc that breathes in length, driven by `TimelineView(.animation)` so it runs
/// at the display's full refresh. Reduce Motion: a still three-quarter ring.
public struct SpinnerArc: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let lineWidth: CGFloat

    public init(lineWidth: CGFloat = 2.2) { self.lineWidth = lineWidth }

    public var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let length = 0.22 + 0.5 * (0.5 + 0.5 * sin(t * 2 * .pi / 1.4))
            Circle()
                .trim(from: 0, to: reduceMotion ? 0.75 : length)
                .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.radians(reduceMotion ? 0 : (t * 2 * .pi / 0.9).truncatingRemainder(dividingBy: 2 * .pi)))
                .padding(lineWidth / 2)
        }
        .accessibilityLabel("Working")
    }
}

/// A plain `Button`, or just its label in snapshot mode (ImageRenderer does not draw controls).
struct SnapshotSafeButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @Environment(\.motionSnapshotMode) private var snapshot

    var body: some View {
        if snapshot { label } else { Button(action: action) { label }.buttonStyle(.plain) }
    }
}
