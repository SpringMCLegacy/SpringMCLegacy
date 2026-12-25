local fxs = {
	flameHeat = {
		class = "JitterParticles2",
		options = {
			colormap		= { {1,1,1,1},{1,1,1,1} },
			count			= 6,
			life			= 50,
			delaySpread		= 25,
			force			= {0,1.5,0},
			emitRotSpread	= 10,
			speed			= 7,
			speedSpread		= 0,
			speedExp		= 1.5,
			size			= 15,
			sizeGrowth		= 5.0,
			scale			= 1.5,
			strength		= 1.0,
			heat			= 2,
		},
	},
	missileEngine = {
		class = "ribbon", 
		options = {size = 4, width = 4, color = {0.95, 0.65, 0.4,0.6}, texture1 = ":c:bitmaps/ProjectileTextures/missiletrail.png"},
	},
	missileEngineLarge = {
		class = "ribbon", 
		options = {size = 4, width = 8, color = {0.95, 0.65, 0.4,0.6}, texture1 = ":c:bitmaps/ProjectileTextures/missiletrail.png"},
	},
	-- Missile rocket motors, run by LuaRules/Gadgets/fx_emitSfx.lua. width = nozzle radius and
	-- length = flame at full throttle; the throttle falls to coast once the missile stops gaining
	-- speed. trail: CEG laid along the path (effects/Trail/MissileTrails.tdf), trailSize: its puffs
	-- in nozzle radii; wash / washSize: how much dust the flame raises off the ground.
	-- Arrow IV: solid fuel battlefield rocket, a short hard orange flame and a thin sooty streak.
	arrowMotor = {
		class = "AirJet",
		options = {
			rocket = true,
			width = 3.2,
			length = 62,
			color = {1.0, 0.5, 0.12},
			tailColor = {1.0, 0.2, 0.03},
			diamonds = 0,
			coast = 0.35,
			trail = "ArrowIVTrail",
			trailSize = 2.4,
			wash = 0.8,
			washSize = 2,
		},
	},
	-- Cruise Missile: big booster, a long blue-white flame with shock diamonds on top of a thick
	-- white column that hangs in the air. Everyone can see it, as they can the missile.
	cruiseMotor = {
		class = "AirJet",
		options = {
			rocket = true,
			width = 7,
			length = 150,
			color = {0.4, 0.62, 1.0},
			tailColor = {0.85, 0.6, 0.45},
			diamonds = 7,
			coast = 0.55,
			trail = "CruiseMissileTrail",
			trailSize = 2.6,
			wash = 2,
			washSize = 4,
			alwaysVisible = true,
		},
	},
	srmEngine = {
		class = "ribbon", 
		options = {size = 1, width = 2, color = {0.95, 0.65, 0.4,0.6}},
	},
	amsTracer = {
		class = "ribbon",
		options = {size = 2, width = 1, color = {0.95, 0.65, 0,0.6}},
	},
	ppcTail = {
		class = "ribbon",
		options = {size = 24, width = 6, color = {0.55, 0.65, 1,0.6}, texture1 = ":c:bitmaps/ProjectileTextures/ppctrail.png"},
	},
	nppcTail = {
		class = "ribbon",
		options = {size = 72, width = 10, color = {0.55, 0.65, 1,0.6}, texture1 = ":c:bitmaps/ProjectileTextures/ppctrail.png"},
	},
}

return fxs