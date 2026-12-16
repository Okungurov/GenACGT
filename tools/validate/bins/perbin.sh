#!/bin/bash
# Per-bin markdup against one markdup over all bins: how many records' flags differ.
W=${WORK:?set WORK to the folder holding b.keep}; S=${SAMTOOLS:-$(ls ~/Library/Caches/com.genacgt.app/tools/launch-*/BundledResources/bin/samtools | tail -1)}; G=${BINS:-/Applications/GenACGT.app/Contents/MacOS/genacgt-bins}
cd $W; rm -rf sorted per; mkdir sorted per
ls b.keep/u1_*.bin | sed 's/.*u1_//; s/.bin//' > ks
t0=$(date +%s)
export G S
xargs -P 8 -n 1 bash -c '$G cat --header b.keep/hdr1.bam b.keep/u1_$1.bin | $S sort -u -@2 -m 600M -T sorted/t$1 -o sorted/s$1.bam - 2>/dev/null' _ < ks
t1=$(date +%s); echo "sort all bins: $((t1-t0))s"
# Reference: one markdup over the bins in order.
$G cat $(sed 's#.*#sorted/s&.bam#' ks) | $S markdup -@18 -f ref.txt - ref.bam 2>/dev/null
t2=$(date +%s); echo "one markdup: $((t2-t1))s"
# Per bin, side by side, then joined.
xargs -P 9 -n 1 bash -c '$S markdup -@2 -f per/m$1.txt sorted/s$1.bam per/m$1.bam 2>/dev/null' _ < ks
t3=$(date +%s); echo "per-bin markdup (9 at a time): $((t3-t2))s"
$G cat $(sed "s|.*|per/m&.bam|" ks) > per.bam
t4=$(date +%s); echo "join: $((t4-t3))s"
paste <($S view -@4 ref.bam | cut -f1,2,3,4) <($S view -@4 per.bam | cut -f1,2,3,4) | awk -F'\t' '$1!=$5||$3!=$7||$4!=$8{bad++} $2!=$6{d++; if(d<=5)print "DIFF",$0} END{print "records differing in flag:",d+0," order mismatches:",bad+0}'
