#!/bin/zsh
# Unit tests for GenACGTKit. Works with Command Line Tools alone: it points
# the compiler at the Swift Testing macro plugin, which CLT keeps in a subfolder.
set -euo pipefail
here=${0:A:h:h}
args=()
plugin="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
[[ -d "$plugin" ]] && args=(-Xswiftc -plugin-path -Xswiftc "$plugin")
# Same SDK choice as build.sh: without the SwiftUI macro plugin, use the macOS 26 SDK.
if [[ -z "${SDKROOT:-}" ]] && [[ ! -f "$(xcode-select -p)/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
  for candidate in /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk(N); do args+=(--sdk "$candidate"); done
fi
# The tests' work folders in the temporary folder go with the run: left there, they added up to 1.3 GB in a day. Backups: the
# snapshots the test databases write before a schema change (every database in one folder shares one).
# Only names the tests alone use (the app's own genacgt-mt-…, genacgt-yfull-… may be in use by a running GenACGT), and
# only those this run made, or older than a day.
marker=$(mktemp -t genacgt-test-run)
sweep() {
  local temp=${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}
  for pattern in 'GenACGT-M2-*' 'GenACGT-cal-*' 'GenACGTTests-*' 'genacgt-issue-*' 'genacgt-status-*' 'genacgt-rename-*' 'genacgt-cleanup-*' 'genacgt-space *' 'genacgt-not-yet-*' 'footprint-*' 'Backups'; do
    find "$temp" -maxdepth 1 -name "$pattern" \( -newer "$marker" -o -mtime +1 \) -exec rm -rf {} + 2>/dev/null || true
  done
  rm -f "$marker"
  "$here/tools/sweep_build_temp.sh"
}
trap sweep EXIT
swift test --package-path "$here" --scratch-path ~/Library/Developer/GenACGT/test-build "${args[@]}" "$@"
