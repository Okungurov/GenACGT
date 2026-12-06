#!/usr/bin/env bash
# Copies the YFull data GenACGT ships into BundledResources/haplogroups/yfull (kept out of git, like the rest of
# haplogroups): the YTree, YBrowse's SNP positions joined with it (markers_hg38.tsv), and the hg38 to hg19 chain.
# The app uses them on a first launch and offline; a newer tree or list is downloaded by the app.
#   YFull's tree: CC BY 4.0. YBrowse's SNP positions: Thomas Krahn (YSEQ), CC BY 4.0, as he confirmed on 23 November 2026
#   (a current copy, updated at most once a day). UCSC's chain: free for any use.
# Usage: scripts/bundle_yfull.sh [GenACGT data folder]   (default ~/Library/Application Support/GenACGT/yfull)
# Takes the files the app downloaded. Refuses positions that were only kept (the list was not reached): ship them only
# from a day when YBrowse answered.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
src="${1:-$HOME/Library/Application Support/GenACGT/yfull}"
out="$here/BundledResources/haplogroups/yfull"
for f in current_tree.json markers_hg38.tsv version.txt hg38ToHg19.over.chain.gz; do
  [[ -s "$src/$f" ]] || { echo "missing $src/$f: open GenACGT, Settings › References, download YFull's data first" >&2; exit 1; }
done
if [[ -s "$src/positions.txt" ]] && grep -q '^kept' "$src/positions.txt"; then
  echo "refused: $src/positions.txt says the positions are kept ones; wait for YBrowse's list" >&2; exit 1
fi
# The tree and the list must be the same release: the list's node numbers are the tree's.
nodes=$(/usr/bin/python3 -I -c '
import json, sys
def count(n): return 1 + sum(count(c) for c in n.get("children", []))
print(count(json.load(open(sys.argv[1]))))' "$src/current_tree.json" 2>/dev/null || echo 0)
[[ "$nodes" -gt 1000 ]] || { echo "current_tree.json: $nodes nodes, expected the whole YTree" >&2; exit 1; }
rm -rf "$out"
mkdir -p "$out"
cp "$src/current_tree.json" "$src/markers_hg38.tsv" "$src/version.txt" "$src/hg38ToHg19.over.chain.gz" "$out/"
chmod 644 "$out"/*
echo "version $(cat "$out/version.txt"), $(wc -l < "$out/markers_hg38.tsv" | tr -d ' ') markers, $(du -sh "$out" | cut -f1) in $out"
