<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/wordmark-dark.svg">
    <img alt="GenACGT" src="docs/images/wordmark-light.svg" width="412" height="79">
  </picture>
</h1>

**[Download GenACGT](https://github.com/Okungurov/GenACGT/releases/latest)**: on the release page, under Assets, choose
`GenACGT-<version>.zip` (about 34 MB; it unpacks to GenACGT.app). The green Code button and "Source code (zip)" give
the source, not the app. With Homebrew, see [Install](#install). Needs a Mac with Apple silicon and macOS 26 or later.

> **Beta.** GenACGT is a beta: it works on the kits it was tried on, but not yet on many Macs or many labs' files.
> Check what matters against another tool, and report what goes wrong in [Issues](https://github.com/Okungurov/GenACGT/issues).

GenACGT is a native macOS app for whole-genome sequencing (WGS) kits. You point it at a lab's files, and it
measures what they hold: coverage, sex, quality, the Y and mitochondrial haplogroups, and known health variants.
It aligns the reads to a reference genome, keeps the result as a CRAM (about half a BAM's size), and makes the
raw-data files that genealogy services take.

It runs only on your Mac. There is no server and no account, and GenACGT uploads nothing. The results sit in one
local database, and the files it makes sit beside your kit.

## What it looks like

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/at-work-dark.png">
  <img alt="GenACGT building a T2T CRAM: the Live Activity's card with the time left, the kit's window with the run, previous kits of every kind of test under it, and the Dock" src="docs/images/at-work-light.png" width="760">
</picture>

A build at work, with made-up kits: the kit's own page with its files and the run, and under it the kits you opened
before. GenACGT reads whole genomes, low-pass genomes, Big Y, chip files, and ancient-DNA capture kits. One person's
tests stand together under their name, with the best answer of each. The window's frame and the run wear the build's
colour: T2T red, GRCh38 orange, GRCh37 blue.

Every kit is kept in a database on your own Mac: lab, kit ID, build, coverage, haplogroups. A kit stays in the list when
its big files go to cold storage (an archive disk, or a CRAM kept elsewhere).

### At work

<img alt="The same build from start to end: the bases run through the Live Activity and the Dock icon, the time left counts down, then the Y and mitochondrial haplogroups come out letter by letter" src="docs/images/at-work.gif" width="760">

The same build from start to end, sped up to a quarter of a minute. The Live Activity in the menu bar (macOS 27.3 and later) has the
time left and the step it is at; the Dock icon sequences its ladder and comes to rest on the icon's own A C G T. After the
build the haplogroups are read, and come out letter by letter. The bottom bar names the YFull trees they are read with.

## Requirements

- macOS 26 or later, on Apple silicon (arm64).
- Enough disk for the references and the work. A build of a 38.6x genome took 133 GB at its peak, its finished 60 GB
  CRAM counted, besides the lab's own files. GenACGT says before a build when the disk is too full for it. Keep the
  temporary folder (Temp) on the Mac's internal disk: some external SSDs (QLC ones) slow down once their cache is full,
  and a whole genome then sorts several times slower.
- Memory: 16 GB is enough (How long it takes, below); with more, more runs side by side.
- Optional: the Xcode Command Line Tools for Cyrius (CYP2D6), whose Python it uses. PharmCAT (medicine advice)
  runs on its own Java, which GenACGT downloads with it. GenACGT says what to install when it needs it.

## What it does

- **Reads a kit.** FASTQ pairs, BAM and CRAM files, and chip raw data (23andMe, AncestryDNA, MyHeritage,
  FTDNA) or a VCF. It joins a lab's lanes and fixes FASTQ pairs that are out of step.
- **Knows the labs.** Nebula, Dante, YSEQ, tellmeGen, Sequencing, MyHeritage, Biocampus, FTDNA, Genotek, and
  others, each told by its kit IDs and file names, and the capture panels of ancient-DNA labs. The labs and panels
  are data, not code: another one is one more line in `BundledResources/labs/catalog.json` (`docs/LABS.md`).
- **Measures it.** Coverage over the reference, the share of the genome read, mapping, duplicates, insert size,
  base quality, sex, and whether a sample holds more than one person's DNA. Each check says what it found and
  why it matters.
- **Finds haplogroups.** The Y haplogroup is called on YFull's tree, and the mitochondrial one on YFull's
  MTree, from the reads or from a whole-genome VCF. Both are kept with the kit and updated when the trees change.
- **Builds alignments.** GRCh38 with minibwa, T2T-CHM13 with bwa-mem4 (or the
  other where you choose it), from the lab's FASTQ, BAM, or CRAM, whatever genome that was aligned to, written straight
  to a CRAM; hold Option (⌥) in the Build window for a BAM. A part of minibwa's work runs on the Mac's GPU where that was
  measured to be faster, with the same reads in the same places. A build that was cut off (a crash, a flat battery) goes on from
  what it had finished: the FASTQ lanes already aligned, or the parts of a lab's BAM or CRAM.
- **Exports.** 23andMe v5 raw data, a GEDmatch file, a VCF in the panel's format, and a whole-genome VCF or gVCF
  for health reports. `docs/EXPORTS.md` says what each one is for and who takes it.
- **Reports health, only if you turn it on.** GenACGT comes without ClinVar, PharmCAT, or AlphaMissense: you choose
  to turn Health Reports on, to download these public databases, and to run them on your own genome, on your own Mac;
  GenACGT runs the tools you choose and shows what they report. Settings › Health switches it on. A report then reads the genome
  at ClinVar's sites, the medicine advice from PharmCAT, and AI predictions from AlphaMissense. Every finding
  says how sure it is. It is for research and education: it shows what public databases say about your genome,
  and it is not for medical decisions. A report is not a diagnosis: take it to a doctor or a genetic counsellor.
- **Puts a person's tests together.** A whole genome, a chip, and a Big Y of one person stand as one group, with the
  best answer of each test in one summary. GenACGT compares the kits' DNA on your Mac and asks when two look like the
  same person, or when one name covers two people; it never joins them by itself.
- **Shows its work.** On macOS 27.3 and later a build, a reading or an export stands in the menu bar as a Live Activity,
  with what is being done, the time left, and the haplogroup as it is found.
- **Keeps each kit's history.** What was added, read, found, moved, or sent to the Trash, and each haplogroup's
  change, with the date.

## Big Y tests

A Big Y is not better than a whole genome. It reads less of the Y: about a fifth less covered length, and 7–10%
fewer of the positions the haplogroup tree uses. For placing a person on the tree, a whole genome is the better
test. The Big Y has its own uses, which `docs/BIGY.md` explains with the measurements.

## Capture kits (ancient DNA)

A library enriched by hybridisation capture (an ancient-DNA lab's 1240K panel, with Y and mitochondrial baits) reads
chosen sites, not the whole genome. GenACGT marks such a kit as Capture, not low pass, and shows no genome-wide
coverage for it. It takes the capture from the lab's own text report beside the kit, or from your choice (right-click
the Test badge › Set Test). The lab's haplogroups are kept as the lab's words, never as GenACGT's own measurement.
Coverage over the panel's sites and a 1240K export are not built yet.

## Accuracy

On GIAB's HG002 reference (chromosome 20 at 30x, against the confident regions), GenACGT calls 99.43% of the
SNVs correctly and finds 99.26% of the true ones. For indels it is 95.6% and 93.8%. At sites known in advance, as
the health report reads ClinVar's, it finds 97.0% of the indels; the 3% it misses (long insertions, indels in long
repeats) are the limit of the caller it uses, bcftools. A neural-network caller running on the Mac's GPU and Neural
Engine is the next step for them. `docs/VALIDATION.md` has the method and the numbers.

## How long it takes

Whole builds to GRCh38, from the lab's file to a finished CRAM (aligned, sorted, duplicates marked), measured on
24 December 2026, one run each:

| Mac | Kit | From | Time |
|---|---|---|---|
| M5 Pro, 18 cores, 24 GB | 27.5x | FASTQ, 68 GB | 23 min |
| M5 Pro, 18 cores, 24 GB | 38.6x | CRAM, 56 GB | 25 min |
| M1 Pro, 10 cores, 16 GB | 25.8x | CRAM | 44 min |

On both Macs a part of minibwa's work ran on the GPU. Another Mac takes its GPU only with 24 GB of memory or more and when
GenACGT's own speed test (the Developer window, ⌥⌘,) shows a gain; else it aligns on the CPU. `docs/PERFORMANCE.md` has the steps.

## Built on the work of others

GenACGT is a small app on top of decades of other people's work, given away to everyone. It would be nothing without
them. Thank you.

- **[WGS Extract](https://wgsextract.github.io)** and **Randy Harr**, who has led it since 2020 (begun by City
  Farmer): it showed what a person can do with their own sequencing data on their own computer, and GenACGT carries
  that idea on. Without Randy, GenACGT would not exist.
- **Valery Metov** ([valalav](https://github.com/valalav)), who brought the author into this world, helps him find
  his way in it, and read GenACGT's code through: his review of December 2026 made it safer and more exact, and his
  per-locus quality reference is the ground of how GenACGT judges the Y's markers.
- **Heng Li**, for [bwa](https://github.com/lh3/bwa) and [minibwa](https://github.com/lh3/minibwa) (with Nils Homer),
  the beginning of every genome GenACGT builds, **Benjamin Demaille** for [bwa-mem4](https://github.com/IPNP-BIPN/bwa-mem4),
  bwa mem's alignment in a fraction of its time, and **the samtools team** (Genome Research Ltd.) for
  [samtools, bcftools and htslib](https://www.htslib.org), through which every file is read, sorted and called.
- **George Gaál** ([gecube](https://github.com/gecube)), for [samtools-rs](https://github.com/gecube/samtools-rs), a
  port of samtools, bcftools and minibwa to Rust: every build and every reading runs on it now, with the same records
  as the originals, and it is why they are this fast on a Mac. Every question put to George came back as a release.
- **Brent Pedersen**, for [somalier](https://github.com/brentp/somalier), whose sites tell two tests of one person.
- **[YFull](https://www.yfull.com)**, for the open [YTree](https://github.com/YFullTeam/YTree) and
  [MTree](https://github.com/YFullTeam/MTree), and **Thomas Krahn** ([YSEQ](https://www.yseq.net)) for
  [YBrowse](https://ybrowse.org): every haplogroup GenACGT names stands on them.
- **Erasmus MC** (Arwin Ralf, Diego Montiel González, Kaiyin Zhong, Manfred Kayser) for
  [yleaf](https://github.com/genid/Yleaf), which read GenACGT's Ys until December 2026; **Mannis van Oven** for
  [PhyloTree](https://www.phylotree.org) and the **haplogrep** team in Innsbruck for its
  [rCRS-oriented copy](https://github.com/genepi/phylotree-rcrs-17).
- **The Telomere-to-Telomere Consortium** ([T2T-CHM13](https://github.com/marbl/CHM13)), **the Genome Reference
  Consortium**, **the 1000 Genomes Project**, **UCSC**, **NCBI** and **the NCI Genomic Data Commons**, for the
  reference genomes and the chains between them.
- **ClinVar** and its submitters, **PharmGKB/ClinPGx**, **CPIC** and **DPWG** ([PharmCAT](https://pharmcat.org)),
  **Illumina** ([Cyrius](https://github.com/Illumina/Cyrius)), **Google DeepMind**
  ([AlphaMissense](https://zenodo.org/records/10813168)), **Orphanet** and **UniProt**, for what the health report
  reads; **[Genome in a Bottle](https://www.nist.gov/programs-projects/genome-bottle)** (NIST), for the truth sets
  that check it.
- **Owen Earl** for [Jost](https://indestructibletype.com/Jost.html), the type GenACGT is set in.

`docs/CREDITS.md` lists every one of them with its authors, the paper to cite, and its licence; `Licenses/NOTICES.txt`
travels inside the app. If you use GenACGT's results in your work, please cite the tools and data they come from.

## Install

With [Homebrew](https://brew.sh), one command:

```sh
brew install --cask okungurov/genacgt/genacgt
```

GenACGT goes into your Applications folder (Launchpad and Spotlight find it) and opens at once. Homebrew 7 asks once
whether to trust the tap: answer y. Later, `brew upgrade --cask okungurov/genacgt/genacgt` updates it; from 26.4.1 on,
GenACGT does that itself while nothing runs (Update Now in the bottom bar, or by itself; Settings › General › Updates
turns it off), so Homebrew always knows the version you have. If Homebrew says the tap is untrusted, run
`brew trust okungurov/genacgt` once.

GenACGT is signed ad hoc, not with an Apple Developer ID, and is not notarized by Apple. Homebrew marks what a cask
downloads as quarantined, and macOS would then refuse an app without Apple's signature until Open Anyway; GenACGT's
cask takes that mark off the app it has just installed, since you asked for it with that command. GenACGT cannot be in
the App Store at all, since it installs PharmCAT and Cyrius when you ask for
health reports.

Installed earlier with `brew install okungurov/genacgt/genacgt` (the formula, in Homebrew's own folder)? Move to the
cask: `brew uninstall genacgt && brew install --cask okungurov/genacgt/genacgt`. Your kits and settings stay.

### The release's zip

Downloaded from the [release page](https://github.com/Okungurov/GenACGT/releases/latest) (`GenACGT-<version>.zip` under Assets), GenACGT carries the
quarantine mark, and the first time you open it macOS refuses it with a warning that it cannot check the app. Once:

1. Open GenACGT from Applications; macOS refuses it. Choose Done (not Move to Trash).
2. Open System Settings › Privacy & Security, scroll down to Security, and choose Open Anyway beside GenACGT.
3. Confirm with your password or Touch ID. GenACGT opens, and from then on opens as any other app.

Or, in Terminal, take away the mark:

```sh
xattr -dr com.apple.quarantine /Applications/GenACGT.app
```

From then on GenACGT updates itself from the release's zip, with no question from macOS. It takes only a zip signed with
its author's own key (the `.zip.sig` beside it on the release page), so another file put there in its place is refused.

The source and every build step are in this repository, so you can check what you run, or build it yourself (below): a
build made on your Mac opens without this.

### From source

samtools and bcftools are built first, from their release tarballs, into one prefix: the commands are in
`docs/TOOLS.md` (How they are built). Then:

```sh
git clone https://github.com/Okungurov/GenACGT GenACGT
cd GenACGT
TOOL_PREFIX=$HOME/Library/Caches/genacgt-build/prefix-1.25 scripts/bundle_binaries.sh --open
# builds minibwa, bwa-mem4 and samtools-rs from their pinned commits, copies them and the other two into BundledResources,
# builds the app, installs it in /Applications. bwa-mem4 and samtools-rs need Rust's cargo (https://rustup.rs)
```

The steps that need data from outside the repository:

```sh
scripts/build_manifest.sh <raw data file>   # the 23andMe v5 panel for exports, from a 23andMe v5 file of your own
scripts/bundle_haplogroups.sh               # the MTree, PhyloTree, rCRS and the GRCh38 to T2T chain, from their homes
scripts/bundle_yfull.sh                     # YFull's YTree and YBrowse's positions, as GenACGT downloaded them
```

The first keeps a file's rsIDs, chromosomes and positions, never a genotype; without it the app has no panel for
microarray exports. Without the other two it names no haplogroups. Of the bundled tools, samtools and bcftools are built
as `docs/TOOLS.md` says, minibwa, bwa-mem4 and samtools-rs by `scripts/bundle_binaries.sh`; their licences are in `Licenses/`.

To run the tests:

```sh
tools/test.sh      # unit tests; the end-to-end tests run only when the bundled tools are built
tools/selftest.sh  # the app's own checks, on a temporary store
```

## Your data

GenACGT keeps its database in `~/Library/Application Support/GenACGT`, or in the folder you choose in Settings ›
Folders › Database. Results are stored in the database, and the files GenACGT makes sit beside your kit, in
folders it names. Nothing is sent anywhere (`PRIVACY.md` says what the app asks the network for). `docs/DATA.md` lists everything the app keeps and what it leaves out.

GenACGT moves one kind of file of yours, by renaming it on the same disk: when the lab's reads (a BAM, a CRAM, FASTQ)
lie loose in a kit's Source folder, they go into a folder named for the kit inside it, together with the files named
after them (an index, an MD5), so the lab's files are in one place and GenACGT's folders beside them. Nothing else in the
folder moves, nothing is copied or changed in a file, and nothing is moved in iCloud Drive or another cloud folder, while
a run is going, while a build of the kit waits for its genome, or while a file is still downloading. It happens when a
kit added since 17 November 2026 is read, and
Storage › Put the Lab's Files in a Folder… does it when you ask. If one file cannot be moved (locked in the Finder, or
in a folder GenACGT may not write in), every file stays where it was and the kit's History says which file and why; the
History lists each move too.

GenACGT › Uninstall GenACGT… removes the app, its database, its settings, its caches, and the macOS permissions it
was given, and leaves your kits and whatever you choose to keep. `brew uninstall genacgt` removes only the app, so use
Uninstall first. `tools/leftovers.sh` lists what, if anything, is left.

Downloads are made when you ask for them, in Settings › Genomes and Settings › Health: the reference genomes, the
YFull trees and YBrowse's positions, ClinVar, PharmCAT and its Java, Cyrius, and AlphaMissense. One comes by itself:
when a kit's BAM or CRAM is aligned to a genome the Reference Genome folder doesn't have, that genome is fetched as the
kit opens (from the Trash when it is there, else from GenACGT's mirror on Zenodo or the genome's own source), since a
CRAM can't be read without it and a BAM's mitochondrion, exports and health reads need it. For GRCh37 or GRCh38 that
is just under 1 GB. Reference genomes and aligner indexes are checked by MD5 or SHA-256 before they are used.

## Documentation

- `docs/BIGY.md`: the Big Y test against a whole genome
- `docs/VALIDATION.md`: accuracy against GIAB's HG002
- `docs/ALIGNERS.md`: why minibwa, and what it costs in quality
- `docs/CANDIDATES.md`: the rules for picking reads for the T2T build
- `docs/EXPORTS.md`: each export, what it is for, and who takes it
- `docs/LABS.md`: the labs and capture panels GenACGT knows
- `PRIVACY.md`: what stays on your Mac, what leaves it, and why a problem report is public
- `docs/DATA.md`: what GenACGT keeps and what it does not collect
- `docs/INDEXES.md`, `docs/PERFORMANCE.md`: index and run times on the Macs measured; `docs/INDEXES.md` also says how
  to download a genome or an index yourself, on a line that drops
- `docs/GLOSSARY.md`: the words the app uses
- `docs/CREDITS.md`, `Licenses/NOTICES.txt`: whose work GenACGT stands on, the papers to cite, and the licences

## Licence

GenACGT is free software under the GNU General Public License, version 3 (`LICENSE`). The programs and data it
carries keep their own licences, listed in `Licenses/NOTICES.txt`. The source of the bundled GPL programs is
attached to each release.

GenACGT is for research and for your own information. It is not a medical device, and it has not been validated
for clinical use.
