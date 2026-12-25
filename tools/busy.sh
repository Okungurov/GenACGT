#!/bin/zsh
# Is GenACGT busy on this Mac? (17 December 2026) Prints why and exits 0 when it is; exits 1 when it is idle or not running.
# Busy: it has a tool running (samtools, bcftools, bwa, minibwa, java: its child processes) or a run in the database not yet
# ended (running, paused, queued). Self-contained, so it can be piped to another Mac: ssh <host> zsh -s < tools/busy.sh
n=GenACGT
pids=($(pgrep -x "$n"))
(( ${#pids} )) || exit 1
# Every copy, not the first only, and a test copy's own database (GENACGT_DATABASE in its environment): on 19 December 2026
# an install went in under a test build, which ran as the second copy with its own database, between two of its tools.
for pid in $pids; do
  if pgrep -P "$pid" >/dev/null; then echo "a tool is running: $(ps -o comm= -p "$(pgrep -P "$pid" | head -1)" | xargs basename)"; exit 0; fi
  db=$(ps -wwwE -p "$pid" -o command= 2>/dev/null | tr ' ' '\n' | sed -n 's/^GENACGT_DATABASE=//p' | head -1)
  if [[ -n "$db" && -f "$db" ]] && [[ "$(sqlite3 "file:$db?mode=ro" "select count(*) from runs where status in ('running','paused','queued')" 2>/dev/null)" -gt 0 ]]; then
    echo "a test copy has a run going ($db)"; exit 0
  fi
done
# The database (Kit DatabaseLocation): GenACGTAllkitsinfo.sqlite in the folder chosen in Settings › Folders › Database
# (defaults database.folder holds that folder itself), else in Application Support/GenACGT/Kits; in
# Application Support/GenACGT itself, or under an earlier name, while an older copy of the app runs.
chosen=$(defaults read "com.${(L)n}.app" database.folder 2>/dev/null) || chosen=""
support="$HOME/Library/Application Support/$n"
for folder in ${chosen:+"$chosen"} "$support/Kits" "$support"; do
  for file in GenACGTAllkitsinfo.sqlite GenACGTAllkitsinfo.sql GenACGT.sqlite SessionVault.sqlite; do
    vault="$folder/$file"
    if [[ -f "$vault" ]] && [[ "$(sqlite3 "file:$vault?mode=ro" "select count(*) from runs where status in ('running','paused','queued')" 2>/dev/null)" -gt 0 ]]; then
      echo "a run is going"; exit 0
    fi
  done
done
exit 1
