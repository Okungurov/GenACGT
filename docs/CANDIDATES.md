# Haplogroup candidates: which reads go into the T2T build for YFull

The file uploaded to YFull is a T2T build of the reads that matter for Y and mtDNA. Building the whole genome with
bwa mem takes 6 hours; a rule that picks the right reads first saves most of it. Each rule is measured against the
whole-genome build, lab by lab, before it becomes GenACGT's: a lab's files (FASTQ, BAM, CRAM; read length, sequencer)
change what a rule misses.

## The check, for a kit of a new lab

Scripts in `tools/validate/candidates/`; samtools from `BundledResources/bin` (set `SAMTOOLS`).

1. The truth: a whole-genome bwa mem T2T build of the kit (`bwa mem -t 16 -Y -R <RG> chm13v2.0.fa R1 R2 | samtools
   fixmate -m | sort | markdup`).
2. The markers: YFull's (Application Support/GenACGT/yfull/markers_hg38.tsv) lifted to T2T with
   `BundledResources/haplogroups/grch38-chm13v2.chain.gz` (`markers_t2t.py <chain> <markers>` → markers_t2t.bed;
   `sort -k2,2n -u` → m.bed, 400,668 positions).
3. `truth.sh <bam> <name>.names`: every pair with a primary read on a marker or on chrM, any MAPQ; `comm -23` against
   the truth's list gives the pairs a rule misses.
4. `depth.sh <bam> <name>` for the truth and each rule, then `compare.py truth rule…`: reads lost at the markers and
   markers the truth reads at 4 or more that fall under 4, with and without a MAPQ cut of 20. samtools depth's `-q` is
   base quality and `-Q` mapping quality (mpileup's are the other way round); depth leaves duplicates out, so a rule's
   build must have its duplicates marked too.
5. The markers it loses: on the kit's path (its YFull branch's SNPs) or not. For each marker under 4: its alleles in
   the truth (`samtools mpileup -s -f chm13v2.0.fa -r chrY:<pos>`, the bases against markers_hg38.tsv's ancestral and
   derived), its reads' MAPQs, and its YFull branch and where that branch leaves the kit's path (current_tree.json).

A rule passes when no marker on the kit's path is lost and, at MAPQ 20 or more, it loses no marker the other rules keep.

## Sequencing.com (Person C, <kit ID>; MGI DNBSEQ FASTQ, 27.5x), November 2026

This Mac: 18 cores, 24 GB. Truth: whole-genome bwa mem T2T, 6 h 07 min (align 5 h 36 min, sort 25 min, markdup 6 min);
9,428,718 reads at the markers (9,340,773 at MAPQ 20+); 2,075,175 pairs on markers or chrM.

| Rule | Time | Reads lost, no cut | Under 4, no cut | Reads lost, MAPQ 20+ | Under 4, MAPQ 20+ | Truth pairs missing |
|---|---|---|---|---|---|---|
| GRCh37 regions only (old) | — | 0.145% | 31 | 0.079% | 10 | 20,363 |
| GRCh37 regions + bait (the app's rule) | 6 h 05 min | 0.073% | 27 | 0.022% | 4 | 13,041 |
| whole-genome minibwa T2T, its own Y | 1 h 00 min | 0.131% | 33 | 0.158% | 28 | — |
| minibwa T2T → pairs on Y, MT → bwa mem | ~68 min | 0.398% | 25 | 0.053% | 4 | 19,717 |
| minibwa T2T → pairs on Y, MT, XTR → bwa mem (**GenACGT's rule since November 2026**) | ~68 min | 0.186% | 30 | 0.051% | 4 | 16,557 |

The 30 markers the chosen rule takes under 4 reads (no MAPQ cut) all read ancestral in the truth, not one derived read,
and all sit on other branches (Person C is R-Y601254): I, J, Q, and R1's side lines. 12 of them have no read of MAPQ 20 or
more even in the truth. At MAPQ 20+ four fall under 4: Y31649 (4 → 3, I-Y31077), BY175593 (6 → 5, R-BY175130, which
leaves his path at R1), FTD87050 (4 → 2, R-Y424694, at R1), Y172386 (5 → 3, J-Y448773). None changes where YFull places
him (every marker: `docs/candidates/person_c_lost_markers.csv`). YFull does not say which MAPQ and depth it calls with (asked in November 2026: a trade secret), so every rule is measured both with no MAPQ cut and at MAPQ 20.

The rule chosen: whole-genome minibwa T2T, the pairs with a primary read on chrY, chrM, or chrX 87–92 Mb, then bwa mem of
those against the whole T2T (`Pipelines.extractCandidates`, then the T2T-hg build). The whole-genome bwa mem build stays
the maximum. The bait and the GRCh37 regions are gone.

What was learned:
- **The bait is as slow as the whole genome.** Every read against T2T's chrY and chrM alone took 2 h 21 min (most reads
  find nothing in a small target, and minibwa searches long for them), longer than minibwa against the whole T2T
  (41 min); its candidates (GRCh37's unmapped reads and decoys whole: 8.1 GB of FASTQ, about 56 million pairs) then took
  bwa mem 3 h 26 min.
- **minibwa reads Y as well as bwa, on another MAPQ scale.** In Y's repeats it gives 19 where bwa gives 24, so a cut at
  20 drops its reads (0.158% lost) where no cut loses 0.131%. YFull's own filters are not known: the file for YFull is
  aligned by bwa mem.
- **The pairs the aligners disagree on are ambiguous ones.** Of the pairs bwa put on Y's markers and minibwa did not,
  about 90% minibwa placed with MAPQ under 20, most on chrX 87–92 Mb (T2T's X-transposed region, X and Y alike) and
  chr13; 6,812 reads it left unmapped. Picking chrX 87–92 Mb too halves the loss with no cut (0.40% → 0.19%) for 9% more
  pairs.
- **The minibwa pick is small.** 4.98 million pairs (0.7 GB of FASTQ), picked in 31 s and pulled out in 2.6 min from the
  sorted build; bwa mem aligns them in 11.6 min on a free Mac. The ~68 min: minibwa 41, its sort 11, pick and pull 3, bwa mem 12;
  picking straight from minibwa's unsorted output would save the sort (about 56 min).

## MyHeritage (one MyHeritage kit; Ultima UG100 CRAM on hs37d5, single-end, about 2x), November 2026

32,174,620 single-end reads (205 bp on average, 39–329). Truth: whole-genome bwa mem T2T, 18 min 26 s; 336,332 reads at
the markers (309,895 at MAPQ 20+), 4,970 markers read 4 times or more.

| Rule | Time | Reads lost, no cut | Under 4, no cut | Reads lost, MAPQ 20+ | Under 4, MAPQ 20+ |
|---|---|---|---|---|---|
| whole-genome minibwa T2T, its own Y | 3 min 18 s (+51 s sort) | 0.025% | 131 | 0.57% more than the truth | 18 |
| minibwa T2T → reads on Y, MT, XTR → bwa mem | 4 min 15 s | 1.18% | 261 | 0.67% | 123 |

With single-end reads no mate brings a read onto Y: every read minibwa put elsewhere is lost (1,793 of the truth's
120,067 reads on markers or chrM). The rule: **the whole genome with bwa mem** when it takes about an hour or less on the
Mac, or the reads are single-end (`AppModel.yfullFromWholeGenome`, `Pipelines.quickWholeGenomeT2T`); the candidates
only for big paired kits like Sequencing.com's. The YFull file here is cut from the truth itself.

## YSEQ (Person E, <kit ID>; hg38 BAM from YSEQ, bwa mem -M, MGI DNBSEQ paired, about 50.5x), November 2026

Truth: a whole-genome bwa mem T2T of the BAM's 532.8 million read pairs, 18,886 s (5 h 15 min) on this Mac, sorted and
marked in 3,432 s (peak 9.0 GB). Rules, each measured against it (`tools/validate/candidates/compare.py`):

| Rule | Time on this Mac | Reads lost (no MAPQ cut / MAPQ 20+) | Markers under 4 reads (no cut / MAPQ 20+) |
|---|---|---|---|
| Whole genome, minibwa, sorted (mbw) | 2,621 s align + 3,493 s sort | 0.275% / 0.166% | 198 / 134 |
| Pick (chrY, chrM, X 87–92 Mb) → bwa mem (m2b) | 2,621 s + 510 s pick + 134 s pull + 395 s bwa | 0.585% / 0.195% | 453 / 130 |

The pick keeps 4,283,137 pairs. At MAPQ 20+ both rules give the same marker picture (130 against 134 under 4 reads), and
the pick takes about an hour where the whole genome with sort takes about 1 h 40 min. The YSEQ rule is the pick, as
Person C's: the candidates run (`Pipelines.extractCandidates`), then bwa mem on the pairs. The whole bwa mem build is not
worth its 5 h 15 min. Whether YSEQ's lost markers sit on the kit's path (R-YP4649) was not checked; the rule was accepted as Person C's without it.

Sorting the 130 GB unsorted minibwa BAM (`samtools sort`, 12 threads): 12 × 565M took 11,040 s (its run overlapped a
pause, not comparable), 12 × 1200M 2,616 s on the external 4 TB disk (peak 8.7 GB), 8 × 2G 3,334 s (peak 11.1 GB); on the
internal SSD 12 × 1200M took 1,578 s (peak 12.4 GB).

The YFull file for this kit is cut from the truth (`<lab>_<kit ID>_T2T-YMT_50.5x.bam`, chrY 6,664,720 bp,
chrM 1,180,514 bp).

## HG002 (GIAB, Illumina NovaSeq paired, 30x), November 2026

The third kit, and the first Illumina one: the candidates were measured on MGI kits only (Person C, YSEQ). Truth: GIAB's
reads aligned whole to T2T with bwa mem (6,074,235 reads at the markers at MAPQ 20+, 399,486 markers read 4 times or
more). The pick is taken from the whole minibwa T2T build (`tools/validate/candidates/minibwa_then_bwa.sh`): pick 29 s,
pull 102 s, bwa mem 846 s (14 min) on this Mac.

| Rule | Reads lost, no cut | Under 4, no cut | Reads lost, MAPQ 20+ | Under 4, MAPQ 20+ |
|---|---|---|---|---|
| whole-genome minibwa T2T, its own Y | 0.018% | 15 | 0.152% | 71 |
| minibwa T2T → pairs on Y, MT, XTR → bwa mem (GenACGT's rule) | 0.097% | 26 | 0.016% | 5 |

At MAPQ 20+ the candidates lose 5 markers where the whole minibwa build loses 71, as on Person C (4 against 28). With no
MAPQ cut the whole minibwa build keeps a few more (15 against 26): the reads minibwa put elsewhere with a low MAPQ, which a
caller at MAPQ 20 drops anyway. The 5 lost at MAPQ 20+ are at T2T chrY 3,121,428, 16,037,637, 17,064,907, 17,359,966 and
17,777,162; whether they sit on HG002's path was not checked. So on two labs and both sequencers (MGI and Illumina) the
candidates read more Y markers at MAPQ 20+ than the whole minibwa build.

## Dante (personu, Illumina NovaSeq 6000, 18.7x FASTQ, 103.8 Gbp), 27 November 2026

Truth: whole-genome bwa mem T2T of the same FASTQ on the M5 Pro (`-K 100000000 -Y`, 5 h 24 min: align 4 h 34 min, sort 42, markdup 7, index
0.5). 5,754,852 reads at the markers and chrM; 400,025 markers read 4 times or more (no MAPQ cut), 399,430 at MAPQ 20+. Candidates:
minibwa on the whole T2T (`-K 100000000`), then the pairs with a read on chrY, chrM, or chrX 87–92 Mb (3,523,303 pairs, 0.69 GB of FASTQ),
then bwa mem against the whole T2T. Depth at the 400,669 YFull markers with `depth.sh` (both MAPQ cuts), `compare.py`.

| Rule | Reads lost, no cut | Under 4, no cut | Reads lost, MAPQ 20+ | Under 4, MAPQ 20+ |
|---|---|---|---|---|
| whole-genome minibwa T2T, its own Y | 0.362% | 47 | 0.383% | 118 |
| minibwa T2T → pairs on Y, MT, XTR → bwa mem (GenACGT's rule) | 0.309% | 31 | 0.058% | 4 |

The four markers the rule takes under 4 reads at MAPQ 20+ (Y149399, FT450030, Y140768, Y423348) are on other branches: E-Y231457,
O-ACT1126, E-BY28219, Q-BZ1370. None lies on R-Y533439, the kit's path (the path checked on YFull's tree, 14.06). So the rule's
losses do not move where YFull places the kit.

Times on this Mac (M1 Pro, 10 cores, 16 GB, Temp and Results on the 2TB Thunderbolt disk): minibwa T2T 4 h 24 min in all (align 3 h 55 min,
sort, markdup, index 28 min); the pick 4 min (3.5 million pairs); bwa mem on the pairs 42 min, against 11 min for Person C's 1.76 million
pairs on this Mac, so about 2 times as long per pair. The bwa mem step ran partly beside a marker-depth job of this check.

The rule holds on an Illumina kit at MAPQ 20 as it does on MGI (Person C) and Illumina (HG002): 0.058% and 4 markers, against 0.051%
and 4 (Person C) and 0.016% and 5 (HG002). Without the MAPQ cut it loses more here (0.309% against 0.186% and 0.097%), in the loss
the cut drops anyway.

Where the lost pairs go (minibwa's T2T BAM, 45.66 GB, read with `samtools view -F 0x900 -N` against the 939,417 truth pairs on YFull's markers or chrM, 27–28 November, M1): 98.82% keep a record on chrY or chrM; 11,104 pairs (1.18%) are placed elsewhere. Their records: chrX 4,375 (4,191 of them at 87–92 Mb, the X-transposed region the rule adds back), unmapped 2,945, chr1 531, chr13 401, chr2 321, chr14 248, chr3 248, chr5 239, chr6 238, chr7 233, chr4 222, chr22 217. So chr22 is about 2% of the loss, not its main source: the lost reads are mostly the X-transposed copies the rule recovers, and the unaligned pairs, which it does not.

## GenACGT's plan on Person C

`Pipelines.extractCandidates` on Person C's FASTQ (this Mac, 17 threads): minibwa over the whole T2T into an unsorted BAM
39 min 16 s, the pick over it (`samtools view -e`) 8 min 7 s, the pairs written as FASTQ 2 min 30 s: 50 min in all. The
same 4,978,194 pairs, name for name, as the pick from the sorted build; FASTQ-hg 0.73 GB. With bwa mem (about 12 min) the
YFull build takes about an hour, against six for the whole genome.

## Sorting

Every whole-genome build writes an unsorted BAM and sorts it after (5 December 2026, the person's rule, on every Mac: sorting
in the pipe beside the aligner's index swaps below 64 GB, and the aligner has the Mac to itself); the candidates are the
exception, below. On this Mac the separate sort took
11 min (minibwa) and 25 min (bwa). A single lane's or a one-pipe realign's unsorted BAM is then sorted straight into markdup
(`Pipelines.align`, "Sort and mark duplicates"), with no sorted BAM written and read again.

Candidates sort in the aligner's pipe at any memory (`AlignRequest.sortsInAlignerPipe`, kept so by the person's word on
5 December 2026), then markdup writes the BAM and its index: on Person C's 10 million reads both ways took 696 s (align 691 s, then sort and
markdup 5 s), the same files (9,977,439 reads, 358,262 duplicates).

## Still to check

- The minibwa pick on a kit of another lab: tellmeGen's CRAM (AKlementev), Dante, Nebula.
- Whether a 64 GB or 24 GB Mac sorts 130 GB faster in the pipe than alone (the internal SSD sort: 1,578 s at 12.4 GB).
- Sorting in the pipe for whole-genome builds on a Mac with 64 GB or more.
