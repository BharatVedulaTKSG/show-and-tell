import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Errors from `FrameExtractor`.
public enum FrameExtractorError: Error, LocalizedError {
    case noVideoTrack(URL)
    case cannotWrite(URL)
    case cannotRead(URL)

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack(let url): return "No video track in \(url.lastPathComponent)."
        case .cannotWrite(let url): return "Could not write \(url.lastPathComponent)."
        case .cannotRead(let url): return "Could not read the image \(url.lastPathComponent)."
        }
    }
}

/// Pulls stills from a session's screen recording. Claude reads stills, not video.
public enum FrameExtractor {
    /// Long edge of the frames written for moments.
    public static let momentFrameWidth = 1568
    /// How close to the asked time a frame must be (seconds, either side).
    public static let tolerance = 0.05

    /// Frames of `video` at each of `times` (video seconds, clamped to the video's length), scaled down to at most
    /// `maxWidth` pixels wide (0 or less: full size). Rotation from the track's transform is applied.
    public static func frames(video: URL, times: [Double], maxWidth: Int) async throws -> [CGImage] {
        let asset = AVURLAsset(url: video)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard !tracks.isEmpty else { throw FrameExtractorError.noVideoTrack(video) }
        let duration = try await asset.load(.duration).seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let tol = CMTime(seconds: tolerance, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tol
        generator.requestedTimeToleranceAfter = tol
        if maxWidth > 0 {
            // maximumSize keeps the aspect ratio; the height bound is effectively unlimited.
            generator.maximumSize = CGSize(width: maxWidth, height: 100_000)
        }
        var images: [CGImage] = []
        images.reserveCapacity(times.count)
        for t in times {
            let clamped = clamp(t, duration: duration)
            let time = CMTime(seconds: clamped, preferredTimescale: 600)
            do {
                images.append(try await generator.image(at: time).image)
            } catch {
                // The very end of a file sometimes has no decodable frame: step back once and retry, wider.
                generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
                defer { generator.requestedTimeToleranceBefore = tol }
                images.append(try await generator.image(at: CMTime(seconds: max(0, clamped - 0.1), preferredTimescale: 600)).image)
            }
        }
        return images
    }

    /// `t` clamped to [0, duration - 1 ms].
    static func clamp(_ t: Double, duration: Double) -> Double {
        guard t.isFinite else { return 0 }
        guard duration.isFinite, duration > 0 else { return max(0, t) }
        return min(max(0, t), max(0, duration - 0.001))
    }

    /// Writes `image` as a JPEG (quality 0…1) atomically, mode 0600.
    public static func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.8) throws {
        guard let data = jpegData(image, quality: quality) else { throw FrameExtractorError.cannotWrite(url) }
        try SessionStore.writeAtomically(data, to: url)
    }

    /// JPEG bytes of `image`.
    public static func jpegData(_ image: CGImage, quality: Double = 0.8) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// JPEG bytes of the image file at `url`, scaled down so its long edge is at most `maxLongEdge` pixels (the file's
    /// own bytes when it is a JPEG already small enough).
    public static func jpegData(fileAt url: URL, maxLongEdge: Int, quality: Double = 0.8) throws -> Data {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw FrameExtractorError.cannotRead(url) }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let height = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let isJPEG = (CGImageSourceGetType(source) as String?) == UTType.jpeg.identifier
        if isJPEG, width > 0, height > 0, max(width, height) <= maxLongEdge {
            return try Data(contentsOf: url)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let data = jpegData(image, quality: quality) else { throw FrameExtractorError.cannotRead(url) }
        return data
    }

    /// Session-clock times of the frames for a moment: start, middle and end of the hold (fewer for short holds).
    static func momentTimes(_ moment: Moment) -> [Double] {
        let start = min(moment.start, moment.end), end = max(moment.start, moment.end)
        let length = end - start
        if length < 0.4 { return [(start + end) / 2] }
        if length < 1.2 { return [start, end] }
        return [start, (start + end) / 2, end]
    }

    /// Writes `frames/moment-<n>-<k>.jpg` (k = 1…3) for every moment at the start, middle and end of its hold, mapped
    /// into the video through `VideoInfo.offset` and clamped to its length, and replaces those moments' entries in
    /// `session.frames`. Does nothing without a video; a moment whose frames fail is skipped (logged to stderr).
    public static func extractMomentFrames(session: inout Session, folder: URL) async {
        guard let video = session.video else { return }
        let file = folder.appendingPathComponent(video.file)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let framesDir = folder.appendingPathComponent("frames", isDirectory: true)
        do { try SessionStore.makeDirectory(framesDir) } catch { log("cannot make \(framesDir.path): \(error)"); return }

        for moment in session.moments {
            // The video is of one display: a moment made on another screen has no picture in it.
            guard isOnVideo(moment, video: video) else {
                session.frames.removeAll { $0.momentId == moment.id }
                continue
            }
            let sessionTimes = momentTimes(moment)
            let videoTimes = sessionTimes.map { clamp($0 - video.offset, duration: video.duration) }
            do {
                let images = try await frames(video: file, times: videoTimes, maxWidth: momentFrameWidth)
                var made: [Frame] = []
                for (k, image) in images.enumerated() {
                    let name = "frames/moment-\(moment.id)-\(k + 1).jpg"
                    try writeJPEG(image, to: folder.appendingPathComponent(name))
                    made.append(Frame(file: name, time: videoTimes[k] + video.offset, momentId: moment.id))
                }
                session.frames.removeAll { $0.momentId == moment.id }
                session.frames.append(contentsOf: made)
            } catch {
                log("frames for moment \(moment.id) failed: \(error)")
            }
        }
        session.frames.sort { ($0.time, $0.file) < ($1.time, $1.file) }
    }

    /// Whether a moment was made on the display the video recorded: its point lies inside it (or, for an area, the box
    /// overlaps it).
    public static func isOnVideo(_ moment: Moment, video: VideoInfo) -> Bool {
        let shown = video.display.cgRect
        guard shown.width > 0, shown.height > 0 else { return true }
        if let area = moment.area?.cgRect, area.intersects(shown) { return true }
        // A point on the right or bottom edge still belongs to this display.
        return shown.insetBy(dx: -0.5, dy: -0.5).contains(moment.point.cgPoint)
    }

    static func log(_ message: String) {
        FileHandle.standardError.write(Data("[FrameExtractor] \(message)\n".utf8))
    }
}
