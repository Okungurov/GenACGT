#!/bin/zsh
# The one catalogue of GenACGT's tests and the data each one needs (17 December 2026, the person's rule: one place; CLAUDE.md
# "Data places"). Look here first, before writing or running any test; add every new test to tools/tests.tsv.
#
#   tools/tests.sh list                what tests there are, what data each needs, where it runs, its last result
#   tools/tests.sh show NAME           everything about one test
#   tools/tests.sh prepare NAME        bring each needed dataset (tools/data.sh): prints name=path lines to use in the run
#   tools/tests.sh check               the catalogue against the disk: scripts that exist, data in the registry, scripts not catalogued
#   tools/tests.sh finish NAME         drop the working copies the test brought (the home keeps them)
set -uo pipefail
here=${0:A:h}; cat=$here/tests.tsv; data=$here/data.sh
fields() { awk -F'\t' -v n="$1" '!/^#/ && $1==n' $cat; }
case ${1:-} in
  list) printf '%-20s %-10s %-34s %s\n' TEST MACHINES NEEDS "LAST RESULT"
    awk -F'\t' '!/^#/{printf "%-20s %-10s %-34s %s\n", $1, $4, $3, $8}' $cat ;;
  show) l=$(fields ${2:?name}); [[ -n $l ]] || { echo "no test $2"; exit 1; }
    IFS=$'\t' read -r n s needs m t what run last <<< "$l"
    printf 'test: %s\nscript: %s\nneeds: %s\nruns on: %s   time: %s\nchecks: %s\nrun: %s\nlast: %s\n' "$n" "$s" "$needs" "$m" "$t" "$what" "$run" "$last" ;;
  prepare) l=$(fields ${2:?name}); [[ -n $l ]] || { echo "no test $2"; exit 1; }
    IFS=$'\t' read -r n s needs _ <<< "$l"
    for d in ${(s:,:)needs}; do
      [[ $d == - ]] && continue
      if [[ $d == @* ]]; then echo "${d#@}=$($data home ${d#@})"; else echo "$d=$($data path $d)"; fi
    done ;;
  finish) l=$(fields ${2:?name}); IFS=$'\t' read -r n s needs _ <<< "$l"
    for d in ${(s:,:)needs}; do [[ $d == - || $d == @* ]] || $data drop $d; done ;;
  check) bad=0
    awk -F'\t' '!/^#/{print $1"\t"$2"\t"$3}' $cat | while IFS=$'\t' read -r n s needs; do
      [[ -e $here/../$s ]] || { echo "MISSING SCRIPT  $n: $s"; }
      for d in ${(s:,:)needs}; do d=${d#@}; [[ $d == - ]] && continue; $data home $d >/dev/null 2>&1 || echo "NOT IN REGISTRY $n: $d"; [[ -e "$($data home $d 2>/dev/null)" ]] || echo "NOT ON DISK     $n: $d"; done
    done
    for f in $here/validate/*.sh $here/validate/*.zsh $here/test.sh $here/selftest.sh $here/snap.sh; do
      [[ -e $f ]] || continue; rel=tools/${f#$here/}; grep -q -F "$rel" $cat || echo "NOT CATALOGUED  $rel"
    done ;;
  *) sed -n '2,10p' $0 | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
