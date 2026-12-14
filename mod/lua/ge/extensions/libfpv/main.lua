-- libfpv in BeamNG.drive: fly a simulated FPV quad (Betaflight inside)
-- in freeroam and around replay recordings.
--
-- BeamNG 0.40 sandboxes mod Lua (no ffi.load), so libfpv runs in a separate
-- host process and this extension talks to it over TCP on 127.0.0.1
-- (host/bfh_protocol.h). Once a level is loaded it connects by itself and,
-- once per rendered frame (onPreRender):
--   send BFH_TICK   ray hits around the drone (Engine.castRay), vehicle boxes,
--                   the view, wind, water, pilot and listener
--   recv BFH_FRAME  the drone's fpv_frame, the player's requests (bfh_events)
--                   and the OSD/overlay draw data
--   then place core/cameraModes/libfpvCam and draw with ui_imgui;
--   the FPV view goes through the video feed's post effect (videoFeed.lua).
--
-- Keys (read by the host, so they work however BeamNG is bound):
--   F7 launch / back to the drone / put away   F back to the car, drone left flying
--   Y  move the car (replay: the pilot) here   F8 libfpv's overlay
--   R  respawn, V camera, P replay play/pause  (game controls: also on a radio, F8 > Controls)
-- Console: libfpv_main.toggle()

local M = {}

local ffi = require('ffi')
local socket = require('socket')
local logTag = 'libfpv'
local camName = 'libfpvCam'

-- the cdef of this build's host, and its protocol version (kamikaze builds have their own:
-- fpv_frame's layout differs, host/bfh_protocol.h)
local cdef = require('libfpv/bfh_cdef')
local videoFeed = require('libfpv/videoFeed')

local C = {
  magic = 0x48465042, version = type(cdef) == 'table' and cdef.version or 5, port = 47610,
  hello = 1, start = 2, stop = 3, tick = 4, respawn = 5, mesh = 6, input = 7, status = 100, frame = 101,
  inputBaseline = 1,
  tickPaused = 1, tickDrawOverlay = 2, tickPilot = 4, tickListener = 8, tickTestChannels = 16, tickOpenOverlay = 32, tickTestDetonate = 64, tickOsdInFeed = 128, tickWater = 256, tickToggleOverlay = 512,
  frameFlying = 1, frameOverlayOpen = 2, frameOverlayWantsInput = 4, frameEscapeHeld = 8,
  evLaunch = 1, evPilot = 2, evMoveHere = 4, evRespawn = 8, evView = 16, evReplayPause = 32, evPutAway = 64,
  evDetonation = 128,
  -- fpv_view
  viewFpv = 0, viewChase = 1, viewLos = 2, viewPilot = 3,
  -- fpv_drone_flags
  droneArmed = 1,
  droneDetonated = 2048,  -- builds with a warhead: destroyed until respawned
}
local replyTimeout = 0.25   -- seconds; the host answers a tick in well under a millisecond
local reconnectDelay = 3    -- seconds between connection attempts while the host is not running
local maxBoxDistance = 60   -- vehicles farther than this from the drone are not sent
local pilotHeight = 1.6     -- the pilot's eyes above the feet

local conn                  -- luasocket tcp, nil while not connected
local pending               -- luasocket tcp still connecting
local pendingSince, nextAttempt = 0, 0
local warnedNoHost = false
local seq = 0
local flying = false        -- a drone exists in the host
local frame = ffi.new('fpv_frame')
local haveFrame = false     -- frame holds a valid pose (50 ms after spawn)
local view = C.viewFpv      -- fpv_view shown now
local droneView = C.viewFpv -- the drone view F7 goes back to from the pilot view
local prevCamName
local launch = {}           -- pos, rot: the respawn point; pilot: feet; replay: launched in playback
local usedPilotView = false
local menuOpen = false      -- the game's menu or pause screen is up: the drone pauses
local cefHidden = false     -- we hid BeamNG's CEF UI (FPV view)
local vehicleInputOff = false
local textures = {}         -- [path] = ImTextureHandler
local overlayOpen, overlayWantsInput, escapeHeld = false, false, false
local realTime = 0
local testChannels          -- {roll, pitch, throttle, yaw, aux1..aux6}: scripted flight, nil = the player's
local openOverlay = false
local overlayToggleRequest = false
local testDetonate = false
local waterPlanes, waterPlanesAt = nil, -1e9
local nextPilotUpdate = 0
local osdInFeed = false     -- the video feed drew the OSD into the picture last frame
local vehicleMeshes = {}    -- [id] = {revision, refNodes} once sent to the host; {retryAt} after a failure

local headerSize = ffi.sizeof('bfh_header')
local header = ffi.new('bfh_header')

-- Input is read here, not by the host: Wayland has no global key or cursor
-- capture for another process. A snapshot goes over the same socket before
-- every tick; the host edges it into fpv_input_key and the overlay.
local inputFirst = true
local inputPrev = {}          -- [fpv key] = down, for the printable keys
local keyMap                  -- built lazily, after ui_imgui is ready
local cursorShown = false
local okCanvas, canvasMod = pcall(require, 'client/canvas')
local canvas = okCanvas and canvasMod or nil

-- libfpv's quaternions are the usual (Hamilton) ones. BeamNG's Lua quat is
-- their conjugate (mathlib.lua: setFromDir and q * v both flip the sign of
-- x, y, z), so every quaternion is conjugated on its way in or out.
local function v3(a) return vec3(a[0], a[1], a[2]) end
local function q4(a) return quat(-a[0], -a[1], -a[2], a[3]) end
local function set3(dst, v) dst[0], dst[1], dst[2] = v.x, v.y, v.z end
local function set4(dst, q) dst[0], dst[1], dst[2], dst[3] = -q.x, -q.y, -q.z, q.w end

local function toast(kind, msg)
  guihooks.trigger('toastrMsg', {type = kind, title = 'FPV drone', msg = msg})
end

-- The main menu and the pause screens (ui/menuManager.lua's isOnMenu): the
-- onMenuToggled hook misses some ways out of them, so the route is read.
local function isMenuRoute()
  local cur = ui_router and ui_router.getCurrent()
  local name = cur and ((cur.resolved and cur.resolved.name) or (cur.request and cur.request.name))
  return type(name) == 'string' and (name:find('^menu') ~= nil or name:find('^pause') ~= nil)
end

local function inPlayback()
  return core_replay and core_replay.getState() == 'playback'
end

-- --- connection ---------------------------------------------------------------------

local restoreGame -- forward

local function disconnect(reason)
  if conn then conn:close() end
  conn = nil
  local wasFlying = flying
  flying, haveFrame = false, false
  if wasFlying then restoreGame() end
  overlayOpen, overlayWantsInput, escapeHeld = false, false, false
  inputFirst, inputPrev = true, {}
  nextAttempt = realTime + reconnectDelay
  if reason then log('W', logTag, 'host connection closed: ' .. reason) end
end

local function sendMsg(msgType, body)
  seq = seq + 1
  header.magic, header.size, header.type, header.version, header.seq = C.magic, #body, msgType, C.version, seq
  local ok, err = conn:send(ffi.string(header, headerSize) .. body)
  if not ok then disconnect('send: ' .. tostring(err)) end
  return ok
end

-- Returns type, body (a Lua string) or nil after disconnecting.
local function recvMsg()
  local h, err = conn:receive(headerSize)
  if not h then disconnect('receive: ' .. tostring(err)) return nil end
  ffi.copy(header, h, headerSize)
  if header.magic ~= C.magic or header.version ~= C.version then
    disconnect('bad reply: beamng-drive-libfpv-host is from another build of the mod')
    toast('error', 'beamng-drive-libfpv-host does not match this mod version')
    return nil
  end
  local size = header.size
  local body = ''
  if size > 0 then
    body, err = conn:receive(size)
    if not body then disconnect('receive: ' .. tostring(err)) return nil end
  end
  return header.type, body
end

local function request(msgType, body)
  if not conn or not sendMsg(msgType, body) then return nil end
  local t, reply = recvMsg()
  if t ~= C.status then
    if t then disconnect('unexpected reply ' .. tostring(t)) end
    return nil
  end
  local st = ffi.new('bfh_status')
  ffi.copy(st, reply, math.min(#reply, ffi.sizeof(st)))
  return st.result, ffi.string(st.message)
end

local function hello(c)
  c:setoption('tcp-nodelay', true)
  c:settimeout(replyTimeout)
  conn = c
  local h = ffi.new('bfh_hello')
  ffi.copy(h.user_dir, FS:getUserPath())
  local r, msg = request(C.hello, ffi.string(h, ffi.sizeof(h)))
  if r ~= 0 then
    if conn then disconnect('hello failed') end
    return false
  end
  warnedNoHost = false
  vehicleMeshes = {}
  inputFirst, inputPrev = true, {}
  log('I', logTag, 'connected to beamng-drive-libfpv-host, libfpv ' .. msg)
  return true
end

-- Non-blocking: a closed port on Windows' localhost takes a second to refuse,
-- which must not stall the game. Called every frame while not connected.
local function pollConnect()
  if conn then return end
  if pending then
    local _, writable = socket.select(nil, {pending}, 0)
    if writable and #writable > 0 then
      local c = pending
      pending = nil
      local ok, err = c:connect('127.0.0.1', C.port)
      if ok or err == 'already connected' then
        hello(c)
      else
        c:close()
        nextAttempt = realTime + reconnectDelay
      end
    elseif realTime - pendingSince > 2 then
      pending:close()
      pending = nil
      nextAttempt = realTime + reconnectDelay
    end
    return
  end
  if realTime < nextAttempt then return end
  local c = socket.tcp()
  c:settimeout(0)
  local ok, err = c:connect('127.0.0.1', C.port)
  if ok then
    hello(c)
  elseif err == 'timeout' or err == 'Operation already in progress' then
    pending, pendingSince = c, realTime
  else
    c:close()
    nextAttempt = realTime + reconnectDelay
  end
end

-- --- input to the host --------------------------------------------------------------

-- The fpv_key / ASCII codes the host forwards to libfpv's keyboard fallback.
local K = {
  TAB = 9, ENTER = 13, ESCAPE = 27, SPACE = 32,
  LEFT = 256, RIGHT = 257, UP = 258, DOWN = 259,
  PAGE_UP = 260, PAGE_DOWN = 261, HOME = 262, END = 263,
  INSERT = 264, DELETE = 265, BACKSPACE = 266,
  LSHIFT = 267, RSHIFT = 268, LCTRL = 269, RCTRL = 270, LALT = 271, RALT = 272,
  F1 = 273, F2 = 274, F3 = 275, F4 = 276, F5 = 277, F6 = 278,
  F7 = 279, F8 = 280, F9 = 281, F10 = 282, F11 = 283, F12 = 284,
}

-- Keys that BeamNG consumes for its own actions; the mod's own input actions
-- handle them (see settings/inputmaps/keyboard_libfpv.diff). Forwarding them
-- too would fire the host's controls a second time.
local actionKeys = {
  [K.F7] = true, [K.F8] = true,
  [string.byte('F')] = true, [string.byte('Y')] = true,
  [string.byte('R')] = true, [string.byte('V')] = true,
  [string.byte('P')] = true,
}

local function buildKeyMap()
  local im = ui_imgui
  local map = {}
  local function add(imkey, keyEvent, ch, chShift)
    if imkey then map[#map+1] = {imkey, keyEvent or 0, ch, chShift} end
  end

  for _, c in ipairs({'A','B','C','D','E','F','G','H','I','J','K','L','M',
                      'N','O','P','Q','R','S','T','U','V','W','X','Y','Z'}) do
    add(im['Key_' .. c], string.byte(c), c:lower(), c)
  end
  local shiftedDigits = {['0'] = ')', ['1'] = '!', ['2'] = '@', ['3'] = '#',
                         ['4'] = '$', ['5'] = '%', ['6'] = '^', ['7'] = '&',
                         ['8'] = '*', ['9'] = '('}
  for _, d in ipairs({'0','1','2','3','4','5','6','7','8','9'}) do
    add(im['Key_' .. d], string.byte(d), d, shiftedDigits[d])
  end
  add(im.Key_Space, K.SPACE, ' ', ' ')

  add(im.Key_Tab, K.TAB)
  add(im.Key_Enter, K.ENTER)
  add(im.Key_Escape, K.ESCAPE)
  add(im.Key_Backspace, K.BACKSPACE)
  add(im.Key_Delete, K.DELETE)
  add(im.Key_Insert, K.INSERT)
  add(im.Key_Home, K.HOME)
  add(im.Key_End, K.END)
  add(im.Key_PageUp, K.PAGE_UP)
  add(im.Key_PageDown, K.PAGE_DOWN)
  add(im.Key_LeftArrow, K.LEFT)
  add(im.Key_RightArrow, K.RIGHT)
  add(im.Key_UpArrow, K.UP)
  add(im.Key_DownArrow, K.DOWN)
  add(im.Key_LeftShift, K.LSHIFT)
  add(im.Key_RightShift, K.RSHIFT)
  add(im.Key_LeftCtrl, K.LCTRL)
  add(im.Key_RightCtrl, K.RCTRL)
  add(im.Key_LeftAlt, K.LALT)
  add(im.Key_RightAlt, K.RALT)
  for i = 1, 12 do add(im['Key_F' .. i], K['F' .. i]) end

  -- Punctuation is typed into text fields, never a game key.
  add(im.Key_Minus, 0, '-', '_')
  add(im.Key_Equal, 0, '=', '+')
  add(im.Key_LeftBracket, 0, '[', '{')
  add(im.Key_RightBracket, 0, ']', '}')
  add(im.Key_Backslash, 0, '\\', '|')
  add(im.Key_Semicolon, 0, ';', ':')
  add(im.Key_Apostrophe, 0, "'", '"')
  add(im.Key_GraveAccent, 0, '`', '~')
  add(im.Key_Comma, 0, ',', '<')
  add(im.Key_Period, 0, '.', '>')
  add(im.Key_Slash, 0, '/', '?')

  keyMap = map
end

-- One snapshot per rendered frame. The host compares it with the previous one,
-- so a missed frame cannot leave a key stuck.
local function sendInput()
  if not conn then return false end
  if not keyMap then buildKeyMap() end
  local im = ui_imgui
  local io = im.GetIO()
  local keys, text = {}, {}
  local shift = io.KeyShift and true or false
  local first = inputFirst
  for i = 1, #keyMap do
    local e = keyMap[i]
    local down = im.IsKeyDown(e[1])
    -- F7/F8 and F/Y/R/V/P are BeamNG actions; see actionKeys above.
    if down and e[2] ~= 0 and not actionKeys[e[2]] then
      keys[#keys + 1] = e[2]
    end
    if e[3] then
      local was = inputPrev[e[1]] or false
      if down and not was and not first then
        text[#text + 1] = shift and e[4] or e[3]
      end
      inputPrev[e[1]] = down
    end
  end

  local buttons = 0
  if im.IsMouseDown(0) then buttons = buttons + 1 end
  if im.IsMouseDown(1) then buttons = buttons + 2 end
  if im.IsMouseDown(2) then buttons = buttons + 4 end
  local mx, my = io.MousePos.x, io.MousePos.y
  if mx ~= mx then mx = 0 end
  if my ~= my then my = 0 end

  local body = ffi.new('bfh_input')
  body.key_count = #keys
  body.buttons = buttons
  body.mouse_x, body.mouse_y = mx, my
  body.wheel_x, body.wheel_y = 0, io.MouseWheel or 0
  body.text_len = #text
  body.flags = first and C.inputBaseline or 0

  local parts = { ffi.string(body, ffi.sizeof(body)) }
  if #keys > 0 then
    local arr = ffi.new('int32_t[?]', #keys)
    for i = 1, #keys do arr[i - 1] = keys[i] end
    parts[#parts + 1] = ffi.string(arr, ffi.sizeof('int32_t') * #keys)
  end
  if #text > 0 then parts[#parts + 1] = table.concat(text) end
  inputFirst = false
  return sendMsg(C.input, table.concat(parts))
end

-- The overlay is drawn by BeamNG's ImGui, so its cursor must be visible while
-- it is open, and hidden again when it closes during a flight.
local function updateCursor()
  if overlayOpen then
    if not cursorShown then
      cursorShown = true
      if canvas and canvas.showCursor then pcall(canvas.showCursor) end
    end
  elseif cursorShown then
    cursorShown = false
    if flying and canvas and canvas.hideCursor then pcall(canvas.hideCursor) end
  end
end

-- --- game input ---------------------------------------------------------------------

-- While flying, the car must not drive from the same keys. Replay playback
-- does the same with these maps, so this also holds across replay changes.
local function setVehicleInput(enabled)
  for _, name in ipairs({'VehicleCommonActionMap', 'VehicleSpecificActionMap'}) do
    local o = scenetree.findObject(name)
    if o then o:setEnabled(enabled) end
  end
  vehicleInputOff = not enabled
end

-- BeamNG actions blocked through core_input_actionFilter (the editor's way):
--   keys    F7 / F8 defaults (drop the car at the camera, the camera at the car),
--           while the host reads them as libfpv's keys
--   flight  everything but the menu, the console and our toggle, while the
--           player flies from a drone view (R, C, J, [ ] and the rest are BeamNG's otherwise)
--   menu    the Esc menu while the overlay is open and until the Esc that closed it is up
local allowedInFlight = {
  libfpv_toggle = true, libfpv_overlay = true,
  libfpv_pilot = true, libfpv_move_here = true, libfpv_respawn = true,
  libfpv_view = true, libfpv_replay_pause = true,
  toggleMenues = true, toggleConsoleNG = true, cefdev_console_toggle = true,
}
local flightActions
local blocked = {keys = false, flight = false, menu = false}

local function setBlocked(group, on)
  if blocked[group] == on then return end
  blocked[group] = on
  local name = 'libfpv_' .. group
  if on then
    if group == 'keys' then
      core_input_actionFilter.setGroup(name, {'dropPlayerAtCameraNoReset', 'dropCameraAtPlayer'})
    elseif group == 'flight' then
      if not flightActions then
        flightActions = {}
        for actionName in pairs(core_input_actions.getActiveActions()) do
          if not allowedInFlight[actionName] then table.insert(flightActions, actionName) end
        end
      end
      core_input_actionFilter.setGroup(name, flightActions)
    else
      core_input_actionFilter.setGroup(name, {'toggleMenues'})
    end
  end
  core_input_actionFilter.addAction(0, name, on)
end

-- F7 and F8's own actions run commands.dropPlayerAtCameraNoReset and
-- commands.dropCameraAtPlayer (core/input/actions/gameplay.json). The filter
-- above did not stop them in 0.40.6 (the car was dropped at the drone), so
-- they are wrapped too and do nothing while the host runs (F7/F8 are libfpv's
-- then). Re-wrapped if the game reloads its commands module.
local guardedCommands = {'dropPlayerAtCameraNoReset', 'dropCameraAtPlayer'}
local commandOriginals, commandWrappers = {}, {}
local function guardCommands()
  local cmds = rawget(_G, 'commands')
  if type(cmds) ~= 'table' then return end
  for _, name in ipairs(guardedCommands) do
    local cur = cmds[name]
    if type(cur) == 'function' and cur ~= commandWrappers[name] then
      commandOriginals[name] = cur
      commandWrappers[name] = function(...)
        -- The mod's own libfpv actions own F7/F8 now. These wrappers only stop
        -- the game's default camera actions from also firing while connected.
        if conn then return end
        return commandOriginals[name](...)
      end
      cmds[name] = commandWrappers[name]
    end
  end
end
local function unguardCommands()
  local cmds = rawget(_G, 'commands')
  if type(cmds) ~= 'table' then return end
  for _, name in ipairs(guardedCommands) do
    if commandWrappers[name] and cmds[name] == commandWrappers[name] then cmds[name] = commandOriginals[name] end
  end
end

-- F is BeamNG's walking mode (get out of the car). While a flight is active,
-- block the game's action; the mod's libfpv_pilot action does the pilot view.
local walkWrapper, walkOriginal
local function guardWalkingMode()
  local walk = rawget(_G, 'gameplay_walk')
  if type(walk) ~= 'table' or type(walk.toggleWalkingMode) ~= 'function' then return end
  if walk.toggleWalkingMode == walkWrapper then return end
  walkOriginal = walk.toggleWalkingMode
  walkWrapper = function(...)
    if conn and flying and not overlayOpen then return end
    return walkOriginal(...)
  end
  walk.toggleWalkingMode = walkWrapper
end
local function unguardWalkingMode()
  local walk = rawget(_G, 'gameplay_walk')
  if walk and walkWrapper and walk.toggleWalkingMode == walkWrapper then
    walk.toggleWalkingMode = walkOriginal
  end
end

local function updateBlocking()
  setBlocked('keys', conn ~= nil)
  setBlocked('flight', (flying and view ~= C.viewPilot and not menuOpen) or overlayWantsInput)
  setBlocked('menu', overlayOpen or escapeHeld)
end

-- One-shot diagnostic: confirms the mod-shipped keyboard diff was applied.
local bindingsLogged = false
local function logActionBindings()
  if bindingsLogged or not conn then return end
  if not (core_input_bindings and core_input_bindings.getControlForAction) then return end
  local devices = core_input_bindings.bindings
  if type(devices) ~= 'table' or #devices == 0 then return end
  bindingsLogged = true
  for _, a in ipairs({'libfpv_toggle', 'libfpv_overlay', 'libfpv_pilot',
                      'libfpv_move_here', 'libfpv_respawn', 'libfpv_view',
                      'libfpv_replay_pause'}) do
    local ok, control = pcall(core_input_bindings.getControlForAction, a)
    log('I', logTag, 'action ' .. a .. ' = ' .. tostring(ok and control or '?'))
  end
end

-- A radio in USB joystick mode is also a gamepad to BeamNG. If the game
-- auto-assigns it to player 1, its sticks drive the car. libfpv reads it
-- directly, so take it out of the game's input assignments while connected.
local radioUnassign = true
local radioCheckedAt = 0
local radioSeen = {}
local radioNames = {'radiomaster', 'opentx', 'edgetx', 'elrs', 'taranis',
                    'frsky', 'betafpv', 'jumperrc', 'jumper', 'flysky',
                    'crossfire', 'immersionrc'}
local function nameLooksLikeRadio(name)
  local n = tostring(name):lower()
  for _, pattern in ipairs(radioNames) do
    if n:find(pattern, 1, true) then return true end
  end
  return false
end
local function unassignRadioDevices()
  if not radioUnassign or not conn or realTime < radioCheckedAt + 1 then return end
  radioCheckedAt = realTime
  if not (core_input_bindings and core_input_bindings.setPlayerToDevice) then return end
  local assigned = core_input_bindings.getAssignedPlayers and core_input_bindings.getAssignedPlayers() or {}
  for devname, info in pairs(core_input_bindings.devices or {}) do
    local product = info and info[2] or devname
    if nameLooksLikeRadio(product) and (assigned[devname] or -1) >= 0 then
      local ok = pcall(core_input_bindings.setPlayerToDevice, devname, -1)
      if ok and not radioSeen[devname] then
        radioSeen[devname] = true
        log('I', logTag, 'radio removed from BeamNG input: ' .. tostring(product))
      end
    end
  end
end

-- No game UI over the FPV view (INTEGRATION.md, No game UI in FPV): BeamNG's
-- HUD apps are its CEF UI. ImGui stays on: the OSD and the overlay use it.
local function updateUi()
  local hide = flying and view == C.viewFpv
  if hide == cefHidden then return end
  local uv = extensions.ui_visibility
  if not uv then return end
  if hide then
    if uv.getCef() then
      uv.setCef(false)
      cefHidden = true
    end
  else
    uv.setCef(true)
    cefHidden = false
  end
end

-- --- the world around the drone -----------------------------------------------------

-- Rays in 26 directions, along the velocity and straight down, long enough
-- for a fast drone to have its surfaces one frame ahead (the host answers
-- libfpv's own rays from these patches, one frame late). Engine.castRay costs
-- about 40 us, so the static world's hits are kept: each frame recasts a
-- third of the 26 (none while the drone sits still), the velocity and the
-- down ray, and the pilot's line of sight every 6th frame.
local fanDirs = {}
for x = -1, 1 do for y = -1, 1 do for z = -1, 1 do
  if x ~= 0 or y ~= 0 or z ~= 0 then table.insert(fanDirs, vec3(x, y, z):normalized()) end
end end end

local hits = ffi.new('bfh_ray_hit[?]', #fanDirs + 4)
local boxes = ffi.new('bfh_box[?]', 64)
local hitCount = 0
local fanHits = {}          -- [i] = {pt, nrm} or false (missed), from fanFrom
local fanFrame, losHit = 0, nil
local fanStillPos            -- where the drone was when the whole fan was last fresh

local function addHit(pt, nrm)
  local h = hits[hitCount]
  h.point[0], h.point[1], h.point[2] = pt.x, pt.y, pt.z
  h.normal[0], h.normal[1], h.normal[2] = nrm.x, nrm.y, nrm.z
  hitCount = hitCount + 1
end

local function cast(from, to)
  local res = Engine.castRay(from, to, true, false)
  if res then return {pt = vec3(res.pt), nrm = vec3(res.norm):normalized()} end
  return false
end

local function resetFan()
  fanHits, fanStillPos, losHit = {}, nil, nil
end

local function castFan(pos, vel)
  hitCount = 0
  fanFrame = fanFrame + 1
  local speed = vel:length()
  local len = 3 + speed * 0.15
  local still = speed < 0.3 and fanStillPos and (pos - fanStillPos):length() < 0.1
  if not still then
    local part = fanFrame % 3
    for i, d in ipairs(fanDirs) do
      if fanHits[i] == nil or i % 3 == part then fanHits[i] = cast(pos, pos + d * len) end
    end
    if part == 0 then fanStillPos = pos end
  end
  for i = 1, #fanDirs do
    local h = fanHits[i]
    if h then addHit(h.pt, h.nrm) end
  end
  if speed > 1 then
    local h = cast(pos, pos + vel * (len / speed))
    if h then addHit(h.pt, h.nrm) end
  end
  -- The ground below: frame.altitude, ground effect, the wind's height.
  local down = cast(pos, pos - vec3(0, 0, 100))
  if down then addHit(down.pt, down.nrm) end
  -- The video and RC links' ray from the pilot: what stands between them is
  -- a surface patch the host's raycast finds (INTEGRATION.md, The video feed).
  if launch.pilot and fanFrame % 6 == 0 then
    local h = cast(launch.pilot + vec3(0, 0, pilotHeight), pos)
    losHit = h and (h.pt - pos):length() > 1 and h or nil
  end
  if losHit then addHit(losHit.pt, losHit.nrm) end
  return hitCount
end

-- --- vehicles: their own collision triangles -----------------------------------------
--
-- Each vehicle near the drone collides as the triangles BeamNG's physics
-- collides it with (its jbeam triangles), sent once as a BFH_MESH and then
-- placed every frame as a rigid surface object. The shape is taken from the
-- nodes where they are, so only once the vehicle is fully there: its physics
-- built (nodes), its jbeam data loaded (triangles, ref nodes), and a second
-- after a spawn or reset so the game has finished placing it. Until then, and
-- for a vehicle without triangles, it is its oriented box.
--
-- The frame the triangles are kept in is made from three of the vehicle's
-- ref nodes (ref, left, back: the nodes BeamNG takes its own orientation
-- from), the same way at the snapshot and every frame, so neither BeamNG's
-- quaternion convention nor its vehicle axes come into it.

local meshSettle = 1.0     -- seconds after a spawn or reset before the shape is taken
local meshRetry = 5.0      -- seconds before trying again after a failure
local vehicleReadyAt = {}  -- [id] = realTime from which the vehicle counts as settled
local meshRevision = 0

local function nodePos(veh, cid) return vec3(veh:getNodePosition(cid)) end

-- Origin and axes (orthonormal, right-handed) from ref, left and back node
-- positions relative to the vehicle; nil when they are too close to tell.
local function frameAxes(ref, left, back)
  local x = left - ref
  if x:length() < 0.05 then return nil end
  x = x:normalized()
  local b = back - ref
  local y = b - x * b:dot(x)
  if y:length() < 0.05 then return nil end
  y = y:normalized()
  return ref, x, y, x:cross(y)
end

-- The usual (Hamilton) quaternion of the rotation whose columns are x, y, z.
local function setAxesQuat(dst, x, y, z)
  local m00, m01, m02 = x.x, y.x, z.x
  local m10, m11, m12 = x.y, y.y, z.y
  local m20, m21, m22 = x.z, y.z, z.z
  local tr = m00 + m11 + m22
  local qx, qy, qz, qw
  if tr > 0 then
    local s = 0.5 / math.sqrt(tr + 1)
    qw, qx, qy, qz = 0.25 / s, (m21 - m12) * s, (m02 - m20) * s, (m10 - m01) * s
  elseif m00 > m11 and m00 > m22 then
    local s = 2 * math.sqrt(1 + m00 - m11 - m22)
    qw, qx, qy, qz = (m21 - m12) / s, 0.25 * s, (m01 + m10) / s, (m02 + m20) / s
  elseif m11 > m22 then
    local s = 2 * math.sqrt(1 + m11 - m00 - m22)
    qw, qx, qy, qz = (m02 - m20) / s, (m01 + m10) / s, 0.25 * s, (m12 + m21) / s
  else
    local s = 2 * math.sqrt(1 + m22 - m00 - m11)
    qw, qx, qy, qz = (m10 - m01) / s, (m02 + m20) / s, (m12 + m21) / s, 0.25 * s
  end
  dst[0], dst[1], dst[2], dst[3] = qx, qy, qz, qw
end

local function vehicleFrame(veh, rn)
  return frameAxes(nodePos(veh, rn.ref), nodePos(veh, rn.left), nodePos(veh, rn.back))
end

local function isFinite(v) return v == v and v > -1e6 and v < 1e6 end

-- Takes the vehicle's collision triangles and sends them. Returns the mesh
-- record, or nil and why not.
local function buildMesh(veh)
  local id = veh:getId()
  local nodeCount = veh:getNodeCount()
  if not nodeCount or nodeCount < 3 then return nil, 'no physics nodes yet' end
  local vd = core_vehicle_manager and core_vehicle_manager.getVehicleData(id)
  local vdata = vd and vd.vdata
  if type(vdata) ~= 'table' or type(vdata.triangles) ~= 'table' then return nil, 'no jbeam triangles' end
  local rn = type(vdata.refNodes) == 'table' and vdata.refNodes[0]
  if type(rn) ~= 'table' then return nil, 'no ref nodes' end
  for _, k in ipairs({'ref', 'left', 'back'}) do
    if type(rn[k]) ~= 'number' or rn[k] < 0 or rn[k] >= nodeCount then return nil, 'bad ref nodes' end
  end
  local origin, ax, ay, az = vehicleFrame(veh, rn)
  if not origin then return nil, 'ref nodes on top of each other' end

  -- The nodes should make the vehicle's jbeam shape (its initial node
  -- positions, in the same kind of frame), give or take dents: a vehicle not
  -- built or placed yet is caught here.
  local function initialPos(cid) return vec3(veh:getInitialNodePosition(cid)) end
  local iorigin, ix, iy, iz = frameAxes(initialPos(rn.ref), initialPos(rn.left), initialPos(rn.back))
  if not iorigin then return nil, 'no initial node positions' end
  local outside = 0

  local remap, verts, tris = {}, {}, {}
  local function vertex(cid)
    local i = remap[cid]
    if i then return i end
    local p = nodePos(veh, cid)
    local d = p - origin
    local lx, ly, lz = d:dot(ax), d:dot(ay), d:dot(az)
    if not (isFinite(lx) and isFinite(ly) and isFinite(lz)) then return nil end
    local e = initialPos(cid) - iorigin
    local dx, dy, dz = lx - e:dot(ix), ly - e:dot(iy), lz - e:dot(iz)
    if dx * dx + dy * dy + dz * dz > 0.5 * 0.5 then outside = outside + 1 end
    i = #verts / 3
    verts[#verts + 1], verts[#verts + 2], verts[#verts + 3] = lx, ly, lz
    remap[cid] = i
    return i
  end
  for _, t in pairs(vdata.triangles) do
    if type(t) == 'table' and t.triangleType ~= 2 and t.triangleType ~= 'NONCOLLIDABLE' then
      local a, b, c = t.id1, t.id2, t.id3
      if type(a) == 'number' and type(b) == 'number' and type(c) == 'number' and a ~= b and b ~= c and a ~= c
          and a >= 0 and b >= 0 and c >= 0 and a < nodeCount and b < nodeCount and c < nodeCount then
        local ia, ib, ic = vertex(a), vertex(b), vertex(c)
        if not (ia and ib and ic) then return nil, 'a node has no position' end
        tris[#tris + 1], tris[#tris + 2], tris[#tris + 3] = ia, ib, ic
      end
    end
  end
  local vc, tc = #verts / 3, #tris / 3
  if tc == 0 then return nil, 'no collidable triangles' end
  if outside > vc * 0.1 then
    return nil, string.format('%d of %d nodes away from the jbeam shape (not placed yet, or wrecked)', outside, vc)
  end

  meshRevision = meshRevision + 1
  local m = ffi.new('bfh_mesh')
  m.id, m.revision, m.vertex_count, m.triangle_count = id, meshRevision, vc, tc
  local pos = ffi.new('float[?]', #verts)
  for i = 1, #verts do pos[i - 1] = verts[i] end
  local idx = ffi.new('uint32_t[?]', #tris)
  for i = 1, #tris do idx[i - 1] = tris[i] end
  local r = request(C.mesh, ffi.string(m, ffi.sizeof(m)) .. ffi.string(pos, ffi.sizeof(pos))
    .. ffi.string(idx, ffi.sizeof(idx)))
  if r ~= 0 then return nil, 'host refused it (' .. tostring(r) .. ')' end
  log('I', logTag, string.format('vehicle %d: %d collision triangles, %d nodes', id, tc, vc))
  return {revision = meshRevision, refNodes = {ref = rn.ref, left = rn.left, back = rn.back}}
end

-- The vehicle's mesh, building it when it is due (at most one per frame:
-- a build reads every node once).
local builtThisFrame = false
local function vehicleMesh(veh)
  local id = veh:getId()
  local m = vehicleMeshes[id]
  local have = m and m.revision and m or nil  -- a stale one (after a reset) still beats the box
  if have and not m.stale then return have end
  if builtThisFrame or realTime < (vehicleReadyAt[id] or 0) or (m and m.retryAt and realTime < m.retryAt) then
    return have
  end
  builtThisFrame = true
  local new, why = buildMesh(veh)
  if new then
    vehicleMeshes[id] = new
    return new
  end
  if not conn then return have end
  if not (m and m.warned) then log('W', logTag, 'vehicle ' .. id .. ': no collision triangles yet, ' .. tostring(why)) end
  if have then
    have.retryAt, have.warned = realTime + meshRetry, true
    return have
  end
  vehicleMeshes[id] = {retryAt = realTime + meshRetry, warned = true}
  return nil
end

local function collectBoxes(pos)
  local n = 0
  builtThisFrame = false
  for _, veh in ipairs(getAllVehicles()) do
    if n >= 64 then break end
    local bb = veh:getSpawnWorldOOBB()
    local center = bb:getCenter()
    local half = bb:getHalfExtents()
    if (center - pos):length() - half:length() < maxBoxDistance then
      local b = boxes[n]
      b.id = veh:getId()
      local m = vehicleMesh(veh)
      local origin, ax, ay, az
      if m then origin, ax, ay, az = vehicleFrame(veh, m.refNodes) end
      if origin then
        b.mesh = m.revision
        set3(b.center, vec3(veh:getPosition()) + origin)
        setAxesQuat(b.rotation, ax, ay, az)
      else
        b.mesh = 0
        set3(b.center, center)
        set3(b.half_extents, half)
        set4(b.rotation, quatFromDir(bb:getAxis(1), bb:getAxis(2)))
      end
      n = n + 1
    end
  end
  return n
end

local function onVehicleSpawned(id)
  -- A new vehicle, or this one with another config: another shape.
  vehicleMeshes[id] = nil
  vehicleReadyAt[id] = realTime + meshSettle
end

local function onVehicleResetted(id)
  -- Repaired: the shape is taken again, the old one used meanwhile.
  local m = vehicleMeshes[id]
  if m and m.revision then m.stale = true else vehicleMeshes[id] = nil end
  vehicleReadyAt[id] = realTime + meshSettle
end

local function onVehicleDestroyed(id)
  vehicleMeshes[id], vehicleReadyAt[id] = nil, nil
end

-- Water is no obstacle (Engine.castRay doesn't hit it): the drone goes in,
-- the host slows it down as water would and wears away each prop under the
-- surface (INTEGRATION.md, Damage: water and other liquids). This finds the
-- surface: the level's sea (WaterPlane), lakes and pools (WaterBlock, by
-- their world box) and, in the FPV view, whatever water the game camera is
-- in (rivers too). nil: no water at the drone.
local function waterLevel(pos)
  if realTime - waterPlanesAt > 5 then  -- the level's water, looked up now and then
    waterPlanes, waterPlanesAt = {}, realTime
    for _, name in ipairs(scenetree.findClassObjects('WaterPlane') or {}) do
      local o = scenetree.findObject(name)
      if o then table.insert(waterPlanes, {z = o:getPosition().z}) end
    end
    for _, name in ipairs(scenetree.findClassObjects('WaterBlock') or {}) do
      local o = scenetree.findObject(name)
      local ok, b = pcall(function() return o:getWorldBox() end)
      if ok and b and b.minExtents and b.maxExtents then
        local mn, mx = b.minExtents, b.maxExtents
        table.insert(waterPlanes, {z = mx.z, x0 = mn.x, y0 = mn.y, x1 = mx.x, y1 = mx.y, bottom = mn.z})
      end
    end
  end
  local level
  for _, w in ipairs(waterPlanes) do
    if not w.x0 or (pos.x >= w.x0 and pos.x <= w.x1 and pos.y >= w.y0 and pos.y <= w.y1 and pos.z >= w.bottom - 1) then
      if pos.z < w.z + 2 and (not level or w.z > level) then level = w.z end
    end
  end
  if view == C.viewFpv then
    local cam = getCamera()
    cam = cam and Sim.upcast(cam) or cam
    if cam and cam.isCameraUnderwater and cam.getCameraDepthUnderwater and cam:isCameraUnderwater() then
      local z = core_camera.getPosition().z + math.max(0, cam:getCameraDepthUnderwater())
      if not level or z > level then level = z end
    end
  end
  return level
end

-- The pilot's feet: by the driver's door of the player's car (it may drive
-- off in the pilot view), or where the flight started in a replay.
local function updatePilot()
  if launch.replay then return end
  local veh = getPlayerVehicle(0)
  if not veh then return end
  local bb = veh:getSpawnWorldOOBB()
  local half = bb:getHalfExtents()
  local dir = veh:getDirectionVector()
  local left = vec3(0, 0, 1):cross(vec3(dir.x, dir.y, 0)):normalized()
  local p = bb:getCenter() + left * (math.min(half.x, half.y) + 0.7)
  local hit = Engine.castRay(p + vec3(0, 0, 2), p - vec3(0, 0, 5), true, false)
  launch.pilot = hit and vec3(hit.pt) or p
end

-- --- drawing (BeamNG's ImGui) -------------------------------------------------------

-- The host writes libfpv's font atlases as PNGs into the user folder, under a
-- new name for each revision so ImGui never serves a stale one.
local function textureId(id, revision)
  local path = string.format('/temp/libfpv/tex%d_%d.png', id, revision)
  local t = textures[path]
  if not t then
    t = ui_imgui.ImTextureHandler(path)
    textures[path] = t
  end
  return t:getID()
end

local p0, p1, pos2, uv2, uv3

-- The sandbox has no pointer arithmetic or pointer casts, so each part of the
-- reply is copied out of the Lua string into a typed array that grows as needed.
local lh = ffi.new('bfh_draw_list')
local arrays = {}
local function copyArray(ctype, body, off, count)
  local a = arrays[ctype]
  if not a or a.n < count then
    a = {n = math.max(count, 2 * (a and a.n or 256))}
    a.data = ffi.new(ctype .. '[?]', a.n)
    arrays[ctype] = a
  end
  local size = ffi.sizeof(ctype) * count
  if size > 0 then ffi.copy(a.data, body:sub(off + 1, off + size), size) end
  return a.data, off + size
end

-- Draws the draw lists that follow the bfh_frame in `body`: a call into the
-- ImGui binding costs about a microsecond, so the host sends quads as rects
-- (one PrimRectUV each) and only the rest as triangle vertices.
local stats = {lists = 0, rects = 0, vertices = 0, bytes = 0, drawMs = 0}

local function drawLists(body, reply)
  local count = reply.draw_list_count
  stats.lists, stats.rects, stats.vertices, stats.bytes = count, 0, 0, #body
  if count == 0 then return end
  local t0 = os.clock()
  local im = ui_imgui
  p0, p1 = p0 or im.ImVec2(0, 0), p1 or im.ImVec2(0, 0)
  pos2, uv2, uv3 = pos2 or im.ImVec2(0, 0), uv2 or im.ImVec2(0, 0), uv3 or im.ImVec2(0, 0)
  local dl = im.GetForegroundDrawList1()
  local off = ffi.sizeof('bfh_frame')
  local lhSize = ffi.sizeof(lh)
  for _ = 1, count do
    ffi.copy(lh, body:sub(off + 1, off + lhSize), lhSize)
    off = off + lhSize
    local rects, verts, cmds
    rects, off = copyArray('bfh_rect', body, off, lh.rect_count)
    verts, off = copyArray('fpv_draw_vertex', body, off, lh.vertex_count)
    cmds, off = copyArray('bfh_draw_cmd', body, off, lh.command_count)
    -- Clip rect and texture are pushed only when they change (the host splits
    -- commands into runs of rects and of triangles, most share both).
    local curTex, cx0, cy0, cx1, cy1
    for c = 0, lh.command_count - 1 do
      local cmd = cmds[c]
      local tex = cmd.texture_id
      local nr, nv = cmd.rect_count, cmd.vertex_count
      if tex >= 1 and tex <= 3 and nr + nv > 0 then
        local r0, r1, r2, r3 = cmd.clip_rect[0], cmd.clip_rect[1], cmd.clip_rect[2], cmd.clip_rect[3]
        if tex ~= curTex or r0 ~= cx0 or r1 ~= cy0 or r2 ~= cx1 or r3 ~= cy1 then
          if curTex then
            im.ImDrawList_PopTextureID(dl)
            im.ImDrawList_PopClipRect(dl)
          end
          p0.x, p0.y, p1.x, p1.y = r0, r1, r2, r3
          im.ImDrawList_PushClipRect(dl, p0, p1, true)
          im.ImDrawList_PushTextureID(dl, textureId(tex, reply.texture_revision[tex]))
          curTex, cx0, cy0, cx1, cy1 = tex, r0, r1, r2, r3
        end
        im.ImDrawList_PrimReserve(dl, 6 * nr + nv, 4 * nr + nv)
        for i = cmd.rect_offset, cmd.rect_offset + nr - 1 do
          local r = rects[i]
          p0.x, p0.y, p1.x, p1.y = r.a[0], r.a[1], r.b[0], r.b[1]
          uv2.x, uv2.y, uv3.x, uv3.y = r.uv_a[0], r.uv_a[1], r.uv_b[0], r.uv_b[1]
          im.ImDrawList_PrimRectUV(dl, p0, p1, uv2, uv3, r.color)
        end
        for i = cmd.vertex_offset, cmd.vertex_offset + nv - 1 do
          local v = verts[i]
          pos2.x, pos2.y, uv2.x, uv2.y = v.pos[0], v.pos[1], v.uv[0], v.uv[1]
          im.ImDrawList_PrimVtx(dl, pos2, uv2, v.color)
        end
        stats.rects, stats.vertices = stats.rects + nr, stats.vertices + nv
      end
    end
    if curTex then
      im.ImDrawList_PopTextureID(dl)
      im.ImDrawList_PopClipRect(dl)
    end
  end
  stats.drawMs = (os.clock() - t0) * 1000
end

-- The drone in the world, for the chase, LOS and pilot views: a frame, four
-- arms, motors and prop discs (a prop gone dark when broken). debugDrawer
-- draws in the 3D scene, hidden behind walls by the depth buffer.
local colBody, colArm = ColorF(0.12, 0.12, 0.13, 1), ColorF(0.2, 0.2, 0.22, 1)
local colProp, colBroken = ColorF(0.85, 0.85, 0.9, 0.35), ColorF(0.9, 0.2, 0.1, 0.6)
local colLed = ColorF(0.1, 1, 0.2, 1)
local function drawDrone()
  local pos, rot = v3(frame.position), q4(frame.rotation)
  local up = rot * vec3(0, 0, 1)
  local fwd = rot * vec3(0, 1, 0)
  local centre = pos + up * 0.03
  for i = 0, 3 do
    local m = frame.motors[i]
    local hub = pos + rot * v3(m.position)
    debugDrawer:drawCylinder(centre, hub, 0.008, colArm)
    debugDrawer:drawCylinder(hub - up * 0.01, hub + up * 0.012, 0.014, colBody)
    debugDrawer:drawCylinder(hub + up * 0.012, hub + up * 0.014, 0.065, m.prop_damage >= 1 and colBroken or colProp)
  end
  debugDrawer:drawSquarePrism(centre - fwd * 0.06, centre + fwd * 0.06, Point2F(0.035, 0.045), Point2F(0.035, 0.045), colBody)
  if bit.band(frame.flags, C.droneArmed) ~= 0 then debugDrawer:drawSphere(centre - fwd * 0.065, 0.006, colLed) end
  -- The model is a few pixels from afar: a label shows where the drone is,
  -- always in the pilot view (the drone left flying), and in the LOS view
  -- once it is far.
  local dist = (core_camera.getPosition() - pos):length()
  if view == C.viewPilot or dist > 25 then
    debugDrawer:drawTextAdvanced(centre + up * 0.15, String(string.format('FPV drone  %d m', math.floor(dist + 0.5))),
      ColorF(1, 1, 1, 1), true, false, ColorI(0, 0, 0, 160))
  end
end

-- --- flight -------------------------------------------------------------------------

-- On the ground `dist` (3) metres in front of `from`, facing along `dir`.
local function groundSpawn(from, dir, dist)
  local flat = vec3(dir.x, dir.y, 0)
  if flat:squaredLength() < 1e-6 then flat = vec3(0, 1, 0) end
  flat:normalize()
  local spawn = from + flat * (dist or 3)
  -- A replay camera can sit under the terrain or far above it; when the short
  -- probe finds no ground, look for the surface from well above instead of
  -- leaving the drone where the camera was.
  local hit = Engine.castRay(spawn + vec3(0, 0, 2), spawn - vec3(0, 0, 50), true, false)
  if not hit then
    hit = Engine.castRay(spawn + vec3(0, 0, 500), spawn - vec3(0, 0, 500), true, false)
  end
  if hit then spawn = vec3(hit.pt) + vec3(0, 0, 0.02) end
  return spawn, quatFromDir(flat, vec3(0, 0, 1))
end

-- 2 m in front of a vehicle's nose.
local function inFrontOf(veh)
  local bb = veh:getSpawnWorldOOBB()
  local half = bb:getHalfExtents()
  return groundSpawn(bb:getCenter(), veh:getDirectionVector(), math.max(half.x, half.y) + 2)
end

local function poseBody(pos, rot)
  local s = ffi.new('bfh_start')
  set3(s.position, pos)
  set4(s.rotation, rot)
  if launch.pilot then set3(s.pilot_position, launch.pilot) end
  return ffi.string(s, ffi.sizeof(s))
end

local function setView(v)
  view = v
  if v ~= C.viewPilot then droneView = v end
end

local function startFlight()
  if flying then return end
  -- The replay controls live on a pause route, but a replay in playback is a
  -- live level: F7 has to start a flight there, or the replay chase cannot.
  if isMenuRoute() and not inPlayback() then
    log('W', logTag, 'not launching from a menu')
    return
  end
  if not conn then
    log('E', logTag, 'beamng-drive-libfpv-host is not running (port ' .. C.port .. '). Start it first.')
    toast('error', 'Start beamng-drive-libfpv-host first')
    return
  end
  -- Spawn in front of the car. In a replay that is the replayed car, which is
  -- where the player is looking and what the drone is chasing; the replay
  -- camera can be under the terrain or not settled yet, so only fall back to
  -- it when there is no vehicle at all.
  local veh = getPlayerVehicle(0)
  local spawn, rot
  if veh then
    spawn, rot = inFrontOf(veh)
  else
    spawn, rot = groundSpawn(core_camera.getPosition(), core_camera.getForward())
  end
  launch = {pos = spawn, rot = rot, replay = inPlayback()}
  if launch.replay or not veh then
    -- Watching a replay: the pilot stands where the camera was. A camera that
    -- has not settled yet reports the origin; stand at the car instead.
    local cam = core_camera.getPosition()
    if cam:squaredLength() < 1e-6 and veh then
      cam = vec3(veh:getPosition())
    end
    local hit = Engine.castRay(cam + vec3(0, 0, 1), cam - vec3(0, 0, 50), true, false)
    launch.pilot = hit and vec3(hit.pt) or cam
    launch.replay = true
  else
    updatePilot()
  end
  local r, msg = request(C.start, poseBody(spawn, rot))
  if r ~= 0 then
    log('E', logTag, 'drone not created: ' .. tostring(msg))
    return
  end
  flying, haveFrame = true, false
  usedPilotView = false
  resetFan()
  set3(frame.position, spawn)
  prevCamName = core_camera.getActiveGlobalCameraName()
  if prevCamName == camName then prevCamName = nil end  -- left over from a reload
  setView(C.viewFpv)
  setVehicleInput(false)
  log('I', logTag, string.format('drone spawned at %s, replay %s', tostring(spawn), tostring(launch.replay)))
end

-- Back to the game's own camera: the global one from before the flight, or
-- the vehicle's (nil). With no vehicle to look from, the free camera at the
-- pilot's eyes, facing the drone.
local function gameCamera()
  if core_camera.getActiveGlobalCameraName() ~= camName then return end
  core_camera.setGlobalCameraByName(prevCamName)
  if core_camera.getActiveGlobalCameraName() == camName then core_camera.setGlobalCameraByName(nil) end
  if core_camera.getActiveGlobalCameraName() == camName then
    core_camera.setGlobalCameraByName('free')
    local c = frame.los_camera
    if haveFrame and c then
      local rot = quatFromDir(v3(c.forward), vec3(0, 0, 1))
      core_camera.setPosRot(0, c.position[0], c.position[1], c.position[2], rot.x, rot.y, rot.z, rot.w)
    end
  end
end

restoreGame = function()
  videoFeed.off()
  osdInFeed = false
  if vehicleInputOff and not inPlayback() then setVehicleInput(true) end
  vehicleInputOff = false
  gameCamera()
  view = C.viewFpv
  updateUi()
  updateBlocking()
end

local function stopFlight()
  if not flying then return end
  if conn then request(C.stop, '') end
  flying, haveFrame = false, false
  restoreGame()
  log('I', logTag, 'drone put away')
end

-- F: the view back on the car, the drone left in the world (INTEGRATION.md, The F key).
local function pilotView()
  if view == C.viewPilot then return end
  log('I', logTag, 'pilot view (F): back to the car, the drone left flying')
  toast('info', 'Back at the car, the drone left flying. F7 goes back to it.')
  setView(C.viewPilot)
  usedPilotView = true
  gameCamera()
  if not inPlayback() then setVehicleInput(true) end
end

local function droneViewAgain()
  setView(droneView)
  setVehicleInput(false)
end

local function respawn()
  local pos, rot = launch.pos, launch.rot
  if usedPilotView and not launch.replay then
    -- The car may have driven off: in front of it now.
    local veh = getPlayerVehicle(0)
    if veh then
      pos, rot = inFrontOf(veh)
    end
  end
  request(C.respawn, poseBody(pos, rot))
  resetFan()
end

-- Y: the player's car to the drone, and the flight ends there. In a replay
-- there is no car to move: the pilot (simulated, nobody drawn) walks to the
-- drone, which respawns at their feet, and the flight goes on
-- (INTEGRATION.md, Flights in a replay or a frozen world).
local function moveHere()
  local pos = v3(frame.position)
  local hit = Engine.castRay(pos + vec3(0, 0, 1), pos - vec3(0, 0, 100), true, false)
  local ground = hit and vec3(hit.pt) or pos
  local fwd = q4(frame.rotation) * vec3(0, 1, 0)
  fwd.z = 0
  if fwd:squaredLength() < 1e-6 then fwd = vec3(0, 1, 0) end
  local veh = getPlayerVehicle(0)
  if launch.replay or inPlayback() or not veh then
    launch.pilot = ground
    launch.pos, launch.rot = ground + vec3(0, 0, 0.02), quatFromDir(fwd:normalized(), vec3(0, 0, 1))
    if view == C.viewPilot then droneViewAgain() end
    request(C.respawn, poseBody(launch.pos, launch.rot))
    resetFan()
    toast('info', 'Pilot moved to the drone')
    log('I', logTag, 'pilot moved to the drone at ' .. tostring(ground))
    return
  end
  stopFlight()
  spawn.safeTeleport(veh, ground + vec3(0, 0, 0.5), quatFromDir(fwd:normalized(), vec3(0, 0, 1)))
  log('I', logTag, 'car moved to the drone at ' .. tostring(ground))
end

-- A warhead went off (only builds that have one): the game's own fire on
-- the cars it caught; libfpv already blew the wind and wrecked the drone.
local function onDetonation(pos)
  for _, veh in ipairs(getAllVehicles()) do
    local bb = veh:getSpawnWorldOOBB()
    local d = (bb:getCenter() - pos):length() - bb:getHalfExtents():length()
    if d < 2.5 then veh:queueLuaCommand('if fire then fire.igniteVehicle() end') end
  end
  log('I', logTag, 'detonation at ' .. tostring(pos))
end

-- --- the cars the drone hits ------------------------------------------------------------
--
-- The drone is not a BeamNG physics object, so the game never collides it
-- with anything and never damages a car. libfpv reports the impacts it
-- simulated, with the vehicle id the host mapped them to; give the car the
-- hit at the node nearest the impact, so the beam structure deforms the way
-- the game does it, and add to its damage score.
local impactDamage = 10000  -- damage units per N*s above impactMin
local impactShove = 300     -- the car's momentum per N*s above impactMin
local impactBumpMax = 2500  -- N*s; a ram should not launch the car into orbit
local impactMin = 1.5       -- N*s; a brush against a roof is not a crash
local impactSpread = 4      -- nodes that share a hit, so a panel dents not folds
local impactSpreadRadius = 0.5  -- m from the hit; only nodes this close share it
local glassMin = 1.0        -- N*s; glass is the one thing a quad shatters
local glassRadius = 1.5     -- m from the hit to a pane's beam, so an edge counts
local impactCooldown = 0.4  -- seconds before the same car takes another hit
local impactUntil = {}      -- [vehicle id] = realTime of the next accepted hit
local impactUnmapped = 0
local impactReaction = true

-- The nodes a hit feeds, nearest first. A single node takes a 3 N*s poke as a
-- fold; four neighbours take it as a dent, so they share it equally.
local function nearestNodes(veh, p, maxNodes, radius)
  -- Node positions are relative to the vehicle, the impact point is world.
  local base = vec3(veh:getPosition())
  local rot = quat(veh:getRotation())
  local list = {}
  for cid = 0, (veh:getNodeCount() or 0) - 1 do
    local w = rot * vec3(veh:getNodePosition(cid)) + base
    list[#list + 1] = { cid = cid, d2 = (w - p):squaredLength() }
  end
  table.sort(list, function(a, b) return a.d2 < b.d2 end)
  local out = {}
  for i = 1, math.min(maxNodes, #list) do
    if i > 1 and list[i].d2 > radius * radius then break end
    out[#out + 1] = list[i]
  end
  for _, nd in ipairs(out) do nd.w = 1 / #out end
  return out, math.sqrt(list[1] and list[1].d2 or 0)
end

-- What the hit actually cost the car. The force works on the next physics
-- steps, so read the dissipated energy (the deformation) back half a second
-- later, through the vehicle and then back here.
local impactEnergy = {}  -- [vehicle id] = the previous reading

local function impactState(id, energy, damage)
  local last = impactEnergy[id]
  impactEnergy[id] = energy
  log('I', logTag, string.format(
    'vehicle %d: deformation %+.0f J (%.0f total), damage %.0f', id,
    last and (energy - last) or 0, energy, damage))
end

local function glassBroke(id, name)
  log('I', logTag, string.format('vehicle %d: glass broke%s', id,
    name and (' (' .. name .. ')') or ''))
end

local function reportImpact(id)
  if not (core_jobsystem and core_jobsystem.create) then return end
  core_jobsystem.create(function(job)
    job.sleep(0.5)
    local veh
    for _, v in ipairs(getAllVehicles()) do
      if v:getId() == id then veh = v break end
    end
    if not veh then return end
    veh:queueLuaCommand([[
local ok, e = pcall(obj.getDissipatedEnergy, obj)
if not ok then e = -1 end
obj:queueGameEngineLua("libfpv_main.impactState(" .. obj:getId() .. "," .. tostring(e) .. "," .. tostring(beamstate and beamstate.damage or -1) .. ")")
]])
  end)
end

local function applyImpacts()
  if not impactReaction then return end
  -- One crash can report several contacts in the same tick; take the hardest
  -- per vehicle so the result does not depend on their order.
  local n = math.min(tonumber(frame.impact_count), 16)
  local strongest = {}  -- [vehicle id] = { J = impulse, i = index }
  for i = 0, n - 1 do
    local imp = frame.impacts[i]
    local id, J = tonumber(imp.object_id), tonumber(imp.impulse)
    if id ~= 0 and J >= impactMin then
      local s = strongest[id]
      if not s or J > s.J then strongest[id] = {J = J, i = i} end
    end
  end
  for id, s in pairs(strongest) do
    if realTime >= (impactUntil[id] or 0) then
      local imp, J = frame.impacts[s.i], s.J
      local veh
      for _, v in ipairs(getAllVehicles()) do
        if v:getId() == id then veh = v break end
      end
      if veh then
        local p = v3(imp.position)
        local dir = vec3(-imp.normal[0], -imp.normal[1], -imp.normal[2])
        if dir:squaredLength() < 1e-6 then
          dir = v3(frame.velocity)
          if dir:squaredLength() > 1e-6 then dir = dir:normalized() end
        end
        local nodes, nodeDist = nearestNodes(veh, p, impactSpread, impactSpreadRadius)
        if #nodes > 0 then
          impactUntil[id] = realTime + impactCooldown
          local hit = J - impactMin
          local damage = math.min(hit * impactDamage, 600000)
          local bump = math.min(hit * impactShove, impactBumpMax)
          local force = {}
          for _, nd in ipairs(nodes) do
            local f = dir * (bump * nd.w / 0.03)
            force[#force + 1] = string.format(
              'if obj then obj:applyForceVectorTime(%d, vec3(%.2f, %.2f, %.2f), 0.03) end',
              nd.cid, f.x, f.y, f.z)
          end
          -- The car dents from the force; glass is a break group, so break the
          -- nearest pane's group if the hit is on or next to one. BeamNG then
          -- runs its own shatter, sound and prop hiding.
          veh:queueLuaCommand(string.format([[
if beamstate then beamstate.addDamage(%.0f) end
%s
local px, py, pz = %.3f, %.3f, %.3f
local broke = false
if %s then
  local q, base = quat(obj:getRotation()), obj:getPosition()
  local p = vec3(px, py, pz)
  local bestName, bestD
  for _, beam in pairs(v.data.beams or {}) do
    local bg = beam.breakGroup
    if bg then
      local names = type(bg) == 'table' and bg or {bg}
      local pane = false
      for _, g in pairs(names) do
        local n = tostring(g):lower()
        if n:find('glass') or n:find('windshield') or n:find('windscreen')
          or (n:find('window') and not n:find('frame')) then pane = true end
      end
      if pane then
        local w1 = q * obj:getNodePosition(beam.id1) + base
        local w2 = q * obj:getNodePosition(beam.id2) + base
        local d = math.min((w1 - p):squaredLength(), (w2 - p):squaredLength())
        if not bestD or d < bestD then
          bestD, bestName = d, (type(bg) == 'table' and bg[1] or bg)
        end
      end
    end
  end
  if bestName and bestD <= %.2f and beamstate and beamstate.breakBreakGroup then
    beamstate.breakBreakGroup(bestName)
    broke = true
  end
end
if broke then obj:queueGameEngineLua("libfpv_main.glassBroke(" .. obj:getId() .. "," .. string.format("%%q", bestName) .. ")") end
]], damage, table.concat(force, '\n'), p.x, p.y, p.z,
            (J >= glassMin) and 'true' or 'false', glassRadius * glassRadius))
          log('I', logTag, string.format(
            'impact on vehicle %d: %.1f N*s, damage %.0f, %d node%s, nearest %.2f m away',
            id, J, damage, #nodes, #nodes == 1 and '' or 's', nodeDist))
          reportImpact(id)
        end
      else
        if impactUnmapped == 0 then
          log('W', logTag,
              'impact on object ' .. id .. ': no such vehicle (old host?)')
        end
        impactUnmapped = impactUnmapped + 1
      end
    end
  end
end

local function destroyed()
  return bit.band(frame.flags, C.droneDetonated) ~= 0
end

-- Signal lost: the goggles' static, over the whole screen while the drone
-- is destroyed and the video noise is off (with it on, the feed already
-- shows the receiver's snow: INTEGRATION.md, Kamikaze).
local function drawStatic()
  local im = ui_imgui
  local io = im.GetIO()
  local w, h = io.DisplaySize.x, io.DisplaySize.y
  local dl = im.GetForegroundDrawList1()
  p0, p1 = p0 or im.ImVec2(0, 0), p1 or im.ImVec2(0, 0)
  p0.x, p0.y, p1.x, p1.y = 0, 0, w, h
  im.ImDrawList_AddRectFilled(dl, p0, p1, 0xFF262626)
  local rnd = math.random
  for _ = 1, 400 do
    local x, y = rnd() * w, rnd() * h
    p0.x, p0.y, p1.x, p1.y = x, y, x + 4 + rnd() * 40, y + 2
    im.ImDrawList_AddRectFilled(dl, p0, p1, 0xFF000000 + math.floor(60 + rnd() * 150) * 65793)
  end
end

local function onLaunchKey()
  if not flying then startFlight()
  elseif view == C.viewPilot then droneViewAgain()
  else stopFlight() end
end

local function handleEvents(ev, reply)
  if ev == 0 then return end
  log('D', logTag, 'events from the host: ' .. ev)
  if bit.band(ev, C.evDetonation) ~= 0 and reply then onDetonation(v3(reply.detonation)) end
  if bit.band(ev, C.evLaunch) ~= 0 then onLaunchKey() end
  if not flying then return end
  if bit.band(ev, C.evPutAway) ~= 0 then stopFlight() return end
  if bit.band(ev, C.evMoveHere) ~= 0 then moveHere() return end
  if bit.band(ev, C.evPilot) ~= 0 then pilotView() end
  if bit.band(ev, C.evRespawn) ~= 0 then respawn() end
  if bit.band(ev, C.evView) ~= 0 and view ~= C.viewPilot then
    setView((view + 1) % 3)  -- FPV, chase, line of sight
  end
  if bit.band(ev, C.evReplayPause) ~= 0 and inPlayback() then core_replay.togglePlay() end
end

local function updateCamera()
  if view == C.viewPilot then return end
  local cam = core_camera.getGlobalCameras()[camName]
  if not cam then return end
  local c = view == C.viewChase and frame.chase_camera or view == C.viewLos and frame.los_camera or frame.camera
  cam:setView(v3(c.position), quatFromDir(v3(c.forward), v3(c.up)), c.fov_y_degrees, c.near_plane)
  if core_camera.getActiveGlobalCameraName() ~= camName then
    -- Also taken back after a replay seek or load switches cameras.
    core_camera.setGlobalCameraByName(camName)
  end
end

local tick = ffi.new('bfh_tick')
local reply = ffi.new('bfh_frame')

local function onPreRender(dtReal, dtSim, dtRaw)
  realTime = realTime + dtReal
  guardCommands()
  guardWalkingMode()
  logActionBindings()
  unassignRadioDevices()
  if not conn then
    pollConnect()
    if not conn then return end
  end
  local t0 = os.clock()
  local io = ui_imgui.GetIO()
  local nh, nb = 0, 0
  local flags = C.tickDrawOverlay
  if flying then
    local p = v3(frame.position)
    nh = castFan(p, v3(frame.velocity))
    stats.rayMs = (os.clock() - t0) * 1000
    nb = collectBoxes(p)
    if realTime >= nextPilotUpdate then
      updatePilot()
      nextPilotUpdate = realTime + 0.25
    end
    if launch.pilot then
      set3(tick.pilot_position, launch.pilot)
      flags = bit.bor(flags, C.tickPilot)
    end
    local water = haveFrame and waterLevel(p)
    if water then
      tick.water_level = water
      flags = bit.bor(flags, C.tickWater)
    end
    if view == C.viewPilot then
      set3(tick.listener_position, core_camera.getPosition())
      set4(tick.listener_rotation, core_camera.getQuat())
      flags = bit.bor(flags, C.tickListener)
    end
  end
  -- The replay's controls sit on a pause route, but a replay in playback is a
  -- live level: pausing there would freeze the drone and report its pose as
  -- the origin, which is what put the FPV camera under the map.
  menuOpen = isMenuRoute() and not inPlayback()
  if menuOpen then flags = bit.bor(flags, C.tickPaused) end
  if openOverlay then
    flags = bit.bor(flags, C.tickOpenOverlay)
    openOverlay = false
  end
  if overlayToggleRequest then
    flags = bit.bor(flags, C.tickToggleOverlay)
    overlayToggleRequest = false
  end
  if testDetonate then
    flags = bit.bor(flags, C.tickTestDetonate)
    testDetonate = false
  end
  if osdInFeed then flags = bit.bor(flags, C.tickOsdInFeed) end
  if testChannels then
    for i = 0, 9 do tick.test_channels[i] = testChannels[i + 1] or -1 end
    flags = bit.bor(flags, C.tickTestChannels)
  end
  local wind = core_environment and core_environment.getGroundWind and core_environment.getGroundWind()
  if wind then set3(tick.wind, wind) else tick.wind[0], tick.wind[1], tick.wind[2] = 0, 0, 0 end
  tick.dt = dtReal
  tick.display_width, tick.display_height = io.DisplaySize.x, io.DisplaySize.y
  tick.flags = flags
  tick.hit_count, tick.box_count = nh, nb
  tick.view = flying and view or C.viewFpv
  local body = ffi.string(tick, ffi.sizeof(tick)) .. ffi.string(hits, ffi.sizeof('bfh_ray_hit') * nh)
    .. ffi.string(boxes, ffi.sizeof('bfh_box') * nb)
  local t1 = os.clock()
  if not sendInput() then return end
  if not sendMsg(C.tick, body) then return end
  local t, data = recvMsg()
  stats.rttMs = (os.clock() - t1) * 1000
  if t ~= C.frame then
    if t then disconnect('unexpected reply ' .. tostring(t)) end
    return
  end
  ffi.copy(reply, data, ffi.sizeof(reply))
  overlayOpen = bit.band(reply.flags, C.frameOverlayOpen) ~= 0
  overlayWantsInput = bit.band(reply.flags, C.frameOverlayWantsInput) ~= 0
  escapeHeld = bit.band(reply.flags, C.frameEscapeHeld) ~= 0
  if flying and bit.band(reply.flags, C.frameFlying) ~= 0 then
    ffi.copy(frame, reply.frame, ffi.sizeof(frame))
    haveFrame = true
    applyImpacts()
  end
  if flying and haveFrame then
    updateCamera()
    local fontRev = reply.texture_revision[2]  -- FPV_TEXTURE_OSD_FONT
    local font = fontRev ~= 0 and string.format('/temp/libfpv/tex2_%d.png', fontRev) or nil
    local feedNoise
    feedNoise, osdInFeed = videoFeed.update(frame, view == C.viewFpv, font)
    if destroyed() then
      if view == C.viewFpv and not feedNoise then drawStatic() end
    elseif view ~= C.viewFpv then
      drawDrone()
    end
  end
  drawLists(data, reply)
  handleEvents(reply.events, reply)
  updateUi()
  updateBlocking()
  updateCursor()
  -- The mod's whole cost this frame: rays, the round trip to the host, drawing.
  stats.tickMs = (os.clock() - t0) * 1000
  stats.hits, stats.boxes = nh, nb
end

-- --- public -------------------------------------------------------------------------

local function toggle()
  if flying then stopFlight() else startFlight() end
end

local function onReplayStateChanged(state)
  if not flying then return end
  -- A flight inside a replay ends with the replay (INTEGRATION.md, Flights in a replay).
  if launch.replay and state and state.state ~= 'playback' then
    stopFlight()
    return
  end
  -- Leaving playback turns the vehicle maps back on; keep them off while flying.
  if view ~= C.viewPilot then setVehicleInput(false) end
end

local function onExtensionUnloaded()
  stopFlight()
  videoFeed.off()
  unguardCommands()
  unguardWalkingMode()
  disconnect()
  if pending then pending:close() pending = nil end
  for group in pairs(blocked) do setBlocked(group, false) end
  if cefHidden and extensions.ui_visibility then extensions.ui_visibility.setCef(true) end
end

local function onClientEndMission()
  stopFlight()
end

M.toggle = toggle
M.launchKey = onLaunchKey
M.toggleOverlay = function() overlayToggleRequest = true end
M.actionLaunch = function()
  if overlayOpen then return end
  -- Replay playback is a live level even though its UI sits on a pause route.
  if isMenuRoute() and not inPlayback() and not flying then return end
  onLaunchKey()
end
M.actionPilot = function() if not overlayOpen then handleEvents(C.evPilot) end end
M.actionMoveHere = function() if not overlayOpen then handleEvents(C.evMoveHere) end end
M.actionRespawn = function() if not overlayOpen then handleEvents(C.evRespawn) end end
M.actionView = function() if not overlayOpen then handleEvents(C.evView) end end
M.actionReplayPause = function() if not overlayOpen then handleEvents(C.evReplayPause) end end
M.setRadioUnassign = function(on) radioUnassign = on ~= false end
M.isFlying = function() return flying end
M.isConnected = function() return conn ~= nil end
M.getFrame = function() return haveFrame and frame or nil end
M.getView = function() return view end
M.getStats = function() return stats end
-- Tests from the console (INTEGRATION.md, Testing without a human):
--   libfpv_main.setTestChannels({0, 0, -1, 0, 1, 1})  -- AETR, AUX1 arm, AUX2 angle...
--   libfpv_main.setTestChannels(nil)                   -- the player's radio again
--   libfpv_main.event(16)                              -- as if V (bfh_events) was pressed
M.setTestChannels = function(ch) testChannels = ch end
M.setImpactReaction = function(on) impactReaction = on ~= false end
M.setFeedEffects = function(on) videoFeed.setEffects(on) end
M.impactState = impactState
M.glassBroke = glassBroke
-- Tune the impact feel without a reload: libfpv_main.setImpactStrength(60000, 1200).
M.setImpactStrength = function(damage, shove)
  if damage then impactDamage = damage end
  if shove then impactShove = shove end
  log('I', logTag, string.format(
    'impact strength: %.0f damage, %.0f shove per N*s', impactDamage, impactShove))
end
-- libfpv_main.setImpactSpread(4, 0.5): nodes that share a hit, and its reach.
M.setImpactSpread = function(nodes, radius)
  if nodes then impactSpread = nodes end
  if radius then impactSpreadRadius = radius end
  log('I', logTag, string.format(
    'impact spread: %d nodes within %.2f m', impactSpread, impactSpreadRadius))
end
-- libfpv's overlay, as F8 opens it (for a bound action or the console).
M.openOverlay = function() openOverlay = true end
M.testDetonate = function() testDetonate = true end
-- The video feed's OSD font as the shader sees it, top left (videoFeed.lua).
M.debugVideoFeed = function(on) videoFeed.setDebug(on) end
M.event = function(bits) handleEvents(bits) end
M.onPreRender = onPreRender
M.onVehicleSpawned = onVehicleSpawned
M.onVehicleResetted = onVehicleResetted
M.onVehicleDestroyed = onVehicleDestroyed
M.onReplayStateChanged = onReplayStateChanged
M.onExtensionUnloaded = onExtensionUnloaded
M.onClientEndMission = onClientEndMission

return M
