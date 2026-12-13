#!/bin/zsh
# Copies the genomics command-line tools into BundledResources/, with every
# non-system library they load, and rewrites the library paths so the tools
# run from inside GenACGT.app on any Mac (no MacPorts or Homebrew needed).
# Then runs ./build.sh with the same flags.
#
# Usage: scripts/bundle_binaries.sh                 bundle the default tools, build, install
#        scripts/bundle_binaries.sh --open          ... and open the new build
#        scripts/bundle_binaries.sh --no-build      bundle only
#        TOOLS="samtools bwa" scripts/bundle_binaries.sh
#        OPTIONAL_TOOLS="…" are bundled only when installed (none by default)
#        TOOL_PREFIX=/opt/homebrew scripts/bundle_binaries.sh   take tools from one prefix
#        MINIBWA_BIN=/path/to/minibwa scripts/bundle_binaries.sh  a minibwa built with its GPL'd bwtgen
#        SAMTOOLS_RS_DIR=/path scripts/bundle_binaries.sh  samtools-rs from a folder (samtools and bcftools, or bin/ with
#                                                          them), not from its release
#        SAMTOOLS_RS=0 scripts/bundle_binaries.sh         without samtools-rs
#
# minibwa comes from its source, not Homebrew: Homebrew builds it gpl=0, without `index -l`, and below 64 GB the
# default index builder swaps for an hour or more where -l takes about 40 minutes (IndexTime). The pinned commit
# is built once into ~/Library/Caches/genacgt-build; mapping is the same either way. The binary is then
# GPL-3 as a whole (bwtgen GPL-2.0-or-later with libsais' Apache-2.0), like bwa beside it. Without git or the Command Line Tools, Homebrew's is bundled instead.
#
# samtools, bcftools, htslib, and bwa are built from their upstream release tarballs with TOOL_PREFIX pointing at
# that build's prefix (MACOSX_DEPLOYMENT_TARGET=26.0, --disable-libcurl and libdeflate 1.27 linked in for htslib): the commands
# are in docs/TOOLS.md.
# Upgrading means changing the pins below, building again, and checking the result on HG002 (docs/VALIDATION.md).
#
# Layout:  BundledResources/bin/<tool>    load libraries from @executable_path/../lib
#          BundledResources/lib/<lib>     load each other from @loader_path
#          BundledResources/samtools-rs/  bin/samtools and bin/bcftools (experimental, optional), its licence and notices
#          BundledResources/MANIFEST.txt  tool, version, source path (this Mac's; not shipped)
#          BundledResources/upstream.tsv  tool, version, upstream release page (shipped; the Tools window links it)
set -euo pipefail
here=${0:A:h:h}
dest="$here/BundledResources"
tools=(${=TOOLS:-samtools bcftools bwa minibwa})
# Bundled when installed, skipped otherwise. None now: bwa-mem2 stood here until minibwa proved faster and as exact.
optional=(${=OPTIONAL_TOOLS:-})
build_args=()
build=1
for arg in "$@"; do
  case $arg in
    --no-build) build=0 ;;
    *) build_args+=("$arg") ;;
  esac
done

# Libraries macOS provides: never copied.
is_system() { [[ $1 == /usr/lib/* || $1 == /System/* ]]; }

# The upstream versions GenACGT is built and validated with. Each bundled tool must report its pin (checked below),
# and the Tools window links to the page of the pinned release (upstream.tsv).
samtools_release=1.25
bcftools_release=1.25
bwa_release=0.7.19
# minibwa's master at r429 (no tag yet; v0.7 is r421): MINIBWA_BIN, else built once from GitHub, with its GPL'd bwtgen
# for `minibwa index -l`.
minibwa_commit=18bd00a
# samtools-rs (experimental, off in the app until the person turns it on; docs/TOOLS.md): a Rust port of samtools and
# bcftools 1.25, one program under two names (it acts as the name it is run by), for the whole-genome gVCF's pieces. From
# its release for macOS arm64, checked against the SHA-256 below, or from SAMTOOLS_RS_DIR. Optional: with no SHA-256
# pinned, or no download, it is left out and the app makes the gVCF with bcftools.
samtools_rs_release=0.1.1
samtools_rs_asset=samtools-rs-$samtools_rs_release-macos-arm64.tar.gz
samtools_rs_url=https://github.com/gecube/samtools-rs/releases/download/v$samtools_rs_release/$samtools_rs_asset
# The SHA-256 of $samtools_rs_asset, as its .sha256 beside it on the release says.
samtools_rs_sha256=1e04f95c3e8b1618d8ecf97d816397251d7bbbdc1d057e4974ef48840c1900cd
upstream_of() {
  case $1 in
    samtools) echo "https://github.com/samtools/samtools/releases/tag/$samtools_release" ;;
    bcftools) echo "https://github.com/samtools/bcftools/releases/tag/$bcftools_release" ;;
    bwa) echo "https://github.com/lh3/bwa/releases/tag/v$bwa_release" ;;
    minibwa) echo "https://github.com/lh3/minibwa/commit/$minibwa_commit" ;;
    samtools-rs) echo "https://github.com/gecube/samtools-rs/releases/tag/v$samtools_rs_release" ;;
  esac
}
# Built for the macOS the app says it runs on (Info.plist.in), not for this Mac's own: a minibwa built on macOS 27.2
# without a target asked for 27.2, and build.sh then had to raise the whole app's minimum to it.
minibwa_target=$(plutil -extract LSMinimumSystemVersion raw "$here/Info.plist.in" 2>/dev/null || echo 26.0)
minibwa_from_source() {
  if [[ -n "${MINIBWA_BIN:-}" ]]; then echo "${MINIBWA_BIN:A}"; return; fi
  local dir="$HOME/Library/Caches/genacgt-build/minibwa-$minibwa_commit-macos$minibwa_target"
  if [[ ! -x "$dir/minibwa" ]]; then
    rm -rf "$dir"; mkdir -p "${dir:h}"
    { git clone -q https://github.com/lh3/minibwa.git "$dir" && git -C "$dir" checkout -q "$minibwa_commit" \
        && MACOSX_DEPLOYMENT_TARGET=$minibwa_target make -C "$dir" -j8 omp=0 > "$dir.build.log" 2>&1; } || { rm -rf "$dir"; return; }
  fi
  # A build without bwtgen says so for -l.
  "$dir/minibwa" index -l 2>&1 | grep -q "not compiled" && return
  echo "$dir/minibwa"
}
# The folder holding samtools-rs' samtools and bcftools: SAMTOOLS_RS_DIR, else its release (downloaded once into
# ~/Library/Caches/genacgt-build, its SHA-256 checked each time), else none. A download that is not the pinned SHA-256
# fails, and the script stops before anything is bundled.
samtools_rs_folder() {
  local dir
  if [[ -n "${SAMTOOLS_RS_DIR:-}" ]]; then
    dir=${SAMTOOLS_RS_DIR:A}
    [[ -x $dir/bin/bcftools ]] && dir=$dir/bin
    [[ -x $dir/samtools && -x $dir/bcftools ]] || { echo "SAMTOOLS_RS_DIR: no samtools and bcftools in $dir" >&2; return 1; }
    echo "$dir"; return 0
  fi
  local hex='^[0-9a-f]{64}$'
  if [[ ! $samtools_rs_sha256 =~ $hex ]]; then
    echo "  skip samtools-rs: no SHA-256 pinned for $samtools_rs_release yet (optional; SAMTOOLS_RS_DIR takes a folder)" >&2; return 0
  fi
  local cache="$HOME/Library/Caches/genacgt-build/samtools-rs-$samtools_rs_release"
  local tarball="$cache/$samtools_rs_asset"
  mkdir -p "$cache"
  if [[ ! -f $tarball ]]; then
    if ! curl -fsSL --retry 3 -o "$tarball.part" "$samtools_rs_url"; then
      rm -f "$tarball.part"; echo "  skip samtools-rs: could not download $samtools_rs_url (optional)" >&2; return 0
    fi
    mv "$tarball.part" "$tarball"
  fi
  local sum
  sum=$(shasum -a 256 "$tarball" | awk '{print $1}')
  if [[ $sum != "$samtools_rs_sha256" ]]; then
    rm -f "$tarball"
    echo "samtools-rs: $samtools_rs_asset has SHA-256 $sum, the pin is $samtools_rs_sha256" >&2; return 1
  fi
  rm -rf "$cache/unpacked"; mkdir -p "$cache/unpacked"
  tar -xzf "$tarball" -C "$cache/unpacked" || return 1
  dir="$cache/unpacked/${samtools_rs_asset%.tar.gz}/bin"
  [[ -x $dir/samtools && -x $dir/bcftools ]] || { echo "samtools-rs: $samtools_rs_asset has no bin/samtools and bin/bcftools" >&2; return 1; }
  echo "$dir"
}

# Finds a tool: TOOL_PREFIX/bin first, then PATH.
find_tool() {
  local name=$1
  if [[ -n "${TOOL_PREFIX:-}" && -x "$TOOL_PREFIX/bin/$name" ]]; then echo "$TOOL_PREFIX/bin/$name"; return; fi
  command -v "$name" 2>/dev/null || true
}

# The libraries a Mach-O file loads (skips its own id line for dylibs).
deps_of() {
  local file=$1 self=""
  [[ $file == *.dylib ]] && self=$(otool -D "$file" | tail -n +2 | head -1)
  otool -L "$file" | tail -n +2 | awk '{print $1}' | while read -r dep; do
    [[ -n $self && $dep == "$self" ]] && continue
    echo "$dep"
  done
}

# @rpath/@loader_path references resolved against the file that loads them.
resolve_dep() {
  local dep=$1 from=$2
  case $dep in
    @loader_path/*|@executable_path/*) echo "${from:h}/${dep#*/}" ;;
    @rpath/*)
      local rpath
      for rpath in $(otool -l "$from" | awk '/LC_RPATH/{f=1} f&&/ path /{print $2; f=0}'); do
        rpath=${rpath/@loader_path/${from:h}}
        rpath=${rpath/@executable_path/${from:h}}
        [[ -f "$rpath/${dep#@rpath/}" ]] && { echo "$rpath/${dep#@rpath/}"; return; }
      done
      echo "" ;;
    *) echo "$dep" ;;
  esac
}

# Every tool is found before anything is removed: a missing one leaves the bundle as it was. minibwa counts when it can
# be built from its pinned commit, as it is below, so docs/TOOLS.md's prefix of samtools, bcftools and bwa is enough
# (13 December 2026: with that prefix and no Homebrew minibwa, the check stopped at "missing: minibwa").
missing() { echo "missing: $1 (build it as docs/TOOLS.md says and set TOOL_PREFIX to its prefix, or install it)"; exit 1; }
for name in $tools; do
  if [[ $name == minibwa && -n $(minibwa_from_source) ]]; then continue; fi
  [[ -n $(find_tool "$name") ]] || missing "$name"
done
# samtools-rs too (a download that fails its SHA-256 stops here); none is no failure.
samtools_rs=""
if [[ ${SAMTOOLS_RS:-1} != 0 ]]; then
  samtools_rs=$(samtools_rs_folder) || exit 1
fi

echo "bundling into $dest"
rm -rf "$dest/bin" "$dest/lib" "$dest/samtools-rs"
mkdir -p "$dest/bin" "$dest/lib"
manifest=("# Generated by scripts/bundle_binaries.sh on $(date '+%Y-%m-%d %H:%M')" "# tool<TAB>version<TAB>source")
upstream_lines=("# Generated by scripts/bundle_binaries.sh on $(date '+%Y-%m-%d %H:%M')" "# tool<TAB>version<TAB>upstream page")

typeset -A copied   # library basename -> source path
queue=()

for name in $optional; do
  [[ -n $(find_tool "$name") ]] && tools+=("$name") || echo "  skip $name (not installed; optional)"
done

typeset -A source_of   # tool -> the file it was copied from (minibwa: the folder it was built in, for release_sources.sh)
for name in $tools; do
  src=$(find_tool "$name")
  if [[ $name == minibwa ]]; then
    built=$(minibwa_from_source)
    if [[ -n $built ]]; then src=$built; else echo "  minibwa from source failed: Homebrew's, without index -l"; fi
  fi
  if [[ -z $src ]]; then missing "$name"; fi
  real=${src:A}
  file -b "$real" | grep -q "Mach-O" || { echo "not a program: $real"; exit 1; }
  cp -X "$real" "$dest/bin/$name"
  chmod 755 "$dest/bin/$name"
  source_of[$name]=$real
  # minibwa's source is the folder it was built in (release_sources.sh packs it); the others' is the file.
  [[ $name == minibwa ]] && source_of[$name]=${real:h}
  queue+=("$real")
  echo "  tool $name <- $real"
done

# samtools-rs into a folder of its own: the app finds samtools and bcftools by name and must never take these for them.
# It loads only macOS's own libraries (checked below with the others), so nothing is copied or rewritten for it.
if [[ -n $samtools_rs ]]; then
  mkdir -p "$dest/samtools-rs/bin"
  for name in samtools bcftools; do
    file -b "$samtools_rs/$name" | grep -q "Mach-O" || { echo "not a program: $samtools_rs/$name"; exit 1; }
    cp -X "$samtools_rs/$name" "$dest/samtools-rs/bin/$name"
    chmod 755 "$dest/samtools-rs/bin/$name"
  done
  # Its licence and notices go with it, as its release has them: MIT; the htslib, samtools and bcftools code it is derived
  # from (THIRD_PARTY_NOTICES.md); the Rust crates and libdeflate compiled into it, with their licence texts
  # (THIRD_PARTY_LICENSES.txt).
  for f in LICENSE THIRD_PARTY_NOTICES.md THIRD_PARTY_LICENSES.txt CONFORMANCE; do
    if [[ -f ${samtools_rs:h}/$f ]]; then cp -X "${samtools_rs:h}/$f" "$dest/samtools-rs/$f"; fi
  done
  echo "  tool samtools-rs <- $samtools_rs"
fi

# Walk the dependency graph: every non-system library, once.
while (( ${#queue} )); do
  file=$queue[1]; queue=("${(@)queue[2,-1]}")
  for dep in $(deps_of "$file"); do
    is_system "$dep" && continue
    lib_path=$(resolve_dep "$dep" "$file")
    [[ -n $lib_path && -f $lib_path ]] || { echo "cannot find $dep (needed by $file)"; exit 1; }
    base=${dep:t}
    [[ -n ${copied[$base]:-} ]] && continue
    copied[$base]=$lib_path
    cp -X "${lib_path:A}" "$dest/lib/$base"
    chmod 644 "$dest/lib/$base"
    queue+=("${lib_path:A}")
  done
done
echo "  ${#copied} libraries"

# Point every reference at the bundled copies, then sign (install_name_tool breaks signatures).
rewrite() {
  local file=$1 prefix=$2
  local changes=()
  for dep in $(deps_of "$file"); do
    is_system "$dep" && continue
    changes+=(-change "$dep" "$prefix/${dep:t}")
  done
  [[ $file == *.dylib ]] && changes+=(-id "@loader_path/${file:t}")
  (( ${#changes} )) && install_name_tool "${changes[@]}" "$file" 2>&1 | grep -v "invalidate the code signature" || true
  # Drop rpaths that point outside the bundle.
  for rpath in $(otool -l "$file" | awk '/LC_RPATH/{f=1} f&&/ path /{print $2; f=0}'); do
    [[ $rpath == @* ]] || install_name_tool -delete_rpath "$rpath" "$file" 2>/dev/null || true
  done
  codesign --force --sign - "$file" 2>&1 | grep -v "replacing existing signature" || true
}
for lib in "$dest"/lib/*(N); do rewrite "$lib" "@loader_path"; done
for bin in "$dest"/bin/*(N); do rewrite "$bin" "@executable_path/../lib"; done

# htslib links libcurl only to open http(s)/S3 files, which GenACGT never does. macOS ships libcurl 4
# with the same ABI, so libhts uses /usr/lib/libcurl.4.dylib and the bundled curl and everything only it
# loads (OpenSSL, nghttp2, idn2, psl, unistring, iconv, intl, brotli, zstd; about 10 MB) are dropped.
hts="$dest/lib/libhts.3.dylib"
if [[ -f $hts ]] && [[ -f /usr/lib/libcurl.4.dylib || -n "$(dyld_info -platform /usr/lib/libcurl.4.dylib 2>/dev/null)" ]]; then
  install_name_tool -change "@loader_path/libcurl.4.dylib" /usr/lib/libcurl.4.dylib "$hts" 2>&1 | grep -v "invalidate the code signature" || true
  codesign --force --sign - "$hts" 2>&1 | grep -v "replacing existing signature" || true
  # Drop every library nothing left in bin/ or lib/ loads, until none is left to drop.
  while true; do
    used=$(for f in "$dest"/bin/* "$dest"/lib/*(N); do deps_of "$f"; done | sed -n 's|^@[a-z_]*path/\(\.\./lib/\)\{0,1\}||p' | sort -u)
    orphans=()
    for lib in "$dest"/lib/*(N); do
      grep -qx "${lib:t}" <<< "$used" || orphans+=("$lib")
    done
    (( ${#orphans} )) || break
    rm -f "${orphans[@]}"
  done
  echo "  $(ls "$dest/lib" | wc -l | tr -d ' ') libraries after dropping curl's"
fi

# Check: nothing outside the bundle or the system, and every tool starts with a bare environment.
leaks=$(for f in "$dest"/bin/* "$dest"/lib/*(N) "$dest"/samtools-rs/bin/*(N); do deps_of "$f"; done | grep -vE '^(/usr/lib/|/System/|@executable_path/|@loader_path/)' | sort -u || true)
if [[ -n $leaks ]]; then echo "still linked outside the bundle:"; echo "$leaks"; exit 1; fi

for name in $tools; do
  version_of() { print -r -- "$1" | grep -m1 -iE '^version:|[0-9]+\.[0-9]+' | sed 's/^[[:space:]]*//' || true; }
  out=$(env -i PATH=/usr/bin:/bin "$dest/bin/$name" --version 2>&1 || true)
  if [[ $out == *"Library not loaded"* ]]; then echo "FAIL $name: $out"; exit 1; fi
  version=$(version_of "$out")
  if [[ -z $version ]]; then
    # minibwa: "minibwa version".
    out=$(env -i PATH=/usr/bin:/bin "$dest/bin/$name" version 2>&1 || true)
    version=$(version_of "$out")
  fi
  if [[ -z $version ]]; then
    # Tools like bwa print their version in the usage text.
    out=$(env -i PATH=/usr/bin:/bin "$dest/bin/$name" 2>&1 || true)
    if [[ $out == *"Library not loaded"* ]]; then echo "FAIL $name: $out"; exit 1; fi
    version=$(version_of "$out")
  fi
  [[ -n $version ]] || version="unknown"
  echo "  ok $name: $version"
  case $name in
    samtools) want=$samtools_release ;; bcftools) want=$bcftools_release ;; bwa) want=$bwa_release ;; *) want= ;;
  esac
  if [[ -n $want && $version != *"$want"* ]]; then echo "  WARNING: $name reports $version, the pin is $want"; fi
  manifest+=("$name"$'\t'"$version"$'\t'"${source_of[$name]:-$(find_tool "$name")}")
  # Shipped with the app (build.sh copies it; MANIFEST.txt has this Mac's paths and stays out).
  [[ -n $(upstream_of "$name") ]] && upstream_lines+=("$name"$'\t'"$version"$'\t'"$(upstream_of "$name")")
done
# samtools-rs: both names start with a bare environment, and each says it is the port at its pin, acting as its name.
if [[ -n $samtools_rs ]]; then
  for name in samtools bcftools; do
    out=$(env -i PATH=/usr/bin:/bin "$dest/samtools-rs/bin/$name" --version 2>&1 || true)
    if [[ $out == *"Library not loaded"* ]]; then echo "FAIL samtools-rs $name: $out"; exit 1; fi
    version=${${(f)out}[1]:-unknown}
    echo "  ok samtools-rs $name: $version"
    if [[ $version != "$name "*"(samtools-rs $samtools_rs_release)" ]]; then
      echo "  WARNING: samtools-rs as $name reports $version, the pin is $samtools_rs_release"
    fi
  done
  manifest+=("samtools-rs"$'\t'"$version"$'\t'"$samtools_rs")
  upstream_lines+=("samtools-rs"$'\t'"$version"$'\t'"$(upstream_of samtools-rs)")
fi
print -l -- $manifest > "$dest/MANIFEST.txt"
print -l -- $upstream_lines > "$dest/upstream.tsv"
echo "bundled $(ls "$dest/bin" | wc -l | tr -d ' ') tools${samtools_rs:+ and samtools-rs}, $(ls "$dest/lib" | wc -l | tr -d ' ') libraries, $(du -sh "$dest" | cut -f1)"

if (( build )); then
  "$here/build.sh" "${build_args[@]}"
fi
