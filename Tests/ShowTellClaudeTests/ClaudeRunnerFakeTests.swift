import XCTest
@testable import ShowTellClaude

/// ClaudeRunner against fake `claude` scripts: streaming, ordering, failures and cancel, without a real run.
final class ClaudeRunnerFakeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("st-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func fake(_ body: String) throws -> URL {
        let file = folder.appendingPathComponent("claude-\(UUID().uuidString)")
        try ("#!/bin/sh\n" + body + "\n").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    private func collect(_ cli: URL, _ request: ClaudeRequest, cancelAfter: TimeInterval? = nil) -> [ClaudeEvent] {
        let done = expectation(description: "final")
        var events: [ClaudeEvent] = []
        let run = ClaudeRunner(cli: cli).run(request) { event in
            XCTAssertTrue(Thread.isMainThread)
            events.append(event)
            switch event { case .result, .failed: done.fulfill(); default: break }
        }
        if let cancelAfter { DispatchQueue.main.asyncAfter(deadline: .now() + cancelAfter) { run.cancel() } }
        wait(for: [done], timeout: 15)
        return events
    }

    func testStreamsFixtureAndPassesArguments() throws {
        let fixture = folder.appendingPathComponent("fixture.jsonl")
        try ClaudeStreamParserTests.fixture.joined(separator: "\n").write(to: fixture, atomically: true, encoding: .utf8)
        let argsFile = folder.appendingPathComponent("args.txt")
        let cli = try fake("""
        for a in "$@"; do printf '%s\\n' "$a"; done > \(TerminalLauncher.shellQuote(argsFile.path))
        pwd >> \(TerminalLauncher.shellQuote(argsFile.path))
        echo 'some warning' >&2
        cat \(TerminalLauncher.shellQuote(fixture.path))
        """)
        let events = collect(cli, ClaudeRequest(prompt: "hello", cwd: folder, mcpServerPath: "/x/show-and-tell-mcp"))
        XCTAssertEqual(events.first, .started(sessionId: "sess-1"))
        XCTAssertEqual(events.last, .result(text: "Fixed it.", isError: false, costUSD: 0.0123, sessionId: "sess-1"))
        XCTAssertEqual(events.count, 9)

        let args = try String(contentsOf: argsFile, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(args.first, "-p")
        XCTAssertEqual(Array(args.suffix(3).prefix(2)), ["--", "hello"])
        XCTAssertEqual(URL(fileURLWithPath: args.last!).resolvingSymlinksInPath(), folder.resolvingSymlinksInPath())
        let config = try XCTUnwrap(args.firstIndex(of: "--mcp-config").map { args[$0 + 1] })
        // The result is delivered as soon as it's parsed; the config is removed once the process has exited.
        let deadline = Date().addingTimeInterval(3)
        while FileManager.default.fileExists(atPath: config) && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: config), "temp MCP config removed after the run")
    }

    func testNonZeroExitWithoutResultFailsWithStderrTail() throws {
        let cli = try fake("echo '{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"z\"}'\necho 'Error: Invalid API key' >&2\nexit 1")
        let events = collect(cli, ClaudeRequest(prompt: "x", cwd: folder))
        XCTAssertEqual(events, [.started(sessionId: "z"), .failed("Error: Invalid API key")])
    }

    func testNonZeroExitWithResultKeepsResult() throws {
        let cli = try fake(#"echo '{"type":"result","subtype":"success","is_error":true,"result":"Not logged in","session_id":"q"}'; exit 1"#)
        let events = collect(cli, ClaudeRequest(prompt: "x", cwd: folder))
        XCTAssertEqual(events, [.result(text: "Not logged in", isError: true, costUSD: nil, sessionId: "q")])
    }

    func testSilentExit() throws {
        let cli = try fake("exit 3")
        XCTAssertEqual(collect(cli, ClaudeRequest(prompt: "x", cwd: folder)),
                       [.failed("Claude Code exited with status 3 without a reply.")])
    }

    func testMissingFolder() throws {
        let cli = try fake("exit 0")
        let events = collect(cli, ClaudeRequest(prompt: "x", cwd: folder.appendingPathComponent("nope")))
        guard case let .failed(message)? = events.last else { return XCTFail() }
        XCTAssertTrue(message.contains("doesn't exist"))
    }

    func testCancelInterrupts() throws {
        let cli = try fake(#"echo '{"type":"system","subtype":"init","session_id":"c"}'; exec sleep 30"#)
        let start = Date()
        let events = collect(cli, ClaudeRequest(prompt: "x", cwd: folder), cancelAfter: 0.5)
        XCTAssertEqual(events, [.started(sessionId: "c"), .failed("Stopped.")])
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testCancelEscalatesToTerminate() throws {
        // Ignores SIGINT; SIGTERM after 2 s ends it.
        let cli = try fake("trap '' INT\nwhile true; do sleep 0.1; done")
        let start = Date()
        let events = collect(cli, ClaudeRequest(prompt: "x", cwd: folder), cancelAfter: 0.3)
        XCTAssertEqual(events, [.failed("Stopped.")])
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 2)
    }
}
