local effects = {
	--[[ecmbubble = {
		class = 'ShieldSphere', 
		options = {
			life = math.huge, 
			pos = {0,0,0}, 
			--size = 500, 
			onActive = true, 
			colormap1 = {{0.9, 0.2, 0.2, 0.45}}, 
			repeatEffect = true
		},
	},
	ecmjitter = {
		class = 'ShieldJitter', 
		options = {
			delay = 0,
			life = math.huge, 
			pos = {0,0,0}, 
			--size = 512,
			onActive = true, 
			precision = 222, 
			strength = 0.002,
			repeatEffect = true
		},
	},--]]
	dropship_hull_heat = {
		class = "SimpleParticles2",
		options = {
			emitVector     = {0,1,0},
			pos            = {0,-200,0}, --// start pos
			partpos        = "0,0,0",

			count          = 40,
			force          = {0,15,0}, --// global effect force
			forceExp       = 0.5,
			speed          = 2,
			speedSpread    = 8,
			speedExp       = 5, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow
			life           = 20,
			lifeSpread     = 0,
			delaySpread    = 40,
			rotSpeed       = 10,
			rotSpeedSpread = -20,
			rotSpread      = 360,
			rotExp         = 1, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow;  <0 : invert x-axis (start large become smaller)
			emitRot        = 70,
			emitRotSpread  = 10,
			size           = 100,
			sizeSpread     = 0,
			sizeGrowth     = -1,
			sizeExp        = 2, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow;  <0 : invert x-axis (start large become smaller)
			colormap       = { {0.2, 0.2, 0.2, 0.03}, {0.13, 0.13, 0.13, 0.01}, {0, 0, 0, 0} }, --//max 16 entries
			texture        = 'bitmaps/cgtextures/Flames0028_2_S.jpg',
			repeatEffect   = true, --can be a number,too
		},
	},
	plume = {
		class = "SimpleParticles2",
		options = {
			emitVector     = {0,-1,0},
			pos            = {0,0,0}, --// start pos
			partpos        = "0,0,0",
			count          = 10,
			force          = {0,-3,0}, --// global effect force
			forceExp       = 0.5,
			speed          = 10,
			speedSpread    = 2,
			speedExp       = 1.5, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow
			life           = 120,
			lifeSpread     = 0,
			delaySpread    = 30,
			rotSpeed       = 5,
			rotSpeedSpread = -10,
			rotSpread      = 360,
			rotExp         = 2, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow;  <0 : invert x-axis (start large become smaller)
			emitRot        = 0,
			emitRotSpread  = 90,
			size           = 4,
			sizeSpread     = 0,
			sizeGrowth     = 4,
			sizeExp        = 1, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow;  <0 : invert x-axis (start large become smaller)
			colormap       = { {0.3, 0.3, 0.3, 0.01}, {0.3, 0.3, 0.3, 0.01}, {0.3, 0.3, 0.3, 0} }, --//max 16 entries
			texture        = 'bitmaps/ProjectileTextures/kfoam.tga',
			--repeatEffect   = true, --can be a number,too
		},
	},
	-- aerofighter engines (unit FX from LuaRules/Configs/fx_unit_fxs.lua); onActive: only while the unit is active
	aero_exhaust_big = {
		class = "AirJet",
		options = {
			color = {1, 0.5, 0.0, 0.75},
			width = 2,
			length = 35,
			distortion = 0.002, -- heat shimmer (LUPS AirJet default 0.02, too strong)
			onActive = true,
		},
	},
	aero_exhaust_small = {
		class = "AirJet",
		options = {
			color = {1, 0.5, 0.0, 0.75},
			width = 1,
			length = 15,
			distortion = 0.002, -- heat shimmer (LUPS AirJet default 0.02, too strong)
			onActive = true,
		},
	},
	-- ECM bubble around units with customParams.ecm (fx_unit_fxs.lua sets the size).
	-- Drawn by fx_shields_gl4.lua: red rim (colormap1) fading to clear in the middle,
	-- plus a faint warp (jitter = LUPS ShieldJitter strength). Only while the unit is active.
	ecm_bubble = {
		class = "ShieldSphere",
		options = {
			size = 500,
			margin = 1,
			colormap1 = {{0.9, 0.2, 0.2, 0.15}},
			jitter = 0.002,
			onActive = true,
		},
	},
	-- trail behind a unit piece (aero wingtips, dropship fins); fx_unit_fxs.lua sets
	-- width and size per piece. Drawn by the GL4 ribbon renderer (fx_ribbons_gl4.lua).
	unit_ribbon = {
		class = "Ribbon",
		options = {
			width = 1,
			size = 8,
		},
	},
	-- light of the mechs' jump jets while they burn (scripts/Mech.lua); the flame itself is the
	-- CEG heavy_jumpjet_trail_blue. Colour and strength: exhausts in fx_light_fxs.lua
	mech_jumpjet = {
		class = "JetLight",
		options = {
			length = 25,
		},
	},
	-- turret and battle armour jets
	dropship_vertical_exhaust = {
		class = "AirJet",
		options = {
			emitVector = {0, 0, 1},
			length = 55,
			width = 15,
			color = {0.2, 0.5, 0.9, 0.01},
			distortion    = 0,
			texture2      = ":c:bitmaps/GPL/lups/shot.tga",       --// shape
			texture3      = ":c:bitmaps/GPL/lups/shot.tga",       --// jitter shape
			repeatEffect  = false,
		}
	},
	-- Dropship rocket engines, run by GG.SetJetThrottle (scripts/Dropship.lua sets the size per
	-- nozzle: width = nozzle radius, length = flame at full throttle). trail: CEG laid from the
	-- nozzle above 45% throttle (a ship can name another, or false), trailSize: its puffs in nozzle
	-- radii; wash: how often the flame raises dust off the ground (0 to 1).
	dropship_main_engine = {
		class = "AirJet",
		options = {
			rocket = true,
			emitVector = {0, 0, 1},
			width = 11,
			length = 200,
			color = {0.3, 0.55, 1.0},
			tailColor = {0.95, 0.42, 0.12},
			diamonds = 6,
			repeatEffect = true,
			trail = "dropship_main_engine_stage2",
			wash = 0.8,
		},
	},
	dropship_lift_engine = {
		class = "AirJet",
		options = {
			rocket = true,
			emitVector = {0, 0, 1},
			width = 7,
			length = 70,
			color = {0.25, 0.5, 1.0},
			tailColor = {0.35, 0.4, 0.75},
			diamonds = 3,
			repeatEffect = true,
			wash = 0.25,
		},
	},
	exhaust_ground_winds = {
		class = "JitterParticles2",
		options = {
			pos            = {0,-150,0}, --// start pos
			partpos        = "0,0,0", --// particle relative start pos (can contain lua code!)
			layer          = 0,

			count          = 200,

			life           = 15,
			lifeSpread     = 0,
			delaySpread    = 80,

			emitVector     = {0,1,0},
			emitRot        = 85,
			emitRotSpread  = 10,

			force          = {0,-0.1,0}, --// global effect force
			forceExp       = 1,

			speed          = 5, -- LUPS: 15
			speedSpread    = 5, -- LUPS: 10
			speedExp       = 3.2, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow

			size           = 20,
			sizeSpread     = 20,
			sizeGrowth     = 10,
			sizeExp        = 1, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow;  <0 : invert x-axis (start large become smaller)

			strength       = 0.25, --// distortion strength -- LUPS: 0.4
			scale          = 2, --// scales the distortion texture
			animSpeed      = 0.1, --// speed of the distortion
			heat           = 0, --// brighten distorted regions by "length(distortionVec)*heat" -- LUPS: -5
		},
	},
	dropship_horizontal_jitter_strong = {
		class = "JitterParticles2",
		options = {
			pos            = {0,0,0}, --// start pos
			partpos        = "0,0,0", --// particle relative start pos (can contain lua code!)
			layer          = 0,

			count          = 10,

			life           = 20,
			lifeSpread     = 0,
			delaySpread    = 30,

			emitVector     = {0,0,-1},
			emitRot        = 0,
			emitRotSpread  = 25,

			force          = {0,0,0}, --// global effect force
			forceExp       = 1,

			speed          = 2, -- LUPS: 5
			speedSpread    = 4, -- LUPS: 15
			speedExp       = 1.4, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow

			size           = 60,
			sizeSpread     = 10,
			sizeGrowth     = -1,
			sizeExp        = 1, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow;  <0 : invert x-axis (start large become smaller)

			strength       = 0.35, --// distortion strength -- LUPS: 0.50
			scale          = 2.8, --// scales the distortion texture
			animSpeed      = 0.1, --// speed of the distortion -- LUPS: 0.03
			heat           = 0.1, --// brighten distorted regions by "length(distortionVec)*heat" -- LUPS: 10

			repeatEffect   = 5,
		},
	},
	dropship_horizontal_jitter_weak = {
		class = "JitterParticles2",
		options = {
			pos            = {0,0,-30}, --// start pos
			partpos        = "0,0,0", --// particle relative start pos (can contain lua code!)
			layer          = 0,

			count          = 10,

			life           = 20,
			lifeSpread     = 0,
			delaySpread    = 20,

			emitVector     = {0,0,-1},
			emitRot        = 0,
			emitRotSpread  = 15,

			force          = {0,2,0}, --// global effect force
			forceExp       = 2,

			speed          = 1,
			speedSpread    = 5,
			speedExp       = 1.3, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow

			size           = 50,
			sizeSpread     = 50,
			sizeGrowth     = -1,
			sizeExp        = 1, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow;  <0 : invert x-axis (start large become smaller)

			strength       = 0.15, --// distortion strength -- LUPS: 0.20
			scale          = 2.8, --// scales the distortion texture
			animSpeed      = 0.1, --// speed of the distortion -- LUPS: 0.03
			heat           = 0.05, --// brighten distorted regions by "length(distortionVec)*heat" -- LUPS: 10

			repeatEffect   = true, --can be a number,too
		},
	},
	valve_release = {
		class = "JitterParticles2",
		options = {
			texture        = 'bitmaps/cgtextures/Flames0028_2_S.jpg',
			pos            = {120,125,0}, --// start pos
			partpos        = "0,0,0", --// particle relative start pos (can contain lua code!)
			layer          = 0,

			count          = 20,

			life           = 25,
			lifeSpread     = 0,
			delaySpread    = 10,

			emitVector     = {1,0,0},
			emitRot        = 0,
			emitRotSpread  = 10,

			--force          = {0,-0.1,0}, --// global effect force
			--forceExp       = 1,

			speed          = 1,--5,
			speedSpread    = 0,
			speedExp       = 1.3, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow

			size           = 2,--4,
			sizeSpread     = 0,
			sizeGrowth     = 1.4,--4,
			sizeExp        = 1, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow;  <0 : invert x-axis (start large become smaller)

			strength       = 0.4, --// distortion strength
			scale          = 2, --// scales the distortion texture
			animSpeed      = 0.1, --// speed of the distortion
			heat           = 12, --// brighten distorted regions by "length(distortionVec)*heat"
		},
	},
	valve_sound = {
		class = "Sound",
		options = {
			volume = 5,
			--repeatEffect   = true,
			--length = 120,
			--file = "sounds/fire-flame-burner.wav",
			file = "sounds/unit/spray.wav",
		},
	},
	land_sound = {
		class = "Sound",
		options = {
			volume = 10,
			file = "sounds/unit/stomp.wav",
		},
	},
	engine_sound = {
		class = "Sound",
		options = {
			volume = 50,
			--repeatEffect = 1,
			length = 210,
			file = "sounds/beacon/descend.wav",
		},
	},
	hovercraft = {
		class = "JitterParticles2",
		options = {
			pos            = {0,-1,0}, --// start pos
			partpos        = "0,0,0", --// particle relative start pos (can contain lua code!)
			layer          = 0,

			count          = 200,

			life           = 3, --15,
			lifeSpread     = 0,
			delaySpread    = 80,

			emitVector     = {0,1,0},
			emitRot        = 85,
			emitRotSpread  = 10,

			force          = {0,-0.1,0}, --// global effect force
			forceExp       = 1,
			
			repeatEffect   = true,
			speed          = 1,--3,--15,
			speedSpread    = 1,--2, --10,
			speedExp       = 3.2, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow

			size           = 20,
			sizeSpread     = 20,
			sizeGrowth     = 10,
			sizeExp        = 1, --// >1 : first decrease slow, then fast;  <1 : decrease fast, then slow;  <0 : invert x-axis (start large become smaller)

			strength       = 0.4, --// distortion strength
			scale          = 2, --// scales the distortion texture
			animSpeed      = 0.1, --// speed of the distortion
			heat           = -5, --// brighten distorted regions by "length(distortionVec)*heat"
		},
	},
}

return effects