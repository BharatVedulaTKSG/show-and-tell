import ShowTellCore
import SwiftUI

// Building blocks of the menu bar panel (MenuBarView.swift), after docs/design/menubar-reference-layout.png: one big
// primary row, quiet hint rows, an attention card, recent rows, and a footer of capsule and round buttons. Rows
// highlight like menu items (pointer or arrow keys). All motion uses the tokens in Motion/Motion.swift.

// MARK: - Identity and metrics

/// Everything in the panel that can be highlighted and activated, in keyboard order.
enum MenuItemID: Hashable, Sendable {
    case primary
    /// "New Session ⌃⌥S" while the primary row is about the session under review (open / working / sent / failed).
    case secondary
    case attention
    case recent(String)
    case sessions, settings, more
}

enum MenuBarMetrics {
    /// The glass card's width (the reference is ~330 pt).
    static let cardWidth: CGFloat = 330
    /// Room around the card inside the panel window, for the glass shadow and the open/close scale.
    static let margin: CGFloat = 18
    /// The card's corner radius: concentric with the 14 pt rows at an 8 pt inset.
    static let cardRadius: CGFloat = 22
    static let rowRadius: CGFloat = 14
    /// Card padding around the rows.
    static let inset: CGFloat = 8
    /// Rows' own horizontal padding, so text lines up with the card's 16 pt optical edge.
    static let rowPadding: CGFloat = 8
    /// Width of the icon column (the primary row's well).
    static let well: CGFloat = 44
}

// MARK: - Highlight

/// The highlighted item: the one under the pointer or picked with the arrow keys, like an `NSMenu`.
@MainActor
final class MenuHighlight: ObservableObject {
    @Published var id: MenuItemID?
}

/// A menu row: a `Button` (just its label in snapshots) whose rounded highlight follows the pointer and arrow keys.
struct MenuRowButton<Label: View>: View {
    let id: MenuItemID
    var enabled = true
    var radius: CGFloat = MenuBarMetrics.rowRadius
    let action: () -> Void
    @ViewBuilder let label: Label
    @EnvironmentObject private var highlight: MenuHighlight
    @Environment(\.motionSnapshotMode) private var snapshot
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var lit: Bool { enabled && highlight.id == id }

    var body: some View {
        Group {
            if snapshot {
                styled
            } else {
                Button(action: action) { styled }
                    .buttonStyle(MenuRowPressStyle(reduceMotion: reduceMotion))
                    .disabled(!enabled)
            }
        }
        .onHover { inside in
            if inside, enabled { highlight.id = id } else if highlight.id == id { highlight.id = nil }
        }
    }

    private var styled: some View {
        label
            .contentShape(.rect(cornerRadius: radius))
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.primary.opacity(lit ? 0.07 : 0))
                    .animation(.easeOut(duration: Motion.Duration.micro), value: lit)
            }
    }
}

/// A slight press-in for rows and buttons.
struct MenuRowPressStyle: ButtonStyle {
    let reduceMotion: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .animation(MotionToken.snappy.animation(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

// MARK: - Primary row

/// What the big first row does. It is one row whose well, title and caption morph between phases.
enum MenuPrimary: Equatable, Sendable {
    /// Start a session (disabled while a quick shot is being taken).
    case start(enabled: Bool)
    case stop(started: Date, moments: Int, transcribing: Bool)
    case saving
    case review(transcribing: Bool)
    case working(progress: String)
    case sent
    case failed

    /// Payload-free key: animate shape changes on this.
    var key: Int {
        switch self {
        case .start: return 0
        case .stop: return 1
        case .saving: return 2
        case .review: return 3
        case .working: return 4
        case .sent: return 5
        case .failed: return 6
        }
    }

    var title: String {
        switch self {
        case .start: return "Start Session"
        case .stop: return "Stop Session"
        case .saving: return "Saving Session"
        case .review: return "Open Review"
        case .working: return "Claude Is Working"
        case .sent: return "Open Reply"
        case .failed: return "Open Review"
        }
    }

    /// The caption under the title; none when idle, like the reference.
    var caption: String? {
        switch self {
        case .start: return nil
        case .stop: return nil // live: clock · moments
        case .saving: return "Closing the video"
        case .review(let t): return t ? "Transcribing" : "Ready to send"
        case .working(let p): return p.isEmpty ? "Starting" : p
        case .sent: return "Claude Code finished"
        case .failed: return "Didn’t go through, retry there"
        }
    }

    /// The caption is pending work: it shimmers.
    var captionPending: Bool {
        switch self {
        case .saving, .working: return true
        case .review(let t): return t
        default: return false
        }
    }

    var shortcut: String? {
        switch self {
        case .start, .stop: return "⌃⌥S"
        default: return nil
        }
    }

    var enabled: Bool {
        switch self {
        case .start(let e): return e
        case .saving: return false
        default: return true
        }
    }

    var spoken: String {
        switch self {
        case .stop(_, let moments, _): return "Stop Session, \(Format.moments(moments))"
        default: return [title, caption].compactMap { $0 }.joined(separator: ", ")
        }
    }
}

/// The first row, like the reference's "Start Recording": a 44 pt round well with the red dot, the title in large
/// semibold type, the shortcut right-aligned. The dot morphs into the stop square (one rounded rectangle whose corner
/// radius and size spring) and breathes while recording; a spinner or symbol takes the well for the other phases.
/// The title blur-replaces; the live caption (clock · moments) rolls and never truncates.
struct MenuPrimaryRow: View {
    let primary: MenuPrimary
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MenuRowButton(id: .primary, enabled: primary.enabled, action: action) {
            HStack(spacing: 12) {
                MenuPrimaryWell(primary: primary)
                // The shortcut sits on the title's line, so the live caption under it gets the row's full width.
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        ZStack(alignment: .leading) {
                            Text(primary.title)
                                .font(.system(size: 17, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize()
                                .id(primary.title)
                                .transition(Motion.contentSwap(reduceMotion: reduceMotion))
                        }
                        Spacer(minLength: 8)
                        if let shortcut = primary.shortcut {
                            ShortcutText(shortcut, size: 15).transition(.opacity)
                        }
                    }
                    caption
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .opacity(primary.enabled || primary == .saving ? 1 : 0.55)
        }
        .animation(token.animation(reduceMotion: reduceMotion), value: primary.key)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(primary.spoken)
        .accessibilityAddTraits(.isButton)
    }

    private var token: MotionToken { primary == .sent ? .bouncySubtle : .smooth }

    @ViewBuilder private var caption: some View {
        Group {
            if case .stop(let started, let moments, let transcribing) = primary {
                // Live: the clock and the count roll; the line sizes to fit and never truncates.
                HStack(spacing: 0) {
                    RecordingClock(started: started)
                    Text(" · ")
                    MomentCount(moments: moments)
                    if transcribing {
                        HStack(spacing: 0) {
                            Text(" · ")
                            ShimmerText("transcribing")
                        }
                        .transition(.opacity)
                    }
                }
                .fixedSize()
                .animation(MotionToken.smooth.animation(reduceMotion: reduceMotion), value: transcribing)
                .transition(Motion.contentSwap(reduceMotion: reduceMotion))
            } else if let text = primary.caption {
                ZStack(alignment: .leading) {
                    Group {
                        if primary.captionPending {
                            ShimmerText(text)
                        } else {
                            Text(text).foregroundStyle(primary == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        }
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .id(primary.key)
                    .transition(Motion.contentSwap(reduceMotion: reduceMotion))
                }
                .transition(Motion.contentSwap(reduceMotion: reduceMotion))
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }
}

/// The primary row's round well.
struct MenuPrimaryWell: View {
    let primary: MenuPrimary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var recording: Bool { primary.key == 1 }
    private var showsDot: Bool { primary.key <= 1 }
    private var showsSpinner: Bool { primary.key == 2 || primary.key == 4 }
    private var symbol: String? {
        switch primary {
        case .review: return "text.bubble.fill"
        case .sent: return "checkmark"
        case .failed: return "arrow.clockwise"
        default: return nil
        }
    }

    var body: some View {
        ZStack {
            Circle().fill(recording ? Color.red.opacity(0.14) : Color.primary.opacity(0.07))
            if recording { MenuRecordingHalo() }
            // One shape for the record dot and the stop square: radius and size spring between them.
            RoundedRectangle(cornerRadius: recording ? 4 : 10, style: .continuous)
                .fill(Color(red: 0.86, green: 0.16, blue: 0.13))
                .frame(width: recording ? 15 : 20, height: recording ? 15 : 20)
                .scaleEffect(showsDot || reduceMotion ? 1 : 0.2)
                .opacity(showsDot ? 1 : 0)
            if showsSpinner {
                SpinnerArc(lineWidth: 2.2)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
            }
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(primary == .sent ? Color.green : (primary == .failed ? Color.red : Color.primary.opacity(0.75)))
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .frame(width: MenuBarMetrics.well, height: MenuBarMetrics.well)
        .accessibilityHidden(true)
    }
}

/// While recording, a soft ring breathes out of the stop square once per `Motion.Duration.cycle`. Driven by
/// `TimelineView(.animation)` (every display frame, 120 Hz on ProMotion); paused, and gone, under Reduce Motion.
struct MenuRecordingHalo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.motionSnapshotMode) private var snapshot

    var body: some View {
        if !reduceMotion {
            TimelineView(.animation(paused: snapshot)) { context in
                let phase = snapshot ? 0.35 : context.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: Motion.Duration.cycle) / Motion.Duration.cycle
                let eased = 1 - pow(1 - phase, 2)
                Circle()
                    .strokeBorder(Color.red.opacity(0.45 * (1 - eased)), lineWidth: 2)
                    .scaleEffect(0.5 + 0.5 * eased)
            }
            .transition(.opacity)
        }
    }
}

// MARK: - Hint rows

/// A quieter row under the primary one, like the reference's "Record Yourself — Mic only": a smaller round icon,
/// the label, a secondary hint and the shortcut. Not a button: these are held keys, so the row only teaches them.
struct MenuHintRow: View {
    let symbol: String
    let title: String
    let hint: String
    let keys: String
    /// The icon's colour.
    var accent: Color = Color(red: 0.86, green: 0.16, blue: 0.13)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.primary.opacity(0.07)).frame(width: 34, height: 34)
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(accent)
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
            }
            .frame(width: MenuBarMetrics.well)
            HStack(spacing: 7) {
                Text(title).font(.system(size: 14.5))
                if !hint.isEmpty { Text(hint).font(.system(size: 14.5)).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            .id(title)
            .transition(Motion.contentSwap(reduceMotion: reduceMotion))
            Spacer(minLength: 8)
            ShortcutText(keys, size: 15)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, hint, KeyHint.spoken(keys)].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

// MARK: - Attention card

/// The one thing that needs attention (sign-in, MCP, a permission, the speech model), as a compact card in the
/// reference's finish: translucent fill, hairline border, an icon tile, title over a secondary caption, one action.
struct MenuAttention: Equatable {
    var symbol: String
    var title: String
    var detail: String
    /// The button's title; nil when there is nothing to press (a download in progress).
    var button: String?
    var progress: Double?
    /// Several things need attention: the card summarises them and opens the setup checklist.
    var isSummary = false
}

struct MenuAttentionCard: View {
    let item: MenuAttention
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MenuRowButton(id: .attention, enabled: item.button != nil, radius: 14, action: action) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.orange.opacity(0.16))
                    Image(systemName: item.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.orange)
                        .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                }
                .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    // One line, like the reference's rows; the whole caption is in the tooltip.
                    Text(item.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .contentTransition(.numericText())
                    if let p = item.progress {
                        ProgressBar(value: p).frame(height: 3).padding(.top, 3)
                    }
                }
                .id(item.title)
                .transition(Motion.contentSwap(reduceMotion: reduceMotion))
                Spacer(minLength: 6)
                if let button = item.button {
                    MenuPillButton(title: button, prominent: true, compact: true, action: action)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
            }
        }
        .help(item.detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title). \(item.detail)")
        .accessibilityAddTraits(item.button != nil ? .isButton : [])
    }
}

// MARK: - Small pieces

/// A shortcut shown like the reference menu's: light, no key-cap box.
struct ShortcutText: View {
    let keys: String
    var size: CGFloat = 13
    init(_ keys: String, size: CGFloat = 13) { self.keys = keys; self.size = size }
    var body: some View {
        Text(keys)
            .font(.system(size: size, design: .rounded))
            .foregroundStyle(.secondary)
            .opacity(0.8)
            .fixedSize()
            .accessibilityLabel(KeyHint.spoken(keys))
    }
}

/// A section title: "Recent".
struct MenuSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6 + 8)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A hairline between sections, inset like the reference.
struct MenuDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.1))
            .frame(height: 0.75)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .accessibilityHidden(true)
    }
}

/// A small filled capsule button inside a card ("Sign in", "Allow", "Connect"). In snapshots, just the label.
struct MenuPillButton: View {
    let title: String
    var prominent = false
    /// The smaller size, for a one-line card.
    var compact = false
    let action: () -> Void
    @Environment(\.motionSnapshotMode) private var snapshot
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let label = Text(title)
            .font(.system(size: compact ? 12 : 12.5, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, compact ? 11 : 12)
            .frame(height: compact ? 24 : 26)
            .background(Capsule().fill(fill))
            .contentShape(.capsule)
            .fixedSize()
        if snapshot {
            label
        } else {
            Button(action: action) { label }
                .buttonStyle(MenuRowPressStyle(reduceMotion: reduceMotion))
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: Motion.Duration.micro), value: hovering)
        }
    }

    private var fill: Color {
        if prominent { return Color.accentColor.opacity(hovering ? 0.85 : 1) }
        return Color.primary.opacity(hovering ? 0.14 : 0.08)
    }
}

/// A footer button like the reference's: a 40 pt circle with a symbol (gear, ellipsis) or a capsule with a symbol
/// and a label ("Sessions"), on a translucent fill with a hairline, highlighted like rows.
struct MenuFooterButton: View {
    let id: MenuItemID
    let symbol: String
    var title: String? = nil
    let help: String
    let action: () -> Void
    @EnvironmentObject private var highlight: MenuHighlight
    @Environment(\.motionSnapshotMode) private var snapshot
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let lit = highlight.id == id
        let shape = title == nil ? AnyShape(Circle()) : AnyShape(Capsule())
        let label = HStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
            if let title { Text(title).font(.system(size: 14, weight: .medium)) }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, title == nil ? 0 : 14)
        .frame(minWidth: 38, minHeight: 38)
        .background(shape.fill(Color.primary.opacity(lit ? 0.12 : 0.065)))
        .overlay(shape.stroke(Color.primary.opacity(0.06), lineWidth: 0.75))
        .contentShape(shape)
        .animation(.easeOut(duration: Motion.Duration.micro), value: lit)
        .fixedSize()

        Group {
            if snapshot {
                label
            } else {
                Button(action: action) { label }
                    .buttonStyle(MenuRowPressStyle(reduceMotion: reduceMotion))
            }
        }
        .onHover { inside in
            if inside { highlight.id = id } else if highlight.id == id { highlight.id = nil }
        }
        .help(help)
        .accessibilityLabel(title ?? help)
    }
}

// MARK: - The card's glass

extension View {
    /// The panel card: Liquid Glass (`.regular`) in the app; in offscreen snapshots a flat stand-in that follows the
    /// colour scheme (ImageRenderer can't draw glass).
    func menuCardGlass(radius: CGFloat) -> some View {
        modifier(MenuCardGlass(radius: radius))
    }
}

private struct MenuCardGlass: ViewModifier {
    let radius: CGFloat
    @Environment(\.motionSnapshotMode) private var snapshot
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if snapshot {
            content.background {
                ZStack {
                    shape.fill(scheme == .dark ? Color(white: 0.17).opacity(0.86) : Color(white: 0.985).opacity(0.84))
                    shape.strokeBorder(scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.9), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.16), radius: 14, y: 6)
            }
        } else {
            content.glassEffect(.regular, in: shape)
        }
    }
}

extension Format {
    /// "10:41 AM" today, "Yesterday", a weekday this week, else "Dec 3".
    static func relativeDay(_ date: Date, now: Date = .now) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: date, to: now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
