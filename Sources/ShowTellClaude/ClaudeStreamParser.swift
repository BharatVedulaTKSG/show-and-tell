import Foundation

/// What a `claude -p` run reports, in order. Delivered on the main thread by `ClaudeRunner`.
public enum ClaudeEvent: Equatable, Sendable {
    /// Claude Code started; `sessionId` is what `claude --resume` takes.
    case started(sessionId: String)
    /// More of the reply's text. Join them in order.
    case textDelta(String)
    /// Claude used a tool, e.g. ("Read", "/path/moment-1.jpg") or ("Bash", "swift build"). Blocked tools come through
    /// here too, named "Blocked: <tool>", from the result's permission denials.
    case toolUse(name: String, summary: String)
    /// The run finished. `text` is the final answer (or the error); always the last event of a run that got this far.
    case result(text: String, isError: Bool, costUSD: Double?, sessionId: String?)
    /// The run couldn't start or ended without a result (crash, not signed in, cancelled…). Always the last event.
    case failed(String)
}

/// Turns `claude -p --output-format stream-json --verbose --include-partial-messages` output, one JSON object per line,
/// into `ClaudeEvent`s. Pure and stateful: feed it every line in order. Unknown types are ignored and lines that aren't
/// JSON objects are skipped.
public struct ClaudeStreamParser {
    /// The session id seen so far (from init, or any later message).
    public private(set) var sessionId: String?
    /// True once a `result` line was parsed.
    public private(set) var sawResult = false

    private var startedSent = false
    /// Text was emitted for the assistant message currently streaming.
    private var textInCurrentMessage = false
    /// Any text emitted at all (to separate consecutive messages with a blank line).
    private var anyText = false
    /// Tool-use ids already reported (the full message can repeat).
    private var reportedToolIds = Set<String>()

    public init() {}

    /// Parses one line of output; returns the events it produces (often none).
    public mutating func consume(line: String) -> [ClaudeEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any],
              let type = object["type"] as? String else { return [] }

        var events: [ClaudeEvent] = []
        if let id = object["session_id"] as? String, !id.isEmpty {
            sessionId = id
            // "init" is the usual first line with an id, but hooks can run before it; announce the id as soon as it's
            // known, except from the result itself (which carries it anyway).
            if !startedSent && type != "result" {
                startedSent = true
                events.append(.started(sessionId: id))
            }
        }
        // Text and tools from sub-agents (Task tool) belong to that agent's conversation, not the reply.
        let fromSubagent = !(object["parent_tool_use_id"] is NSNull || object["parent_tool_use_id"] == nil)

        switch type {
        case "stream_event":
            guard !fromSubagent, let event = object["event"] as? [String: Any] else { break }
            events += streamEvent(event)
        case "assistant":
            guard let message = object["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { break }
            events += assistantMessage(content, fromSubagent: fromSubagent)
        case "result":
            sawResult = true
            events += result(object)
        default:
            break // system, user (tool results), rate_limit_event, and anything newer.
        }
        return events
    }

    // MARK: - Pieces

    private mutating func streamEvent(_ event: [String: Any]) -> [ClaudeEvent] {
        switch event["type"] as? String {
        case "message_start":
            textInCurrentMessage = false
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String, !text.isEmpty else { break }
            return [emitText(text)]
        default:
            break
        }
        return []
    }

    private mutating func assistantMessage(_ content: [[String: Any]], fromSubagent: Bool) -> [ClaudeEvent] {
        var events: [ClaudeEvent] = []
        // Without --include-partial-messages there are no deltas; then the full message is the only source of text.
        let needsText = !fromSubagent && !textInCurrentMessage
        for block in content {
            switch block["type"] as? String {
            case "text" where needsText:
                if let text = block["text"] as? String, !text.isEmpty { events.append(emitText(text)) }
            case "tool_use":
                let id = block["id"] as? String ?? UUID().uuidString
                guard reportedToolIds.insert(id).inserted else { continue }
                let name = block["name"] as? String ?? "tool"
                let input = block["input"] as? [String: Any] ?? [:]
                events.append(.toolUse(name: name, summary: Self.summarize(input)))
            default:
                break
            }
        }
        // The next message's text starts a new paragraph, whether or not it streams.
        textInCurrentMessage = false
        return events
    }

    private mutating func emitText(_ text: String) -> ClaudeEvent {
        var piece = text
        if !textInCurrentMessage && anyText { piece = "\n\n" + piece }
        textInCurrentMessage = true
        anyText = true
        return .textDelta(piece)
    }

    private mutating func result(_ object: [String: Any]) -> [ClaudeEvent] {
        var events: [ClaudeEvent] = []
        for denial in object["permission_denials"] as? [[String: Any]] ?? [] {
            let tool = denial["tool_name"] as? String ?? "tool"
            let input = denial["tool_input"] as? [String: Any] ?? [:]
            let what = Self.summarize(input)
            events.append(.toolUse(name: "Blocked: \(tool)",
                                   summary: what.isEmpty ? "permission denied" : "permission denied: \(what)"))
        }
        let subtype = object["subtype"] as? String ?? ""
        let isError = (object["is_error"] as? Bool) ?? (subtype != "success" && !subtype.isEmpty)
        var text = object["result"] as? String ?? ""
        if text.isEmpty, isError {
            let errors = (object["errors"] as? [Any])?.compactMap { $0 as? String ?? ($0 as? [String: Any])?["message"] as? String } ?? []
            text = errors.isEmpty ? Self.describe(subtype: subtype) : errors.joined(separator: "\n")
        }
        let cost = (object["total_cost_usd"] as? NSNumber)?.doubleValue
        let id = (object["session_id"] as? String) ?? sessionId
        events.append(.result(text: text, isError: isError, costUSD: cost, sessionId: id))
        return events
    }

    static func describe(subtype: String) -> String {
        switch subtype {
        case "error_max_turns": return "Claude stopped: it reached the maximum number of turns."
        case "error_during_execution": return "Claude stopped with an error while working."
        case "": return "Claude stopped with an error."
        default: return "Claude stopped with an error (\(subtype))."
        }
    }

    /// A short, one-line description of a tool's input: the file, command, pattern, URL, … it acted on.
    public static func summarize(_ input: [String: Any]) -> String {
        let keys = ["file_path", "notebook_path", "command", "pattern", "url", "query", "path", "description", "prompt",
                    "skill", "subject"]
        for key in keys {
            if let value = input[key] as? String, !value.isEmpty {
                var text = oneLine(value)
                // Show where a search looks, too.
                if key == "pattern", let path = input["path"] as? String, !path.isEmpty { text += " in \(oneLine(path))" }
                return truncate(text)
            }
        }
        if let todos = input["todos"] as? [Any] { return "\(todos.count) item\(todos.count == 1 ? "" : "s")" }
        guard !input.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "" }
        return truncate(String(decoding: data, as: UTF8.self))
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ⏎ ")
    }

    private static func truncate(_ text: String, max: Int = 160) -> String {
        text.count <= max ? text : String(text.prefix(max - 1)) + "…"
    }
}
