import AppKit
import Combine
import ShowTellCore
import SwiftUI

/// A floating Liquid Glass pill at the top centre of the main screen while a session records: the living mark
/// (breathing red while recording), the elapsed time and the moment count rolling, a mic meter, a Stop button. It is the
/// `MorphingStatusCapsule`, so it reshapes with the state instead of popping:
///
/// - **appears** by growing out of a small glass bead that drops in from the menu bar;
/// - **records**, counting moments and showing "Transcribing" while phrases are still on their way;
/// - **stops**: Stop melts away, the label morphs to "Saving…", then "Ready to review" (or "Transcribing…");
/// - **dissolves** (scales up a touch, blurs and fades towards the screen) as the review panel opens.
///
/// It never takes focus and shows on every Space, so the person keeps working in whatever app they are showing.
/// The panel has a fixed, generous transparent frame so the capsule can change width inside it without the window
/// resizing (a window resize can't follow a spring at 120 Hz); clicks on the transparent part fall through.
///
/// By default it follows the view model: shown while `.recording` and while the stopped session is finishing,
/// dissolved shortly after. `show()`/`hide()` are also available.
@MainActor
public final class RecordingPillController {
    private let viewModel: ShowTellViewModel
    private let panel: PillPanel
    private let presentation = PillPresentation()
    private var cancellables: Set<AnyCancellable> = []
    /// The pending "dwell, then dissolve" after the session stopped.
    private var dismissal: Task<Void, Never>?
    /// Increases on every show/hide so a dissolve that finishes after a new show doesn't order the panel out.
    private var generation = 0

    /// The panel's size: room for the widest capsule (recording + transcribing + stop) and the drop-in travel.
    static let panelSize = NSSize(width: 640, height: 96)
    /// How long "Ready to review" stays before the pill dissolves into the review panel.
    static let dwell: Duration = .milliseconds(650)

    /// The pill's window number, so screenshots and the recording can exclude it.
    public var windowNumber: Int { panel.windowNumber }

    /// Creates the (hidden) pill and starts following the view model.
    public init(viewModel: ShowTellViewModel, followsMode: Bool = true) {
        self.viewModel = viewModel
        panel = PillPanel(contentRect: NSRect(origin: .zero, size: Self.panelSize),
                          styleMask: [.nonactivatingPanel, .borderless],
                          backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Liquid Glass draws its own depth; a window shadow would outline the whole transparent frame.
        panel.hasShadow = false
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none // the SwiftUI content animates itself
        panel.setAccessibilityLabel("Show & Tell recording")

        let host = NSHostingView(rootView: RecordingPillView(viewModel: viewModel, presentation: presentation))
        host.sizingOptions = [] // the panel keeps its size; the capsule morphs inside it
        host.frame = NSRect(origin: .zero, size: Self.panelSize)
        panel.contentView = host

        if followsMode {
            viewModel.$mode.combineLatest(viewModel.$isFinishing)
                .receive(on: RunLoop.main)
                .sink { [weak self] mode, finishing in self?.follow(mode: mode, isFinishing: finishing) }
                .store(in: &cancellables)
        }
        // Displays added, removed or rearranged while the pill is up: put it back at the top of its display.
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.panel.isVisible else { return }
                self.place()
            }
            .store(in: &cancellables)
    }

    /// The screen the session records (`viewModel.recordingDisplayID`), else the main screen.
    private var targetScreen: NSScreen? {
        if let id = viewModel.recordingDisplayID,
           let screen = NSScreen.screens.first(where: {
               ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
           }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    /// Top centre of the target screen's visible frame.
    private func place() {
        guard let screen = targetScreen else { return }
        let frame = screen.visibleFrame
        let size = Self.panelSize
        panel.setFrame(NSRect(x: (frame.midX - size.width / 2).rounded(), y: frame.maxY - size.height,
                              width: size.width, height: size.height), display: false)
    }

    /// Shows, keeps or dissolves the pill for the app's state: up while recording and while the stopped session is
    /// saved ("Saving…"), then "Ready to review" lands and it dissolves into the review panel; a discarded or
    /// cancelled session dissolves at once. Called by the pill itself when `followsMode`, else by the app (which can
    /// gate it on a setting).
    public func follow(mode: ShowTellViewModel.Mode, isFinishing finishing: Bool) {
        let recording: Bool
        if case .recording = mode { recording = true } else { recording = false }
        if recording || finishing {
            show()
        } else if mode == .reviewing || mode == .sending {
            dismiss(after: Self.dwell) // let "Ready to review" land, then dissolve into the panel
        } else {
            dismiss(after: .zero) // discarded or cancelled: go now
        }
    }

    /// Shows the pill at the top centre of the recorded display (else the main screen) without activating the app: a glass bead drops in from
    /// the menu bar and grows into the capsule. Calling it while the pill is dissolving brings it back.
    public func show() {
        dismissal?.cancel()
        dismissal = nil
        generation += 1
        if !panel.isVisible {
            place()
            presentation.phase = .hidden
            panel.orderFrontRegardless()
            // Next frame: the hidden pose has been drawn once, so the entrance animates from it.
            DispatchQueue.main.async { [presentation] in
                withMotion(.smooth) { presentation.phase = .presented }
            }
        } else if presentation.phase != .presented {
            withMotion(.smooth) { presentation.phase = .presented }
        }
    }

    /// Hides the pill: it dissolves, then the panel leaves the screen.
    public func hide() {
        dismiss(after: .zero)
    }

    private func dismiss(after delay: Duration) {
        guard panel.isVisible, dismissal == nil else { return }
        generation += 1
        let generation = generation
        dismissal = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            withAnimation(Motion.animation(.exit).speed(0.7)) {
                self.presentation.phase = .dissolving
            } completion: { [weak self] in
                guard let self, generation == self.generation else { return }
                self.panel.orderOut(nil)
                self.presentation.phase = .hidden
                self.dismissal = nil
            }
        }
    }
}

/// Where the pill is in its entrance / exit, shared by the controller and the view.
@MainActor
final class PillPresentation: ObservableObject {
    enum Phase: Equatable { case hidden, presented, dissolving }
    @Published var phase: Phase = .hidden
}

/// A panel that never becomes key or main, so clicking Stop doesn't steal focus.
final class PillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct RecordingPillView: View {
    @ObservedObject var viewModel: ShowTellViewModel
    @ObservedObject var presentation: PillPresentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What the capsule shows. Hidden it is a bare bead (`.idle` is the mark alone), so the entrance morphs the label
    /// and Stop out of it; while dissolving it keeps the last state so nothing changes as it fades.
    private var shownState: AppVisualState {
        switch presentation.phase {
        case .hidden: return .idle
        case .presented, .dissolving: return pillState
        }
    }

    /// The view model's state, limited to what the pill is for (it is only on screen around a recording).
    private var pillState: AppVisualState {
        let state = viewModel.visualState
        switch state.kind {
        case .recording, .finishing, .reviewing: return state
        case .sending, .done, .failed: return .reviewing(transcribing: viewModel.activeTranscribingCount)
        default: return state
        }
    }

    var body: some View {
        MorphingStatusCapsule(state: shownState, mic: viewModel.mic,
                              onStop: { viewModel.stopSession() })
            .modifier(PillEntrance(phase: presentation.phase, reduceMotion: reduceMotion))
            .padding(.top, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(viewModel.visualState.accessibilityLabel)
    }
}

/// The pill's entrance from the menu bar and its dissolve into the review panel. Render-only effects (offset, scale,
/// blur, opacity) so the capsule's own glass morph is untouched. Reduce Motion: opacity only.
struct PillEntrance: ViewModifier {
    let phase: PillPresentation.Phase
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let move = !reduceMotion
        content
            .scaleEffect(move ? scale : 1, anchor: .top)
            .offset(y: move ? offset : 0)
            .blur(radius: move && phase == .dissolving ? 8 : 0)
            .opacity(phase == .presented ? 1 : 0)
    }

    private var scale: CGFloat {
        switch phase {
        case .hidden: return 0.6
        case .presented: return 1
        case .dissolving: return 1.06
        }
    }

    private var offset: CGFloat {
        switch phase {
        case .hidden: return -26 // tucked under the menu bar
        case .presented: return 0
        case .dissolving: return 14 // towards the review panel opening below
        }
    }
}
