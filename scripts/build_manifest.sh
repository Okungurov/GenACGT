#!/bin/zsh
# Builds the built-in SNP panel for Microarray Export. Only rsID, chromosome, and
# position are kept (GRCh37); genotypes are never kept.
#
# Usage: scripts/build_manifest.sh --wgsextract [WGSExtract folder]
#          WGS Extract's 23andMe V5 chip template (GPL-3, https://wgsextract.github.io):
#          reference/microarray/raw_file_templates/body/23andMe_V5.txt, ~638,000 SNPs.
#          Looks in ~/GenomeData/WGSExtractv4 and ~/WGSExtractv4 when no folder is given.
#        scripts/build_manifest.sh <raw-data.txt|.zip|.gz> [panel-name]
#          A raw data file you own (23andMe, AncestryDNA, MyHeritage, FamilyTreeDNA).
#
# Writes BundledResources/manifests/<panel-name>.tsv.gz; ./build.sh puts it in the app.
set -euo pipefail
here=${0:A:h:h}
out="$here/BundledResources/manifests"

if [[ ${1:-} == --wgsextract ]]; then
  wgs=${2:-}
  if [[ -z $wgs ]]; then
    for candidate in ~/GenomeData/WGSExtractv4 ~/WGSExtractv4 ~/Applications/WGSExtractv4; do
      [[ -d $candidate ]] && { wgs=$candidate; break; }
    done
  fi
  raw="${wgs:-}/reference/microarray/raw_file_templates/body/23andMe_V5.txt"
  [[ -f $raw ]] || { echo "WGS Extract's 23andMe_V5 template not found (give the WGSExtract folder as the second argument)"; exit 1; }
  name=23andMe_v5_GRCh37
  note="WGS Extract template 23andMe_V5.txt, GPL-3, https://wgsextract.github.io"
else
  raw=${1:?usage: build_manifest.sh --wgsextract [folder] | <raw-data file> [panel-name]}
  [[ -f $raw ]] || { echo "no such file: $raw"; exit 1; }
  name=${2:-23andMe_v5_GRCh37}
  note="raw data file ${raw:t}"
fi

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
  echo "no SNPs found in $raw: nothing written"
  exit 1
fi
echo "wrote $target: $count SNPs, $build"
echo "next: ./build.sh"
