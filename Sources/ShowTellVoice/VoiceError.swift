import Foundation

/// Why the voice pipeline or the Parakeet model could not do what was asked.
public enum VoiceError: LocalizedError, Equatable, Sendable {
    /// Microphone access was never granted (or was denied). Call `VoicePipeline.requestMicAccess()` from a click.
    case microphoneNotAuthorized
    /// There is no usable audio input device.
    case noInputDevice
    /// The audio engine or format converter could not be set up.
    case audioSetupFailed(String)
    /// `start` was called while already running.
    case alreadyRunning

    public var errorDescription: String? {
        switch self {
        case .microphoneNotAuthorized:
            return "Show & Tell does not have microphone access. Allow it in System Settings › Privacy & Security › Microphone."
        case .noInputDevice:
            return "No microphone was found."
        case .audioSetupFailed(let why):
            return "The microphone could not be started: \(why)"
        case .alreadyRunning:
            return "The microphone is already on."
        }
    }
}

