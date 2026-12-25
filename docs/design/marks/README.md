# The marks: haplogroup, export, Y, mtDNA, Make, Source

Three sets drawn on 23 December 2026, kept so that any of them can come back. The person chose haplogroup 2, export 1, Y 1, and
mtDNA 1: these are in `Sources/GenACGT/UI/Mark.swift`. The others are in `Marks.swift` here, on the same grid of 16 by 16: to
take one, copy its case over.

The tiles of Make say what comes out, not what to do ("FASTQ", not "Make FASTQ…"): the section's title says Make already. When
CRAM becomes what a build makes, the BAM tile takes the CRAM's sign and word.

Make and Source (the same day; "the hammer is plainly superfluous", "adapt the Finder to our style"): three of each, `make-source-*.png`.
Make 1 (a read put into its place on the reference) and folder 3 (a window that smiles) are in the app; the person had meant 3
when folder 1 went in for an hour. Folder 3 is near Apple's Finder icon: looked at once more before the public release
(23 December 2026), and the line down its middle, Apple's own nose, went: the person chose the window with two eyes and a smile. The next night
the person gave the face a small nose of its own, a grey corner between the eyes (`finder-nose.png`, 3 of five).

The sheets from the sources (the second one from `sheet-make-source.swift`, the same way):

    mkdir -p /tmp/marks && cp docs/design/marks/sheet.swift /tmp/marks/main.swift
    swiftc /tmp/marks/main.swift docs/design/marks/Marks.swift Sources/GenACGT/UI/FileSign.swift -o /tmp/marks/marks
    /tmp/marks/marks <folder>
