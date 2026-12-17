import FluidAudio
import Foundation

/// NVIDIA Parakeet TDT 0.6B v3 through FluidAudio, kept in `appSupport/models` and loaded once per process.
///
/// `prepare` downloads the Core ML files from FluidAudio's official Hugging Face repository the first time (about
/// half a gigabyte), then compiles and loads them onto the Neural Engine. Later launches only load. Concurrent callers
/// share one preparation. Nothing is downloaded or loaded until `prepare` is called.
public final class ParakeetModel: @unchecked Sendable {
    /// The one model the app uses.
    public static let shared = ParakeetModel()

    private let lock = NSLock()
    private var manager: AsrManager?
    private var task: Task<AsrManager, Error>?
    private var progressObservers: [(Double) -> Void] = []
    /// Transcriptions waiting for a model that is not loaded yet; resumed when a preparation succeeds.
    private var readyWaiters: [CheckedContinuation<AsrManager, Never>] = []
    /// Callers of `waitUntilSettled` waiting for the preparation in flight to finish (either way).
    private var settleWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastProgress: Double = 0

    /// The folder FluidAudio keeps Parakeet v3 in: `<appSupport>/models/parakeet-tdt-0.6b-v3-coreml`.
    public static var modelFolder: URL {
        VoicePaths.models.appendingPathComponent(Repo.parakeetV3.folderName, isDirectory: true)
    }

    init() {}

    /// The model is loaded and transcription can run.
    public var isReady: Bool {
        lock.lock(); defer { lock.unlock() }
        return manager != nil
    }

    /// A download or load is in progress.
    public var isPreparing: Bool {
        lock.lock(); defer { lock.unlock() }
        return task != nil
    }

    /// The model files are already on disk, so `prepare` would only load them (no network).
    public var isDownloaded: Bool {
        AsrModels.modelsExist(at: Self.modelFolder, version: .v3)
    }

    /// Downloads Parakeet TDT v3 once (into `appSupport/models`) and loads it. Returns at once when already ready.
    /// Callers that arrive while a preparation runs join it, and each gets progress.
    ///
    /// - Parameter progress: 0…1, called on the main thread; 1 when loaded.
    public func prepare(progress: @escaping (Double) -> Void) async throws {
        enum Join { case ready, joined(Task<AsrManager, Error>, Double), started(Task<AsrManager, Error>) }
        let join: Join = lock.locked {
            if manager != nil { return .ready }
            progressObservers.append(progress)
            if let task { return .joined(task, lastProgress) }
            lastProgress = 0
            let task = Task<AsrManager, Error> { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.load()
            }
            self.task = task
            return .started(task)
        }
        let running: Task<AsrManager, Error>
        switch join {
        case .ready:
            DispatchQueue.main.async { progress(1) }
            return
        case .joined(let task, let current):
            running = task
            DispatchQueue.main.async { progress(current) }
        case .started(let task):
            running = task
        }

        do {
            let loaded = try await running.value
            finish(with: loaded)
        } catch {
            finish(with: nil)
            throw error
        }
    }

    /// Forgets the loaded model so the next `prepare` loads (or downloads) it again, e.g. after Settings deleted the
    /// files. Does nothing while a preparation is running. Returns whether it unloaded.
    @discardableResult
    public func unload() -> Bool {
        lock.locked {
            guard task == nil else { return false }
            manager = nil
            lastProgress = 0
            return true
        }
    }

    /// The loaded manager; suspends until a preparation succeeds if the model is not ready yet.
    func readyManager() async -> AsrManager {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let manager {
                lock.unlock()
                continuation.resume(returning: manager)
            } else {
                readyWaiters.append(continuation)
                lock.unlock()
            }
        }
    }

    /// Returns once the model is ready or no preparation is in flight (one that was running failed).
    func waitUntilSettled() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if manager != nil || task == nil {
                lock.unlock()
                continuation.resume()
            } else {
                settleWaiters.append(continuation)
                lock.unlock()
            }
        }
    }

    // MARK: - Private

    private func finish(with loaded: AsrManager?) {
        lock.lock()
        // Several callers may finish the same task; only the first does the bookkeeping.
        guard task != nil else { lock.unlock(); return }
        task = nil
        let observers = progressObservers
        progressObservers.removeAll()
        let settled = settleWaiters
        settleWaiters.removeAll()
        var waiters: [CheckedContinuation<AsrManager, Never>] = []
        if let loaded {
            manager = loaded
            waiters = readyWaiters
            readyWaiters.removeAll()
        }
        lock.unlock()

        if loaded != nil {
            DispatchQueue.main.async { observers.forEach { $0(1) } }
            waiters.forEach { $0.resume(returning: loaded!) }
        }
        settled.forEach { $0.resume() }
    }

    private func report(_ value: Double) {
        lock.lock()
        let clamped = min(max(value, lastProgress), 0.99)
        lastProgress = clamped
        let observers = progressObservers
        lock.unlock()
        DispatchQueue.main.async { observers.forEach { $0(clamped) } }
    }

    private func load() async throws -> AsrManager {
        try VoicePaths.ensurePrivateFolder(VoicePaths.models)
        let folder = Self.modelFolder
        let tracker = DownloadProgressTracker { [weak self] value in self?.report(value) }
        let models = try await AsrModels.downloadAndLoad(
            to: folder, version: .v3, progressHandler: { tracker.update($0) })
        // FluidAudio creates the model folder with default permissions; app folders are private.
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        report(0.97)
        let manager = AsrManager(config: .default, models: models)
        // Warm the decoder once so the first phrase does not pay for it.
        _ = await manager.decoderLayerCount
        return manager
    }
}

/// FluidAudio reports progress per downloaded part (four Core ML parts, each 0…1, then vocabulary). This folds the
/// parts into one rising 0…0.95.
private final class DownloadProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private let parts = 4.0
    private var part = 0.0
    private var last = 0.0
    private let sink: (Double) -> Void

    init(sink: @escaping (Double) -> Void) { self.sink = sink }

    func update(_ progress: DownloadProgress) {
        lock.lock()
        let fraction = min(max(progress.fractionCompleted, 0), 1)
        if fraction + 0.2 < last { part = min(parts - 1, part + 1) }
        last = fraction
        let overall = min(0.95, (part + fraction) / parts * 0.95)
        lock.unlock()
        sink(overall)
    }
}

