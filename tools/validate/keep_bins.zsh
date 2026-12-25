#!/bin/zsh
# Keeps the bins of a running whole build as they are when its aligning ends (a clone: APFS copies no bytes), for the bench of the sort step alone
# (Tests/GenACGTKitTests/SortStepBench.swift). The build goes on untouched; the space of the kept bins stays taken until the clone is removed.
# The step first joins the units' headers (hdr.bam, or hdr_m5.bam for one unit), and a bin goes only after its piece was packed and read back, so a
# clone made within seconds of that header is whole.
#
#   zsh tools/validate/keep_bins.zsh <Temp folder of the build, or the folder they lie in> <folder to keep them in>
set -uo pipefail; setopt null_glob
temp=${1:?the folder with genacgt-*/bins} keep=${2:?the folder to keep the bins in}
[[ -e $keep/bins ]] && { print -u2 "$keep/bins is there already"; exit 1; }
mkdir -p $keep
print "$(date '+%d %b %T') waiting for a build's sort step in $temp"
while :; do
  for h in $temp/bins/hdr{,_m5}.bam(N) $temp/genacgt-*/bins/hdr{,_m5}.bam(N); do   # (N): a name without a wildcard is no glob
    bins=${h:h}
    before=$(ls $bins | grep -c '\.bin$')
    cp -cR $bins $keep/bins || exit 1
    print "$(date '+%d %b %T') kept $(ls $keep/bins | grep -c '\.bin$') of $before bins, $(du -sh $keep/bins | cut -f1)"
    print -r -- "$bins" > $keep/from.txt
    exit 0
  done
  sleep 0.3
done
