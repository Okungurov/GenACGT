# BundledResources

Command-line tools that ship inside GenACGT.app (for example samtools, bcftools,
an aligner, and their .dylib files). `build.sh` copies this folder into
`GenACGT.app/Contents/Resources/BundledResources/`, marks the programs executable,
and signs every Mach-O file on its own before it signs the app.

- Use arm64 (or universal) builds for macOS 26 and later.
- Subfolders are fine (`bin/`, `lib/`). Programs go on PATH, libraries on
  DYLD_FALLBACK_LIBRARY_PATH (`BinaryCatalog.environment`).
- Scripts with a `#!` line count as tools too.
- `GENACGT_BIN_DIR=<dir>` points the app at another folder while developing.
- The Bundled Tools page lists what the app found, and the version each tool reports.

`manifests/` holds SNP panels for Microarray Export. Build the 23andMe v5 panel
from a 23andMe v5 raw data file of your own with `scripts/build_manifest.sh <file>` (its SNP list alone; not in git).
`liftover/hg19ToHg38.over.chain.gz` is UCSC's chain file (in git).

This README stays out of the app bundle.
