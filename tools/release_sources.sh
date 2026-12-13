#!/bin/zsh
# The source of every program GenACGT.app carries as a binary, for a GitHub release: the GPL asks that whoever hands out
# bwa and minibwa (GPL-3.0 as built) hands out their source too, and the MIT tools' source goes along for completeness.
# Reads BundledResources/MANIFEST.txt (written by scripts/bundle_binaries.sh) for the versions and minibwa's source folder.
#
# Usage: tools/release_sources.sh [out folder]   (default: ./release-sources; attach its files to the release)
#        tools/release_sources.sh --check        only checks that every source can be fetched (nothing is written)
set -euo pipefail
here=${0:A:h:h}
manifest="$here/BundledResources/MANIFEST.txt"
[[ -f "$manifest" ]] || { echo "no $manifest: run scripts/bundle_binaries.sh first" >&2; exit 1; }
check=false
out="$here/release-sources"
if [[ "${1:-}" == "--check" ]]; then check=true; elif [[ -n "${1:-}" ]]; then out=$1; fi

version() { awk -F'\t' -v t="$1" '$1 == t { print $2 }' "$manifest" | grep -oE '[0-9]+(\.[0-9]+)+(-r[0-9]+)?' | head -1; }
place() { awk -F'\t' -v t="$1" '$1 == t { print $3 }' "$manifest"; }

samtools=$(version samtools); bcftools=$(version bcftools); bwa=$(version bwa)
# bwa reports 0.7.19-r1273; its release is named 0.7.19 (GitHub's tag archive: bwa publishes no tarball asset).
bwa=${bwa%%-r*}
# minibwa's line: "0.7-r429	<its source folder> (built for macOS 26.0)". The source handed out must be the one the
# shipped binary was built from: its MB_VERSION is the binary's own `minibwa version`, and a git checkout sits at the
# commit upstream.tsv names (a MANIFEST written by an earlier bundling once named r421's folder for an r429 binary).
minibwa=$("$here/BundledResources/bin/minibwa" version 2>/dev/null || true)
[[ -n "$minibwa" ]] || { echo "no bundled minibwa to read the version of: run scripts/bundle_binaries.sh first" >&2; exit 1; }
minibwa_commit=$(awk -F'\t' '$1 == "minibwa" { n = split($3, p, "/"); print p[n] }' "$here/BundledResources/upstream.tsv")
fits() {
  [[ -f "$1/minibwa.h" ]] && grep -q "MB_VERSION \"$minibwa\"" "$1/minibwa.h" || return 1
  [[ -z "$minibwa_commit" || ! -d "$1/.git" ]] || [[ $(git -C "$1" rev-parse HEAD) == "$minibwa_commit"* ]]
}
minibwa_src=$(place minibwa | sed -E 's/ \(built for .*\)$//')
if ! fits "$minibwa_src"; then
  # scripts/bundle_binaries.sh builds the pinned commit here.
  minibwa_src=""
  for dir in ~/Library/Caches/genacgt-build/minibwa-${minibwa_commit}-macos*(N/); do fits "$dir" && { minibwa_src=$dir; break; }; done
  [[ -n "$minibwa_src" ]] || { echo "no source folder of minibwa $minibwa (commit $minibwa_commit) found: build it with scripts/bundle_binaries.sh" >&2; exit 1; }
fi

# Release tarballs: samtools' and bcftools' each hold the htslib they were built with.
urls=(
  "https://github.com/samtools/samtools/releases/download/$samtools/samtools-$samtools.tar.bz2"
  "https://github.com/samtools/bcftools/releases/download/$bcftools/bcftools-$bcftools.tar.bz2"
  "https://github.com/samtools/htslib/releases/download/$samtools/htslib-$samtools.tar.bz2"
  "https://github.com/lh3/bwa/archive/refs/tags/v$bwa.tar.gz"
  # Inside htslib (MIT: no source is owed, packed so every bundled binary's source is in one place).
  "https://github.com/ebiggers/libdeflate/archive/refs/tags/v1.27.tar.gz"
)
# samtools-rs (MIT, experimental), when it is bundled: the source of its tag.
samtools_rs=$(awk -F'\t' '$1 == "samtools-rs" { print $2 }' "$manifest" | grep -oE 'samtools-rs [0-9.]+' | cut -d' ' -f2 || true)
if [[ -n $samtools_rs ]]; then urls+=("https://github.com/gecube/samtools-rs/archive/refs/tags/v$samtools_rs.tar.gz"); fi

if $check; then
  for url in $urls; do
    code=$(curl -sS -o /dev/null -I -L -w '%{http_code}' "$url")
    echo "$code $url"
    [[ "$code" == 200 ]] || exit 1
  done
  [[ -d "$minibwa_src" ]] || { echo "minibwa's source folder is not here: $minibwa_src" >&2; exit 1; }
  echo "200 $minibwa_src (minibwa $minibwa, packed from the folder it was built from)"
  exit 0
fi

mkdir -p "$out"
for url in $urls; do
  echo "fetching ${url:t}"
  curl -fsS -L --retry 3 -o "$out/${url:t}" "$url"
done
# minibwa: the very folder the bundled binary was built from (local changes included), without its build products.
# Named by its release and commit: upstream's own MB_VERSION between tags ends in "-dirty" (r429: "0.7-r429-dirty", in
# lh3's committed minibwa.h), which in a file name reads as local changes; the folder is a clean checkout of the commit.
[[ -d "$minibwa_src" ]] || { echo "minibwa's source folder is not here: $minibwa_src" >&2; exit 1; }
minibwa_name=${minibwa%-dirty}${minibwa_commit:+-$minibwa_commit}
tar -C "${minibwa_src:h}" -cjf "$out/minibwa-$minibwa_name-source.tar.bz2" \
    --exclude '*.o' --exclude '*.a' --exclude 'minibwa' --exclude '.git' "${minibwa_src:t}"
# How the binaries were made and what they are.
cp "$here/scripts/bundle_binaries.sh" "$manifest" "$here/Licenses/NOTICES.txt" "$out/"
(cd "$out" && shasum -a 256 *.tar.bz2 *.tar.gz > SHA256SUMS)
echo "sources for the release in $out:"
ls -lh "$out"
