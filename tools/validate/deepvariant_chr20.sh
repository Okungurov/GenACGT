#!/bin/bash
# DeepVariant on the Mac's GPU against GenACGT's caller (bcftools), GIAB HG002 chromosome 20 at 30x: the same BAM, truth,
# confident regions, normalization and comparison (compare_vcf.py) for both, so the two results can be set side by side.
#
# Usage: tools/validate/deepvariant_chr20.sh [folder]   (default: the data home's hg002-chr20, tools/data.sh path hg002-chr20)
# Needs in the folder what hg002_chr20.sh needs, and hs37d5.fa as REF. Needs gh for the first run (downloads 86 MB).
# DV_HOME  where wgse-deepvariant and its weights are kept (default ~/Library/Developer/GenACGT/deepvariant)
# SHARDS   make_examples' threads (default: every core)
# Writes a new folder dv-<date>/ in the input folder: both callers' VCF and result JSON, the logs, summary.txt.
#
# The tool: wgse-deepvariant 0.4.1, WGSExtract's native Metal build of DeepVariant 1.10.0 (release macos-deepvariant-5).
# BAM only: this version ignores --ref for a CRAM and can write an empty VCF without an error (their issue 1061).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
folder="${1:-$("$here/../data.sh" path hg002-chr20)}"
bin="${GENACGT_BIN_DIR:-/Applications/GenACGT.app/Contents/Resources/BundledResources/bin}"
ref="${REF:-$HOME/1DNA/WGS/ref/hs37d5.fa}"
dv_home="${DV_HOME:-$HOME/Library/Developer/GenACGT/deepvariant}"
shards="${SHARDS:-$(sysctl -n hw.ncpu)}"
release=macos-deepvariant-5
tool=wgse-deepvariant-0.4.1-macos-arm64
weights=wgse-deepvariant-weights-1.10.0-wgs

# Timed beside another run, neither run's time means anything.
if pgrep -x minibwa >/dev/null || pgrep -x samtools >/dev/null || pgrep -x bcftools >/dev/null; then
  echo "an aligner, samtools or bcftools is running: wait for it to end" >&2; exit 1
fi
bam="$folder/HG002_chr20_30x.bam"
truth="$folder/HG002_GRCh37_1_22_v4.2.1_benchmark.vcf.gz"
bed="$folder/HG002_GRCh37_1_22_v4.2.1_benchmark_noinconsistent.bed"
for file in "$bam" "$bam.bai" "$truth" "$truth.tbi" "$bed" "$ref" "$ref.fai"; do
  [ -e "$file" ] || { echo "not there: $file" >&2; exit 1; }
done

# The tool and the weights, once, into a folder of their own; the digests are the release notes' of 20 November 2026.
if [ ! -x "$dv_home/$release/$tool/bin/wgse-deepvariant" ] || [ ! -e "$dv_home/$release/$weights/wgs.dvw" ]; then
  rm -rf "$dv_home/$release.part"; mkdir -p "$dv_home/$release.part"
  gh release download "$release" -R WGSExtract/wgsextract-cli -D "$dv_home/$release.part" -p "$tool.tar.gz" -p "$weights.tar.gz"
  (cd "$dv_home/$release.part" && shasum -a 256 -c - <<SUMS
fe6eb22b52a43b00223b325d997962fe18d88923b8dd052f1a5dcc6fa716af39  $tool.tar.gz
f413421d34415e0bc65873de328cb8aa0ce2dfd7384a228bade9a0356c4f6d7d  $weights.tar.gz
SUMS
  )
  for archive in "$tool" "$weights"; do tar -xzf "$dv_home/$release.part/$archive.tar.gz" -C "$dv_home/$release.part"; done
  rm -rf "${dv_home:?}/$release"; mv "$dv_home/$release.part" "$dv_home/$release"
fi
dv="$dv_home/$release/$tool/bin/wgse-deepvariant"
model="$dv_home/$release/$weights"

out="$folder/dv-$(date +%Y%m%d-%H%M)"; mkdir "$out"
work="$out/work"; mkdir "$work"
trap 'rm -rf "$work"; [ -z "${sampler:-}" ] || kill "$sampler" 2>/dev/null || true' EXIT
echo "results: $out"

# bcftools as the app calls (docs/VALIDATION.md), timed here again: the tools and the Mac are the same for both.
echo "bcftools…"
start=$(date +%s)
"$bin/bcftools" mpileup -f "$ref" -r 20 -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP --threads 4 -Ou "$bam" \
  | "$bin/bcftools" call -mv --threads 4 -Oz -o "$out/bcftools.vcf.gz"
bcf_s=$(( $(date +%s) - start ))

# DeepVariant, with its memory seen from outside: the footprint counts the GPU's buffers, RSS does not.
echo "DeepVariant, $shards threads…"
( while :; do
    for pid in $(pgrep -x wgse-deepvariant); do
      echo "$(date +%s) $pid $(footprint -f bytes "$pid" 2>/dev/null | awk '/phys_footprint_peak:/{print $2}') $(ps -o rss=,args= -p "$pid" | cut -c1-90)"
    done
    sleep 3
  done ) > "$out/memory.txt" & sampler=$!
start=$(date +%s)
"$dv" run --model_type=WGS --ref="$ref" --reads="$bam" --regions=20 \
  --checkpoint="$model/wgs.dvw" --small_model_path="$model/wgs_small_weights" \
  --output_vcf="$out/deepvariant.vcf.gz" --intermediate_results_dir="$work" --num_shards="$shards" > "$out/deepvariant.log" 2>&1 \
  || { echo "DeepVariant failed:" >&2; tail -n 20 "$out/deepvariant.log" >&2; exit 1; }
dv_s=$(( $(date +%s) - start ))
kill "$sampler" 2>/dev/null || true; sampler=
work_mb=$(du -sm "$work" | cut -f1)

# One way of writing each variant in all three files. DeepVariant also writes the places it turned down (RefCall): PASS only.
norm() { "$bin/bcftools" norm -f "$ref" -m -both -Oz -o "$1"; }
"$bin/bcftools" view -r 20 -Ou "$truth" | norm "$out/truth.norm.vcf.gz"
"$bin/bcftools" view -Ou "$out/bcftools.vcf.gz" | norm "$out/bcftools.norm.vcf.gz"
"$bin/bcftools" view -f PASS -Ou "$out/deepvariant.vcf.gz" | norm "$out/deepvariant.norm.vcf.gz"
for caller in bcftools deepvariant; do
  python3 -I "$here/compare_vcf.py" "$out/$caller.norm.vcf.gz" "$out/truth.norm.vcf.gz" "$bed" 20 > "$out/$caller.json"
done

{
  echo "HG002 chr20 30x, $(sysctl -n machdep.cpu.brand_string), $(( $(sysctl -n hw.memsize) / 1073741824 )) GB, $(date '+%d %b %Y %H:%M')"
  echo "bcftools: $("$bin/bcftools" --version | head -1) · ${bcf_s} s"
  echo "DeepVariant: $("$dv" --version 2>&1 | head -1) · ${dv_s} s, $shards threads · work folder ${work_mb} MB"
  echo "peak footprint (GPU buffers counted): $(awk '$3+0>m{m=$3+0} END{printf "%.1f GB", m/1073741824}' "$out/memory.txt")"
  echo "--- bcftools";    cat "$out/bcftools.json"
  echo "--- DeepVariant"; cat "$out/deepvariant.json"
} | tee "$out/summary.txt"
