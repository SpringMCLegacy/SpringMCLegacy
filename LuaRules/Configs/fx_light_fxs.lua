--------------------------------------------------------------------------------
-- Light cast by weapons and engines, drawn by LuaRules/Includes/fx_explosions_gl4.lua and fed
-- by LuaRules/Gadgets/fx_projectiles.lua. (Light from hits: LuaRules/Configs/fx_explosion_fxs.lua.)
--
--   light   how bright, 1 is strong          radius  how far it reaches, in elmos
--   life    frames it takes to fade          color   red, green, blue; left out: the weapon's own colour
--------------------------------------------------------------------------------

local FIRE = { 1.0, 0.72, 0.38 }
local HOT  = { 1.0, 0.80, 0.52 }
local BLUE = { 0.45, 0.65, 1.0 }

return {
	-- The flash as a weapon fires, by its muzzle effect (customparams.cegflare). gap: frames before
	-- the same unit's same weapon flashes again. A laser counts as firing once for as long as it burns.
	flashes = {
		mg_muzzleflash          = { light = 0.5,  radius = 65,  life = 3,  gap = 3, color = FIRE },
		ac2_muzzleflash         = { light = 0.55, radius = 80,  life = 4,  gap = 2, color = FIRE },
		ac5_muzzleflash         = { light = 0.85, radius = 110, life = 5,  gap = 2, color = FIRE },
		ac10_muzzleflash        = { light = 1.0,  radius = 150, life = 7,  gap = 2, color = FIRE },
		ac20_muzzleflash        = { light = 1.3,  radius = 200, life = 9,  gap = 2, color = HOT },
		artillery_muzzleflash   = { light = 1.6,  radius = 290, life = 12, gap = 2, color = HOT },
		gauss_muzzleflash       = { light = 0.9,  radius = 140, life = 6,  gap = 2, color = { 0.65, 0.78, 1.0 } },
		ppc_muzzleflash_2       = { light = 1.6,  radius = 190, life = 9,  gap = 0, color = BLUE },
		smalllaser_muzzleflash  = { light = 0.4,  radius = 65,  life = 4,  gap = 5 },
		mediumlaser_muzzleflash = { light = 0.65, radius = 90,  life = 5,  gap = 5 },
		largelaser_muzzleflash  = { light = 0.95, radius = 125, life = 7,  gap = 5 },
		heavylaser_muzzleflash  = { light = 1.1,  radius = 140, life = 9,  gap = 5 },
		missile_muzzleflash     = { light = 0.6,  radius = 100, life = 7,  gap = 3, color = FIRE },
		arrow_muzzleflash       = { light = 1.5,  radius = 260, life = 16, gap = 2, color = FIRE },
		cruise_missile_launch   = { light = 1.8,  radius = 460, life = 45, gap = 2, color = { 1.0, 0.86, 0.68 } },
		flamethrowerrange500    = { light = 0.6,  radius = 90,  life = 6,  gap = 4, color = { 1.0, 0.55, 0.20 } },
	},

	-- Along the whole length of a laser, on the ground and anything else near it. Both grow with
	-- the beam's thickness (1 for a small laser, 2 for a large one).
	beam = { light = 0.34, radius = 62 },

	-- Exhaust of a missile, on ground it flies low over; nothing above height. A salvo shares its
	-- light, so twenty missiles are brighter than one, but not twenty times.
	missile       = { light = 0.55, radius = 95,  height = 80,  color = { 1.0, 0.62, 0.30 } },
	arrowiv       = { light = 0.8,  radius = 190, height = 170, color = { 1.0, 0.58, 0.26 } },
	cruisemissile = { light = 1.2,  radius = 340, height = 320, color = { 0.72, 0.82, 1.0 } },

	-- Glowing shots, by weapon class. With a height they only light ground they fly low over.
	-- Autocannons are meant to be easy to miss. flash: as strong as the weapon's own muzzle flash is next to 1, so an AC/2 glows less than an AC/20
	shots = {
		autocannon  = { light = 0.13, radius = 65, height = 90, color = FIRE, flash = true },
		lbx         = { light = 0.13, radius = 65, height = 90, color = FIRE, flash = true },
		lbx_cluster = { light = 0.13, radius = 65, height = 90, color = FIRE, flash = true, shared = true },
		ppc   = { light = 0.75, radius = 130, color = BLUE },
		gauss = { light = 0.25, radius = 80,  color = { 0.65, 0.78, 1.0 } },
	},

	-- Engines and jump jets, by effect name (LuaRules/Configs/fx_emit_fxs.lua). The light follows the
	-- throttle. It reaches radius + flame * the length of the flame. Engines of a unit share it.
	exhausts = {
		mech_jumpjet              = { light = 0.85, radius = 290, color = { 0.30, 0.56, 1.0 } },
		aero_exhaust_big          = { light = 0.6,  radius = 110, flame = 1.2,  color = { 1.0, 0.60, 0.26 } },
		aero_exhaust_small        = { light = 0.35, radius = 80,  flame = 1.2,  color = { 1.0, 0.60, 0.26 } },
		dropship_main_engine      = { light = 0.8,  radius = 90,  flame = 1.2,  color = { 0.78, 0.74, 0.86 } },
		dropship_lift_engine      = { light = 0.6,  radius = 60,  flame = 1.2,  color = { 0.45, 0.62, 1.0 } },
		dropship_vertical_exhaust = { light = 0.7,  radius = 40,  flame = 1.0,  color = BLUE }, -- turrets, infantry
	},

	-- Rounds of the Orbital Uplink, by weapon name. They start as a wide, faint glow from far above
	-- and draw together into a bright streak and a pool of light as they reach the ground.
	--   shaft, halo         radius of the glow under and around the round when it is still high up
	--   brightness          of that glow
	--   light, lightRadius  on the ground: strength just before it hits, reach when still high up
	-- Without a shaft (Naval AC) it is only a glow on the ground, like that of any shell, which comes
	-- up from height elmos above it.
	falling = {
		nac10 = { color = { 1.0, 0.70, 0.38 }, light = 0.28, lightRadius = 230, height = 1500 },
		nac40 = { color = { 1.0, 0.70, 0.38 }, light = 0.36, lightRadius = 320, height = 1800 },
		nppc  = { color = { 0.42, 0.60, 1.0 }, shaft = 400, halo = 900,  brightness = 0.80, light = 1.4, lightRadius = 1100 },
	},
}
