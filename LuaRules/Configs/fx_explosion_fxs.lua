--------------------------------------------------------------------------------
-- GL4 explosions (LuaRules/Includes/fx_explosions_gl4.lua), by effect name in lower case.
--
-- A weapon gets the entry named like its explosionGenerator ("custom:HE_Large" -> he_large;
-- Gamedata/weapondefs_post.lua passes the name on). Sizes are in elmos, times in game frames
-- (30 a second).
--
--   radius      how big the fireball gets (0: none)          life        until the last smoke is gone
--   smoke       brightness of the smoke, 0 black to 1 white  heat        brightness of the fire
--   color       colour of the light and glow                 light       how strongly it lights things
--   lightRadius how far that light reaches                   lightLife   how long it burns
--   glow        size of the glow in the air                  sparks      how many (up to 48)
--   sparkSpeed, sparkColor                                    ring        how far the dust runs along the ground
--   clods       bits of earth thrown up (up to 14)           sheet       "air" / "ground1" / "ground2", else by height
--   groundReach height up to which it still counts as on the ground (deaths go off at the unit's middle)
--   beam        a beam that burns on while it keeps hitting; the rest of the entry is then thrown up every
--               4 frames along its cut: color, width (radius of the white core), glow (radius of the light
--               round the column), glare (radius of the glare at the impact), brightness, light,
--               lightRadius, start (effect as it lands), shockwave (its speed)
--   arcs        lightning crawling out of the hit: count, length, width of the core, life, brightness
--   bolt        lightning from the shooter to a unit it hits: width of the core, stray (how far it strays
--               from a straight line), strikes (frames it flashes), light, lightRadius
--   burst       a ball of plasma that comes apart, with a ring blasted out across the line of fire and
--               rings (how many) more round it: radius, life, width of a ring's core, brightness
--   shockwave   ripples the view: its speed
--   dust        dust and nothing else, for landings, jets, rotors and hovercraft. Named like the CEG it
--               replaces (that one is still used over water). Each value is {at strength 0, at strength 1}:
--               reach (how far it runs along the ground), life, puffs (how many, up to 44; few strong
--               ones look better than many faint ones), thick (1 is as thick as an explosion's);
--               every: frames between two clouds of the same unit
--   sight       true: only shown where the player has sight (left out: explosions show everywhere)
--   pops        smaller blasts that follow: name, count, delay {from, to}, spread, rise
--------------------------------------------------------------------------------

local FIRE   = { 1.00, 0.70, 0.40 }
local ORANGE = { 1.00, 0.60, 0.29 }
local PLASMA = { 0.16, 0.44, 1.00 }
local FUSION = { 0.72, 0.86, 1.00 }

local function Blast(t)
	t.color = t.color or FIRE
	t.light = t.light or 2.2
	return t
end

-- energy weapon hits keep their CEG; this adds light, glow and sparks in the beam's colour
local function Beam(r, g, b, size, sparks)
	return {
		radius = 0, life = 1, color = { r, g, b }, light = 1.1, lightRadius = size * 9, lightLife = 9,
		glow = size * 2.2, sparks = sparks, sparkSpeed = 1.1 + size * 0.12, sparkColor = { 1, 0.85, 0.65 },
	}
end

local fxs = {
	-- autocannon shells and mines
	he_xsmall  = Blast{ radius = 6,   life = 24,  smoke = 0.40, heat = 1.7, light = 1.2, lightRadius = 45,  lightLife = 7,  glow = 14,  sparks = 5,  sparkSpeed = 1.8, ring = 9,  clods = 2 },
	he_small   = Blast{ radius = 12,  life = 34,  smoke = 0.38, heat = 1.6, light = 1.6, lightRadius = 85,  lightLife = 10, glow = 26,  sparks = 9,  sparkSpeed = 2.6, ring = 18, clods = 3 },
	he_medium  = Blast{ radius = 24,  life = 52,  smoke = 0.38, heat = 1.4, light = 1.9, lightRadius = 150, lightLife = 17, glow = 52,  sparks = 16, sparkSpeed = 3.8, ring = 38, clods = 6 },
	he_large   = Blast{ radius = 44,  life = 78,  smoke = 0.42, lightRadius = 260, lightLife = 28, glow = 95,  sparks = 24, sparkSpeed = 5.5, ring = 72, clods = 9 },
	-- artillery and bombs
	he_xlarge  = Blast{ radius = 76,  life = 115, smoke = 0.40, light = 2.5, lightRadius = 420, lightLife = 42, glow = 165, sparks = 34, sparkSpeed = 7.5, ring = 130, clods = 12 },
	he_xxlarge = Blast{ radius = 112, life = 150, smoke = 0.38, light = 2.8, lightRadius = 600, lightLife = 54, glow = 250, sparks = 46, sparkSpeed = 10,  ring = 200, clods = 14 },
	he_xxxlarge = Blast{ radius = 360, life = 330, smoke = 0.42, light = 4.0, lightRadius = 1900, lightLife = 150, glow = 900, sparks = 48, sparkSpeed = 24, ring = 640, clods = 14, heat = 1.25,
		pops = { { name = "he_xxlarge", count = 5, delay = { 8, 34 }, spread = 170 } } },
	-- missiles: more fire and smoke, little earth
	missile_small  = Blast{ radius = 13, life = 36,  smoke = 0.42, heat = 1.7, color = ORANGE, light = 1.5, lightRadius = 85,  lightLife = 11, glow = 26,  sparks = 5,  sparkSpeed = 2.4, ring = 13 },
	missile_medium = Blast{ radius = 18, life = 44,  smoke = 0.38, heat = 1.6, color = ORANGE, light = 1.7, lightRadius = 120, lightLife = 14, glow = 38,  sparks = 10, sparkSpeed = 3.2, ring = 20, clods = 1 },
	arrow_hit      = Blast{ radius = 94, life = 130, smoke = 0.30, color = ORANGE, light = 2.8, lightRadius = 520, lightLife = 50, glow = 215, sparks = 44, sparkSpeed = 9.5, ring = 150, clods = 6, heat = 1.2 },
	he_flak        = Blast{ radius = 20, life = 62,  smoke = 0.16, light = 1.6, lightRadius = 140, lightLife = 8, glow = 40, sparks = 12, sparkSpeed = 3.6, heat = 0.75, sheet = "air" },

	-- deaths
	limbexplode        = Blast{ radius = 24, life = 54, smoke = 0.24, color = ORANGE, light = 1.9, lightRadius = 160, lightLife = 18, glow = 55, sparks = 22, sparkSpeed = 4.2, sheet = "air" },
	cookoff            = Blast{ radius = 24, life = 50, smoke = 0.22, color = ORANGE, light = 1.8, lightRadius = 165, lightLife = 15, glow = 52, sparks = 16, sparkSpeed = 4.4, sheet = "air" },
	cookofflarge       = Blast{ radius = 46, life = 80, smoke = 0.20, color = ORANGE, light = 2.2, lightRadius = 290, lightLife = 24, glow = 105, sparks = 26, sparkSpeed = 6, sheet = "air" },
	infantryexplode    = Blast{ radius = 14, life = 46, smoke = 0.30, light = 1.5, lightRadius = 95, lightLife = 11, glow = 28, sparks = 12, sparkSpeed = 2.8, ring = 16, groundReach = 60 },
	mechexplode_light  = Blast{ radius = 54, life = 112, smoke = 0.24, color = FUSION, light = 2.0, lightRadius = 380, lightLife = 30, glow = 150, sparks = 30, sparkSpeed = 6.5, ring = 62, groundReach = 90 },
	mechexplode        = Blast{ radius = 70, life = 130, smoke = 0.23, color = FUSION, light = 2.15, lightRadius = 480, lightLife = 36, glow = 195, sparks = 38, sparkSpeed = 7.5, ring = 85, groundReach = 110,
		pops = { { name = "cookoff", count = 1, delay = { 8, 20 }, spread = 26, rise = 30 } } },
	mechexplode_heavy  = Blast{ radius = 86, life = 145, smoke = 0.22, color = FUSION, light = 2.3, lightRadius = 580, lightLife = 42, glow = 240, sparks = 44, sparkSpeed = 8.5, ring = 108, groundReach = 130,
		pops = { { name = "cookoff", count = 2, delay = { 7, 28 }, spread = 36, rise = 40 } } },
	mechexplode_assault = Blast{ radius = 104, life = 165, smoke = 0.21, color = FUSION, light = 2.45, lightRadius = 700, lightLife = 48, glow = 300, sparks = 48, sparkSpeed = 9.5, ring = 135, groundReach = 150,
		pops = { { name = "cookofflarge", count = 1, delay = { 8, 14 }, spread = 34, rise = 50 }, { name = "cookoff", count = 3, delay = { 14, 44 }, spread = 44, rise = 45 } } },
	vehicleexplode_light = Blast{ radius = 36, life = 105, smoke = 0.17, color = ORANGE, lightRadius = 240, lightLife = 26, glow = 82, sparks = 20, sparkSpeed = 5, ring = 40, groundReach = 50,
		pops = { { name = "cookoff", count = 1, delay = { 10, 30 }, spread = 9 } } },
	vehicleexplode     = Blast{ radius = 52, life = 130, smoke = 0.16, color = ORANGE, light = 2.4, lightRadius = 320, lightLife = 34, glow = 115, sparks = 28, sparkSpeed = 6, ring = 58, groundReach = 60,
		pops = { { name = "cookoff", count = 3, delay = { 8, 46 }, spread = 14 } } },
	turretexplode      = Blast{ radius = 40, life = 110, smoke = 0.20, color = ORANGE, lightRadius = 260, lightLife = 28, glow = 88, sparks = 30, sparkSpeed = 6.5, ring = 36, groundReach = 70,
		pops = { { name = "cookoff", count = 1, delay = { 8, 26 }, spread = 9 } } },
	turretexplode_heavy = Blast{ radius = 64, life = 135, smoke = 0.18, color = ORANGE, light = 2.5, lightRadius = 380, lightLife = 36, glow = 140, sparks = 42, sparkSpeed = 8, ring = 66, groundReach = 100,
		pops = { { name = "cookoff", count = 3, delay = { 6, 38 }, spread = 16 } } },
	aeroexplode        = Blast{ radius = 62, life = 100, smoke = 0.17, color = ORANGE, light = 2.6, lightRadius = 420, lightLife = 30, glow = 150, sparks = 46, sparkSpeed = 8,
		pops = { { name = "cookoff", count = 2, delay = { 5, 18 }, spread = 26, rise = 10 } } },
	dropshipexplode    = Blast{ radius = 165, life = 210, smoke = 0.17, color = ORANGE, light = 3.4, lightRadius = 900, lightLife = 75, glow = 420, sparks = 48, sparkSpeed = 14, ring = 240, clods = 8, groundReach = 120,
		pops = { { name = "cookofflarge", count = 6, delay = { 6, 50 }, spread = 70 } } },
	outpostexplode     = Blast{ radius = 125, life = 220, smoke = 0.24, light = 3.0, lightRadius = 700, lightLife = 62, glow = 280, sparks = 48, sparkSpeed = 10, ring = 190, clods = 14, groundReach = 100,
		pops = { { name = "cookofflarge", count = 5, delay = { 8, 62 }, spread = 48 }, { name = "cookoff", count = 6, delay = { 20, 100 }, spread = 55 } } },

	-- the Orbital Uplink's laser
	orbital_laser_hit   = Blast{ radius = 30, life = 54, smoke = 0.24, heat = 5.0, color = { 1.00, 0.84, 0.45 }, light = 0, lightRadius = 1, lightLife = 1, sparks = 15, sparkSpeed = 9, sparkColor = { 1.1, 1.05, 0.9 }, clods = 3, groundReach = 60,
		beam = { color = { 1.00, 0.72, 0.30 }, width = 9, glow = 130, glare = 620, light = 1.5, lightRadius = 1000, start = "orbital_laser_start", shockwave = 12 } },
	orbital_laser_start = Blast{ radius = 62, life = 84, smoke = 0.26, heat = 3.0, color = { 1.00, 0.80, 0.50 }, light = 1.6, lightRadius = 1200, lightLife = 24, glow = 420, sparks = 48, sparkSpeed = 13, sparkColor = { 1.1, 1.05, 0.9 }, ring = 150, clods = 14, groundReach = 60 },

	-- energy weapons, colours as their beams
	laser_xsmall       = Beam(1.0, 0.8, 0.6, 3, 3),
	laser_small        = Beam(1.0, 0.30, 0.22, 5, 4),
	laser_small_pulse  = Beam(1.0, 0.30, 0.22, 6, 7),
	laser_medium       = Beam(0.30, 1.0, 0.32, 7, 6),
	laser_medium_pulse = Beam(0.30, 1.0, 0.32, 8, 9),
	laser_large        = Beam(0.58, 0.30, 1.0, 10, 8),
	laser_large_pulse  = Beam(0.58, 0.30, 1.0, 11, 12),
	laser_heavy        = Beam(1.0, 0.85, 0.30, 13, 14),
	ppc_light          = Beam(0.35, 0.62, 1.0, 13, 12),
	ppc                = Beam(0.35, 0.62, 1.0, 20, 18),
	ppc_heavy          = Beam(0.35, 0.62, 1.0, 27, 26),
	lightgauss_hit     = Beam(0.65, 0.80, 1.0, 11, 16),
	gauss_hit          = Beam(0.65, 0.80, 1.0, 16, 26),
	heavygauss_hit     = Beam(0.65, 0.80, 1.0, 22, 36),
	lbx_hit            = Beam(1.0, 0.80, 0.50, 3, 3),
	nppc               = Beam(0.35, 0.62, 1.0, 60, 48),
}
for _, name in ipairs({ "ppc_light", "ppc", "ppc_heavy" }) do
	fxs[name].light, fxs[name].lightLife, fxs[name].sparkColor = 2.0, 14, { 0.6, 0.85, 1.4 }
end
fxs.ppc_light.burst = { radius = 16, life = 16, rings = 0, width = 0.8, brightness = 1, color = PLASMA }
fxs.ppc.burst       = { radius = 23, life = 20, rings = 0, width = 1.1, brightness = 1.1, color = PLASMA }
fxs.ppc_heavy.burst = { radius = 32, life = 24, rings = 1, width = 1.5, brightness = 1.2, color = PLASMA }
fxs.ppc_light.shockwave, fxs.ppc.shockwave, fxs.ppc_heavy.shockwave = 2.0, 2.8, 3.8
fxs.ppc_light.arcs = { count = 3, length = 11, width = 0.25, life = 7,  brightness = 0.5 }
fxs.ppc.arcs       = { count = 4, length = 16, width = 0.30, life = 9,  brightness = 0.5 }
fxs.ppc_heavy.arcs = { count = 6, length = 22, width = 0.35, life = 12, brightness = 0.5 }
fxs.ppc_light.bolt = { width = 0.7, stray = 13, strikes = 11, light = 0.30, lightRadius = 90 }
fxs.ppc.bolt       = { width = 1.0, stray = 17, strikes = 14, light = 0.38, lightRadius = 120 }
fxs.ppc_heavy.bolt = { width = 1.3, stray = 21, strikes = 17, light = 0.46, lightRadius = 150 }

-- the torches of a Mech Bay at work, one every 4 frames for each (scripts/Anims/Outposts/Outpost_MechBay.lua)
fxs.weld = {
	radius = 0, life = 1, color = { 0.55, 0.78, 1.0 }, light = 0.75, lightRadius = 48, lightLife = 6, glow = 5.5,
	sparks = 7, sparkSpeed = 1.15, sparkColor = { 1.0, 0.86, 0.62 }, sheet = "air", groundReach = 0, sight = true,
}

-- a bolt from the clouds in a lightning storm (weather_seed.lua)
fxs.skylightning = Beam(0.55, 0.68, 1.0, 40, 0)
fxs.skylightning.bolt = { width = 5, stray = 130, strikes = 17, light = 2.6, lightRadius = 1500 }

-- the small sparks on a unit under EMI (game_weapons.lua)
fxs.emi = Beam(0.45, 0.70, 1.0, 5, 0)
fxs.emi.bolt = { width = 0.35, stray = 3, strikes = 4, light = 0.12, lightRadius = 45 }

fxs.nppc.light, fxs.nppc.lightLife, fxs.nppc.ring = 3, 40, 180 -- the orbital strike also runs dust along the ground

-- dust with no blast (GG.GroundDust in fx_emitSfx.lua)
fxs.mech_land_dust = { dust = { reach = { 26, 80 }, life = { 34, 80 }, puffs = { 16, 36 }, thick = { 0.8, 1.2 } } } -- strength: weight of the Mech
fxs.mech_jet_dust  = { dust = { reach = { 18, 64 }, life = { 26, 54 }, puffs = { 1.6, 4 }, thick = { 0.35, 1.0 }, every = 3 } } -- jump jets, VTOL rotors
fxs.mech_jump_dust = { dust = { reach = { 75, 75 }, life = { 70, 70 }, puffs = { 34, 34 }, thick = { 1, 1 } } } -- dropships, turrets
fxs.dropship_main_engine_stage3 = { dust = { reach = { 45, 170 }, life = { 45, 80 }, puffs = { 2, 4 }, thick = { 0.6, 1 } } }
fxs.dropship_heavy_dust = { dust = { reach = { 130, 130 }, life = { 100, 100 }, puffs = { 12, 12 }, thick = { 1, 1 } } } -- wrecked dropships
fxs.hover_dust     = { dust = { reach = { 30, 30 }, life = { 45, 45 }, puffs = { 3.6, 3.6 }, thick = { 1.2, 1.2 } } }

return fxs
