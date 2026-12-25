#!/bin/zsh
# C minibwa vs samtools-rs minibwa: app's map args, peak memory, SAM compared without @PG.
# BIN=<C bin> RSBIN=<rs bin> REF=<fasta with .mbw/.l2b> R1= [R2=, left out for single-end reads] OUT= [THREADS=every core] [RUNS=1]
set -u; mkdir -p $OUT; THREADS=${THREADS:-$(sysctl -n hw.ncpu)}; reads=($R1 ${R2:-})
for r in $(seq 1 ${RUNS:-1}); do for w in c rs; do
  b=$BIN; [[ $w == rs ]] && b=$RSBIN
  /usr/bin/time -l $b/minibwa map -t $THREADS -Y -K 50m -R '@RG\tID:t\tSM:t' $REF $reads 2>$OUT/$w.time > $OUT/$w.sam
  awk -v w=$w -v r=$r '/real/{rt=$1;u=$3;s=$5} /maximum resident/{m=$1} /peak memory/{p=$1} END{printf "run %d %-2s wall %6.1fs cpu %6.1fs (user %.1f sys %.1f) max RSS %5.0f MB peak footprint %5.0f MB\n",r,w,rt,u+s,u,s,m/1048576,p/1048576}' $OUT/$w.time
done; done
grep -v '^@PG' $OUT/c.sam > $OUT/c.nopg; grep -v '^@PG' $OUT/rs.sam > $OUT/rs.nopg
echo "lines: $(wc -l < $OUT/c.nopg) vs $(wc -l < $OUT/rs.nopg)"
cmp -s $OUT/c.nopg $OUT/rs.nopg && echo "SAM: the same (@PG aside)" || { echo "SAM: DIFFERENT"; diff $OUT/c.nopg $OUT/rs.nopg | head -6; }
rm -f $OUT/*.nopg
