#!/bin/bash
# GenACGT against GIAB's HG002 truth set, chromosome 20, at 30x: the variants GenACGT's genome VCF calls (bcftools
# mpileup | call, as the app runs it) compared with NIST's benchmark inside its confident regions.
#
# Usage: tools/validate/hg002_chr20.sh [folder]   (default the data home's hg002-chr20 (tools/data.sh path hg002-chr20))
# Needs in the folder: HG002_chr20_30x.bam (+ .bai), HG002_GRCh37_1_22_v4.2.1_benchmark.vcf.gz (+ .tbi),
# HG002_GRCh37_1_22_v4.2.1_benchmark_noinconsistent.bed; and hs37d5.fa as REF (or the REF variable).
# Writes calls_chr20.vcf.gz and result_chr20.json there.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
folder="${1:-$("$(cd "$(dirname "$0")" && pwd)/../data.sh" path hg002-chr20)}"
bin="${GENACGT_BIN_DIR:-/Applications/GenACGT.app/Contents/Resources/BundledResources/bin}"
ref="${REF:-$HOME/1DNA/WGS/ref/hs37d5.fa}"
cd "$folder"

echo "calling chr20 with bcftools (mpileup -q 20 -Q 20 | call -m)…"
start=$(date +%s)
"$bin/bcftools" mpileup -f "$ref" -r 20 -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP --threads 4 -Ou HG002_chr20_30x.bam \
  | "$bin/bcftools" call -mv --threads 4 -Oz -o calls_chr20.vcf.gz
"$bin/bcftools" index -f -t calls_chr20.vcf.gz
echo "called in $(( $(date +%s) - start )) s"

# One way of writing each variant: left-aligned and split into one allele per line (bcftools norm), in both files,
# or an indel written differently by the two callers counts as missed and as false.
"$bin/bcftools" norm -f "$ref" -m -both -Oz -o calls_chr20.norm.vcf.gz calls_chr20.vcf.gz
"$bin/bcftools" view -r 20 -Ou HG002_GRCh37_1_22_v4.2.1_benchmark.vcf.gz | "$bin/bcftools" norm -f "$ref" -m -both -Oz -o truth_chr20.norm.vcf.gz

python3 -I "$here/compare_vcf.py" calls_chr20.norm.vcf.gz truth_chr20.norm.vcf.gz \
  HG002_GRCh37_1_22_v4.2.1_benchmark_noinconsistent.bed 20 | tee result_chr20.json
