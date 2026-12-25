#!/bin/zsh
# The README's picture and film (docs/images/at-work-{light,dark}.png, at-work.gif), all of it made up: the installed app
# draws a T2T build in a test database of seeded kits, and tools/readme_scene.swift puts the menu bar, the Live Activity's
# own card, the window, and the Dock together.
# Usage: tools/readme_picture.sh [output folder, docs/images by default]
#        AT_WORK=<folder> uses pictures taken before (Snapshot.swift's at-work folder)
set -eu
cd "${0:A:h}/.."
out="${1:-docs/images}"; mkdir -p "$out"
made="$(mktemp -d)"; trap 'rm -rf "$made"' EXIT
xcrun --sdk macosx swiftc -O -parse-as-library -target arm64-apple-macos27.3 -swift-version 6 -D LIVE_PREVIEW \
  LiveActivity/GenACGTLive.swift Sources/GenACGT/LiveActivity/WorkAttributes.swift Sources/GenACGT/UI/{FileSign,Mark}.swift \
  tools/readme_scene.swift -o "$made/readme_scene" 2>&1 | { grep -E "error" || true; }
from="${AT_WORK:-}"
if [[ -z "$from" ]]; then
  app=/Applications/GenACGT.app/Contents/MacOS/GenACGT
  APP_STORE="$made/test.sqlite" APP_SEED=1 APP_SEED_AT_WORK=1 APP_SNAPSHOT="$made/shots" APP_SNAPSHOT_PAGES=at-work \
  APP_SNAPSHOT_DRAWER=1 "$app" -make.open NO -health.enabled NO -people.folded "" -earlierSessions.height 300 2>&1 | { grep -E "SNAPSHOT|error" || true; }
  from="$made/shots/at-work"
fi
"$made/readme_scene" "$from" "$out"
