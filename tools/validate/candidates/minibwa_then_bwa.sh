#!/bin/zsh
# The candidate rule under test: a whole-genome minibwa T2T build picks the pairs (a read on chrY, chrM, or chrX's
# X-transposed region 87-92 Mb, any MAPQ); bwa mem aligns those pairs alone against the whole T2T; duplicates marked.
# Usage: minibwa_then_bwa.sh <minibwa T2T BAM, sorted and indexed> <chm13v2.0.fa> <read group> <out folder>
set -e
B=${BIN:-$(cd "$(dirname "$0")/../../.." && pwd)/BundledResources/bin}; M=$1; T=$2; RG=$3; mkdir -p $4; cd $4
t() { local s=$(date +%s); "$@"; echo "$1 $(( $(date +%s) - s )) s" >> times.txt; }
pick() { $B/samtools view -F 0x900 $M chrY chrM chrX:87000000-92000000 | cut -f1 | LC_ALL=C sort -u -S 4G > pairs.names; }
pull() { $B/samtools view -@ 8 -u -F 0x900 -N pairs.names $M | $B/samtools collate -@ 8 -u -O - tmpcol | $B/samtools fastq -@ 8 -n -1 R1.fq.gz -2 R2.fq.gz -0 /dev/null -s singles.fq.gz - 2> fastq.log; }
align() { $B/bwa mem -t 16 -Y -R "$RG" $T R1.fq.gz R2.fq.gz 2> bwa.log | $B/samtools fixmate -m -u - - | $B/samtools sort -@ 8 -m 1G -u -T st - | $B/samtools markdup -@ 8 -T md - cand_md.bam 2> md.log; $B/samtools index cand_md.bam; }
t pick; t pull; t align
