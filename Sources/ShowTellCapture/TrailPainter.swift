// Ported from OpenMausBot native/pointer helper Overlay.swift (TrailPainter, OverlayPanel.color/pointerPath), Apache 2.0.
import CoreGraphics
import CoreImage
import PointerCore
import ShowTellCore

/// Draws onto the stills: the trail (through `TrailRenderer`, as the live overlay draws it, at the person's
/// `TrailAppearance`) and the pointer glyph.
enum TrailPainter {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// The trail into `context`, whose CTM maps display points (top left) onto its `width` × `height` pixels at
    /// `pixelsPerPoint`. The glow is drawn on its own, Gaussian-blurred by the overlay's radius, and laid under the
    /// line, so the still matches what was on screen; the line stays at least 2 px wide in a downscaled picture.
    static func paint(_ points: [CGPoint], in context: CGContext, appearance: TrailAppearance, pixelsPerPoint: CGFloat,
                      width: Int, height: Int) {
        let scale = max(pixelsPerPoint, 0.25)
        let minimumLine = 2 / scale
        if let glow = blurredGlow(points, appearance: appearance, transform: context.ctm, radius: appearance.glowBlur * scale,
                                  width: width, height: height) {
            context.saveGState()
            // Device space: undo the CTM so the glow lands pixel for pixel.
            context.concatenate(context.ctm.inverted())
            context.draw(glow, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.restoreGState()
            TrailRenderer.paint(points, in: context, appearance: appearance, part: .line, minimumLine: minimumLine)
        } else {
            TrailRenderer.paintWithoutBlur(points, in: context, appearance: appearance, minimumLine: minimumLine)
        }
    }

    /// The glow alone on a clear picture of the same size, blurred by `radius` pixels.
    private static func blurredGlow(_ points: [CGPoint], appearance: TrailAppearance, transform: CGAffineTransform,
                                    radius: CGFloat, width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let layer = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        layer.concatenate(transform)
        TrailRenderer.paint(points, in: layer, appearance: appearance, part: .glow, minimumLine: 2 / max(transform.a, 0.25))
        guard let sharp = layer.makeImage() else { return nil }
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let blurred = CIImage(cgImage: sharp).clampedToExtent().applyingGaussianBlur(sigma: Double(radius)).cropped(to: extent)
        // clampedToExtent keeps the edges from darkening; the picture's border is clear anyway.
        return ciContext.createCGImage(blurred, from: extent, format: .RGBA8, colorSpace: space)
    }

    /// An sRGB colour from 0xRRGGBB.
    static func color(_ rgb: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }

    /// The pointer glyph in a `size` square, its tip near the top left, in bottom-left coordinates.
    static func pointerPath(size: CGFloat) -> CGPath {
        let scale = size / 24
        let path = CGMutablePath()
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * scale, y: (24 - y) * scale) }
        path.move(to: p(4.037, 4.688))
        path.addQuadCurve(to: p(4.688, 4.037), control: p(3.90, 3.90))
        path.addLine(to: p(20.688, 10.537))
        path.addQuadCurve(to: p(20.625, 11.484), control: p(21.42, 10.84))
        path.addLine(to: p(14.501, 13.064))
        path.addQuadCurve(to: p(13.063, 14.499), control: p(13.43, 13.34))
        path.addLine(to: p(11.484, 20.625))
        path.addQuadCurve(to: p(10.537, 20.688), control: p(11.17, 21.42))
        path.closeSubpath()
        return path
    }
}
