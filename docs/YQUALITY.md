# Quality of the Y's markers

How GenACGT decides which of YFull's markers a Y call stands on (14 December 2026). The design is Valery Metov's
([valalav](https://github.com/valalav)), from the per-locus quality reference he sent on 14 December 2026: no score, a
status with its reasons, so every decision can be checked; the ancestral and derived alleles named, never taken from the
reference; deletions counted against a call; a depth a known marker needs; every marker set aside written down with its
reason. GenACGT's part is the list, found across its kits and in women's genomes, and the compromise on depth for low
pass kits. Thank you, Valery.

## Two levels

**The list** (`YMarkerQuality`, `BundledResources/ymarkers/quality.tsv`). Some markers mislead whatever kit reads them.
They are set aside per build, each with its reason:

| Reason | What it means | How it is found |
|---|---|---|
| `POLARITY` | The list's ancestral and derived alleles do not fit the tree there | Derived in most men off its branch, or ancestral in most men on it; two men or more, one vote a kit |
| `FEMALE_READS` | Its reads come from X or an autosome | Read in women (both of two, or 3 reads or more in one). GRCh38's evidence; GRCh37 by the marker's name; not T2T, whose whole X takes such reads (MAPQ 0, left out by the search's `-q 1`) |
| `TWO_ALLELES` | A paralog: a man has one Y | Two bases each on 20% or more of 6 reads or more, in 30% of the men or more |
| `MULTICOPY` | Copies elsewhere on Y gather their reads there | 2.5 times the man's Y depth or more, the median over three men or more read at 10x and up |

**The site in one kit.** A marker counts in the walk only when 3 reads or more show A, C, G, or T there with 90% one base
(deletions count against it: `PileupCall.called`). One or two reads are kept for review and not counted, unless the
whole Y is read thinly (median depth over the markers under 4: low pass, ancient DNA), where they are all there is.
Valery's own gate is 10 reads; 3 is the compromise that keeps low pass kits callable (the person's choice).

The Y's help says what the call did not stand on (`YFullHaplogroup.qualityNote`): how many markers were set aside, for
which reasons, and how many sites were read by too few reads.

## What the first list found (53 kept readings, 2 women)

The audit (`Tests/GenACGTKitTests/YMarkerAudit.swift`, on a copy of the kits database) read every kept Y reading against
the kit's own YFull branch: 6 kits on GRCh37, 13 on GRCh38, 20 on T2T, about 405,000 markers each.

| Build | POLARITY | FEMALE_READS | TWO_ALLELES | MULTICOPY |
|---|---|---|---|---|
| GRCh37 | 268 | 13,038 | 231 | 1,008 |
| GRCh38 | 273 | 15,282 | 292 | 2,252 |
| T2T | 247 | — | 41 | 197 |

- About 115 of the `POLARITY` markers sit at the tree's root: A00's and A00-Y125399's read derived in every man, A0-T's
  ancestral in every man, on all three builds. 19 are IJ's PF35xx, derived in men of every other clade: the reason an N man
  walked into IJ.
- The women's reads gather at 3–6 Mb of GRCh38 (the X-transposed region), 10–11 Mb (beside the centromere) and 26 Mb.
  Only 1,115 of them were flagged by the men's readings: women find what men cannot.
- T2T reads two alleles at 41 markers against GRCh38's 292: its Y is whole, so fewer reads land on the wrong copy.

## How the walk decides (24 December 2026)

One reader places every Y: a genome's reads, a Big Y, a VCF's calls and a chip's raw data (`YReads.swift`,
`YFullPredictor`). It stands on two sources, YFull's tree and YBrowse's positions, and on the list above.

- **The walk starts at the tree's root** and follows the branch whose SNPs are derived. A branch's evidence is its
  derived SNPs less the ancestral ones, an ancestral one counted twice: a genome reads each marker with many reads, so
  an ancestral marker is a fact there.
- **On a chip an ancestral SNP counts once** (`HaplogroupFinder.chipAgainst`): each stands on one probe, and one probe can
  read wrong. With 2, one ancestral probe on N-L550's path stopped the walk above two derived SNPs below it.
- **A branch is called split below the tree's last name** only where its SNPs read clearly. Where more of them read both ways
  (no base with 90%) than clearly, the reads are two men's, and nothing is split (`splitBelow`).
  A man with a SNP from further down is in the whole branch: the walk goes on from there instead. N-Z19795's own kit read
  N-Y23741's CTS3882 derived (19 reads), its BY177502 ancestral (15) and Z19795's Y24206 derived (3).
- **What a chip would say of a genome** (`YChipLevel`): the deepest branch on the genome's own path that has a SNP on the
  23andMe v5 chip and a name of the chips' days: L, M, P, S, U, V, Z, CTS, PF and the like, not the BY, FT, FGC, Y and YP
  names that came with whole Ys.

Checked on every kept reading (56 genomes, Big Ys and VCFs, 17 chips' files) against the reader before it, which walked from
an anchor another program gave: see `docs/VALIDATION.md`.

## Making the list again

1. Copy the kits database (`sqlite3 'file:…?mode=ro' "vacuum into '/tmp/…/kits.sqlite'"`) and YFull's folder.
2. `Y_AUDIT_DB=… Y_AUDIT_YFULL=… Y_AUDIT_OUT=audit.tsv tools/test.sh --filter YMarkerAudit/dump`
3. Read women's genomes at every YFull marker on GRCh38, as the search reads: `samtools mpileup -A -q 1 -Q 20 -r chrY -l
   <positions> -f <GRCh38>` into position and A C G T counts.
4. `tools/ymarkers/build_quality.py audit.tsv BundledResources/ymarkers/quality.tsv woman1.tsv woman2.tsv`
5. `Y_AUDIT_COMPARE=compare.tsv … --filter YMarkerAudit/compare` places every kept reading by the rules before and after;
   each call that moves is looked at before the list ships.

The list holds positions and reasons only, no kit's reads. More kits, and women on T2T, make it better; it is made again
when they come.

## Not yet

- Strand: the kept reads have no strand, so Valery's two-sided support (3 reads each way) is not checked.
- Private SNPs (novel variants): GenACGT does not look for them; his single-copy X-degenerate mask and indel flanks apply
  when it does.
- Y-STR: his first two layers (ExpansionHunter's spanning reads, fragment votes) wait until GenACGT reads STRs.
