function gadget:GetInfo()
	return {
		name      = "Weather Seed",
		desc      = "Publishes a per-match weather seed so every client sees the same day/night, rain and fog; draws the bolts of lightning storms",
		author    = "Doo",
		date      = "2026-08-02",
		license   = "GNU GPL, v2 or later",
		layer     = 0,
		enabled   = true,
	}
end

--------------------------------------------------------------------------------
-- The synced part does nothing but hash the engine's per-match gameID
-- into a small integer and broadcast it as a game rules param. The Weather
-- widget derives its day/night and rain phase from that seed plus the current
-- game frame, so all clients (and spectators, rejoins, and replays) stay in
-- phase with zero further traffic.
--
-- War tint and lightning deliberately stay per-client: they are driven by
-- LOS-limited widget callins and are not published here.
--------------------------------------------------------------------------------

if not gadgetHandler:IsSyncedCode() then

--------------------------------------------------------------------------------
-- Lightning storms. The Weather widget says how strong the storm is; when and
-- where a bolt falls comes from the seed and the frame, so everyone sees the
-- same ones. They are only for show and hurt nothing. The bolt itself is
-- skylightning in LuaRules/Configs/fx_explosion_fxs.lua.
--------------------------------------------------------------------------------

local STRIKE_EVERY  = 40    -- frames between chances of a strike
local STRIKE_CHANCE = 0.22  -- of each, at full strength
local CLOUD_HEIGHT  = 2600  -- elmos above the ground a bolt starts from
local FLASH         = 1.1   -- how much it lights the whole scene
local SOUND_SPEED   = 1500  -- elmos per second the thunder travels
local THUNDER       = { "sounds/Weather/thunder1.wav", "sounds/Weather/thunder2.wav", "sounds/Weather/thunder3.wav" }

local thunder = {} -- claps still on their way: { frame, file, volume }

-- 0..1; every step stays below 2^24, where Lua's floats are exact
local function Rand(seed, k, n)
	local a, b = seed % 4093, math.floor(seed / 4093) % 4093
	local h = (a + k) % 4093
	h = (h * h + 17 * n + b) % 4093
	h = (h * 3001 + math.floor(k / 4093) % 4093) % 4093
	h = (h * h + a) % 4093
	return ((h * 2089 + n) % 4093) / 4093
end

local function Strike(seed, k, frame)
	local x, z = Rand(seed, k, 2) * Game.mapSizeX, Rand(seed, k, 3) * Game.mapSizeZ
	local y = math.max(0, Spring.GetGroundHeight(x, z))
	if GG.FXExplosions then
		GG.FXExplosions.Arc("skylightning", x, y, z, x + (Rand(seed, k, 4) - 0.5) * 1400, y + CLOUD_HEIGHT, z + (Rand(seed, k, 5) - 0.5) * 1400)
	end
	Script.LuaUI.WeatherFlash(FLASH * (0.6 + 0.4 * Rand(seed, k, 6)))
	local cx, cy, cz = Spring.GetCameraPosition()
	local dist = math.sqrt((cx - x) ^ 2 + (cy - y) ^ 2 + (cz - z) ^ 2)
	thunder[#thunder + 1] = { frame + math.floor(dist / SOUND_SPEED * 30), THUNDER[1 + math.floor(Rand(seed, k, 7) * #THUNDER)], 1 / (1 + dist / 4000) }
end

function gadget:GameFrame(frame)
	for i = #thunder, 1, -1 do
		if frame >= thunder[i][1] then
			Spring.PlaySoundFile(thunder[i][2], thunder[i][3], "sfx")
			table.remove(thunder, i)
		end
	end
	if frame % STRIKE_EVERY ~= 0 or not Script.LuaUI("WeatherBolts") then return end
	local power = Script.LuaUI.WeatherBolts() or 0
	local seed = Spring.GetGameRulesParam("weather_seed")
	if power <= 0.1 or not seed then return end
	local k = frame / STRIKE_EVERY
	if Rand(seed, k, 1) < STRIKE_CHANCE * power then Strike(seed, k, frame) end
end

return

end

local SEED_PARAM = "weather_seed"
local SEED_MOD   = 16777216 -- 2^24: stays exactly representable as a float rules param

local spSetGameRulesParam = Spring.SetGameRulesParam
local spGetGameRulesParam = Spring.GetGameRulesParam
local spGetPlayerList     = Spring.GetPlayerList
local spGetPlayerInfo     = Spring.GetPlayerInfo
local spGetGameFrame      = Spring.GetGameFrame

--------------------------------------------------------------------------------
-- djb2, kept in plain arithmetic: Lua 5.1 has no bitwise operators, and every
-- intermediate here stays well inside double precision.
--------------------------------------------------------------------------------

local function HashString(s)
	local h = 5381
	for i = 1, #s do
		h = (h * 33 + s:byte(i)) % SEED_MOD
	end
	return h
end

-- Used only if the GameID callin never arrives (e.g. /luarules reload
-- mid-match, which does not re-deliver it). Every term is identical on every
-- client, so the fallback seed is still shared - it just repeats if the same
-- lobby replays the same map.
local function FallbackSeed()
	local parts = { Game.mapName or "", Game.modShortName or "" }
	local players = spGetPlayerList() or {}
	for i = 1, #players do
		local name = spGetPlayerInfo(players[i], false)
		parts[#parts + 1] = tostring(name)
	end
	return HashString(table.concat(parts, "|"))
end

local function PublishSeed(seed)
	spSetGameRulesParam(SEED_PARAM, seed)
	Spring.Echo("[Weather Seed] published " .. tostring(seed))
end

--------------------------------------------------------------------------------
-- Callins
--------------------------------------------------------------------------------

-- Delivered once, early, as a 32-character hex string.
function gadget:GameID(gameID)
	if spGetGameRulesParam(SEED_PARAM) then
		return
	end
	PublishSeed(HashString(tostring(gameID)))
end

function gadget:Initialize()
	-- Covers a mid-match gadget reload, where GameID will not fire again.
	if spGetGameFrame() > 0 and not spGetGameRulesParam(SEED_PARAM) then
		PublishSeed(FallbackSeed())
	end
end

function gadget:GameStart()
	if not spGetGameRulesParam(SEED_PARAM) then
		PublishSeed(FallbackSeed())
	end
end
