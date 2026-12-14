#pragma once

#include <stdint.h>

/* Writes an 8-bit RGBA PNG atomically (path.tmp then rename). Returns 0 on
 * success. */
int png_write_rgba(const char *path, const uint8_t *rgba, uint32_t width,
                   uint32_t height);
