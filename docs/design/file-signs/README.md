# The signs of files: every version drawn

Kept so that any of them can come back (the person's wish, 23 December 2026). `N.png` is the sheet, `N.swift` the whole
`Sources/GenACGT/UI/FileSign.swift` that drew it: to return to one, copy it over that file and run `./build.sh`, which draws
Finder's icons from it too.

| Version | What it says |
|---|---|
| 1 | The first try: reads as bars, the reference as a line, one variant on a VCF. |
| 2 | VCF as variants standing on the line, BED as regions on it. |
| 3 | gVCF, genotypes, and FASTA told apart; approved by the person ("excellent"), all but the logic of the family below. |
| 4 | One pile of reads, as fat as the file is: SAM the fattest, BAM leaner, CRAM pressed flat; FASTQ the tracks they are made of. |
| 5 | **In the app.** The smaller the file, the less colour: every read of a SAM, three of a BAM, two of a CRAM, one base of a VCF, none of an index. |
| 6 | The sheet of sizes in a list beside 37, 38, and T2T. In the app: the last column, 11 points for a tall sign, 13 for a flat one (the drawing is version 5's; `6.swift` drew the sheet). |

A sheet from the sources:

    swiftc -O -parse-as-library tools/file_signs.swift docs/design/file-signs/5.swift -o /tmp/signs
    /tmp/signs signs <folder> BundledResources/fonts
    swiftc docs/design/file-signs/sheet.swift -o /tmp/sheet && /tmp/sheet <folder> sheet.png
