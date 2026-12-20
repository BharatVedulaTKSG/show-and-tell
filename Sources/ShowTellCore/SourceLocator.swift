import Foundation

/// Finds where in a project the pointed-at thing is probably drawn: searches the project for its accessibility
/// identifier, DOM id, visible label and distinctive classes, and matches the page's route against file paths.
/// Works the same for web apps (React, Vue, Next.js…) and SwiftUI / AppKit, because all of them keep those strings
/// in source. Blocking (runs `git grep`): call off the main thread.
///
/// ponytail: text search, not a component map. A dev-build browser extension reading React's `_debugSource` would give
/// an exact file:line for web apps; add it when these guesses miss too often.
public enum SourceLocator {
    public static let maxMatches = 5

    struct Term: Equatable {
        var text: String
        var weight: Int
        var reason: String
    }

    public static func locate(_ moment: Moment, in project: URL) -> [SourceMatch] {
        let terms = terms(for: moment)
        var scores: [String: (match: SourceMatch, score: Int)] = [:]
        for term in terms {
            for hit in search(term.text, in: project) {
                let key = "\(hit.file):\(hit.line)"
                let quoted = isQuoted(term.text, in: hit.text)
                let gain = term.weight * (quoted ? 2 : 1)
                var entry = scores[key] ?? (SourceMatch(file: hit.file, line: hit.line, text: hit.text, reasons: []), 0)
                if !entry.match.reasons.contains(term.reason) { entry.match.reasons.append(term.reason); entry.score += gain }
                scores[key] = entry
            }
        }
        if let route = route(moment.clues?.pageURL) {
            for file in filesMatching(route: route, in: project) {
                let key = "\(file):1"
                var entry = scores[key] ?? (SourceMatch(file: file, line: 1, text: "", reasons: []), 0)
                entry.match.reasons.append("route /\(route.joined(separator: "/"))")
                entry.score += 3
                scores[key] = entry
            }
        }
        // A file that matches several clues is a better bet for each of its lines.
        var perFile: [String: Int] = [:]
        for entry in scores.values { perFile[entry.match.file, default: 0] += entry.match.reasons.count }
        let ranked = scores.values.sorted {
            let a = $0.score + 2 * (perFile[$0.match.file]! - $0.match.reasons.count)
            let b = $1.score + 2 * (perFile[$1.match.file]! - $1.match.reasons.count)
            return a != b ? a > b : ($0.match.file, $0.match.line) < ($1.match.file, $1.match.line)
        }
        var out: [SourceMatch] = []
        var used: [String: Int] = [:]
        for entry in ranked where used[entry.match.file, default: 0] < 2 {
            out.append(entry.match)
            used[entry.match.file, default: 0] += 1
            if out.count == maxMatches { break }
        }
        return out
    }

    // MARK: Pieces (internal for tests)

    static func terms(for moment: Moment) -> [Term] {
        var terms: [Term] = []
        func add(_ text: String?, _ weight: Int, _ kind: String) {
            guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), t.count >= 2, t.count <= 60,
                  !t.contains("\n"), t.rangeOfCharacter(from: .letters) != nil,
                  !terms.contains(where: { $0.text == t }) else { return }
            terms.append(Term(text: t, weight: weight, reason: "\(kind) \"\(t)\""))
        }
        let clues = moment.clues
        add(clues?.axIdentifier, 5, "identifier")
        add(clues?.domId, 5, "id")
        for element in [moment.element, moment.startElement].compactMap({ $0 }) {
            add(element.title, 3, "label")
            add(element.label, 3, "label")
            add(element.value, 2, "text")
        }
        for cls in (clues?.domClasses ?? []) where isDistinctive(cls) { add(cls, 1, "class") }
        // "Demo Shop · Settings", "Settings — MyApp": page <title>s and navigation titles are in source too.
        for part in titleParts(moment.windowTitle, appName: moment.app?.name) { add(part, 2, "title") }
        return Array(terms.prefix(8))
    }

    static func titleParts(_ title: String?, appName: String?) -> [String] {
        guard let title else { return [] }
        let separators = [" · ", " - ", " — ", " – ", " | ", " • "]
        var parts = [title]
        for sep in separators { parts = parts.flatMap { $0.components(separatedBy: sep) } }
        let app = appName?.lowercased()
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0.lowercased() != app && $0 != title } + [title]
    }

    /// Utility classes (Tailwind and friends) are everywhere; a BEM or component class says where.
    static func isDistinctive(_ cls: String) -> Bool {
        guard cls.count >= 5, !cls.contains(":"), !cls.contains("[") else { return false }
        let utility = #"^-?(flex|grid|block|inline|hidden|absolute|relative|fixed|sticky|static|container|items|justify|content|self|place|gap|space|p[xytrbl]?|m[xytrbl]?|w|h|min|max|size|text|font|leading|tracking|bg|from|via|to|border|rounded|shadow|ring|outline|opacity|z|top|left|right|bottom|inset|overflow|transition|duration|ease|delay|animate|transform|translate|scale|rotate|cursor|select|pointer|col|row|order|basis|grow|shrink|object|aspect|truncate|whitespace|break|underline|uppercase|lowercase|capitalize|italic|sr|fill|stroke|divide|backdrop|blur|drop|visible|invisible)(-|$)"#
        if cls.range(of: utility, options: .regularExpression) != nil { return false }
        // CSS-module and CSS-in-JS hashes (`css-1x2y3z`, `Button_root__a1B2c`) end in noise; keep the readable part.
        return cls.range(of: #"^(css|sc|jsx|emotion)-"#, options: .regularExpression) == nil
    }

    static func isQuoted(_ term: String, in line: String) -> Bool {
        ["\"\(term)\"", "'\(term)'", ">\(term)<", "`\(term)`", "(\(term))"].contains { line.contains($0) }
    }

    /// Meaningful path segments of a local page: `/settings/profile/42` → ["settings", "profile"].
    static func route(_ pageURL: String?) -> [String]? {
        guard let url = pageURL.flatMap(URL.init(string:)) else { return nil }
        let parts = url.path.split(separator: "/").map(String.init).filter {
            !$0.isEmpty && $0.rangeOfCharacter(from: .letters) != nil && $0.count < 40
                && $0.range(of: #"^[0-9a-f-]{16,}$"#, options: .regularExpression) == nil
        }
        return parts.isEmpty ? nil : parts
    }

    struct Hit { var file: String; var line: Int; var text: String }

    static let excluded = ["node_modules", ".git", ".build", "dist", "build", ".next", "out", "DerivedData", "Pods", "vendor", "coverage"]

    static func search(_ term: String, in project: URL) -> [Hit] {
        var output = ProjectDetector.run("/usr/bin/git", ["-C", project.path, "grep", "-n", "-I", "-F", "-e", term, "--",
                                                         ".", ":!*.lock", ":!*.min.*", ":!*.map", ":!*-lock.json"])
        if output.isEmpty, !FileManager.default.fileExists(atPath: project.appendingPathComponent(".git").path) {
            output = ProjectDetector.run("/usr/bin/grep", ["-rnIF"] + excluded.map { "--exclude-dir=\($0)" } + ["-e", term, project.path])
                .replacingOccurrences(of: project.path + "/", with: "")
        }
        return output.split(whereSeparator: \.isNewline).prefix(200).compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let n = Int(parts[1]) else { return nil }
            return Hit(file: String(parts[0]), line: n, text: String(parts[2].trimmingCharacters(in: .whitespaces).prefix(160)))
        }
    }

    /// Source files whose path holds the route's segments in order (Next.js `app/settings/profile/page.tsx`,
    /// `pages/settings.vue`, `routes/settings/+page.svelte`…).
    static func filesMatching(route: [String], in project: URL) -> [String] {
        let files = ProjectDetector.run("/usr/bin/git", ["-C", project.path, "ls-files"]).split(whereSeparator: \.isNewline).map(String.init)
        let code = [".tsx", ".jsx", ".ts", ".js", ".vue", ".svelte", ".astro", ".swift", ".html", ".erb", ".py"]
        return files.filter { file in
            guard code.contains(where: file.hasSuffix) else { return false }
            let lower = file.lowercased()
            var from = lower.startIndex
            for segment in route {
                guard let r = lower.range(of: segment.lowercased(), range: from..<lower.endIndex) else { return false }
                from = r.upperBound
            }
            return true
        }.prefix(3).map { $0 }
    }
}
