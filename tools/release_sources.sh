#!/bin/zsh
# The source of every program GenACGT.app carries as a binary, for a GitHub release: all of them are MIT, so
# none is owed, and GenACGT (GPL-3.0) hands out the source of everything it carries all the same.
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

samtools=$(version samtools); bcftools=$(version bcftools)
bwa_mem4=$(version bwa-mem4)
bwa_mem4_commit=$(awk -F'\t' '$1 == "bwa-mem4" { n = split($3, p, "/"); print p[n] }' "$here/BundledResources/upstream.tsv")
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
  # The caches folder is swept now and then: a clean checkout of the same commit is the same source (23 December 2026).
  if [[ -z "$minibwa_src" ]]; then
    fresh=$(mktemp -d); trap 'rm -rf "$fresh"' EXIT
    git clone -q https://github.com/lh3/minibwa.git "$fresh/minibwa-$minibwa_commit" && git -C "$fresh/minibwa-$minibwa_commit" checkout -q "$minibwa_commit"
    fits "$fresh/minibwa-$minibwa_commit" && minibwa_src="$fresh/minibwa-$minibwa_commit"
  fi
  [[ -n "$minibwa_src" ]] || { echo "minibwa's commit $minibwa_commit is not the source of the bundled minibwa $minibwa: bundle it again with scripts/bundle_binaries.sh" >&2; exit 1; }
fi

# Release tarballs: samtools' and bcftools' each hold the htslib they were built with.
urls=(
  "https://github.com/samtools/samtools/releases/download/$samtools/samtools-$samtools.tar.bz2"
  "https://github.com/samtools/bcftools/releases/download/$bcftools/bcftools-$bcftools.tar.bz2"
  "https://github.com/samtools/htslib/releases/download/$samtools/htslib-$samtools.tar.bz2"
  "https://github.com/IPNP-BIPN/bwa-mem4/archive/$bwa_mem4_commit.tar.gz"
  # Inside htslib (MIT: no source is owed, packed so every bundled binary's source is in one place).
  "https://github.com/ebiggers/libdeflate/archive/refs/tags/v1.27.tar.gz"
)
# samtools-rs (MIT), when it is bundled: the source of its tag.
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
  # A tag's archive is only called v1.27.tar.gz: named by its project (libdeflate-1.27.tar.gz); a commit's likewise.
  file=${url:t}
  [[ $url == */archive/refs/tags/v* ]] && file="${${url%/archive/*}:t}-${file#v}"
  [[ $url == */archive/$bwa_mem4_commit.tar.gz ]] && file="bwa-mem4-$bwa_mem4-$file"
  echo "fetching $file"
  curl -fsS -L --retry 3 -o "$out/$file" "$url"
done
# minibwa: the very folder the bundled binary was built from (local changes included), without its build products.
# Named by its release and commit: upstream's own MB_VERSION between tags ends in "-dirty" (r429: "0.7-r429-dirty", in
# lh3's committed minibwa.h), which in a file name reads as local changes; the folder is a clean checkout of the commit.
[[ -d "$minibwa_src" ]] || { echo "minibwa's source folder is not here: $minibwa_src" >&2; exit 1; }
minibwa_name=${minibwa%-dirty}${minibwa_commit:+-$minibwa_commit}
tar -C "${minibwa_src:h}" -cjf "$out/minibwa-$minibwa_name-source.tar.bz2" \
    --exclude '*.o' --exclude '*.a' --exclude 'minibwa' --exclude '.git' "${minibwa_src:t}"
# How the binaries were made and what they are.
cp "$here/scripts/bundle_binaries.sh" "$here/Licenses/NOTICES.txt" "$out/"
# GenACGT's changes to bwa-mem4, and to samtools-rs' minibwa when the bundled one has them.
cp "$here/scripts/patches/bwa-mem4-$bwa_mem4.patch" "$out/"
if [[ -n $samtools_rs ]] && grep -q "^samtools-rs minibwa" "$manifest"; then cp "$here/scripts/patches/samtools-rs-$samtools_rs-minibwa.patch" "$out/"; fi
# Without this Mac's folders: only where each program came from.
sed -E -e "s#$HOME/\.claude/[^	]*/(samtools-rs-[^/]*)/bin#its own release: \\1#" -e "s#$HOME#~#g" "$manifest" > "$out/MANIFEST.txt"
(cd "$out" && shasum -a 256 *.tar.bz2 *.tar.gz > SHA256SUMS)
echo "sources for the release in $out:"
ls -lh "$out"
