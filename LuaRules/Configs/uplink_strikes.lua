-- Orbital Uplink strike areas, shared by LuaRules/Gadgets/outpost_uplink.lua (synced)
-- and LuaUI/Widgets/mcl_gui_uplink_area.lua (the targeting circle).
-- Radii are in elmos. colour tints the hologram (bitmaps/ui/impact_zone_tile.png). Keyed by the command's action name.
return {
	uplink_nac = {
		defaultRadius	= 350,	-- shown at the cursor before the first click; also used when an order has no radius (SmartBot)
		minRadius		= 300,
		maxRadius		= 800,
		colour			= {1.0, 0.8, 0.05, 1.0},
	},
	uplink_nppc = {
		defaultRadius	= 300,
		minRadius		= 300,
		maxRadius		= 800,
		colour			= {1.0, 0.8, 0.05, 1.0},
	},
	uplink_nl = {
		defaultRadius	= 600,	-- where the laser searches for static targets, and the size of its asterisk sweep
		minRadius		= 300,
		maxRadius		= 800,
		colour			= {1.0, 0.8, 0.05, 1.0},
	},
}
