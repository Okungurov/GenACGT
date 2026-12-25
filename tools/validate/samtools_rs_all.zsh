#!/bin/zsh
# Every samtools and bcftools command GenACGT runs, with the app's own arguments, once with the bundled C tools and once
# with samtools-rs, on real reads; the outputs compared by content (@PG lines and the bcftools command/date header lines
# aside) and each way timed. Since 0.1.6 (17 December 2026) it has what 0.1.5 lacked and the app uses: CRAM output, samtools
# mpileup and coverage, bcftools convert --gvcf2vcf: all of them are checked here now.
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

# Fix Pair's inputs (17 December 2026, found by George Gaál's side: the first version fed it R1 and R2 made by `fastq -1 -2`, whose
# names carry no /1 or /2, so `import -i` saw every read as unpaired and both ways wrote empty R1 and R2: "same", and nothing
# checked). `fastq -N` always adds /1 and /2, as a lab's FASTQ names its mates; R1 and R2 are joined, so the mates lie far apart.
if [[ ! -f $in/F1.fq.gz ]]; then
  $S collate -u -O -@ $T $in/sub.bam $in/c | $S fastq -N -F 0x900 -@ $T -c 6 -1 $in/F1.fq.gz -2 $in/F2.fq.gz -0 /dev/null -s /dev/null -
fi

# Normal forms: what is compared.
norm() {   # file
  case $1 in
    *.bam) $S view -h --no-PG $1 | grep -v '^@PG' | md5 ;;
    # A CRAM with its reference embedded is read back to text; x.bytes.cram (written without threads, where samtools-rs writes
    # samtools' own bytes) is compared as bytes.
    *.bytes.cram) md5 -q $1 ;;
    *.cram) $S view -h --no-PG $1 | grep -v '^@PG' | md5 ;;
    *.vcf.gz|*.gz) gzip -dc $1 | grep -vE '^##(bcftools|fileDate|source)' | md5 ;;
    *.vcf) grep -vE '^##(bcftools|fileDate|source)' $1 | md5 ;;
    *.tbi|*.csi) gzip -dc $1 | md5 ;;
    # An index holds offsets into its own file's compressed bytes, which differ when the compressor does (the port's BAM has
    # the same records in other bytes: 80,447,404 against 80,447,415 on a 3 Mb piece): compared by what it says per contig.
    *.bai) $S idxstats ${1%.bai} 2>/dev/null | md5 ;;
    # markdup's statistics begin with the command line, which names the program's own folder.
    *stats.txt) grep -v '^COMMAND:' $1 | md5 ;;
    *) md5 -q $1 ;;
  esac
}

awk '{print $1"\t"$2"\t"$2}' $in/spans.tsv > $in/spans3.tsv   # as the app's regionLines write them: every line names its end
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
  # What both ways wrote empty proves nothing (a check once passed on two empty R1 and R2): R1.fq.gz, R2.fq.gz, x.bam must hold
  # reads in the C way's output, else the check fails.
  for f in $outs; do
    local n=-1
    case $f in
      R1.fq.gz|R2.fq.gz) n=$(( $(gzip -dc $out/c/$name/$f | wc -l) / 4 )) ;;
      x.bam) n=$($S view -c $out/c/$name/$f 2>/dev/null || echo -1) ;;
      x.cram) n=$($S view -c $out/c/$name/$f 2>/dev/null || echo -1) ;;
    esac
    (( n == 0 )) && { same=0; echo "    EMPTY: $f holds no reads, so this check says nothing"; }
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
check fixpair R1.fq.gz R2.fq.gz -- 'cat '$in/F1.fq.gz' '$in/F2.fq.gz' | gzip -dc | @S@ import -u -i -s - | @S@ collate -u -O - @O@/c | @S@ fastq -n -F 0x900 -c 6 -1 @O@/R1.fq.gz -2 @O@/R2.fq.gz -0 /dev/null -s /dev/null -'
check fixmate-sort-markdup x.bam x.bam.bai stats.txt -- '@S@ fixmate -m -u '$in/byname.bam' - | @S@ sort -u -@ '$T' -m 1G -T @O@/s - | @S@ markdup -@ '$T' --write-index -f @O@/stats.txt -T @O@/m - @O@/x.bam##idx##@O@/x.bam.bai'
check sort-l1 x.bam -- '@S@ fixmate -m -u '$in/byname.bam' - | @S@ sort -@ '$T' -m 1G -l 1 -T @O@/s -o @O@/x.bam -'
check merge-markdup x.bam x.bam.bai stats.txt -- '@S@ merge -u -@ '$T' -c -p -o - '$in/half1.bam' '$in/half2.bam' | @S@ markdup -@ '$T' --write-index -f @O@/stats.txt -T @O@/m - @O@/x.bam##idx##@O@/x.bam.bai'
# -c -p as the app merges an alignment's parts: without them two inputs that share a read group make merge add a random suffix to its ID,
# different at every run, the C's too.
check merge-index x.bam x.bam.bai -- '@S@ merge -@ '$T' -c -p --write-index -o @O@/x.bam##idx##@O@/x.bam.bai '$in/half1.bam' '$in/half2.bam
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

check cram-output x.cram -- '@S@ view -@ 8 -O cram,version=3.1 -T '$ref' --output-fmt-option embed_ref=1 -o @O@/x.cram '$in/half1.bam
# Written by a name relative to its folder: a CRAM carries the output's name as given (and the reference's path in @SQ UR), so
# two absolute paths differ in 9 bytes even with the C tools alone (19 December 2026, George's explanation, checked here).
# --no-PG: the @PG line holds the program's own path (bin/samtools against samtools-rs/bin/samtools), which shifted every byte.
check cram-output-bytes x.bytes.cram -- 'cd @O@ && @S@ view --no-PG -@ 0 -O cram,version=3.1 -T '$ref' --output-fmt-option embed_ref=1 -o x.bytes.cram '$in/half1.bam
check mpileup-mixture -- '@S@ mpileup -A -Q 20 -q 30 -f '$ref' -r chr20:30000000-30200000 '$in/sub.bam
check mpileup-y -- '@S@ mpileup -A -q 1 -Q 20 -f '$ref' -r chrY:15000000-15300000 '$in/sub.bam
check coverage -- '@S@ coverage --reference '$ref' -r chr20 '$in/sub.bam
check coverage-chrm -- '@S@ coverage -r chrM '$in/sub.bam

echo "== bcftools"
check health-calls x.vcf -- '@B@ mpileup -f '$ref' -R '$in/sites.tsv' -a FORMAT/AD,FORMAT/DP -q 20 -Q 20 -d 500 -Ou '$in/sub.bam' | @B@ call -m -Ov > @O@/x.vcf'
check alphamissense-calls x.vcf -- '@B@ mpileup -f '$ref' -R '$in/sites.tsv' -a FORMAT/AD,FORMAT/DP -q 20 -Q 20 -d 500 -G '$in/rg.txt' -Ou '$in/sub.bam' | @B@ call -mv -V indels --ploidy-file '$in/ploidy.txt' -S '$in/samples.txt' -Ov -o @O@/x.vcf'
check health-filter x.vcf -- '@B@ filter -S . -e "FMT/DP<10" -Ov -o @O@/x.vcf '$in/g1.vcf.gz
check gvcf-variants x.vcf.gz x.vcf.gz.tbi -- '@B@ view -e "ALT=\"<*>\"" -Ou '$in/g1.vcf.gz' | @B@ view -a -v snps,indels,mnps,other -Oz -o @O@/x.vcf.gz && @B@ index -f -t @O@/x.vcf.gz'
check concat-index x.vcf.gz x.vcf.gz.tbi -- '@B@ concat --naive -f '$in/pieces.txt' -Oz -o @O@/x.vcf.gz && @B@ index -f -t @O@/x.vcf.gz && @B@ index -n @O@/x.vcf.gz'
check query -- '@B@ query -f "%CHROM\t%POS\t%REF\t%ALT\t[%GT]\t[%DP]\n" '$in/g1.vcf.gz
check view-T x.vcf -- '@B@ view -T '$in/spans.tsv' -Ov '$in/g1.vcf.gz' > @O@/x.vcf'
check view-R x.vcf -- '@B@ index -f -t '$in/g1.vcf.gz' 2>/dev/null; @B@ view -R '$in/spans.tsv' -Ov '$in/g1.vcf.gz' > @O@/x.vcf'
check gvcf2vcf -- '@B@ view -R '$in/spans3.tsv' -Ou '$in/g1.vcf.gz' | @B@ convert --gvcf2vcf -f '$ref' -Ou | @B@ view -T '$in/spans3.tsv' -Ou | @B@ query -f "%CHROM\t%POS\t%REF\t%ALT\t[%GT]\t[%DP]\n"'
check mt-calls x.vcf -- '@B@ mpileup -B -C 50 -d 10000 -q 20 -Q 20 -a FORMAT/AD -f '$ref' -r chrM -Ou '$in/sub.bam' | @B@ call -m --ploidy 1 -Ov > @O@/x.vcf'
check gvcf-piece-cram x.vcf.gz -- '@B@ mpileup -f '$ref' -r chr21:20000001-40000000 -G '$in/rgcram.txt' -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP -Ou '$cram' | @B@ call -m --gvcf 1,4,10 --ploidy-file '$in/ploidy.txt' -S '$in/samples.txt' -Oz -o @O@/x.vcf.gz'

# Found missing by the 21 December 2026 inventory of every call in the app (they fail on 0.1.8; the app runs them on the C
# tools meanwhile, `SamtoolsRS.runnable`): the mtDNA's consensus and the mixed sample's Y reads over a BED.
[[ -s $in/mt.vcf.gz ]] || { $B mpileup -B -C 50 -d 10000 -q 20 -Q 20 -a FORMAT/AD -f $ref -r chrM -Ou $in/sub.bam 2>/dev/null \
  | $B call -m --ploidy 1 -v -Oz -o $in/mt.vcf.gz 2>/dev/null && $B index -f $in/mt.vcf.gz; $S faidx $ref chrM > $in/mtref.fa; }
[[ -s $in/ysites.bed ]] || $S view -q 20 $in/sub.bam chrY:15000000-15300000 | awk 'NR%40==1{print "chrY\t"$4-1"\t"$4}' | sort -k2,2n -u > $in/ysites.bed
check mt-consensus x.fa -- '@B@ consensus -f '$in/mtref.fa' -o @O@/x.fa '$in/mt.vcf.gz
check ysplit-view -- '@S@ view -q 1 -M -L '$in/ysites.bed' '$in/sub.bam' chrY'
# A contig cut out of a CRAM without decoding it (0.2.2, 22 December 2026, asked of George Gaal for T2T: the haplogroups' chrY and
# chrM from the build's CRAM), compared as bytes; the last one's two end containers are decoded and written again.
[[ -s $in/sub.cram.crai ]] || { $S view -@ $T -O cram,version=3.1 -T $ref --output-fmt-option embed_ref=1 -o $in/sub.cram $in/sub.bam && $S index $in/sub.cram; }
check cat-cram-chry x.bytes.cram -- '@S@ cat --no-PG -r chrY -o @O@/x.bytes.cram '$in/sub.cram
check cat-cram-chrm x.bytes.cram -- '@S@ cat --no-PG -r chrM -o @O@/x.bytes.cram '$in/sub.cram
check cat-cram-range x.bytes.cram -- 'REF_PATH= @S@ cat --no-PG -r chrX:5200000-5600000 -o @O@/x.bytes.cram '$in/sub.cram
check cat-cram-lab x.cram -- '@S@ cat -r chr21 -o @O@/x.cram '$cram
exit $differ
