function gadget:GetInfo()
	return {
		name = "LUS - Utilities",
		desc = "Handy functions for LUS scripts",
		author = "FLOZi (C. Lawrence)",
		date = "13/10/2025", -- split from lus_helper
		license = "GNU GPL v2",
		layer = 2,
		enabled = true
	}
end

if (gadgetHandler:IsSyncedCode()) then
--SYNCED

-- Localisations
local modOptions = Spring.GetModOptions()
GG.modOptions = modOptions -- used for speed mods in mechs

sqrt = math.sqrt

-- Synced Read
local GetUnitPieceInfo 		= Spring.GetUnitPieceInfo
local GetUnitPieceMap		= Spring.GetUnitPieceMap
local GetUnitPiecePosDir	= Spring.GetUnitPiecePosDir
local GetUnitPosition		= Spring.GetUnitPosition
-- Synced Ctrl
local SpawnCEG				= Spring.SpawnCEG
-- LUS
local CallAsUnit 			= Spring.UnitScript.CallAsUnit	

-- Unsynced Ctrl
-- Constants
-- Variables

-- Useful functions for GG

function RemoveGrassSquare(x, z, r)
	local startX = math.floor(x - r/2)
	local startZ = math.floor(z - r/2)
	for i = 0, r, Game.squareSize * 4 do
		for j = 0, r, Game.squareSize * 4 do
			--Spring.Echo(startX + i, startZ + j)
			Spring.RemoveGrass((startX + i)/Game.squareSize, (startZ + j)/Game.squareSize)
		end
	end
end
GG.RemoveGrassSquare = RemoveGrassSquare

function RemoveGrassCircle(cx, cz, r)
	local r2 = r * r
	local step = Game.squareSize * 4
	for z = 0, 2 * r, step do -- top to bottom diameter
		local lineLength = sqrt(r2 - (r - z) ^ 2)
		for x = -lineLength, lineLength, step do
			Spring.RemoveGrass((cx + x)/step, (cz + z - r)/step)
		end
	end
end
GG.RemoveGrassCircle = RemoveGrassCircle

function EmitSfxName(unitID, pieceName, effectName)
	if not pieceName then Spring.Echo("Bug report unit_script_utilities L63", UnitDefs[Spring.GetUnitDefID(unitID)].name) return end
	local x,y,z,dx,dy,dz = GetUnitPiecePosDir(unitID, pieceName)
	GG.GroundDust(effectName, x,y,z, dx, dy, dz, nil, nil, unitID) -- a CEG, unless it is dust
end
GG.EmitSfxName = EmitSfxName

local function RecursiveHide(unitID, pieceNum, hide)
	if not pieceNum then return end
	-- Hide this piece
	local func = (hide and Spring.UnitScript.Hide) or Spring.UnitScript.Show
	CallAsUnit(unitID, func, pieceNum)
	-- Recursively hide children
	local pieceMap = GetUnitPieceMap(unitID)
	local children = GetUnitPieceInfo(unitID, pieceNum).children
	if children then
		for _, pieceName in pairs(children) do
			--Spring.Echo("pieceName:", pieceName, pieceMap[pieceName])
			RecursiveHide(unitID, pieceMap[pieceName], hide)
		end
	end
end
GG.RecursiveHide = RecursiveHide

local function GetUnitDistanceToPoint(unitID, tx, ty, tz, bool3D)
	if not (tx and tz) then return 0 end
	local x,y,z = GetUnitPosition(unitID)
	local dy = (bool3D and ty and (ty - y)^2) or 0
	local distanceSquared = (tx - x)^2 + (tz - z)^2 + dy
	return sqrt(distanceSquared)
end
GG.GetUnitDistanceToPoint = GetUnitDistanceToPoint


-- killCode: a name for KillDecals to remove it by; allyTeam: only that side (and spectators) can see it
function SpawnDecal(decalName, x, z, size, angle, delay, killCode, allyTeam)
	if delay then
		GG.Delay.DelayCall(SpawnDecal, {decalName, x, z, size, angle, false, killCode, allyTeam}, delay)
	else
		SendToUnsynced("SPAWNDECAL", decalName, x, z, size, angle, killCode, allyTeam)
	end
end
GG.SpawnDecal = SpawnDecal

-- A Mech's footprint (scripts/Anims/MechGait.lua): fx, fz is the way the foot points, length and width
-- are the foot's size in elmos, weight runs from 0 (20 tons) to 1 (100 tons)
function SpawnFootprint(chassis, isLeft, x, z, fx, fz, length, width, weight)
	if Spring.GetGroundHeight(x, z) < 0 then return end -- under water
	if select(9, Spring.GetGroundInfo(x, z)) == false then return end -- the map says no tracks here
	SendToUnsynced("SPAWNFOOTPRINT", chassis, isLeft, x, z, fx, fz, length, width, weight)
end
GG.SpawnFootprint = SpawnFootprint

function KillDecals(killCode)
	SendToUnsynced("KILLDECAL", killCode)
end
GG.KillDecals = KillDecals

else
-- UNSYNCED

local decalDefs = {
	decal_beacon = {
		alias 	= 1,
		size 	= 64, 
		vary 	= {
			tintMax		= 85,
			tintMin		= 15,
			sizeMax		= 115,
			sizeMin		= 85,
			angleMax	= 360,
		},
	},
	-- decal_beacon_normal
	decal_drop = {
		alias	= 3,
		size 	= 256,
		vary 	= {
			tintMax		= 65,
			tintMin		= 45,
			sizeMax		= 120,
			sizeMin		= 95,
			angleMax	= 360,
		},
		duration	= {
			fadeIn		= 1.5,
			stable		= 3,
			fadeOut		= 120,
		},
		glow		= {
			amount		= 0.75,
			fallOff		= 0.01,
		},
	},
	decal_beacon_zone = {
		alias	= 5,
		alpha	= 0.2,
	},
	decal_foot = {
		alias 	= 6,
		size 	= 85, 
		vary 	= {
			tintMax		= 80,
			tintMin		= 20,
		},
		duration	= {
			fadeIn		= 0.5,
			stable		= 30,
			fadeOut		= 240,
		},
	},
	-- decal_foot_normal
	decal_outpost = {
		alias 	= 8,
		size 	= 80, 
		alpha 	= 0.2,
		vary 	= {
			tintMax		= 55,
			tintMin		= 45,
			sizeMax		= 110,
			sizeMin		= 90,
		},
		duration	= {
			fadeIn		= 0.8,
			stable		= 10,
			fadeOut		= 60,
		},
	},
	-- decal_outpost_normal
	decal_start = {
		alias = 12,
		size = 200,
	},
	decal_yard = { -- how far a Militia Repair Yard reaches, put down by ai_botBuddy.lua
		texture	= "militia_yard", -- bitmaps/Tracks/militia_yard.png, the engine loads that folder by file name
		alpha	= 1,
	},
}

-- Mech footprints: bitmaps/Tracks/foot_<chassis>.png, toes to the right. A Mech whose feet mirror each
-- other has foot_<chassis>_l.png and foot_<chassis>_r.png instead. Anything without art uses foot_generic.png
local FOOTPRINT_LIFE	= 60	-- seconds until a print has faded away
local FOOTPRINT_ALPHA	= 1.5	-- above 1: the print stays at full strength first (1.5 = for a third of its life)
local FOOTPRINT_LIGHT	= 0.35	-- how visible a 20 ton Mech's prints are (1 = as strong as the image) ...
local FOOTPRINT_HEAVY	= 1.0	-- ... and a 100 ton Mech's, evenly spread in between
local FOOTPRINT_MARGIN	= 96/84	-- the image is this much larger than the foot, for its soft edge

local killCodes = {} -- killCode = {[decalID1] = true, ...}
local sideDecals = {} -- [decalID] = the only allyTeam that can see it

-- Every decal that ends is destroyed from here, once a second (the engine never removes Lua decals itself)
local expiring = {} -- second = {[decalID] = killCode or false, ...}
local function ExpireDecal(decalID, seconds, killCode)
	local due = math.ceil(Spring.GetGameFrame()/30 + seconds)
	expiring[due] = expiring[due] or {}
	expiring[due][decalID] = killCode or false
end

function gadget:GameFrame(n)
	if n % 30 ~= 0 then return end
	local due = expiring[n/30]
	if due then
		for decalID, killCode in pairs(due) do
			local group = killCode and killCodes[killCode]
			if not killCode then
				Spring.DestroyGroundDecal(decalID)
			elseif group and group[decalID] then -- not killed already
				Spring.DestroyGroundDecal(decalID)
				group[decalID] = nil
			end
		end
		expiring[n/30] = nil
	end
end

function gadget:Shutdown()
	for _, due in pairs(expiring) do
		for decalID in pairs(due) do
			Spring.DestroyGroundDecal(decalID)
		end
	end
	for decalID in pairs(sideDecals) do -- their gadget puts them down again
		Spring.DestroyGroundDecal(decalID)
	end
end

local footTextures -- all decal images the engine loaded
local function SpawnFootprint(eventID, chassis, isLeft, x, z, fx, fz, length, width, weight)
	-- only prints this player can see being made, like the engine's own tracks
	local _, fullView = Spring.GetSpectatingState()
	if not (fullView or Spring.IsPosInLos(x, Spring.GetGroundHeight(x, z), z, Spring.GetMyAllyTeamID())) then return end
	if not footTextures then
		footTextures = {}
		for _, name in pairs(Spring.GetGroundDecalTextures(true) or {}) do footTextures[name] = true end
	end
	local texture = "foot_" .. chassis
	local sided = texture .. (isLeft and "_l" or "_r")
	texture = footTextures[sided] and sided or footTextures[texture] and texture or "foot_generic"
	if not footTextures[texture] then return end
	local decalID = Spring.CreateGroundDecal()
	if not decalID then return end
	Spring.SetGroundDecalTexture(decalID, texture, true)
	-- half length forward (l) and half width to the right (w); the image's left edge is the heel, its top the left side
	local lx, lz = fx * length/2 * FOOTPRINT_MARGIN, fz * length/2 * FOOTPRINT_MARGIN
	local wx, wz = -fz * width/2 * FOOTPRINT_MARGIN, fx * width/2 * FOOTPRINT_MARGIN
	Spring.SetGroundDecalQuadPosAndHeight(decalID,
		x - lx - wx, z - lz - wz, -- top left
		x + lx - wx, z + lz - wz, -- top right
		x + lx + wx, z + lz + wz, -- bottom right
		x - lx + wx, z - lz + wz) -- bottom left
	Spring.SetGroundDecalAlpha(decalID, FOOTPRINT_ALPHA, FOOTPRINT_ALPHA/FOOTPRINT_LIFE)
	-- tint alpha 0.5 is neutral; the decal's own alpha stays in charge of the fade
	local strength = FOOTPRINT_LIGHT + (FOOTPRINT_HEAVY - FOOTPRINT_LIGHT) * weight
	Spring.SetGroundDecalTint(decalID, 0.5, 0.5, 0.5, 0.5 * strength)
	ExpireDecal(decalID, FOOTPRINT_LIFE)
end

-- 1 = this player may see a decal of that side, 0 = not
local function SideAlpha(allyTeam)
	local _, fullView = Spring.GetSpectatingState()
	return (not allyTeam or fullView or allyTeam == Spring.GetMyAllyTeamID()) and 1 or 0
end

function gadget:PlayerChanged(playerID)
	if playerID ~= Spring.GetMyPlayerID() then return end
	for decalID, allyTeam in pairs(sideDecals) do
		Spring.SetGroundDecalAlpha(decalID, SideAlpha(allyTeam), 0)
	end
end

local function SpawnDecal(eventID, decalName, x, z, decalSize, angle, killCode, allyTeam)
	--Spring.Echo("UNSYNCED SpawnDecal", eventID, decalName, x, z, decalSize)
	local decalID = Spring.CreateGroundDecal()
	killCode = killCode or decalName
	killCodes[killCode] = killCodes[killCode] or {} 
	
	if decalID then
		killCodes[killCode][decalID] = true
		sideDecals[decalID] = allyTeam
		local decalInfo = decalDefs[decalName]
		decalSize = decalSize or decalInfo.size
		-- Initialize textures
		if decalInfo.texture then
			Spring.SetGroundDecalTexture(decalID, decalInfo.texture, true)
		else
			Spring.SetGroundDecalTexture(decalID, "maindecal_" .. decalInfo.alias, true)
			Spring.SetGroundDecalTexture(decalID, "normdecal_" .. decalInfo.alias, false)
		end
		Spring.SetGroundDecalPosAndDims(decalID, x, z, decalSize, decalSize)
		if decalInfo.alpha then
			Spring.SetGroundDecalAlpha(decalID, SideAlpha(allyTeam) * decalInfo.alpha, 0.0)
		end
		if angle then
			Spring.SetGroundDecalRotation(decalID, angle)
		end
		local variation = decalInfo.vary
		if variation then
			-- Variation
			local varySize = (variation.sizeMin or variation.sizeMax) and math.floor(decalSize * math.random(variation.sizeMin or 0, variation.sizeMax or 100)/100)
			if varySize then
				Spring.SetGroundDecalPosAndDims(decalID, x, z, varySize, varySize)
			end
			local varyAngle = (variation.angleMin or variation.angleMax) and math.rad(math.random(variation.angleMin or 0, variation.angleMax or 360))
			if varyAngle then
				Spring.SetGroundDecalRotation(decalID, varyAngle)
			end
			local varyTint = (variation.tintMin or variation.tintMax) and math.random(variation.tintMin or 0, variation.tintMax or 100)/100
			if varyTint then
				Spring.SetGroundDecalTint(decalID, varyTint, varyTint, varyTint, varyTint)
			end
		end
		local glow = decalInfo.glow
		if glow then
			--Spring.Echo("yo, decal", decalName, "should glow", glow.amount, glow.fallOff)
			Spring.SetGroundDecalGlowParams(decalID, glow.amount, glow.fallOff)
		end
		local duration = decalInfo.duration
		if duration then
			-- fade in
			if duration.fadeIn then
				Spring.SetGroundDecalAlpha(decalID, 0, -1/duration.fadeIn)
				GG.Delay.DelayCall(Spring.SetGroundDecalAlpha, {decalID, 1, 0}, math.floor(duration.fadeIn*30))
			else
				Spring.SetGroundDecalAlpha(decalID, 1, 0)
			end
			-- schedule a fade out
			GG.Delay.DelayCall(Spring.SetGroundDecalAlpha, {decalID, 1, 1/duration.fadeOut}, ((duration.fadeIn or 0) + duration.stable)*30)
			--GG.Delay.DelayCall(Spring.Echo, {"SetGroundDecalAlpha"}, ((duration.fadeIn or 0) + duration.stable)*30)
			ExpireDecal(decalID, (duration.fadeIn or 0) + duration.stable + duration.fadeOut, killCode)
			--GG.Delay.DelayCall(Spring.Echo,  {"DestroyGroundDecal"}, ((duration.fadeIn or 0) + duration.stable + duration.fadeOut)*30)
		end
	end
end

local function KillDecals(eventID, killCode)
	local toKill = killCode and killCodes[killCode]
	if toKill then
		for decalID in pairs(toKill) do
			Spring.DestroyGroundDecal(decalID)
			sideDecals[decalID] = nil
		end
		killCodes[killCode] = nil
	else
		Spring.Echo("[unit_script_utilities] L244 invalid killCode")
	end
end

function gadget:Initialize()
	gadgetHandler:AddSyncAction("SPAWNDECAL", SpawnDecal)
	gadgetHandler:AddSyncAction("KILLDECAL", KillDecals)
	gadgetHandler:AddSyncAction("SPAWNFOOTPRINT", SpawnFootprint)
end

end