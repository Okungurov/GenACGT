#!/bin/bash
# minibwa against bwa mem on a whole genome: a kit's CRAM realigned to GRCh38 both ways with GenACGT's own commands
# (Pipelines.align for a BAM/CRAM source: collate | fastq | aligner | fixmate | unsorted BAM, then sort, markdup, index),
# each step timed (wall clock, CPU, peak memory: /usr/bin/time -l), then the two BAMs compared without a truth set:
# flagstat, MAPQ shares, samtools stats on chr20, and chr20's calls as the genome VCF makes them (agreement, Ti/Tv).
#
# Usage: tools/validate/aligners_wgs_cram.sh <cram> <its reference> <target reference> <out folder> [ways…]
#   ways: minibwa bwa (default both, in that order). Temp: TEMP_DIR (default ~/1DNA/WGS/temp, the Mac's internal SSD).
# Writes <out>/machine.txt, <out>/<way>/{final.bam, *.time.txt, flagstat.txt, mapq.txt, stats_chr20.txt, calls_chr20.vcf.gz},
# <out>/progress.log (one line per step), and <out>/summary.tsv.
set -euo pipefail
cram="$1"; cram_ref="$2"; ref="$3"; out="$4"; shift 4
ways=("${@:-minibwa bwa}"); ways=(${ways[@]})
bin="${GENACGT_BIN_DIR:-/Applications/GenACGT.app/Contents/Resources/BundledResources/bin}"
temp="${TEMP_DIR:-$HOME/1DNA/WGS/temp}"
S="$bin/samtools"; B="$bin/bcftools"
# GenACGT's Turbo on this Mac: every core but one for the aligner; sort alone with 12 threads.
cores=$(sysctl -n hw.ncpu); threads="${THREADS:-$((cores - 1))}"; sort_threads=12; sort_mem="${SORT_MEM:-1200M}"
mkdir -p "$out"; cd "$out"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a progress.log; }

{
  echo "date: $(date '+%Y-%m-%d %H:%M')"
  echo "chip: $(sysctl -n machdep.cpu.brand_string); cores: $cores ($(sysctl -n hw.perflevel0.physicalcpu) $(sysctl -n hw.perflevel0.name), $(sysctl -n hw.perflevel1.physicalcpu) $(sysctl -n hw.perflevel1.name))"
  echo "memory: $(( $(sysctl -n hw.memsize) / 1073741824 )) GB; macOS $(sw_vers -productVersion)"
  echo "threads: aligner $threads, sort $sort_threads × $sort_mem"
  echo "temp: $temp ($(df -h "$temp" | tail -1 | awk '{print $1}'))"
  echo "source: $cram ($(du -h "$cram" | cut -f1)); its reference $cram_ref"
  echo "target: $ref"
  echo "samtools $("$S" --version | head -1 | cut -d' ' -f2); bcftools $("$B" --version | head -1 | cut -d' ' -f2)"
  echo "minibwa $("$bin/minibwa" version 2>&1 | head -1); bwa $("$bin/bwa" 2>&1 | grep -m1 Version | cut -d' ' -f2)"
} > machine.txt
cat machine.txt

# The aligners write to stderr too: only time's own lines are kept.
timed() {
  log "start $2"
  /usr/bin/time -l bash -o pipefail -c "$1" 2> "$2.time.raw"
  grep -E "^ *[0-9.]+ real +[0-9.]+ user|maximum resident" "$2.time.raw" | tr -s ' ' > "$2.time.txt"
  log "done  $2: $(head -1 "$2.time.txt")"
}

# Indexes once per reference, timed apart (GenACGT builds them before the first run that needs them).
mkdir -p index
for way in "${ways[@]}"; do
  case $way in
    # Below 64 GB the default BWT builder runs out of memory and swaps for an hour or more: samtools-rs' -l builds it in blocks.
    minibwa) low=""; mb="$bin/minibwa"; port="${bin%/bin}/samtools-rs/bin/minibwa"
             (( $(sysctl -n hw.memsize) < 64 * 1073741824 )) && [[ -x "$port" ]] && { low="-l"; mb="$port"; }
             [[ -s "$ref.mbw" ]] || timed "'$mb' index $low '$ref' '$ref'" index/minibwa ;;
    bwa) [[ -s "$ref.bwt" ]] || timed "'$bin/bwa' index '$ref'" index/bwa ;;
  esac
done

for way in "${ways[@]}"; do
  w="$out/$way"; work="$temp/validate-compare-$way"; mkdir -p "$w" "$work"
  rg="@RG\\tID:compare.$way\\tSM:compare\\tLB:compare\\tPL:ILLUMINA"
  case $way in
    minibwa) align="'$bin/minibwa' map -t $threads -Y -R '$rg' '$ref' -" ;;
    bwa) align="'$bin/bwa' mem -t $threads -K 100000000 -Y -R '$rg' -p '$ref' -" ;;
  esac
  if [[ ! -s "$w/final.bam.bai" ]]; then
    timed "'$S' collate -u -O -@ $sort_threads --reference '$cram_ref' '$cram' '$work/collate' | '$S' fastq -n -F 0x900 -s /dev/null - | $align | '$S' fixmate -m -u - - | '$S' view -b -1 -o '$work/unsorted.bam' -" "$w/align"
    timed "'$S' sort -@ $sort_threads -m $sort_mem -l 1 -T '$work/sort' -o '$work/sorted.bam' '$work/unsorted.bam' && rm '$work/unsorted.bam'" "$w/sort"
    timed "'$S' markdup -@ $threads -f '$w/markdup.txt' -T '$work/markdup' '$work/sorted.bam' '$w/final.bam' && rm '$work/sorted.bam'" "$w/markdup"
    timed "'$S' index -@ $threads '$w/final.bam'" "$w/index"
  fi
  rm -rf "$work"
  # Quality, read the same way for both.
  timed "'$S' flagstat -@ $threads '$w/final.bam' > '$w/flagstat.txt'" "$w/q_flagstat"
  timed "for q in 1 20 30 60; do printf 'q%s\t' \$q; '$S' view -c -@ $threads -F 0x904 -q \$q '$w/final.bam'; done > '$w/mapq.txt'; printf 'all\t' >> '$w/mapq.txt'; '$S' view -c -@ $threads -F 0x904 '$w/final.bam' >> '$w/mapq.txt'" "$w/q_mapq"
  # awk reads the whole header: grep -m1 would close the pipe on samtools (SIGPIPE, and pipefail stops the script).
  contig=$("$S" view -H "$w/final.bam" | awk -F'\t' '$1 == "@SQ" && ($2 == "SN:chr20" || $2 == "SN:20") && !found { sub("SN:", "", $2); print $2; found = 1 }')
  timed "'$S' stats -@ 8 -r '$ref' '$w/final.bam' $contig > '$w/stats_chr20.txt'" "$w/q_stats"
  timed "'$B' mpileup -f '$ref' -r $contig -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP --threads 4 -Ou '$w/final.bam' | '$B' call -mv --threads 4 -Ou | '$B' norm -f '$ref' -m -both -Oz -o '$w/calls_chr20.vcf.gz' && '$B' index -t '$w/calls_chr20.vcf.gz'" "$w/q_call"
done

# Side by side.
if [[ -s minibwa/calls_chr20.vcf.gz && -s bwa/calls_chr20.vcf.gz ]]; then
  "$B" isec -n=2 -c none minibwa/calls_chr20.vcf.gz bwa/calls_chr20.vcf.gz -Ov | grep -vc '^#' > both.txt || true
  for way in minibwa bwa; do "$B" stats "$way/calls_chr20.vcf.gz" > "$way/vcfstats.txt"; done
  "$B" isec -c none -p isec minibwa/calls_chr20.vcf.gz bwa/calls_chr20.vcf.gz
fi
python3 -I - "$out" "${ways[@]}" > summary.tsv <<'PY'
import re, sys, pathlib
root = pathlib.Path(sys.argv[1]); ways = sys.argv[2:]
def secs(p):
    t = (p.with_suffix(".time.txt")).read_text() if p.with_suffix(".time.txt").exists() else ""
    m = re.search(r"([0-9.]+) real +([0-9.]+) user +([0-9.]+) sys", t); r = re.search(r"(\d+) +maximum resident", t)
    return (float(m.group(1)), float(m.group(2)) + float(m.group(3))) if m else (None, None), (int(r.group(1)) / 2**30 if r else None)
def stat(way, key):
    p = root / way / "stats_chr20.txt"
    for line in p.read_text().splitlines() if p.exists() else []:
        if line.startswith("SN\t" + key): return line.split("\t")[2]
def flag(way, word):
    p = root / way / "flagstat.txt"
    for line in p.read_text().splitlines() if p.exists() else []:
        if word in line: return line.split(" + ")[0] + (" " + re.search(r"\(([^:]+?)%", line).group(1) + "%" if "%" in line else "")
def mapq(way):
    p = root / way / "mapq.txt"; d = dict(l.split("\t") for l in p.read_text().split("\n") if "\t" in l) if p.exists() else {}
    return {k: int(v) for k, v in d.items()}
print("measure\t" + "\t".join(ways))
for step in ["align", "sort", "markdup", "index"]:
    print(f"{step} minutes\t" + "\t".join(f"{(secs(root/w/step)[0][0] or 0)/60:.1f}" for w in ways))
    print(f"{step} CPU hours\t" + "\t".join(f"{(secs(root/w/step)[0][1] or 0)/3600:.1f}" for w in ways))
    print(f"{step} peak GB\t" + "\t".join(f"{secs(root/w/step)[1] or 0:.1f}" for w in ways))
total = {w: sum((secs(root/w/s)[0][0] or 0) for s in ["align", "sort", "markdup", "index"]) for w in ways}
print("total minutes\t" + "\t".join(f"{total[w]/60:.1f}" for w in ways))
for word in ["primary mapped", "properly paired", "duplicates", "supplementary", "singletons"]:
    print(f"{word}\t" + "\t".join(str(flag(w, word)) for w in ways))
for q in ["q20", "q30", "q60"]:
    print(f"MAPQ {q[1:]}+ share\t" + "\t".join(f"{mapq(w).get(q,0)/max(1,mapq(w).get('all',1)):.4f}" for w in ways))
for key in ["error rate:", "mismatches:", "insert size average:", "bases mapped (cigar):", "reads MQ0:"]:
    print(f"chr20 {key.rstrip(':')}\t" + "\t".join(str(stat(w, key)) for w in ways))
for w in ways:
    p = root / w / "vcfstats.txt"
    if p.exists():
        t = p.read_text()
        snps = re.search(r"number of SNPs:\t(\d+)", t); indels = re.search(r"number of indels:\t(\d+)", t)
        tstv = re.search(r"^TSTV\t0\t(\d+)\t(\d+)\t([0-9.]+)", t, re.M)
        print(f"chr20 calls {w}\tSNPs {snps.group(1) if snps else '?'} · indels {indels.group(1) if indels else '?'} · Ti/Tv {tstv.group(3) if tstv else '?'}")
iso = root / "isec"
if iso.exists():
    n = lambda f: sum(1 for l in open(iso / f) if not l.startswith("#"))
    print(f"chr20 calls only minibwa · only bwa · both\t{n('0000.vcf')} · {n('0001.vcf')} · {n('0002.vcf')}")
PY
cat summary.tsv
log "finished"
