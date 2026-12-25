#!/bin/zsh
# Every page, window, and sheet twice, in the Mac's own type and in Jost: whose size differs? A window that follows its text
# grows when the font's line is higher (23 December 2026). Prints the ones that differ by more than 2%, then the count.
# Usage: tools/compare_type.sh [path of GenACGT.app]     APP_SNAPSHOT_PAGES=all,settings limits the pages
set -u
zmodload zsh/mathfunc
app=${1:-/Applications/GenACGT.app}/Contents/MacOS/GenACGT
store=/tmp/GenACGT-type.sqlite
shots=/tmp/GenACGT-type
[[ -x $app ]] || { echo "no app at $app"; exit 1 }
rm -rf $shots ~/Library/Saved\ Application\ State/com.genacgt.app.savedState
for type in system jost; do
  rm -f $store $store-shm $store-wal
  APP_TYPE=$type APP_STORE=$store APP_SEED=1 APP_SNAPSHOT=$shots/$type $app | grep -E 'refused|no window|FAIL'
done
size() { sips -g pixelWidth -g pixelHeight $1 2>/dev/null | awk '/pixel/ { print $2 }' | paste -sd' ' - }
integer all=0 off=0
sides=(width height)
for shot in $shots/system/*-light.png(N); do
  page=${shot:t:r}; other=$shots/jost/$page.png; all+=1
  [[ -f $other ]] || { echo "$page: missing in Jost"; off+=1; continue }
  a=($(size $shot)); b=($(size $other))
  for i in 1 2; do
    if (( abs(b[i] - a[i]) * 50 > a[i] )); then
      printf '%-28s %s %5d -> %5d  %+.1f%%\n' $page ${sides[i]} ${a[i]} ${b[i]} $(( 100.0 * (b[i] - a[i]) / a[i] )); off+=1
    fi
  done
done
echo "$all windows, $off sizes differ by more than 2%. Pictures: $shots/system, $shots/jost"
(( all > 0 && off == 0 ))
