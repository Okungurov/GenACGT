#!/bin/zsh
# samtools-rs (experimental, docs/TOOLS.md) against bcftools on HG002's chromosome 20 at 30x: the whole-genome gVCF's pieces
# as GenACGT's export makes them (20 Mb each, side by side, the arguments of Pipelines.genomePiece), once with bcftools
# mpileup | bcftools call and once with samtools-rs' bcftools mpileup-call (SAMTOOLS_RS_ACCEL=all). Every line of every
# piece must be the same, the date in the call's header line aside. Exit 0 when they are; the time of each way is printed.
#
# Usage: tools/validate/samtools_rs_gvcf_chr20.sh [folder]   (default ~/GenACGT-data/WGS/validation/HG002)
# Needs HG002_chr20_30x.bam (+ .bai) in the folder and hs37d5.fa as REF, as hg002_chr20.sh does; the bundled tools in
# GENACGT_BIN_DIR (default the installed app's), with samtools-rs beside them (../samtools-rs/bin/bcftools).
# BAM=<name in the folder> and CHROM=<chromosome> check another file the same way.
set -euo pipefail
folder=${1:-$HOME/GenACGT-data/WGS/validation/HG002}
bin=${GENACGT_BIN_DIR:-/Applications/GenACGT.app/Contents/Resources/BundledResources/bin}
rs=${bin:A:h}/samtools-rs/bin/bcftools
ref=${REF:-$HOME/GenACGT-data/WGS/ref/genomes/hs37d5.fa}
bam=${folder:A}/${BAM:-HG002_chr20_30x.bam}
chrom=${CHROM:-20}
[[ -x $rs ]] || { echo "no samtools-rs beside $bin: SAMTOOLS_RS=1 scripts/bundle_binaries.sh bundles it"; exit 1; }
length=$(awk -F'\t' -v c="$chrom" '$1 == c {print $2}' "$ref.fai")
[[ -n $length ]] || { echo "no $chrom in $ref.fai"; exit 1; }
work=$(mktemp -d -t genacgt-samtools-rs)
trap 'rm -rf "$work"' EXIT
print -r -- "*"$'\t'"$bam"$'\t'"HG002" > $work/readgroups.txt
# An autosome has two copies whatever the sex (the export's file adds X, Y and MT lines).
print -r -- $'*\t*\t*\tM\t2\n*\t*\t*\tF\t2' > $work/ploidy.txt
print -r -- "HG002"$'\t'"M" > $work/samples.txt
regions=()
for (( start = 1; start <= length; start += 20000000 )); do
  regions+=("$chrom:$start-$(( start + 19999999 < length ? start + 19999999 : length ))")
done

# Every piece side by side, each writing piece_N.vcf.gz in the way's own folder (the same name in the call's header line).
pieces() {
  local way=$1 i=0 pids=() region mp ca
  mkdir -p $work/$way
  for region in $regions; do
    i=$(( i + 1 ))
    mp=(-f $ref -r $region -G $work/readgroups.txt -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP -Ou $bam)
    ca=(-m --gvcf 1,4,10 --ploidy-file $work/ploidy.txt -S $work/samples.txt -Oz -o piece_$i.vcf.gz)
    if [[ $way == bcftools ]]; then
      ( cd $work/$way && "$bin/bcftools" mpileup $mp 2>> piece_$i.log | "$bin/bcftools" call $ca 2>> piece_$i.log ) &
    else
      ( cd $work/$way && SAMTOOLS_RS_ACCEL=all "$rs" mpileup-call $mp -- $ca 2>> piece_$i.log ) &
    fi
    pids+=($!)
  done
  for i in {1..${#pids}}; do
    wait $pids[$i] || { echo "$way: ${regions[$i]} failed:"; cat $work/$way/piece_$i.log; exit 1; }
  done
}

echo "$bam, $chrom in ${#regions} pieces"
for way in bcftools samtools-rs; do
  TIMEFMT="$way: %E wall, %U user, %S system"
  time ( pieces $way )
done
differ=0
for i in {1..${#regions}}; do
  a=$(gzip -dc $work/bcftools/piece_$i.vcf.gz | sed 's/; Date=.*$//' | md5)
  b=$(gzip -dc $work/samtools-rs/piece_$i.vcf.gz | sed 's/; Date=.*$//' | md5)
  lines=$(gzip -dc $work/bcftools/piece_$i.vcf.gz | grep -vc '^#' || true)
  if [[ $a == $b ]]; then echo "same  ${regions[$i]}: $lines records"; else echo "DIFFERENT ${regions[$i]}"; differ=1; fi
done
exit $differ
