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
#        MINIBWA_BIN=/path/to/minibwa scripts/bundle_binaries.sh  a minibwa of your own build
#        SAMTOOLS_RS_DIR=/path scripts/bundle_binaries.sh   samtools-rs as its release unpacks (bin/ and its notices beside)
#        SAMTOOLS_RS=0 scripts/bundle_binaries.sh           without samtools-rs: the C programs run everything
#        SAMTOOLS_RS_PATCH=0 …                              samtools-rs' own minibwa, without scripts/patches (else built here
#                                                            with them, by cargo)
#
# minibwa and samtools-rs come from their source, each at its pinned commit, built once into ~/Library/Caches/genacgt-build.
# minibwa: with gpl=0, so without bwtgen and QSufSort; the program is MIT with libsais (Apache-2.0) and mimalloc (MIT) in it.
# They serve only `index -l`, which samtools-rs' minibwa does with a builder of its own (IndexTime); mapping is the same byte
# for byte. Without git or the Command Line Tools, Homebrew's (gpl=0 too) is bundled instead.
# samtools-rs and bwa-mem4: with Rust's cargo (https://rustup.rs); bwa-mem4 with GenACGT's changes (scripts/patches).
#
# samtools, bcftools, and htslib are built from their upstream release tarballs with TOOL_PREFIX pointing at
# that build's prefix (MACOSX_DEPLOYMENT_TARGET=26.0, --disable-libcurl and libdeflate 1.27 linked in for htslib): the commands
# are in docs/TOOLS.md.
# Upgrading means changing the pins below, building again, and checking the result on HG002 (docs/VALIDATION.md).
#
# Layout:  BundledResources/bin/<tool>    load libraries from @executable_path/../lib
#          BundledResources/lib/<lib>     load each other from @loader_path
#          BundledResources/samtools-rs/  samtools-rs (docs/TOOLS.md): bin/samtools, bin/bcftools, bin/minibwa, its licence and notices
#          BundledResources/MANIFEST.txt  tool, version, source path (this Mac's; not shipped)
#          BundledResources/upstream.tsv  tool, version, upstream release page (shipped; the Tools window links it)
set -euo pipefail
here=${0:A:h:h}
dest="$here/BundledResources"
tools=(${=TOOLS:-samtools bcftools bwa-mem4 minibwa})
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
# bwa-mem4 (bwa mem in Rust, the same records): master past v4.5.0, with GenACGT's patch: BWA_MEM4_BIN, else built once.
bwa_mem4_release=4.5.0
bwa_mem4_commit=a7d3129
# minibwa's master at r429 (no tag yet; v0.7 is r421): MINIBWA_BIN, else built once from GitHub.
minibwa_commit=18bd00a
# samtools-rs: the tag v0.2.3. Its programs run in the C ones' place, so they are bundled together.
samtools_rs_release=0.2.3
samtools_rs_commit=8423fa9
upstream_of() {
  case $1 in
    samtools) echo "https://github.com/samtools/samtools/releases/tag/$samtools_release" ;;
    bcftools) echo "https://github.com/samtools/bcftools/releases/tag/$bcftools_release" ;;
    bwa-mem4) echo "https://github.com/IPNP-BIPN/bwa-mem4/commit/$bwa_mem4_commit" ;;
    minibwa) echo "https://github.com/lh3/minibwa/commit/$minibwa_commit" ;;
    samtools-rs) echo "https://github.com/gecube/samtools-rs/releases/tag/v$samtools_rs_release" ;;
  esac
}
# Built for the macOS the app says it runs on (Info.plist.in), not for this Mac's own: a minibwa built on macOS 27.2
# without a target asked for 27.2, and build.sh then had to raise the whole app's minimum to it.
minibwa_target=$(plutil -extract LSMinimumSystemVersion raw "$here/Info.plist.in" 2>/dev/null || echo 26.0)
# One program's source at a commit, built once: built <folder> <repository> <commit> <the file it makes> <command…>
# The command runs inside the folder, its output in <folder>.build.log; a build that fails leaves no folder behind.
built() {
  local dir=$1 repository=$2 commit=$3 product=$4; shift 4
  [[ -x $dir/$product ]] && return 0
  echo "  building ${repository:t:r} at $commit, once" >&2
  rm -rf "$dir"; mkdir -p "${dir:h}"
  ( git clone -q "$repository" "$dir" && cd "$dir" && git checkout -q "$commit" && MACOSX_DEPLOYMENT_TARGET=$minibwa_target "$@" ) \
    > "$dir.build.log" 2>&1 && [[ -x $dir/$product ]] && return 0
  rm -rf "$dir"; return 1
}
cache="$HOME/Library/Caches/genacgt-build"
minibwa_from_source() {
  if [[ -n "${MINIBWA_BIN:-}" ]]; then echo "${MINIBWA_BIN:A}"; return; fi
  local dir="$cache/minibwa-$minibwa_commit-mit-macos$minibwa_target"
  if built "$dir" https://github.com/lh3/minibwa.git "$minibwa_commit" minibwa make -j8 omp=0 gpl=0; then echo "$dir/minibwa"; fi
}
# bwa-mem4 with GenACGT's changes. target-cpu is set here: the source's own .cargo/config.toml says native, and a program
# built so on an M5 would not start on an M1.
bwa_mem4_patch="$here/scripts/patches/bwa-mem4-$bwa_mem4_release.patch"
# Its rust-toolchain.toml asks rustup for Rust 1.96.1, whose macro libraries macOS 27.3 refuses to load; Homebrew's cargo ignores the file.
patched_cargo_build() { git apply "$1" && shift && env RUSTUP_TOOLCHAIN="${RUSTUP_TOOLCHAIN:-stable}" "$@"; }
bwa_mem4_from_source() {
  if [[ -n "${BWA_MEM4_BIN:-}" ]]; then echo "${BWA_MEM4_BIN:A}"; return; fi
  local dir="$cache/bwa-mem4-$bwa_mem4_commit-patch-$(shasum -a 256 "$bwa_mem4_patch" | cut -c1-12)-macos$minibwa_target"
  if [[ ! -x $dir/target/release/bwa-mem4 ]] && ! command -v cargo > /dev/null; then
    echo "bwa-mem4 is built with Rust's cargo: https://rustup.rs" >&2; return 0
  fi
  if built "$dir" https://github.com/IPNP-BIPN/bwa-mem4.git "$bwa_mem4_commit" target/release/bwa-mem4 \
      patched_cargo_build "$bwa_mem4_patch" RUSTFLAGS="-C target-cpu=apple-m1" cargo build --release --locked --target-dir target -p bwa-mem4; then
    echo "$dir/target/release/bwa-mem4"
  fi
}
# The folder with samtools-rs in it as its release is laid out: bin/ with the three programs, the licence and notices beside.
# A build is given the same shape by a bin that points at cargo's own folder.
port_programs=(samtools bcftools minibwa)
port_folder() {
  local dir=${SAMTOOLS_RS_DIR:-} name
  if [[ -z $dir ]]; then
    dir="$cache/samtools-rs-$samtools_rs_commit-mit-macos$minibwa_target"
    if [[ ! -x $dir/bin/minibwa ]] && ! command -v cargo > /dev/null; then
      echo "samtools-rs is built with Rust's cargo: https://rustup.rs (or SAMTOOLS_RS=0 to go without it)" >&2; return 1
    fi
    # --locked: every crate as Cargo.lock names it, by its checksum.
    built "$dir" https://github.com/gecube/samtools-rs.git "$samtools_rs_commit" target/release/minibwa \
      cargo build --release --locked --target-dir target || { echo "samtools-rs was not built: $dir.build.log" >&2; return 1; }
    ln -sfn target/release "$dir/bin"
  fi
  for name in $port_programs; do
    [[ -x $dir/bin/$name ]] || { echo "samtools-rs: no $name in $dir/bin" >&2; return 1; }
  done
  echo "${dir:A}"
}

# samtools-rs' minibwa with GenACGT's changes (scripts/patches, named by the release they fit): the same output in less
# time. Built once from the release's commit, whichever way samtools and bcftools come. Prints its folder; nothing when
# this release has no patch or SAMTOOLS_RS_PATCH=0, and the release's own minibwa stays. A patch that cannot be built stops
# the script: an app without it would be slower and nothing would say so.
samtools_rs_patch="$here/scripts/patches/samtools-rs-$samtools_rs_release-minibwa.patch"
samtools_rs_patched_minibwa() {
  [[ -f $samtools_rs_patch && ${SAMTOOLS_RS_PATCH:-1} != 0 ]] || return 0
  local dir="$HOME/Library/Caches/genacgt-build/samtools-rs-$samtools_rs_commit-patch-$(shasum -a 256 "$samtools_rs_patch" | cut -c1-12)-macos$minibwa_target"
  if [[ ! -x $dir/minibwa ]]; then
    command -v cargo > /dev/null || { echo "minibwa: GenACGT's patch of it needs Rust's cargo (https://rustup.rs); SAMTOOLS_RS_PATCH=0 goes without" >&2; return 1; }
    rm -rf "$dir"; mkdir -p "$dir"
    echo "  building samtools-rs' minibwa with GenACGT's patch from source, once" >&2
    if ! { git clone -q https://github.com/gecube/samtools-rs.git "$dir/src" && git -C "$dir/src" checkout -q "$samtools_rs_commit" \
        && git -C "$dir/src" apply "$samtools_rs_patch" \
        && ( cd "$dir/src" && MACOSX_DEPLOYMENT_TARGET=$minibwa_target CARGO_TARGET_DIR="$dir/src/target" cargo build --release --locked --bin minibwa ) \
        && cp -X "$dir/src/target/release/minibwa" "$dir/minibwa"; } > "$dir.build.log" 2>&1; then
      rm -rf "$dir"; echo "minibwa: the build with GenACGT's patch failed, see $dir.build.log" >&2; return 1
    fi
  fi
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

# Every tool is found before anything is removed: a missing one leaves the bundle as it was. minibwa and bwa-mem4 count when they can
# be built from their pinned commits, as they are below, so docs/TOOLS.md's prefix of samtools and bcftools is enough
# (13 December 2026: with that prefix and no Homebrew minibwa, the check stopped at "missing: minibwa").
missing() { echo "missing: $1 (build it as docs/TOOLS.md says and set TOOL_PREFIX to its prefix, or install it)"; exit 1; }
for name in $tools; do
  if [[ $name == minibwa && -n $(minibwa_from_source) ]]; then continue; fi
  if [[ $name == bwa-mem4 && -n $(bwa_mem4_from_source) ]]; then continue; fi
  [[ -n $(find_tool "$name") ]] || missing "$name"
done
port="" patched_minibwa=""
if [[ ${SAMTOOLS_RS:-1} != 0 ]]; then
  port=$(port_folder) || exit 1
  patched_minibwa=$(samtools_rs_patched_minibwa) || exit 1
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
    if [[ -n $built ]]; then src=$built; else echo "  minibwa from source failed: Homebrew's"; fi
  fi
  # Never one from PATH: without GenACGT's patch it has no --fixmate-bam.
  if [[ $name == bwa-mem4 ]]; then src=$(bwa_mem4_from_source); fi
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

# samtools-rs in a folder of its own, where the app looks for it (`SamtoolsRS.Port`): its programs have the C ones' names. They load
# macOS's libraries only, which the check for leaks below sees to. Its papers say whose code is in it.
if [[ -n $port ]]; then
  mkdir -p "$dest/samtools-rs/bin"
  for name in $port_programs; do install -m 755 "$port/bin/$name" "$dest/samtools-rs/bin/$name"; done
  for paper in LICENSE THIRD_PARTY_NOTICES.md THIRD_PARTY_LICENSES.txt; do install -m 644 "$port/$paper" "$dest/samtools-rs/$paper"; done
  [[ ! -f $port/CONFORMANCE ]] || install -m 644 "$port/CONFORMANCE" "$dest/samtools-rs/CONFORMANCE"
  # Its minibwa with GenACGT's patch in place of the release's own.
  if [[ -n $patched_minibwa ]]; then
    install -m 755 "$patched_minibwa/minibwa" "$dest/samtools-rs/bin/minibwa"
    install -m 644 "$samtools_rs_patch" "$dest/samtools-rs/"
  fi
  echo "  tool samtools-rs <- $port"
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
    # Some tools print their version in the usage text.
    out=$(env -i PATH=/usr/bin:/bin "$dest/bin/$name" 2>&1 || true)
    if [[ $out == *"Library not loaded"* ]]; then echo "FAIL $name: $out"; exit 1; fi
    version=$(version_of "$out")
  fi
  [[ -n $version ]] || version="unknown"
  echo "  ok $name: $version"
  case $name in
    samtools) want=$samtools_release ;; bcftools) want=$bcftools_release ;; bwa-mem4) want=$bwa_mem4_release ;; *) want= ;;
  esac
  if [[ -n $want && $version != *"$want"* ]]; then echo "  WARNING: $name reports $version, the pin is $want"; fi
  manifest+=("$name"$'\t'"$version"$'\t'"${source_of[$name]:-$(find_tool "$name")}")
  # Shipped with the app (build.sh copies it; MANIFEST.txt has this Mac's paths and stays out).
  [[ -n $(upstream_of "$name") ]] && upstream_lines+=("$name"$'\t'"$version"$'\t'"$(upstream_of "$name")")
done
# Each of the port's programs starts with a bare environment and names itself and its version.
if [[ -n $port ]]; then
  for name in $port_programs; do
    if [[ $name == minibwa ]]; then say=version; else say=--version; fi
    out=$(env -i PATH=/usr/bin:/bin "$dest/samtools-rs/bin/$name" $say 2>&1 || true)
    [[ $out == *"samtools-rs $samtools_rs_release"* ]] || { echo "samtools-rs' $name is not $samtools_rs_release: ${${(f)out}[1]:-it does not start}"; exit 1; }
    echo "  ok samtools-rs $name: ${${(f)out}[1]}"
    if [[ $name == bcftools ]]; then version=${${(f)out}[1]}; fi
  done
  manifest+=("samtools-rs"$'\t'"$version"$'\t'"$port/bin")
  if [[ -n $patched_minibwa ]]; then
    out=$(env -i PATH=/usr/bin:/bin "$dest/samtools-rs/bin/minibwa" version 2>&1 || true)
    [[ $out == *"(samtools-rs $samtools_rs_release)"*Extensions:*genacgt* ]] || { echo "FAIL samtools-rs' minibwa with GenACGT's patch: $out"; exit 1; }
    echo "  ok samtools-rs minibwa: ${${(f)out}[1]}, with ${samtools_rs_patch:t}"
    manifest+=("samtools-rs minibwa"$'\t'"${${(f)out}[1]}, ${samtools_rs_patch:t}"$'\t'"$patched_minibwa")
  fi
  upstream_lines+=("samtools-rs"$'\t'"$version"$'\t'"$(upstream_of samtools-rs)")
fi
print -l -- $manifest > "$dest/MANIFEST.txt"
print -l -- $upstream_lines > "$dest/upstream.tsv"
echo "bundled $(ls "$dest/bin" | wc -l | tr -d ' ') tools${port:+ and samtools-rs}, $(ls "$dest/lib" | wc -l | tr -d ' ') libraries, $(du -sh "$dest" | cut -f1)"

if (( build )); then
  "$here/build.sh" "${build_args[@]}"
fi
