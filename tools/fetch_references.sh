#!/bin/bash
# Downloads the reference genomes GenACGT offers from their official sources, checks them, unpacks them as the app does,
# and writes what a mirror (the Zenodo record) needs: the files, their sums, and where each came from under which terms.
#
#   tools/fetch_references.sh <out folder> [--index] [name …]
#   tools/fetch_references.sh $GENACGT_DATA_HOME/references/mirror --index
#
# Names: hs37d5 grch38 t2t (the three GenACGT builds on, with indexes), and the ones only read with, so a lab's CRAM
# made on them opens (a CRAM decodes only with its own reference's sequence): hs38dh hg19 hg38 t2t-maskedy
# t2t-maskedy-rcrs gdc. With no names, all of them. A source that gives a plain FASTA (1000 Genomes' hs38DH) or a tar
# archive (the GDC's) is packed with gzip for the mirror, the FASTA itself unchanged (its MD5 in manifest.tsv).
# Each comes as the official .fa.gz (kept, for the mirror) and the .fa GenACGT's own download
# gives (`ReferenceCatalog`: /usr/bin/gzip -dc), with its .fai. Checks: the server's size, NCBI's own MD5 where it gives
# one, the unpacked FASTA's MD5 where GenACGT knows it (the index list checks it before an index is fetched), and the
# contigs against BundledResources/references/known.json. --index also builds the aligner indexes beside each FASTA
# with the bundled aligners (samtools-rs' minibwa index -l; bwa-mem4 index for T2T, the one YFull's file is cut from), about 35 minutes
# each; then tools/make_index_archives.sh packs them. Downloads resume when cut off; a finished step is not done again.
#
# Writes into <out>: manifest.tsv (one line per file: name, bytes, MD5, SHA-256, source URL) and SOURCES.md (each
# reference's source, terms, and how to cite it: the text for the mirror's description).
set -euo pipefail
out=${1:?usage: tools/fetch_references.sh <out folder> [--index] [name …]}; shift
all="hs37d5 grch38 t2t hs38dh hg19 hg38 t2t-maskedy t2t-maskedy-rcrs gdc"
index=0; names=""
for a in "$@"; do
  case " $all --index " in *" $a "*) ;; *) echo "unknown: $a (names: $all)" >&2; exit 1 ;; esac
  [[ $a == --index ]] && index=1 || names="$names $a"
done
[[ -n "$names" ]] || names=$all
count=$(echo $names | wc -w | tr -d ' ')
here=$(cd "$(dirname "$0")/.." && pwd)
bin="$here/BundledResources/bin"
known="$here/BundledResources/references/known.json"
mkdir -p "$out"; out=$(cd "$out" && pwd)
log() { echo "$(date '+%H:%M:%S') $*"; }

# name -> URL, bytes, the download's MD5 given by the source (or -), FASTA MD5 GenACGT knows (or -), known.json id,
# what comes (gz, plain, or tar:<the FASTA inside>)
T2T=https://s3-us-west-2.amazonaws.com/human-pangenomics/T2T/CHM13/assemblies/analysis_set
spec() {
  case $1 in
    hs37d5) echo "https://ftp.1000genomes.ebi.ac.uk/vol1/ftp/technical/reference/phase2_reference_assembly_sequence/hs37d5.fa.gz 892326179 - 12a0bed94078e2d9e8c00da793bbc84e hs37d5 gz" ;;
    grch38) echo "https://ftp.ncbi.nlm.nih.gov/genomes/all/GCA/000/001/405/GCA_000001405.15_GRCh38/seqs_for_alignment_pipelines.ucsc_ids/GCA_000001405.15_GRCh38_no_alt_analysis_set.fna.gz 872949833 a08035b6a6e31780e96a34008ff21bd6 a6da8681616c05eb542f1d91606a7b2f grch38-noalt gz" ;;
    t2t)    echo "$T2T/chm13v2.0.fa.gz 981185361 - 42b830df45df08ab63068e9128156e56 chm13v2 gz" ;;
    hs38dh) echo "https://ftp.1000genomes.ebi.ac.uk/vol1/ftp/technical/reference/GRCh38_reference_genome/GRCh38_full_analysis_set_plus_decoy_hla.fa 3263683042 - - hs38DH plain" ;;
    hg19)   echo "https://hgdownload.soe.ucsc.edu/goldenPath/hg19/bigZips/hg19.fa.gz 948731419 - - hg19 gz" ;;
    hg38)   echo "https://hgdownload.soe.ucsc.edu/goldenPath/hg38/bigZips/hg38.fa.gz 983659424 - - hg38 gz" ;;
    t2t-maskedy) echo "$T2T/chm13v2.0_maskedY.fa.gz 980387317 - - chm13v2-maskedY gz" ;;
    t2t-maskedy-rcrs) echo "$T2T/chm13v2.0_maskedY_rCRS.fa.gz 980387160 - - chm13v2-maskedY-rCRS gz" ;;
    gdc)    echo "https://api.gdc.cancer.gov/data/254f697d-310d-4d7d-a27b-27fbf767a834 875292571 3ffbcfe2d05d43206f57f81ebb251dc9 - grch38-gdc tar:GRCh38.d1.vd1.fa" ;;
  esac
}

# Free room: each needs about 1 GB packed, 3.2 GB unpacked, and with --index about 7 GB (minibwa) more, T2T 17 GB (bwa-mem4).
need=$(( count * (index ? 12 : 6) ))
free=$(df -g "$out" | awk 'NR==2 {print $4}')
(( free >= need )) || { echo "$out has $free GB free; this needs about $need GB" >&2; exit 1; }

: > "$out/manifest.tsv.part"
for n in $names; do
  read -r url bytes gzmd5 famd5 id kind <<< "$(spec "$n")"
  # What comes from the source, the FASTA, and the .gz the mirror holds.
  case $kind in
    gz)    got="$out/$(basename "$url")"; fa="${got%.gz}"; gz=$got ;;
    plain) got="$out/$(basename "$url")"; fa=$got; gz="$fa.gz" ;;
    tar:*) fa="$out/${kind#tar:}"; got="$fa.tar.gz"; gz="$fa.gz" ;;
  esac
  if [[ ! -s "$fa" ]]; then
    if [[ "$(stat -f %z "$got" 2>/dev/null || echo 0)" != "$bytes" ]]; then
      log "downloading $(basename "$got") ($(( bytes / 1000000 )) MB)"
      curl -fL --retry 10 --retry-delay 15 --retry-all-errors -C - -o "$got" "$url"
    fi
    size=$(stat -f %z "$got")
    [[ "$size" == "$bytes" ]] || { echo "error: $got is $size bytes, the server's is $bytes: remove it and run again" >&2; exit 1; }
    if [[ "$gzmd5" != - ]]; then
      log "checking $(basename "$got") against the source's MD5"
      [[ "$(md5 -q "$got")" == "$gzmd5" ]] || { echo "error: $got differs from the source's MD5" >&2; exit 1; }
    fi
    case $kind in
      gz)    log "unpacking $(basename "$fa")"
             /usr/bin/gzip -dc "$got" > "$fa.part" || { rm -f "$fa.part"; echo "error: $got could not be unpacked" >&2; exit 1; }
             mv "$fa.part" "$fa" ;;
      tar:*) log "unpacking $(basename "$fa") from $(basename "$got")"
             /usr/bin/tar -xzf "$got" -C "$out" "${kind#tar:}" || { echo "error: $got holds no ${kind#tar:}" >&2; exit 1; }
             rm "$got" ;;
    esac
  fi
  if [[ ! -s "$gz" ]]; then log "packing $(basename "$gz") for the mirror"; /usr/bin/gzip -c -6 "$fa" > "$gz.part" && mv "$gz.part" "$gz"; fi
  log "checking $(basename "$fa")"
  fasum=$(md5 -q "$fa")
  # The sums are the index list's (BundledResources/indexes/catalog.json, packed 14 November 2026).
  if [[ "$famd5" != - && "$fasum" != "$famd5" ]]; then echo "error: $fa's MD5 is $fasum, GenACGT's index list expects $famd5" >&2; exit 1; fi
  [[ -s "$fa.fai" ]] || "$bin/samtools" faidx "$fa"
  # The contigs must be the reference GenACGT knows by this name (sorted "name<TAB>length" lines, SHA-256).
  sig=$(cut -f1,2 "$fa.fai" | LC_ALL=C sort | shasum -a 256 | cut -d' ' -f1)
  # 0: the contigs are those known.json lists for the id; 1: they are not; 2: the id is not listed yet.
  verdict=0
  /usr/bin/python3 -I -c "import json,sys; r={e['id']:e for e in json.load(open(sys.argv[1]))['references']}; sys.exit(2 if sys.argv[2] not in r else int(r[sys.argv[2]]['signature'] != sys.argv[3]))" "$known" "$id" "$sig" || verdict=$?
  case $verdict in
    1) echo "error: $fa's contigs are not those of $id in known.json" >&2; exit 1 ;;
    2) log "$id is not in known.json yet: its contigs' signature is $sig" ;;
  esac
  if (( index )) && [[ " hs37d5 grch38 t2t " == *" $n "* ]]; then
    if [[ ! -s "$fa.mbw" || ! -s "$fa.l2b" ]]; then log "minibwa index of $(basename "$fa") (about 35 min)"; "$here/BundledResources/samtools-rs/bin/minibwa" index -l "$fa" "$fa"; fi
    if [[ "$n" == t2t && ! -s "$fa.bwt.2bit.64" ]]; then log "bwa-mem4 index of $(basename "$fa") (about 10 min)"; "$bin/bwa-mem4" index "$fa"; rm -f "$fa.0123"; fi
  fi
  for f in "$gz" "$fa"; do
    printf '%s\t%s\t%s\t%s\t%s\n' "$(basename "$f")" "$(stat -f %z "$f")" "$(md5 -q "$f")" "$(shasum -a 256 "$f" | cut -d' ' -f1)" "$url" >> "$out/manifest.tsv.part"
  done
  log "$(basename "$fa") ready: MD5 $fasum"
done
# The files of this run, then those an earlier run listed and this one did not touch.
{ printf 'file\tbytes\tmd5\tsha256\tsource\n'; cat "$out/manifest.tsv.part"
  [[ -s "$out/manifest.tsv" ]] && awk -F'\t' 'NR==FNR { seen[$1]; next } FNR > 1 && !($1 in seen)' "$out/manifest.tsv.part" "$out/manifest.tsv"; } > "$out/manifest.tsv.new"
mv "$out/manifest.tsv.new" "$out/manifest.tsv"; rm "$out/manifest.tsv.part"

cat > "$out/SOURCES.md" <<'EOF'
# Reference genomes: sources and terms

Unchanged copies of the official files, mirrored for GenACGT's downloads. Each `.fa.gz` is byte for byte the file at its
source (`manifest.tsv` gives its MD5 and SHA-256); each `.fa` is it unpacked with gzip. Nothing is changed.

| File | Source | Terms |
| --- | --- | --- |
| `hs37d5.fa.gz` | 1000 Genomes Project, EBI: ftp.1000genomes.ebi.ac.uk/vol1/ftp/technical/reference/phase2_reference_assembly_sequence/ | GRCh37 (GenBank), rCRS (NC_012920), EBV (NC_007605), and decoy sequences from GenBank accessions. NCBI places no restrictions on the use or distribution of GenBank data; 1000 Genomes data is released without embargo, to be cited in the usual way. |
| `GCA_000001405.15_GRCh38_no_alt_analysis_set.fna.gz` | NCBI, GCA_000001405.15 seqs_for_alignment_pipelines.ucsc_ids | GRCh38 (Genome Reference Consortium) as NCBI packs it for aligners. NCBI places no restrictions on the use or distribution of the data. |
| `chm13v2.0.fa.gz` | T2T Consortium, Human Pangenome Reference Consortium (s3://human-pangenomics/T2T/CHM13/assemblies/analysis_set/) | Released to the public domain (CC0); the consortium asks that it be acknowledged and cited. |
| `chm13v2.0_maskedY.fa.gz`, `chm13v2.0_maskedY_rCRS.fa.gz` | The same, the Y's PARs masked (and the mitochondrion replaced with rCRS) | CC0, as above. |
| `GRCh38_full_analysis_set_plus_decoy_hla.fa.gz` | 1000 Genomes Project, EBI (…/technical/reference/GRCh38_reference_genome/), the FASTA packed with gzip here, unchanged | GRCh38 with ALT and decoy (GenBank: no restrictions) and HLA alleles from IPD-IMGT/HLA, whose licence (Creative Commons Attribution-NoDerivs) allows copies and distribution unchanged, citing Barker et al., The IPD-IMGT/HLA Database, Nucleic Acids Research 51:D1053 (2023). |
| `hg19.fa.gz`, `hg38.fa.gz` | UCSC Genome Browser (hgdownload.soe.ucsc.edu/goldenPath/…/bigZips/) | hg19: "All the files in this directory are freely available for public use"; hg38: GenBank's terms, no restrictions on use or distribution. |
| `GRCh38.d1.vd1.fa.gz` | NCI Genomic Data Commons (gdc.cancer.gov/about-data/gdc-data-processing/gdc-reference-files), its FASTA from GRCh38.d1.vd1.fa.tar.gz packed with gzip here, unchanged | Open access (only the GDC's Panel of Normals files are controlled); its sequences come from GenBank, among them viral ones. |

Cite: The 1000 Genomes Project Consortium, A global reference for human genetic variation, Nature 526:68 (2015);
Schneider et al., Evaluation of GRCh38 and de novo haploid genome assemblies, Genome Research 27:849 (2017);
Nurk et al., The complete sequence of a human genome, Science 376:44 (2022); Rhie et al., The complete sequence of a
human Y chromosome, Nature 621:344 (2023).
EOF
log "done: $out/manifest.tsv, $out/SOURCES.md"
(( index )) && log "next: tools/make_index_archives.sh <archives folder> <Zenodo files URL> $out/hs37d5.fa:minibwa $out/GCA_000001405.15_GRCh38_no_alt_analysis_set.fna:minibwa $out/chm13v2.0.fa:minibwa $out/chm13v2.0.fa:bwa"
exit 0
