-- Picks the platform for the current system.
--   sys  - window, clock, console (window, clock, utf8Console)
--   draw - drawing and fonts (measure, metrics, forWindow, shot, images)

if jit.os == "Windows" then
  return { sys = require("platform.win32"), draw = require("platform.d2d") }
end
return { sys = require("platform.sdl"), draw = require("platform.sdldraw") }
