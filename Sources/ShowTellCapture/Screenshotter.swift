// Ported from OpenMausBot native/pointer helper Capture.swift (Capturer), Apache 2.0.
import CoreGraphics
import Foundation
import ImageIO
import PointerCore
import ScreenCaptureKit
import ShowTellCore
import UniformTypeIdentifiers

/// The picture of a moment: the display the gesture ended on, as it is when `capture` is called, without this app's
/// windows, with the trail drawn on it (or a pointer mark where the pointer was held still); for an area, that box
/// alone with nothing drawn. Written as `moment-<id>.jpg`, at most 1600 px wide, JPEG quality 0.8, mode 0600.
public final class Screenshotter: @unchecked Sendable {
    static let widest = 1_600
    static let quality = 0.8

    private let pids: Set<pid_t>

    /// The pointer mark's colour, 0xRRGGBB (the app's accent).
    public var accent: UInt32 = 0x3478F6

    /// How the trail is drawn on a picture (Settings › General › Pointer trail), the same as the live overlay.
    /// Set on the main actor; read once per capture.
    public var trailAppearance: TrailAppearance = .default

    /// - Parameter pids: processes whose windows are left out of every picture (this app's own, at least).
    public init(excluding pids: Set<pid_t>) {
        self.pids = pids
    }

    /// Takes, annotates and writes the picture of `moment` into `folder`.
    ///
    /// Never prompts: without Screen Recording permission it returns nil without touching ScreenCaptureKit.
    /// - Returns: the file name written (`moment-<id>.jpg`), or nil when there is no permission or capture failed.
    public func capture(_ moment: Moment, into folder: URL) async -> String? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        let trail = trailAppearance
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let point = moment.point.cgPoint
            let wanted = moment.display.cgRect
            guard let display = content.displays.first(where: { CGDisplayBounds($0.displayID).contains(point) })
                ?? content.displays.first(where: { CGDisplayBounds($0.displayID).intersects(wanted) }) else { return nil }
            let bounds = CGDisplayBounds(display.displayID)
            let skipped = content.applications.filter { pids.contains($0.processID) }
            let filter = SCContentFilter(display: display, excludingApplications: skipped, exceptingWindows: [])
            let perPoint = CaptureGeometry.pixelsPerPoint(pixelWidth: CGDisplayCopyDisplayMode(display.displayID)?.pixelWidth, pointsWide: bounds.width)

            let configuration = SCStreamConfiguration()
            configuration.showsCursor = false
            configuration.capturesAudio = false
            var isArea = false
            if moment.kind == .area, let area = moment.area?.cgRect {
                // A box's picture is the box alone, at the display's own pixels, from the display's top left in points.
                guard let source = CaptureGeometry.areaSource(area, display: bounds) else { return nil }
                let size = CaptureGeometry.areaSize(source: source, pixelsPerPoint: perPoint, widest: Self.widest)
                configuration.sourceRect = source
                configuration.width = size.width
                configuration.height = size.height
                isArea = true
            } else {
                let size = CaptureGeometry.pictureSize(display: bounds.size, pixelsPerPoint: perPoint, widest: Self.widest)
                configuration.width = size.width
                configuration.height = size.height
            }
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            guard let picture = isArea ? image : Self.annotate(image, moment: moment, display: bounds, accent: accent, trail: trail) else { return nil }
            let name = "moment-\(moment.id).jpg"
            guard Self.writeJPEG(picture, to: folder.appendingPathComponent(name), quality: Self.quality) else { return nil }
            return name
        } catch {
            return nil
        }
    }

    /// The trail as the overlay drew it, filtered the same way (1€, times in seconds), or a pointer mark at the point
    /// for a spot (or a trail of fewer than two points). `image` covers `display` (global points, top left).
    static func annotate(_ image: CGImage, moment: Moment, display: CGRect, accent: UInt32,
                         trail appearance: TrailAppearance = .default) -> CGImage? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Top-left coordinates in display points from here on.
        let scale = CGFloat(width) / max(display.width, 1)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        let local = { (point: CGPoint) in CGPoint(x: point.x - display.minX, y: point.y - display.minY) }
        if moment.kind == .trail, moment.path.count > 1 {
            var filter = OneEuroPointFilter(minCutoff: 1.0, beta: 0.007, dCutoff: 1.0)
            let drawn = moment.path.map { filter.filter(local(CGPoint(x: $0.x, y: $0.y)), at: $0.t) }
            TrailPainter.paint(drawn, in: context, appearance: appearance, pixelsPerPoint: scale, width: width, height: height)
        } else {
            mark(at: local(moment.point.cgPoint), in: context, accent: accent)
        }
        return context.makeImage()
    }

    /// A pointer where the person held still, with a soft ring under it.
    private static func mark(at point: CGPoint, in context: CGContext, accent: UInt32) {
        context.saveGState()
        let ring = CGRect(x: point.x - 18, y: point.y - 18, width: 36, height: 36)
        context.setFillColor(TrailPainter.color(accent, alpha: 0.18))
        context.fillEllipse(in: ring)
        context.setStrokeColor(TrailPainter.color(accent, alpha: 0.9))
        context.setLineWidth(2)
        context.strokeEllipse(in: ring)
        // The glyph is drawn in its own bottom-left box: flip it back where it goes.
        let size: CGFloat = 28
        context.translateBy(x: point.x - size * 4 / 24, y: point.y - size * 4 / 24 + size)
        context.scaleBy(x: 1, y: -1)
        context.addPath(TrailPainter.pointerPath(size: size))
        context.setFillColor(TrailPainter.color(accent))
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.setLineWidth(2)
        context.setLineJoin(.round)
        context.drawPath(using: .fillStroke)
        context.restoreGState()
    }

    /// Encodes in memory, then writes the file created 0600 (and forced to 0600 if it was already there).
    static func writeJPEG(_ image: CGImage, to file: URL, quality: Double) -> Bool {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return false }
        let manager = FileManager.default
        guard manager.createFile(atPath: file.path, contents: data as Data, attributes: [.posixPermissions: 0o600]) else { return false }
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return true
    }
}
