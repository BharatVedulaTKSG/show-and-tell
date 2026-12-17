import CoreGraphics

/// Screen Recording permission. Reading it never prompts; only `request()` does, and only from a person's click.
public enum ScreenAccess {
    /// Whether this app may capture the screen (CGPreflightScreenCaptureAccess; never shows a dialog).
    public static var granted: Bool { CGPreflightScreenCaptureAccess() }

    /// Asks for Screen Recording: shows the system dialog the first time, or adds the app to the list in System
    /// Settings. Call only from a person's explicit click. macOS applies a grant only after the app relaunches.
    public static func request() {
        _ = CGRequestScreenCaptureAccess()
    }
}
