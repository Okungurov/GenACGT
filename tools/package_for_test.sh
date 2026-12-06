#!/bin/zsh
# Packs the installed GenACGT.app and the checks for a test on another Mac (an M1 Pro, an M4): one zip with the app,
# tools/leftovers.sh and tools/m1_measure.sh. Run ./build.sh first. The app is signed ad hoc, so a Mac that receives
# it by AirDrop or a download refuses it until `xattr -dr com.apple.quarantine GenACGT.app` (README.txt says so).
set -eu
here=${0:A:h:h}
app=~/Applications/GenACGT.app
out=${1:-$HOME/Desktop/GenACGT-test}
[[ -d $app ]] || { echo "no $app: run ./build.sh first"; exit 1; }
rm -rf "$out" "$out.zip"; mkdir -p "$out"
ditto --norsrc --noextattr --noqtn "$app" "$out/GenACGT.app"
cp "$here/tools/leftovers.sh" "$here/tools/m1_measure.sh" "$out/"
cp "$here/docs/M1_TEST.md" "$out/README.md"
min=$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$app/Contents/Info.plist")
echo "$(git -C "$here" rev-parse --short HEAD)  needs macOS $min or later" > "$out/VERSION.txt"
(cd "$(dirname "$out")" && ditto -c -k --norsrc --noextattr --keepParent "$(basename "$out")" "$(basename "$out").zip")
echo "packed: $out.zip ($(du -sh "$out.zip" | cut -f1)), $(cat "$out/VERSION.txt")"
