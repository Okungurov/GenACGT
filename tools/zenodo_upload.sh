#!/bin/bash
# Uploads files into a Zenodo draft (never publishes it), then compares Zenodo's MD5 and size of each with the local file's.
#
#   tools/zenodo_upload.sh <deposition id> <file> [<file> …]
#   tools/zenodo_upload.sh 24241986 /Volumes/External/genacgt-references/*.gz /Volumes/External/genacgt-references/{SOURCES.md,manifest.tsv}
#
# The token is read from ~/.zenodo_token (a personal token with deposit:write) and never printed. A file already in the
# draft with the same MD5 is not sent again; one there with another MD5 is replaced. Each upload is tried three times.
set -u
id=${1:?usage: tools/zenodo_upload.sh <deposition id> <file> …}; shift
T=$(cat ~/.zenodo_token)
api=https://zenodo.org/api/deposit/depositions/$id
log() { echo "$(date '+%H:%M:%S') $*"; }
md5of() { md5 -q "$1"; }
remote() { curl -s -H "Authorization: Bearer $T" "$api/files"; }

state=$(curl -s -H "Authorization: Bearer $T" "$api")
bucket=$(echo "$state" | /usr/bin/python3 -I -c "import json,sys; d=json.load(sys.stdin); assert not d.get('submitted'), 'published'; print(d['links']['bucket'])") \
  || { echo "error: deposition $id is not a draft this token can write" >&2; exit 1; }

for f in "$@"; do
  name=$(basename "$f"); sum=$(md5of "$f")
  there=$(remote | /usr/bin/python3 -I -c "import json,sys; print(next((x['checksum'] for x in json.load(sys.stdin) if x['filename']==sys.argv[1]), ''))" "$name")
  if [[ "$there" == "$sum" ]]; then log "$name is there already"; continue; fi
  for try in 1 2 3; do
    log "upload $name ($(( $(stat -f %z "$f") / 1000000 )) MB, try $try)"
    code=$(curl -sS -o /dev/null -w "%{http_code}" -X PUT -H "Authorization: Bearer $T" -H "Content-Type: application/octet-stream" \
      --upload-file "$f" "$bucket/$name")
    log "  HTTP $code"
    [[ "$code" == 200 || "$code" == 201 ]] && break
    sleep 30
  done
done

log "checking sums"
listing=$(remote)
bad=0
for f in "$@"; do
  name=$(basename "$f")
  line=$(echo "$listing" | /usr/bin/python3 -I -c "import json,sys; r={x['filename']:x for x in json.load(sys.stdin)}.get(sys.argv[1]); print(r and r['checksum'], r and int(r['filesize']))" "$name")
  if [[ "$line" == "$(md5of "$f") $(stat -f %z "$f")" ]]; then echo "SAME    $name"; else echo "DIFFERS $name: zenodo $line"; bad=1; fi
done
echo "$listing" | /usr/bin/python3 -I -c "import json,sys; l=json.load(sys.stdin); print(len(l), 'files in the draft,', round(sum(x['filesize'] for x in l)/1e9, 1), 'GB')"
(( bad == 0 )) && log "all match" || { log "some differ"; exit 1; }
