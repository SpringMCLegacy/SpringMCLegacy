function gadget:GetInfo()
	return {
		name		= "Outpost - Vehicle Pad",
		desc		= "AI Grunt Spawner",
		author		= "FLOZi (C. Lawrence)",
		date		= "16/08/14",
		license 	= "GNU GPL v2",
		layer		= 3, -- must be after game_spawn, before unit_perks
		enabled	= true,	--	loaded by default?
	}
end



if gadgetHandler:IsSyncedCode() then
--	SYNCED

-- localisations
--SyncedRead
local FindUnitCmdDesc		= Spring.FindUnitCmdDesc
local GetGameFrame			= Spring.GetGameFrame
local GetGroundHeight 		= Spring.GetGroundHeight
local GetTeamInfo			= Spring.GetTeamInfo
local GetUnitCommandCount	= Spring.GetUnitCommandCount
local GetUnitCommands		= Spring.GetUnitCommands
local GetUnitDefID			= Spring.GetUnitDefID
local GetUnitIsDead 		= Spring.GetUnitIsDead
local GetUnitPosition		= Spring.GetUnitPosition
local GetUnitRulesParam		= Spring.GetUnitRulesParam
local GetUnitTeam			= Spring.GetUnitTeam
local ValidUnitID			= Spring.ValidUnitID
--SyncedCtrl
local InsertUnitCmdDesc		= Spring.InsertUnitCmdDesc
local EditUnitCmdDesc		= Spring.EditUnitCmdDesc
local GiveOrderToUnit 		= Spring.GiveOrderToUnit

local PROFILE_PATH = "maps/flagConfig/" .. Game.mapName .. "_profile.lua"
local hoverMap
if VFS.FileExists(PROFILE_PATH) then
	_, env = VFS.Include(PROFILE_PATH)
	hoverMap = env.hovers
end
GG.hoverMap = hoverMap

local modOptions = Spring.GetModOptions()
local GAIA_TEAM_ID = Spring.GetGaiaTeamID()
local BASE_DELAY = tonumber((modOptions and modOptions.vehicle_delay) or "30") * 30 -- base line delay, may be +{0,10}s
local CLAN_DELAY_MULT = 1.5
local DEATH_DELAY = 60 * 30 -- delay next one by extra 1 minute if the last one died
local BEACON_ID = UnitDefNames["beacon"].id
local VPAD_ID = (not hoverMap) and UnitDefNames["outpost_vehiclepad"].id or -1
local VPAD_DEF = UnitDefNames["outpost_vehiclepad"]
local HPAD_ID = hoverMap and UnitDefNames["outpost_vehiclepad"].id or -1

local CMD_VPAD_TOGGLE = GG.CustomCommands.GetCmdID("CMD_VPAD_TOGGLE")
local toggleCmdDesc = {
	id 	= CMD_VPAD_TOGGLE,
	type   = CMDTYPE.ICON_MODE,
	action = 'vpadtoggle',
	tooltip = "Switch between Regular and All Terrain vehicle militia.",
	params	= {hoverMap and 1 or 0, GG.Pad(10,"Regular"), GG.Pad(10,"All", "Terrain")},
	--tooltip = "",
}

local SPAWN_DEF_IDS = {
	[VPAD_ID] = not hoverMap,
	[HPAD_ID] = hoverMap,
}

local flagSpots = {} --VFS.Include("maps/flagConfig/" .. Game.mapName .. "_profile.lua")

local vehiclesDefCache = {} -- unitDefID = squadSize -- ALL vehicles

local sideSpawnLists = {} -- sideSpawnLists[side][toggle] = {...}

local spawnPads = {} -- spawnPads[unitID] = unloadFrame
local padLevels = {} -- padLevels[unitID] = 1, 2, 3 etc
local padToggles = {} -- padToggles[unitID] = 0 (vpad), 1 (hpad)
local vehiclePadSides = {} -- vehiclePadSides[unitID] = "fs", etc

local unitSquads = {} -- unitSquads[unitID] = squadNum
local teamSquadCounts = {} -- teamSquadCounts[teamID] = numberOfSquads
local teamSquadSpots = {} -- teamSquadSpots[teamID][squadNum] = spotNum
local teamSquads = {}
local teamSideMults = {}

local classes = {"vtol", "apc", "arty", "regular"}
local weights = {"light", "medium", "heavy", "assault",} -- TODO: this is repeated elsewhere

-- Militia squadrons (see LuaRules/Configs/militia_squads.lua)
local squadConfig = VFS.Include("LuaRules/Configs/militia_squads.lua")
local SQUAD_REROLL_FRAMES = 5 * 30 -- a squad picks a new objective at most once per 5s, all members follow it
local sideSquads = {} -- sideSquads[side][toggle][tier] = {templates valid for this side, totalWeight = n}
local sidePools = {} -- sidePools[side][toggle][class][weight] = {unitName, ...} (all tiers)
local sideAvailable = {} -- sideAvailable[side][unitName] = true if this side's militia may field it
local chassisInfo = {} -- chassisInfo[chassis] = {class = class, weight = weight}, e.g. chassisInfo["scorpion"]
local padSquadScale = {} -- padSquadScale[unitID] = delay multiplier for the squad that was just delivered
local squadMembers = {} -- squadMembers[teamID][squadNum] = {[unitID] = true, ...}
local squadRerollFrames = {} -- squadRerollFrames[teamID][squadNum] = frame the squad last picked an objective

local blackList = {
	[UnitDefNames["salvager"].id] = true,
	[UnitDefNames["brv"].id] = true,
	[UnitDefNames["j27"].id] = true,
	[UnitDefNames["savior"].id] = true,
}

local function Chassis(unitName)
	return unitName:sub(4) -- strip "fs_" etc
end

-- Resolve one slot ("scorpion" or "@regular/heavy") to a concrete unitName for this side & toggle
local function ResolveSlot(side, toggle, what)
	local class, weight
	if what:sub(1, 1) == "@" then
		class, weight = what:match("^@(%a+)/(%a+)$")
	else
		local unitName = side .. "_" .. what
		if sideAvailable[side][unitName] then return unitName end
		local info = chassisInfo[what]
		if not info then return nil end
		class, weight = info.class, info.weight
	end
	-- prefer this toggle's pool, then the other toggle's (e.g. hover scouts in Regular squads)
	for _, t in ipairs({toggle, 1 - toggle}) do
		local pool = sidePools[side][t] and sidePools[side][t][class] and sidePools[side][t][class][weight]
		if pool and #pool > 0 then
			return pool[math.random(1, #pool)]
		end
	end
	return nil
end

local function SlotValid(side, toggle, what)
	if what:sub(1, 1) ~= "@" then
		if sideAvailable[side][side .. "_" .. what] then return true end
		-- named chassis this side lacks: is there a fallback of the same class & weight?
		local info = chassisInfo[what]
		if not info then return false end
		what = "@" .. info.class .. "/" .. info.weight
	end
	local class, weight = what:match("^@(%a+)/(%a+)$")
	for _, t in ipairs({toggle, 1 - toggle}) do
		local pool = sidePools[side][t] and sidePools[side][t][class] and sidePools[side][t][class][weight]
		if pool and #pool > 0 then return true end
	end
	return false
end

local function TemplateValid(side, toggle, template)
	for _, slot in ipairs(template.units) do
		if not SlotValid(side, toggle, slot[1]) then return false end
	end
	return true
end

local function BuildSquadTables()
	-- pools & availability come from the tier 3 lists, which hold every weight a toggle can field
	for side, lists in pairs(sideSpawnLists) do
		sidePools[side] = {}
		sideAvailable[side] = {}
		for toggle = 0, 1 do
			sidePools[side][toggle] = {}
			local tierList = lists[toggle] and lists[toggle][3]
			if tierList then
				for class, weightTable in pairs(tierList) do
					sidePools[side][toggle][class] = {}
					for weight, unitList in pairs(weightTable) do
						sidePools[side][toggle][class][weight] = {}
						for _, unitName in ipairs(unitList) do
							if UnitDefNames[unitName] and not blackList[UnitDefNames[unitName].id] then
								table.insert(sidePools[side][toggle][class][weight], unitName)
								sideAvailable[side][unitName] = true
								chassisInfo[Chassis(unitName)] = chassisInfo[Chassis(unitName)] or {class = class, weight = weight}
							end
						end
					end
				end
			end
		end
	end
	for side in pairs(sideSpawnLists) do
		local techBase = GG.SideTechBases and GG.SideTechBases[side] or "is"
		local techSquads = squadConfig.squads[techBase] or squadConfig.squads.is
		sideSquads[side] = {}
		for toggle = 0, 1 do
			sideSquads[side][toggle] = {}
			for tier = 1, 3 do
				local valid = {totalWeight = 0}
				for _, template in ipairs((techSquads[toggle] or {})[tier] or {}) do
					if TemplateValid(side, toggle, template) then
						table.insert(valid, template)
						valid.totalWeight = valid.totalWeight + (template.weight or 1)
					else
						Spring.Echo("[Vehicle Pad] squadron '" .. template.name .. "' has no valid units for side " .. side .. ", skipped")
					end
				end
				sideSquads[side][toggle][tier] = valid
			end
		end
	end
end

-- Pick a squadron for this pad and return the dropship cargo list and its total tonnage
local function RandomSquad(side, toggle, tier)
	local valid = sideSquads[side] and sideSquads[side][toggle] and sideSquads[side][toggle][tier]
	if not valid or valid.totalWeight <= 0 then return nil end
	local roll = math.random() * valid.totalWeight
	local template = valid[#valid]
	for _, t in ipairs(valid) do
		roll = roll - (t.weight or 1)
		if roll < 0 then template = t break end
	end
	local cargo, tons = {}, 0
	for _, slot in ipairs(template.units) do
		for i = 1, slot[2] or 1 do
			local unitName = ResolveSlot(side, toggle, slot[1])
			if unitName then
				table.insert(cargo, {[unitName] = 1})
				tons = tons + (tonumber(UnitDefNames[unitName].customParams.tonnage) or 0)
			end
		end
	end
	if #cargo == 0 then return nil end
	return cargo, tons, template.name
end

function gadget:Initialize()
	for sideName, shortName in pairs(GG.SideNames) do
		sideSpawnLists[shortName] = {}
		
		sideSpawnLists[shortName][0] = table.unserialize(VPAD_DEF.customParams.vpadspawn)[shortName]
		sideSpawnLists[shortName][1] = table.unserialize(VPAD_DEF.customParams.hpadspawn)[shortName]
		--[[for spawnDefID, use in pairs(SPAWN_DEF_IDS) do
			if use then
				sideSpawnLists[shortName][spawnDefID] = table.unserialize(UnitDefs[spawnDefID].customParams.spawn)[shortName]
				table.echo(sideSpawnLists[shortName][spawnDefID])
			end
		end--]]
	end
	BuildSquadTables()
	for unitDefID, unitDef in pairs(UnitDefs) do
		local basicType = unitDef.customParams.baseclass
		if (basicType == "vehicle" or basicType == "vtol") and not blackList[unitDefID] then -- apc's are still vehicle but *identified* (not changed) in _post
			vehiclesDefCache[unitDefID] = 1 --unitDef.customParams.squadsize or 1
		end
	end
end

function gadget:GameStart()
	-- needs to be here so that GG.teamSide is properly populated by game_spawn
	-- If we switch to per-faction unitdefs for outposts, it can all go back in Initialize
	for _, teamID in pairs(Spring.GetTeamList()) do
		if teamID ~= GAIA_TEAM_ID then
			teamSquadSpots[teamID] = {}
			local teamSide = GG.teamSide[teamID]
			local techBase = GG.SideTechBases[teamSide]
			teamSideMults[teamID] = techBase == "cl" and CLAN_DELAY_MULT or 1
		end
	end
end


local delays = {
	[1] = BASE_DELAY,
	[2] = BASE_DELAY * 1.2, -- 20% increase
	[3] = BASE_DELAY * 1.5, -- 50% increase
}

local chances = {
	[0] = { -- 0 indexed to match cmdDesc params
		[1] = { -- Tier 1: light/med
			-- following sum to 1
			class = {
				arty = 0.1,
				apc = 0.1,
				regular = 0.8,
			},
			weights = {
				light = 0.5,
				medium = 0.5,
				heavy = 0,
				assault = 0,
			},
		},
		[2] = { -- Tier 2: heavy
			-- following sum to 1
			class = {
				arty = 0.15,
				apc = 0.15,
				regular = 0.7,
			},
			weights = {
				light = 0.0,
				medium = 0.4,
				heavy = 0.4,
				assault = 0.2,
			},
		},
		[3] = { -- Tier 3: assault
			-- following sum to 1
			class = {
				arty = 0.15,
				apc = 0.25,
				regular = 0.6
			},
			weights = {
				light = 0.0,
				medium = 0.0,
				heavy = 0.5,
				assault = 0.5,
			},
		},
	},
	[1] = {
		[1] = { -- light hovers
			class = {
				apc = 0.1,
				vtol = 0.0,
				regular = 0.9,
			},
			weights = {
				light = 1.0,
				medium = 0.0,			
			},
		},
		[2] = { -- medium hovers
			class = {
				apc = 0.15,
				vtol = 0.25,
				regular = 0.60,
			},
			weights = {
				light = 0.75,
				medium = 0.25,			
			},
		},
		[3] = { -- VTOLs
			class = {
				apc = 0.2,
				vtol = 0.4,
				regular = 0.4,
			},
			weights = {
				light = 0.5,
				medium = 0.5,			
			},
		},
	},
}

local function PadUpgrade(unitID, level)
	padLevels[unitID] = level
	--Spring.Echo("Upgrade pad (" .. unitID .. ") to level " .. level)
	env = Spring.UnitScript.GetScriptEnv(unitID)
	Spring.UnitScript.CallAsUnit(unitID, env.Upgrade, level)
end
GG.PadUpgrade = PadUpgrade

local function RandomElement(input)
	return input[math.random(1, #input)]
end

local function RandomVehicle(unitID, spawnDefID, level, class, weight, weightIndex)
	if not unitID then return false end 
	if GetUnitTeam(unitID) == GAIA_TEAM_ID then return false end -- team died
	
	local originalWeight = weight
	-- sideSpawnLists[side][level][class][weight]
	-- [f=0032028] Random Vehicle DESIRED, 2, nil, medium, 2
	--Spring.Echo("Random Vehicle DESIRED", level, class, weight, weightIndex)
	while weightIndex > 0 and #sideSpawnLists[vehiclePadSides[unitID]][spawnDefID][padLevels[unitID]][class][weight] == 0 do
		weightIndex = weightIndex - 1
		weight = weights[weightIndex]
	end
	if weightIndex > 0 then -- we found a valid vehicle of this class in _some_ weight
		--Spring.Echo("Random Vehicle ACTUAL", level, class, weight)
		return RandomElement(sideSpawnLists[vehiclePadSides[unitID]][spawnDefID][padLevels[unitID]][class][weight])
	else -- can't find any vehicles of this class, try for a regular of the chosen weight
		if #sideSpawnLists[vehiclePadSides[unitID]][spawnDefID][padLevels[unitID]]["regular"][originalWeight] > 0 then
			--Spring.Echo("Random Vehicle ACTUAL", level, "regular (forced)", originalWeight)
			return RandomElement(sideSpawnLists[vehiclePadSides[unitID]][spawnDefID][padLevels[unitID]]["regular"][originalWeight])
		else -- no regular at this weight, give up and just send a light regular
			--Spring.Echo("Random Vehicle ACTUAL", level, "regular (forced)", "light (forced)")
			return RandomElement(sideSpawnLists[vehiclePadSides[unitID]][spawnDefID][padLevels[unitID]]["regular"]["light"])
		end
	end
end

local function ChooseElement(spawnDefID, level, elementType, elementList)
	local chance = math.random()
	local cumulativeChance = 0
	
	for i, element in ipairs(elementList) do
		-- check if chance table actually contains this element
		local exists = chances[spawnDefID][level][elementType][element]
		if exists then
			cumulativeChance = cumulativeChance + exists
			if chance < cumulativeChance then
				return element, i
			end
		end
	end
end
	


local function Deliver(unitID, teamID)
	-- check VP didn't die or switch teams during delay
	if ValidUnitID(unitID) and (not GetUnitIsDead(unitID)) and (teamID == GetUnitTeam(unitID)) then
		local age = GetGameFrame() - spawnPads[unitID]
		local currLevel = padLevels[unitID]
		local spawnDefID = padToggles[unitID]
		local side = vehiclePadSides[unitID]
		local cargo, tons, squadName = RandomSquad(side, spawnDefID, currLevel)
		if cargo then
			local ref = squadConfig.refTons[spawnDefID] and squadConfig.refTons[spawnDefID][currLevel]
			local scale = ref and tons > 0 and (tons / ref) or 1
			padSquadScale[unitID] = math.max(squadConfig.DELAY_SCALE_MIN, math.min(squadConfig.DELAY_SCALE_MAX, scale))
			--Spring.Echo("New Squadron:", squadName, tons .. "t", "delay x" .. padSquadScale[unitID])
			GG.DropshipDelivery(GetUnitRulesParam(unitID, "beaconID"), unitID, teamID, GG.teamSide[teamID] .. "_dropship_markvii", cargo, 0, nil, 1)
			return
		end
		-- no squadron available, fall back to a single random vehicle
		padSquadScale[unitID] = 1
		local class = ChooseElement(spawnDefID, currLevel, "class", classes)
		local weight, weightIndex = ChooseElement(spawnDefID, currLevel, "weights", weights)
		local vehName = RandomVehicle(unitID, spawnDefID, currLevel, class, weight, weightIndex)
		if vehName and UnitDefNames[vehName] then -- double check def was actually loaded
			--Spring.Echo("New Vehicle:", vehName, vehiclesDefCache[UnitDefNames[vehName].id], spawnDefID, class, weight)
			GG.DropshipDelivery(GetUnitRulesParam(unitID, "beaconID"), unitID, teamID, GG.teamSide[teamID] .. "_dropship_markvii", {{[vehName] = vehiclesDefCache[UnitDefNames[vehName].id]}}, 0, nil, 1) 
		else
			--Spring.Echo("No vehicle of that class and weight :(", class, weight)
		end
	end
end

function LCLeft(beaconID, vPadID, teamID, died) -- called by LC once it has left, to start countdown
	if ValidUnitID(vPadID) and (not GetUnitIsDead(vPadID)) and (teamID == GetUnitTeam(vPadID)) then
		GG.Delay.DelayCall(Deliver, {vPadID, teamID}, (died and DEATH_DELAY or 0) + delays[padLevels[vPadID]] * (teamSideMults[teamID] or 1) * (padSquadScale[vPadID] or 1) + math.random(10) * 30)
		if died then
			env = Spring.UnitScript.GetScriptEnv(vPadID)
			if env then 
				Spring.UnitScript.CallAsUnit(vPadID, env.Close, DEATH_DELAY)
			end
		end
	end
end
GG.LCLeft = LCLeft


local function NewSquad(unitID, teamID)
	local squadNum = (teamSquadCounts[teamID] or 0) + 1
	teamSquadCounts[teamID] = squadNum
	teamSquadSpots[teamID][squadNum] = math.random(1, #flagSpots)
	--Spring.Echo("SQUAD", squadNum, teamSquadSpots[teamID][squadNum])
end

local function SetSquad(cargoID, teamID)
	if vehiclesDefCache[GetUnitDefID(cargoID)] then
		local squadNum = teamSquadCounts[teamID]
		unitSquads[cargoID] = squadNum
		if squadNum then
			squadMembers[teamID] = squadMembers[teamID] or {}
			squadMembers[teamID][squadNum] = squadMembers[teamID][squadNum] or {}
			squadMembers[teamID][squadNum][cargoID] = true
		end
	end
end
GG.SetSquad = SetSquad -- is this still used? Yes. Is it still needed? Yes without a significant refactor

function gadget:UnitCreated(unitID, unitDefID, teamID)
	local ud = UnitDefs[unitDefID]
	local cp = ud.customParams
	if unitDefID == BEACON_ID then
		local x,_,z = GetUnitPosition(unitID)
		table.insert(flagSpots, {x = x, z = z})
	elseif SPAWN_DEF_IDS[unitDefID] then
		-- for /give, UnitUnloaded will set it again in 'real' play
		spawnPads[unitID] = GetGameFrame()	
		padLevels[unitID] = 1 -- default level
		padToggles[unitID] = hoverMap and 1 or 0
		vehiclePadSides[unitID] = GG.teamSide[teamID]
		GG.ClearCmdDescs(unitID)
		InsertUnitCmdDesc(unitID, toggleCmdDesc)
	elseif cp.dropship and cp.dropship == "vehicle" then
		NewSquad(unitID, teamID)
	end
end

function gadget:UnitDestroyed(unitID, unitDefID, teamID)
	if spawnPads[unitID] then
		spawnPads[unitID] = nil
		padLevels[unitID] = nil
		padSquadScale[unitID] = nil
		local beaconID = GetUnitRulesParam(unitID, "beaconID")
		if beaconID then -- currently this will only force landing craft to bugout if it was properly built, not /give en
			GG.BeaconDropshipBugOut(beaconID, teamID, unitID)
		end
	end
	local squadNum = unitSquads[unitID]
	if squadNum and squadMembers[teamID] and squadMembers[teamID][squadNum] then
		squadMembers[teamID][squadNum][unitID] = nil
		if next(squadMembers[teamID][squadNum]) == nil then
			squadMembers[teamID][squadNum] = nil
			if squadRerollFrames[teamID] then squadRerollFrames[teamID][squadNum] = nil end
		end
	end
	unitSquads[unitID] = nil
end

local function Wander(unitID, cmd)
	if ValidUnitID(unitID) and not GetUnitIsDead(unitID) and vehiclesDefCache[GetUnitDefID(unitID)] then
		--Spring.Echo("Wander!", unitID, cmd)
		local teamID = GetUnitTeam(unitID)
		if select(3, GetTeamInfo(teamID)) then return false end -- team died
		if teamID == GAIA_TEAM_ID then return false end -- team died and unit transferred to gaia
		local spotNum = teamSquadSpots[teamID][unitSquads[unitID]] or math.random(1, #flagSpots)
		local spot = flagSpots[spotNum]
		local offsetX = math.random(50, 150)
		local offsetZ = math.random(50, 150)
		offsetX = offsetX * (-1) ^ (offsetX % 2)
		offsetZ = offsetZ * (-1) ^ (offsetZ % 2)
		local y = GetGroundHeight(spot.x, spot.z)
		cmd = CMD.FIGHT
		GG.Delay.DelayCall(GiveOrderToUnit, {unitID, cmd, {spot.x + offsetX, y, spot.z + offsetZ}, {}}, 1)
	end
end

GG.Wander = Wander

local function UnitIdleCheck(unitID, unitDefID, teamID)
	if (not ValidUnitID(unitID)) or GetUnitIsDead(unitID) then return false end -- unit died
	if select(3, GetTeamInfo(teamID)) then return false end -- team died
	if teamID == GAIA_TEAM_ID then return false end -- team died and unit transferred to gaia
	local cmdQueueSize = GetUnitCommandCount(unitID) or 0
	if cmdQueueSize > 0 then 
		--Spring.Echo("UnitIdleCheck: I'm so not idle!") 
		return
	end
	local unitSquad = unitSquads[unitID]
	if not unitSquad then return end
	-- the first member to go idle picks the squad's next objective and takes the whole squad with it,
	-- so squadrons stay together instead of each vehicle wandering off on its own
	squadRerollFrames[teamID] = squadRerollFrames[teamID] or {}
	local frame = GetGameFrame()
	local last = squadRerollFrames[teamID][unitSquad]
	if last and frame - last < SQUAD_REROLL_FRAMES then
		Wander(unitID)
		return
	end
	squadRerollFrames[teamID][unitSquad] = frame
	teamSquadSpots[teamID][unitSquad] = math.random(1, #flagSpots)
	local members = squadMembers[teamID] and squadMembers[teamID][unitSquad]
	if members then
		for memberID in pairs(members) do
			if ValidUnitID(memberID) and not GetUnitIsDead(memberID)
			and not ((GetUnitRulesParam(memberID, "deployed") or 0) > 0)
			and not UnitDefs[GetUnitDefID(memberID)].canFly then -- VTOLs keep their patrol
				Wander(memberID)
			end
		end
	else
		Wander(unitID)
	end
end


function gadget:UnitIdle(unitID, unitDefID, teamID)
	--Spring.Echo("UnitIdle", UnitDefs[unitDefID].name)
	if vehiclesDefCache[unitDefID] and not ((GetUnitRulesParam(unitID, "deployed") or 0) > 0) then -- a vehicle
		GG.Delay.DelayCall(UnitIdleCheck, {unitID, unitDefID, teamID}, 1)
	end
end

function gadget:UnitUnloaded(unitID, unitDefID, teamID, transportID, transportTeam)
	if vehiclesDefCache[unitDefID] then -- a vehicle
		GG.ClearCmdDescs(unitID, true)
		--SendToUnsynced("TOGGLE_SELECT", unitID, teamID, false)
		local ud = UnitDefs[unitDefID]
		local callerID = GG.dropshipCallers[transportID]
		if ud.canFly then
			--Spring.Echo("VTOL!")
			for _, spot in pairs(flagSpots) do
				GG.Delay.DelayCall(GiveOrderToUnit, {unitID, CMD.PATROL, {spot.x, 0, spot.z}, {"shift"}}, 30)
			end
		elseif (padLevels[callerID or -1] or -1) == 3 then -- unloaded by a MarkVII on a level 3 pad
			-- inherit orders
			--Spring.Echo("Hey there, I found a callerID!", callerID, ud.name)
			local cmd = GetUnitCommands(callerID, 1)[1]
			if cmd then
				--Spring.Echo("Hey there, I found a command!", CMD[cmd.id], ud.name)
				GiveOrderToUnit(unitID, cmd.id, cmd.params, cmd.options)
			else
				Wander(unitID)
			end
		else 
			--Spring.Echo("VEHICLE!")
			Wander(unitID)
		end
	elseif SPAWN_DEF_IDS[unitDefID] then
		spawnPads[unitID] = GetGameFrame()
	end
end

function gadget:UnitGiven(unitID, unitDefID, newTeam, oldTeam)
	if SPAWN_DEF_IDS[unitDefID] then
		GG.Delay.DelayCall(Deliver, {unitID, newTeam}, delays[padLevels[unitID]] * (teamSideMults[newTeam] or 1) + math.floor(math.random(10) * 30))
		spawnPads[unitID] = GetGameFrame()
		vehiclePadSides[unitID] = GG.teamSide[newTeam]
	end
end

function gadget:AllowUnitTransfer(unitID, unitDefID, oldTeam, newTeam, capture)
	if vehiclesDefCache[unitDefID] then
		return false
	end
	return true
end

function gadget:AllowCommand(unitID, unitDefID, teamID, cmdID, cmdParams, cmdOptions, cmdTag, playerID, synced, fromLua)
	if vehiclesDefCache[unitDefID] and unitSquads[unitID] then
		--Spring.Echo("Vehicle AllowCommand", UnitDefs[unitDefID].name, CMD[cmdID], playerID, synced, fromLua)
		return fromLua
	elseif spawnPads[unitID] and cmdID == CMD_VPAD_TOGGLE then
		--Spring.Echo("YARRR, TOGGLE ME VPADS!", cmdParams[1])
		padToggles[unitID] = cmdParams[1]
		toggleCmdDesc.params[1] = cmdParams[1]
		EditUnitCmdDesc(unitID, FindUnitCmdDesc(unitID, CMD_VPAD_TOGGLE), { params = toggleCmdDesc.params})
	end
	return true
end

else
--	UNSYNCED
return false end