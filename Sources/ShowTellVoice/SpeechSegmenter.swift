import Foundation

/// Splits a stream of 16 kHz mono audio into phrases by loudness: a small, pure voice-activity detector.
///
/// Audio is looked at in 30 ms frames. While nobody speaks, an adaptive noise floor follows the room. Speech starts
/// when a frame stands well above that floor (and above an absolute minimum), and the phrase keeps ~250 ms of audio
/// from before that point so the first syllable is not clipped. It ends after ~700 ms below the floor-relative
/// threshold. A phrase that runs past 20 s is cut at its quietest recent frame and continues as a new phrase, and a
/// phrase with less than 0.3 s of speech is dropped.
///
/// It holds no clock of its own: each `append` says when its first sample was heard (session seconds), and the
/// segments it returns carry session times.
public struct SpeechSegmenter: Sendable {
    /// Tuning. The defaults are the app's.
    public struct Config: Sendable, Equatable {
        public var sampleRate: Double = 16_000
        public var frameSeconds: Double = 0.03
        /// Audio kept from before speech began.
        public var preRollSeconds: Double = 0.25
        /// Silence that ends a phrase.
        public var hangoverSeconds: Double = 0.7
        /// Longer phrases are split.
        public var maxPhraseSeconds: Double = 20
        /// Phrases with less speech than this are dropped (clicks, coughs).
        public var minSpeechSeconds: Double = 0.3
        /// Speech starts at this many times the noise floor's RMS (~ +10 dB)…
        public var startRatio: Float = 3.2
        /// …and never below this RMS.
        public var minStartRMS: Float = 0.006
        /// Speech continues while frames stay above this many times the floor…
        public var continueRatio: Float = 2.0
        /// …and above this RMS.
        public var minContinueRMS: Float = 0.004
        /// Consecutive loud frames needed to start (60 ms), so a single click does not open a phrase.
        public var startFrames: Int = 2
        /// When splitting a long phrase, the cut is placed at the quietest frame within this many final seconds.
        public var splitSearchSeconds: Double = 3
        /// How fast the floor rises toward louder background, and falls toward quieter background, per frame.
        public var floorRise: Float = 0.02
        public var floorFall: Float = 0.25
        /// Starting floor before any audio is heard.
        public var initialFloor: Float = 0.002
        /// The first audio after (re)starting only teaches the floor; speech cannot start during it.
        public var calibrationSeconds: Double = 0.3
        /// While in speech, the floor may still rise toward the quietest frame in this window, so steady loud
        /// background (a fan turning on) cannot hold a phrase open forever.
        public var speechFloorWindowSeconds: Double = 4
        /// How fast the floor rises per frame while in speech (gentler than when idle).
        public var speechFloorRise: Float = 0.005
        /// A gap (or overlap) larger than this between where audio was expected and where an `append` says it starts
        /// re-anchors the timeline, ending any open phrase.
        public var gapToleranceSeconds: Double = 0.1

        public init() {}

        var frameSize: Int { max(1, Int((sampleRate * frameSeconds).rounded())) }
    }

    /// One phrase of audio, ready to transcribe.
    public struct Segment: Equatable, Sendable {
        /// Session time of `samples[0]` (includes pre-roll).
        public var time: Double
        /// 16 kHz mono samples: pre-roll, the speech, and a short tail of the closing silence.
        public var samples: [Float]
        /// Session time when speech was first detected.
        public var speechStart: Double
        /// Session time of the end of the last loud frame.
        public var speechEnd: Double

        public init(time: Double, samples: [Float], speechStart: Double, speechEnd: Double) {
            self.time = time; self.samples = samples; self.speechStart = speechStart; self.speechEnd = speechEnd
        }

        /// Seconds of audio held.
        public var duration: Double { Double(samples.count) / 16_000 }
    }

    public let config: Config
    /// The current noise floor (RMS), for diagnostics and tests.
    public private(set) var noiseFloor: Float
    /// Whether a phrase is open.
    public var inSpeech: Bool { phrase != nil }

    // Timeline: session time of the next sample to arrive, nil before the first append.
    private var nextTime: Double?
    // Samples not yet making a whole frame, and the session time of the first of them.
    private var partial: [Float] = []
    private var partialTime: Double = 0
    // Recent frames while idle, newest last, for pre-roll.
    private var recent: [(time: Double, samples: [Float])] = []
    private var loudRun = 0
    // Frames seen since (re)starting, for calibration.
    private var framesSeen = 0

    private struct OpenPhrase {
        var time: Double
        var samples: [Float] = []
        var rms: [Float] = []
        var speechStart: Double
        /// Index (in frames) just past the last loud frame.
        var lastLoudFrameEnd: Int
        var silentRun = 0
    }
    private var phrase: OpenPhrase?

    public init(config: Config = Config()) {
        self.config = config
        noiseFloor = config.initialFloor
    }

    /// Feeds audio heard starting at `startTime` (session seconds). Returns the phrases that closed.
    public mutating func append(_ samples: [Float], startTime: Double) -> [Segment] {
        var out: [Segment] = []
        if let expected = nextTime, abs(startTime - expected) > config.gapToleranceSeconds {
            // The stream jumped (device change, dropped audio): close what is open and start over at the new time.
            if let segment = closePhrase() { out.append(segment) }
            partial.removeAll()
            recent.removeAll()
            loudRun = 0
            framesSeen = 0
            nextTime = nil
        }
        if nextTime == nil {
            nextTime = startTime
            partialTime = startTime
        }
        if partial.isEmpty { partialTime = nextTime! }
        nextTime! += Double(samples.count) / config.sampleRate

        partial.append(contentsOf: samples)
        let size = config.frameSize
        var offset = 0
        while partial.count - offset >= size {
            let frame = Array(partial[offset..<(offset + size)])
            let frameTime = partialTime + Double(offset) / config.sampleRate
            out.append(contentsOf: process(frame: frame, time: frameTime))
            offset += size
        }
        if offset > 0 {
            partial.removeFirst(offset)
            partialTime += Double(offset) / config.sampleRate
        }
        return out
    }

    /// Ends the open phrase, if any (the mic is going off). Leftover samples shorter than a frame are included.
    public mutating func flush() -> [Segment] {
        if phrase != nil, !partial.isEmpty {
            phrase!.samples.append(contentsOf: partial)
        }
        partial.removeAll()
        recent.removeAll()
        loudRun = 0
        framesSeen = 0
        nextTime = nil
        if let segment = closePhrase() { return [segment] }
        return []
    }

    /// RMS of a run of samples.
    public static func rms<C: Collection>(_ samples: C) -> Float where C.Element == Float {
        guard !samples.isEmpty else { return 0 }
        let power = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        return power.squareRoot()
    }

    // MARK: - Frames

    private var startThreshold: Float { max(config.minStartRMS, noiseFloor * config.startRatio) }
    private var continueThreshold: Float { max(config.minContinueRMS, noiseFloor * config.continueRatio) }
    private var preRollFrames: Int { Int((config.preRollSeconds / config.frameSeconds).rounded()) }
    private var hangoverFrames: Int { max(1, Int((config.hangoverSeconds / config.frameSeconds).rounded())) }

    private mutating func process(frame: [Float], time: Double) -> [Segment] {
        let level = Self.rms(frame)
        framesSeen += 1
        guard phrase != nil else {
            idle(frame: frame, time: time, level: level)
            return []
        }
        var out: [Segment] = []
        phrase!.samples.append(contentsOf: frame)
        phrase!.rms.append(level)
        trackFloorDuringSpeech()
        if level >= continueThreshold {
            phrase!.silentRun = 0
            phrase!.lastLoudFrameEnd = phrase!.rms.count
        } else {
            phrase!.silentRun += 1
        }
        if phrase!.silentRun >= hangoverFrames {
            if let segment = closePhrase() { out.append(segment) }
        } else if Double(phrase!.samples.count) / config.sampleRate >= config.maxPhraseSeconds {
            if let segment = splitPhrase() { out.append(segment) }
        }
        return out
    }

    private mutating func idle(frame: [Float], time: Double, level: Float) {
        recent.append((time, frame))
        let keep = preRollFrames + config.startFrames
        if recent.count > keep { recent.removeFirst(recent.count - keep) }

        let calibrating = Double(framesSeen) * config.frameSeconds <= config.calibrationSeconds
        if calibrating {
            // Learn the room fast: the floor follows the frames directly.
            noiseFloor = framesSeen == 1 ? max(level, 1e-5) : max(1e-5, noiseFloor + (level - noiseFloor) * 0.5)
            return
        }
        if level >= startThreshold {
            loudRun += 1
            if loudRun >= config.startFrames { open() }
            return
        }
        loudRun = 0
        // Only quiet frames teach the floor what the room sounds like.
        let rate = level > noiseFloor ? config.floorRise : config.floorFall
        noiseFloor += (level - noiseFloor) * rate
        noiseFloor = max(noiseFloor, 1e-5)
    }

    /// Raises the floor slowly toward the quietest frame of the last window, if even that is above it.
    private mutating func trackFloorDuringSpeech() {
        guard let open = phrase else { return }
        let window = max(1, Int((config.speechFloorWindowSeconds / config.frameSeconds).rounded()))
        guard open.rms.count >= window else { return }
        let quietest = open.rms.suffix(window).min() ?? 0
        if quietest > noiseFloor { noiseFloor += (quietest - noiseFloor) * config.speechFloorRise }
    }

    /// Opens a phrase from the frames in `recent`: the pre-roll plus the loud run that triggered it.
    private mutating func open() {
        let loudCount = loudRun
        let frames = recent
        let speechIndex = max(0, frames.count - loudCount)
        var open = OpenPhrase(time: frames.first?.time ?? 0, speechStart: frames[speechIndex].time, lastLoudFrameEnd: frames.count)
        for item in frames {
            open.samples.append(contentsOf: item.samples)
            open.rms.append(Self.rms(item.samples))
        }
        phrase = open
        recent.removeAll()
        loudRun = 0
    }

    /// Closes the open phrase: trims the closing silence to a short tail, drops it if too little speech was heard.
    private mutating func closePhrase() -> Segment? {
        guard let open = phrase else { return nil }
        phrase = nil
        let size = config.frameSize
        let frameSeconds = Double(size) / config.sampleRate
        let speechEnd = open.time + Double(open.lastLoudFrameEnd) * frameSeconds
        guard speechEnd - open.speechStart >= config.minSpeechSeconds else { return nil }
        // Keep up to 200 ms after the last loud frame: word endings trail off.
        let tailFrames = Int((0.2 / frameSeconds).rounded())
        let keep = min(open.samples.count, (open.lastLoudFrameEnd + tailFrames) * size)
        return Segment(time: open.time, samples: Array(open.samples.prefix(keep)), speechStart: open.speechStart, speechEnd: speechEnd)
    }

    /// Cuts a phrase that grew past the limit at its quietest recent frame; the rest stays open as a new phrase.
    private mutating func splitPhrase() -> Segment? {
        guard let open = phrase else { return nil }
        let size = config.frameSize
        let frameSeconds = Double(size) / config.sampleRate
        let frames = open.rms.count
        let search = max(1, Int((config.splitSearchSeconds / frameSeconds).rounded()))
        let lower = max(1, frames - search)
        var cut = frames
        var quietest = Float.greatestFiniteMagnitude
        for index in lower..<frames where open.rms[index] < quietest {
            quietest = open.rms[index]
            cut = index
        }
        // Cut after the quiet frame (it ends the first part).
        cut = min(frames, cut + 1)
        let cutTime = open.time + Double(cut) * frameSeconds

        let firstEndFrame = min(open.lastLoudFrameEnd, cut)
        let first = Segment(
            time: open.time,
            samples: Array(open.samples.prefix(cut * size)),
            speechStart: open.speechStart,
            speechEnd: max(open.speechStart, open.time + Double(firstEndFrame) * frameSeconds))

        var rest = OpenPhrase(
            time: cutTime, speechStart: cutTime,
            lastLoudFrameEnd: max(0, open.lastLoudFrameEnd - cut))
        rest.samples = Array(open.samples.dropFirst(cut * size))
        rest.rms = Array(open.rms.dropFirst(cut))
        rest.silentRun = open.silentRun
        phrase = rest
        let speech = first.speechEnd - first.speechStart
        return speech >= config.minSpeechSeconds ? first : nil
    }
}

