import Foundation

/// The URL of a browser tab, asked of the browser itself with AppleScript, for browsers that keep their pages out of
/// Accessibility (Dia, and Chrome-family browsers before their web tree is built). The tab is the active one of the
/// window with the captured title, else of the front window. macOS asks the person once to let Show & Tell control
/// the browser. Blocking: call off the main thread.
public enum BrowserTab {
    static let chromium: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.brave.Browser", "com.microsoft.edgemac",
        "company.thebrowser.Browser", "company.thebrowser.dia", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium",
    ]
    static let safari: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]

    public static func url(bundleId: String?, windowTitle: String?) -> String? {
        guard let bundleId else { return nil }
        let tab: String
        if chromium.contains(bundleId) { tab = "active tab" } else if safari.contains(bundleId) { tab = "current tab" } else { return nil }
        let script = """
            on run argv
                tell application id (item 1 of argv)
                    set w to front window
                    try
                        set w to (first window whose name is (item 2 of argv))
                    end try
                    return URL of \(tab) of w
                end tell
            end run
            """
        let out = ProjectDetector.run("/usr/bin/osascript", ["-e", script, bundleId, windowTitle ?? ""])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return out.contains("://") ? out : nil
    }
}
