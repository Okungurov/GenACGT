#!/usr/bin/env bash
# Copies the haplogroup data GenACGT uses into BundledResources/haplogroups (kept out of git):
#   yleaf marker positions (hg19, hg38) and prediction tables, GPL-3 (Erasmus MC, WGS Extract edition)
#   YFull's MTree (CC BY 4.0, from its GitHub): names the mitochondrion, in Swift
#   the GRCh38 -> T2T-CHM13 v2 chain, so Y markers can be found in T2T files
#   PhyloTree 17 (rCRS-oriented, haplogrep's copy, MIT): names a chip's mitochondrion as 23andMe does
#   rCRS, the mtDNA reference positions are numbered on
# Usage: scripts/bundle_haplogroups.sh [WGS Extract folder]   (default ~/GenomeData/WGSExtractv4)
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
wgse="${1:-$HOME/GenomeData/WGSExtractv4}"
out="$here/BundledResources/haplogroups"
for f in yleaf/Position_files/WGS_hg19.txt yleaf/Position_files/WGS_hg38.txt yleaf/Hg_Prediction_tables yleaf/LICENSE.txt \
         reference/grch38-chm13v2.chain; do
  [[ -e "$wgse/$f" ]] || { echo "missing $wgse/$f" >&2; exit 1; }
done
rm -rf "$out"
mkdir -p "$out/yleaf/tables"
# The marker lists compress fivefold; GenACGT reads them through gzip.
for f in WGS_hg19.txt WGS_hg38.txt; do gzip -9c "$wgse/yleaf/Position_files/$f" > "$out/yleaf/$f.gz"; done
cp "$wgse"/yleaf/Hg_Prediction_tables/*.txt "$out/yleaf/tables/"
cp "$wgse/yleaf/LICENSE.txt" "$out/yleaf/LICENSE.txt"
# YFull's MTree (CC BY 4.0): names the mitochondrion in Swift, on a first launch and offline; a newer one is downloaded
# by the app. haplogrep and its Java did the naming until November 2026 and are no longer bundled.
# The tree and its version come from one commit (master read once), so they can't come from two different pushes; the
# commit is kept beside them, so the build says which tree it ships.
mtree_commit=$(curl -fsSL --retry 3 https://api.github.com/repos/YFullTeam/MTree/commits/master | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin)["sha"])')
[[ "$mtree_commit" =~ ^[0-9a-f]{40}$ ]] || { echo "MTree: could not read the commit of master" >&2; exit 1; }
curl -fsSL --retry 3 -o "$out/current_mtree.json" "https://raw.githubusercontent.com/YFullTeam/MTree/$mtree_commit/mtree/current_mtree.json"
curl -fsSL --retry 3 -o "$out/mtree_version.txt" "https://raw.githubusercontent.com/YFullTeam/MTree/$mtree_commit/current_version.txt"
echo "$mtree_commit" > "$out/mtree_commit.txt"
gzip -c "$wgse/reference/grch38-chm13v2.chain" > "$out/grch38-chm13v2.chain.gz"
# PhyloTree 17 as haplogrep keeps it (genepi/phylotree-rcrs-17, MIT, Institute of Genetic Epidemiology, Innsbruck; the tree
# by Mannis van Oven, 2015): names what a chip test reports for a mitochondrion. Pinned and checked: PhyloTree no longer changes.
phylo="$out/phylotree17"; mkdir -p "$phylo"
commit=4fc8e791790bc9a19ee3f68f7c1444a17822d23f
for pair in "src/tree.xml 5490d3756503654001d07ed3a733bcfa8ee9ee225c50cd07c8c4260d239d85b1" \
            "src/weights.txt d0962699365c7fe6f0b41f7c1793513fa950597c971c859beeb7dc0e3f8ab92a" \
            "LICENSE c35c3f85abd262564b4ddb72db42767c7b3b66e6a64495a6ad646ae24d8df405"; do
  set -- $pair
  curl -fsSL --retry 3 -o "$phylo/$(basename "$1")" "https://raw.githubusercontent.com/genepi/phylotree-rcrs-17/$commit/$1"
  echo "$2  $phylo/$(basename "$1")" | shasum -a 256 -c - >/dev/null || { echo "PhyloTree: $1 is not the file checked" >&2; exit 1; }
done
gzip -9f "$phylo/tree.xml"
# rCRS (NCBI NC_012920.1, public domain): haplogrep's coordinates. From NCBI, else from a local hs37d5 (its MT is rCRS).
rcrs="$out/rCRS.fa"
curl -fsSL "https://eutils.ncbi.nlm.nih.gov/entrez/eutils/efetch.fcgi?db=nuccore&id=NC_012920.1&rettype=fasta&retmode=text" -o "$rcrs" || true
if [[ ! -s "$rcrs" ]] && [[ -n "${HS37D5:-}" ]]; then "$here/BundledResources/bin/samtools" faidx "$HS37D5" MT > "$rcrs"; fi
length=$(grep -v '>' "$rcrs" 2>/dev/null | tr -d '\n\r' | wc -c | tr -d ' ')
[[ "$length" == "16569" ]] || { echo "rCRS: expected 16569 bp, got $length (set HS37D5=/path/hs37d5.fa to use a local copy)" >&2; exit 1; }
# Every base checked, not only the length: the sequence's MD5 is rCRS's (as @SQ M5 gives it, `HaplogroupFinder.rCRSMD5`).
sum=$(grep -v '>' "$rcrs" | tr -d '\n\r' | tr a-z A-Z | md5 -q)
[[ "$sum" == "c68f52674c9fb33aef52dcf399755519" ]] || { echo "rCRS: its sequence's MD5 is $sum, not rCRS's" >&2; exit 1; }
du -sh "$out"
