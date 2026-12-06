#!/usr/bin/env python3
"""A 23andMe v5 export against GIAB's truth at the chip's sites on one chromosome (GRCh37 positions).

Usage: compare_chip.py TABLE TRUTH.vcf.gz CONFIDENT.bed REFERENCE.fa [CHROM] [OTHER_TABLE]

Inside the confident regions a site the truth has no variant at is homozygous for the reference base; a site an indel
of the truth touches is left out (the export reads SNPs only). With OTHER_TABLE the two exports are compared row by row.
"""
import gzip, os, subprocess, sys
from collections import Counter

repo = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
binary = lambda name: os.path.join(repo, "BundledResources", "bin", name)


def table(path, chrom):
    rows = {}
    with open(path) as f:
        for line in f:
            if line.startswith("#"):
                continue
            rsid, c, pos, gt = line.rstrip("\n").split("\t")[:4]
            if c == chrom:
                rows[rsid] = (int(pos), gt)
    return rows


def confident(path, chrom):
    spans = []
    with open(path) as f:
        for line in f:
            c, s, e = line.split("\t")[:3]
            if c == chrom:
                spans.append((int(s), int(e)))
    spans.sort()
    return spans


def inside(spans, pos):  # 1-based pos in 0-based half-open spans
    lo, hi = 0, len(spans)
    while lo < hi:
        mid = (lo + hi) // 2
        if spans[mid][1] < pos:
            lo = mid + 1
        else:
            hi = mid
    return lo < len(spans) and spans[lo][0] < pos <= spans[lo][1]


def truth(path, chrom):
    out = subprocess.run([binary("bcftools"), "query", "-r", chrom, "-f", "%POS\t%REF\t%ALT\t[%GT]\n", path],
                         capture_output=True, text=True, check=True).stdout
    snv, indel = {}, set()
    for line in out.splitlines():
        pos, ref, alt, gt = line.split("\t")
        pos = int(pos)
        alleles = [ref] + alt.split(",")
        if all(len(a) == 1 for a in alleles):
            idx = [int(x) for x in gt.replace("|", "/").split("/") if x != "."]
            snv[pos] = "".join(sorted(alleles[i] for i in idx))
        else:
            for p in range(pos, pos + len(ref)):
                indel.add(p)
    return snv, indel


def reference(path, chrom):
    out = subprocess.run([binary("samtools"), "faidx", path, chrom], capture_output=True, text=True, check=True).stdout
    return "".join(out.splitlines()[1:]).upper()


def main():
    args = sys.argv[1:]
    tab, truth_vcf, bed, fasta = args[:4]
    chrom = args[4] if len(args) > 4 else "20"
    rows = table(tab, chrom)
    spans = confident(bed, chrom)
    snv, indel = truth(truth_vcf, chrom)
    seq = reference(fasta, chrom)
    counts = Counter()
    wrong = Counter()
    examples = []
    for rsid, (pos, gt) in rows.items():
        if not inside(spans, pos):
            counts["outside confident"] += 1
            continue
        if pos in indel:
            counts["indel site, left out"] += 1
            continue
        want = snv.get(pos) or seq[pos - 1] * 2
        if gt == "--":
            counts["no call"] += 1
            continue
        got = "".join(sorted(gt))
        if got == want:
            counts["same"] += 1
        else:
            counts["differs"] += 1
            kind = ("truth het" if want[0] != want[1] else "truth hom") + " / " + ("got het" if got[0] != got[1] else "got hom")
            wrong[kind] += 1
            if len(examples) < 15:
                examples.append(f"{rsid}\t{chrom}:{pos}\ttruth {want}\tgot {gt}")
    called = counts["same"] + counts["differs"]
    print(f"{os.path.basename(tab)}: {len(rows)} chip SNPs on {chrom}")
    for key in ["same", "differs", "no call", "indel site, left out", "outside confident"]:
        print(f"  {key}: {counts[key]}")
    if called:
        print(f"  concordance: {counts['same'] / called * 100:.3f}% of {called} called; call rate in confident: "
              f"{called / (called + counts['no call']) * 100:.2f}%")
    for kind, n in wrong.most_common():
        print(f"    {kind}: {n}")
    for line in examples:
        print("    " + line)
    if len(args) > 5:
        other = table(args[5], chrom)
        both = set(rows) & set(other)
        diff = [r for r in both if rows[r][1] != other[r][1]]
        print(f"against {os.path.basename(args[5])}: {len(both)} rows in both, {len(diff)} genotypes differ")
        kinds = Counter(("--" if rows[r][1] == "--" else "call") + " vs " + ("--" if other[r][1] == "--" else "call") for r in diff)
        for kind, n in kinds.most_common():
            print(f"    {kind}: {n}")


main()
