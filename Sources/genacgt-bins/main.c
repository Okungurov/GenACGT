// genacgt-bins: a BAM's records laid out in bins by position, so each bin is sorted whole in memory and the sorted bins,
// read in order, are the file sorted by position (14 December 2026, the person's wish: no unsorted BAM and sort's parts on
// disk side by side; docs/PERFORMANCE.md section 25). GenACGT's own tool, in the app beside its executable.
//
//   genacgt-bins split --bins N --header HDR.bam --prefix P [--threads T] [--level L]
//       BAM on stdin (fixmate's uncompressed output): the header alone into HDR.bam; each record into P<kkkk>.bin by its
//       position (the reference cut by cumulative length into N-1 stretches; unplaced reads, refID -1, into the last),
//       records only, BGZF at level L (1).
//   genacgt-bins cat [--header HDR.bam] [--level L] FILE...
//       HDR.bam's header (none given: the first file's own), then every record of the files in their order, as one BAM on
//       stdout (level 0: a pipe). A file
//       that is a whole BAM (sort's output) has its own header skipped; a .bin file holds records only.
//   genacgt-bins drain PATH [--remove FILE...]
//       stdin into PATH (a FIFO the final cat reads in order): the sort before it runs and ends while this waits for its turn;
//       then the files after --remove (the bins it was sorted from) go.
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
#include "libdeflate.h"

// The file being read, named in an error (15 December 2026: "BGZF block too large" on the M5 said not which bin).
static const char *reading = NULL;
static void die(const char *what) {
    int e = errno;
    fprintf(stderr, "genacgt-bins: %s%s%s%s%s\n", what, e ? ": " : "", e ? strerror(e) : "", reading ? ", reading " : "", reading ? reading : "");
    exit(1);
}

// MARK: BGZF reading

typedef struct {
    FILE *f;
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

// The next BGZF block into r->data; 0 at the end of the file.
static int next_block(Reader *r) {
    for (;;) {
        unsigned char h[18];
        size_t got = fread(h, 1, 18, r->f);
        if (got == 0) { r->eof = 1; return 0; }
        if (got != 18 || h[0] != 31 || h[1] != 139 || h[3] != 4) die("not BGZF input");
        int xlen = h[10] | h[11] << 8;
        if (xlen != 6 || h[12] != 'B' || h[13] != 'C') die("not BGZF input (extra field)");
        int bsize = (h[16] | h[17] << 8) + 1;
        size_t rest = (size_t)bsize - 18;
        if (fread(r->block, 1, rest, r->f) != rest) die("cut-short BGZF block");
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

static int split_main(int argc, char **argv) {
    int nbins = 0;
    const char *header = NULL, *prefix = NULL;
    for (int i = 2; i < argc; i++) {
        if (!strcmp(argv[i], "--bins") && i + 1 < argc) nbins = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--header") && i + 1 < argc) header = argv[++i];
        else if (!strcmp(argv[i], "--prefix") && i + 1 < argc) prefix = argv[++i];
        else if (!strcmp(argv[i], "--threads") && i + 1 < argc) workers = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--level") && i + 1 < argc) level = atoi(argv[++i]);
        else { fprintf(stderr, "genacgt-bins split: unknown argument %s\n", argv[i]); return 2; }
    }
    if (nbins < 2 || !header || !prefix) { fprintf(stderr, "genacgt-bins split --bins N --header H --prefix P\n"); return 2; }
    // One file a bin open at once: more than the 256 descriptors a process started from an app has by default.
    struct rlimit lim;
    if (getrlimit(RLIMIT_NOFILE, &lim) == 0) {
        rlim_t want = (rlim_t)nbins + 64;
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
    outs = calloc((size_t)nbins, sizeof(Out));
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
    size_t cap = 1 << 16;
    unsigned char *rec = malloc(cap);
    uint64_t records = 0;
    for (;;) {
        int32_t size;
        if (rd(&r, &size, 4)) break;
        if (size < 32) die("damaged BAM record");
        if ((size_t)size > cap) { cap = (size_t)size; rec = realloc(rec, cap); if (!rec) die("out of memory"); }
        if (rd(&r, rec, (size_t)size)) die("cut-short BAM record");
        int32_t ref, pos;
        memcpy(&ref, rec, 4); memcpy(&pos, rec + 4, 4);
        int b = mapped;
        if (ref >= 0 && ref < h.n_ref && h.total > 0) {
            uint64_t along = h.start[ref] + (uint64_t)(pos < 0 ? 0 : pos);
            b = (int)((__uint128_t)along * (unsigned)mapped / h.total);
            if (b >= mapped) b = mapped - 1;
        }
        Out *o = &outs[b];
        if (!o->f) {
            size_t n = strlen(prefix) + 16;
            o->path = malloc(n);
            snprintf(o->path, n, "%s%04d.bin", prefix, b);
            o->f = fopen(o->path, "wb");
            if (!o->f) die(o->path);
            setvbuf(o->f, NULL, _IOFBF, 1 << 18);
        }
        put(o, &size, 4);
        put(o, rec, (size_t)size);
        records++;
    }
    for (int b = 0; b < nbins; b++) if (outs[b].f && outs[b].len) submit(&outs[b]);
    for (int w = 0; w < workers; w++) {
        pthread_mutex_lock(&queues[w].m); queues[w].done = 1; pthread_cond_signal(&queues[w].ready); pthread_mutex_unlock(&queues[w].m);
        pthread_join(tids[w], NULL);
    }
    int files = 0;
    for (int b = 0; b < nbins; b++) if (outs[b].f) {
        fwrite(eof_block, 1, 28, outs[b].f);
        if (fclose(outs[b].f)) die(outs[b].path);
        files++;
    }
    fprintf(stderr, "genacgt-bins: %llu records into %d of %d bins\n", (unsigned long long)records, files, nbins);
    return 0;
}

// MARK: cat

static int cat_main(int argc, char **argv) {
    const char *header = NULL;
    int first = 2;
    level = 0;
    for (; first < argc; first++) {
        if (!strcmp(argv[first], "--header") && first + 1 < argc) header = argv[++first];
        else if (!strcmp(argv[first], "--level") && first + 1 < argc) level = atoi(argv[++first]);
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

// MARK: drain

static int drain_main(int argc, char **argv) {
    if (argc < 3 || (argc > 3 && strcmp(argv[3], "--remove"))) { fprintf(stderr, "genacgt-bins drain PATH [--remove FILE...]\n"); return 2; }
    // The whole sorted bin is read first, then its turn is waited for: a tool before this one that writes as it goes
    // (markdup after sort) must not stand still on a full pipe while earlier bins are read, or the bins are marked one
    // at a time (15 December 2026: 100-118 s against 85 for chr1-3). The bin's memory is what sort held before.
    size_t cap = 1 << 24, len = 0;
    unsigned char *buf = malloc(cap);
    if (!buf) die("out of memory");
    for (;;) {
        if (len == cap) { cap *= 2; buf = realloc(buf, cap); if (!buf) die("out of memory"); }
        // At most 1 GB a call: macOS refuses a read of more than 2 GB (EINVAL), and a whole bin is larger (15 December
        // 2026: 118 bins of a 19x kit, "read: Invalid argument").
        size_t want = cap - len > ((size_t)1 << 30) ? ((size_t)1 << 30) : cap - len;
        ssize_t n = read(0, buf + len, want);
        if (n == 0) break;
        if (n < 0) { if (errno == EINTR) continue; die("read"); }
        len += (size_t)n;
    }
    int fd = open(argv[2], O_WRONLY);
    if (fd < 0) die(argv[2]);
    for (size_t at = 0; at < len;) {
        ssize_t w = write(fd, buf + at, len - at > (1 << 20) ? (1 << 20) : len - at);
        if (w < 0) { if (errno == EINTR) continue; die("write"); }
        at += (size_t)w;
    }
    free(buf);
    if (close(fd)) die(argv[2]);
    // The bins this sort read: the reader has taken the sorted bin, so they go now, not at the end (the work's peak).
    for (int i = 4; i < argc; i++) unlink(argv[i]);
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && !strcmp(argv[1], "split")) return split_main(argc, argv);
    if (argc >= 2 && !strcmp(argv[1], "cat")) return cat_main(argc, argv);
    if (argc >= 2 && !strcmp(argv[1], "drain")) return drain_main(argc, argv);
    if (argc >= 2 && !strcmp(argv[1], "--version")) { printf("genacgt-bins 1\n"); return 0; }
    fprintf(stderr, "genacgt-bins split|cat|drain …\n");
    return 2;
}
