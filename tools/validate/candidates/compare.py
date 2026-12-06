"""Marker depth of candidate builds against the truth build (a whole-genome bwa mem T2T BAM).
Usage: python3 -I compare.py truth other1 [other2 ...]   (names as given to depth.sh)
Prints, with and without the MAPQ cut: reads lost at the markers, and markers the truth reads at 4 or more that fall under 4."""
import sys
def load(p):
    return {(f[0], int(f[1])): int(f[2]) for f in (l.split() for l in open(p)) if len(f) >= 3}
truth, others = sys.argv[1], sys.argv[2:]
for cut in ("mq0", "q20"):
    full = load(f"{truth}.{cut}.depth"); ok = [k for k in full if full[k] >= 4]; total = sum(full.values())
    print(f"== {'no MAPQ cut' if cut == 'mq0' else 'MAPQ >= 20'}: truth {total} reads, {len(ok)} markers at 4+")
    for name in others:
        d = load(f"{name}.{cut}.depth"); lost = [k[1] for k in ok if d.get(k, 0) < 4]
        print(f"  {name}: reads lost {1 - sum(d.values()) / total:.4%}, markers under 4: {len(lost)}", lost if len(lost) <= 12 else "")
