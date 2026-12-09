<!-- The text of a GitHub release: copy it into the release, fill in "What is new", keep the rest.
     Publish it as a full release, never "Set as a pre-release" (gh release create without --prerelease): GenACGT's update
     check asks GitHub's releases/latest, which skips pre-releases, so people would never be told of it. The beta is said
     by Info.plist's GenACGTStage, the title, and the note below. Then the formula's and the cask's version and sha256. -->
# GenACGT 26.3 beta

> **Beta.** GenACGT works on the kits it was tried on, but not yet on many Macs or many labs' files. Check what
> matters against another tool, and report what goes wrong in Issues. (Drop this note, and GenACGTStage in Info.plist.in, when it is no longer a beta.)

GenACGT reads a whole-genome kit on your Mac (Apple silicon, macOS 26 or later) and answers from it: haplogroups,
the files YFull and GEDmatch take, and, if you ask for it, a report of known disease variants. Nothing is sent
anywhere.

## What is new

- **Much less memory while exporting.** An export of everything (23andMe v5, GEDmatch, the panel VCF, the whole-genome
  VCF and gVCF) from a 48x genome took GenACGT to about 1 GB; it now stays under 250 MB, on a 16 GB Mac under 200 MB.
  GenACGT also gives the memory it frees back to macOS at once (it had kept freed large blocks until it quit).
- **Exports from a kit with both a BAM and its CRAM archive read the BAM:** reading by region from a CRAM made the
  panel step four times slower (a whole export 43 minutes instead of 33 on an M1 Pro).
- **The panel VCF names only the chromosomes its header declares.** A few chip positions the liftover places on
  GRCh38's unplaced contigs (164 of a million) were lines on contigs the file never declared.
- **Export no longer waits on a missing reference:** it fetches the genome itself, shown in Active, and starts.
- **GEDmatch's export is its zip alone**, the same table as 23andMe v5's under its own name; files the kit already has
  are marked with a green check and not made again.
- **Each run's log says more:** the memory GenACGT and its tools held, and for steps run in pieces the pieces' times
  with the Mac's load and temperature, so a slow run says why.
- The 23andMe v5, GEDmatch, and panel VCF files are the same as before, byte for byte, but the date line and the
  unplaced contigs' lines. Calls were checked again against GIAB's HG002 truth: unchanged.
- **Opening several new kits while a build runs no longer swells GenACGT:** a Y search reads only chrY's part of the
  liftover chain, and Y searches take turns (six kits opened at once: about 190 MB, was up to 550 MB).
- **Genopoisk's kits:** their sequencer, GeneMind SURFSeq 5000, is told by its read names (machine and flow cells), and
  their Strelka test shows as a Y test like Big Y-700, not as a low-pass genome.
- **A Y test's badge wears its reference's colour:** Big Y on GRCh38 orange, Strelka on T2T red.
- **Source Quality opens in a window of its own** (⇧⌘I, or its summary in the middle of Source's title), and Make sits
  right under Source.
- **Every link to a folder or file is Finder's icon**, first in its row, its path shown on hover.
- **The Health Report tile shows only once Health Reports are turned on** in Settings › Health, and a Y test never asks
  for a GRCh38 build for health.

## Install

```sh
brew install okungurov/genacgt/genacgt
ln -sf "$(brew --prefix)/opt/genacgt/GenACGT.app" ~/Applications/GenACGT.app
```

Installed so, it opens at once, and `brew upgrade genacgt` updates it.

## Or the zip below

GenACGT is signed ad hoc, not with an Apple Developer ID, so a downloaded copy (this zip, or the cask) is refused by
macOS the first time it opens. Once:

1. Open GenACGT; macOS refuses it. Choose Done.
2. System Settings › Privacy & Security › Security: choose Open Anyway beside GenACGT, and confirm.

Or in Terminal: `xattr -dr com.apple.quarantine /Applications/GenACGT.app`

## Remove it

GenACGT › Uninstall GenACGT… removes the app and everything it keeps for itself, and leaves your kits' files where
they are. Then `brew uninstall genacgt` removes Homebrew's record of it.
