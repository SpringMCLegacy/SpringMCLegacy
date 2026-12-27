function gadget:GetInfo()
	return {
		name      = "Weather Seed",
		desc      = "Publishes a per-match weather seed so every client sees the same day/night, rain and fog; runs /weather, lightning strikes and meteors",
		author    = "Doo",
		date      = "2026-08-02",
		license   = "GNU GPL, v2 or later",
		layer     = 0,
		enabled   = true,
	}
end

--------------------------------------------------------------------------------
-- The synced part hashes the engine's per-match gameID into a small integer and
-- broadcasts it as a game rules param. The Weather widget derives its day/night
-- and weather from that seed plus the current game frame, so all clients (and
-- spectators, rejoins, and replays) stay in phase with zero further traffic.
-- It works out the same weather here (LuaRules/Configs/weather_types.lua) for
-- what does damage: the bolts of lightning storms and the meteors. Both are
-- weapons in weapons/ACs.lua.
--
-- /weather <type>, with cheats on, holds one type of weather for everyone;
-- /weather auto goes back to the schedule. The widget passes the command on.
--
-- War tint and the flashes of big explosions deliberately stay per-client: they
-- are driven by LOS-limited widget callins and are not published here.
--------------------------------------------------------------------------------

if not gadgetHandler:IsSyncedCode() then

--------------------------------------------------------------------------------
-- What a bolt looks and sounds like. The bolt itself is skylightning in
-- LuaRules/Configs/fx_explosion_fxs.lua.
--------------------------------------------------------------------------------

local CLOUD_HEIGHT  = 2600  -- elmos above the ground a bolt starts from
local FLASH         = 1.1   -- how much it lights the whole scene
local SOUND_SPEED   = 1500  -- elmos per second the thunder travels
local THUNDER       = { "sounds/Weather/thunder1.wav", "sounds/Weather/thunder2.wav", "sounds/Weather/thunder3.wav" }

local thunder = {} -- claps still on their way: { frame, file, volume }

local function Bolt(_, x, y, z)
	if GG.FXExplosions then
		GG.FXExplosions.Arc("skylightning", x, y, z, x + (math.random() - 0.5) * 1400, y + CLOUD_HEIGHT, z + (math.random() - 0.5) * 1400)
	end
	if Script.LuaUI("WeatherFlash") then Script.LuaUI.WeatherFlash(FLASH * (0.6 + 0.4 * math.random())) end
	local cx, cy, cz = Spring.GetCameraPosition()
	local dist = math.sqrt((cx - x) ^ 2 + (cy - y) ^ 2 + (cz - z) ^ 2)
	thunder[#thunder + 1] = { Spring.GetGameFrame() + math.floor(dist / SOUND_SPEED * 30), THUNDER[math.random(#THUNDER)], 1 / (1 + dist / 4000) }
end

function gadget:GameFrame(frame)
	for i = #thunder, 1, -1 do
		if frame >= thunder[i][1] then
			Spring.PlaySoundFile(thunder[i][2], thunder[i][3], "sfx")
			table.remove(thunder, i)
		end
	end
end

function gadget:Initialize()
	gadgetHandler:AddSyncAction("weather_bolt", Bolt)
end

function gadget:Shutdown()
	gadgetHandler:RemoveSyncAction("weather_bolt")
end

return

end

--------------------------------------------------------------------------------
-- Storms that do damage
--------------------------------------------------------------------------------

local STRIKE_EVERY  = 40    -- frames between chances of a strike
local STRIKE_CHANCE = 0.22  -- of each, at full strength
local STRIKE_PULL   = 200   -- a bolt goes for the tallest unit this close to where it comes down

local METEOR_RATE   = 0.3   -- meteors a second on every 1000 x 1000 elmos, at full strength
local METEOR_MAX    = 40    -- a second, however big the map is
local METEOR_HEIGHT = 2600  -- elmos above the ground they start from
local METEOR_SPEED  = 50    -- elmos a frame
local METEOR_SLANT  = 0.55  -- elmos sideways for each one down
local METEOR_SPREAD = 0.12  -- how far each strays from that

local Weather    = include("LuaRules/Configs/weather_types.lua")
local GAIA_TEAM  = Spring.GetGaiaTeamID()
local STRIKE_ID  = WeaponDefNames["lightningstrike"].id
local METEOR_ID  = WeaponDefNames["micrometeor"].id
local MAP_X, MAP_Z = Game.mapSizeX, Game.mapSizeZ
local meteorsPerFrame = math.min(METEOR_MAX, METEOR_RATE * MAP_X * MAP_Z / 1000000) / 30

local random = math.random
local seeded
local sky = {} -- strength of each part of the weather now

local function Ground(x, z)
	return math.max(0, Spring.GetGroundHeight(x, z))
end

local function Strike()
	local x, z = random() * MAP_X, random() * MAP_Z
	local y = Ground(x, z)
	local tallest = 0
	for _, unitID in ipairs(Spring.GetUnitsInCylinder(x, z, STRIKE_PULL)) do
		local ux, uy, uz = Spring.GetUnitPosition(unitID)
		local height = Spring.GetUnitHeight(unitID)
		if height > tallest and uy - Ground(ux, uz) < 50 and not GG.InvincibleUnit(Spring.GetUnitDefID(unitID)) then -- nothing in flight
			tallest = height
			x, y, z = ux, uy + height, uz
		end
	end
	Spring.SpawnProjectile(STRIKE_ID, { pos = { x, y + 400, z }, speed = { 0, -200, 0 }, team = GAIA_TEAM })
	SendToUnsynced("weather_bolt", x, y, z)
end

-- They all come from one side, which the match's seed picks
local function Meteor()
	local a = Weather.Rand(0, 8) * 2 * math.pi
	local x, z = random() * MAP_X, random() * MAP_Z
	local y = Ground(x, z)
	local fromX = x + (math.cos(a) * METEOR_SLANT + (random() - 0.5) * 2 * METEOR_SPREAD) * METEOR_HEIGHT
	local fromZ = z + (math.sin(a) * METEOR_SLANT + (random() - 0.5) * 2 * METEOR_SPREAD) * METEOR_HEIGHT
	-- by the edge of the map they come down steeper, to start above it
	fromX, fromZ = math.max(0, math.min(MAP_X, fromX)), math.max(0, math.min(MAP_Z, fromZ))
	local dx, dy, dz = x - fromX, -METEOR_HEIGHT, z - fromZ
	local k = METEOR_SPEED / math.sqrt(dx * dx + dy * dy + dz * dz)
	Spring.SpawnProjectile(METEOR_ID, { pos = { fromX, y + METEOR_HEIGHT, fromZ }, speed = { dx * k, dy * k, dz * k }, gravity = -0.001, team = GAIA_TEAM })
end

function gadget:GameFrame(frame)
	if not seeded then
		local seed = Spring.GetGameRulesParam("weather_seed")
		if not seed then return end
		Weather.SetSeed(seed)
		seeded = true
	end
	if frame % 10 == 0 or not sky.bolts then Weather.Fill(sky, frame / Game.gameSpeed * Weather.TIME_SCALE) end
	if sky.bolts > 0.1 and frame % STRIKE_EVERY == 0 and random() < STRIKE_CHANCE * sky.bolts then Strike() end
	if sky.meteors > 0 then
		for i = 1, math.floor(meteorsPerFrame * sky.meteors + random()) do Meteor() end
	end
end

local function WeatherCommand(command)
	local name = command:lower()
	if Weather.Type(name) then
		Spring.SetGameRulesParam(Weather.FORCED_PARAM, name)
		Spring.Echo("[Weather] holding " .. name .. "; /weather auto goes back to the schedule")
	else
		Spring.SetGameRulesParam(Weather.FORCED_PARAM, "")
		Spring.Echo("[Weather] following the schedule. Types: " .. Weather.Names())
	end
	sky.bolts = nil -- work it out again
end

function gadget:GotChatMsg(msg, playerID)
	local command = msg:match("^weather%s*(%a*)$") or msg:match("^luarules%s+weather%s*(%a*)$")
	if not command then return end
	if Spring.IsCheatingEnabled() then WeatherCommand(command) end -- the widget says so when they are off
	return true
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
	Weather.LoadMap()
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
