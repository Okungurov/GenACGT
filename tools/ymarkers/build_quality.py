#!/usr/bin/env python3
"""The Y markers GenACGT sets aside, per build, with the reason (docs/YQUALITY.md).

Inputs (personal data, never in git): the audit of the kept Y readings (Tests/GenACGTKitTests/YMarkerAudit.swift writes it
from a copy of the kits database) and women's genomes read at every YFull marker on GRCh38 (samtools mpileup -A -q 1 -Q 20
-r chrY, as the Y search reads: position, then A C G T counts). Output: BundledResources/ymarkers/quality.tsv, positions and
reasons only, no kit's reads.

Reasons, each a marker of the list that misleads whatever kit reads it:
  POLARITY      derived in most men off its branch, or ancestral in most men on it (two men or more, one vote a kit):
                the list's ancestral and derived alleles do not fit the tree there (A00, A0-T, IJ's PF35xx).
  FEMALE_READS  read in women (in both, or 3 reads or more in one): a woman has no Y, so its reads there come from X or an
                autosome. GRCh38's evidence; GRCh37 takes it through the marker's name (the same sequence). Not T2T: its X
                is whole as well, so such reads map there with MAPQ 0 and the search (-q 1) leaves them out.
  TWO_ALLELES   two bases each on 20% or more of 6 reads or more, in 30% of the men or more (two at least): a man has one Y,
                so the site is a paralog or a copy.
  MULTICOPY     2.5 times the man's Y depth or more, the median over three men or more of 10x and up on Y: copies of it
                elsewhere on Y gather their reads there.

Usage: build_quality.py <audit.tsv> <out.tsv> <woman.tsv>...
"""
import collections
import csv
import statistics
import sys

BASES = "ACGT"


def main(audit, out, women):
    depth = collections.defaultdict(list)
    with open(audit) as f:
        r = csv.reader(f, delimiter="\t")
        next(r)
        for x in r:
            n = sum(map(int, x[9:13]))
            if n:
                depth[x[1]].append(n)
    median = {k: statistics.median(v) for k, v in depth.items()}

    # (build, position, ancestral, derived) -> kit -> (expected, base, depth ratio or None, two alleles)
    seen = collections.defaultdict(dict)
    names = collections.defaultdict(set)          # (build, position, ancestral, derived) -> {name}
    positions_of = collections.defaultdict(set)   # (build, name, node) -> {(position, ancestral, derived)}
    with open(audit) as f:
        r = csv.reader(f, delimiter="\t")
        next(r)
        for x in r:
            build, pos, name, node, anc, der, exp = x[2], int(x[4]), x[5], x[6], x[7], x[8], x[14]
            key = (build, pos, anc, der)
            names[key].add(name)
            positions_of[(build, name, node)].add((pos, anc, der))
            c = list(map(int, x[9:13]))
            n = sum(c)
            if not n:
                continue
            kit = (x[3], round(median[x[1]]))   # one vote a kit: its BAM, CRAM, and cut read alike
            if kit in seen[key]:
                continue
            best = max(range(4), key=lambda i: c[i])
            share = c[best] / max(n, int(x[13]))
            second = sorted(c, reverse=True)[1]
            seen[key][kit] = (exp, BASES[best] if share >= 0.9 else "?",
                              n / median[x[1]] if median[x[1]] >= 10 else None, n >= 6 and second / n >= 0.2)

    reasons = collections.defaultdict(dict)   # key -> reason -> evidence
    for key, kits in seen.items():
        _, _, anc, der = key
        votes = list(kits.values())
        off_der = sum(1 for e, b, _, _ in votes if e == "ancestral" and b == der)
        off_anc = sum(1 for e, b, _, _ in votes if e == "ancestral" and b == anc)
        on_anc = sum(1 for e, b, _, _ in votes if e == "derived" and b == anc)
        on_der = sum(1 for e, b, _, _ in votes if e == "derived" and b == der)
        if off_der >= 2 and off_der >= off_anc:
            reasons[key]["POLARITY"] = f"derived in {off_der} of {off_der + off_anc} men off its branch"
        elif on_anc >= 2 and on_anc >= on_der:
            reasons[key]["POLARITY"] = f"ancestral in {on_anc} of {on_anc + on_der} men on its branch"
        mixed = sum(1 for v in votes if v[3])
        if mixed >= 2 and mixed / len(votes) >= 0.3:
            reasons[key]["TWO_ALLELES"] = f"two alleles in {mixed} of {len(votes)} men"
        ratios = [v[2] for v in votes if v[2] is not None]
        if len(ratios) >= 3 and statistics.median(ratios) >= 2.5:
            reasons[key]["MULTICOPY"] = f"{statistics.median(ratios):.1f}x the Y's depth in {len(ratios)} men"

    # Women, on GRCh38; GRCh37 by the marker's name.
    reads = collections.defaultdict(list)
    for path in women:
        for line in open(path):
            p, *c = line.split("\t")
            reads[int(p)].append(sum(map(int, c)))
    female = {}
    for p, counts in reads.items():
        if len(counts) >= 2 or max(counts) >= 3:
            female[p] = f"read in {len(counts)} of {len(women)} women, {sum(counts)} reads"
    by_name = collections.defaultdict(set)
    for (build, name, node), places in positions_of.items():
        if build == "GRCh38":
            for pos, anc, der in places:
                if pos in female:
                    by_name[(name, node)].add(female[pos])
                    reasons[(build, pos, anc, der)]["FEMALE_READS"] = female[pos]
    for (build, name, node), places in positions_of.items():
        if build == "GRCh37" and (name, node) in by_name:
            for pos, anc, der in places:
                reasons[(build, pos, anc, der)]["FEMALE_READS"] = next(iter(by_name[(name, node)])) + " (GRCh38)"

    with open(out, "w") as f:
        f.write("# Y markers GenACGT sets aside: build, position, ancestral, derived, marker names, reasons, evidence.\n")
        f.write("# Made by tools/ymarkers/build_quality.py from kept readings of men and women's genomes (docs/YQUALITY.md).\n")
        count = collections.Counter()
        for key in sorted(reasons, key=lambda k: (k[0], k[1], k[2], k[3])):
            if not reasons[key]:
                continue
            build, pos, anc, der = key
            why = reasons[key]
            for r in why:
                count[(build, r)] += 1
            f.write(f"{build}\t{pos}\t{anc}\t{der}\t{','.join(sorted(names[key]))}\t{','.join(sorted(why))}\t{'; '.join(why.values())}\n")
    for (build, r), n in sorted(count.items()):
        print(f"{build}\t{r}\t{n}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], sys.argv[3:])
