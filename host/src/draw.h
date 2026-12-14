#pragma once

#include <stdint.h>

#include "bfh.h"
#include "util.h"

/* Appends `dd` to `out` in the order the mod reads it: for each list a
 * bfh_draw_list header, then its rects, vertices and commands. Returns the
 * number of lists appended. */
uint32_t draw_serialize(Buf *out, const fpv_draw_data *dd);
