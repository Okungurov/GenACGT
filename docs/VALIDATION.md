# Validation against GIAB's HG002

GenACGT is checked against a genome whose true genotypes are known: HG002 (NA24385), the son of the Genome in a
Bottle Ashkenazi trio, sequenced by NIST with many technologies. GIAB's benchmark v4.2.1 says which genotype HG002
has at each site and in which regions that can be trusted ("confident regions"). Anyone can repeat every step below:
the data are public and the scripts are in `tools/validate/`.

## Data

- Reads: GIAB's `HG002.hs37d5.60x.1.bam` (Illumina HiSeq, 2×148 bp, Novoalign on hs37d5), chromosome 20 only, taken
  over the network through its index and halved to about 30x (`samtools view -s 42.5`), the depth of a consumer WGS.
- Truth: `HG002_GRCh37_1_22_v4.2.1_benchmark.vcf.gz` and `HG002_GRCh37_1_22_v4.2.1_benchmark_noinconsistent.bed`
  (NIST, GRCh37).
- Reference: hs37d5 (GRCh37 with decoys), as the BAM was aligned to.

Chromosome 20 is the usual benchmark chromosome: 56.6 million confident bases, 70,896 true SNVs and 11,942 true
insertions and deletions.

## Method

Variants are called as GenACGT's genome VCF calls them: `bcftools mpileup -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP |
bcftools call -mv` (bcftools 1.25 as bundled since 23 November 2026; 1.23.1 before, the same figures). Both the calls and the truth are then written one way:
left-aligned and one allele per line (`bcftools norm -f hs37d5.fa -m -both`); without it most indels count as missed
and false only because the two callers write them differently. `tools/validate/compare_vcf.py` compares them inside
the confident regions, by position and alleles, with their zygosity:

- TP: the variant and its zygosity match; GT: the variant matches, the zygosity does not;
- FP: called, not true; FN: true, not called;
- precision = TP / (TP + GT + FP), recall = TP / (TP + GT + FN).

The comparison does not match haplotypes as hap.py or RTG vcfeval do: an indel the normalization leaves written
differently (a complex variant split another way) still counts as both FP and FN, so the indel figures are a lower
bound; SNVs are not affected.

Run: `tools/validate/hg002_chr20.sh`.

## Results

Chromosome 20, 28.8x (12,259,513 reads of 148 bp), 6 November 2026; calling took 107 s on an M5 Pro.

| | Truth | Called | TP | GT | FP | FN | Precision | Recall |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| SNV | 70,904 | 70,776 | 70,376 | 56 | 344 | 472 | **99.43%** | **99.26%** |
| Indel | 11,934 | 11,705 | 11,190 | 383 | 132 | 361 | **95.60%** | **93.77%** |

What it says:

- SNVs, which genealogy, microarray files, haplogroups, and most health variants rest on, are called right 99.4% of
  the time and 99.3% of the true ones are found; a wrong zygosity is rare (56 of 70,904).
- Indels are weaker (most of their errors are a wrong zygosity: 383): bcftools' pileup caller is not a haplotype
  caller. GATK HaplotypeCaller and DeepVariant reach about 99% on indels; a health report should treat a single indel
  call from GenACGT as worth confirming.
- These are bcftools' own figures at a consumer depth: GenACGT adds no caller of its own, only the settings above.

Checked again on 23 November 2026 with the tools of the release (samtools and bcftools 1.25, htslib 1.25) and with
those it replaces (1.23.1), on the same BAM: the same figures to the last digit. The calls are the same too, every
record, once the INFO/MQ tag is left out: bcftools 1.24 declares MQ as a float, so it reads `MQ=56.7188` where 1.23.1
wrote `MQ=56`. The genotypes and variants on chromosome 20 are unchanged; the health reads were not compared on their own. The 23andMe
and GEDmatch files carry no INFO; the whole-genome VCF and gVCF do, and their MQ now has decimals.

The same day, minibwa on the same chromosome (`aligners_chr20.sh`, reads from the BAM, hs37d5 with the same index): r429,
the release's minibwa, scores SNV precision 99.49% and recall 99.20%, indel 94.57% and 92.36%. r421, the version before,
with the same index and the same samtools and bcftools, gives 99.47%, 99.20%, 94.30%, and 91.89%: r429 finds 56 more of
the true indels and makes 6 more false ones. The two indexes of the hs37d5 FASTA are byte-identical (docs/INDEXES.md).

BAQ on and off (8 December 2026, the person's question: an export a third faster?). The same BAM and truth, calls as
`hg002_chr20.sh` makes them, the reference's chromosome 20 taken from UCSC's hg19 `chr20.fa.gz` renamed 20 (63,025,520
bases, M5 0dec9660ec1efaaf33281c0d5ea2560f, GRCh37's; hs37d5 is no longer on this Mac). With BAQ, as GenACGT calls, the
figures above came out again to the digit. With `mpileup -B`:

| | SNV TP | GT | FP | FN | precision | recall | indel precision | recall | call time |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| BAQ (now) | 70,376 | 56 | 344 | 472 | 99.43% | 99.26% | 95.60% | 93.77% | 113 s |
| no BAQ (`-B`) | 70,448 | 70 | 482 | 386 | 99.22% | 99.36% | 95.69% | 93.66% | 86 s |

Without BAQ the call is a quarter faster here (one 20 Mb piece of PersonC's BAM: 54.5 s against 36.8 s, a third) and
finds 86 more true SNVs, but makes 138 more false ones (+40%) and 14 more wrong genotypes: 938 errors against 872. The
false SNVs are what a health report would show as findings, so BAQ stays on.

## minibwa against bwa mem on a whole genome

11 November 2026, `tools/validate/aligners_wgs_cram.sh`: a 30x Nebula kit (MGI, 150 bp pairs, 742 million reads,
111 Gbp) from its CRAM on T2T, realigned to GRCh38.d1.vd1 with GenACGT's own commands, on an M5 Pro with 24 GB
(17 threads, Temp on the internal SSD). No truth set: the two BAMs are compared with each other.

| | minibwa 0.7 | bwa mem 0.7.17 |
|---|---:|---:|
| Whole build | 94 min | 3 h 52 min |
| Align (CPU hours) | 70 min (12.9) | 209 min (55.9) |
| Primary reads mapped | 99.36% | 99.37% |
| Properly paired | 96.15% | 95.94% |
| MAPQ 30+ | 92.8% | 93.2% |
| chr20 mismatch rate | 0.63% | 0.59% |
| chr20 SNPs / indels | 100,314 / 20,555 | 103,468 / 20,542 |

Of chr20's calls, 118,537 are made from both BAMs, 2,332 only from minibwa's, 5,473 only from bwa mem's. The shared
calls have a Ti/Tv of 1.91 and 3% under QUAL 30; those of one aligner alone 0.84 (minibwa) and 1.12 (bwa mem), half
under QUAL 30: mostly noise in hard regions, a little more of it real on bwa mem's side. With the HG002 figures above
(SNV recall 99.20% against 99.28% on chr20), minibwa stays GenACGT's aligner for GRCh37 and GRCh38. MAPQ is each
aligner's own scale and does not compare directly. The Mac drew more than its 20 W charger gave during these runs, so
bwa mem's time may be a little long.

17 against 18 aligner threads (`tools/validate/threads_17_18.sh`, chr20's reads, one repeat on a full battery):
minibwa 43.9 s and 42.4 s, bwa mem 287 s and 275 s (about 4% faster with every core); a 10 ms sleep woke at most
15 ms late either way. To be repeated before Turbo changes.

## A BAM back to FASTQ gives the lab's reads, every one

19 November 2026: Person C's 27.5x GRCh37 BAM (Sequencing.com, MGI DNBSEQ, built by GenACGT from the lab's FASTQ) turned back into
FASTQ by Make FASTQ, in six parts split by the pair's position. `tools/fastq_fingerprint.py` hashes every read's name (without
/1 and /2), bases and qualities and sums the hashes, so the order and the compression do not matter:

| | Pairs | Fingerprint |
|---|---:|---|
| The lab's R1 | 518,188,405 | 346785c734d6ccaa |
| GenACGT's R1 | 518,188,405 | 346785c734d6ccaa |
| The lab's R2 | 518,188,405 | af6f9638518c650e |
| GenACGT's R2 | 518,188,405 | af6f9638518c650e |

Every read came back, once, with its bases and qualities: the parts lose nothing and change nothing.

## 23andMe v5 from GRCh38 through the liftover (22 November 2026)

The main path builds GRCh38 only, and the 23andMe v5 and GEDmatch files are read from it: the panel's GRCh37 positions
are lifted onto GRCh38 with UCSC hg19ToHg38 to know where to read, and the file keeps GRCh37 positions (the mitochondrion
is not lifted: the panel's positions are rCRS's, GRCh38's chrM). `Tests/GenACGTKitTests/HG002ExportValidation.swift`
(`HG002_EXPORT=1 tools/test.sh --filter HG002ExportValidation`) runs GenACGT's own pipeline on HG002's chromosome 20 reads:
minibwa to GRCh38 (the GDC's GRCh38.d1.vd1) and to GRCh37 (hs37d5.chr.fa), each BAM exported as the Export sheet does it.
`tools/validate/compare_chip.py` compares each file with GIAB's GRCh37 truth at the chip's sites in the confident regions
(no variant there: homozygous for the reference base; a site an indel of the truth touches is left out).

| | GRCh38, lifted | GRCh37, direct |
|---|---:|---:|
| Chip SNPs on chromosome 20 | 14,781 | 14,781 |
| In confident regions, compared | 14,239 | 14,239 |
| Same genotype as the truth | 14,226 | 14,227 |
| Different | 9 | 9 |
| No call | 4 | 3 |
| Concordance of the calls | 99.937% | 99.937% |

The two files differ at 4 of 14,781 rows (3 a call on one build and none on the other, 1 two calls). The 9 differences are
the same sites in both, 8 a heterozygote read as homozygous: the caller's at this depth, not the liftover's. Of the whole
panel 320 SNPs do not lift to GRCh38 and are written as `--`. A GRCh37 build adds nothing to the chip files.

## The chip files from the gVCF, and X, Y, and the mitochondrion (22 November 2026)

The gVCF is the base the Export sheet ticks first: the chip files are read from it (`bcftools view -R | convert
--gvcf2vcf | view -T`, then `MicroarrayExport.anchorIndels`) instead of from the BAM, so the genome is read once.
Its blocks part at 1, 4, and 10 reads (the chip's 4-read rule). The same test (`HG002ExportValidation`) now exports
twice from each GRCh38 build, from the reads and from the gVCF, and on HG002's X, Y, and MT (the pairs the whole-genome
GRCh37 minibwa build put there, realigned to GRCh38) also from that GRCh37 build directly; each file's haplogroups are
read as a chip's are (`ChipTest.read`).

| Chromosome 20 against GIAB's truth | From the reads | From the gVCF |
|---|---:|---:|
| Same genotype | 14,226 | 14,227 |
| Different | 9 | 7 |
| No call | 4 | 5 |
| Concordance | 99.937% | 99.951% |

| X, Y, MT (24,564 chip rows) | GRCh37 direct | GRCh38 reads | GRCh38 gVCF |
|---|---:|---:|---:|
| Called | 24,305 | 24,240 | 24,250 |
| Y haplogroup (2,532–2,536 markers) | J-L816 | J-L816 | J-L816 |
| mtDNA haplogroup (16 variants) | H5a7* | H5a7* | H5a7* |

The two GRCh38 files differ at 33 rows of X (21 called only from the gVCF, 11 only from the reads), none on Y or MT.
GRCh38 calls 57 X and 10 Y rows fewer than GRCh37: the reads a GRCh37 build put there partly map elsewhere on GRCh38.
Two things were wrong on the way and are fixed: `view -T` takes a positions file's columns from its first line, so a
"chrM 57 58" after "chrM 10" kept 57 alone (754 of 4,301 MT rows lost; every line now names its end), and an indel
starting at a chip SNP left no SNP record (24 rows "--"; the indel's first base is the reference's in every allele).

## DeepVariant on the Mac's GPU (23 December 2026)

The same BAM, truth, normalization, and comparison as above (`tools/validate/deepvariant_chr20.sh`), with wgse-deepvariant 0.4.1,
the WGS Extract project's Metal build of DeepVariant 1.10.0, next to bcftools 1.25 as GenACGT calls:

| | TP | GT | FP | FN | Precision | Recall |
|---|---:|---:|---:|---:|---:|---:|
| SNV, bcftools | 70,376 | 56 | 344 | 472 | 99.43% | 99.26% |
| SNV, DeepVariant | 70,563 | 19 | 60 | 322 | **99.89%** | **99.52%** |
| Indel, bcftools | 11,190 | 383 | 132 | 361 | 95.60% | 93.77% |
| Indel, DeepVariant | 11,783 | 23 | 43 | 128 | **99.44%** | **98.73%** |

- Errors of any kind: 872 → 401 for SNVs, 876 → 194 for indels.
- Time: 108 s → 50–51 s on an M5 Pro (two runs), 170 → 121 s on an M1 Pro with 16 GB (one run); the same counts in all three. Peak
  footprint 4.4–5.2 GiB with the GPU's buffers.
- DeepVariant's authors leave chromosomes 20–22 out of its training, so this chromosome is a fair test of it.
- It reads a BAM: from a CRAM this version can write an empty VCF without an error (WGSExtract/wgsextract-cli issue 1061).
- Not in the app yet. Still to measure: GRCh38, the health report's regions, X, Y, and the mitochondrion.

## The Y read from YFull's tree alone (24 December 2026)

Until now a Y's walk started at an anchor that another program's tables gave, and a chip was read by those tables alone. The
new reader (`YReads.swift`, docs/YQUALITY.md "How the walk decides") starts at the tree's root and has one source for a genome,
a Big Y, a VCF, and a chip. Checked on every Y reading kept in a kits database (reads at YFull's markers, GRCh38, T2T-CHM13,
and GRCh37) against the branch the record held, and on 17 men's chip files (`YMarkerAudit/own`):

| | readings |
|---|---:|
| Genomes, Big Ys, and VCFs | 56 |
| The same branch as the record | 50 |
| One step deeper (R-Y141930 → R-Y141906, one kit's four files), as the reader before it does today | 4 |
| Another end of the same path (R-YP420 → R-Y286226), as the reader before it does today | 1 |
| Higher (N-L708 → NO): a file with two people's reads, where N's own markers read both ways | 1 |
| Chip files | 17 |
| Placed | 17 |

The five that moved on hold what an older reader said. No file of one man lost a step.
A chip's branch stands on 80 to 160 derived SNPs along its path, and 95.2% to 100% of the path's SNPs agree.

## Next

- The panel export on a whole genome (chromosome 20 and X, Y, MT above).
- Mixed samples: HG002's reads mixed with HG003's and HG004's (the parents) at known shares, to find the share the
  mixed-sample check sees, and that a pure sample raises no alarm.
- The whole genome, and GRCh38.
- Indels, the caller's limit, and what a neural caller on the Mac's GPU and Neural Engine is for. bcftools finds 99.26%
  of HG002's SNVs on chromosome 20 at 30x (precision 99.43%) but 93.8% of its indels (precision 95.6%), and at given
  sites (the health report's ClinVar positions) 97.0%. The 3.0% it misses there are its own, not GenACGT's matching:
  194 of the 360 called as another indel near the true one (most a repeat one unit longer or shorter), 166 not seen
  within 60 bp (mostly long insertions and indels in long repeats). These are where a pileup caller is weakest and a
  neural caller, which reads the reads' picture around the site, is strongest: DeepVariant's figures are above; at the
  report's ClinVar positions it is still to be measured.

## minibwa against bwa mem on HG002's whole genome

14 November 2026, `tools/validate/hg002_wgs.sh`: GIAB's 60x HG002 BAM halved to 30x, realigned to hs37d5 both ways
with GenACGT's own commands, called as the genome VCF is, and scored in v4.2.1's confident regions (chromosomes 1–22)
and in GIAB's Challenging Medically Relevant Genes (CMRG v1.00, 273 genes). M5 Pro, 24 GB, 17 threads.

| | minibwa | bwa mem |
|---|---:|---:|
| Align | 61 min | 177 min |
| SNV precision / recall | 99.45% / 99.13% | 99.36% / 99.25% |
| Indel precision / recall | 94.81% / 92.76% | 95.02% / 92.96% |
| CMRG SNV precision / recall | 95.47% / 93.25% | 94.90% / 93.58% |
| CMRG indel precision / recall | 88.42% / 79.06% | 87.83% / 78.85% |

The two aligners serve alike: bwa mem finds 0.1% more SNVs and calls a few more false ones, at three times the time.
minibwa stays GenACGT's pick for GRCh37 and GRCh38, for health reports too. In the hard medical genes both miss about
7% of SNVs and 21% of indels: the limit is the pileup caller and short reads, not the aligner, and a Health Report
should say so.

## minibwa against bwa mem on T2T

14 November 2026, `tools/validate/hg002_t2t.sh`: the same 30x of HG002 aligned to CHM13v2.0 both ways. T2T's chrY is
HG002's own Y, so a variant called on it is an error, and the question GenACGT asks of a T2T build is whether YFull's
markers are read (405,841 of them, 400,668 placed on T2T). Autosomes and X are scored against GIAB's draft benchmark
on CHM13 (HG2-T2TQ100 v1.1, defrabb 0.020), in its regions.

| | minibwa | bwa mem |
|---|---:|---:|
| Align | 80 min | 265 min |
| Sort, mark duplicates | 19 min | 24 min |
| YFull markers read by 4+ reads, MAPQ 20+ | 399,425 | 399,486 |
| YFull markers with no read, MAPQ 20+ | 434 | 410 |
| Reads on the markers, MAPQ 20+ | 6,065,022 | 6,074,235 |
| chrY variants called (all false) | 1,012 | 522 |
| of them QUAL 30+ | 89 | 135 |
| of them at a YFull marker | 0 | 0 |
| chrM variants | 13, the same | 13, the same |
| Autosomes SNV precision / recall | 98.00% / 97.28% | 97.82% / 97.40% |
| Autosomes indel precision / recall | 89.43% / 76.78% | 89.51% / 76.72% |
| X SNV precision / recall | 97.06% / 95.56% | 96.66% / 95.62% |

The markers are read alike: 61 of 400,668 apart (71 read at 4+ by bwa mem only, 10 by minibwa only). minibwa's extra
false calls on Y are weak ones (under QUAL 30) in the satellite arm, 27–62 Mb, where YFull has few markers; at QUAL 30
and up it makes fewer than bwa mem, and neither makes one at a marker. The benchmark's own chrY variants (119 SNVs)
matched one call from either aligner and are not used. Recall is lower than on GRCh37 for both: the draft benchmark
reaches into regions v4.2.1 leaves out.

So on Illumina reads minibwa builds T2T as well as bwa mem, in a third of the time. It was GenACGT's pick for a
whole T2T build from 14 November 2026 to 26.4; from 26.5 that is bwa-mem4, which gives bwa mem's records at about minibwa's speed.

MGI reads say the same (`docs/CANDIDATES.md`, the whole-genome minibwa rows): Person C (Sequencing.com, 27.5x) loses
0.158% of the reads at MAPQ 20+ and takes 28 markers under 4 reads, YSEQ's 50x kit 0.166% and 134. Person C's 28 were
read in his bwa mem build on 14 November 2026: every one ancestral, not one derived read, so none is on his path
and his branch stands. The haplogroup data (the file for YFull) is still aligned by bwa mem from minibwa's candidates: it takes the same
hour and loses 4 markers on Person C where the whole genome with minibwa loses 28.

## Indels at known sites: ClinVar's form and bcftools' (22 November 2026)

bcftools writes an indel with the repeat it sits in (`TAAAAAAAAAAAA > TAAAAAAAAAAA`, 536 of 586 indels on 2 Mb of
chromosome 20), ClinVar and GIAB the shortest (`TA > T`). The health report matched a call to a ClinVar site by their
letters as written, so it met almost no indel, and 152,501 of ClinVar's 325,945 kept sites (47%) are not single bases.

Test: HG002's 11,934 true indels on chromosome 20 (GIAB v4.2.1, confident regions, `bcftools norm -m -both`), read as the
health report reads ClinVar's sites (`mpileup -R` at their positions | `call -m`, the 30x chr20 BAM). A call carrying the
variant matched by the letters as written: 936 (7.8%); by the shortest form of both (`MinimalVariant`): 11,574 (97.0%).
The 360 left (3.0%) are the caller's, not the matching's: 194 called as another indel near it (most a repeat one unit
longer or shorter), 166 with nothing called within 60 bp (none was the same variant at another position). That is above
the whole-genome indel recall (93.8%), since the site's position is given. HG002 carries no ClinVar pathogenic variant
on chromosome 20, so the test is on GIAB's indels, not on findings.

A report kept from before (`HealthReport.rule` nil) is matched again from its kept reads when it is loaded
(`HealthStore.rematch`), no file read.
