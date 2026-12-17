#!/usr/bin/env python3
"""Menu bar template glyphs for Show & Tell (18x18 pt, black on transparent).
The same hand-drawn circling stroke as the app icon, simplified for 18 pt."""
import math, os

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "MenuBar")
os.makedirs(OUT, exist_ok=True)
CX, CY, RX, RY = 9.0, 9.25, 6.5, 6.0
TILT = math.radians(-9)
T0, SWEEP = math.radians(30), math.radians(360 + 62)
SW = 1.5


def smooth(x):
    x = max(0.0, min(1.0, x)); return x * x * (3 - 2 * x)


def pt(u):
    t = T0 + SWEEP * u
    s = 1 - 0.30 * (1 - smooth(u / 0.24)) + 0.13 * smooth((u - 0.86) / 0.14)
    x, y = RX * s * math.cos(t), -RY * s * math.sin(t)
    return CX + x * math.cos(TILT) - y * math.sin(TILT), CY + x * math.sin(TILT) + y * math.cos(TILT)


def f(v):
    return ("%.2f" % v).rstrip("0").rstrip(".")


def loop_d(u1=0.0, u2=1.0, n=28):
    pts = [pt(u1 + (u2 - u1) * i / n) for i in range(n + 1)]
    d = "M%s %s" % (f(pts[0][0]), f(pts[0][1]))
    for i in range(n):
        p0 = pts[max(i - 1, 0)]; p1 = pts[i]; p2 = pts[i + 1]; p3 = pts[min(i + 2, n)]
        c1 = (p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6)
        c2 = (p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6)
        d += " C%s %s %s %s %s %s" % tuple(f(v) for v in (*c1, *c2, *p2))
    return d


def write(name, comment, inner):
    with open(os.path.join(OUT, name), "w") as fh:
        fh.write('<?xml version="1.0" encoding="UTF-8"?>\n<!-- %s -->\n'
                 '<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 18 18">\n%s</svg>\n' % (comment, inner))


STROKE = 'fill="none" stroke="#000000" stroke-width="%s" stroke-linecap="round" stroke-linejoin="round"' % SW
bars = [(-2.5, 2.2), (-0.3, 4.2), (1.9, 2.6)]   # three-bar voice mark
bar_d = " ".join("M%s %s V%s" % (f(CX + x), f(CY + 0.35 - h / 2), f(CY + 0.35 + h / 2)) for x, h in bars)

write("idle.svg", "Show & Tell menu bar, idle: the circling stroke around a three-bar voice mark. Template image.",
      '  <path id="loop" %s d="%s"/>\n  <path id="voice" fill="none" stroke="#000000" stroke-width="1.3" stroke-linecap="round" d="%s"/>\n' % (STROKE, loop_d(), bar_d))
write("idle-dot.svg", "Show & Tell menu bar, idle (alternative): the circling stroke with a dot. Template image.",
      '  <path id="loop" %s d="%s"/>\n  <circle id="dot" cx="%s" cy="%s" r="1.6"/>\n' % (STROKE, loop_d(), f(CX - 0.3), f(CY + 0.35)))
write("recording.svg", "Show & Tell menu bar, recording: the circling stroke with a filled centre (tint red in code). Template image.",
      '  <path id="loop" %s d="%s"/>\n  <circle id="record" cx="%s" cy="%s" r="3.0"/>\n' % (STROKE, loop_d(), f(CX - 0.3), f(CY + 0.35)))
write("sending.svg", "Show & Tell menu bar, sending: the stroke only part-drawn, an open arc reading as progress, with the voice dot. "
      "Animate by sweeping the arc's end (strokeEnd) in code. Template image.",
      '  <path id="loop-progress" %s d="%s"/>\n  <circle id="dot" cx="%s" cy="%s" r="1.4"/>\n' % (STROKE, loop_d(0.0, 0.62, 18), f(CX), f(CY)))
