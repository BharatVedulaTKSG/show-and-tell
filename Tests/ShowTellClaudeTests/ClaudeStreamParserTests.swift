import XCTest
@testable import ShowTellClaude

final class ClaudeStreamParserTests: XCTestCase {
    /// A hand-written run covering every line type `claude -p --output-format stream-json --verbose
    /// --include-partial-messages` prints, plus junk.
    static let fixture: [String] = [
        #"{"type":"system","subtype":"hook_started","hook_name":"SessionStart","session_id":"sess-1"}"#,
        #"{"type":"system","subtype":"hook_response","session_id":"sess-1","output":""}"#,
        #"{"type":"system","subtype":"init","cwd":"/tmp/p","session_id":"sess-1","tools":["Read","Bash"],"model":"claude-haiku"}"#,
        #"{"type":"system","subtype":"status","session_id":"sess-1"}"#,
        "not json at all",
        "",
        #"{"type":"system","subtype":"commands_changed","session_id":"sess-1"}"#,
        #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"m1"}},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Let me "}},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"look."}},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"stream_event","event":{"type":"content_block_stop","index":0},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"tu1","name":"Read","input":{}}},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"file_path\":"}},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"Let me look."},{"type":"tool_use","id":"tu1","name":"Read","input":{"file_path":"/s/moment-1.jpg"}}]},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"tu2","name":"Bash","input":{"command":"swift build\nswift test","description":"Build"}},{"type":"tool_use","id":"tu3","name":"Grep","input":{"pattern":"TODO","path":"Sources"}}]},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"stream_event","event":{"type":"message_delta","delta":{"stop_reason":"tool_use"}},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"stream_event","event":{"type":"message_stop"},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu1","content":"..."}]},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"},"session_id":"sess-1"}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"sub-agent text"}},"session_id":"sess-1","parent_tool_use_id":"tu9"}"#,
        #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"m2"}},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Fixed it."}},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"Fixed it."}]},"session_id":"sess-1","parent_tool_use_id":null}"#,
        #"{"type":"some_future_type","session_id":"sess-1"}"#,
        #"{"type":"system","subtype":"post_turn_summary","session_id":"sess-1"}"#,
        #"{"type":"result","subtype":"success","is_error":false,"result":"Fixed it.","session_id":"sess-1","total_cost_usd":0.0123,"permission_denials":[{"tool_name":"Write","tool_use_id":"tu4","tool_input":{"file_path":"/etc/hosts","content":"x"}}]}"#,
        "{\"truncated\": ",
    ]

    func testFullRun() {
        var parser = ClaudeStreamParser()
        let events = Self.fixture.flatMap { parser.consume(line: $0) }
        XCTAssertEqual(events, [
            .started(sessionId: "sess-1"),
            .textDelta("Let me "),
            .textDelta("look."),
            .toolUse(name: "Read", summary: "/s/moment-1.jpg"),
            .toolUse(name: "Bash", summary: "swift build ⏎ swift test"),
            .toolUse(name: "Grep", summary: "TODO in Sources"),
            .textDelta("\n\nFixed it."),
            .toolUse(name: "Blocked: Write", summary: "permission denied: /etc/hosts"),
            .result(text: "Fixed it.", isError: false, costUSD: 0.0123, sessionId: "sess-1"),
        ])
        XCTAssertTrue(parser.sawResult)
        XCTAssertEqual(parser.sessionId, "sess-1")
    }

    func testTextJoinsToReply() {
        var parser = ClaudeStreamParser()
        let text = Self.fixture.flatMap { parser.consume(line: $0) }.compactMap { event -> String? in
            if case let .textDelta(t) = event { return t } else { return nil }
        }.joined()
        XCTAssertEqual(text, "Let me look.\n\nFixed it.")
    }

    func testTextFromFullMessageWithoutPartials() {
        var parser = ClaudeStreamParser()
        let lines = [
            #"{"type":"system","subtype":"init","session_id":"s"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"One."}]},"session_id":"s","parent_tool_use_id":null}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Two."}]},"session_id":"s","parent_tool_use_id":null}"#,
        ]
        XCTAssertEqual(lines.flatMap { parser.consume(line: $0) },
                       [.started(sessionId: "s"), .textDelta("One."), .textDelta("\n\nTwo.")])
    }

    func testRepeatedToolUseReportedOnce() {
        var parser = ClaudeStreamParser()
        let line = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"Glob","input":{"pattern":"**/*.swift"}}]}}"#
        XCTAssertEqual(parser.consume(line: line), [.toolUse(name: "Glob", summary: "**/*.swift")])
        XCTAssertEqual(parser.consume(line: line), [])
    }

    func testErrorResultWithText() {
        var parser = ClaudeStreamParser()
        let events = parser.consume(line: #"{"type":"result","subtype":"success","is_error":true,"result":"Not logged in · Please run /login","session_id":"e1","total_cost_usd":0}"#)
        XCTAssertEqual(events, [.result(text: "Not logged in · Please run /login", isError: true, costUSD: 0, sessionId: "e1")])
    }

    func testErrorSubtypeWithoutText() {
        var parser = ClaudeStreamParser()
        _ = parser.consume(line: #"{"type":"system","subtype":"init","session_id":"e2"}"#)
        let events = parser.consume(line: #"{"type":"result","subtype":"error_max_turns","is_error":true}"#)
        XCTAssertEqual(events, [.result(text: "Claude stopped: it reached the maximum number of turns.", isError: true, costUSD: nil, sessionId: "e2")])
    }

    func testErrorSubtypeWithErrorsArray() {
        var parser = ClaudeStreamParser()
        let events = parser.consume(line: #"{"type":"result","subtype":"error_during_execution","errors":["boom","bang"]}"#)
        XCTAssertEqual(events, [.result(text: "boom\nbang", isError: true, costUSD: nil, sessionId: nil)])
    }

    func testJunkLinesAreSkipped() {
        var parser = ClaudeStreamParser()
        for line in ["", "   ", "[1,2]", "{", "{\"no_type\":1}", "{\"type\":3}", "Warning: something", "\u{1B}[31mred"] {
            XCTAssertEqual(parser.consume(line: line), [], line)
        }
        XCTAssertNil(parser.sessionId)
    }

    func testSummaries() {
        XCTAssertEqual(ClaudeStreamParser.summarize(["file_path": "/a/b.swift", "old_string": "x"]), "/a/b.swift")
        XCTAssertEqual(ClaudeStreamParser.summarize(["command": "ls -la", "description": "List"]), "ls -la")
        XCTAssertEqual(ClaudeStreamParser.summarize(["pattern": "foo"]), "foo")
        XCTAssertEqual(ClaudeStreamParser.summarize(["url": "https://example.com", "prompt": "p"]), "https://example.com")
        XCTAssertEqual(ClaudeStreamParser.summarize(["todos": [1, 2, 3]]), "3 items")
        XCTAssertEqual(ClaudeStreamParser.summarize(["id": "latest"]), #"{"id":"latest"}"#)
        XCTAssertEqual(ClaudeStreamParser.summarize([:]), "")
        let long = String(repeating: "a", count: 500)
        XCTAssertEqual(ClaudeStreamParser.summarize(["command": long]).count, 160)
    }
}
