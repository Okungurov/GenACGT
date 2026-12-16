#!/bin/bash
# Bins as a build makes them, from part of a sorted BAM: tools/validate/bins/README.md, step 1.
# Usage: make_bins.sh KIT.bam WORK [REGIONS...]
set -euo pipefail
BAM=$1; W=$2; shift 2; REGIONS=${*:-chr1 chr2 chr3}
S=${SAMTOOLS:-$(ls ~/Library/Caches/com.genacgt.app/tools/launch-*/BundledResources/bin/samtools | tail -1)}
G=${BINS:-/Applications/GenACGT.app/Contents/MacOS/genacgt-bins}
rm -rf "$W/b.keep"; mkdir -p "$W/b.keep"
time ( "$S" view -u -@4 "$BAM" $REGIONS | "$S" collate -u -O -@4 - "$W/col" \
  | "$G" split --bins 316 --header "$W/b.keep/hdr1.bam" --prefix "$W/b.keep/u1_" --threads 8 --level 1 )
