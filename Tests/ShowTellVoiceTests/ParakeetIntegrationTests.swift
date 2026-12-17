import XCTest
@testable import ShowTellVoice

/// End to end with the real model: macOS `say` speaks a sentence, FluidAudio's Parakeet v3 hears it.
/// Downloads the model (~0.5 GB) into the app support models folder the first time. Run with RUN_PARAKEET_TEST=1.
final class ParakeetIntegrationTests: XCTestCase {
    func testSaySentenceIsTranscribed() async throws {
        guard ProcessInfo.processInfo.environment["RUN_PARAKEET_TEST"] == "1" else {
            throw XCTSkip("Set RUN_PARAKEET_TEST=1 to download Parakeet v3 and run it.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("show-and-tell-voice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let aiff = folder.appendingPathComponent("speech.aiff")

        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", aiff.path, "Please move this button over here and make the title bigger."]
        try say.run()
        say.waitUntilExit()
        XCTAssertEqual(say.terminationStatus, 0)

        let speech = try VoiceAudio.load16kMono(url: aiff)
        XCTAssertGreaterThan(speech.count, 16_000)
        // Silence around it, so the segmenter has to find the speech.
        let silence = [Float](repeating: 0, count: 16_000)
        let samples = silence + speech + silence + silence

        let started = Date()
        var lastProgress = 0.0
        try await ParakeetModel.shared.prepare { lastProgress = $0 }
        let prepareSeconds = Date().timeIntervalSince(started)
        XCTAssertTrue(ParakeetModel.shared.isReady)
        XCTAssertTrue(ParakeetModel.shared.isDownloaded)

        let t0 = Date()
        let phrases = try await VoicePipeline.transcribe(samples: samples, startTime: 100)
        let transcribeSeconds = Date().timeIntervalSince(t0)
        let text = phrases.map(\.text).joined(separator: " ")
        print("PARAKEET prepare \(String(format: "%.1f", prepareSeconds)) s (last progress \(lastProgress)), "
            + "transcribe \(String(format: "%.2f", transcribeSeconds)) s: \(phrases.count) phrase(s): \"\(text)\"")
        for phrase in phrases {
            print("PARAKEET phrase \(phrase.start)–\(phrase.end): " + phrase.words.map { "\($0.text)@\(String(format: "%.2f", $0.start))" }.joined(separator: " "))
        }

        let lower = text.lowercased()
        for word in ["button", "here", "title", "bigger"] {
            XCTAssertTrue(lower.contains(word), "expected \"\(word)\" in \"\(text)\"")
        }
        let first = try XCTUnwrap(phrases.first)
        // Speech began after 1 s of silence, at session time 101.
        XCTAssertEqual(first.start, 101, accuracy: 0.4)
        let words = phrases.flatMap(\.words)
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(words.allSatisfy { $0.start >= 100.5 && $0.end <= 100 + Double(samples.count) / 16_000 + 0.1 })
        XCTAssertEqual(words.map(\.start), words.map(\.start).sorted())

        // Pure silence gives nothing.
        let none = try await VoicePipeline.transcribe(samples: [Float](repeating: 0, count: 48_000))
        XCTAssertTrue(none.isEmpty)
    }
}
