# Show & Tell — motion language

Motion in Show & Tell has one job: show the person what the app is doing *right now* (listening, recording,
transcribing, sending, done) without ever making them wait on it. Every surface — menu bar icon, status capsule,
recording pill, review footer — renders the same `AppVisualState` and moves with the same tokens, so they change
together and feel like one object.

Code: `Sources/ShowTellUI/Motion/`.

| File | What |
| --- | --- |
| `Motion.swift` | `MotionToken`, `Motion` constants, `withMotion`, `.motion(_:value:)`, `MotionDisplayLink` |
| `AppVisualState.swift` | `AppVisualState` and `ShowTellViewModel.visualState` |
| `LoopGlyph.swift` | the living app mark (`LoopGlyph`, its shapes, `LoopGlyphPose`, `LoopGlyphGeometry`) |
| `MorphingStatusCapsule.swift` | Liquid Glass status capsule |
| `MorphButton.swift` | Send → spinner → check / Retry button, `SpinnerArc` |
| `MotionTransitions.swift` | `MomentCardTransition`, `.morphingContent(key:)`, `ShimmerText`, `LiveLevelMeter`, glass helpers |
| `MotionGallery.swift` | DEBUG: `MotionGallery` (live, with auto-play) and `MotionSnapshots.renderAll(to:)` (PNGs) |

## 1. One state, everywhere

Read `viewModel.visualState`, never `mode` + `run` + `isFinishing` separately:

```
needsSetup · idle · armed (⌃⌥ held) · quickShot (capturing) · recording(started, moments, transcribing, holding)
· finishing · reviewing(transcribing) · sending(progress) · done(ok, message)
```

Animate **shape** on `state.kind` (payload-free). Animate **content** on the payload (the moment count, the progress
line). Elapsed time is not stored: `state.elapsed(at:)` / a `TimelineView(.periodic(from: started, by: 1))`.

`armed` and the holding flag come from `viewModel.holdActive`, which the app sets on `.holdBegan` and clears on
`.captured` / `.cancelled`. Until it is wired, the UI simply shows `quickShot` for the whole hold.

## 2. Tokens

Never write a raw `.spring(...)` in a view. Use a token; retune here and the whole app follows.

| Token | Spring | Use for |
| --- | --- | --- |
| `snappy` | response 0.28 s, damping 0.86 | presses, toggles, symbol swaps, counters, the loop tightening on ⌃⌥ |
| `smooth` | response 0.42 s, damping 1.0 | layout and shape: capsule width, panels, sections, the glyph's state morphs |
| `bouncySubtle` | response 0.38 s, damping 0.74 (≈4 % overshoot) | arrivals that deserve life: the check landing, a moment card inserting |
| `exit` | ease-out 0.18 s | removals and dismissals (exits are quicker than entrances) |

Durations (for the few non-springs): `micro` 0.12 s, `short` 0.20 s, `medium` 0.32 s, `cycle` 1.6 s (one breath,
one shimmer sweep).

Rules:
- **Layout never overshoots.** Anything that changes a frame (width, height, position in a stack) uses `smooth`
  (critically damped). Bounce only on scale/opacity of something arriving.
- **Springs, not curves**, for anything the person can interrupt. A spring retargets from its current velocity when
  the state changes mid-flight; a timed curve restarts and jumps.
- **Exits are faster than entrances.** Wrap removals in `withMotion(.exit) { … }`.
- **One animation per change.** Set the state inside one `withMotion` / let one `.motion(_:value:)` drive it; do not
  stack `.animation` modifiers that fight over the same value.

```swift
withMotion(.smooth) { viewModel.mode = .reviewing }     // honours Reduce Motion (system setting)
.motion(.snappy, value: count)                          // implicit, honours Reduce Motion (environment)
token.animation(reduceMotion: reduceMotion)             // when you need the Animation value itself
```

## 3. Morph vs crossfade

**Morph** when the thing on screen is *the same object in a new state*: the status capsule growing from a dot to
"● 0:42 · 3 moments", the Send button becoming a spinner, the loop closing into a check, the menu bar icon. Keep one
view identity and change its parameters (`LoopGlyphPose`, widths, tints), or use `glassEffectID` /
`matchedGeometryEffect` so SwiftUI knows two views are one.

**Crossfade (blur-replace)** when the *meaning* changes in place: "Ready to review" → "Sending", a new progress line,
a symbol with different meaning. Use `.morphingContent(key:)` or `.id(key)` + `Motion.contentSwap(reduceMotion:)`.

**Roll** numbers: `.contentTransition(.numericText(value:))` for counts, `.numericText()` for the clock, inside an
animated transaction (`.motion(.snappy, value: n)`).

**Replace** SF Symbols with `.contentTransition(.symbolEffect(.replace))`, never by swapping `Image` views.

**Never pop, never jump layout.** If something appears, the space it takes animates open (`smooth`); if a label can
change length, it lives in a container that springs its width. Reserve space only when the container cannot follow
its content (an `NSPanel` that is not resized).

List rows (moment cards): `.momentCardTransition()` — opacity + scale from 96 % + 6 pt drop-in, out to 92 % with a
little blur. Render-only effects, so `matchedGeometryEffect` and sibling reflow keep working.

## 4. Continuous motion at 120 Hz

- SwiftUI animations already run at the display's refresh (120 Hz on ProMotion). Continuous visuals (breathing,
  ripples, sweeps, shimmer, meters) use **`TimelineView(.animation)`**, which ticks every display frame, and pass
  `paused:` when nothing moves so idle costs nothing.
- **Never drive animation from a `Timer`** (or `.periodic` faster than 1 s): it is pinned to its interval, beats
  against 120 Hz and stutters. `TimelineView(.periodic(from:by: 1))` is fine for a once-a-second clock.
- Smooth noisy inputs per frame with a time-based filter (`LiveLevelMeter`: attack 28/s, release 7/s using the real
  frame `dt`), never "per update", so the result is the same at 60, 120 or variable refresh.
- AppKit / Core Animation: per-frame work uses **`MotionDisplayLink`** (an `NSView.displayLink` with
  `preferredFrameRateRange = Motion.frameRateRange`, i.e. 80–120, preferred 120). `CAAnimation`s set
  `preferredFrameRateRange = Motion.frameRateRange` too. Window frame animations: animate the SwiftUI content, or drive
  `setFrame(_:display:)` from a `MotionDisplayLink`; `NSAnimationContext` window animations are not guaranteed 120 Hz.
- Render continuous visuals as `Shape`s / `Canvas`, not by rebuilding view trees per frame.

## 5. Reduce Motion

Read `@Environment(\.accessibilityReduceMotion)` in views (`Motion.prefersReducedMotion` outside them). When on:
- every token becomes `Motion.reduced` (ease-in-out 0.15 s) — `token.animation(reduceMotion:)` does this;
- **no movement**: no offsets, scales, blur, shakes, bounces; transitions become `.opacity`; glass transitions
  `.identity`;
- **no continuous motion**: timelines pause; the glyph shows its still pose, the spinner a still ring, the shimmer
  plain secondary text, the meter follows the level without wobble;
- counters change without rolling; symbols crossfade.
State must still be readable without motion (colour, symbol, text) — motion is never the only signal.

## 6. Liquid Glass

- Glass is for **controls and status that float over content**: the status capsule, the recording pill, the Send
  button, toolbar-like clusters. Not for content (moment cards, transcripts, the reply) — those use plain or
  `.quaternary` fills.
- Pieces that belong together go in one **`GlassEffectContainer(spacing:)`**, each with
  **`.glassEffectID(_:in:)`** on a shared `@Namespace`. Inserting/removing a piece inside an animated transaction then
  morphs glass out of / into its neighbour (`.glassEffectTransition(.matchedGeometry)`, `.identity` under Reduce
  Motion). `glassEffectUnion(id:namespace:)` makes separate views read as one shape.
- Tint sparingly and with meaning: red for recording-stop and failure, green for done, accent for the primary action.
  `.regular.tint(color)`; `.interactive()` for things you press.
- Glass sits on top: don't put glass on glass, don't clip it, don't add your own shadows to it.
- Offscreen renders (`ImageRenderer`) cannot draw glass or controls: the components use `motionGlass` /
  `MotionGlassContainer`, which draw a flat stand-in when `motionSnapshotMode` is set (snapshots only). Check real
  glass in the running app or `MotionGallery`.

## 7. The components

**`LoopGlyph(state:style:progress:level:)`** — the mark: a hand-drawn open loop ("circled voice") round a waveform.
idle: loop + dot · needsSetup: loop opened · armed: loop tightens, stroke weighs in (`snappy`) · quickShot: bars
ripple · recording: filled red centre, breathing (1.6 s) · recording + transcribing / reviewing + transcribing: bars
ripple · finishing: the loop starts to close · sending: the loop closes into a clean ring and becomes a sweeping
progress arc over a faint track (or a determinate arc with `progress:`) · done: bars clear, the check draws
(`bouncySubtle`) · failed: bars flatten, loop opens, a short shake. Everything is one `LoopGlyphPose`
(`VectorArithmetic`), so any state morphs into any other and interruptions retarget. `.template` style for the menu
bar (18 pt); `LoopGlyph.templateImage(_:size:)` for a still `NSImage`. Path data lives only in `LoopGlyphGeometry`.

**`MorphingStatusCapsule(state:level:onStop:)`** — mark bubble · label capsule · stop bubble in one glass container.

**`MorphButton(_:systemImage:phase:action:retry:cancel:)`** — `Phase(run:canSend:)` maps the view model. Ready →
working (the capsule shrinks to a circle round `SpinnerArc`) → done ("✓ Sent", `bouncySubtle`) / failed ("↻ Retry").

**`LiveLevelMeter(level:bars:muted:barWidth:)`** — replaces `LevelMeter`.

**`ShimmerText(_:)`** — pending text. **`.momentCardTransition()`**, **`.morphingContent(key:token:)`**.

## 8. Checking your work

`MotionSnapshots.renderAll(to:)` (DEBUG) writes PNGs of every component in every state, sampled continuous motion
(`glyph-continuous`) and mid-morph frames (`glyph-morphs`, poses interpolated between states). `MotionGallery` shows
the real thing with an auto-play that walks the states, including glass. Turn on Reduce Motion in System Settings and
walk it again.
