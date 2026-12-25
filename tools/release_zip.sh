#!/bin/zsh
# What goes on a release's page, in one folder: the zip of the app, its signature, the sources, and SHA256SUMS; then the
# version and the sum go into the cask and the formula of the tap beside this repo (nothing is committed or pushed there).
#
# Usage: ./build.sh --stage && tools/release_zip.sh [out folder]     (default: ~/Library/Developer/GenACGT/kept/release-<version>/assets)
#
# It takes the staged app, so what goes out is this tree's build, not a copy that has run. macOS asks once whether
# update_key may read the key in the Keychain: Allow.
set -euo pipefail
here=${0:A:h:h}
app="$HOME/Library/Developer/GenACGT/stage/GenACGT.app"
[[ -n ${STAGED_APP:-} ]] && app=$STAGED_APP
[[ -d $app ]] || { echo "no staged app at $app: ./build.sh --stage first" >&2; exit 1; }
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
wanted=$(plutil -extract CFBundleShortVersionString raw "$here/Info.plist.in")
[[ $version == $wanted ]] || { echo "the staged app is $version, Info.plist.in says $wanted: stage it again" >&2; exit 1; }
codesign --verify --deep --strict "$app"
[[ -x $app/Contents/Resources/BundledResources/samtools-rs/bin/samtools ]] || { echo "samtools-rs is not in the staged app" >&2; exit 1; }
newer=$(find "$here/Sources" "$here/LiveActivity" "$here/BundledResources" "$here/Info.plist.in" -type f -newer "$app/Contents/Info.plist" ! -name '.*' -print -quit)
[[ -z $newer ]] || { echo "$newer is newer than the staged app: stage it again" >&2; exit 1; }

out=${1:-$HOME/Library/Developer/GenACGT/kept/release-$version/assets}
mkdir -p "$out"
zip="$out/GenACGT-$version.zip"
rm -f "$zip" "$zip.sig"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$zip"
[[ -z $(unzip -Z1 "$zip" | grep -E '(^|/)\._|\.DS_Store' || true) ]] || { echo "the zip holds ._ or .DS_Store files" >&2; exit 1; }

# The zip as a Mac gets it: unpacked, its signature still holds.
try=$(mktemp -d); trap 'rm -rf "$try"' EXIT
ditto -x -k "$zip" "$try"
codesign --verify --deep --strict "$try/GenACGT.app"

"$here/tools/release_sources.sh" "$out"
"$here/tools/update_key.sh" sign "$zip"
"$here/tools/update_key.sh" check "$zip"
(cd "$out" && shasum -a 256 *.zip *.tar.bz2 *.tar.gz *.patch > SHA256SUMS)

sum=$(shasum -a 256 "$zip" | cut -d' ' -f1)
tap="$here/../homebrew-genacgt"
for file in "$tap/Casks/genacgt.rb" "$tap/Formula/genacgt.rb"; do
  [[ -f $file ]] || continue
  sed -i '' -E -e "s/^(  version )\".*\"/\1\"$version\"/" -e "s/^(  sha256 )\"[0-9a-f]{64}\"/\1\"$sum\"/" -e "s#(releases/download/)[0-9.]+(/GenACGT-)[0-9.]+(\.zip)#\1$version\2$version\3#" "$file"
done
echo
echo "GenACGT $version ($(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")), $(du -h "$zip" | cut -f1 | tr -d ' '), SHA-256 $sum"
echo "in $out; the tap's change:"
git -C "$tap" diff --stat
