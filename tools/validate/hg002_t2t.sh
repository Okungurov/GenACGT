#!/bin/bash
[ -r "$HOME/.config/genacgt/places.sh" ] && . "$HOME/.config/genacgt/places.sh"   # the person's places (data home, other Macs), outside the repository
# minibwa against bwa mem on T2T-CHM13v2.0, on HG002, to settle which builds GenACGT's T2T. HG002 is the cleanest sample
# there is for this: T2T-CHM13v2.0's chrY IS HG002's Y (the T2T consortium assembled it from this man), so on chrY the
# reference is nearly the truth: but for a few hundred places the finished assembly corrected, every variant called
# there is an error, and every YFull marker must read its reference base.
# For the rest of the genome GIAB's draft benchmark on CHM13 (T2T-HG002-Q100 v1.1, defrabb 0.020) says what is true.
#
# The same 30x reads (hg002_wgs.sh's BAM) are realigned both ways with GenACGT's own commands; then:
#   - time of each step;
#   - chrY: variants called as one copy (the benchmark knows the few real ones), reads at YFull's markers with and without MAPQ 20, markers read
#     at 4 or more, markers whose reads say something else than the reference;
#   - autosomes and chrX: SNVs and indels against the benchmark (compare_vcf.py);
#   - chrM: the two BAMs' calls against each other.
#
# Usage: tools/validate/hg002_t2t.sh [out folder] [source BAM] [ways…]
# Needs chm13v2.0.fa with bwa's and minibwa's indexes in REF_DIR, YFull's markers (Settings › References), and the
# GRCh38→CHM13 chain (BundledResources/haplogroups). Downloads the benchmark (about 200 MB).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:-${GENACGT_DATA_HOME:?set it in ~/.config/genacgt/places.sh}/validation/HG002-t2t}"; src="${2:-${GENACGT_DATA_HOME:?set it in ~/.config/genacgt/places.sh}/validation/HG002-wgs/minibwa/final.bam}"; shift 2 2>/dev/null || true
ways=("${@:-minibwa bwa}"); ways=(${ways[@]})
bin="${GENACGT_BIN_DIR:-/Applications/GenACGT.app/Contents/Resources/BundledResources/bin}"
ref="${REF_DIR:-$HOME/1DNA/WGS/ref}/chm13v2.0.fa"
temp="${TEMP_DIR:-$HOME/1DNA/WGS/temp}"
markers="$HOME/Library/Application Support/GenACGT/yfull/markers_hg38.tsv"
chain="$here/../../BundledResources/haplogroups/grch38-chm13v2.chain.gz"
S="$bin/samtools"; B="$bin/bcftools"
cores=$(sysctl -n hw.ncpu); threads="${THREADS:-$((cores - 1))}"; sort_threads=12; sort_mem="${SORT_MEM:-1200M}"
giab=https://ftp-trace.ncbi.nlm.nih.gov/ReferenceSamples/giab/data/AshkenazimTrio/analysis/NIST_HG002_DraftBenchmark_defrabbV0.020-20250117/CHM13v2.0_HG2-T2TQ100-V1.1_smvar
mkdir -p "$out"; cd "$out"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a progress.log; }
timed() {
  log "start $2"
  /usr/bin/time -l bash -o pipefail -c "$1" 2> "$2.time.raw"
  grep -E "^ *[0-9.]+ real +[0-9.]+ user|maximum resident" "$2.time.raw" | tr -s ' ' > "$2.time.txt"
  log "done  $2: $(head -1 "$2.time.txt")"
}

for f in .vcf.gz .vcf.gz.tbi .benchmark.bed; do [[ -s truth$f ]] || curl -sS -L --retry 5 -o truth$f "$giab$f"; done
[[ -s truth.norm.vcf.gz ]] || "$B" norm -f "$ref" -m -both -Oz -o truth.norm.vcf.gz truth.vcf.gz
grep -E '^chr[0-9]+[[:space:]]' truth.benchmark.bed > bed_autosomes.bed
grep -E '^chrX[[:space:]]' truth.benchmark.bed > bed_X.bed || true
grep -E '^chrY[[:space:]]' truth.benchmark.bed > bed_Y.bed || true
# YFull's markers on T2T's chrY (markers_t2t.bed).
[[ -s markers_t2t.bed ]] || python3 -I "$here/candidates/markers_t2t.py" "$chain" "$markers" > markers.count
log "$(wc -l < markers_t2t.bed | tr -d ' ') YFull markers on T2T; truth has $("$B" view -H -r chrY truth.vcf.gz | wc -l | tr -d ' ') variants on chrY"

for way in "${ways[@]}"; do
  # Not genacgt-…: GenACGT sweeps those from Temp when it starts.
  w="$out/$way"; work="$temp/validate-hg002t2t-$way"; mkdir -p "$w" "$work"
  rg="@RG\\tID:hg002.$way\\tSM:HG002\\tLB:HG002\\tPL:ILLUMINA"
  case $way in
    minibwa) align="'$bin/minibwa' map -t $threads -Y -R '$rg' '$ref' -" ;;
    bwa) align="'$bin/bwa' mem -t $threads -K 100000000 -Y -R '$rg' -p '$ref' -" ;;
  esac
  if [[ ! -s "$w/final.bam.bai" ]]; then
    timed "'$S' collate -u -O -@ $sort_threads '$src' '$work/collate' | '$S' fastq -n -F 0x900 -s /dev/null - | $align | '$S' fixmate -m -u - - | '$S' view -b -1 -o '$work/unsorted.bam' -" "$w/align"
    timed "'$S' sort -@ $sort_threads -m $sort_mem -l 1 -T '$work/sort' -o '$work/sorted.bam' '$work/unsorted.bam' && rm '$work/unsorted.bam'" "$w/sort"
    timed "'$S' markdup -@ $threads -f '$w/markdup.txt' -T '$work/markdup' '$work/sorted.bam' '$w/final.bam' && rm '$work/sorted.bam'" "$w/markdup"
    timed "'$S' index -@ $threads '$w/final.bam'" "$w/index"
  fi
  rm -rf "$work"
  # chrY first (minutes): it is what T2T is built for.
  "$B" mpileup -f "$ref" -r chrY -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP -Ou "$w/final.bam" 2>/dev/null | "$B" call -mv --ploidy 1 -Oz -o "$w/chrY.vcf.gz"
  "$B" index -f -t "$w/chrY.vcf.gz"
  "$S" depth -a -q 20 -Q 0 -b markers_t2t.bed "$w/final.bam" > "$w/markers.mq0.depth"
  "$S" depth -a -q 20 -Q 20 -b markers_t2t.bed "$w/final.bam" > "$w/markers.q20.depth"
  "$B" mpileup -f "$ref" -r chrM -q 20 -Q 20 -d 10000 -a FORMAT/AD -Ou "$w/final.bam" 2>/dev/null | "$B" call -mv --ploidy 1 -Oz -o "$w/chrM.vcf.gz"
  "$B" index -f -t "$w/chrM.vcf.gz"
  "$S" idxstats "$w/final.bam" | awk '$1=="chrY"||$1=="chrM"||$1=="chrX"||$1=="chr1"' > "$w/idxstats.txt"
  # T2T's Y is an early assembly of HG002's own: the benchmark (the finished Q100 assembly) knows the few hundred
  # places where the two differ; any other call on chrY is false.
  "$B" norm -f "$ref" -m -both -Oz -o "$w/chrY.norm.vcf.gz" "$w/chrY.vcf.gz" 2>/dev/null
  [[ -s bed_Y.bed ]] && python3 -I "$here/compare_vcf.py" "$w/chrY.norm.vcf.gz" truth.norm.vcf.gz bed_Y.bed > "$w/result_Y.json"
  log "chrY of $way: $("$B" view -H "$w/chrY.vcf.gz" | wc -l | tr -d ' ') variants called"
  if [[ ! -s "$w/calls.norm.vcf.gz" ]]; then
    mkdir -p "$w/pieces"
    awk '$1 ~ /^chr([0-9]+|X)$/ {for (s=1; s<=$2; s+=20000000) {e=s+19999999; if (e>$2) e=$2; print $1":"s"-"e}}' "$ref.fai" \
      | awk '{printf "%04d %s\n", NR-1, $1}' > "$w/regions.txt"
    log "start $way calls ($(wc -l < "$w/regions.txt" | tr -d ' ') pieces)"
    xargs -P "$threads" -L 1 sh -c "'$B' mpileup -f '$ref' -r \$1 -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP -Ou '$w/final.bam' 2>/dev/null | '$B' call -mv -Oz -o '$w/pieces/'\$0.vcf.gz 2>/dev/null" < "$w/regions.txt"
    ls "$w"/pieces/*.vcf.gz | sort > "$w/pieces.txt"
    "$B" concat --naive -f "$w/pieces.txt" -Oz -o "$w/calls.vcf.gz"
    "$B" norm -f "$ref" -m -both -Oz -o "$w/calls.norm.vcf.gz" "$w/calls.vcf.gz" 2>/dev/null && rm "$w/calls.vcf.gz"
    "$B" index -f -t "$w/calls.norm.vcf.gz"; rm -rf "$w/pieces"
    log "done  $way calls"
  fi
  python3 -I "$here/compare_vcf.py" "$w/calls.norm.vcf.gz" truth.norm.vcf.gz bed_autosomes.bed > "$w/result_autosomes.json"
  [[ -s bed_X.bed ]] && python3 -I "$here/compare_vcf.py" "$w/calls.norm.vcf.gz" truth.norm.vcf.gz bed_X.bed > "$w/result_X.json"
  log "scored $way"
done

python3 -I - "$out" "${ways[@]}" > summary.tsv <<'PY'
import gzip, json, re, sys, pathlib
root = pathlib.Path(sys.argv[1]); ways = sys.argv[2:]
def minutes(way, step):
    p = root / way / f"{step}.time.txt"
    m = re.search(r"([0-9.]+) real", p.read_text()) if p.exists() else None
    return f"{float(m.group(1)) / 60:.1f}" if m else "?"
def depth(way, cut):
    return {(f[0], int(f[1])): int(f[2]) for f in (l.split() for l in open(root / way / f"markers.{cut}.depth")) if len(f) >= 3}
def records(path):
    return [l.split("\t") for l in gzip.open(path, "rt") if not l.startswith("#")]
markers = {int(l.split()[2]) for l in open(root / "markers_t2t.bed")}
print("measure\t" + "\t".join(ways))
for step in ["align", "sort", "markdup", "index"]:
    print(f"{step} minutes\t" + "\t".join(minutes(w, step) for w in ways))
y = {w: records(root / w / "chrY.vcf.gz") for w in ways}
print("chrY variants called (the reference is HG002's own Y)\t" + "\t".join(str(len(y[w])) for w in ways))
print("chrY variants called, QUAL>=30\t" + "\t".join(str(sum(1 for r in y[w] if float(r[5]) >= 30)) for w in ways))
print("chrY SNVs called at YFull markers\t" + "\t".join(str(sum(1 for r in y[w] if int(r[1]) in markers and len(r[3]) == 1 and len(r[4]) == 1)) for w in ways))
for cut, name in (("mq0", "any MAPQ"), ("q20", "MAPQ 20+")):
    d = {w: depth(w, cut) for w in ways}
    print(f"marker reads, {name}\t" + "\t".join(str(sum(d[w].values())) for w in ways))
    print(f"markers read at 4+, {name}\t" + "\t".join(str(sum(1 for v in d[w].values() if v >= 4)) for w in ways))
    print(f"markers with no read, {name}\t" + "\t".join(str(sum(1 for v in d[w].values() if v == 0)) for w in ways))
if len(ways) == 2:
    d = [depth(w, "q20") for w in ways]
    print(f"markers at 4+ in one only (MAPQ 20+)\t" + "\t".join(str(sum(1 for k, v in d[i].items() if v >= 4 and d[1 - i].get(k, 0) < 4)) for i in (0, 1)))
    m = [{(r[1], r[3], r[4]) for r in records(root / w / "chrM.vcf.gz")} for w in ways]
    print(f"chrM variants: both · only {ways[0]} · only {ways[1]}\t{len(m[0] & m[1])} · {len(m[0] - m[1])} · {len(m[1] - m[0])}")
for region in ["Y", "autosomes", "X"]:
    try: r = {w: json.loads((root / w / f"result_{region}.json").read_text()) for w in ways}
    except FileNotFoundError: continue
    for k in ["snv", "indel"]:
        for key in ["truth", "TP", "GT", "FP", "FN", "precision", "recall"]:
            print(f"{region} {k} {key}\t" + "\t".join(str(r[w][k][key]) for w in ways))
PY
cat summary.tsv
log "finished"
