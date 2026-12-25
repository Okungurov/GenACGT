#!/usr/bin/env python3
"""Makes GenACGT's running text faces out of Jost's variable font: BundledResources/fonts/JostGenACGT-*.ttf.

  python3 -m venv venv && venv/bin/pip install fonttools==4.60.1
  venv/bin/python tools/make_jost.py Jost[wght].ttf BundledResources/fonts

Jost[wght].ttf: https://github.com/google/fonts/tree/main/ofl/jost (SIL Open Font License 1.1, no reserved font name, so a
changed font may be passed on under the same licence; it takes a name of its own here, "Jost GenACGT").

The letters stay as they are. Only the line's height changes. Jost's own line (ascent 1.070, descent 0.375 of the size)
is 25 to 33% higher than the system font's: body 20 pt against 16, and every window that follows its text grew with it.
The first cut (0.90 and 0.23) gave the system's line height, but Jost's letters reach further (from -0.23 to 0.79), so the
white between two lines was 1.7 pt against the system's 4.0 and the text looked dirty, bold most of all (the person,
23 December 2026). With 1.00 and 0.32 the white is the system's, 3.7 pt; a line is 2 pt higher, and of the windows only
Settings grew, by 4 to 6%. The gap of 0.06 keeps macOS from adding a fifth of the line of its own, as it does for a font
with no gap. Asked one point larger than the system font (Font.own), each text style is as wide as the system's within 3%
(Tests/GenACGTKitTests/BrandFontTests.swift).
"""
import sys
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

ASCENT, DESCENT, GAP = 1.00, 0.32, 0.06
FAMILY = "Jost GenACGT"
# Two are enough: Regular for every text, Medium for headings, verdicts, and coloured tags (Font.strong). SemiBold and Bold
# are heavier than the system font's and looked dirty at text sizes.
STYLES = {400: "Regular", 500: "Medium"}

source, out = sys.argv[1], sys.argv[2]
for weight, style in STYLES.items():
    font = instancer.instantiateVariableFont(TTFont(source), {"wght": weight})
    em = font["head"].unitsPerEm
    ascent, descent, gap = round(ASCENT * em), -round(DESCENT * em), round(GAP * em)
    hhea, os2 = font["hhea"], font["OS/2"]
    hhea.ascent, hhea.descent, hhea.lineGap = ascent, descent, gap
    os2.sTypoAscender, os2.sTypoDescender, os2.sTypoLineGap = ascent, descent, gap
    os2.usWeightClass = weight
    # The old family names (IDs 1 and 2) know only Regular, Italic, Bold: Medium gets a family of its own there.
    basic = style == "Regular"
    os2.fsSelection = (os2.fsSelection & ~0b1100001) | (0x40 if basic else 0)
    font["head"].macStyle = 0
    names = font["name"]
    for number in (1, 2, 3, 4, 6, 16, 17, 21, 22, 25):
        names.removeNames(nameID=number)
    for number, value in {
        1: FAMILY if basic else f"{FAMILY} {style}", 2: style if basic else "Regular",
        3: f"JostGenACGT-{style};line metrics", 4: f"{FAMILY} {style}", 6: f"JostGenACGT-{style}",
        16: FAMILY, 17: style,
    }.items():
        names.setName(value, number, 3, 1, 0x409)
        names.setName(value, number, 1, 0, 0)
    if "STAT" in font:
        del font["STAT"]
    font.save(f"{out}/JostGenACGT-{style}.ttf")
