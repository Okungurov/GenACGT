#!/usr/bin/env python3
"""Fast-Path decisions (fp's TSV) against bwa mem's primary alignments of the same pairs.
Usage: compare.py fp.tsv bwa.bam samtools [markers.bed] [label]
Prints the threshold matrix (e=2/3 x mm<=1/2/3) and, with markers, what happens at YFull markers on chrY."""
import bisect, collections, subprocess, sys

fp_tsv, bam, samtools = sys.argv[1:4]
markers_bed = sys.argv[4] if len(sys.argv) > 4 and sys.argv[4] != '-' else None
label = sys.argv[5] if len(sys.argv) > 5 else fp_tsv

fp = {}
with open(fp_tsv) as f:
    head = f.readline().rstrip('\n').split('\t')
    for line in f:
        v = line.rstrip('\n').split('\t')
        d = dict(zip(head, v))
        fp[d['qname']] = d

bw = {}  # qname -> [r1, r2] each (chr, pos, rev, mapq, cigar, unmapped)
p = subprocess.Popen([samtools, 'view', '-F', '0x900', bam], stdout=subprocess.PIPE, text=True, bufsize=1 << 20)
for line in p.stdout:
    v = line.split('\t', 6)
    flag = int(v[1]); q = v[0]
    if q not in fp: continue
    i = 0 if flag & 0x40 else 1
    rec = (v[2], int(v[3]), bool(flag & 0x10), int(v[4]), v[5], bool(flag & 4))
    bw.setdefault(q, [None, None])[i] = rec
p.wait()

mk = collections.defaultdict(list)
if markers_bed:
    with open(markers_bed) as f:
        for line in f:
            c, s, e = line.split('\t')[:3]
            mk[c].append(int(s) + 1)  # 1-based marker position
    for c in mk: mk[c].sort()

def ref_len(cigar):
    n = 0; num = ''
    for ch in cigar:
        if ch.isdigit(): num += ch
        else:
            if ch in 'MDN=X': n += int(num)
            num = ''
    return n

def markers_in(c, s, e):
    a = mk.get(c)
    if not a: return 0
    return bisect.bisect_right(a, e) - bisect.bisect_left(a, s)

combos = [(e, m) for e in (2, 3) for m in (1, 2, 3)]
n = len(fp)
rows = []
mrows = []
for e, m in combos:
    cnt = collections.Counter()
    mcnt = collections.Counter()
    examples = []
    for q, d in fp.items():
        if not (d['fr'] == '1' and d['inwin'] == '1' and d['uniq%d' % e] == '1' and int(d['mm1']) <= m and int(d['mm2']) <= m
                and d['end1'] == '0' and d['end2'] == '0'):
            continue
        cnt['pass'] += 1
        b = bw.get(q)
        bad = None
        if not b or b[0] is None or b[1] is None: bad = 'no bwa record'
        else:
            mine = [(d['contig'], int(d['pos1']), d['rev1'] == '1'), (d['contig'], int(d['pos2']), d['rev2'] == '1')]
            for i in (0, 1):
                c, pos, rev, mapq, cig, un = b[i]
                if un: bad = bad or 'bwa unmapped'; continue
                if c != mine[i][0]: bad = bad or 'other chromosome'
                elif pos != mine[i][1] or rev != mine[i][2]: bad = bad or ('shifted (bwa clipped/gapped)' if any(x in cig for x in 'SIDH') else 'shifted')
            if not bad and min(b[0][3], b[1][3]) < 60: bad = 'bwa MAPQ<60 (min %d)' % (min(b[0][3], b[1][3]) // 10 * 10)
        if bad:
            cnt[bad if not bad.startswith('bwa MAPQ') else 'bwa MAPQ<60'] += 1
            if len(examples) < 5: examples.append((q, bad, d['contig'], d['pos1'], d['pos2'], b))
        # markers: reads of this pair that sit on a YFull marker (by bwa or by Fast-Path)
        if markers_bed and b and b[0] and b[1]:
            for i in (0, 1):
                c, pos, rev, mapq, cig, un = b[i]
                mine_pos = int(d['pos%d' % (i + 1)]); L = int(d['len%d' % (i + 1)])
                kb = 0 if un else markers_in(c, pos, pos + ref_len(cig) - 1)
                kf = markers_in(d['contig'], mine_pos, mine_pos + L - 1)
                if kb or kf:
                    mcnt['reads on markers'] += 1
                    same = (not un) and c == d['contig'] and pos == mine_pos
                    if not same: mcnt['moved off/onto a marker'] += 1
                    if mapq < 20: mcnt['bwa MAPQ<20 there'] += 1
    rows.append((e, m, cnt, examples))
    mrows.append((e, m, mcnt))

print('## %s: %d pairs' % (label, n))
print('| e | mm<= | pass | pass %% | discordant | other chr | shifted | bwa MAPQ<60 | other |')
print('|---|---|---:|---:|---:|---:|---:|---:|---:|')
for e, m, cnt, ex in rows:
    ps = cnt['pass']; disc = ps - 0
    other_chr = cnt['other chromosome']; shifted = cnt['shifted'] + cnt['shifted (bwa clipped/gapped)']; mq = cnt['bwa MAPQ<60']
    other = cnt['no bwa record'] + cnt['bwa unmapped']
    print('| %d | %d | %d | %.2f%% | %d | %d | %d | %d | %d |' % (e, m, ps, 100 * ps / max(n, 1), other_chr + shifted + mq + other, other_chr, shifted, mq, other))
for e, m, cnt, ex in rows:
    if ex:
        print('examples e=%d mm<=%d:' % (e, m))
        for x in ex: print('   ', x)
    if cnt['shifted (bwa clipped/gapped)']: print('  e=%d mm<=%d: of shifted, bwa clipped or gapped: %d' % (e, m, cnt['shifted (bwa clipped/gapped)']))
if markers_bed:
    print('| e | mm<= | Fast-Path reads on YFull markers | moved vs bwa | of them bwa MAPQ<20 |')
    print('|---|---|---:|---:|---:|')
    for e, m, mc in mrows:
        print('| %d | %d | %d | %d | %d |' % (e, m, mc['reads on markers'], mc['moved off/onto a marker'], mc['bwa MAPQ<20 there']))
