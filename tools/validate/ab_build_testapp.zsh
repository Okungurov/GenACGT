#!/bin/zsh
# A/B build on Pepe in a TEST copy of GenACGT (APP_STORE: its own database, the real one is never touched).
# Data: tools/data.sh seqcom-100M-pairs (the session is named by that folder). Variant 1: samtools-rs' minibwa (GENACGT_MINIBWA_RS=1); variant 2: minibwa's own (0). Same 100M-pair Sequencing.com subset as the M1.
here=${0:A:h}; A=~/Library/Developer/GenACGT/ab-build; K=$($here/../data.sh path seqcom-100M-pairs); name=${K:t}; STORE=$A/store/test.sqlite; OUT=$A/out
mkdir -p $A/store $OUT
q(){ sqlite3 -readonly "$STORE" "$1"; }
launch(){  # $1 = 1 or 0 for the port
  for pid in $(pgrep -x GenACGT); do ps -wwwE -p $pid 2>/dev/null | grep -q "GENACGT_DATABASE=$STORE" && kill $pid; done; sleep 5
  # The real GenACGT must not be running: a folder or an address could reach it instead of the test copy.
  for pid in $(pgrep -x GenACGT); do ps -wwwE -p $pid | grep -q "GENACGT_DATABASE=$STORE" || { echo "the real GenACGT is running (pid $pid): stop"; exit 1; }; done
  open -n -a /Applications/GenACGT.app --env GENACGT_DATABASE=$STORE --env GENACGT_MINIBWA_RS=$1 --env GENACGT_SAMTOOLS_RS=1 "$K" \
       --args -automation.addresses YES
  sleep 45
  [[ "$(q "select count(*) from sessions where name='$name'")" == 1 ]] || { echo "no test session in the test store: stop"; exit 1; }
}
waitrun(){ sleep 60; while [[ -n "$(q "select id from runs where status='running'")" ]]; do sleep 30; done; sleep 60; }
run(){  # $1 = port (1/0), $2 = name of the variant
  launch $1
  open "genacgt://build?session=$name&target=grch38"
  waitrun
  q "select title,status,datetime(started_at+978307200,'unixepoch','localtime'),datetime(finished_at+978307200,'unixepoch','localtime'),round(finished_at-started_at) from runs order by started_at desc limit 1" > $OUT/$2.run.txt
  mkdir -p $OUT/$2; for f in $(find $K -name "*GRCh38*.bam" -o -name "*GRCh38*.bam.bai"); do mv "$f" $OUT/$2/; done
}
run 1 port
run 0 c
S=~/Library/Developer/GenACGT/srs-0.1.5/bin/samtools; export DYLD_LIBRARY_PATH=~/Library/Developer/GenACGT/srs-0.1.5/lib
for w in port c; do b=$(ls $OUT/$w/*.bam | head -1); $S flagstat -@8 $b > $OUT/$w.flagstat; $S view -@8 $b | md5 > $OUT/$w.records.md5; done
for pid in $(pgrep -x GenACGT); do ps -wwwE -p $pid | grep -q "GENACGT_DATABASE=$STORE" && kill $pid; done; sleep 5; open -a /Applications/GenACGT.app
echo done > $OUT/DONE
