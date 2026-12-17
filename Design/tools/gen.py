#!/usr/bin/env python3
"""Show & Tell app icon generator ("night", final).

Writes every SVG layer and icon.json of ../ShowAndTell.icon.
All output is plain, hand-editable vector: no <image>, no filters, no masks, no text.

    python3 Design/tools/gen.py && Design/tools/render.sh

You can also edit the SVGs directly in Icon Composer / any vector editor; just
remember that re-running this script overwrites them.
"""
import json, math, os, random

HERE = os.path.dirname(os.path.abspath(__file__))
ICON = os.path.join(HERE, "..", "ShowAndTell.icon")
ASSETS = os.path.join(ICON, "Assets")
os.makedirs(ASSETS, exist_ok=True)


def f(v):
    s = "%.1f" % v
    return s[:-2] if s.endswith(".0") else s


def smooth(x):
    x = max(0.0, min(1.0, x))
    return x * x * (3 - 2 * x)


def lerp(a, b, t):
    return a + (b - a) * t


# ============================================================== loop geometry
CX, CY = 512, 504          # loop centre
RX, RY = 326, 290          # loop radii
TILT = math.radians(-9)    # the whole ellipse leans a little, like a quick hand
T0 = math.radians(34)      # pen lands upper-right, inside the ring
SWEEP = math.radians(360 + 64)   # one lap plus the overshoot
N = 420                    # samples along the stroke (geometry only)
W_MAX = 74                 # marker width at full pressure
SEGS = 14                  # editable sub-paths the stroke is split into


def rscale(u):
    """Radius multiplier along the stroke (u = 0 pen down, 1 pen up).
    The pen lands inside the ring and swings out; the tail comes round,
    rides over the start and drifts out past it."""
    land = -0.19 * (1 - smooth(u / 0.20))                   # start tip sits inside
    tail = 0.15 * smooth((u - 0.87) / 0.13)                  # tail drifts outward past it
    dip = -0.03 * math.exp(-((u - 0.86) / 0.04) ** 2)        # tail tucks in before the flick
    wob = 0.012 * math.sin(u * 2 * math.pi * 2.0 + 0.7) + 0.007 * math.sin(u * 2 * math.pi * 3.3 + 1.9)
    return 1.0 + land + tail + dip + wob - 0.005


def pt(u):
    t = T0 + SWEEP * u
    s = rscale(u)
    x = RX * s * math.cos(t)
    y = -RY * s * math.sin(t)
    return (CX + x * math.cos(TILT) - y * math.sin(TILT),
            CY + x * math.sin(TILT) + y * math.cos(TILT))


def normal(u):
    """Outward unit normal (stroke runs counter-clockwise on screen)."""
    e = 1e-4
    x1, y1 = pt(max(0, u - e)); x2, y2 = pt(min(1, u + e))
    L = math.hypot(x2 - x1, y2 - y1)
    return -(y2 - y1) / L, (x2 - x1) / L


def width(u):
    """Marker pressure: soft landing, slight swell, lift-off taper."""
    attack = 0.78 + 0.22 * smooth(u / 0.07)
    lift = 1.0 - 0.34 * smooth((u - 0.88) / 0.12)
    swell = 1.0 + 0.05 * math.sin(u * math.pi * 1.6)
    return W_MAX * attack * lift * swell


def off_pt(u, off):
    x, y = pt(u); nx, ny = normal(u)
    return x + nx * off, y + ny * off


# ------------------------------------------------------------- colour run
RED, CORAL, ORANGE, AMBER = (0xEB, 0x29, 0x29), (0xF2, 0x4E, 0x2A), (0xF6, 0x7A, 0x27), (0xFA, 0xAD, 0x26)


def mix(c1, c2, t):
    return tuple(round(lerp(a, b, t)) for a, b in zip(c1, c2))


def hexc(c):
    return "#%02X%02X%02X" % c


def loop_colour(u):
    """Saturated red owns the first ~30% (top-left, left, bottom-left),
    warms through coral and orange across the bottom, amber owns the tail."""
    if u <= 0.30:
        return RED
    if u <= 0.52:
        return mix(RED, CORAL, smooth((u - 0.30) / 0.22))
    if u <= 0.70:
        return mix(CORAL, ORANGE, smooth((u - 0.52) / 0.18))
    if u <= 0.86:
        return mix(ORANGE, AMBER, smooth((u - 0.70) / 0.16))
    return AMBER


# ------------------------------------------------------------- path helpers
def spline(pts, move=True):
    """Catmull-Rom through pts as readable cubic Beziers."""
    n = len(pts)
    d = ("M%s %s" % (f(pts[0][0]), f(pts[0][1]))) if move else ""
    for i in range(n - 1):
        p0 = pts[max(i - 1, 0)]; p1 = pts[i]; p2 = pts[i + 1]; p3 = pts[min(i + 2, n - 1)]
        c1 = (p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6)
        c2 = (p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6)
        d += " C%s %s %s %s %s %s" % (f(c1[0]), f(c1[1]), f(c2[0]), f(c2[1]), f(p2[0]), f(p2[1]))
    return d


def us_between(u1, u2, step=1 / 70):
    n = max(2, int(math.ceil((u2 - u1) / step)))
    return [u1 + (u2 - u1) * i / n for i in range(n + 1)]


def outline(u1, u2, cap_start=False, cap_end=False):
    """Filled variable-width outline of the stroke between u1 and u2.
    Left edge forward, straight (or round-cap) closure, right edge back."""
    us = us_between(u1, u2)
    L = [off_pt(u, width(u) / 2) for u in us]
    R = [off_pt(u, -width(u) / 2) for u in reversed(us)]
    d = spline(L)
    if cap_end:
        r = width(u2) / 2
        d += " A%s %s 0 0 0 %s %s" % (f(r), f(r), f(R[0][0]), f(R[0][1]))
    else:
        d += " L%s %s" % (f(R[0][0]), f(R[0][1]))
    d += spline(R, move=False)
    if cap_start:
        r = width(u1) / 2
        d += " A%s %s 0 0 0 %s %s" % (f(r), f(r), f(L[0][0]), f(L[0][1]))
    return d + " Z"


def svg(name, comment, inner):
    body = ('<?xml version="1.0" encoding="UTF-8"?>\n'
            "<!-- %s -->\n" % comment +
            '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'
            + inner + "</svg>\n")
    with open(os.path.join(ASSETS, name), "w") as fh:
        fh.write(body)


# ------------------------------------------------------------- crossing
def find_crossing():
    """Closest approach between the start of the stroke and its tail:
    the point where the amber tail rides over the red pen-down."""
    best = None
    for i in range(0, 121):
        a = i / 600
        pa = pt(a)
        for j in range(480, 601):
            b = j / 600
            pb = pt(b)
            d = math.hypot(pa[0] - pb[0], pa[1] - pb[1])
            if best is None or d < best[0]:
                best = (d, a, b)
    d, a, b = best
    # weight toward the tail centre-line, which is the one on top
    pa, pb = pt(a), pt(b)
    return d, a, b, (lerp(pa[0], pb[0], 0.6), lerp(pa[1], pb[1], 0.6))


CROSS = find_crossing()

# ============================================================== 01 backdrop
SPECTRUM = ["#FF2D55", "#FF7A1A", "#FFD60A", "#34E07A", "#2EC5FF", "#4B5BFF", "#A34BFF"]


def superellipse_norm(x, y, n=5.0):
    """~1 on the macOS tile edge, <1 inside."""
    return (abs((x - 512) / 512) ** n + abs((y - 512) / 512) ** n) ** (1 / n)


def ring_clear(x, y, margin):
    """True if (x, y) is clear of the loop by `margin` px."""
    for i in range(0, 201):
        u = i / 200
        px, py = pt(u)
        if math.hypot(x - px, y - py) < width(u) / 2 + margin:
            return False
    return True


def write_backdrop():
    inner = '''  <defs>
    <radialGradient id="cool-sky" cx="300" cy="170" r="540" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#5B7BFF" stop-opacity="0.22"/>
      <stop offset="1" stop-color="#5B7BFF" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="warm-bloom" cx="%d" cy="%d" r="430" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="#FF7A2E" stop-opacity="0.36"/>
      <stop offset="0.45" stop-color="#E8344A" stop-opacity="0.15"/>
      <stop offset="1" stop-color="#3A1E5C" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect id="cool-sky-wash" width="1024" height="1024" fill="url(#cool-sky)"/>
  <rect id="warm-bloom-wash" width="1024" height="1024" fill="url(#warm-bloom)"/>
''' % (CX, CY)
    svg("01-backdrop.svg", "01 backdrop: cool sky wash from the upper left and the warm bloom the loop casts on the night tile.", inner)

    rnd = random.Random(11)
    stars = '  <g id="stars" fill="#FFFFFF">\n'
    count = 0
    while count < 70:
        x, y = rnd.uniform(70, 954), rnd.uniform(70, 954)
        if superellipse_norm(x, y) > 0.86 or not ring_clear(x, y, 40):
            continue
        if math.hypot(x - CX, y - CY) < 260:    # keep the inside of the ring calm
            continue
        r = rnd.choice([1.6, 2.0, 2.0, 2.4, 3.0])
        o = rnd.uniform(0.12, 0.34)
        stars += '    <circle cx="%d" cy="%d" r="%s" opacity="%.2f"/>\n' % (x, y, r, o)
        count += 1
    stars += '  </g>\n'
    svg("01b-stars.svg", "01b stars: a faint grain of vector specks, kept off the loop so the glass refraction never smears them.", stars)


# ============================================================== 02 prism spill
def write_spill():
    """Light leaving the glass at the lower right splits into a first-order
    spectral fan, with a fainter, wider second order further out, like a grating."""
    u0 = 0.665                   # lower-right arc, about half past four
    ox, oy = off_pt(u0, width(u0) / 2 - 34)   # emerges from under the glass
    a0 = math.radians(56)        # first order: down and to the right, fading well inside the tile
    L1, L2 = 190, 225
    spread1 = math.radians(4.0)
    a2 = a0 + math.radians(23)   # second order deviates further from the undeviated ray
    spread2 = math.radians(6.6)

    def fan(prefix, a_mid, spread, L, peak, mid):
        defs, body, corners = "", "", []
        ex, ey = ox + L * math.cos(a_mid), oy + L * math.sin(a_mid)
        for i, col in enumerate(SPECTRUM):
            gid = "%s-%d" % (prefix, i + 1)
            defs += ('    <linearGradient id="%s" gradientUnits="userSpaceOnUse" x1="%d" y1="%d" x2="%d" y2="%d">'
                     '<stop offset="0" stop-color="%s" stop-opacity="0"/>'
                     '<stop offset="%.2f" stop-color="%s" stop-opacity="%.2f"/>'
                     '<stop offset="0.62" stop-color="%s" stop-opacity="%.2f"/>'
                     '<stop offset="1" stop-color="%s" stop-opacity="0"/></linearGradient>\n'
                     % (gid, ox, oy, ex, ey, col, mid, col, peak, col, peak * 0.35, col))
            a1 = a_mid + spread * (i - 3.5)
            a2_ = a1 + spread
            p1 = (ox + L * math.cos(a1), oy + L * math.sin(a1))
            p2 = (ox + L * math.cos(a2_), oy + L * math.sin(a2_))
            corners += [(ox + 0.75 * (x - ox), oy + 0.75 * (y - oy)) for x, y in (p1, p2)]
            body += '    <path d="M%s %s L%s %s L%s %s Z" fill="url(#%s)"/>\n' % (
                f(ox), f(oy), f(p1[0]), f(p1[1]), f(p2[0]), f(p2[1]), gid)
        return defs, body, corners

    d1, b1, c1 = fan("order1", a0, spread1, L1, 1.0, 0.2)
    d2, b2, c2 = fan("order2", a2, spread2, L2, 0.36, 0.3)
    worst = max(superellipse_norm(x, y) for x, y in c1 + c2)
    inner = ("  <defs>\n" + d1 + d2 + "  </defs>\n"
             '  <g id="first-order" opacity="0.9">\n' + b1 + "  </g>\n"
             '  <g id="second-order" opacity="0.9">\n' + b2 + "  </g>\n")
    svg("02-prism-spill.svg", "02 prism spill: first-order spectral fan below the lower-right arc, plus a fainter, wider second order (grating signature). Blended plus-lighter.", inner)
    return worst


# ============================================================== 03 waveform
BARS = [0.36, 0.66, 1.00, 0.58, 0.82, 0.42]   # lift, rise, stress, dip, second stress, trail off
BAR_W, BAR_GAP, BAR_HMAX = 46, 28, 320


def bar_rects():
    total = len(BARS) * BAR_W + (len(BARS) - 1) * BAR_GAP
    x0 = CX - total / 2
    return [(x0 + i * (BAR_W + BAR_GAP), CY - BAR_HMAX * h / 2, BAR_W, BAR_HMAX * h) for i, h in enumerate(BARS)]


def write_waveform():
    inner = '''  <defs>
    <linearGradient id="frost" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#FFFFFF" stop-opacity="0.96"/>
      <stop offset="1" stop-color="#FFE0C2" stop-opacity="0.84"/>
    </linearGradient>
  </defs>
  <g id="bars" fill="url(#frost)">
'''
    for i, (x, y, w, h) in enumerate(bar_rects()):
        inner += '    <rect id="bar-%d" x="%s" y="%s" width="%s" height="%s" rx="%s"/>\n' % (i + 1, f(x), f(y), w, f(h), f(w / 2))
    inner += "  </g>\n"
    svg("03-waveform.svg", "03 waveform: six rounded voice bars, a short spoken phrase. Frosted glass in Icon Composer.", inner)

    # lateral chromatic aberration: red spills off the left edge, cyan off the right
    defs, body = "", ""
    for i, (x, y, w, h) in enumerate(bar_rects()):
        for nm, col in (("red", "#FF2D55"), ("cyan", "#2EC5FF")):
            defs += ('    <linearGradient id="%s-%d" gradientUnits="userSpaceOnUse" x1="0" y1="%d" x2="0" y2="%d">'
                     '<stop offset="0" stop-color="%s" stop-opacity="0"/><stop offset="0.5" stop-color="%s" stop-opacity="1"/>'
                     '<stop offset="1" stop-color="%s" stop-opacity="0"/></linearGradient>\n' % (nm, i + 1, y, y + h, col, col, col))
        body += '    <rect x="%s" y="%s" width="7" height="%s" rx="3.5" fill="url(#red-%d)"/>\n' % (f(x - 5), f(y + 4), f(h - 8), i + 1)
        body += '    <rect x="%s" y="%s" width="7" height="%s" rx="3.5" fill="url(#cyan-%d)"/>\n' % (f(x + w - 2), f(y + 4), f(h - 8), i + 1)
    svg("04-waveform-fringes.svg", "04 waveform fringes: lateral chromatic aberration on the frosted bars (red left, cyan right). Blended plus-lighter.",
        "  <defs>\n" + defs + "  </defs>\n  <g id=\"bar-fringes\">\n" + body + "  </g>\n")


# ============================================================== 05 loop
def write_loop():
    bounds = [k / SEGS for k in range(SEGS + 1)]
    defs, body = "", ""
    for k in range(SEGS):
        u1, u2 = bounds[k], bounds[k + 1]
        lo = max(0.0, u1 - 0.004)            # overlap the previous piece to hide seams
        a, b = pt(u1), pt(u2)
        gid = "trail-%02d" % (k + 1)
        defs += ('    <linearGradient id="%s" gradientUnits="userSpaceOnUse" x1="%s" y1="%s" x2="%s" y2="%s">'
                 '<stop offset="0" stop-color="%s"/><stop offset="1" stop-color="%s"/></linearGradient>\n'
                 % (gid, f(a[0]), f(a[1]), f(b[0]), f(b[1]), hexc(loop_colour(u1)), hexc(loop_colour(u2))))
        body += '    <path id="stroke-%02d" fill="url(#%s)" d="%s"/>\n' % (
            k + 1, gid, outline(lo, u2, cap_start=(k == 0), cap_end=(k == SEGS - 1)))
    spine = spline([pt(u) for u in us_between(0, 1, 1 / 48)])
    inner = ("  <defs>\n" + defs +
             '    <path id="spine" fill="none" stroke="#000" d="%s"/>\n' % spine +
             "  </defs>\n  <g id=\"marker-stroke\">\n" + body + "  </g>\n")
    svg("05-loop.svg", "05 loop: the circling marker stroke as %d filled pieces of one variable-width outline, "
        "red where the pen lands (inside the ring) to amber where it lifts off over the start. "
        "#spine in defs is the clean centre-line for re-drawing." % SEGS, inner)


# ============================================================== 06 loop optics
def hsv(h, s=1.0, v=1.0):
    h %= 1.0
    i = int(h * 6); fr = h * 6 - i
    p, q, t = v * (1 - s), v * (1 - s * fr), v * (1 - s * (1 - fr))
    r, g, b = [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][i % 6]
    return "#%02X%02X%02X" % (round(r * 255), round(g * 255), round(b * 255))


def bell(x):
    return math.sin(math.pi * max(0.0, min(1.0, x))) ** 1.5


GID = [0]


def ribbon(u1, u2, edge, delta, colours, sw, peak):
    """A stroke that follows the loop at (edge * half-width + delta) from the
    centre-line, swelling in and out along its length via a chord gradient."""
    GID[0] += 1
    gid = "opt-%02d" % GID[0]
    off = lambda u: edge * width(u) / 2 + delta
    us = us_between(u1, u2, 1 / 160)
    pts = [off_pt(u, off(u)) for u in us]
    (x1, y1), (x2, y2) = pts[0], pts[-1]
    cols = [colours] if isinstance(colours, str) else colours
    g = '    <linearGradient id="%s" gradientUnits="userSpaceOnUse" x1="%d" y1="%d" x2="%d" y2="%d">' % (gid, x1, y1, x2, y2)
    K = 14
    for k in range(K + 1):
        x = k / K
        c = cols[min(len(cols) - 1, int(x * len(cols)))]
        g += '<stop offset="%.3f" stop-color="%s" stop-opacity="%.2f"/>' % (x, c, peak * bell(x))
    g += "</linearGradient>\n"
    return g, '    <path d="%s" stroke="url(#%s)" stroke-width="%s"/>\n' % (spline(pts), gid, sw)


def write_optics():
    defs, body = "", ""
    # chromatic dispersion: red bends least so it rides outermost, violet innermost
    body += '  <g id="dispersion-fringes" fill="none" stroke-linecap="round">\n'
    for col, delta in (("#FF1E3C", 8.5), ("#FFB21A", 4.0), ("#2DFF8A", 0.0)):
        d, b = ribbon(0.13, 0.52, 1, delta, col, 4.5, 0.95); defs += d; body += b
    for col, delta in (("#3A5BFF", -8.5), ("#2DE6FF", -4.0), ("#C04BFF", 0.0)):
        d, b = ribbon(0.20, 0.47, -1, delta, col, 4.0, 0.85); defs += d; body += b
    body += "  </g>\n"
    # tube highlight: the glass marker catching a key light from the upper left
    body += '  <g id="tube-highlight" fill="none" stroke-linecap="round">\n'
    for args in ((0.17, 0.50, 0, -13, "#FFE9CC", 12, 0.36), (0.22, 0.44, 0, -15, "#FFFFFF", 4.5, 0.7)):
        u1, u2, edge, delta, col, sw, pk = args
        d, b = ribbon(u1, u2, edge, -delta, col, sw, pk); defs += d; body += b
    body += "  </g>\n"
    # grating sheen on the darker inner edge of the lower-right arc: narrow, saturated orders
    body += '  <g id="grating-sheen" fill="none" stroke-linecap="round">\n'
    spec = [hsv(0.95 - 0.80 * k / 11, 1.0) for k in range(12)]
    d, b = ribbon(0.55, 0.83, -1, -5, spec, 8, 1.0); defs += d; body += b
    d, b = ribbon(0.59, 0.80, -1, -16, spec, 4, 0.5); defs += d; body += b
    body += "  </g>\n"
    svg("06-loop-optics.svg", "06 loop optics: chromatic dispersion fringes on the loop's edges, a glass tube highlight, "
        "and grating-sheen spectral orders on the inner lower-right edge. Blended plus-lighter.",
        "  <defs>\n" + defs + "  </defs>\n" + body)


def write_glint():
    gx, gy = CROSS[3]
    inner = '  <defs>\n'
    inner += ('    <radialGradient id="bloom" cx="0" cy="0" r="104" gradientUnits="userSpaceOnUse">'
              '<stop offset="0" stop-color="#FFFFFF" stop-opacity="0.9"/>'
              '<stop offset="0.2" stop-color="#FFD9A0" stop-opacity="0.45"/>'
              '<stop offset="0.55" stop-color="#FF7A3D" stop-opacity="0.12"/>'
              '<stop offset="1" stop-color="#FF7A3D" stop-opacity="0"/></radialGradient>\n')
    inner += '  </defs>\n'
    inner += '  <g id="crossing-glint" transform="translate(%s %s)">\n' % (f(gx), f(gy))
    inner += '    <circle id="bloom-disc" r="104" fill="url(#bloom)"/>\n'
    # asymmetric spectral streak: each wavelength a slim diamond, fanned like a grating's orders
    inner += '    <g id="spectral-streak">\n'
    for k, col in enumerate(SPECTRUM):
        ang = math.radians(-26 + (k - 3) * 2.4)
        ca, sa = math.cos(ang), math.sin(ang)
        for sgn in (1, -1):
            L = (200 if sgn > 0 else 140) - abs(k - 3) * 13
            w = 5.5
            tip = (sgn * L * ca, sgn * L * sa)
            side = (-sa * w, ca * w)
            inner += '      <path d="M%s %s L%s %s L%s %s Z" fill="%s" opacity="0.75"/>\n' % (
                f(side[0]), f(side[1]), f(tip[0]), f(tip[1]), f(-side[0]), f(-side[1]), col)
    inner += '    </g>\n    <g id="white-core" fill="#FFFFFF">\n'
    for ang, L, w in ((-26, 140, 7), (64, 84, 5.5)):
        a = math.radians(ang)
        ca, sa = math.cos(a), math.sin(a)
        inner += '      <path d="M%s %s L%s %s L%s %s L%s %s Z"/>\n' % (
            f(-L * ca), f(-L * sa), f(-sa * w), f(ca * w), f(L * ca), f(L * sa), f(sa * w), f(-ca * w))
    inner += '      <circle r="10"/>\n    </g>\n  </g>\n'
    svg("07-crossing-glint.svg", "07 crossing glint: where the amber tail rides over the red pen-down. Radial bloom, "
        "white four-point core and an asymmetric spectral streak. Position computed by gen.py. Blended plus-lighter.", inner)


# ============================================================== icon.json
def P3(r, g, b, a=1.0):
    return "display-p3:%.5f,%.5f,%.5f,%.5f" % (r, g, b, a)


def write_json():
    none_shadow = {"kind": "none", "opacity": 0}
    no_trans = {"enabled": False, "value": 0}
    doc = {
        "fill-specializations": [
            {"value": {"linear-gradient": [P3(0.12, 0.15, 0.30), P3(0.03, 0.04, 0.10)],
                       "orientation": {"start": {"x": 0.5, "y": 0.0}, "stop": {"x": 0.5, "y": 1.0}}}},
            {"appearance": "dark",
             "value": {"linear-gradient": [P3(0.07, 0.085, 0.19), P3(0.015, 0.02, 0.055)],
                       "orientation": {"start": {"x": 0.5, "y": 0.0}, "stop": {"x": 0.5, "y": 1.0}}}},
        ],
        "groups": [
            {
                "name": "Loop",
                "layers": [
                    {"image-name": "07-crossing-glint.svg", "name": "crossing glint", "blend-mode": "plus-lighter", "glass": False,
                     "opacity-specializations": [{"value": 1.0}, {"appearance": "tinted", "value": 0.55}]},
                    {"image-name": "06-loop-optics.svg", "name": "loop optics", "blend-mode": "plus-lighter", "glass": False,
                     "opacity-specializations": [{"value": 1.0}, {"appearance": "tinted", "value": 0.35}]},
                    {"image-name": "05-loop.svg", "name": "loop", "glass": True},
                ],
                "shadow": {"kind": "layer-color", "opacity": 0.6},
                "translucency": {"enabled": True, "value": 0.15},
                "specular": True,
                "refractivity": True,
                "refractivity-strength": 0.5,
                "refractivity-depth": 0.5,
            },
            {
                "name": "Waveform",
                "layers": [
                    {"image-name": "04-waveform-fringes.svg", "name": "waveform fringes", "blend-mode": "plus-lighter", "glass": False,
                     "hidden-specializations": [{"value": False}, {"appearance": "tinted", "value": True}]},
                    {"image-name": "03-waveform.svg", "name": "waveform", "glass": True,
                     "fill-specializations": [{"appearance": "tinted", "value": {"solid": "gray:1.00000,1.00000"}}]},
                ],
                "shadow": {"kind": "neutral", "opacity": 0.5},
                "translucency": {"enabled": True, "value": 0.5},
                "specular": True,
                "blur-material": 0.6,
                "lighting": "individual",
            },
            {
                "name": "Prism spill",
                "layers": [
                    {"image-name": "02-prism-spill.svg", "name": "prism spill", "blend-mode": "plus-lighter", "glass": False,
                     "hidden-specializations": [{"value": False}, {"appearance": "tinted", "value": True}]},
                ],
                "shadow": none_shadow, "specular": False, "translucency": no_trans,
            },
            {
                "name": "Backdrop",
                "layers": [
                    {"image-name": "01b-stars.svg", "name": "stars", "glass": False,
                     "opacity-specializations": [{"value": 1.0}, {"appearance": "tinted", "value": 0.3}]},
                    {"image-name": "01-backdrop.svg", "name": "backdrop", "glass": False},
                ],
                "shadow": none_shadow, "specular": False, "translucency": no_trans,
            },
        ],
        "supported-platforms": {"squares": "shared"},
    }
    with open(os.path.join(ICON, "icon.json"), "w") as fh:
        json.dump(doc, fh, indent=2)
        fh.write("\n")


if __name__ == "__main__":
    for old in os.listdir(ASSETS):
        os.remove(os.path.join(ASSETS, old))
    write_backdrop()
    worst = write_spill()
    write_waveform()
    write_loop()
    write_optics()
    write_glint()
    write_json()
    print("crossing: dist %.1f at u=%.3f/%.3f point (%.0f, %.0f)" % (CROSS[0], CROSS[1], CROSS[2], *CROSS[3]))
    print("spill norm where it is still visible (75%% of length): %.3f (keep < 0.85)" % worst)
