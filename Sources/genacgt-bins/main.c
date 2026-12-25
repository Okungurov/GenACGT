// genacgt-bins: a BAM's records laid out in bins by position, so each bin is sorted whole in memory and the sorted bins,
// read in order, are the file sorted by position (14 December 2026, the person's wish: no unsorted BAM and sort's parts on
// disk side by side; docs/PERFORMANCE.md section 25). GenACGT's own tool, in the app beside its executable.
//
//   genacgt-bins split --bins N --header HDR.bam --prefix P [--threads T] [--level L] [--quals FILE]
//       BAM on stdin (fixmate's uncompressed output): the header alone into HDR.bam; each record into P<kkkk>.bin by its
//       position (the reference cut by cumulative length into N-1 stretches; unplaced reads, refID -1, into the last),
//       records only, BGZF at level L (1). --quals: how many bases have each quality, every read once, into FILE (Q30).
//   genacgt-bins parts --edges 0,A,...,100 [--level L] [--threads T] [--no-ahead] [--whole] OUT...
//       A lab's BAM on stdin into parts of pairs, each to its own FIFO, for the collate | fastq of each part; a record goes on with
//       what a FASTQ needs (--whole: as it is).
//   genacgt-bins parts --edges 0,A,...,100 --files N [--level L] [--threads T] OUT...
//       The same parts on disk, each in N files OUT.0000..., for `pairs`: names, bases and qualities only, both reads of a pair in one file.
//   genacgt-bins pairs --files N [--threads T] [--singles FILE.gz] [--out FILE] [--keep] OUT
//       One such part as FASTQ on stdout, pairs interleaved, in the order of `samtools collate -n N | samtools fastq -n`; a read without
//       its mate into --singles. Each file is deleted once it is read (--keep: not).
//   genacgt-bins parts --edges 0,A,...,100 --files N [--threads T] STORE...
//       The same, each part's reads into the files STORE.0000 ... of its own for `pairs` (/dev/null: a part that is not wanted).
//   genacgt-bins pairs --files N [--threads T] [--singles FILE.gz] [--out FILE] [--keep] STORE
//       A part's reads as interleaved FASTQ, the bytes of `samtools collate -n N | samtools fastq -n`; each file goes once it is read.
//   genacgt-bins cat [--header HDR.bam] [--level L] FILE...
//       HDR.bam's header (none given: the first file's own), then every record of the files in their order, as one BAM on
//       stdout (level 0: a pipe). A file
//       that is a whole BAM (sort's output) has its own header skipped; a .bin file holds records only.
//   genacgt-bins drain PATH [--hold MB] [--remove FILE...]
//       stdin into PATH (a FIFO the final cat reads in order): the sort before it runs and ends while this waits for its turn;
//       then the files after --remove (the bins it was sorted from) go. Past --hold MB, or with under 3 GB free, the
//       rest waits on disk in PATH.spill.
//   genacgt-bins sums [--pass] [--out FILE] [--expect FILE [--remove FILE...]]
//       A BAM on stdin counted and its records summed in any order, for a CRAM read back against what went into it (`keep --sums`).
//
// Records are copied byte for byte; order inside a bin is the order they came in.
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <libgen.h>
#include <unistd.h>
#include <mach/mach.h>
#include "libdeflate.h"

// The file being read, named in an error (15 December 2026: "BGZF block too large" on the M5 said not which bin).
static const char *reading = NULL;
static void die(const char *what) {
    int e = errno;
    fprintf(stderr, "genacgt-bins: %s%s%s%s%s\n", what, e ? ": " : "", e ? strerror(e) : "", reading ? ", reading " : "", reading ? reading : "");
    exit(1);
}

// MARK: A pipe read ahead

// A pipe holds 64 KB, so the program before it and this one took turns: on the M1 the reading of a CRAM kept 5 cores of 10 (24 December 2026).
// A thread of its own empties the pipe into memory; the records are read from there.
enum { AHEAD_SLOT = 1 << 20, AHEAD_SLOTS = 64 };
typedef struct {
    pthread_mutex_t m; pthread_cond_t filled, freed;
    unsigned char *slot[AHEAD_SLOTS];
    size_t len[AHEAD_SLOTS], pos;
    int fd, first, count, ended, failed, waiting;
} Ahead;

static void *ahead_fill(void *arg) {
    Ahead *a = arg;
    for (int at = 0;; at = (at + 1) % AHEAD_SLOTS) {
        pthread_mutex_lock(&a->m);
        while (a->count == AHEAD_SLOTS) pthread_cond_wait(&a->freed, &a->m);
        pthread_mutex_unlock(&a->m);
        size_t n = 0;
        int ended = 0, failed = 0;
        while (n < AHEAD_SLOT) {
            ssize_t k = read(a->fd, a->slot[at] + n, AHEAD_SLOT - n);
            if (k < 0 && errno == EINTR) continue;
            if (k <= 0) { ended = 1; failed = k < 0 ? errno : 0; break; }
            n += (size_t)k;
            pthread_mutex_lock(&a->m);
            int wanted = a->waiting;                 // the records are waited for: what is there goes at once
            pthread_mutex_unlock(&a->m);
            if (wanted) break;
        }
        pthread_mutex_lock(&a->m);
        a->len[at] = n;
        if (n) a->count++;
        if (ended) { a->ended = 1; a->failed = failed; }
        pthread_cond_signal(&a->filled);
        pthread_mutex_unlock(&a->m);
        if (ended) return NULL;
    }
}

static Ahead *ahead_start(int fd) {
    Ahead *a = calloc(1, sizeof *a);
    pthread_t t;
    if (!a) die("out of memory");
    a->fd = fd;
    for (int i = 0; i < AHEAD_SLOTS; i++) if (!(a->slot[i] = malloc(AHEAD_SLOT))) die("out of memory");
    pthread_mutex_init(&a->m, NULL); pthread_cond_init(&a->filled, NULL); pthread_cond_init(&a->freed, NULL);
    if (pthread_create(&t, NULL, ahead_fill, a)) die("thread");
    pthread_detach(t);
    return a;
}

// As fread: fewer than n bytes only at the end.
static size_t ahead_read(Ahead *a, unsigned char *dst, size_t n) {
    size_t got = 0;
    while (got < n) {
        pthread_mutex_lock(&a->m);
        while (a->count == 0 && !a->ended) { a->waiting = 1; pthread_cond_wait(&a->filled, &a->m); }
        a->waiting = 0;
        if (a->count == 0) {
            if (a->failed) { errno = a->failed; die("read"); }
            pthread_mutex_unlock(&a->m);
            return got;
        }
        pthread_mutex_unlock(&a->m);
        // The first slot is this side's alone until it is given back.
        size_t left = a->len[a->first] - a->pos, k = left < n - got ? left : n - got;
        memcpy(dst + got, a->slot[a->first] + a->pos, k);
        got += k; a->pos += k;
        if (a->pos == a->len[a->first]) {
            pthread_mutex_lock(&a->m);
            a->first = (a->first + 1) % AHEAD_SLOTS; a->count--; a->pos = 0;
            pthread_cond_signal(&a->freed);
            pthread_mutex_unlock(&a->m);
        }
    }
    return got;
}

static void write_all(int fd, const unsigned char *p, size_t len, const char *what) {
    for (size_t at = 0; at < len;) {
        ssize_t w = write(fd, p + at, len - at > (1 << 20) ? (1 << 20) : len - at);
        if (w < 0) { if (errno == EINTR) continue; die(what); }
        at += (size_t)w;
    }
}

// MARK: BGZF reading

typedef struct {
    FILE *f;
    Ahead *ahead;                                    // set: the bytes come from here, not from f
    struct libdeflate_decompressor *d;
    unsigned char block[0x10000 + 64], data[0x10000];
    size_t len, pos;
    int eof;
} Reader;

static void reader_open(Reader *r, FILE *f) {
    memset(r, 0, sizeof *r);
    r->f = f;
    r->d = libdeflate_alloc_decompressor();
    if (!r->d) die("out of memory");
}

static size_t take(Reader *r, void *dst, size_t n) { return r->ahead ? ahead_read(r->ahead, dst, n) : fread(dst, 1, n, r->f); }

// The next BGZF block into r->data; 0 at the end of the file.
static int next_block(Reader *r) {
    for (;;) {
        unsigned char h[18];
        size_t got = take(r, h, 18);
        if (got == 0) { r->eof = 1; return 0; }
        if (got != 18 || h[0] != 31 || h[1] != 139 || h[3] != 4) die("not BGZF input");
        int xlen = h[10] | h[11] << 8;
        if (xlen != 6 || h[12] != 'B' || h[13] != 'C') die("not BGZF input (extra field)");
        int bsize = (h[16] | h[17] << 8) + 1;
        size_t rest = (size_t)bsize - 18;
        if (rest < 10 || take(r, r->block, 5) != 5) die("cut-short BGZF block");
        // A block stored as it is (level 0, what a pipe carries) goes straight to its place.
        size_t stored = r->block[1] | (size_t)r->block[2] << 8;
        if (r->block[0] == 1 && rest == stored + 13) {
            if (take(r, r->data, stored) != stored || take(r, h, 8) != 8) die("cut-short BGZF block");
            if ((h[4] | (size_t)h[5] << 8 | (size_t)h[6] << 16 | (size_t)h[7] << 24) != stored) die("damaged BGZF block");
            r->len = stored; r->pos = 0;
            if (stored > 0) return 1;
            continue;
        }
        if (take(r, r->block + 5, rest - 5) != rest - 5) die("cut-short BGZF block");
        size_t clen = rest - 8, out = 0;
        uint32_t isize = r->block[clen + 4] | r->block[clen + 5] << 8 | (uint32_t)r->block[clen + 6] << 16 | (uint32_t)r->block[clen + 7] << 24;
        if (isize > sizeof r->data) die("BGZF block too large");
        if (libdeflate_deflate_decompress(r->d, r->block, clen, r->data, isize, &out) != LIBDEFLATE_SUCCESS || out != isize) die("damaged BGZF block");
        r->len = out; r->pos = 0;
        if (out > 0) return 1;   // an empty block (the end-of-file marker) is passed over
    }
}

// Exactly n bytes; -1 at a clean end (nothing read).
static int rd(Reader *r, void *dst, size_t n) {
    unsigned char *p = dst;
    size_t want = n;
    while (n) {
        if (r->pos == r->len && !next_block(r)) {
            if (n == want) return -1;
            die("cut-short BAM record");
        }
        size_t k = r->len - r->pos < n ? r->len - r->pos : n;
        memcpy(p, r->data + r->pos, k);
        r->pos += k; p += k; n -= k;
    }
    return 0;
}

// MARK: BGZF writing

static int level = 1;
static const unsigned char eof_block[28] = {31,139,8,4,0,0,0,0,0,255,6,0,66,67,2,0,27,0,3,0,0,0,0,0,0,0,0,0};
enum { BLOCK = 0xff00 };

typedef struct {
    FILE *f;
    char *path;
    unsigned char buf[BLOCK];
    size_t len;
} Out;

static void write_block(FILE *f, struct libdeflate_compressor *c, const unsigned char *data, size_t len) {
    unsigned char out[0x10000 + 64];
    size_t clen = libdeflate_deflate_compress(c, data, len, out + 18, sizeof out - 26);
    if (clen == 0) die("block did not compress");
    size_t bsize = clen + 26;
    unsigned char h[18] = {31, 139, 8, 4, 0, 0, 0, 0, 0, 255, 6, 0, 'B', 'C', 2, 0, 0, 0};
    h[16] = (bsize - 1) & 0xff; h[17] = (unsigned char)((bsize - 1) >> 8);
    memcpy(out, h, 18);
    uint32_t crc = libdeflate_crc32(0, data, len), isize = (uint32_t)len;
    memcpy(out + 18 + clen, &crc, 4); memcpy(out + 22 + clen, &isize, 4);
    if (fwrite(out, 1, bsize, f) != bsize) die("write");
}

// MARK: Compressing on several cores: each worker owns the bins i % workers, so a bin's blocks stay in order.

typedef struct Job { struct Job *next; Out *o; size_t len; unsigned char data[BLOCK]; } Job;
typedef struct { pthread_mutex_t m; pthread_cond_t ready, room; Job *head, *tail; int count, done; } Queue;
static int workers = 0;
static Queue *queues;
static Out *outs;

static void *worker(void *arg) {
    Queue *q = arg;
    struct libdeflate_compressor *c = libdeflate_alloc_compressor(level);
    if (!c) die("out of memory");
    for (;;) {
        pthread_mutex_lock(&q->m);
        while (!q->head && !q->done) pthread_cond_wait(&q->ready, &q->m);
        Job *j = q->head;
        if (!j) { pthread_mutex_unlock(&q->m); break; }
        q->head = j->next; if (!q->head) q->tail = NULL;
        q->count--;
        pthread_cond_signal(&q->room);
        pthread_mutex_unlock(&q->m);
        write_block(j->o->f, c, j->data, j->len);
        free(j);
    }
    libdeflate_free_compressor(c);
    return NULL;
}

static struct libdeflate_compressor *inline_compressor;

static void submit(Out *o) {
    if (workers == 0) { write_block(o->f, inline_compressor, o->buf, o->len); o->len = 0; return; }
    Job *j = malloc(sizeof *j);
    if (!j) die("out of memory");
    j->next = NULL; j->o = o; j->len = o->len;
    memcpy(j->data, o->buf, o->len);
    o->len = 0;
    Queue *q = &queues[(o - outs) % workers];
    pthread_mutex_lock(&q->m);
    while (q->count > 128) pthread_cond_wait(&q->room, &q->m);
    if (q->tail) q->tail->next = j; else q->head = j;
    q->tail = j; q->count++;
    pthread_cond_signal(&q->ready);
    pthread_mutex_unlock(&q->m);
}

static void put(Out *o, const void *data, size_t n) {
    const unsigned char *p = data;
    while (n) {
        size_t k = BLOCK - o->len < n ? BLOCK - o->len : n;
        memcpy(o->buf + o->len, p, k);
        o->len += k; p += k; n -= k;
        if (o->len == BLOCK) submit(o);
    }
}

// MARK: The header

typedef struct { unsigned char *bytes; size_t len, cap; int32_t n_ref; uint64_t *start, total; } Header;

static void hput(Header *h, const void *p, size_t n) {
    if (h->len + n > h->cap) { h->cap = (h->len + n) * 2; h->bytes = realloc(h->bytes, h->cap); if (!h->bytes) die("out of memory"); }
    memcpy(h->bytes + h->len, p, n); h->len += n;
}

// Reads a BAM header; its bytes kept whole, each reference's start along the genome.
static int read_header(Reader *r, Header *h) {
    memset(h, 0, sizeof *h);
    char magic[4];
    if (rd(r, magic, 4)) return -1;
    if (memcmp(magic, "BAM\1", 4)) return 1;   // records only (a .bin file): the caller has read 4 bytes of the first one
    int32_t l_text, n_ref;
    if (rd(r, &l_text, 4) || l_text < 0) die("damaged header");
    char *text = malloc((size_t)l_text + 1);
    if (rd(r, text, (size_t)l_text)) die("damaged header");
    if (rd(r, &n_ref, 4) || n_ref < 0) die("damaged header");
    hput(h, "BAM\1", 4); hput(h, &l_text, 4); hput(h, text, (size_t)l_text); hput(h, &n_ref, 4);
    free(text);
    h->n_ref = n_ref;
    h->start = calloc((size_t)n_ref + 1, sizeof(uint64_t));
    for (int32_t i = 0; i < n_ref; i++) {
        int32_t l_name, l_ref;
        if (rd(r, &l_name, 4) || l_name < 0) die("damaged header");
        char *name = malloc((size_t)l_name);
        if (rd(r, name, (size_t)l_name) || rd(r, &l_ref, 4)) die("damaged header");
        hput(h, &l_name, 4); hput(h, name, (size_t)l_name); hput(h, &l_ref, 4);
        free(name);
        h->start[i] = h->total;
        h->total += (uint64_t)(l_ref > 0 ? l_ref : 0);
    }
    return 0;
}

static void write_header_file(const char *path, Header *h) {
    FILE *f = fopen(path, "wb");
    if (!f) die(path);
    struct libdeflate_compressor *c = libdeflate_alloc_compressor(level);
    for (size_t at = 0; at < h->len; at += BLOCK) write_block(f, c, h->bytes + at, h->len - at < BLOCK ? h->len - at : BLOCK);
    fwrite(eof_block, 1, 28, f);
    libdeflate_free_compressor(c);
    if (fclose(f)) die(path);
}

// MARK: split

// The bin a record falls in: its place along the genome (the references end to end) cut in `mapped` equal stretches; a record
// with no reference goes to the last bin, `mapped`. split and keep use this one rule.
static int bin_of(const Header *h, int32_t ref, int64_t pos, int mapped) {
    if (ref < 0 || ref >= h->n_ref || h->total == 0) return mapped;
    int64_t along = (int64_t)h->start[ref] + (pos < 0 ? 0 : pos);
    if (along < 0) along = 0;
    int b = (int)((__uint128_t)(uint64_t)along * (unsigned)mapped / h->total);
    return b >= mapped ? mapped - 1 : b;
}

// --halo BP (20 December 2026, markdup per bin): a record within BP of a bin's edge is also written to the neighbouring bin's
// context file (NNNN.ctx), so each bin's markdup sees every duplicate of its own records: samtools finds duplicates by their
// unclipped 5' ends, and a soft-clipped copy can lie across the cut (15 December 2026: one record of 694 M). `keep` drops
// the context again after markdup.
static long long halo = 0;

static Out *bin_out(int index, int number, const char *prefix, const char *ext) {
    Out *o = &outs[index];
    if (!o->f) {
        size_t n = strlen(prefix) + 16;
        o->path = malloc(n);
        snprintf(o->path, n, "%s%04d.%s", prefix, number, ext);
        o->f = fopen(o->path, "wb");
        if (!o->f) die(o->path);
        setvbuf(o->f, NULL, _IOFBF, 1 << 18);
    }
    return o;
}

// --quals FILE (23 December 2026): the bases of each quality, counted as the records pass, so a build knows its Q30 with no
// second reading of the file. Every read once: secondary and supplementary records are left out (minibwa gives them the
// read's bases again). Four tables in turn: neighbouring bases mostly share a quality, and one table would wait for its
// own last write.
typedef struct { uint64_t reads, missing, of[4][256]; } Quals;

static void count_quals(Quals *q, const unsigned char *rec, size_t size) {
    uint16_t cigar, flag;
    int32_t len;
    memcpy(&cigar, rec + 12, 2); memcpy(&flag, rec + 14, 2); memcpy(&len, rec + 16, 4);
    if (flag & 0x900) return;
    size_t at = 32 + (size_t)rec[8] + 4 * (size_t)cigar;
    if (len < 0 || at + ((size_t)len + 1) / 2 + (size_t)len > size) die("damaged BAM record");
    const unsigned char *p = rec + at + ((size_t)len + 1) / 2;
    q->reads++;
    if (len == 0) return;
    if (p[0] == 0xff) { q->missing += (uint64_t)len; return; }      // a read kept without its qualities
    int32_t i = 0;
    for (; i + 4 <= len; i += 4) { q->of[0][p[i]]++; q->of[1][p[i + 1]]++; q->of[2][p[i + 2]]++; q->of[3][p[i + 3]]++; }
    for (; i < len; i++) q->of[0][p[i]]++;
}

// Lines of "name TAB number": reads, missing (bases with no quality), then each quality that occurs.
static void write_quals(const Quals *q, const char *path) {
    FILE *f = fopen(path, "w");
    if (!f) die(path);
    fprintf(f, "reads\t%llu\nmissing\t%llu\n", (unsigned long long)q->reads, (unsigned long long)q->missing);
    for (int v = 0; v < 256; v++) {
        uint64_t n = q->of[0][v] + q->of[1][v] + q->of[2][v] + q->of[3][v];
        if (n) fprintf(f, "%d\t%llu\n", v, (unsigned long long)n);
    }
    if (fclose(f)) die(path);
}

static int split_main(int argc, char **argv) {
    int nbins = 0;
    const char *header = NULL, *prefix = NULL, *qualsPath = NULL;
    for (int i = 2; i < argc; i++) {
        if (!strcmp(argv[i], "--bins") && i + 1 < argc) nbins = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--header") && i + 1 < argc) header = argv[++i];
        else if (!strcmp(argv[i], "--prefix") && i + 1 < argc) prefix = argv[++i];
        else if (!strcmp(argv[i], "--threads") && i + 1 < argc) workers = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--level") && i + 1 < argc) level = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--halo") && i + 1 < argc) halo = atoll(argv[++i]);
        else if (!strcmp(argv[i], "--quals") && i + 1 < argc) qualsPath = argv[++i];
        else { fprintf(stderr, "genacgt-bins split: unknown argument %s\n", argv[i]); return 2; }
    }
    if (nbins < 2 || !header || !prefix) { fprintf(stderr, "genacgt-bins split --bins N --header H --prefix P\n"); return 2; }
    // One file a bin open at once: more than the 256 descriptors a process started from an app has by default.
    struct rlimit lim;
    if (getrlimit(RLIMIT_NOFILE, &lim) == 0) {
        rlim_t want = (rlim_t)nbins * (halo > 0 ? 2 : 1) + 64;
        if (lim.rlim_cur < want) { lim.rlim_cur = lim.rlim_max < want ? lim.rlim_max : want; setrlimit(RLIMIT_NOFILE, &lim); }
    }
    {
        char *dir = strdup(header);
        if (mkdir(dirname(dir), 0700) != 0 && errno != EEXIST) die("the bins folder");
        errno = 0;
        free(dir);
    }
    Reader r; reader_open(&r, stdin);
    Header h;
    if (read_header(&r, &h) != 0) die("stdin is not a BAM");
    write_header_file(header, &h);
    inline_compressor = libdeflate_alloc_compressor(level);
    outs = calloc((size_t)nbins * 2, sizeof(Out));   // the bins, then their context files
    pthread_t *tids = NULL;
    if (workers > 0) {
        queues = calloc((size_t)workers, sizeof(Queue));
        tids = calloc((size_t)workers, sizeof(pthread_t));
        for (int w = 0; w < workers; w++) {
            pthread_mutex_init(&queues[w].m, NULL);
            pthread_cond_init(&queues[w].ready, NULL);
            pthread_cond_init(&queues[w].room, NULL);
            pthread_create(&tids[w], NULL, worker, &queues[w]);
        }
    }
    int mapped = nbins - 1;
    Quals *quals = NULL;
    if (qualsPath) { quals = calloc(1, sizeof *quals); if (!quals) die("out of memory"); }
    size_t cap = 1 << 16;
    unsigned char *rec = malloc(cap);
    uint64_t records = 0;
    for (;;) {
        int32_t size;
        if (rd(&r, &size, 4)) break;
        if (size < 32) die("damaged BAM record");
        if ((size_t)size > cap) { cap = (size_t)size; rec = realloc(rec, cap); if (!rec) die("out of memory"); }
        if (rd(&r, rec, (size_t)size)) die("cut-short BAM record");
        if (quals) count_quals(quals, rec, (size_t)size);
        int32_t ref, pos;
        memcpy(&ref, rec, 4); memcpy(&pos, rec + 4, 4);
        int b = bin_of(&h, ref, pos, mapped);
        Out *o = bin_out(b, b, prefix, "bin");
        put(o, &size, 4);
        put(o, rec, (size_t)size);
        records++;
        if (halo > 0 && b < mapped) {
            int before = bin_of(&h, ref, (int64_t)pos - halo, mapped), after = bin_of(&h, ref, (int64_t)pos + halo, mapped);
            if (before != b) { Out *c = bin_out(nbins + before, before, prefix, "ctx"); put(c, &size, 4); put(c, rec, (size_t)size); }
            if (after != b && after != before) { Out *c = bin_out(nbins + after, after, prefix, "ctx"); put(c, &size, 4); put(c, rec, (size_t)size); }
        }
    }
    for (int b = 0; b < nbins * 2; b++) if (outs[b].f && outs[b].len) submit(&outs[b]);
    for (int w = 0; w < workers; w++) {
        pthread_mutex_lock(&queues[w].m); queues[w].done = 1; pthread_cond_signal(&queues[w].ready); pthread_mutex_unlock(&queues[w].m);
        pthread_join(tids[w], NULL);
    }
    int files = 0;
    for (int b = 0; b < nbins * 2; b++) if (outs[b].f) {
        fwrite(eof_block, 1, 28, outs[b].f);
        if (fclose(outs[b].f)) die(outs[b].path);
        files++;
    }
    if (quals) write_quals(quals, qualsPath);
    fprintf(stderr, "genacgt-bins: %llu records into %d of %d bins\n", (unsigned long long)records, files, nbins);
    return 0;
}

// MARK: A part's reads in files (parts --files), for `pairs`

// The reads of a part wait for its aligner spread over files by a hash of their names, so a pair is in one file, the file and its order being
// `samtools collate`'s (24 December 2026; collate's order is kept because minibwa works in batches: the same order gives the same records).
// Each file's reads are spread again by the hash's top bits into sheaves: a sheaf is sorted on one core in little memory, and the sheaves one
// after another are the file in collate's order. A sheaf lies in the file in blocks: a head, the names and the qualities each packed on
// their own, the bases in 2 bits each (4 where a read has more than ACGT) unpacked, as nothing makes those smaller.
enum { SHEAVES = 16, SHEAF_SHIFT = 28, STORE_BLOCK = 1 << 16, STORE_WAITING = 256 };
enum { READ_REVERSE = 1, READ_FIRST = 2, READ_SECOND = 4, READ_BARE = 8, READ_WIDE = 16 };   // bare: no qualities; wide: bases in 4 bits
static const char store_magic[4] = {'G', 'A', 'R', '1'};
// A packed length equal to the raw one: stored as it is. After the blocks comes the list of them, as they lie in the file, then a last
// head: the sheaf SHEAVES, `number` the file's reads, `reads` the list's length, `crc` the list's.
typedef struct { char magic[4]; uint32_t crc, sheaf, number, reads, heads, headsPacked, quals, qualsPacked, bases; } BlockHead;
typedef struct { uint32_t place, size; } BlockPlace;   // place: the sheaf in the top 4 bits, the block's number in it below

// htslib's hash_X31_Wang, which collate spreads and sorts by; `char` is signed on Apple platforms.
static uint32_t name_hash(const unsigned char *s, size_t n) {
    uint32_t h = n ? (uint32_t)(int32_t)(signed char)s[0] : 0;
    for (size_t i = 1; i < n; i++) h = (h << 5) - h + (uint32_t)(int32_t)(signed char)s[i];
    if (!n) return 0;
    h += ~(h << 15); h ^= h >> 10; h += h << 3; h ^= h >> 6; h += ~(h << 11); h ^= h >> 16;
    return h;
}

typedef struct { pthread_mutex_t m; int fd; uint64_t reads; char *path; BlockPlace *blocks; size_t count, cap; } StoreFile;
// A bucket's records: name length, READ_ bits, bases (4 bytes), name, bases in 4 bits, qualities.
typedef struct Bale { struct Bale *next; unsigned char *data; size_t len, cap; uint32_t reads, number, sheaf; StoreFile *to; } Bale;
static struct { pthread_mutex_t m; pthread_cond_t ready, room; Bale *head, *tail, *spare; int waiting, done; } bales =
    { .m = PTHREAD_MUTEX_INITIALIZER, .ready = PTHREAD_COND_INITIALIZER, .room = PTHREAD_COND_INITIALIZER };

static void *grown(void *p, size_t *cap, size_t need) {
    if (need <= *cap) return p;
    *cap = need + need / 4;
    p = realloc(p, *cap);
    if (!p) die("out of memory");
    return p;
}

static uint32_t pack(struct libdeflate_compressor *c, const unsigned char *in, size_t n, unsigned char *out) {
    size_t k = n > 64 ? libdeflate_deflate_compress(c, in, n, out, n - 1) : 0;
    if (!k) { memcpy(out, in, n); return (uint32_t)n; }
    return (uint32_t)k;
}

static void *bale_packer(void *arg) {
    (void)arg;
    struct libdeflate_compressor *c = libdeflate_alloc_compressor(level);
    if (!c) die("out of memory");
    unsigned char *heads = NULL, *quals = NULL, *out = NULL;
    size_t headsCap = 0, qualsCap = 0, outCap = 0;
    unsigned char two[256];                           // two bases of 4 bits each in 2 bits each; 0x80: one is not A, C, G or T
    for (int b = 0; b < 256; b++) {
        static const signed char code[16] = {-1, 0, 1, -1, 2, -1, -1, -1, 3, -1, -1, -1, -1, -1, -1, -1};
        int a = code[b >> 4], z = code[b & 15];
        two[b] = a < 0 || z < 0 ? 0x80 : (unsigned char)(a << 2 | z);
    }
    for (;;) {
        pthread_mutex_lock(&bales.m);
        while (!bales.head && !bales.done) pthread_cond_wait(&bales.ready, &bales.m);
        Bale *b = bales.head;
        if (!b) { pthread_mutex_unlock(&bales.m); break; }
        bales.head = b->next; if (!bales.head) bales.tail = NULL;
        pthread_mutex_unlock(&bales.m);

        heads = grown(heads, &headsCap, b->len); quals = grown(quals, &qualsCap, b->len);
        out = grown(out, &outCap, sizeof(BlockHead) + b->len + 64);
        size_t nh = 0, nq = 0, nb = 0;
        // The bases go to their place at the block's end once the two packed columns are known, so they are gathered after the raw ones here.
        unsigned char *bases = out + sizeof(BlockHead);
        for (size_t at = 0; at < b->len;) {
            unsigned char *r = b->data + at;
            uint32_t l; memcpy(&l, r + 2, 4);
            size_t name = r[0], half = ((size_t)l + 1) / 2;
            const unsigned char *seq = r + 6 + name;
            unsigned char bad = 0, *to = bases + nb;
            size_t i = 0;
            for (; 2 * i + 4 <= l; i += 2) {
                unsigned char x = two[seq[i]], y = two[seq[i + 1]];
                bad |= x | y; *to++ = (unsigned char)(x << 4 | (y & 15));
            }
            if (2 * i < l) {                          // one to three bases left; the empty places read as A
                size_t left = l - 2 * i;
                unsigned char x = left == 1 ? two[(seq[i] & 0xf0) | 1] : two[seq[i]], y = left == 3 ? two[(seq[i + 1] & 0xf0) | 1] : 0;
                bad |= x | y; *to++ = (unsigned char)(x << 4 | (y & 15));
            }
            unsigned char bits = r[1];
            if (bad & 0x80) { bits |= READ_WIDE; memcpy(bases + nb, seq, half); nb += half; }
            else nb = (size_t)(to - bases);
            heads[nh] = r[0]; heads[nh + 1] = bits; memcpy(heads + nh + 2, &l, 4); memcpy(heads + nh + 6, r + 6, name);
            nh += 6 + name;
            at += 6 + name + half;
            if (!(bits & READ_BARE)) { memcpy(quals + nq, b->data + at, l); nq += l; at += l; }
        }
        BlockHead h = { .sheaf = b->sheaf, .number = b->number, .reads = b->reads, .heads = (uint32_t)nh, .quals = (uint32_t)nq, .bases = (uint32_t)nb };
        memcpy(h.magic, store_magic, 4);
        // Written as: head, bases, names, qualities.
        size_t end = sizeof h + nb;
        out = grown(out, &outCap, end + nh + nq + 64);
        h.headsPacked = pack(c, heads, nh, out + end); end += h.headsPacked;
        h.qualsPacked = pack(c, quals, nq, out + end); end += h.qualsPacked;
        memcpy(out, &h, sizeof h);
        h.crc = libdeflate_crc32(0, out + 8, end - 8);
        memcpy(out, &h, sizeof h);
        pthread_mutex_lock(&b->to->m);
        write_all(b->to->fd, out, end, b->to->path);
        b->to->reads += b->reads;
        b->to->blocks = grown(b->to->blocks, &b->to->cap, (b->to->count + 1) * sizeof(BlockPlace));
        b->to->blocks[b->to->count++] = (BlockPlace){ b->sheaf << SHEAF_SHIFT | b->number, (uint32_t)end };
        pthread_mutex_unlock(&b->to->m);

        pthread_mutex_lock(&bales.m);
        b->next = bales.spare; bales.spare = b; bales.waiting--;
        pthread_cond_signal(&bales.room);
        pthread_mutex_unlock(&bales.m);
    }
    libdeflate_free_compressor(c); free(heads); free(quals); free(out);
    return NULL;
}

static Bale *bale_empty(void) {
    pthread_mutex_lock(&bales.m);
    Bale *b = bales.spare;
    if (b) bales.spare = b->next;
    pthread_mutex_unlock(&bales.m);
    if (!b) {
        b = calloc(1, sizeof *b);
        if (!b || !(b->data = malloc(STORE_BLOCK))) die("out of memory");
        b->cap = STORE_BLOCK;
    }
    b->next = NULL; b->len = 0; b->reads = 0;
    return b;
}

static void bale_pack(Bale *b) {
    pthread_mutex_lock(&bales.m);
    while (bales.waiting >= STORE_WAITING) pthread_cond_wait(&bales.room, &bales.m);
    if (bales.tail) bales.tail->next = b; else bales.head = b;
    bales.tail = b; bales.waiting++;
    pthread_cond_signal(&bales.ready);
    pthread_mutex_unlock(&bales.m);
}

// Records from r into the stores: part p's reads into <paths[p]>.<file>, "/dev/null" for a part that is not wanted.
static void store_parts(Reader *r, const int partOf[100], int nparts, char **paths, int files, int threads) {
    struct rlimit limit;
    rlim_t need = (rlim_t)nparts * (rlim_t)files + 64;
    if (getrlimit(RLIMIT_NOFILE, &limit) == 0 && limit.rlim_cur < need) { limit.rlim_cur = need; setrlimit(RLIMIT_NOFILE, &limit); }
    StoreFile *to = calloc((size_t)(nparts * files), sizeof(StoreFile));
    Bale **open_ = calloc((size_t)(nparts * files) * SHEAVES, sizeof(Bale *));
    uint32_t *numbers = calloc((size_t)(nparts * files) * SHEAVES, sizeof(uint32_t));
    uint64_t *counts = calloc((size_t)nparts, sizeof(uint64_t));
    if (!to || !open_ || !numbers || !counts) die("out of memory");
    for (int p = 0; p < nparts; p++) for (int f = 0; f < files; f++) {
        StoreFile *s = &to[p * files + f];
        pthread_mutex_init(&s->m, NULL); s->fd = -1;
        if (!strcmp(paths[p], "/dev/null")) continue;
        s->path = malloc(strlen(paths[p]) + 8);
        sprintf(s->path, "%s.%04d", paths[p], f);
        s->fd = open(s->path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (s->fd < 0) die(s->path);
    }
    pthread_t *tids = calloc((size_t)threads, sizeof(pthread_t));
    for (int t = 0; t < threads; t++) if (pthread_create(&tids[t], NULL, bale_packer, NULL)) die("thread");
    size_t cap = 0;
    unsigned char *whole = NULL;
    for (;;) {
        int32_t size;
        if (rd(r, &size, 4)) break;
        if (size < 32) die("damaged BAM record");
        const unsigned char *rec;
        if (r->len - r->pos >= (size_t)size) { rec = r->data + r->pos; r->pos += (size_t)size; }
        else { whole = grown(whole, &cap, (size_t)size); if (rd(r, whole, (size_t)size)) die("cut-short BAM record"); rec = whole; }
        int32_t pos0, mpos0, l;
        uint16_t cigars, flag;
        memcpy(&pos0, rec + 4, 4); memcpy(&mpos0, rec + 24, 4); memcpy(&l, rec + 16, 4);
        memcpy(&cigars, rec + 12, 2); memcpy(&flag, rec + 14, 2);
        if (flag & 0x900) continue;
        int64_t pos = (int64_t)pos0 + 1, mpos = (int64_t)mpos0 + 1;
        int64_t key = (pos < mpos ? pos : mpos) % 100;
        int p = partOf[key < 0 ? 0 : key];
        counts[p]++;
        size_t name = rec[8], from = 32 + name + 4 * (size_t)cigars, half = ((size_t)(uint32_t)l + 1) / 2;
        if (l < 0 || name < 1 || from + half + (size_t)l > (size_t)size) die("damaged BAM record");
        name--;                                       // without its NUL
        uint32_t hash = name_hash(rec + 32, name);
        int f = p * files + (int)(hash % (uint32_t)files);
        if (to[f].fd < 0) continue;
        size_t b = (size_t)f * SHEAVES + (hash >> SHEAF_SHIFT), len = 6 + name + half + (size_t)l;
        Bale *in = open_[b];
        if (in && in->len + len > in->cap) { bale_pack(in); in = NULL; }
        if (!in) {
            in = open_[b] = bale_empty();
            in->to = &to[f]; in->sheaf = hash >> SHEAF_SHIFT; in->number = numbers[b]++;
            if (len > in->cap) in->data = grown(in->data, &in->cap, len);
        }
        unsigned char *d = in->data + in->len;
        int bare = l > 0 && rec[from + half] == 0xff;
        d[0] = (unsigned char)name;
        d[1] = (unsigned char)((flag & 16 ? READ_REVERSE : 0) | (flag & 0x40 ? READ_FIRST : 0) | (flag & 0x80 ? READ_SECOND : 0) | (bare ? READ_BARE : 0));
        memcpy(d + 2, &l, 4); memcpy(d + 6, rec + 32, name);
        memcpy(d + 6 + name, rec + from, half + (bare ? 0 : (size_t)l));
        in->len += len - (bare ? (size_t)l : 0); in->reads++;
    }
    for (size_t b = 0; b < (size_t)(nparts * files) * SHEAVES; b++) if (open_[b]) bale_pack(open_[b]);
    pthread_mutex_lock(&bales.m); bales.done = 1; pthread_cond_broadcast(&bales.ready); pthread_mutex_unlock(&bales.m);
    for (int t = 0; t < threads; t++) pthread_join(tids[t], NULL);
    for (int f = 0; f < nparts * files; f++) if (to[f].fd >= 0) {
        // The end, with the file's reads: `pairs` refuses a file that a full disk or a crash cut short.
        size_t list = to[f].count * sizeof(BlockPlace);
        BlockHead h = { .sheaf = SHEAVES, .number = (uint32_t)to[f].reads, .reads = (uint32_t)to[f].count, .crc = libdeflate_crc32(0, to[f].blocks, list) };
        memcpy(h.magic, store_magic, 4);
        if (list) write_all(to[f].fd, (unsigned char *)to[f].blocks, list, to[f].path);
        write_all(to[f].fd, (unsigned char *)&h, sizeof h, to[f].path);
        if (close(to[f].fd)) die(to[f].path);
    }
    for (int p = 0; p < nparts; p++) fprintf(stderr, "genacgt-bins: part %d %llu records\n", p + 1, (unsigned long long)counts[p]);
}

// MARK: parts

// A paired BAM or CRAM's reads cut into parts that share no pair, read once: each record goes to the part its pair key falls in,
// the key being what `samtools view -e` reads as ((pos < mpos) * pos + (pos >= mpos) * mpos) % 100 (1-based, 0 for none), the
// part i holding keys from edge i up to edge i+1. Each part is a whole BAM (the header, then its records) for its own collate.
// Six `view -e` filters each decoded and parsed the whole file: on chr20 of a 30x CRAM 2.6 times the CPU of one pipe.
// Every part has a thread that writes it, and the pipe is read ahead, so one slow collate holds neither the others nor the decoder.
// The parts become FASTQ: a record goes on with its name, flags, bases and qualities alone, and secondary and supplementary records (0x900,
// which `samtools fastq -F 0x900` drops) not at all, so collate compresses and stores no tags (--whole: records as they are).
static int parts_main(int argc, char **argv) {
    int edges[102], nedges = 0, first = 2, ahead = 1, whole = 0, files = 0;
    workers = -1;
    for (; first < argc; first++) {
        if (!strcmp(argv[first], "--edges") && first + 1 < argc) {
            char *s = argv[++first];
            while (*s && nedges < 102) { edges[nedges++] = (int)strtol(s, &s, 10); if (*s == ',') s++; }
        } else if (!strcmp(argv[first], "--level") && first + 1 < argc) level = atoi(argv[++first]);
        else if (!strcmp(argv[first], "--threads") && first + 1 < argc) workers = atoi(argv[++first]);
        else if (!strcmp(argv[first], "--no-ahead")) ahead = 0;
        else if (!strcmp(argv[first], "--whole")) whole = 1;
        else if (!strcmp(argv[first], "--files") && first + 1 < argc) files = atoi(argv[++first]);
        else break;
    }
    int nparts = argc - first;
    if (nedges < 3 || nparts != nedges - 1) { fprintf(stderr, "genacgt-bins parts --edges 0,a,b,...,100 [--level L] [--threads T] [--no-ahead] [--whole | --files N] OUT...\n"); return 2; }
    if (workers < 0) workers = nparts;
    int partOf[100];
    for (int k = 0; k < 100; k++) {
        partOf[k] = nparts - 1;
        for (int p = 0; p < nparts; p++) if (k >= edges[p] && k < edges[p + 1]) { partOf[k] = p; break; }
    }
    Reader r; reader_open(&r, stdin);
    if (ahead) r.ahead = ahead_start(STDIN_FILENO);
    Header h;
    if (read_header(&r, &h) != 0) die("stdin is not a BAM");
    if (files > 0) { store_parts(&r, partOf, nparts, argv + first, files, workers > 0 ? workers : 1); return 0; }
    inline_compressor = libdeflate_alloc_compressor(level);
    outs = calloc((size_t)nparts, sizeof(Out));
    pthread_t *tids = NULL;
    if (workers > 0) {
        queues = calloc((size_t)workers, sizeof(Queue));
        tids = calloc((size_t)workers, sizeof(pthread_t));
        for (int w = 0; w < workers; w++) {
            pthread_mutex_init(&queues[w].m, NULL);
            pthread_cond_init(&queues[w].ready, NULL);
            pthread_cond_init(&queues[w].room, NULL);
            pthread_create(&tids[w], NULL, worker, &queues[w]);
        }
    }
    for (int p = 0; p < nparts; p++) {
        outs[p].path = argv[first + p];
        outs[p].f = fopen(outs[p].path, "wb");     // a FIFO opens when its reader does
        if (!outs[p].f) die(outs[p].path);
        setvbuf(outs[p].f, NULL, _IOFBF, 1 << 18);
        put(&outs[p], h.bytes, h.len);
        submit(&outs[p]);                            // the header in blocks of its own, as samtools writes it
    }
    size_t cap = 1 << 16;
    unsigned char *rec = malloc(cap);
    uint64_t *counts = calloc((size_t)nparts, sizeof(uint64_t));
    for (;;) {
        int32_t size;
        if (rd(&r, &size, 4)) break;
        if (size < 32) die("damaged BAM record");
        if ((size_t)size > cap) { cap = (size_t)size; rec = realloc(rec, cap); if (!rec) die("out of memory"); }
        if (rd(&r, rec, (size_t)size)) die("cut-short BAM record");
        int32_t pos0, mpos0;
        memcpy(&pos0, rec + 4, 4); memcpy(&mpos0, rec + 24, 4);
        int64_t pos = (int64_t)pos0 + 1, mpos = (int64_t)mpos0 + 1;
        int64_t key = (pos < mpos ? pos : mpos) % 100;
        int p = partOf[key < 0 ? 0 : key];
        if (!whole) {
            uint16_t cigars, flag;
            int32_t bases;
            memcpy(&cigars, rec + 12, 2); memcpy(&flag, rec + 14, 2); memcpy(&bases, rec + 16, 4);
            if (flag & 0x900) continue;
            size_t name = rec[8], from = 32 + name + 4 * (size_t)cigars, reads = ((size_t)bases + 1) / 2 + (size_t)bases;
            if (bases < 0 || from + reads > (size_t)size) die("damaged BAM record");
            static const unsigned char nowhere[8] = {255, 255, 255, 255, 255, 255, 255, 255};
            memcpy(rec, nowhere, 8);                                       // refID, pos
            rec[9] = 0; rec[10] = 0x48; rec[11] = 0x12;                    // mapping quality, and the bin of a read with no place (4680)
            memset(rec + 12, 0, 2);                                        // no CIGAR
            memcpy(rec + 20, nowhere, 8); memset(rec + 28, 0, 4);          // the mate's place, the template's length
            size = (int32_t)(32 + name + reads);
            put(&outs[p], &size, 4);
            put(&outs[p], rec, 32 + name);
            put(&outs[p], rec + from, reads);
        } else {
            put(&outs[p], &size, 4);
            put(&outs[p], rec, (size_t)size);
        }
        counts[p]++;
    }
    for (int p = 0; p < nparts; p++) if (outs[p].len) submit(&outs[p]);
    for (int w = 0; w < workers; w++) {
        pthread_mutex_lock(&queues[w].m); queues[w].done = 1; pthread_cond_signal(&queues[w].ready); pthread_mutex_unlock(&queues[w].m);
        pthread_join(tids[w], NULL);
    }
    for (int p = 0; p < nparts; p++) {
        fwrite(eof_block, 1, 28, outs[p].f);
        if (fclose(outs[p].f)) die(outs[p].path);
        fprintf(stderr, "genacgt-bins: part %d %llu records\n", p + 1, (unsigned long long)counts[p]);
    }
    return 0;
}

// MARK: cat

// cat --raw: whole BAMs whose header ends its own blocks (`keep --level`) joined as they are: the first one's header and every
// one's record blocks, each one's end-of-file block left out and one written at the end. Nothing is inflated but the headers.
static int cat_raw(int argc, char **argv, int first) {
    // --wait: each file is waited for until it exists (a bin's chain renames its piece into place when it is whole);
    // --remove: each file goes once it is copied.
    int wait = 0, remove = 0;
    for (; first < argc; first++) {
        if (!strcmp(argv[first], "--wait")) wait = 1;
        else if (!strcmp(argv[first], "--remove")) remove = 1;
        else break;
    }
    setvbuf(stdout, NULL, _IOFBF, 1 << 22);
    unsigned char *buf = malloc((size_t)1 << 22);
    if (!buf) die("out of memory");
    for (int i = first; i < argc; i++) {
        reading = argv[i];
        if (wait) while (access(argv[i], F_OK) != 0) usleep(100000);
        FILE *f = fopen(argv[i], "rb");
        if (!f) die(argv[i]);
        setvbuf(f, NULL, _IOFBF, 1 << 22);
        // Through the header (it ends its own blocks, so the stream is then at the first record block); the first file's
        // header is written again, packed here (the same bytes inflated), the others' passed over. A FIFO cannot seek back.
        Reader r; reader_open(&r, f);
        Header h;
        if (read_header(&r, &h) != 0) die("cat --raw: not a BAM");
        if (r.pos != r.len) die("cat --raw: the header does not end its block (made without keep --level?)");
        libdeflate_free_decompressor(r.d);
        if (i == first) {
            struct libdeflate_compressor *c = libdeflate_alloc_compressor(1);
            for (size_t at = 0; at < h.len; at += BLOCK) write_block(stdout, c, h.bytes + at, h.len - at < BLOCK ? h.len - at : BLOCK);
            libdeflate_free_compressor(c);
        }
        // The record blocks as they are, the last 28 bytes (the end-of-file block) held back and dropped at the end.
        size_t held = 0;
        for (;;) {
            size_t n = fread(buf + held, 1, ((size_t)1 << 22) - held, f);
            if (n == 0) break;
            held += n;
            if (held > 28) {
                size_t out = held - 28;
                if (fwrite(buf, 1, out, stdout) != out) die("write");
                memmove(buf, buf + out, 28);
                held = 28;
            }
        }
        if (held != 28 || memcmp(buf, eof_block, 28)) die("cat --raw: the file does not end with the end-of-file block");
        fclose(f);
        if (remove) unlink(argv[i]);
    }
    if (fwrite(eof_block, 1, 28, stdout) != 28 || fflush(stdout)) die("write");
    free(buf);
    return 0;
}

static int cat_main(int argc, char **argv) {
    const char *header = NULL;
    int first = 2;
    level = 0;
    for (; first < argc; first++) {
        if (!strcmp(argv[first], "--header") && first + 1 < argc) header = argv[++first];
        else if (!strcmp(argv[first], "--level") && first + 1 < argc) level = atoi(argv[++first]);
        else if (!strcmp(argv[first], "--raw")) return cat_raw(argc, argv, first + 1);
        else break;
    }
    // No --header: the first whole BAM's own header (sort's: SO:coordinate and its @PG), the others' passed over.
    int own = header == NULL;
    setvbuf(stdout, NULL, _IOFBF, 1 << 20);
    inline_compressor = libdeflate_alloc_compressor(level);
    Out out; memset(&out, 0, sizeof out); out.f = stdout; out.path = "stdout";
    outs = &out;
    if (header) {
        reading = header;
        FILE *f = fopen(header, "rb");
        if (!f) die(header);
        Reader r; reader_open(&r, f);
        Header h;
        if (read_header(&r, &h) != 0) die("the header file is not a BAM");
        put(&out, h.bytes, h.len);
        libdeflate_free_decompressor(r.d);
        fclose(f);
    }
    size_t cap = 1 << 16;
    unsigned char *rec = malloc(cap);
    uint64_t records = 0;
    for (int i = first; i < argc; i++) {
        reading = argv[i];
        FILE *f = fopen(argv[i], "rb");
        if (!f) die(argv[i]);
        Reader r; reader_open(&r, f);
        Header h;
        int kind = read_header(&r, &h);   // 0: a whole BAM, its header passed over; 1: records only, 4 bytes read
        if (own && kind == 0) { put(&out, h.bytes, h.len); own = 0; }
        if (own && kind == 1) die("cat: the first file has no header and none was given");
        int32_t size = 0;
        if (kind == 1) r.pos -= 4;           // the 4 bytes were the first record's size: read them again
        else if (kind < 0) { libdeflate_free_decompressor(r.d); fclose(f); continue; }
        for (;;) {
            if (rd(&r, &size, 4)) break;
            if (size < 32) die("damaged BAM record");
            if ((size_t)size > cap) { cap = (size_t)size; rec = realloc(rec, cap); if (!rec) die("out of memory"); }
            if (rd(&r, rec, (size_t)size)) die("cut-short BAM record");
            put(&out, &size, 4);
            put(&out, rec, (size_t)size);
            records++;
        }
        libdeflate_free_decompressor(r.d);
        fclose(f);
    }
    if (out.len) submit(&out);
    if (fwrite(eof_block, 1, 28, stdout) != 28 || fflush(stdout)) die("write");
    return 0;
}

// MARK: sums

// The records' count and one number for all of them, whatever their order: a 64-bit hash of each record (every field, the name,
// the CIGAR, the bases, the qualities, every tag), added up. A CRAM piece read back must give the numbers of the records that
// went into it. Left out is what a CRAM makes anew or has no place for: the BAM's own index bin, MD and NM (counted again from
// the reference), the order of a record's tags, and an unmapped read's mapping quality and CIGAR.
typedef struct { uint64_t records, sum; } Sums;

static uint64_t mix(uint64_t a, uint64_t b) {
    __uint128_t m = (__uint128_t)(a ^ 0x9E3779B97F4A7C15ull) * (b ^ 0xD6E8FEB86659FD93ull);
    return (uint64_t)m ^ (uint64_t)(m >> 64);
}

static uint64_t hash_bytes(uint64_t h, const unsigned char *p, size_t n) {
    h = mix(h, n);
    for (; n >= 8; p += 8, n -= 8) { uint64_t v; memcpy(&v, p, 8); h = mix(h, v); }
    if (n) { uint64_t v = 0; memcpy(&v, p, n); h = mix(h, v); }
    return h;
}

// How long a tag's value is, its two letters and type passed; 0 when it does not fit in what is left.
static size_t tag_size(const unsigned char *p, size_t left) {
    size_t n = 0;
    switch (p[2]) {
    case 'A': case 'c': case 'C': n = 4; break;
    case 's': case 'S': n = 5; break;
    case 'i': case 'I': case 'f': n = 7; break;
    case 'd': n = 11; break;
    case 'Z': case 'H': {
        const unsigned char *end = memchr(p + 3, 0, left - 3);
        return end ? (size_t)(end - p) + 1 : 0;
    }
    case 'B': {
        if (left < 8) return 0;
        uint32_t count; memcpy(&count, p + 4, 4);
        size_t each = strchr("cC", p[3]) ? 1 : strchr("sS", p[3]) ? 2 : 4;
        n = 8 + (size_t)count * each;
        break;
    }
    }
    return n <= left ? n : 0;
}

// `rec`: a record as in the BAM, its size word passed.
static void add_sums(Sums *s, const unsigned char *rec, size_t size) {
    uint32_t w[8]; memcpy(w, rec, 32);
    // refID, pos, l_read_name | mapq << 8 | bin << 16, n_cigar | flag << 16, l_seq, next refID, next pos, tlen
    const uint32_t names = w[2] & 0xff, cigar = w[3] & 0xffff, flag = w[3] >> 16, bases = w[4];
    const size_t cigarAt = 32 + (size_t)names, seqAt = cigarAt + 4 * (size_t)cigar;
    const size_t tagsAt = seqAt + ((size_t)bases + 1) / 2 + bases;
    if (tagsAt > size) die("damaged BAM record");
    const int unmapped = flag & 4;
    w[2] = names | (unmapped ? 0 : (w[2] & 0xff00));
    if (unmapped) w[3] = flag << 16;
    uint64_t h = hash_bytes(1, (const unsigned char *)w, 32);
    h = hash_bytes(h, rec + 32, unmapped ? names : names + 4 * (size_t)cigar);
    h = hash_bytes(h, rec + seqAt, tagsAt - seqAt);
    uint64_t tags = 0;
    for (size_t at = tagsAt; at < size;) {
        size_t n = size - at >= 4 ? tag_size(rec + at, size - at) : 0;
        if (n == 0) die("damaged tag in a BAM record");
        if (memcmp(rec + at, "MD", 2) && memcmp(rec + at, "NM", 2)) tags += hash_bytes(2, rec + at, n);
        at += n;
    }
    s->records++;
    s->sum += mix(h, tags);
}

static void write_sums(const Sums *s, const char *path) {
    FILE *f = fopen(path, "w");
    if (!f) die(path);
    fprintf(f, "%llu %016llx\n", (unsigned long long)s->records, (unsigned long long)s->sum);
    if (fclose(f)) die(path);
}

static Sums read_sums(const char *path) {
    unsigned long long records, sum;
    FILE *f = fopen(path, "r");
    if (!f || fscanf(f, "%llu %llx", &records, &sum) != 2) die(path);
    fclose(f);
    return (Sums){records, sum};
}

// genacgt-bins sums [--pass] [--out FILE] [--expect FILE [--remove FILE...]]: a BAM on stdin counted and summed. --pass: it goes
// on to stdout as it came (an uncompressed BAM), for a writer after this one. --expect: the numbers must be FILE's, or it
// fails; --remove: only then what the records were made from goes.
static int sums_main(int argc, char **argv) {
    const char *outPath = NULL, *expect = NULL;
    int pass = 0, removeFrom = argc;
    for (int i = 2; i < argc; i++) {
        if (!strcmp(argv[i], "--remove")) { removeFrom = i + 1; break; }
        if (!strcmp(argv[i], "--pass")) pass = 1;
        else if (!strcmp(argv[i], "--out") && i + 1 < argc) outPath = argv[++i];
        else if (!strcmp(argv[i], "--expect") && i + 1 < argc) expect = argv[++i];
        else { fprintf(stderr, "genacgt-bins sums: unknown argument %s\n", argv[i]); return 2; }
    }
    if (removeFrom < argc && !expect) { fprintf(stderr, "genacgt-bins sums: --remove needs --expect\n"); return 2; }
    Out out; memset(&out, 0, sizeof out); out.f = stdout; out.path = "stdout";
    if (pass) {
        level = 0;
        setvbuf(stdout, NULL, _IOFBF, 1 << 20);
        inline_compressor = libdeflate_alloc_compressor(0);
        outs = &out;
    }
    Reader r; reader_open(&r, stdin);
    Header h;
    if (read_header(&r, &h) != 0) die("sums: stdin is not a BAM");
    if (pass) put(&out, h.bytes, h.len);
    Sums sums = {0, 0};
    size_t cap = 1 << 16;
    unsigned char *rec = malloc(cap);
    for (;;) {
        int32_t size;
        if (rd(&r, &size, 4)) break;
        if (size < 32) die("damaged BAM record");
        if ((size_t)size > cap) { cap = (size_t)size; rec = realloc(rec, cap); if (!rec) die("out of memory"); }
        if (rd(&r, rec, (size_t)size)) die("cut-short BAM record");
        add_sums(&sums, rec, (size_t)size);
        if (pass) { put(&out, &size, 4); put(&out, rec, (size_t)size); }
    }
    if (pass) {
        if (out.len) submit(&out);
        if (fwrite(eof_block, 1, 28, stdout) != 28 || fflush(stdout)) die("write");
    }
    if (outPath) write_sums(&sums, outPath);
    if (expect) {
        Sums want = read_sums(expect);
        if (want.records != sums.records) {
            fprintf(stderr, "genacgt-bins: the file read back holds %llu records, %llu went into it\n",
                    (unsigned long long)sums.records, (unsigned long long)want.records);
            return 1;
        }
        if (want.sum != sums.sum) {
            fprintf(stderr, "genacgt-bins: the file read back does not hold the records that went into it (%llu records, their sums differ)\n",
                    (unsigned long long)sums.records);
            return 1;
        }
        for (int k = removeFrom; k < argc; k++) unlink(argv[k]);
    }
    if (!outPath && !expect && !pass) printf("%llu %016llx\n", (unsigned long long)sums.records, (unsigned long long)sums.sum);
    return 0;
}

// MARK: keep

// After a bin's markdup (it read the bin with its context): only the bin's own records go on, the header first. Reads a BAM
// (BGZF, level 0 or any) on stdin, writes an uncompressed BAM on stdout. genacgt-bins keep --bins N --bin K
// --sums FILE: the count and the sum of the records passed on, what the CRAM made of them is read back against (`sums`).
// --level L packs the records itself (each bin's chain on its own core, 20 December 2026: one view packing every bin was the
// step's limit); the header then ends its own block(s), so `cat --raw` can join the bins' bytes without reading them.
static int keep_main(int argc, char **argv) {
    int nbins = 0, want = -1, lvl = 0, removeFrom = argc;
    const char *outPath = NULL, *sumsPath = NULL;
    Sums sums = {0, 0};
    for (int i = 2; i < argc; i++) {
        if (!strcmp(argv[i], "--out") && i + 1 < argc) { outPath = argv[++i]; continue; }
        if (!strcmp(argv[i], "--sums") && i + 1 < argc) { sumsPath = argv[++i]; continue; }
        if (!strcmp(argv[i], "--remove")) { removeFrom = i + 1; break; }
        if (!strcmp(argv[i], "--bins") && i + 1 < argc) nbins = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--bin") && i + 1 < argc) want = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--level") && i + 1 < argc) lvl = atoi(argv[++i]);
        else { fprintf(stderr, "genacgt-bins keep: unknown argument %s\n", argv[i]); return 2; }
    }
    if (nbins < 2 || want < 0 || want >= nbins) { fprintf(stderr, "genacgt-bins keep --bins N --bin K\n"); return 2; }
    int mapped = nbins - 1;
    level = lvl;
    // --out: the bin's piece in a file of its own, FILE.part until it is whole, so the chain ends (and its place goes to the
    // next bin) without waiting for the reader; `cat --raw --wait` takes the pieces in order as they appear.
    char part[4096];
    FILE *target = stdout;
    if (outPath) {
        snprintf(part, sizeof part, "%s.part", outPath);
        target = fopen(part, "wb");
        if (!target) die(part);
    }
    setvbuf(target, NULL, _IOFBF, 1 << 20);
    inline_compressor = libdeflate_alloc_compressor(level);
    Out out; memset(&out, 0, sizeof out); out.f = target; out.path = outPath ? part : "stdout";
    outs = &out;
    Reader r; reader_open(&r, stdin);
    Header h;
    if (read_header(&r, &h) != 0) die("keep: stdin is not a BAM");
    put(&out, h.bytes, h.len);
    if (out.len) submit(&out);   // the header's last block ends with it: the records start a block of their own
    size_t cap = 1 << 16;
    unsigned char *rec = malloc(cap);
    for (;;) {
        int32_t size;
        if (rd(&r, &size, 4)) break;
        if (size < 32) die("damaged BAM record");
        if ((size_t)size > cap) { cap = (size_t)size; rec = realloc(rec, cap); if (!rec) die("out of memory"); }
        if (rd(&r, rec, (size_t)size)) die("cut-short BAM record");
        int32_t ref, pos;
        memcpy(&ref, rec, 4); memcpy(&pos, rec + 4, 4);
        if (bin_of(&h, ref, pos, mapped) != want) continue;
        if (sumsPath) add_sums(&sums, rec, (size_t)size);
        put(&out, &size, 4);
        put(&out, rec, (size_t)size);
    }
    if (sumsPath) write_sums(&sums, sumsPath);
    if (out.len) submit(&out);
    if (fwrite(eof_block, 1, 28, target) != 28 || fflush(target)) die("write");
    if (outPath) {
        if (fclose(target)) die(part);
        if (rename(part, outPath)) die(outPath);
    }
    for (int k = removeFrom; k < argc; k++) unlink(argv[k]);
    return 0;
}

// MARK: pairs

typedef struct { uint32_t len; unsigned char name, bits; const unsigned char *text, *bases, *quals; } StoredRead;
typedef struct { uint64_t at; uint32_t place, size; } StoredBlock;
typedef struct { int fd, left; char *path; StoredBlock *blocks; size_t count; uint64_t reads, seen; } OpenStore;   // blocks in order of sheaf and number
typedef struct {
    OpenStore *from; int sheaf, state;                // 0 free, 1 to do, 2 done
    unsigned char *out, *lone; size_t outCap, loneCap, outLen, loneLen; uint64_t pairs, singles;
} Sheaf;
// What a worker needs for the sheaf it is at, kept for its next one.
typedef struct {
    struct libdeflate_decompressor *d;
    unsigned char *data, *heads, *quals; StoredRead *reads; uint64_t *order, *scratch;
    size_t dataCap, headsCap, qualsCap, readsCap, orderCap, scratchCap;
} Bench;
static struct {
    pthread_mutex_t m; pthread_cond_t changed; Sheaf *slot; int slots; int64_t issued, taken, written; int done;
} press = { .m = PTHREAD_MUTEX_INITIALIZER, .changed = PTHREAD_COND_INITIALIZER };

static int block_order(const void *a, const void *b) {
    uint32_t x = ((const StoredBlock *)a)->place, y = ((const StoredBlock *)b)->place;
    return x < y ? -1 : x > y;
}

static void damaged(const OpenStore *s) { reading = s->path; die("damaged reads file"); }

static void read_at(const OpenStore *s, void *to, size_t n, uint64_t at) {
    for (size_t got = 0; got < n;) {
        ssize_t k = pread(s->fd, (unsigned char *)to + got, n - got, (off_t)(at + got));
        if (k < 0 && errno == EINTR) continue;
        if (k < 0) die(s->path);
        if (k == 0) damaged(s);
        got += (size_t)k;
    }
}

// A file of the store with the list of its blocks. The blocks themselves are read a sheaf at a time by the worker that joins it: whole files,
// 155 MB each and two at a time, with a slot of buffers for each of 8 sheaves were 1.4 GB beside the aligner, too much for 16 GB (24 December 2026).
static OpenStore *store_open(const char *path) {
    OpenStore *s = calloc(1, sizeof *s);
    struct stat st;
    if (!s || !(s->path = strdup(path))) die("out of memory");
    s->fd = open(path, O_RDONLY);
    if (s->fd < 0 || fstat(s->fd, &st)) die(path);
    errno = 0;
    uint64_t len = (uint64_t)st.st_size, at = 0;
    BlockHead h;
    if (len >= sizeof h) read_at(s, &h, sizeof h, len - sizeof h);
    if (len < sizeof h || memcmp(h.magic, store_magic, 4) || h.sheaf != SHEAVES) { reading = path; die("cut-short reads file"); }
    s->count = h.reads; s->reads = h.number;
    size_t list = s->count * sizeof(BlockPlace);
    if (len - sizeof h < list) damaged(s);
    BlockPlace *places = malloc(list + 1);
    s->blocks = malloc((s->count + 1) * sizeof(StoredBlock));
    if (!places || !s->blocks) die("out of memory");
    read_at(s, places, list, len - sizeof h - list);
    if (libdeflate_crc32(0, places, list) != h.crc) damaged(s);
    for (size_t i = 0; i < s->count; i++) { s->blocks[i] = (StoredBlock){ at, places[i].place, places[i].size }; at += places[i].size; }
    if (at != len - sizeof h - list) damaged(s);
    free(places);
    qsort(s->blocks, s->count, sizeof(StoredBlock), block_order);
    return s;
}

// The FASTQ text of a read, as `samtools fastq -n`: a read on the reverse strand turned back, B for qualities that are not there.
static uint32_t four_forward[256], four_reverse[256];
static void four_tables(void) {
    for (int b = 0; b < 256; b++) {
        unsigned char f[4], v[4];
        for (int i = 0; i < 4; i++) { int c = b >> (6 - 2 * i) & 3; f[i] = (unsigned char)"ACGT"[c]; v[3 - i] = (unsigned char)"TGCA"[c]; }
        memcpy(&four_forward[b], f, 4); memcpy(&four_reverse[b], v, 4);
    }
}

static unsigned char *fastq_text(unsigned char *d, const StoredRead *r) {
    size_t l = r->len;
    *d++ = '@'; memcpy(d, r->text, r->name); d += r->name; *d++ = '\n';
    if (r->bits & READ_WIDE) {
        for (size_t i = 0; i < l; i++) {
            size_t k = r->bits & READ_REVERSE ? l - 1 - i : i;
            unsigned base = r->bases[k >> 1] >> (k & 1 ? 0 : 4) & 15;
            d[i] = (unsigned char)(r->bits & READ_REVERSE ? "=TGKCYSBAWRDMHVN" : "=ACMGRSVTWYHKDBN")[base];
        }
    } else if (r->bits & READ_REVERSE) {
        // The last byte's empty places come first: the whole bytes from the end back, then that byte's own bases in front of them.
        size_t whole = l / 4, rest = l & 3;
        unsigned char last[4];
        if (rest) { memcpy(last, &four_reverse[r->bases[whole]], 4); memcpy(d, last + 4 - rest, rest); }
        for (size_t i = 0; i < whole; i++) memcpy(d + rest + 4 * i, &four_reverse[r->bases[whole - 1 - i]], 4);
    } else {
        for (size_t i = 0; 4 * i < l; i++) memcpy(d + 4 * i, &four_forward[r->bases[i]], 4);   // up to 3 bytes more, written over next
    }
    d += l;
    memcpy(d, "\n+\n", 3); d += 3;
    if (r->bits & READ_BARE) memset(d, 'B', l);
    else if (r->bits & READ_REVERSE) for (size_t i = 0; i < l; i++) d[i] = (unsigned char)(r->quals[l - 1 - i] + 33);
    else for (size_t i = 0; i < l; i++) d[i] = (unsigned char)(r->quals[i] + 33);
    d += l;
    *d++ = '\n';
    return d;
}

static int name_order(const StoredRead *a, const StoredRead *b) {
    int c = memcmp(a->text, b->text, a->name < b->name ? a->name : b->name);
    return c ? c : (int)a->name - (int)b->name;
}

// The pairs of a sheaf into s->out; how many reads it has.
static size_t sheaf_press(Sheaf *s, Bench *w) {
    OpenStore *f = s->from;
    size_t first = 0, end, size = 0, heads = 0, quals = 0, n = 0;
    while (first < f->count && (int)(f->blocks[first].place >> SHEAF_SHIFT) < s->sheaf) first++;
    for (end = first; end < f->count && (int)(f->blocks[end].place >> SHEAF_SHIFT) == s->sheaf; end++) size += f->blocks[end].size;
    w->data = grown(w->data, &w->dataCap, size + 1);
    size = 0;
    for (size_t b = first; b < end; b++) {
        const StoredBlock *k = &f->blocks[b];
        BlockHead h;
        if (k->size < sizeof h) damaged(f);
        read_at(f, w->data + size, k->size, k->at);
        memcpy(&h, w->data + size, sizeof h);
        if (memcmp(h.magic, store_magic, 4) || h.sheaf >= SHEAVES || (h.sheaf << SHEAF_SHIFT | h.number) != k->place
            || sizeof h + (uint64_t)h.bases + h.headsPacked + h.qualsPacked != k->size || libdeflate_crc32(0, w->data + size + 8, k->size - 8) != h.crc) damaged(f);
        size += k->size; heads += h.heads; quals += h.quals; n += h.reads;
    }
    w->heads = grown(w->heads, &w->headsCap, heads + 1); w->quals = grown(w->quals, &w->qualsCap, quals + 1);
    w->reads = grown(w->reads, &w->readsCap, (n + 1) * sizeof(StoredRead));
    w->order = grown(w->order, &w->orderCap, (n + 1) * 8); w->scratch = grown(w->scratch, &w->scratchCap, (n + 1) * 8);
    size_t nh = 0, nq = 0, at = 0, text = 0;
    const unsigned char *in = w->data;
    for (size_t b = first; b < end; b++) {
        BlockHead h;
        memcpy(&h, in, sizeof h); in += sizeof h;
        const unsigned char *bases = in; in += h.bases;
        size_t got;
        if (h.headsPacked == h.heads) memcpy(w->heads + nh, in, h.heads);
        else if (libdeflate_deflate_decompress(w->d, in, h.headsPacked, w->heads + nh, h.heads, &got) || got != h.heads) damaged(f);
        in += h.headsPacked;
        if (h.qualsPacked == h.quals) memcpy(w->quals + nq, in, h.quals);
        else if (libdeflate_deflate_decompress(w->d, in, h.qualsPacked, w->quals + nq, h.quals, &got) || got != h.quals) damaged(f);
        in += h.qualsPacked;
        const unsigned char *p = w->heads + nh, *q = w->quals + nq;
        for (uint32_t i = 0; i < h.reads; i++, at++) {
            StoredRead *r = &w->reads[at];
            r->name = p[0]; r->bits = p[1]; memcpy(&r->len, p + 2, 4); r->text = p + 6; p += 6 + r->name;
            r->bases = bases; bases += r->bits & READ_WIDE ? ((size_t)r->len + 1) / 2 : ((size_t)r->len + 3) / 4;
            r->quals = q; if (!(r->bits & READ_BARE)) q += r->len;
            w->order[at] = (uint64_t)name_hash(r->text, r->name) << 32 | at;
            text += 2 * (size_t)r->len + r->name + 6;
        }
        nh += h.heads; nq += h.quals;
    }
    // By the hash (its top bits are the sheaf's, the same in all), three passes of 10 bits, each leaving equal ones as they came.
    for (int shift = 32; shift < 32 + SHEAF_SHIFT; shift += 10) {
        size_t count[1025] = {0};
        for (size_t i = 0; i < n; i++) count[(w->order[i] >> shift & 1023) + 1]++;
        for (int i = 0; i < 1024; i++) count[i + 1] += count[i];
        for (size_t i = 0; i < n; i++) w->scratch[count[w->order[i] >> shift & 1023]++] = w->order[i];
        uint64_t *swap = w->order; w->order = w->scratch; w->scratch = swap;
        size_t cap = w->orderCap; w->orderCap = w->scratchCap; w->scratchCap = cap;
    }
    s->out = grown(s->out, &s->outCap, text + 64);
    unsigned char *out = s->out;
    s->loneLen = 0; s->pairs = s->singles = 0;
    for (size_t i = 0, j; i < n; i = j) {
        // Reads of one hash: by name, then the read's number (collate's order), then as they came. Nearly always one pair.
        for (j = i + 1; j < n && w->order[j] >> 32 == w->order[i] >> 32; j++) {
            uint64_t x = w->order[j];
            const StoredRead *r = &w->reads[(uint32_t)x];
            size_t k = j;
            for (; k > i; k--) {
                const StoredRead *o = &w->reads[(uint32_t)w->order[k - 1]];
                int c = name_order(r, o);
                if (c > 0 || (c == 0 && (r->bits >> 1 & 3) >= (o->bits >> 1 & 3))) break;
                w->order[k] = w->order[k - 1];
            }
            w->order[k] = x;
        }
        for (size_t a = i, b; a < j; a = b) {
            // A name's reads, as samtools fastq takes them: of several first (or second) reads the first one with qualities.
            const StoredRead *best[3] = {NULL, NULL, NULL}, *head = &w->reads[(uint32_t)w->order[a]];
            for (b = a; b < j; b++) {
                const StoredRead *r = &w->reads[(uint32_t)w->order[b]];
                if (b > a && name_order(r, head)) break;
                int which = (r->bits >> 1 & 3) % 3;    // neither or both: 0, no part of a pair
                if (!best[which] || ((best[which]->bits & READ_BARE) && !(r->bits & READ_BARE))) best[which] = r;
            }
            if (best[1] && best[2]) { out = fastq_text(fastq_text(out, best[1]), best[2]); s->pairs++; }
            else if (best[1] || best[2]) {
                const StoredRead *r = best[1] ? best[1] : best[2];
                s->lone = grown(s->lone, &s->loneCap, s->loneLen + 2 * (size_t)r->len + r->name + 16);
                s->loneLen = (size_t)(fastq_text(s->lone + s->loneLen, r) - s->lone); s->singles++;
            }
        }
    }
    s->outLen = (size_t)(out - s->out);
    return n;
}

static void *press_worker(void *arg) {
    (void)arg;
    Bench w = {0};
    w.d = libdeflate_alloc_decompressor();
    if (!w.d) die("out of memory");
    for (;;) {
        pthread_mutex_lock(&press.m);
        while (press.taken == press.issued && !press.done) pthread_cond_wait(&press.changed, &press.m);
        if (press.taken == press.issued) { pthread_mutex_unlock(&press.m); break; }
        Sheaf *s = &press.slot[press.taken++ % press.slots];
        pthread_mutex_unlock(&press.m);
        OpenStore *f = s->from;
        size_t reads = sheaf_press(s, &w);
        pthread_mutex_lock(&press.m);
        f->seen += reads;
        int last = --f->left == 0;
        if (last && f->seen != f->reads) damaged(f);
        s->state = 2;
        pthread_cond_broadcast(&press.changed);
        pthread_mutex_unlock(&press.m);
        if (last) { close(f->fd); free(f->path); free(f->blocks); free(f); }
    }
    libdeflate_free_decompressor(w.d); free(w.data); free(w.heads); free(w.quals); free(w.reads); free(w.order); free(w.scratch);
    return NULL;
}

typedef struct { const char *store; int files, keep; } Loading;
static void *press_loader(void *arg) {
    Loading *l = arg;
    for (int f = 0; f < l->files; f++) {
        OpenStore *s = NULL;
        for (int k = 0; k < SHEAVES; k++) {
            pthread_mutex_lock(&press.m);
            while (press.issued - press.written >= press.slots) pthread_cond_wait(&press.changed, &press.m);
            pthread_mutex_unlock(&press.m);
            if (!s) {                                 // a file is opened, and leaves its folder, when the first of its sheaves has a slot
                char *path = malloc(strlen(l->store) + 8);
                if (!path) die("out of memory");
                sprintf(path, "%s.%04d", l->store, f);
                s = store_open(path);
                s->left = SHEAVES;
                if (!l->keep) unlink(path);
                free(path);
            }
            pthread_mutex_lock(&press.m);
            Sheaf *to = &press.slot[press.issued % press.slots];
            to->from = s; to->sheaf = k; to->state = 1; press.issued++;
            pthread_cond_broadcast(&press.changed);
            pthread_mutex_unlock(&press.m);
        }
    }
    pthread_mutex_lock(&press.m); press.done = 1; pthread_cond_broadcast(&press.changed); pthread_mutex_unlock(&press.m);
    return NULL;
}

// A part's reads out of `parts --files` as `samtools collate -u -O -n N | samtools fastq -n -F 0x900 -o OUT -0 /dev/null -s SINGLES` would
// write them, byte for byte: pairs interleaved to OUT (stdout), a read without its mate to SINGLES. collate and fastq passed the pairs on
// one core, 355,000 a second, and the aligner of an M5 Pro stood waiting on 10 of its 18 (24 December 2026).
static int pairs_main(int argc, char **argv) {
    int i = 2, files = 0, threads = 4;
    const char *lone = NULL, *to = NULL;
    Loading l = {0};
    for (; i < argc; i++) {
        if (!strcmp(argv[i], "--files") && i + 1 < argc) files = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--threads") && i + 1 < argc) threads = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--singles") && i + 1 < argc) lone = argv[++i];
        else if (!strcmp(argv[i], "--out") && i + 1 < argc) to = argv[++i];
        else if (!strcmp(argv[i], "--keep")) l.keep = 1;
        else break;
    }
    if (i != argc - 1 || files < 1 || threads < 1) { fprintf(stderr, "genacgt-bins pairs --files N [--threads T] [--singles FILE.gz] [--out FILE] [--keep] STORE\n"); return 2; }
    l.store = argv[i]; l.files = files;
    int out = to ? open(to, O_WRONLY | O_CREAT | O_TRUNC, 0600) : STDOUT_FILENO;
    if (out < 0) die(to);
    FILE *singles = NULL;
    struct libdeflate_compressor *c = NULL;
    if (lone) { singles = fopen(lone, "wb"); if (!singles) die(lone); c = libdeflate_alloc_compressor(1); if (!c) die("out of memory"); }
    four_tables();
    press.slots = threads + 1;                        // one being written, one in the making for each thread
    press.slot = calloc((size_t)press.slots, sizeof(Sheaf));
    pthread_t loader, tid;
    if (!press.slot || pthread_create(&loader, NULL, press_loader, &l)) die("thread");
    for (int t = 0; t < threads; t++) { if (pthread_create(&tid, NULL, press_worker, NULL)) die("thread"); pthread_detach(tid); }
    uint64_t pairs = 0, alone = 0;
    for (int64_t t = 0; t < (int64_t)files * SHEAVES; t++) {
        Sheaf *s = &press.slot[t % press.slots];
        pthread_mutex_lock(&press.m);
        while (press.issued <= t || s->state != 2) pthread_cond_wait(&press.changed, &press.m);
        pthread_mutex_unlock(&press.m);
        write_all(out, s->out, s->outLen, "write");
        if (singles) for (size_t at = 0; at < s->loneLen; at += BLOCK) write_block(singles, c, s->lone + at, s->loneLen - at < BLOCK ? s->loneLen - at : BLOCK);
        pairs += s->pairs; alone += s->singles;
        pthread_mutex_lock(&press.m);
        s->state = 0; press.written++;
        pthread_cond_broadcast(&press.changed);
        pthread_mutex_unlock(&press.m);
    }
    pthread_join(loader, NULL);
    if (singles) { fwrite(eof_block, 1, 28, singles); if (fclose(singles)) die(lone); }
    if (out != STDOUT_FILENO && close(out)) die(to);
    fprintf(stderr, "genacgt-bins: %llu pairs, %llu reads without a mate\n", (unsigned long long)pairs, (unsigned long long)alone);
    return 0;
}

// MARK: drain

// Memory macOS could hand out now without compressing or swapping (free, inactive, speculative pages).
static uint64_t memory_free(void) {
    vm_statistics64_data_t vm; mach_msg_type_number_t n = HOST_VM_INFO64_COUNT;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &n) != KERN_SUCCESS) return UINT64_MAX;
    return ((uint64_t)vm.free_count + vm.inactive_count + vm.speculative_count) * (uint64_t)vm_kernel_page_size;
}

static int drain_main(int argc, char **argv) {
    // genacgt-bins drain PATH [--hold MB] [--remove FILE...]
    int i = 3; uint64_t hold = UINT64_MAX;
    if (i + 1 < argc && !strcmp(argv[i], "--hold")) { hold = strtoull(argv[i + 1], NULL, 10) << 20; i += 2; }
    if (argc < 3 || (i < argc && strcmp(argv[i], "--remove"))) { fprintf(stderr, "genacgt-bins drain PATH [--hold MB] [--remove FILE...]\n"); return 2; }
    int removeFrom = i + 1;
    // The whole sorted bin is read first, then its turn is waited for: a tool before this one that writes as it goes
    // (markdup after sort) must not stand still on a full pipe while earlier bins are read, or the bins are marked one
    // at a time (15 December 2026: 100-118 s against 85 for chr1-3). Held in memory up to --hold (the memory its sort
    // had), and only while macOS has 3 GB free; the rest goes into PATH.spill beside the FIFO and is read back in its turn
    // (19 December 2026: on 16 GB the last bins held 5 GB at the end of the sort and swap grew 1.4 GB in a minute).
    const uint64_t reserve = (uint64_t)3 << 30;
    size_t cap = 1 << 24, len = 0;
    unsigned char *buf = malloc(cap);
    if (!buf) die("out of memory");
    char spillPath[4096]; snprintf(spillPath, sizeof spillPath, "%s.spill", argv[2]);
    int spill = -1; size_t sinceCheck = 0;
    unsigned char *chunk = NULL; const size_t chunkSize = (size_t)1 << 24;
    for (;;) {
        if (spill < 0) {
            if (len == cap) {
                int full = (uint64_t)cap * 2 > hold;
                if (!full && sinceCheck >= ((size_t)64 << 20)) { sinceCheck = 0; full = memory_free() < reserve + cap; }
                if (full) {
                    spill = open(spillPath, O_WRONLY | O_CREAT | O_TRUNC, 0600);
                    if (spill < 0) die(spillPath);
                    chunk = malloc(chunkSize); if (!chunk) die("out of memory");
                    continue;
                }
                cap *= 2; buf = realloc(buf, cap); if (!buf) die("out of memory");
            }
            // At most 1 GB a call: macOS refuses a read of more than 2 GB (EINVAL), and a whole bin is larger (15 December
            // 2026: 118 bins of a 19x kit, "read: Invalid argument").
            size_t want = cap - len > ((size_t)1 << 30) ? ((size_t)1 << 30) : cap - len;
            ssize_t n = read(0, buf + len, want);
            if (n == 0) break;
            if (n < 0) { if (errno == EINTR) continue; die("read"); }
            len += (size_t)n; sinceCheck += (size_t)n;
        } else {
            ssize_t n = read(0, chunk, chunkSize);
            if (n == 0) break;
            if (n < 0) { if (errno == EINTR) continue; die("read"); }
            write_all(spill, chunk, (size_t)n, spillPath);
        }
    }
    int fd = open(argv[2], O_WRONLY);
    if (fd < 0) die(argv[2]);
    write_all(fd, buf, len, "write");
    free(buf);
    if (spill >= 0) {
        if (close(spill)) die(spillPath);
        int in = open(spillPath, O_RDONLY);
        if (in < 0) die(spillPath);
        unlink(spillPath);          // gone from the folder now; its blocks go when it is closed
        for (;;) {
            ssize_t n = read(in, chunk, chunkSize);
            if (n == 0) break;
            if (n < 0) { if (errno == EINTR) continue; die(spillPath); }
            write_all(fd, chunk, (size_t)n, "write");
        }
        close(in); free(chunk);
    }
    if (close(fd)) die(argv[2]);
    // The bins this sort read: the reader has taken the sorted bin, so they go now, not at the end (the work's peak).
    for (int k = removeFrom; k < argc; k++) unlink(argv[k]);
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && !strcmp(argv[1], "split")) return split_main(argc, argv);
    if (argc >= 2 && !strcmp(argv[1], "parts")) return parts_main(argc, argv);
    if (argc >= 2 && !strcmp(argv[1], "pairs")) return pairs_main(argc, argv);
    if (argc >= 2 && !strcmp(argv[1], "cat")) return cat_main(argc, argv);
    if (argc >= 2 && !strcmp(argv[1], "drain")) return drain_main(argc, argv);
    if (argc >= 2 && !strcmp(argv[1], "keep")) return keep_main(argc, argv);
    if (argc >= 2 && !strcmp(argv[1], "sums")) return sums_main(argc, argv);
    if (argc >= 2 && !strcmp(argv[1], "--version")) { printf("genacgt-bins 5\n"); return 0; }
    fprintf(stderr, "genacgt-bins split|parts|pairs|cat|drain|keep|sums …\n");
    return 2;
}
