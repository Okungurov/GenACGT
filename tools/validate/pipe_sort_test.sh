#!/bin/bash
# Sort in the aligner's pipe or after it? HG002 chromosome 20 at 30x (GIAB reads) against GRCh38 no-ALT with the bundled
# minibwa and samtools (libdeflate 1.27), on this Mac, three rounds of each:
#   A   now:  minibwa | fixmate | view -b -1 > unsorted.bam ; sort -u unsorted.bam | markdup   (the app's 6 Dec plan)
#   A0  A with the unsorted BAM emptied once sort writes (the app's change of 6 Dec, not yet installed): same result?
#   B2  sort in the pipe, light: minibwa | fixmate | sort -l1 -@2 -m 1G | markdup
#   B4  sort in the pipe at the beside-the-aligner limit of section 5: sort -l1 -@4 -m 256M
# Each: wall time, CPU (user+sys of all its tools), peak resident memory of the biggest tool, peak bytes in its work folder
# (sampled every second), and the result: md5 of its records, flagstat, markdup's statistics.
# Waits until no GenACGT run goes (no bundled tool running for a minute) before it starts.
set -u
BIN=${BIN:-/Applications/GenACGT.app/Contents/Resources/BundledResources/bin}
REF=${REF:-~/1DNA/WGS/ref/GCA_000001405.15_GRCh38_no_alt_analysis_set.fna}
THREADS=${THREADS:-$(sysctl -n hw.ncpu)}
# The separate sort as the app plans it alone: M5 Pro 12 x 442M (24 GB), M1 Pro 8 x 512M (16 GB) unless set.
SORT_T=${SORT_T:-12}; SORT_M=${SORT_M:-442M}
HG002=$("$(cd "$(dirname "$0")" && pwd)/../data.sh" path hg002-chr20)   # the data home brings a working copy (tools/data.sh)
R1=${R1:-$HG002/reads_R1.fq.gz}
R2=${R2:-$HG002/reads_R2.fq.gz}
ROUNDS=${ROUNDS:-3}
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${OUT:-$HERE/results.tsv}
RG='@RG\tID:hg002\tSM:HG002\tPL:ILLUMINA'

quiet=${NOWAIT:+6}; quiet=${quiet:-0}
while [ $quiet -lt 6 ]; do
  if pgrep -f 'BundledResources/bin/' >/dev/null; then quiet=0; else quiet=$((quiet+1)); fi
  sleep 10
done

align() { echo "$BIN/minibwa map -t $THREADS -Y -K 50m -R '$RG' $REF $R1 $R2 2>/dev/null | $BIN/samtools fixmate -m -u - -"; }
markdup() { echo "$BIN/samtools markdup -@ $THREADS --write-index -f $1/md.txt -T $1/mdtmp - $1/out.bam##idx##$1/out.bam.bai"; }

# Peak bytes of a folder while a pid lives.
watch_disk() { local dir=$1 pid=$2 peak=0 now; while kill -0 $pid 2>/dev/null; do now=$(du -sk "$dir" 2>/dev/null | cut -f1); [ "${now:-0}" -gt $peak ] && peak=$now; sleep 1; done; echo $peak > "$dir.peak"; }
# A0's emptying: once out.bam has a byte, unsorted.bam is truncated (as Pipelines.emptyOnceSorted does).
empty_once_sorted() { local dir=$1 pid=$2; while kill -0 $pid 2>/dev/null; do if [ -s "$dir/out.bam" ] && [ -s "$dir/unsorted.bam" ]; then : > "$dir/unsorted.bam"; echo emptied > "$dir/emptied"; return; fi; sleep 1; done; }

timed() { # dir, command: wall, user+sys, max RSS (KB) of the shell's children
  local dir=$1; shift
  /usr/bin/time -l sh -c "$*" 2> "$dir.time" &
  local pid=$!
  watch_disk "$dir" $pid &
  [ "${EMPTY:-0}" = 1 ] && empty_once_sorted "$dir" $pid &
  wait $pid
  wait
}

run() { # variant round
  local v=$1 r=$2 dir=$HERE/work-$1-$2
  rm -rf "$dir" "$dir".*; mkdir -p "$dir"
  local cmd
  case $v in
    A|A0) cmd="$(align) | $BIN/samtools view -b -1 -o $dir/unsorted.bam - && $BIN/samtools sort -u -@ $SORT_T -m $SORT_M -T $dir/sort -o - $dir/unsorted.bam | $(markdup $dir)" ;;
    B2)   cmd="$(align) | $BIN/samtools sort -u -l 1 -@ 2 -m 1G -T $dir/sort -o - - | $(markdup $dir)" ;;
    B4)   cmd="$(align) | $BIN/samtools sort -u -l 1 -@ 4 -m 256M -T $dir/sort -o - - | $(markdup $dir)" ;;
  esac
  EMPTY=$([ $v = A0 ] && echo 1 || echo 0) timed "$dir" "$cmd"
  local wall=$(awk '/ real /{print $1}' "$dir.time" | head -1)
  local cpu=$(awk '/ real /{print $3 + $5}' "$dir.time" | head -1)
  local rss=$(awk '/maximum resident set size/{printf "%.0f", $1/1048576}' "$dir.time")
  local peak=$(( $(cat "$dir.peak") / 1024 ))
  local records=$($BIN/samtools view -@ 4 "$dir/out.bam" | md5)
  local flag=$($BIN/samtools flagstat -@ 4 "$dir/out.bam" | md5)
  local md=$(grep -v '^COMMAND' "$dir/md.txt" | md5)
  local dups=$(awk -F': ' '/DUPLICATE TOTAL/{print $2}' "$dir/md.txt")
  printf "%s\t%s\t%.1f\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" $v $r $wall "$cpu" "$rss" "$peak" "$dups" "${records:0:8}" "${flag:0:8}" "${md:0:8}" >> "$OUT"
  [ -f "$dir/emptied" ] && echo "# $v round $r: the unsorted BAM was emptied while sort merged" >> "$OUT"
  rm -rf "$dir" "$dir".*
}

echo "# started $(date '+%Y-%m-%d %H:%M') on $(sysctl -n machdep.cpu.brand_string), $(( $(sysctl -n hw.memsize) / 1073741824 )) GB, minibwa -t $THREADS, separate sort -@ $SORT_T -m $SORT_M" > "$OUT"
printf "variant\tround\twall_s\tcpu_s\tmax_rss_MB\tpeak_work_MB\tduplicates\trecords_md5\tflagstat_md5\tmarkdup_md5\n" >> "$OUT"
for r in $(seq 1 $ROUNDS); do for v in A A0 B2 B4; do run $v $r; done; done
echo "# ended $(date '+%H:%M')" >> "$OUT"
