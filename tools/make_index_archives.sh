#!/bin/bash
# Packs aligner indexes for download (Kit IndexCatalog, Settings › References ↓) and writes the list that describes them.
#
#   tools/make_index_archives.sh <out folder> <base URL> <fasta>:<engine> [<fasta>:<engine> …]
#   tools/make_index_archives.sh $GENACGT_DATA_HOME/archives/indexes https://zenodo.org/records/NNN/files \
#       ~/ref/hs37d5.fa:minibwa ~/ref/chm13v2.0.fa:minibwa ~/ref/chm13v2.0.fa:bwa-mem4
#
# Each FASTA must be the file GenACGT's own download gives (ReferenceCatalog: the official .fa.gz unpacked), with the
# index built beside it by the bundled aligner (samtools-rs' minibwa index -l <fasta> <fasta>; bwa-mem4 index <fasta>). An archive is <fasta name>.<engine>.tar.xz holding index<suffix>
# files, so it fits the FASTA under any name. catalog.json goes into the out folder: upload the archives, check the
# URLs, then copy it to BundledResources/indexes/catalog.json. The archive's SHA-256 and the FASTA's MD5 are what the
# app checks before an index lands beside a FASTA.
set -euo pipefail
out=$1; base=${2%/}; shift 2
here=$(cd "$(dirname "$0")/.." && pwd)
bin="$here/BundledResources/bin"
mkdir -p "$out"
entries="$out/entries.tsv"; : > "$entries"

for item in "$@"; do
  fasta=${item%:*}; engine=${item##*:}
  # Absolute: the archive is packed through links, and a link to a relative path points nowhere.
  fasta=$(cd "$(dirname "$fasta")" && pwd)/$(basename "$fasta")
  case $engine in
    minibwa) suffixes=".mbw .l2b"; raw=minibwa; tool=$("$bin/minibwa" version 2>/dev/null | head -1 || true); tool="minibwa ${tool:-unknown}" ;;
    # Not the .0123 that `index` writes beside them: `mem` never opens it.
    bwa-mem4) suffixes=".amb .ann .pac .bwt.2bit.64"; raw=bwaMem; tool=$("$bin/bwa-mem4" --version) ;;
    *) echo "unknown engine $engine (minibwa or bwa-mem4)" >&2; exit 1 ;;
  esac
  name=$(basename "$fasta")
  archive="$out/$name.$engine.tar.xz"
  stage=$(mktemp -d "$out/.stage.XXXXXX")
  files=""
  for s in $suffixes; do
    [[ -s "$fasta$s" ]] || { echo "$fasta$s is missing: build the index first" >&2; exit 1; }
    ln -s "$fasta$s" "$stage/index$s"
    [[ -s "$stage/index$s" ]] || { echo "the link to $fasta$s does not resolve" >&2; exit 1; }
    files="$files$s=$(stat -f %z "$fasta$s"),"
  done
  if [[ ! -s "$archive" ]]; then
    echo "$(date '+%H:%M:%S') packing $archive"
    if command -v xz >/dev/null; then
      (cd "$stage" && tar --numeric-owner --uid 0 --gid 0 -cLf - index.*) | xz -T0 -6 > "$archive.part"
    else
      (cd "$stage" && tar --numeric-owner --uid 0 --gid 0 -cLJf "$archive.part" index.*)
    fi
    mv "$archive.part" "$archive"
  fi
  rm -r "$stage"
  # The archive is read to its end and must hold each index file whole, as a file: a first run packed two links.
  echo "$(date '+%H:%M:%S') checking $(basename "$archive")"
  listing=$(tar -tvf "$archive")
  for s in $suffixes; do
    echo "$listing" | awk -v n="index$s" -v z="$(stat -f %z "$fasta$s")" '$NF == n && $1 ~ /^-/ && $5 == z { ok = 1 } END { exit !ok }' \
      || { echo "$archive does not hold index$s whole: remove it and pack again" >&2; exit 1; }
  done
  if echo "$listing" | grep -q "$(id -un)"; then echo "$archive names this Mac's account in its headers" >&2; exit 1; fi
  echo "$(date '+%H:%M:%S') sums of $name"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$(stat -f %z "$fasta")" "$(md5 -q "$fasta")" "$raw" "$tool" \
    "$base/$(basename "$archive")" "$(stat -f %z "$archive")" "$(shasum -a 256 "$archive" | cut -d' ' -f1)" "${files%,}" >> "$entries"
done

python3 -I - "$entries" "$out/catalog.json" <<'PY'
import json, sys
rows = []
for line in open(sys.argv[1]):
    fasta, size, md5, engine, tool, url, nbytes, sha, files = line.rstrip("\n").split("\t")
    rows.append({"fasta": fasta, "fastaBytes": int(size), "fastaMD5": md5, "engine": engine, "tool": tool, "url": url,
                 "bytes": int(nbytes), "sha256": sha, "files": {k: int(v) for k, v in (f.split("=") for f in files.split(","))}})
json.dump({"indexes": rows}, open(sys.argv[2], "w"), indent=2)
print(f"{len(rows)} indexes in {sys.argv[2]}")
PY
