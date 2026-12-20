-- CEG versions of the LUPS SimpleParticles2 effects in LuaRules/Configs/fx_emit_fxs.lua.
-- fx_emitSfx.lua (synced) spawns "fx_<effect name>" once per LUPS repeat period
-- when the effect's options carry ceg = true. Each spawner below is one LUPS particle
-- burst: count = LUPS count, delay = LUPS delaySpread, so the particles trickle out as
-- they did in LUPS.
--
-- Conversion notes (LUPS -> CEG):
--   LUPS moves a particle speed * life elmos, slowing by speedExp; CEG uses a start speed
--   and airdrag, so airdrag is picked to cover about the same distance.
--   LUPS force is the total extra offset per frame of life; gravity = 2 * force / life
--   gives the same total offset over the particle's life.
--   LUPS colormaps are straight alpha; CEG colormaps are premultiplied (rgb * a).
--   Unlike LUPS, the smoke stays where it was emitted instead of moving with the ship.
return {
	-- dark heat haze rising off a dropship hull (LUPS dropship_hull_heat)
	["fx_dropship_hull_heat"] = {
		smoke = {
			air       = true,
			ground    = true,
			water     = true,
			class     = "CSimpleParticleSystem",
			count     = 40,
			delay     = "r40",
			properties = {
				airdrag            = 0.9,
				colormap           = [[0.006 0.006 0.006 0.03  0.0013 0.0013 0.0013 0.01  0 0 0 0]],
				directional        = false,
				emitrot            = 70,
				emitrotspread      = 10,
				emitvector         = "dir",
				gravity            = [[0, 1.5, 0]],
				numparticles       = 1,
				particlelife       = 20,
				particlelifespread = 0,
				particlesize       = 50, -- LUPS size is the full width, CEG size the half width
				particlesizespread = 0,
				particlespeed      = 2,
				particlespeedspread = 8,
				rotParams          = [[-10 r20, 0, -180 r360]],
				sizegrowth         = -0.5,
				sizemod            = 1,
				texture            = "lupsflames",
			},
		},
	},
	-- engine plume smoke falling from a landing dropship (LUPS plume)
	["fx_plume"] = {
		smoke = {
			air       = true,
			ground    = true,
			water     = true,
			class     = "CSimpleParticleSystem",
			count     = 10,
			delay     = "r30",
			properties = {
				airdrag            = 0.98,
				colormap           = [[0.003 0.003 0.003 0.01  0.003 0.003 0.003 0.01  0 0 0 0]],
				directional        = false,
				emitrot            = 0,
				emitrotspread      = 90,
				emitvector         = "dir",
				gravity            = [[0, -0.05, 0]],
				numparticles       = 1,
				particlelife       = 120,
				particlelifespread = 0,
				particlesize       = 2,
				particlesizespread = 0,
				particlespeed      = 10,
				particlespeedspread = 2,
				rotParams          = [[-5 r10, 0, -180 r360]],
				sizegrowth         = 2,
				sizemod            = 1,
				texture            = "kfoam",
			},
		},
	},
}
