# Aligner indexes to download

An aligner reads a reference genome through an index built once per reference. Building one takes about 34 minutes
on one core and, for minibwa, 10 to 12 GB of memory at its peak: fine on a Mac with 24 GB, a strain on one with 16.
An index depends only on the FASTA and the aligner, so GenACGT can fetch a ready one instead: Settings › Genomes,
the index mark with ↓ (Download, or Build It Here). Code: Kit `IndexCatalog`, `IndexInstaller`; app `IndexDownloader`.

## What is packed

`tools/make_index_archives.sh` packs each index as `<fasta>.<engine>.tar.xz` (files named `index<suffix>`, so the
archive fits the FASTA under any name) and writes `catalog.json` with what the app checks: the FASTA's size and MD5,
the archive's size and SHA-256, each file's size.

| Reference (the file GenACGT downloads) | Index | Archive | Unpacked |
|---|---|---:|---:|
| GRCh37 `hs37d5.fa` | minibwa | 4.17 GB | 7.06 GB |
| GRCh38 `GCA_000001405.15_GRCh38_no_alt_analysis_set.fna` | minibwa | 4.08 GB | 6.97 GB |
| T2T `chm13v2.0.fa` | minibwa | 3.98 GB | 7.17 GB |
| GRCh38 `GCA_000001405.15_GRCh38_no_alt_analysis_set.fna` | bwa-mem4 | 6.39 GB | 10.85 GB |
| T2T `chm13v2.0.fa` | bwa-mem4 | 6.44 GB | 10.91 GB |

The minibwa ones were built 14 November 2026 on an M5 Pro (24 GB) from the official FASTAs (`ReferenceCatalog`'s sources, unpacked) with
`minibwa index -l <fasta> <fasta>` (minibwa 0.7-r421), the bwa-mem4 ones for 4.5.0: T2T's with `bwa-mem4 index <fasta>` (24 December 2026),
GRCh38's from bwa's index of the same FASTA by `tools/bwt2mem4.c` (25 December). GenACGT never builds a whole genome's bwa-mem4 index itself: it downloads it. bwa's indexes (until 26.4) stay in
the Zenodo record for older versions of the app.

| Build | Time | Peak memory |
|---|---:|---:|
| minibwa -l, GRCh38 | 33.5 min | 9.8 GB |
| minibwa -l, hs37d5 | 34.2 min | 11.9 GB |
| minibwa -l, T2T | 33.2 min | 11.3 GB |
| bwa-mem4 index, T2T | 9.3 min | not measured (GRCh38: 52 GB) |
| `tools/bwt2mem4.c` from bwa's `.bwt` and `.sa`, either genome | 10 s | 10.1 GB |

`bwa-mem4 index` sorts every suffix of the genome at once: 52 GB, so on a 24 GB Mac it lives in swap (GRCh38 was stopped after 28 minutes,
still sorting). bwa builds the same Burrows-Wheeler transform in pieces and merges them (36 minutes, 6 GB); `bwt2mem4` only writes it in
bwa-mem4's layout and works out the suffix array's places at every 8th row from bwa's every 32nd. T2T's file made this way is `bwa-mem4
index`'s own, byte for byte; GRCh38's `.pac`, `.ann` and `.amb` are the same from both programs.

## How it was checked

- The FASTAs in the Reference Genome folder here are the official ones byte for byte (MD5 of hs37d5.fa and
  chm13v2.0.fa against the unpacked downloads).
- The indexes can be built again by anyone: T2T's minibwa index built with -l from the official FASTA is the same
  bytes as the one built earlier with the default builder, and bwa's index the same bytes as one built on 18 October.
- Each archive is read to its end after packing and must hold every index file whole (a first run packed two links).
- The four archives of 2026's autumn were taken through the app's installer (`packedArchivesInstallAsListed`, run with
  `GENACGT_INDEX_ARCHIVES` and `GENACGT_INDEX_FASTAS`): SHA-256, unpack, sizes; every unpacked file compared byte for
  byte with the index it was packed from. About two minutes per archive.
- The record is published (23 November 2026). The archive's address answers with HTTP 200 and the size the record gives
  (hs37d5 minibwa: 4,170,402,828 bytes). The app's own download and unpacking from it is not yet run on a clean install.

## What the app does with one

1. The index is offered for a FASTA of the size the list names; before anything is fetched the FASTA's MD5 must match.
2. The archive is downloaded, its size and SHA-256 checked. A piece cut off is fetched again, up to five times over
   about 45 seconds; a network gone for longer fails the download, and the next try starts it over (#11). On such a
   line, download it yourself (below).
3. It is unpacked into a hidden folder beside the FASTA; every file's size is checked; only then do the files move
   into place. A failed check leaves the folder as it was, and the index can be built here as before.
4. A person's own FASTA (another GRCh38, a renamed-contigs copy) has no index in the list: minibwa's is built here, and bwa-mem4 is not offered for it.

## Downloading a genome or an index yourself

On a line that drops (a phone's hotspot, a train), a tool that resumes is the surer way: `curl -C -` goes on from where
it stopped each time it is run again. GenACGT finds what is put in its Reference Genome folder.

**Where.** The Reference Genome folder: `~/Library/Application Support/GenACGT/Reference`, or the folder chosen in
Settings › Folders. FASTAs are found there and two folders down. Download somewhere else and move only the finished
FASTA and index in: a `.fa.gz` left in the folder counts as a FASTA too, one samtools can't read.

**When.** Before the kit is opened. When a kit opens and the genome its BAM or CRAM is aligned to is not in the folder,
GenACGT starts downloading it itself (Settings › Genomes stops it). The folder is not watched: it is read again
when GenACGT reads a kit, so a genome put there while a kit is open is seen after switching to another kit and back,
or after opening GenACGT again.

**The genome**, unpacked, under its exact name: Build GRCh37, GRCh38 and T2T use GenACGT's own genome of the build,
found by its file name (another FASTA is built on only as its own row in Build CRAM).

| Build | File | GenACGT's mirror (Zenodo record 24505592) | MD5 of the FASTA |
|---|---|---|---|
| GRCh37 | `hs37d5.fa` | `hs37d5.fa.tar.xz` | `12a0bed94078e2d9e8c00da793bbc84e` |
| GRCh38 | `GCA_000001405.15_GRCh38_no_alt_analysis_set.fna` | `GCA_000001405.15_GRCh38_no_alt_analysis_set.fna.tar.xz` | `a6da8681616c05eb542f1d91606a7b2f` |
| T2T-CHM13 | `chm13v2.0.fa` | `chm13v2.0.fa.tar.xz` | `42b830df45df08ab63068e9128156e56` |

```sh
f=GCA_000001405.15_GRCh38_no_alt_analysis_set.fna
curl -L -C - -O "https://zenodo.org/records/24505592/files/$f.tar.xz"   # cut off? run it again
tar -xJf "$f.tar.xz"                                                     # gives $f
md5 -q "$f"                                                              # a6da8681616c05eb542f1d91606a7b2f
mv "$f" ~/Library/"Application Support"/GenACGT/Reference/
```

The genome's own source works too (`url` in `BundledResources/references/known.json`): its `.fa.gz` is plain gzip,
unpacked with `gzip -dc`. GenACGT lays its own `.fai` beside these genomes when Settings › Genomes is opened;
otherwise samtools makes one the first time the genome is read.

**The minibwa index**, which a build needs; GenACGT downloads it itself the first time a build asks for it. The archive
holds `index.mbw` and `index.l2b`, which go beside the FASTA as `<FASTA>.mbw` and `<FASTA>.l2b`:

| FASTA | Archive (Zenodo record 24241986) | SHA-256 of the archive |
|---|---|---|
| `hs37d5.fa` | `hs37d5.fa.minibwa.tar.xz` | `f07e2c42b893ad0fb559846aad4672dc21ffe2e9d071cac73ce25c03a5480acd` |
| `GCA_000001405.15_GRCh38_no_alt_analysis_set.fna` | `GCA_000001405.15_GRCh38_no_alt_analysis_set.fna.minibwa.tar.xz` | `a1b67af5f4d205dcbbe10e9701edcb549a7e96d070c516fed5d5edd6cafc63cc` |
| `chm13v2.0.fa` | `chm13v2.0.fa.minibwa.tar.xz` | `c48245bcdc4d1180b23dcf5a0843a688c4cb1d45efa32727be25e41824fc15ea` |

```sh
f=GCA_000001405.15_GRCh38_no_alt_analysis_set.fna
curl -L -C - -O "https://zenodo.org/records/24241986/files/$f.minibwa.tar.xz"
shasum -a 256 "$f.minibwa.tar.xz"     # a1b67af5…63cc, before unpacking
tar -xJf "$f.minibwa.tar.xz"          # gives index.mbw and index.l2b
mv index.mbw ~/Library/"Application Support"/GenACGT/Reference/"$f".mbw
mv index.l2b ~/Library/"Application Support"/GenACGT/Reference/"$f".l2b
```

Each file's size is in `BundledResources/indexes/catalog.json` (`files`), with the archives for bwa-mem4.

**A second copy** of every index archive, those for bwa-mem4 and for bwa (GenACGT 26.4 and older) too, is on GitHub:
[genacgt-indexes](https://github.com/Okungurov/genacgt-indexes/releases). GitHub takes at most 2 GB a file, so the archives are cut
into parts; its README says how to join them, and `SHA256SUMS` has the sums of the parts and of the whole archives, which
are Zenodo's. GenACGT itself downloads from Zenodo.

**What GenACGT checks then.** Its own downloads are checked; what is put in by hand mostly isn't. A FASTA is recognised
by its contigs, and before an index is downloaded for one, its MD5 must match. An index counts as soon as its two
files are there, so check the archive's SHA-256 before unpacking it.

`tools/fetch_references.sh <folder> hs37d5 grch38 t2t`, in a clone of this repository with the bundled tools built,
does the genome part from the official sources: it resumes, checks the source's MD5 where it gives one, the FASTA's MD5 and the contigs,
and makes the `.fai`. It also keeps each `.fa.gz` and writes `manifest.tsv` and `SOURCES.md` for the mirror, so give it
another folder and move the FASTA and its `.fai` in. With `--index` it builds the indexes here (about 35 minutes each)
instead of downloading them.

## To publish

0. `tools/fetch_references.sh <folder> --index` downloads hs37d5, GRCh38 (no ALT), and T2T-CHM13 from their official
   sources, checks each (the server's size, NCBI's MD5, the unpacked FASTA's MD5 the index list expects, the contigs
   against `BundledResources/references/known.json`), builds the indexes, and writes `manifest.tsv` and `SOURCES.md`
   (sources, terms, citations) for the record. The `.fa.gz` files can go into the same record as mirrors: all three
   may be redistributed (T2T-CHM13 is CC0; NCBI places no restrictions on GenBank data, GRCh38 and hs37d5's parts
   among it; 1000 Genomes data is released without embargo, to be cited). Tried 22 November 2026 on GRCh38: 1 minute.
   Then `tools/zenodo_upload.sh <draft id> <folder>/*.gz <folder>/SOURCES.md <folder>/manifest.tsv` puts the nine
   references into the same draft, and `tools/zenodo_publish.sh <draft id> <folder>` shows the record's new title and
   description; `--metadata` writes them, `--publish` checks every file the app fetches is there, publishes (no way
   back), and points `known.json` and `catalog.json` at the record. The record is 24241986, published on
   23 November 2026 (DOI 10.5281/zenodo.24241986, https://zenodo.org/records/24241986); the four index archives were
   built on 14 November 2026 and uploaded before publication (upload dates are not kept here). The archives were built with minibwa 0.7-r421 and bwa 0.7.17-r1188. The record's licence
   is CC BY 4.0 (it was CC0): hs38DH's HLA alleles are IPD-IMGT/HLA's (CC BY-ND), which asks for credit; the
   description says each file keeps its source's terms.
1. Upload the four archives (15.2 GB) to one Zenodo record (50 GB per record, a DOI). Suggested title: "Aligner
   indexes of hs37d5, GRCh38 (no alt), and T2T-CHM13v2.0 for minibwa 0.7 and bwa 0.7.17". The references are
   public; the description can quote this page.
2. In `catalog.json` replace `https://zenodo.org/records/RECORD/files` with the record's file address, and check one
   URL answers (`curl -sI`).
3. Copy it to `BundledResources/indexes/catalog.json`, build, and download one index in Settings › Genomes.
4. When minibwa or bwa-mem4 is updated, check whether its index changed before packing again: build one index with the new
   binary from the same FASTA and compare its SHA-256 with the archived files. On 23 November 2026, minibwa r421 and r429
   built byte-identical indexes of hs37d5.fa (`.mbw` and `.l2b`; a fresh r429 build matches the archive published on Zenodo, checked the same day; the same holds for the GRCh38 no-ALT and CHM13 minibwa indexes, rebuilt with r429 and compared with their archives), and bwa 0.7.17 and 0.7.19 built the same five files of
   CHM13 (checked against the archive), so the archives stay and only the `tool` label in catalog.json would change. A different index means packing again and uploading again. The list ships with the app so that
   it always describes indexes the bundled aligners read.
