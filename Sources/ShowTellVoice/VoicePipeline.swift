import AVFoundation
import CoreAudio
import Foundation
import ShowTellCore

/// The microphone, a phrase segmenter and Parakeet, end to end: start it with the session clock, get `HeardPhrase`s
/// on the main thread as each phrase of speech ends.
///
/// - The mic is an `AVAudioEngine` input tap, converted to 16 kHz mono Float32. Each buffer is timed from its
///   `AVAudioTime.hostTime` on the session clock.
/// - `SpeechSegmenter` cuts phrases at pauses; each phrase is transcribed in order, one at a time.
/// - If the model is not loaded yet, audio is kept and transcribed once `ParakeetModel.shared.prepare` finishes.
/// - A change of input device (AirPods connecting, …) restarts the tap on the new device.
///
/// `start` never shows a permission prompt: only `requestMicAccess()` does. Call `start` from the main thread; the
/// engine is set up, restarted and torn down there.
public final class VoicePipeline: @unchecked Sendable {
    /// Called on the main thread with each transcribed phrase, in the order spoken.
    public var onPhrase: ((HeardPhrase) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onPhrase }
        set { lock.lock(); _onPhrase = newValue; lock.unlock() }
    }

    /// Smoothed input loudness 0…1 (RMS on a -50…0 dBFS scale), for a meter. 0 when stopped.
    public var level: Float {
        lock.lock(); defer { lock.unlock() }
        return _level
    }

    /// The mic is on.
    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    /// Phrases cut but not yet delivered (waiting for the model or being transcribed).
    public var pendingCount: Int {
        lock.lock(); defer { lock.unlock() }
        return pending
    }

    private let lock = NSLock()
    private var _onPhrase: ((HeardPhrase) -> Void)?
    private var _level: Float = 0
    private var running = false
    private var pending = 0
    /// Bumped on every start/stop/restart so buffers from an old tap are ignored.
    private var generation = 0

    private let model: ParakeetModel
    private let transcriber: PhraseTranscriber
    /// Segmenting runs here, in buffer order.
    private let queue = DispatchQueue(label: "dev.showandtell.voice.segmenter", qos: .userInitiated)
    private var segmenter = SpeechSegmenter()
    /// The last transcription in the chain; each new one waits for it, so phrases are transcribed and delivered in order.
    private var tail: Task<Void, Never>?

    // Engine state, touched on the main thread (start/stop/restart) and read in the tap.
    private var engine: AVAudioEngine?
    private var converter: Mono16kConverter?
    private var clock: SessionClock?
    private var configObserver: NSObjectProtocol?
    private var restartAttempts = 0

    /// The input device to listen on, as an `AVCaptureDevice.uniqueID` (the Core Audio device UID), or nil for the
    /// system default input. Set from Settings on the main thread; read when the engine (re)starts. A device that is
    /// not connected falls back to the system default.
    nonisolated(unsafe) public static var preferredInputUID: String?

    public init() {
        model = .shared
        transcriber = PhraseTranscriber(model: .shared)
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        engine?.stop()
    }

    // MARK: - Permission

    /// Whether the app may use the microphone, without asking.
    public static var micAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// Asks for microphone access (shows the system prompt the first time). Call only from a user action.
    public static func requestMicAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    // MARK: - Start and stop

    /// Turns the mic on. Times are taken from `clock`. Throws `VoiceError.microphoneNotAuthorized` without access
    /// (never prompts), `.noInputDevice` without a mic. If the model files are already downloaded but not loaded,
    /// this starts loading them (no network).
    public func start(clock: SessionClock) throws {
        try start(clock: clock, quickStart: false)
    }

    /// Turns the mic on, as `start(clock:)`. With `quickStart` (a ⌃⌥ hold, where people start talking at once), the
    /// first audio is not spent learning the room: the segmenter starts from the noise floor the last pipeline learned
    /// (or a quiet default), so speech from the very first moment opens a phrase.
    public func start(clock: SessionClock, quickStart: Bool) throws {
        guard Self.micAuthorized else { throw VoiceError.microphoneNotAuthorized }
        lock.lock()
        if running { lock.unlock(); throw VoiceError.alreadyRunning }
        running = true
        generation += 1
        lock.unlock()

        self.clock = clock
        var config = SpeechSegmenter.Config()
        if quickStart {
            config.calibrationSeconds = 0
            config.initialFloor = Self.learnedFloor ?? config.initialFloor
        }
        queue.sync { segmenter = SpeechSegmenter(config: config) }
        do {
            try startEngine()
        } catch {
            lock.lock(); running = false; lock.unlock()
            teardownEngine()
            throw error
        }
        restartAttempts = 0

        if !model.isReady, !model.isPreparing, model.isDownloaded {
            Task { try? await self.model.prepare(progress: { _ in }) }
        }
    }

    /// Turns the mic off, transcribes the phrase that was open, and returns once every pending phrase is delivered.
    ///
    /// If the model is still downloading or loading, this waits for it. If no preparation is running (never started,
    /// or it failed), phrases waiting for the model stay queued and are delivered through `onPhrase` after a later
    /// `ParakeetModel.shared.prepare` succeeds; this returns without them.
    public func stop() async {
        let wasRunning: Bool = lock.locked {
            let was = running
            running = false
            generation += 1
            _level = 0
            return was
        }

        if wasRunning {
            await MainActor.run { self.teardownEngine() }
        }
        let segments: [SpeechSegmenter.Segment] = queue.sync {
            Self.remember(floor: segmenter.noiseFloor)
            return segmenter.flush()
        }
        enqueue(segments)

        while true {
            let current: Task<Void, Never>? = { lock.lock(); defer { lock.unlock() }; return tail }()
            guard let current else { return }
            if model.isReady {
                await current.value
                let latest: Task<Void, Never>? = { lock.lock(); defer { lock.unlock() }; return tail }()
                if latest == current { return }
            } else if model.isPreparing {
                await model.waitUntilSettled()
            } else {
                return
            }
        }
    }

    /// Turns the mic off right now (main thread), without waiting for anything: audio heard from here on is not this
    /// pipeline's. Call `stop()` afterwards to close the open phrase and wait for the transcriptions.
    @MainActor
    public func stopListening() {
        let wasRunning: Bool = lock.locked {
            let was = running
            running = false
            generation += 1
            _level = 0
            return was
        }
        if wasRunning { teardownEngine() }
    }

    /// The noise floor the last stopped pipeline had learned, a starting point for quick starts.
    private static let floorLock = NSLock()
    nonisolated(unsafe) private static var _learnedFloor: Float?
    static var learnedFloor: Float? {
        floorLock.lock(); defer { floorLock.unlock() }
        return _learnedFloor
    }
    static func remember(floor: Float) {
        // Only a plausible room level: never a floor pushed up by speech.
        guard floor.isFinite, floor > 0, floor < SpeechSegmenter.Config().minStartRMS else { return }
        floorLock.lock(); _learnedFloor = floor; floorLock.unlock()
    }

    // MARK: - Offline

    /// Segments and transcribes already-recorded 16 kHz mono audio, as the live pipeline would. Waits for the model.
    /// `startTime` is the session time of the first sample.
    public static func transcribe(samples: [Float], startTime: Double = 0) async throws -> [HeardPhrase] {
        var segmenter = SpeechSegmenter()
        var segments = segmenter.append(samples, startTime: startTime)
        segments += segmenter.flush()
        let transcriber = PhraseTranscriber(model: .shared)
        var phrases: [HeardPhrase] = []
        for segment in segments {
            if let phrase = try await transcriber.transcribe(segment) { phrases.append(phrase) }
        }
        return phrases
    }

    // MARK: - Engine

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        Self.selectPreferredInput(on: input)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceError.noInputDevice }
        let converter = try Mono16kConverter(from: format)
        self.engine = engine
        self.converter = converter

        let generation: Int = { lock.lock(); defer { lock.unlock() }; return self.generation }()
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, when in
            self?.tapped(buffer, when: when, converter: converter, generation: generation)
        }

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.restartAfterConfigurationChange()
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            throw VoiceError.audioSetupFailed(error.localizedDescription)
        }
    }

    /// Points the engine's input unit at `preferredInputUID` when that device is connected; otherwise leaves the
    /// system default.
    private static func selectPreferredInput(on input: AVAudioInputNode) {
        guard let uid = preferredInputUID, !uid.isEmpty, let unit = input.audioUnit else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { qualifier in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), qualifier, &size, &device)
        }
        guard status == noErr, device != kAudioObjectUnknown else { return }
        let set = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &device, UInt32(MemoryLayout<AudioDeviceID>.size))
        if set != noErr { NSLog("Show & Tell voice: couldn't select input \(uid) (\(set)); using the default") }
    }

    private func teardownEngine() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        converter = nil
    }

    /// The input device or its format changed: the engine has stopped. Close the open phrase and tap the new device.
    private func restartAfterConfigurationChange() {
        lock.lock()
        guard running else { lock.unlock(); return }
        generation += 1
        lock.unlock()

        teardownEngine()
        queue.async { [weak self] in
            guard let self else { return }
            self.enqueue(self.segmenter.flush())
        }
        do {
            try startEngine()
            restartAttempts = 0
        } catch {
            // The new device may not be ready yet; try again shortly, a few times.
            teardownEngine()
            restartAttempts += 1
            guard restartAttempts <= 5 else {
                NSLog("Show & Tell voice: microphone could not restart after a device change: \(error.localizedDescription)")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.restartAfterConfigurationChange()
            }
        }
    }

    /// Audio thread: convert, time, meter, hand to the segmenter queue.
    private func tapped(_ buffer: AVAudioPCMBuffer, when: AVAudioTime, converter: Mono16kConverter, generation: Int) {
        lock.lock()
        let current = running && generation == self.generation
        lock.unlock()
        guard current, let clock else { return }

        let samples = converter.convert(buffer)
        guard !samples.isEmpty else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        let start = when.isHostTimeValid ? clock.time(hostTime: when.hostTime) : clock.elapsed - duration
        updateLevel(SpeechSegmenter.rms(samples))

        queue.async { [weak self] in
            guard let self else { return }
            let segments = self.segmenter.append(samples, startTime: start)
            self.enqueue(segments)
        }
    }

    private func updateLevel(_ rms: Float) {
        let db = 20 * log10(max(rms, 1e-6))
        let target = min(1, max(0, (db + 50) / 50))
        lock.lock()
        // Quick to rise, slower to fall, like a VU meter.
        let rate: Float = target > _level ? 0.6 : 0.15
        _level += (target - _level) * rate
        lock.unlock()
    }

    // MARK: - Transcription chain

    private func enqueue(_ segments: [SpeechSegmenter.Segment]) {
        guard !segments.isEmpty else { return }
        lock.lock()
        for segment in segments {
            pending += 1
            let previous = tail
            let transcriber = self.transcriber
            tail = Task { [weak self] in
                await previous?.value
                let phrase: HeardPhrase?
                do {
                    phrase = try await transcriber.transcribe(segment)
                } catch {
                    NSLog("Show & Tell voice: transcription failed: \(error.localizedDescription)")
                    phrase = nil
                }
                guard let self else { return }
                let handler = self.lock.locked { self._onPhrase }
                if let phrase, let handler {
                    await MainActor.run { handler(phrase) }
                }
                // Counted as pending until the handler has run, so nobody watching `pendingCount` lets go of this
                // pipeline while its last phrase is still on the way.
                self.lock.locked { self.pending -= 1 }
            }
        }
        lock.unlock()
    }
}

