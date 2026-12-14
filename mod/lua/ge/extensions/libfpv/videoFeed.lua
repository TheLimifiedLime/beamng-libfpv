-- libfpv's video feed (frame.video_feed: analog noise, the camera's
-- resolution and aspect, digital breakup) over the FPV view, as a BeamNG
-- post effect: shaders/libfpv/videoFeed.cs.hlsl, a compute pass over
-- the back buffer, made from Lua like the game's own (lua/ge/client/postFx).
-- It is the child of a first pass, the camera's sensor
-- (shaders/libfpv/videoFeedSensor.cs.hlsl into #libfpvSensor, 960 x 576), which an
-- analog field with the resolution effect is read from; the sensor writes black
-- otherwise. Parent and child as the game's own DOF chain (dof.lua).
--
-- PostEffect:setShaderConst can't set arrays, so the per-line data goes in
-- as named float4s, $vfL0..$vfL159, two lines each (packLines), and only
-- the ones that changed since the last field. An analog OSD goes into the
-- signal: frame.osd as $vfO0..$vfO39 (packOsd) and libfpv's OSD font PNG
-- (the host writes it) as texture 1.
--
--   local videoFeed = require('libfpv/videoFeed')
--   every frame: videoFeed.update(frame, showing the FPV view, font path or nil)
--     -> noise on?, OSD in the signal? (then the host draws no ImGui OSD)
--   videoFeed.off()

local M = {}

local pfxBase = 'Libfpv_VideoFeedPFX'
local shaderBase = 'Libfpv_VideoFeedShader'
local sensorPfxBase = 'Libfpv_VideoSensorPFX'
local sensorShaderBase = 'Libfpv_VideoSensorShader'
local stateName = 'Libfpv_VideoFeedStateBlock2'        -- 2: the sensor's sampler
local sensorStateName = 'Libfpv_VideoSensorStateBlock'
local shaderFile = 'shaders/libfpv/videoFeed.cs.hlsl'
local sensorShaderFile = 'shaders/libfpv/videoFeedSensor.cs.hlsl'
local shaderSources = {shaderFile, 'shaders/libfpv/videoFeedLines.h.hlsl', sensorShaderFile}
local sensorTarget = '#libfpvSensor'
local sensorSize = '960 576'  -- the PAL frame; NTSC uses its top 480 rows (VF_SENSOR_SIZE)
local lineConsts = 160      -- tools/gen_video_lines.py, VF_LINE_CONSTS
local osdConsts = 40        -- VF_OSD_CONSTS
local OSD_ROWS, OSD_COLS = 16, 30

local FEED_NOISE, FEED_RESOLUTION, FEED_OSD_IN_SIGNAL = 1, 2, 4   -- fpv_video_feed_flags
local VIDEO_PAL, VIDEO_DIGITAL = 1, 2      -- fpv_video_system

local pfx, root, failed     -- pfx the feed, root the sensor (its parent: enabled, disabled)
local pfxName, rootName     -- their names, to see whether they still exist
local enabled = false
local lastField, lastFlags
local sent = {}             -- [k] = the string $vfL<k> was last set to
local constNames, osdNames = {}, {}
for k = 0, lineConsts - 1 do constNames[k] = '$vfL' .. k end
for k = 0, osdConsts - 1 do osdNames[k] = '$vfO' .. k end
local lastOsdRevision, lastOsdRows, fontPath
local debugView = 0         -- M.setDebug: 1 shows the OSD font texture top left
local noEffects = false     -- M.setEffects: draw the clean picture, no link noise

local fmt, floor, min = string.format, math.floor, math.min

-- FNV-1a of the shader's sources. The game's shader cache
-- (temp/shaders/shaders*.db) keys a compiled shader on the game version,
-- the file path, the profile and the macros, not on the source: an edited
-- shader kept running its first cached build. The hash goes in as a macro,
-- so each version of the source compiles once, and into the objects' names,
-- so a Lua reload after an edit builds new objects instead of reload()ing
-- old ones (the game crashed right after that).
local function sourceHash()
  local h = 2166136261
  for _, path in ipairs(shaderSources) do
    local src = readFile(path) or ''
    for i = 1, #src do
      h = bit.bxor(h, src:byte(i))
      h = bit.tobit(bit.lshift(h, 24) + h * 403)  -- * 16777619, kept exact in a double
    end
  end
  return bit.tohex(h)
end

-- A level change (a replay of another level, too) deletes the effects, their
-- shaders and state blocks with the level's objects. The Lua objects then
-- point at nothing, and every call on them fails: they are dropped and made
-- again for the new level.
local function alive()
  return scenetree.findObject(pfxName) ~= nil and scenetree.findObject(rootName) ~= nil
end

local function ensure(font)
  if pfx then
    if alive() then return pfx end
    log('I', 'libfpv', 'video feed post effect gone (level change): made again')
    pfx, root, failed = nil, nil, false
    enabled, fontPath, lastField, lastFlags, lastOsdRevision = false, nil, nil, nil, nil
    sent = {}
  end
  if failed then return nil end
  local hash
  local ok, err = pcall(function()
    hash = sourceHash()
    local shaderName = shaderBase .. '_' .. hash
    local sensorPfxName, sensorShaderName = sensorPfxBase .. '_' .. hash, sensorShaderBase .. '_' .. hash
    pfxName, rootName = pfxBase .. '_' .. hash, sensorPfxName
    -- Effects of other versions of the shader (before a Lua reload) stay off.
    for _, name in ipairs(scenetree.findClassObjects('PostEffect') or {}) do
      if (name ~= pfxName and name:sub(1, #pfxBase) == pfxBase)
          or (name ~= sensorPfxName and name:sub(1, #sensorPfxBase) == sensorPfxBase) then
        local o = scenetree.findObject(name)
        if o then o:disable() end
      end
    end
    local existing, existingRoot = scenetree.findObject(pfxName), scenetree.findObject(sensorPfxName)
    if existing and existingRoot then  -- this version, from before a Lua reload: used as it is
      pfx, root = existing, existingRoot
      return
    end
    local function stateBlock(name, samplers)
      if scenetree.findObject(name) then return end
      local sb = createObject('GFXStateBlockData')
      local default = scenetree.findObject('PFX_DefaultStateBlock')
      if default then sb:inheritParentFields(default) end
      sb.samplersDefined = true
      for i, state in ipairs(samplers) do sb:setField('samplerStates', i - 1, state) end
      sb:registerObject(name)
    end
    stateBlock(stateName, {'SamplerClampLinear', 'SamplerClampPoint', 'SamplerClampLinear'})
    stateBlock(sensorStateName, {'SamplerClampLinear'})
    if not scenetree.findObject(sensorShaderName) then
      local sh = createObject('ShaderData')
      sh.DXComputShaderName = sensorShaderFile
      sh:setField('defines', 0, 'VF_SOURCE_HASH=0x' .. hash)
      sh:setField('samplerNames', 0, '$inputTex')
      sh.pixVersion = 5.0
      sh:registerObject(sensorShaderName)
    end
    if not scenetree.findObject(shaderName) then
      local sh = createObject('ShaderData')
      sh.DXComputShaderName = shaderFile  -- the engine's spelling (fxaa.lua)
      sh:setField('defines', 0, 'VF_SOURCE_HASH=0x' .. hash)
      sh:setField('samplerNames', 0, '$inputTex')
      sh:setField('samplerNames', 1, '$vfFont')
      sh:setField('samplerNames', 2, '$vfSensor')
      sh.pixVersion = 5.0
      sh:registerObject(shaderName)
    end
    -- The sensor: the scene into the camera's own pixels, 16-bit float (the
    -- back buffer is linear here).
    local r = createObject('PostEffect')
    r.isEnabled = false
    r.allowReflectPass = false
    r:setField('renderTime', 0, 'PFXAfterDiffuse')
    r:setField('shader', 0, sensorShaderName)
    r:setField('stateBlock', 0, sensorStateName)
    r:setField('texture', 0, '$backBuffer')
    r:setField('target', 0, sensorTarget)
    r:setField('targetFormat', 0, 'GFXFormatR16G16B16A16F')
    r:setField('targetSize', 0, sensorSize)
    r:registerObject(sensorPfxName)
    -- The feed, after it.
    local p = createObject('PostEffect')
    p:setField('shader', 0, shaderName)
    p:setField('stateBlock', 0, stateName)
    p:setField('texture', 0, '$backBuffer')
    -- The font before registerObject, as the game's own effects set their
    -- textures (one set on a registered effect never reached the shader).
    if font then
      p:setField('texture', 1, font)
      fontPath = font
    end
    p:setField('texture', 2, sensorTarget)
    p:setField('target', 0, '$backBuffer')
    p:registerObject(pfxName)
    r:add(p)
    pfx, root = p, r
  end)
  if not ok then
    failed = true
    log('E', 'libfpv', 'video feed post effect not created: ' .. tostring(err))
    return nil
  end
  log('I', 'libfpv', 'video feed post effect ready (' .. shaderFile .. ' after ' .. sensorShaderFile .. ', source ' .. hash .. ')')
  return pfx
end

local function f4(a, b, c, d)
  return fmt('%.9g %.9g %.9g %.9g', a, b, c, d)
end

-- One line of fpv_video_feed.lines (two RGBA8 texels) in two 24-bit
-- integers, exact in a float (videoFeed.cs.hlsl, lineData):
--   A = grain | density << 6 | chroma << 12 | picture << 18   (6 bits, / 63)
--   B = shift (12 bits, / 4094) | luma << 12 | hue << 18      (6 bits, / 62: 31 = 0)
local defaultA, defaultB = 63 * 4096 + 63 * 262144, 2047 + 31 * 4096 + 31 * 262144
local function q63(v) return floor(v * 63 / 255 + 0.5) end
local function q62(v) return floor(v * 62 / 255 + 0.5) end
local function packLine(L, count, i)
  if i >= count then return defaultA, defaultB end
  local o = i * 8
  local a = q63(L[o]) + q63(L[o + 1]) * 64 + q63(L[o + 2]) * 4096 + q63(L[o + 3]) * 262144
  local shift = floor((L[o + 4] * 256 + L[o + 5]) * 4094 / 65535 + 0.5)
  local b = shift + q62(L[o + 6]) * 4096 + q62(L[o + 7]) * 262144
  return a, b
end

local function packLines(vf, rows)
  local L, count = vf.lines, min(vf.line_count, 2 * lineConsts)
  for k = 0, min(lineConsts, math.ceil(rows / 2)) - 1 do
    local a0, b0 = packLine(L, count, 2 * k)
    local a1, b1 = packLine(L, count, 2 * k + 1)
    local s = fmt('%d %d %d %d', a0, b0, a1, b1)
    if sent[k] ~= s then
      pfx:setShaderConst(constNames[k], s)
      sent[k] = s
    end
  end
end

-- The OSD rows the analog picture shows: 13 when Betaflight's video system is
-- NTSC, else 16 (fpv_video_gl3.h, osd_rows).
local function osdRows(vf)
  if vf.osd_rows ~= 0 then return vf.osd_rows < OSD_ROWS and 13 or OSD_ROWS end
  return vf.system == VIDEO_PAL and OSD_ROWS or 13
end

-- frame.osd, three characters per float (low byte first), the rows past
-- `rows` blank.
local function packOsd(frame, rows)
  local osd, n = frame.osd, rows * OSD_COLS
  local v = {}
  for k = 0, osdConsts - 1 do
    for j = 0, 3 do
      local i = (k * 4 + j) * 3
      local a = i < n and osd[i] or 0
      local b = i + 1 < n and osd[i + 1] or 0
      local c = i + 2 < n and osd[i + 2] or 0
      v[j + 1] = a + b * 256 + c * 65536
    end
    pfx:setShaderConst(osdNames[k], fmt('%d %d %d %d', v[1], v[2], v[3], v[4]))
  end
end

-- Texture 1: libfpv's OSD font, a new file name for each revision.
local function setFont(path)
  if path == fontPath then return end
  if not pcall(function() pfx:setTexture(1, path) end) then
    pfx:setField('texture', 1, path)
  end
  fontPath = path
end

local function setConsts(vf)
  local flags = noEffects and 0 or vf.flags
  local noise = bit.band(flags, FEED_NOISE) ~= 0
  local res = bit.band(flags, FEED_RESOLUTION) ~= 0
  local digital = vf.system == VIDEO_DIGITAL
  local pal = vf.system == VIDEO_PAL
  local active, total = pal and 288 or 240, pal and 313 or 263
  -- the sensor runs only for an analog field with the resolution effect
  root:setShaderConst('$vfSensor', f4((res and not digital) and 1 or 0, vf.picture_aspect, 2 * active, 0))
  pfx:setShaderConst('$vfMode', f4(digital and 2 or 1, noise and 1 or 0, res and 1 or 0, bit.band(vf.field_parity, 1)))
  pfx:setShaderConst('$vfField', f4(vf.roll, vf.seed, active, total))
  pfx:setShaderConst('$vfCycles', f4(vf.luma_cycles > 1 and vf.luma_cycles or 250,
    vf.chroma_cycles > 1 and vf.chroma_cycles or 53, vf.subcarrier_cycles > 1 and vf.subcarrier_cycles or 188.5,
    vf.sharpening))
  pfx:setShaderConst('$vfAspect', f4(vf.picture_aspect, vf.display_aspect,
    vf.raster_width > 0 and vf.raster_width or 720, vf.raster_height > 0 and vf.raster_height or 480))
  pfx:setShaderConst('$vfDigital', f4(noEffects and 0 or vf.block_errors, noise and vf.softness or 0, 0, 0))
  local it = vf.interference
  if noEffects then
    pfx:setShaderConst('$vfInterf', '0 0 0 0')
  else
    pfx:setShaderConst('$vfInterf', f4(it[0], it[1], it[2], it[3]))
  end
  if noise then
    pfx:setShaderConst('$vfUpset', f4(vf.chroma_boost, vf.chroma_tint[0], vf.chroma_tint[1], vf.hue_sweep))
  else
    pfx:setShaderConst('$vfUpset', '0 0 0 0')
  end
  -- The blanking's lines only show while the picture rolls.
  if noise and not digital then packLines(vf, vf.roll ~= 0 and total or active) end
end

-- Console: libfpv_main.debugVideoFeed(true) draws the OSD font as the
-- shader sees it in the top left corner (blank: the texture isn't bound).
M.setDebug = function(on)
  debugView = on and 1 or 0
  log('I', 'libfpv', 'video feed: font ' .. tostring(fontPath) .. ', OSD revision ' .. tostring(lastOsdRevision))
end

-- Console: libfpv_main.setFeedEffects(false) keeps libfpv's picture (the
-- aspect, resolution and OSD) but drops the link's noise, interference and
-- digital breakup.
M.setEffects = function(on)
  noEffects = on == false
  lastField = nil  -- send the constants again on the next field
  log('I', 'libfpv', 'video feed effects ' .. (noEffects and 'off' or 'on'))
end

M.off = function()
  if enabled and root then root:disable() end
  enabled = false
end

-- Draws frame.video_feed over this frame's view while `show` (the FPV view
-- is on screen) and the player has the effects on (F8 > Camera > Video
-- feed). Returns true while the noise is drawn: the feed then shows a lost
-- signal itself.
M.update = function(frame, show, font)
  local vf = frame.video_feed
  if not show or vf.flags == 0 or not ensure(font) then
    M.off()
    return false, false
  end
  if not enabled then
    sent = {}
    lastField, lastOsdRevision = nil, nil
  end
  -- The analog OSD in the signal, once the font is on disk.
  local osdIn = font ~= nil and vf.system ~= VIDEO_DIGITAL and bit.band(vf.flags, FEED_OSD_IN_SIGNAL) ~= 0
  local rows = osdRows(vf)
  local ok, err = pcall(function()
    if osdIn then
      setFont(font)
      if frame.osd_revision ~= lastOsdRevision or rows ~= lastOsdRows then
        packOsd(frame, rows)
        lastOsdRevision, lastOsdRows = frame.osd_revision, rows
      end
    end
    pfx:setShaderConst('$vfOsd', f4(osdIn and 1 or 0, rows * 18, debugView, 0))
  end)
  if not ok then
    log('E', 'libfpv', 'video feed OSD: ' .. tostring(err))
    osdIn = false
  end
  -- A new field (or digital frame), or other settings: the noise moves on.
  if vf.field ~= lastField or vf.flags ~= lastFlags then
    local ok, err = pcall(setConsts, vf)
    if not ok then
      log('E', 'libfpv', 'video feed: ' .. tostring(err))
      M.off()
      failed, pfx, root = true, nil, nil
      return false, false
    end
    lastField, lastFlags = vf.field, vf.flags
  end
  if not enabled then
    root:enable()
    enabled = true
  end
  return bit.band(vf.flags, FEED_NOISE) ~= 0, osdIn
end

return M
