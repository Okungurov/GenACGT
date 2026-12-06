#!/usr/bin/env python3
"""Writes the app icon's layers, Icon/AppIcon.icon/Assets/*.svg, from one geometry.

The icon is four DNA base pairs, one above the other: the left column reads A, C, G, T from the top (the name),
the right its complement T, G, C, A. Each base is its letter in the genome browsers' colours
(A green, C blue, G orange, T red: Palette.nucleotide) in a circle of the same colour, joined to its partner by a
bond half one colour, half the other. No rails (the backbones) since 5 December 2026, the person's choice: the pairs
are larger in their room and say DNA by themselves. The icon has no background of its own
(icon.json fill none): macOS gives it its plate, white in light mode, black in dark, glass in Clear.

The letters are drawn here as strokes (no font's outlines are used, so no font licence is involved).
The Dock's sequencing animation (Sources/GenACGT/DockReader.swift, Kit DockReading) cuts the pairs out of
macOS's rendering of this icon by these places and moves them: keep ROWS, PITCH, LEFT, RIGHT, and RADIUS in step
with DockReading.Geometry.

Usage: python3 tools/icon_layers.py      (then ./build.sh, tools/icon_review.sh to look at it)
"""
import math
import os

CANVAS = 1024
PITCH = 196
ROWS = [CANVAS / 2 + (i - 1.5) * PITCH for i in range(4)]  # 218, 414, 610, 806
LEFT, RIGHT = 366, 658          # the two strands' bases, x
RADIUS = 83                     # a base's circle
BOND = 27                       # a bond's thickness
CAP = 125                       # a letter's height
STROKE = 29                     # a letter's stroke
K = CAP / 112                   # the letters' shapes were drawn 112 tall: their other measures scale with them

PAIRS = [("A", "T"), ("C", "G"), ("G", "C"), ("T", "A")]
# macOS's system colours (light): systemGreen, systemBlue, systemOrange, systemRed.
COLOUR = {"A": "#28CD41", "C": "#007AFF", "G": "#FF9500", "T": "#FF3B30"}
CIRCLE_OPACITY = 0.18

here = os.path.dirname(os.path.abspath(__file__))
assets = os.path.join(os.path.dirname(here), "Icon", "AppIcon.icon", "Assets")


def svg(body, defs=""):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{CANVAS}" height="{CANVAS}" '
            f'viewBox="0 0 {CANVAS} {CANVAS}">' + (f"<defs>{defs}</defs>" if defs else "") + body + "</svg>\n")


def f(x):
    return f"{x:.1f}".rstrip("0").rstrip(".")


def letter(ch, cx, cy):
    """One letter as stroked paths, centred on (cx, cy), CAP tall."""
    top, base = cy - CAP / 2, cy + CAP / 2
    style = f'fill="none" stroke="{COLOUR[ch]}" stroke-width="{STROKE}"'
    if ch == "A":
        # Legs run past the baseline and the apex's miter past the cap line; the clip cuts both flat (Helvetica's flat apex).
        apex_y, spread = cy - 40 * K, 50 * K
        foot_y = cy + 70 * K
        slope = spread / (foot_y - apex_y)
        bar_y = cy + 18 * K
        bar = slope * (bar_y - apex_y)
        cid = f"clipA{int(cx)}{int(cy)}"
        clip = f'<clipPath id="{cid}"><rect x="{f(cx - 80 * K)}" y="{f(top)}" width="{f(160 * K)}" height="{CAP}"/></clipPath>'
        body = (f'<g clip-path="url(#{cid})"><path {style} stroke-linejoin="miter" stroke-miterlimit="10" '
                f'd="M{f(cx - spread)} {f(foot_y)} L{f(cx)} {f(apex_y)} L{f(cx + spread)} {f(foot_y)}"/>'
                f'<path {style} d="M{f(cx - bar)} {f(bar_y)} H{f(cx + bar)}"/></g>')
        return clip, body
    if ch in "CG":
        r = (CAP - STROKE) / 2 + 2 * K   # round letters overshoot the cap line a little
        rx = r * 0.96
        a0 = math.radians(-42)
        x0, y0 = cx + rx * math.cos(a0), cy + r * math.sin(a0)
        if ch == "C":
            a1 = math.radians(42)
            x1, y1 = cx + rx * math.cos(a1), cy + r * math.sin(a1)
            d = f"M{f(x0)} {f(y0)} A{f(rx)} {f(r)} 0 1 0 {f(x1)} {f(y1)}"
        else:
            # From the upper right round the left to the right middle, then the bar in to the centre.
            d = f"M{f(x0)} {f(y0)} A{f(rx)} {f(r)} 0 1 0 {f(cx + rx)} {f(cy + 2 * K)} V{f(cy + 2 * K)} H{f(cx + 4 * K)}"
        return "", f'<path {style} stroke-linejoin="miter" d="{d}"/>'
    if ch == "T":
        bar_y = top + STROKE / 2
        return "", (f'<path {style} d="M{f(cx - 50 * K)} {f(bar_y)} H{f(cx + 50 * K)}"/>'
                    f'<path {style} d="M{f(cx)} {f(bar_y)} V{f(base)}"/>')
    raise ValueError(ch)


def bond(x0, x1, y, colour):
    return (f'<path d="M{f(x0)} {f(y)} H{f(x1)}" stroke="{colour}" stroke-width="{BOND}" '
            f'stroke-linecap="butt" fill="none"/>')


def main():
    letters_defs, letters_body, circles, bonds = "", "", "", ""
    for (left, right), y in zip(PAIRS, ROWS):
        for ch, x in ((left, LEFT), (right, RIGHT)):
            clip, body = letter(ch, x, y)
            letters_defs += clip
            letters_body += body
            circles += f'<circle cx="{f(x)}" cy="{f(y)}" r="{RADIUS}" fill="{COLOUR[ch]}" fill-opacity="{CIRCLE_OPACITY}"/>'
        mid = (LEFT + RIGHT) / 2
        # Base to the middle, the middle to the partner: each half its base's colour.
        bonds += bond(LEFT + RADIUS, mid, y, COLOUR[left])
        bonds += bond(mid, RIGHT - RADIUS, y, COLOUR[right])
    os.makedirs(assets, exist_ok=True)
    layers = (("letters.svg", svg(letters_body, letters_defs)), ("circles.svg", svg(circles)), ("bonds.svg", svg(bonds)))
    for name, text in layers:
        with open(os.path.join(assets, name), "w") as out:
            out.write(text)
    print("wrote", ", ".join(name for name, _ in layers), "in", assets)


if __name__ == "__main__":
    main()
