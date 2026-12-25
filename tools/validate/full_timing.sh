#!/bin/bash
[ -r "$HOME/.config/genacgt/places.sh" ] && . "$HOME/.config/genacgt/places.sh"   # the person's places (data home, other Macs), outside the repository
# Times the whole main path on one kit (Tests/GenACGTKitTests/FullPathTiming.swift) and keeps the Mac awake meanwhile.
# Usage: tools/validate/full_timing.sh [HH:MM]   (waits until that time today or tomorrow, then runs; none: now)
# Writes <data home>/scratch/validation-work/full-timing/times.tsv, a line as each step ends, and full-timing.out beside it.
set -uo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
kit="$HOME/GenACGT-data/Kits/Kit-A"
export FULL_TIMING_R1="$kit/sqwn0002sqwn0002-SQWN0001-30x-WGS-Sequencing_com-11-07-26.1.fq.gz"
export FULL_TIMING_R2="$kit/sqwn0002sqwn0002-SQWN0001-30x-WGS-Sequencing_com-11-07-26.2.fq.gz"
export FULL_TIMING_CRAM="/Volumes/External/1-GEN/KIT/123456-kit/123456.cram"
export FULL_TIMING_CRAM_REF="$HOME/1DNA/WGS/ref/GRCh38.d1.vd1.fa"
log="${GENACGT_DATA_HOME:?set it in ~/.config/genacgt/places.sh}/scratch/validation-work/full-timing.out"
if [[ -n "${1:-}" ]]; then
  target=$(date -j -f "%H:%M" "$1" +%s); now=$(date +%s)
  (( target <= now )) && target=$((target + 86400))
  echo "$(date) waiting until $(date -r $target)" > "$log"
  sleep $((target - now))
fi
echo "$(date) start" >> "$log"
cd "$here" && tools/test.sh --filter FullPathTiming >> "$log" 2>&1
echo "$(date) end, exit $?" >> "$log"
cat "${GENACGT_DATA_HOME:?set it in ~/.config/genacgt/places.sh}/scratch/validation-work/full-timing/times.tsv" >> "$log" 2>/dev/null
