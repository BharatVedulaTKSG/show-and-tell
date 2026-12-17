// Ported from OpenMausBot native/pointer/Sources/Pointer/Overlay.swift (Apache 2.0).
import AppKit
import CoreImage
import PointerCore
import QuartzCore
import ShowTellCore

/// What a hold draws: a pointer glyph with a pill beside the real pointer, and the trail when the pointer moves; with
/// the area keys, a crosshair on the real pointer and the box while one is dragged. One click-through panel per display,
/// above everything, on every Space. The panels are ordinary windows to screen recordings (the session video shows
/// them); the app's own stills leave them out by excluding its process.
@MainActor
final class Overlay {
    private var panels: [OverlayPanel] = []
    private var accent: UInt32
    private var pillText: String
    private var trailAppearance: TrailAppearance = .default
    private var visible = false
    private var observer: NSObjectProtocol?
    /// Called after the panels were made again (displays changed, or shown).
    var onPanelsChanged: (() -> Void)?

    /// The window numbers of the panels on screen.
    var windowNumbers: [Int] { panels.map(\.windowNumber) }

    init(accent: UInt32, pillText: String) {
        self.accent = accent
        self.pillText = pillText
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func setAccent(_ next: UInt32) {
        accent = next
        for panel in panels { panel.setAccent(next) }
    }

    /// The trail's width and colours (Settings); applies to a trail on screen at once.
    func setTrailAppearance(_ next: TrailAppearance) {
        guard next != trailAppearance else { return }
        trailAppearance = next
        for panel in panels { panel.setTrailAppearance(next) }
    }

    func setPillText(_ next: String) {
        pillText = next
        for panel in panels { panel.pillString = next }
    }

    /// The panels come on screen, empty and click-through, so a hold's first frame never waits on the window server.
    func show() {
        guard !visible else { return }
        visible = true
        rebuild()
    }

    /// Every panel goes off screen.
    func hide() {
        visible = false
        for panel in panels { panel.orderOut(nil) }
        panels = []
    }

    /// The pointer at `point` (global top-left points) and, once it is one, the trail drawn so far.
    func draw(pointer point: CGPoint, trail: [CGPoint]) {
        for panel in panels { panel.draw(pointer: point, trail: trail) }
    }

    /// The hold ended: the pointer folds into the real one and the trail drains from where it began into its tip.
    func fade() {
        for panel in panels { panel.fade() }
    }

    /// A moment was taken at `point` (global top-left points): a ring contracts onto it, 250 ms.
    func snap(at point: CGPoint) {
        for panel in panels { panel.snap(at: point) }
    }

    /// The crosshair at `point`; with `from`, the box dragged from there to `point` too.
    func area(at point: CGPoint, from start: CGPoint?) {
        for panel in panels { panel.area(at: point, from: start) }
    }

    /// The crosshair and the box go at once.
    func clearArea() {
        for panel in panels { panel.clearArea() }
    }

    private func rebuild() {
        for panel in panels { panel.orderOut(nil) }
        panels = []
        guard visible else { return }
        panels = NSScreen.screens.map { OverlayPanel(screen: $0) }
        for panel in panels {
            panel.setAccent(accent)
            panel.setTrailAppearance(trailAppearance)
            panel.pillString = pillText
            panel.orderFrontRegardless()
            panel.prewarm()
        }
        onPanelsChanged?()
    }
}

/// Core Animation timing for the overlay. Every explicit animation and the pointer's display link ask for the
/// display's full refresh (120 Hz on ProMotion) and accept no less than 80, so nothing here settles at 60 Hz. Nothing
/// on the overlay is driven by a `Timer`.
@MainActor
enum OverlayMotion {
    /// The full-refresh range for `screen` (or the fastest display when nil).
    static func frameRange(for screen: NSScreen?) -> CAFrameRateRange {
        let fastest = screen?.maximumFramesPerSecond ?? NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        let top = Float(max(60, fastest))
        return CAFrameRateRange(minimum: min(80, top), maximum: top, preferred: top)
    }

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// How a property gets to its new value.
    enum Timing {
        /// A spring (`CASpringAnimation(perceptualDuration:bounce:)`); bounce 0 never overshoots.
        case spring(duration: Double, bounce: Double)
        /// A curve over a fixed duration.
        case curve(duration: Double, CAMediaTimingFunction)

        /// Arrivals: the pointer, the crosshair and the pill coming on, the pill's width following its words.
        static let arrive = Timing.spring(duration: 0.3, bounce: 0.12)
        /// Shape changes that must not wobble.
        static let settle = Timing.spring(duration: 0.3, bounce: 0)
        /// Things going: quicker than arrivals, ease-out.
        static let exit = Timing.curve(duration: 0.18, CAMediaTimingFunction(name: .easeOut))
        /// Opacity coming up.
        static let fadeIn = Timing.curve(duration: 0.12, CAMediaTimingFunction(name: .easeOut))
        /// What every move becomes under Reduce Motion: a short crossfade.
        static let reduced = Timing.curve(duration: 0.15, CAMediaTimingFunction(name: .easeInEaseOut))
    }

    /// Moves `layer`'s `keyPath` to `value`, starting from what is on screen now, so a change mid-animation retargets
    /// instead of jumping. The model value is set at once; the animation (keyed by the key path) replaces any running
    /// one on the same property.
    static func animate(_ layer: CALayer, _ keyPath: String, to value: Any, _ timing: Timing, range: CAFrameRateRange) {
        let from = layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setValue(value, forKeyPath: keyPath)
        CATransaction.commit()
        let animation: CABasicAnimation
        switch timing {
        case .spring(let duration, let bounce):
            let spring = CASpringAnimation(perceptualDuration: duration, bounce: bounce)
            spring.duration = spring.settlingDuration
            animation = spring
        case .curve(let duration, let function):
            animation = CABasicAnimation()
            animation.duration = duration
            animation.timingFunction = function
        }
        animation.keyPath = keyPath
        animation.fromValue = from
        animation.toValue = value
        animation.preferredFrameRateRange = range
        layer.add(animation, forKey: keyPath)
    }

    /// Sets `keyPath` with no animation and drops any running on it.
    static func set(_ layer: CALayer, _ keyPath: String, to value: Any) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: keyPath)
        layer.setValue(value, forKeyPath: keyPath)
        CATransaction.commit()
    }

    static func transform(scale: CGFloat, rotation: CGFloat) -> NSValue {
        NSValue(caTransform3D: CATransform3DRotate(CATransform3DMakeScale(scale, scale, 1), rotation, 0, 0, 1))
    }

    static let identity = NSValue(caTransform3D: CATransform3DIdentity)
}

/// One display's overlay. What it shows is one of three modes, and every change between them is a morph rather than
/// a swap: the pointer glyph unfolds out of the real pointer when a hold begins, folds back into it (twisting a
/// quarter turn) when Command joins while the crosshair unfolds from the same spot, still turning the same way; the
/// recording pill glides with them and its width follows its words. The layers are made once and only their
/// transforms, positions and opacities change: per frame the only work is moving one host layer to the pointer (and
/// the trail and box, as before).
@MainActor
final class OverlayPanel: NSPanel {
    private enum Mode { case none, pointer, crosshair }

    private static let pointerSize: CGFloat = 26
    /// The drawn pointer's tip sits just past the real one, below and to the right, so neither hides the other.
    private static let pointerOffset = CGPoint(x: 9, y: 11)
    /// Where the glyph's tip is inside its square (top-left coordinates).
    private static let glyphTip = pointerSize * 4 / 24
    private static let pillHeight: CGFloat = 20
    private static let pillFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    private static let dotSize: CGFloat = 6
    /// The pill's left edge to its dot, the dot to the words, the words to the right edge.
    private static let pillInsets = (dot: 8.0 as CGFloat, text: 19.0 as CGFloat, trailing: 9.0 as CGFloat)
    private static let pillMaxText: CGFloat = 160
    /// The pill's top-left corner from the real pointer, beside the pointer glyph or the crosshair.
    private static let pillOrigin: [Mode: CGPoint] = [
        .pointer: CGPoint(x: pointerOffset.x + 14, y: pointerOffset.y + 12),
        .crosshair: CGPoint(x: crosshairArm + 10, y: crosshairArm + 8),
    ]
    /// How far the pointer glyph and the crosshair turn while folded away. Opposite signs, so a fold of one into the
    /// other reads as one continuous turn.
    private static let pointerFold = OverlayMotion.transform(scale: 0.3, rotation: .pi / 4)
    private static let crosshairFold = OverlayMotion.transform(scale: 0.3, rotation: -.pi / 4)
    private static let pillFold = OverlayMotion.transform(scale: 0.86, rotation: 0)
    private static let snapRadius: CGFloat = 22

    private let canvas = FlippedView()
    private let glow: TrailView
    private let trail: TrailView
    /// Follows the real pointer every frame; everything below is placed from it and never moves per frame itself.
    private let host = CALayer()
    /// The pointer glyph's tip: its position, scale and turn are what morph.
    private let pointerMorph = CALayer()
    private let pointer = CAShapeLayer()
    private let crosshair = CAShapeLayer()
    private let crosshairHalo = CAShapeLayer()
    private let box = CAShapeLayer()
    /// The pill's background and shadow; `pillContent` clips the dot and words to the same rounded shape.
    private let pill = CALayer()
    private let pillContent = CALayer()
    private let pillDot = CALayer()
    private let pillLabel = CATextLayer()
    private let snapRing = CAShapeLayer()
    private let display: CGRect
    private let frameRange: CAFrameRateRange
    private var mode: Mode = .none
    private var pillShown = false
    private var pillTextWidth: CGFloat = 0
    private var reduceMotion: Bool { OverlayMotion.reduceMotion }

    /// The pill's words; empty hides the pill. The pill shows only while a session records (the app sets its words
    /// then), so it carries the red recording dot.
    var pillString = "" {
        didSet {
            guard pillString != oldValue else { return }
            pillTextChanged(from: oldValue)
        }
    }

    init(screen: NSScreen) {
        display = Screens.frame(of: screen)
        frameRange = OverlayMotion.frameRange(for: screen)
        glow = TrailView(frame: NSRect(origin: .zero, size: screen.frame.size), part: .glow)
        trail = TrailView(frame: NSRect(origin: .zero, size: screen.frame.size), part: .line)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.assistiveTechHighWindow)))
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // Seen by screen recordings and screen sharing like any window.
        sharingType = .readOnly
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(screen.frame, display: false)

        canvas.frame = NSRect(origin: .zero, size: screen.frame.size)
        canvas.wantsLayer = true
        // The glow is blurred on the GPU under the sharp line; the blur sits on a layer sized to the trail (TrailView).
        glow.wantsLayer = true
        glow.layerUsesCoreImageFilters = true
        trail.wantsLayer = true
        glow.frameRange = frameRange
        trail.frameRange = frameRange
        canvas.addSubview(glow)
        canvas.addSubview(trail)
        contentView = canvas
        let scale = screen.backingScaleFactor
        let off = CATransaction.disableActions()
        CATransaction.setDisableActions(true)
        defer { CATransaction.setDisableActions(off) }

        host.bounds = .zero
        host.opacity = 1

        // The glyph hangs from its tip: `pointerMorph` sits at the tip, so scaling and turning it folds the glyph
        // into that point, and moving it to (0, 0) lays the tip on the real pointer.
        pointerMorph.bounds = .zero
        pointerMorph.position = .zero
        pointerMorph.opacity = 0
        pointerMorph.transform = Self.pointerFold.caTransform3DValue
        pointer.path = Self.pointerPath(size: Self.pointerSize)
        // The panel's view is flipped, so its layers count from the top left; the glyph's path counts from the bottom.
        pointer.bounds = CGRect(x: 0, y: 0, width: Self.pointerSize, height: Self.pointerSize)
        pointer.position = CGPoint(x: Self.pointerSize / 2 - Self.glyphTip, y: Self.pointerSize / 2 - Self.glyphTip)
        pointer.setAffineTransform(CGAffineTransform(scaleX: 1, y: -1))
        pointer.lineWidth = 1.5
        pointer.strokeColor = NSColor.white.cgColor
        pointer.lineJoin = .round
        pointer.shadowColor = NSColor.black.cgColor
        pointer.shadowOpacity = 0.28
        pointer.shadowRadius = 3
        pointer.shadowOffset = CGSize(width: 0, height: -1)
        pointerMorph.addSublayer(pointer)

        // Neutral, so it reads over anything in light or dark: a dark capsule, a hairline, the red recording dot.
        pill.anchorPoint = .zero
        pill.bounds = CGRect(x: 0, y: 0, width: Self.pillHeight, height: Self.pillHeight)
        pill.position = Self.pillOrigin[.pointer]!
        pill.cornerRadius = Self.pillHeight / 2
        pill.cornerCurve = .continuous
        pill.backgroundColor = NSColor(white: 0.11, alpha: 0.86).cgColor
        pill.borderColor = NSColor(white: 1, alpha: 0.22).cgColor
        pill.borderWidth = 0.5
        pill.opacity = 0
        pill.transform = Self.pillFold.caTransform3DValue
        pill.shadowColor = NSColor.black.cgColor
        pill.shadowOpacity = 0.22
        pill.shadowRadius = 4
        pill.shadowOffset = CGSize(width: 0, height: -1)
        pillContent.anchorPoint = .zero
        pillContent.position = .zero
        pillContent.bounds = pill.bounds
        pillContent.cornerRadius = Self.pillHeight / 2
        pillContent.cornerCurve = .continuous
        pillContent.masksToBounds = true
        pillDot.bounds = CGRect(x: 0, y: 0, width: Self.dotSize, height: Self.dotSize)
        pillDot.position = CGPoint(x: Self.pillInsets.dot + Self.dotSize / 2, y: Self.pillHeight / 2)
        pillDot.cornerRadius = Self.dotSize / 2
        pillDot.backgroundColor = NSColor(srgbRed: 1, green: 0.27, blue: 0.23, alpha: 1).cgColor
        pillLabel.font = Self.pillFont
        pillLabel.fontSize = Self.pillFont.pointSize
        pillLabel.foregroundColor = NSColor.white.cgColor
        pillLabel.contentsScale = scale
        pillLabel.alignmentMode = .left
        pillLabel.truncationMode = .end
        pillLabel.anchorPoint = .zero
        pillLabel.position = CGPoint(x: Self.pillInsets.text, y: (Self.pillHeight - 15) / 2)
        pillLabel.bounds = CGRect(x: 0, y: 0, width: 0, height: 15)
        pillContent.addSublayer(pillDot)
        pillContent.addSublayer(pillLabel)
        pill.addSublayer(pillContent)

        crosshairHalo.path = Self.crosshairPath()
        crosshairHalo.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        crosshairHalo.lineWidth = 3.5
        crosshairHalo.lineCap = .round
        crosshair.path = Self.crosshairPath()
        crosshair.lineWidth = 1.5
        crosshair.lineCap = .round
        for layer in [crosshairHalo, crosshair] {
            layer.fillColor = nil
            layer.opacity = 0
            layer.bounds = CGRect(x: -Self.crosshairArm, y: -Self.crosshairArm, width: Self.crosshairArm * 2, height: Self.crosshairArm * 2)
            layer.position = .zero
            layer.transform = Self.crosshairFold.caTransform3DValue
        }
        box.lineWidth = 1.5
        box.fillColor = nil
        box.opacity = 0
        box.bounds = .zero
        box.anchorPoint = .zero

        let r = Self.snapRadius
        snapRing.bounds = CGRect(x: -r, y: -r, width: r * 2, height: r * 2)
        snapRing.path = CGPath(ellipseIn: snapRing.bounds, transform: nil)
        snapRing.fillColor = nil
        snapRing.lineWidth = 2
        snapRing.opacity = 0
        snapRing.shadowColor = NSColor.black.cgColor
        snapRing.shadowOpacity = 0.25
        snapRing.shadowRadius = 2
        snapRing.shadowOffset = CGSize(width: 0, height: -1)

        host.addSublayer(pointerMorph)
        host.addSublayer(crosshairHalo)
        host.addSublayer(crosshair)
        host.addSublayer(pill)
        trail.layer?.addSublayer(box)
        trail.layer?.addSublayer(snapRing)
        trail.layer?.addSublayer(host)
        layoutPill(animated: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func setAccent(_ rgb: UInt32) {
        let accent = Self.color(rgb)
        pointer.fillColor = accent.cgColor
        crosshair.strokeColor = accent.cgColor
        box.strokeColor = accent.cgColor
        box.fillColor = accent.withAlphaComponent(0.1).cgColor
        snapRing.strokeColor = accent.cgColor
        snapRing.fillColor = accent.withAlphaComponent(0.12).cgColor
    }

    func setTrailAppearance(_ appearance: TrailAppearance) {
        glow.trailAppearance = appearance
        trail.trailAppearance = appearance
    }

    // MARK: - Per frame

    func draw(pointer at: CGPoint, trail points: [CGPoint]) {
        let local = CGPoint(x: at.x - display.minX, y: at.y - display.minY)
        let shown = display.insetBy(dx: -40, dy: -40).contains(at)
        let drawn = points.map { CGPoint(x: $0.x - display.minX, y: $0.y - display.minY) }
        // A hold that starts while the last one still drains shows at once (showing a trail ends the drain).
        if canvas.alphaValue != 1 { canvas.alphaValue = 1 }
        glow.show(drawn)
        trail.show(drawn)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.position = local
        CATransaction.commit()
        setMode(shown ? .pointer : .none)
    }

    /// The crosshair sits on the real pointer, since the box starts there; the box shows only while one is dragged.
    func area(at: CGPoint, from start: CGPoint?) {
        // A trail a point hold left keeps draining under the crosshair; nothing new is drawn.
        if canvas.alphaValue != 1 { canvas.alphaValue = 1 }
        glow.show([])
        trail.show([])
        let local = CGPoint(x: at.x - display.minX, y: at.y - display.minY)
        let shown = display.insetBy(dx: -40, dy: -40).contains(at)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.position = local
        if let start {
            let from = CGPoint(x: start.x - display.minX, y: start.y - display.minY)
            let rect = CGRect(x: min(from.x, local.x), y: min(from.y, local.y), width: abs(local.x - from.x), height: abs(local.y - from.y))
            if box.opacity != 1 || box.animation(forKey: "opacity") != nil {
                box.removeAnimation(forKey: "opacity")
                box.opacity = 1
            }
            box.position = rect.origin
            box.path = CGPath(rect: CGRect(origin: .zero, size: rect.size), transform: nil)
        } else if box.opacity != 0 {
            box.opacity = 0
        }
        CATransaction.commit()
        setMode(shown ? .crosshair : .none)
    }

    /// The crosshair folds away into the pointer and the box fades.
    func clearArea() {
        guard mode == .crosshair || box.opacity != 0 else { return }
        if mode == .crosshair { setMode(.none) }
        if box.opacity != 0 {
            OverlayMotion.animate(box, "opacity", to: NSNumber(value: 0), reduceMotion ? .reduced : .exit, range: frameRange)
        }
    }

    /// The hold ended: the pointer folds into the real one, the pill tucks away, and the trail drains from where it
    /// began into its tip (Reduce Motion: everything simply fades).
    func fade() {
        if mode == .pointer { setMode(.none) }
        let reduce = reduceMotion
        glow.retract(reduceMotion: reduce)
        trail.retract(reduceMotion: reduce)
    }

    /// A ring that contracts onto `point` and goes, 250 ms: the moment was taken. Reduce Motion: it fades in place.
    func snap(at point: CGPoint) {
        guard display.insetBy(dx: -40, dy: -40).contains(point) else { return }
        let local = CGPoint(x: point.x - display.minX, y: point.y - display.minY)
        let reduce = reduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        snapRing.removeAllAnimations()
        snapRing.position = local
        snapRing.opacity = 0
        snapRing.transform = reduce ? CATransform3DMakeScale(0.6, 0.6, 1) : CATransform3DMakeScale(0.25, 0.25, 1)
        let duration = 0.25
        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = reduce ? [0, 0.85, 0] : [0, 1, 1, 0]
        opacity.keyTimes = reduce ? [0, 0.3, 1] : [0, 0.12, 0.55, 1]
        var parts: [CAAnimation] = [opacity]
        if !reduce {
            let contract = CABasicAnimation(keyPath: "transform.scale")
            contract.fromValue = 1.0
            contract.toValue = 0.25
            contract.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.0, 0.2, 1.0)
            let thicken = CABasicAnimation(keyPath: "lineWidth")
            thicken.fromValue = 1.2
            thicken.toValue = 3
            parts += [contract, thicken]
        }
        for part in parts {
            part.duration = duration
            part.preferredFrameRateRange = frameRange
        }
        let group = CAAnimationGroup()
        group.animations = parts
        group.duration = duration
        group.preferredFrameRateRange = frameRange
        snapRing.add(group, forKey: "snap")
        CATransaction.commit()
    }

    /// The first trail a panel draws sets up its blur on the GPU; one drawn almost transparent when the panel is made
    /// keeps that from costing the first real hold a frame.
    func prewarm() {
        let sample = [CGPoint(x: 40, y: 40), CGPoint(x: 90, y: 70), CGPoint(x: 140, y: 50)]
        canvas.alphaValue = 0.01
        glow.show(sample)
        trail.show(sample)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.mode == .none else { return }
                self.glow.show([])
                self.trail.show([])
                self.canvas.alphaValue = 1
            }
        }
    }

    // MARK: - Morphs

    /// Moves every part to `next`. Called every frame; does nothing unless the mode changes, so animations are only
    /// ever added on a change and each one starts from what is on screen (a change mid-morph just retargets).
    private func setMode(_ next: Mode) {
        guard next != mode else { return }
        mode = next
        let reduce = reduceMotion
        let range = frameRange

        // The pointer glyph: unfolds from the real pointer to its spot beside it, or folds back into it.
        let pointerOn = next == .pointer
        if reduce {
            OverlayMotion.set(pointerMorph, "position", to: NSValue(point: Self.pointerOffset))
            OverlayMotion.set(pointerMorph, "transform", to: OverlayMotion.identity)
        } else {
            let timing: OverlayMotion.Timing = pointerOn ? .arrive : .exit
            OverlayMotion.animate(pointerMorph, "position", to: NSValue(point: pointerOn ? Self.pointerOffset : .zero), timing, range: range)
            OverlayMotion.animate(pointerMorph, "transform", to: pointerOn ? OverlayMotion.identity : Self.pointerFold, timing, range: range)
        }
        OverlayMotion.animate(pointerMorph, "opacity", to: NSNumber(value: pointerOn ? 1 : 0), reduce ? .reduced : pointerOn ? .fadeIn : .exit, range: range)

        // The crosshair: its arms unfold from the same point, still turning the way the pointer turned.
        let crossOn = next == .crosshair
        for layer in [crosshairHalo, crosshair] {
            if reduce {
                OverlayMotion.set(layer, "transform", to: OverlayMotion.identity)
            } else {
                OverlayMotion.animate(layer, "transform", to: crossOn ? OverlayMotion.identity : Self.crosshairFold, crossOn ? .arrive : .exit, range: range)
            }
            OverlayMotion.animate(layer, "opacity", to: NSNumber(value: crossOn ? 1 : 0), reduce ? .reduced : crossOn ? .fadeIn : .exit, range: range)
        }

        // The pill glides to its place beside whichever shows.
        if let origin = Self.pillOrigin[next] {
            if reduce || !pillShown {
                OverlayMotion.set(pill, "position", to: NSValue(point: origin))
            } else {
                OverlayMotion.animate(pill, "position", to: NSValue(point: origin), .settle, range: range)
            }
        }
        updatePillVisibility()
    }

    private func updatePillVisibility() {
        let wanted = mode != .none && !pillString.isEmpty
        guard wanted != pillShown else { return }
        pillShown = wanted
        let reduce = reduceMotion
        if reduce {
            OverlayMotion.set(pill, "transform", to: OverlayMotion.identity)
        } else {
            OverlayMotion.animate(pill, "transform", to: wanted ? OverlayMotion.identity : Self.pillFold, wanted ? .arrive : .exit, range: frameRange)
        }
        OverlayMotion.animate(pill, "opacity", to: NSNumber(value: wanted ? 1 : 0), reduce ? .reduced : wanted ? .fadeIn : .exit, range: frameRange)
        // The recording dot breathes while the pill shows (held still under Reduce Motion).
        if wanted && !reduce {
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 1
            breathe.toValue = 0.35
            breathe.duration = 0.8
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breathe.preferredFrameRateRange = frameRange
            pillDot.add(breathe, forKey: "breathe")
        } else if !wanted {
            pillDot.removeAnimation(forKey: "breathe")
        }
    }

    /// New words: they cross-fade in place and the pill's width springs to fit them (no layout per frame: the width
    /// is measured once here).
    private func pillTextChanged(from old: String) {
        // Going empty (the session ended): the pill tucks away still wearing its last words rather than shrinking.
        if pillString.isEmpty {
            updatePillVisibility()
            return
        }
        let visible = pillShown && !old.isEmpty && !pillString.isEmpty
        if visible {
            let swap = CATransition()
            swap.type = .fade
            swap.duration = reduceMotion ? 0.15 : 0.16
            swap.preferredFrameRateRange = frameRange
            pillLabel.add(swap, forKey: "swap")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLabel.string = pillString
        CATransaction.commit()
        layoutPill(animated: visible)
        updatePillVisibility()
    }

    private func layoutPill(animated: Bool) {
        let measured = (pillString as NSString).size(withAttributes: [.font: Self.pillFont]).width
        pillTextWidth = min(Self.pillMaxText, ceil(measured))
        let width = Self.pillInsets.text + pillTextWidth + Self.pillInsets.trailing
        let bounds = NSValue(rect: CGRect(x: 0, y: 0, width: width, height: Self.pillHeight))
        OverlayMotion.set(pillLabel, "bounds", to: NSValue(rect: CGRect(x: 0, y: 0, width: pillTextWidth, height: 15)))
        if animated && !reduceMotion {
            OverlayMotion.animate(pill, "bounds", to: bounds, .settle, range: frameRange)
            OverlayMotion.animate(pillContent, "bounds", to: bounds, .settle, range: frameRange)
        } else {
            OverlayMotion.set(pill, "bounds", to: bounds)
            OverlayMotion.set(pillContent, "bounds", to: bounds)
        }
    }

    // MARK: - Shapes

    private static let crosshairArm: CGFloat = 13
    private static let crosshairGap: CGFloat = 4

    /// Four short arms around a gap at the middle, centred on (0, 0).
    private static func crosshairPath() -> CGPath {
        let path = CGMutablePath()
        for (dx, dy) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] {
            path.move(to: CGPoint(x: dx * crosshairGap, y: dy * crosshairGap))
            path.addLine(to: CGPoint(x: dx * crosshairArm, y: dy * crosshairArm))
        }
        return path
    }

    static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    /// The pointer glyph in a `size` square, its tip near the top left, in bottom-left layer coordinates.
    static func pointerPath(size: CGFloat) -> CGPath {
        let scale = size / 24
        let path = CGMutablePath()
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * scale, y: (24 - y) * scale) }
        path.move(to: p(4.037, 4.688))
        path.addQuadCurve(to: p(4.688, 4.037), control: p(3.90, 3.90))
        path.addLine(to: p(20.688, 10.537))
        path.addQuadCurve(to: p(20.625, 11.484), control: p(21.42, 10.84))
        path.addLine(to: p(14.501, 13.064))
        path.addQuadCurve(to: p(13.063, 14.499), control: p(13.43, 13.34))
        path.addLine(to: p(11.484, 20.625))
        path.addQuadCurve(to: p(10.537, 20.688), control: p(11.17, 21.42))
        path.closeSubpath()
        return path
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// One part of the live trail, the soft wide glow or the narrower line over it, both fading in from there. Top-left
/// coordinates.
///
/// The trail is a stack of `CAShapeLayer` bands that share one path per frame: each band strokes from its own start
/// (`strokeStart`, a fraction of the trail's length) to the tip, so the old end is faint and the tip is bright. Nothing
/// is rasterised on the main thread: a frame builds one `CGPath` (O(points)) and sets a few layer properties, and
/// Core Animation strokes the bands. Points closer than `minStep` to the last kept one are skipped, so a long, slow
/// hold doesn't grow the path. The glow's Gaussian blur sits on a host layer sized to the trail's bounds (plus the
/// blur's reach), not on the whole screen.
///
/// When the hold ends the same bands drain from where the trail began into its tip: each band's `strokeStart` follows
/// one shared point that runs from the start to the tip, so the faint old end goes first and the bright tip last.
final class TrailView: NSView {
    private let part: TrailPainter.Part
    /// The decimated points of the trail on screen.
    private var points: [CGPoint] = []
    /// The raw input the decimated points came from, to extend them incrementally (the trail only grows in a hold).
    private var rawCount = 0
    private var rawFirst: CGPoint?
    /// The display's full-refresh range, for the drain.
    var frameRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    /// Holds the bands; for the glow it carries the blur, so its bounds are kept to the trail's.
    private let inkHost = CALayer()
    private var bands: [CAShapeLayer] = []
    /// The host's current bounds: only ever grown during a hold (in coarse steps), so the blur's buffer isn't
    /// reallocated every frame.
    private var hostRect: CGRect = .null
    private var drainSerial = 0
    private var draining = false

    /// How long the drain takes; under Reduce Motion the trail fades in place instead.
    static let drainDuration: CFTimeInterval = 0.42
    static let reducedFade: CFTimeInterval = 0.2
    /// Input points closer than this (points) to the last kept point are skipped.
    static let minStep: CGFloat = 1.5

    /// The person's trail width and colours. A change restyles the bands at once (a trail on screen is redrawn; a
    /// drain in progress ends).
    var trailAppearance: TrailAppearance = .default {
        didSet {
            guard trailAppearance != oldValue else { return }
            restyle()
        }
    }

    private var style: (width: CGFloat, opacity: Double, count: Int) {
        let s = TrailPainter.Style.live(trailAppearance)
        return part == .glow ? (s.glowWidth, s.glowOpacity, s.glowBands) : (s.lineWidth, s.lineOpacity, s.lineBands)
    }

    /// How far the ink reaches past the path: half the stroke, plus the blur's spread for the glow.
    private var margin: CGFloat {
        style.width / 2 + (part == .glow ? trailAppearance.glowBlur * 3 : 2)
    }

    /// Drops the bands so the next `ensureLayers` makes them in the new style, and redraws a trail that is showing.
    private func restyle() {
        if draining { endDrain() }
        let shown = points
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for band in bands { band.removeFromSuperlayer() }
        bands = []
        if part == .glow, inkHost.superlayer != nil {
            inkHost.filters = CIFilter(name: "CIGaussianBlur",
                                       parameters: [kCIInputRadiusKey: trailAppearance.glowBlur]).map { [$0] }
        }
        CATransaction.commit()
        points = []; rawCount = 0; rawFirst = nil; hostRect = .null
        if shown.count > 1 { show(shown) }
    }

    init(frame: NSRect, part: TrailPainter.Part) {
        self.part = part
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    /// Puts the band layers in place (once the view has its layer).
    private func ensureLayers() -> Bool {
        guard let layer else { return false }
        if inkHost.superlayer !== layer {
            // Under everything else the panel shows (pointer, crosshair, box, ring).
            layer.insertSublayer(inkHost, at: 0)
            inkHost.anchorPoint = .zero
            inkHost.isHidden = true
            if part == .glow {
                inkHost.filters = CIFilter(name: "CIGaussianBlur",
                                           parameters: [kCIInputRadiusKey: trailAppearance.glowBlur]).map { [$0] }
            }
        }
        if bands.isEmpty {
            let (width, opacity, count) = style
            for ink in trailAppearance.bands(count: count, maxOpacity: opacity) {
                let band = CAShapeLayer()
                band.fillColor = nil
                band.lineCap = .round
                band.lineJoin = .round
                band.lineWidth = width
                band.strokeColor = CGColor(srgbRed: ink.color.red, green: ink.color.green, blue: ink.color.blue,
                                           alpha: ink.alpha)
                band.isHidden = ink.alpha <= 0
                inkHost.addSublayer(band)
                bands.append(band)
            }
        }
        return true
    }

    /// `next`, drawn now. A trail with points ends any drain still running at once.
    func show(_ next: [CGPoint]) {
        guard ensureLayers() else { return }
        if draining {
            // Nothing new to draw: the drain keeps going (e.g. under the crosshair).
            guard !next.isEmpty else { return }
            endDrain()
        }
        decimate(next)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let segments = TrailInk.segments(points)
        guard let total = segments.last?.reach, total > 0 else {
            if !inkHost.isHidden { inkHost.isHidden = true }
            hostRect = .null
            return
        }
        // One path for every band; each band starts where its stretch of the trail begins.
        let path = CGMutablePath()
        path.move(to: segments[0].start)
        for segment in segments { path.addQuadCurve(to: segment.end, control: segment.control) }
        let starts = TrailInk.bandStarts(segments, count: bands.count)
        for (index, band) in bands.enumerated() {
            guard index < starts.count, starts[index] < segments.count else {
                band.path = nil
                continue
            }
            let first = starts[index]
            band.path = path
            band.strokeStart = first > 0 ? segments[first - 1].reach / total : 0
            band.strokeEnd = 1
        }
        let box = path.boundingBoxOfPath.insetBy(dx: -margin, dy: -margin)
        if hostRect.isNull || !hostRect.contains(box) {
            // Grow in 128 pt steps (pixel aligned), so the host is resized a few times per hold, not every frame.
            let grown = hostRect.isNull ? box : hostRect.union(box)
            let step: CGFloat = 128
            hostRect = CGRect(x: (grown.minX / step).rounded(.down) * step, y: (grown.minY / step).rounded(.down) * step,
                              width: 0, height: 0)
            hostRect.size = CGSize(width: ((grown.maxX - hostRect.minX) / step).rounded(.up) * step,
                                   height: ((grown.maxY - hostRect.minY) / step).rounded(.up) * step)
            inkHost.bounds = hostRect
            inkHost.position = hostRect.origin
        }
        if inkHost.isHidden { inkHost.isHidden = false }
        if inkHost.opacity != 1 { inkHost.opacity = 1 }
    }

    /// Keeps the points that moved at least `minStep` from the last kept one (always the latest point, so the tip
    /// follows the pointer). Incremental while the input grows from the same start.
    private func decimate(_ next: [CGPoint]) {
        guard let first = next.first else {
            points = []; rawCount = 0; rawFirst = nil
            return
        }
        var from = 0
        if rawFirst == first, next.count >= rawCount, rawCount > 0 {
            from = rawCount
            // The previous tip was kept only for being the latest: drop it unless it was a real step.
            if points.count > 1, let last = points.last, let before = points.dropLast().last,
               hypot(last.x - before.x, last.y - before.y) < Self.minStep {
                points.removeLast()
            }
        } else {
            points = []
            points.reserveCapacity(next.count)
            hostRect = .null
        }
        for i in from..<next.count {
            let p = next[i]
            if let last = points.last, hypot(p.x - last.x, p.y - last.y) < Self.minStep, i != next.count - 1 { continue }
            points.append(p)
        }
        rawCount = next.count
        rawFirst = first
    }

    /// The trail drawn so far drains from its start into its tip and is gone. Without a trail, nothing happens.
    func retract(reduceMotion: Bool) {
        guard points.count > 1, ensureLayers() else { show([]); return }
        let segments = TrailInk.segments(points)
        guard let total = segments.last?.reach, total > 0 else { show([]); return }
        let starts = TrailInk.bandStarts(segments, count: bands.count)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drainSerial += 1
        let serial = drainSerial
        draining = true
        inkHost.removeAllAnimations()

        let range = frameRange
        let shared = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0)
        if !reduceMotion {
            for (index, band) in bands.enumerated() where index < starts.count && starts[index] < segments.count {
                band.removeAllAnimations()
                // The shared drain point reaches this band's start at `begin` of the way and the tip at the end:
                // before then the band stays whole, after it the band shortens in step with every other band.
                let first = starts[index]
                let begin = Double((first > 0 ? segments[first - 1].reach : 0) / total)
                let drain = CAKeyframeAnimation(keyPath: "strokeStart")
                drain.values = [begin, begin, 1]
                drain.keyTimes = [0, NSNumber(value: min(max(begin, 0), 0.999)), 1]
                drain.calculationMode = .linear
                drain.duration = Self.drainDuration
                drain.timingFunction = shared
                drain.preferredFrameRateRange = range
                band.strokeStart = 1
                band.add(drain, forKey: "drain")
            }
        }

        // The whole drain fades over its last stretch, so the tip's round cap never lingers as a dot.
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        if reduceMotion {
            fade.values = [1, 0]
            fade.keyTimes = [0, 1]
            fade.duration = Self.reducedFade
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        } else {
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, 0.55, 1]
            fade.duration = Self.drainDuration
        }
        fade.preferredFrameRateRange = range
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.drainSerial == serial else { return }
                self.endDrain()
            }
        }
        inkHost.opacity = 0
        inkHost.add(fade, forKey: "drain")
        CATransaction.commit()
        // The points are gone; the layers keep the drained path until the drain ends.
        points = []; rawCount = 0; rawFirst = nil
    }

    private func endDrain() {
        drainSerial += 1
        draining = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        inkHost.removeAllAnimations()
        inkHost.isHidden = true
        inkHost.opacity = 1
        for band in bands {
            band.removeAllAnimations()
            band.path = nil
        }
        hostRect = .null
        CATransaction.commit()
    }
}

/// Draws a trail into a context, live on the overlay. (ShowTellCapture keeps its own copy for the stills.)
enum TrailPainter {
    struct Style {
        var glowWidth: CGFloat
        var glowOpacity: Double
        var glowBands: Int
        var lineWidth: CGFloat
        var lineOpacity: Double
        var lineBands: Int

        /// The overlay's trail at the person's width: the glow twice the line, blurred by `appearance.glowBlur`.
        static func live(_ appearance: TrailAppearance) -> Style {
            Style(glowWidth: appearance.glowWidth, glowOpacity: TrailRenderer.glowOpacity, glowBands: TrailRenderer.glowBands,
                  lineWidth: appearance.lineWidth, lineOpacity: TrailRenderer.lineOpacity, lineBands: TrailRenderer.lineBands,
                  appearance: appearance)
        }
        var appearance: TrailAppearance = .default
    }

    /// glow: the wide band alone, for a view that blurs it; line: the line alone; all: both, the glow's blur stood in
    /// for by the wide line a few times, each a little narrower.
    enum Part { case glow, line, all }

    static func paint(_ points: [CGPoint], in context: CGContext, style: Style, part: Part = .all) {
        let segments = TrailInk.segments(points)
        guard !segments.isEmpty else { return }
        switch part {
        case .glow:
            stroke(segments, in: context, width: style.glowWidth, opacity: style.glowOpacity, bands: style.glowBands, appearance: style.appearance)
            return
        case .all:
            for (index, factor) in [1.0, 0.8, 0.62].enumerated() {
                stroke(segments, in: context, width: style.glowWidth * CGFloat(factor), opacity: style.glowOpacity * (index == 0 ? 0.45 : 0.3), bands: style.glowBands, appearance: style.appearance)
            }
        case .line:
            break
        }
        stroke(segments, in: context, width: style.lineWidth, opacity: style.lineOpacity, bands: style.lineBands, appearance: style.appearance)
    }

    private static func stroke(_ segments: [TrailInk.Segment], in context: CGContext, width: CGFloat, opacity: Double, bands count: Int,
                               appearance: TrailAppearance) {
        let starts = TrailInk.bandStarts(segments, count: count)
        let bands = appearance.bands(count: count, maxOpacity: opacity)
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(width)
        for (band, start) in zip(bands, starts) where start < segments.count && band.alpha > 0 {
            let path = CGMutablePath()
            path.move(to: segments[start].start)
            for segment in segments[start...] { path.addQuadCurve(to: segment.end, control: segment.control) }
            context.addPath(path)
            context.setStrokeColor(CGColor(srgbRed: band.color.red, green: band.color.green, blue: band.color.blue, alpha: band.alpha))
            context.strokePath()
        }
        context.restoreGState()
    }
}
