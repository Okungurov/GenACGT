#!/bin/zsh
# Full GRCh38 builds of several labs' kits on Pepe, one after another, in a TEST copy of GenACGT (GENACGT_DATABASE: its own database, the real app in every other way;
# the real one is never touched, and the real GenACGT must be closed). Port minibwa on (the person's word, 17 Dec 2026).
# Each kit in its own folder in ~/1DNA/Kits as the person keeps them (the lab's files at its root, GenACGT's results beside
# them: <session>-GenACGT-CRAM, the app's own layout), the lab's files linked or, from the NAS, copied there for the run and
# taken away after it. A build writes a CRAM alone since 23 Dec 2026; kit:bam asks for a BAM, as every run before that made.
# The sampler writes CPU, memory, swap and free disk; afterwards flagstat, the records' md5, and samtools' own checksum, which
# is the same for a BAM and a CRAM of the same reads. ADOPT=<kit>:<folder with the lab files>:<kit's folder name> waits for a run already going.
# GENACGT_TARGET=t2t and GENACGT_ENGINE=bwaMem (24 Dec 2026): another reference, another aligner than GRCh38 with minibwa.
# usage: full_runs_pepe.zsh kit1 kit2 ...   (names from the table below)
KITS=${GENACGT_KITS:-~/1DNA/Kits}; F=${GENACGT_FULL_DIR:-~/Library/Developer/GenACGT/full}; STORE=$F/store/test.sqlite; OUT=$F/out
# The samtools that hashes the results: the pinned 0.1.5 build when this Mac has it, else the app's own bundled samtools (22 Dec
# 2026: the M1 has no srs-0.1.5, its port run's flagstat and md5 were lost).
S=~/Library/Developer/GenACGT/srs-0.1.5/bin/samtools; export DYLD_LIBRARY_PATH=~/Library/Developer/GenACGT/srs-0.1.5/lib
[[ -x $S ]] || { S=/Applications/GenACGT.app/Contents/Resources/BundledResources/bin/samtools; unset DYLD_LIBRARY_PATH; }
# Kits are named by lab and coverage only (19 Dec 2026, the person's rule: nothing personal to clean out afterwards): the keys
# below, the kit folders (lab-coverage) and the lab files' names in the test (names[]). Where each kit's files really are is
# private and lives outside the repository: GENACGT_TEST_KITS (default ~/.config/genacgt/test-kits.zsh) sets files[] and names[].
typeset -A files names folder
kits_table=${GENACGT_TEST_KITS:-$HOME/.config/genacgt/test-kits.zsh}
[[ -r $kits_table ]] || { echo "no test-kit table at $kits_table"; exit 1; }
source $kits_table
folder[seqcom]=sequencingcom-27.5x; folder[biocampus]=biocampus-70.6x; folder[wegen]=wegen-25.8x; folder[tellmegen]=tellmegen-38.6x
folder[nebula]=nebula-35.4x; folder[myheritage]=myheritage-wgs; folder[dnk]=dnk-capture; folder[strelka]=strelka-ycapture
# The matrix row each run writes itself (19 Dec 2026, the person's rule: no measurement without where, on what and when):
# lab and kind per kit; coverage is the folder's suffix. Rows go to the private run list (it holds local paths);
# tools/validate/build_matrix.py turns it into data/matrix.csv of genacgt-measurements.
typeset -A labname kindof
labname=(seqcom Sequencing.com biocampus Biocampus wegen WeGene tellmegen tellmeGen nebula Nebula myheritage MyHeritage dnk DNK-Nasledie strelka Genopoisk)
# wegen: until its lab FASTQ is found, the test reads GenACGT's CRAM of WGS Extract's realign (22 Dec 2026): a CRAM source.
kindof=(seqcom fastq biocampus fastq wegen cram tellmegen cram nebula cram myheritage cram dnk fastq strelka bam)
MATRIX_RUNS=${GENACGT_MATRIX_RUNS:-$HOME/.config/genacgt/matrix-runs.tsv}
MAC=$(sysctl -n machdep.cpu.brand_string | sed 's/^Apple //')
APP=${GENACGT_APP:-/Applications/GenACGT.app}   # another copy of the app for a change that is not installed yet (build.sh --stage)
matrix_row(){  # $1 kit key (kit or kit-plain), $2 rs (1 port, 0 C tools), $3 note
  # base: the kit before any mode (-plain, -bam, -gpu, -cmb, -both, -port, -portgpu; 22 Dec 2026: -port rows had no lab)
  # n: the last BUILD's number in run_report.read_log's order (started_at). The CRAM check a build queues after it is a run too:
  # the last run of all was that check, 4-6 min, in every row of 21-23 Dec 2026 (found 23 Dec).
  local base=${1%%-*} gen build port n=$(q "select n from (select row_number() over (order by started_at) n, title from runs) where title like 'Build %' order by n desc limit 1")
  build=${run_build:-$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" $APP/Contents/Info.plist 2>/dev/null)}   # the build the run started on
  # The release that ran: kit:port runs RS_PORT's from a copy of the app's tools, not the app's own (23 Dec 2026: rows said 0.2.2 for 0.2.3).
  port=$(${run_tools:-$APP/Contents/Resources/BundledResources}/samtools-rs/bin/samtools --version 2>/dev/null | sed -n 's/.*(samtools-rs \(.*\)).*/\1/p' | head -1)
  # Since 3891ffa (19 Dec 2026) the port runs every samtools command, not only the gVCF and minibwa map: marked "all".
  if [[ $2 == 1 ]]; then gen="minibwa-rs+samtools-rs(all)+bins (${port:-?})"; else gen="minibwa+samtools+bins"; fi
  [[ -n ${run_gen:-} ]] && gen="$run_gen (${port:-?})"   # kit:gpu / kit:cmb: minibwa from GPU_MINIBWA, the rest the port
  # What the build wrote, as `collect` found it (a run stopped before its end: as asked): "+cram" is a CRAM alone; a row
  # without it made a BAM, as every row before 23 Dec 2026.
  [[ ${made_format:-${run_format:-cram}} == cram ]] && gen=${gen/+bins/+bins+cram}
  # A CRAM's own sum when there is no BAM (23 Dec 2026): it compares with other CRAMs' only, "+cram" in the generation says so.
  local md5=- f; for f in $OUT/$1.records.md5 $OUT/$1.cram.records.md5; do [[ $md5 == - && -s $f ]] && md5=$f; done
  local mon=-; [[ -s $OUT/$1.mon.csv ]] && mon=$OUT/$1.mon.csv
  (( n > 0 )) || return
  print -r -- "$MAC	$STORE	$n	$mon	${labname[$base]:-$base}	${kindof[$base]:-?}	${${folder[$base]:-}##*-}	$gen	$build	yes	$md5	${3:-full_runs_testapp $1${appargs:+ ${(j: :)appargs}}}" >> $MATRIX_RUNS   # with the app's arguments: they name the build's path (streamed or parts)
  echo "matrix row written for $1 (run $n)"
}
mkdir -p $F/store $OUT
# The records' MD5 is taken with the read group named after the kit's folder, as every baseline has it (rg_as.c says why).
RG_AS=$F/rg_as; cc -O2 -o $RG_AS ${0:A:h}/rg_as.c || { echo "rg_as.c did not build: stop"; exit 1; }
# The test cleans up after itself, finished, failed, or stopped (19 Dec 2026, the person's rule: what a test copies from our
# data and what its runs leave in Temp is the test's, removed at once with no asking and no Trash; the person's own files,
# the originals, are never touched). Every path the test makes is written into its ledger, $F/test-files.txt, first.
TEMP_DIR=${GENACGT_TEMP:-$HOME/1DNA/WGS/temp}; LEDGER=$F/test-files.txt
KEPT=${GENACGT_DATA_WORK:-$HOME/Library/Developer/GenACGT/data}/test-kits; typeset -a kept_kits   # see `keep_copy`
temp_before=($TEMP_DIR/genacgt-*(/N))
# The TEST mark (the person's proposal, 19 Dec 2026): every file or folder a test puts down carries the extended attribute
# com.genacgt.test, so whatever is marked is the test's and goes after the run; its inputs come from our data home, so they are
# always there to fetch again. tools/validate/clean_test_files.zsh removes anything still marked (a test that was killed -9).
TEST_TAG="full_runs_testapp $(date '+%Y-%m-%d %H:%M') store $STORE"
mark_test(){ xattr -s -w com.genacgt.test "$TEST_TAG" "$1" 2>/dev/null; }
note_made(){ print -r -- "$1" >> $LEDGER; }
# keep_copy ORIGINAL KEPT: the kept copy is there and is the original's (size and date); made when not, whole or not at all.
keep_copy(){
  [[ -e $1 ]] || { [[ -e $2 ]]; return; }
  [[ -e $2 && "$(stat -f '%z %m' $1)" == "$(stat -f '%z %m' $2)" ]] && return 0
  echo "keeping a copy of ${2:t} ($(du -h $1 | cut -f1)), once"; mkdir -p ${2:h}
  rsync -a $1 $2.part && mv -f $2.part $2
}
clean_up(){
  trap - EXIT INT TERM
  # A run started but not collected (the test was stopped): its row still goes in, as interrupted (build_matrix reads the status).
  [[ -n ${running_key:-} && $running_key != *-cut ]] && matrix_row $running_key $running_rs "full_runs_testapp $running_key, stopped before its end"
  stop_test; pkill -f "sample_load.zsh $OUT" 2>/dev/null; rm -f $OUT/*.mon.csv.run(N)
  for w in $TEMP_DIR/genacgt-*(/N); do (( ${temp_before[(Ie)$w]} )) || { echo "removing the test's work $w"; rm -rf "$w"; }; done
  [[ -n ${KEEP_INPUTS:-} ]] || [[ ! -r $LEDGER ]] || while read -r p; do [[ -e $p ]] && { echo "removing the test's copy ${p:t}"; rm -f "$p"; }; done < $LEDGER
  rm -f $LEDGER
}
trap clean_up EXIT; trap 'exit 130' INT TERM
q(){ sqlite3 -readonly "$STORE" "$1"; }
stop_test(){ for pid in $(pgrep -x GenACGT); do ps -wwwE -p $pid | grep -q "GENACGT_DATABASE=$STORE" && kill $pid; done; sleep 5; }
for pid in $(pgrep -x GenACGT); do ps -wwwE -p $pid | grep -q "GENACGT_DATABASE=$STORE" || { echo "the real GenACGT is running (pid $pid): stop"; exit 1; }; done
collect() {  # $1 kit key, $2 kit folder (where the results are), $3 lab files list, $4 = keep: leave the lab files for a second run
  local kit=$1 K=$2
  sleep 60; rm -f $OUT/$kit.mon.csv.run
  q "select title,status,datetime(started_at,'unixepoch','localtime'),datetime(finished_at,'unixepoch','localtime'),round((finished_at-started_at)/60.0,2) from runs order by (title like 'Build%') desc, started_at desc limit 1" > $OUT/$kit.run.txt   # the build, not the CRAM check queued after it (22 Dec 2026: run.txt held the check)
  # The NEWEST: a second build of a kit lands in the same results folder (found 17 Dec 2026: the plain run's hash was first taken
  # from the experiment's BAM). A build makes a CRAM or, with kit:bam, a BAM: whichever is newer is this run's.
  local ref=${CRAM_REF:-$HOME/1DNA/WGS/ref/${${(M)${GENACGT_TARGET:-}:#t2t}:+chm13v2.0.fa}}; [[ -f $ref ]] || ref=$HOME/1DNA/WGS/ref/GCA_000001405.15_GRCh38_no_alt_analysis_set.fna
  local made=$(find $K \( -path "*GenACGT-BAM*" -name "*.bam" -o -path "*GenACGT-CRAM*" -name "*.cram" \) -print0 | xargs -0 ls -t 2>/dev/null | head -1)
  made_format=; rm -f $OUT/$kit.{records.md5,cram.records.md5,checksum,flagstat}   # an earlier run's must not stand for this one's
  if [[ -n $made ]]; then
    made_format=${made:e}
    print -r -- $made > $OUT/$kit.$made_format.path; stat -f %z $made > $OUT/$kit.$made_format.size
    # A CRAM's decode adds MD and reorders tags: its records' md5 never equals the BAM's, two CRAMs compare with each other
    # (22 Dec 2026), so it has its own name and the matrix's records column stays the BAMs'.
    local md5=$OUT/$kit.records.md5; [[ $made_format == cram ]] && md5=$OUT/$kit.cram.records.md5
    $S flagstat -@8 $made > $OUT/$kit.flagstat   # reads no bases: needs no reference
    $S view -@8 -T $ref $made | $RG_AS ${K:t} | md5 > $md5   # whole records only: a tee into cut -f1-11 made this pass 97 min instead of ~20 (22 Dec 2026)
    # The control that is not ours: order, names, bases, qualities, positions, CIGARs, mates and tags, the same whichever the format.
    $S checksum -a -@8 --input-fmt-option reference=$ref $made | grep -v '^# Checksum' > $OUT/$kit.checksum
    local other=$OUT/${kit%%-*}-bam.checksum; [[ $made_format == bam ]] && other=$OUT/${kit%%-*}.checksum
    [[ -s $other && $other != $OUT/$kit.checksum ]] && { cmp -s $other $OUT/$kit.checksum && echo "same reads as ${other:t:r}" || echo "NOT the same reads as ${other:t:r}"; }
  fi
  cp $F/store/test-support/stepspeeds.json $OUT/$kit.stepspeeds.json 2>/dev/null
  [[ ${4:-} == keep || -n ${KEEP_INPUTS:-} ]] || for d in ${=names[${kit%%-*}]}; do rm -f "$K/$d"; done   # KEEP_INPUTS=1: the lab files are the only copy (the M1's 2TB)   # the lab files linked or copied for the run (the originals stay where they are)
  echo "done $kit $(cat $OUT/$kit.run.txt) ${made:-no BAM or CRAM}"
}
if [[ -n ${ADOPT_INPLACE:-} ]]; then   # a run already going in a kit's own folder (kit, or kit:plain): wait for it, then collect its results
  akit=${ADOPT_INPLACE%%:*}; amode=${ADOPT_INPLACE#*:}; [[ $amode == $ADOPT_INPLACE ]] && amode=exp
  aK=$KITS/${folder[$akit]:-$akit}
  while [[ -n "$(q "select id from runs where status='running'")" ]]; do sleep 30; done
  if [[ $amode == plain ]]; then
    collect $akit-plain $aK "${files[$akit]}"
    for r in $aK/*-GenACGT-*(/N); do   # the plain run's results folder is the one that is neither the experiment's nor already marked
      [[ $r == *-plain || ${r:t} == ${folder[$akit]%%-*}-GenACGT-* ]] || mv $r ${r}-plain
    done
  else collect $akit $aK "${files[$akit]}"; fi
fi
# kit:cut (23 Dec 2026): the app is killed (kill -9) in three places of one build, in the first parts, in the later ones, and
# while the bins are sorted and packed, opened again, and asked for the same build, which has to go on from what was done.
# The result must hold the same records as the kit's whole build (`collect` compares with it when it is there).
# Which way the parts were aligned, asked from the aligners themselves every 20 s while the build runs (23 Dec 2026: the app
# takes this Mac's GPU mode by itself, and leaves it for a part when memory is short): $OUT/<key>.accel, a line per look.
watch_accel(){ while [[ -e $OUT/$1.mon.csv.run ]]; do ps -wwwE -ax -o command= | grep -- '--rs-fixmate' | grep -v grep | grep -o 'SAMTOOLS_RS_ACCEL=[^ ]*' | cut -d= -f2; sleep 20; done > $OUT/$1.accel; }
accel_seen(){ sort $OUT/$1.accel 2>/dev/null | uniq -c | sort -rn | awk '{t+=$1; n[NR]=$2; c[NR]=$1} END{for(i=1;i<=NR;i++) printf "%s%s%s", (i>1?" ":""), n[i], (NR>1?sprintf(" %d%%",100*c[i]/t):"")}'; }
cut_record(){ ls -t $TEMP_DIR/genacgt-*/carry-on.json(N) 2>/dev/null | head -1; }
cut_wait(){  # $1 the least share of the parts done, in percent: waits for it while the build goes; 1 when the build ended first
  local rec units ready
  while true; do
    [[ -n "$(q "select id from runs where status='running'")" ]] || return 1
    rec=$(cut_record); units=$(plutil -extract units raw -o - ${rec:-/dev/null} 2>/dev/null); ready=$(plutil -extract done raw -o - ${rec:-/dev/null} 2>/dev/null)
    [[ -n $units && -n $ready ]] && (( ready > 0 && ready * 100 >= units * $1 )) && { echo "$ready of $units parts done"; return 0; }
    sleep 5
  done
}
cut_three_times(){
  local place share pid left tries
  for place share in first 1 later 60 packing 100; do
    cut_wait $share || { echo "CUT $place: the build ended before it"; return; }
    sleep 45   # into the next part, or into the packing
    for pid in $(pgrep -x GenACGT); do ps -wwwE -p $pid | grep -q "GENACGT_DATABASE=$STORE" && kill -9 $pid; done
    echo "CUT $place $(date +%H:%M:%S)"; sleep 20
    left=$(pgrep -fl 'minibwa|genacgt-bins|samtools' | grep -v pgrep | cut -c1-120)
    [[ -n $left ]] && { echo "still running 20 s after the app was killed:"; echo $left; }
    open_test; sleep 60
    for tries in 1 2 3; do
      open -a $APP "genacgt://build?session=$name&target=${GENACGT_TARGET:-grch38}${GENACGT_ENGINE:+&engine=$GENACGT_ENGINE}&format=$run_format"; sleep 45
      [[ -n "$(q "select id from runs where status='running'")" ]] && break
      echo "the build was not taken up yet (try $tries)"
    done
    echo "GOES ON $(date +%H:%M:%S), $(plutil -extract done raw -o - $(cut_record) 2>/dev/null) parts kept"
  done
}
for arg in "$@"; do   # kit or kit:plain (the same kit again without the experiments: minibwa's own)
  kit=${arg%%:*}; mode=${arg#*:}; [[ $mode == $arg ]] && mode=exp
  rs=1; key=$kit; [[ $mode == plain ]] && { rs=0; key=$kit-plain; }
  # kit:gpu and kit:cmb (21 Dec 2026, George's minibwa on the GPU): the C minibwa at GPU_MINIBWA in a copy of the app's tools
  # (GENACGT_BIN_DIR), the port for everything else; gpu with MB_GPU_EXTD2=1 (the seed extension on the GPU), cmb without.
  mbrs=$rs; extra=(); run_gen=; run_tools=; appargs=(${=GENACGT_APP_ARGS:-})   # extra app arguments for every kit of this test (B5: -build.streamParts YES)
  # kit:bam: a BAM, as with Option held at Build CRAM: the build of every row before 23 December 2026, when a build began to
  # write a CRAM alone (kit:cram, the CRAM written beside the BAM, went with the app's switch for it).
  run_format=cram; [[ $mode == bam ]] && { run_format=bam; key=$kit-bam; }
  [[ $mode == cut ]] && key=$kit-cut
  if [[ $mode == gpu || $mode == cmb || $mode == both ]]; then
    [[ -x ${GPU_MINIBWA:-} ]] || { echo "GPU_MINIBWA is not set: skip $arg"; continue; }
    GB=$F/gpu-bin; rm -rf $GB; cp -R $APP/Contents/Resources/BundledResources $GB; cp $GPU_MINIBWA $GB/bin/minibwa
    # kit:both: mate rescue on the GPU too (MB_GPU=1).
    mbrs=0; key=$kit-$mode; extra=(--env GENACGT_BIN_DIR=$GB --env MB_GPU_EXTD2=$([[ $mode == cmb ]] && echo 0 || echo 1) --env MB_GPU=$([[ $mode == both ]] && echo 1 || echo 0))
    run_gen="minibwa-apple-gpu$([[ $mode == gpu ]] && echo '[extd2]')$([[ $mode == both ]] && echo '[extd2+rescue]')+samtools-rs(all)+bins"
  fi
  # kit:port and kit:portgpu (21 Dec 2026, plan A5): a samtools-rs release at RS_PORT (its folder with bin/) in a copy of the
  # app's tools, the port's minibwa (fused fixmate) for aligning; portgpu with its seed extension on the GPU
  # (GENACGT_MINIBWA_ACCEL, default gpu-extd2), port the same release on the CPU.
  if [[ $mode == port || $mode == portgpu ]]; then
    [[ -x ${RS_PORT:-}/bin/samtools ]] || { echo "RS_PORT is not set: skip $arg"; continue; }
    GB=$F/gpu-bin; rm -rf $GB; cp -R $APP/Contents/Resources/BundledResources $GB; cp $RS_PORT/bin/* $GB/samtools-rs/bin/
    mbrs=1; run_tools=$GB; key=$kit-$mode; extra=(--env GENACGT_BIN_DIR=$GB)
    [[ $mode == portgpu ]] && extra+=(--env GENACGT_MINIBWA_ACCEL=${RS_ACCEL:-gpu-extd2})
    run_gen="minibwa-rs$([[ $mode == portgpu ]] && echo "[${RS_ACCEL:-gpu-extd2}]")+samtools-rs(all)+bins"
  fi
  [[ -n ${files[$kit]} ]] || { echo "unknown kit $kit"; continue; }
  while [[ -e $F/pause ]]; do echo "paused before $arg ($(date +%H:%M)): rm $F/pause to go on"; sleep 120; done   # the person's pause, between kits only: a run being measured is never stopped
  K=$KITS/${folder[$kit]:-$kit}; name=${K:t}; mkdir -p $K
  echo "=== $key in $K $(date)"
  before=($K/*-GenACGT-*(/N))
  # Files on any external disk (the NAS, the 4TB) are copied to the internal disk first: the app takes no symlink as a lab file (tellmeGen through a link started no build, 19 Dec 2026), and the timing then measures the Mac, not a disk or the network; the copy goes after.
  srcs=(${=files[$kit]}); dests=(${=names[$kit]})
  for i in {1..${#srcs}}; do
    f=$srcs[$i]; d=${dests[$i]:-${f:t}}
    # A kept kit (`kept_kits=(nebula)` in the private test-kits.zsh) is copied once into $KEPT and stays there: each run gets an
    # APFS clone of it (at once, no room taken), which goes after the run as any staged file. Copied again only when the
    # original's size or date changed; used as it is while the disk with the original is away.
    if [[ -n ${kept_kits[(re)$kit]:-} && $f == /Volumes/* ]] && keep_copy $f $KEPT/$kit/$d; then
      echo "cloning the kept copy of $d"; note_made $K/$d; rm -f $K/$d; cp -cp $KEPT/$kit/$d $K/$d || echo "clone failed: $d"; mark_test $K/$d
    elif [[ ! -e $f ]]; then echo "missing file $i of $kit"
    elif [[ $f == /Volumes/* ]]; then echo "staging $d ($(du -h "$f" | cut -f1))"; note_made $K/$d; rsync -a "$f" $K/$d || echo "copy failed: $d"; mark_test $K/$d
    else note_made $K/$d; ln -sf "$f" $K/$d; mark_test $K/$d; fi
  done
  stop_test
  open_test(){ open -n -a $APP --env GENACGT_DATABASE=$STORE --env GENACGT_MINIBWA_RS=$mbrs --env GENACGT_SAMTOOLS_RS=$rs $extra --env GENACGT_LIVE_ACTIVITY=1 --env GENACGT_SORTS_AT_ONCE=${GENACGT_SORTS_AT_ONCE:-} --env GENACGT_DECODE_THREADS=${GENACGT_DECODE_THREADS:-} "$K" --args -automation.addresses YES $appargs; }
  open_test
  sleep 60
  [[ "$(q "select count(*) from sessions where name='$name'")" == 1 ]] || { echo "no session $name in the test store: skip"; continue; }
  n0=$(q "select count(*) from runs")
  running_key=$key; running_rs=$rs; run_build=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" $APP/Contents/Info.plist 2>/dev/null)
  zsh ${0:A:h}/sample_load.zsh $OUT/$key.mon.csv &   # its command line names $OUT, so clean_up finds it
  ( sleep 10; watch_accel $key ) &
  # The address starts nothing while the copy is still busy with the kit (its first analysis, an index): asked up to 3 times
  # (20 December 2026: one test was skipped so).
  for try in 1 2 3; do
    open -a $APP "genacgt://build?session=$name&target=${GENACGT_TARGET:-grch38}${GENACGT_ENGINE:+&engine=$GENACGT_ENGINE}&format=$run_format"
    sleep 120
    [[ "$(q "select count(*) from runs")" -gt $n0 ]] && break
    echo "no run started for $kit yet (try $try)"
  done
  [[ "$(q "select count(*) from runs")" -gt $n0 ]] || { echo "no run started for $kit: skip"; rm -f $OUT/$key.mon.csv.run; continue; }
  [[ $mode == cut ]] && cut_three_times
  # Runs a build queues after it (an index, a check) start a moment after it ends:
  # the test waits for a whole minute with nothing running.
  idle=0; while (( idle < 3 )); do if [[ -n "$(q "select id from runs where status='running'")" ]]; then idle=0; else (( idle++ )); fi; sleep 20; done
  collect $key $K "${files[$kit]}"
  # A build cut off and taken up again says nothing about speed: no row, only whether its records are the whole build's.
  if [[ $mode == cut ]]; then
    cmp -s $OUT/$kit.cram.records.md5 $OUT/$key.cram.records.md5 && echo "CUT build: the SAME records as the whole one" || echo "CUT build: NOT the whole one's records"
  else
    seen=$(accel_seen $key); echo "aligned with: ${seen:-the CPU}"
    [[ -z $run_gen && $seen == *gpu* ]] && run_gen="minibwa-rs[$seen]+samtools-rs(all)+bins"
    matrix_row $key $rs
  fi
  running_key=
  # What the run made (its results folder, the BAM) is the test's too: marked, and removed once its numbers (flagstat, records'
  # md5, times) are in $OUT. KEEP_OUTPUT=1 keeps it, still marked, for a check that needs the file itself.
  for r in $K/*-GenACGT-*(/N); do (( ${before[(Ie)$r]} )) && continue
    mark_test $r; for x in $r/*(N); do mark_test $x; done
    if [[ -n ${KEEP_OUTPUT:-} ]]; then echo "keeping the test's output $r (marked)"; else echo "removing the test's output ${r:t}"; rm -rf "$r"; fi
  done
  if [[ $mode == plain ]]; then for r in $K/*-GenACGT-*(/N); do (( ${before[(Ie)$r]} )) || mv $r ${r}-plain; done; fi   # the results of the plain run, beside the others
done
rm -rf $F/gpu-bin; clean_up; open -a /Applications/GenACGT.app
echo ALLDONE > $OUT/DONE
