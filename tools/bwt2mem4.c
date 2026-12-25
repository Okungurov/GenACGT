// bwa's index (.bwt, .sa: built in pieces and merged, 5 GB of memory) -> bwa-mem4's (.bwt.2bit.64), the same bytes `bwa-mem4 index` writes
// with 52 GB. Both hold one BWT of the genome and its reverse complement; only the layout and the suffix array's sampling (32 -> 8) differ.
// cc -O3 -o bwt2mem4 bwt2mem4.c ; bwt2mem4 <in.bwt> <in.sa> <out.bwt.2bit.64>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
typedef struct { int64_t cp[4]; uint64_t hot[4]; } Occ;
static void die(const char *w) { fprintf(stderr, "%s\n", w); exit(1); }
static const uint8_t *map(const char *p, size_t *n) {
    int f = open(p, O_RDONLY); struct stat s; if (f < 0 || fstat(f, &s)) die(p);
    void *m = mmap(0, s.st_size, PROT_READ, MAP_PRIVATE, f, 0); if (m == MAP_FAILED) die("mmap"); *n = s.st_size; return m;
}
static void put(FILE *o, const void *p, size_t n) { while (n) { size_t k = n < 1u<<30 ? n : 1u<<30; if (fwrite(p, 1, k, o) != k) die("write"); p = (const char *)p + k; n -= k; } }
int main(int c, char **a) {
    if (c != 4) die("bwt2mem4 <in.bwt> <in.sa> <out>");
    size_t nb, ns; const uint8_t *fb = map(a[1], &nb), *fs = map(a[2], &ns);
    const uint64_t *hb = (const uint64_t *)fb, *hs = (const uint64_t *)fs;
    const int64_t primary = hb[0], two = hb[4], N = two + 1; const uint32_t *w = (const uint32_t *)(fb + 40);
    if (hs[0] != hb[0] || hs[6] != two || hs[5] != 32) die(".sa is not this .bwt's, or not every 32nd");
    const uint64_t *sa = hs + 7; const int64_t nsa = (two + 32) / 32;
    if (ns != 56 + (nsa - 1) * 8) die(".sa size");
    const int64_t blocks = (N >> 6) + 1, ssz = (N >> 3) + 1;
    int64_t C[5] = {0, hb[1], hb[2], hb[3], hb[4]};
    const int64_t *cum = C; Occ *occ = malloc(blocks * sizeof(Occ)); int8_t *ms = malloc(ssz); uint32_t *ls = malloc(ssz * 4); if (!occ || !ms || !ls) die("memory");
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    const int64_t P = 4096;
    dispatch_apply(P, q, ^(size_t p) {
        for (int64_t b = blocks * p / P; b < blocks * (int64_t)(p + 1) / P; b++) {
            uint64_t h[4] = {0};
            for (int i = 0; i < 64; i++) {
                int64_t r = b * 64 + i; if (r >= N || r == primary) continue;
                int64_t k = r - (r > primary); uint32_t v = w[(k >> 7 << 4) + 8 + ((k & 127) >> 4)];
                h[v >> ((~k & 15) << 1) & 3] |= 1ull << (63 - i);
            }
            for (int x = 0; x < 4; x++) { occ[b].hot[x] = h[x]; occ[b].cp[x] = __builtin_popcountll(h[x]); }
        }
    });
    int64_t run[4] = {0};
    for (int64_t b = 0; b < blocks; b++) for (int x = 0; x < 4; x++) { int64_t t = occ[b].cp[x]; occ[b].cp[x] = run[x]; run[x] += t; }
    for (int x = 0; x < 4; x++) if (run[x] != C[x + 1] - C[x]) die("base counts differ from the .bwt's own");
    fprintf(stderr, "occ done, N %lld\n", (long long)N);
    // Every row lies on one walk: from a row whose place is known (every 32nd) back through the text to the next such row.
    __block int64_t filled = 0;
    dispatch_apply(P, q, ^(size_t p) {
        enum { K = 24 }; int64_t row[K], pos[K], next = nsa * p / P, end = nsa * (int64_t)(p + 1) / P, n = 0; int live = 0;
        #define SET(r, v) do { ms[(r) >> 3] = (int8_t)((v) >> 32); ls[(r) >> 3] = (uint32_t)(v); n++; } while (0)
        #define START(j) do { row[j] = next * 32; pos[j] = next ? (int64_t)sa[next - 1] : two; next++; SET(row[j], pos[j]); __builtin_prefetch(&occ[row[j] >> 6]); } while (0)
        while (live < K && next < end) { START(live); live++; }
        while (live) for (int j = 0; j < live; j++) {
            const Occ *o = &occ[row[j] >> 6]; int s = row[j] & 63, x = 0; uint64_t bit = 1ull << (63 - s);
            while (x < 4 && !(o->hot[x] & bit)) x++;
            int stop = x == 4;                                   // the text's start
            if (!stop) {
                row[j] = 1 + cum[x] + o->cp[x] + (s ? __builtin_popcountll(o->hot[x] >> (64 - s)) : 0); pos[j]--;
                if (!(row[j] & 31)) stop = 1; else if (!(row[j] & 7)) SET(row[j], pos[j]);
            }
            if (!stop) __builtin_prefetch(&occ[row[j] >> 6]);
            else if (next < end) START(j);
            else { live--; row[j] = row[live]; pos[j] = pos[live]; j--; }
        }
        __sync_fetch_and_add(&filled, n);
    });
    if (filled != ssz) { fprintf(stderr, "%lld of %lld places\n", (long long)filled, (long long)ssz); die("suffix array not whole"); }
    FILE *o = fopen(a[3], "wbx"); if (!o) die(a[3]);
    put(o, &N, 8); put(o, C, 40); put(o, occ, blocks * sizeof(Occ)); put(o, ms, ssz); put(o, ls, ssz * 4); put(o, &primary, 8);
    if (fclose(o)) die("close"); fprintf(stderr, "written\n"); return 0;
}
