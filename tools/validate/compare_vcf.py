#!/usr/bin/env python3
"""Compare a called VCF with the GIAB truth set inside its confident regions.

Usage: compare_vcf.py calls.vcf[.gz] truth.vcf.gz confident.bed [chrom]

Counts, separately for SNVs and indels (insertions and deletions):
  TP  the variant and its zygosity match the truth
  GT  the variant is right but the zygosity is not (het called hom, or the other way)
  FP  called, not in the truth
  FN  in the truth, not called
Precision = TP / (TP + GT + FP), recall = TP / (TP + GT + FN). Only sites inside the confident regions count, as GIAB asks.
A simple comparison by position and alleles (no haplotype matching as hap.py or vcfeval do): indels written differently
by two callers can count as both FP and FN, so indel figures are a lower bound.
"""
import bisect
import gzip
import json
import sys


def opener(path):
    return gzip.open(path, "rt") if path.endswith(".gz") else open(path)


def canonical(chrom):
    c = chrom[3:] if chrom.startswith("chr") else chrom
    return "MT" if c == "M" else c


def load_bed(path, only):
    regions = {}
    with open(path) as handle:
        for line in handle:
            f = line.split("\t")
            if len(f) < 3:
                continue
            chrom = canonical(f[0])
            if only and chrom != only:
                continue
            regions.setdefault(chrom, []).append((int(f[1]), int(f[2])))
    for chrom in regions:
        regions[chrom].sort()
    starts = {c: [s for s, _ in r] for c, r in regions.items()}
    return regions, starts


def inside(regions, starts, chrom, pos):
    # BED is 0-based half-open; VCF positions are 1-based.
    r = regions.get(chrom)
    if not r:
        return False
    i = bisect.bisect_right(starts[chrom], pos - 1) - 1
    return i >= 0 and r[i][0] <= pos - 1 < r[i][1]


def zygosity(gt):
    alleles = gt.replace("|", "/").split("/")
    if any(a in (".", "") for a in alleles):
        return None
    nonref = [a for a in alleles if a != "0"]
    if not nonref:
        return "ref"
    return "hom" if len(set(alleles)) == 1 else "het"


def load_variants(path, regions, starts, only):
    variants = {}
    with opener(path) as handle:
        for line in handle:
            if line.startswith("#"):
                continue
            f = line.rstrip("\n").split("\t")
            if len(f) < 10:
                continue
            chrom = canonical(f[0])
            if only and chrom != only:
                continue
            pos = int(f[1])
            if not inside(regions, starts, chrom, pos):
                continue
            keys = f[8].split(":")
            values = f[9].split(":")
            if "GT" not in keys:
                continue
            gt = values[keys.index("GT")]
            z = zygosity(gt)
            if z in (None, "ref"):
                continue
            ref = f[3].upper()
            for alt in f[4].upper().split(","):
                if alt in (".", "*", "<*>") or alt.startswith("<"):
                    continue
                variants[(chrom, pos, ref, alt)] = z
    return variants


def kind(key):
    _, _, ref, alt = key
    return "snv" if len(ref) == 1 and len(alt) == 1 else "indel"


def main():
    if len(sys.argv) < 4:
        print(__doc__)
        sys.exit(2)
    calls_path, truth_path, bed_path = sys.argv[1:4]
    only = canonical(sys.argv[4]) if len(sys.argv) > 4 else None
    regions, starts = load_bed(bed_path, only)
    truth = load_variants(truth_path, regions, starts, only)
    calls = load_variants(calls_path, regions, starts, only)
    out = {}
    for k in ("snv", "indel"):
        t = {key: z for key, z in truth.items() if kind(key) == k}
        c = {key: z for key, z in calls.items() if kind(key) == k}
        tp = sum(1 for key, z in c.items() if t.get(key) == z)
        gt = sum(1 for key, z in c.items() if key in t and t[key] != z)
        fp = sum(1 for key in c if key not in t)
        fn = sum(1 for key in t if key not in c)
        precision = tp / (tp + gt + fp) if tp + gt + fp else 0.0
        recall = tp / (tp + gt + fn) if tp + gt + fn else 0.0
        out[k] = {"truth": len(t), "called": len(c), "TP": tp, "GT": gt, "FP": fp, "FN": fn,
                  "precision": round(precision, 4), "recall": round(recall, 4)}
    bases = sum(e - s for r in regions.values() for s, e in r)
    out["confident_bases"] = bases
    print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()
