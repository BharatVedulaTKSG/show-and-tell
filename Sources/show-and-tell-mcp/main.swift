import Foundation
import ShowTellCore

// show-and-tell-mcp: the Show & Tell MCP server over stdio. One JSON-RPC message per line on stdin, one response per
// line on stdout (flushed at once), handled one at a time. Logs go to stderr only; stdout carries nothing else.

func log(_ message: String) {
    FileHandle.standardError.write(Data("[show-and-tell-mcp] \(message)\n".utf8))
}

signal(SIGPIPE, SIG_IGN)
let store = SessionStore()
let server = MCPServer(store: store)
log("serving \(store.root.path)")

let stdout = FileHandle.standardOutput
let writeLock = NSLock()
func send(_ line: String) {
    writeLock.lock()
    defer { writeLock.unlock() }
    do {
        try stdout.write(contentsOf: Data((line + "\n").utf8))
    } catch {
        log("stdout closed: \(error)")
        exit(0)
    }
}

// "Send to an open session": when the Claude Code session that started this server listens on the show-and-tell
// channel, push the app's handoffs for it in as messages.
let parent = getppid()
if Handoff.listensForChannel(pid: parent) {
    log("channel on for pid \(parent)")
    Thread.detachNewThread {
        while true {
            for handoff in Handoff.take(forPid: parent) { send(server.channelNotification(handoff)) }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }
}

while let line = readLine(strippingNewline: true) {
    guard let response = await server.handle(line: line) else { continue }
    send(response)
}
log("stdin closed, exiting")
