# Y-STR: the plan

GenACGT does not read Y-STRs yet. This is how it will, laid down on 14 December 2026 (the person's wish) on Valery
Metov's per-locus quality reference, his Y-STR layers. Not before the release.

## Why

Genealogy matches men by their STRs (FTDNA's Y-37 to Y-111, YSEQ, YFull's STR comparison). A genome holds them; today the
person has to send the BAM to YFull to get them. GenACGT would read them on the Mac, with each value's quality said.

## How (Valery's two layers)

1. **ExpansionHunter** (Illumina, Apache-2.0) as the caller: a catalog of Y-STR loci on GRCh38 and T2T. Each locus is
   graded by its weakest block (the fewest reads spanning the repeat): 5 spanning reads or more and an exact confidence
   interval (the genotype both ends) is accepted; under 5 is for review; X/Y homology at the locus is low support. His
   cohort: 67 YFull kits and 60 of 60 against FTDNA, mismatches 1.2% at 1 read to 0.6% at 5.
2. **Fragment arbiter** straight from the BAM: one vote per (read group, read name), duplicates out, mates merged across a
   repeat only when their reference coordinates, TLEN and sequence agree and the overlap is not low-entropy (1.5 bits a
   base); PASS only with 5 fragments, 80% for the leader, 3 ahead of the next, few mate conflicts and flank indels, inside
   the locus's biological range, and agreeing with ExpansionHunter. Compound loci (DYS389ii, DYS448, DYS449) need both
   blocks; long composite ones (DYS710, DYS716) and multicopy ones (DYS385, DYS464, CDY, YCAII) never pass by themselves.
3. Values shown as accepted, candidate with ?, or no call, each with its reasons; exports take accepted values only.
4. Nomenclature per locus (FTDNA's and YHRD's offsets), so a value means what the lab's would.

## Before it starts

- His reference package: `per_locus_quality_reference` (tier1_wgs_eh_quality, tier2_fragment_arbiter), with his tests.
- ExpansionHunter bundled for arm64, its licence, and a Y-STR catalog with the locus contracts.
- Checked against kits whose labs gave STRs (FTDNA Y-111, YFull's STR results) before anything is shown.
- `docs/STORIES.md` gets the story; `docs/CREDITS.md` names Valery's design and ExpansionHunter.
