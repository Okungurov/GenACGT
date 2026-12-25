#!/bin/bash
[ -r "$HOME/.config/genacgt/places.sh" ] && . "$HOME/.config/genacgt/places.sh"   # the person's places (data home, other Macs), outside the repository
# minibwa against bwa mem on HG002's whole genome, scored against the truth: GIAB's 60x HG002 BAM halved to 30x,
# realigned to hs37d5 both ways with GenACGT's own commands (collate | fastq | aligner | fixmate | unsorted BAM, sort,
# markdup, index), its variants called as the genome VCF calls them (20 Mb pieces side by side, mpileup -q 20 -Q 20 |
# call -mv), and scored with compare_vcf.py in NIST's v4.2.1 confident regions (chromosomes 1–22) and in GIAB's
# Challenging Medically Relevant Genes benchmark (CMRG v1.00: 273 genes, many with paralogs: what a health report
# reads hardest). chr20 alone (aligners_chr20.sh) aligns only the reads GIAB put on chr20; here every read has the
# whole genome to go to.
#
# Usage: tools/validate/hg002_wgs.sh [data folder] [ways…]   (default <GENACGT_DATA_HOME>/validation/HG002-wgs, both ways)
# Needs: hs37d5.fa (bwa's index beside it) and hs37d5.chr.fa (minibwa's .mbw) in REF_DIR; the truth files of
# hg002_chr20.sh in the data home's hg002-chr20 (tools/data.sh path hg002-chr20). Downloads GIAB's BAM (126 GB) and CMRG's files into the data folder.
# Temp: TEMP_DIR (default ~/1DNA/WGS/temp, the internal SSD). Writes <way>/final.bam, calls, result_*.json, summary.tsv.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:-${GENACGT_DATA_HOME:?set it in ~/.config/genacgt/places.sh}/validation/HG002-wgs}"; shift || true
ways=("${@:-minibwa bwa}"); ways=(${ways[@]})
bin="${GENACGT_BIN_DIR:-/Applications/GenACGT.app/Contents/Resources/BundledResources/bin}"
refdir="${REF_DIR:-$HOME/1DNA/WGS/ref}"
truthdir="$("$(cd "$(dirname "$0")" && pwd)/../data.sh" path hg002-chr20)"
temp="${TEMP_DIR:-$HOME/1DNA/WGS/temp}"
S="$bin/samtools"; B="$bin/bcftools"
cores=$(sysctl -n hw.ncpu); threads="${THREADS:-$((cores - 1))}"; sort_threads=12; sort_mem="${SORT_MEM:-1200M}"
giab=https://ftp-trace.ncbi.nlm.nih.gov/ReferenceSamples/giab
bam_url=$giab/data/AshkenazimTrio/HG002_NA24385_son/NIST_HiSeq_HG002_Homogeneity-10953946/NHGRI_Illumina300X_AJtrio_novoalign_bams/HG002.hs37d5.60x.1.bam
cmrg_url=$giab/release/AshkenazimTrio/HG002_NA24385_son/CMRG_v1.00/GRCh37/SmallVariant/HG002_GRCh37_CMRG_smallvar_v1.00
mkdir -p "$out"; cd "$out"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a progress.log; }
timed() {
  log "start $2"
  /usr/bin/time -l bash -o pipefail -c "$1" 2> "$2.time.raw"
  grep -E "^ *[0-9.]+ real +[0-9.]+ user|maximum resident" "$2.time.raw" | tr -s ' ' > "$2.time.txt"
  log "done  $2: $(head -1 "$2.time.txt")"
}

# GIAB's BAM (resumed when cut off) and CMRG's truth.
if [[ ! -s HG002.60x.bam.done ]]; then
  log "downloading GIAB's HG002 60x BAM (126 GB)"
  # NCBI closes long transfers now and then (curl 18, a few MB short of 126 GB): resume until the size is the server's.
  want=$(curl -sIL "$bam_url" | awk 'tolower($1) == "content-length:" {n = $2} END {print n + 0}' | tr -d '\r')
  until [[ -s HG002.hs37d5.60x.1.bam && $(stat -f %z HG002.hs37d5.60x.1.bam) -eq $want ]]; do
    curl -sS -L -C - --retry 20 --retry-delay 30 --retry-all-errors -o HG002.hs37d5.60x.1.bam "$bam_url" || sleep 30
  done
  curl -sS -L -o HG002.hs37d5.60x.1.bam.bai "$bam_url.bai"
  echo ok > HG002.60x.bam.done; log "downloaded"
fi
for f in .vcf.gz .vcf.gz.tbi .bed; do [[ -s cmrg$f ]] || curl -sS -L -o cmrg$f "$cmrg_url$f"; done
[[ -s truth.norm.vcf.gz ]] || "$B" norm -f "$refdir/hs37d5.fa" -m -both -Oz -o truth.norm.vcf.gz "$truthdir/HG002_GRCh37_1_22_v4.2.1_benchmark.vcf.gz"
[[ -s cmrg.norm.vcf.gz ]] || "$B" norm -f "$refdir/hs37d5.fa" -m -both -Oz -o cmrg.norm.vcf.gz cmrg.vcf.gz

for way in "${ways[@]}"; do
  w="$out/$way"; work="$temp/validate-hg002-$way"; mkdir -p "$w" "$work"
  rg="@RG\\tID:hg002.$way\\tSM:HG002\\tLB:HG002\\tPL:ILLUMINA"
  case $way in
    minibwa) ref="$refdir/hs37d5.chr.fa"; align="'$bin/minibwa' map -t $threads -Y -R '$rg' '$ref' -" ;;
    bwa) ref="$refdir/hs37d5.fa"; align="'$bin/bwa' mem -t $threads -K 100000000 -Y -R '$rg' -p '$ref' -" ;;
  esac
  if [[ ! -s "$w/final.bam.bai" ]]; then
    # Half of the 60x pairs (seed 42), as a consumer 30x kit; then GenACGT's realign of a BAM.
    timed "'$S' view -u -s 42.5 HG002.hs37d5.60x.1.bam | '$S' collate -u -O -@ $sort_threads - '$work/collate' | '$S' fastq -n -F 0x900 -s /dev/null - | $align | '$S' fixmate -m -u - - | '$S' view -b -1 -o '$work/unsorted.bam' -" "$w/align"
    timed "'$S' sort -@ $sort_threads -m $sort_mem -l 1 -T '$work/sort' -o '$work/sorted.bam' '$work/unsorted.bam' && rm '$work/unsorted.bam'" "$w/sort"
    timed "'$S' markdup -@ $threads -f '$w/markdup.txt' -T '$work/markdup' '$work/sorted.bam' '$w/final.bam' && rm '$work/sorted.bam'" "$w/markdup"
    timed "'$S' index -@ $threads '$w/final.bam'" "$w/index"
  fi
  rm -rf "$work"
  if [[ ! -s "$w/calls.norm.vcf.gz" ]]; then
    mkdir -p "$w/pieces"
    awk '$1 ~ /^(chr)?([0-9]+|X)$/ {for (s=1; s<=$2; s+=20000000) {e=s+19999999; if (e>$2) e=$2; print $1":"s"-"e}}' "$ref.fai" \
      | awk '{printf "%04d %s\n", NR-1, $1}' > "$w/regions.txt"
    log "start $way calls ($(wc -l < "$w/regions.txt" | tr -d ' ') pieces)"
    xargs -P "$threads" -L 1 sh -c "'$B' mpileup -f '$ref' -r \$1 -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP -Ou '$w/final.bam' 2>/dev/null | '$B' call -mv -Oz -o '$w/pieces/'\$0.vcf.gz" < "$w/regions.txt"
    ls "$w"/pieces/*.vcf.gz | sort > "$w/pieces.txt"
    # --naive glues the bgzf pieces as they are and cannot transcode into a pipe: concat to a file, then normalize.
    "$B" concat --naive -f "$w/pieces.txt" -Oz -o "$w/calls.vcf.gz"
    "$B" norm -f "$ref" -m -both -Oz -o "$w/calls.norm.vcf.gz" "$w/calls.vcf.gz" && rm "$w/calls.vcf.gz"
    "$B" index -f -t "$w/calls.norm.vcf.gz"; rm -rf "$w/pieces"
    log "done  $way calls"
  fi
  python3 -I "$here/compare_vcf.py" "$w/calls.norm.vcf.gz" truth.norm.vcf.gz "$truthdir/HG002_GRCh37_1_22_v4.2.1_benchmark_noinconsistent.bed" > "$w/result_wgs.json"
  python3 -I "$here/compare_vcf.py" "$w/calls.norm.vcf.gz" cmrg.norm.vcf.gz cmrg.bed > "$w/result_cmrg.json"
  "$S" flagstat -@ $threads "$w/final.bam" > "$w/flagstat.txt"
  log "scored $way"
done

python3 -I - "$out" "${ways[@]}" > summary.tsv <<'PY'
import json, re, sys, pathlib
root = pathlib.Path(sys.argv[1]); ways = sys.argv[2:]
def minutes(way, step):
    p = root / way / f"{step}.time.txt"
    m = re.search(r"([0-9.]+) real", p.read_text()) if p.exists() else None
    return f"{float(m.group(1)) / 60:.1f}" if m else "?"
print("measure\t" + "\t".join(ways))
for step in ["align", "sort", "markdup", "index"]:
    print(f"{step} minutes\t" + "\t".join(minutes(w, step) for w in ways))
for set_ in ["wgs", "cmrg"]:
    r = {w: json.loads((root / w / f"result_{set_}.json").read_text()) for w in ways}
    for k in ["snv", "indel"]:
        for m in ["truth", "TP", "GT", "FP", "FN", "precision", "recall"]:
            print(f"{set_} {k} {m}\t" + "\t".join(str(r[w][k][m]) for w in ways))
PY
cat summary.tsv
log "finished"
