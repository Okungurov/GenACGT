#!/bin/bash
# Bins sort step at P bins at a time, each marking its own duplicates (sort | markdup) as the app does since 111656f; the last tool only packs and indexes; the same total memory (9840 MB) shared.
W=${WORK:?set WORK to the folder holding b.keep}; S=${SAMTOOLS:-$(ls ~/Library/Caches/com.genacgt.app/tools/launch-*/BundledResources/bin/samtools | tail -1)}; G=${BINS:-/Applications/GenACGT.app/Contents/MacOS/genacgt-bins}
for P in "$@"; do
  rm -rf $W/b $W/out.bam* $W/*.err; cp -c -R $W/b.keep $W/b
  M=$(( 9840 / (P*2) ))
  ( maxswap=0; minlvl=100; while [ ! -f $W/stop ]; do s=$(sysctl -n vm.swapusage | awk '{print $6}' | tr -d M); l=$(sysctl -n kern.memorystatus_level); awk "BEGIN{exit !($s>$maxswap)}" && maxswap=$s; [ $l -lt $minlvl ] && minlvl=$l; sleep 1; done; echo "$maxswap $minlvl" > $W/mem ) & MON=$!
  rm -f $W/stop; cd $W/b
  ks=(); for f in u1_*.bin; do k=${f#u1_}; k=${k%.bin}; ks+=($k); mkfifo s$k.bam; done
  fifos=(); for k in "${ks[@]}"; do fifos+=(s$k.bam); done
  t0=$(date +%s)
  ( $G cat "${fifos[@]}" | $S view -@18 -b --no-PG --write-index -o $W/out.bam - 2>$W/markdup.err ) &
  for k in "${ks[@]}"; do
    while [ $(jobs -rp | wc -l) -gt $((P+1)) ]; do sleep 0.1; done
    ( $G cat --header hdr1.bam u1_$k.bin | $S sort -u -@2 -m ${M}M -T t$k -o - - | $S markdup -u -f m$k.txt -T d$k - - | $G drain s$k.bam --remove u1_$k.bin ) 2>>$W/sorts.err &
  done
  while [ $(jobs -rp | wc -l) -gt 1 ]; do sleep 0.2; done
  t1=$(date +%s); touch $W/stop; wait $MON; cd $W
  md=$($S view -@8 out.bam | md5)
  echo "P=$P m=${M}M time=$((t1-t0))s swapMaxMB=$(cut -d' ' -f1 mem) memLevelMin=$(cut -d' ' -f2 mem) md5=$md $(grep -c . markdup.err) markdup-err-lines"
done
