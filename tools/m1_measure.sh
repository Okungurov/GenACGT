#!/bin/zsh
# Records what a run does to this Mac, every 5 seconds, into one text file: the chip and its core clusters, memory,
# memory pressure, and CPU use per cluster (powermetrics, needs sudo). Start it, start the run, stop it with Control-C.
#   sudo ./m1_measure.sh [seconds-between-samples]
# powermetrics' cpu_power sampler prints each cluster's active residency (E-Cluster, P0-Cluster...): it shows whether
# the aligner's threads sit on the efficiency cores (Standard) or on the performance ones (Turbo).
set -u
step=${1:-5}
out=~/Desktop/GenACGT-measure-$(date +%Y%m%d-%H%M).txt
{
  echo "== $(date)"; sw_vers; sysctl -n machdep.cpu.brand_string
  for k in hw.ncpu hw.memsize hw.nperflevels hw.perflevel0.name hw.perflevel0.physicalcpu hw.perflevel1.name hw.perflevel1.physicalcpu; do echo "$k $(sysctl -n $k 2>/dev/null)"; done
  # Under sudo, defaults would read root's settings: read the settings of the user who ran sudo.
  as_user=(); [[ -n "${SUDO_USER:-}" ]] && as_user=(sudo -u "$SUDO_USER")
  echo "== defaults"; "${as_user[@]}" defaults read com.genacgt.app 2>/dev/null | grep -Ei '^ *"?(performance\.|database\.|folders\.|reference|results|temp)' | head -20
} > "$out"
echo "writing $out (Control-C to stop)"
while true; do
  {
    echo "== $(date +%H:%M:%S)"
    echo "free: $(memory_pressure | grep -E 'free percentage')  swap: $(sysctl -n vm.swapusage)"
    echo "tools: $(ps -axo pcpu,rss,comm | awk '/minibwa|samtools|bwa/ {c[$3]+=$1; m[$3]+=$2} END {for (k in c) printf "%s cpu=%.0f%% rss=%.1fGB  ", k, c[k], m[k]/1048576}')"
    powermetrics --samplers cpu_power -n 1 -i 1000 2>/dev/null | grep -E 'Cluster|active residency|CPU [0-9]+ active|Power' | head -40
  } >> "$out"
  sleep "$step"
done
