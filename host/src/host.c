#include "host.h"

#include <dirent.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "audio.h"
#include "draw.h"
#include "log.h"
#include "png.h"

#define MAX_MESHES 64
#define MAX_OBJECTS 64
#define MAX_HITS 64
#define MAX_KEYS 128

enum control_id {
    CTL_TOGGLE = 1,
    CTL_PILOT,
    CTL_MOVE_HERE,
    CTL_RESPAWN,
    CTL_VIEW,
    CTL_REPLAY_PAUSE,
};

typedef struct {
    uint32_t id;
    uint32_t revision;
    uint32_t vertex_count;
    uint32_t triangle_count;
    float *positions;
    uint32_t *indices;
} Mesh;

typedef struct {
    uint32_t id;
    uint32_t revision; /* 0 = a box */
    uint32_t object_id;
    int is_box;
    int seen;
} Object;

struct Host {
    char *data_dir;
    char build[128];

    Audio *audio;

    fpv_drone *drone;
    fpv_frame frame;
    int have_frame;
    int initialized;

    bfh_ray_hit hits[MAX_HITS];
    uint32_t hit_count;

    Mesh meshes[MAX_MESHES];
    Object objects[MAX_OBJECTS];
    int mesh_count;
    int object_count;

    /* Input snapshot from the mod, edged here. */
    int32_t prev_keys[MAX_KEYS];
    int prev_key_count;
    int input_seen;
    uint32_t prev_buttons;
    int escape_held;

    /* Font atlas files in <user_dir>/temp/libfpv. */
    char *tex_dir;
    uint32_t session_base;
    uint32_t tex_rev[4];
    uint32_t tex_src[4];
    int tex_have[4];

    /* Kamikaze ending the host times with the game's clock. */
    int ending_active;
    float ending_elapsed;
    float ending_duration;
    uint32_t ending_then;

    uint32_t tick_frames;
    uint32_t impacts_window;
    double tick_us_sum;
    double tick_us_max;
    double drone_us_sum;
    uint32_t frame_bytes;
    uint32_t last_view;
    int have_view;
    int last_overlay;
};

static const float kCubePositions[8 * 3] = {
    -1, -1, -1, 1, -1, -1, 1, 1, -1, -1, 1, -1,
    -1, -1, 1,  1, -1, 1,  1, 1, 1,  -1, 1, 1,
};

static const uint32_t kCubeIndices[12 * 3] = {
    0, 1, 2, 0, 2, 3, /* back  */
    4, 6, 5, 4, 7, 6, /* front */
    0, 4, 5, 0, 5, 1, /* -y    */
    3, 2, 6, 3, 6, 7, /* +y    */
    0, 3, 7, 0, 7, 4, /* -x    */
    1, 5, 6, 1, 6, 2, /* +x    */
};

static int raycast_cb(void *user, const float origin[3],
                      const float direction[3], float max_distance,
                      fpv_raycast_hit *out_hit);

static void quat_rotate(const float q[4], const float v[3], float out[3]) {
    const float x = q[0], y = q[1], z = q[2], w = q[3];
    const float tx = 2.0f * (y * v[2] - z * v[1]);
    const float ty = 2.0f * (z * v[0] - x * v[2]);
    const float tz = 2.0f * (x * v[1] - y * v[0]);
    out[0] = v[0] + w * tx + (y * tz - z * ty);
    out[1] = v[1] + w * ty + (z * tx - x * tz);
    out[2] = v[2] + w * tz + (x * ty - y * tx);
}

Host *host_new(const char *data_dir, int audio) {
    Host *h = xcalloc(1, sizeof *h);
    h->data_dir = xstrdup(data_dir && *data_dir ? data_dir : ".");
    h->audio = audio ? audio_new() : NULL;
    snprintf(h->build, sizeof h->build, "0.1.0 (dev) for BeamNG.drive 0.40");
    return h;
}

static void free_meshes(Host *h) {
    for (int i = 0; i < h->mesh_count; i++) {
        free(h->meshes[i].positions);
        free(h->meshes[i].indices);
    }
    h->mesh_count = 0;
}

static void delete_objects(Host *h) {
    for (int i = 0; i < h->object_count; i++) {
        if (h->objects[i].object_id)
            fpv_surface_object_delete(h->objects[i].object_id);
    }
    h->object_count = 0;
}

static void release_keys(Host *h) {
    if (h->input_seen) {
        for (int i = 0; i < h->prev_key_count; i++)
            fpv_input_key(h->prev_keys[i], 0);
    }
    h->prev_key_count = 0;
    h->input_seen = 0;
    h->escape_held = 0;
    h->prev_buttons = 0;
}

static void delete_drone(Host *h) {
    /* The audio thread reads the drone through libfpv; it must be gone
     * before the drone is. */
    audio_stop(h->audio);
    if (h->drone) {
        fpv_drone_delete(h->drone);
        h->drone = NULL;
        host_log(FPV_LOG_INFO, "drone removed");
    }
    h->have_frame = 0;
    h->hit_count = 0;
    h->ending_active = 0;
}

void host_free(Host *h) {
    if (!h) return;
    delete_drone(h);
    delete_objects(h);
    free_meshes(h);
    release_keys(h);
    if (h->initialized) fpv_global_terminate();
    audio_free(h->audio);
    free(h->tex_dir);
    free(h->data_dir);
    free(h);
}

bool host_libfpv_init(Host *h, char *err, size_t err_len) {
    host_log_init(h->data_dir);

    fpv_global_config cfg;
    fpv_global_config_defaults(&cfg);
    cfg.data_dir = h->data_dir;
    /* BeamNG: +X right, +Z up, +Y forward, metres. */
    cfg.coords.right = FPV_AXIS_POS_X;
    cfg.coords.up = FPV_AXIS_POS_Z;
    cfg.coords.forward = FPV_AXIS_POS_Y;
    cfg.coords.units_per_meter = 1.0f;
    cfg.log = host_log_cb;
    cfg.log_level = FPV_LOG_INFO;
    cfg.configurator_port = 5761;
    cfg.timing = FPV_TIMING_THREAD;
    cfg.sim_rate_hz = 1000.0f;
    cfg.flags = FPV_INIT_NO_LENS_DISTORTION | FPV_INIT_VIDEO_FEED;
    cfg.host_name = "BeamNG.drive FPV";
    cfg.host_build = h->build;
    cfg.host_url = "https://libfpv.com/games/beamng";

    fpv_result r = fpv_global_init(&cfg);
    if (r != FPV_OK) {
        if (err && err_len) snprintf(err, err_len, "%s", fpv_last_error());
        return false;
    }

    fpv_control_desc controls[6];
    memset(controls, 0, sizeof controls);
    const struct {
        uint32_t id;
        const char *name;
        const char *label;
        int key;
    } defs[] = {
        /* No default keys: the keyboard is BeamNG's libfpv_* actions (see
         * mod/settings/inputmaps/keyboard_libfpv.diff). These controls exist
         * for radio switches, bound by name in the overlay. */
        {CTL_TOGGLE, "beamng.toggle", "Put the drone away (F7)", 0},
        {CTL_PILOT, "beamng.pilot", "Back to the car, drone left flying (F)", 0},
        {CTL_MOVE_HERE, "beamng.move_here",
         "Move the car (in a replay: the pilot) here (Y)", 0},
        {CTL_RESPAWN, "beamng.respawn", "Respawn the drone (R)", 0},
        {CTL_VIEW, "beamng.view", "Camera: FPV, chase, line of sight", 0},
        {CTL_REPLAY_PAUSE, "beamng.replay_pause", "Replay: play / pause (P)",
         0},
    };
    for (size_t i = 0; i < sizeof defs / sizeof defs[0]; i++) {
        controls[i].struct_size = sizeof controls[i];
        controls[i].id = defs[i].id;
        controls[i].name = defs[i].name;
        controls[i].label = defs[i].label;
        controls[i].kind = FPV_CONTROL_INSTANT;
        controls[i].key = defs[i].key;
        controls[i].gamepad_button = FPV_GAMEPAD_NONE;
    }
    if (fpv_controls_set(controls, 6) != FPV_OK)
        host_log(FPV_LOG_WARN, "fpv_controls_set: %s", fpv_last_error());

    fpv_material mat = {.restitution = 0.0f, .friction = 0.5f, .flags = 0};
    fpv_material_set(0, &mat);

    fpv_world_set_raycast_callback(raycast_cb, h);

    fpv_kamikaze_set_ending_support(
        (1u << FPV_KAMIKAZE_VIEW_SIGNAL_LOST),
        (1u << FPV_KAMIKAZE_THEN_RESPAWN) | (1u << FPV_KAMIKAZE_THEN_RECALL) |
            (1u << FPV_KAMIKAZE_THEN_NOTHING),
        FPV_KAMIKAZE_VIEW_SIGNAL_LOST, FPV_KAMIKAZE_THEN_RESPAWN);

    host_log(FPV_LOG_INFO, "libfpv %s, data in %s", fpv_version_string(),
             h->data_dir);
    h->initialized = 1;
    return true;
}

const char *host_libfpv_version(void) { return fpv_version_string(); }

static void clear_textures(Host *h) {
    if (!h->tex_dir) return;
    DIR *dir = opendir(h->tex_dir);
    if (!dir) return;
    struct dirent *e;
    while ((e = readdir(dir))) {
        size_t n = strlen(e->d_name);
        if (n > 8 && strncmp(e->d_name, "tex", 3) == 0 &&
            strcmp(e->d_name + n - 4, ".png") == 0) {
            char *path = path_join(h->tex_dir, e->d_name);
            unlink(path);
            free(path);
        }
    }
    closedir(dir);
}

static void sync_textures(Host *h) {
    if (!h->tex_dir) return;
    mkdir_p(h->tex_dir);
    for (uint32_t id = 1; id <= 3; id++) {
        fpv_texture tex;
        memset(&tex, 0, sizeof tex);
        if (fpv_texture_get(id, &tex) != FPV_OK) continue;
        if (h->tex_have[id] && h->tex_src[id] == tex.revision) continue;
        uint32_t rev = h->session_base + tex.revision;
        if (!rev) rev = 1;
        char name[64];
        snprintf(name, sizeof name, "tex%u_%u.png", id, rev);
        char *path = path_join(h->tex_dir, name);
        if (png_write_rgba(path, tex.rgba, tex.width, tex.height) == 0) {
            h->tex_rev[id] = rev;
            h->tex_src[id] = tex.revision;
            h->tex_have[id] = 1;
            host_log(FPV_LOG_INFO, "texture %u: %ux%u revision %u -> %s", id,
                     tex.width, tex.height, rev, name);
        } else {
            host_log(FPV_LOG_WARN, "cannot write %s", path);
        }
        free(path);
    }
}

void host_game_connected(Host *h, const char *user_dir) {
    delete_drone(h);
    delete_objects(h);
    free_meshes(h);
    release_keys(h);

    free(h->tex_dir);
    h->tex_dir = path_join(user_dir, "temp/libfpv");
    mkdir_p(h->tex_dir);
    clear_textures(h);
    memset(h->tex_rev, 0, sizeof h->tex_rev);
    memset(h->tex_src, 0, sizeof h->tex_src);
    memset(h->tex_have, 0, sizeof h->tex_have);
    h->session_base =
        (((uint32_t)time(NULL) & 0x000fffffu) << 8) ^ (uint32_t)getpid();

    fpv_overlay_set_open(0);
    sync_textures(h);
    host_log(FPV_LOG_INFO, "game connected, textures in %s", h->tex_dir);
}

void host_game_disconnected(Host *h) {
    delete_drone(h);
    delete_objects(h);
    free_meshes(h);
    release_keys(h);
    fpv_overlay_set_open(0);
    host_log(FPV_LOG_INFO, "game disconnected, waiting again");
}

static void reset_ending(Host *h) {
    h->ending_active = 0;
    h->ending_elapsed = 0;
    h->ending_duration = 0;
    h->ending_then = FPV_KAMIKAZE_THEN_RESPAWN;
}

int host_start(Host *h, const bfh_start *start, char *msg, size_t msg_len) {
    if (h->drone) delete_drone(h);

    fpv_drone_desc desc;
    fpv_drone_desc_defaults(&desc);
    memcpy(desc.position, start->position, sizeof desc.position);
    memcpy(desc.rotation, start->rotation, sizeof desc.rotation);
    memcpy(desc.pilot_position, start->pilot_position,
           sizeof desc.pilot_position);

    fpv_result r = fpv_drone_create(&desc, &h->drone);
    if (r != FPV_OK) {
        h->drone = NULL;
        snprintf(msg, msg_len, "%s", fpv_last_error());
        return -1;
    }
    fpv_gps_set_home(start->position);
    h->have_frame = 0;
    reset_ending(h);
    audio_start(h->audio);
    host_log(FPV_LOG_INFO, "drone created at %.2f %.2f %.2f", start->position[0],
             start->position[1], start->position[2]);
    return 0;
}

void host_stop(Host *h) { delete_drone(h); }

int host_respawn(Host *h, const bfh_start *start, char *msg, size_t msg_len) {
    if (!h->drone) return host_start(h, start, msg, msg_len);
    h->hit_count = 0;
    fpv_drone_repair(h->drone);
    fpv_result r =
        fpv_drone_reset(h->drone, start->position, start->rotation);
    if (r != FPV_OK) {
        snprintf(msg, msg_len, "%s", fpv_last_error());
        return -1;
    }
    h->have_frame = 0;
    reset_ending(h);
    host_log(FPV_LOG_INFO, "drone respawned at %.2f %.2f %.2f",
             start->position[0], start->position[1], start->position[2]);
    return 0;
}

static Mesh *find_mesh(Host *h, uint32_t id, uint32_t revision) {
    for (int i = 0; i < h->mesh_count; i++) {
        if (h->meshes[i].id == id && h->meshes[i].revision == revision)
            return &h->meshes[i];
    }
    return NULL;
}

int host_mesh(Host *h, const uint8_t *body, size_t len, char *msg,
              size_t msg_len) {
    if (len < sizeof(bfh_mesh)) {
        snprintf(msg, msg_len, "short mesh message");
        return -1;
    }
    bfh_mesh in;
    memcpy(&in, body, sizeof in);
    size_t need = sizeof in + (size_t)in.vertex_count * 3 * sizeof(float) +
                  (size_t)in.triangle_count * 3 * sizeof(uint32_t);
    if (in.vertex_count > 200000 || in.triangle_count > 200000 ||
        need != len) {
        snprintf(msg, msg_len, "bad mesh sizes");
        return -1;
    }

    /* Replace an older revision of this vehicle. */
    for (int i = 0; i < h->mesh_count; i++) {
        if (h->meshes[i].id != in.id) continue;
        for (int j = 0; j < h->object_count; j++) {
            if (h->objects[j].id == in.id && !h->objects[j].is_box) {
                fpv_surface_object_delete(h->objects[j].object_id);
                h->objects[j].object_id = 0;
            }
        }
        free(h->meshes[i].positions);
        free(h->meshes[i].indices);
        memmove(&h->meshes[i], &h->meshes[i + 1],
                sizeof(Mesh) * (size_t)(h->mesh_count - i - 1));
        h->mesh_count--;
        break;
    }
    if (h->mesh_count >= MAX_MESHES) {
        snprintf(msg, msg_len, "too many meshes");
        return -1;
    }
    Mesh *m = &h->meshes[h->mesh_count++];
    memset(m, 0, sizeof *m);
    m->id = in.id;
    m->revision = in.revision;
    m->vertex_count = in.vertex_count;
    m->triangle_count = in.triangle_count;
    m->positions = xmalloc((size_t)in.vertex_count * 3 * sizeof(float));
    m->indices = xmalloc((size_t)in.triangle_count * 3 * sizeof(uint32_t));
    memcpy(m->positions, body + sizeof in,
           (size_t)in.vertex_count * 3 * sizeof(float));
    memcpy(m->indices,
           body + sizeof in + (size_t)in.vertex_count * 3 * sizeof(float),
           (size_t)in.triangle_count * 3 * sizeof(uint32_t));

    host_log(FPV_LOG_INFO, "vehicle %u: %u collision triangles (revision %u)",
             in.id, in.triangle_count, in.revision);
    return 0;
}

static void release_stale_keys(Host *h, const int32_t *keys, int count) {
    for (int i = 0; i < h->prev_key_count; i++) {
        int still = 0;
        for (int j = 0; j < count; j++) {
            if (keys[j] == h->prev_keys[i]) {
                still = 1;
                break;
            }
        }
        if (!still) {
            host_log(FPV_LOG_DEBUG, "key %d up", h->prev_keys[i]);
            fpv_input_key(h->prev_keys[i], 0);
        }
    }
}

static void press_new_keys(Host *h, const int32_t *keys, int count) {
    for (int j = 0; j < count; j++) {
        int was = 0;
        for (int i = 0; i < h->prev_key_count; i++) {
            if (keys[j] == h->prev_keys[i]) {
                was = 1;
                break;
            }
        }
        if (!was) {
            host_log(FPV_LOG_DEBUG, "key %d down", keys[j]);
            fpv_input_key(keys[j], 1);
        }
    }
}

void host_input(Host *h, const uint8_t *body, size_t len) {
    if (len < sizeof(bfh_input)) return;
    bfh_input in;
    memcpy(&in, body, sizeof in);
    if (in.key_count > MAX_KEYS || in.text_len > 4096) return;
    if (len < sizeof in + (size_t)in.key_count * sizeof(int32_t) + in.text_len)
        return;

    const int32_t *keys = (const int32_t *)(body + sizeof in);
    const char *text = (const char *)(keys + in.key_count);

    int32_t clean[MAX_KEYS];
    int clean_count = 0;
    for (uint32_t i = 0; i < in.key_count; i++) {
        int32_t k = keys[i];
        if (k <= 0 || (k > 255 && (k < FPV_KEY_LEFT || k > FPV_KEY_F12)))
            continue;
        int dup = 0;
        for (int j = 0; j < clean_count; j++)
            if (clean[j] == k) dup = 1;
        if (!dup) clean[clean_count++] = k;
    }

    fpv_overlay_mouse_move(in.mouse_x, in.mouse_y);
    for (int b = 0; b < 3; b++) {
        uint32_t mask = 1u << b;
        int down = (in.buttons & mask) != 0;
        int was = (h->prev_buttons & mask) != 0;
        if (down != was) fpv_overlay_mouse_button(b, down);
    }
    h->prev_buttons = in.buttons;
    if (in.wheel_x != 0.0f || in.wheel_y != 0.0f)
        fpv_overlay_mouse_wheel(in.wheel_x, in.wheel_y);

    if (!h->input_seen || (in.flags & BFH_INPUT_BASELINE)) {
        if (h->input_seen) release_stale_keys(h, clean, clean_count);
        h->prev_key_count = clean_count;
        memcpy(h->prev_keys, clean, sizeof(int32_t) * (size_t)clean_count);
        h->input_seen = 1;
    } else {
        release_stale_keys(h, clean, clean_count);
        press_new_keys(h, clean, clean_count);
        h->prev_key_count = clean_count;
        memcpy(h->prev_keys, clean, sizeof(int32_t) * (size_t)clean_count);
    }
    h->escape_held = 0;
    for (int i = 0; i < h->prev_key_count; i++)
        if (h->prev_keys[i] == FPV_KEY_ESCAPE) h->escape_held = 1;

    if (in.text_len) {
        char *tmp = xmalloc((size_t)in.text_len + 1);
        memcpy(tmp, text, in.text_len);
        tmp[in.text_len] = 0;
        fpv_overlay_text(tmp);
        free(tmp);
    }
}

static int raycast_cb(void *user, const float origin[3],
                      const float direction[3], float max_distance,
                      fpv_raycast_hit *out_hit) {
    Host *h = user;
    int found = 0;
    float best = max_distance;
    const bfh_ray_hit *best_hit = NULL;
    for (uint32_t i = 0; i < h->hit_count; i++) {
        const bfh_ray_hit *hit = &h->hits[i];
        const float v[3] = {hit->point[0] - origin[0],
                            hit->point[1] - origin[1],
                            hit->point[2] - origin[2]};
        float t = v[0] * direction[0] + v[1] * direction[1] +
                  v[2] * direction[2];
        if (t <= 0.001f || t > max_distance) continue;
        float perp2 = v[0] * v[0] + v[1] * v[1] + v[2] * v[2] - t * t;
        float tol = 0.25f + 0.01f * t;
        if (perp2 > tol * tol) continue;
        /* A patch is only this ray's surface if it faces the ray. Without
         * this, a nearby wall can answer a downward probe and pin the drone. */
        float facing = hit->normal[0] * direction[0] +
                       hit->normal[1] * direction[1] +
                       hit->normal[2] * direction[2];
        if (facing > -0.25f) continue;
        if (!found || t < best) {
            best = t;
            best_hit = hit;
            found = 1;
        }
    }
    if (!found) return 0;
    out_hit->distance = best;
    memcpy(out_hit->normal, best_hit->normal, sizeof out_hit->normal);
    if (out_hit->normal[0] * direction[0] +
            out_hit->normal[1] * direction[1] +
            out_hit->normal[2] * direction[2] >
        0.0f) {
        for (int i = 0; i < 3; i++) out_hit->normal[i] = -out_hit->normal[i];
    }
    out_hit->material = 0;
    out_hit->object_id = 0;
    return 1;
}

static Object *find_object(Host *h, uint32_t id) {
    for (int i = 0; i < h->object_count; i++)
        if (h->objects[i].id == id) return &h->objects[i];
    return NULL;
}

static void drop_object(Host *h, Object *o) {
    if (o->object_id) fpv_surface_object_delete(o->object_id);
    o->object_id = 0;
    o->revision = 0;
    o->is_box = 0;
}

static Object *new_object(Host *h, uint32_t id) {
    if (h->object_count >= MAX_OBJECTS) return NULL;
    Object *o = &h->objects[h->object_count++];
    memset(o, 0, sizeof *o);
    o->id = id;
    return o;
}

static void apply_box_object(Host *h, const bfh_box *box, Object *o) {
    fpv_transform tr;
    memset(&tr, 0, sizeof tr);
    memcpy(tr.position, box->center, sizeof tr.position);
    memcpy(tr.rotation, box->rotation, sizeof tr.rotation);
    for (int i = 0; i < 3; i++)
        tr.scale[i] = box->half_extents[i] != 0 ? fabsf(box->half_extents[i])
                                                : 1.0f;
    if (o->is_box && o->object_id) {
        fpv_surface_object_move(o->object_id, &tr);
        return;
    }
    drop_object(h, o);
    o->is_box = 1;
    o->revision = 0;
    fpv_mesh mesh;
    memset(&mesh, 0, sizeof mesh);
    mesh.positions = kCubePositions;
    mesh.vertex_count = 8;
    mesh.vertex_stride = 12;
    mesh.indices = kCubeIndices;
    mesh.triangle_count = 12;
    mesh.material = 0;
    if (fpv_surface_object_create(&mesh, &tr, &o->object_id) != FPV_OK) {
        host_log(FPV_LOG_WARN, "surface box %u: %s", box->id,
                 fpv_last_error());
        o->object_id = 0;
    }
}

static void apply_mesh_object(Host *h, const bfh_box *box, Mesh *m, Object *o) {
    fpv_transform tr;
    memset(&tr, 0, sizeof tr);
    memcpy(tr.position, box->center, sizeof tr.position);
    memcpy(tr.rotation, box->rotation, sizeof tr.rotation);
    tr.scale[0] = tr.scale[1] = tr.scale[2] = 1.0f;
    if (!o->is_box && o->object_id && o->revision == box->mesh) {
        fpv_surface_object_move(o->object_id, &tr);
        return;
    }
    drop_object(h, o);
    o->is_box = 0;
    o->revision = box->mesh;
    fpv_mesh mesh;
    memset(&mesh, 0, sizeof mesh);
    mesh.positions = m->positions;
    mesh.vertex_count = m->vertex_count;
    mesh.vertex_stride = 12;
    mesh.indices = m->indices;
    mesh.triangle_count = m->triangle_count;
    mesh.material = 0;
    if (fpv_surface_object_create(&mesh, &tr, &o->object_id) != FPV_OK) {
        host_log(FPV_LOG_WARN, "surface mesh %u: %s", box->id,
                 fpv_last_error());
        o->object_id = 0;
    }
}

static void apply_boxes(Host *h, const bfh_box *boxes, uint32_t count) {
    for (int i = 0; i < h->object_count; i++) h->objects[i].seen = 0;
    for (uint32_t i = 0; i < count; i++) {
        const bfh_box *box = &boxes[i];
        Object *o = find_object(h, box->id);
        if (!o) o = new_object(h, box->id);
        if (!o) break;
        o->seen = 1;
        Mesh *m = box->mesh ? find_mesh(h, box->id, box->mesh) : NULL;
        if (m)
            apply_mesh_object(h, box, m, o);
        else
            apply_box_object(h, box, o);
    }
    for (int i = 0; i < h->object_count;) {
        if (!h->objects[i].seen) {
            drop_object(h, &h->objects[i]);
            memmove(&h->objects[i], &h->objects[i + 1],
                    sizeof(Object) * (size_t)(h->object_count - i - 1));
            h->object_count--;
        } else {
            i++;
        }
    }
}

static void apply_water(Host *h, float level, float dt) {
    if (!h->drone || !h->have_frame) return;
    const fpv_frame *f = &h->frame;
    if (f->position[2] < level) {
        float s = 1.0f - expf(-6.0f * dt);
        float dv[3] = {-f->velocity[0] * s, -f->velocity[1] * s,
                       -f->velocity[2] * s};
        fpv_drone_push(h->drone, dv, 0);
    }
    for (int i = 0; i < 4; i++) {
        float local[3] = {f->motors[i].position[0], f->motors[i].position[1],
                          f->motors[i].position[2]};
        float world[3];
        quat_rotate(f->rotation, local, world);
        if (f->position[2] + world[2] < level)
            fpv_drone_damage_props(h->drone, i, dt);
    }
}

static uint32_t poll_controls(void) {
    static const struct {
        uint32_t id;
        uint32_t bit;
        const char *name;
    } controls[] = {
        {CTL_TOGGLE, BFH_EVENT_LAUNCH, "launch/toggle"},
        {CTL_PILOT, BFH_EVENT_PILOT, "pilot view"},
        {CTL_MOVE_HERE, BFH_EVENT_MOVE_HERE, "move car here"},
        {CTL_RESPAWN, BFH_EVENT_RESPAWN, "respawn"},
        {CTL_VIEW, BFH_EVENT_VIEW, "view"},
        {CTL_REPLAY_PAUSE, BFH_EVENT_REPLAY_PAUSE, "replay pause"},
    };
    uint32_t ev = 0;
    for (size_t i = 0; i < sizeof controls / sizeof controls[0]; i++) {
        uint32_t presses = 0;
        fpv_control_poll(controls[i].id, &presses);
        if (presses) {
            host_log(FPV_LOG_INFO, "control '%s' pressed", controls[i].name);
            ev |= controls[i].bit;
        }
    }
    return ev;
}

static void start_ending(Host *h) {
    fpv_kamikaze_config cfg;
    memset(&cfg, 0, sizeof cfg);
    cfg.struct_size = sizeof cfg;
    if (fpv_kamikaze_get_config(&cfg) != FPV_OK) return;
    h->ending_active = 1;
    h->ending_elapsed = 0;
    h->ending_duration = cfg.ending_duration;
    h->ending_then = cfg.ending_then;
    if (h->ending_duration < 0) h->ending_duration = 0;
    host_log(FPV_LOG_INFO, "ending: %.1f s, then %u", h->ending_duration,
             h->ending_then);
}

static uint32_t ending_tick(Host *h, uint32_t events, float dt, int paused) {
    if (!h->ending_active) return 0;
    const uint32_t manual = BFH_EVENT_LAUNCH | BFH_EVENT_PILOT |
                            BFH_EVENT_MOVE_HERE | BFH_EVENT_RESPAWN;
    if (events & manual) {
        h->ending_active = 0;
        return 0;
    }
    if (paused) return 0;
    h->ending_elapsed += dt;
    if (h->ending_elapsed + 1e-6f < h->ending_duration) return 0;
    if (h->ending_then == FPV_KAMIKAZE_THEN_RESPAWN) {
        h->ending_active = 0;
        return BFH_EVENT_RESPAWN;
    }
    if (h->ending_then == FPV_KAMIKAZE_THEN_RECALL) {
        h->ending_active = 0;
        return BFH_EVENT_PUT_AWAY;
    }
    return 0;
}

void host_tick(Host *h, const bfh_tick *tick, const bfh_ray_hit *hits,
               const bfh_box *boxes, Buf *out) {
    uint64_t tick_t0 = now_us();
    out->len = 0;
    float dt = tick->dt;
    if (!(dt > 0.0f) || dt > 1.0f) dt = 0.01f;

    h->hit_count = tick->hit_count < MAX_HITS ? tick->hit_count : MAX_HITS;
    if (h->hit_count) memcpy(h->hits, hits, sizeof(bfh_ray_hit) * h->hit_count);
    uint32_t box_count = tick->box_count < MAX_OBJECTS ? tick->box_count : MAX_OBJECTS;
    apply_boxes(h, boxes, box_count);

    if (tick->flags & BFH_TICK_OPEN_OVERLAY) fpv_overlay_set_open(1);
    if (tick->flags & BFH_TICK_TOGGLE_OVERLAY)
        fpv_overlay_set_open(!fpv_overlay_is_open());
    fpv_set_paused((tick->flags & BFH_TICK_PAUSED) != 0);

    double drone_us = 0.0;
    if (h->drone) {
        if (tick->flags & BFH_TICK_PILOT)
            fpv_drone_set_pilot_position(h->drone, tick->pilot_position);
        fpv_set_view((fpv_view)tick->view);

        fpv_wind wind;
        fpv_wind_defaults(&wind);
        memcpy(wind.velocity, tick->wind, sizeof wind.velocity);
        fpv_wind_set(&wind);

        if (tick->flags & BFH_TICK_LISTENER)
            fpv_audio_set_listener(tick->listener_position,
                                   tick->listener_rotation);
        else
            fpv_audio_set_listener(NULL, NULL);

        if (tick->flags & BFH_TICK_TEST_CHANNELS)
            fpv_input_set_channels(tick->test_channels, 10);
        if (tick->flags & BFH_TICK_TEST_DETONATE) {
            fpv_kamikaze_set_installed(1);
            fpv_kamikaze_detonate(h->drone, 1);
        }
        if (tick->flags & BFH_TICK_WATER) apply_water(h, tick->water_level, dt);

        h->frame.struct_size = sizeof h->frame;
        uint64_t t0 = now_us();
        fpv_drone_tick(h->drone, dt, &h->frame);
        drone_us = (double)(now_us() - t0);
        /* libfpv names the surface object it hit; the mod knows the vehicles
         * by the box ids it sent, so hand it those instead. 0 stays the
         * static world. */
        for (uint32_t i = 0; i < h->frame.impact_count; i++) {
            uint32_t oid = h->frame.impacts[i].object_id;
            h->frame.impacts[i].object_id = 0;
            for (int j = 0; j < h->object_count && oid; j++) {
                if (h->objects[j].object_id == oid) {
                    h->frame.impacts[i].object_id = h->objects[j].id;
                    break;
                }
            }
            if (i < 4)
                host_log(FPV_LOG_INFO,
                         "impact %.1f N*s at %.1f %.1f %.1f on vehicle %u "
                         "(libfpv object %u)",
                         h->frame.impacts[i].impulse,
                         h->frame.impacts[i].position[0],
                         h->frame.impacts[i].position[1],
                         h->frame.impacts[i].position[2],
                         h->frame.impacts[i].object_id, oid);
        }
        h->impacts_window += h->frame.impact_count;
        h->have_frame = 1;
        h->drone_us_sum += drone_us;
    } else {
        memset(&h->frame, 0, sizeof h->frame);
        h->frame.struct_size = sizeof h->frame;
        h->have_frame = 0;
    }

    float dw = tick->display_width > 0 ? tick->display_width : 1920.0f;
    float dh = tick->display_height > 0 ? tick->display_height : 1080.0f;
    fpv_overlay_set_display(dw, dh, 1.0f);
    sync_textures(h);
    const fpv_draw_data *draw =
        (tick->flags & BFH_TICK_DRAW_OVERLAY) ? fpv_overlay_render(dt) : NULL;

    uint32_t events = poll_controls();
    float detonation[3] = {0, 0, 0};
    int detonated = 0;
    fpv_detonation det;
    det.struct_size = sizeof det;
    while (fpv_kamikaze_poll_detonation(&det)) {
        events |= BFH_EVENT_DETONATION;
        memcpy(detonation, det.position, sizeof detonation);
        detonated = 1;
        fpv_wind_add_blast(det.position, 2.0f);
        start_ending(h);
        host_log(FPV_LOG_INFO,
                 "detonation (cause %d) at %.1f %.1f %.1f, object %u",
                 (int)det.cause, det.position[0], det.position[1],
                 det.position[2], det.object_id);
    }
    events |= ending_tick(h, events, dt, (tick->flags & BFH_TICK_PAUSED) != 0);
    (void)detonated;

    bfh_frame frame;
    memset(&frame, 0, sizeof frame);
    frame.frame = h->frame;
    if (h->drone) frame.flags |= BFH_FRAME_FLYING;
    int overlay_open = fpv_overlay_is_open();
    if (overlay_open != h->last_overlay) {
        host_log(FPV_LOG_INFO, "overlay %s", overlay_open ? "open" : "closed");
        h->last_overlay = overlay_open;
    }
    if (!h->have_view || tick->view != h->last_view) {
        host_log(FPV_LOG_INFO, "view %u", tick->view);
        h->last_view = tick->view;
        h->have_view = 1;
    }
    if (overlay_open) {
        frame.flags |= BFH_FRAME_OVERLAY_OPEN;
        if (fpv_overlay_wants_input())
            frame.flags |= BFH_FRAME_OVERLAY_WANTS_INPUT;
    }
    if (h->escape_held) frame.flags |= BFH_FRAME_ESCAPE_HELD;
    for (uint32_t id = 1; id <= 3; id++) frame.texture_revision[id] = h->tex_rev[id];
    frame.events = events;
    memcpy(frame.detonation, detonation, sizeof frame.detonation);
    if (events)
        host_log(FPV_LOG_INFO, "events 0x%x (view %u, overlay %d)", events,
                 tick->view, overlay_open);

    buf_append(out, &frame, sizeof frame);
    uint32_t lists = draw ? draw_serialize(out, draw) : 0;
    if (lists) {
        bfh_frame *head = (bfh_frame *)out->data;
        head->draw_list_count = lists;
    }

    h->frame_bytes = (uint32_t)out->len;
    h->tick_frames++;
    if (h->drone && h->tick_frames % 100 == 0) {
        const fpv_frame *f = &h->frame;
        host_log(FPV_LOG_INFO,
                 "drone pos %.2f %.2f %.2f vel %.2f %.2f %.2f alt %.2f "
                 "flags 0x%x impacts %u arm '%s' ch %.2f %.2f %.2f %.2f aux "
                 "%.2f %.2f %.2f %.2f rpm %.0f %.0f %.0f %.0f thrust %.2f "
                 "%.2f %.2f %.2f",
                 f->position[0], f->position[1], f->position[2],
                 f->velocity[0], f->velocity[1], f->velocity[2],
                 f->altitude, f->flags, h->impacts_window,
                 f->arming_disable_text, f->channels[0], f->channels[1],
                 f->channels[2], f->channels[3], f->channels[4],
                 f->channels[5], f->channels[6], f->channels[7],
                 f->motors[0].rpm, f->motors[1].rpm, f->motors[2].rpm,
                 f->motors[3].rpm, f->motors[0].thrust_newton,
                 f->motors[1].thrust_newton, f->motors[2].thrust_newton,
                 f->motors[3].thrust_newton);
        h->impacts_window = 0;
    }
    double total_us = (double)(now_us() - tick_t0);
    h->tick_us_sum += total_us;
    if (total_us > h->tick_us_max) h->tick_us_max = total_us;
    if (h->tick_frames % 600 == 0) {
        double avg = h->tick_us_sum / 600.0;
        double davg = h->drone_us_sum / 600.0;
        host_log(FPV_LOG_INFO,
                 "host tick %.0f us average (fpv_drone_tick %.0f), %.0f us "
                 "max over %u frames, %u bytes",
                 avg, davg, h->tick_us_max, h->tick_frames, h->frame_bytes);
        h->tick_us_sum = h->drone_us_sum = 0;
        h->tick_us_max = 0;
    }
}
