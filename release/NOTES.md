<!-- The text of a GitHub release: copy it into the release, fill in "What is new", keep the rest.
     Publish it as a full release, never "Set as a pre-release" (gh release create without --prerelease): GenACGT's update
     check asks GitHub's releases/latest, which skips pre-releases, so people would never be told of it. The beta is said
     by Info.plist's GenACGTStage, the title, and the note below. Then the formula's and the cask's version and sha256. -->
# GenACGT 26.2 beta

> **Beta.** GenACGT works on the kits it was tried on, but not yet on many Macs or many labs' files. Check what
> matters against another tool, and report what goes wrong in Issues. (Drop this note, and GenACGTStage in Info.plist.in, when it is no longer a beta.)

GenACGT reads a whole-genome kit on your Mac (Apple silicon, macOS 26 or later) and answers from it: haplogroups,
the files YFull and GEDmatch take, and, if you ask for it, a report of known disease variants. Nothing is sent
anywhere.

## What is new

- **Updates reach you the day they come out.** While GenACGT is a beta it asks GitHub for a newer version every day
  (Settings › General), and `brew upgrade genacgt` takes it.
- **Faster and lighter builds.** libdeflate 1.27 inside samtools, bcftools and GenACGT (the same bytes, about a fifth
  less CPU in sorting and duplicate marking); no extra flagstat pass over the finished BAM; the unsorted BAM is emptied
  as soon as the sort has read it, so Temp holds much less while the parts merge; a whole-genome build asks for 1.8 GB
  of Temp per gigabase, not 2.4 (a 154 Gbp kit was refused with 385 GB free and needed 182 GB).
- **Less memory.** The first look at a new BAM (its statistics and the Y search) reads samtools' output line by line:
  a 50x BAM no longer takes GenACGT to 600 MB.
- **Write Kit Card into Files** moves a BAM's index with its new header in about a second instead of reading the whole
  BAM again; every index GenACGT builds uses the Mac's cores.
- **A lab's facts stay the lab's.** A build GenACGT made under its earlier name is no longer taken for the lab's file
  (it had carried that build's aligner and reference into the kit card as the lab's); kits affected are put right when
  they open.
- **Settings › Tools** lists the libraries built into the programs (libdeflate, htslib, htscodecs).
- **A run's time left** starts with a margin and only counts down as the run goes.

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
