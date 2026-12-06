#!/bin/bash
# Times GenACGT's BAM -> FASTQ unpack on a slice of a BAM or CRAM across a grid of settings, on this Mac, and appends one line per setting to
# docs/measurements/bench.csv. The same grid on another Mac (M3, M4...) says what to set there; docs/PERFORMANCE.md keeps what it showed.
#
#   tools/bench.sh <bam-or-cram> [--reference ref.fa] [--region chr1] [--parts "2 4 6 8"] [--threads "2 4"] [--files "64"]
#                  [--nice 0|10] [--temp DIR] [--out FILE] [--samtools PATH]
#
# --region   the slice, read as the unpack reads it: a chromosome of the file (chr1 is about 8% of a genome: 3.7 GB of a 46 GB BAM). A small one
#            (chr21) makes a trial of a minute or two.
# --parts    how many pieces the reads are split in by the position of their pair, each unpacked beside the others (GenACGT's rule is one for
#            every three cores, four to six).
# --threads  samtools fastq threads per piece. --files: collate's temporary files per piece. --nice 10 times Standard (low priority).
# One setting runs `parts` pipelines side by side: samtools view -e name filter | collate | fastq, the same as a run. Nothing is kept: the slice and
# the pieces go from the temp folder when it ends. Needs python3 (the filters) and the bundled or any samtools.
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
input=""; ref=""; region="chr1"; parts="2 4 6 8"; threads="2 4"; files="64"; nice_level=0
temp="${TMPDIR:-/tmp}/genacgt-bench"; out="$here/docs/measurements/bench.csv"
samtools="$HOME/Applications/GenACGT.app/Contents/Resources/BundledResources/bin/samtools"
[ -x "$samtools" ] || samtools="$here/BundledResources/bin/samtools"
while [ $# -gt 0 ]; do
  case "$1" in
    --reference) ref="$2"; shift 2;; --region) region="$2"; shift 2;; --parts) parts="$2"; shift 2;;
    --threads) threads="$2"; shift 2;; --files) files="$2"; shift 2;; --nice) nice_level="$2"; shift 2;;
    --temp) temp="$2"; shift 2;; --out) out="$2"; shift 2;; --samtools) samtools="$2"; shift 2;;
    -*) echo "unknown option $1"; exit 2;; *) input="$1"; shift;;
  esac
done
[ -n "$input" ] && [ -e "$input" ] || { echo "usage: tools/bench.sh <bam-or-cram> [options] (see the top of the file)"; exit 2; }
[ -x "$samtools" ] || { echo "no samtools at $samtools"; exit 2; }
refargs=(); [ -n "$ref" ] && refargs=(-T "$ref")
work="$temp/$$"; mkdir -p "$work" || exit 1
trap 'rm -rf "${work:?}"' EXIT

chip="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo unknown)"
cores="$(sysctl -n hw.ncpu)"; mem_gb="$(( $(sysctl -n hw.memsize) / 1073741824 ))"
# As HardwareProfile: efficiency cores are those of a cluster macOS names "Efficiency" (M1-M4); an M5 Pro's Super and Performance are both not.
eff=0; levels="$(sysctl -n hw.nperflevels 2>/dev/null || echo 1)"
for ((l = 0; l < levels; l++)); do
  case "$(sysctl -n hw.perflevel$l.name 2>/dev/null)" in Efficiency*) eff=$(( eff + $(sysctl -n hw.perflevel$l.physicalcpu) ));; esac
done
perf=$(( cores - eff ))
build="$(git -C "$here" rev-parse --short HEAD 2>/dev/null || echo -)"
[ -f "$out" ] || echo "date,machine,cores,perf_cores,eff_cores,memory_gb,nice,region,slice_gb,parts,fastq_threads,collate_files,wall_s,peak_rss_gb,slice_mb_per_s,build" > "$out"

# The same parts GenACGT uses (Pipelines.unpackExpressions): the smaller of a read's position and its mate's, mod 100, cut in n ranges.
filters() {
  python3 - "$1" <<'PY'
import sys
n = int(sys.argv[1]); key = "((pos < mpos) * pos + (pos >= mpos) * mpos) % 100"
first = min(100 - (n - 1), max(1, round(100 / n)))
edges = [0] + [first + (100 - first) * j // (n - 1) for j in range(n)]
for i in range(n):
    lo, hi = edges[i], edges[i + 1]
    print(f"{key} < {hi}" if i == 0 else f"{key} >= {lo}" if i == n - 1 else f"{key} >= {lo} && {key} < {hi}")
PY
}

echo "slice $region of $(basename "$input") on $chip ($perf+$eff cores, $mem_gb GB), nice $nice_level"
slice="$work/slice.bam"
"$samtools" view -u -F 0x900 ${refargs[@]+"${refargs[@]}"} "$input" "$region" > "$slice" 2>/dev/null
slice_bytes="$(stat -f %z "$slice")"
slice_gb="$(awk -v b="$slice_bytes" 'BEGIN {printf "%.2f", b / 1e9}')"
[ "$slice_bytes" -gt 1000000 ] || { echo "the slice is empty: is $region a chromosome of this file?"; exit 1; }
echo "slice made: $slice_gb GB uncompressed"

for p in $parts; do
  for f in $threads; do
    for n in $files; do
      run="$work/run"; rm -rf "${run:?}"; mkdir -p "$run"
      peak_file="$work/peak"; echo 0 > "$peak_file"
      ( while [ -f "$peak_file" ]; do
          now="$(ps -axo rss=,comm= | awk '/samtools/ {s += $1} END {printf "%d", s}')"
          old="$(cat "$peak_file" 2>/dev/null || echo 0)"
          [ "${now:-0}" -gt "${old:-0}" ] && echo "$now" > "$peak_file"
          sleep 1
        done ) &
      sampler=$!
      start="$(date +%s)"
      i=0
      while IFS= read -r filter; do
        i=$((i + 1))
        ( nice -n "$nice_level" "$samtools" view -u -@ 2 -e "$filter" "$slice" \
            | nice -n "$nice_level" "$samtools" collate -u -O -@ 2 -n "$n" - "$run/c$i" \
            | nice -n "$nice_level" "$samtools" fastq -n -F 0x900 -@ "$f" -c 6 -1 "$run/p${i}_1.fq.gz" -2 "$run/p${i}_2.fq.gz" -0 /dev/null -s /dev/null - ) \
          >/dev/null 2>&1 &
      done < <(filters "$p")
      for job in $(jobs -p); do [ "$job" != "$sampler" ] && wait "$job"; done
      wall=$(( $(date +%s) - start ))
      peak_kb="$(cat "$peak_file")"; rm -f "$peak_file"; wait "$sampler" 2>/dev/null
      peak_gb="$(awk -v k="$peak_kb" 'BEGIN {printf "%.2f", k / 1048576}')"
      rate="$(awk -v b="$slice_bytes" -v w="$wall" 'BEGIN {printf "%.1f", (w > 0 ? b / 1e6 / w : 0)}')"
      printf "parts %-2s fastq threads %-2s files %-4s -> %4ss  peak %s GB  %s MB/s of slice\n" "$p" "$f" "$n" "$wall" "$peak_gb" "$rate"
      echo "$(date +%F),$chip,$cores,$perf,$eff,$mem_gb,$nice_level,$region,$slice_gb,$p,$f,$n,$wall,$peak_gb,$rate,$build" >> "$out"
      rm -rf "${run:?}"
    done
  done
done
echo "written to $out"
