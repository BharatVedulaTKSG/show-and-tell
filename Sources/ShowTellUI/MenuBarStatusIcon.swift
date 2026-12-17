import SwiftUI

/// The menu bar icon: the live `LoopGlyph`, hosted in the status item button so it morphs between states with the
/// same springs as the rest of the app and runs its continuous motion (breathing, ripple, sweep) on
/// `TimelineView(.animation)` at the display's refresh, 120 Hz on ProMotion. It pauses when the state is still.
///
/// One colour like a template image (it follows the menu bar's light or dark appearance), except while recording:
/// then the centre turns red, the only colour the menu bar ever shows.
struct MenuBarStatusIcon: View {
    @ObservedObject var viewModel: ShowTellViewModel
    /// The glyph's side in points (the menu bar is 24 pt tall on macOS 26).
    var size: CGFloat = 17

    var body: some View {
        let state = viewModel.visualState
        // Settings › General › Menu bar icon › Static: one still frame per state (no breathing, no morph).
        MenuBarGlyph(state: state, mic: viewModel.mic, size: size, still: viewModel.menuBarIconStyle == .still)
    }
}

/// The glyph as the menu bar shows it, for a given state (also used by snapshots).
struct MenuBarGlyph: View {
    let state: AppVisualState
    var level: Double = 0
    /// The live level, read inside the glyph's timeline (so this view doesn't re-render with it).
    var mic: MicLevel?
    var size: CGFloat = 17
    /// Static icon style: no continuous motion and state changes crossfade, as under Reduce Motion.
    var still = false

    var body: some View {
        let recording = state.kind == .recording
        glyph(recording: recording)
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true) // the status item button carries the label
    }

    private func glyph(recording: Bool) -> LoopGlyph {
        var g = LoopGlyph(state: state, style: recording ? .color : .template, level: still ? 0 : level,
                          mic: still ? nil : mic)
        g.frozen = still
        return g
    }
}
