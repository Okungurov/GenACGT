# Why GenACGT aligns with minibwa, not bwa mem

*From 26.5 (25 December 2026) bwa mem's alignment comes from **bwa-mem4** (Benjamin Demaille, Rust, MIT), several times as fast as
bwa itself; bwa is no longer in the app. The figures below were measured with bwa; for the reads' places they hold for bwa-mem4 too
(docs/TOOLS.md, bwa-mem4), its times do not.*

GenACGT builds GRCh38 with **minibwa** (Heng Li, 2026), the successor of bwa mem by the same author, and, from 26.5, T2T
with bwa-mem4. The other one can be chosen in Build CRAM with ⌥ held, for that build. The haplogroup data (the file for YFull) (Y and the mitochondrion on T2T) is
aligned with bwa-mem4 from the reads minibwa picks.

The short answer: **minibwa reads a genome as well as bwa mem, in a third of the time.** Every figure below was measured
with GenACGT's own commands on a MacBook Pro with an M5 Pro (24 GB), Temp on the internal SSD. The scripts are in
`tools/validate/`, the full tables in `docs/VALIDATION.md` and `docs/CANDIDATES.md`.

## Speed

| Genome | minibwa | bwa mem |
|---|---:|---:|
| HG002 (GIAB), 30x, aligned to GRCh37 | 61 min | 2 h 57 min |
| HG002, 30x, aligned to T2T | 80 min | 4 h 25 min |
| A 30x Nebula kit (MGI), whole build to GRCh38 | 1 h 34 min | 3 h 52 min |
| 7 million pairs of chromosome 20, T2T, 17 threads | 43 s | 325 s |

minibwa also needs a third of the processor time (12.9 CPU hours against 55.9 on the Nebula kit), so the Mac stays cooler and
a laptop's battery lasts longer.

## Quality

Against the truth set of HG002 (GIAB v4.2.1, confident regions, chromosomes 1–22), called the same way after either aligner:

| | minibwa | bwa mem |
|---|---:|---:|
| SNV precision / recall | 99.45% / 99.13% | 99.36% / 99.25% |
| Indel precision / recall | 94.81% / 92.76% | 95.02% / 92.96% |
| Hard medical genes (CMRG, 273 genes), SNV precision / recall | 95.47% / 93.25% | 94.90% / 93.58% |
| Hard medical genes, indel precision / recall | 88.42% / 79.06% | 87.83% / 78.85% |

bwa mem finds about 0.1% more SNVs and makes a few more false calls; minibwa is a little more precise. In the hard medical
genes both miss about 7% of SNVs and 21% of indels: that limit is short reads and the pileup caller, not the aligner.

On T2T, for genealogy: of YFull's 400,668 Y markers placed on T2T, both aligners read the same ones to within 61 markers
(399,425 against 399,486 read by 4 reads or more at MAPQ 20+), and neither calls a false variant at a marker.

## MGI reads (DNBSEQ)

minibwa was checked on MGI kits too. On Person C (Sequencing.com, 27.5x) a whole build with minibwa loses 0.158% of the reads at
MAPQ 20+ against bwa mem and leaves 28 Y markers under 4 reads; YSEQ's 50x kit 0.166% and 134. Person C's 28 markers were read
in his bwa mem build: every one ancestral, none on his branch, so his Y haplogroup stands. This is why the file for YFull is
still made with bwa mem (from minibwa's picked reads: the same hour, and 4 markers lost on Person C instead of 28; on
Illumina's HG002, 5 instead of 71).

## What is lost

- About 0.1% of SNVs (bwa mem's recall is 99.25%, minibwa's 99.13%), most of them in hard regions.
- A few weak false calls in T2T's Y satellite arm (27–62 Mb), where YFull has few markers: fewer than bwa mem at QUAL 30 and up.
- MAPQ is each aligner's own scale, so a MAPQ threshold does not mean exactly the same with both.

For genealogy, microarray files, YFull and health reports the two serve alike. Choose bwa-mem4 for GRCh38 in Build CRAM (hold ⌥, click the aligner’s name) when matching a
pipeline that used bwa mem matters.
