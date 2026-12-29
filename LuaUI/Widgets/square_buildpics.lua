function widget:GetInfo()
	return {
		name      = "Square Buildpics",
		desc      = "Unused, this file can be deleted: it only placed the engine's order menu, which is off now (LuaUI/main.lua)",
		author    = "Gnome, Maelstrom",
		date      = "December 7, 2007",
		license   = "PD",
		layer     = 5,
		enabled   = false,
	}
end

function widget:Initialize()
	widgetHandler:RemoveWidget()
end
