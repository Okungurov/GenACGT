#!/bin/zsh
# minibwa (the app's bundled one, unchanged) on a full slice and on its Fast-Path "pass" and "hard" halves.
# Usage: run_minibwa.sh <work dir> <prefix> <full R1> <full R2>   (expects <prefix>.pass.R?.fq and <prefix>.hard.R?.fq)
set -eu
W=$1; P=$2; F1=$3; F2=$4
BIN=/Applications/GenACGT.app/Contents/Resources/BundledResources/bin
REF=~/1DNA/WGS/ref/chm13v2.0.fa
T=${THREADS:-17}
cd $W
head -4000 $F1 > tiny.R1.fq; head -4000 $F2 > tiny.R2.fq
run() {  # name r1 r2 rep
  local out=minibwa.$1.$4
  /usr/bin/time -l $BIN/minibwa map -t $T -Y $REF $2 $3 2> $out.err > /dev/null &
  local pid=$!
  if [[ ${SAMPLE:-0} == 1 && $4 == 1 && $1 != tiny ]]; then
    sleep 12; local mp=$(pgrep -P $pid minibwa || true); [[ -n $mp ]] && sample $mp 8 -mayDie -file $out.sample.txt >/dev/null 2>&1 || true
  fi
  wait $pid
  echo "$1 rep$4 $(grep -E ' real ' $out.err | awk '{print $1, $3}') rss=$(grep 'maximum resident' $out.err | awk '{print $1}')"
}
for rep in 1 2; do
  run tiny tiny.R1.fq tiny.R2.fq $rep
  run full $F1 $F2 $rep
  run pass $P.pass.R1.fq $P.pass.R2.fq $rep
  run hard $P.hard.R1.fq $P.hard.R2.fq $rep
done
