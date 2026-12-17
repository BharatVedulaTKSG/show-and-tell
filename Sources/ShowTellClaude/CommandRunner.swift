import Foundation

/// Errors from running the `claude` CLI or helper tools.
public enum ClaudeCLIError: Error, LocalizedError, Equatable {
    /// The `claude` executable could not be found.
    case notFound
    /// A command exited with a non-zero status.
    case failed(command: String, status: Int32, message: String)
    /// A command did not finish in time and was stopped.
    case timedOut(command: String)

    public var errorDescription: String? {
        switch self {
        case .notFound:
            return "Claude Code isn't installed (the `claude` command wasn't found). Install it from https://claude.com/claude-code."
        case let .failed(command, status, message):
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "\(command) failed (exit \(status))." : "\(command) failed (exit \(status)): \(detail)"
        case let .timedOut(command):
            return "\(command) took too long and was stopped."
        }
    }
}

/// The outcome of a short, non-interactive command.
struct CommandOutput: Sendable {
    var status: Int32
    var stdout: Data
    var stderr: Data
    var timedOut: Bool
    var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    var stderrString: String { String(decoding: stderr, as: UTF8.self) }
}

/// Runs short commands (auth status, mcp get/add, login-shell probes) off the main thread with a timeout.
enum CommandRunner {
    /// Runs `executable arguments…` with stdin at /dev/null and both pipes drained concurrently (so large output can't
    /// deadlock). Stops the process (SIGTERM, then SIGKILL) after `timeout` seconds.
    static func run(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil,
                    currentDirectory: URL? = nil, timeout: TimeInterval = 15) async -> CommandOutput {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runSync(executable, arguments, environment: environment,
                                                       currentDirectory: currentDirectory, timeout: timeout))
            }
        }
    }

    /// Blocking variant of `run`. Never call it on the main thread.
    static func runSync(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil,
                        currentDirectory: URL? = nil, timeout: TimeInterval = 15) -> CommandOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return CommandOutput(status: -1, stdout: Data(), stderr: Data(error.localizedDescription.utf8), timedOut: false)
        }

        let group = DispatchGroup()
        let box = DataBox()
        group.enter()
        DispatchQueue.global().async {
            box.setOut(out.fileHandleForReading.readDataToEndOfFile()); group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            box.setErr(err.fileHandleForReading.readDataToEndOfFile()); group.leave()
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        // Children that inherited the pipes could keep them open; don't wait forever for EOF.
        _ = group.wait(timeout: .now() + 2)
        return CommandOutput(status: process.terminationStatus, stdout: box.out, stderr: box.err, timedOut: timedOut)
    }
}

/// Lock-protected holder for data read on background queues.
final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _out = Data(), _err = Data()
    var out: Data { lock.lock(); defer { lock.unlock() }; return _out }
    var err: Data { lock.lock(); defer { lock.unlock() }; return _err }
    func setOut(_ data: Data) { lock.lock(); _out = data; lock.unlock() }
    func setErr(_ data: Data) { lock.lock(); _err = data; lock.unlock() }
}
