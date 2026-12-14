#pragma once

#include <stddef.h>
#include <stdint.h>

typedef struct Buf {
    uint8_t *data;
    size_t len;
    size_t cap;
} Buf;

void buf_init(Buf *b, size_t cap);
void buf_free(Buf *b);
void buf_reserve(Buf *b, size_t extra);
void buf_append(Buf *b, const void *data, size_t len);
void buf_put_u32(Buf *b, uint32_t value);
void buf_put_f32(Buf *b, float value);
void buf_printf(Buf *b, const char *fmt, ...)
    __attribute__((format(printf, 2, 3)));

void *xmalloc(size_t size);
void *xcalloc(size_t count, size_t size);
void *xrealloc(void *ptr, size_t size);
char *xstrdup(const char *s);

/* Reads/writes exactly len bytes; returns 0 on success, -1 on EOF/error. */
int read_full(int fd, void *dst, size_t len);
int write_full(int fd, const void *src, size_t len);

uint64_t now_us(void);
void sleep_us(uint64_t us);

/* mkdir -p, ignoring an existing directory. Returns 0 on success. */
int mkdir_p(const char *path);

/* Joins two path components with a single '/'. Caller frees. */
char *path_join(const char *a, const char *b);
