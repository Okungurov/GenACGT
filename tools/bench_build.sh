#!/bin/bash
# Times the steps of a GenACGT BAM build on a slice of a BAM or CRAM, on this Mac, across a grid of settings, and appends one line
# per setting to docs/measurements/bench_build.csv. The same grid on another Mac says what to set there; docs/PERFORMANCE.md keeps
# what it showed. The steps are the build's own commands (Pipelines.align, unsorted-first, as below 64 GB):
#
#   align   minibwa map -t T ref R1 R2 | samtools fixmate -m -u | samtools view -b -1   (threads grid: --threads)
#   sort    samtools sort -@ S -m M -l 1 of that unsorted BAM                            (grid: --sort-threads x --sort-memory)
#   beside  the alignment again at T, with sorts of the slice one after another beside it the whole time, at each --sort-threads and --sort-memory,
#           as a parts build sorts part i-1 while part i aligns (--beside T, 0: none)
#   markdup samtools markdup of the sorted part, once
#
#   tools/bench_build.sh <bam-or-cram> --reference GRCh38.fa [--region chr20] [--threads "4 6 8 10"]
#                        [--sort-threads "4 8"] [--sort-memory "256M 512M 768M"] [--beside 8] [--engine minibwa|bwa-mem4]
#                        [--nice 0|10] [--temp DIR] [--out FILE] [--samtools PATH] [--aligner PATH]
#
# --reference  the FASTA the build aligns to, with its minibwa index (.mbw, .l2b) or bwa-mem4's beside it. A CRAM is read with it too
#              (--source-reference for a CRAM made on another FASTA).
# --region     the slice: a chromosome of the file. chr20 is about 2% of a genome (a 30x kit: about 20 million pairs, a few minutes
#              per setting); chr1 about 8%.
# The index is loaded on every alignment; its time is measured once (a few hundred pairs) and given as index_s, and align_net_s is the
# alignment less that. Nothing is kept: the slice, the pairs and the BAMs go from the temp folder when it ends.
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
input=""; ref=""; srcref=""; region="chr20"; threads=""; sort_threads="4 8"; sort_memory="256M 512M 768M"; beside=""; engine="minibwa"
nice_level=0; temp="${TMPDIR:-/tmp}/genacgt-bench-build"; out="$here/docs/measurements/bench_build.csv"
bin="/Applications/GenACGT.app/Contents/Resources/BundledResources/bin"
[ -d "$bin" ] || bin="$here/BundledResources/bin"
samtools="$bin/samtools"; aligner=""
while [ $# -gt 0 ]; do
  case "$1" in
    --reference) ref="$2"; shift 2;; --source-reference) srcref="$2"; shift 2;; --region) region="$2"; shift 2;;
    --threads) threads="$2"; shift 2;; --sort-threads) sort_threads="$2"; shift 2;; --sort-memory) sort_memory="$2"; shift 2;;
    --beside) beside="$2"; shift 2;; --engine) engine="$2"; shift 2;; --nice) nice_level="$2"; shift 2;;
    --temp) temp="$2"; shift 2;; --out) out="$2"; shift 2;; --samtools) samtools="$2"; shift 2;; --aligner) aligner="$2"; shift 2;;
    -*) echo "unknown option $1"; exit 2;; *) input="$1"; shift;;
  esac
done
[ -n "$input" ] && [ -e "$input" ] && [ -n "$ref" ] && [ -e "$ref" ] || { echo "usage: tools/bench_build.sh <bam-or-cram> --reference ref.fa [options] (see the top of the file)"; exit 2; }
[ -n "$aligner" ] || aligner="$bin/$engine"
[ -x "$samtools" ] && [ -x "$aligner" ] || { echo "no samtools or $engine at $bin"; exit 2; }
case "$engine" in
  minibwa) [ -f "$ref.mbw" ] && [ -f "$ref.l2b" ] || { echo "no minibwa index beside $ref (.mbw, .l2b)"; exit 2; };;
  bwa-mem4) [ -f "$ref.bwt.2bit.64" ] || { echo "no bwa-mem4 index beside $ref"; exit 2; };;
  *) echo "--engine minibwa or bwa-mem4"; exit 2;;
esac
[ -n "$srcref" ] || srcref="$ref"

chip="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo unknown)"
cores="$(sysctl -n hw.ncpu)"; mem_gb="$(( $(sysctl -n hw.memsize) / 1073741824 ))"
# As HardwareProfile: efficiency cores are those of a cluster macOS names "Efficiency" (M1-M4); an M5 Pro's Super and Performance are both not.
eff=0; levels="$(sysctl -n hw.nperflevels 2>/dev/null || echo 1)"
for ((l = 0; l < levels; l++)); do
  case "$(sysctl -n hw.perflevel$l.name 2>/dev/null)" in Efficiency*) eff=$(( eff + $(sysctl -n hw.perflevel$l.physicalcpu) ));; esac
done
perf=$(( cores - eff ))
build="$(git -C "$here" rev-parse --short HEAD 2>/dev/null || echo -)"
# The default grid: from half the performance cores to every core, and every core but the efficiency ones (or but one).
wide=$(( eff > 0 ? perf : cores - 1 ))
[ -n "$threads" ] || threads="$(printf '%s\n' $(( perf / 2 )) $(( perf * 3 / 4 )) "$wide" "$cores" | awk '$1 > 1' | sort -nu | tr '\n' ' ')"
[ -n "$beside" ] || beside="$wide"

work="$temp/$$"; mkdir -p "$work" || exit 1
trap 'rm -rf "${work:?}"' EXIT
[ -f "$out" ] || echo "date,machine,cores,perf_cores,eff_cores,memory_gb,nice,engine,region,pairs,step,threads,sort_threads,sort_memory,wall_s,index_s,align_net_s,peak_rss_gb,pairs_per_s,build" > "$out"

# Peak resident memory of every samtools, minibwa and bwa while a step runs, in KB, into $1.
sample_peak() {
  echo 0 > "$1"
  ( while [ -f "$1" ]; do
      now="$(ps -axo rss=,comm= | awk '/samtools|minibwa|bwa/ {s += $1} END {printf "%d", s}')"
      old="$(cat "$1" 2>/dev/null || echo 0)"
      [ "${now:-0}" -gt "${old:-0}" ] && echo "$now" > "$1"
      sleep 1
    done ) &
  sampler=$!
}
stop_peak() { peak_kb="$(cat "$1")"; rm -f "$1"; wait "$sampler" 2>/dev/null; peak_gb="$(awk -v k="$peak_kb" 'BEGIN {printf "%.2f", k / 1048576}')"; }
line() {  # step threads sort_threads sort_memory wall index net
  rate="$(awk -v p="$pairs" -v n="$7" -v w="$5" 'BEGIN {t = (n + 0 > 0 ? n : w); printf "%.0f", (t > 0 ? p / t : 0)}')"
  echo "$(date +%F),$chip,$cores,$perf,$eff,$mem_gb,$nice_level,$engine,$region,$pairs,$1,$2,$3,$4,$5,$6,$7,$peak_gb,$rate,$build" >> "$out"
}
nn() { nice -n "$nice_level" "$@"; }
rg='@RG\tID:bench\tSM:bench\tLB:bench\tPL:ILLUMINA'
align() {  # threads r1 r2 out.bam
  if [ "$engine" = minibwa ]; then
    nn "$aligner" map -t "$1" -Y -R "$rg" "$ref" "$2" "$3"
  else
    nn "$aligner" mem -t "$1" -K 100000000 -Y -R "$rg" "$ref" "$2" "$3"
  fi 2>>"$work/aligner.log" | nn "$samtools" fixmate -m -u - - | nn "$samtools" view -b -1 -o "$4" -
  # A failed alignment says why, not a time of a few seconds.
  [ -s "$4" ] && [ "$(stat -f %z "$4")" -gt 1000 ] || { echo "the aligner failed:"; grep -v worker_pipeline "$work/aligner.log" | tail -5; }
}

echo "slice $region of $(basename "$input") on $chip ($perf+$eff cores, $mem_gb GB), $engine, nice $nice_level"
r1="$work/R1.fq.gz"; r2="$work/R2.fq.gz"
"$samtools" view -u -F 0x900 -T "$srcref" "$input" "$region" 2>/dev/null \
  | "$samtools" collate -u -O -@ 4 - "$work/collate" \
  | "$samtools" fastq -n -F 0x900 -@ 4 -c 1 -1 "$r1" -2 "$r2" -0 /dev/null -s /dev/null - 2>/dev/null
pairs="$(gzip -dc "$r1" | awk 'END {printf "%d", NR / 4}')"
[ "${pairs:-0}" -gt 1000 ] || { echo "the slice has no pairs: is $region a chromosome of this file?"; exit 1; }
echo "slice made: $pairs pairs"

# The index's load: a few hundred pairs aligned at the most threads.
gzip -dc "$r1" | head -n 2000 | gzip -1 > "$work/t1.fq.gz"; gzip -dc "$r2" | head -n 2000 | gzip -1 > "$work/t2.fq.gz"
start="$(date +%s)"; align "$wide" "$work/t1.fq.gz" "$work/t2.fq.gz" "$work/t.bam"; index_s=$(( $(date +%s) - start ))
echo "index load: ${index_s}s"

unsorted="$work/unsorted.bam"
for t in $threads; do
  sample_peak "$work/peak"; start="$(date +%s)"
  align "$t" "$r1" "$r2" "$unsorted"
  wall=$(( $(date +%s) - start )); stop_peak "$work/peak"; net=$(( wall > index_s ? wall - index_s : 0 ))
  printf "align   threads %-3s -> %5ss (%ss less the index)  peak %s GB\n" "$t" "$wall" "$net" "$peak_gb"
  line align "$t" - - "$wall" "$index_s" "$net"
done

for s in $sort_threads; do
  for m in $sort_memory; do
    rm -rf "${work:?}/sorted.bam" "$work"/sort.*
    sample_peak "$work/peak"; start="$(date +%s)"
    nn "$samtools" sort -@ "$s" -m "$m" -l 1 -T "$work/sort" -o "$work/sorted.bam" "$unsorted" 2>/dev/null
    wall=$(( $(date +%s) - start )); stop_peak "$work/peak"
    printf "sort    threads %-3s memory %-6s -> %5ss  peak %s GB\n" "$s" "$m" "$wall" "$peak_gb"
    line sort - "$s" "$m" "$wall" - -
  done
done

# A parts build aligns part i while it sorts part i-1: the alignment again, with the unsorted BAM sorted beside it, at every --sort-threads and --sort-memory.
# The memory matters, not the sort's length: on an M5 Pro 8 x 256M beside left minibwa at its own speed, 8 x 768M slowed it twice over.
for t in $beside; do
  [ "$t" -gt 0 ] || continue
  for s in $sort_threads; do for m in $sort_memory; do
    rm -rf "${work:?}/sorted.bam" "$work"/sort.*
    sample_peak "$work/peak"; start="$(date +%s)"
    # A whole part's sort runs for minutes; the slice's takes seconds, so it is run again and again until the alignment ends.
    align "$t" "$r1" "$r2" "$work/unsorted2.bam" &
    align_pid=$!; sorts=0
    while kill -0 "$align_pid" 2>/dev/null; do
      nn "$samtools" sort -@ "$s" -m "$m" -l 1 -T "$work/sort" -o "$work/sorted.bam" "$unsorted" 2>/dev/null; sorts=$((sorts + 1))
    done
    wait "$align_pid"; wall=$(( $(date +%s) - start )); stop_peak "$work/peak"; net=$(( wall > index_s ? wall - index_s : 0 ))
    printf "beside  threads %-3s sort %s/%s -> align %ss (%s sorts beside it)  peak %s GB\n" "$t" "$s" "$m" "$wall" "$sorts" "$peak_gb"
    line align+sort "$t" "$s" "$m" "$wall" "$index_s" "$net"
    rm -f "$work/unsorted2.bam"
  done; done
done

[ -f "$work/sorted.bam" ] && {
  sample_peak "$work/peak"; start="$(date +%s)"
  nn "$samtools" markdup -@ "$wide" "$work/sorted.bam" "$work/markdup.bam" 2>/dev/null
  wall=$(( $(date +%s) - start )); stop_peak "$work/peak"
  printf "markdup threads %-3s -> %5ss  peak %s GB\n" "$wide" "$wall" "$peak_gb"
  line markdup "$wide" - - "$wall" - -
}
echo "written to $out"
