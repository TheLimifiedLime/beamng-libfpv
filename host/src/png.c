#include "png.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <zlib.h>

#include "util.h"

static void put_u32be(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

static int write_chunk(FILE *f, const char type[4], const uint8_t *data,
                       uint32_t len) {
    uint8_t head[8];
    put_u32be(head, len);
    memcpy(head + 4, type, 4);
    if (fwrite(head, 1, sizeof head, f) != sizeof head) return -1;
    if (len && fwrite(data, 1, len, f) != len) return -1;

    uint8_t tail[4];
    uLong crc = crc32(0L, Z_NULL, 0);
    crc = crc32(crc, (const Bytef *)type, 4);
    if (len) crc = crc32(crc, data, len);
    put_u32be(tail, (uint32_t)crc);
    return fwrite(tail, 1, sizeof tail, f) == sizeof tail ? 0 : -1;
}

int png_write_rgba(const char *path, const uint8_t *rgba, uint32_t width,
                   uint32_t height) {
    if (!path || !rgba || !width || !height) return -1;

    const size_t stride = (size_t)width * 4;
    const size_t raw_len = (stride + 1) * height;
    uint8_t *raw = xmalloc(raw_len);
    for (uint32_t y = 0; y < height; y++) {
        uint8_t *row = raw + (stride + 1) * y;
        row[0] = 0; /* filter: none */
        memcpy(row + 1, rgba + stride * y, stride);
    }

    uLongf packed_len = compressBound((uLong)raw_len);
    uint8_t *packed = xmalloc(packed_len);
    if (compress2(packed, &packed_len, raw, (uLong)raw_len, Z_BEST_SPEED) !=
        Z_OK) {
        free(raw);
        free(packed);
        return -1;
    }
    free(raw);

    char *tmp = xmalloc(strlen(path) + 5);
    sprintf(tmp, "%s.tmp", path);
    FILE *f = fopen(tmp, "wb");
    if (!f) {
        free(tmp);
        free(packed);
        return -1;
    }

    static const uint8_t sig[8] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1a,
                                   '\n'};
    int rc = 0;
    if (fwrite(sig, 1, sizeof sig, f) != sizeof sig) rc = -1;

    uint8_t ihdr[13];
    put_u32be(ihdr, width);
    put_u32be(ihdr + 4, height);
    ihdr[8] = 8;  /* bit depth */
    ihdr[9] = 6;  /* RGBA */
    ihdr[10] = 0; /* deflate */
    ihdr[11] = 0; /* adaptive filtering */
    ihdr[12] = 0; /* no interlace */
    if (!rc) rc = write_chunk(f, "IHDR", ihdr, sizeof ihdr);
    if (!rc) rc = write_chunk(f, "IDAT", packed, (uint32_t)packed_len);
    if (!rc) rc = write_chunk(f, "IEND", NULL, 0);
    if (fclose(f) != 0) rc = -1;
    free(packed);

    if (!rc && rename(tmp, path) != 0) rc = -1;
    if (rc) remove(tmp);
    free(tmp);
    return rc;
}
