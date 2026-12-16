#!/bin/zsh
# Every samtools and bcftools command GenACGT runs, with the app's own arguments, once with the bundled C tools and once
# with samtools-rs, on real reads; the outputs compared by content (@PG lines and the bcftools command/date header lines
# aside) and each way timed. Commands samtools-rs does not have (samtools mpileup and coverage, bcftools convert, CRAM
# output) are not run.
#
#   BAM=<a sorted, indexed GRCh38 BAM> CRAM=<a GRCh38 CRAM> REF=<its FASTA> OUT=<work folder> \
#   GENACGT_BIN_DIR=<bin with samtools-rs beside it> tools/validate/samtools_rs_all.zsh
# Prints one line per check: same/DIFFERENT, C seconds, samtools-rs seconds. Exit 0 when all are the same.
set -uo pipefail
bin=${GENACGT_BIN_DIR:?}; rsbin=${bin:A:h}/samtools-rs/bin
bam=${BAM:?}; cram=${CRAM:?}; ref=${REF:?}; out=${OUT:?}
regions=(${=REGIONS:-chr20 chrX chrY chrM})
T=8
mkdir -p $out/in; cd $out
S=$bin/samtools; B=$bin/bcftools

# Inputs, made once with the C tools.
in=$out/in
if [[ ! -f $in/sub.bam.bai ]]; then
  echo "making inputs from $bam (${regions[*]})"
  $S view -b -@ $T -o $in/sub.bam $bam $regions && $S index -@ $T $in/sub.bam
  # As an aligner hands reads on: grouped by name, unsorted, with no duplicate flags.
  $S view -u -@ $T -F 0x900 $in/sub.bam | $S collate -u -O -@ $T - $in/c | $S view -b -1 -o $in/byname.bam -
  $S collate -u -O -@ $T $in/sub.bam $in/c | $S fastq -n -F 0x900 -@ $T -c 6 -1 $in/R1.fq.gz -2 $in/R2.fq.gz -0 /dev/null -s /dev/null -
  $S view -h $in/sub.bam | grep '^@' > $in/header.sam
  # Halves by name for merge and cat (two lanes).
  $S view -b -@ $T -e 'qname=~"[0-4]$"' -o $in/half1.bam $in/sub.bam
  $S view -b -@ $T -e 'qname!~"[0-4]$"' -o $in/half2.bam $in/sub.bam
  $S view -b -@ $T -o $in/cram20.bam -T $ref $cram chr20 && $S index $in/cram20.bam
  # Sites as ClinVar's and AlphaMissense's pieces give them: every 200th variable position on chr20.
  $B mpileup -f $ref -r chr20:30000000-31000000 -Ou $in/sub.bam 2>/dev/null | $B call -mv -Ov 2>/dev/null | grep -v '^#' | awk 'NR%2==1{print $1"\t"$2}' > $in/sites.tsv
  awk 'BEGIN{for(i=0;i<5000;i++) print "chr20\t"(10000000+i*2000)}' >> $in/sites.tsv; sort -k1,1 -k2,2n -u $in/sites.tsv -o $in/sites.tsv
  printf '*\t%s\tS\n' $in/sub.bam > $in/rg.txt
  printf '*\t%s\tS\n' $cram > $in/rgcram.txt
  printf '*\t*\t*\tM\t2\n*\t*\t*\tF\t2\nchrX\t1\t156040895\tM\t1\nchrY\t1\t57227415\tM\t1\nchrM\t1\t16569\tM\t1\n' > $in/ploidy.txt
  printf 'S\tM\n' > $in/samples.txt
  # A gVCF piece pair for view, concat, index.
  $B mpileup -f $ref -r chr20:1-5000000 -G $in/rg.txt -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP -Ou $in/sub.bam 2>/dev/null \
    | $B call -m --gvcf 1,4,10 --ploidy-file $in/ploidy.txt -S $in/samples.txt -Oz -o $in/g1.vcf.gz 2>/dev/null
  $B mpileup -f $ref -r chr20:5000001-10000000 -G $in/rg.txt -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP -Ou $in/sub.bam 2>/dev/null \
    | $B call -m --gvcf 1,4,10 --ploidy-file $in/ploidy.txt -S $in/samples.txt -Oz -o $in/g2.vcf.gz 2>/dev/null
  printf '%s\n%s\n' $in/g1.vcf.gz $in/g2.vcf.gz > $in/pieces.txt
  awk 'NR%3==0' $in/sites.tsv > $in/spans.tsv
fi

# Normal forms: what is compared.
norm() {   # file
  case $1 in
    *.bam) $S view -h --no-PG $1 | grep -v '^@PG' | md5 ;;
    *.vcf.gz|*.gz) gzip -dc $1 | grep -vE '^##(bcftools|fileDate|source)' | md5 ;;
    *.vcf) grep -vE '^##(bcftools|fileDate|source)' $1 | md5 ;;
    *.tbi|*.csi) gzip -dc $1 | md5 ;;
    *) md5 -q $1 ;;
  esac
}

differ=0
# check NAME OUTPUTS... -- COMMAND (with @S@ and @B@ for samtools and bcftools, @O@ for the way's folder)
check() {
  local name=$1; shift
  if [[ -n ${ONLY:-} && " $ONLY " != *" $name "* ]]; then return; fi
  local outs=(); while [[ $1 != -- ]]; do outs+=$1; shift; done; shift
  local cmd="$*" secs=() way
  for way in c rs; do
    local s=$S b=$B; [[ $way == rs ]] && { s=$rsbin/samtools; b=$rsbin/bcftools; }
    local o=$out/$way/$name; rm -rf $o; mkdir -p $o
    local line=${cmd//@S@/$s}; line=${line//@B@/$b}; line=${line//@O@/$o}
    local t0=$(perl -MTime::HiRes=time -e 'printf "%.2f", time')
    ( cd $o && eval "$line" ) > $o/stdout 2> $o/stderr; local rc=$?
    local t1=$(perl -MTime::HiRes=time -e 'printf "%.2f", time')
    secs+=$(printf '%.1f' $(( t1 - t0 ))); echo $rc > $o/rc
  done
  local same=1 f
  for f in rc stdout $outs; do
    [[ $(norm $out/c/$name/$f) == $(norm $out/rs/$name/$f) ]] || { same=0; echo "    differs: $f"; }
  done
  (( same )) || differ=1
  printf '%-9s %-44s C %6ss   rs %6ss\n' $([[ $same == 1 ]] && echo same || echo DIFFERENT) $name ${secs[1]} ${secs[2]}
}

echo "== samtools"
check quickcheck -- '@S@ quickcheck -v '$in/sub.bam
check idxstats -- '@S@ idxstats '$in/sub.bam
check flagstat -- '@S@ flagstat -@ '$T' '$in/sub.bam
check index x.bai -- '@S@ index -@ '$T' -o @O@/x.bai '$in/sub.bam
check faidx -- '@S@ faidx '$ref' chr20:1000000-1100000 chrM'
check collate-fastq R1.fq.gz R2.fq.gz S.fq.gz -- '@S@ collate -u -O -@ '$T' '$in/sub.bam' @O@/c | @S@ fastq -n -F 0x900 -@ '$T' -c 6 -1 @O@/R1.fq.gz -2 @O@/R2.fq.gz -0 /dev/null -s @O@/S.fq.gz -'
check view-e-collate-fastq R1.fq.gz R2.fq.gz -- '@S@ view -u -@ 4 -e "((pos < mpos) * pos + (pos >= mpos) * mpos) % 100 < 25" '$in/sub.bam' | @S@ collate -u -O -@ 4 -n 64 - @O@/c | @S@ fastq -n -F 0x900 -@ 2 -c 6 -1 @O@/R1.fq.gz -2 @O@/R2.fq.gz -0 /dev/null -s /dev/null -'
check import-pair x.bam -- '@S@ import -@ '$T' -1 '$in/R1.fq.gz' -2 '$in/R2.fq.gz' -o @O@/x.bam'
check fixpair R1.fq.gz R2.fq.gz -- 'cat '$in/R1.fq.gz' '$in/R2.fq.gz' | gzip -dc | @S@ import -u -i -s - | @S@ collate -u -O - @O@/c | @S@ fastq -n -F 0x900 -c 6 -1 @O@/R1.fq.gz -2 @O@/R2.fq.gz -0 /dev/null -s /dev/null -'
check fixmate-sort-markdup x.bam x.bam.bai stats.txt -- '@S@ fixmate -m -u '$in/byname.bam' - | @S@ sort -u -@ '$T' -m 1G -T @O@/s - | @S@ markdup -@ '$T' --write-index -f @O@/stats.txt -T @O@/m - @O@/x.bam##idx##@O@/x.bam.bai'
check sort-l1 x.bam -- '@S@ fixmate -m -u '$in/byname.bam' - | @S@ sort -@ '$T' -m 1G -l 1 -T @O@/s -o @O@/x.bam -'
check merge-markdup x.bam x.bam.bai stats.txt -- '@S@ merge -u -@ '$T' -c -p -o - '$in/half1.bam' '$in/half2.bam' | @S@ markdup -@ '$T' --write-index -f @O@/stats.txt -T @O@/m - @O@/x.bam##idx##@O@/x.bam.bai'
check merge-index x.bam x.bam.bai -- '@S@ merge -@ '$T' --write-index -o @O@/x.bam##idx##@O@/x.bam.bai '$in/half1.bam' '$in/half2.bam
check cat x.bam -- '@S@ cat -o @O@/x.bam '$in/half1.bam' '$in/half2.bam
check reheader x.bam -- '@S@ reheader --no-PG '$in/header.sam' '$in/half1.bam' > @O@/x.bam'
check view-b1 x.bam -- '@S@ view -b -1 -o @O@/x.bam '$in/half1.bam
check view-write-index x.bam x.bam.bai -- '@S@ view -b -@ '$T' --write-index -o @O@/x.bam##idx##@O@/x.bam.bai '$in/half1.bam

echo "== CRAM input"
check cram-quickcheck -- '@S@ quickcheck -v '$cram
check cram-idxstats -- '@S@ idxstats '$cram
check cram-view-region x.bam -- '@S@ view -b -@ '$T' -T '$ref' -o @O@/x.bam '$cram' chr21'
check cram-flagstat-chr21 -- '@S@ view -u -T '$ref' '$cram' chr21 | @S@ flagstat -@ '$T' -'
check cram-collate-fastq R1.fq.gz R2.fq.gz -- '@S@ view -u -@ 4 -T '$ref' '$cram' chr21 | @S@ collate -u -O -@ '$T' - @O@/c | @S@ fastq -n -F 0x900 -@ '$T' -c 6 -1 @O@/R1.fq.gz -2 @O@/R2.fq.gz -0 /dev/null -s /dev/null -'

echo "== bcftools"
check health-calls x.vcf -- '@B@ mpileup -f '$ref' -R '$in/sites.tsv' -a FORMAT/AD,FORMAT/DP -q 20 -Q 20 -d 500 -Ou '$in/sub.bam' | @B@ call -m -Ov > @O@/x.vcf'
check alphamissense-calls x.vcf -- '@B@ mpileup -f '$ref' -R '$in/sites.tsv' -a FORMAT/AD,FORMAT/DP -q 20 -Q 20 -d 500 -G '$in/rg.txt' -Ou '$in/sub.bam' | @B@ call -mv -V indels --ploidy-file '$in/ploidy.txt' -S '$in/samples.txt' -Ov -o @O@/x.vcf'
check health-filter x.vcf -- '@B@ filter -S . -e "FMT/DP<10" -Ov -o @O@/x.vcf '$in/g1.vcf.gz
check gvcf-variants x.vcf.gz x.vcf.gz.tbi -- '@B@ view -e "ALT=\"<*>\"" -Ou '$in/g1.vcf.gz' | @B@ view -a -v snps,indels,mnps,other -Oz -o @O@/x.vcf.gz && @B@ index -f -t @O@/x.vcf.gz'
check concat-index x.vcf.gz x.vcf.gz.tbi -- '@B@ concat --naive -f '$in/pieces.txt' -Oz -o @O@/x.vcf.gz && @B@ index -f -t @O@/x.vcf.gz && @B@ index -n @O@/x.vcf.gz'
check query -- '@B@ query -f "%CHROM\t%POS\t%REF\t%ALT\t[%GT]\t[%DP]\n" '$in/g1.vcf.gz
check view-T x.vcf -- '@B@ view -T '$in/spans.tsv' -Ov '$in/g1.vcf.gz' > @O@/x.vcf'
check view-R x.vcf -- '@B@ index -f -t '$in/g1.vcf.gz' 2>/dev/null; @B@ view -R '$in/spans.tsv' -Ov '$in/g1.vcf.gz' > @O@/x.vcf'
check mt-calls x.vcf -- '@B@ mpileup -B -C 50 -d 10000 -q 20 -Q 20 -a FORMAT/AD -f '$ref' -r chrM -Ou '$in/sub.bam' | @B@ call -m --ploidy 1 -Ov > @O@/x.vcf'
check gvcf-piece-cram x.vcf.gz -- '@B@ mpileup -f '$ref' -r chr21:20000001-40000000 -G '$in/rgcram.txt' -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP -Ou '$cram' | @B@ call -m --gvcf 1,4,10 --ploidy-file '$in/ploidy.txt' -S '$in/samples.txt' -Oz -o @O@/x.vcf.gz'
exit $differ
