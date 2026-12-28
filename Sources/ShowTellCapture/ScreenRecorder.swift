// Ported from OpenMausBot native/pointer helper ScreenVideo.swift (and the start/stop parts of Recorder.swift), Apache 2.0.
import AVFoundation
import CoreMedia
import Foundation
import QuartzCore
import ScreenCaptureKit
import ShowTellCore

public enum ScreenRecorderError: Error, LocalizedError, Equatable {
    /// Screen Recording is not granted; nothing was asked of ScreenCaptureKit.
    case noAccess
    /// A recording is already running (or starting) on this recorder.
    case alreadyRecording
    /// ScreenCaptureKit listed no display.
    case noDisplay
    /// The mp4 writer could not be set up.
    case writerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noAccess: return "Show & Tell needs Screen Recording permission to record the screen."
        case .alreadyRecording: return "A screen recording is already running."
        case .noDisplay: return "No display to record."
        case .writerFailed(let reason): return "The screen recording could not be written: \(reason)"
        }
    }
}

/// One display as an H.264 mp4 through ScreenCaptureKit: no audio (the mic is the voice pipeline's), the pointer shown,
/// this app's windows left out (also those it opens later). At most 1920 px wide, 30 fps, BGRA frames.
///
/// The video's time 0 is the first complete frame's presentation time; `VideoInfo.offset` is that time on the session
/// clock, so video time = session time - offset. All state lives on one serial queue (the one frames arrive on).
public final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let widest = 1_920
    static let framesPerSecond: Int32 = 30
    static let bitRate = 8_000_000

    /// Called on the main thread when the stream stops by itself (display unplugged, permission revoked…). What was
    /// written is already finished by then; `stop()` returns it.
    public var onInterrupted: ((Error) -> Void)?

    private let queue = DispatchQueue(label: "dev.showandtell.screen-recorder", qos: .userInitiated)

    // Guarded by `queue`.
    private var starting = false
    /// `stop()` came while `start()` was still setting up: `start()` gives up at its next step and records nothing.
    private var cancelledWhileStarting = false
    /// What the running stream was built from, so its filter can be rebuilt when the kept windows change.
    private var scDisplay: SCDisplay?
    private var excludedPids: Set<pid_t> = []
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var file: URL?
    private var clock = SessionClock(origin: 0)
    private var displayRect = CGRect.zero
    private var pixelWidth = 0
    private var pixelHeight = 0
    private var firstPTS: CMTime?
    private var firstArrival: Double = 0
    private var lastPTS: CMTime?
    private var finishing: Task<VideoInfo?, Never>?

    /// Whether the pointer shows in the video (Settings). Read when `start` runs.
    public var showsCursor = true

    public override init() {
        super.init()
    }

    /// Starts recording the display containing `point` (global top-left points; the main display if none does)
    /// into `file`, replacing it. Returns once frames are flowing to the writer.
    ///
    /// Never prompts: without Screen Recording permission it throws `.noAccess` without touching ScreenCaptureKit.
    ///
    /// `pids`' windows are left out of the video, except the windows in `keepingWindows` (e.g. the drawn pointer and
    /// trail, which belong to this app but should show in the video). If `stop()` is called before this returns, it
    /// throws `CancellationError`, deletes the file and leaves nothing running.
    public func start(displayContaining point: CGPoint, to file: URL, clock: SessionClock, excluding pids: Set<pid_t>,
                      keepingWindows: [CGWindowID] = []) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw ScreenRecorderError.noAccess }
        try queue.sync {
            guard !starting, self.writer == nil, self.stream == nil else { throw ScreenRecorderError.alreadyRecording }
            starting = true
            cancelledWhileStarting = false
            finishing = nil
        }
        defer { queue.sync { starting = false; cancelledWhileStarting = false } }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        if queue.sync(execute: { cancelledWhileStarting }) { throw CancellationError() }
        guard let display = content.displays.first(where: { CGDisplayBounds($0.displayID).contains(point) })
            ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() })
            ?? content.displays.first else { throw ScreenRecorderError.noDisplay }
        let bounds = CGDisplayBounds(display.displayID)
        let filter = Self.filter(display: display, content: content, excluding: pids, keeping: keepingWindows)
        let perPoint = CaptureGeometry.pixelsPerPoint(pixelWidth: CGDisplayCopyDisplayMode(display.displayID)?.pixelWidth, pointsWide: bounds.width)
        let size = CaptureGeometry.videoSize(display: bounds.size, pixelsPerPoint: perPoint, widest: Self.widest)

        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.showsCursor = showsCursor
        configuration.capturesAudio = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: Self.framesPerSecond)
        configuration.queueDepth = 6

        try? FileManager.default.removeItem(at: file)
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        } catch {
            throw ScreenRecorderError.writerFailed(error.localizedDescription)
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Self.bitRate,
                AVVideoMaxKeyFrameIntervalKey: Int(Self.framesPerSecond) * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ] as [String: Any],
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw ScreenRecorderError.writerFailed("the video input was refused") }
        writer.add(input)
        guard writer.startWriting() else {
            throw ScreenRecorderError.writerFailed(writer.error?.localizedDescription ?? "the writer did not start")
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

        // The writer is in place before the first frame can arrive, unless a stop came in meanwhile.
        let stoppedMeanwhile = queue.sync { () -> Bool in
            if cancelledWhileStarting { return true }
            self.writer = writer
            self.input = input
            self.file = file
            self.clock = clock
            self.displayRect = bounds
            self.pixelWidth = size.width
            self.pixelHeight = size.height
            self.firstPTS = nil
            self.lastPTS = nil
            self.scDisplay = display
            self.excludedPids = pids
            return false
        }
        if stoppedMeanwhile {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: file)
            throw CancellationError()
        }
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await stream.startCapture()
        } catch {
            queue.sync {
                if self.writer === writer { self.writer = nil; self.input = nil; self.file = nil }
            }
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        let kept = queue.sync { () -> Bool in
            guard self.writer === writer else { return false }
            self.stream = stream
            return true
        }
        // Stopped (or interrupted) while starting: nothing more to keep running.
        if !kept {
            try? await stream.stopCapture()
            throw CancellationError()
        }
    }

    /// Rebuilds the running stream's filter so `windows` (this app's overlay panels, which change when displays do)
    /// stay in the video. Does nothing when not recording.
    public func updateKeptWindows(_ windows: [CGWindowID]) async {
        guard let (stream, display, pids) = queue.sync(execute: { () -> (SCStream, SCDisplay, Set<pid_t>)? in
            guard let stream, let scDisplay else { return nil }
            return (stream, scDisplay, excludedPids)
        }) else { return }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
        let current = content.displays.first { $0.displayID == display.displayID } ?? display
        try? await stream.updateContentFilter(Self.filter(display: current, content: content, excluding: pids, keeping: windows))
    }

    /// The display without `pids`' windows, except `keeping`.
    static func filter(display: SCDisplay, content: SCShareableContent, excluding pids: Set<pid_t>, keeping: [CGWindowID]) -> SCContentFilter {
        let skipped = content.applications.filter { pids.contains($0.processID) }
        let kept = Set(keeping)
        let windows = content.windows.filter { kept.contains($0.windowID) }
        return SCContentFilter(display: display, excludingApplications: skipped, exceptingWindows: windows)
    }

    /// Stops recording, finishes the mp4 and describes it; nil when nothing was recorded or the file failed. If the
    /// stream already stopped by itself, returns what was written then. Safe to call when not recording (nil).
    public func stop() async -> VideoInfo? {
        let end = CACurrentMediaTime()
        let task = finish(endHost: end, stopStream: true)
        let info = await task.value
        queue.sync { if finishing == task { finishing = nil } }
        return info
    }

    // MARK: - Finishing

    /// The one finishing task of the current recording, made on first call. Later calls (stop after an interruption)
    /// get the same task.
    private func finish(endHost: Double?, stopStream: Bool) -> Task<VideoInfo?, Never> {
        queue.sync {
            if starting { cancelledWhileStarting = true }
            if let finishing { return finishing }
            let job = Job(stream: stopStream ? stream : nil, writer: writer, input: input, file: file, clock: clock, display: displayRect,
                          pixelWidth: pixelWidth, pixelHeight: pixelHeight, first: firstPTS, firstArrival: firstArrival, last: lastPTS, endHost: endHost)
            // No frame is appended after this: the handler finds no writer.
            stream = nil
            writer = nil
            input = nil
            file = nil
            scDisplay = nil
            let task = Task { await job.run() }
            finishing = task
            return task
        }
    }

    /// What finishing needs, taken off the queue in one piece.
    private struct Job: @unchecked Sendable {
        var stream: SCStream?
        var writer: AVAssetWriter?
        var input: AVAssetWriterInput?
        var file: URL?
        var clock: SessionClock
        var display: CGRect
        var pixelWidth: Int
        var pixelHeight: Int
        var first: CMTime?
        var firstArrival: Double
        var last: CMTime?
        var endHost: Double?

        func run() async -> VideoInfo? {
            if let stream { try? await stream.stopCapture() }
            guard let writer, let input, let file else { return nil }
            guard let first, writer.status == .writing else {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            input.markAsFinished()
            let end = ScreenRecorder.endTime(first: first, firstArrival: firstArrival, last: last ?? first, stoppedAtHost: endHost)
            writer.endSession(atSourceTime: end)
            await writer.finishWriting()
            guard writer.status == .completed else { return nil }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return VideoInfo(file: file.lastPathComponent,
                             offset: CaptureGeometry.sessionTime(pts: first, arrivedAtHost: firstArrival, clock: clock),
                             duration: max(0, CMTimeGetSeconds(CMTimeSubtract(end, first))),
                             display: STRect(display), pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        }
    }

    /// Where the video ends: at the last frame, or, when stopped by the person and the frames are on the host clock,
    /// at the moment of stopping (a still screen sends no new frames, so the last one is held until then).
    static func endTime(first: CMTime, firstArrival: Double, last: CMTime, stoppedAtHost: Double?) -> CMTime {
        guard let stoppedAtHost else { return last }
        let onHostClock = abs(CMTimeGetSeconds(first) - firstArrival) <= 5
        guard onHostClock else { return last }
        let stopped = CMTime(seconds: stoppedAtHost, preferredTimescale: 1_000_000_000)
        return CMTimeMaximum(last, stopped)
    }

    // MARK: - SCStreamOutput, SCStreamDelegate

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // On `queue`. Only complete frames: idle and blank ones carry no new picture.
        guard type == .screen, sampleBuffer.isValid, let writer, let input, writer.status == .writing,
              let attachments = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = attachments[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              input.isReadyForMoreMediaData else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard time.isValid else { return }
        if firstPTS == nil {
            writer.startSession(atSourceTime: time)
            firstPTS = time
            firstArrival = CACurrentMediaTime()
        } else if let lastPTS, CMTimeCompare(time, lastPTS) <= 0 {
            return
        }
        if input.append(sampleBuffer) { lastPTS = time }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        // Display unplugged, permission revoked, the system stopped sharing: keep what was written.
        let task = finish(endHost: nil, stopStream: false)
        Task {
            _ = await task.value
            await MainActor.run { self.onInterrupted?(error) }
        }
    }
}
