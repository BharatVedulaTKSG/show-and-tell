import CoreGraphics
import CoreMedia
import ShowTellCore

/// The pure arithmetic behind pictures and video: sizes, source rects and clock mapping. No ScreenCaptureKit here.
enum CaptureGeometry {
    /// Pixels per point of a display: its native mode's pixel width over its width in points, 2 when unknown.
    static func pixelsPerPoint(pixelWidth: Int?, pointsWide: CGFloat) -> CGFloat {
        guard let pixelWidth, pixelWidth > 0, pointsWide > 0 else { return 2 }
        return CGFloat(pixelWidth) / pointsWide
    }

    /// The size of a whole-display picture: the display's pixels, at most `widest` wide, keeping its aspect.
    static func pictureSize(display: CGSize, pixelsPerPoint: CGFloat, widest: Int) -> (width: Int, height: Int) {
        let native = (display.width * pixelsPerPoint).rounded()
        let width = max(1, min(CGFloat(widest), native))
        let height = max(1, (width * display.height / max(display.width, 1)).rounded())
        return (Int(width), Int(height))
    }

    /// An area's source rect relative to its display's top left in points (what SCStreamConfiguration.sourceRect
    /// takes), clipped to the display; nil when nothing of it is on the display.
    static func areaSource(_ area: CGRect, display: CGRect) -> CGRect? {
        let source = area.offsetBy(dx: -display.minX, dy: -display.minY).intersection(CGRect(origin: .zero, size: display.size))
        guard !source.isNull, source.width >= 1, source.height >= 1 else { return nil }
        return source
    }

    /// The size of an area's picture: the area's pixels, at most `widest` wide, keeping its aspect.
    static func areaSize(source: CGRect, pixelsPerPoint: CGFloat, widest: Int) -> (width: Int, height: Int) {
        let width = max(1, min(CGFloat(widest), (source.width * pixelsPerPoint).rounded()))
        let height = max(1, (width * source.height / max(source.width, 1)).rounded())
        return (Int(width), Int(height))
    }

    /// The size of a video frame: the display's pixels, at most `widest` wide, keeping its aspect, both even (H.264).
    static func videoSize(display: CGSize, pixelsPerPoint: CGFloat, widest: Int) -> (width: Int, height: Int) {
        let picture = pictureSize(display: display, pixelsPerPoint: pixelsPerPoint, widest: widest)
        return (max(2, picture.width - picture.width % 2), max(2, picture.height - picture.height % 2))
    }

    /// The session-clock time of a sample's presentation time. ScreenCaptureKit stamps frames on the host clock
    /// (mach absolute time in seconds, the clock CACurrentMediaTime reads), so the PTS converts with the session
    /// clock directly. As a guard against a stream on another clock, a PTS more than `tolerance` seconds from the
    /// host time the frame arrived is not trusted and the arrival time is used instead.
    static func sessionTime(pts: CMTime, arrivedAtHost arrival: Double, clock: SessionClock, tolerance: Double = 5) -> Double {
        let seconds = CMTimeGetSeconds(pts)
        let host = seconds.isFinite && abs(seconds - arrival) <= tolerance ? seconds : arrival
        return clock.time(hostSeconds: host)
    }
}
