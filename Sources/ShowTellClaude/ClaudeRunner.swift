import Foundation

/// A `claude -p` run in progress. Keep it to cancel; it finishes on its own otherwise.
public final class ClaudeRun: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var finished = false
    private var _sessionId: String?

    init() {}

    /// True after cancel() was called.
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    /// True once the final event (`.result` or `.failed`) was delivered or queued.
    public var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }
    /// The Claude Code session id, once known (for `claude --resume`).
    public var sessionId: String? { lock.lock(); defer { lock.unlock() }; return _sessionId }

    /// Stops the run: SIGINT (Claude Code saves the conversation), then SIGTERM if it's still running after 2 s.
    /// The run then ends with `.failed("Stopped.")` unless a result already arrived.
    public func cancel() {
        lock.lock()
        cancelled = true
        let process = self.process
        lock.unlock()
        guard let process, process.isRunning else { return }
        process.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { process.terminate() }
        }
    }

    // MARK: - Runner side

    /// Registers the started process; returns false (and doesn't keep it) if cancel() already happened.
    func attach(_ process: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { return false }
        self.process = process
        return true
    }

    func setSessionId(_ id: String) { lock.lock(); _sessionId = id; lock.unlock() }

    /// Marks the run finished; returns false if it already was (so only one final event is sent).
    func markFinished() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
    }
}

/// Runs `claude -p` with the person's own Claude sign-in (whatever `claude auth login` set up) and streams what it does.
public final class ClaudeRunner: @unchecked Sendable {
    /// The `claude` executable; nil means `ClaudeCLI.locate()` at each run.
    public let cli: URL?

    /// - Parameter cli: the `claude` executable, or nil to find it with `ClaudeCLI.locate()`.
    public init(cli: URL? = nil) {
        self.cli = cli
    }

    /// Starts `claude -p … -- <prompt>` in `request.cwd` with stdin at /dev/null. Events arrive on the main thread, in
    /// order; the last one is always `.result` or `.failed`. Returns immediately.
    @discardableResult
    public func run(_ request: ClaudeRequest, onEvent: @escaping (ClaudeEvent) -> Void) -> ClaudeRun {
        let run = ClaudeRun()
        let cli = self.cli
        DispatchQueue.global(qos: .userInitiated).async {
            Self.execute(request, cli: cli, run: run, onEvent: onEvent)
        }
        return run
    }

    /// Everything after `run` returns, on a background thread.
    private static func execute(_ request: ClaudeRequest, cli: URL?, run: ClaudeRun, onEvent: @escaping (ClaudeEvent) -> Void) {
        let deliver: (ClaudeEvent) -> Void = { event in DispatchQueue.main.async { onEvent(event) } }
        let fail: (String) -> Void = { message in if run.markFinished() { deliver(.failed(message)) } }

        guard let executable = cli ?? ClaudeCLI.locate() else {
            fail(ClaudeCLIError.notFound.errorDescription ?? "Claude Code isn't installed."); return
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: request.cwd.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            fail("The project folder doesn't exist: \(request.cwd.path)"); return
        }

        var configFile: URL?
        if let server = request.mcpServerPath {
            do { configFile = try MCPInstaller.configFile(serverPath: server) } catch {
                fail("Couldn't write the MCP config: \(error.localizedDescription)"); return
            }
        }
        defer { if let configFile { try? FileManager.default.removeItem(at: configFile) } }

        let process = Process()
        process.executableURL = executable
        process.arguments = request.arguments(mcpConfigPath: configFile?.path)
        process.currentDirectoryURL = request.cwd
        process.environment = ClaudeCLI.environment()
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        guard run.attach(process) else { fail("Stopped."); return }
        do {
            try process.run()
        } catch {
            fail("Couldn't start Claude Code: \(error.localizedDescription)"); return
        }

        // stderr: keep the tail only.
        let stderrDone = DispatchSemaphore(value: 0)
        let stderrBox = DataBox()
        DispatchQueue.global().async {
            var tail = Data()
            let handle = err.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                tail.append(chunk)
                if tail.count > 16_384 { tail = tail.suffix(8_192) }
            }
            stderrBox.setErr(tail)
            stderrDone.signal()
        }

        // stdout: one JSON object per line.
        var parser = ClaudeStreamParser()
        var buffer = Data()
        let handle = out.fileHandleForReading
        func handleLine(_ data: Data) {
            guard !data.isEmpty, !run.isFinished else { return }
            for event in parser.consume(line: String(decoding: data, as: UTF8.self)) {
                switch event {
                case let .started(id):
                    run.setSessionId(id)
                    deliver(event)
                case .result:
                    if let id = parser.sessionId { run.setSessionId(id) }
                    if run.markFinished() { deliver(event) }
                default:
                    deliver(event)
                }
            }
        }
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                handleLine(Data(line))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
        }
        handleLine(buffer)

        process.waitUntilExit()
        _ = stderrDone.wait(timeout: .now() + 2)
        guard !run.isFinished else { return }

        if run.isCancelled { fail("Stopped."); return }
        let tail = stderrTail(stderrBox.err)
        let status = process.terminationStatus
        if !tail.isEmpty {
            fail(tail)
        } else if status != 0 {
            fail("Claude Code exited with status \(status) without a reply.")
        } else {
            fail("Claude Code finished without a reply.")
        }
    }

    /// The last few non-empty lines of stderr, for an error message.
    static func stderrTail(_ data: Data, lines: Int = 12) -> String {
        let text = String(decoding: data, as: UTF8.self)
        let kept = text.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(lines)
        return kept.joined(separator: "\n")
    }
}
