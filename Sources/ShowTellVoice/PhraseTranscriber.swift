import FluidAudio
import Foundation
import PointerCore
import ShowTellCore

/// Turns one segment of audio into a `HeardPhrase` with Parakeet, one at a time.
///
/// Waits for `ParakeetModel.shared` to be ready, so audio heard before the model loads is kept and transcribed later.
/// Words outside speech are dropped with PointerCore's `SpeechGate`, so silence never becomes words.
actor PhraseTranscriber {
    /// FluidAudio: a clip shorter than its 1.5 s window can fail to decode, so short clips are padded with silence.
    /// (Same quirk as OpenMausBot's ParakeetEngine.swift.)
    static let shortestSamples = Int(16_000 * 1.5)

    private let model: ParakeetModel

    init(model: ParakeetModel = .shared) {
        self.model = model
    }

    /// Transcribes a segment. Returns nil when nothing but silence or markers was heard.
    func transcribe(_ segment: SpeechSegmenter.Segment) async throws -> HeardPhrase? {
        let samples = segment.samples
        guard SpeechGate.anySpeech(samples) else { return nil }
        let manager = await model.readyManager()

        let padded = samples.count < Self.shortestSamples
            ? samples + [Float](repeating: 0, count: Self.shortestSamples - samples.count)
            : samples
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(padded, decoderState: &state)
        let timings = buildWordTimings(from: result.tokenTimings ?? [])
        let heard = Heard(text: result.text, words: timings.map { HeardWord(text: $0.word, start: $0.startTime, end: $0.endTime) })
        let kept = SpeechGate.kept(heard, samples: samples)
        let text = kept.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let words = kept.words.map { Word(text: $0.text, start: segment.time + $0.start, end: segment.time + $0.end) }
        let start = min(segment.speechStart, words.first?.start ?? segment.speechStart)
        let end = max(segment.speechEnd, words.last?.end ?? segment.speechEnd)
        return HeardPhrase(start: start, end: end, text: text, words: words)
    }
}

