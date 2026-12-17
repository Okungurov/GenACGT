# Testing GenACGT on another Mac (M1 Pro 16 GB, M4)

The zip holds GenACGT.app, leftovers.sh and m1_measure.sh. The app is signed ad hoc, so after copying it:

    xattr -dr com.apple.quarantine GenACGT.app
    mv GenACGT.app ~/Applications/        # or /Applications
    open ~/Applications/GenACGT.app

It needs the macOS in VERSION.txt or later (bcftools asks for it). macOS asks again for access to Desktop, Documents, and removable volumes.

## 1. Install (10 minutes)
- It opens, no "damaged" or "unidentified developer" message after the xattr line; the window shows.
- Settings › Hardware names the chip, the cores (P and E), and the memory right.
- Settings › Folders: choose Reference, Results, Temp (Temp on the internal disk); Database row shows GenACGTAllkitsinfo.sqlite in Application Support/GenACGT.
- Settings › References: download GRCh38 (and its index: Download, not Build, when listed).
- Open a kit (a small one first: a Y and MT cut or a 0.4x file): header, first analysis, haplogroups.

## 2. Runs worth timing (same kit on both Macs, so the times compare)
1. Realign a 30x CRAM to GRCh38 (every run takes every core at a lower priority). Start `sudo ./m1_measure.sh` first, stop it at the end.
2. A Y and MT cut for YFull (candidates then bwa mem T2T).
3. A GEDmatch export from the GRCh38 build.
4. A kit's CRAM archive with Replace the BAM with the CRAM ticked (the check, the results carried, the BAM trashed).
5. A run on a Mac doing other work (a video, many tabs): memory pressure should cut threads, never crash.

What to read from the measure file and the run's log:
- Do the aligner's threads sit on the E cores only (E-Cluster busy, P clusters idle)? If so the low priority sends the run to the slow cores: set QoS instead of nice.
- Peak memory against 16 GB, swap used, and whether the run paused (the log says why).
- Total time against this Mac's estimate (the estimate must show a clock time, never "not known").

## 3. Uninstall (the whole point of the second half)
Two rounds: first keeping things, then keeping nothing.

Round A, keep the kits database and every reference genome (turn Keep the reference genomes GenACGT downloaded on; it is off by default, the ones you brought are kept by default):
1. Before anything: `./leftovers.sh` (what is there), note it.
2. GenACGT › Uninstall GenACGT… (or Settings › Storage), all three Keep switches on, Uninstall.
3. The app is gone at once (no window coming back); nothing new in the Trash, and a cleaner watching the Trash
   (Pearcleaner's Sentinel) does not open.
4. After a minute: `./leftovers.sh` lists only Application Support/GenACGT with the database in it (and a database
   moved in Settings › Folders › Database stays in its BaseGenACGT folder); the references and their indexes are where
   they were; no "Launch Services still lists the app" line.
5. Install again: every kit is back, a first launch otherwise (settings asked again).

Round B, keep nothing:
1. Uninstall with all three Keep switches off.
2. After a minute: `./leftovers.sh` must say nothing of GenACGT's is left. Anything listed is a bug: send the list.
3. Check by hand: ~/Applications/GenACGT.app gone; ~/Library/Application Support/GenACGT gone; `defaults read
   com.genacgt.app` says it does not exist; the Reference folder holds no FASTA or index; a Temp chosen in Settings
   holds no genacgt-… folder; a database folder chosen in Settings is gone with BaseGenACGT; every kit's folders and
   files untouched: the lab's files, and the GenACGT-… folders with the BAM, FASTQ, CRAM, and exports GenACGT made.
   Uninstall never deletes them (there is no switch for it, 22 November 2026).
4. Install again from the zip: it starts as a first launch.

## 4. Install and update through Homebrew, with nothing published (tried on the M1 Pro, 3 December 2026)

A local tap and a local answer in place of GitHub's, so the whole path runs offline:

1. Two zips of the app made with `ditto -c -k --keepParent`: the build as it is (26), and a copy whose Info.plist says
   26.1, signed again ad hoc (`codesign --force -s -`). Two formulas from `release/genacgt-formula.rb` with
   `file:///…/GenACGT-<version>.zip` and each zip's sha256.
2. `brew tap-new --no-git genacgttest/local`, the 26 formula into its Formula/genacgt.rb, `brew install
   genacgttest/local/genacgt` (with HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_FROM_API=1), then
   `ln -sf "$(brew --prefix)/opt/genacgt/GenACGT.app" ~/Applications/GenACGT.app`.
3. A release JSON as GitHub's (tag_name 26.1, html_url, body, published_at, draft, prerelease) served by
   `python3 -I -m http.server 8765 --bind 127.0.0.1`, and `defaults write com.genacgt.app updates.url
   http://127.0.0.1:8765/latest.json` (only an address on the Mac is taken: `AppUpdate.localTestURL`).
4. Open GenACGT: it checks by itself 30 s after the launch (no `updates.lastCheck` yet); ⌥⌘U shows the offer.
   Copy Command, quit, the 26.1 formula into the tap, `brew upgrade genacgt`.
5. Help › Uninstall GenACGT…, `brew uninstall genacgt`, `brew untap genacgttest/local`, stop the server, then
   `tools/leftovers.sh` (it names Homebrew's records and a link in Applications that points at nothing).

What it showed on 3 December 2026:

| Step | Result |
|---|---|
| 26 from the formula, through the link | no quarantine mark, `codesign --verify --deep --strict` passes, opened with no Gatekeeper dialog |
| The check at launch and ⌥⌘U | both requests reached the server (17:22:07, 17:22:58) |
| The offer, Copy Command | the clipboard held `brew upgrade genacgt` (read with `osascript -e "the clipboard as text"`; pbpaste over ssh sees none) |
| `brew upgrade genacgt` | 26.1 in place, the link alive, no quarantine, signature intact, Kits, Reference, yfull kept |
| 26.1 | opens, checks (17:32:08), finds nothing newer, quits normally, during the speed test too |
| The first quit of 26, sent with osascript before the upgrade | refused, "User cancelled" (-128), no window on the screen; not seen again, cause not found |
| `brew upgrade` while the app ran | it removed 26's files under the running app; the update's alert says to quit first |
| Help › Uninstall GenACGT… (26.1, opened through the link) | the app inside the keg went (INSTALL_RECEIPT.json and sbom.spdx.json stayed for brew), the link in Applications too, the support folder and the settings domain (updates.url with it) |
| `brew uninstall genacgt`, untap, then `tools/leftovers.sh` | "nothing of GenACGT's is left" |

Not tried this way: the real request to GitHub once a release exists (after publishing, 26 should say it is up to date).

### 4b. Update Now in 26.4.1, and the real path from 26.3 (M1 Pro, 16 December 2026)

The real path first, with GitHub and the published tap: the formula's 26.3 asked GitHub 30 s after its launch
(updates.lastCheck written), and 26.4.1's own command, `brew upgrade --formula okungurov/genacgt/genacgt` run with no
terminal, put 26.4.1 in place (exit 0, the link alive, no quarantine, signature intact). 26.3's bare `brew upgrade
genacgt` fails on Homebrew 7.0.20 with the cask untrusted ("Refusing to load cask … from untrusted tap"): fixed in
26.4.1. 26.3 refused a quit sent with osascript again ("User cancelled", -128) with no run going; it was ended with
SIGTERM. Cause not found (an older version facing a newer database is a guess).

Then the button, with nothing published: a copy of 26.4.1 whose Info.plist says 26.4.2 (signed again ad hoc, zipped
with ditto), the M1's okungurov tap's formula pointed at it (`file:///…`, its sha256), GitHub's answer served on
127.0.0.1:8765 (`updates.url`), `updates.install` false so only the button installs, and the app opened with
`open --env HOMEBREW_NO_AUTO_UPDATE=1` so brew kept the local formula.

| Step | Result |
|---|---|
| 26.4.1 opened | asked the local answer at launch and 30 s later (09:28:01, 09:28:34) |
| Update in the bar, Update Now (the person's click) | asked again 09:30:57; brew upgrade ran; 26.4.2 running from its Cellar at 09:31:05, about 8 s |
| After | opt and the link in ~/Applications at 26.4.2, no quarantine, signature intact, the kits database kept |
| Back | the tap's formula restored, `brew uninstall --force --formula genacgt`, `brew install --formula okungurov/genacgt/genacgt`: the published 26.4.1, signature intact |

Not tried: the cask's copy (Caskroom, /Applications) through the button; a release published after 26.4.1 reaching it
from GitHub.

