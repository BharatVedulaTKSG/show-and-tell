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
while let line = readLine(strippingNewline: true) {
    guard let response = await server.handle(line: line) else { continue }
    do {
        try stdout.write(contentsOf: Data((response + "\n").utf8))
    } catch {
        log("stdout closed: \(error)")
        exit(0)
    }
}
log("stdin closed, exiting")
