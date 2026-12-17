#if DEBUG
import AppKit
import SwiftUI

// DEBUG only: a live gallery of every morphing component, and an offscreen renderer that writes one PNG per component
// per state so the motion system can be checked without a display.

/// Sample states covering every `AppVisualState` case (and the interesting payload variants).
public enum MotionSamples {
    public static func states(now: Date = .now) -> [(name: String, state: AppVisualState)] {
        let started = now.addingTimeInterval(-42)
        return [
            ("needsSetup", .needsSetup(missing: "Microphone")),
            ("idle", .idle),
            ("armed", .armed),
            ("quickShot", .quickShot),
            ("recording", .recording(started: started, moments: 3, transcribing: 0, holding: false)),
            ("recording-holding", .recording(started: started, moments: 3, transcribing: 0, holding: true)),
            ("recording-transcribing", .recording(started: started, moments: 4, transcribing: 2, holding: false)),
            ("finishing", .finishing),
            ("reviewing", .reviewing(transcribing: 0)),
            ("reviewing-transcribing", .reviewing(transcribing: 1)),
            ("sending", .sending(progress: "Read ReviewView.swift")),
            ("done", .done(ok: true, message: nil)),
            ("failed", .done(ok: false, message: "claude exited with code 1")),
        ]
    }

    public static let buttonPhases: [(name: String, phase: MorphButton.Phase)] = [
        ("ready", .ready(enabled: true)),
        ("ready-disabled", .ready(enabled: false)),
        ("working", .working("Edit ReviewView.swift")),
        ("done", .done),
        ("failed", .failed("claude exited with code 1")),
    ]
}

/// A live gallery: every component, with a picker (and an auto-play) that walks the states so the morphs can be
/// watched. Host it in a window from a debug menu, or use it in an Xcode preview.
public struct MotionGallery: View {
    @State private var index = 0
    @State private var buttonIndex = 0
    @State private var autoplay = false
    @State private var level: Double = 0.4
    private let samples = MotionSamples.states()

    public init() {}

    public var body: some View {
        let state = samples[index].state
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Picker("State", selection: $index) {
                    ForEach(samples.indices, id: \.self) { Text(samples[$0].name).tag($0) }
                }
                .frame(width: 260)
                Toggle("Auto-play", isOn: $autoplay)
                Slider(value: $level, in: 0...1) { Text("Mic") }.frame(width: 160)
            }
            HStack(spacing: 28) {
                LoopGlyph(state: state, level: level).frame(width: 96, height: 96)
                LoopGlyph(state: state, style: .template, level: level).frame(width: 18, height: 18)
                MorphingStatusCapsule(state: state, level: level, onStop: {})
            }
            .animation(MotionToken.smooth.animation, value: index)
            HStack(spacing: 16) {
                MorphButton(phase: MotionSamples.buttonPhases[buttonIndex].phase,
                            action: { withMotion(.snappy) { buttonIndex = 2 } })
                Button("Next button phase") {
                    withMotion(.snappy) { buttonIndex = (buttonIndex + 1) % MotionSamples.buttonPhases.count }
                }
                LiveLevelMeter(level: Float(level))
                ShimmerText("Transcribing…")
            }
        }
        .padding(24)
        .frame(minWidth: 720, minHeight: 240, alignment: .topLeading)
        .task(id: autoplay) {
            while autoplay, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.6))
                withMotion(.smooth) { index = (index + 1) % samples.count }
            }
        }
    }
}

#Preview("Motion gallery") { MotionGallery() }

/// Offscreen renders of every component in every state (DEBUG). `renderAll(to:)` writes PNGs into a folder.
@MainActor
public enum MotionSnapshots {
    /// A colourful backdrop so glass has something to refract.
    struct Backdrop: View {
        var body: some View {
            ZStack {
                LinearGradient(colors: [Color(red: 0.95, green: 0.55, blue: 0.35), Color(red: 0.35, green: 0.45, blue: 0.95)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                HStack(spacing: 18) {
                    ForEach(0..<14, id: \.self) { i in
                        Rectangle().fill(i.isMultiple(of: 2) ? Color.white.opacity(0.55) : Color.black.opacity(0.25))
                            .frame(width: 10)
                    }
                }
                .rotationEffect(.degrees(20))
            }
        }
    }

    /// A still glyph built straight from the shapes at an explicit `time`, so continuous motion can be sampled.
    struct GlyphFrame: View {
        var pose: LoopGlyphPose
        var time: Double
        var body: some View {
            ZStack {
                LoopTrackShape(pose: pose).fill(.primary).opacity(pose.sweep * 0.22)
                LoopStrokeShape(pose: pose, time: time).fill(.primary)
                LoopCentreShape(pose: pose, time: time).fill(Color.accentColor)
                LoopCheckShape(pose: pose).fill(.green)
            }
            .frame(width: 72, height: 72)
        }
    }

    private static func cell<V: View>(_ name: String, _ content: V) -> some View {
        VStack(spacing: 6) {
            content
            Text(name).font(.caption2).foregroundStyle(.secondary)
        }
    }

    @discardableResult
    static func write<V: View>(_ view: V, _ name: String, to folder: URL, scale: CGFloat = 2) -> Bool {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light).environment(\.motionSnapshotMode, true))
        renderer.scale = scale
        guard let image = renderer.cgImage else { print("render failed: \(name)"); return false }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try data.write(to: folder.appendingPathComponent(name + ".png"))
            return true
        } catch {
            print("write failed: \(name): \(error)")
            return false
        }
    }

    /// Writes every snapshot into `folder` (created if needed).
    public static func renderAll(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let states = MotionSamples.states()

        // 1. The glyph in every state, large (colour) and at menu bar size (template, scaled up to inspect).
        let grid = VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                ForEach(states.indices, id: \.self) { i in
                    cell(states[i].name, frozenGlyph(states[i].state, .color).frame(width: 72, height: 72))
                }
            }
            HStack(spacing: 14) {
                ForEach(states.indices, id: \.self) { i in
                    cell(states[i].name, frozenGlyph(states[i].state, .template).frame(width: 18, height: 18)
                        .frame(width: 72))
                }
            }
        }
        .padding(16).background(.white)
        write(grid, "glyph-states", to: folder)
        write(HStack(spacing: 6) {
            ForEach(states.indices, id: \.self) { i in
                frozenGlyph(states[i].state, .template).frame(width: 18, height: 18)
            }
        }.padding(6).background(.white), "glyph-template-18pt", to: folder, scale: 4)

        // 2. Continuous motion sampled over time: breathing, ripple, sweep.
        let live: [(String, AppVisualState)] = [states[4], states[6], states[10]].map { ($0.name, $0.state) }
        write(VStack(alignment: .leading, spacing: 10) {
            ForEach(live.indices, id: \.self) { r in
                HStack(spacing: 10) {
                    Text(live[r].0).font(.caption).frame(width: 140, alignment: .leading)
                    ForEach(0..<6, id: \.self) { k in
                        GlyphFrame(pose: .pose(for: live[r].1), time: Double(k) * 0.2)
                    }
                }
            }
        }.padding(16).background(.white), "glyph-continuous", to: folder)

        // 3. Morphs: poses part-way between states (what a frame mid-spring looks like).
        let pairs: [(String, AppVisualState, AppVisualState)] = [
            ("idle→armed", .idle, .armed),
            ("idle→recording", .idle, states[4].state),
            ("recording→transcribing", states[4].state, states[6].state),
            ("reviewing→sending", states[8].state, states[10].state),
            ("sending→done", states[10].state, states[11].state),
            ("sending→failed", states[10].state, states[12].state),
        ]
        write(VStack(alignment: .leading, spacing: 10) {
            ForEach(pairs.indices, id: \.self) { r in
                HStack(spacing: 10) {
                    Text(pairs[r].0).font(.caption).frame(width: 140, alignment: .leading)
                    ForEach(0..<6, id: \.self) { k in
                        let a = LoopGlyphPose.pose(for: pairs[r].1), b = LoopGlyphPose.pose(for: pairs[r].2)
                        let f = Double(k) / 5
                        let p: LoopGlyphPose = { var d = b - a; d.scale(by: f); return a + d }()
                        GlyphFrame(pose: p, time: 0.3)
                    }
                }
            }
        }.padding(16).background(.white), "glyph-morphs", to: folder)

        // 4. The status capsule in every state, on a backdrop.
        for (name, state) in states {
            write(MorphingStatusCapsule(state: state, level: 0.55, onStop: {})
                .padding(20)
                .background(Backdrop()), "capsule-\(name)", to: folder)
        }

        write(VStack(alignment: .leading, spacing: 10) {
            ForEach(states.indices, id: \.self) { i in
                HStack {
                    Text(states[i].name).font(.caption).frame(width: 150, alignment: .leading)
                    MorphingStatusCapsule(state: states[i].state, level: 0.55, onStop: {})
                }
            }
        }.padding(20).background(Backdrop()), "capsule-all", to: folder)

        // 5. The morph button in every phase.
        write(VStack(alignment: .leading, spacing: 12) {
            ForEach(MotionSamples.buttonPhases.indices, id: \.self) { i in
                HStack {
                    Text(MotionSamples.buttonPhases[i].name).font(.caption).frame(width: 110, alignment: .leading)
                    MorphButton(phase: MotionSamples.buttonPhases[i].phase, action: {})
                }
            }
        }.padding(20).background(Backdrop()), "button-phases", to: folder)

        // 6. Level meter, shimmer, moment card transition phases.
        write(VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ForEach([0.0, 0.2, 0.5, 0.9], id: \.self) { l in
                    { var m = LiveLevelMeter(level: Float(l)); m.frozen = true; return m }()
                }
                LiveLevelMeter(level: 0.8, muted: true)
            }
            ShimmerText("Transcribing what you said…").font(.title3)
            HStack(alignment: .top, spacing: 14) {
                ForEach([TransitionPhase.willAppear, .identity, .didDisappear], id: \.self) { phase in
                    MomentCardTransition().apply(content: SampleCard(), phase: phase)
                }
            }
        }.padding(20).background(.white), "meter-shimmer-cards", to: folder)
    }

    private static func frozenGlyph(_ state: AppVisualState, _ style: LoopGlyph.Style) -> LoopGlyph {
        var g = LoopGlyph(state: state, style: style)
        g.frozen = true
        return g
    }

    struct SampleCard: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text("Moment 2").font(.headline)
                Text("“this button should be blue”").font(.callout).foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(width: 180, alignment: .leading)
            .background(.quaternary, in: .rect(cornerRadius: 12))
        }
    }
}
#endif
