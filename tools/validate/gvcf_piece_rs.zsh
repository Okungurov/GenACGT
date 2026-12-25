#!/bin/zsh
# One piece of the whole-genome gVCF, made the two ways the app can make it, on a real BAM or CRAM (17 December 2026):
#   the C's `bcftools mpileup <args> | bcftools call <args>` and samtools-rs' `bcftools mpileup-call <args> -- <args>`,
# with the app's own arguments (`Pipelines.genomePiece`). The two files are compared by their records (the bcftools command
# and date header lines aside) and by their bytes, and each way is timed (wall, CPU, peak memory), alternating, RUNS times.
#
#   INPUT=<bam or cram> REF=<its FASTA> REGION=chr20:1-20000000 [RUNS=3] [PARALLEL=1] OUT=<work folder> \
#   GENACGT_BIN_DIR=<bin of the C tools, with samtools-rs/bin beside it> zsh tools/validate/gvcf_piece_rs.zsh
# PARALLEL=n runs n copies of the piece at once (different parts of REGION: not used; the same piece n times, as the app's
# pieces compete for the same cores). Exit 0 when the records are the same.
set -uo pipefail
bin=${GENACGT_BIN_DIR:?}; rsbin=${bin:A:h}/samtools-rs/bin
input=${INPUT:?}; ref=${REF:?}; region=${REGION:?}; out=${OUT:?}; runs=${RUNS:-3}; par=${PARALLEL:-1}
B=$bin/bcftools; R=$rsbin/bcftools
# As the app runs it (PR 28: SAMTOOLS_RS_ACCEL=all, NEON BAQ and the gVCF fast path, same output); SAMTOOLS_RS_ACCEL= for the plain code.
export SAMTOOLS_RS_ACCEL=${SAMTOOLS_RS_ACCEL-all}; echo "samtools-rs with SAMTOOLS_RS_ACCEL=${SAMTOOLS_RS_ACCEL:-(unset)}"
mkdir -p $out; cd $out
[[ -x $R ]] || { echo "no samtools-rs bcftools at $R"; exit 2; }
printf '*\t%s\tS\n' $input > rg.txt
printf '*\t*\t*\tM\t2\n*\t*\t*\tF\t2\nchrX\t1\t156040895\tM\t1\nchrY\t1\t57227415\tM\t1\nchrM\t1\t16569\tM\t1\n' > ploidy.txt
printf 'S\tM\n' > samples.txt
mp=(-f $ref -r $region -G rg.txt -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP -Ou $input)
call=(-m --gvcf 1,4,10 --ploidy-file ploidy.txt -S samples.txt -Oz)
# The same arguments as one shell-quoted string, for the C's two-process pipe run by sh.
mpq=${(j: :)${(@q)mp}}; callq=${(j: :)${(@q)call}}

# run <way> <n> <k>: one copy of the piece into <way>.<n>.<k>.vcf.gz; its time goes to a file.
run_one() {
  local way=$1 n=$2 k=$3 f=$out/$1.$2.$3.vcf.gz
  if [[ $way == c ]]; then
    /usr/bin/time -l -o $f.time sh -c "'$B' mpileup $mpq | '$B' call $callq -o '$f'" 2>$f.err
  else
    /usr/bin/time -l -o $f.time "$R" mpileup-call "${mp[@]}" -- "${call[@]}" -o $f 2>$f.err
  fi
}
declare -A wall cpu
echo "piece $region of $(basename $input), $par at a time, $runs run(s) each way, alternating"
for n in {1..$runs}; do
  for way in c rs; do
    start=$(perl -MTime::HiRes=time -e 'printf "%.2f", time')
    for k in {1..$par}; do run_one $way $n $k & done; wait
    end=$(perl -MTime::HiRes=time -e 'printf "%.2f", time')
    w=$(printf '%.1f' $(( end - start )))
    # /usr/bin/time -l prints "<real> real <user> user <sys> sys" on its first line.
    u=0; s=0
    for k in {1..$par}; do
      read r uu ss <<<"$(awk 'NR==1{print $1, $3, $5}' $out/$way.$n.$k.vcf.gz.time)"
      u=$(( u + uu )); s=$(( s + ss ))
    done
    peak=$(awk '/maximum resident set size/{print $1; exit}' $out/$way.$n.1.vcf.gz.time)
    printf '  run %d %-2s wall %6ss   cpu %7.1fs (user %.1f + sys %.1f)   peak memory %d MB\n' $n $way $w $(( u + s )) $u $s $(( peak / 1048576 ))
    wall[$way]+="$w "; cpu[$way]+="$(( u + s )) "
  done
done

norm() { gzip -dc $1 | grep -vE '^##(bcftools|fileDate|source)' | md5; }
a=$out/c.1.1.vcf.gz; b=$out/rs.1.1.vcf.gz
echo
echo "records in C's file: $(gzip -dc $a | grep -vc '^#'), in samtools-rs': $(gzip -dc $b | grep -vc '^#')"
same=1
[[ $(norm $a) == $(norm $b) ]] && echo "RECORDS: the same (header lines of the bcftools command and date aside)" || { echo "RECORDS: DIFFERENT"; same=0; }
# Every line, the bcftools command's output name and date aside (the output files are named c.… and rs.…, a byte longer).
full() { gzip -dc $1 | sed -E 's/ -o [^;]*//; s/; Date=.*//' | md5; }
[[ $(full $a) == $(full $b) ]] && echo "TEXT   : every line the same, the output's name and the date in the command line aside" || { echo "TEXT   : DIFFERENT somewhere in the header"; same=0; }
cmp -s $a $b && echo "BYTES  : identical" || echo "BYTES  : differ ($(stat -f %z $a) against $(stat -f %z $b)), as the output names do"
# every copy of the same way agrees with the first (no run-to-run drift)
for f in $out/c.*.vcf.gz $out/rs.*.vcf.gz; do [[ $(norm $f) == $(norm $a) ]] || { echo "DRIFT: $f differs from the first run"; same=0; }; done
for way in c rs; do
  m=$(echo ${=wall[$way]} | tr ' ' '\n' | sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}')
  c=$(echo ${=cpu[$way]} | tr ' ' '\n' | sort -n | awk '{a[NR]=$1} END{printf "%.1f", a[int((NR+1)/2)]}')
  echo "median $way: wall ${m}s, cpu ${c}s"
done
exit $(( 1 - same ))
