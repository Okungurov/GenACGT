#!/bin/bash
# Readies GenACGT's Zenodo record (the aligner indexes and the reference genomes) and, only when told, publishes it.
# Works on a draft, and on a record already published: its metadata (title, description, licence) is then unlocked
# for editing, written, and published again with the same DOI. Files cannot be changed that way; a new version would.
#
#   tools/zenodo_publish.sh <deposition id> <references folder>              what the metadata would be, shown; nothing sent
#   tools/zenodo_publish.sh <deposition id> <references folder> --metadata   written (a published record stays unpublished
#                                                                            until --publish or a discard)
#   tools/zenodo_publish.sh <deposition id> <references folder> --publish    written, every file the app fetches checked,
#                                                                            published, and the app's lists pointed at it
#
# Publishing is public at once. The token is read from ~/.zenodo_token, never printed.
set -euo pipefail
id=${1:?usage: tools/zenodo_publish.sh <deposition id> <references folder> [--metadata|--publish]}
refs=${2:?the folder tools/fetch_references.sh filled}
mode=${3:-show}
[[ $mode == show || $mode == --metadata || $mode == --publish ]] || { echo "unknown: $mode" >&2; exit 1; }
here=$(cd "$(dirname "$0")/.." && pwd)
T=$(cat ~/.zenodo_token)
api=https://zenodo.org/api/deposit/depositions/$id

draft=$(curl -sf -H "Authorization: Bearer $T" "$api")
state=$(echo "$draft" | /usr/bin/python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(("published" if d.get("submitted") else "draft") + " / " + d.get("state",""))')
echo "record $id: $state"

new=$(echo "$draft" | /usr/bin/python3 -I -c '
import json, sys
d = json.load(sys.stdin)
m = d["metadata"]
refs = sys.argv[1]
# The title and the description as they now stand on the record (the reference section is added to a draft that lacks it).
# The licence is CC BY 4.0: the record'"'"'s own description says the HLA alleles in hs38DH are CC BY-ND and each file keeps its source'"'"'s terms.
m["license"] = "cc-by-4.0"
m["title"] = "Aligner indexes and reference genomes for GenACGT: GRCh37, GRCh38 and T2T-CHM13"
if "<h3>Reference genomes</h3>" not in m.get("description", ""):
    import html
    rows = [l.rstrip("\n").split("\t") for l in open(refs + "/manifest.tsv")][1:]
    fastas = [r for r in rows if not r[0].endswith(".gz")]
    listing = "".join(f"<li><code>{html.escape(r[0])}.gz</code>: FASTA MD5 {r[2]}, from {html.escape(r[4])}</li>" for r in fastas)
    sources = open(refs + "/SOURCES.md").read()
    m["description"] = m.get("description", "") + (
        "<h3>Reference genomes</h3><p>Unchanged copies of the official reference FASTAs, packed with gzip, mirrored so a "
        "genome can be fetched from one place and checked: a lab&#39;s CRAM opens only with the very reference it was made on. "
        "Each file keeps its own source&#39;s terms (T2T-CHM13: CC0; NCBI&#39;s and UCSC&#39;s: no restrictions on use or "
        "distribution; 1000 Genomes: released without embargo, to be cited; the HLA alleles inside GRCh38_full_analysis_set_plus_decoy_hla: "
        "IPD-IMGT/HLA, Creative Commons Attribution-NoDerivs, copies unchanged with credit). The MD5 given is the unpacked FASTA&#39;s.</p>"
        f"<ul>{listing}</ul><pre>{html.escape(sources)}</pre>")
print(json.dumps({"metadata": m}))
' "$refs")

echo "$new" | /usr/bin/python3 -I -c 'import json,sys; m=json.load(sys.stdin)["metadata"]; print("title:", m["title"]); print("licence:", m.get("license")); print("description:", len(m["description"]), "characters")'
[[ $mode == show ]] && { echo "(nothing sent: --metadata writes it, --publish writes and publishes)"; exit 0; }

# A published record is unlocked for editing first; a draft or an already unlocked record is written as it is.
if [[ $state == published\ /\ * && $state != *inprogress* ]]; then
  curl -sf -X POST -H "Authorization: Bearer $T" "$api/actions/edit" > /dev/null
  echo "record $id unlocked for editing (its DOI and files stay)"
fi
curl -sf -X PUT -H "Authorization: Bearer $T" -H "Content-Type: application/json" --data "$new" "$api" > /dev/null
echo "metadata written into $id"
[[ $mode == --metadata ]] && { echo "not published yet: --publish makes it public"; exit 0; }

# Every file the app will fetch must be in the record before it is published.
files=$(curl -sf -H "Authorization: Bearer $T" "$api/files")
missing=$(echo "$files" | /usr/bin/python3 -I -c '
import json, sys
names = {f["filename"] for f in json.load(sys.stdin)}
want = [e["mirrorFile"] for e in json.load(open(sys.argv[1]))["references"] if e.get("mirrorFile")]
want += [i["url"].rsplit("/", 1)[1] for i in json.load(open(sys.argv[2]))["indexes"]]
print(" ".join(w for w in want if w not in names))
' "$here/BundledResources/references/known.json" "$here/BundledResources/indexes/catalog.json")
[[ -z "$missing" ]] || { echo "error: not in the record yet: $missing" >&2; exit 1; }

curl -sf -X POST -H "Authorization: Bearer $T" "$api/actions/publish" > /dev/null
echo "published: https://zenodo.org/records/$id (DOI 10.5281/zenodo.$id)"
# The app's lists point at the record (a no-op once they do).
sed -i '' "s#https://zenodo.org/records/RECORD/files#https://zenodo.org/records/$id/files#g" \
  "$here/BundledResources/references/known.json" "$here/BundledResources/indexes/catalog.json"
url=$(/usr/bin/python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["indexes"][0]["url"])' "$here/BundledResources/indexes/catalog.json")
echo "checking $url: HTTP $(curl -s -o /dev/null -w '%{http_code}' -I -L "$url")"
echo "next: build, then download one index and one reference in the app; commit known.json and catalog.json"
