#!/bin/zsh
# Removes every file and folder carrying the TEST mark (extended attribute com.genacgt.test; 19 Dec 2026, the person's rule:
# what a test puts down is marked and goes after the run, no asking; its inputs come from our data home and can be fetched
# again). Tests remove their own marks when they end; this is for one killed before it could.
#   clean_test_files.zsh [--dry-run] [folder ...]    default: ~/1DNA and ~/Library/Developer/GenACGT
dry=; [[ $1 == --dry-run ]] && { dry=1; shift; }
roots=(${@:-$HOME/1DNA $HOME/Library/Developer/GenACGT})
for root in $roots; do
  find $root -xdev \( -type f -o -type d -o -type l \) -print0 2>/dev/null | while IFS= read -r -d '' p; do
    tag=$(xattr -s -p com.genacgt.test "$p" 2>/dev/null) || continue
    [[ -e $p || -L $p ]] || continue   # inside a marked folder already removed
    echo "${dry:+would remove}${dry:-removing} $p ($(du -sh "$p" 2>/dev/null | cut -f1); $tag)"
    [[ -n $dry ]] || rm -rf "$p"
  done
done
