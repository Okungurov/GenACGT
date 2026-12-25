#!/bin/bash
# Aligners and BAM steps compared on GIAB's HG002, chromosome 20 at 30x: each way of making the BAM is timed (wall
# clock and peak memory, /usr/bin/time -l), then its variants are called as GenACGT's genome VCF calls them and scored
# against NIST's v4.2.1 truth in its confident regions (compare_vcf.py), as hg002_chr20.sh scores GIAB's own BAM.
#
# Ways compared (reads: GIAB's chr20 BAM written back to FASTQ, aligned to the whole of hs37d5):
#   minibwa     minibwa | samtools fixmate | sort | markdup | index   (GenACGT's GRCh37/GRCh38 build)
#   bwa         bwa mem | the same samtools steps                     (GenACGT's T2T build)
#   strobealign strobealign | the same samtools steps
#   minibwa-sb  minibwa | samblaster | samtools sort --write-index    (duplicates marked in the stream, no fixmate,
#               markdup, or index pass)
#
# Usage: tools/validate/aligners_chr20.sh [folder] [ways…]   (default the data home's hg002-chr20 (tools/data.sh path hg002-chr20), every way)
# Needs: HG002_chr20_30x.bam and the truth files (hg002_chr20.sh lists them); STROBEALIGN and SAMBLASTER pointing at
# their programs; hs37d5.fa (bwa's index beside it) and hs37d5.chr.fa (minibwa's .mbw beside it) in REF_DIR.
# Writes <way>/ (BAM, calls, time.txt, result.json) and summary.tsv.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
folder="${1:-$("$(cd "$(dirname "$0")" && pwd)/../data.sh" path hg002-chr20)}"; shift || true
ways=("${@:-minibwa bwa strobealign minibwa-sb}"); ways=(${ways[@]})
bin="${GENACGT_BIN_DIR:-/Applications/GenACGT.app/Contents/Resources/BundledResources/bin}"
refdir="${REF_DIR:-$HOME/1DNA/WGS/ref}"
strobealign="${STROBEALIGN:-$("$(cd "$(dirname "$0")" && pwd)/../data.sh" home tools-src)/strobealign}"
samblaster="${SAMBLASTER:-$("$(cd "$(dirname "$0")" && pwd)/../data.sh" home tools-src)/samblaster}"
threads="${THREADS:-16}"
S="$bin/samtools"; B="$bin/bcftools"
cd "$folder"

# The reads: GIAB's BAM back to a FASTQ pair (mates both on chr20; secondary and supplementary left out).
if [[ ! -s reads_R1.fq.gz ]]; then
  echo "writing the reads as FASTQ…"
  "$S" collate -@ 4 -u -O HG002_chr20_30x.bam tmp_collate | "$S" fastq -@ 4 -F 0x900 -c 1 \
    -1 reads_R1.fq.gz -2 reads_R2.fq.gz -0 /dev/null -s /dev/null -
fi
"$B" view -r 20 -Ou HG002_GRCh37_1_22_v4.2.1_benchmark.vcf.gz | "$B" norm -f "$refdir/hs37d5.fa" -m -both -Oz -o truth_chr20.norm.vcf.gz
rg='@RG\tID:HG002\tSM:HG002\tPL:ILLUMINA'

# The aligners write to stderr too (bwa: "7.2 real sec"): only time's own lines are kept.
timed() { /usr/bin/time -l bash -c "$1" 2> "$2.time.raw"; grep -E "^ *[0-9.]+ real +[0-9.]+ user|maximum resident" "$2.time.raw" | tr -s ' ' > "$2.time.txt"; cat "$2.time.txt"; }

for way in "${ways[@]}"; do
  mkdir -p "$way"; w="$folder/$way"; rm -f "$w"/*.bam "$w"/*.bai
  echo "== $way"
  case $way in
    minibwa|bwa|strobealign)
      case $way in
        minibwa) ref="$refdir/hs37d5.chr.fa"; align="'$bin/minibwa' map -t $threads -Y -R '$rg' '$ref' reads_R1.fq.gz reads_R2.fq.gz" ;;
        bwa) ref="$refdir/hs37d5.fa"; align="'$bin/bwa' mem -t $threads -K 100000000 -Y -R '$rg' '$ref' reads_R1.fq.gz reads_R2.fq.gz" ;;
        strobealign)
          ref="$refdir/hs37d5.fa"
          # Its index once (.sti beside the FASTA), timed apart: like bwa's and minibwa's, it is built once per reference.
          [[ -s "$ref.r150.sti" ]] || timed "'$strobealign' -t $threads -r 150 --create-index '$ref'" "$w/index"
          align="'$strobealign' -t $threads -r 150 --use-index --rg-id HG002 --rg SM:HG002 --rg PL:ILLUMINA '$ref' reads_R1.fq.gz reads_R2.fq.gz" ;;
      esac
      timed "$align | '$S' fixmate -m -u - - | '$S' sort -@ 8 -m 768M -l 1 -T '$w/sort' -o '$w/sorted.bam' -" "$w/align_sort"
      timed "'$S' markdup -@ $threads -T '$w/md' '$w/sorted.bam' '$w/final.bam' && rm '$w/sorted.bam'" "$w/markdup"
      timed "'$S' index -@ $threads '$w/final.bam'" "$w/index_bam" ;;
    minibwa-sb)
      ref="$refdir/hs37d5.chr.fa"
      timed "'$bin/minibwa' map -t $threads -Y -R '$rg' '$ref' reads_R1.fq.gz reads_R2.fq.gz | '$samblaster' --ignoreUnmated | '$S' sort -@ 8 -m 768M -l 1 -T '$w/sort' --write-index -o '$w/final.bam##idx##$w/final.bam.bai' -" "$w/align_sort" ;;
  esac
  # chr20 or 20, as the reference names it; the truth says 20.
  contig=$("$S" view -H "$w/final.bam" | grep -m1 -oE 'SN:(chr)?20\b' | cut -d: -f2)
  timed "'$B' mpileup -f '$ref' -r $contig -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP --threads 4 -Ou '$w/final.bam' | '$B' call -mv --threads 4 -Oz -o '$w/calls.vcf.gz'" "$w/call"
  if [[ $contig == chr20 ]]; then
    printf 'chr20\t20\n' > "$w/rename.txt"
    "$B" annotate --rename-chrs "$w/rename.txt" -Oz -o "$w/calls.20.vcf.gz" "$w/calls.vcf.gz"; mv "$w/calls.20.vcf.gz" "$w/calls.vcf.gz"
  fi
  "$B" norm -f "$refdir/hs37d5.fa" -m -both -Oz -o "$w/calls.norm.vcf.gz" "$w/calls.vcf.gz"
  python3 -I "$here/compare_vcf.py" "$w/calls.norm.vcf.gz" truth_chr20.norm.vcf.gz \
    HG002_GRCh37_1_22_v4.2.1_benchmark_noinconsistent.bed 20 > "$w/result.json"
  cat "$w/result.json"
done

# One line per way: seconds and peak GB of each step, then precision and recall.
python3 -I - "$folder" "${ways[@]}" > summary.tsv <<'PY'
import json, re, sys, pathlib
root = pathlib.Path(sys.argv[1])
print("way\tstep\tseconds\tpeak_GB")
for way in sys.argv[2:]:
    for t in sorted((root / way).glob("*.time.txt")):
        text = t.read_text()
        sec = re.search(r"([\d.]+) real", text); mem = re.search(r"(\d+) maximum resident", text)
        print(f"{way}\t{t.name.removesuffix('.time.txt')}\t{float(sec.group(1)) if sec else ''}\t{int(mem.group(1)) / 2**30:.1f}" if mem else "")
    r = json.loads((root / way / "result.json").read_text())
    print(f"{way}\tscore\t{json.dumps(r)}")
PY
cat summary.tsv
