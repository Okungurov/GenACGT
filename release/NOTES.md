<!-- The text of a GitHub release: copy it into the release, fill in "What is new", keep the rest.
     Publish it as a full release, never "Set as a pre-release" (gh release create without --prerelease): GenACGT's update
     check asks GitHub's releases/latest, which skips pre-releases, so people would never be told of it. The beta is said
     by Info.plist's GenACGTStage, the title, and the note below. Then the formula's and the cask's version and sha256. -->
# GenACGT 26.4.1 beta

> **Beta.** GenACGT works on the kits it was tried on, but not yet on many Macs or many labs' files. Check what
> matters against another tool, and report what goes wrong in Issues. (Drop this note, and GenACGTStage in Info.plist.in, when it is no longer a beta.)

GenACGT reads a whole-genome kit on your Mac (Apple silicon, macOS 26 or later) and answers from it: haplogroups,
the files YFull and GEDmatch take, and, if you ask for it, a report of known disease variants. Nothing is sent
anywhere.

## What is new

**26.4.1** updates itself on Homebrew 7.0.20 and later, which loads a tap's formula or cask only once it is trusted:
26.4's `brew upgrade genacgt` also looked at the tap's cask of the same name and stopped there when that was not
trusted. GenACGT now names the formula or the cask by its whole name, which trusts that one and loads nothing else. If
26.4 says Homebrew could not update it, run once in Terminal `brew upgrade --cask okungurov/genacgt/genacgt`
(`--formula` if you installed the formula).

**26.4:**

- **A whole-genome build takes half the time and half the disk.** The aligner's reads go into bins by position, each bin
  is sorted whole in memory, and the sorted bins flow straight into duplicate marking: a 104-gigabase kit on an M5 Pro
  in 22.5 minutes instead of 45, with 84 GB of Temp instead of 179. A 16 GB Mac sorts two bins at a time, without swap.
- **Each haplogroup is read from the build that reads it best.** The Y comes from the T2T build, filled in from GRCh38
  where T2T read nothing; the mtDNA from the same file, so both name one build. A GRCh37 or GRCh38 BAM's mtDNA is found
  with no genome downloaded.
- **A Y call no longer stands on markers that mislead every kit:** 31,000 of YFull's markers whose alleles do not fit the
  tree, that women read, that read two alleles or sit in repeated copies, are set aside, and a site counts from 3 reads.
  Designed by Valery Metov. One damaged read of an ancient kit no longer pulls its Y onto a sister branch, and the Y's
  help says where GRCh38 alone reads another branch.
- **Haplogroups are found again only on a newer YFull tree, or by Find Again**, and GenACGT asks for the trees as YFull
  publishes them, once a month.
- **A folder of several people's kits** (twenty CRAMs and BAMs side by side) is no longer read as one kit: Problems
  offers Split into Kits, one kit per person.
- **Health Report:** pathogenic variants of low penetrance (HFE, CHEK2, GBA1) are found and say so; two changes in one
  recessive gene go to discuss with a doctor, not carrier status; Medicines show every diplotype PharmCAT finds; Export
  PDF shows the report as it will print before it is saved.
- **The mixed-sample check judges each site by its depth,** so a clean 15–20x kit is no longer called a mix of people.
- **Labs and tests:** AncestryDNA's chromosomes 23–26 are read as X, Y and MT; a Big Y VCF's lines that failed FTDNA's
  own filters, or lie outside its regions, are left out; a Strelka kit says how much of the Y it read.
- **Active names the kit a run is for,** the kit stays first in Previous Kits while its run goes, and the time left no
  longer leaps at a step's start or shows 8 hours for a 1-hour build.
- **Each run's log says what every step cost:** processor time, bytes read and written, memory held, and the Mac's
  memory compression.
- **Downloads go on where a dropped connection left them,** and wait for the internet on a network with no way out.
- **While a run goes, the bottom bar's Disk shows the room the run will take**, filled as it writes with a stretch of DNA.
- **GenACGT works lighter:** at rest it uses a third of the processor it did, the Dock's icon stands still while the
  screens are dark, and the app opens with half the work on its main thread.
- **A kit moved by hand to another disk opens its own session again,** two kits' files of the same name and size keep
  their own results, and a build's half-written file is never taken for the kit's.
- **Open Kit takes a single CRAM, BAM or FASTQ:** its folder is the kit, or a folder of its own is made for it.
- Fixes from George Gaál's pull requests: one copy of GenACGT per database, the database's alert without a crash.

## Install

```sh
brew install --cask okungurov/genacgt/genacgt
```

Installed so, GenACGT is in your Applications folder, opens at once, and updates itself through Homebrew.

## Or the zip below

GenACGT is signed ad hoc, not with an Apple Developer ID, so the zip's copy is refused by
macOS the first time it opens. Once:

1. Open GenACGT; macOS refuses it. Choose Done.
2. System Settings › Privacy & Security › Security: choose Open Anyway beside GenACGT, and confirm.

Or in Terminal: `xattr -dr com.apple.quarantine /Applications/GenACGT.app`

## Remove it

GenACGT › Uninstall GenACGT… removes the app and everything it keeps for itself, and leaves your kits' files where
they are. Then `brew uninstall genacgt` removes Homebrew's record of it.
