#!/bin/zsh
# Renders Icon/AppIcon.icon the way macOS shows it, with Icon Composer's
# ictool, into one contact sheet:
#   Default, Dark, TintedDark, ClearLight at 256 pt, then Default at 32 and 16 pt.
# Usage: tools/icon_review.sh [out.png]     (default /tmp/GenACGT-icon.png)
#        tools/icon_review.sh --dock         the icon in each look as macOS hands an app its icon (1024 px, the
#                                            rounded square 824 px in the middle), for the Dock reading's snapshot:
#                                            APP_SNAPSHOT_DOCK_ICONS=<what it prints> APP_SNAPSHOT_PAGES=dock tools/snap.sh
set -euo pipefail
here=${0:A:h}
repo=${here:h}
ictool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
[[ -x "$ictool" ]] || { echo "ictool not found. Install Xcode 26 or later."; exit 1; }
if [[ "${1:-}" == "--dock" ]]; then
  files=()
  for look in Default Dark ClearLight TintedLight; do
    file=/tmp/GenACGT-dock-$look.png
    "$ictool" "$repo/Icon/AppIcon.icon" --export-image --output-file "$file" --platform macOS --rendition $look \
      --width 412 --height 412 --scale 2 >/dev/null
    sips --padToHeightWidth 1024 1024 "$file" --out "$file" >/dev/null
    files+=("$file")
  done
  echo "${(j.:.)files}"
  exit 0
fi
out=${1:-/tmp/GenACGT-icon.png}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

render() { # rendition size file
  "$ictool" "$repo/Icon/AppIcon.icon" --export-image --output-file "$work/$3" \
    --platform macOS --rendition "$1" --width "$2" --height "$2" --scale 2 >/dev/null
}
render Default 256 1.png
render Dark 256 2.png
render TintedDark 256 3.png
render ClearLight 256 4.png
render Default 32 5.png
render Default 16 6.png
swift "$here/icon_sheet.swift" "$out" "$work"/{1,2,3,4,5,6}.png
echo "wrote $out"
