# The command-line tools in GenACGT

GenACGT ships four programs, and samtools-rs, a port of three of them that runs in their place (below), and calls them as separate processes. Each keeps its own licence (Licenses/NOTICES.txt).
Developer › Bundled Tools lists them with what each is used for, the version it reports, and a GitHub link
to the release it was built from (`BundledResources/upstream.tsv`).

| Program | Version now | Upstream | Built from | Used for |
|---|---|---|---|---|
| samtools | 1.25 | https://github.com/samtools/samtools | release tarball | BAM and CRAM: sort, index, statistics, the Y and mtDNA pileups |
| bcftools | 1.25 | https://github.com/samtools/bcftools | release tarball | variant calling (VCF, gVCF, exports, health reads) |
| bwa-mem4 | 4.5.0 (commit a7d3129) with GenACGT's changes | https://github.com/IPNP-BIPN/bwa-mem4 | the commit and `scripts/patches/bwa-mem4-4.5.0.patch` | bwa mem's alignment in Rust: the second aligner in Build CRAM, and YFull's T2T file |
| minibwa | r429 (master, commit 18bd00a) | https://github.com/lh3/minibwa | the commit | the default aligner for GRCh37 and GRCh38 |

htslib 1.25 is built into samtools and bcftools (not shipped on its own), with libdeflate 1.27 linked in (1.26 from 5 December, 1.27 from 6 December: the same bytes, a fifth less CPU in sort and markdup; 5 December
2026: BGZF through libdeflate, not zlib; on HG002 chr20 30x sort took 40% less CPU, markdup 49% less and 36% less time,
a four-part unpack 17% less time, every read, call, and count the same: docs/PERFORMANCE.md section 17). The programs load
only macOS's own zlib, bzip2, liblzma and ncurses; nothing else is carried.

## Where the pins are

`scripts/bundle_binaries.sh` holds the versions: `samtools_release`, `bcftools_release`, `minibwa_commit`, and
`bwa_mem4_release` with `bwa_mem4_commit`. Each bundled program must report its pin (the script warns otherwise). Nothing installs or updates
these by itself: MacPorts, Homebrew, and the Command Line Tools are not used at build time, so their versions cannot
change what the app carries.

## How they are built

Build the two C programs into one prefix, all for macOS 26 (the app's minimum; a newer target would raise the app's
minimum, and build.sh checks it):

```
export MACOSX_DEPLOYMENT_TARGET=26.0
P=$HOME/Library/Caches/genacgt-build/prefix-1.25
# libdeflate as a static library (no cmake needed: its lib/ sources, as its CMakeLists builds them), so the tools load nothing more
tar xzf libdeflate-1.27.tar.gz && mkdir -p $P/include $P/lib obj && for f in libdeflate-1.27/lib/*.c libdeflate-1.27/lib/arm/cpu_features.c; do
  clang -O2 -arch arm64 -fvisibility=hidden -Ilibdeflate-1.27 -c $f -o obj/$(basename $(dirname $f))-$(basename $f .c).o; done \
  && ar rcs $P/lib/libdeflate.a obj/*.o && cp libdeflate-1.27/libdeflate.h $P/include/
D="CPPFLAGS=-I$P/include LDFLAGS=-L$P/lib"
# htslib first; --disable-libcurl keeps the network out of the tools; configure must say "libdeflate... yes"
tar xjf htslib-1.25.tar.bz2 && cd htslib-1.25 && ./configure --prefix=$P --disable-libcurl --with-libdeflate $D && make && make install && cd ..
# samtools and bcftools against that htslib source folder (samtools --version then lists libdeflate=yes)
tar xjf samtools-1.25.tar.bz2 && cd samtools-1.25 && ./configure --prefix=$P --with-htslib=$PWD/../htslib-1.25 $D && make && make install && cd ..
tar xjf bcftools-1.25.tar.bz2 && cd bcftools-1.25 && ./configure --prefix=$P --with-htslib=$PWD/../htslib-1.25 $D && make && make install && cd ..
```

minibwa is built by the script itself from the pinned commit with `gpl=0` (into `~/Library/Caches/genacgt-build`), or from a folder
given as `MINIBWA_BIN`. bwa-mem4 likewise, with Rust's cargo, from its commit with GenACGT's patch (`BWA_MEM4_BIN` takes a
binary built elsewhere; one without the patch has no `--fixmate-bam`, which every build uses). Then bundle and build the app:

```
TOOL_PREFIX=$P scripts/bundle_binaries.sh --open
```

The bundle is then checked: every tool runs with an empty environment, and nothing outside macOS is linked.

## How an upgrade is checked

GenACGT is validated on GIAB's HG002 (docs/VALIDATION.md). An upgrade is released only after:

1. the pins are changed, the tools built, and `scripts/bundle_binaries.sh` run;
2. `tools/test.sh` passes, and `tools/selftest.sh` exits 0;
3. `tools/validate/hg002_chr20.sh` gives the same figures as before, or the difference is explained in
   docs/VALIDATION.md (run once with the old tools via `GENACGT_BIN_DIR=<old bin folder>` and once with the new);
4. for an aligner, `tools/validate/aligners_chr20.sh <folder> minibwa` (or `bwa-mem4`) scores the new aligner against the
   truth and the old one, and the index archives are checked: a new index must be byte-identical to the archived one,
   or the archives are packed and uploaded again (docs/INDEXES.md);
5. `tools/release_sources.sh --check` shows 200 for every source, and Licenses/NOTICES.txt names the new versions.
6. `tools/check_tools.sh` exits 0. It reads the bundled binaries, htslib's report of htscodecs and libdeflate, GenACGT's own libdeflate, and `tools/versions.json` (the approved versions, and
   which tool each index archive was built and checked with), and fails when they disagree. Change `versions.json`
   only once steps 1–5 have passed.

## Keeping up: what we follow, and how often

Everything GenACGT ships or downloads with a version of its own is listed once, in `tools/versions.json`: `approved`
(the version checked and released) and `follow` (where its newest release is read). Developer › Bundled Tools shows the four
programs and, under Built In, the libraries inside them (htslib, htscodecs, libdeflate; Kit `BuiltInLibrary`).

| Component | In | Pin in the code |
|---|---|---|
| samtools, bcftools, minibwa, bwa-mem4 | the app (BundledResources/bin) | `scripts/bundle_binaries.sh` |
| samtools-rs (below) | the app (BundledResources/samtools-rs) | `scripts/bundle_binaries.sh` (`samtools_rs_release`, `samtools_rs_commit`) |
| htslib, htscodecs | samtools and bcftools | `scripts/bundle_binaries.sh` (the build prefix) |
| libdeflate | htslib and GenACGT | the build prefix; `Sources/CLibdeflate` (its header's version) |
| PharmCAT, Temurin JRE | downloaded in Settings › Health | Kit `PharmCAT.version`, `PrivateJava.version` (with SHA-256s) |
| Cyrius and its packages | pip, GenACGT's Python | Kit `Cyrius.requirements` |

Data the app updates by itself (YFull's trees, YBrowse, ClinVar on the person's download) is not followed here.

Every Monday, and before a release:

1. `tools/check_upstream.py` asks each project for its newest release (read only). Exit 0: all current; 1: something is
   newer, with its release page; 2: a source did not answer.
2. For each newer one, read its release notes: a fix that touches what GenACGT does (BAM/CRAM/VCF reading, calling,
   alignment, deflate) is worth an upgrade; others can wait for the next.
3. Upgrade on a branch, through the check below, then move the pin in the code, `approved` and `follow.ours` in
   `tools/versions.json`, `NOTICES.txt` and `docs/CREDITS.md` together. `tools/check_tools.sh` and the unit test
   `BuiltInLibrariesTests` fail while the code and `versions.json` disagree.

## Where new releases are announced

On each repository on GitHub: Watch → Custom → Releases only. The tags appear by mail, one per release. minibwa has
no tag since v0.7 (r421); its master is followed by its commit log instead.

## bwa-mem4

[bwa-mem4](https://github.com/IPNP-BIPN/bwa-mem4) by Benjamin Demaille (MIT) is bwa mem's alignment in Rust. From 26.5 it stands
in bwa's place (Heng Li, GPL-3.0), which is no longer in the app. GenACGT's changes are in `scripts/patches/bwa-mem4-4.5.0.patch`:

- `--fixmate-bam`: it writes the BAM that `samtools fixmate -m | samtools view -b` would, so a build has one process, not three;
- reads of satellites (alpha satellite, T2T's centromeres) whose second-best hits it left out are searched again as bwa mem does;
- every record says its mate's mapping quality (MQ), as bwa's do since 0.7.18, also when the mate is unmapped;
- `-p` takes reads without a mate beside them, as bwa does: single-end files (Ultima: MyHeritage) and mixed ones. It refused them.

Checked on 25 December 2026: the haplogroup data of a 27.5x kit (4,978,232 pairs) and a million single reads on T2T give
bwa 0.7.19's records byte for byte; so do 1.2 million single reads of a MyHeritage CRAM through `-p`. Single reads and pairs mixed
give bwa's records too, but for a pair that the end of a batch cuts in two, one a batch at most: both align such a pair as two
single reads, and `samtools fixmate` after bwa then marks them as mates.

Its index is its own: `.bwt.2bit.64`, `.pac`, `.ann`, `.amb` beside the FASTA. bwa's index (`.bwt`, `.sa`) is of no use to it.

## samtools-rs

[samtools-rs](https://github.com/gecube/samtools-rs) by George Gaál (MIT) is a Rust port of samtools and bcftools 1.25 and
of minibwa r429. GenACGT carries release 0.2.3 beside the C programs and runs it in their place: every samtools and
bcftools command, `minibwa map`, and every minibwa index.

**Its minibwa has GenACGT's changes** (since 26.5, 25 December 2026): `scripts/patches/samtools-rs-0.2.3-minibwa.patch`, applied
to the release's commit and built by `scripts/bundle_binaries.sh`, whichever way samtools and bcftools come. The output is the
same, byte for byte; what it no longer waits for or computes for nothing, and the times, are in docs/PERFORMANCE.md (section 38).
`minibwa version` ends its Extensions line with `genacgt`, and the patch lies beside the tool in the app. A patch fits one
release only: with a new samtools-rs, carry it over, or leave it out when the release is as fast without it.
`SAMTOOLS_RS_PATCH=0` bundles the release's own.

**Who runs what** (Kit `SamtoolsRS`). `Port` is the copy the app carries, `ToolSet` holds the programs of a run. Two switches in
Developer › Bundled Tools, both on unless set off: one for samtools and bcftools, one for `minibwa map`. For a test,
`GENACGT_SAMTOOLS_RS` and `GENACGT_MINIBWA_RS` (`0` or `1`) say it for one launch. Three things do not follow the switches:

- a command or option the port lacks runs on the C program (`runnable`, `missing`);
- a minibwa index is always the port's work: minibwa itself is built without its GPL part, bwtgen, which `index -l` needs.
  The files are the same byte for byte (docs/PERFORMANCE.md, 28);
- a gVCF's region is one process while the port is on, two in a pipe while it is off:
  `bcftools mpileup-call <mpileup's arguments> -- <call's arguments>`. The VCF, 23andMe, GEDmatch and panel files taken
  out of that gVCF come from it too.

`SAMTOOLS_RS_ACCEL` tells the port which faster paths to take; the output is the same with each. GenACGT sets `all` for
samtools and bcftools, and the GPU's part of the mapping as Developer › Aligner says.

**Bundling.** `scripts/bundle_binaries.sh` builds it with cargo from the pinned commit, its crates as `Cargo.lock` names them, once,
into `~/Library/Caches/genacgt-build`; `SAMTOOLS_RS_DIR=<folder>` takes an unpacked release, as GenACGT's own releases do;
`SAMTOOLS_RS=0` leaves it out. It has a folder of its own, `BundledResources/samtools-rs`, because its programs have the C
ones' names; its licence and the notices of the code it derives from lie beside `bin`. The script and `tools/check_tools.sh`
ask each of its programs for its version.

**What the switch rests on** (19 December 2026, when it became the default):

| Checked | Result |
|---|---|
| every samtools and bcftools command the app runs (`tools/validate/samtools_rs_all.zsh`) | 39 of 39 the same, M5 Pro and M1 Pro |
| gVCF regions of nine labs' kits, 0.6x to 73.6x (`tools/validate/gvcf_piece_rs.zsh`) | the same record for record, 53-64% of the time |
| `minibwa map` on 1M pairs of eight labs (`tools/validate/minibwa_mem.zsh`) | the same SAM byte for byte, 17-34% less CPU |
| a whole-genome export of a Dante kit, 18.8x, all five files | the same records; 315 s against 513 s, M5 Pro |
| a whole build of a 27.5x FASTQ | the same records; 37.8 min against 49.7, M5 Pro; 103 against 136, M1 Pro |

Its author checks each release against bcftools 1.25 with [hts-conformance](https://github.com/gecube/hts-conformance), GenACGT's
own calls among the cases. Every number of ours, release by release, is in `docs/measurements/runs.csv` and
docs/PERFORMANCE.md.

**A new release** goes through the first three rows of that table on both Macs, then one whole build.
