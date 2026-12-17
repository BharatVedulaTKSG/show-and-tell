import Foundation

/// Opens Terminal.app running a command, by writing a `.command` script and `open`ing it.
public enum TerminalLauncher {
    /// Quotes `value` as one POSIX shell word: wrapped in single quotes, with each `'` written as `'\''`.
    /// Plain words made only of safe characters (letters, digits, `@%+=:,./_-`) are returned unchanged.
    public static func shellQuote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./_-")
        if value.unicodeScalars.allSatisfy({ safe.contains($0) }) { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Quotes each argument and joins them with spaces.
    public static func shellCommand(_ arguments: [String]) -> String {
        arguments.map(shellQuote).joined(separator: " ")
    }

    /// The script text written by `open`: a zsh login script that cds to `directory` (if any) and runs `command`.
    /// `command` is shell text and is not quoted; build it with `shellQuote`/`shellCommand`.
    public static func script(command: String, in directory: URL?) -> String {
        var lines = ["#!/bin/zsh -l", "rm -f -- \"$0\" 2>/dev/null"]
        if let directory { lines.append("cd -- \(shellQuote(directory.path)) || exit 1") }
        lines.append("clear")
        lines.append(command)
        return lines.joined(separator: "\n") + "\n"
    }

    /// Writes a 0700 `.command` script in a private (0700) temporary folder and opens it with Terminal. The script
    /// deletes itself when it starts.
    public static func open(command: String, in directory: URL?) throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("ShowAndTell-terminal-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("Show and Tell.command")
        guard fm.createFile(atPath: file.path, contents: Data(script(command: command, in: directory).utf8),
                            attributes: [.posixPermissions: 0o700]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Terminal", file.path]
        process.standardInput = FileHandle.nullDevice
        let err = Pipe()
        process.standardError = err
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw ClaudeCLIError.failed(command: "open -a Terminal", status: process.terminationStatus, message: message)
        }
    }
}
