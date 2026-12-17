import XCTest
@testable import ShowTellClaude

/// Real `claude -p` runs. Skipped unless RUN_CLAUDE_TEST=1 (they use the person's Claude sign-in and quota).
final class ClaudeRunnerLiveTests: XCTestCase {
    private func requireLive() throws -> URL {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_CLAUDE_TEST"] == "1", "set RUN_CLAUDE_TEST=1")
        return try XCTUnwrap(ClaudeCLI.locate(), "claude not installed")
    }

    /// Haiku, trivial prompt starting with "-", empty temp folder: proves argument order, streaming and parsing.
    func testTinyRun() throws {
        let cli = try requireLive()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("st-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let done = expectation(description: "final event")
        var events: [ClaudeEvent] = []
        let request = ClaudeRequest(prompt: "-- Reply with exactly the word: pong. Use no tools.", cwd: folder,
                                    addDirs: [folder], permissionMode: "default", model: "haiku")
        let run = ClaudeRunner(cli: cli).run(request) { event in
            XCTAssertTrue(Thread.isMainThread)
            events.append(event)
            switch event { case .result, .failed: done.fulfill(); default: break }
        }
        wait(for: [done], timeout: 180)
        print("LIVE EVENTS:", events)
        guard case .started = events.first else { return XCTFail("no started: \(events)") }
        let text = events.compactMap { if case let .textDelta(t) = $0 { return t } else { return nil } }.joined()
        XCTAssertTrue(text.lowercased().contains("pong"), text)
        guard case let .result(resultText, isError, _, sessionId)? = events.last else { return XCTFail("\(events)") }
        XCTAssertFalse(isError)
        XCTAssertTrue(resultText.lowercased().contains("pong"))
        XCTAssertNotNil(sessionId)
        XCTAssertEqual(run.sessionId, sessionId)
    }

    func testReadOnlyStatusAndMCPGet() async throws {
        let cli = try requireLive()
        let status = await ClaudeAuth.status(cli: cli)
        XCTAssertNotNil(status)
        print("LIVE AUTH loggedIn=\(status?.loggedIn ?? false) method=\(status?.authMethod ?? "-") plan=\(status?.subscriptionType ?? "-")")
        let installed = await MCPInstaller.isInstalled(cli: cli)
        print("LIVE MCP installed=\(installed)")
    }

}
