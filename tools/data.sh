#!/bin/zsh
[ -r "$HOME/.config/genacgt/places.sh" ] && . "$HOME/.config/genacgt/places.sh"   # the person's places (data home, other Macs), outside the repository
# The one place for what lives on an external disk (17 December 2026, the person's rule; CLAUDE.md "Data places").
#
#   tools/data.sh list                      what the registry holds, and which of it is here as a working copy
#   tools/data.sh add NAME RELPATH "used by" [--no-sum]   register what is already in the data home (size, SHA-256 of a file)
#   tools/data.sh get NAME                  bring a working copy to the internal disk (a clone on the same disk, else rsync), checked
#   tools/data.sh path NAME                 the working copy's path (fetched first when it is not here): for scripts
#   tools/data.sh home NAME                 the path of the data in the home itself (for what is too big to copy: read in place)
#   tools/data.sh drop NAME                 remove the working copy (the home's copy stays)
#
# GENACGT_DATA_HOME  the place (from ~/.config/genacgt/places.sh): references/ validation/ test-inputs/ archives/ backup/
# GENACGT_DATA_WORK  working copies (default ~/Library/Developer/GenACGT/data, the internal disk)
# GENACGT_DATA_SSH   user@host of the Mac that holds the home: the M1 pulls over the Thunderbolt link with
#                    GENACGT_DATA_SSH=<user>@<the M5 on the Thunderbolt link> (that direction works; Pepe to the M1 does not)
# The registry is MANIFEST.tsv in the home: name, relative path, bytes, sha256 (- for a folder), used by.
set -uo pipefail
home=${GENACGT_DATA_HOME:?set it in ~/.config/genacgt/places.sh}; work=${GENACGT_DATA_WORK:-$HOME/Library/Developer/GenACGT/data}
ssh_host=${GENACGT_DATA_SSH:-}; manifest=$home/MANIFEST.tsv
die() { echo "data.sh: $*" >&2; exit 1; }
registry() { if [[ -n $ssh_host ]]; then ssh -o BatchMode=yes $ssh_host "cat '$manifest'" 2>/dev/null; else cat $manifest 2>/dev/null; fi; }
row() { registry | awk -F'\t' -v n="$1" '$1==n'; }   # one line of the registry
# A folder's size is the sum of its files' sizes, not the blocks the disk gave them (a clone and a copy differ in those).
size_of() { if [[ -d $1 ]]; then find "$1" -type f -exec stat -f %z {} + | awk '{s+=$1} END{printf "%d", s}'; else stat -f %z "$1"; fi; }

cmd=${1:-}; shift 2>/dev/null || true
case $cmd in
  list)
    printf '%-28s %10s  %-8s %s\n' NAME GB HERE "USED BY"
    registry | grep -v '^#' | while IFS=$'\t' read -r name rel bytes sum used; do
      [[ -e $work/$name ]] && here=yes || here=-
      printf '%-28s %10.2f  %-8s %s\n' "$name" "$(echo "$bytes/1073741824" | bc -l)" "$here" "$used"
    done ;;
  add)
    [[ -z ${ssh_host} ]] || die "add runs on the Mac that holds the home"
    name=${1:?name}; rel=${2:?relative path}; used=${3:-}; [[ -e $home/$rel ]] || die "$home/$rel is not there"
    [[ -f $manifest ]] || printf '# name\trelpath\tbytes\tsha256\tused by\n' > $manifest
    bytes=$(size_of "$home/$rel"); sum=-
    if [[ -f $home/$rel && ${4:-} != --no-sum ]]; then sum=$(shasum -a 256 "$home/$rel" | cut -d' ' -f1); fi
    awk -F'\t' -v n="$name" '$1!=n' $manifest > $manifest.new
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$rel" "$bytes" "$sum" "$used" >> $manifest.new && mv $manifest.new $manifest
    echo "registered $name ($rel, $bytes bytes)" ;;
  get|path)
    name=${1:?name}; line=$(row $name); [[ -n $line ]] || die "$name is not in the registry"
    IFS=$'\t' read -r _ rel bytes sum used <<< "$line"
    dest=$work/$name
    if [[ ! -e $dest ]]; then
      mkdir -p $work
      echo "bringing $name to $work ($(printf '%.1f' "$(echo "$bytes/1073741824" | bc -l)") GB)" >&2
      # A folder is copied by its contents (a trailing slash), else rsync makes <dest>/<name>/ inside <dest>.
      src="$home/$rel"; [[ -n $ssh_host || -d $src ]] && src="$src/"; dst="$dest.part"
      if [[ -n $ssh_host ]]; then
        isdir=$(ssh -o BatchMode=yes $ssh_host "test -d '$home/$rel' && echo yes"); [[ $isdir == yes ]] || src="$home/$rel"
        rsync -a --partial --inplace "$ssh_host:$src" "$dst" >&2 || die "rsync failed"
      elif [[ $(stat -f %d "$home") == $(stat -f %d "$work") ]]; then cp -cR "$home/$rel" "$dest.part" || die "clone failed"
      else rsync -a --partial --inplace "$src" "$dst" >&2 || die "rsync failed"; fi
      [[ $(size_of "$dest.part") == $bytes ]] || { rm -rf "$dest.part"; die "$name: the copy's size differs from the registry"; }
      if [[ $sum != - && -f $dest.part ]]; then [[ $(shasum -a 256 "$dest.part" | cut -d' ' -f1) == $sum ]] || { rm -rf "$dest.part"; die "$name: SHA-256 differs"; }; fi
      mv "$dest.part" "$dest"
    fi
    echo $dest ;;
  home)
    name=${1:?name}; line=$(row $name); [[ -n $line ]] || die "$name is not in the registry"
    IFS=$'\t' read -r _ rel _ <<< "$line"; echo "$home/$rel" ;;
  drop)
    name=${1:?name}; [[ -e $work/$name ]] || { echo "$name is not here"; exit 0; }
    rm -rf "$work/$name" && echo "dropped $name" ;;
  *) sed -n '2,18p' $0 | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
