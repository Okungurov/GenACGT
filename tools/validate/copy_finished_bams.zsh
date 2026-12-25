#!/bin/zsh
[ -r "$HOME/.config/genacgt/places.sh" ] && . "$HOME/.config/genacgt/places.sh"   # the person's places (data home, other Macs), outside the repository
# Copies a finished test build's BAM from the kit's folder in ~/1DNA/Kits to the data home and checks the copy (the person's
# wish, 17 Dec 2026: the hash and flagstat are kept, so the internal disk need not hold the BAM). A *-GenACGT-BAM* folder is
# taken when its BAM has not changed for 15 minutes (the build and its checks are over). It only COPIES and VERIFIES (sizes,
# samtools quickcheck); the original is removed by hand afterwards, from the list in verified.txt. rsync is slow on purpose
# (--bwlimit) so a build being measured does not feel it.
# usage: copy_finished_bams.zsh      (stops when ~/Library/Developer/GenACGT/full/janitor.stop exists)
KITS=~/1DNA/Kits; F=~/Library/Developer/GenACGT/full; H=${GENACGT_DATA_HOME:?set it in ~/.config/genacgt/places.sh}; DEST=$H/scratch/full-runs
S=~/Library/Developer/GenACGT/srs-0.1.5/bin/samtools; export DYLD_LIBRARY_PATH=~/Library/Developer/GenACGT/srs-0.1.5/lib
rm -f $F/janitor.stop; touch $F/verified.txt
while [[ ! -e $F/janitor.stop ]]; do
  for d in $KITS/*/*-GenACGT-BAM*(/N); do
    bam=$(ls $d/*.bam 2>/dev/null | head -1); [[ -n $bam ]] || continue
    (( $(date +%s) - $(stat -f %m $bam) > 900 )) || continue
    rel=${d#$KITS/}; grep -q -F -x "$d" $F/verified.txt && continue
    echo "$(date +%H:%M:%S) copying $rel ($(du -sh $d | cut -f1))"
    mkdir -p $DEST/${rel:h}
    rsync -a --bwlimit=80000 $d/ $DEST/$rel/ || { echo "rsync failed: $rel"; continue; }
    ok=1; for f in $d/*(.N); do [[ $(stat -f %z $f) == $(stat -f %z $DEST/$rel/${f:t}) ]] || ok=0; done
    $S quickcheck $DEST/$rel/${bam:t} 2>/dev/null || ok=0
    if [[ $ok == 1 ]]; then echo "$d" >> $F/verified.txt; echo "$(date +%H:%M:%S) verified copy: $DEST/$rel"; else echo "CHECK FAILED: $rel"; fi
  done
  sleep 120
done
