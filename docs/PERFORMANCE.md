# Measured performance

Facts only: what was run, on what, and what it took. Raw numbers: `docs/measurements/runs.csv` (one line per run). Add a line for every run that is
timed, and say in `notes` what was different. Conclusions come after the table and say which lines they rest on.

The kit used: Person A (Dante, <kit ID>), a 30x NovaSeq genome made 18.7x on GRCh38: BAM 46.29 GB, 691 million reads (paired), read length 150 (93 mean after
trimming). The FASTQ it unpacks to is R1 27.4 GB + R2 29.5 GB. Machines: M5 Pro (18 cores, 24 GB, internal SSD), M1 Pro (8 performance + 2 efficiency cores,
16 GB). Runs are started from `genacgt://fastq` or `genacgt://build` (see CLAUDE.md), the time is the run's in the database (`runs`, started_at to finished_at),
the steps' times are in its log.

## 1. BAM or CRAM back to FASTQ (Make FASTQ)

| Machine | Mode | Source disk | Parts | fastq threads/part | Total | Main step | Join |
|---|---|---|---|---|---|---|---|
| M1 Pro | Turbo | external | 4 | 2 | 45:17 | 44:54 | 19 s |
| M1 Pro | Standard | external | 4 | 2 | 53:10 | 51:50 | 1:20 |
| M1 Pro | Turbo | internal | 4 | 4 | 45:12 | 44:01 | 1:09 |
| M5 Pro | Turbo | internal | 6 | 4 | 22:18 | 22:03 | 14 s |
| M5 Pro | Turbo | internal | 9 | 4 | 22:38 | 22:20 | 14 s |

Before the parts, one pipe (`collate | fastq`): collate's first pass reads the 46 GB in about 1.5 minutes on 8 threads, the second pass then runs on one core
(about 12 temporary files a minute of 256, so an estimate of about 50 minutes); the run was stopped at 8.5 minutes, so there is no total.

What was seen while they ran:
- collate's temporary files reach about 70 GB at the end of its first pass (1.5 times the BAM), the parts' FASTQ is written as they go (27.4 + 29.5 GB at the end).
  Peak room used in Temp: about 83 GB (1.8 times the BAM).
- collate's second pass holds one temporary file in memory: about 2.4 GB resident per part with 4 parts on the M1 Pro (9.6 GB in all). First pass: under 0.1 GB.
- M1 Pro, Turbo, first pass: performance cores 95–100% busy at 3.0–3.2 GHz, efficiency cores 81–90% at 2.06 GHz, CPU 25.5 W; `pmset -g therm`: no thermal or
  performance warning (no throttling). Second pass: collate 50% and fastq 85% busy per part, the CPU 25–45% idle (the two are joined by a pipe and wait on each other).
- M5 Pro, first pass: 6 readers at about 138% each (827%) and collate 172%: about 10 of 18 cores; with 9 parts 92% busy.
- M1 Pro, Standard (`nice` 10, every core): 17% slower than Turbo, the Mac stays usable.
- A reader (samtools view with the name filter) takes about 1.3–1.4 cores whatever `-@` says: the filter runs in its main thread.
- samtools fastq compression, one thread, on 942 MB of collated BAM: -c 1 2.2 s / 232 MB; -c 2 3.3 s / 230 MB; -c 3 3.8 s / 224 MB; -c 6 14.2 s / 210 MB.
  About 13 CPU-minutes of compression for the whole file: not the limit.

Conclusions the lines support:
- More parts help until the cores are full; every part reads and decodes the whole BAM, so the decoding grows with the parts (6 and 9 parts on 18 cores: the same time).
- BAM on the internal disk and more fastq threads changed nothing on the M1 Pro (45:12 against 45:17): the run is limited by the processor, not the disk.
- The first estimate of a run's time from the other chip's rate scaled by the cores was right to 10% (M1 Pro 45 min × 10/18 = 25 min predicted, 22 measured).

## 2. Building GRCh38 from the 30x CRAM (minibwa, M5 Pro, Turbo)

| What | Total | Notes |
|---|---|---|
| One pipe (collate \| fastq \| minibwa) | 72:55 | the aligner used 5.9 of 17 cores |
| 4 parts unpacked first, each aligned, sorts after | 52:00 | unpack 8:06; aligning 34:00 at 16.6 of 17 cores; sorts 4; merge and markdup 5:03 |
| 4 parts, unpacking beside the alignment of part 1 | 65:12 | worse: part 1 aligned in 25:19 instead of 10:14 |
| 4 parts, each sort beside the next alignment | 50:42 | unpack 7:59; aligning 36:00; last sort 0:45; merge 5:03 |

Reading the CRAM once alone took 7:15, four readers together 8:06: the limit is reading the file, not the thread count.

## 3. Time estimates

`StepSpeedBook` keeps seconds per unit of weight for every step, per chip, in the one mode runs take since 26 November 2026 (steps timed in Turbo
before are kept and never used); `BundledResources/speedbook/stepspeeds.json` ships what was
measured, and a chip with none takes another chip's rate scaled by the cores. The first estimate of the M1 Pro run said 51 minutes (a mix of the two modes before
the modes were told apart); the run took 45.

## 4. The grid: `tools/bench.sh`

Times the unpack (view | collate | fastq, as a run does it) on a slice of a BAM or CRAM for every combination of pieces (`--parts`), fastq threads
(`--threads`) and collate files (`--files`), at normal or low priority (`--nice`), and appends one line per setting to `docs/measurements/bench.csv`
(wall seconds, peak memory of the samtools processes, slice MB per second). Run it on a Mac with the file at hand, nothing else running:

    tools/bench.sh ~/GenomeData/Kits/<kit>/<BAM or CRAM> --region chr21 --parts "2 4 6 8" --threads "2 4"      # a trial, a few minutes
    tools/bench.sh <file> --region chr1 --parts "2 3 4 6 8" --threads "2 4"                              # the grid: about half an hour

A CRAM needs `--reference`. The grid on two Macs gives the shape of the curve (where more pieces stop helping), not two points; add the line of each Mac to
the conclusions above. The same idea fits other tasks (align, export, health): one script per task, the same CSV columns.

## 5. The build grid: `tools/bench_build.sh`

The steps of a BAM build, with its own commands (unsorted-first, as below 64 GB), on a slice: `--region chr20` of the Person A BAM gives 7,040,398 pairs on both
Macs. Aligner threads (`--threads`), sort threads and memory (`--sort-threads`, `--sort-memory`), the alignment again with a sort beside it at each sort memory
(`--beside`, as a parts build sorts part i-1 while part i aligns), markdup once. Lines in `docs/measurements/bench_build.csv`. minibwa, GRCh38.d1.vd1, Turbo
priority (nice 0), nothing else of GenACGT running.

    tools/bench_build.sh <BAM or CRAM> --reference GRCh38.d1.vd1.fa --region chr20                 # about 15 minutes on an M5 Pro, 30 on an M1 Pro

minibwa alone, wall seconds (the index load, 1–4 s once its files are in the page cache, included):

| Threads | M5 Pro (18 cores, 24 GB) | M1 Pro (8P + 2E, 16 GB) |
|---|---|---|
| 4 | | 247 |
| 6 | | 167 |
| 8 | | 138 |
| 9 | 75 | |
| 10 | | 126 |
| 13 | 54 | |
| 17 | 45, 45, 45, 44, 45 | |
| 18 | 44 | |

minibwa at Turbo's threads (M5 Pro 17, M1 Pro 8) with `samtools sort -@ 8` of the previous part beside it, by the sort's memory per thread:

| Sort memory | M5 Pro, align s | M1 Pro, align s |
|---|---|---|
| none | 45 | 138 |
| 256M | 46, 47 | 166 |
| 384M | 51, 52 | |
| 512M | 54, 55 | 443 |
| 768M | 73, 96, 99, 119 | 1355 |

What was seen:
- The sort itself takes 3–8 s on this slice whatever its threads and memory: too small to compare sorts (a whole genome's sort is 0:45 to several minutes, section 2).
- Beside a big sort minibwa stays slow after the sort has ended (M5 Pro: 500–1100% CPU for the rest of the alignment against 1400–1700% alone); on the M1 Pro
  8 × 768M beside the 7 GB index swapped 6.5 GB and minibwa ran at 250% with 3 GB of its 9 resident.
- Three alignments back to back on the M5 Pro: 44, 45, 45 s, `pmset -g therm` no warning: not heat.
- The first M1 Pro thread grid (374, 269, 239, 221 s for 4, 6, 8, 10 threads) ran while Spotlight read the 10 GB reference just copied there
  (`spotlightknowledged` at about 90% of a core): the table holds the run made after it. Keep a Mac quiet (and a new file indexed) before a grid.
- markdup on the sorted slice: 5 s (M5 Pro), 10 s (M1 Pro).

Conclusions the lines support:
- A sort beside the aligner gets at most 256 MB per thread (`ResourcePlanner.besideAlignerSortMemory`): above it the alignment slows, on 16 GB by three to ten
  times. The app's plan gave about 330 MB on the M5 Pro and 256 MB (the floor) on the M1 Pro, so the 50:42 build of section 2 was near the good end.
- minibwa keeps gaining up to every core: M5 Pro 17 → 18 threads 2%, M1 Pro 8 → 10 (the efficiency cores too) 9%. Turbo uses 8 on the M1 Pro; 10 would be
  9% faster for the alignment alone, to be timed in a whole build (the pipe's fixmate and BAM writer, and the sort beside, need cores too).
- Aligning does not scale between chips by the cores: M5 Pro 45 s on 17 threads, M1 Pro 138 s on 8 (3.1 times, 1.8 by cores). The step book's scaling by cores
  (section 3, right to 10% for the unpack) would say 81 s for the M1 Pro's alignment: 40% short. A chip's own measures are needed for the aligner.

## 6. A whole GRCh38 build of a BAM on the M1 Pro (minibwa, Turbo, 19 November 2026)

Dante's 18.7x BAM (46.3 GB, 345.6 million pairs, 104 Gbp) realigned to GRCh38 on the M1 Pro (8P + 2E, 16 GB), Temp and
Results on its own SSD, the rules of commit 8377d52 onwards: four parts split by pair position, each part sorted alone after
its alignment (`HardwareProfile.sortsBesideAligner`: a Mac with efficiency cores). 3 h 03 min in all:

| Step | Time |
|---|---|
| Unpack in 4 parts side by side | 15:35 |
| Align parts 1–4 (minibwa, 8 threads) | 37:08, 37:52, 35:58, 37:59 |
| Sort each part alone | 2:03, 1:54, 1:47, 1:48 |
| Merge the parts and mark duplicates | 9:13 |
| Index, flagstat | 0:48, 0:44 |

- No pair was split between the parts. The app's first estimate before this rule was 10 hours (one pipe, the sort beside).
- The disk: 104.4 GB free at the start, 41 GB after the unpack (the parts' FASTQ, 63 GB), 13.0 GB at the lowest, at the end, when
  the merged BAM (46.2 GB) was written beside the sorted parts. The room check counted Temp's work only; it now counts the new
  BAM as well when Results is on Temp's disk (`DiskRoom.builtBAMPerGigabase`, 0.5 GB per gigabase).
- bwa mem on this kit, as recalled on this Mac: about 8 h to GRCh38, 13–15 h to T2T (not timed; a chr20 slice
  on both references is to check it).

## 7. bwa mem on the chr20 slice, GRCh38 against T2T (19 November 2026)

`tools/bench_build.sh --engine bwa` on the same 7.04 million pairs of Dante's 18.7x kit (rows of a147273 in
`measurements/bench_build.csv`, each Mac's GRCh38 rows first, then T2T's):

| | GRCh38 | T2T | beside a sort (8 × 256M), GRCh38 / T2T |
|---|---|---|---|
| M5 Pro, 17 threads | 313 s | 325 s | 424 s / 443 s |
| M1 Pro, 8 threads | 896 s | 927 s | 1,361 s / 1,987 s |

- The reference changes little on the slice (3–4%); the whole T2T build's longer time (about 6 h against 3 h 52 min on the
  M5 Pro) comes from reads the slice does not hold, most likely those T2T places in the centromeres and satellites GRCh38
  lacks (not checked).
- bwa mem is 2.9 times slower on the M1 Pro than on the M5 Pro (minibwa 3.1).
- Beside a sort that runs the whole time bwa mem slows by 35–40% on the M5 Pro, and on the M1 Pro by 52% (GRCh38) and 114%
  (T2T: its index was swapped out, 1.3 GB of 8 resident). The grid repeats the sort through the whole alignment, a worst
  case; in a build the sort beside is one part's, about two minutes. On 16 GB the rule stands: sort alone.
- The slice overstates a whole build: × 49 (345.6 million pairs) it says 4.3 h on the M5 Pro against 3 h 52 min measured,
  and 12.2 h on the M1 Pro against about 8 h recalled for this kit (bwa mem, then the sort alone).

## 8. bwa mem whole GRCh38 build of the 18.7x GRCh38 BAM on the M1 Pro (19–20 November 2026)

The 18.7x GRCh38 BAM of section 6 (built with minibwa) realigned to GRCh38 with bwa mem on the same M1 Pro, GenACGT's own
bwa command (`-t 8 -K 100000000 -Y -R …`), four parts unpacked side by side, Temp on the internal SSD, the output on the
4 TB disk. Started 16:12 on 19 November, finished 03:58 on 20 November: 11 h 46 min in all (706.1 min). The forecast the
evening before had been about 12 h 40 min, finishing near 04:50; the run ended about 50 minutes sooner.

| Step | Time |
|---|---|
| Build the bwa index (inside the run) | 41:53 |
| Unpack the BAM in 4 parts side by side | 14:42 |
| Align parts 1–4 (bwa mem, 8 threads, one part at a time) | 2:51:35, 2:32:25, 2:34:04, 2:31:48 (10:29:52 together) |
| Sort each part by position | 1:47, 2:01, 1:54, 1:54 |
| Merge the parts and mark duplicates | 10:15 |
| Index, flagstat | 0:48, 0:46 |

- Mean coverage of the output: 18.9x (read length 93).
- Disk (free space, `diskpeak2.sh` once a minute): 106.7 GB at the start, 16.3 GB at the lowest (20:01), 106.3 GB at the end.
  The lowest point is about 90 GB used.
- Against section 6, the same kit's alignment takes 10 h 30 min with bwa mem and 2 h 27 min with minibwa (37 min per part,
  8 threads each). Part 1 is 2 h 52 min here against 37 min there, so the aligner is the difference, not the thread count.
- Recalled about 8 h for GRCh38 with bwa mem on this Mac (the shell history: `-t 8`, the sort in the pipe).
  This timed run is 11 h 46 min with the index built, and 11 h 04 min without it. The 8 h is not reproduced on this M1
  with this BAM; it may have been another kit or another machine.

## 9. bwa mem flags and threads on the M5 Pro, chr20 of the Person A kit (20 November 2026)

Align only, bwa mem against GRCh38, 14,193,085 read pairs of chr20 (the Person A kit, 93 bp), on the M5 Pro (18 performance
cores), run one after another from 04:00 to 04:30 GMT with nothing else aligning:

| Setting | Threads | Time |
|---|---|---|
| A: v4 shape (no `-K`, no `-Y`) | 8 | 611 s |
| B: GenACGT flags (`-K 100000000 -Y`, fixmate) | 8 | 610 s |
| A: v4 shape | 17 | 311 s |
| B: GenACGT flags | 17 | 310 s |

- The flags make no difference here (611 s against 610 s). The thread count does: 8 to 17 threads halves the time.
- Scaled to the whole 18.7x kit (about 691 M reads, about 49 times chr20's reads), this is about 8.3 h at 8 threads and about
  4.2 h at 17 threads, align only. The M1 Pro took 10 h 30 min for the same kit's alignment at 8 threads (section 8).
- So the 8 h recollection is not explained by the flags. Either it was a run with more threads on the M1, or a smaller kit
  (the Person B kit has about 20% more mapped reads than this one), or the 8 h did not include the alignment's full time.
- The test's scratch files were removed (`~/GenomeData/WGS/temp/v4test`).

## 10. The reference on an external disk (minibwa, M5 Pro, 20 November 2026)

The GRCh38 minibwa index (FASTA 3.15 GB, `.mbw` 6.22 GB, `.l2b` 0.78 GB, `.fai`) copied without the page cache
(`F_NOCACHE`) to the Mac's internal SSD (Apple SSD AP1024Z, 1 TB) and to an external 4 TB NVMe disk over PCI-Express (a
Thunderbolt or USB4 enclosure, APFS, 85% full), then 3,000,000 read pairs (6,008,854 reads, about 0.9 Gbp: windows of 100 kb
along chromosomes 1–22 and X of a 18.7x genome, so spread over the whole genome) aligned with `minibwa map -t 17 -Y`, output
counted, nothing else running:

| Reference on | Cold index | Warm index |
|---|---|---|
| internal SSD | 17.9 s | 17.7 s |
| external NVMe | 19.2 s (+7%) | 18.8 s (+6%) |

- Copying the 10.2 GB wrote at 2.7 GB/s to the external disk and 4.6 GB/s to the internal one.
- The slowdown is about 6–7%, and a cold index costs nothing more than a warm one: the index is read in a few seconds,
  and the alignment itself is not limited by the disk. Peak memory 8.75 GB.
- Limits: one run of each (the spread between the two cold and the two warm ones is under 1 s), a fast external disk (a
  QLC disk was not tried here), 18 s of alignment, not a whole build.
- Superseded for Temp (25 November 2026, M5 Pro, `runs.csv`): sort and markdup of a 28.8 GB unsorted BAM took the same time
  on the internal SSD (8.8 min) and on two Thunderbolt NVMe disks, the QLC Crucial P310 87% full among them (8.7 min): the
  work is bound by the processor, not the disk. Settings now warns of an external Temp only on USB (`DiskLink`).

## 11. Standard against Turbo on an M1 Pro, 16 GB (20 November 2026)

The aligner alone, as the two modes set it on a chip with 8 performance and 2 efficiency cores: Turbo `minibwa map -t 8`
at normal priority (the performance cores only), Standard `-t 10` under `nice -n 10` (every core, a lower priority).
The same 3,000,000 read pairs (6,008,854 reads, windows along chromosomes 1–22 and X of an 18.7x genome) against GRCh38,
the index warm, each mode twice, alternating, 40 s apart, nothing else asked of the Mac. 12 s into each run a probe
started and for 45 rounds timed a short CPU burst (1.5 million additions in Perl) and the start of a program
(`/usr/bin/true`), 0.4 s apart: what a person working on the Mac would meet.

| | Alignment | CPU burst, median / p95 | Start a program, median / p95 / max |
|---|---|---|---|
| Nothing running | – | 80 / 85 ms | 3.5 / 4.5 / 4.9 ms |
| Turbo, run 1 | 53.8 s | 43 / 51 ms | 4.3 / 9.3 / 19.7 ms |
| Turbo, run 2 | 54.1 s | 43 / 48 ms | 4.4 / 8.3 / 12.3 ms |
| Standard, run 1 | 50.8 s | 43 / 60 ms | 6.3 / 30.2 / 68.4 ms |
| Standard, run 2 | 51.6 s | 43 / 58 ms | 7.8 / 44.8 / 103.7 ms |

- **Standard is the faster of the two here** (51 s against 54 s, 5%): ten threads beat eight, though they run at a lower
  priority. Turbo is not "the fastest" on this chip. (A first Turbo run with a cold index took 65 s.)
- **A CPU burst is not slowed by either mode**: it runs in 43 ms under load against 80 ms on the idle Mac, where the
  Mac's own clock is low until something asks for it. The tail is a little longer under Standard (p95 58–60 ms against 48–51).
- **Starting a program is slower under Standard**, where it counts the tail: p95 30–45 ms and at worst 104 ms, against
  8–9 ms and at worst 20 ms under Turbo. Turbo keeps the two efficiency cores free; Standard fills them too and, at a lower
  priority, still leaves a person's new process waiting for a core now and then. Both are under a tenth of a second.
- Limits: one machine, two runs of each mode, 52 s of alignment, a synthetic probe and no person at the keyboard; the
  aligner alone, not a build (the sort, the markdup, and the collate steps, which make the real load, were not run); the
  Mac's memory was not under pressure (peak about 9 GB of 16).

## 12. A whole small build, Standard against Turbo, on an M1 Pro with 16 GB (21 November 2026)

Section 11 measured the aligner alone. This is the whole build GenACGT runs below 64 GB: `minibwa map -Y`, `samtools fixmate`,
an unsorted BAM, `sort` (8 threads, 512 MB each, level 1), and `markdup`, with the same start-a-program probe running beside it.
The reads are one lab kit (MGI DNBSEQ-T7, 150 bp pairs, 26,520,078 pairs, a hybridisation-capture library of ancient DNA, so
only a small share maps), against GRCh38 on the internal SSD. Standard: 10 threads, nice 10. Turbo: 9 threads, normal priority.
Two runs of each, alternating (Standard first in round 1, Turbo first in round 2); the script is `full_build_bench.sh`.

| Run | Align | Sort | Markdup | Total | Start a program p50 / p95 / max |
| --- | --- | --- | --- | --- | --- |
| Standard, round 1 | 223 s | 22 s | 49 s | 294 s | 8.5 / 42.3 / 153 ms |
| Turbo, round 1 | 211 s | 21 s | 50 s | 282 s | 8.7 / 53.6 / 162 ms |
| Turbo, round 2 | 215 s | 21 s | 50 s | 286 s | 8.5 / 54.9 / 173 ms |
| Standard, round 2 | 213 s | 21 s | 50 s | 284 s | 8.0 / 41.3 / 142 ms |

- **The two modes took the same time** (Standard 284–294 s, Turbo 282–286 s: within 4%). Standard's ten threads at a low
  priority were 5% faster on the aligner alone in section 11 and are not faster here.
- **Starting a program** took 8–9 ms at the median in both; the tail (p95) was a little longer under Turbo here (54–55 ms against
  41–42 ms), the other way round from section 11's aligner-only runs (Turbo 8–9 ms, Standard 30–45 ms). So the two sections do not
  agree on which mode leaves the Mac more responsive; every number is under a fifth of a second.
- Limits: one machine, two runs of each mode, a kit where few reads map (a whole-genome kit loads the sort and markdup far more),
  a synthetic probe, no person at the keyboard. Not enough to prefer one mode on this chip by speed.

## 13. Exports: the chip's pileup without indels, and pieces that end in any order (M5 Pro, 22 November 2026)

HG002's chromosome 20 at 30x (GRCh37), the 23andMe v5 positions on it (14,774), one process each.

- With indels, 30 positions carry a second record (an indel starting at the SNP), and the microarray tables kept the last
  one: 27 SNPs called at 4 reads or more became `--` (about 0.2% of the chip, some 1,200 SNPs a genome). With `-I` the
  SNP records come out byte for byte the same and the pileup takes 7.55 s, not 8.33 s. The panel step now reads no
  indels, and `MicroarrayExport.parseCalls` keeps a position's first record.
- Piece size for the whole-genome calls, 8 side by side: 20 Mb pieces cost 116 CPU-seconds, 10 Mb 122 (+5%), 5 Mb 124
  (+7%), with the same records. Smaller pieces would shorten the last wave but cost about what they save, so the pieces
  stay at 20 Mb.
- The engine waited for its pieces in order (`PipelineRunner.runChains`): a new piece started only when the oldest
  running one ended, so cores that had finished sat behind a slow piece (a centromere's empty stretch next to a full one,
  the chip chunk holding chrM at thousands of reads, ClinVar's pieces of unequal weight). Now the next piece starts as any
  one ends (a task group); the genome strip is drawn from the pieces done and running (`PieceProgress`), not the first N.
  Test: one 3 s piece and eight of 0.2 s, two at a time, take 3.2 s (in order: 4.4 s).
- On the whole 18.7x GRCh38 BAM (46.5 GB, 167 pieces, 18 at a time, the calls alone, no concat): 387 s and 385 s against
  402 s in order, 4% sooner, the same 4,845,303 records. The pieces' own times add up to 6,765 s, so 376 s is the floor
  at 18 side by side: what is left of the last wave is 3%, and ordering the pieces longest first would win no more than
  that. (In order the pieces' sum was smaller, 6,246 s: fewer ran at once, so each ran faster.)
- ClinVar's 286,096 sites on the same BAM, 24 pieces, 12 at a time: 11 s either way (15 s the first time, the disk's
  cache cold); its pieces are even (4.0–5.8 s), so the order they end in wins nothing there. Reading the health sites
  from a gVCF instead of the BAM would save these seconds and AlphaMissense's half a minute, no more: not done.

## 14. The whole main path on one 30x kit, timed at night (M5 Pro, 23 November 2026)

`tools/validate/full_timing.sh` ran `FullPathTiming` from 01:00:14 to 03:39:28 on Kit-A (30x, two FASTQ files of
34 GB each) and then on a lab CRAM (123456, 38.2 GB, read from the external 4 TB disk). Every step passed. The seven steps
took 9,543 s; the test took 9,548 s.

| Step | Time |
|---|---|
| FASTQ → GRCh38, minibwa, sorted, duplicates marked | 3,084 s (51.4 min) |
| gVCF, then 23andMe v5, GEDmatch, and the panel VCF read from it | 689 s (11.5 min) |
| T2T candidates, minibwa against the whole T2T, every read | 2,765 s (46.1 min) |
| Candidates → T2T BAM, bwa mem, sorted | 637 s (10.6 min) |
| Y and MT cut for YFull, from the candidates' BAM (405 MB) | 2 s |
| GRCh38 BAM → FASTQ, 6 parts | 951 s (15.9 min) |
| CRAM 123456 → FASTQ, 6 parts, with its reference | 1,415 s (23.6 min) |

- The first step took 51 min. The bundled speed book's figure for a 30x Nebula CRAM to GRCh38 on an M5 Pro, 24 GB, is 94 min
  (`BundledResources/speedbook`); it is a different kit and input, so the two are only roughly comparable.
- The T2T candidates took 46 min against the 40 min in `docs/CANDIDATES.md`.
- The gVCF and chip files: 689 s for 30x, against 458 s for the 18.7x BAM of 22 November: 1.6 times the reads, 1.5 times the time.
- The Y and MT cut reads the candidates' BAM, not the genome, so its 2 s is a floor, not the cut of a whole genome.
- The BAM → FASTQ step took 15.9 min, against 12.0 min for a 46.5 GB BAM on 19 November. The test deletes its BAMs, so this
  one's size was not kept and the two cannot be compared yet.
- The export files are named `GIAB_HG002_…` (the validation harness's naming, not the kit's): they are not a result for this kit.

## 15. Unpacking an index or a genome on every core (M5 Pro, 25 November 2026)

On the M1 Pro the minibwa index of GRCh38 stood at "unpacking and checking it" for minutes after its download: /usr/bin/tar
-xJf decodes xz on one core (tar at 99% CPU, 1.8 GB of 7 GB out in a minute). The mirror's archives are packed in
blocks (GRCh38's minibwa index: 278 of 24 MB), which xz can decode side by side. macOS ships liblzma 5.4 or later with
its threaded decoder, so GenACGT now decodes with it and hands tar the plain tar on its standard input (`XZArchive`; no
xz binary in the bundle: Homebrew's asks for macOS 27).

| GRCh38 minibwa index, 4.08 GB packed, 6.97 GB out | time |
| --- | --- |
| `xz -dc -T1` (as tar -xJf decodes), to /dev/null | 107 s |
| `xz -dc -T0`, to /dev/null | 7.3 s |
| `XZArchive.extract`, the two files written | 9.2 s |
| SHA-256 of the archive (before it) | 7 s |

The genomes from the mirror (.tar.xz) unpack the same way; the GDC's gzip stays with tar. An archive packed in one
block decodes on one core whatever the decoder.

## 16. This Mac's speed test, and the M1 Pro's T2T build again (28 November 2026)

Why: a Mac the app opens on for the first time carried the measured builds of other Macs to itself by a table of chip
generations (`ChipSpeed`), and an M1 Pro's T2T build came out at 11,393 s where it took 15,822 s (28% short). The speed test
(`Calibration`) measures what the table guessed: minibwa and bwa mem on every core over a made-up 32 Mb genome (eight 4 Mb
contigs, a fifth of it copies of 300 bp and 6 kb repeat families changed 2-15%), 600,000 pairs of 150 bp (180 Mbp), then
`samtools sort` of minibwa's BAM, then Temp's disk written (synced) and read past the cache in 8 MB blocks.

| Mac | minibwa | bwa mem | sort | Temp writes | Temp reads | whole test |
|---|---|---|---|---|---|---|
| M5 Pro, 18 cores, 24 GB, internal SSD | 2.58 s (70 Mbp/s) | 4.72 s (38 Mbp/s) | 0.25 s | 8,055 MB/s | 9,763 MB/s | 35 s |

Three runs on the M5 Pro agree within 2% (minibwa 2.58, 2.60, 2.58 s; bwa 4.53, 4.56, 4.72 s). An 8 Mb genome without
repeats ran bwa ten times faster than on T2T and was dropped. The test fits in the chip's caches, so it measures cores and the
disk, not memory: the M1 Pro's 16 GB under a T2T index is a factor only its own builds tell.

The M1 Pro's T2T build of the Dante kit's 57 GB FASTQ, again, with Temp on the internal disk (on 27 November it was on the
2TB Thunderbolt disk) and each tool's user and system time read every minute (`ps -o utime,stime`): after 25 minutes minibwa
had 115.5 min user and 43.1 min system (27% system), 6.3 cores busy, and wrote its unsorted BAM at 0.52 GB a minute (about
0.36 on 27 November).

| M1 Pro T2T build, same 103.8 Gbp | Temp | align | min per Gbp | system share |
|---|---|---|---|---|
| 26 November (55.9 Gbp, another FASTQ) | 2TB Thunderbolt | 76.8 min | 1.37 | not measured |
| 27 November | 2TB Thunderbolt | 235 min | 2.26 | not measured |
| 28 November, morning | internal | 139.6 min | 1.34 | 15% (whole run) |
| 28 November, afternoon | internal | 226.5 min | 2.18 | 31% (whole run) |

Temp's disk does not set the aligning's pace: the fastest runs were on either disk, and the aligner writes about 10 MB/s.
Memory does: in the afternoon `kernel_task` took about 270% of the processor, free pages were near none, 8.7 GB sat in
the compressor (swap only 0.97 GB), and minibwa got 4.5 cores. The same Mac and FASTQ took 1.34 or 2.18 min per Gbp by
what memory held besides the index (the file cache of a 57 GB read and an 83 GB write). The speed test fits in the caches
and cannot see this, so the M1 Pro's score (minibwa 4.59 s, bwa 11.17 s: per core within 1% of the M5's for minibwa) is
not shipped: it would carry the M5's builds to the M1 at 8,924 s, where the table's 11,393 s is nearer what the M1 takes.
A Mac's own runs correct it (`macFactor`).

Both runs failed at sort's 33rd part: the internal disk was full (173.6 GB free at the start; the unsorted BAM 83.1 GB,
0.80 GB per Gbp; 32 parts 81.8 GB more; 9.3 GB left), and APFS answered the next write with "Operation timed out", not
"No space left". The room rule had asked 1.7 GB per Gbp (176 GB) and passed; it is now 2.4 (`DiskRoom.wholeBuildPerGigabase`),
so this kit's work goes beside Results on that Mac.

The third run, the same night, with the work beside Results on the 2TB Thunderbolt disk (the room rule of 2.4 GB per gigabase
asked for 248 GB and sent it there) and only Safari open: it succeeded. Aligning 2 h 17 min (137 min: the morning's 140 with the
internal disk, and the evening's 226 with the memory compressed), sort 13 min, markdup 13 min, index and flagstat 47 s each: about
2 h 46 min in all. System share 14%, as in the morning and against 31% in the evening. The aligning does not depend on the disk
the work is on; memory decides it. The sort is the step the disk does affect, and it was measured on the external disk only.

## 17. htslib with libdeflate (M5 Pro, 24 GB, 5 December 2026)

samtools and bcftools 1.25 built with libdeflate 1.26 inside htslib (`docs/TOOLS.md`), against the same tools with zlib,
on GIAB's HG002 chromosome 20 at 30x (1.2 GB BAM). The input to the sort was the BAM sorted by name and put through
`fixmate -m` (level 1), as a build hands it on; every step with the flags `Pipelines` gives it; two rounds each, the same
to a tenth of a second.

| Step | zlib: wall, CPU | libdeflate: wall, CPU |
|---|---|---|
| sort -@ 16 -m 768M -l 1 | 3.3 s, 33.2 s | 3.0 s, 19.9 s |
| markdup -@ 18 | 6.9 s, 112.1 s | 4.4 s, 57.6 s |
| index, flagstat, view -c (-@ 18; file in the page cache) | 0.55 s each | 0.55 s each |
| view -c -@ 4 | 0.94 s | 0.88 s |
| unpack in four parts (view -e, collate -u -O, fastq -c 1), side by side | 12.5 s | 10.3 s |
| bcftools mpileup -q 20 -Q 20 \| call -mv, chr20 (`hg002_chr20.sh`) | not timed | not timed; the same calls |

- The same data: every read of the final BAM (samtools view, md5), markdup's statistics, flagstat, the count, the FASTQ
  of the unpack, and the 98,028 calls of chromosome 20 (md5 of the records); SNV 99.43% / 99.26%, indel 95.6% / 93.8%
  against the truth, as in VALIDATION.md. Only the compressed bytes differ: the level-1 sorted BAM 9% smaller (1.38 against
  1.51 GB), so a build writes less into Temp; the final BAM 0.4% smaller.
- What it is worth on a genome: markdup's CPU halves and its time falls by about a third, the sort's CPU by 40% (its time is
  its merge's), the unpack of a lab BAM by about a sixth. Reading a file already in the cache is bound by the reader, not the
  inflating. A whole 30x build on the M1 Pro (sort 13 min, markdup 13 min, section 16) is to be timed again.
- hs37d5 is no longer on this Mac (released after the CRAMs it read became FASTQ): the check called chromosome 20 against
  UCSC's hg19 chr20, which is GRCh37's chromosome 20 base for base (63,025,520 bases, named 20).

## 18. Sort, markdup, and the index in one pipe (M5 Pro, 24 GB, 5 December 2026)

The aligning writes an unsorted BAM on every Mac (the person's rule); what follows it was three steps that each wrote or read
the whole file: `sort -l 1 -o sorted.bam`, `markdup sorted.bam out.bam`, `index out.bam`. Now one pipe for a single lane or a
one-pipe realign: `sort -u -o - unsorted.bam | markdup --write-index - out.bam##idx##out.bam.bai`. HG002 chromosome 20 at
30x, the unsorted BAM of `fixmate -m` (1.8 GB) as the aligning leaves it, samtools 1.25 with libdeflate, three rounds each:

| | Round 1 | Round 2 | Round 3 |
|---|---|---|---|
| sort, markdup, index | 7.75 s | 7.63 s | 7.69 s |
| sort -u \| markdup --write-index | 6.54 s | 6.35 s | 6.36 s |

17% less time, and no sorted BAM in Temp (1.4 GB here, about 70 GB for a 30x genome). The reads of the result (md5 of
`samtools view`), flagstat, markdup's statistics, and a region read through the index are the same; the .bai's bytes differ
only by the header's @PG line, which moves every offset by 24 bytes. Lanes and parts keep their sorts and the merge into
markdup, which now writes the index too (the Index step, 48 s on a 30x genome on the M1 Pro, section 6, is gone). The YFull
candidates keep their sort in the aligner's pipe (the person's word), then markdup, which writes their index.

## 19. AlphaMissense through the map of its blocks (M5 Pro, 24 GB, 5 December 2026)

AlphaMissense_hg38.tsv.gz (643 MB, 71,697,556 lines) is BGZF and sorted by chromosome (as text: chr1, chr10…) and
position. Every report used to read it whole: `gzip -dc | awk` with the variants' keys in a hash. Now a map of its 84,063
blocks (each block's first whole line: chromosome and position; Kit `AlphaMissenseIndex`) is made once, and a report
inflates only the blocks its variants fall in, groups of them on every core.

| | Time |
|---|---:|
| gzip -dc \| awk, 20,485 keys (one in 3,500 of the table's lines, a genome's worth) | 85.6 s |
| the map, made once (each block's first 8 kB inflated) | 1.4 s |
| the map, read when kept | 0.03 s |
| the lookup through the map, the same keys | 3.2 s |

The same 21,044 lines, byte for byte and in the same order. A made-up table cut into 997-byte blocks (every line split
somewhere) gives what reading it whole gives, the first and last lines too: the empty block that ends a BGZF file once
took the last place's search and found nothing, so a block with no line of its own now takes the next block's place.

## 20. libdeflate in the app itself (M5 Pro, 24 GB, 5 December 2026)

The person's rule: libdeflate, faster than zlib in samtools (section 17), is used wherever GenACGT inflates or packs data
itself (Kit `Deflate`, `BGZF`; C target `CLibdeflate`). Release builds, three rounds where timed:

| | Before | Now |
|---|---:|---:|
| The database's packed rows, 64 MB of text: pack | 1.52 s (Apple's .zlib) | 0.59 s, 7% smaller |
| The same: unpack | 0.35 s | 0.09 s |
| AlphaMissense's map of 84,063 blocks (made once) | 1.4 s (zlib, first 8 kB of each, one core; test build) | 0.17 s (every core) |
| AlphaMissense lookup, 20,485 keys | 85.6 s (gzip \| awk) | 0.28 s |
| AlphaMissense's coding stretches (made once) | 94.3 s (gzip \| awk) | 2.4 s |

The same bytes: the lookup's 21,044 lines and the 178,271 coding stretches equal what gzip | awk writes, byte for byte;
rows packed by Apple read through libdeflate and the other way round; .gz files read in the app equal gzip -dc's text
(plain, joined members, BGZF; a cut file is no file). The kept regions_hg38.tsv of 11 November had 178,497 lines: made
by an earlier program that split stretches exactly 101 bases apart, where no AlphaMissense position lies, so the bases
read are the same. Section 19's 3.2 s lookup was a debug (test) build.

## 21. The app's own memory (M5 Pro, 24 GB, 5 December 2026)

GenACGT's process alone (its tools are processes of their own), as Activity Monitor counts it (`footprint`), on a test
store with the self-test's kits. At rest it held 300–350 MB, 340 MB of it "Malloc Large (empty)": pages the allocator kept
after a burst at launch, no live data of GenACGT's (its live allocations came to under 1 MB). malloc_history's VM events
named the burst: `ArtifactRecord.fastqLane` → `FASTQSizer.estimateRecords`, asked while pages draw (Make, Build BAM,
Export, the goals), each asking a 4 MB read and a 16 MB inflate, 240 of them in 40 seconds. Kept per file now.

| | Before | After |
|---|---:|---:|
| Launch peak | 505–530 MB | 177 MB |
| At rest, a minute after launch | 300–350 MB | 80 MB |
| Self-test (builds, exports, haplogroups, reports) | 92–518 MB | 3–278 MB |

Not measured on the real kits database (the rule: never test against it); with dozens of kits the figures may be higher.

## 22. Temp, libdeflate 1.27, and sorting in the aligner's pipe (M5 Pro and M1 Pro, 6 December 2026)

PersonC's FASTQ (Sequencing.com, MGI, 154.3 Gbp) built to GRCh38 with minibwa twice, the same Mac and plan, libdeflate 1.26
then 1.27: 54.3 and 54.4 minutes (aligning 39.6 and 39.9, sort into markdup 13.0 and 12.8, flagstat 1.7 and 1.7). 1.27
takes about a fifth less CPU in sort and markdup on HG002 chromosome 20 (88 → 73 s, 62 → 47 s) with the same bytes, but
the whole build did not get shorter: the cores were not what that step waited for.

Temp, sampled each minute in the second build: the disk went from 437 GB free to 255 at the lowest (182 GB in all, the
46 GB BAM included); Temp itself peaked at 168 GB at the end of sort's reading, when the unsorted BAM and every part of
the sort lie side by side (1.09 GB per Gbp). The room rule asked 2.4 GB per Gbp for Temp and 0.5 for the BAM, 447 GB,
and refused the build with 385 GB free: it is now 1.8 (twice Dante's unsorted BAM of 0.80 per Gbp, the worst kit known,
and an eighth more). The unsorted BAM is now emptied as soon as sort writes its first byte (`Pipelines.emptyOnceSorted`:
truncated, since samtools holds it open), so while the parts merge it no longer lies beside them and the output.

The unsorted BAM's compression level (HG002 chromosome 20, 4.19 GB uncompressed): level 1 1.804 GB, level 4 1.759 GB
(2.5% less) for 70% more CPU. Level 1 stays.

Sorting in the aligner's pipe against an unsorted BAM sorted after (`tools/validate/pipe_sort_test.sh`, HG002
chromosome 20 at 30x from its FASTQ to GRCh38, three rounds; every variant on both Macs gave the same records, flagstat,
and duplicates):

| | M5 Pro (18 threads) | M1 Pro (10 threads, 16 GB) |
|---|---|---|
| unsorted BAM, then sort \| markdup (now) | 32.0, 31.9, 34.1 s; peak 2.8 GB | 93.3 (cold), 70.6, 70.1 s; peak 3.9 GB |
| the same, the unsorted BAM emptied | 32.1, 32.1, 32.2 s; peak 1.7 GB | 82.7, 98.2, 69.9 s; peak 2.9 GB |
| sort in the pipe, 2 threads × 1 GB | 32.3, 32.6, 32.6 s | 188, 215, 152 s (swaps) |
| sort in the pipe, 4 threads × 256 MB | 27.4, 26.9, 26.9 s; peak 2.3 GB | 70.1, 67.0, 70.5 s; peak 2.3 GB |

- A sort in the pipe with 256 MB a thread (section 5's limit beside the aligner) was 16% faster on the M5 Pro and as fast
  on the M1 Pro, with no unsorted BAM written and read again; at 1 GB a thread it swapped on 16 GB and took twice as long:
  the hour remembered from earlier pipe sorts. On a chromosome the sorts hold much of it in memory, so the peaks here
  understate what a whole genome writes; a whole genome with the 256 MB pipe sort is the next measure, after the
  application (the person's word: the aligning does not sort until then).

## 23. The export's memory and time (M5 Pro, 24 GB, and M1 Pro, 16 GB, 7–8 December 2026)

PersonC's GRCh38 BAM (28.9x as named, 48.0x by its reads, 46.2 GB), one export of everything: 23andMe v5, GEDmatch, the
panel VCF, the whole-genome VCF, and the gVCF, in a test store (`APP_STORE`) with the BAM's clones as Source. Each run's log
says GenACGT's own memory after every step and, inside the panel step, after each part (`memoryNote`: what the app holds
and what is left once malloc gave freed pages back; the two were always the same, so what was measured is live data or
pages a few live allocations pin, not memory malloc only keeps).

| Change | Mac | Export | App's peak | Panel step: before → after its chunks → end |
|---|---|---:|---:|---|
| none (the CRAM, 16.3 GB) | M1 | 41.6 min | 636 MB | — |
| none | M1 | 33.9 min | 1,049 MB | 174 → 1,046 (one line) |
| integer keys, no second calls table (9205945) | M1 | 33.3 min | 905 MB | 254 → 384 → 905 |
| no second sort of the records (e63a739) | M1 | 43.6 min | 947 MB | 319 → 427 → 947 |
| the panel VCF streamed (ff5ecf4) | M1 | 43.4 min | 931 MB | 246 → 394 → 931 |
| the same, a fresh test instance | M5 | 12.5 min | 1,068 MB | 482 → 669 → 1,068 |
| the panel read without a String per field (d5c324b) | M5 | 12.6 min | 880 MB | 449 → 421 → 880 |
| the same, the log says which path the panel VCF took | M5 | 13.1 min | 934 MB | 292 → 400 → 934, "out of order" |
| only the header's contigs in the panel VCF (94e03a1) | M5 | 12.8 min | 550 MB | 252 → 400 → 520, "streamed" |
| the chip's genotypes sorted and small, the tables streamed (7368c0f) | M5 | 12.4 min | 459 MB | 287 → 314 → 377 |
| positions as integers, Y sites as positions alone (82afcd8) | M5 | 12.8 min | 459 MB | 219 → 244 → 284 |
| malloc's large cache off for the app and on for its tools | M5 | 12.6 min | 244 MB | 142 → 152 → 153 |
| the same | M1 | 43.4 min | 196 MB | — (151 at the step's end) |
| the BAM read before the CRAM (54675bb) | M1 | 33.3 min | 187 MB | — (151 at the step's end) |

- The streamed panel VCF had fallen back every time to gathering all 1,068,521 records and sorting them (+413 MB): 164 chip
  positions the hg19 → hg38 liftover places on unplaced contigs (14_GL000009v2_random 62, 4_GL000008v2_random 57,
  1_KI270706v1_random 25, Un_KI270742v1 20) have no rank among the 25 contigs the header declares, so the order check
  failed. Those lines were also outside the header: a VCF naming contigs it never declared. They are left out now.
- The M1's exports of 43 minutes read the kit's CRAM, made on 7 December at 17:57, and every one of 33 minutes the BAM:
  the sheet took the newest file of the build first. The panel step's `mpileup -R` makes about 53,000 region jumps a
  piece, and each decodes a CRAM slice: 11:11 against 2:42 (the gVCF step reads in order, 30:47 against 30:20). The
  export now takes the BAM of a build before its CRAM (54675bb). The run's log says a step's pieces now (`PieceTimes`):
  gVCF 167 pieces, 125 s median, 1.8–140 s, load 21.6 → 12.1; panel 40 pieces, 19 s median, 0.6–75 s; thermal nominal.
- With 7368c0f the panel step is no longer the peak (377 MB at most; the export's 459 MB is the gVCF step's), and the
  23andMe v5, GEDmatch, and panel VCF files are the run before's byte for byte but the date line.
- With 82afcd8 the panel step holds 284 MB at most. What is left is outside it: the app went from 72 to 324 MB in the three
  seconds the export started (sampled every 3 s), and the gVCF step adds about 130 MB more (459 MB, the export's peak).
- The rest was malloc's large cache: what the app freed in large blocks it kept as "Malloc Large (empty)" (175 MB dirty
  3 s into the export, in a debug build's vmmap; the live heap was the 46 MB panel and 14 MB of extra sites), and
  `malloc_zone_pressure_relief` returned none of it. A test program that made and freed large blocks held 1,179 MB, and
  1 MB with `MallocLargeCache=0`. The app is now launched with it (Info.plist LSEnvironment) and takes it out of its
  environment at once (`MallocLargeCache.keepToThisProcess`), since bcftools with it ran a gVCF piece in 65–66 s against
  55–57 (two rounds each): the first export with the cache off for everything took 14.8 minutes, its gVCF step 13:09.
  With the app alone: 12.6 minutes, gVCF 10:57, peak 244 MB, about 140 MB on every step, the files the same.
- Where the rest went (M5, 94e03a1): the dictionary of the chip's calls, 1,070,155 keys, +148 MB; the 23andMe table rendered
  as one text with a String per line and a sorted copy of the sites, +104 MB; the 638,466-site panel itself held about
  150 MB of parsing litter (75 MB after d5c324b; the sites are 72 bytes each, 46 MB).
- Time: the gVCF step is 86% of the export (10 min 57 s of 12 min 46 s on the M5, 30 min of 33 on the M1). One 20 Mb piece
  of it (chr20:20–40 Mb, mpileup | call --gvcf 1,4,10 as the export runs them) took 54.5 s; with BAQ off (`mpileup -B`)
  36.8 s, a third less, but 4,287 of its 124,380 variant records went and 3,746 others came: not adopted without
  `tools/validate/hg002_chr20.sh` against GIAB's truth.

## 24. The app's memory while kits are opened during a build (M5 Pro, 24 GB, 9 December 2026)

A 5.6-minute GRCh38 build of a Genopoisk kit (minibwa, six parts) said GenACGT's own peak was 552 MB. Its steps added
nothing of their own: the app went 191 → 307 → 490 → 552 MB in the three minutes in which the person opened six new kits
of the same delivery (08:50:26 to 08:52:01, from `created_at` in the database), and each new kit's first analysis runs a
Y search. Measured with `APP_SWITCH_KITS` (`SwitchMemoryTest.swift`: the folders opened as File › Open Kit… does, in a
test store, the footprint every second with the tools that run): the six samples' folders cloned into /tmp.

| What | Before | After |
|---|---|---|
| One Y search on a T2T file, its data alone (`callY` with no pileup), the app's peak over a bare process | +166 MB | +128 MB |
| the GRCh38 → T2T chain inside it (2.2 MB gz), loaded twice a search | 69 MB each | chrY's chains, about 0 (the text, 12 MB, while read) |
| YFull's tree / markers_hg38.tsv / yleaf's markers (left on 24 December 2026) | 40 / 26 / 21 MB | the same |
| six kits opened 15 s apart, peak (37 MB at the start) | 203–240 MB | 190–193 MB |
| six kits opened 3 s apart, peak; Y searches running at once | — | 225 MB; never more than one |
| `yStates` kept in memory with every searched kit's results | about 3 MB a kit | none when the reads are kept |

- `ChainFile(text:only:)` keeps the chains of the contigs asked for and skips the others' blocks as it reads, line by line
  with no array of every line (the whole chain read that way held 32 MB, not 69). A Y search and the export's Y sites
  read chrY's alone; the export's hg19 → hg38 liftover still reads the whole chain.
- Y searches take turns app-wide (`HaplogroupFinder.yTurns`, Kit `TurnGate`): during a build every search runs far
  longer than its 5 s, and searches started one after another held their data together.
- Left: about 20 MB for a few seconds after the last search with no tool running (the calls' own work), and the app's
  90 MB at rest after the six kits.

## 25. Sorting in bins (M5 Pro, 24 GB, and M1 Pro, 16 GB, 14 December 2026)

The aligner's records go into bins by position (`genacgt-bins split`, the reference cut by length into 255 stretches and one
bin for the reads that mapped nowhere), in place of `samtools view -b -1` writing one unsorted BAM. After the aligning each
bin is sorted whole in memory (`samtools sort -u -@ 2`), several side by side, and the sorted bins flow in order through FIFOs
into `markdup --write-index` (`SortBins`). Each bin goes as soon as its sorted copy has been read. The input of both ways was
the same: the kit's reads as the aligner's pipe hands them on (`collate | fixmate -m` of the kit's sorted BAM), so only what
follows the aligner differs. Work on the 4 TB external disk on the M5 (the internal had 191 GB free), the internal on the M1.

| What | Before: unsorted BAM, `sort -u \| markdup` | Bins |
|---|---|---|
| M5 Pro, PersonU's whole kit (Dante, 18.9x, 104 Gbp, 694 M records): writing after the aligner | 14.3 min | 12.9 min |
| — sort and markdup | 30.5 min (`sort -@ 12 -m 512M`) | 9.6 min (6 bins at a time) |
| — in all | 44.8 min | 22.5 min |
| — Temp at the peak | 179 GB (1.72 per Gbp) | 84 GB (0.81 per Gbp) |
| M1 Pro, chromosome 1 of the same kit (54 M records): in all | 104.9 s (`sort -@ 10 -m 512M`) | 86.2 s (4 at a time) |
| — Temp at the peak | 13 GB | 6 GB |

- The records were the same byte for byte (md5 of `samtools view`: 311b01eb… on the whole kit), and flagstat and markdup's
  statistics too. Two lanes binned give the lanes' merge read for read (`SortBinsTests`), save that `samtools merge` moves
  each read's RG tag to its end.
- The time goes in sort's merge of its parts from disk: the bins never make parts. The prototype's writer (zlib, one thread
  a bin) was the slower writer on the M1 (28 s against 16); `genacgt-bins` packs with libdeflate on several cores.
- `DiskRoom.binnedBuildPerGigabase` is 1.0. A BAM or CRAM realigned in parts still sorts each part beside the next one's
  aligning (0.61 GB per Gbp): the bins are not yet measured there.
- `samtools cat` reads every input's header before any record, so FIFOs fed by sorts that run a few at a time stopped;
  `genacgt-bins cat` opens its inputs one at a time.

### 25a. Whole builds in the app, Temp on the internal disk (15 December 2026)

The table above was measured with work on the 4 TB external disk (a Crucial P310, QLC, on Thunderbolt). With Temp on the
internal SSD the old way sorts much faster, and the bins' gain in time is small; their gain in disk stays.
Whole builds of PersonU's FASTQ (18.8x, 694 M records) to GRCh38 with minibwa, started by address
(`tools/validate/bins/README.md`, step 4); times from each run's log.

| Mac, way | Aligning | Sort and mark duplicates | Without the index | Disk |
|---|---|---|---|---|
| M1 Pro 16 GB, bins (all on the internal disk) | 2 h 12 min 22 s | 10 min 52 s | 2 h 23 min | free fell 147 → 78 GB |
| M1 Pro 16 GB, old way (FASTQ and BAM on a 2 TB Thunderbolt disk) | 2 h 7 min 13 s | 14 min 42 s | 2 h 22 min | |
| M5 Pro 24 GB, old way (FASTQ and BAM on the 4 TB) | 34 min 54 s | 8 min 45 s | 43.7 min | |
| M5 Pro 24 GB, bins (the same) | 33 min 36 s | 6 min 54 s | 40.5 min | about 70 GB of Temp in the failed runs |

- The M1's index was built there (no internet on that Mac): 41 min 24 s, `minibwa index -l`.
- M1: the two BAMs have the same records and flagstat (md5 of `samtools view` 0a53adec…, of flagstat 8b4793a6…).
- The sort step on an internal disk: 26% shorter on the M1, 21% on the M5. Against the external QLC disk (section 25) the
  old way's sort took 30.5 min on the M5, 3.5 times its 8.7 min here: Settings and the README now say to keep Temp on the
  internal disk, and no longer call a Thunderbolt disk as fast as the internal one.
- Two bins builds on the M5 failed at the sort step ("BGZF block too large"): the Dock's reading (`LiveReads`) opened the
  FIFO `s0005.bam` a tool had open, as it opens a BAM, and took bytes from markdup's stream. It opens plain files only now
  (`LiveReads.isSpecialFile`, 1fe7862); the third build passed.
- In those two failed builds the aligning took 56 and 64 min against 34, with the system's share of the CPU 17–20%
  against 2%: Apple Intelligence's on-device model (`TGOnDeviceInferenceProvider`) held 9.6 GB, and the 24 GB Mac
  compressed and swapped (swap 5 GB). Another app's memory can double a build's time.

### 25b. How many sorts at a time, and markdup per bin (M5 Pro, 15 December 2026)

PersonU's chr1–3 (151 M records) shuffled by name and split into 70 bins (`make_bins.sh`), the sort step alone with the
same total memory shared (`par.sh`):

| Sorts at a time | 4 | 6 | 8 | 9 | 12 | 18 |
|---|---|---|---|---|---|---|
| Sort step, s | 85 | 88 | 85 | 86 | 98 | 101 |

The md5 of the records was the same at every N. More sorts do not help: markdup is the step's bottleneck. It reads and
marks on one thread (its `-@` packs the output), about 1.8 M records a second. 12 and 18 are slower (less memory each).

markdup per bin (`perbin.sh`): each sorted bin marked on its own, 9 side by side, then joined. On chr1–3 no record's
flags differed from one markdup over all bins (0 of 151 M), so it went into the app (111656f), and **a whole kit showed
it wrong**: one record of 694 M (chr1:11,968,839, `87S63M`, a duplicate in one markdup, not in the bins) lay at the end of
the first bin (260 bins, about 11.97 Mb each). samtools finds duplicates by unclipped positions, and bins are cut by
POS, so a soft-clipped copy can sit in the next bin, where that bin's markdup does not see it. chr1–3 agreed only
because its 316 bins were cut elsewhere. Marking per bin would need the records within about 1 kb of each cut sorted
into both bins as context.

It would also gain little. With the bins' `drain` reading the whole sorted bin before it waits its turn (without that,
markdup after sort stood still on a full pipe and the bins were marked one at a time: 100–118 s), chr1–3 took:

| Bins at a time | 4 | 8 | 12 | 18 |
|---|---|---|---|---|
| markdup per bin, then packed on 18 threads (`par_markdup.sh`), s | 81 | 93 | 106 | 150 |
| one markdup over the bins in order (`par.sh`), s | 85 | 85 | 98 | 101 |

The cores are then all busy (sorts, markdups, and the packing share them). So the app keeps one markdup, sorts 4 bins at
a time (until 20 December 2026, section 35; was 8: as fast, half the memory), and starts each bin by the memory free at that
moment (`SortBins.sortsNow`). The whole kit's three M5 BAMs (old way, bins, and bins of 15 December before this) and the
two M1 BAMs have the same records (md5 of `samtools view` 0a53adec…) and flagstat (md5 8b4793a6…); the per-bin build's
were cb0426b6…, one duplicate fewer.

### 25c. The app as it now stands: 4 bins at a time, each started by the memory free (15 December 2026)

Whole builds of PersonU's FASTQ in the app (e2ac0ca and after; Temp on the internal disk):

| Mac | Bins | Aligning | Sort and mark duplicates | In all | Internal disk at the peak |
|---|---|---|---|---|---|
| M5 Pro 24 GB | 125, 4 at a time (1,287 MB each) | 34 min 3 s | 7 min 12 s | 41.2 min | |
| M1 Pro 16 GB | 183, 4 at a time (869 MB each) | 2 h 10 min 28 s | 11 min 24 s | 141.9 min | 54 GB less free (the BAM on the 2 TB) |

- Both BAMs have the records and flagstat of every other build of the kit (0a53adec…, 8b4793a6…).
- On the M5 the memory rule held one bin back for a while ("Memory was short at times: 3 to 4 bins sorted at a time").
- 4 bins against 8 (M5) and 5 (M1): 18 s and 32 s more of 7 and 11 minutes, with half and four fifths of the memory.
- The M1's tools spent 14% of their processor time in the system (2 h 45 min), the M5's 3%: see 25d.

### 25d. Where the M1's system time goes, and 2 sorts at a time on 16 GB (M1 Pro, 15 December 2026)

A whole build of PersonU on the M1 with f4eb00c (each step's costs in the log, `StepGauge`), sampled every minute with
`top` for the whole Mac:

| Step | Time | System share, the tools | System share, the whole Mac | Memory compressor |
|---|---|---|---|---|
| Aligning (minibwa, at most 7.9 GB) | 1 h 40 min 19 s | 5% (43 min of 15 h 26 min) | 9.1% | 148 M pages in, 139 M out (about 2.4 TB) |
| Sort and mark duplicates (176 bins, 4 at a time) | 11 min 23 s | 19% (16 min of 81 min) | 16.4% | 8 M in, 7 M out; swap 1.4 → 5.2 GB |
| The run | 111.7 min | 6% | | |

- The rest of the Mac's system time is kernel_task (about 0.28 of a core all through: compressing memory), the Dock,
  WindowServer, and Spotlight. The run's log counts only its tools.
- The same build at about e2ac0ca took 141.9 min (aligning 2 h 10 min, the tools 14% system). Since then the Dock draws
  15 frames a second and stands still when the screens are dark, and reads every 20 s in place of 6 (ef25d88, 6fea081,
  439083c). Not proved to be the cause: a build with the screen on and one with it dark would tell. They did (section
  29): the old Dock cost 2.6 minutes of the aligning, the screen on 9; neither is the half hour.
- The memory rule never held a sort back ("Memory was short" is not in the log): `kern.memorystatus_level` counts memory
  macOS can compress as free, and stayed at 75–84% while 60 MB were free.
- The sort step alone on chr1–3 (`par.sh`, `TOTAL=7248`, the M1's memory for 4 sorts): 4 at a time 129 and 128 s, 2 at a
  time 127 and 128 s, the same records (fb2dcfa6…), no swap. So a Mac whose plan has under 16 GB for the run sorts 2 at a
  time, each with twice the memory (until 24 December 2026, section 37).

### 26. What the app itself and the Dock cost while a build runs (M5 Pro, 15 December 2026)

Processor time of the Dock's process and GenACGT's, in share of one core, measured with `ps` over 90–120 s
(the Dock hidden, as its owner keeps it):

| | Dock | GenACGT |
|---|---|---|
| No work (two minutes after a launch) | 0.3% / 1.0% | 2.5% / 3.0% |
| A build aligning, before (30 frames a second) | 2.6% | 9.6% |
| The same, Dock at 15 frames a second | 1.3% | 9.6% |
| The same, with 6fea081 | 1.3% | 8.1% |

A profile (`sample`, symbols by `atos` from the build folder's unstripped binary) during the build found: the kit card
parsed twice a second for Active's kit ID (0.9% of a core, now read once per run), the processor's temperature
sensors found anew every 5 seconds (1.2%, now found once: 0.4%), the Dock's reads every 6 seconds (0.6%, now every 20).
What is left is SwiftUI redrawing the bottom bar, the run card and Active (about 1.8%), each a tenth of a percent or so.

At rest (no work; 10 minutes, the app open on a kit), the app spent 3.0% of a core, 2.1% with its window hidden: a
profile with the window hidden showed the bottom bar drawn again every 2 seconds, as the hardware monitor wrote each
new CPU sample, whether or not a window showed it; and Active's badge redrawn every second while it showed only
"Active". Now the monitor samples only while a GenACGT window is on screen, a run goes (its memory guard reads it), or
the Dock flows; Active ticks only while work goes on; `Store.isOverridden` is read once. At rest: **1.2%** of a core with
the window showing (the bar's numbers), **0.4%** with it hidden; the Dock's process 0.2%. Then the bar's numbers every 5 seconds at rest (2 while working, at once on a memory-pressure event) and the disks' free room every 2 minutes at rest: **0.8%** with the window showing (5 minutes).

### 27. samtools-rs 0.1.3 for the gVCF pieces (M5 Pro, 15 December 2026; PR 28)

gecube's Rust port (`bcftools mpileup-call`, pinned at bfc2714, built with `cargo build --release --locked`) against
the bundled `bcftools mpileup | call`, GenACGT's 20 Mb pieces of chr20, X, Y, and MT of four kits, all pieces at a time:

| Kit | bcftools | samtools-rs 0.1.2 | samtools-rs 0.1.3 |
|---|---|---|---|
| Sequencing T2T, 11.1 M records | 40.2 s (16.6 s system) | 37.5 s (278 s system) | 21.7 s (4.0 s system) |
| Dante GRCh38 18.8x, 7.8 M records | 42.1 s (20.8 s system) | — | 23.3 s (6.1 s system) |
| DNK ancient 0.6x, 0.37 M records | 3.0 s | 23.6 s (276 s system) | 0.8 s (0.6 s system) |
| Genopoisk Y capture, 0.41 M records | 6.8 s | 32.6 s (379 s system) | 3.5 s (0.7 s system) |

Every piece identical to the pipe's, the header's date aside (0 of 65). 0.1.2 spent about 20 s of system time per
piece whatever its size, so small kits were slower; 0.1.3 does not.

The whole-genome export as the Export sheet runs it (16 December 2026): PR 28's three commits on main (6de7d2d), the
export plan run by `PipelineRunner` (`SamtoolsRSWholeGenome`, the same plan the app starts), PersonU's GRCh38 BAM
(18.8x, 45 GB, on the external 4 TB), the gVCF, the whole-genome VCF taken out of it, 23andMe v5, GEDmatch, and the
panel VCF ticked together, Temp on the internal disk:

| Step | bcftools | samtools-rs 0.1.3 |
|---|---|---|
| Call every base of the genome (gVCF) | 7 min 1 s (CPU 1 h 54 min user, 6 min system) | 3 min 43 s (57 min user, 3 min system) |
| The VCF taken out of the gVCF | 12 s | 12 s |
| The panel's positions read from the gVCF | 1 min 20 s | 1 min 21 s |
| The whole export | 513 s | 315 s |

The gVCF (23,236,023 records) and the VCF (4,866,352) are identical record for record, their headers differing only in
the work folder's paths and the date; 23andMe v5 and GEDmatch differ only in their date line; the panel VCF is the same
file byte for byte.

A CRAM, which PR 28 still sends to bcftools (16 December 2026): GenACGT's own CRAM of a tellmeGen kit (GRCh38, 38.6x,
60 GB, on the external 4 TB), samtools-rs 0.1.3 reading it with the same reference.

| | stock tools | samtools-rs 0.1.3 | Same |
|---|---|---|---|
| gVCF pieces, chr20 (4 pieces at a time) | 49.1 s (167 s user, 9.5 s system) | 27.9 s (85 s user, 2.4 s system) | 4 of 4 |
| gVCF pieces, chr1 (13 at a time) | 58.3 s (683 s user, 38 s system) | 33.2 s (368 s user, 9.7 s system) | 13 of 13 |
| Make FASTQ over chr20, 4 parts (`view -e` \| `collate` \| `fastq -c 6`) | 22.2 s (216 s user, 13 s system) | 15.7 s (209 s user, 8.7 s system) | 12 of 12 files |

The regions as `tools/validate/gvcf_piece_rs.zsh` compares them now; the FASTQ by the app's 4-part commands over one
chromosome (its pairs with a mate elsewhere come out as singles). In FASTQ most of the CPU is packing the gzip output,
which both do with libdeflate, so the gain there is the CRAM's decoding.

Every samtools and bcftools command GenACGT runs, with the app's arguments, C against samtools-rs 0.1.3
(`tools/validate/samtools_rs_all.zsh` on PR 28's branch; 16 December 2026, M5 Pro, 8 threads): PersonU's chr20, X, Y,
and MT from the GRCh38 BAM (36 M reads), FASTQ and lane halves made from it, the tellmeGen CRAM's chr21.

| Command (as the app runs it) | C | samtools-rs | Same |
|---|---|---|---|
| `collate \| fastq` (Make FASTQ from a BAM) | 37.8 s | 23.3 s | yes |
| `view -e \| collate \| fastq` (one of 4 parts) | 30.9 s | 22.0 s | yes |
| CRAM `view \| collate \| fastq` | 13.4 s | 7.9 s | yes |
| CRAM `view` a region to BAM | 5.2 s | 4.2 s | yes |
| `cat` two lanes | 0.9 s | 0.3 s | yes |
| `fixmate \| sort -u \| markdup --write-index` (.bai) | 38.5 s | 39.2 s | yes (records; the BAM's @PG names the program) |
| `merge -u -c -p \| markdup --write-index` | 15.0 s | 17.9 s | yes |
| `sort -l 1` | 26.8 s | 29.5 s | yes |
| `import -1 -2` | 12.0 s | 20.6 s | yes |
| Fix Pair (`import -i -s \| collate \| fastq`) | 58.9 s | 67.8 s | yes |
| CRAM `idxstats` | 38.5 s | 46.0 s | yes |
| bcftools `mpileup \| call` (health, AlphaMissense, MT, a CRAM's gVCF piece), `view -e/-a/-T/-R`, `query`, `filter`, `index -t` | about the same | about the same | yes |
| `quickcheck`, `idxstats`, `flagstat`, `index`, `faidx`, `reheader`, `view -b -1` | about the same | about the same | yes |
| `merge --write-index`, `view -b --write-index` | | "option not supported" | no |
| bcftools `concat --naive` of the gVCF's pieces | | refuses: "Different headers" (only their command lines differ) | no |

Not in samtools-rs: CRAM output, `samtools mpileup`, `samtools coverage`, bcftools `convert --gvcf2vcf`. So it gains in
unpacking reads (1.4-1.7x) and in the gVCF's `mpileup-call` (2x), not in building a BAM, and is slower in `import` and
a CRAM's `idxstats`.

### 28. gecube's minibwa port (samtools-rs 0.1.3, bfc2714) against minibwa r429 (M5 Pro, 16 December 2026)

| | C minibwa | the port | Same |
|---|---|---|---|
| `index -l`, GRCh38 no-alt | 33.5 min, 9.8 GB (docs/INDEXES.md) | 29.9 min, 8.6 GB | .l2b and .mbw byte for byte |
| `index -l`, T2T-CHM13 v2.0 | 33.2 min, 11.3 GB | 28.7 min, 8.8 GB | byte for byte |
| `map -t 16 -Y`, HG002 chr20 30x (12.4 M records) | 21.5 s, 8.7 GB | 21.4 s, 9.5 GB | every SAM record |
| `map -t 16 -Y -K 50m` (the app's under 32 GB), twice | 20.4 / 20.6 s, 7.9 GB | 20.7 / 20.6 s, 8.6 GB | every SAM record |

The same index (so Zenodo's archives serve it) and the same alignments, at the same speed; the index builds 11-14%
faster in 1.2-2.5 GB less, but the aligning holds 0.7 GB more, which a 16 GB Mac feels. Not taken: no gain where the
time goes.

### 29. The M1's slower aligning: the screen, not the Dock (M1 Pro, 16 GB, 16 December 2026)

Three builds of PersonU (Dante, 18.8x, one lane) to GRCh38 with minibwa, one after another overnight, the M1 locked and
nothing else open (`ab_m1.sh`): the app of c318794 with the screen on and with it dark, then the app of e2ac0ca (its Dock
at 30 frames a second, reading every 6 s even while locked) with the screen dark.

| | Aligning | The tools' system share | Memory compressor, pages in | Sort and mark duplicates | Run |
|---|---|---|---|---|---|
| c318794, screen on | 1 h 44 min 7 s | 6% (55 of 15 h 52 min) | 207 M | 12 min 12 s (88 bins, 2 at a time) | 116.3 min |
| c318794, screen dark | 1 h 35 min 5 s | 3% (24 of 15 h 2 min) | 34 M | 12 min 17 s | 107.4 min |
| e2ac0ca, screen dark | 1 h 37 min 41 s | about 3% (the run's 32 min of 15 h 13 min) | not logged then | failed: a bin over 2 GB, fixed in c9843e6 | |

- The two finished builds wrote the same records (0a53adec…), the same as on 15 December.
- The old Dock costs 2.6 minutes of the aligning (3%), the screen on 9 minutes (10%): with the screen on the compressor
  moved six times the pages, most likely as the display's and WindowServer's memory left minibwa's 7.9 GB less room.
- Neither explains 15 December's 2 h 10 min (25d); what else held the M1's memory then was not recorded. The memory
  other apps hold is what has cost most so far (`MemoryAdvice`: a build about 60% longer on 28 November).

### 30. The export's tools reading a BAM or a CRAM: memory (M5 Pro, 24 GB, 16 December 2026)

The person's question: does an export from the CRAM take more memory? chr1, chr20, and chr21 of one 25.8x GRCh38 kit
(PersonP) cut into a BAM (5.3 GB) and a CRAM (2.6 GB) of the same reads, then read as the export reads them: 20
pieces of 20 Mb side by side, bundled bcftools 1.23, GRCh38 no-ALT. gVCF: `mpileup -f -r | call -m --gvcf 1,4,10`;
the panel: `mpileup -f -R <positions> -I | call -m`, the panel VCF's 72,372 positions on those chromosomes (its GRCh37
positions taken as GRCh38's: the same density of jumps). Each process's peak from `time -l`, the sum of all bcftools at
one moment sampled every 0.5 s. Script: the session's scratchpad `mem/run.sh`.

| Step | File | Wall | mpileup's peak, one process | All bcftools at once | call's peak |
|---|---|---:|---:|---:|---:|
| gVCF | BAM | 44 s | 277 MB | 2,835 MB | 7 MB |
| gVCF | CRAM | 46 s | 198 MB | 2,456 MB | 8 MB |
| panel | BAM | 5 s | 280 MB | 4,135 MB | 8 MB |
| panel | CRAM | 41 s | 312 MB | 3,438 MB | 7 MB |

- A CRAM costs no more memory: mpileup holds the chromosome's reference with a BAM too (`-f`, for BAQ and the indel
  model), so the sequence CRAM decoding needs is there either way. One process is 200–310 MB from both; the whole step,
  20 side by side, 2.5–4.1 GB. On a 16 GB M1 Pro with 10 pieces that is about 1.5–2 GB.
- What a CRAM costs is time where the reading jumps: the panel 8 times slower (41 s against 5 s; on the M1's whole
  export 11:11 against 2:42, section 23), the gVCF read in order the same. So the export keeps the BAM first.

### 31. A lab's CRAM read once when realigning it in parts (M5 Pro, 24 GB, 19 December 2026)

A paired BAM or CRAM is unpacked in 6 parts side by side. Each part used to decode the whole file and keep a sixth
(`samtools view -e '<pair key>' | collate | fastq`); now one decode feeds `genacgt-bins parts`, which sends each record to
its part by the same key (`((pos < mpos) * pos + (pos >= mpos) * mpos) % 100`), each part a whole BAM into a FIFO read by its
`collate | fastq` (`Pipelines`, when the tool is there; the filters otherwise).

| | wall | CPU | cores | output |
|---|---:|---:|---:|---|
| chr20 of a 28.9x CRAM, 6 filtered parts | 17.1 s | 221.8 s | 13.0 | reference |
| chr20, one decode into `parts` | 14.5 s | 102.8 s | 7.1 | FASTQ byte for byte the same |
| whole tellmeGen 38.6x CRAM, 6 filtered parts | 11.8 min | 11,113 s | 15.7 | |
| whole tellmeGen 38.6x CRAM, `parts` | 10.5 min | 5,385 s (−52%) | 8.5 | part 2 checked: the same reads |

- The CPU halves; the wall only −11%: each part's `collate` (its temporary files) is the limit now (open: task 12).
- In a whole build the unpack is 20–22% of a CRAM's time (Nebula 35.4x 9 min 57 s of 48.7; tellmeGen 38.6x 12 min 35 s of
  57.5); aligning from the parts is no slower per 1x than from the lab's FASTQ.
- `tee` of one decode into the 6 filters is worse (210 s CPU, twice the wall). Details: genacgt-measurements,
  experiments/2026-12-19-cram-unpack-once.md.

### 32. Sorts let in one at a time, bins drained as they go (M5 Pro and M1 Pro, 17–19 December 2026)

Every planned sort of the bins started in the same instant, before any held its memory, so the free memory each saw was
wrong: the tools' memory went from 0 to 20 GB in 15 s on the M5 and swap grew 1.2–1.85 GB at the start of every whole
build. A ramp then let one more sort in every 10 s at most (a finished one was replaced at once), and `drain
--remove` hands each sorted bin on in its turn and removes what it was sorted from. Since 24 December `SortBins.SortLevel`
stands in the ramp's place: section 37.

| Mac | tools' memory peak | swap growth | records |
|---|---|---|---|
| M5 Pro, before | 20 GB | +1.2–1.3 GB | |
| M5 Pro, with the ramp | 12.8 GB | about 0 | MD5 54979d4c, the same |
| M1 Pro 16 GB, before | | +1.85 GB | |
| M1 Pro 16 GB, with the ramp | +10.8 GB in the first 20 s (two sorts, as planned) | −0.01 GB | the same |

A slower ramp was not taken: the memory that still comes is the sorts' planned memory, not swap, and holding them back
only makes the build longer.

### 33. The first build's time said by tool generation (M5 Pro, 19 December 2026)

A first build said 73 minutes for 40: the speed book averaged November's C-tools builds (0.6–0.8 min per Gbp) with today's
samtools-rs and bins builds (0.26). Each run now records its generation (`SpeedBook.generation`: `minibwa|minibwa-rs` +
`samtools|samtools-rs` + `sort|bins`), the app build, the Mac and whether it was a test copy, and `SpeedBook.estimate` uses
runs of the same generation first (a book with none of it is used whole, as before).

| run (Sequencing.com 27.5x FASTQ → GRCh38, test copy) | said in the first minute | real |
|---|---:|---:|
| before, mixed book | 73 min | ~40 min |
| 202612191634, same generation first | ~40 min | 40.7 min (align 32.5, sort+markdup 8.2; records MD5 54979d4c) |

Every measured run is a row of the measurement matrix (genacgt-measurements, data/matrix.csv, `tools/validate/build_matrix.py`;
`full_runs_testapp.zsh` writes its own row, a stopped run as interrupted with no total).

### 34. samtools-rs 0.1.7, and the port for every command (M5 Pro, 19 December 2026)

0.1.7 (release archive, SHA-256 checked) against 0.1.6, alternating: every command GenACGT runs 39 of 39 the same as the C
tools, times as 0.1.6 (the gVCF piece 33.5 s wall for both, bcftools 54.4 s); `minibwa map -t 16 -Y -K 50m` on 1M pairs
6.5% (Sequencing.com), 6.6% (tellmeGen) and 7.3% (Nebula) less CPU with the same SAM as 0.1.6 and minibwa r429.

| Sequencing.com 27.5x FASTQ → GRCh38, whole build, test copy | stock tools | 0.1.6 | 0.1.7 |
|---|---:|---:|---:|
| aligning | 40.6 min | 32.5 min | **29.5 min** |
| sort + mark duplicates | 9.0 min | 8.2 min | 8.3 min |
| whole | 49.7 min | 40.7 min | **37.8 min** |
| tools' memory peak | 17.6 GB | 12.7 GB | 12.8 GB |
| records MD5 | the same | 54979d4c | 54979d4c |

minibwa's SAM from samtools-rs and from minibwa r429, 1M pairs of each of eight labs (Biocampus, Dante, ДНК-Наследие,
MyHeritage single-end, Nebula, Sequencing.com, tellmeGen, WeGene): the same bytes in all eight. On that the person made
samtools-rs run every samtools and bcftools command and `minibwa map` by default (docs/TOOLS.md); the stock tools stay
for when the switch is turned off.

Build BAM's "Also write the CRAM archive": markdup writes the BAM and its CRAM in one pass (`--rs-also-output`). On chr20
of a 28.9x kit 6.1 s and 85 s CPU against 8.1 s and 92 s for markdup and then `view -O cram`, the CRAM index included,
the same records. The tick is gone since 23 December 2026: a build is a CRAM alone, or a BAM with ⌥ held.

### 35. The sort step on 20 December 2026: markdup in the bins, more at once (M5 Pro)

Sequencing.com 27.5x FASTQ → GRCh38, test copy, samtools-rs on every command, the same records in every build (MD5
54979d4c). Per-process CPU sampled every 2 s showed one markdup over every bin was the step's limit (its one thread full,
no sort working 62% of the time). Each bin is now marked in its own chain (`split --halo 1000` gives it its neighbours'
records within 1 kb, `keep` drops them after markdup), packed by `keep --level 1 --out` into its own piece, and the pieces
are joined in order as they come (`cat --raw --wait --remove`), the index made after (`samtools index -@`). Bins start
biggest first, as many at once as the cores take two threads each (the M5's 18: 9; a 16 GB Mac 2).

| sort step | whole | what |
|---:|---:|---|
| 8.5 | 38.5 | one markdup over the bins |
| 9.5 | 40.0 | per bin, one `view` packing all (worse: the packer's thread) |
| 7.25 | 37.4 | each bin packs, blocks joined raw |
| 6.6 | 36.9 | pieces in files, joined as they come |
| 6.7 | 36.4 | + samtools-rs 0.1.8, minibwa `--rs-fixmate` |
| 5.4 / 4.9 | 35.2 / 34.6 | 6 / 8 at once |
| 9.7 | 39.5 | memory by each bin's size (worse: each sort held 1.9 GB, fewer at once, swap +0.17 GB) |
| **4.8** | **34.4** | **cores / 2 at once, even share, biggest first (kept; tools' peak 7.7 GB)** |

Details and the failed tries: genacgt-measurements, experiments/2026-12-20-*.md.

### 36. A CRAM straight from the bins, with the GPU (M5 Pro and M1 Pro, 23 December 2026)

A build no longer makes a BAM on the way. From FASTQ, and from a CRAM streamed in parts (the M5 Pro's way), each sorted,
marked bin is packed into its own piece of the CRAM, and the pieces are joined; the M1 Pro sorts each part and writes the
CRAM as it merges them. minibwa (samtools-rs 0.2.3) takes the GPU by itself where that Mac was measured to gain: the seed extension on
an M5 Pro (`gpu-extd2`), the mate rescue on an M1 Pro (`gpu-rescue`). GRCh38, test copy, minutes, one run each.

| Mac, kit | aligner | whole | aligning | sort, duplicates, CRAM | disk at the peak, GB |
|---|---|---:|---:|---:|---:|
| M5 Pro, Sequencing.com 27.5x FASTQ, a BAM and its CRAM (0.2.2) | CPU | 36.95 | | | 96 |
| M5 Pro, Sequencing.com 27.5x FASTQ | `gpu-extd2` | **31.24** | 25.5 | 5.5 | 94 |
| M5 Pro, tellmeGen 38.6x CRAM, streamed | CPU | 42.3 | 35.7 | 6.5 | 141 |
| M5 Pro, tellmeGen 38.6x CRAM, streamed | `gpu-rescue`, `gpu-extd2` for the last parts | **41.44** | 34.8 | 6.3 | 141 |
| M1 Pro, WeGene 25.8x CRAM, by parts | `gpu-rescue` | **68.51** | | | 85 |
| M1 Pro, WeGene 25.8x CRAM, streamed | `gpu-rescue` | 78.45 | | | 95 |

`gpu-extd2` starts a part only with 16 GB of memory not in use, else `gpu-rescue` takes it: tellmeGen's build had less free
at first, so its gain is small. The first row is the build as it was before, so its gain is the GPU's and the missing BAM's together.
Streaming stays off on the M1 Pro: it was 10 minutes slower there and took 9.8 GB of memory and 1.9 GB of swap.
The records are the same with and without the GPU (both M5 Pro kits), and streamed or by parts (WeGene). The tools' memory at the peak: 12.5 GB (Sequencing.com) and
13.1 GB (tellmeGen) on the M5, 7.3 GB on the M1. Details: genacgt-measurements, experiments/2026-12-23-cram-alone.md.

### 37. Every core at work: the sorts let in by memory, parts in bins on every Mac (M5 Pro and M1 Pro, 24 December 2026)

Four waits taken out of a build from a lab's CRAM. The records are the same everywhere (MD5 of `samtools view`).

- **Unpacking the lab's CRAM.** `genacgt-bins parts` reads its pipe ahead and gives every part a thread of its own, so one slow
  `collate` holds neither the others nor the decoder; a record goes on without the tags a FASTQ does not need. Chromosome 20 of a
  Sequencing.com CRAM: 18.1 to 13.2 s on the M1 Pro, 11.1 to 6.2 s on the M5 Pro, the same FASTQ.
- **The sort step's start.** The ramp of section 32 let one sort more in every 10 s, and the first bin, the biggest, sorted
  alone for 40–69 s: about a minute of every build. `SortBins.SortLevel` starts as many as the free memory holds, less what the sorts
  just started have yet to take.
- **Parts on disk go into bins** (`SortBins.binsForParts`, on by default). A 16 GB Mac unpacks a CRAM into parts; each was sorted, and
  the sorted parts merged by one process that also marked the duplicates. Now they are split into bins like a FASTQ's.
- **As many sorts as the cores take two threads each**, each with 1 GB at least (`SortBins.Layout.plan`): 9 on the M5 Pro, 5 on the M1 Pro,
  in place of 2 on every 16 GB Mac.

The sort step alone on the bins of a whole build (`SortStepBench`), s:

| Mac, kit | 2 at once | 4 | 6 | 9 | 14 |
|---|---:|---:|---:|---:|---:|
| M1 Pro, WeGene 25.8x | 685.5 | 531.5 | 518.3 | | |
| M5 Pro, Nebula 35x | | | | 259.6 | 253.6 |

14 at once is 2% faster with a third less memory for each; 9 stays, so that a deeper kit's bins still fit.

Whole builds, minutes, one run each:

| Mac, kit | before | with these |
|---|---:|---:|
| M1 Pro, WeGene 25.8x CRAM | 68.51 | **58.46** (4 at once) |

### 38. The aligner without what its cores waited for or computed for nothing (M5 Pro and M1 Pro, 24 December 2026)

Aligning is most of a build. samtools-rs' minibwa 0.2.3 was read with the cores' and the GPU's times beside each other, and changed in
`scripts/patches/samtools-rs-0.2.3-minibwa.patch` (docs/TOOLS.md). Not one byte of its output differs.

1. The GPU's batch is gathered by all threads, straight into the GPU's buffers; one thread did it while the others waited.
2. The index search moves 192 reads side by side, without branches: 6.5 to 3.3 µs a read with 18 threads.
3. Mate rescue: a window's diagonals come from the 2-bit reference, nothing is unpacked, and a kernel for its short 8-bit
   windows is 2.2 to 2.4 times faster on Apple's cores.
4. Seed extension runs first in a band of 16 diagonals; a proof shows when nothing outside it can win, else the wide band runs as before.
5. The GPU gets only as much work as it can finish before the threads come for it.

8M pairs through the app's own pipe (`minibwa map | genacgt-bins split`, all cores), s:

| Mac, mode | HG002 NovaSeq: 0.2.3 | patched | Sequencing.com: 0.2.3 | patched |
|---|---:|---:|---:|---:|
| M5 Pro, `gpu-extd2` | 29.03 | **20.94** | 21.96 | **15.09** |
| M5 Pro, CPU alone | | 23.44 | | 17.39 |
| M1 Pro, `gpu-rescue` | 79.02 | **53.2** | 56.4 | **40.8** |
| M1 Pro, CPU alone | | 61.33 | | 45.37 |

The GPU keeps one job. Both together (extension and rescue) made it the slower hand on the M5 Pro: 33.26 s against 20.94.

Whole builds from a lab's CRAM with this aligner and section 37, minutes, one run each, the same records:

| Mac, kit | section 37's start | patched aligner |
|---|---:|---:|
| M5 Pro, Nebula 35x CRAM | 32.93 | **23.38** |
| M1 Pro, WeGene 25.8x CRAM | 58.46 | **51.1** (without the band of point 4) |

### 39. Pairs without collate and FASTQ (M5 Pro, 24 December 2026)

A lab's CRAM is sorted by position; the aligner wants pairs. `samtools collate | samtools fastq` made them for each part, passed them on
one core each, and wrote or streamed text that the aligner had to read again. `genacgt-bins` does it in two steps now:

- `parts --files N` reads the source once and writes each part's reads (name, bases in 2 bits, qualities) into N files by the hash of the
  name, as `collate` does, so both mates of a pair lie in one file.
- `pairs --files N` reads those files back on a few threads, joins the mates in memory, and gives the aligner interleaved FASTQ. Each file
  goes once read.

The same N and the same hash give the same order of pairs, so minibwa's batches and its records are the same.

Chromosome 1 of the Nebula 35x CRAM, all six parts, no aligner; the same FASTQ (MD5):

| Way | threads: decode + pack | source read, s | all, s | pairs, MB/s |
|---|---|---:|---:|---:|
| `collate`, `fastq` | 6 + 6 | 27.6 | 74.3 | 440–450 |
| `parts`, `pairs` | 6 + 6 | | 12.7 | |
| | 10 + 8 | 6.6 | **11.2** | 4,700 |
| | 14 + 8 | | 11.4 | |
| | 18 + 12 | 8.8 | 13.4 | |

Whole builds from a lab's CRAM to a sorted, marked CRAM, the same records (MD5), minutes, one run each:

| Mac, kit | `collate`, `fastq` | whole files | a sheaf at a time (below) |
|---|---:|---:|---:|
| M5 Pro, Nebula 35x CRAM | 23.38 | 21.02 | **20.8** |
| M5 Pro, tellmeGen 38.6x CRAM (before: minibwa 0.2.3 as well) | 41.4–42.3 | **25.08** | |
| M1 Pro, WeGene 25.8x CRAM | 51.1 (without the band of section 38, point 4) | 53.9 | **43.8** |

The source read of the Nebula CRAM took 1:42 instead of 4:05. Its work files took 117 GB at most instead of 131.

Memory decided it on the M1 Pro (16 GB). The first `pairs` loaded whole files, two at a time, with a slot of buffers for each of its threads
and two more: up to 1.4 GB beside the aligner. macOS compressed the aligner's memory and WeGene's build took 53.9 min, longer than with
`collate` (51.1). Now a file ends with a list of its blocks, a worker reads the blocks of its own sheaf (a sixteenth of the file) and keeps
one set of buffers. The same pairs, chr1 of the Nebula CRAM in files as big as a whole genome's (155 MB):

| `pairs` | threads | memory at most, MB | FASTQ, MB/s |
|---|---:|---:|---:|
| whole files | 6 | 1,014 | 4,100 |
| a sheaf at a time | 2 | 148 | 980 |
| | 1 | 89 | 500 |

The aligner takes some 300 MB/s on the M5 Pro, so `pairs` has 2 threads there and 1 on the M1 Pro. WeGene's build on the M1 Pro: 43.8 min,
the same records, macOS's compressor at 6.2 GB at most instead of 6.9. So this is the way on every Mac.
