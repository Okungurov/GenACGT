# Big Y (FTDNA)

Measured 20 November 2026 on one Big Y-700 kit (Person D: `0026-….bam`, `variants.vcf`, `regions.bed`, GRCh38, 151 bp reads).

## What FTDNA sends

- The BAM is sold apart. The VCF and BED are the free download (`readme.txt`: "raw data for the advanced user").
- BAM: chrY only (7,518,144 reads, none on another contig, none unmapped), pairs intact (98.4% properly paired), the
  reheader step's path (`ftdna_customer_files`) is the only sign of FTDNA. SM is the lab's sample sheet name, not the
  customer's kit number, which no file holds.
- VCF (`##source=aengine`, hg38): 182,357 chrY lines, a line at every tested site: 175,349 `0/0` (ancestral, with AD),
  4,963 `0/1`, 1,969 `1/1`. Read as the reads at the Y markers, it gives the same Y as the BAM.
- `regions.bed`: 23,441 stretches, 14.87 Mb (26% of chrY's 57.2 Mb length) that passed FTDNA's checks. Reads outside it are
  QC-failed (flag 0x200: 2,948,259 of 7,518,144, the same size as the reads outside the BED). Inside, 29.9x on average,
  every base read at least once.

## Big Y-700 or Y-500

The BAM's read length tells (150 bp, Y-500 had 100 bp). With the VCF alone, regions.bed's total (14.87 Mb here): 13.5 Mb
or more is called Big Y-700 (`BigYVCF.test`), a first guess: no Big Y-500 has been checked.

## The Y from the VCF and from the BAM

R-FT9334 on YFull's YTree 14.06 from the VCF, from the BAM on GRCh38, and from the BAM realigned to T2T. yleaf R-S3366,
chip R-CTS3402 on every one.

## GRCh38 to T2T: why a Big Y is limited

Realigned with bwa mem (`-K 100000000 -Y`, 16 threads on the M5 Pro, 103 s for the 7.5 million reads) to the whole
T2T-CHM13v2.0:

1. **It is not the whole Y.** The Y shared by GRCh38 and T2T (the chain GRCh38 to CHM13) is 24.7 Mb. A Big Y reads 14.1 Mb
   of it at 10x or more with MAPQ 20 (57%); the rest of the Y was not tested.
2. **T2T's Y holds what GRCh38's does not, and the Big Y never read it.** T2T's chrY is 62.46 Mb, 37.8 Mb of it with no
   counterpart in GRCh38 (heterochromatin and more repeat copies). 96% of the reads stay on chrY (7,022,383 of 7,300,092);
   4% go to chr22, 14, 21, 13, 15 and X (repeat copies). In the new part of the Y, 6.2 Mb get a read, 1.6 Mb at MAPQ 20 (4%
   of it), against 15.8 Mb of the shared Y at MAPQ 20: reads there are repeat copies placed by chance, not new data.

So a T2T build of a Big Y is possible (about 2 minutes of aligning). On this kit it gives the same haplogroup, and the
new parts of the Y get reads only from repeat copies. That is not "nothing": without a MAPQ filter the T2T alignment
covers 25.4 Mb at 1x or more (19.2 Mb shared, 6.2 Mb new) against the BED's 14.9 Mb on GRCh38, which is about what YFull
reports (below). Whether those extra reads give real variants or repeat noise is not shown by our measurement.

## What FTDNA itself says

FTDNA's blog of 9 January 2026 (Dave Vance, "DNA Sequencing Technologies in Genetic Genealogy",
https://blog.familytreedna.com/dna-sequencing-technologies-genetic-genealogy/): Big Y-700 and mtFull Sequence are
targeted panel sequencing, not a whole genome. The deep reads give "high sensitivity for rare variant calling,
especially the rare, recent SNPs", and a targeted panel "does not provide any information about other regions". The
same post says FTDNA began using next-generation sequencing for its autosomal test (Family Finder) in 2025, and that
MyHeritage adopted low-coverage WGS for its autosomal tests. It gives no read length, regions, or depth for Big Y.

## Big Y-700 against a whole genome: how much less

Our own, two different people (Big Y above; Person C's 27.5x genome on T2T, Y and MT cut), MAPQ 20 or more on T2T's chrY:

| Y covered at | Big Y-700 | 27.5x genome | Big Y has |
|---|---|---|---|
| 1x or more | 17.4 Mb | 22.8 Mb | 76% |
| 4x or more | 16.3 Mb | 20.4 Mb | 80% |
| 10x or more | 15.2 Mb | 18.6 Mb | 82% |

Mean depth on the Y shared with GRCh38: 21.0x (Big Y), 16.5x (genome). In the 37.8 Mb that only T2T has, the Big Y reads
1.1 Mb at 10x against 1.7 Mb for the genome.

From the MolGen forum (forum.molgen.org, topic 15017 "BigY или WGS?", read 20 November 2026; forum posts, not controlled studies):

- **One person, both tests** (a forum post, 29 May 2026; tellmeGen 30x MGI against FTDNA Big Y-700, GRCh38, Yleaf's
  159,134 catalog positions): positions read at 3x or more 93.5% for the Big Y, 100.0% for the genome; at 10x or more
  88.9% against 99.4%. So the Big Y has 6.5% fewer at 3x and 10.6% fewer at 10x. In the strict callable region (7.97 Mb) both
  read 99.7–99.9% at 3x; the Big Y is much deeper there (97% at 20x or more, the genome 34%). That post has no Big Y on T2T.
- **YFull's length coverage, different people:** GRCh38 Big Y-700 about 18.5 Mb, 30x genome about 23.5 Mb (genelach, 2023):
  21% less. T2T: Big Y BAM 28.9 and 29.9 Mb (47–48%) against Nebula genomes 44.6 and 45.0 Mb (71–72%) (a forum post,   1 June 2026): about a third less. NathanS's table (2023): Big Y on T2T about 46% (20 YFull samples, 24.6–35.6 Mb).
- **Variants, different people:** YFull analysed 20,849 positions of a Big Y VCF and 20,419 of a genome; positive SNPs 2,762 and
  3,428. A Big Y BAM gave 20 novel SNPs on GRCh38 and 61 on YFull's T2T (a forum post); a forum member doubts YFull's statistics.
  No post gives SNP calls for one person with both tests.

- **One sample, Big Y-700 against a 30x genome, YFull's own statistics on GRCh38** (the H600 Project wiki,
  "yDNA Sequencing Comparisons", charts read from a screenshot of the page on 20 November 2026; three comparisons of 2019–2020, each
  a person's same sample sent to both tests; YFull's "length coverage" is of its 23.6 Mb region):

| Comparison | Length covered | Positive SNPs | Negative SNPs | No call | Big Y has (positive) |
|---|---|---|---|---|---|
| Person F, Dante 30x | 18.59 Mb against 23.60 Mb (−21%) | 2,714 against 2,971 | 14,147 against 14,825 | 952 against 26 | −8.7% |
| Person G, Dante 30x (GRCh38 by YSEQ) | 18.41 Mb against 23.62 Mb (−22%) | 2,757 against 3,041 | 14,933 against 15,373 | 1,111 against 7 | −9.3% |
| Person H, Dante 30x (GRCh38 by YSEQ) | 18.74 Mb against 23.62 Mb (−21%) | 2,825 against 3,040 | 14,698 against 15,140 | 834 against 1 | −7.1% |

  The same charts for Big Y-500: length covered 11.6 Mb (−51%) and 12.8 Mb (−46%), positive SNPs 1,872 (−37%) and 2,190
  (−28%). Big Y-700's mean depth is higher (37.6x, 55x, 40x against 27x, 14x, 14x), which does not make up for the length.
  These are GRCh38 and hg19 only: the wiki has nothing on T2T.

- **YFull's comparison chart of 17 June 2020** (same wiki, "Average Read Depth", read from a screenshot; different people): width of
  the Y covered, Big Y-700 77.09%, genomes 99.26–99.77% (Full Genomes, YSEQ, Nebula, Dante), 23Mofang 90.86%, Yoogene 69.83%;
  mean depth on the Y, Big Y-700 37.7x, genomes 10.0–22.3x; Y STRs read, Big Y-700 80.9%, genomes 87.4–92.5%.

So: 7–10% fewer positions the haplogroup tree uses (GRCh38, same-sample comparisons: 7–9% fewer positive SNPs, 3–5% fewer
called in all, about 21% less covered length), 18–24% less covered Y in our strict measurement on T2T, about a third less
length coverage by YFull's count on T2T. Which one counts depends on what is wanted:
placing the person on the tree (the first), or finding private variants (the last two).
