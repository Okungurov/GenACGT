#!/bin/zsh
# Builds the built-in SNP panel for Microarray Export from a raw data file you own (23andMe, AncestryDNA, MyHeritage,
# FamilyTreeDNA). Only rsID, chromosome, and position are kept (GRCh37): never a genotype, a name, or the file's name.
#
# Usage: scripts/build_manifest.sh <raw-data.txt|.zip|.gz> [panel-name]
#
# The panel GenACGT ships, 23andMe_v5_GRCh37, is the SNP list of a 23andMe v5 raw data file of the author's own,
# exported in February 2020 (638,573 SNPs; until 24 December 2026 it was WGS Extract's template, GPL-3).
#
# Writes BundledResources/manifests/<panel-name>.tsv.gz; ./build.sh puts it in the app.
set -euo pipefail
here=${0:A:h:h}
out="$here/BundledResources/manifests"

raw=${1:?usage: build_manifest.sh <raw-data file> [panel-name]}
[[ -f $raw ]] || { echo "no such file"; exit 1; }
name=${2:-23andMe_v5_GRCh37}
maker=$( { case $raw in *.zip) unzip -p "$raw";; *.gz) gzip -dc "$raw";; *) cat "$raw";; esac } 2>/dev/null | head -20 |
  grep -oiE "23andMe|AncestryDNA|MyHeritage|Family ?Tree ?DNA" | head -1 || true)
note="the SNP list of a raw data file of our own${maker:+, $maker}; rsID, chromosome, and position only"

reader=(cat "$raw")
[[ $raw == *.zip ]] && reader=(unzip -p "$raw")
[[ $raw == *.gz ]] && reader=(gzip -dc "$raw")

build=GRCh37
"${reader[@]}" | head -40 | grep -qiE "build 38|grch38" && build=GRCh38 || true

mkdir -p "$out"
target="$out/$name.tsv.gz"
{
  echo "# GenACGT SNP panel: ${name//_/ } (from $note)"
  echo "# build=$build"
  "${reader[@]}" | tr -d '\r' | awk -F'[\t,]' '
    /^#/ || /^"?(rsid|RSID)/ { next }
    {
      for (i = 1; i <= 3; i++) gsub(/"/, "", $i)
      id = $1; chr = toupper($2); pos = $3
      if (id !~ /^(rs|i)[0-9]+$/ || pos !~ /^[0-9]+$/ || pos == 0) next
      if (chr == "23" || chr == "25" || chr == "XY") chr = "X"
      else if (chr == "24") chr = "Y"
      else if (chr == "26" || chr == "M") chr = "MT"
      sub(/^CHR/, "", chr)
      if (chr !~ /^([0-9]+|X|Y|MT)$/) next
      if (seen[id]++) next
      print id "\t" chr "\t" pos
    }'
} | gzip -9 > "$target"

count=$(gzip -dc "$target" | grep -vc '^#' || true)
if (( count == 0 )); then
  rm -f "$target"
  echo "no SNPs found: nothing written"
  exit 1
fi
echo "wrote $target: $count SNPs, $build"
echo "next: ./build.sh"
