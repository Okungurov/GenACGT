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
| samtools-rs (experimental, below) | the app (BundledResources/samtools-rs), when bundled with `SAMTOOLS_RS=1` | `scripts/bundle_binaries.sh` (`samtools_rs_release`, `samtools_rs_commit`) |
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

## samtools-rs (experimental, off by default)

[samtools-rs](https://github.com/gecube/samtools-rs) (MIT) is a Rust port of samtools and bcftools 1.25: on the commands
and arguments it covers, its output is theirs byte for byte. GenACGT can make the whole-genome gVCF with it. Each piece,
in place of `bcftools mpileup … | bcftools call …`, is then one process with the same arguments, which writes the same
file (`SamtoolsRS`, `Pipelines.genomePiece`):

```
SAMTOOLS_RS_ACCEL=all bcftools mpileup-call <mpileup's arguments> -- <call's arguments>
```

`SAMTOOLS_RS_ACCEL=all` turns on its NEON BAQ and a shortcut for positions where every base read is the reference's;
the output is the same with it and without. On synthetic reads (M4 Pro under load) a 5 Mb piece of a 30x genome took
1.9 s against bcftools' 5.3 s (CPU 2.2 s against 7.8 s), and GenACGT's gVCF export of a 150 Mb genome at about 10x
14.1 s against 33.4 s. Real reads have more errors, so the shortcut takes fewer positions: HG002 tells the real gain.

Why experimental: it is new, and it does not cover all of samtools and bcftools; what it lacks it refuses ("not
supported by this port"), bcftools consensus among them.
GenACGT runs it only for the gVCF's pieces of a BAM or a CRAM (a CRAM read with the export's reference, mpileup's `-f`);
everything else stays with samtools and bcftools. A piece that fails with it fails the export: turn it off and export
again.

**What it reaches.** The gVCF is the base for more than itself. When the whole-genome VCF is ticked with it, the VCF is
taken out of the gVCF; and the 23andMe, GEDmatch and panel files can be read from a gVCF of the same BAM, made in the
same export or before (`MicroarrayExport.gvcfServesChip`). With the switch on, those files come from samtools-rs' gVCF
too.

**Turning it on.** Settings › Tools › Experimental, "Make the whole-genome gVCF with samtools-rs" (UserDefaults
`experimental.samtoolsRS`; the section shows when the app carries samtools-rs). `GENACGT_SAMTOOLS_RS=1` (or `0`)
overrides the switch, for tests and the checks below. On but not bundled, the export says so in its log and uses
bcftools.

**Bundling.** Only when asked: `SAMTOOLS_RS=1 scripts/bundle_binaries.sh` builds it from its source at the pinned commit
(`samtools_rs_commit`, its tag v0.1.5), as minibwa is: once, into `~/Library/Caches/genacgt-build`, for the macOS the
app runs on. That needs Rust's cargo ([rustup](https://rustup.rs)); the first build fetches its crates from crates.io,
each pinned with its checksum in its Cargo.lock (`--locked`). Without cargo, or when the build fails, the script stops
before it bundles anything. `SAMTOOLS_RS_DIR` takes a folder instead (its `samtools` and `bcftools`, or a `bin/` with
them). Without `SAMTOOLS_RS=1` it is left out, and the app makes the gVCF with bcftools. Its `samtools` and `bcftools` are one program
that acts as the name it is run by, so they keep those names, in `BundledResources/samtools-rs/bin`, with its LICENSE,
THIRD_PARTY_NOTICES.md (the htslib, samtools and bcftools code it is derived from) and THIRD_PARTY_LICENSES.txt (the
Rust crates and libdeflate compiled into it) beside them: the app never takes them for the stock tools, nor puts them
on their PATH. The script checks it as it checks the others: it starts with an empty environment, reports its pin, and
loads only macOS's own libraries (libz, libbz2 and libSystem). `tools/check_tools.sh` checks it against `tools/versions.json`
when it is bundled.

**How it was checked.** [hts-conformance](https://github.com/gecube/hts-conformance) runs GenACGT's own calls on
bcftools 1.25 and on the port and compares what they write. For 0.1.3, at its commit ef59ab0, slice 5 (mpileup, call and
mpileup-call with GenACGT's arguments, the gVCF included, each case on a plain and on a bgzipped reference): 820 of 820
the same, and 820 of 820 again with `SAMTOOLS_RS_ACCEL=all`; slices 1-6: 111,519 of 111,534, the 15 others known
misbehaviours of samtools and bcftools themselves. Its release workflow runs all of them before it publishes: for 0.1.5,
at hts-conformance 1ddd2c3, every slice 151,744 of 151,759 (the same 15 known), and slice 5 again with
`SAMTOOLS_RS_ACCEL=all` 1,639 of 1,639.

On real genomes (0.1.1, 14 December 2026): HG002 at 60x on hs37d5 through GenACGT's own export, HG002 on T2T
(chm13v2.0), a Dante kit on GRCh38.d1.vd1, and chromosomes 20, X, Y and MT of nine labs' kits (0.6x to 73.6x, men and
women): every gVCF the same as bcftools' line for line, and on the whole genomes the chip files made from them too.
User time halved, but 0.1.1 spent 17–24 s of system time on each piece, reading the FASTA one line at a time, which ate
most of the gain; 0.1.2 reads it through a window, as htslib does.

On real genomes (0.1.3, 16 December 2026, M5 Pro): GenACGT's whole-genome export of a Dante GRCh38 BAM at 18.8x, with the
gVCF, the whole-genome VCF, 23andMe v5, GEDmatch and the panel VCF ticked together: the gVCF in 3 min 43 s against
7 min 1 s (CPU 1 h 0 min against 2 h 1 min), the whole export 315 s against 513 s; the gVCF (23,236,023 records) and the VCF
taken out of it the same record for record, the panel VCF byte for byte, 23andMe and GEDmatch but for their date line. A
tellmeGen CRAM (GRCh38, 38.6x) read with its reference: chromosome 20's 4 pieces in 27.9 s against 49.1 s and chromosome 1's
13 in 33.2 s against 58.3 s, every piece the same as bcftools'.

On real genomes (0.1.5, 17 December 2026, an M5 Pro with 24 GB and an M1 Pro with 16 GB, macOS 27.3): every samtools and
bcftools command GenACGT runs, with its arguments, on a 3.2 M-read BAM cut from a 28.9x GRCh38 kit and on chromosome 21 of
its CRAM, the same as the C tools' (32 of 32 on each Mac). The gVCF pieces of chr20:1-20000000 from a CRAM, with
`SAMTOOLS_RS_ACCEL=all` (median wall time, the records the same every time):

| CRAM | Mac | bcftools mpileup \| call | samtools-rs 0.1.5 |
|---|---|---|---|
| Sequencing.com, 28.9x | M5 Pro | 54.7 s | 34.0 s |
| Sequencing.com, 28.9x | M1 Pro | 91.5 s | 58.6 s |
| Nebula, 35.4x | M5 Pro | 39.6 s | 22.2 s |
| tellmeGen, 38.6x | M5 Pro | 46.9 s | 25.5 s |

Without `SAMTOOLS_RS_ACCEL` the gain is 8–16%.

**Checking it on HG002 chromosome 20**, before it is released: the gVCF must be the same with it on and off.

```
tools/validate/samtools_rs_gvcf_chr20.sh   # chromosome 20's pieces both ways: every line compared, the time of each
```

Through the app's own export, once each way, then the records compared (the headers differ only in the command lines,
which name the run's folder and its date):

```
EXPORT_CHECK_BAM=…/HG002_chr20_30x.bam EXPORT_CHECK_REF=…/hs37d5.fa EXPORT_CHECK_OUT=/tmp/rs-off GENACGT_SAMTOOLS_RS=0 tools/test.sh --filter ExportCheck
EXPORT_CHECK_BAM=…/HG002_chr20_30x.bam EXPORT_CHECK_REF=…/hs37d5.fa EXPORT_CHECK_OUT=/tmp/rs-on GENACGT_SAMTOOLS_RS=1 tools/test.sh --filter ExportCheck
for d in /tmp/rs-off /tmp/rs-on; do bcftools view -H $d/*/*.genome.g.vcf.gz | md5; done
```
