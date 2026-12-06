// The few liblzma declarations GenACGT uses, for the liblzma macOS ships (/usr/lib/liblzma.5.dylib; the SDK has its
// .tbd but no headers). Layouts as in XZ Utils 5.4 and later (lzma/base.h, lzma/container.h; 0BSD), whose ABI is stable.
#pragma once
#include <stddef.h>
#include <stdint.h>

typedef enum {
    CLZMA_OK = 0,
    CLZMA_STREAM_END = 1,
} clzma_ret_known;

typedef enum {
    CLZMA_RUN = 0,
    CLZMA_FINISH = 3,
} clzma_action;

typedef struct {
    const uint8_t *next_in;
    size_t avail_in;
    uint64_t total_in;
    uint8_t *next_out;
    size_t avail_out;
    uint64_t total_out;
    const void *allocator;
    void *internal;
    void *reserved_ptr1;
    void *reserved_ptr2;
    void *reserved_ptr3;
    void *reserved_ptr4;
    uint64_t seek_pos;
    uint64_t reserved_int2;
    size_t reserved_int3;
    size_t reserved_int4;
    int reserved_enum1;
    int reserved_enum2;
} clzma_stream;

typedef struct {
    uint32_t flags;
    uint32_t threads;
    uint64_t block_size;
    uint32_t timeout;
    uint32_t preset;
    const void *filters;
    int check;
    int reserved_enum1;
    int reserved_enum2;
    int reserved_enum3;
    uint32_t reserved_int1;
    uint32_t reserved_int2;
    uint32_t reserved_int3;
    uint32_t reserved_int4;
    uint64_t memlimit_threading;
    uint64_t memlimit_stop;
    uint64_t reserved_int7;
    uint64_t reserved_int8;
    void *reserved_ptr1;
    void *reserved_ptr2;
    void *reserved_ptr3;
    void *reserved_ptr4;
} clzma_mt;

int lzma_stream_decoder_mt(clzma_stream *strm, const clzma_mt *options);
int lzma_code(clzma_stream *strm, int action);
void lzma_end(clzma_stream *strm);
uint32_t lzma_version_number(void);
