import AppKit
import ShowTellCore
import SwiftUI

// Settings › General › Pointer trail: how thick the trail is and its colour, with a live preview drawn by the same
// code that draws the trail into screenshots (`TrailRenderer`), at 1:1, so what you see here is what you get.

/// The "Pointer trail" section of the General pane.
struct TrailSettingsSection: View {
    @Binding var appearance: TrailAppearance

    var body: some View {
        Section {
            TrailPreview(appearance: appearance)
                .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
            LabeledContent {
                TrailSwatches(appearance: $appearance)
            } label: {
                Text("Colour")
                Text(appearance.preset?.title ?? "Custom")
                    .contentTransition(.interpolate)
            }
            TrailThicknessSlider(width: Binding(get: { appearance.width },
                                                set: { appearance = appearance.withWidth($0) }))
        } header: {
            Text("Pointer trail")
        } footer: {
            Text("Applies to the trail you draw while holding ⌃⌥ and to the one drawn into screenshots.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Preview

/// A hand-drawn loop round a line of "text", as if circling something on screen, in the chosen appearance at 1:1.
/// When the colour changes the loop draws itself again (once, 0.55 s, ease-out); width changes apply in place so the
/// slider tracks. Under Reduce Motion it never animates.
struct TrailPreview: View {
    var appearance: TrailAppearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var drawStart: Date?

    static let height: CGFloat = 112
    private static let drawDuration: TimeInterval = 0.55

    var body: some View {
        TimelineView(.animation(paused: drawStart == nil)) { timeline in
            Canvas { context, size in
                drawBackdrop(in: &context, size: size)
                let points = TrailPreviewPath.points(in: size)
                let shown = visible(points, at: timeline.date)
                // As the overlay draws it: the glow blurred under the line.
                context.drawLayer { glow in
                    glow.addFilter(.blur(radius: appearance.glowBlur))
                    glow.withCGContext { cg in TrailRenderer.paint(shown, in: cg, appearance: appearance, part: .glow) }
                }
                context.withCGContext { cg in TrailRenderer.paint(shown, in: cg, appearance: appearance, part: .line) }
            }
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(backdrop, in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
        }
        .clipShape(.rect(cornerRadius: 12))
        .onChange(of: colourKey) { _, _ in
            guard !reduceMotion else { return }
            drawStart = Date()
        }
        .task(id: drawStart) {
            // Stop the timeline once the loop is drawn, so an open Settings window costs nothing.
            guard let started = drawStart else { return }
            try? await Task.sleep(for: .seconds(Self.drawDuration + 0.05))
            if drawStart == started { drawStart = nil }
        }
        .accessibilityElement()
        .accessibilityLabel("Trail preview, \(appearance.preset?.title ?? "custom colour"), \(Int(appearance.width.rounded())) points thick")
    }

    /// Colours only: the slider changes width without replaying the draw.
    private var colourKey: [Double] {
        [appearance.start.red, appearance.start.green, appearance.start.blue,
         appearance.end.red, appearance.end.green, appearance.end.blue]
    }

    private func visible(_ points: [CGPoint], at date: Date) -> [CGPoint] {
        guard let drawStart else { return points }
        let raw = min(max(date.timeIntervalSince(drawStart) / Self.drawDuration, 0), 1)
        let eased = 1 - pow(1 - raw, 3)
        let count = max(2, Int((Double(points.count) * eased).rounded()))
        return Array(points.prefix(count))
    }

    /// A neutral "screen": a mid-tone so every preset (Snow and Graphite too) reads, like a window behind the trail.
    private var backdrop: some ShapeStyle {
        colorScheme == .dark
            ? LinearGradient(colors: [Color(white: 0.20), Color(white: 0.15)], startPoint: .top, endPoint: .bottom)
            : LinearGradient(colors: [Color(white: 0.90), Color(white: 0.84)], startPoint: .top, endPoint: .bottom)
    }

    /// Three lines of placeholder text; the loop circles the middle word.
    private func drawBackdrop(in context: inout GraphicsContext, size: CGSize) {
        let ink = colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.12)
        let strong = colorScheme == .dark ? Color.white.opacity(0.34) : Color.black.opacity(0.30)
        let left: CGFloat = 22
        let rows: [(y: CGFloat, widths: [CGFloat])] = [
            (size.height * 0.26, [54, 88, 40, 70]),
            (size.height * 0.50, [64, 46, 92, 58]),
            (size.height * 0.74, [80, 36, 60]),
        ]
        for (row, line) in rows.enumerated() {
            var x = left
            for (index, width) in line.widths.enumerated() {
                guard x + width < size.width - 16 else { break }
                let rect = CGRect(x: x, y: line.y - 3.5, width: width, height: 7)
                let target = row == 1 && index == 2
                context.fill(Path(roundedRect: rect, cornerRadius: 3.5), with: .color(target ? strong : ink))
                x += width + 10
            }
        }
    }
}

/// The loop's points: a quick approach from the lower left, one slightly wobbly lap round the target word, and a
/// short overshoot past where the lap began, the way a person circles something with the pointer.
enum TrailPreviewPath {
    static func points(in size: CGSize) -> [CGPoint] {
        // The target is the third word of the middle row (see the backdrop): x 22 + 64 + 10 + 46 + 10 = 152, 92 wide.
        let center = CGPoint(x: min(198, size.width / 2), y: size.height * 0.50)
        let rx: CGFloat = 78, ry: CGFloat = 30
        var points: [CGPoint] = []
        let n = 150
        for i in 0...n {
            let t = Double(i) / Double(n)
            // From the lower left, round once (clockwise on screen) and a little past.
            let angle = 2.55 + t * (2 * .pi + 0.85)
            let wobble = 1 + 0.045 * sin(angle * 2 + 0.6)
            // The lap drifts a touch up and right as it goes, so it doesn't close on itself exactly.
            let drift = CGPoint(x: CGFloat(t) * 10, y: -CGFloat(t) * 6)
            let ex = CGFloat(cos(angle)) * rx * CGFloat(wobble), ey = CGFloat(sin(angle)) * ry * CGFloat(wobble)
            // Tilted a few degrees, as a hand circles.
            let tilt = -0.07
            let x = center.x + ex * CGFloat(cos(tilt)) - ey * CGFloat(sin(tilt)) + drift.x
            let y = center.y + ex * CGFloat(sin(tilt)) + ey * CGFloat(cos(tilt)) + drift.y
            points.append(CGPoint(x: x, y: y))
        }
        // The approach: a short stroke in from further down and left.
        let first = points[0]
        let approach = (0..<14).map { i -> CGPoint in
            let t = CGFloat(i) / 14
            return CGPoint(x: first.x - 34 * (1 - t), y: first.y + 18 * (1 - t) * (1 - t))
        }
        return approach + points
    }
}

// MARK: - Colour

/// The presets as gradient dots, then a colour well for any other colour; the selection ring slides between them.
struct TrailSwatches: View {
    @Binding var appearance: TrailAppearance
    @Namespace private var ring
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let dot: CGFloat = 20
    private static let ringSize: CGFloat = 28

    var body: some View {
        HStack(spacing: 6) {
            ForEach(TrailAppearance.Preset.allCases) { preset in
                Button {
                    withMotion(.snappy, reduceMotion: reduceMotion) {
                        appearance = TrailAppearance(preset: preset, width: appearance.width)
                    }
                } label: {
                    swatch(start: preset.start, end: preset.end)
                        .frame(width: Self.ringSize, height: Self.ringSize)
                        .overlay {
                            if appearance.preset == preset { selectionRing }
                        }
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help(preset.title)
                .accessibilityLabel("\(preset.title) trail")
                .accessibilityAddTraits(appearance.preset == preset ? .isSelected : [])
            }
            Divider().frame(height: 18).padding(.horizontal, 2)
            ColorPicker("Custom colour", selection: customColor, supportsOpacity: false)
                .labelsHidden()
                .controlSize(.small)
                .padding(4)
                .overlay {
                    if appearance.preset == nil { selectionRing.allowsHitTesting(false) }
                }
                .help("Custom colour")
        }
    }

    private var selectionRing: some View {
        // Round on a dot, a pill round the colour well, so the ring morphs as it slides between them.
        RoundedRectangle(cornerRadius: Self.ringSize / 2, style: .circular)
            .strokeBorder(Color.accentColor, lineWidth: 2)
            .matchedGeometryEffect(id: "ring", in: ring)
    }

    private func swatch(start: TrailAppearance.RGB, end: TrailAppearance.RGB) -> some View {
        Circle()
            .fill(LinearGradient(colors: [Color(start), Color(end)], startPoint: .bottomLeading, endPoint: .topTrailing))
            .overlay { Circle().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
            .frame(width: Self.dot, height: Self.dot)
    }

    /// The well shows the tip colour; picking one makes a gradient of it (lighter where the trail began).
    private var customColor: Binding<Color> {
        Binding(get: { Color(appearance.baseColor) }, set: { color in
            guard let rgb = TrailAppearance.RGB(color) else { return }
            // Re-picking the colour a preset already ends in keeps the preset.
            if let preset = appearance.preset, preset.end == rgb { return }
            appearance = .custom(rgb, width: appearance.width)
        })
    }
}

// MARK: - Thickness

struct TrailThicknessSlider: View {
    @Binding var width: Double

    var body: some View {
        slider.accessibilityValue("\(Int(width.rounded())) points")
    }

    /// macOS 15 has no way to mark the default thickness on a continuous slider, so it goes without the tick.
    @ViewBuilder
    private var slider: some View {
        if #available(macOS 26, *) {
            Slider(value: $width, in: TrailAppearance.widthRange) {
                Text("Thickness")
            } minimumValueLabel: {
                endLabel("Thin")
            } maximumValueLabel: {
                endLabel("Thick")
            } ticks: {
                SliderTick(TrailAppearance.defaultWidth)
            }
        } else {
            Slider(value: $width, in: TrailAppearance.widthRange) {
                Text("Thickness")
            } minimumValueLabel: {
                endLabel("Thin")
            } maximumValueLabel: {
                endLabel("Thick")
            }
        }
    }

    private func endLabel(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}

// MARK: - Colour conversion

extension Color {
    init(_ rgb: TrailAppearance.RGB) {
        self.init(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)
    }
}

extension TrailAppearance.RGB {
    /// The colour's sRGB components, or nil when it has none (a pattern).
    init?(_ color: Color) {
        guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        self.init(red: Double(srgb.redComponent), green: Double(srgb.greenComponent), blue: Double(srgb.blueComponent))
    }
}
