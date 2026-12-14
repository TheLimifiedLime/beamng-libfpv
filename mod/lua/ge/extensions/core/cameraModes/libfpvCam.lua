-- Global camera owned by the libfpv mod (libfpv_main): every frame it
-- shows the pose the mod set with setView. Global cameras also work during
-- replay playback, which is how the drone flies around a recording.
--   core_camera.setGlobalCameraByName('libfpvCam')

local C = {}
C.__index = C

function C:init()
  self.isGlobal = true
  self.hidden = true
  self.pos = vec3(0, 0, 0)
  self.rot = quat(0, 0, 0, 1)
  self.fov = 90
  self.nearClip = 0.05
end

-- pos: vec3, rot: quat (BeamNG camera: +Y forward, +Z up), fov in degrees.
function C:setView(pos, rot, fov, nearClip)
  self.pos:set(pos)
  self.rot = rot
  self.fov = fov
  self.nearClip = nearClip
end

function C:update(data)
  data.res.pos:set(self.pos)
  data.res.rot = self.rot
  data.res.fov = self.fov
  data.res.nearClip = self.nearClip
  return true
end

return function(...)
  local o = ... or {}
  setmetatable(o, C)
  o:init()
  return o
end
