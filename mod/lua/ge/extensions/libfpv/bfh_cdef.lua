-- Forked from the build-7 cdef (libfpv 1.5.1). Mirrors host/src/bfh.h; the
-- contract test compares both. The kamikaze layout (12 channels) is required.
local ffi = require('ffi')
ffi.cdef[[
typedef enum fpv_result {
    FPV_OK = 0,
    FPV_ERROR_INVALID_ARGUMENT = -1,
    FPV_ERROR_NOT_INITIALIZED = -2,
    FPV_ERROR_ALREADY_INITIALIZED = -3,
    FPV_ERROR_DRONE_EXISTS = -4,
    FPV_ERROR_NOT_FOUND = -5,
    FPV_ERROR_IO = -6,
    FPV_ERROR_BUSY = -7,
    FPV_ERROR_ABI_MISMATCH = -8,
    FPV_ERROR_PARSE = -9,
    FPV_ERROR_TIMEOUT = -10,
    FPV_ERROR_INTERNAL = -11
} fpv_result;
typedef enum fpv_axis {
    FPV_AXIS_POS_X = 0,
    FPV_AXIS_NEG_X = 1,
    FPV_AXIS_POS_Y = 2,
    FPV_AXIS_NEG_Y = 3,
    FPV_AXIS_POS_Z = 4,
    FPV_AXIS_NEG_Z = 5
} fpv_axis;
typedef struct fpv_coord_system {
    fpv_axis right;
    fpv_axis up;
    fpv_axis forward;
    float units_per_meter;
} fpv_coord_system;
typedef enum fpv_coords_preset_id {
    FPV_COORDS_Y_UP_RIGHT_HANDED = 0,
    FPV_COORDS_Y_UP_LEFT_HANDED = 1,
    FPV_COORDS_Z_UP_LEFT_HANDED = 2,
    FPV_COORDS_Z_UP_RIGHT_HANDED = 3
} fpv_coords_preset_id;
typedef enum fpv_log_level {
    FPV_LOG_DEBUG = 0,
    FPV_LOG_INFO = 1,
    FPV_LOG_WARN = 2,
    FPV_LOG_ERROR = 3
} fpv_log_level;
typedef uintptr_t fpv_log_fn;
typedef enum fpv_timing_mode {
    FPV_TIMING_THREAD = 0,
    FPV_TIMING_MANUAL = 1
} fpv_timing_mode;
enum fpv_init_flags {
    FPV_INIT_NO_DEVICE_INPUT = 1u << 0,
    FPV_INIT_NO_CONFIGURATOR = 1u << 1,
    FPV_INIT_NO_AUTO_PAUSE = 1u << 2,
    FPV_INIT_NO_LENS_DISTORTION = 1u << 3,
    FPV_INIT_VIDEO_FEED = 1u << 4
};
typedef struct fpv_global_config {
    uint32_t struct_size;
    uintptr_t data_dir;
    fpv_coord_system coords;
    fpv_log_fn log;
    uintptr_t log_user;
    fpv_log_level log_level;
    int configurator_port;
    fpv_timing_mode timing;
    float sim_rate_hz;
    float auto_pause_seconds;
    uint32_t flags;
    uintptr_t host_name;
    uintptr_t host_build;
    uintptr_t host_url;
} fpv_global_config;
enum fpv_material_flags {
    FPV_MATERIAL_KILLS_PROPS = 1u << 0,
    FPV_MATERIAL_NO_COLLISION = 1u << 1,
    FPV_MATERIAL_TRANSPARENT_TO_VIDEO = 1u << 2
};
typedef struct fpv_material {
    float restitution;
    float friction;
    uint32_t flags;
} fpv_material;
typedef struct fpv_mesh {
    uintptr_t positions;
    uint32_t vertex_count;
    uint32_t vertex_stride;
    uintptr_t indices;
    uint32_t triangle_count;
    uintptr_t materials;
    uint8_t material;
} fpv_mesh;
typedef struct fpv_transform {
    float position[3];
    float rotation[4];
    float scale[3];
} fpv_transform;
typedef struct fpv_raycast_hit {
    float distance;
    float normal[3];
    uint8_t material;
    uint32_t object_id;
} fpv_raycast_hit;
typedef uintptr_t fpv_raycast_fn;
typedef struct fpv_raycast_hit_ex {
    uint32_t struct_size;
    fpv_raycast_hit hit;
    uint32_t flags;
    float object_position[3];
    float object_rotation[4];
} fpv_raycast_hit_ex;
typedef uintptr_t fpv_raycast_ex_fn;
typedef struct fpv_drone fpv_drone;
typedef struct fpv_drone_desc {
    uint32_t struct_size;
    uintptr_t preset;
    float position[3];
    float rotation[4];
    float pilot_position[3];
} fpv_drone_desc;
typedef struct fpv_cargo {
    uint32_t struct_size;
    float mass;
    float offset[3];
    float radius;
    float line_length;
} fpv_cargo;
typedef struct fpv_camera {
    float position[3];
    float rotation[4];
    float forward[3];
    float up[3];
    float right[3];
    float fov_y_degrees;
    float aspect_hint;
    float near_plane;
    float distortion_k1;
    float distortion_k2;
    float distortion_zoom;
} fpv_camera;
enum fpv_motor_flags {
    FPV_MOTOR_BURNED_OUT = 1u << 0,
    FPV_MOTOR_DAMAGED = 1u << 1,
    FPV_MOTOR_PROP_BROKEN = 1u << 2
};
typedef struct fpv_motor_state {
    float rpm;
    float thrust_newton;
    float current_amp;
    float temperature_c;
    float command;
    float prop_damage;
    float position[3];
    float spin_direction;
    uint32_t flags;
} fpv_motor_state;
typedef struct fpv_battery_state {
    float voltage;
    float cell_voltage;
    float current_amp;
    float mah_drawn;
    float capacity_mah;
    uint32_t cell_count;
} fpv_battery_state;
enum fpv_drone_flags {
    FPV_DRONE_ARMED = 1u << 0,
    FPV_DRONE_FAILSAFE = 1u << 1,
    FPV_DRONE_CRASHED = 1u << 2,
    FPV_DRONE_BEEPER = 1u << 3,
    FPV_DRONE_PAUSED = 1u << 4,
    FPV_DRONE_ON_GROUND = 1u << 5,
    FPV_DRONE_MODE_ANGLE = 1u << 6,
    FPV_DRONE_MODE_HORIZON = 1u << 7,
    FPV_DRONE_TURTLE = 1u << 8,
    FPV_DRONE_OSD_DISABLED = 1u << 9,
    FPV_DRONE_RADIO_ACTIVE = 1u << 10,
    FPV_DRONE_HEARD_FROM_PILOT = 1u << 12
    ,
    FPV_DRONE_DETONATED = 1u << 11
};
typedef struct fpv_impact {
    float position[3];
    float normal[3];
    float speed;
    float impulse;
    uint8_t material;
    uint32_t object_id;      /* the vehicle id (the host rewrites libfpv's surface object id), 0 = static world */
    int32_t motor_index;
} fpv_impact;
typedef struct fpv_video_state {
    float noise;
    float breakup;
    float signal_strength;
    uint32_t is_digital;
} fpv_video_state;
enum fpv_video_feed_flags {
    FPV_VIDEO_FEED_NOISE = 1u << 0,
    FPV_VIDEO_FEED_RESOLUTION = 1u << 1,
    FPV_VIDEO_FEED_OSD_IN_SIGNAL = 1u << 2
};
typedef enum fpv_video_system {
    FPV_VIDEO_NTSC = 0,
    FPV_VIDEO_PAL = 1,
    FPV_VIDEO_DIGITAL = 2
} fpv_video_system;
typedef struct fpv_video_feed {
    uint32_t flags;
    uint32_t system;
    float picture_aspect;
    uint32_t raster_width;
    uint32_t raster_height;
    float luma_cycles;
    float chroma_cycles;
    float subcarrier_cycles;
    float sharpening;
    uint32_t field;
    uint32_t field_parity;
    float roll;
    float seed;
    float interference[4];
    float block_errors;
    float softness;
    uint32_t frozen;
    float rssi_dbm;
    float cnr_db;
    uint32_t osd_style;
    uint32_t line_count;
    uint8_t lines[320 * 8];
    float chroma_boost;
    float chroma_tint[2];
    float hue_sweep;
    float display_aspect;
    uint32_t osd_rows;
} fpv_video_feed;
typedef struct fpv_frame {
    uint32_t struct_size;
    double sim_time;
    uint32_t flags;
    uint32_t arming_disable_flags;
    char arming_disable_text[96];
    float position[3];
    float rotation[4];
    float velocity[3];
    float angular_velocity[3];
    float speed_kmh;
    float altitude;
    fpv_camera camera;
    fpv_camera chase_camera;
    fpv_camera los_camera;
    fpv_motor_state motors[4];
    fpv_battery_state battery;
    fpv_video_state video;
    uint32_t impact_count;
    fpv_impact impacts[16];
    uint8_t osd[16 * 30];
    uint32_t osd_revision;
    float channels[12];
    float wind[3];
    uint32_t portal_passes;
    int32_t last_portal;
    uint32_t cargo_flags;
    float cargo_position[3];
    float cargo_velocity[3];
    fpv_video_feed video_feed;
} fpv_frame;
enum fpv_cargo_flags {
    FPV_CARGO_CARRIED = 1u << 0,
    FPV_CARGO_ON_LINE = 1u << 1,
    FPV_CARGO_LINE_TAUT = 1u << 2
};
typedef enum fpv_view {
    FPV_VIEW_FPV = 0,
    FPV_VIEW_CHASE = 1,
    FPV_VIEW_LOS = 2,
    FPV_VIEW_PILOT = 3
} fpv_view;
typedef struct fpv_portal {
    float position[3];
    float rotation[4];
    float half_width;
    float half_height;
} fpv_portal;
typedef struct fpv_portal_link {
    fpv_portal a, b;
} fpv_portal_link;
enum fpv_sim_options {
    FPV_SIM_NO_BATTERY_DRAIN = 1u << 0,
    FPV_SIM_NO_DAMAGE = 1u << 1
};
typedef enum fpv_rc_link_mode {
    FPV_RC_LINK_2G4_F1000 = 0,
    FPV_RC_LINK_2G4_500HZ = 1,
    FPV_RC_LINK_2G4_250HZ = 2,
    FPV_RC_LINK_2G4_150HZ = 3,
    FPV_RC_LINK_2G4_50HZ = 4,
    FPV_RC_LINK_900_200HZ = 5,
    FPV_RC_LINK_900_100HZ = 6,
    FPV_RC_LINK_900_50HZ = 7,
    FPV_RC_LINK_900_25HZ = 8,
    FPV_RC_LINK_MODE_COUNT = 9
} fpv_rc_link_mode;
typedef struct fpv_rc_link_config {
    uint32_t struct_size;
    int32_t enabled;
    uint32_t mode;
    uint32_t max_power_mw;
    int32_t dynamic_power;
} fpv_rc_link_config;
typedef struct fpv_rc_link_state {
    uint32_t struct_size;
    int32_t enabled;
    int32_t connected;
    float link_quality;
    float rssi_dbm;
    float snr_db;
    float tx_power_mw;
    float sensitivity_dbm;
    float packet_rate_hz;
} fpv_rc_link_state;
enum fpv_pilot_features {
    FPV_PILOT_STAND_IN = 1u << 0,
    FPV_PILOT_POSE = 1u << 1
};
typedef struct fpv_pilot_config {
    uint32_t struct_size;
    uint32_t features;
    float stand_in_distance;
    float stand_in_return_distance;
} fpv_pilot_config;
enum fpv_wind_flags {
    FPV_WIND_NO_SHELTER = 1u << 0,
    FPV_WIND_ENCLOSED = 1u << 1
};
typedef struct fpv_wind {
    uint32_t struct_size;
    float velocity[3];
    float reference_height;
    float turbulence;
    uint32_t flags;
} fpv_wind;
enum fpv_wind_source_type {
    FPV_WIND_SOURCE_ROTOR = 0,
    FPV_WIND_SOURCE_JET = 1
};
typedef struct fpv_wind_source {
    float position[3];
    float direction[3];
    float speed;
    float radius;
    uint32_t type;
} fpv_wind_source;
typedef enum fpv_warhead_state {
    FPV_WARHEAD_SAFE = 0,
    FPV_WARHEAD_ARMING = 1,
    FPV_WARHEAD_ARMED = 2,
    FPV_WARHEAD_DETONATED = 3,
    FPV_WARHEAD_IGNITING = 4
} fpv_warhead_state;
enum fpv_kamikaze_state_flags {
    FPV_KAMIKAZE_BOMB_SWITCH = 1u << 0,
    FPV_KAMIKAZE_EXPLODE_SWITCH = 1u << 1,
    FPV_KAMIKAZE_BLOCKS_ARMING = 1u << 2,
    FPV_KAMIKAZE_NEEDS_SWITCH_CYCLE = 1u << 3,
    FPV_KAMIKAZE_INSTALLED = 1u << 4
};
typedef struct fpv_kamikaze_state {
    uint32_t struct_size;
    fpv_warhead_state warhead;
    float arming_remaining;
    uint32_t flags;
    uint32_t detonation_count;
    float payload_mass;
    float total_mass;
    float ignition_remaining;
} fpv_kamikaze_state;
typedef enum fpv_detonation_cause {
    FPV_DETONATION_IMPACT = 0,
    FPV_DETONATION_SWITCH = 1,
    FPV_DETONATION_HOST = 2
} fpv_detonation_cause;
typedef struct fpv_detonation {
    uint32_t struct_size;
    double sim_time;
    fpv_detonation_cause cause;
    float position[3];
    float velocity[3];
    float normal[3];
    uint8_t material;
    uint32_t object_id;
    int32_t motor_index;
} fpv_detonation;
enum fpv_kamikaze_config_flags {
    FPV_KAMIKAZE_NO_OSD = 1u << 0
};
typedef enum fpv_kamikaze_ending_view {
    FPV_KAMIKAZE_VIEW_SIGNAL_LOST = 0,
    FPV_KAMIKAZE_VIEW_CUTSCENE = 1
} fpv_kamikaze_ending_view;
typedef enum fpv_kamikaze_ending_then {
    FPV_KAMIKAZE_THEN_RESPAWN = 0,
    FPV_KAMIKAZE_THEN_RECALL = 1,
    FPV_KAMIKAZE_THEN_NOTHING = 2
} fpv_kamikaze_ending_then;
typedef struct fpv_kamikaze_config {
    uint32_t struct_size;
    float arming_delay;
    float min_impact_speed;
    uint32_t flags;
    float payload_mass;
    float payload_drop;
    float ending_duration;
    uint32_t ending_view;
    uint32_t ending_then;
    float ignition_delay;
} fpv_kamikaze_config;
typedef enum fpv_input_source {
    FPV_INPUT_SOURCE_NONE = 0,
    FPV_INPUT_SOURCE_RADIO = 1,
    FPV_INPUT_SOURCE_GAMEPAD = 2,
    FPV_INPUT_SOURCE_KEYBOARD = 3,
    FPV_INPUT_SOURCE_HOST = 4
} fpv_input_source;
typedef struct fpv_input_status {
    uint32_t struct_size;
    fpv_input_source source;
    char device_name[128];
    int needs_setup;
    int device_count;
} fpv_input_status;
typedef enum fpv_key {
    FPV_KEY_NONE = 0,
    FPV_KEY_TAB = 9, FPV_KEY_ENTER = 13, FPV_KEY_ESCAPE = 27, FPV_KEY_SPACE = 32,
    FPV_KEY_LEFT = 256, FPV_KEY_RIGHT, FPV_KEY_UP, FPV_KEY_DOWN,
    FPV_KEY_PAGE_UP, FPV_KEY_PAGE_DOWN, FPV_KEY_HOME, FPV_KEY_END,
    FPV_KEY_INSERT, FPV_KEY_DELETE, FPV_KEY_BACKSPACE,
    FPV_KEY_LSHIFT, FPV_KEY_RSHIFT, FPV_KEY_LCTRL, FPV_KEY_RCTRL, FPV_KEY_LALT, FPV_KEY_RALT,
    FPV_KEY_F1, FPV_KEY_F2, FPV_KEY_F3, FPV_KEY_F4, FPV_KEY_F5, FPV_KEY_F6,
    FPV_KEY_F7, FPV_KEY_F8, FPV_KEY_F9, FPV_KEY_F10, FPV_KEY_F11, FPV_KEY_F12
} fpv_key;
typedef enum fpv_control_kind {
    FPV_CONTROL_INSTANT = 0,
    FPV_CONTROL_SWITCH = 1,
    FPV_CONTROL_HOLD = 2
} fpv_control_kind;
enum fpv_gamepad_button {
    FPV_GAMEPAD_NONE = -1,
    FPV_GAMEPAD_SOUTH = 0, FPV_GAMEPAD_EAST, FPV_GAMEPAD_WEST, FPV_GAMEPAD_NORTH,
    FPV_GAMEPAD_BACK, FPV_GAMEPAD_GUIDE, FPV_GAMEPAD_START,
    FPV_GAMEPAD_LEFT_STICK, FPV_GAMEPAD_RIGHT_STICK, FPV_GAMEPAD_LEFT_SHOULDER, FPV_GAMEPAD_RIGHT_SHOULDER,
    FPV_GAMEPAD_DPAD_UP, FPV_GAMEPAD_DPAD_DOWN, FPV_GAMEPAD_DPAD_LEFT, FPV_GAMEPAD_DPAD_RIGHT,
    FPV_GAMEPAD_LEFT_TRIGGER = 32,
    FPV_GAMEPAD_RIGHT_TRIGGER = 33
};
typedef struct fpv_control_desc {
    uint32_t struct_size;
    uint32_t id;
    uintptr_t name;
    uintptr_t label;
    uint32_t kind;
    int32_t key;
    int32_t gamepad_button;
} fpv_control_desc;
typedef struct fpv_draw_vertex {
    float pos[2];
    float uv[2];
    uint32_t color;
} fpv_draw_vertex;
typedef struct fpv_draw_cmd {
    float clip_rect[4];
    uint64_t texture_id;
    uint32_t index_offset;
    uint32_t index_count;
    uint32_t vertex_offset;
} fpv_draw_cmd;
typedef struct fpv_draw_list {
    uintptr_t vertices;
    uint32_t vertex_count;
    uintptr_t indices;
    uint32_t index_count;
    uintptr_t commands;
    uint32_t command_count;
} fpv_draw_list;
typedef struct fpv_draw_data {
    float display_size[2];
    uint32_t list_count;
    uintptr_t lists;
    uint32_t total_vertex_count;
    uint32_t total_index_count;
} fpv_draw_data;
typedef struct fpv_texture {
    uint32_t width;
    uint32_t height;
    uintptr_t rgba;
    uint32_t revision;
} fpv_texture;
typedef enum fpv_osd_style {
    FPV_OSD_STYLE_ANALOG = 0,
    FPV_OSD_STYLE_HD = 1
} fpv_osd_style;
typedef struct fpv_configurator_info {
    uint32_t struct_size;
    int enabled;
    int port;
    int client_count;
    char url[64];
} fpv_configurator_info;
enum bfh_constants {
    BFH_MAGIC = 0x48465042,
    BFH_VERSION = 263,
    BFH_PORT = 47610
};
enum bfh_type {
    BFH_HELLO = 1,
    BFH_START = 2,
    BFH_STOP = 3,
    BFH_TICK = 4,
    BFH_RESPAWN = 5,
    BFH_MESH = 6,
    BFH_INPUT = 7,
    BFH_STATUS = 100,
    BFH_FRAME = 101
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
    BFH_TICK_TOGGLE_OVERLAY = 1u << 9
};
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
typedef struct bfh_tick {
    float dt;
    float display_width;
    float display_height;
    uint32_t flags;
    uint32_t hit_count;
    uint32_t box_count;
    uint32_t view;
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
    BFH_FRAME_ESCAPE_HELD = 1u << 3
};
enum bfh_events {
    BFH_EVENT_LAUNCH = 1u << 0,
    BFH_EVENT_PILOT = 1u << 1,
    BFH_EVENT_MOVE_HERE = 1u << 2,
    BFH_EVENT_RESPAWN = 1u << 3,
    BFH_EVENT_VIEW = 1u << 4,
    BFH_EVENT_REPLAY_PAUSE = 1u << 5,
    BFH_EVENT_PUT_AWAY = 1u << 6,
    BFH_EVENT_DETONATION = 1u << 7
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
enum bfh_input_flags {
    BFH_INPUT_BASELINE = 1u << 0
};
enum bfh_mouse_buttons {
    BFH_MOUSE_LEFT = 1u << 0,
    BFH_MOUSE_RIGHT = 1u << 1,
    BFH_MOUSE_MIDDLE = 1u << 2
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
typedef struct bfh_draw_list {
    uint32_t rect_count;
    uint32_t vertex_count;
    uint32_t command_count;
} bfh_draw_list;
typedef struct bfh_rect {
    float a[2], b[2];
    float uv_a[2], uv_b[2];
    uint32_t color;
} bfh_rect;
typedef struct bfh_draw_cmd {
    float clip_rect[4];
    uint32_t texture_id;
    uint32_t rect_offset;
    uint32_t rect_count;
    uint32_t vertex_offset;
    uint32_t vertex_count;
} bfh_draw_cmd;
]]
return { version = 263 }
