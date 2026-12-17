import AppKit
import ImageIO
import ShowTellCore
import SwiftUI

// Small views and helpers shared by the Show & Tell windows.

/// One row of the review timeline: a moment card, or narration spoken between moments.
enum ReviewItem: Identifiable {
    case moment(Moment, phrases: [Phrase])
    case narration(Phrase)

    var id: String {
        switch self {
        case .moment(let m, _): return "m\(m.id)"
        case .narration(let p): return "p\(p.id)"
        }
    }

    var start: Double {
        switch self {
        case .moment(let m, _): return m.start
        case .narration(let p): return p.start
        }
    }

    /// Moments and narration in time order. Phrases tied to a moment that no longer exists count as narration.
    /// (Ordered here rather than through ShowTellCore.Timeline so the UI depends only on the model.)
    static func items(for session: Session) -> [ReviewItem] {
        let momentIds = Set(session.moments.map(\.id))
        var byMoment: [Int: [Phrase]] = [:]
        var items: [ReviewItem] = []
        for phrase in session.phrases {
            if let id = phrase.momentId, momentIds.contains(id) {
                byMoment[id, default: []].append(phrase)
            } else {
                items.append(.narration(phrase))
            }
        }
        for moment in session.moments {
            let phrases = (byMoment[moment.id] ?? []).sorted { $0.start < $1.start }
            items.append(.moment(moment, phrases: phrases))
        }
        return items.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            // A moment before narration that starts at the same instant.
            if case .moment = a { return true }
            return false
        }
    }
}

enum Format {
    /// "0:42", "12:05", "1:02:03".
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// "Dec 16, 11:41 PM".
    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    /// "$0.0412".
    static func cost(_ usd: Double) -> String {
        usd < 0.01 ? String(format: "$%.4f", usd) : String(format: "$%.2f", usd)
    }

    static func moments(_ n: Int) -> String { n == 1 ? "1 moment" : "\(n) moments" }

    /// A short description of an Accessibility element: `button "Save"`.
    static func element(_ e: STElement?) -> String? {
        guard let e else { return nil }
        let role = (e.subrole ?? e.role ?? "").replacingOccurrences(of: "AX", with: "")
        let name = [e.title, e.label, e.value].compactMap { $0 }.first { !$0.isEmpty }
        switch (role.isEmpty, name) {
        case (true, nil): return nil
        case (false, nil): return role.lowercased()
        case (true, let n?): return "“\(n)”"
        case (false, let n?): return "\(role.lowercased()) “\(n)”"
        }
    }

    static func kind(_ kind: MomentKind) -> (label: String, symbol: String) {
        switch kind {
        case .spot: return ("Pointed", "hand.point.up.left")
        case .trail: return ("Circled", "scribble")
        case .area: return ("Area", "rectangle.dashed")
        }
    }
}

/// A screenshot thumbnail loaded off the main thread with ImageIO.
struct Thumbnail: View {
    let url: URL?
    var maxPixel: Int = 640
    @State private var image: NSImage?
    @State private var missing = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary)
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else if missing {
                Image(systemName: "photo").font(.title2).foregroundStyle(.tertiary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.separator))
        .task(id: url) {
            image = nil
            missing = false
            guard let url else { missing = true; return }
            let maxPixel = maxPixel
            let cg = await Task.detached(priority: .utility) { Thumbnail.load(url, maxPixel: maxPixel) }.value
            if let cg {
                image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else {
                missing = true
            }
        }
        .accessibilityLabel("Screenshot")
    }

    nonisolated static func load(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }
}

/// A row of bars showing the mic level. Kept for existing callers: it is `LiveLevelMeter` (Motion/), which glides at
/// the display's refresh and honours Reduce Motion.
struct LevelMeter: View {
    let level: Float
    var bars = 5

    var body: some View {
        LiveLevelMeter(level: level, bars: bars)
    }
}

/// A red recording dot that breathes (scale and opacity) on `TimelineView(.animation)`, so it runs at the display's
/// full refresh. Under Reduce Motion it is a still, solid dot.
struct PulsingDot: View {
    var size: CGFloat = 10
    var color: Color = .red
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate / Motion.Duration.cycle
            // 0…1…0 once per cycle, eased (a cosine), so the breath has no corners.
            let breath = reduceMotion ? 0 : 0.5 - 0.5 * cos(2 * .pi * (t - t.rounded(.down)))
            ZStack {
                Circle().fill(color.opacity(0.28 * (1 - breath)))
                    .scaleEffect(1 + 0.9 * breath)
                Circle().fill(color)
                    .opacity(1 - 0.35 * breath)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A determinate progress ring with the percentage in the middle, rolling with `.numericText()`. Progress changes
/// spring (`MotionToken.smooth`); a progress of nil shows the indeterminate `SpinnerArc`.
struct ProgressRing: View {
    let progress: Double?
    var size: CGFloat = 34
    var lineWidth: CGFloat = 3.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: lineWidth)
            if let progress {
                Circle()
                    .trim(from: 0, to: max(0.001, min(progress, 1)))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int((min(max(progress, 0), 1) * 100).rounded(.down)))")
                    .font(.system(size: size * 0.3, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText(value: progress))
                    .foregroundStyle(.secondary)
            } else {
                SpinnerArc(lineWidth: lineWidth).foregroundStyle(Color.accentColor)
            }
        }
        .frame(width: size, height: size)
        .motion(.smooth, value: progress)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(progress.map { "\(Int($0 * 100)) percent" } ?? "In progress")
    }
}

/// Lays its children out left to right and wraps to a new line when the width runs out (tool chips).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for (index, size) in row.items {
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var items: [(Int, CGSize)] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if !row.items.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row()
            }
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append((index, size))
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

/// One tool call of a `claude -p` run, from a line like "Read: Sources/App.swift".
struct ToolLine: Equatable {
    let name: String
    let summary: String

    init(_ line: String) {
        if let colon = line.firstIndex(of: ":"), !line[..<colon].contains(" ") {
            name = String(line[..<colon])
            summary = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        } else {
            name = line
            summary = ""
        }
    }

    /// An SF Symbol for the tool.
    var symbol: String {
        switch name.lowercased() {
        case "read", "notebookread": return "doc.text"
        case "edit", "multiedit", "notebookedit": return "pencil"
        case "write": return "square.and.pencil"
        case "bash", "bashoutput": return "terminal"
        case "grep", "glob", "ls": return "magnifyingglass"
        case "webfetch", "websearch": return "globe"
        case "task", "agent": return "person.2"
        case "todowrite": return "checklist"
        default: return name.lowercased().hasPrefix("mcp") ? "point.3.connected.trianglepath.dotted" : "wrench.and.screwdriver"
        }
    }

    /// The summary without its directories: "Sources/App.swift" → "App.swift" (the full line is in the help).
    var shortSummary: String {
        guard !summary.isEmpty else { return "" }
        if !summary.contains(" "), summary.contains("/") {
            return (summary as NSString).lastPathComponent
        }
        return summary
    }
}

/// A compact chip for one tool call: symbol, tool name, a short summary.
struct ToolChip: View {
    let line: String

    var body: some View {
        let tool = ToolLine(line)
        HStack(spacing: 4) {
            Image(systemName: tool.symbol).imageScale(.small).foregroundStyle(.secondary)
            Text(tool.name).fontWeight(.medium)
            if !tool.shortSummary.isEmpty {
                Text(tool.shortSummary).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .font(.system(.caption, design: .monospaced))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: 300, alignment: .leading)
        .background(Capsule().fill(.quaternary.opacity(0.7)))
        .overlay(Capsule().strokeBorder(.separator.opacity(0.6)))
        .help(line)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tool: \(line)")
    }
}

/// A keyboard shortcut shown like a key cap: "⌃⌥S".
struct KeyHint: View {
    let keys: String
    var body: some View {
        Text(keys)
            .font(.system(.caption, design: .rounded).weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).strokeBorder(.tertiary))
            .accessibilityLabel(Self.spoken(keys))
    }

    static func spoken(_ keys: String) -> String {
        keys.map { c -> String in
            switch c {
            case "⌃": return "Control "
            case "⌥": return "Option "
            case "⌘": return "Command "
            case "⇧": return "Shift "
            case "↩": return "Return"
            default: return String(c)
            }
        }.joined()
    }
}

/// An NSVisualEffectView for SwiftUI.
struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
    }
}

extension ShowTellViewModel.ClaudeStatus {
    /// A one-line description.
    var summary: String {
        switch self {
        case .unknown: return "Checking Claude Code…"
        case .cliMissing: return "Claude Code not found"
        case .signedOut: return "Not signed in to Claude"
        case .signedIn(let label): return label.isEmpty ? "Signed in to Claude" : "Signed in · \(label)"
        }
    }
}
