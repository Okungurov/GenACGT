#!/usr/bin/env bash
# Puts back into BundledResources (kept out of git) the data GenACGT took from WGS Extract (GPL-3), from a copy kept
# without WGS Extract: the 23andMe v5 SNP panel, yleaf's marker lists and tables, and the GRCh38 -> T2T-CHM13 v2 chain.
# With WGS Extract installed, scripts/build_manifest.sh --wgsextract and scripts/bundle_haplogroups.sh make them instead.
# The MTree and rCRS are not in the copy: scripts/bundle_haplogroups.sh fetches them, or the app downloads the MTree.
# Usage: scripts/restore_wgsextract_data.sh [folder]   (default ~/GenACGT-data/WGS/wgsextract-data)
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
from="${1:-$HOME/GenACGT-data/WGS/wgsextract-data}"
for f in manifests/23andMe_v5_GRCh37.tsv.gz haplogroups/yleaf/WGS_hg19.txt.gz haplogroups/yleaf/WGS_hg38.txt.gz \
         haplogroups/yleaf/tables haplogroups/yleaf/LICENSE.txt haplogroups/grch38-chm13v2.chain.gz; do
  [[ -e "$from/$f" ]] || { echo "missing $from/$f" >&2; exit 1; }
done
out="$here/BundledResources"
mkdir -p "$out/manifests" "$out/haplogroups"
cp "$from/manifests/23andMe_v5_GRCh37.tsv.gz" "$out/manifests/"
rm -rf "$out/haplogroups/yleaf"
cp -R "$from/haplogroups/yleaf" "$out/haplogroups/yleaf"
cp "$from/haplogroups/grch38-chm13v2.chain.gz" "$out/haplogroups/"
echo "restored from $from; next: ./build.sh"
