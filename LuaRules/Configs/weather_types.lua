--------------------------------------------------------------------------------
-- The types of weather, and which one it is when. Shared by the Weather widget (how it looks) and
-- weather_seed.lua (the bolts and meteors, which do damage), so that both have the same storm at the
-- same moment: it is a pure function of the match's seed, the map's whitelist and the game time.
--------------------------------------------------------------------------------

local Weather = {
	TIME_SCALE   = 1,                -- speeds up the sun and the weather for testing; set 5 to fast-forward
	FORCED_PARAM = "weather_forced", -- game rules param: the type held with /weather, "" for none
}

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
-- To try a type out, with cheats on: /weather dust   (/weather auto goes back to the schedule)
local SPELL_TIME      = 210     -- seconds each spell lasts
local FRONT_TIME      = 35      -- seconds it takes to build up, and again to clear
local SPELL_MIN       = 0.55    -- weakest a spell can be (strongest: 1)
local DEFAULT_WEATHER = { rain = 1, fog = 1, wind = 0.5 }

-- What each type is made of, at full strength. rain, snow, dust, ash, wind and heat are drawn by GFX
-- Rain and GFX Heat Shimmer; bolts are strikes of lightning (weather_seed.lua); fog adds ground fog and
-- cover spreads the fog banks over more of the map; haze thickens the air everywhere; gloom darkens;
-- clears is the share of the standing mist that goes away meanwhile; meteors rain down and explode
-- (weather_seed.lua)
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
	{ name = "meteor",    meteors = 1.0, haze = 0.2, clears = 0.6 },
}
local CHANNELS = { "rain", "snow", "dust", "ash", "wind", "heat", "bolts", "gloom", "meteors", "fog", "cover", "haze", "clears" }

local mathFloor, mathMin = math.floor, math.min

local seedA, seedB = 0, 0 -- the match's seed split in two, for Rand
local whitelist = { clear = 1 } -- this map's: type name -> weight
local CLEAR = {}

function Weather.SetSeed(seed)
	seedA, seedB = seed % 4093, mathFloor(seed / 4093) % 4093
end

-- 0..1 from the match's seed and two whole numbers, the same on every client. Lua numbers here are
-- floats, exact only up to 2^24, so everything stays below 4093 * 4093.
function Weather.Rand(k, n)
	local h = (seedA + k) % 4093
	h = (h * h + 17 * n + seedB) % 4093
	h = (h * 3001 + 1223) % 4093
	h = (h * h + seedA) % 4093
	return ((h * 2089 + n) % 4093) / 4093
end

-- The type of spell k: a draw from the whitelist, drawn again once if the last spell was the same
local function DrawSpell(k, n)
	local total = whitelist.clear
	for i = 1, #TYPES do total = total + (whitelist[TYPES[i].name] or 0) end
	local pick = Weather.Rand(k, n) * total
	for i = 1, #TYPES do
		pick = pick - (whitelist[TYPES[i].name] or 0)
		if pick < 0 then return TYPES[i] end
	end
end

local function Spell(k)
	local spell = DrawSpell(k, 1)
	if spell and spell == DrawSpell(k - 1, 1) then spell = DrawSpell(k, 2) end
	return spell
end

-- The type of that name (clear is an empty one), or nil
function Weather.Type(name)
	if name == "clear" then return CLEAR end
	for i = 1, #TYPES do
		if TYPES[i].name == name then return TYPES[i] end
	end
end

function Weather.Names()
	local names = { "clear" }
	for i = 1, #TYPES do names[i + 1] = TYPES[i].name end
	return table.concat(names, ", ")
end

-- Fills sky with the strength of each channel at this game time
function Weather.Fill(sky, gameTime)
	local forced = Spring.GetGameRulesParam(Weather.FORCED_PARAM)
	local spell, power = forced and Weather.Type(forced), 1
	if not spell then
		local t = gameTime / SPELL_TIME + Weather.Rand(0, 3)
		local k = mathFloor(t)
		local into = (t - k) * SPELL_TIME
		spell = Spell(k + 1)
		local e = mathMin(1, into / FRONT_TIME, (SPELL_TIME - into) / FRONT_TIME)
		power = e * e * (3 - 2 * e) * (SPELL_MIN + (1 - SPELL_MIN) * Weather.Rand(k + 1, 4))
	end
	for i = 1, #CHANNELS do
		local c = CHANNELS[i]
		sky[c] = (spell and spell[c] or 0) * power
	end
end

-- Reads the map's whitelist from its beacon profile; returns it and the profile's whole temps table.
-- report: echo names that are no type of weather
function Weather.LoadMap(report)
	local path = "maps/flagConfig/" .. Game.mapName .. "_profile.lua"
	local temps
	if VFS.FileExists(path) then
		local _
		_, temps = VFS.Include(path)
	end
	temps = temps or {}
	whitelist = { clear = 1 }
	for name, weight in pairs(temps.weather or DEFAULT_WEATHER) do
		if Weather.Type(name) then
			whitelist[name] = weight == true and 1 or tonumber(weight) or 0
		elseif report then
			Spring.Echo("[Weather] " .. path .. ": there is no weather type called " .. tostring(name))
		end
	end
	return whitelist, temps
end

return Weather
