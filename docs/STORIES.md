# GenACGT stories

GenACGT turns raw whole-genome sequencing data (FASTQ or BAM) on a Mac into an
analysis-ready BAM and a microarray-style raw data file for GEDmatch and
23andMe-compatible tools. Everything runs locally with the bundled tools.

There is no `docs/BRIEF.md` yet. These stories come from the requests in chat
(Milestone 1 on 2026-11-03, Milestone 2 the same day).

Snapshot pages: `session`, `hardware`, `tools`, `settings-*`; Milestone 2 adds
`inputs` (session with forensics), `forensics-sheet`, `guardian`, `run`, `export-sheet`.

## M1 Foundation (done)

### S-001 Create a session
As the user, I press Command-N and get a new session I can name.
Screens: session
Acceptance:
- [self] New Session adds a session, selects it, and saves it in SQLite.
- [unit] Names are trimmed; defaults are "New Session", "New Session 2", …
Status: done

### S-002 Choose a session's folders
As the user, I choose Reads, Reference Genome, Results, and Scratch folders with a panel, a drop from Finder, or Option-Command-1…4.
Screens: session
Acceptance:
- [unit] Folders survive a restart; a moved folder is found again by bookmark.
- [snap] Each row shows the path, file counts, and free space, or what is wrong.
Status: done

### S-003 See what this Mac can do
As the user, I open Hardware and see cores, memory, and the threads a run would get.
Screens: hardware
Acceptance:
- [unit] The threads a run gets come from the core clusters and the RAM guard.
- [self] Full memory pauses a run and halves threads; the reserve is never handed out.
- [self] Heat never lowers threads: the fans and macOS handle it (decided 2026-11-03).
Status: done

### S-004 (removed 26 November 2026)
The Turbo switch is gone: every run uses every core at a lower priority (an M1 Pro build took the same time either way).
Status: removed

### S-005 See the bundled tools
As the user, I open Bundled Tools and see each tool with its version.
Screens: tools
Acceptance:
- [self] Every bundled tool starts and reports a version.
- [manual] `scripts/bundle_binaries.sh` relinks the tools so they need no MacPorts.
Status: done

## M2 Pipelines and Microarray Export

### S-010 See the input files of a session
As the user, I open a session and see the FASTQ pairs and BAM/CRAM files found in its Reads folder.
Screens: inputs
Depends: S-002
Acceptance:
- [unit] `_R1/_R2`, `_1/_2`, and `.1/.2` files pair up by lane; unpaired files show as single-end.
- [snap] Each input shows its kind, size, sample, and detected build.
Status: done

### S-011 Read a BAM's header forensics
As the user, I open an input BAM's details and see what made it: build, aligner and its command line, duplicate marking, samples and read groups, sequencing platform and instrument, sort order, index.
Screens: forensics-sheet
Depends: S-010
Acceptance:
- [unit] @SQ lengths identify GRCh37, hg19, GRCh38, T2T-CHM13, and NCBI36; decoys (hs37d5) and ALT contigs are named.
- [unit] @PG lines identify bwa mem, bwa-mem2, minimap2, DRAGEN, Bowtie2, and duplicate markers; the original reference path comes from UR or the command line.
- [unit] Read names identify Illumina (NovaSeq, HiSeq X, NextSeq …) and MGI/DNBSEQ instruments.
- [snap] The sheet groups facts under Reference, Processing, Samples, Reads.
Status: done

### S-012 Read a FASTQ's header forensics
As the user, I open a FASTQ pair's details and see instrument, run, flowcell, lanes, read length, quality encoding, and index sequence.
Screens: forensics-sheet
Depends: S-010
Acceptance:
- [unit] Illumina (Casava 1.8 and older), MGI, and SRA headers parse.
- [unit] Phred+33 and Phred+64 are told apart; `.ora` files say they need Illumina's decompressor.
Status: done

### S-013 The Reference Guardian checks a reference genome
As the user, I see whether the session's reference is usable: build, naming (chr1 or 1), FASTA index, BWA index, compression.
Screens: guardian
Depends: S-002
Acceptance:
- [unit] The build comes from contig lengths in the .fai or FASTA headers.
- [unit] gzip (not bgzip) FASTA, a missing .fai, and a missing BWA index are each reported with the fix.
- [snap] One line per check with a green check or an orange warning.
Status: done

### S-014 The Reference Guardian stops a mismatched run
As the user, I cannot start a run whose BAM, reference, and manifest come from different builds or name contigs differently, and I am told exactly what differs.
Screens: guardian, run
Depends: S-011, S-013
Acceptance:
- [unit] GRCh37 BAM with GRCh38 reference: blocked, with both builds named.
- [unit] Same build with chr1 against 1: blocked for export (bcftools would find no sites), allowed for sort and index.
- [self] The Start button stays disabled with the Guardian's reason as help text.
Status: done

### S-015 Align FASTQ to an analysis-ready BAM
As the user, I press Align and get `<sample>.bam`, its index, and flagstat in Results: the aligner, fixmate, sort, mark duplicates, index.
Screens: run
Depends: S-010, S-013
Acceptance:
- [unit] Each lane gets its own read group (ID, SM, PL, PU, LB) from the FASTQ headers; lanes merge before duplicate marking.
- [unit] Threads and `sort -m` come from the HardwareProfiler plan (the RAM guard included).
- [self] A small FASTQ pair aligns end to end on a test reference; the BAM is coordinate-sorted and indexed.
- [manual] A missing .fai and a missing minibwa index are made first; bwa-mem4's index of a whole genome is downloaded, never built.
Status: done

### S-016 Prepare an existing BAM
As the user, I press Prepare and an input BAM is checked, sorted if needed, indexed, and summarized, without touching the original.
Screens: run
Depends: S-011
Acceptance:
- [self] An unsorted BAM is sorted into Results; a sorted BAM gets a link and an index in Results.
- [unit] A truncated BAM fails `quickcheck` and the run says so.
Status: done

### S-017 Follow, pause, and cancel a run
As the user, I see the current step, reads aligned, elapsed time, and the log; I can pause, resume, or cancel.
Screens: run
Depends: S-015
Acceptance:
- [self] Cancel stops every process of the run and marks it Cancelled.
- [self] Critical memory pressure pauses the run's processes; they resume when it eases.
- [manual] The Mac does not sleep while a run is active.
Status: done

### S-018 See past runs
As the user, I see each session's runs with status, duration, outputs, and their logs.
Screens: run
Depends: S-015
Acceptance:
- [unit] Runs are stored in SQLite (schema v2); a run left running by a crash shows as Interrupted.
- [snap] Each run row offers Show in Finder and Show Log.
Status: done

### S-019 Export microarray raw data (Scenario 9)
As the user, I choose a BED manifest of SNPs and a format (23andMe v5 or GEDmatch) and get a raw data text file built from my BAM.
Screens: export-sheet, run
Depends: S-014, S-015 or S-016
Acceptance:
- [unit] Manifests are BED (0-based) with the rsID in column 4; optional columns 5–6 give output chromosome and position (for GRCh37 coordinates from a GRCh38 BAM).
- [unit] Genotypes come from `bcftools mpileup -R | bcftools call -m` with a sex-aware ploidy file; regions split into parallel chunks by thread count.
- [unit] Output rows are `rsid, chromosome, position, genotype` with chromosomes 1–22, X, Y, MT; haploid calls are one letter, no-calls and indels `--`, depth below 4 `--`.
- [unit] Sex comes from chrY against autosome read depth (`samtools idxstats`).
- [self] A test BAM exports the expected genotypes in 23andMe v5 format; GEDmatch adds a zip.
- [snap] The sheet warns when output positions are not GRCh37, which GEDmatch and 23andMe v5 expect.
Status: done

## M3 Chain, assemblies, and file hygiene

Requested 2026-11-03. Snapshot pages: `session` (pipeline diagram, kit, files), `run` (ETA), `export-sheet`, `settings-storage`.

### S-020 Export with a built-in panel, lifted to the BAM's build
As the user, I pick the built-in 23andMe v5 panel in the export sheet; on a GRCh38 BAM GenACGT lifts the positions and still writes GRCh37 positions.
Screens: export-sheet
Acceptance:
- [self] The app carries the 23andMe v5 panel: 638,573 SNPs, GRCh37, the SNP list of the author's own 23andMe v5 file (`scripts/build_manifest.sh`).
- [self] UCSC hg19ToHg38 lifts all but 0.05 % of the panel; unliftable SNPs are "--"; output positions stay GRCh37.
- [unit] Minus-strand chains complement the genotype.
- [unit] Raw data files (23andMe, AncestryDNA, MyHeritage, FTDNA) can be imported as more panels (rsID, chromosome, position only).
Status: done

### S-021 Fast build onto hg19, GRCh37, or GRCh38
As the user, I make the genealogy BAM (BAM-37) from FASTQ, from joined lanes, or by realigning the lab's BAM, onto the hg19, GRCh37, or GRCh38 FASTA I pick; a lab BAM already on that build is used as is. Duplicate marking is a checkbox.
Screens: session
Acceptance:
- [unit] Fast builds run minibwa (lh3/minibwa, bwa-mem's successor); without minibwa bundled, bwa-mem4 (bwa mem until 26.4). Decided 2026-11-03; minimap2 is not used.
- [unit] minibwa refuses references with ALT contigs (Guardian blocks with the no-ALT advice).
- [self] The one-time minibwa index build (about 4 minutes) may swap a few GB below 64 GB; the RAM guard never pauses it (decided 2026-11-03).
- [self] The BAM header names minibwa in @PG.
Status: done

### S-022 Extract haplogroup candidates (BAM-37 -> FASTQ-hg)
As the user, I cut Y, MT, X PAR1/PAR2/XTR, decoys, and unmapped reads into paired FASTQ, with mates mapped elsewhere.
Screens: session
Acceptance:
- [unit] R1 and R2 hold the same names in the same order; the pair count equals the synthetic genome's candidates (chrY–chr1 pairs included).
- [manual] Memory stays flat on a 30x BAM (names and mates go through cut, sort, awk on disk).
Status: done

### S-023 Align to T2T-CHM13v2.0
As the user, I build T2T-CHM13 from FASTQ-hg (for YFull) or from the whole genome (FASTQ, or the lab's BAM realigned) with bwa-mem4 or minibwa.
Screens: session
Acceptance:
- [unit] AlignerChoice.pick(for: .t2t) is bwa-mem4 (25 December 2026; minibwa before), and so is the T2T of YFull's file (AlignerChoice.yfullEngine).
- [self] BAM-T2T is made from FASTQ-hg and named …_T2T_….bam.
Status: done

### S-024 Several references in one folder
As the user, I keep GRCh37 and chm13v2.0.fa in the Reference folder and GenACGT uses the right one per step.
Acceptance:
- [self] GRCh37 and T2T references are told apart (contig lengths, else file name).
Status: done

### S-025 Archive a BAM as CRAM
As the user, I turn BAM-37 or BAM-T2T into a CRAM with the reference embedded and a .crai.
Acceptance:
- [unit] The CRAM decodes without -T to the same read count.
Status: done

### S-040 Go on with a build that was cut off (decided 2026-12-23)
As the user, when GenACGT or the Mac stops during a whole-genome build, I continue it from what is aligned already, or delete
what is left of it.
Screens: session (Make)
Acceptance:
- [unit] A build stopped in the aligning, the packing, the joining, or the naming goes on and ends with the records of an
  uncut build; the lanes and bins done are not done again.
- [unit] It is refused, with the reason, when a source file, the reference, the settings, or the tools changed.
- [unit] The person's Cancel leaves nothing behind.
- Make shows how far it got and how much room it holds; nothing goes on by itself.
Not yet: a lane of FASTQ is kept only once it is aligned whole; a whole genome from a BAM or CRAM is kept part by part.
Status: done

### S-026 See time left
As the user, I see the time left for the current step and the whole run.
Screens: run
Acceptance:
- [unit] Step weights and measured speed give step and total ETA; bwa's read count against the FASTQ size estimate gives progress.
Status: done

### S-027 Name files by lab and kit
As the user, I type Lab and Kit ID (defaults from @RG CN and SM); every output is named [Lab]_[KitID]_[Assembly]_[MeanCoverage].[ext] and renamed on disk when I change them.
Screens: session
Acceptance:
- [self] Changing Lab and Kit ID moves every file and companion; runs and file records follow.
- [unit] A rename that would overwrite a file is refused.
Status: done

### S-028 Delete big files, keep the history
As the user, I delete a BAM, FASTQ, or CRAM from disk from the session's Files list; its record and the run history stay.
Acceptance:
- [self] Files and indexes are gone; the record shows "deleted".
Status: done

### S-029 Clear the cache
As the user, I clear leftovers of cancelled runs in Settings > Storage.
Screens: settings-storage
Status: done

### S-030 Self-Destruct
As the user, I remove GenACGT, its database, settings, and caches (and, if I tick it, the files it made) after typing DELETE.
Screens: settings-storage
Acceptance:
- [self] In a test run the app bundle and /tmp are never targets.
Status: done

### S-031 Every core, by core clusters
As the user, a run uses every core at a lower priority, so the Mac stays mine; the clusters are told by name (before 21 November 2026 a Turbo mode left the efficiency cores free, and an M1 Pro build took the same time either way).
Screens: hardware, run
Acceptance:
- [unit] Cluster names come from hw.perflevelN.name; both examples hold.
Status: done

### S-032 Sort after aligning, on every Mac
As the user, every build writes an unsorted BAM first and sorts it after with the whole memory budget, whatever the Mac's memory (5 December 2026: the pipe sort that 64 GB Macs had is gone, the person's rule); then sort, markdup, and the index go in one pipe. The YFull candidates, a small set of reads, keep sorting in the aligner's pipe.
Acceptance:
- [unit] A one-lane build's plan has an "(unsorted BAM)" aligning step and "Sort and mark duplicates", no "Sort by position", "Mark duplicates", or "Index" step; without markdup one "Sort by position" writes the BAM and its .bai. A candidates plan (`sortsInAlignerPipe`) has no unsorted BAM and no sort step, then "Mark duplicates", and its BAM has its .bai.
- [manual] Benchmark 2026-11-03 (synthetic, 950k pairs, 12 threads): minibwa piped 759 MB peak, unsorted-first 489 MB; same reads. On a human genome the saving is about the sort buffers (~4–5 GB); the cost is one extra unsorted BAM on disk.
Status: done

### S-033 Kit card that travels with the data
As the user, I see everything known about the kit (lab, kit, test date, sequencer, flow cells, lanes, read length, coverage, what the lab sent) with its source; GenACGT writes it into every BAM and CRAM it makes and reads it back from any BAM that carries it.
Screens: session
Acceptance:
- [unit] @CO GenACGT-KitCard:{json} round-trips; @RG CN/SM/DT/PU/PM fill the card; run folder names (230512_A00123_…) give the test date; a file date is marked as such.
- [self] BAM-37 carries the card; the card is kept in the session (schema v4).
Status: done

### S-034 One-click genealogy chain
As the user, I press Run the Genealogy Chain: fast build (if needed) → candidates → T2T, and, if ticked, CRAM of BAM-37 last so archiving never holds up the candidates.
Screens: session, run
Acceptance:
- [self] Four runs in a queue, each started when the one before succeeded; a failure stops the queue.
- [manual] Before a build, the node shows the time it would take on this Mac (rough, then learned from finished runs).
Status: done

### S-035 Join lanes, decode a lab CRAM
As the user, I join the lab's lanes into one FASTQ pair (kit card saved alongside), and decode a lab's CRAM (MyHeritage) into a BAM with the kit card in its header.
Acceptance:
- [unit] Joined R1 equals the original R1; the decoded BAM has the CRAM's read count.
- [manual] Exports warn below 10x coverage (low-pass CRAMs need imputation for a complete file).
Status: done

### S-038 A kit's history (decided 2026-11-20)
As the user, I open a kit's history (Session › Show Kit History ⌘Y, or a Previous Kits row's clock) and read what happened
to the kit, each thing once: the kit added, the lab's files that came and went, what GenACGT moved, sent to the Trash, or
made, every run with its log, the haplogroups as first found and each change, MD5 checks and the files' problems, health
consent and readings (never a finding), and what I changed by hand. GenACGT's decisions and failed tries are not history:
Problems shows what stands in the way while it stands, Activity the tools, the problem report both.
Screens: history
Acceptance:
- [unit] A line that says again the kit's last line is not written; a haplogroup is written only when its branch changes;
  a health line keeps what was read and no finding; schema 11 takes decisions, failures, clicks, runs' starts, and repeats
  out of a journal kept before, and marks a run started from an address on the run.
- [self] The first analysis writes no line of its own; a repeat is not written; the kits table with names has a History sheet.
- [manual] One symbol per kind of line (no word of a title decides it); no filter; the Journal menu is gone.
Status: done

### S-039 The Dock icon sequences its ladder while GenACGT works (decided 2026-12-05)
As the user, I see from the Dock that GenACGT is at work without opening its window: while anything Active shows goes
on (a build, an export, a download, the first analysis), the icon's ladder is sequenced as a lab's sequencer reads DNA,
by synthesis, and flows: the pairs keep the icon's size and four rows, the strand rises without stopping, each new base
comes in alone at the bottom, its partner arrives at the read line and lights in its dye's colour, a shimmer runs across
the pair's letters, and the pair rises glowing, the light flickering and dying away towards the top, as sparks over a
fire. The icon comes alive and comes to rest: the strand gathers speed from the icon as it is, and when the work ends
it slows to a standstill on the icon's own A C G T. What flows are my kit's own reads, where GenACGT's tools are
reading them now (a BAM or FASTQ at the byte the tool reached; a CRAM's as samtools writes them out), each read's first
10 to 15 bases as the sequencer read them, an empty row between (decided 2026-12-05: as close to reality as it can be);
while no tool reads reads (a download, an index build), short reads of the human mitochondrion (rCRS), about half off
the other strand. When the work ends the icon is macOS's own again. The icon has no
background of its own (four DNA base pairs, A C G T down the left), so macOS gives it the plate of my icon style, and the
reading looks the same in Default, Dark, Clear, and Tinted: the pairs are the icon's own, cut from macOS's
rendering of it.
Screens: dock-reading (png and gif)
Acceptance:
- [unit] The reading starts from the icon as it is (A C G T, four rows), its speed rising with no jump, and comes to rest
  on it (A C G T in their rows, paired, unlit) with no jolt as it slows; a shimmer crosses each pair once as it is read.
- [unit] The flow's pace follows the CPU load between 1 and 8 bases a second, never outside.
- [unit] The kit's reads come from where a tool reads them: the running tool's BAM or FASTQ at its offset, a CRAM's
  through the FASTQ samtools writes, never a reference; a BAM's reads at the byte as sequenced (reverse ones turned
  back), a FASTQ's whether plain, block-gzipped, or one gzip stream; written in below the window, nothing seen changes.
- [unit] It flows evenly at the icon's own size (a
  base's time later every rung stands where the one below it stood); a base is paired as it crosses the read line and
  its dye dies away as it rises; the reads are 10 to 15 bases, one empty row between, each a piece of rCRS or its
  reverse complement (an N left out), the first the icon's A C G T and rCRS's start; with Reduce Motion the pairs light
  by the share done.
- [self] A run going puts the reading in the Dock; with nothing at work the icon is plain again.
- [manual] A paused run shows no motion; a frame costs this process about 0.3 ms (30 a second).
Status: done

## M4 Health Report (proposed 2026-11-11)

### S-036 Take a Health Report to the doctor
As the person who ran a kit for someone (or for themselves), I open the kit's Health Report, see what its genome says
about health sorted by what the person would ask, and export a PDF they can take to their GP in England, where every
finding names a source anyone can check.
Screens: health-report (window), health-report-pdf (page 1 and a findings page)
Acceptance:
- [unit] Each finding sits in exactly one section: Discuss with a Doctor, then Medicines, Carrier Status, Other Known
  Variants (a fixed order of rules); Traits and Risks only when turned on for the kit.
- [unit] Every finding in the PDF carries its evidence: gene, condition, GRCh38 position and alleles, rsID, copies,
  reads with the variant of reads at the site, ClinVar classification, review stars, Variation ID with its link, and
  the ClinVar release.
- [unit] The PDF states the methods (lab, file, coverage, aligner and reference, caller and its options, ClinVar's
  filters) and the validation (GIAB HG002 chr20: SNV precision 99.43%, recall 99.26%; indels 95.6% and 93.8%), and
  what a genome read this way can't see.
- [self] No health finding appears in the title bar, the header, Previous Kits, or a snapshot of the session page;
  Source Quality (renamed from Source Health) holds only how good the files are.
- [self] Analyze Health reads the genome once for every section; a mixed sample (more than one person) has no report.
- [self] Export PDF… writes the file only where the person chooses; Share… hands it to macOS (Mail, AirDrop): GenACGT
  sends nothing itself. The journal notes each export (not its findings).
- [manual] A GP or genetic counsellor can follow every ClinVar link from the PDF to the same classification.
Status: in progress (window, consent, PDF, the module, Medicines by PharmCAT, Carrier Status by Orphanet, and AI predictions by AlphaMissense done 2026-11-11/12; CYP2D6 by Cyrius, HLA, and sending variants to an outside service with its own consent next)
UX:
- Module: Settings › Health turns Health Reports on (off by default); off, nothing about health shows anywhere, and
  Health › Set Up Health Reports… opens that tab. On, the tab downloads what the report reads (ClinVar now).
- Flow: Health › Health Report… (Control-Command-H), the kit page's Health Report row, or a Problem's fix ->
  the kit's window -> Consent: "<Person> agreed to a health reading of this kit" (sections ticked) -> Analyze Health
  (a run: Active shows it, Cancel stops it) -> sections fill -> Export PDF… (save panel, "<Person> Health Report
  2026-11-11.pdf", optional password) -> Share… -> the journal says "Health Report exported". Escape closes the window;
  consent can be withdrawn there (the kit's findings are then removed from the database).
- Surface: a window per kit (a long, self-contained task kept beside the main window; and private: medical findings
  stay out of the session page, Previous Kits, and screenshots of them). Not an inspector (it would sit on the kit's
  page) and not a sheet (people keep it open while they read the sources).
- States: no consent yet: what the report reads and why consent matters, "Record Consent…"; no GRCh37/GRCh38 genome:
  "Health reports read GRCh38: Build GRCh38 with minibwa · ~1 h 30 min"; no ClinVar: "Download ClinVar (about 400 MB)";
  not analyzed: "Analyze Health · about 10 minutes"; analyzing: a bar with "Reading 325,000 ClinVar sites · 42% · 6 min
  left" and Cancel; nothing found: "None of ClinVar's pathogenic variants among the 312,004 sites read. That rules out
  only those sites."; ClinVar newer than the reading: "ClinVar has a newer release (2026-12-01)" with Analyze Again; a
  chip: findings carry their doubt, and rare ones go to the uncertain list; a mixed sample: "This sample holds more than
  one person's DNA: a Health Report would mix them." with no Analyze button.
- Words: window title "Health Report — <Person>"; sections "Discuss with a Doctor", "Medicines", "Carrier Status",
  "Other Known Variants", "Traits and Risks"; buttons "Analyze Health", "Analyze Again", "Export PDF…", "Share…",
  "Record Consent…", "Withdraw Consent…"; under every page "Not a diagnosis. Confirm with an NHS clinical test through
  your GP before any decision."; a finding reads "One copy · LDLR · Familial hypercholesterolemia · Pathogenic · ★★★
  (expert panel) · 21 of 40 reads" then "What it means" and "What to do" in plain words.
- PDF: page 1 who and what (Person, lab, kit ID, test, reference, date, GenACGT version), the summary by section, and
  what to do; then one section per page group, each finding with its evidence and a link per source (ClinVar,
  GeneReviews, CPIC); uncertain findings last, grey, each with its doubt; then Methods, Validation, Limitations,
  Glossary, Sources. Footer: "<Person> · <Lab> <Kit ID> · Health Report · page n of m · Not a diagnosis". Links stay
  clickable; the file name holds no finding.
- Access: Tab moves section by section, Space opens one; VoiceOver reads a finding as its line on screen ("One copy,
  LDLR, familial hypercholesterolemia, pathogenic, three review stars of four"); stars and doubt say their meaning in
  words, never by color alone; the PDF is tagged (headings, table headers) and its text selectable.

## Later

- CRAM output and CRAM input without the original reference.
- Liftover onto T2T (hg19ToHs1 chain) for exports from BAM-T2T.
- Health Report, later parts (S-036 first): PharmCAT for Medicines (with reference calls at its positions), ACMG SF genes, AlphaMissense for variants ClinVar has not classified, carrier screening, HLA, then APOE and polygenic scores as Traits and Risks; a whole-genome VCF and annotation (SnpEff or VEP); DeepVariant where a Linux machine is at hand.
- Imputation for low-pass kits (MyHeritage ~2x CRAM).
- bcftools plugins and other bundled tools (fastp).
- A proper GenACGT app icon.
- One session per kit, by its kit ID too (asked 2026-11-19). Today a kit is one session only when its folders or files
  match (`AppModel.loadReads`); the M1 Pro held the same Dante kit <kit ID> twice: "Person A's kit" (the lab's BAM on
  the external disk) and "DNA" (a GenACGT build of it copied to ~/DNA/Kit). A session whose card has the kit ID of another
  (same lab) should open that session instead, or offer to put the files together under it (one card, one journal, the
  builds as the kit's own), and Previous Kits should never list one kit twice.

- One kit is a lab and its kit number; a person is the link between kits (decided 2026-11-20, after the Anthropic
  application of 1 December: until then only the simple rule above, the same lab and number opening the session already
  there). One person may have a genome from one lab and a chip from another: those stay two sessions (other samples,
  builds, files), never merged by a guess. The Person fact groups Previous Kits, two kits of one Person get a check
  (Y and mtDNA must agree: a sample mix-up shows), and two kits that look alike but have no Person get a question, the
  person decides. Inside one kit several tests (FTDNA's <kit ID>: Big Y, Family Finder, mtFull) need Test as a list and a card
  per test.

- A pool of sources for references and their indexes (asked 2026-11-20). Today each reference comes from one address
  (`ReferenceCatalog`: EBI, UCSC, NCBI, an Amazon bucket) and each index archive from one (`IndexCatalog`, planned: Zenodo).
  Each file gets several sources (the original server, a Zenodo record that holds the same references as .gz and the index
  archives in one place, later another mirror), and the app takes the fastest: it asks every source for its first
  megabytes in parallel, measures them for a few seconds, downloads from the quickest, and goes on from the next when one
  fails or stalls. Every file is still checked (the FASTA by MD5, an archive by size and SHA-256, as `IndexInstaller`
  does), so a mirror needs no trust. The checksums stay in the catalog that ships with the app; a catalog fetched later
  (a small JSON from the repository, with the shipped one as fallback) may add sources only, never checksums, so a
  changed catalog can point to a slower place but not to another file. Settings › Genomes says which source was used
  and lets the person drop one. Nothing but the file's address is sent to a source, and sources are contacted only while
  a download starts. Zenodo's side: one record (50 GB at most per record, the references as .gz about 1 GB each, the four
  index archives 15.2 GB), the licences of each file checked before the upload (T2T-CHM13, 1000 Genomes and NCBI are open).

## Dropped

- minimap2 as an aligner (decided 2026-11-03). GenACGT still recognizes it in the @PG lines of a lab's BAM.
- VCF output and variant calling reports: not needed (decided 2026-11-03). Reversed 2026-11-11: a whole-genome VCF (Generate › Microarray) and the Health Report (S-036).
- Accounts, cloud upload, sharing: the app is local only.
