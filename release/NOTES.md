<!-- The text of a GitHub release: copy it into the release, fill in "What is new", keep the rest.
     Publish it as a full release, never "Set as a pre-release" (gh release create without --prerelease): GenACGT's update
     check asks GitHub's releases/latest, which skips pre-releases, so people would never be told of it. The beta is said
     by Info.plist's GenACGTStage, the title, and the note below (drop both when it is no longer a beta). Then the formula's
     and the cask's version and sha256. Older versions' notes are on their release pages. -->
# GenACGT 26.5 beta

> **Beta.** GenACGT works on the kits it was tried on, but not yet on many Macs or many labs' files. Check what
> matters against another tool, and report what goes wrong in Issues.

GenACGT reads a whole-genome kit on your Mac (Apple silicon, macOS 26 or later) and answers from it: haplogroups,
the files YFull and GEDmatch take, and, if you ask for it, a report of known disease variants. Nothing is sent
anywhere.

## What is new

- **A build is written straight to a CRAM.** No BAM on the way and no second pass: a 38.6x genome in 41 minutes on an
  M5 Pro, a 25.8x one in 69 on an M1 Pro. The 38.6x genome's CRAM is 60 GB. Hold Option (⌥) in the Build window
  for a BAM.
- **samtools-rs by George Gaál runs the whole path**: sorting, marking, CRAM, statistics, and minibwa's own port, with
  the same records as the C tools at every step checked (version 0.2.3).
- **The Mac's GPU helps minibwa** where that is faster: on an M5 Pro and an M1 Pro, 2 to 7% off a whole build by our
  measurements; on another Mac with 24 GB or more, when its own speed test shows a gain. The records are the same.
- **A build that was cut off goes on.** After a crash, a flat battery, or a forced restart, GenACGT offers Continue: the
  FASTQ lanes already aligned are kept and, on an M5 Pro, the parts of a lab's BAM or CRAM. On other Macs a whole genome
  from a BAM or CRAM starts again.
- **The menu bar shows the work** (a Live Activity, macOS 27.3 and later): each kind of work with its own look, the
  time left, and the haplogroup as it is found.
- **A person's tests stand together.** Kits with one Person make a group with the best answer of each test, and GenACGT
  asks when two kits' DNA looks like one person's, or one name covers two people. The comparison stays on your Mac.
- **A lab's BAM or CRAM is realigned without FASTQ on disk**, part by part, straight into the aligner.
- **Haplogroups are read from a whole-genome VCF too**, and the mtDNA shows its deepest branch alone.
- **GenACGT's own type and signs**: Jost through the whole app (Settings › General turns the system's font on), a sign
  for each file and each kind of test, bases in their colours.
- **Own keys**: Help › Keyboard Shortcuts… lists every command's keys; click one to change it.
- **Settings in five tabs**, long explanations behind a "?".
- **Every copy updates itself, and only from a signed zip**: a copy installed from the zip downloads the next one from
  GitHub, checks its author's signature, and takes the old copy's place once GenACGT has quit. A Homebrew copy updates
  through Homebrew, as before.
- **Source names every hand that touched the reads**: the lab, WGS Extract, or your own tools. A lab's file you moved into
  one of the kit's GenACGT folders still counts as the lab's.
- **Smaller things**: the start window is a table of your kits with a search; a menu says why a command is off; Forget
  Session says what it removes; results files an older GenACGT wrote beside a kit go to the Trash.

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

`GenACGT-26.5.zip.sig` is the author's signature of the zip: GenACGT checks it before it updates itself.

## Remove it

GenACGT › Uninstall GenACGT… removes the app and everything it keeps for itself, and leaves your kits' files where
they are. Then `brew uninstall genacgt` removes Homebrew's record of it.
