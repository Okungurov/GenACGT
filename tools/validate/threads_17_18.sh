#!/bin/bash
# 17 threads (GenACGT's Turbo: every core but one) against 18 (every core) for minibwa and bwa mem, on real reads, with
# how the Mac copes while they run. The reads are one chromosome of a kit (chr20 of a 30x CRAM: about 2.4 Gbp), written
# once as a FASTQ pair so collate and CRAM decoding stay out of the timing. Each aligner and thread count runs REPEAT
# times, alternating, to /dev/null (the aligner alone: no fixmate, sort, or compression). Alongside each run a probe asks
# for 10 ms sleeps and records how late they wake (what a window waiting for its turn on a core feels), and the load.
#
# Usage: tools/validate/threads_17_18.sh <cram> <its reference> <target reference> <out folder> [contig]
# Writes <out>/reads_R{1,2}.fq.gz once, <out>/runs.tsv (aligner, threads, repeat, seconds, CPU seconds, peak GB,
# wake-up lateness median/p99/max in ms, mean load), and <out>/summary.tsv.
set -euo pipefail
cram="$1"; cram_ref="$2"; ref="$3"; out="$4"; contig="${5:-chr20}"
bin="${GENACGT_BIN_DIR:-$HOME/Applications/GenACGT.app/Contents/Resources/BundledResources/bin}"
S="$bin/samtools"; repeat="${REPEAT:-2}"
mkdir -p "$out"; cd "$out"

if [[ ! -s reads_R2.fq.gz ]]; then
  echo "reads of $contig as a FASTQ pair…"
  "$S" view -@ 8 -u -T "$cram_ref" "$cram" "$contig" | "$S" collate -u -O -@ 8 - collate_tmp \
    | "$S" fastq -@ 8 -n -F 0x900 -1 reads_R1.fq.gz -2 reads_R2.fq.gz -0 /dev/null -s /dev/null -
fi
reads=$(( $(gzip -dc reads_R1.fq.gz | wc -l) / 2 ))
echo "pairs' reads: $reads"

# How late 10 ms sleeps wake while an aligner runs, and the load average: one line per second.
probe() {
  python3 -I - <<'PY'
import time, os, sys, statistics
lates = []; loads = []; start = time.time()
while not os.path.exists("probe.stop"):
    t = time.perf_counter(); time.sleep(0.01); lates.append((time.perf_counter() - t - 0.01) * 1000)
    if time.time() - start >= 1: loads.append(os.getloadavg()[0]); start = time.time()
lates.sort()
p = lambda q: lates[min(len(lates) - 1, int(q * len(lates)))]
print(f"{p(0.5):.2f}\t{p(0.99):.2f}\t{lates[-1]:.1f}\t{statistics.mean(loads) if loads else 0:.1f}")
PY
}

[[ -s runs.tsv ]] || printf "aligner\tthreads\trepeat\tseconds\tcpu_seconds\tpeak_GB\tlate_median_ms\tlate_p99_ms\tlate_max_ms\tload\n" > runs.tsv
for r in $(seq 1 "$repeat"); do
  for aligner in minibwa bwa; do
    for t in 17 18; do
      case $aligner in
        minibwa) cmd="'$bin/minibwa' map -t $t -Y '$ref' reads_R1.fq.gz reads_R2.fq.gz > /dev/null" ;;
        bwa) cmd="'$bin/bwa' mem -t $t -K 100000000 -Y '$ref' reads_R1.fq.gz reads_R2.fq.gz > /dev/null" ;;
      esac
      rm -f probe.stop; probe > probe.out & pid=$!
      /usr/bin/time -l bash -c "$cmd" 2> time.raw
      touch probe.stop; wait $pid
      real=$(awk '/ real /{print $1}' time.raw); cpu=$(awk '/ real /{print $3 + $5}' time.raw)
      peak=$(awk '/maximum resident/{printf "%.1f", $1 / 1073741824}' time.raw)
      line="$aligner	$t	$r	$real	$cpu	$peak	$(cat probe.out)"
      echo "$line" | tee -a runs.tsv
    done
  done
done
rm -f probe.stop probe.out time.raw

# Mean of the repeats, and 18 against 17.
python3 -I - > summary.tsv <<'PY'
import csv, statistics
rows = list(csv.DictReader(open("runs.tsv"), delimiter="\t"))
print("aligner\tthreads\tseconds\tcpu_seconds\tlate_p99_ms\tlate_max_ms\tload\tvs_17")
for aligner in ["minibwa", "bwa"]:
    base = None
    for t in ["17", "18"]:
        rs = [r for r in rows if r["aligner"] == aligner and r["threads"] == t]
        if not rs: continue
        m = lambda k: statistics.mean(float(r[k]) for r in rs)
        base = base or m("seconds")
        print(f"{aligner}\t{t}\t{m('seconds'):.1f}\t{m('cpu_seconds'):.0f}\t{m('late_p99_ms'):.2f}\t{max(float(r['late_max_ms']) for r in rs):.1f}\t{m('load'):.1f}\t{(base / m('seconds') - 1) * 100:+.1f}%")
PY
cat summary.tsv
