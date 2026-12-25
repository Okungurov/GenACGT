#!/bin/zsh
# How many threads should decode a lab's CRAM while its parts pair: the app's unpack (Pipelines, "Unpack the reads … side by side"), which reads
# the source once (`samtools view`), hands each record to its part (`genacgt-bins parts`) and pairs the parts (six `collate | fastq`), with 6, 8,
# 10 … threads for the first one. Per variant: the wall time, when the reading ended, the CPU seconds of each kind of process, and the MD5 of the
# FASTQ, which must not change.
#
#   SAMTOOLS=<samtools> BINS=<genacgt-bins> CRAM=<a CRAM> REF=<its FASTA> OUT=<work folder> [THREADS="6 8 10 12 14 18"] [ROUNDS=2] \
#     zsh tools/validate/decode_threads.zsh
set -uo pipefail
zmodload zsh/datetime
S=${SAMTOOLS:?} B=${BINS:?} cram=${CRAM:?} ref=${REF:?} out=${OUT:?}
threads=(${=THREADS:-6 8 10 12 14 18}); rounds=${ROUNDS:-2}
export SAMTOOLS_RS_ACCEL=all LC_ALL=C
mkdir -p $out
fifos=()
for i in {1..6}; do f=$out/part$i.fifo; [[ -p $f ]] || mkfifo $f; fifos+=($f); done
cpu() { awk '/ real /{ c += $3 + $5 } END { printf "%.1f", c }' "$@" }   # /usr/bin/time -l: "1.23 real 4.56 user 0.78 sys"
print "decode threads\tround\twall_s\treading_s\tdecode_cpu\tparts_cpu\tcollate_cpu\tfastq_cpu\tcores\tfastq_md5"
for r in {1..$rounds}; do for t in $threads; do
  cat $cram > /dev/null
  t0=$EPOCHREALTIME
  for i in {1..6}; do
    { /usr/bin/time -l $S collate -u -O -@ 2 -n 64 $out/part$i.fifo $out/collate$i 2> $out/c$i.err \
        | /usr/bin/time -l $S fastq -n -F 0x900 -@ 2 -c 1 -1 $out/p${i}_R1.fastq.gz -2 $out/p${i}_R2.fastq.gz -0 /dev/null -s $out/p${i}_s.fastq.gz - 2> $out/f$i.err } &
  done
  /usr/bin/time -l $S view -u -@ $t -T $ref $cram 2> $out/v.err | /usr/bin/time -l $B parts --edges 0,17,34,50,67,84,100 --level 0 $fifos 2> $out/b.err \
    || { print -u2 "the reader failed with $t threads"; exit 1; }
  t1=$EPOCHREALTIME
  wait
  t2=$EPOCHREALTIME
  sum=$(for i in {1..6}; do gzip -dc $out/p${i}_R1.fastq.gz $out/p${i}_R2.fastq.gz $out/p${i}_s.fastq.gz; done | md5 | cut -c1-8)
  v=$(cpu $out/v.err) b=$(cpu $out/b.err) c=$(cpu $out/c[1-6].err) f=$(cpu $out/f[1-6].err)
  printf '%s\t%s\t%.2f\t%.2f\t%s\t%s\t%s\t%s\t%.1f\t%s\n' $t $r $((t2 - t0)) $((t1 - t0)) $v $b $c $f $(( (v + b + c + f) / (t2 - t0) )) $sum
done; done
