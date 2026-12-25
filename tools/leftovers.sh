#!/bin/zsh
# Lists what GenACGT has on this Mac outside the kits' own folders. After Uninstall (with nothing kept) it prints
# "nothing of GenACGT's is left" and exits 0; anything it lists is a leftover Uninstall should have removed.
# It only looks: nothing is removed or changed.
#
# Usage: tools/leftovers.sh           what is there now
#        tools/leftovers.sh --quiet   the verdict only
set -u
id=com.genacgt.app
name=GenACGT
quiet=0; [[ "${1:-}" == "--quiet" ]] && quiet=1
found=()
note() { found+=("$1"); }
size() { du -sh "$1" 2>/dev/null | cut -f1 | tr -d ' '; }

lib="$HOME/Library"
# The app's own places, by its bundle ID and by its name (a bare binary run without its bundle uses the name).
for key in $id $name; do
  for p in "$lib/Preferences/$key.plist" "$lib/Saved Application State/$key.savedState" "$lib/Caches/$key" "$lib/HTTPStorages/$key" \
           "$lib/HTTPStorages/$key.binarycookies" "$lib/Cookies/$key.binarycookies" "$lib/WebKit/$key" "$(getconf DARWIN_USER_CACHE_DIR)$key"; do
    [[ -e "$p" ]] && note "$(size "$p")  $p"
  done
  # The settings service can still hold a domain whose file is gone.
  /usr/bin/defaults read "$key" >/dev/null 2>&1 && [[ ! -e "$lib/Preferences/$key.plist" ]] && note "settings domain $key is still known to the settings service"
done
for dir in "$name"; do
  [[ -e "$lib/Application Support/$dir" ]] && note "$(size "$lib/Application Support/$dir")  $lib/Application Support/$dir  (the kits database is here when it was kept)"
done
for p in "$lib/Application Support/CrashReporter/${name}_"*(N) "$lib/Logs/DiagnosticReports/${name}-"*(N) "$lib/Logs/DiagnosticReports/${name}_"*(N); do
  note "$(size "$p")  $p"
done
for p in "$lib/Application Support/com.apple.sharedfilelist/"**/"$id".sfl*(N); do note "recent documents list: $p"; done
# macOS's python3 keeps compiled modules of GenACGT's Python (Cyrius) under its own cache, by the support folder's path.
for dir in "$name"; do
  p="$lib/Caches/com.apple.python$lib/Application Support/$dir"
  [[ -e "$p" ]] && note "$(size "$p")  $p"
done
# Temporary work.
temp=$(getconf DARWIN_USER_TEMP_DIR)
# (The unit tests' folders are a developer's, listed below.)
tests=("$temp"GenACGT-M2-*(N) "$temp"GenACGTTests-*(N) "$temp"genacgt-issue-*(N) "$temp"genacgt-status-*(N) "$temp"genacgt-rename-*(N) "$temp"genacgt-test-run*(N))
for p in "$temp"genacgt-*(N) "$temp"GenACGT*(N); do (( ${tests[(Ie)$p]} )) || note "$(size "$p")  $p"; done
for dir in "GenACGT Tools"; do [[ -e "$HOME/$dir" ]] && note "$(size "$HOME/$dir")  $HOME/$dir"; done
# The app itself.
for p in "$HOME/Applications/$name.app" "/Applications/$name.app"; do [[ -e "$p" ]] && note "$(size "$p")  $p  (the app)"; done
# Copies of the app left beside it by an update (GenACGT.app.old, GenACGT.new.app): the app's too.
for p in "$HOME/Applications/$name"*(N) "/Applications/$name"*(N); do
  case "$p" in */$name.app) ;; *.app|*.app.*) note "$(size "$p")  $p  (a copy of the app)" ;; esac
done
# Launch Services still knowing the app (Open With, Spotlight's app list) after its bundle is gone.
lsreg=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Each bundle record of the dump: its path, then its identifier; a record whose bundle is gone is a leftover.
while IFS= read -r p; do
  [[ -n "$p" && ! -e "$p" ]] && note "Launch Services still lists the app at $p (its bundle is gone, or its disk is not connected)"
done < <($lsreg -dump 2>/dev/null | awk -v a="$id" '
  /^-+$/ { path = "" }
  /^path:/ { sub(/^path: */, ""); sub(/ [(]0x[0-9a-f]+[)]$/, ""); path = $0 }
  /^identifier:/ { if (path != "" && $2 == a) print path }' | sort -u)
for p in "$HOME/.Trash/$name"*.app(N); do note "$(size "$p")  $p  (in the Trash: emptying it removes the app for good)"; done

# Places the person chose in Settings (the kits database, the Reference folder) are no longer known once the settings are
# gone, so they are found by name: Spotlight first (every indexed disk), then the home folder and each connected disk a few
# levels down (a disk Spotlight does not index).
by_name() {  # by_name <find -name args...>: unique paths, outside the Trash and ~/Library (whose places are checked above)
  local q=() a
  for a in "$@"; do [[ "$a" == -o ]] && q+=("||") || [[ "$a" == -name ]] || q+=("kMDItemFSName == \"$a\""); done
  { /usr/bin/mdfind "${(j: :)q}" 2>/dev/null
    /usr/bin/find "$HOME" /Volumes/*(N) -maxdepth 5 \( -name .Trashes -o -name .Trash -o -path "$lib" -o -name .Spotlight-V100 \) -prune -o \( "$@" \) -print 2>/dev/null
  } | grep -v -e "^$lib/" -e "/\.Trash" | sort -u
}
# The kits database in a folder the person chose (Settings › Folders › Database): GenACGT's file names alone.
while IFS= read -r p; do
  [[ -n "$p" ]] && note "$(size "$p")  $p  (a kits database in a folder you chose: a leftover unless you kept it)"
done < <(by_name -name "GenACGTAllkitsinfo.sqlite" -o -name "GenACGTAllkitsinfo.sql" -o -name "GenACGT.sqlite")
# Hidden work folders beside the references (an index or a genome being unpacked when the app quit): GenACGT's alone.
while IFS= read -r p; do
  [[ -n "$p" ]] && note "$(size "$p")  $p  (an unpacking left unfinished)"
done < <(by_name -name ".genacgt-untar-*" -o -name ".genacgt-index-*")
# Downloads a quit cut off beside the references: an index's .genacgt-download-<archive>, a genome's .<fasta>.download,
# each with its .pieces (4 GB of T2T's index stayed after an Uninstall on the M1, 26 November 2026).
while IFS= read -r p; do
  [[ -n "$p" ]] && note "$(size "$p")  $p  (a download left unfinished)"
done < <(by_name -name ".genacgt-download-*" -o -name ".*.fa.download*" -o -name ".*.fna.download*" -o -name ".*.fasta.download*")
# Reference genomes by the catalog's names, and minibwa's indexes: other programs use the same names (WGS Extract keeps
# hs37d5.fa, bwa's index suffixes are anyone's), so they are listed for a look, never counted as GenACGT's.
genomes=(); while IFS= read -r p; do [[ -n "$p" ]] && genomes+=("$p"); done < <(by_name \
  -name hs37d5.fa -o -name human_g1k_v37.fasta -o -name hg19.fa -o -name hg38.fa -o -name "GCA_000001405.15_GRCh38_*analysis_set.fna" \
  -o -name GRCh38_full_analysis_set_plus_decoy_hla.fa -o -name GRCh38.d1.vd1.fa -o -name "chm13v2.0*.fa" -o -name "*.mbw" -o -name "*.l2b")
# Homebrew's records of GenACGT (its formula's keg, its cask's): Uninstall of a Homebrew copy runs `brew uninstall` itself
# (17 December 2026; before, it left them: an M1's test showed `brew list` still naming GenACGT). One still here means brew
# could not run (missing, locked, failed) or the copy was not Homebrew's: `brew uninstall genacgt` (or --cask) then.
for p in /opt/homebrew/Cellar/genacgt /usr/local/Cellar/genacgt /opt/homebrew/Caskroom/genacgt /usr/local/Caskroom/genacgt; do
  [[ -e "$p" ]] && note "$(size "$p")  $p  (Homebrew still lists GenACGT: brew uninstall genacgt, or --cask)"
done
for p in "$HOME/Applications/$name.app" "/Applications/$name.app"; do
  [[ -L "$p" && ! -e "$p" ]] && note "link  $p  (points at an app that is gone)"
done

if (( ${#found} == 0 )); then
  echo "nothing of GenACGT's is left"
else
  (( quiet )) || printf '%s\n' "${found[@]}"
  echo "${#found} of GenACGT's places are still there"
fi

if (( ! quiet )); then
  # Not GenACGT's alone, so never removed by it; worth a look after an uninstall.
  downloads=("$temp"CFNetworkDownload_*.tmp(N))
  if (( ${#downloads} > 0 )); then
    echo
    echo "Unfinished downloads in the temporary folder (any app's):"
    for p in $downloads; do echo "  $(size "$p")  ${p:t}  $(/usr/bin/gzip -dc "$p" 2>/dev/null | head -c 4000 | grep -a -m1 -E '^##source=' || true)"; done
  fi
  if (( ${#genomes} > 0 )); then
    echo
    echo "Reference genomes and minibwa indexes outside GenACGT's own folders (yours, another program's, or ones you kept; GenACGT's catalog uses these names):"
    for p in $genomes; do echo "  $(size "$p")  $p"; done
  fi
  # A genome's .fai with no genome beside it (GenACGT keeps it when a genome goes to the Trash; Uninstall removes it).
  lone=(); while IFS= read -r p; do [[ -n "$p" && ! -e "${p%.fai}" ]] && lone+=("$p"); done < <(by_name \
    -name hs37d5.fa.fai -o -name human_g1k_v37.fasta.fai -o -name hg19.fa.fai -o -name hg38.fa.fai -o -name "GCA_000001405.15_GRCh38_*analysis_set.fna.fai" \
    -o -name GRCh38_full_analysis_set_plus_decoy_hla.fa.fai -o -name GRCh38.d1.vd1.fa.fai -o -name "chm13v2.0*.fa.fai")
  if (( ${#lone} > 0 )); then
    echo
    echo "A genome's index (.fai) with no genome beside it (a few kB each):"
    for p in $lone; do echo "  $(size "$p")  $p"; done
  fi
  [[ -d "$lib/Caches/pip" ]] && { echo; echo "pip's download cache, $(size "$lib/Caches/pip") (shared by every Python on this Mac; installing Cyrius filled it before 15 November 2026): $lib/Caches/pip"; }
  # Build files of someone who builds GenACGT from its source: never made by the app.
  dev=("$lib/Developer/$name"(N) "$lib/Developer/Xcode/DerivedData/$name-"*(N) "$lib/Caches/genacgt-build"(N) /tmp/GenACGT-*(N) /tmp/genacgt-*(N) $tests)
  if (( ${#dev} > 0 )); then
    echo
    echo "Build and test files (made by building GenACGT from source, not by the app):"
    for p in $dev; do echo "  $(size "$p")  $p"; done
  fi
fi
(( ${#found} == 0 ))
