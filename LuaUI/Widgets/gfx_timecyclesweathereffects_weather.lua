function widget:GetInfo()
	return {
		name      = "Weather",
		desc      = "Day/night cycle, per-map weather (rain, lightning storms, fog, heat, wind, dust, blizzards, ash), war-weariness tinting and flashes",
		author    = "Doo (rewritten 2026)",
		date      = "2026-08-02",
		version   = "2.2",
		license   = "GNU GPL, v2 or later",
		layer     = -4,
		enabled   = true,
	}
end

--------------------------------------------------------------------------------
-- Tuning
--------------------------------------------------------------------------------

local WEATHER_TIME_SCALE = 1   -- speeds up EVERYTHING (sun + rain) for testing; set 5 to fast-forward
local DAY_CYCLE_SPEED = 0.0168   -- sun angular speed multiplier: a full day and night takes about 100 minutes
                                 -- (1.675 / this). The match's seed picks the time of day it starts at.
local WAR_RAMP_RATE   = 2000    -- how fast the visible war tint chases accumulated damage (per second)
local WAR_DECAY       = 0.9995  -- per-simframe-equivalent decay of accumulated damage
local WAR_K_DIVISOR   = 3500    -- larger => war tint saturates slower (scaled by map area * player count)
local DAMAGE_CAP      = 1500    -- per-event damage cap fed into the war accumulator

-- Weather comes in spells. For each spell one type is drawn from the map's whitelist, which is the
-- weather table in maps/flagConfig/<map>_profile.lua, next to the ambient temperature:
--
--     local temps = {
--         ambient = 24,
--         water = 12,
--         weather = { dust = 2, wind = 1, heat = 1, clear = 1 },
--         dustcolor = { 0.78, 0.50, 0.30 }, -- optional
--         haze = 1,                         -- optional, strength of the standing distance haze
--     }
--
-- The numbers are how often each type comes up next to the others; a type that is not listed never
-- happens there. clear (default 1) is a spell of no weather. A map that lists fog also gets the
-- standing mist between spells. Maps with no weather table get DEFAULT_WEATHER.
-- To try a type out: /luaui weather dust   (/luaui weather auto goes back to the schedule)
local SPELL_TIME      = 210     -- seconds each spell lasts
local FRONT_TIME      = 35      -- seconds it takes to build up, and again to clear
local SPELL_MIN       = 0.55    -- weakest a spell can be (strongest: 1)
local DEFAULT_WEATHER = { rain = 1, fog = 1, wind = 0.5 }
local DEFAULT_DUST    = { 0.76, 0.60, 0.42 }

-- What each type is made of, at full strength. rain, snow, dust, ash, wind and heat are drawn by GFX
-- Rain and GFX Heat Shimmer; bolts are strikes of lightning (weather_seed.lua); fog adds ground fog and
-- cover spreads the fog banks over more of the map; haze thickens the air everywhere; gloom darkens;
-- clears is the share of the standing mist that goes away meanwhile
local TYPES = {
	{ name = "rain",      rain = 1.0, wind = 0.25, fog = 0.15, cover = 0.10, haze = 0.6, clears = 0.6 },
	{ name = "lightning", rain = 0.9, wind = 0.60, fog = 0.10, cover = 0.10, haze = 0.7, clears = 0.6, bolts = 1, gloom = 1 },
	{ name = "fog",       fog = 0.70, cover = 0.40, haze = 0.8 },
	{ name = "heat",      heat = 1.0 },
	{ name = "wind",      wind = 1.0, haze = 0.2, clears = 0.7 },
	{ name = "dust",      dust = 1.0, wind = 0.90, fog = 0.30, cover = 0.15, haze = 2.4, clears = 0.6 },
	{ name = "blizzard",  snow = 1.0, wind = 0.80, fog = 0.22, cover = 0.20, haze = 2.0, clears = 0.6 },
	{ name = "snow",      snow = 0.55, wind = 0.05, haze = 0.5, clears = 0.6 }, -- calm snowfall
	{ name = "ash",       ash = 1.0,  wind = 0.10, fog = 0.10, cover = 0.15, haze = 1.7, clears = 0.6 },
}
local MIST_COLOR = { 0.74, 0.78, 0.82 } -- what the wind drags along the ground where there is no dust
local CHANNELS = { "rain", "snow", "dust", "ash", "wind", "heat", "bolts", "gloom", "fog", "cover", "haze", "clears" }

-- The colour these pull the scene, the fog and the haze toward by day, and how far
local STORM_LOOK = {
	dust  = { strength = 0.70, light = { 0.85, 0.64, 0.42 }, sky = nil }, -- sky: the map's dust colour, in shade
	snow  = { strength = 0.65, light = { 0.64, 0.68, 0.76 }, sky = { 0.54, 0.58, 0.65 } },
	ash   = { strength = 0.60, light = { 0.50, 0.46, 0.43 }, sky = { 0.36, 0.33, 0.31 } },
	gloom = { strength = 0.55, light = { 0.36, 0.39, 0.47 }, sky = { 0.33, 0.36, 0.42 } },
}
local BANK_DRIFT      = 22      -- elmos per second the big fog banks move across the map

local HEAT_FOG_MAX    = 0.25    -- fogStart reduction at full heat: a thin low dust haze
local HEAT_SPEC_EXP   = 4       -- specular exponent at full heat (low = broad harsh glare)
local HEAT_DRY_TIME   = 20      -- ground dries this fast at full heat (DRY_TIME at no heat)

-- Wet ground: rain soaks in and the ground keeps a wet sheen that dries slowly
local WET_SPEC_RGB    = { 1, 1, 1 } -- ground/unit specular color at full wetness
local WET_EXPONENT    = 256   -- specular exponent at full wetness (higher = tighter, glossier highlights)
local SOAK_TIME       = 8    -- seconds of rain to reach full wet sheen
local DRY_TIME        = 90   -- seconds for the ground to dry out after rain stops (see HEAT_DRY_TIME)
local FLASH_DURATION  = 5       -- seconds for a lightning flash to fully fade (150 frames @30fps originally)
local FLASH_SCALE     = 160     -- larger => weaker flashes (divides the death explosion AoE)
local MIN_FLASH       = 0.025   -- flashes dimmer than this are culled
local DIFFUSE_FLOOR   = 1.5     -- minimum r+g+b of diffuse (prevents pitch black)
local FOG_END         = 15      -- pushed far out so fogStart alone controls density (original behavior)

local SEED_PARAM      = "weather_seed" -- published once per match by LuaRules/Gadgets/weather_seed.lua
local DEBUG           = false   -- echo the seed once it arrives

--------------------------------------------------------------------------------
-- Options (Settings > Weather). The Weather widget is the controller: these
-- toggles gate what it publishes in WG.weather, so Fog / Rain / Heat Shimmer
-- follow without being unloaded (they idle at near-zero cost when their state
-- is 0). Fog settings are forwarded to WG.fog when GFX Fog is running.
--------------------------------------------------------------------------------

options_path = 'Settings/Weather'

local function ApplyFogAmount()
	if WG.fog and WG.fog.SetAmount then
		WG.fog.SetAmount(options.fogamount.value)
	end
end

local function ApplyFogQuality()
	if WG.fog and WG.fog.SetQuality then
		WG.fog.SetQuality(tonumber(options.fogquality.value) or 2)
	end
end

-- auto-quality hysteresis (real-time seconds, evaluated once a second).
-- Declared before the options table: the OnChange closures below close over them.
local AUTO_FPS_DROP    = 45  -- below this for AUTO_DROP_TIME, step quality down
local AUTO_FPS_RECOVER = 60  -- above this for AUTO_RECOVER_TIME, step quality up
local AUTO_DROP_TIME    = 3
local AUTO_RECOVER_TIME = 20
local AUTO_MIN_QUALITY  = 1 -- never auto-disable fog entirely
local autoMaxQ = nil        -- the user's preferred quality while auto is on (so auto-stepping
                            -- down never lowers the ceiling it can recover to)

options = {
	daynight = {
		name  = 'Day/night cycle',
		desc  = 'When off, the sun freezes where the match seeded it and the lighting stays at that time of day',
		type  = 'bool',
		value = true,
	},
	rain = {
		name  = 'Rain & storms',
		desc  = 'When off, no rain falls and wet ground dries out; the rest of a storm still comes',
		type  = 'bool',
		value = true,
	},
	heat = {
		name  = 'Heat waves',
		desc  = 'When off, dry spells never bleach the scene or shimmer',
		type  = 'bool',
		value = true,
	},
	wartint = {
		name  = 'War-weariness tint',
		desc  = 'When off, heavy fighting no longer darkens and reddens the scene',
		type  = 'bool',
		value = true,
	},
	lightning = {
		name  = 'Lightning flashes',
		desc  = 'When off, large explosions no longer flash-light the scene',
		type  = 'bool',
		value = true,
	},
	fog = {
		name  = 'Volumetric fog',
		desc  = 'Master switch for the GFX Fog widget (battle smoke included). Needs GFX Fog to be loaded',
		type  = 'bool',
		value = true,
		OnChange = function(self)
			-- quality 0 skips the fog widget's DrawWorld entirely, volumes included
			if WG.fog and WG.fog.SetQuality then
				if self.value then
					ApplyFogQuality()
				else
					WG.fog.SetQuality(0)
				end
			end
		end,
	},
	fogamount = {
		name  = 'Fog amount',
		desc  = 'Overall fog density multiplier',
		type  = 'number',
		value = 1,
		min   = 0,
		max   = 3,
		step  = 0.1,
		OnChange = ApplyFogAmount,
	},
	fogquality = {
		name  = 'Fog quality',
		desc  = '0 = off, 1 = low (no light shafts), 2 = medium, 3 = high. Higher costs more GPU',
		type  = 'list',
		value = '2',
		items = {
			{ key = '0', name = 'Off' },
			{ key = '1', name = 'Low'  },
			{ key = '2', name = 'Medium' },
			{ key = '3', name = 'High' },
		},
		OnChange = function(self)
			-- keep the auto ceiling at the user's latest choice
			if options.fogauto and options.fogauto.value then
				autoMaxQ = math.max(AUTO_MIN_QUALITY, math.min(3, math.floor(tonumber(self.value) or 2)))
			end
			if self.value ~= '0' and options.fog.value == false then
				return -- the master switch holds the fog off
			end
			ApplyFogQuality()
		end,
	},
	fogauto = {
		name  = 'Auto fog quality',
		desc  = 'Drops fog quality while the frame rate sags and climbs back when there is headroom, never below Low and never above the quality set here',
		type  = 'bool',
		value = false,
		OnChange = function(self)
			if self.value then
				autoMaxQ = math.max(AUTO_MIN_QUALITY, math.min(3, math.floor(tonumber(options.fogquality.value) or 2)))
			end
		end,
	},
}

-- Blend targets: what each channel is pulled toward at full night / full war / full rain / full heat.
-- NOTE: fog has no 'war' entry on purpose. War intensity is accumulated from
-- LOS-limited widget callins, so it differs per player; keeping it out of the
-- fog channel is what lets fog stay identical for everyone.
local TARGETS = {
	diffuse  = { night = {0.035, 0.035, 0.07}, war = {0.23, 0.07, 0.035}, rain = {0.5, 0.5, 0.5}, heat = {1.00, 0.95, 0.80} },
	specular = { night = {0.12,  0.12,  0.20}, war = {0,    0,    0    },                          heat = {0.90, 0.85, 0.70} }, -- rain handled by wetness below
	fog      = { night = {0.03,  0.06,  0.20},                             rain = {0.5, 0.5, 0.5}, heat = {0.75, 0.65, 0.50} },
	sun      = { night = {0.60,  0.95,  0.10}, war = {1,    0.95, 0.60 }, rain = {0.5, 0.5, 0.5}, heat = {1.00, 0.98, 0.85} },
	sky      = { night = {0.03,  0.06,  0.20}, war = {0.20, 0.06, 0.03 }, rain = {0.5, 0.5, 0.5}, heat = {0.85, 0.80, 0.65} },
	cloud    = { night = {0,     0,     0   }, war = {0,    0,    0    }, rain = {0.5, 0.5, 0.5}, heat = {1.00, 0.95, 0.85} },
}

--------------------------------------------------------------------------------
-- Speedups
--------------------------------------------------------------------------------

local spSetSunLighting  = Spring.SetSunLighting
local spSetAtmosphere   = Spring.SetAtmosphere
local spSetSunDirection = Spring.SetSunDirection
local spGetPlayerRoster = Spring.GetPlayerRoster
local spGetGameFrame    = Spring.GetGameFrame
local spGetGameRulesParam = Spring.GetGameRulesParam
local glGetSun          = gl.GetSun
local glGetAtmosphere   = gl.GetAtmosphere
local mathSin, mathCos  = math.sin, math.cos
local mathSqrt, mathExp = math.sqrt, math.exp
local mathMax           = math.max
local mathMin           = math.min
local mathFloor         = math.floor
local spEcho            = Spring.Echo

-- Sub-simframe interpolation, so the sun still moves smoothly between frames.
-- Guarded because it is the one callout here that is not universally present.
local spGetFrameTimeOffset = Spring.GetFrameTimeOffset or function() return 0 end

local GAME_SPEED = Game.gameSpeed or 30

--------------------------------------------------------------------------------
-- State (all local: the original leaked ~30 globals, including n, r, b, t, p, w)
--------------------------------------------------------------------------------

local base       = nil   -- scene lighting captured at init, restored on shutdown
local baseSunDir = nil

local sunSeed    = 0     -- day/night phase offset for this match (from the shared seed)
local seedA, seedB = 0, 0 -- the match's seed split in two, for Rand
local mapWeather         -- this map's whitelist: type name -> weight
local dustColor  = DEFAULT_DUST
local dustShade  = DEFAULT_DUST -- the same, darker: the thick of the cloud, against which the blown grains show
local mapHaze    = 1
local forced     = nil   -- type picked with /luaui weather
local sky        = {}    -- strength of each channel now
local windX, windZ = 1, 0
local seeded     = false
local lastGameTime = nil -- previous frame's game time, for the wetness/war integrators
local lastSunTime  = nil -- holds the sun phase while the day/night option is off

local damageHeat = 1     -- accumulated, decaying damage total ('b' in the original)
local warRamp    = 1     -- smoothed value chasing damageHeat ('r' in the original)
local wetness    = 0     -- ground wetness: soaks in while raining, dries out slowly
local baseSpecExp = 16
local specExpSupported = false
local mapK       = 1
local flashAge   = nil   -- nil = no active flash
local flashPeak  = 0

-- auto fog quality (see options.fogauto); AUTO_* constants and autoMaxQ are
-- declared above, next to the options table
local autoTimer    = 0   -- real-time accumulator, evaluated once per second
local autoLowSecs  = 0
local autoHighSecs = 0
local fogForwarded = false -- GFX Fog loads after this widget; forward options once it appears

-- Runs once per real second. Hysteresis on both ends so quality does not
-- oscillate: it drops a level after a sustained sag and climbs back after a
-- sustained recovery, between AUTO_MIN_QUALITY and the quality option.
local function AutoFogQuality(dt)
	local fog = WG.fog
	if not (fog and fog.GetQuality and fog.SetQuality) then
		return
	end
	autoTimer = autoTimer + dt
	if autoTimer < 1 then
		return
	end
	autoTimer = autoTimer - 1

	local curQ = fog.GetQuality() or 2
	local maxQ = autoMaxQ or mathMax(AUTO_MIN_QUALITY, mathMin(3, mathFloor(tonumber(options.fogquality.value) or 2)))
	if curQ < AUTO_MIN_QUALITY or curQ > maxQ then
		return -- user has it outside the auto range; hands off
	end

	local fps = Spring.GetFPS()
	if fps < AUTO_FPS_DROP then
		autoLowSecs, autoHighSecs = autoLowSecs + 1, 0
		if autoLowSecs >= AUTO_DROP_TIME and curQ > AUTO_MIN_QUALITY then
			fog.SetQuality(curQ - 1)
			options.fogquality.value = tostring(curQ - 1) -- keep the menu in sync
			autoLowSecs = 0
		end
	elseif fps > AUTO_FPS_RECOVER then
		autoLowSecs, autoHighSecs = 0, autoHighSecs + 1
		if autoHighSecs >= AUTO_RECOVER_TIME and curQ < maxQ then
			fog.SetQuality(curQ + 1)
			options.fogquality.value = tostring(curQ + 1)
			autoHighSecs = 0
		end
	else
		autoLowSecs, autoHighSecs = 0, 0
	end
end

-- Per-frame blend weights, shared with blend() below (avoids per-frame closures)
local kBase, kNight, kWar, kRain, kHeat = 1, 0, 0, 0, 0
-- Separate war-free weights for the fog channel (see TARGETS note above)
local fBase, fNight, fRain, fHeat = 1, 0, 0, 0

-- Reused parameter tables: the original allocated ~12 tables per draw frame
local sunLighting = {
	groundAmbientColor  = {0, 0, 0},
	groundDiffuseColor  = {0, 0, 0},
	groundSpecularColor = {0, 0, 0},
	unitAmbientColor    = {0, 0, 0},
	unitDiffuseColor    = {0, 0, 0},
	unitSpecularColor   = {0, 0, 0},
}
local atmosphere = {
	fogStart   = 0,
	fogEnd     = FOG_END,
	fogColor   = {0, 0, 0, 0},
	sunColor   = {0, 0, 0},
	skyColor   = {0, 0, 0},
	cloudColor = {0, 0, 0},
}

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

local function CaptureScene()
	local b = {
		diffuse = {}, ambient = {}, specular = {},
		fog = {}, sun = {}, sky = {}, cloud = {},
	}
	b.diffuse[1],  b.diffuse[2],  b.diffuse[3]  = glGetSun("diffuse")
	b.ambient[1],  b.ambient[2],  b.ambient[3]  = glGetSun("ambient")
	b.specular[1], b.specular[2], b.specular[3] = glGetSun("specular")
	b.fogStart = glGetAtmosphere("fogStart")
	b.fogEnd   = glGetAtmosphere("fogEnd")
	b.fog[1],   b.fog[2],   b.fog[3]   = glGetAtmosphere("fogColor")
	b.sun[1],   b.sun[2],   b.sun[3]   = glGetAtmosphere("sunColor")
	b.sky[1],   b.sky[2],   b.sky[3]   = glGetAtmosphere("skyColor")
	b.cloud[1], b.cloud[2], b.cloud[3] = glGetAtmosphere("cloudColor")
	return b
end

-- Time of day and storm phase are pure functions of (shared seed, game frame).
-- Nothing is accumulated across frames, so a client that hitched during load,
-- paused, rejoined, or is watching a replay lands in exactly the same phase as
-- everyone else. The seed comes, in order, from:
--   1. the weather_seed game rules param (gadget, if the game ships it)
--   2. Game.gameID, hashed the same way the gadget would (Zero-K exposes it
--      unsynced; ZK's camera_recorder widget relies on it). It may be empty
--      for a while after a fresh game start, so it is polled.
-- If neither is available the offsets stay at 0, which still matches across
-- clients, it just gives every match the same opening sky.
local TWO_PI = 2 * math.pi
local SEED_MOD = 16777216 -- 2^24, same modulus as the gadget's hash

-- djb2 over the gameID hex string, kept in plain arithmetic like the gadget
local function HashGameID(s)
	local h = 5381
	for i = 1, #s do
		h = (h * 33 + s:byte(i)) % SEED_MOD
	end
	return h
end

-- camera_recorder's notes: on a fresh game start Game.gameID can be an empty
-- (or all-zero) string until a LuaUI reload; only accept a real one.
local function UsableGameID()
	local id = Game.gameID
	if id and #id > 0 and id:match("[^0A]") then
		return id
	end
end

local function ApplySeed(seed)
	-- combined period of the 1/15 and 1/16 sun oscillators is 2*pi*240
	sunSeed  = (seed * 7.137) % (TWO_PI * 240)
	seedA, seedB = seed % 4093, mathFloor(seed / 4093) % 4093
	seeded   = true
	if DEBUG then
		spEcho(string.format("[Weather] seed %d -> sun %.2f", seed, sunSeed))
	end
end

-- 0..1 from the match's seed and two whole numbers, the same on every client. Lua numbers here are
-- floats, exact only up to 2^24, so everything stays below 4093 * 4093.
local function Rand(k, n)
	local h = (seedA + k) % 4093
	h = (h * h + 17 * n + seedB) % 4093
	h = (h * 3001 + 1223) % 4093
	h = (h * h + seedA) % 4093
	return ((h * 2089 + n) % 4093) / 4093
end

-- The type of spell k: a draw from the whitelist, drawn again once if the last spell was the same
local function DrawSpell(k, n)
	local total = mapWeather.clear
	for i = 1, #TYPES do total = total + (mapWeather[TYPES[i].name] or 0) end
	local pick = Rand(k, n) * total
	for i = 1, #TYPES do
		pick = pick - (mapWeather[TYPES[i].name] or 0)
		if pick < 0 then return TYPES[i] end
	end
end

local function Spell(k)
	local spell = DrawSpell(k, 1)
	if spell and spell == DrawSpell(k - 1, 1) then spell = DrawSpell(k, 2) end
	return spell
end

-- Fills sky with what the weather is at this game time
local function UpdateSky(gameTime)
	local spell, power = forced, 1
	if not spell then
		local t = gameTime / SPELL_TIME + Rand(0, 3)
		local k = mathFloor(t)
		local into = (t - k) * SPELL_TIME
		spell = Spell(k + 1)
		local e = mathMin(1, into / FRONT_TIME, (SPELL_TIME - into) / FRONT_TIME)
		power = e * e * (3 - 2 * e) * (SPELL_MIN + (1 - SPELL_MIN) * Rand(k + 1, 4))
	end
	for i = 1, #CHANNELS do
		local c = CHANNELS[i]
		sky[c] = (spell and spell[c] or 0) * power
	end
	return spell
end

-- Reads the map's whitelist from its beacon profile
local function LoadMapWeather()
	local path = "maps/flagConfig/" .. Game.mapName .. "_profile.lua"
	local temps
	if VFS.FileExists(path) then
		local _
		_, temps = VFS.Include(path)
	end
	temps = temps or {}
	dustColor = temps.dustcolor or DEFAULT_DUST
	local grey = (dustColor[1] + dustColor[2] + dustColor[3]) / 3 * 0.25
	dustShade = { dustColor[1] * 0.6 + grey, dustColor[2] * 0.6 + grey, dustColor[3] * 0.6 + grey }
	mapHaze = temps.haze or 1
	mapWeather = { clear = 1 }
	local known = { clear = true }
	for i = 1, #TYPES do known[TYPES[i].name] = true end
	for name, weight in pairs(temps.weather or DEFAULT_WEATHER) do
		if known[name] then
			mapWeather[name] = weight == true and 1 or tonumber(weight) or 0
		else
			spEcho("[Weather] " .. path .. ": there is no weather type called " .. tostring(name))
		end
	end
end

local function GameTime()
	return (spGetGameFrame() + (spGetFrameTimeOffset() or 0)) / GAME_SPEED * WEATHER_TIME_SCALE
end

local function RecalcMapK()
	local roster = spGetPlayerRoster(2)
	local count = 0
	if roster then
		for i = 1, #roster do
			if roster[i][5] == false then -- index 5 = spectator flag
				count = count + 1
			end
		end
	end
	if count < 1 then count = 1 end
	mapK = (Game.mapSizeX * Game.mapSizeZ / WAR_K_DIVISOR) * count
end

-- Pulls the finished lighting toward the look of dust, snow, ash and thunderclouds. The veil it
-- publishes is the colour GFX Fog gives the fog and the haze.
local function Pull(c, r, g, b, w, back)
	c[1] = c[1] + (r - c[1]) * w + back
	c[2] = c[2] + (g - c[2]) * w + back
	c[3] = c[3] + (b - c[3]) * w + back
end
local function StormLook(p, flash, wg)
	local day = 1 - 0.75 * p
	local vr, vg, vb, vw = 0, 0, 0, 0
	for name, look in pairs(STORM_LOOK) do
		local amount = sky[name] or 0
		if amount > 0 then
			local w, l, s = amount * look.strength, look.light, look.sky or dustShade
			local back = flash * w -- lightning still lights the scene through it
			Pull(sunLighting.groundDiffuseColor, l[1] * day, l[2] * day, l[3] * day, w, back)
			Pull(sunLighting.unitDiffuseColor, l[1] * day, l[2] * day, l[3] * day, w, back)
			Pull(atmosphere.fogColor, s[1] * day, s[2] * day, s[3] * day, w, back)
			Pull(atmosphere.skyColor, s[1] * day, s[2] * day, s[3] * day, w, 0)
			Pull(atmosphere.cloudColor, s[1] * day, s[2] * day, s[3] * day, w, back)
			Pull(atmosphere.sunColor, s[1] * day, s[2] * day, s[3] * day, w, back)
			vr, vg, vb, vw = vr + s[1] * amount, vg + s[2] * amount, vb + s[3] * amount, vw + amount
		end
	end
	wg.veil = mathMin(1, vw)
	if vw > 0 then
		wg.veilR, wg.veilG, wg.veilB = vr / vw, vg / vw, vb / vw
	end
end

local function blend(baseC, targets, i)
	return baseC[i] * kBase
			+ targets.night[i] * kNight
			+ targets.war[i]   * kWar
			+ targets.rain[i]  * kRain
			+ targets.heat[i]  * kHeat
end

-- War-free variant, used only for fog so that fog density and color are
-- identical on every client
local function blendFog(baseC, targets, i)
	return baseC[i] * fBase
			+ targets.night[i] * fNight
			+ targets.rain[i]  * fRain
			+ targets.heat[i]  * fHeat
end

--------------------------------------------------------------------------------
-- Callins
--------------------------------------------------------------------------------

function widget:Initialize()
	base = CaptureScene()
	baseSunDir = { glGetSun() }
	RecalcMapK()
	WG.weather = WG.weather or {}
	LoadMapWeather()
	-- for weather_seed.lua, which draws the bolts of a lightning storm
	widgetHandler:RegisterGlobal("WeatherBolts", function() return sky.bolts or 0 end)
	widgetHandler:RegisterGlobal("WeatherFlash", function(strength)
		flashPeak, flashAge = strength, 0
	end)

	-- the auto ceiling starts at the user's saved quality choice
	if options.fogauto.value then
		autoMaxQ = mathMax(AUTO_MIN_QUALITY, mathMin(3, mathFloor(tonumber(options.fogquality.value) or 2)))
	end

	local seed = spGetGameRulesParam(SEED_PARAM)
	if not seed then
		local gameID = UsableGameID()
		if gameID then
			seed = HashGameID(gameID)
		end
	end
	if seed then
		ApplySeed(seed)
	end

	-- Wet sheen also raises the specular exponent (gloss tightness), but probe
	-- whether this engine build accepts the keys, since SetSunLighting errors
	-- on unknown ones
	local okGet, exp = pcall(glGetSun, "specularExponent")
	baseSpecExp = (okGet and type(exp) == "number" and exp) or 16
	specExpSupported = pcall(spSetSunLighting, {
		groundSpecularExponent = baseSpecExp,
		modelSpecularExponent  = baseSpecExp,
	})
	if not specExpSupported then
		spEcho("[Weather] specular exponent keys unsupported on this engine; wet gloss will use specular color only")
	end
end

-- The original defined a stray global GameStart() that the engine never called.
function widget:GameStart()
	RecalcMapK()
end

-- /luaui weather <type>: holds one type of weather, on this screen only
function widget:TextCommand(command)
	local name = command:match("^weather%s*(%a*)$")
	if not name then return end
	forced = nil
	local names = {}
	for i = 1, #TYPES do
		names[i] = TYPES[i].name
		if names[i] == name then forced = TYPES[i] end
	end
	if name == "clear" then forced = {} end
	if forced then
		spEcho("[Weather] holding " .. name .. "; /luaui weather auto goes back to the schedule")
	else
		spEcho("[Weather] following the schedule. Types: clear, " .. table.concat(names, ", "))
	end
	return true
end

function widget:PlayerChanged()
	RecalcMapK()
end

-- The original had this commented out, which left the war-weariness factor
-- permanently at ~0. Restored, with the damage cap the author had sketched.
-- Still deliberately client-local: this only fires for units this player can
-- see, so the war tint is a personal view of the battle, not a shared one.
function widget:UnitDamaged(unitID, unitDefID, unitTeam, damage)
	if damage > 0 then
		if damage > DAMAGE_CAP then damage = DAMAGE_CAP end
		damageHeat = damageHeat + damage
	end
end

function widget:UnitDestroyed(unitID, unitDefID)
	local ud = UnitDefs[unitDefID]
	local explosion = ud and ud.deathExplosion
	if not explosion then return end

	local named = WeaponDefNames[explosion]
	if not named then return end
	local wd = WeaponDefs[named.id] -- resolve to the real def; the name proxy is limited
	if not wd then return end

	local peak = (wd.damageAreaOfEffect or 0) / FLASH_SCALE

	-- Only (re)trigger if brighter than whatever flash is already fading
	local current = 0
	if flashAge then
		current = (flashPeak / (flashAge * 30 + 1)) * 0.5
	end
	if peak * 0.5 > current and peak * 0.5 >= MIN_FLASH then
		flashPeak = peak
		flashAge = 0 -- the original set lightning = false here, so flashes never fired
	end
end

-- LuaJIT caps a function at 60 upvalues and Update sits near that ceiling, so
-- its peripheral work lives in helpers like this one.

-- Picks up the shared seed as soon as it becomes available: the gadget's rules
-- param, else Game.gameID once the engine fills it in (it can lag a fresh game
-- start, so keep polling). The phase snap happens at frame 0 with the pregame
-- overlay up, so it is not visible.
local function PollSeed()
	if seeded then
		return
	end
	local seed = spGetGameRulesParam(SEED_PARAM)
	if not seed then
		local gameID = UsableGameID()
		if gameID then
			seed = HashGameID(gameID)
		end
	end
	if seed then
		ApplySeed(seed)
	end
end

-- One-shot option forwarding to GFX Fog, plus the auto-quality tick.
local function FogController(dt)
	if not fogForwarded and WG.fog then
		fogForwarded = true
		ApplyFogAmount()
		if options.fog.value then
			ApplyFogQuality()
		else
			WG.fog.SetQuality(0)
		end
	end

	if options.fogauto.value then
		AutoFogQuality(dt)
	end
end

-- Wet ground: soaks toward the current rain level while raining, then dries
-- out slowly, so the ground keeps its wet sheen after a storm passes. A heat
-- wave bakes it dry faster.
local function UpdateWetness(rain, dts, heatRaw)
	if rain > wetness then
		wetness = wetness + (rain - wetness) * mathMin(1, dts / SOAK_TIME)
	else
		local dryTime = DRY_TIME + (HEAT_DRY_TIME - DRY_TIME) * heatRaw
		wetness = mathMax(rain, wetness - dts / dryTime)
	end
end

local function UpdateFlash(dt)
	local flash = 0
	if not options.lightning.value then
		flashAge = nil
	elseif flashAge then
		flashAge = flashAge + dt
		if flashAge >= FLASH_DURATION then
			flashAge = nil
		else
			flash = (flashPeak / (flashAge * 30 + 1)) * 0.5
			if flash > 1 then flash = 1 end
			if flash < MIN_FLASH then flash = 0 end
		end
	end
	return flash
end

-- Blend weights and the sun/atmosphere write, driven by the values Update
-- computed. Weights are file-scope locals shared with blend()/blendFog().
local function ApplyScene(p, w, rain, heat, wetness, flash)
	-- heat already carries its own daytime factor and cannot coexist with rain,
	-- so it only needs the war split; everything else yields to it by (1-heat)
	local cool = 1 - heat
	kBase  = (1 - p) * (1 - w) * (1 - rain) * cool
	kNight = p    * (1 - w) * (1 - rain) * cool
	kWar   = w    * (1 - p) * (1 - rain) * cool
	kRain  = rain * (1 - p) * (1 - w) * cool
	kHeat  = heat * (1 - w)

	-- Fog weights omit war entirely, so fog depends only on the shared
	-- night/rain cycle. Dropping the war term from the weights (not just from
	-- the targets) matters: leaving it in would still shrink the base and night
	-- contributions per player.
	fBase  = (1 - p) * (1 - rain) * cool
	fNight = p * (1 - rain) * cool
	fRain  = rain * (1 - p) * cool
	fHeat  = heat

	local dr = blend(base.diffuse, TARGETS.diffuse, 1)
	local dg = blend(base.diffuse, TARGETS.diffuse, 2)
	local db = blend(base.diffuse, TARGETS.diffuse, 3)

	-- Minimum brightness floor. The original's ambient floor scaled by the
	-- *diffuse* sum (copy-paste bug); ambient is passed through untouched here,
	-- matching the "use this if it gets too dark" line the author settled on.
	local sum = dr + dg + db
	if sum > 0 and sum < DIFFUSE_FLOOR then
		local f = DIFFUSE_FLOOR / sum
		dr, dg, db = dr * f, dg * f, db * f
	end
	dr, dg, db = dr + flash, dg + flash, db + flash

	-- Specular: night/war blend as before (matching the original's structure,
	-- whose specular base term never carried a rain factor), then lerp toward
	-- the wet sheen by ground wetness
	local kNW = (1 - p) * (1 - w)
	local ts = TARGETS.specular
	local sr = base.specular[1] * kNW + ts.night[1] * p * (1 - w) + ts.war[1] * w * (1 - p)
	local sg = base.specular[2] * kNW + ts.night[2] * p * (1 - w) + ts.war[2] * w * (1 - p)
	local sb = base.specular[3] * kNW + ts.night[3] * p * (1 - w) + ts.war[3] * w * (1 - p)
	-- heat glare: bright, broad specular (wetness is ~0 whenever heat is up)
	sr = sr + (ts.heat[1] - sr) * heat
	sg = sg + (ts.heat[2] - sg) * heat
	sb = sb + (ts.heat[3] - sb) * heat
	sr = sr + (WET_SPEC_RGB[1] - sr) * wetness
	sg = sg + (WET_SPEC_RGB[2] - sg) * wetness
	sb = sb + (WET_SPEC_RGB[3] - sb) * wetness

	if specExpSupported then
		local specExp = baseSpecExp + (WET_EXPONENT - baseSpecExp) * wetness
		specExp = specExp + (HEAT_SPEC_EXP - specExp) * heat -- wide harsh glare in a heat wave
		sunLighting.groundSpecularExponent = specExp
		sunLighting.modelSpecularExponent  = specExp
	end

	local ar = base.ambient[1] + flash
	local ag = base.ambient[2] + flash
	local ab = base.ambient[3] + flash

	local sl = sunLighting
	sl.groundAmbientColor[1],  sl.groundAmbientColor[2],  sl.groundAmbientColor[3]  = ar, ag, ab
	sl.unitAmbientColor[1],    sl.unitAmbientColor[2],    sl.unitAmbientColor[3]    = ar, ag, ab
	sl.groundDiffuseColor[1],  sl.groundDiffuseColor[2],  sl.groundDiffuseColor[3]  = dr, dg, db
	sl.unitDiffuseColor[1],    sl.unitDiffuseColor[2],    sl.unitDiffuseColor[3]    = dr, dg, db
	sl.groundSpecularColor[1], sl.groundSpecularColor[2], sl.groundSpecularColor[3] = sr, sg, sb
	sl.unitSpecularColor[1],   sl.unitSpecularColor[2],   sl.unitSpecularColor[3]   = sr, sg, sb
	local at = atmosphere
	-- Fog density is rain plus a thin heat haze (was max(rain, war)); both are
	-- seed-derived so it matches for every player. Lightning still brightens
	-- the fog color briefly, which is a five-second client-local transient by
	-- design.
	at.fogStart      = 1 - rain - HEAT_FOG_MAX * heat
	at.fogColor[1]   = blendFog(base.fog, TARGETS.fog, 1) + flash
	at.fogColor[2]   = blendFog(base.fog, TARGETS.fog, 2) + flash
	at.fogColor[3]   = blendFog(base.fog, TARGETS.fog, 3) + flash
	at.sunColor[1]   = blend(base.sun, TARGETS.sun, 1) + flash
	at.sunColor[2]   = blend(base.sun, TARGETS.sun, 2) + flash
	at.sunColor[3]   = blend(base.sun, TARGETS.sun, 3) + flash
	at.skyColor[1]   = blend(base.sky, TARGETS.sky, 1)
	at.skyColor[2]   = blend(base.sky, TARGETS.sky, 2)
	at.skyColor[3]   = blend(base.sky, TARGETS.sky, 3)
	at.cloudColor[1] = blend(base.cloud, TARGETS.cloud, 1) + flash
	at.cloudColor[2] = blend(base.cloud, TARGETS.cloud, 2) + flash
	at.cloudColor[3] = blend(base.cloud, TARGETS.cloud, 3) + flash
	local wg = WG.weather
	StormLook(p, flash, wg)
	spSetSunLighting(sl)
	spSetAtmosphere(at)

	-- Publish state for the fog/rain effect widgets. They previously divined
	-- this by reading gl.GetAtmosphere back and re-deriving war level from
	-- their own duplicated damage accumulators.
	if wg then
		wg.night    = p
		wg.war      = w
		wg.rain     = rain
		wg.heat     = heat
		wg.wetness  = wetness
		wg.flash    = flash
		wg.fogStart = at.fogStart
		wg.fogR, wg.fogG, wg.fogB = at.fogColor[1], at.fogColor[2], at.fogColor[3]
		wg.snow, wg.dust, wg.ash, wg.wind = sky.snow, sky.dust, sky.ash, sky.wind
		wg.fog      = sky.fog                          -- ground fog on top of the standing mist
		wg.mist     = (mapWeather.fog or 0) > 0 and 1 - sky.clears or 0 -- standing mist, on maps that have it
		wg.cover    = sky.cover                        -- how much further the fog banks spread
		wg.haze     = mapHaze * (1 + sky.haze)
		wg.dustColor = dustColor
		wg.windColor = sky.snow <= 0 and (sky.dust > 0 or (mapWeather.dust or 0) > 0) and dustColor or MIST_COLOR
		wg.windX, wg.windZ = windX, windZ
	end
end

-- One wind direction per match. The big fog banks move with it by game time, not by time spent
-- watching, so they lie over the same ground for every player.
local function UpdateWind(gameTime)
	local a = Rand(0, 5) * TWO_PI
	windX, windZ = mathCos(a), mathSin(a)
	local wg = WG.weather
	wg.bankX = Rand(0, 6) * 16000 - windX * BANK_DRIFT * gameTime
	wg.bankZ = Rand(0, 7) * 16000 - windZ * BANK_DRIFT * gameTime
end

function widget:Update(dt)
	if not base then return end

	FogController(dt)

	PollSeed()

	-- Game-time base. dts is elapsed *game* seconds since the last Update, so
	-- the integrators below pause with the sim and scale with game speed,
	-- exactly like the rain cycle they follow.
	local gameTime = GameTime()
	local dts = 0
	if lastGameTime then
		dts = gameTime - lastGameTime
		if dts < 0 then dts = 0 end -- guard against a rewind (replay seek)
	end
	lastGameTime = gameTime

	local sunTime
	if options.daynight.value then
		sunTime = sunSeed + gameTime * DAY_CYCLE_SPEED
		lastSunTime = sunTime
	else
		sunTime = lastSunTime or (sunSeed + gameTime * DAY_CYCLE_SPEED)
	end

	-- Sun direction / night factor ------------------------------------------
	local sy = 1 + mathSin(sunTime / 16)
	spSetSunDirection(mathCos(sunTime / 15), sy, mathSin(sunTime / 15))
	-- x^2 + z^2 == 1, so |dir| = sqrt(1 + sy^2); no need to read the sun back
	local normY = sy / mathSqrt(1 + sy * sy)
	if normY < 0 then normY = 0 end
	local p = 1 - normY -- 0 = noon, 1 = midnight
	if p > 1 then p = 1 end

	-- War weariness -----------------------------------------------------------
	damageHeat = damageHeat * (WAR_DECAY ^ (dts * GAME_SPEED))
	warRamp = warRamp + WAR_RAMP_RATE * dts
	if warRamp > damageHeat then warRamp = damageHeat end
	local w = 1 - mathExp(-warRamp / mapK)
	if w > 1 then w = 1 end
	if not options.wartint.value then w = 0 end

	-- The weather: a pure function of the match's seed and the game time, like the sun
	UpdateSky(gameTime)
	UpdateWind(gameTime)
	local rain = options.rain.value and sky.rain or 0

	-- Heat waves only come by day. The (1-p)^2 term fades them in through the
	-- morning and out toward evening. Wet-ground gating is applied after the
	-- wetness update below.
	local heatRaw = sky.heat * (1 - p) * (1 - p)
	if not options.heat.value then heatRaw = 0 end

	-- Ground wetness: soaks toward the current rain level while raining, then
	-- dries out slowly (see UpdateWetness above).
	UpdateWetness(rain, dts, heatRaw)

	-- Final heat: no heat haze off freshly soaked ground
	local heat = heatRaw * (1 - wetness)

	-- Lightning flash (real time, so it still fades while paused; also
	-- client-local, since it is triggered from LOS-limited UnitDestroyed)
	local flash = UpdateFlash(dt)

	ApplyScene(p, w, rain, heat, wetness, flash)
end

-- Lightning flash state machine: returns the current flash brightness.
-- Real time, so it still fades while paused; client-local by design.

function widget:Shutdown()
	widgetHandler:DeregisterGlobal("WeatherBolts")
	widgetHandler:DeregisterGlobal("WeatherFlash")
	if not base then return end
	spSetSunLighting({
		                 groundAmbientColor  = base.ambient,
		                 groundDiffuseColor  = base.diffuse,
		                 groundSpecularColor = base.specular,
		                 unitAmbientColor    = base.ambient,
		                 unitDiffuseColor    = base.diffuse,
		                 unitSpecularColor   = base.specular,
	                 })
	spSetAtmosphere({
		                fogStart   = base.fogStart,
		                fogEnd     = base.fogEnd,
		                fogColor   = base.fog,
		                sunColor   = base.sun,
		                skyColor   = base.sky,
		                cloudColor = base.cloud,
	                })
	-- The original never restored the sun direction it had been animating
	if baseSunDir and baseSunDir[1] then
		spSetSunDirection(baseSunDir[1], baseSunDir[2], baseSunDir[3])
	end
	if specExpSupported then
		pcall(spSetSunLighting, {
			groundSpecularExponent = baseSpecExp,
			modelSpecularExponent  = baseSpecExp,
		})
	end
	WG.weather = nil
end
