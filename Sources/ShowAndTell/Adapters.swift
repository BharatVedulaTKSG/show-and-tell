import AppKit
import AVFoundation
import ShowTellCapture
import ShowTellCore
import ShowTellInput
import ShowTellUI
import ShowTellVoice

/// Turns gestures and voice output into the shared model.
enum ModelAdapter {
    /// A `Moment` from a gesture, its host times converted to the session clock.
    static func moment(from capture: GestureCapture, id: Int, clock: SessionClock) -> Moment {
        Moment(id: id,
               start: clock.time(hostSeconds: capture.startHost),
               end: clock.time(hostSeconds: capture.endHost),
               kind: capture.kind,
               point: STPoint(capture.point),
               path: capture.path.map { STPathPoint(x: Double($0.point.x), y: Double($0.point.y), t: clock.time(hostSeconds: $0.host)) },
               area: capture.area.map(STRect.init),
               display: STRect(capture.display),
               app: capture.app,
               windowTitle: capture.windowTitle,
               element: capture.element,
               startElement: capture.startElement,
               clues: capture.clues)
    }

    /// A `Phrase` from what Parakeet heard.
    static func phrase(from heard: HeardPhrase, id: Int) -> Phrase {
        Phrase(id: id, start: heard.start, end: heard.end, text: heard.text, words: heard.words)
    }

    /// The pointer position in global display points, origin top left of the main display.
    static func pointerLocation() -> CGPoint {
        if let location = CGEvent(source: nil)?.location { return location }
        let mouse = NSEvent.mouseLocation
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: mouse.x, y: height - mouse.y)
    }
}

/// Reads and asks for the three privacy permissions. Reading never prompts; asking only happens from a click.
@MainActor
enum PermissionsAdapter {
    static func current() -> ShowTellViewModel.Permissions {
        ShowTellViewModel.Permissions(accessibility: GestureInput.accessibilityTrusted,
                                      screenRecording: ScreenAccess.granted,
                                      microphone: VoicePipeline.micAuthorized)
    }

    /// Asks macOS for `kind`, or opens its System Settings pane when it was already asked for (or denied).
    /// Only call this from a button the person clicked.
    static func request(_ kind: ShowTellViewModel.PermissionKind, settings: inout AppSettings, done: @escaping @MainActor () -> Void) {
        switch kind {
        case .accessibility:
            if settings.askedAccessibility {
                openPane("Privacy_Accessibility")
            } else {
                settings.askedAccessibility = true
                GestureInput.promptForAccessibility()
            }
            done()
        case .screenRecording:
            if settings.askedScreenRecording {
                openPane("Privacy_ScreenCapture")
            } else {
                settings.askedScreenRecording = true
                ScreenAccess.request()
            }
            done()
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined:
                Task { @MainActor in
                    _ = await VoicePipeline.requestMicAccess()
                    done()
                }
            case .authorized:
                done()
            default:
                openPane("Privacy_Microphone")
                done()
            }
        }
    }

    static func openPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
