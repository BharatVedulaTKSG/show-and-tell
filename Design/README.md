# Show & Tell: design assets

```
Design/
  ShowAndTell.icon/        Icon Composer document (icon.json + Assets/*.svg, vector only)
  renders/                 ictool exports: Default, Dark, ClearLight, ClearDark, TintedLight,
                           TintedDark (1024 px) + Default-256/128/64/32
  MenuBar/                 18x18 pt template glyphs (idle, idle-dot, recording, sending)
  MenuBar/previews/        glyphs at 18/36/54 px on light and dark menu bars
  tools/gen.py             generates every icon SVG and icon.json
  tools/render.sh          renders all renditions into renders/
  tools/menubar.py         generates the menu bar glyphs
```

## The app icon: "Circled voice", night edition

A hand-drawn marker circle in red going to amber, drawn around a six-bar voice waveform on a navy tile.
The pen lands inside the ring at the upper right (red tip). It goes once around counter-clockwise, and the amber
tail rides over the pen-down point and flicks out past it. A spectral glint sits where the tail crosses the start.

### Groups and layers (front to back; 4 groups, the Icon Composer maximum)

| Group | Layer / SVG | What it is |
|---|---|---|
| **Loop** (glass, specular, refractivity 0.5/0.5, layer-colour shadow) | `07-crossing-glint.svg` (plus-lighter) | Radial bloom, a white four-point core and an asymmetric spectral streak at the computed crossing point. Opacity 0.55 in tinted/clear. |
| | `06-loop-optics.svg` (plus-lighter) | Dispersion fringes on the outer and inner edges of the red arc, the glass tube highlight, and the grating-sheen spectral orders on the inner lower-right edge. Opacity 0.35 in tinted/clear. |
| | `05-loop.svg` (glass) | The marker stroke: 14 filled pieces of one variable-width outline (`stroke-01` to `stroke-14`). Each piece has its own `userSpaceOnUse` gradient (`trail-NN`), so the colour runs red, then coral and orange, then amber. `#spine` in `<defs>` is the clean centre-line. |
| **Waveform** (glass, blur-material 0.6, individual lighting, translucency 0.5) | `04-waveform-fringes.svg` (plus-lighter) | Lateral chromatic aberration: red on each bar's left edge, cyan on the right. Hidden in tinted/clear. |
| | `03-waveform.svg` (glass) | Six rounded bars that form a spoken phrase (lift, rise, stress, dip, second stress, trail off). The frosted fill lets the warm bloom tint them. Solid white fill in tinted/clear. |
| **Prism spill** | `02-prism-spill.svg` (plus-lighter) | A first-order spectral fan leaving the lower-right arc, with a fainter, wider second order (about 35%) further out, like a diffraction grating. It fades well inside the tile edge. Hidden in tinted/clear. |
| **Backdrop** | `01b-stars (removed).svg` | Vector star specks. They stay off the loop so the refraction never smears them. Opacity 0.3 in tinted/clear. |
| | `01-backdrop.svg` | A cool sky wash from the upper left and the warm bloom behind the loop. |

The document fill is a navy vertical gradient, with a deeper navy for the dark appearance.

### How the diffraction is built
All the optics are ordinary vector shapes in saturated spectral colours. They are drawn with `blend-mode: plus-lighter`
inside the group they light, so overlapping colours add towards white and the edges split into rainbow fringes, the way real light does:
- **Dispersion**: three thin ribbons follow each edge of the loop at offsets based on the stroke's half-width.
  Red rides outermost, because it bends least, and blue/violet sits inside. Each ribbon fades in and out along a chord gradient.
- **Grating sheen**: a narrow band sweeps the hue (red to violet) along the inner lower-right edge, with a faint second order beside it.
  It sits over the dark interior, so plus-lighter keeps the hue instead of washing it to white.
- **Crossing glint**: a bloom, a white star core, and seven slim diamonds (one per wavelength) fanned a few degrees apart, longer on one side.
  `gen.py` computes its position from the stroke geometry (the closest approach between the start and the tail), so it follows any edit to the loop.
- **Prism spill**: first- and second-order spectral fans on the tile below the loop. Refractivity on the Loop group bends the bloom behind the glass.

## Editing
- **Icon Composer**: double-click `ShowAndTell.icon`, or open Xcode > Open Developer Tool > Icon Composer and open the file.
  Select a group or layer to change its glass, shadow, translucency, blend mode, opacity or per-appearance (Default/Dark/Mono) values.
  To replace a layer's art, drag an SVG onto it.
- **Vector art**: every file in `Assets/` is plain SVG (no images, filters, masks or text), so you can open it in Figma, Sketch or Illustrator.
  Keep the 1024×1024 canvas.
- **Procedurally**: change the geometry, colours or optics in `tools/gen.py`, then run
  `python3 Design/tools/gen.py && Design/tools/render.sh`. This rewrites both `Assets/` and `icon.json`, so hand edits to those files are overwritten.

## Exporting
`tools/render.sh` wraps Icon Composer's `ictool`:
```
ictool ShowAndTell.icon --export-image --output-file out.png --platform macOS --rendition Default --width 1024 --height 1024 --scale 1
```
Renditions: Default, Dark, ClearLight, ClearDark, TintedLight, TintedDark. In Icon Composer you can also use File > Export.

## Shipping it in the app
Add `ShowAndTell.icon` to the Xcode target (macOS 26+) and set the target's App Icon to `ShowAndTell`.
At build time `actool` compiles the .icon into the asset catalog (`Assets.car`). It generates every size and the Default, Dark, Clear and Tinted appearances,
so no PNG icon set is needed.

## Menu bar glyphs
These are template images: black on transparent, an 18×18 pt viewBox, 1.5 pt round-cap strokes, and the same hand-drawn loop as the icon
(the start tip sits inside and the tail overshoots).
- `idle.svg`: the loop around a three-bar voice mark (the default).
- `idle-dot.svg`: an alternative idle glyph with a single dot, if you want something quieter.
- `recording.svg`: the loop with a filled centre. Set `isTemplate = false` and tint it `systemRed` while recording.
- `sending.svg`: the stroke drawn only part of the way (an open arc) with the dot. It suggests progress. To animate it, draw the loop with a
  `CAShapeLayer` and sweep `strokeEnd`.

Load them as `NSImage` with `isTemplate = true` so they follow the menu bar's light, dark and tinted appearance.
