import XCTest
@testable import ShowTellVoice

final class SpeechSegmenterTests: XCTestCase {
    private let rate = 16_000.0

    /// Deterministic low noise (about -60 dBFS RMS).
    private func noise(_ seconds: Double, amplitude: Float = 0.001, seed: inout UInt64) -> [Float] {
        (0..<Int(seconds * rate)).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let unit = Float(seed >> 40) / Float(1 << 24) * 2 - 1
            return unit * amplitude * 1.7
        }
    }

    private func tone(_ seconds: Double, amplitude: Float = 0.2, frequency: Double = 220) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(sin(2 * .pi * frequency * Double($0) / rate)) * amplitude }
    }

    /// Feeds audio in 100 ms buffers, like a mic tap, then flushes.
    private func run(_ samples: [Float], startTime: Double = 0, segmenter: inout SpeechSegmenter) -> [SpeechSegmenter.Segment] {
        var out: [SpeechSegmenter.Segment] = []
        let chunk = 1_600
        var index = 0
        while index < samples.count {
            let end = min(index + chunk, samples.count)
            out += segmenter.append(Array(samples[index..<end]), startTime: startTime + Double(index) / rate)
            index = end
        }
        return out
    }

    func testSilenceMakesNoPhrases() {
        var seed: UInt64 = 1
        var segmenter = SpeechSegmenter()
        var segments = run(noise(10, seed: &seed), segmenter: &segmenter)
        segments += segmenter.flush()
        XCTAssertTrue(segments.isEmpty)
        XCTAssertFalse(segmenter.inSpeech)
        XCTAssertLessThan(segmenter.noiseFloor, 0.004)
    }

    func testTwoToneBurstsMakeTwoPhrasesWithTimes() {
        var seed: UInt64 = 2
        var audio = noise(1, seed: &seed)
        audio += tone(1.0)
        audio += noise(1.5, seed: &seed)
        audio += tone(0.8)
        audio += noise(1.5, seed: &seed)
        var segmenter = SpeechSegmenter()
        let start = 10.0
        var segments = run(audio, startTime: start, segmenter: &segmenter)
        XCTAssertEqual(segments.count, 2, "both phrases close on their own after 700 ms of silence")
        segments += segmenter.flush()
        XCTAssertEqual(segments.count, 2)

        let first = segments[0]
        XCTAssertEqual(first.speechStart, start + 1.0, accuracy: 0.07)
        XCTAssertEqual(first.speechEnd, start + 2.0, accuracy: 0.07)
        // Pre-roll of ~250 ms before speech.
        XCTAssertEqual(first.speechStart - first.time, 0.25, accuracy: 0.07)
        // Samples cover the pre-roll, the speech and a short tail; not the whole 700 ms of silence.
        XCTAssertGreaterThan(first.duration, 1.2)
        XCTAssertLessThan(first.duration, 1.6)

        let second = segments[1]
        XCTAssertEqual(second.speechStart, start + 3.5, accuracy: 0.07)
        XCTAssertEqual(second.speechEnd, start + 4.3, accuracy: 0.07)
    }

    func testShortBurstIsDropped() {
        var seed: UInt64 = 3
        var audio = noise(1, seed: &seed)
        audio += tone(0.15)
        audio += noise(1.5, seed: &seed)
        var segmenter = SpeechSegmenter()
        var segments = run(audio, segmenter: &segmenter)
        segments += segmenter.flush()
        XCTAssertTrue(segments.isEmpty)
    }

    func testSingleClickDoesNotOpenPhrase() {
        var seed: UInt64 = 4
        var audio = noise(1, seed: &seed)
        audio += tone(0.03, amplitude: 0.5)
        audio += noise(1, seed: &seed)
        var segmenter = SpeechSegmenter()
        _ = run(audio, segmenter: &segmenter)
        XCTAssertFalse(segmenter.inSpeech)
    }

    func testLongSpeechIsSplitUnderTwentySeconds() {
        var seed: UInt64 = 5
        var audio = noise(0.5, seed: &seed)
        // 45 s of "speech": tone with small dips every 2.3 s so the split has somewhere quiet to cut.
        for _ in 0..<20 {
            audio += tone(2.2)
            audio += tone(0.1, amplitude: 0.05)
        }
        audio += tone(1.0)
        audio += noise(1.5, seed: &seed)
        var segmenter = SpeechSegmenter()
        var segments = run(audio, segmenter: &segmenter)
        segments += segmenter.flush()
        XCTAssertGreaterThanOrEqual(segments.count, 3)
        for segment in segments {
            XCTAssertLessThanOrEqual(segment.duration, 20.05)
        }
        // Contiguous: each piece starts where the last ended, and together they cover the speech.
        for (a, b) in zip(segments, segments.dropFirst()) {
            XCTAssertEqual(a.time + a.duration, b.time, accuracy: 0.001)
        }
        let total = segments.last!.speechEnd - segments.first!.speechStart
        XCTAssertEqual(total, 47, accuracy: 0.2)
    }

    func testFlushClosesOpenPhrase() {
        var seed: UInt64 = 6
        var audio = noise(0.5, seed: &seed)
        audio += tone(1.0)
        var segmenter = SpeechSegmenter()
        let segments = run(audio, segmenter: &segmenter)
        XCTAssertTrue(segments.isEmpty)
        XCTAssertTrue(segmenter.inSpeech)
        let flushed = segmenter.flush()
        XCTAssertEqual(flushed.count, 1)
        XCTAssertEqual(flushed[0].speechStart, 0.5, accuracy: 0.07)
        XCTAssertFalse(segmenter.inSpeech)
    }

    func testAdaptsToNoisyRoom() {
        var seed: UInt64 = 7
        // A loud-ish room (RMS ~0.01) should not count as speech once the floor has adapted…
        var audio = noise(3, amplitude: 0.01, seed: &seed)
        var segmenter = SpeechSegmenter()
        var segments = run(audio, segmenter: &segmenter)
        segments += segmenter.flush()
        XCTAssertTrue(segments.isEmpty, "steady background noise is not speech")
        // …but speech over it still is.
        var segmenter2 = SpeechSegmenter()
        audio = noise(3, amplitude: 0.01, seed: &seed) + tone(1.0, amplitude: 0.2) + noise(1.5, amplitude: 0.01, seed: &seed)
        segments = run(audio, segmenter: &segmenter2)
        XCTAssertEqual(segments.count, 1)
    }

    func testTimeGapReanchors() {
        var seed: UInt64 = 8
        var segmenter = SpeechSegmenter()
        _ = segmenter.append(noise(1, seed: &seed), startTime: 0)
        _ = segmenter.append(tone(1.0), startTime: 1)
        XCTAssertTrue(segmenter.inSpeech)
        // The device changed: audio resumes 5 s later. The open phrase is closed.
        let closed = segmenter.append(noise(0.5, seed: &seed), startTime: 7)
        XCTAssertEqual(closed.count, 1)
        XCTAssertFalse(segmenter.inSpeech)
    }
}
