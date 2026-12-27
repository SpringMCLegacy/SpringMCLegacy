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
local PLASMA = { 0.16, 0.44, 1.0 }
local TRACER = { 1.0, 0.42, 0.11 }
local MG = { color = { 0.85, 0.46, 0.20 }, radius = 0.36, length = 11, brightness = 0.50, glow = 0.08, fine = true }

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
		meteor      = { light = 0.2, radius = 80, height = 160, color = FIRE },
		ppc   = { light = 0.75, radius = 130, color = BLUE },
		gauss = { light = 0.25, radius = 80,  color = { 0.65, 0.78, 1.0 } },
	},

	-- The shells of autocannons (by muzzle effect, so by calibre) and of the rest by weapon name. The
	-- engine draws nothing for them: their weapon files have stages = 0.
	--   radius, length      of the hot tracer                brightness  of it
	--   smoke, smokiness    length of the smoke, how thick   glow        of the air round it
	--   fine                stays thinner than the others when seen from far away
	shells = {
		ac2_muzzleflash  = { color = TRACER, radius = 0.8, length = 85,  brightness = 0.9,  glow = 0.6 },
		ac5_muzzleflash  = { color = TRACER, radius = 1.1, length = 70,  brightness = 1.0,  glow = 0.7 },
		ac10_muzzleflash = { color = TRACER, radius = 1.6, length = 85,  brightness = 1.15, glow = 0.8, smoke = 70, smokiness = 0.27 },
		ac20_muzzleflash = { color = TRACER, radius = 2.3, length = 100, brightness = 1.3,  glow = 0.9, smoke = 95, smokiness = 0.37 },
		lbx_cluster      = { color = TRACER, radius = 0.6, length = 26,  brightness = 0.9,  glow = 0.5 },
		mg               = MG,
		infmg            = MG,
		mortar           = { color = TRACER, radius = 1.7, length = 46, brightness = 1, glow = 0.7, smoke = 70, smokiness = 0.4 },
		thumper          = { color = TRACER, radius = 2.2, length = 62, brightness = 1.1, glow = 0.75, smoke = 100, smokiness = 0.45 },
		sniper           = { color = TRACER, radius = 2.5, length = 78, brightness = 1.2, glow = 0.8, smoke = 125, smokiness = 0.48 },
		longtom          = { color = TRACER, radius = 3.2, length = 105, brightness = 1.35, glow = 0.9, smoke = 175, smokiness = 0.52 },
		nac10            = { color = TRACER, radius = 5, length = 230, brightness = 1.4, glow = 0.9, smoke = 260, smokiness = 0.55 },
		nac40            = { color = TRACER, radius = 8, length = 340, brightness = 1.5, glow = 1, smoke = 380, smokiness = 0.6 },
	},

	-- Plasma round the shots of PPCs, by weapon name: a small cousin of the orbital strike's pillar.
	--   radius, length      of the glow; half of the length is ahead of the shot, half behind
	--   brightness          lower is more see-through
	--   light               how much stronger than shots.ppc it lights the ground
	plasma = {
		lightppc    = { color = PLASMA, radius = 22.5, length = 90,  brightness = 0.38, light = 0.8 },
		ppc         = { color = PLASMA, radius = 30, length = 125, brightness = 0.42, light = 1 },
		snubnoseppc = { color = PLASMA, radius = 30, length = 100, brightness = 0.42, light = 1 },
		heavyppc    = { color = PLASMA, radius = 37.5, length = 140, brightness = 0.45, light = 1.1 },
		erppc       = { color = PLASMA, radius = 47.5, length = 185, brightness = 0.88, light = 1.2 },
		cerppc      = { color = PLASMA, radius = 50, length = 195, brightness = 0.93, light = 1.25 },
		quaderppc   = { color = PLASMA, radius = 47.5, length = 185, brightness = 0.88, light = 1.2 },
	},

	-- The muzzle flare of PPCs, by weapon name: twisting strands of the plasma round the shot,
	-- left behind in the air. width: of a strand's core at first, it thins out; turns: along its length;
	-- spin: radians a frame
	flares = {
		lightppc    = { color = PLASMA, radius = 3.7, length = 77.1, strands = 2, turns = 1, width = 1.21, spin = 0.12, life = 18, brightness = 0.9 },
		ppc         = { color = PLASMA, radius = 5.13, length = 111, strands = 2, turns = 1.25, width = 1.61, spin = 0.12, life = 22, brightness = 1 },
		snubnoseppc = { color = PLASMA, radius = 6.26, length = 83.8, strands = 2, turns = 1, width = 1.81, spin = 0.12, life = 20, brightness = 1 },
		heavyppc    = { color = PLASMA, radius = 6.83, length = 127, strands = 2, turns = 1.25, width = 2.08, spin = 0.12, life = 26, brightness = 1.1 },
		erppc       = { color = PLASMA, radius = 6.26, length = 157, strands = 2, turns = 1.5, width = 1.94, spin = 0.12, life = 25, brightness = 1.45 },
		cerppc      = { color = PLASMA, radius = 6.55, length = 164, strands = 2, turns = 1.5, width = 2.01, spin = 0.12, life = 26, brightness = 1.55 },
		quaderppc   = { color = PLASMA, radius = 5.98, length = 134, strands = 2, turns = 1.5, width = 1.74, spin = 0.12, life = 16, brightness = 1.35 },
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
