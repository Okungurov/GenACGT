#!/bin/zsh
# Builds GenACGT and installs it to /Applications/GenACGT.app (~/Applications when this user can't write there).
# Build products live in ~/Library/Developer/GenACGT, outside the repo
# (and outside Dropbox or iCloud, which would try to sync them).
#
# Usage: ./build.sh            release build, install
#        ./build.sh --debug    debug build, install
#        ./build.sh --open     install, then (once no run or tool of it is going) quit the running copy and open the new one
#        ./build.sh --open --now   the same without waiting
set -euo pipefail
here=${0:A:h}
name="GenACGT"
scratch="$HOME/Library/Developer/$name/build"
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

swift build -c $config --package-path "$here" --scratch-path "$scratch" "${sdk_args[@]}" 2>&1 | grep -E "error|warning|Build complete" | grep -v "^\[" || true
bin="$scratch/$config/$name"
[[ -x "$bin" ]] || { echo "build failed"; exit 1; }
# swift build can report success while an edited file failed to compile. Catch that.
stale=$(find "$here/Sources" -name '*.swift' -newer "$bin" | head -1)
if [[ -n "$stale" ]]; then
  # A second build tells the two apart: a file that failed prints its error again; a change that left the binary the same (a
  # comment) builds clean, and the binary is current.
  again=$(swift build -c $config --package-path "$here" --scratch-path "$scratch" "${sdk_args[@]}" 2>&1)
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
app="$apps/$name.app"
mkdir -p "$apps"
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
# Bundled command-line tools: BundledResources/ -> Contents/Resources/BundledResources/.
# Every Mach-O inside is made executable and signed on its own before the app is sealed.
if [[ -d "$here/BundledResources" ]]; then
  rsync -a --exclude "README.md" --exclude "MANIFEST.txt" --exclude '.*' "$here/BundledResources/" "$app/Contents/Resources/BundledResources/"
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
      codesign --force --sign "$identity" --timestamp=none "$f" 2>&1 | grep -v "replacing existing signature" || true
      tools=$((tools + 1))
    elif head -c2 "$f" | grep -q '#!'; then
      chmod +x "$f"
    fi
  done < <(find "$app/Contents/Resources/BundledResources" -type f -print0)
  echo "bundled tools: $tools Mach-O files signed"
fi
[[ -f "$app/Contents/MacOS/genacgt-bins" ]] && { codesign --force --sign "$identity" --timestamp=none "$app/Contents/MacOS/genacgt-bins" 2>&1 | grep -v "replacing existing signature" || true; }
codesign --force --sign "$identity" "$app" 2>&1 | grep -v "replacing existing signature" || true
echo "installed $app (signed: ${identity})"

if [[ " $* " == *" --open "* ]]; then
  # Never quit the app mid-work: wait while it has a tool running (samtools, bcftools, bwa, minibwa, java: its child
  # processes) or a run in the database not yet ended. --now skips the wait.
  busy() {
    local pid vault n chosen support folder file
    for n in "$name"; do
      pid=$(pgrep -x "$n" | head -1) || continue
      [[ -n "$pid" ]] || continue
      if pgrep -P "$pid" >/dev/null; then echo "a tool is running: $(ps -o comm= -p "$(pgrep -P "$pid" | head -1)" | xargs basename)"; return 0; fi
      # The database (Kit DatabaseLocation): GenACGTAllkitsinfo.sqlite in the folder chosen in Settings › Folders ›
      # Database (defaults database.folder holds that folder itself), else in Application Support/GenACGT/Kits; in
      # Application Support/GenACGT itself, or under an earlier name, while an older copy of the app runs.
      chosen=$(defaults read "com.${(L)n}.app" database.folder 2>/dev/null) || chosen=""
      support="$HOME/Library/Application Support/$n"
      for folder in ${chosen:+"$chosen"} "$support/Kits" "$support"; do
        for file in GenACGTAllkitsinfo.sqlite GenACGTAllkitsinfo.sql GenACGT.sqlite SessionVault.sqlite; do
          vault="$folder/$file"
          if [[ -f "$vault" ]] && [[ "$(sqlite3 "file:$vault?mode=ro" "select count(*) from runs where status in ('running','paused','queued')" 2>/dev/null)" -gt 0 ]]; then
            echo "a run is going"; return 0
          fi
        done
      done
    done
    return 1
  }
  if [[ " $* " != *" --now "* ]]; then
    while why=$(busy); do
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
  if [[ "$app" != "$old" && -d "$old" && ! -L "$old" ]]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$old" >/dev/null 2>&1
    rm -rf "$old" && echo "removed the earlier copy in ~/Applications"
  fi
  open "$app"
fi
