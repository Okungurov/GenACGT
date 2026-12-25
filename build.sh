#!/bin/zsh
# Builds GenACGT and installs it to /Applications/GenACGT.app (~/Applications when this user can't write there).
# Build products live in ~/Library/Developer/GenACGT, outside the repo
# (and outside Dropbox or iCloud, which would try to sync them).
#
# Usage: ./build.sh            release build, install
#        ./build.sh --debug    debug build, install
#        ./build.sh --open     install, then (once no run or tool of it is going) quit the running copy and open the new one
#        ./build.sh --stage    make and sign it in the staging folder, install nothing (to look at a build before it goes in)
#        ./build.sh --now      never wait for work to end (the app is replaced, and with --open restarted, at once)
#
# The app is made in a staging folder and put into Applications only when GenACGT has no run or tool going (the person's rule,
# 17 December 2026: no app is replaced under work; then the newest build goes in at once). tools/install_all.sh does the same
# on every Mac.
set -euo pipefail
here=${0:A:h}
name="GenACGT"
# GENACGT_BUILD_HOME (24 December 2026): a trial from another checkout builds and stages in a folder of its own, beside a copy that is in use.
home="${GENACGT_BUILD_HOME:-$HOME/Library/Developer/$name}"
scratch="$home/build"
config=release
[[ " $* " == *" --debug "* ]] && config=debug

# Command Line Tools without Xcode lack the SwiftUI macro plugin that the
# macOS 27 SDK needs for @State. Build against the macOS 26 SDK then.
sdk_args=()
if [[ -z "${SDKROOT:-}" ]] && [[ ! -f "$(xcode-select -p)/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
  for candidate in /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk(N); do sdk_args=(--sdk "$candidate"); done
else
  # SwiftPM stamps the binary with the deployment target as its SDK version
  # (LC_BUILD_VERSION sdk 26.0), so macOS would run it with older system
  # behavior. Stamp the real SDK instead.
  minos=$(plutil -extract LSMinimumSystemVersion raw "$here/Info.plist.in" 2>/dev/null || echo 26.0)
  sdk_version=$(xcrun --sdk macosx --show-sdk-version)
  sdk_args=(-Xlinker -platform_version -Xlinker macos -Xlinker "$minos" -Xlinker "$sdk_version")
fi

# Sign with your Apple Development certificate when you have one (Xcode >
# Settings > Accounts). Otherwise sign ad hoc, which is fine for your own Mac.
identity="${SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 -o '"Apple Development: [^"]*"' | tr -d '"' || true)
fi
[[ -n "$identity" ]] || identity=-
# Every signature must hold: a file codesign refuses stops the build with its words (they were swallowed until 23 December
# 2026, and a copy with a broken signature refuses to update itself).
sign() {
  local said
  said=$(codesign --force --sign "$identity" "$@" 2>&1) || { echo "codesign failed: $said" >&2; exit 1; }
}

swift build -c $config --package-path "$here" --scratch-path "$scratch" "${sdk_args[@]}" 2>&1 | grep -E "error|warning|Build complete" | grep -v "^\[" || true
bin="$scratch/$config/$name"
[[ -x "$bin" ]] || { echo "build failed"; exit 1; }
# swift build can report success while an edited file failed to compile. Catch that.
stale=$(find "$here/Sources" -name '*.swift' -newer "$bin" | head -1)
if [[ -n "$stale" ]]; then
  # A second build tells the two apart: a file that failed prints its error again; a change that left the binary the same (a
  # comment) builds clean, and the binary is current.
  again=$(swift build -c $config --package-path "$here" --scratch-path "$scratch" "${sdk_args[@]}" 2>&1) || true
  if grep -q "error:" <<<"$again"; then
    echo "build failed: binary is older than $stale"
    grep -E "error" <<<"$again" | head -20
    exit 1
  fi
  touch "$bin"
fi
# The empty folders swift build leaves in the temporary folder (an hour old) go.
"$here/tools/sweep_build_temp.sh"

# The Applications folder Finder shows (9 December 2026, the person's wish); an admin writes it with no password.
apps=/Applications; [[ -w "$apps" ]] || apps="$HOME/Applications"
dest="$apps/$name.app"
# Made here, signed here, copied to Applications at the end: tools/install_all.sh sends this copy to the other Macs.
stage="$home/stage"
app="$stage/$name.app"
mkdir -p "$apps" "$stage"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/$name"
# Release builds drop local debug symbols (the binary shrinks by about a third); crash logs keep function names.
[[ "$config" == "release" ]] && strip -x "$app/Contents/MacOS/$name"
# genacgt-bins (Sources/genacgt-bins, C): a build's sort by position in bins (SortBins); found beside the app's executable.
if [[ -x "$scratch/$config/genacgt-bins" ]]; then
  cp "$scratch/$config/genacgt-bins" "$app/Contents/MacOS/genacgt-bins"
  [[ "$config" == "release" ]] && strip -x "$app/Contents/MacOS/genacgt-bins"
fi
sed -e "s/__BUILD__/$(date +%Y%m%d%H%M)/" "$here/Info.plist.in" > "$app/Contents/Info.plist"
# The widget extension (LiveActivity/): the Y search in the menu bar as a Live Activity, macOS 27.3 and later. SwiftPM makes
# no .appex, so swiftc builds it for 27.3 with the attributes file the app compiles too; an SDK without ActivityKit skips it.
live_sdk=$(xcrun --sdk macosx --show-sdk-path)
if [[ -d "$live_sdk/System/Library/Frameworks/ActivityKit.framework" ]] \
   && [[ "$(printf '%s\n%s\n' 27.3 "$(xcrun --sdk macosx --show-sdk-version)" | sort -V | head -1)" == 27.3 ]]; then
  appex="$app/Contents/PlugIns/GenACGTLive.appex"
  mkdir -p "$appex/Contents/MacOS" "$scratch/live"
  live_bin="$scratch/live/GenACGTLive"
  if [[ ! -x "$live_bin" || -n "$(find "$here/LiveActivity" "$here/Sources/GenACGT/LiveActivity" "$here/Sources/GenACGT/UI/"{FileSign,Mark}.swift -newer "$live_bin" | head -1)" ]]; then
    xcrun --sdk macosx swiftc $([[ "$config" == release ]] && echo -O) -parse-as-library -application-extension \
      -target arm64-apple-macos27.3 -module-name GenACGTLive -swift-version 6 -Xlinker -e -Xlinker _NSExtensionMain \
      "$here/LiveActivity/GenACGTLive.swift" "$here/Sources/GenACGT/LiveActivity/WorkAttributes.swift" \
      "$here/Sources/GenACGT/UI/"{FileSign,Mark}.swift -o "$live_bin.new" \
      >"$scratch/live/build.log" 2>&1 || { rm -f "$live_bin.new"; }
    grep -E "error|warning" "$scratch/live/build.log" | head -20 || true
    # A failed compile never leaves the last good binary standing in for the edited source.
    [[ -x "$live_bin.new" ]] || { echo "build failed: the Live Activity extension did not compile"; exit 1; }
    mv "$live_bin.new" "$live_bin"
  fi
  if [[ -x "$live_bin" ]]; then
    cp "$live_bin" "$appex/Contents/MacOS/GenACGTLive"
    version=$(plutil -extract CFBundleShortVersionString raw "$here/Info.plist.in")
    sed -e "s/__BUILD__/$(date +%Y%m%d%H%M)/" -e "s/__VERSION__/$version/" "$here/LiveActivity/Info.plist" > "$appex/Contents/Info.plist"
    [[ ${GENACGT_LANGUAGES:-0} == 0 ]] || /usr/bin/python3 -I "$here/tools/texts.py" build "$appex/Contents/Resources" "$here/LiveActivity/GenACGTLive.swift"
  else
    echo "Live Activity extension not built"; rm -rf "$app/Contents/PlugIns"
  fi
fi
# The icon: Icon/AppIcon.icon -> Resources/Assets.car + AppIcon.icns, rebuilt when it changed.
if [[ -d "$here/Icon/AppIcon.icon" ]] && ! xcrun --find actool >/dev/null 2>&1 && [[ ! -f "$here/Resources/Assets.car" ]]; then
  echo "icon skipped: actool comes with Xcode (Command Line Tools alone cannot compile Icon/AppIcon.icon)"
elif [[ -d "$here/Icon/AppIcon.icon" ]]; then
  car="$here/Resources/Assets.car"
  if [[ ! -f "$car" || -n "$(find "$here/Icon/AppIcon.icon" -newer "$car" | head -1)" ]]; then
    "$here/tools/make_icon.sh"
  fi
  cp -X "$car" "$here/Resources/AppIcon.icns" "$app/Contents/Resources/"
fi
# Finder's icons of the file types Info.plist.in declares: the signs of the app's own list (FileSign.swift), drawn again when
# the drawing changed.
icons="$scratch/file-icons"
if [[ ! -f "$icons/File-bam.icns" || -n "$(find "$here/tools/file_signs.swift" "$here/Sources/GenACGT/UI/FileSign.swift" -newer "$icons/File-bam.icns" | head -1)" ]]; then
  mkdir -p "$icons"
  xcrun --sdk macosx swiftc -O -parse-as-library "$here/tools/file_signs.swift" "$here/Sources/GenACGT/UI/FileSign.swift" -o "$icons/file_signs" \
    && "$icons/file_signs" icons "$icons" "$here/BundledResources/fonts" >/dev/null || { echo "build failed: the file icons were not drawn"; exit 1; }
fi
for kind in $(grep -oE "File-[a-z]+" "$here/Info.plist.in" | sort -u); do cp -X "$icons/$kind.icns" "$app/Contents/Resources/"; done

# The texts in other languages: Localization/ -> <language>.lproj; macOS picks the one the person set for GenACGT. Off until the
# release that carries the languages (the person's decision, 25 December 2026): GENACGT_LANGUAGES=1 puts them in.
if [[ ${GENACGT_LANGUAGES:-0} != 0 ]]; then
  /usr/bin/python3 -I "$here/tools/texts.py" build "$app/Contents/Resources" || { echo "build failed: the languages were not written"; exit 1; }
fi

# Bundled command-line tools: BundledResources/ -> Contents/Resources/BundledResources/. An older checkout may still hold yleaf's
# tables (GPL-3, unused since 24 December 2026) in that folder git does not see: they stay out.
# Every Mach-O inside is made executable and signed on its own before the app is sealed.
if [[ -d "$here/BundledResources" ]]; then
  rsync -a --exclude "README.md" --exclude "MANIFEST.txt" --exclude '.*' --exclude /haplogroups/yleaf "$here/BundledResources/" "$app/Contents/Resources/BundledResources/"
fi
# Licences: GenACGT's own and every bundled program's and library's, with the list of what is in the app (Licenses/NOTICES.txt).
# MIT and BSD ask for their notices in every copy, and the GPL for its text beside the program.
mkdir -p "$app/Contents/Resources/Licenses"
cp "$here/LICENSE" "$app/Contents/Resources/Licenses/GenACGT-GPL-3.0.txt"
cp "$here"/Licenses/*.txt "$app/Contents/Resources/Licenses/"
xattr -cr "$app"
# The app must not claim an older macOS than its bundled tools were built for: there they fail to start mid-run with
# a loader error, where a higher LSMinimumSystemVersion has Finder say plainly which macOS is needed. (Homebrew's
# bottles are built for the macOS they are poured on; a tool built here takes this Mac's version unless told otherwise.)
if [[ -d "$app/Contents/Resources/BundledResources" ]]; then
  floor=$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")
  need=$floor; why=""
  while IFS= read -r -d '' f; do
    file -b "$f" | grep -q "Mach-O" || continue
    v=$(otool -l "$f" 2>/dev/null | awk '/LC_BUILD_VERSION/{b=1} b && $1=="minos"{print $2; exit}')
    [[ -n "$v" ]] || continue
    if [[ "$(printf '%s\n%s\n' "$need" "$v" | sort -V | tail -1)" != "$need" ]]; then need=$v; why=${f:t}; fi
  done < <(find "$app/Contents/Resources/BundledResources" -type f -print0)
  if [[ "$need" != "$floor" ]]; then
    plutil -replace LSMinimumSystemVersion -string "$need" "$app/Contents/Info.plist"
    echo "minimum macOS: $need, not $floor: $why was built for it"
  fi
fi
if [[ -d "$app/Contents/Resources/BundledResources" ]]; then
  tools=0
  while IFS= read -r -d '' f; do
    if file -b "$f" | grep -q "Mach-O"; then
      [[ "$f" == *.dylib* ]] || chmod +x "$f"
      sign --timestamp=none "$f"
      tools=$((tools + 1))
    elif head -c2 "$f" | grep -q '#!'; then
      chmod +x "$f"
    fi
  done < <(find "$app/Contents/Resources/BundledResources" -type f -print0)
  echo "bundled tools: $tools Mach-O files signed"
fi
if [[ -f "$app/Contents/MacOS/genacgt-bins" ]]; then sign --timestamp=none "$app/Contents/MacOS/genacgt-bins"; fi
if [[ -d "$app/Contents/PlugIns/GenACGTLive.appex" ]]; then
  sign --entitlements "$here/LiveActivity/GenACGTLive.entitlements" "$app/Contents/PlugIns/GenACGTLive.appex"
fi
sign "$app"
# The check the updater makes of a downloaded copy (AppUpdates): what fails it must not leave this Mac.
said=$(codesign --verify --deep --strict "$app" 2>&1) || { echo "the signature does not verify: $said"; exit 1; }
if [[ " $* " == *" --stage "* ]]; then echo "made $app, not installed (signed: ${identity})"; exit 0; fi
# A Live Activity extension of an earlier build keeps running and can't read a changed WorkAttributes: macOS starts the new
# one when it next draws (16 December 2026: the old one drew nothing in the menu bar).
# Into Applications only while GenACGT has no run or tool going (a replaced app under work was the way of stale copies);
# the newest build is what goes in when the work has ended.
if [[ " $* " != *" --now "* ]]; then
  while why=$("$here/tools/busy.sh"); do
    echo "$name is busy ($why): the new build waits to be installed (Ctrl-C to stop, --now to skip)"
    sleep 30
  done
fi
rm -rf "$dest"
ditto "$app" "$dest"
pkill -x GenACGTLive 2>/dev/null || true
echo "installed $dest (signed: ${identity})"
if [[ " $* " != *" --open "* ]] && pgrep -x "$name" >/dev/null; then
  echo "note: a copy of $name that started before this build is still running: restart it (./build.sh --open, or quit and open it) to run this build"
fi

if [[ " $* " == *" --open "* ]]; then
  # Never quit the app mid-work: wait while it has a tool running (its child processes) or a run in the database not yet
  # ended (tools/busy.sh). --now skips the wait.
  if [[ " $* " != *" --now "* ]]; then
    while why=$("$here/tools/busy.sh"); do
      echo "$name is busy ($why): waiting to restart it (Ctrl-C to stop, --now to skip)"
      sleep 30
    done
  fi
  # Each running copy quits by its process, wherever it was opened from: "quit app" by name reached the copy Launch
  # Services knows by that name, and left one opened from ~/Applications running.
  for pid in $(pgrep -x "$name"); do
    osascript -l JavaScript -e "ObjC.import('AppKit'); \$.NSRunningApplication.runningApplicationWithProcessIdentifier($pid).terminate" >/dev/null 2>&1 || true
  done
  for _ in {1..40}; do pgrep -x "$name" >/dev/null || break; sleep 0.5; done
  # An open alert keeps the app from quitting; opening it then only brought the old copy forward, said nowhere.
  if pgrep -x "$name" >/dev/null; then
    echo "$name did not quit (an alert or sheet open in it?): the new build is installed but not running. Close it and run again." >&2
    exit 1
  fi
  # The copy an earlier build.sh put in ~/Applications goes once it has quit, so Launchpad and Spotlight list one GenACGT
  # (a link there, Homebrew's, is not this script's).
  old="$HOME/Applications/$name.app"
  if [[ "$dest" != "$old" && -d "$old" && ! -L "$old" ]]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$old" >/dev/null 2>&1
    rm -rf "$old" && echo "removed the earlier copy in ~/Applications"
  fi
  open "$dest"
fi
