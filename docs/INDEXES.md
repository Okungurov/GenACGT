# Aligner indexes to download

An aligner reads a reference genome through an index built once per reference. Building one takes about 34 minutes
on one core and, for minibwa, 10 to 12 GB of memory at its peak: fine on a Mac with 24 GB, a strain on one with 16.
An index depends only on the FASTA and the aligner, so GenACGT can fetch a ready one instead: Settings › References,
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
| T2T `chm13v2.0.fa` | bwa (the T2T that YFull's file is cut from) | 3.00 GB | 5.46 GB |
| GRCh38 `GCA_000001405.15_GRCh38_no_alt_analysis_set.fna` | bwa (optional: builds where bwa mem is chosen) | 2.99 GB | 5.42 GB |

Built 14 November 2026 on an M5 Pro (24 GB) from the official FASTAs (`ReferenceCatalog`'s sources, unpacked) with
the bundled aligners: `minibwa index -l <fasta> <fasta>` (minibwa 0.7-r421) and `bwa index <fasta>` (bwa 0.7.17-r1188).
GRCh38's bwa index was built on 24 November 2026 on the same Mac with bwa 0.7.19-r1273, packed with
`tools/make_index_archives.sh`, and listed in the app's catalog with the record placeholder (RECORD):
it goes into a new version of the Zenodo record before the app offers it.

| Build | Time | Peak memory |
|---|---:|---:|
| minibwa -l, GRCh38 | 33.5 min | 9.8 GB |
| minibwa -l, hs37d5 | 34.2 min | 11.9 GB |
| minibwa -l, T2T | 33.2 min | 11.3 GB |
| bwa index, T2T | 33.0 min | 4.9 GB |
| bwa index, GRCh38 no-ALT (bwa 0.7.19, 24 Nov) | 35.8 min | 5.9 GB |

## How it was checked

- The FASTAs in the Reference Genome folder here are the official ones byte for byte (MD5 of hs37d5.fa and
  chm13v2.0.fa against the unpacked downloads).
- The indexes can be built again by anyone: T2T's minibwa index built with -l from the official FASTA is the same
  bytes as the one built earlier with the default builder, and bwa's index the same bytes as one built on 18 October.
- Each archive is read to its end after packing and must hold every index file whole (a first run packed two links).
- The four archives were taken through the app's installer (`packedArchivesInstallAsListed`, run with
  `GENACGT_INDEX_ARCHIVES` and `GENACGT_INDEX_FASTAS`): SHA-256, unpack, sizes; every unpacked file compared byte for
  byte with the index it was packed from. About two minutes per archive.
- The record is published (23 November 2026). The archive's address answers with HTTP 200 and the size the record gives
  (hs37d5 minibwa: 4,170,402,828 bytes). The app's own download and unpacking from it is not yet run on a clean install.

## What the app does with one

1. The index is offered for a FASTA of the size the list names; before anything is fetched the FASTA's MD5 must match.
2. The archive is downloaded (it survives a dropped connection), its size and SHA-256 checked.
3. It is unpacked into a hidden folder beside the FASTA; every file's size is checked; only then do the files move
   into place. A failed check leaves the folder as it was, and the index can be built here as before.
4. A person's own FASTA (another GRCh38, a renamed-contigs copy) has no index in the list: it is built here.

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
3. Copy it to `BundledResources/indexes/catalog.json`, build, and download one index in Settings › References.
4. When minibwa or bwa is updated, check whether its index changed before packing again: build one index with the new
   binary from the same FASTA and compare its SHA-256 with the archived files. On 23 November 2026, minibwa r421 and r429
   built byte-identical indexes of hs37d5.fa (`.mbw` and `.l2b`; a fresh r429 build matches the archive published on Zenodo, checked the same day; the same holds for the GRCh38 no-ALT and CHM13 minibwa indexes, rebuilt with r429 and compared with their archives), and bwa 0.7.17 and 0.7.19 built the same five files of
   CHM13 (checked against the archive), so the archives stay and only the `tool` label in catalog.json would change. A different index means packing again and uploading again. The list ships with the app so that
   it always describes indexes the bundled aligners read.
