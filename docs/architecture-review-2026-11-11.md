# Architecture review, 2026-11-11

A check-in after the results-placement, WGS Extract reports, health-build, and speed-book changes, and a day of
whole-genome measurements (Person I, 30x Nebula, CRAM on T2T, realigned to GRCh38 with minibwa and bwa mem on an
M5 Pro with 24 GB). Read-only survey: no code changed for it.

## Survey

- Size: 99 Swift files, 25,445 lines: the app 14,431 (49 files), GenACGTKit 11,014 (46 files), tests 2,462 (156 unit
  tests in 3 files), and the in-app self-test 118 checks (`SelfTest.swift`, 776 lines).
- Churn, 30 days: `CLAUDE.md` 125 commits, `Models.swift` 84, `Milestone2Tests.swift` 72, `SelfTest.swift` 57,
  `SessionHeader.swift` 56, `Pipelines.swift` 50, `Haplogroups.swift` (app) 49.
- Files over 600 lines: Kit `Haplogroups.swift` 989 (act at 1,000), `SessionVault.swift` 893, `SelfTest.swift` 776,
  `EarlierSessions.swift` 764, `SourceList.swift` 706, `Models.swift` 672, `SessionHeader.swift` 603.
- `AppModel`: one `@Observable` class, 83 stored or computed properties in `Models.swift`, extended from 16 files
  (161 functions). The app target is `MainActor` by default, so every function there runs on the main thread unless it
  says otherwise.
- Data on this Mac: 13 sessions; `SessionVault.sqlite` 393 MB, of which `keepsakes` 347 MB (89 rows); `backups/`
  552 MB (two hand-made copies from 8 November).
- Unused: `View.gridArea`, `View.gridProbe`, `Space.xxl`, `Space.section` (`UI/Grid.swift`). Test-only hooks in the app:
  `HardwareMonitor.simulate`, `RunController.simulateGuard`, `HaploStore.forget` (deliberate).
- Duplicated: YFull's YTree and MTree JSON decoding (`YFull.swift` and `YFullMT.swift`: the same `Raw`, `Flexible`, and
  tree walk); `@SQ` header parsing in `PipelineSources.startYFull` and Kit `Haplogroups.swift:705`.
- Old-format imports (`importResultFiles`, `importLogFiles`): still needed. One kit folder not yet loaded holds a
  `.cram.stats.json` (`<kits folder>/<kit>`).

Measured today (tools/validate/aligners_wgs_cram.sh, GenACGT's own commands):

| Step | minibwa | bwa mem |
|---|---|---|
| Reference index, once (GRCh38) | 37.5 min with `-l` (6.2 GB); about 100 min without, swapping | 34.2 min (bwa says "about an hour") |
| Align 111 Gbp from the CRAM | 69.8 min, 12.9 CPU h (about 11 of 17 threads busy) | 209 min, 54 CPU h (about 15.5 busy) |
| Sort the unsorted BAM (12 × 1200M) | 19.3 min, 14.7 GB peak | (running) |
| Mark duplicates, index | 4.7 min | |
| Whole build | 93.8 min (GenACGT estimated 4.4 h) | |

## Keepsakes: duplicates after renames, and files that are not keepsakes  [Strong]

Files: Sources/GenACGTKit/SessionVault.swift (`keep`, keyed by session and path), Sources/GenACGT/OptimizeSheet.swift
(`keepSmallFiles`: every artifact path up to 50 MB, on each session open).
Signal: the same kind of bug twice (results once kept rows per name; `file_results` fixed it by inode).
Problem: a rename (a new session name, Lab, or Kit ID) gives a new path, so the file is kept again and the old row stays:
210 MB of the 347 MB are second and third copies (`tellmeGen_…singles.fastq.gz` and `AKlementev_tellmeGen_…` three
times, `woman_mt_U.bam` three times, `panel.vcf` four). And what is kept is every small artifact: a 25 MB FASTQ of
single reads, `.bai` indexes (15 MB), none of which the rule names (kit cards, haplogroups, statistics, exports, logs).
Proposal:
```swift
extension SessionVault {
    /// One row per file: a copy under an earlier name of the same size and date goes.
    public func keep(_ file: URL, in session: UUID) throws -> Bool   // + DELETE … WHERE session_id = ? AND size = ? AND modified = ? AND path != ?
    /// What is worth a copy: exports, cards, results, small split BAMs; not indexes, FASTQ, or unsorted work.
    public static func isKeepsake(_ file: URL) -> Bool
}
```
Then a one-time cleanup of the extra rows and a `VACUUM` (with the app closed).
Benefits: the database shrinks by about 210 MB at once (more without FASTQ and indexes); a rename no longer grows it.
Proof of same behavior: a unit test (keep, rename, keep: one row); the self-test's keepsake checks; the kept haplogroups
of gone files still show (`HaploStore.loadKept`).
Plan: 1) `isKeepsake` and the rename rule with tests; 2) the cleanup and VACUUM.

## Checks that pass without checking, and a check that always fails  [Strong]

Files: Sources/GenACGT/UI/Grid.swift, tools/check-layout.swift, Sources/GenACGT/SelfTest.swift.
Signal: the same kind of bug twice (a green check hid a broken thing).
Problem: CLAUDE.md asks custom pages and cards to carry `.gridArea` and `.gridProbe`, and `check-layout` to print PASS;
no view uses them, so it prints "PASS … 0 probes in 0 areas" for every page. The self-test has failed "FASTQ builds T2T
directly with bwa mem" for every run today (it finds the T2T-hg candidates build), and S-019/S-027 (export) failed once
and passed on the next run. A suite that is always red one way trains everyone to read past red.
Proposal: probes on the custom pages and cards (session header, Source, Results, Health, Generate, Previous Kits), or
drop the rule and the tool; find why the direct T2T build does not happen in the self-test (refused before it starts,
or `latest(.bamT2T)` picking the candidates build) and fix the code or the check; rerun the export checks until the
flake shows its cause (a run still writing, a stale manifest).
Benefits: green means checked.
Proof: grid PASS with probes counted; self-test exit 0 three runs in a row.
Plan: 1) the T2T check; 2) the export flake; 3) probes or removal.

## Times GenACGT states and reckons, measured instead of guessed  [Strong]

Files: Sources/GenACGTKit/Pipelines.swift (`Cost.minibwaIndexHuman` 240 s, `bwaIndexHuman` 3600 s and their step
titles), Sources/GenACGTKit/SpeedBook.swift (`defaults`: minibwa 1,700 core-seconds per Gbp), Sources/GenACGT/FolderSettings.swift
and ReferenceRow ("about 4 minutes", "about an hour").
Signal: a stated time off by a factor of 2–25 on this Mac.
Problem: the minibwa index says "about 4 minutes"; at 24 GB it took about 100 minutes (swapping) and 37.5 with `-l`.
bwa's says an hour; it took 34 minutes. minibwa's rough rate is 1,700 core-seconds per Gbp; the whole measured build
was about 750. A first estimate on a Mac with no runs is therefore 2× too long.
Proposal: index times by the Mac's memory (with and without room for the default builder); the rough rates from these
runs; index builds recorded in the speed book like builds.
Benefits: one place for each number, measured; the Health and Generate buttons say true times.
Proof: unit tests on the estimates (the shipped book's run already estimates itself within 5%).
Plan: 1) rates and index times; 2) index runs into the speed book.

## minibwa built with its low-memory index  [Strong]

Files: scripts/bundle_binaries.sh, Sources/GenACGTKit/Pipelines.swift (`referenceSteps`).
Signal: a measured 2.7× on every Mac under 64 GB.
Problem: Homebrew builds minibwa with `gpl=0`, which leaves out `-l`; below 64 GB the default builder swaps for an hour
or more per reference (three references: three hours or more on a new Mac).
Proposal: build minibwa 0.7 (r421, the same commit) from source with its GPL `bwtgen` in `bundle_binaries.sh`, and pass
`-l` below 64 GB. Mapping is unchanged (README: "no effect on mapping"); the binary becomes GPL-2, beside bwa's GPL-3.
Proof: the index built with `-l` is the one today's minibwa build used; byte comparison with a default-built index on a
Mac with 64 GB, or a mapping comparison on HG002 chr20.
Plan: 1) the bundle script; 2) `-l` by memory, the stated time.

## Reads into the aligner: collate, FASTQ first, threads  [Worth exploring]

Files: Sources/GenACGTKit/Pipelines.swift (`align` for a BAM or CRAM source), tools/validate/threads_17_18.sh.
Signal: minibwa kept about 11 of its 17 threads busy while `samtools collate` merged its 64 parts on one core (72%).
Problem: a realign from a CRAM is as fast as one core can merge collate's parts; every further build of the same kit
pays the collate again (Person I today: GRCh38 with minibwa, GRCh38 with bwa mem, GRCh37 next).
Proposal: measure `collate | fastq` alone; try `collate -f` (pairs mates within a window, no parts for most reads); when
a kit from a BAM or CRAM has more than one build planned, make the FASTQ once and build from it; 17 against 18 threads
(the test is ready: speed and how late a 10 ms sleep wakes while it runs).
Proof: the same primary read count in and out (740,007,234 today), timed runs.

## Below 64 GB: an unsorted BAM written and read back  [Worth exploring]

Files: Sources/GenACGTKit/Pipelines.swift (`alignSteps`, `sortsWhileAligning`).
Problem: the unsorted BAM is 107 GB (minibwa) to 127 GB (bwa mem) for 30x, written, read by the sort, and written again
as sort parts and the final BAM: about 400 GB through the SSD per build, and 19–25 minutes of sorting.
Proposal: on Macs where the aligner's peak (minibwa 8.3 GB, bwa about 6 GB) leaves room, sort in the pipe with a smaller
budget (12 × 600M), so the unsorted BAM is never written. Measure before choosing; the reverted low-pass change of
11 November tried a piece of this.

## Disk and database work on the main thread  [Worth exploring]

Files: Sources/GenACGT/Journal.swift (`importResultFiles`: walks every session's Source recursively at launch),
Sources/GenACGT/OptimizeSheet.swift (`keepSmallFiles`: reads and zlib-packs up to 50 MB files on each session open),
Sources/GenACGT/SessionProblems.swift (a `FileResults.read` per BAM in `problems`, which a view calls), PersonSplitView,
ResultsSection and FolderSettings (`fileExists`, `resourceValues` in a body).
Problem: a sleeping external disk or a big folder stalls the window at launch or on opening a kit.
Proposal: the walks and copies in a detached task that hands back plain values; problems from facts the workspace reads
once on load (`SessionWorkspace`), as `indexFits` already does.

## Small duplicates  [Worth exploring]

YFull's tree JSON (one decoder for YTree and MTree, each mapping its SNP strings); `@SQ` parsing through one Kit
function (`HeaderForensics`). About 60 lines less, one place to fix.

## The rules that live in the app target  [Speculative]

Files: the 16 `extension AppModel` files (161 functions).
Problem: decisions such as which aligner and how long, room for the work, problems, the health build, speed facts, and
blank sessions sit in `@MainActor` code that unit tests cannot reach; only the self-test (minutes, a whole app run)
covers them.
Proposal: move each rule into Kit as a plain type taking plain values, one per commit, when that rule next changes
(`ResultsPlacement` already lives there as `WGSSession.kitResultsFolder`).

## Considered, not recommended

- Splitting `AppModel` into separate stores: much churn; the split by topic into extension files already gives
  locality.
- Removing the old-format imports: one kit folder still needs them.
- Moving `SessionVault` off the main actor: its queries are small; the cost is in the file work around it.
- Compiling the self-test and snapshots out of release builds: little to gain on a one-Mac app.

## Top recommendation

The keepsakes, then the honest checks, then the measured times and minibwa's `-l`: each is small, each is
measured, and together they remove 210 MB or more from the database, turn the self-test green for real, and make
GenACGT's times true on a 24 GB Mac.
