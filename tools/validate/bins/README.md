# Sorting in bins: how the numbers in docs/PERFORMANCE.md section 25 were made

Every number there comes from one of these scripts or from a build run in the app (its log: Kit History, open the run).
They need the app installed (`genacgt-bins` in /Applications/GenACGT.app/Contents/MacOS) and samtools (the app's own:
`~/Library/Caches/com.genacgt.app/tools/launch-*/BundledResources/bin/samtools`, or set `SAMTOOLS`).

## 1. Bins to work on (`make_bins.sh`)

    tools/validate/bins/make_bins.sh KIT.bam WORK [REGIONS...]

Takes a sorted, indexed BAM (any of your builds), reads the regions (default chr1 chr2 chr3), shuffles the records by
name as an aligner hands them on (`samtools collate`), and splits them into bins as a build does (`genacgt-bins split
--bins 316 --threads 8 --level 1`). The bins are kept in WORK/b.keep. PersonU's chr1-3: 151 M records, 70 bins, 1:44 on
an M5 Pro.

## 2. The sort step alone, N sorts at a time (`par.sh`)

    WORK=... tools/validate/bins/par.sh 8 4 6 9 12 18

For each N: the bins sorted N at a time into FIFOs, read in order into `markdup -@18 --write-index`, the same total
memory shared (9,840 MB, what the app gave 8 sorts on a 24 GB Mac); then the md5 of every record (`samtools view | md5`),
which must be the same for every N.

## 2b. The same with duplicates marked per bin (`par_markdup.sh`)

    WORK=... tools/validate/bins/par_markdup.sh 4 6 8 12 18

As `par.sh`, but each bin's chain is `sort | markdup -u` and the reader only packs and indexes
(`samtools view -@18 -b --write-index`): the app's way since 111656f. The md5 must equal `par.sh`'s.

## 3. markdup per bin against one markdup (`perbin.sh`)

    WORK=... tools/validate/bins/perbin.sh

Sorts every bin to a file, marks duplicates once over all of them in order (what the app does) and once per bin side
by side, then compares the two BAMs record by record: the records whose flags differ are the pairs whose mates lie in
another bin.

## 4. Whole builds in the app

Turn the address on (`defaults write com.genacgt.app automation.addresses -bool true`), open the kit's folder with
GenACGT, then `open 'genacgt://build?session=<kit>&target=grch38'`. The old way: `defaults write com.genacgt.app
build.sortInBins -bool false` before, `defaults delete com.genacgt.app build.sortInBins` after. The run's log ends with
the step times. Compare two builds' BAMs with `samtools flagstat` and `samtools view | md5` (records only, no header).
Turn the address off again afterwards (`defaults delete com.genacgt.app automation.addresses`).
