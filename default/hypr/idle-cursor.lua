-- The built-in panel of these MacBooks stops reading a still picture from
-- memory after a second and repeats its own copy, but only when the picture is
-- one surface: the cursor is a second one, so a cursor resting on the screen
-- keeps that from ever starting. Hide it once it has been still for a moment;
-- it comes back when it moves.
--
-- The chips whose built-in panel does this in the Aurora kernel (v27_idle_cache
-- in drivers/gpu/drm/apple/dcp.c): M3, M4, M5 Pro and M5 Max. The desktop Macs
-- with the same chips have no battery to save.
local paths = require("default.hypr.paths")

local laptop = o.shell_quote(paths.omarchy_path .. "/bin/omarchy-hw-laptop")
local match = o.shell_quote(paths.omarchy_path .. "/bin/omarchy-hw-match-device-tree")

if o.shell_succeeds(match .. " apple,t8122 apple,t8132 apple,t6050 && " .. laptop) then
  hl.config({ cursor = { inactive_timeout = 3 } })
end
