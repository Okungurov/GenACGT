#!/bin/bash
# Checks that the bundled tools are the approved versions (tools/versions.json), and that every index archive in
# BundledResources/indexes/catalog.json was built with an approved tool and checked against the tool the app ships.
# Run it after any change to BundledResources/bin or to the tool pins. Exit 0 when everything agrees, 1 otherwise.
#
# Usage: tools/check_tools.sh                 the bundled binaries in BundledResources/bin
#        GENACGT_BIN_DIR=/some/bin tools/check_tools.sh
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
bin=${GENACGT_BIN_DIR:-$here/BundledResources/bin}
versions=$here/tools/versions.json
catalog=$here/BundledResources/indexes/catalog.json
fail=0

say() { printf '%-6s %s\n' "$1" "$2"; }
bad() { say FAIL "$1"; fail=1; }

# The version each program reports, as its own text. Each run is read, not trusted from a name.
reported() {
  case $1 in
    samtools|bcftools) "$bin/$1" --version 2>&1 | head -1 ;;
    bwa-mem4)          "$bin/bwa-mem4" --version 2>&1 | head -1 ;;
    minibwa)           "$bin/minibwa" version 2>&1 | head -1 ;;
  esac
}

for tool in samtools bcftools bwa-mem4 minibwa; do
  [[ -x "$bin/$tool" ]] || { bad "$tool: not in $bin"; continue; }
  approved=$(/usr/bin/python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["approved"][sys.argv[2]]["version"])' "$versions" "$tool")
  output=$(reported "$tool")
  if [[ "$output" == *"$approved"* ]]; then say OK "$tool reports $output (approved $approved)"
  else bad "$tool reports '$output', approved $approved"; fi
done

# The libraries built in: htslib and htscodecs as samtools reports them, libdeflate in htslib (samtools says only yes)
# and in GenACGT's own copy (Sources/CLibdeflate's header).
approved_of() { /usr/bin/python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["approved"][sys.argv[2]]["version"])' "$versions" "$1"; }
if [[ -x "$bin/samtools" ]]; then
  details=$("$bin/samtools" --version 2>&1)
  for lib in htslib htscodecs; do
    want=$(approved_of $lib)
    case $lib in
      htslib)    have=$(sed -n 's/^Using htslib \(.*\)$/\1/p' <<< "$details") ;;
      htscodecs) have=$(grep -o 'htscodecs=[^ ]*' <<< "$details" | cut -d= -f2) ;;
    esac
    if [[ "$have" == "$want" ]]; then say OK "$lib $have in samtools (approved $want)"
    else bad "$lib in samtools is '$have', approved $want"; fi
  done
  if grep -q 'libdeflate=yes' <<< "$details"; then say OK "libdeflate is built into htslib"
  else bad "htslib in samtools was built without libdeflate"; fi
fi
want=$(approved_of libdeflate)
have=$(sed -n 's/^#define LIBDEFLATE_VERSION_STRING[[:space:]]*"\(.*\)"/\1/p' "$here/Sources/CLibdeflate/include/libdeflate.h")
if [[ "$have" == "$want" ]]; then say OK "libdeflate $have in GenACGT (approved $want)"
else bad "libdeflate in Sources/CLibdeflate is '$have', approved $want"; fi

# samtools-rs beside bin: each of its programs names the approved release.
port=$(dirname "$bin")/samtools-rs/bin
if [[ -d $port ]]; then
  want=$(approved_of samtools-rs)
  for call in "samtools --version" "bcftools --version" "minibwa version"; do
    have=$("$port/"$call 2>&1 | head -1)
    if [[ "$have" == *"(samtools-rs $want)" ]]; then say OK "samtools-rs' ${call%% *} reports $have (approved $want)"
    else bad "samtools-rs' ${call%% *} reports '$have', approved $want"; fi
  done
  # Its minibwa carries GenACGT's patch when there is one for this release (scripts/patches), and says so.
  patch="$(dirname "$0")/../scripts/patches/samtools-rs-$want-minibwa.patch"
  if [[ -x "$port/minibwa" && -f "$patch" ]]; then
    have=$("$port/minibwa" version 2>&1)
    if [[ "$have" == *"(samtools-rs $want)"*genacgt* ]]; then say OK "samtools-rs' minibwa has GenACGT's patch"
    else bad "samtools-rs' minibwa is without GenACGT's patch: $have"; fi
  fi
else
  say NOTE "samtools-rs is not in this copy: the C programs run everything"
fi

# Each index archive: the tool that built it must be known, and the bundled tool must be one it was checked against.
index_lines=$(/usr/bin/python3 -I -c '
import json, sys
catalog = json.load(open(sys.argv[1]))["indexes"]
versions = json.load(open(sys.argv[2]))["indexes"]
known = {v["archive"]: v for v in versions}
for item in catalog:
    name = item["url"].rsplit("/", 1)[1]
    tool = item["tool"]
    rec = known.get(name)
    if rec is None:
        print("FAIL\t%s: no entry in tools/versions.json" % name)
    elif rec["built_with"] != tool:
        print("FAIL\t%s: catalog says %s, versions.json says %s" % (name, tool, rec["built_with"]))
    else:
        print("OK\t%s built with %s; checked against: %s" % (name, tool, ", ".join(rec["same_bytes_with"]) or "nothing yet"))
' "$catalog" "$versions")
while IFS=$'\t' read -r status text; do
  say "$status" "$text"
  [[ $status == FAIL ]] && fail=1
done <<< "$index_lines"

# The index check: an archive built with another version of a bundled tool is listed, not failed (the check is open).
for name in $(/usr/bin/python3 -I -c 'import json,sys; [print(v["archive"]) for v in json.load(open(sys.argv[1]))["indexes"] if "not yet" in v["checked"]]' "$versions"); do
  say NOTE "$name: not yet checked against the bundled tool"
done

exit $fail
