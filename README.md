<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/wordmark-dark.svg">
    <img alt="GenACGT" src="docs/images/wordmark-light.svg" width="412" height="79">
  </picture>
</h1>

**[Download GenACGT](https://github.com/Okungurov/GenACGT/releases/latest)**: on the release page, under Assets, choose
`GenACGT-<version>.zip` (about 27 MB; it unpacks to GenACGT.app). The green Code button and "Source code (zip)" give
the source, not the app. With Homebrew, see [Install](#install). Needs a Mac with Apple silicon and macOS 26 or later.

> **Beta.** GenACGT 26.1 is a beta: it works on the kits it was tried on, but not yet on many Macs or many labs' files.
> Check what matters against another tool, and report what goes wrong in [Issues](https://github.com/Okungurov/GenACGT/issues).

GenACGT is a native macOS app for whole-genome sequencing (WGS) kits. You point it at a lab's files, and it
measures what they hold: coverage, sex, quality, the Y and mitochondrial haplogroups, and known health variants.
It builds reference-aligned BAMs and makes the raw-data files that genealogy services take.

It runs only on your Mac. There is no server and no account, and GenACGT uploads nothing. The results sit in one
local database, and the files it makes sit beside your kit.

## What it looks like

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/health-report-dark.png">
  <img alt="The Health Report window: findings with their sources, and medicines as the guidelines word them" src="docs/images/health-report-light.png" width="680">
</picture>

The Health Report window, which you turn on yourself in Settings › Health. The kit is a public example (GIAB's HG002)
and the findings in the picture are made up to show the layout, not a real person's results. Every line names its
source and links to it; the medicines are the CPIC and DPWG guidelines' words, not GenACGT's advice.

### Your kits stay yours

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/kits-family-dark.png">
  <img alt="Kits: a made-up family, a low-pass genome, a Big Y-700 and an ancient-DNA capture kit, each kept as a card in the local database" src="docs/images/kits-family-light.png" width="680">
</picture>

Every kit you open becomes a card in a database on your own Mac: lab, kit ID, build, coverage, haplogroups. The card
stays when the big files go to cold storage (an archive disk, or a CRAM kept elsewhere), so the kit is still there,
and its health report can still be updated. The kits above are made up (Test 1 and 2 a father and son; then a
low-pass genome, a Big Y-700 and a skull's capture kit) to show that GenACGT reads these tests too.

### At work

<img alt="GenACGT building GRCh38: the run's card fills the chromosomes in orange while the Dock icon sequences its ladder, then comes to rest on A C G T as the build ends" src="docs/images/at-work.gif" width="760">

While GenACGT builds, a run's card fills the genome chromosome by chromosome in its build's colour (GRCh38 orange,
T2T red, GRCh37 blue), and the Dock icon sequences its ladder at a pace that follows the Mac's load, coming to rest on
the icon's own A C G T when the work ends. The bottom bar names the YFull trees the haplogroups are read with.

## Requirements

- macOS 26 or later, on Apple silicon (arm64).
- Enough disk for the references and the work. A whole-genome BAM needs about 1 GB of temporary space per
  gigabase of reads (about 100 GB for a 30x genome), besides the reads and the new BAM. Keep the temporary
  folder (Temp) on the Mac's internal disk: some external SSDs (QLC ones) slow down once their cache is full,
  and a whole genome then sorts several times slower.
- Memory: 16 GB builds, but slowly.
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
  MTree. Both are kept with the kit and updated when the trees change.
- **Builds alignments.** GRCh37, GRCh38, and T2T-CHM13 BAMs, with minibwa (or bwa mem where you choose it), and
  a CRAM archive.
- **Exports.** 23andMe v5 raw data, a GEDmatch file, a VCF in the panel's format, and a whole-genome VCF or gVCF
  for health reports. `docs/EXPORTS.md` says what each one is for and who takes it.
- **Reports health, only if you turn it on.** GenACGT comes without ClinVar, PharmCAT, or AlphaMissense: you choose
  to turn Health Reports on, to download these public databases, and to run them on your own genome, on your own Mac;
  GenACGT runs the tools you choose and shows what they report. Settings › Health switches it on. A report then reads the genome
  at ClinVar's sites, the medicine advice from PharmCAT, and AI predictions from AlphaMissense. Every finding
  says how sure it is. It is for research and education: it shows what public databases say about your genome,
  and it is not for medical decisions. A report is not a diagnosis: take it to a doctor or a genetic counsellor.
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
  which align every genome GenACGT builds, and **the samtools team** (Genome Research Ltd.) for
  [samtools, bcftools and htslib](https://www.htslib.org), through which every file is read, sorted and called.
- **[YFull](https://www.yfull.com)**, for the open [YTree](https://github.com/YFullTeam/YTree) and
  [MTree](https://github.com/YFullTeam/MTree), and **Thomas Krahn** ([YSEQ](https://www.yseq.net)) for
  [YBrowse](https://ybrowse.org): every haplogroup GenACGT names stands on them.
- **Erasmus MC** (Arwin Ralf, Diego Montiel González, Kaiyin Zhong, Manfred Kayser) for
  [yleaf](https://github.com/genid/Yleaf), whose method GenACGT's Y call is ported from; **Mannis van Oven** for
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
- **Owen Earl** for [Jost](https://indestructibletype.com/Jost.html), the type of GenACGT's name.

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
the App Store at all, since it carries GPL-3 tools (bwa, minibwa) and installs PharmCAT and Cyrius when you ask for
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

Each update of this kind is a new download and asks once more. The source and every build step are in this
repository, so you can check what you run, or build it yourself (below): a build made on your Mac opens without this.

### From source

samtools, bcftools and bwa are built first, from their release tarballs, into one prefix: the commands are in
`docs/TOOLS.md` (How they are built). Then:

```sh
git clone https://github.com/Okungurov/GenACGT GenACGT
cd GenACGT
TOOL_PREFIX=$HOME/Library/Caches/genacgt-build/prefix-1.25 scripts/bundle_binaries.sh --open
# builds minibwa from its pinned commit, copies the four tools into BundledResources, builds the app, installs it in /Applications
```

The steps that need data from outside the repository:

```sh
scripts/build_manifest.sh --wgsextract [WGS Extract folder]   # the 23andMe v5 panel for exports
scripts/bundle_haplogroups.sh [WGS Extract folder]            # the yleaf tables and the haplogroup data
```

Both scripts take their files from [WGS Extract](https://wgsextract.github.io), a separate GPL-3 program, which is
not in this repository. Both stop with an error that names the missing file when the folder is not there. Without
their output, the app has no 23andMe v5 panel (for microarray exports) and no yleaf marker lists (the Y search uses them). Of the bundled tools, samtools, bcftools and bwa are built
as `docs/TOOLS.md` says and minibwa by `scripts/bundle_binaries.sh`; their licences are in `Licenses/`.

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

Downloads are made when you ask for them, in Settings › References and Settings › Health: the reference genomes, the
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
