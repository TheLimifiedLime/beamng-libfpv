-- Prints the same layout facts as host/tests/abi.c, using the mod's cdef.
-- nix/contract.nix diffs the two outputs.
local ffi = require('ffi')

local path = assert(arg[1], 'usage: contract.lua <bfh_cdef.lua>')
local def = assert(loadfile(path))()
local function p(key, value) print(key .. '=' .. tostring(value)) end

p('version', def.version)
p('fpv_frame', ffi.sizeof('fpv_frame'))
p('channels_off', ffi.offsetof('fpv_frame', 'channels'))
p('osd_revision_off', ffi.offsetof('fpv_frame', 'osd_revision'))
p('video_feed_off', ffi.offsetof('fpv_frame', 'video_feed'))
p('bfh_header', ffi.sizeof('bfh_header'))
p('bfh_hello', ffi.sizeof('bfh_hello'))
p('bfh_status', ffi.sizeof('bfh_status'))
p('bfh_start', ffi.sizeof('bfh_start'))
p('bfh_ray_hit', ffi.sizeof('bfh_ray_hit'))
p('bfh_mesh', ffi.sizeof('bfh_mesh'))
p('bfh_box', ffi.sizeof('bfh_box'))
p('bfh_tick', ffi.sizeof('bfh_tick'))
p('bfh_frame', ffi.sizeof('bfh_frame'))
p('bfh_input', ffi.sizeof('bfh_input'))
p('bfh_draw_list', ffi.sizeof('bfh_draw_list'))
p('bfh_rect', ffi.sizeof('bfh_rect'))
p('bfh_draw_cmd', ffi.sizeof('bfh_draw_cmd'))
