import AppKit
import ShowTellCore
import UniformTypeIdentifiers

/// "Open in Claude" and "Copy folder path" (review panel ⋯ menu). Puts a session on the pasteboard for a new Claude
/// chat — the text from `ChatExport.text` and each picked image as its own item — then opens the Claude app (or
/// claude.ai). Never pastes or sends anything itself, and never attaches the video.
@MainActor
public enum ClaudeChatExport {
    /// The Claude desktop app.
    public static let claudeBundleId = "com.anthropic.claudefordesktop"
    public static let webFallback = URL(string: "https://claude.ai/new")!
    /// What to tell the person once it is on the pasteboard.
    public static let copiedMessage = "Copied — press ⌘V in a new Claude chat"

    /// The text and JPEG images to paste, in order.
    public struct Payload: Sendable {
        public var text: String
        public var images: [Data]
    }

    /// Builds the payload: picks images, loads and downscales them (≤ `ChatExport.maxLongEdge` px JPEG), pulling
    /// video frames that aren't stored yet from the recording. An image that fails to load is left out.
    public nonisolated static func payload(session: Session, folder: URL) async -> Payload {
        let fm = FileManager.default
        let picks = ChatExport.images(session: session) { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
        var loaded: [(ChatExport.Image, Data)] = []
        for pick in picks {
            switch pick.source {
            case .file(let name):
                if let data = try? FrameExtractor.jpegData(fileAt: folder.appendingPathComponent(name), maxLongEdge: ChatExport.maxLongEdge) {
                    loaded.append((pick, data))
                }
            case .videoFrame(let time):
                guard let video = session.video else { continue }
                let url = folder.appendingPathComponent(video.file)
                let videoTime = min(max(0, time - video.offset), max(0, video.duration))
                if let image = try? await FrameExtractor.frames(video: url, times: [videoTime], maxWidth: ChatExport.maxLongEdge).first,
                   let data = FrameExtractor.jpegData(image) {
                    loaded.append((pick, data))
                }
            }
        }
        // The text numbers only the images that made it.
        return Payload(text: ChatExport.text(session: session, images: loaded.map(\.0)), images: loaded.map(\.1))
    }

    /// Writes the payload to `pasteboard`: the text first, then one item per image (public.jpeg, plus a file URL to a
    /// temporary copy so apps that take pasted files get them too).
    public static func write(_ payload: Payload, sessionId: String, to pasteboard: NSPasteboard = .general) {
        var items: [NSPasteboardItem] = []
        let text = NSPasteboardItem()
        text.setString(payload.text, forType: .string)
        items.append(text)
        let dir = tempFolder(sessionId: sessionId)
        for (i, data) in payload.images.enumerated() {
            let item = NSPasteboardItem()
            item.setData(data, forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier))
            if let dir {
                let file = dir.appendingPathComponent(String(format: "show-and-tell-%02d.jpg", i + 1))
                if (try? data.write(to: file, options: .atomic)) != nil {
                    item.setString(file.absoluteString, forType: .fileURL)
                }
            }
            items.append(item)
        }
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
    }

    /// Opens the Claude app if installed, else a new chat on claude.ai.
    public static func openClaude() {
        let workspace = NSWorkspace.shared
        if let app = workspace.urlForApplication(withBundleIdentifier: claudeBundleId) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            workspace.openApplication(at: app, configuration: configuration) { _, error in
                if error != nil { Task { @MainActor in _ = NSWorkspace.shared.open(webFallback) } }
            }
        } else {
            workspace.open(webFallback)
        }
    }

    /// Payload → pasteboard → Claude. Returns the message to show.
    public static func openInClaude(session: Session, folder: URL) async -> String {
        let payload = await payload(session: session, folder: folder)
        write(payload, sessionId: session.id)
        openClaude()
        return copiedMessage
    }

    /// Puts the session folder's path on the pasteboard. Returns the message to show.
    @discardableResult
    public static func copyFolderPath(_ folder: URL, to pasteboard: NSPasteboard = .general) -> String {
        pasteboard.clearContents()
        pasteboard.setString(folder.path, forType: .string)
        return "Copied the session folder path"
    }

    /// A fresh temp folder for this export's image files (earlier exports' files removed).
    static func tempFolder(sessionId: String) -> URL? {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ShowAndTell-Chat", isDirectory: true)
        try? fm.removeItem(at: root)
        let dir = root.appendingPathComponent(SessionStore.isValidId(sessionId) ? sessionId : "session", isDirectory: true)
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch { return nil }
        return dir
    }
}
