function gadget:GetInfo()
  return {
	name      = "Outpost - Aerofighter Control Tower",
	desc      = "Buys, stores and launches aerofighters, one by one",
	author    = "Evil4Zerggin, Adapted by FLOZi",
	date      = "13 February 2008, Adapted 12/08/25",
	license   = "GNU GPL v2",
	layer     = 5, -- must be after outpost_dropZone.lua
	enabled   = true  --  loaded by default?
  }
end

if not gadgetHandler:IsSyncedCode() then return false end

--------------------------------------------------------------------------------
-- Every aerofighter a team owns is an asset of its own, stored until it is sent on a sortie:
--   Ordering -> Ready -> Deploying -> Deployed -> Returning -> Rearming -> Ready ...
-- They are bought and sold on the Aero tab of the Dropship panel (mcl_gui_dropzone.lua) and launched
-- with the SORTIES button of the Control Tower (mcl_gui_outpost_menu.lua). Both widgets read the team
-- rules params AERO_1, AERO_2... and send their orders as Lua messages, see RecvLuaMsg.
-- SmartBot uses GG.BuyAeros, GG.LaunchAeros and GG.SellStoredAero.
-- Aerofighters fly out of the hangar of the team's dropship and back into it. Without a dropship they
-- drop from orbit over the Dropzone and climb back up there. The flying is done by unit_aeroFlight.lua,
-- the hangar is in scripts/Anims/DropshipSpheroid.lua and Dropships/Leopard.lua.
-- The Avenger (customParams.spawnattarget) flies itself: scripts/Anims/Dropships/Avenger.lua
--------------------------------------------------------------------------------

local modOptions = Spring.GetModOptions()

local MAX_AEROS = 6 -- per team, on sorties or not
local REGEN = 1 -- hull points per frame of an Avenger that is off the map, as for the dropships in game_dropships.lua
local LAUNCH_GAP = 40 -- frames between two aeros leaving the hangar
local ENTRY_GAP = 15 -- frames between two aeros dropping from orbit
local ENTRY_SPACING = 160 -- sideways
local PATROL_DISTANCE = 1000 -- how far short of a target the waypoint is, that they patrol from
local DOCK_RANGE = 2300 -- they line up for the hangar from here
local SPACE_RANGE = 1200 -- they climb to orbit this close to the Dropzone
local AERO_MSG = "mcl_aero:"

-- a scout plane can cover 24 map squares on a 'normal' tank of gas (60 seconds).
-- this becomes a reference point for how much to scale fuel amounts based on
-- map size. We add a 25% bump so the planes have some time to do their work
-- once they arrive. The formula is:
-- (mapDiagonalLength / REFERENCE_FUEL_AMOUNT) * definedPlaneFuel
local REFERENCE_FUEL_AMOUNT = 17
local DEFAULT_FUEL = 60

local ORDERING, READY, DEPLOYING, DEPLOYED, RETURNING, REARMING = 1, 2, 3, 4, 5, 6

local max, min, sqrt, floor = math.max, math.min, math.sqrt, math.floor
local GetUnitDefID = Spring.GetUnitDefID
local GetUnitTeam = Spring.GetUnitTeam
local GetUnitPosition = Spring.GetUnitPosition
local GetUnitRulesParam = Spring.GetUnitRulesParam
local SetUnitRulesParam = Spring.SetUnitRulesParam
local GetGameFrame = Spring.GetGameFrame
local GiveOrderToUnit = Spring.GiveOrderToUnit

local AIRCON_ID = UnitDefNames["outpost_aircon"].id
local aeroCache = {} -- unitDefID = true
GG.aeroCache = aeroCache
local GetScriptEnv, CallAsUnit -- not there yet when this loads
local sideAeroDefs = {} -- [side][unitDefID] = true

local radios = {} -- [teamID] = {[unitID] = true}, the Control Towers
local unlocked = {} -- [unitID] = true, towers with the Assault Dropship upgrade
local ships = {} -- [teamID] = unitID of its dropship
local teamAssets = {} -- [teamID] = {{id, defID, state, from, till, unitID, health, healthFrame}, ...}
local planes = {} -- [unitID] = asset
local flights = {} -- aeros on their way out: {teamID, launch = frame, assets, target}
local teamAvailableSortieSlots = {} -- teamID = number
GG.teamAvailableSortieSlots = teamAvailableSortieSlots
local lastID = 0
local lastReadySound = {} -- [teamID] = frame
local ordering = false -- this gadget is giving the order

-- picks the cursor and takes the click for the DESIGNATE TARGET button, never shown as a button itself
local sortieCmdDesc = {
	id = GG.CustomCommands.GetCmdID("CMD_AERO_SORTIE"),
	type = CMDTYPE.ICON_UNIT_OR_MAP,
	name = GG.Pad("Designate", "Target"),
	action = "aero_sortie",
	cursor = "Attack",
	tooltip = "Designate the target of the sortie",
}

local function Alive(unitID)
	return unitID and Spring.ValidUnitID(unitID) and not Spring.GetUnitIsDead(unitID)
end

local function TeamDead(teamID)
	return select(3, Spring.GetTeamInfo(teamID))
end

local function IsAvenger(unitDefID) -- drops on the target by itself, and stays damaged for a while
	return UnitDefs[unitDefID].customParams.spawnattarget
end

local function Param(unitDefID, name, default)
	return tonumber(UnitDefs[unitDefID].customParams[name]) or default
end

local function AssetHealth(asset) -- of one that isn't flying
	local health = asset.health
	return health and min(UnitDefs[asset.defID].health, health + REGEN * (GetGameFrame() - asset.healthFrame))
end

-- AERO_1 = "id:unitDefID:state:from:till:unitID:hull %", for the widgets
local function Publish(teamID)
	local assets = teamAssets[teamID]
	for i = 1, MAX_AEROS do
		local a = assets[i]
		local text = ""
		if a then
			local health = a.unitID and Spring.GetUnitHealth(a.unitID) or AssetHealth(a)
			text = table.concat({a.id, a.defID, a.state, a.from or 0, a.till or 0, a.unitID or 0,
				health and floor(100 * health / UnitDefs[a.defID].health) or 100}, ":")
		end
		if (Spring.GetTeamRulesParam(teamID, "AERO_" .. i) or "") ~= text then
			Spring.SetTeamRulesParam(teamID, "AERO_" .. i, text)
		end
	end
	teamAvailableSortieSlots[teamID] = MAX_AEROS - #assets
	Spring.SetTeamRulesParam(teamID, "TEAM_AERO_SLOTS_REMAINING", MAX_AEROS - #assets)
end

local function SetState(asset, state, seconds)
	asset.state = state
	asset.from = GetGameFrame()
	asset.till = seconds and floor(asset.from + seconds * 30) or 0
	Publish(asset.teamID)
end

local function AddAsset(teamID, unitDefID)
	lastID = lastID + 1
	local asset = {id = lastID, defID = unitDefID, teamID = teamID}
	table.insert(teamAssets[teamID], asset)
	return asset
end

local function RemoveAsset(asset)
	local assets = teamAssets[asset.teamID]
	for i, other in ipairs(assets) do
		if other == asset then
			table.remove(assets, i)
			break
		end
	end
	Publish(asset.teamID)
end

local function FindAsset(teamID, id)
	for _, asset in ipairs(teamAssets[teamID]) do
		if asset.id == id then return asset end
	end
end

----------------------------------------------------------------
-- buying and selling
----------------------------------------------------------------

local function FindTower(teamID, needsUnlock) -- a finished one
	for unitID in pairs(radios[teamID]) do
		if (unlocked[unitID] or not needsUnlock) and not select(3, Spring.GetUnitIsStunned(unitID)) then return unitID end
	end
end

local function UpdateUnlock(teamID)
	Spring.SetTeamRulesParam(teamID, "AERO_ASSAULT", FindTower(teamID, true) and 1 or 0)
end

local function LockAssault(unitID, lock) -- perk_defs.lua
	unlocked[unitID] = not lock or nil
	UpdateUnlock(GetUnitTeam(unitID))
end
GG.LockAssault = LockAssault

local function SellsAero(teamID, unitDefID)
	local side = GG.teamSide[teamID]
	return side and sideAeroDefs[side] and sideAeroDefs[side][unitDefID]
		and FindTower(teamID, UnitDefs[unitDefID].customParams.unlocklevel)
		or false
end
GG.SellsAero = SellsAero

-- all of them or nothing
local function BuyAeros(teamID, unitDefIDs)
	if #unitDefIDs == 0 or TeamDead(teamID) then return false end
	if #teamAssets[teamID] + #unitDefIDs > MAX_AEROS then return false end
	local cost, tons = 0, 0
	for _, unitDefID in ipairs(unitDefIDs) do
		if not SellsAero(teamID, unitDefID) then return false end
		cost = cost + (Spring.IsNoCostEnabled() and 0 or UnitDefs[unitDefID].metalCost)
		tons = tons + UnitDefs[unitDefID].energyCost
	end
	if cost > GG.GetTeamResource(teamID, "cbills") then
		GG.PlaySoundForTeam(teamID, "bb_insufficient_cbills", 1)
		return false
	elseif tons > GG.GetTeamResource(teamID, "tonnage") then
		GG.PlaySoundForTeam(teamID, "bb_insufficient_tonnage", 1)
		return false
	end
	GG.ChangeTeamResource(teamID, "cbills", -cost)
	GG.ChangeTeamResource(teamID, "tonnage", -tons)
	for _, unitDefID in ipairs(unitDefIDs) do
		SetState(AddAsset(teamID, unitDefID), ORDERING, Param(unitDefID, "prepdelay", 15))
	end
	GG.PlaySoundForTeam(teamID, "bb_outpost_aircon_preparing", 1)
	return true
end
GG.BuyAeros = BuyAeros

local function SellAsset(asset) -- same share as a Mech, see outpost_mechBay.lua
	if asset.state ~= READY and asset.state ~= REARMING then return end
	local ud = UnitDefs[asset.defID]
	GG.ChangeTeamResource(asset.teamID, "cbills", ud.metalCost * (modOptions and modOptions.sell or 0.75))
	GG.ChangeTeamResource(asset.teamID, "tonnage", ud.energyCost)
	GG.PlaySoundForTeam(asset.teamID, "Chaching", 1)
	RemoveAsset(asset)
end

-- for SmartBot: what its aeros weigh, on sorties or not
GG.AeroTonnage = function(teamID)
	local tons = 0
	for _, asset in ipairs(teamAssets[teamID]) do tons = tons + UnitDefs[asset.defID].energyCost end
	return tons
end

GG.HasAirTower = function(teamID)
	return next(radios[teamID]) ~= nil
end

-- for SmartBot: sells the heaviest stored aero that takes up tonnage, returns its unitDefID
GG.SellStoredAero = function(teamID)
	local heaviest, most = nil, 0
	for _, asset in ipairs(teamAssets[teamID]) do
		local tons = UnitDefs[asset.defID].energyCost
		if (asset.state == READY or asset.state == REARMING) and tons > most then heaviest, most = asset, tons end
	end
	if heaviest then
		SellAsset(heaviest)
		return heaviest.defID
	end
end

----------------------------------------------------------------
-- launching
----------------------------------------------------------------

-- The team's dropship and what its hangar is doing, see HangarState in DropshipSpheroid.lua:
-- nothing (no hangar), "falling", "landing", "open" (on the ground), "leaving"
local function FindHangar(teamID)
	local shipID = ships[teamID]
	if not Alive(shipID) then return end
	local env = GetScriptEnv(shipID)
	local state = env and env.HangarState and CallAsUnit(shipID, env.HangarState)
	return state and shipID, state, env
end

local function UseHangar(shipID, use)
	if Alive(shipID) then
		CallAsUnit(shipID, GetScriptEnv(shipID).HangarUse, use)
	end
end

-- target = {unitID} or {x, y, z}. Returns true if anything goes
local function LaunchAeros(teamID, assets, target)
	if not FindTower(teamID) then return false end
	local flight = {teamID = teamID, assets = {}, target = target}
	if #target == 1 then
		local x, y, z = GetUnitPosition(target[1])
		if not x then return false end
		flight.lastPos = {x, y, z}
	end
	local delay = 0
	for _, asset in ipairs(assets) do
		if asset.state == READY and asset.teamID == teamID then
			table.insert(flight.assets, asset)
			delay = max(delay, Param(asset.defID, "entrydelay", 15)) -- they arrive together
		end
	end
	if #flight.assets == 0 then return false end
	for _, asset in ipairs(flight.assets) do SetState(asset, DEPLOYING, delay) end
	flight.launch = GetGameFrame() + delay * 30
	-- a dropship on the ground holds its launch for them, with the hangar open
	for _, asset in ipairs(flight.assets) do
		local shipID, hangar = FindHangar(teamID)
		if hangar == "open" and not IsAvenger(asset.defID) then
			flight.ship = shipID
			UseHangar(shipID, true)
			break
		end
	end
	table.insert(flights, flight)
	return true
end

-- every ready one of a type, or of any type
GG.LaunchAeros = function(teamID, unitDefID, target)
	local ready = {}
	for _, asset in ipairs(teamAssets[teamID]) do
		if not unitDefID or asset.defID == unitDefID then ready[#ready + 1] = asset end
	end
	return LaunchAeros(teamID, ready, target)
end

local function DropzonePos(teamID)
	local dropZoneID = GG.teamDropZones[teamID]
	if Alive(dropZoneID) then return GetUnitPosition(dropZoneID) end
end

local function GiveMission(unitID, target, waypoint)
	ordering = true
	GiveOrderToUnit(unitID, CMD.IDLEMODE, {0}, {}) -- no landing
	if #target == 1 then -- attack it, then patrol to the waypoint
		GiveOrderToUnit(unitID, CMD.ATTACK, target, {})
		GiveOrderToUnit(unitID, CMD.PATROL, waypoint, {"shift"})
	else -- fight to the waypoint, then patrol to the target
		GiveOrderToUnit(unitID, CMD.FIGHT, waypoint, {})
		GiveOrderToUnit(unitID, CMD.PATROL, target, {"shift"})
	end
	ordering = false
end

local function SpawnAero(asset, x, y, z)
	local unitDef = UnitDefs[asset.defID]
	local unitID = Spring.CreateUnit(asset.defID, x, y, z, 0, asset.teamID)
	if not unitID then return end -- unit limit
	-- scale plane fuel to map size (roughly)
	local fuelBoost = sqrt(Game.mapX ^ 2 + Game.mapY ^ 2) / REFERENCE_FUEL_AMOUNT
	SetUnitRulesParam(unitID, "fuel", fuelBoost * Param(asset.defID, "maxfuel", DEFAULT_FUEL))
	local health = AssetHealth(asset)
	if health then Spring.SetUnitHealth(unitID, health) end
	planes[unitID] = asset
	asset.unitID = unitID
	asset.flying = false -- until it is through the hangar or the atmosphere
	SetState(asset, DEPLOYED)
	return unitID
end

local function Voice(unitID, line)
	local env = GetScriptEnv(unitID)
	if env and env.PlaneVoice and UnitDefs[GetUnitDefID(unitID)].customParams.planevoice then
		CallAsUnit(unitID, env.PlaneVoice, line)
	end
end

-- One aero of a flight. Returns false if it has to wait
local function LaunchAero(flight, asset, index)
	local teamID, target = flight.teamID, flight.target
	local unitDefID = asset.defID
	local tx, ty, tz
	if #target == 1 then
		tx, ty, tz = GetUnitPosition(target[1])
		if not tx or not Alive(target[1]) then -- gone: to where it was last
			target = flight.lastPos
			flight.target = target
		end
	end
	if #target == 3 then tx, ty, tz = unpack(target) end

	if IsAvenger(unitDefID) then
		local x, z = tx + math.random(100), tz + math.random(100)
		local unitID = SpawnAero(asset, x, ty, z)
		if unitID then
			ordering = true
			GiveOrderToUnit(unitID, CMD.IDLEMODE, {0}, {})
			if UnitDefs[unitDefID].customParams.alwaysattack then
				GiveOrderToUnit(unitID, CMD.ATTACK, target, {})
			elseif #target == 1 then
				GiveOrderToUnit(unitID, CMD.ATTACK, target, {"shift"})
			else
				GiveOrderToUnit(unitID, CMD.PATROL, target, {"shift"})
			end
			ordering = false
		end
		return true
	end

	local shipID, hangar, env = FindHangar(teamID)
	if hangar == "falling" then return false end -- it brakes in a few seconds
	local sx, sy, sz
	if hangar then
		sx, sy, sz = GetUnitPosition(shipID)
	else
		sx, sy, sz = DropzonePos(teamID)
		if not sx then sx, sy, sz = Spring.GetTeamStartPosition(teamID) end
	end
	local dx, dz = tx - sx, tz - sz
	local dist = sqrt(dx * dx + dz * dz)
	if dist > 1 then dx, dz = dx / dist, dz / dist else dx, dz = 0, 1 end
	-- side by side: 0, 1, -1, 2, -2...
	local aside = floor(index / 2) * (index % 2 == 0 and 1 or -1) * ENTRY_SPACING
	local reach = max(dist - PATROL_DISTANCE, min(dist, 200))
	local waypoint = {sx + dx * reach + dz * aside, 0, sz + dz * reach - dx * aside}
	waypoint[1] = max(100, min(Game.mapSizeX - 100, waypoint[1]))
	waypoint[3] = max(100, min(Game.mapSizeZ - 100, waypoint[3]))

	local unitID = SpawnAero(asset, sx, sy, sz)
	if not unitID then return true end
	GiveMission(unitID, target, waypoint)
	local function Done()
		asset.flying = true
		if hangar then UseHangar(shipID, false) end
	end
	if hangar then
		GG.AeroFlight.LeaveHangar(unitID, shipID, env.HANGAR, dx, dz, index, Done)
	else
		GG.AeroFlight.EnterAtmosphere(unitID, sx + dz * aside, sz - dx * aside, dx, dz, index == 1, Done)
	end
	if index == 1 then Voice(unitID, 'enter_map') end
	return true
end

local function RunFlights(n)
	for i = #flights, 1, -1 do
		local flight = flights[i]
		if n >= flight.launch then
			if TeamDead(flight.teamID) then
				if flight.ship then UseHangar(flight.ship, false) end
				table.remove(flights, i)
			else
				if not flight.next then
					flight.next, flight.index = n, 1
					GG.PlaySoundForTeam(flight.teamID, "bb_outpost_aircon_deploying", 1)
				end
				if n >= flight.next then
					local asset = flight.assets[flight.index]
					local fromShip = not IsAvenger(asset.defID) and FindHangar(flight.teamID)
					if fromShip and flight.ship ~= fromShip then -- the doors have to open first
						if flight.ship then UseHangar(flight.ship, false) end
						flight.ship = fromShip
						UseHangar(fromShip, true)
						flight.next = n + GetScriptEnv(fromShip).HANGAR.doorTime
					else
						if fromShip then UseHangar(fromShip, true) end -- given back once it is clear of the ship
						if LaunchAero(flight, asset, flight.index) then
							if asset.state == DEPLOYING then -- could not be created
								SetState(asset, READY)
								if fromShip then UseHangar(fromShip, false) end
							end
							flight.index = flight.index + 1
						elseif fromShip then
							UseHangar(fromShip, false)
						end
						flight.next = n + (fromShip and LAUNCH_GAP or ENTRY_GAP)
						if not flight.assets[flight.index] then
							if flight.ship then UseHangar(flight.ship, false) end
							table.remove(flights, i)
						end
					end
				end
			end
		end
	end
end

----------------------------------------------------------------
-- coming back
----------------------------------------------------------------

local function StoreAero(unitID, asset) -- back aboard, or in orbit
	planes[unitID] = nil -- so that UnitDestroyed doesn't take it for a loss
	if IsAvenger(asset.defID) then
		asset.health, asset.healthFrame = Spring.GetUnitHealth(unitID), GetGameFrame()
	end
	asset.unitID, asset.docking, asset.goal = nil, nil, nil
	SetState(asset, REARMING, Param(asset.defID, "prepdelay", 15))
	Spring.DestroyUnit(unitID, false, true)
end

-- the Avenger's engines have burned it into orbit
GG.RetreatPlane = function(unitID)
	local asset = planes[unitID]
	if asset then
		StoreAero(unitID, asset)
	else
		Spring.DestroyUnit(unitID, false, true)
	end
end

local function StartReturn(unitID, asset)
	SetState(asset, RETURNING)
	Spring.SetUnitNoSelect(unitID, true)
	GG.PlaySoundForTeam(asset.teamID, "bb_outpost_aircon_returning", 1)
	Voice(unitID, 'return_to_base')
	local env = GetScriptEnv(unitID)
	if env and env.TakeOffThread then
		CallAsUnit(unitID, env.TakeOffThread) -- TakeOff will call RetreatPlane
	end
end

local function FlyTo(unitID, asset, x, z)
	local goal = asset.goal
	if goal and math.abs(goal[1] - x) + math.abs(goal[2] - z) < 100 and Spring.GetUnitCommandCount(unitID) > 0 then return end
	asset.goal = {x, z}
	ordering = true
	GiveOrderToUnit(unitID, CMD.MOVE, {x, max(0, Spring.GetGroundHeight(x, z)), z}, {})
	ordering = false
end

-- Into the hangar if there is a dropship, else up into space from over the Dropzone
local function GuideHome(unitID, asset)
	if asset.docking or not asset.flying then return end
	SetUnitRulesParam(unitID, "fuel", Param(asset.defID, "maxfuel", DEFAULT_FUEL)) -- always enough to get there
	local teamID = asset.teamID
	local x, y, z = GetUnitPosition(unitID)
	local shipID, hangar, env = FindHangar(teamID)
	if hangar == "leaving" then shipID, hangar = nil, nil end -- too late
	if hangar then
		local sx, _, sz = GetUnitPosition(shipID)
		local toX, toZ = sx - x, sz - z
		local dist = sqrt(toX * toX + toZ * toZ)
		local vx, _, vz = Spring.GetUnitVelocity(unitID)
		if hangar == "open" and dist < DOCK_RANGE and dist > 700 and vx * toX + vz * toZ > 0 then
			asset.docking = true
			UseHangar(shipID, true) -- it waits for them
			GG.AeroFlight.EnterHangar(unitID, shipID, env.HANGAR, function()
				-- still there?
				local _, now = FindHangar(teamID)
				return now == "open"
			end, function(docked)
				asset.docking = nil
				UseHangar(shipID, false)
				if docked then StoreAero(unitID, asset) end
			end)
		elseif dist > 700 or not asset.goal then
			FlyTo(unitID, asset, sx, sz)
		end
		return
	end
	local dx, _, dz = DropzonePos(teamID)
	if not dx or (dx - x) ^ 2 + (dz - z) ^ 2 < SPACE_RANGE ^ 2 then -- no Dropzone: straight up from here
		asset.docking = true
		GG.AeroFlight.LeaveAtmosphere(unitID, function() StoreAero(unitID, asset) end)
	else
		FlyTo(unitID, asset, dx, dz)
	end
end

----------------------------------------------------------------
-- callins
----------------------------------------------------------------

function gadget:RecvLuaMsg(msg, playerID)
	if msg:sub(1, #AERO_MSG) ~= AERO_MSG then return end
	local _, _, spectator, teamID = Spring.GetPlayerInfo(playerID, false)
	if spectator or not teamAssets[teamID] then return true end
	local order, list, target = msg:match("^mcl_aero:(%a+):([%d,]+):?(.*)$")
	if not order then return true end
	local ids = {}
	for id in list:gmatch("%d+") do
		if #ids < MAX_AEROS then ids[#ids + 1] = tonumber(id) end
	end
	if order == "buy" then
		BuyAeros(teamID, ids)
	else
		local assets, seen = {}, {}
		for _, id in ipairs(ids) do
			local asset = not seen[id] and FindAsset(teamID, id)
			seen[id] = true
			if asset then assets[#assets + 1] = asset end
		end
		if order == "sell" then
			for _, asset in ipairs(assets) do SellAsset(asset) end
		elseif order == "sortie" then
			local targetID = tonumber(target:match("^u:(%d+)$"))
			local x, z = target:match("^g:([%d%.%-]+):([%d%.%-]+)$")
			x, z = tonumber(x), tonumber(z)
			if targetID then
				if not Alive(targetID) then return true end
				local allyTeam = select(6, Spring.GetTeamInfo(teamID))
				local los = Spring.GetUnitLosState(targetID, allyTeam, false)
				if not los or not (los.los or los.radar) then return true end
				if Spring.AreTeamsAllied(teamID, GetUnitTeam(targetID)) then return true end
				LaunchAeros(teamID, assets, {targetID})
			elseif x and z then
				x, z = max(0, min(Game.mapSizeX, x)), max(0, min(Game.mapSizeZ, z))
				LaunchAeros(teamID, assets, {x, Spring.GetGroundHeight(x, z), z})
			end
		end
	end
	return true
end

function gadget:Initialize()
	GetScriptEnv, CallAsUnit = Spring.UnitScript.GetScriptEnv, Spring.UnitScript.CallAsUnit
	for _, teamID in pairs(Spring.GetTeamList()) do
		radios[teamID] = {}
		teamAssets[teamID] = {}
		Publish(teamID)
	end
	for unitDefID, unitDef in pairs(UnitDefs) do
		local cp = unitDef.customParams
		if cp.baseclass == "aero" then
			local side = unitDef.name:sub(1,2)
			aeroCache[unitDefID] = true
			sideAeroDefs[side] = sideAeroDefs[side] or {}
			sideAeroDefs[side][unitDefID] = true
		end
	end
	-- support /luarules reload
	for _, unitID in ipairs(Spring.GetAllUnits()) do
		local unitDefID, teamID = GetUnitDefID(unitID), GetUnitTeam(unitID)
		gadget:UnitCreated(unitID, unitDefID, teamID)
		if aeroCache[unitDefID] and GetUnitRulesParam(unitID, "fuel") then
			local asset = AddAsset(teamID, unitDefID)
			asset.unitID, asset.flying = unitID, true
			planes[unitID] = asset
			SetState(asset, DEPLOYED)
		end
	end
end

local toRemove = {CMD.IDLEMODE, CMD.AUTOREPAIRLEVEL}

function gadget:UnitCreated(unitID, unitDefID, teamID)
	local ud = UnitDefs[unitDefID]
	local cp = ud.customParams
	-- Remove aircraft land and repairlevel buttons
	if ud.canFly then 
		if aeroCache[unitDefID] and not cp.spawnattarget then
			local strafeDistance = tonumber(cp.strafeDistance or 500)
			local strafeOvertime = tonumber(cp.strafeOvertime or 1000)
			Spring.MoveCtrl.SetAirMoveTypeData(unitID, "attackSafetyDistance", strafeDistance)
			Spring.MoveCtrl.SetAirMoveTypeData(unitID, "maneuverBlockTime", strafeOvertime)
		end
		Spring.GiveOrderToUnit(unitID, CMD.IDLEMODE, {0}, {})
		for _, cmdID in pairs(toRemove) do
			local cmdDescID = Spring.FindUnitCmdDesc(unitID, cmdID)
			if cmdDescID then
				Spring.RemoveUnitCmdDesc(unitID, cmdDescID)
			end
		end
	end
	if GG.dropShipCache and GG.dropShipCache[unitDefID] == "mech" then ships[teamID] = unitID end
	if unitDefID ~= AIRCON_ID then return end

	-- It's an aircon. Everything is ordered in the panels, so all it keeps is its upgrade
	radios[teamID][unitID] = true
	GG.ClearCmdDescs(unitID, true)
	Spring.InsertUnitCmdDesc(unitID, sortieCmdDesc) -- before the build options go: GetUnitCmdDescs crashes on an empty list
	local toDelete = {}
	for _, cmdDesc in pairs(Spring.GetUnitCmdDescs(unitID)) do
		if cmdDesc.id < 0 then toDelete[#toDelete + 1] = cmdDesc.id end
	end
	for _, cmdID in ipairs(toDelete) do
		Spring.RemoveUnitCmdDesc(unitID, Spring.FindUnitCmdDesc(unitID, cmdID))
	end
	UpdateUnlock(teamID)
end

function gadget:AllowCommand(unitID, unitDefID, teamID, cmdID, cmdParams, cmdOptions)
	local asset = planes[unitID]
	if asset then
		return ordering or not (asset.state == RETURNING or cmdID == CMD.IDLEMODE)
	end
	if unitDefID == AIRCON_ID and (cmdID < 0 or cmdID == sortieCmdDesc.id) then return false end
	return true
end

function gadget:GameFrame(n)
	RunFlights(n)
	for unitID, asset in pairs(planes) do
		if asset.state == DEPLOYED then
			local fuel = GetUnitRulesParam(unitID, "fuel")
			if fuel and Param(asset.defID, "maxfuel", DEFAULT_FUEL) > 0 then
				if fuel < 1 then
					StartReturn(unitID, asset)
				else
					SetUnitRulesParam(unitID, "fuel", max(0, fuel - 0.033))
				end
			end
		elseif n % 10 == unitID % 10 and not IsAvenger(asset.defID) then
			GuideHome(unitID, asset)
		end
	end
	if n % 15 == 0 then
		for teamID, assets in pairs(teamAssets) do
			for _, asset in ipairs(assets) do
				if (asset.state == ORDERING or asset.state == REARMING) and n >= asset.till then
					SetState(asset, READY)
					if n - (lastReadySound[teamID] or -999) > 90 then
						lastReadySound[teamID] = n
						GG.PlaySoundForTeam(teamID, "bb_outpost_aircon_ready", 1)
					end
					Script.LuaRules.SortieReady(teamID, asset.defID) -- let the AI know
				end
				if asset.health and not asset.unitID and AssetHealth(asset) >= UnitDefs[asset.defID].health then
					asset.health = nil
					Publish(teamID)
				end
			end
		end
	end
	if n % 90 == 0 then -- the hull of a stored Avenger, and towers that are finished
		for teamID in pairs(teamAssets) do
			Publish(teamID)
			UpdateUnlock(teamID)
		end
	end
end

function gadget:UnitDestroyed(unitID, unitDefID, teamID)
	local asset = planes[unitID]
	if asset then -- shot down
		planes[unitID] = nil
		GG.ChangeTeamResource(teamID, "tonnage", UnitDefs[unitDefID].energyCost)
		RemoveAsset(asset)
	end
	if ships[teamID] == unitID then ships[teamID] = nil end
	if radios[teamID][unitID] then
		radios[teamID][unitID] = nil
		unlocked[unitID] = nil
		UpdateUnlock(teamID)
	end
end

function gadget:TeamDied(teamID)
	teamAssets[teamID] = {}
	Publish(teamID)
end

function gadget:AllowUnitBuildStep(builderID, builderTeam, unitID, unitDefID, part)
	return not radios[builderTeam][builderID]
end

function gadget:AllowUnitTransfer(unitID, unitDefID, oldTeam, newTeam, capture)
	local asset = planes[unitID]
	if asset then
		return asset.state == DEPLOYED and asset.flying and #teamAssets[newTeam] < MAX_AEROS
			and GG.GetTeamResource(newTeam, "tonnage") >= UnitDefs[unitDefID].energyCost
	end
	return true
end

function gadget:UnitGiven(unitID, unitDefID, newTeam, oldTeam)
	if radios[oldTeam][unitID] then
		radios[oldTeam][unitID] = nil
		radios[newTeam][unitID] = true
		UpdateUnlock(oldTeam)
		UpdateUnlock(newTeam)
	elseif planes[unitID] then
		local asset = planes[unitID]
		RemoveAsset(asset)
		asset.teamID = newTeam
		table.insert(teamAssets[newTeam], asset)
		Publish(newTeam)
		local tons = UnitDefs[unitDefID].energyCost
		GG.ChangeTeamResource(oldTeam, "tonnage", tons)
		GG.ChangeTeamResource(newTeam, "tonnage", -tons)
	elseif ships[oldTeam] == unitID then
		ships[oldTeam], ships[newTeam] = nil, unitID
	end
end
