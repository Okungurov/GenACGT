# Architecture review, 2026-12-05

A check of the program's logic for what can be simpler and what is no longer used, before release 26. Done in the
same session: six commits that remove dead code and one that brings back the chip's mtDNA name (below). What is left
is proposed here; nothing in it is started.

## Survey

- Size before: 221 Swift files, 51,435 lines (app 23,990, GenACGTKit 20,260, tests 7,185). After: 51,195.
- Churn, 30 days: `FolderSettings.swift` 41 commits, `Models.swift` 28, `ReferenceOffer.swift` 25, `ReferenceDownloads.swift`
  and `PipelineSources.swift` 21 each, `Milestone2Tests.swift` 19, `Housekeeping.swift` 18.
- Files over 1,000 lines: `SessionVault.swift` 1,341, `SelfTest.swift` 1,069, Kit `Haplogroups.swift` about 1,030.
- Tools: periphery 3.8 over the index store (`swift build --build-tests`, then `periphery scan --skip-build --index-store-path`),
  once with the tests as callers and once without, so code only tests call shows. Every finding was read by hand:
  periphery was wrong twice (the Source table's `selection`, bound as `$selection`; the grid probes' `edge`, written to
  JSON for `tools/check-layout.swift`).
- The kits database on this Mac is at schema 14 (read-only check); no run was going.

## Done today

| Commit | What went |
|---|---|
| ef0b7ca | Turbo's code: `PerformanceMode`, requested and effective modes, `cpuThreads`, `yieldsToTheUser`, `BuildTimes` (two estimates from the same threads), `MenuState.turbo`, the bar's red title, "Turbo is paused", the mode in `StepSpeedBook`'s API (Turbo's timings stay in the file, never used, as before) |
| a9056a5 | Parameters nothing read: `AlignerChoice` took the build and the Mac's profile and decided by `minibwaBundled` alone; `offerDownload`'s `why` and `needs` strings, built by four callers and never shown; a dozen more |
| 22bceda | Code only tests called: `KitIdentity.automatic`, renames by prefix (`renamed(from:to:)`, `moves(from:to:)`), `ReferenceCatalog.missing`, `VCFPanel.positions` and `regionFile`, `AlignmentFileStatus.isReady`, `RunKind.title` (it still said "Align to GRCh37"), fields written and never read; `SessionFacts` kept icons, help, and builds for each fact of a row that shows only text |
| eb850be | `findMT` returned `(full, chip)` with the chip always nil and set its chip argument aside; comments and a help label still said haplogrep classifies the mitochondrion (a split sample's help read "haplogrep 0.95" for the MTree path's agreement) |
| 8a8b9c7 | A behaviour change, the person's choice: the chip's mtDNA name haplogrep gave on PhyloTree 17 before 15 November is kept (a new reading erased it) and shows as "K1c1>K1c1e2*", as the Y's chip view does |
| 013f5a8 | Two functions took a reference and discarded it (`indexLabFile`, `indexedPath`) |

The cleanup commits removed 588 lines and added 251; the chip's mtDNA name added 124 and removed 27. After each commit:
`tools/test.sh` (400 tests before, 394 after: Turbo-only and dead-code tests went, three were added), and on the
installed build the self-test (142 checks) and the snapshots of the session page and the haplogroup header.

## The chip's mtDNA name for every kit  [Done the same day: PhyloTree 17 from genepi/phylotree-rcrs-17, MIT; all 15 kept names the same]

Files: Sources/GenACGTKit/Haplogroups.swift (`HaplogroupResults.mtChip`, `mtChipOnPath`), KitCard.swift (`takeMTChip`).
Signal: a feature that stopped without a word: when haplogrep left (15 November) the chip's mtDNA view stopped being
made, and every new reading erased the one kept. Today it is kept and shown, but only kits read before 15 November
have one (19 of 52 records on this Mac); a new kit gets none.
Measured: placing 23andMe v5's 2,425 MT positions on YFull's MTree reaches the deepest branch in 42 of 44 kits (nearly
every MTree branch has a mutation at a chip position), so it says nothing a chip test would. 23andMe prints PhyloTree
names; haplogrep gave K1c1 for a K1c1e2* genome, H49 for H49a4, H2a1 for H2a1f4*.
Proposal: PhyloTree 17's tree (its haplogroups and their mutations; the licence to check first) walked in Swift like the
MTree, over the chip's positions alone, for every kit:
```swift
public struct PhyloTree: Sendable {              // BundledResources/haplogroups/phylotree17.json
    public static func bundled(in folder: URL) -> PhyloTree?
    public func chipName(_ variants: [String], rCRS: String, covered: Set<Int>) -> MTHaplogroup?   // "K1c1"
}
```
Benefits: the same chip view for every kit, made again from kept variants (no file read).
Proof: the 19 kept haplogrep names come out the same (K1c1, H49, H2a1, H27, T1a1b, H26a1, U4d1, H2a2a1).
Plan: 1) the tree and its licence; 2) the walk with the kept names as the test; 3) `placeMT` takes it.

## Migrations for data only this Mac has  [Done the same day, the person's word]

Files: Sources/GenACGTKit/SessionVault.swift (`migrate`, schemas 1–13, about 180 lines; `migrateHistory`, `moveYReadsOut`,
`pruneKeepsakes`), Sources/GenACGT/Journal.swift (`importResultFiles`, `importLogFiles`), Sources/GenACGTKit/KitHistory.swift
(`migrated`), Sources/GenACGTKit/LegacyMigration.swift (113 lines, GenWGS → GenACGT).
Signal: code that runs at every launch for data no one but this Mac (and the M1) ever had: release 26 is the first.
Problem: each launch walks every session's Source for x.stats.json, x.haplogroups.json, x.kitcard.json, and log files; a
new person's database is made at schema 14 and never needs steps 1–13.
Proposal: keep what reads old data still on disk (LegacyNames: kits keep their GenWGS folders, BAMs carry GenWGS-KitCard);
after both Macs are at schema 14 and a scan finds no old-format files in any kit, drop schema steps 1–13 (a database
older than 13 is refused with a message), the file imports, and the history migration. About 600 lines.
Proof: both Macs' `pragma user_version` is 14; `find` over every kit folder finds none of the old suffixes; the
migration tests that make old databases are removed with the code.
Not without the person's word: it removes the way back from a database backup older than 21 November.
Done: a new database is made at schema 14 at once (the same columns and indexes as the steps made, compared table by
table, without `orphan_logs`); schema 13 takes 14 after its copy; an older one is refused unchanged. Gone: the schema steps,
`pruneKeepsakes`, `pruneExports`, `migrateHistory`, `moveYReadsOut`, `KitHistory.migrated`, the import of results and kit
cards kept beside files, of logs folders, and of logs no session claimed (one row of 3 November stays, unread). Kept: the
read of a run cut off (its log only a file), WGS Extract's reports (a new person has them too). `LegacyMigration` and
`LegacyNames` (GenWGS) went too, later that day, on the person's word. The 4 TB disk was not connected: a kit there with a results file beside its BAM is measured again.

## A lab CRAM's index waits for a reference it doesn't need  [Done the same day]

Files: Sources/GenACGT/SessionFiles.swift (`indexLabFiles`: `if file.isCRAM, workspace.reference(matching:) == nil { continue }`).
Problem: samtools index reads a CRAM's container offsets and needs no reference (`indexLabFile` says so), yet a lab CRAM
gets its index only once its reference is here. The index could be made at once, so everything that waits for the
reference starts the moment it arrives.
Proof first: on a CRAM whose reference is not on the Mac, with the network off, `samtools index` must finish and fetch
nothing (htslib's REF_PATH and REF_CACHE unset).

## Test oracles inside the Kit  [Speculative]

`YFullMarkers.parse(tsv:)`, `ChipPanel(panel:)`, `SexEstimate.isUnclear(idxstats:)`, `ClinVar.findings(calls:)`,
`ReferenceGuardian.worst`, `SortedBAMPosition.progress`, `AppFootprint.leftovers`, `DockReading.Frame.isPlain`,
`HealthFinding.section` (no inheritance): only tests call them, mostly as the slow, plain version the fast production
path is checked against. They could move into the test target; they are small, and moving them gains little.

## Kept calls of files that no longer speak for the kit  [Speculative]

The kits table lists every kept call, the card's and the others (`HaplogroupTable.calls`, `used` marks the card's). A
call of a file that is no longer the kit's best is never placed again: an ancient capture kit's 0.3x GRCh38 build still holds N* (walk 3,
mtVersion 5) while the card says H1j13* from its T2T-YMT cut. Placing kept calls of every file again when the table is
made (no file read) would keep the table's other rows current.

## Considered, not recommended

- Removing the Codable fields nothing reads (`SpeedRun.Facts`, `LabCatalog`, `SequencingDelivery`, `HealthConsent.at`):
  they are the record a person reads in speedbook.json, the catalogue, and the kits table, and the consent's date.
- Splitting `SessionVault.swift` now: the migrations are most of its size; if they go (above) it is under 1,200 lines.
- Splitting `AppModel` into stores: the topic files already give locality.

## Top recommendation

The chip's mtDNA name for every kit needs the PhyloTree licence answered first; the migrations need the person's word.
Of what can be done without either, the CRAM index is the one with a visible gain: a lab CRAM is indexed the moment
its kit opens.
