/*
 * bfh.h - the wire contract between the BeamNG mod and this host.
 *
 * Every struct here mirrors mod/lua/ge/extensions/libfpv/bfh_cdef.lua. The
 * Lua side is checked against this header by tools/contract.lua; do not edit
 * one without the other. The embedded fpv_frame comes from libfpv.h and must
 * be compiled with LIBFPV_KAMIKAZE=1, exactly like the shipped build.
 *
 * Native little-endian integers and IEEE floats on both ends; no packing.
 */
#pragma once

#include <stdint.h>

#include "libfpv.h"

#define BFH_MAGIC 0x48465042u
#define BFH_VERSION 263u
#define BFH_PORT 47610

enum bfh_type {
    BFH_HELLO = 1,
    BFH_START = 2,
    BFH_STOP = 3,
    BFH_TICK = 4,
    BFH_RESPAWN = 5,
    BFH_MESH = 6,
    BFH_INPUT = 7,
    BFH_STATUS = 100,
    BFH_FRAME = 101,
};

typedef struct bfh_header {
    uint32_t magic;
    uint32_t size;
    uint16_t type;
    uint16_t version;
    uint32_t seq;
} bfh_header;

typedef struct bfh_hello {
    char user_dir[512];
} bfh_hello;

typedef struct bfh_status {
    int32_t result;
    char message[256];
} bfh_status;

typedef struct bfh_start {
    float position[3];
    float rotation[4];
    float pilot_position[3];
} bfh_start;

typedef struct bfh_ray_hit {
    float point[3];
    float normal[3];
} bfh_ray_hit;

typedef struct bfh_mesh {
    uint32_t id;
    uint32_t revision;
    uint32_t vertex_count;
    uint32_t triangle_count;
} bfh_mesh;

typedef struct bfh_box {
    uint32_t id;
    float center[3];
    float half_extents[3];
    float rotation[4];
    uint32_t mesh;
} bfh_box;

enum bfh_tick_flags {
    BFH_TICK_PAUSED = 1u << 0,
    BFH_TICK_DRAW_OVERLAY = 1u << 1,
    BFH_TICK_PILOT = 1u << 2,
    BFH_TICK_LISTENER = 1u << 3,
    BFH_TICK_TEST_CHANNELS = 1u << 4,
    BFH_TICK_OPEN_OVERLAY = 1u << 5,
    BFH_TICK_TEST_DETONATE = 1u << 6,
    BFH_TICK_OSD_IN_FEED = 1u << 7,
    BFH_TICK_WATER = 1u << 8,
    BFH_TICK_TOGGLE_OVERLAY = 1u << 9,
};

typedef struct bfh_tick {
    float dt;
    float display_width;
    float display_height;
    uint32_t flags;
    uint32_t hit_count;
    uint32_t box_count;
    uint32_t view; /* fpv_view */
    float wind[3];
    float water_level;
    float pilot_position[3];
    float listener_position[3];
    float listener_rotation[4];
    float test_channels[10];
} bfh_tick;

enum bfh_frame_flags {
    BFH_FRAME_FLYING = 1u << 0,
    BFH_FRAME_OVERLAY_OPEN = 1u << 1,
    BFH_FRAME_OVERLAY_WANTS_INPUT = 1u << 2,
    BFH_FRAME_ESCAPE_HELD = 1u << 3,
};

enum bfh_events {
    BFH_EVENT_LAUNCH = 1u << 0,
    BFH_EVENT_PILOT = 1u << 1,
    BFH_EVENT_MOVE_HERE = 1u << 2,
    BFH_EVENT_RESPAWN = 1u << 3,
    BFH_EVENT_VIEW = 1u << 4,
    BFH_EVENT_REPLAY_PAUSE = 1u << 5,
    BFH_EVENT_PUT_AWAY = 1u << 6,
    BFH_EVENT_DETONATION = 1u << 7,
};

typedef struct bfh_frame {
    int32_t result;
    uint32_t flags;
    uint32_t texture_revision[4];
    uint32_t draw_list_count;
    uint32_t events;
    float detonation[3];
    fpv_frame frame;
} bfh_frame;

typedef struct bfh_draw_list {
    uint32_t rect_count;
    uint32_t vertex_count;
    uint32_t command_count;
} bfh_draw_list;

/* A quad, as the mod draws it with ImGui's PrimRectUV. */
typedef struct bfh_rect {
    float a[2];
    float b[2];
    float uv_a[2];
    float uv_b[2];
    uint32_t color;
} bfh_rect;

/* One run of rects or of expanded triangle vertices, same clip and texture. */
typedef struct bfh_draw_cmd {
    float clip_rect[4];
    uint32_t texture_id;
    uint32_t rect_offset;
    uint32_t rect_count;
    uint32_t vertex_offset;
    uint32_t vertex_count;
} bfh_draw_cmd;

/*
 * Input, sent by the mod before each TICK.
 *
 * keys[] holds the fpv_key/ASCII code of every key that is down now; the
 * host edges it against the previous snapshot, so a dropped frame cannot
 * leave a key stuck. The first snapshot after HELLO is a baseline: the host
 * records it without forwarding presses. buttons is the current mouse
 * button bitmask (same edge treatment). text is the printable characters
 * typed since the last message, UTF-8 without a terminator.
 */
enum bfh_input_flags {
    BFH_INPUT_BASELINE = 1u << 0,
};

typedef struct bfh_input {
    uint32_t key_count;
    uint32_t buttons;
    float mouse_x;
    float mouse_y;
    float wheel_x;
    float wheel_y;
    uint32_t text_len;
    uint32_t flags;
} bfh_input;

enum bfh_mouse_buttons {
    BFH_MOUSE_LEFT = 1u << 0,
    BFH_MOUSE_RIGHT = 1u << 1,
    BFH_MOUSE_MIDDLE = 1u << 2,
};

_Static_assert(sizeof(bfh_header) == 16, "bfh_header layout");
_Static_assert(sizeof(bfh_status) == 260, "bfh_status layout");
_Static_assert(sizeof(bfh_start) == 40, "bfh_start layout");
_Static_assert(sizeof(bfh_box) == 48, "bfh_box layout");
_Static_assert(sizeof(bfh_tick) == 124, "bfh_tick layout");
_Static_assert(sizeof(bfh_frame) == 4680, "bfh_frame layout");
_Static_assert(sizeof(bfh_rect) == 36, "bfh_rect layout");
_Static_assert(sizeof(bfh_draw_cmd) == 36, "bfh_draw_cmd layout");
_Static_assert(sizeof(bfh_input) == 32, "bfh_input layout");
