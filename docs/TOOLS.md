# The command-line tools in GenACGT

GenACGT ships four programs and calls them as separate processes. Each keeps its own licence (Licenses/NOTICES.txt).
The Tools window (Settings › Tools) lists them with what each is used for, the version it reports, and a GitHub link
to the release it was built from (`BundledResources/upstream.tsv`).

| Program | Version now | Upstream | Built from | Used for |
|---|---|---|---|---|
| samtools | 1.25 | https://github.com/samtools/samtools | release tarball | BAM and CRAM: sort, index, statistics, the Y and mtDNA pileups |
| bcftools | 1.25 | https://github.com/samtools/bcftools | release tarball | variant calling (VCF, gVCF, exports, health reads) |
| bwa | 0.7.19 | https://github.com/lh3/bwa | tag v0.7.19 | bwa mem: an aligner in Build BAM, and YFull's T2T file |
| minibwa | r429 (master, commit 18bd00a) | https://github.com/lh3/minibwa | the commit | the default aligner for GRCh37, GRCh38, and T2T |

htslib 1.25 is built into samtools and bcftools (not shipped on its own), with libdeflate 1.27 linked in (1.26 from 5 December, 1.27 from 6 December: the same bytes, a fifth less CPU in sort and markdup; 5 December
2026: BGZF through libdeflate, not zlib; on HG002 chr20 30x sort took 40% less CPU, markdup 49% less and 36% less time,
a four-part unpack 17% less time, every read, call, and count the same: docs/PERFORMANCE.md section 17). The programs load
only macOS's own zlib, bzip2, liblzma and ncurses; nothing else is carried.

## Where the pins are

`scripts/bundle_binaries.sh` holds the versions: `samtools_release`, `bcftools_release`, `bwa_release`, and
`minibwa_commit`. Each bundled program must report its pin (the script warns otherwise). Nothing installs or updates
these by itself: MacPorts, Homebrew, and the Command Line Tools are not used at build time, so their versions cannot
change what the app carries.

## How they are built

Build the three C programs into one prefix, all for macOS 26 (the app's minimum; a newer target would raise the app's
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
# bwa (GitHub's tag archive has no tarball asset)
tar xzf v0.7.19.tar.gz && cd bwa-0.7.19 && make && cp bwa $P/bin/ && cd ..
```

minibwa is built by the script itself from the pinned commit (into `~/Library/Caches/genacgt-build`), or from a folder
given as `MINIBWA_BIN`. Then bundle and build the app:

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
4. for an aligner, `tools/validate/aligners_chr20.sh <folder> minibwa` (or `bwa`) scores the new aligner against the
   truth and the old one, and the index archives are checked: a new index must be byte-identical to the archived one,
   or the archives are packed and uploaded again (docs/INDEXES.md);
5. `tools/release_sources.sh --check` shows 200 for every source, and Licenses/NOTICES.txt names the new versions.
6. `tools/check_tools.sh` exits 0. It reads the bundled binaries, htslib's report of htscodecs and libdeflate, GenACGT's own libdeflate, and `tools/versions.json` (the approved versions, and
   which tool each index archive was built and checked with), and fails when they disagree. Change `versions.json`
   only once steps 1–5 have passed.

## Keeping up: what we follow, and how often

Everything GenACGT ships or downloads with a version of its own is listed once, in `tools/versions.json`: `approved`
(the version checked and released) and `follow` (where its newest release is read). Settings › Tools shows the four
programs and, under Built In, the libraries inside them (htslib, htscodecs, libdeflate; Kit `BuiltInLibrary`).

| Component | In | Pin in the code |
|---|---|---|
| samtools, bcftools, bwa, minibwa | the app (BundledResources/bin) | `scripts/bundle_binaries.sh` |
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
