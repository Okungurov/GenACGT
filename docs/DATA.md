# What GenACGT collects

GenACGT reads what a kit's own files say, measures what they do not say, and keeps the result in one local database
(Application Support/GenACGT/GenACGTAllkitsinfo.sqlite, or the folder chosen in Settings › Folders › Database). Nothing is uploaded: the database, the files it reads, and the files
it makes stay on the Mac. `Storage › Export the Kits Table…` writes all of it as one spreadsheet (.xlsx), without names
unless asked.

On 16 November 2026 the database of the person who built it held 15 kits, 300 known facts, 81 kept results (15 kinds,
35 MB), 68 runs, 31 files made, and 639 journal entries (the kits' history since 20 November 2026, below).

## 1. Per kit: the kit card (`KitCard`, 31 facts)

Each fact keeps its **source**, so a number can be traced: file name, read names, a BAM header, the lab's own report, a
measurement, or typed by hand. A fact is never overwritten by a weaker source (an estimate yields to a count, a
download date to the day sequenced).

| Group | Facts | Where they come from |
|---|---|---|
| Who | Person (stays on this Mac, never written into files), Lab, Kit ID, Sample | file and folder names; the lab's own sample number (Biocampus's 000006543210 is kit 654321); @RG; typed |
| The test | Test (whole genome, low pass, chip, Big Y, Y/MT cut), Lab sent (FASTQ, BAM, CRAM), Lab's build, Lab's aligner, Reference | headers, @PG, file kinds |
| Sequencing | Sequenced (date), Sequencer, Instrument ID, Platform, Run, Flow cells, Sequencing runs, Lanes, Library, Index, Read length, Read pairs, Q30, Coverage | read names; **the lab's lane files** (below); file sizes (an estimate until the lab's counts are read); Q30 also counted over every read of GenACGT's own build |
| Measured | Coverage, Y coverage, Sex, Size, Quality (Source Health: 14 checks) | samtools statistics on the lab's BAM or CRAM |
| Ancestry | Y haplogroup (YFull's tree, with its version), Y haplogroup on a chip, mtDNA haplogroup (YFull's MTree), Haplogroups read on / from | the Y markers' reads, kept (below); the mitochondrion's variants |
| State | Cut out (a lab removed Y or MT) | reads |

What the lab's BAM or CRAM header said is kept with the kit too (its @RG, @PG and @CO lines, word for word, a few
kilobytes), so every BAM and CRAM GenACGT makes carries them, also once the lab's file is gone; with the card's facts,
each saying whose it is, they go into every header GenACGT writes (`LabProvenance`).

## 2. Per lane: what the sequencing centre's own files say (`SequencingDelivery`, `LaneRecord`)

An MGI delivery (Biocampus: BGI's data warehouse, DNBSEQ-T7) sends, per lane, small files beside the reads. GenACGT reads
them when the kit is opened and keeps one record per lane:

| File | Holds |
|---|---|
| `<flow cell>_<lane>.txt` | the machine's ID, flow cell, lane, sample, read type (PE), when the lane was written |
| `<…>.report.html` (Zebra) | the sequencer's own run table: machine ID, sequence type (PE150+10+10), recipe and instrument software versions, **when the run began**, sequencing and cleaning cartridge IDs, flow cell position, barcode set; and read pairs, Q10/Q20/Q30, GC, N, estimated error |
| `<…>_1.fq.fqStat.txt`, `_2` | exact reads, bases, N, GC, Q10/Q20/Q30, estimated error, and the composition and quality of every cycle |
| `<…>.fq.gz.md5.txt` | the lab's sum of each file |
| `finished.txt` | where the lab kept the data, when delivery began and ended, how many bytes |

What this changed on the first kit it was run on (two runs, 11 lanes): reads 764,484,661 pairs and **74.0x** instead of
the estimate from file sizes (71.1x); two runs found, 11 November 2024 (6 lanes, two machines, Q30 93%) and 17 April 2026
(5 lanes, another machine and recipe, Q30 98%), with two library barcodes (UDB-401, UDB-732); the sequenced date is the
run's, not the download's.

## 3. Per file

| Kept result | What it is | Size |
|---|---|---|
| statistics | reads, mapped, duplicates, depth and quality per chromosome, insert size, a read sample of 44 windows | small |
| haplogroups | the haplogroup calls **and the reads at every Y marker** (so a new tree places the Y again with no file) | the bulk: 35 MB for 29 files |
| chip | a microarray file's summary: SNPs called, build by position, sex, mtDNA | small |
| health | the known disease variants found (ClinVar), medicines (PharmCAT, Cyrius), AI predictions (AlphaMissense): findings only, never the genome | small |
| lane | the lane record above | small |
| issues, labcopy, cramcheck, fastqpack, split, export, wgse.* | problems found in a file, copies of the lab's files, checks of a CRAM against its BAM, a packed FASTQ, a mixed sample taken apart, the summary of an export, WGS Extract's reports | small |
| keepsakes | small files a person keeps or sends (microarray files, a panel VCF, logs), up to 50 MB each | |

## 4. Per run and per event

- **Runs** (68): every command GenACGT started for a kit, what it was for, when it began and ended, how it ended, and its
  whole log (compressed), so a result can be reproduced.
- **Files made** (31): FASTQ, BAM, CRAM, microarray files, the cut for YFull: kind, build, coverage, size, when.
- **History** (the events table, once called the journal): what happened to a kit, by day, each thing once: the kit
  added, the lab's files that came or went, what GenACGT moved, sent to the Trash, archived, or made, haplogroups as first
  found and each change, MD5 checks and the files' problems, health consent and readings (what was read, never a finding),
  edits by hand (name, lab, kit ID, a fact). GenACGT's own decisions and failed tries are not kept: until 20 November 2026
  they were, and 45% of the journal said again what it had said (911 lines then, 342 after).
- **Speed book**: how long this Mac took for each kind of build, to say how long the next will take.

## 5. What it does not collect

- No genotypes of the person in the database: the genome stays in the lab's files and the BAMs made from them. What is kept
  of it is a haplogroup, the reads at the Y markers, and the findings of a health report.
- No account, no telemetry, no identifier of the Mac. The only network use is downloading public data (reference genomes,
  YFull's trees, ClinVar, PharmCAT, AlphaMissense, ready-built aligner indexes), checking the trees' versions, and once a
  week asking GitHub for GenACGT's newest release (one request, the app's version as its User-Agent; off in Settings ›
  General), which is then downloaded, with its signature, when GenACGT updates itself.
- Every download and check goes to the server that holds it (GenACGT's mirror on Zenodo, NCBI, EBI, UCSC, the T2T
  Consortium's bucket on AWS, the NCI GDC, GitHub, Adoptium for PharmCAT's Java, the Python Package Index for Cyrius).
  Each of them sees the Mac's IP address and what was asked for, as any download does; none is told anything of a kit.
- A problem report is a text the person reads first and posts themselves: Report on GitHub… copies it and opens a new
  public issue in GenACGT's repository, posted from the person's own GitHub account. It holds no names, no paths, no kit
  number (the kit is called K-…), and no genotype; GenACGT sends nothing.
- Messages to the person's phone about a run (off until turned on) go through the Messages app to the number or Apple ID
  the person typed: a run's title, its progress, and how it ended, never a finding.
- The Dock icon, while a run works through the kit's reads, shows a few of them (each read's first 10 to 15 bases, from
  where the tool has got in the file, read every few seconds: `LiveReads`). They are the person's own DNA, read from the
  files and drawn in the Dock only: nothing of them is kept, logged, or written anywhere. Anyone who sees the screen sees
  them, as they would see a file opened in a window; 10 to 15 bases from a random place say nothing about a person.
- The person a kit belongs to, and any name in a folder or file name, never leave in a file GenACGT writes into a BAM or
  CRAM header; they are in the database and, only if asked, in the spreadsheet export.

## 6. Where it all goes: the spreadsheet

`Storage › Export the Kits Table…` (⌃⌥⌘T), sheets: Kits (one row per kit: every fact as a column, and numbers made from
them for sorting), Facts (each fact with its source), Lanes (the lab's own lane data), Files, Runs, Haplogroups (every Y and mtDNA call kept: YFull branch, path from the root, the other tree's name, derived/ancestral markers, ages, tree version, file, build, which call stands for the kit), Branches (branches more than one kit is on), Relatives (the deepest branch each pair of kits shares), About; with names also
History. Excel and Numbers open it; for Google Sheets upload it to Drive and open it there. GenACGT does not upload it
itself: these are other people's genomes.
