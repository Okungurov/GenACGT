#!/bin/zsh
[ -r "$HOME/.config/genacgt/places.sh" ] && . "$HOME/.config/genacgt/places.sh"   # the person's places (data home, other Macs), outside the repository
# Puts the newest GenACGT build on every one of the person's Macs (17 December 2026, the person's main rule): a change to the
# app is installed everywhere, never on one Mac only; where a run or a tool is going the app is not replaced meanwhile, and
# the moment it has ended the newest build goes in.
#
#   tools/install_all.sh --status      what each Mac has: version, build, whether the copy running is older than the one
#                                      installed, and whether GenACGT is busy. Changes nothing.
#   tools/install_all.sh --dry-run     the same, and what an install would do. Changes nothing.
#   tools/install_all.sh [--open] [--now] [--no-build]
#                                      builds here (build.sh: waits for idle, installs), then copies the finished app to each
#                                      other Mac over ssh (rsync), waiting there while it is busy. --open restarts the app on
#                                      each Mac (once idle). --now never waits. --no-build sends the last build made.
#
# Other Macs: GENACGT_HOSTS="<host> <host>" (default from ~/.config/genacgt/places.sh: the other Macs, reached by ssh with a key); GENACGT_DEST_DIR
# a folder to put the app in instead of Applications (to try the copy). They have no
# checkout: the app is the one made here, ad hoc signed, copied as it is.
set -uo pipefail
here=${0:A:h:h}; name=GenACGT
hosts=(${=GENACGT_HOSTS:?set it in ~/.config/genacgt/places.sh})
stage="$HOME/Library/Developer/$name/stage/$name.app"
show=0 dry=0 now=0 open=0 build=1
for a in "$@"; do case $a in
  --status) show=1;; --dry-run) dry=1;; --now) now=1;; --open) open=1;; --no-build) build=0;;
  *) echo "unknown option $a"; exit 2;;
esac; done
ssh_opts=(-o BatchMode=yes -o ConnectTimeout=8)

# One probe for here and for the others: the installed app, the copy running, how old each is.
probe='
app=/Applications/GenACGT.app; [ -d "$app" ] || app=$HOME/Applications/GenACGT.app
if [ -d "$app" ]; then
  echo "installed $(plutil -extract CFBundleShortVersionString raw $app/Contents/Info.plist) $(plutil -extract CFBundleVersion raw $app/Contents/Info.plist) $(stat -f %m $app/Contents/MacOS/GenACGT) $app"
else echo "installed none"; fi
pid=$(pgrep -x GenACGT | head -1)
if [ -n "$pid" ]; then
  up=$(ps -o etime= -p $pid | tr -d " " | awk -F"[-:]" "{ if (NF==4) s=\$1*86400+\$2*3600+\$3*60+\$4; else if (NF==3) s=\$1*3600+\$2*60+\$3; else s=\$1*60+\$2; print s }")
  echo "running $pid $(( $(date +%s) - up ))"
else echo "running none"; fi'

# describe <label> <command that runs zsh -s on that Mac>
describe() {
  local label=$1; shift
  local out; out=$("$@" 2>&1 <<<"$probe") || { printf '%-14s unreachable (%s)\n' $label "$(echo $out | head -1 | cut -c1-70)"; return 1; }
  local inst=(${=$(echo "$out" | grep '^installed')}) run=(${=$(echo "$out" | grep '^running')})
  local line
  if [[ ${inst[2]} == none ]]; then line="no GenACGT installed"
  else
    line="${inst[2]} (build ${inst[3]}, put in $(date -r ${inst[4]} '+%d %b %H:%M'))"
  fi
  if [[ ${run[2]:-none} != none ]]; then
    if (( ${run[3]} < ${inst[4]:-0} )); then line+="; RUNNING a copy started before that install: older, restart it"
    else line+="; running (current)"; fi
  fi
  local why; why=$(if [[ $label == here ]]; then "$here/tools/busy.sh"; else ssh $ssh_opts $label zsh -s < "$here/tools/busy.sh"; fi 2>/dev/null) && line+="; BUSY: $why"
  printf '%-14s %s\n' $label "$line"
}
describe_all() {
  describe here zsh -s
  for h in $hosts; do describe $h ssh $ssh_opts $h zsh -s; done
}

if (( show )); then describe_all; exit 0; fi
echo "the newest build: $(plutil -extract CFBundleShortVersionString raw $here/Info.plist.in) from $(git -C $here rev-parse --short HEAD)"
if (( dry )); then
  describe_all
  echo "would: $( (( build )) && echo "build here and install it ($( (( now )) && echo now || echo "waiting while busy"))" || echo "use the last build in $stage"); then send it to: $hosts$( (( open )) && echo "; restart the app on each")"
  exit 0
fi

# 1. here
if (( build )); then
  "$here/build.sh" $( (( now )) && echo --now ) $( (( open )) && echo --open ) || { echo "the build failed: nothing was sent"; exit 1; }
fi
[[ -d $stage ]] || { echo "no build in $stage"; exit 1; }

# 2. the others
failed=0
for h in $hosts; do
  echo "== $h"
  ssh $ssh_opts $h true 2>/dev/null || { echo "  unreachable: not installed there (ssh $h)"; failed=1; continue; }
  if (( ! now )); then
    while why=$(ssh $ssh_opts $h zsh -s < "$here/tools/busy.sh" 2>/dev/null); do
      echo "  $name is busy there ($why): the new build waits (Ctrl-C to stop, --now to skip)"; sleep 30
    done
  fi
  if (( open )); then
    ssh $ssh_opts $h 'for p in $(pgrep -x GenACGT); do osascript -l JavaScript -e "ObjC.import(\"AppKit\"); \$.NSRunningApplication.runningApplicationWithProcessIdentifier($p).terminate" >/dev/null 2>&1; done; for i in $(seq 1 40); do pgrep -x GenACGT >/dev/null || exit 0; sleep 0.5; done; exit 1' \
      || echo "  $name did not quit there (an alert or sheet open?): the build is put in, not restarted"
  fi
  # Applications, or the person's own Applications when this user may not write there (GENACGT_DEST_DIR: a folder to try in).
  dir=${GENACGT_DEST_DIR:-/Applications}
  ssh $ssh_opts $h "mkdir -p '$dir' 2>/dev/null; [ -w '$dir' ]" 2>/dev/null || { dir='$HOME/Applications'; ssh $ssh_opts $h 'mkdir -p $HOME/Applications'; }
  dest=$dir/$name.app
  # rsync names the folder's contents: the app is replaced as a whole, files gone from the build go from the copy too.
  if rsync -a --delete -e "ssh ${ssh_opts[*]}" "$stage/" "$h:${dest/\$HOME/\~}/" 2>/tmp/genacgt-rsync.err; then
    ssh $ssh_opts $h 'pkill -x GenACGTLive 2>/dev/null; exit 0'
    if (( open )); then ssh $ssh_opts $h "open ${dest}" 2>/dev/null && echo "  opened" || echo "  put in, but could not open it (no one logged in there?)"; fi
  else
    echo "  COPY FAILED: $(head -2 /tmp/genacgt-rsync.err | tr '\n' ' ')"; failed=1
  fi
  rm -f /tmp/genacgt-rsync.err
done
echo
describe_all
exit $failed
