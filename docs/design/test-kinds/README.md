# The kinds of test: WGS, lpWGS, Chip, Big Y, Capture

Four ideas drawn on 23 December 2026, kept so that any of them can come back. Before, the kinds were coloured words (purple, paler
purple with a small flask, brown, teal, indigo): beside the new signs of files, whose colours are the bases', that second palette
read as noise. In all four the word takes the text's own colour and only the sign has colour.

- A, depth: columns on the reference, as high as the genome was read.
- B, chromosomes: which of them, and how much.
- C, things: a helix, a thin helix, a chip, the Y, a magnet.
- D, the genome as a ring: the person's choice, `TestSign` in `Sources/GenACGT/UI/Mark.swift`. The genome is the whole ring, low pass
  the same ring thin, a chip a ring of dots, a Y test one piece in its reference's colour, a capture three pieces.

Added in the app: a genome the lab cut the Y or MT out of is the genome's ring with the Y's piece gone. A mixed sample keeps the
warning's sign.

The sheets from the source (the first argument is the repository, for its font):

    mkdir -p /tmp/kinds && cp docs/design/test-kinds/sheet.swift /tmp/kinds/main.swift
    swiftc /tmp/kinds/main.swift Sources/GenACGT/UI/FileSign.swift -o /tmp/kinds/kinds
    /tmp/kinds/kinds . docs/design/test-kinds
