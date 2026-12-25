#!/bin/zsh
# Every text the app's pages set or draw must be in its own face: Jost, or the system's when that is chosen.
# Lists the texts in any other face and fails when there are some. A development build only: CoreText is watched through
# DYLD_INSERT_LIBRARIES (tools/font_audit/watch.m), which a notarized app refuses.
# Usage: tools/font_audit.sh <GenACGT.app> [jost|system] [pages, as APP_SNAPSHOT_PAGES]
set -u
setopt null_glob
[[ -d ${1:-} ]] || { echo "usage: tools/font_audit.sh <GenACGT.app> [jost|system] [pages]"; exit 2 }
app=${1:A} type=${2:-jost} here=${0:A:h}
work=$(mktemp -d) || exit 1
trap 'rm -rf $work' EXIT
clang -dynamiclib -fobjc-arc -O1 -framework Foundation -framework CoreText -framework CoreGraphics \
  -o $work/watch.dylib $here/font_audit/watch.m || exit 1
[[ -n ${3:-} ]] && export APP_SNAPSHOT_PAGES=$3
FONTWATCH=$work/texts APP_TYPE=$type APP_STORE=$work/store.sqlite APP_SEED=1 APP_SNAPSHOT=$work/shots \
  DYLD_INSERT_LIBRARIES=$work/watch.dylib $app/Contents/MacOS/GenACGT 2>&1 | grep -E 'FAIL|refused'
[[ -s $work/texts ]] || { echo "FAIL nothing was noted: the app refused the watcher, or drew no page"; exit 1 }
# Numbers in a log keep the system's fixed width; symbols are drawn in the system's own face.
own='JostGenACGT-(Regular|Medium)|Jost-Light|\.?SFNSMono[A-Za-z0-9_-]*|\.SFSymbols[A-Za-z0-9_-]*'
[[ $type == system ]] && own+='|\.?SFNS[A-Za-z0-9_-]*|\.?AppleSystemUI[A-Za-z0-9_-]*'
echo "faces ($type):"
cut -f1 $work/texts | sed 's/^DRAWN //' | sort | uniq -c | sort -rn
# macOS's own: a shortcut's signs (Jost has no ⌘), the copyright line of its About panel, and the text AppKit measures with.
# The menu bar's titles now and then, and a symbol of 20 points, which CoreText names after the text face.
macs='	[⌃⌥⇧⌘]+.?$|	© [0-9]{4} |	M+$'
macs+='|^\.SFNS[A-Za-z0-9_-]*	13\.00	(GenACGT|File|Edit|View|Session|Make|Run|Health|Storage|Performance|Window|Help)$'
macs+='|^\.SFNS[A-Za-z0-9_-]*	20\.00	(\?|)?$'  # and the Apple menu's sign
other=$(sed 's/^DRAWN //' $work/texts | grep -vE "^($own)	" | grep -vE "$macs" | sort -u)
[[ -z $other ]] && { echo "PASS every text is in the app's own face"; exit 0 }
echo "FAIL texts in another face:"
echo $other | head -${FONT_AUDIT_LINES:-40}
exit 1
