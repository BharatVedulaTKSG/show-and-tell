import AVFoundation
import Foundation

/// Converts audio in any PCM format to 16 kHz mono Float32, buffer by buffer (keeps resampler state between calls).
final class Mono16kConverter {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter

    init(from inputFormat: AVAudioFormat) throws {
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw VoiceError.noInputDevice }
        guard let converter = AVAudioConverter(from: inputFormat, to: Self.format) else {
            throw VoiceError.audioSetupFailed("no converter from \(inputFormat) to 16 kHz mono")
        }
        converter.downmix = true
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        self.inputFormat = inputFormat
        self.converter = converter
    }

    /// The converted samples of one input buffer. Resampler latency means the count is approximate.
    func convert(_ buffer: AVAudioPCMBuffer, endOfStream: Bool = false) -> [Float] {
        let ratio = Self.format.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return [] }
        var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if given {
                inputStatus.pointee = endOfStream ? .endOfStream : .noDataNow
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, let channel = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}

/// Audio files to 16 kHz mono Float32.
public enum VoiceAudio {
    /// Reads a whole audio file (aiff, wav, m4a, …) as 16 kHz mono Float32 samples.
    public static func load16kMono(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let converter = try Mono16kConverter(from: format)
        var samples: [Float] = []
        let chunk: AVAudioFrameCount = 16_384
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { break }
            try file.read(into: buffer, frameCount: chunk)
            if buffer.frameLength == 0 { break }
            let last = file.framePosition >= file.length
            samples.append(contentsOf: converter.convert(buffer, endOfStream: last))
        }
        return samples
    }
}

