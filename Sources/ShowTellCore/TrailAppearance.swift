import CoreGraphics
import Foundation
import PointerCore

/// How the pointer trail looks, live on the overlay and drawn into the stills: its thickness and the two ends of its
/// colour gradient (`start` where the trail began, `end` at its tip, the brightest, most opaque part).
///
/// Kept in settings.json; every field decodes with a default, so an older or partial value still loads. The live
/// overlay (`ShowTellInput`), the stills (`ShowTellCapture`) and the Settings preview all draw from the derived values
/// below, so they match: the glow and its blur scale with `width`.
public struct TrailAppearance: Codable, Sendable, Hashable {
    /// An sRGB colour, components 0…1.
    public struct RGB: Codable, Sendable, Hashable {
        public var red: Double
        public var green: Double
        public var blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = Self.clamp(red)
            self.green = Self.clamp(green)
            self.blue = Self.clamp(blue)
        }

        /// From 0xRRGGBB.
        public init(_ hex: UInt32) {
            self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func part(_ key: CodingKeys) -> Double { ((try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil) ?? 0 }
            self.init(red: part(.red), green: part(.green), blue: part(.blue))
        }

        /// This colour mixed toward `other` by `amount` (0 = this, 1 = other).
        public func mixed(with other: RGB, _ amount: Double) -> RGB {
            let t = Self.clamp(amount)
            return RGB(red: red + (other.red - red) * t, green: green + (other.green - green) * t, blue: blue + (other.blue - blue) * t)
        }

        public var ink: TrailInk.Color { TrailInk.Color(red: red, green: green, blue: blue) }
        public var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

        public static let white = RGB(red: 1, green: 1, blue: 1)
        public static let black = RGB(red: 0, green: 0, blue: 0)

        private static func clamp(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 1) : 0 }
    }

    /// The named gradients offered in Settings. Ember is today's red → amber and the default.
    public enum Preset: String, CaseIterable, Identifiable, Codable, Sendable {
        case ember, ocean, mint, violet, rose, snow, graphite

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .ember: return "Ember"
            case .ocean: return "Ocean"
            case .mint: return "Mint"
            case .violet: return "Violet"
            case .rose: return "Rose"
            case .snow: return "Snow"
            case .graphite: return "Graphite"
            }
        }

        /// Where the trail began.
        public var start: RGB {
            switch self {
            case .ember: return RGB(red: 0.92, green: 0.16, blue: 0.16)
            case .ocean: return RGB(red: 0.10, green: 0.36, blue: 0.96)
            case .mint: return RGB(red: 0.05, green: 0.64, blue: 0.47)
            case .violet: return RGB(red: 0.45, green: 0.24, blue: 0.96)
            case .rose: return RGB(red: 0.90, green: 0.15, blue: 0.48)
            case .snow: return RGB(red: 0.76, green: 0.83, blue: 0.94)
            case .graphite: return RGB(red: 0.47, green: 0.49, blue: 0.54)
            }
        }

        /// The tip.
        public var end: RGB {
            switch self {
            case .ember: return RGB(red: 0.98, green: 0.68, blue: 0.15)
            case .ocean: return RGB(red: 0.20, green: 0.80, blue: 0.98)
            case .mint: return RGB(red: 0.42, green: 0.94, blue: 0.66)
            case .violet: return RGB(red: 0.82, green: 0.45, blue: 0.99)
            case .rose: return RGB(red: 1.00, green: 0.56, blue: 0.68)
            case .snow: return RGB(red: 1.00, green: 1.00, blue: 1.00)
            case .graphite: return RGB(red: 0.16, green: 0.17, blue: 0.20)
            }
        }
    }

    /// The line's width in points; the glow is twice as wide. Clamped to `widthRange`.
    public var width: Double {
        didSet { width = Self.clampWidth(width) }
    }
    public var start: RGB
    public var end: RGB

    /// Thin … Thick.
    public static let widthRange: ClosedRange<Double> = 4...16
    public static let defaultWidth: Double = 8

    /// Ember at the default width.
    public static let `default` = TrailAppearance(preset: .ember)

    public init(width: Double = TrailAppearance.defaultWidth, start: RGB, end: RGB) {
        self.width = Self.clampWidth(width)
        self.start = start
        self.end = end
    }

    public init(preset: Preset, width: Double = TrailAppearance.defaultWidth) {
        self.init(width: width, start: preset.start, end: preset.end)
    }

    /// A gradient of one picked colour: a lighter tint of it where the trail began, deepening to the colour itself
    /// at the tip, so the colour picked is the one seen where the pointer is.
    public static func custom(_ color: RGB, width: Double = TrailAppearance.defaultWidth) -> TrailAppearance {
        TrailAppearance(width: width, start: color.mixed(with: .white, 0.45), end: color)
    }

    /// The preset these colours are, or nil for a custom colour.
    public var preset: Preset? { Preset.allCases.first { $0.start == start && $0.end == end } }

    /// The colour a custom picker shows: the tip.
    public var baseColor: RGB { end }

    /// These colours at another width.
    public func withWidth(_ next: Double) -> TrailAppearance {
        var copy = self
        copy.width = next
        return copy
    }

    // MARK: - Drawing values (shared by the overlay, the stills and the preview)

    /// The line, in points.
    public var lineWidth: CGFloat { CGFloat(width) }
    /// The soft glow under the line, in points.
    public var glowWidth: CGFloat { CGFloat(width) * 2 }
    /// The live glow's Gaussian blur radius (10 at today's 15 pt line).
    public var glowBlur: CGFloat { max(2, CGFloat(width) * 2 / 3) }
    /// The gradient at `progress` (0 where the trail began, 1 at the tip).
    public func color(at progress: Double) -> RGB {
        let c = TrailInk.color(at: progress, from: start.ink, to: end.ink)
        return RGB(red: c.red, green: c.green, blue: c.blue)
    }

    /// The stacked bands that draw this gradient fading in from where the trail began (see `TrailInk.bands`).
    public func bands(count: Int, maxOpacity: Double) -> [TrailInk.Band] {
        TrailInk.bands(count: count, maxOpacity: maxOpacity, from: start.ink, to: end.ink)
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey { case width, start, end }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = TrailAppearance.default
        let width = ((try? c.decodeIfPresent(Double.self, forKey: .width)) ?? nil) ?? fallback.width
        let start = ((try? c.decodeIfPresent(RGB.self, forKey: .start)) ?? nil) ?? fallback.start
        let end = ((try? c.decodeIfPresent(RGB.self, forKey: .end)) ?? nil) ?? fallback.end
        self.init(width: width, start: start, end: end)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(width, forKey: .width)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
    }

    private static func clampWidth(_ value: Double) -> Double {
        value.isFinite ? min(max(value, widthRange.lowerBound), widthRange.upperBound) : defaultWidth
    }
}

/// Draws a trail into a `CGContext` exactly as the live overlay does: a soft glow (twice the line's width, which the
/// caller blurs by `appearance.glowBlur`) under the line, both stacks of bands fading in from where the trail began.
/// The overlay (`ShowTellInput`) strokes the same bands with Core Animation; the stills (`ShowTellCapture`) and the
/// Settings preview draw through here, so all three match.
public enum TrailRenderer {
    public enum Part: Sendable { case glow, line }

    /// The overlay's values: the glow's and the line's peak opacity and how many bands each is drawn in.
    public static let glowOpacity = 0.18
    public static let glowBands = 10
    public static let lineOpacity = 0.68
    public static let lineBands = 12

    /// Draws one part. The glow is drawn sharp; blur it by `appearance.glowBlur` (in the context's units) to match the
    /// overlay, or use `paintWithoutBlur` where no blur is available.
    /// - Parameters:
    ///   - points: the trail, in the context's units (points).
    ///   - minimumLine: the narrowest the line may be in those units (e.g. 2 px worth, so a downscaled still keeps
    ///     it); the glow widens with it.
    public static func paint(_ points: [CGPoint], in context: CGContext, appearance: TrailAppearance, part: Part,
                             minimumLine: CGFloat = 0) {
        let segments = TrailInk.segments(points)
        guard !segments.isEmpty else { return }
        let grow = max(appearance.lineWidth, minimumLine) / max(appearance.lineWidth, 0.01)
        switch part {
        case .glow:
            stroke(segments, in: context, width: appearance.glowWidth * grow,
                   bands: appearance.bands(count: glowBands, maxOpacity: glowOpacity))
        case .line:
            stroke(segments, in: context, width: appearance.lineWidth * grow,
                   bands: appearance.bands(count: lineBands, maxOpacity: lineOpacity))
        }
    }

    /// Both parts in one pass, the glow's blur stood in for by the wide line drawn a few times, each a little narrower
    /// and fainter. For a context that can't be blurred.
    public static func paintWithoutBlur(_ points: [CGPoint], in context: CGContext, appearance: TrailAppearance,
                                        minimumLine: CGFloat = 0) {
        let segments = TrailInk.segments(points)
        guard !segments.isEmpty else { return }
        let grow = max(appearance.lineWidth, minimumLine) / max(appearance.lineWidth, 0.01)
        let reach = (appearance.glowWidth + appearance.glowBlur * 2) * grow
        for (factor, opacity) in [(1.0, 0.07), (0.8, 0.07), (0.62, 0.08)] {
            stroke(segments, in: context, width: reach * CGFloat(factor), bands: appearance.bands(count: glowBands, maxOpacity: opacity))
        }
        stroke(segments, in: context, width: appearance.lineWidth * grow, bands: appearance.bands(count: lineBands, maxOpacity: lineOpacity))
    }

    private static func stroke(_ segments: [TrailInk.Segment], in context: CGContext, width: CGFloat, bands: [TrailInk.Band]) {
        let starts = TrailInk.bandStarts(segments, count: bands.count)
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(width)
        for (band, start) in zip(bands, starts) where start < segments.count && band.alpha > 0 {
            let path = CGMutablePath()
            path.move(to: segments[start].start)
            for segment in segments[start...] { path.addQuadCurve(to: segment.end, control: segment.control) }
            context.addPath(path)
            context.setStrokeColor(CGColor(srgbRed: band.color.red, green: band.color.green, blue: band.color.blue, alpha: band.alpha))
            context.strokePath()
        }
        context.restoreGState()
    }
}
