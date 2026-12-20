import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A session as a bug report for people: `bug-report/report.md` with what was said and pointed at, and per moment a
/// short GIF cut from the screen recording (or the screenshot, for quick shots), ready to drop into a GitHub, Linear or
/// Jira issue.
public enum BugReport {
    public static let gifFPS = 8.0
    public static let gifMaxWidth = 720

    /// Writes the report folder (replacing an older one) and returns `report.md`.
    public static func export(session: Session, folder: URL) async throws -> URL {
        let out = folder.appendingPathComponent("bug-report", isDirectory: true)
        try? FileManager.default.removeItem(at: out)
        try SessionStore.makeDirectory(out)
        var images: [Int: String] = [:]
        let video = session.video.map { folder.appendingPathComponent($0.file) }
        for moment in session.moments {
            if let info = session.video, let video, FileManager.default.fileExists(atPath: video.path) {
                let name = "moment-\(moment.id).gif"
                let times = clipTimes(moment, video: info)
                if let frames = try? await FrameExtractor.frames(video: video, times: times, maxWidth: gifMaxWidth), !frames.isEmpty,
                   writeGIF(frames, to: out.appendingPathComponent(name)) {
                    images[moment.id] = name
                    continue
                }
            }
            if let shot = moment.screenshot, !shot.isEmpty {
                let name = "moment-\(moment.id).jpg"
                try? FileManager.default.copyItem(at: folder.appendingPathComponent(shot), to: out.appendingPathComponent(name))
                images[moment.id] = name
            }
        }
        let report = out.appendingPathComponent("report.md")
        try markdown(session: session, images: images).write(to: report, atomically: true, encoding: .utf8)
        return report
    }

    /// Video times from a little before the hold to a little after it, at `gifFPS`, at most 40 frames.
    static func clipTimes(_ moment: Moment, video: VideoInfo) -> [Double] {
        let start = max(0, moment.start - 0.6 - video.offset)
        let end = min(video.duration, moment.end + 0.8 - video.offset)
        guard end > start else { return [FrameExtractor.clamp(moment.end - video.offset, duration: video.duration)] }
        let count = min(40, max(2, Int(((end - start) * gifFPS).rounded())))
        return (0..<count).map { start + (end - start) * Double($0) / Double(count - 1) }
    }

    static func writeGIF(_ frames: [CGImage], to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { return false }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / gifFPS]] as CFDictionary
        for image in frames { CGImageDestinationAddImage(destination, image, frame) }
        return CGImageDestinationFinalize(destination)
    }

    static func markdown(session: Session, images: [Int: String]) -> String {
        let said = session.phrases.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let ask = session.ask.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = ask.isEmpty ? said : ask
        var title = summary.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if title.count > 80 { title = String(title.prefix(77)) + "…" }
        var out = ["# \(title.isEmpty ? "Bug report" : title)"]
        if !summary.isEmpty { out.append(summary) }

        out.append("## What I showed")
        for (index, moment) in session.moments.enumerated() {
            let words = session.phrases.filter { $0.momentId == moment.id }.map(\.text).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var lines = ["### \(index + 1). \(words.isEmpty ? "Moment \(moment.id)" : words)"]
            if let image = images[moment.id] { lines.append("![Moment \(moment.id)](\(image))") }
            var place: [String] = []
            if let app = moment.app { place.append(app.name) }
            if let window = moment.windowTitle, !window.isEmpty { place.append("“\(window)”") }
            if let page = moment.clues?.pageURL { place.append(page) }
            if !place.isEmpty { lines.append("- **Where:** " + place.joined(separator: " · ")) }
            if let element = moment.element {
                let name = [element.title, element.label, element.value].compactMap { $0 }.first { !$0.isEmpty }
                lines.append("- **Element:** \(element.role ?? "element")" + (name.map { " “\($0)”" } ?? ""))
            }
            if let source = moment.sources?.first { lines.append("- **Likely code:** `\(source.file):\(source.line)`") }
            let note = moment.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty { lines.append("- **Note:** \(note)") }
            out.append(lines.joined(separator: "\n"))
        }

        let os = ProcessInfo.processInfo.operatingSystemVersion
        var env = ["- macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"]
        let apps = Set(session.moments.compactMap { $0.app.map { "\($0.name)" + ($0.bundleId.map { " (\($0))" } ?? "") } })
        if !apps.isEmpty { env.append("- Apps: " + apps.sorted().joined(separator: ", ")) }
        let formatter = ISO8601DateFormatter()
        env.append("- Recorded \(formatter.string(from: session.startedAt)) with Show & Tell")
        out.append("## Environment\n" + env.joined(separator: "\n"))
        return out.joined(separator: "\n\n") + "\n"
    }
}
