function gadget:GetInfo()
	return {
		name		= "Outpost - Mech Bay",
		desc		= "Controls mech bay & salvage",
		author		= "FLOZi (C. Lawrence)",
		date		= "10/08/20",
		license 	= "GNU GPL v2",
		layer		= 7, -- after perks
		enabled		= true,
	}
end

if gadgetHandler:IsSyncedCode() then
--	SYNCED

local modOptions = Spring.GetModOptions()

-- localisations
--SyncedRead
local GetGameFrame			= Spring.GetGameFrame
local GetUnitCmdDescs 		= Spring.GetUnitCmdDescs
local GetUnitDefID 			= Spring.GetUnitDefID
local GetUnitIsTransporting	= Spring.GetUnitIsTransporting
local GetUnitPosition		= Spring.GetUnitPosition
local GetUnitTeam 			= Spring.GetUnitTeam
local IsNoCostEnabled 		= Spring.IsNoCostEnabled
--SyncedCtrl
local CreateUnit			= Spring.CreateUnit
local DestroyUnit			= Spring.DestroyUnit
local InsertUnitCmdDesc		= Spring.InsertUnitCmdDesc
local EditUnitCmdDesc		= Spring.EditUnitCmdDesc
local FindUnitCmdDesc		= Spring.FindUnitCmdDesc
local RemoveUnitCmdDesc		= Spring.RemoveUnitCmdDesc
local SetUnitExperience		= Spring.SetUnitExperience
local SetUnitHealth 		= Spring.SetUnitHealth
local SetUnitRulesParam		= Spring.SetUnitRulesParam
local SetTeamRulesParam		= Spring.SetTeamRulesParam
-- UnitScript
-- localised in init so that unit_script has loaded
local CallAsUnit
local GetScriptEnv			

-- UnsyncedCtrl
local SendMessageToTeam		= Spring.SendMessageToTeam

-- GG
local COLOURS 				= GG.GameConstants.colours
local DelayCall				= GG.Delay.DelayCall
local GetCmdID 				= GG.CustomCommands.GetCmdID

-- Constants
local GAIA_TEAM_ID = Spring.GetGaiaTeamID()
local MECHBAY_ID = UnitDefNames["outpost_mechbay"].id
local CRATE_ID = UnitDefNames["crate"].id

-- Support Vehicle related ------------------------------------------------------------------------------
local CMD_SET_BASE = GG.CustomCommands.GetCmdID("CMD_SET_BASE")
local CMD_RESUPPLY = GG.CustomCommands.GetCmdID("CMD_RESUPPLY")
local CMD_FIELDREPAIR = GG.CustomCommands.GetCmdID("CMD_FIELDREPAIR")

local SUPPORT_DIST = 100 -- how near a support vehicle drives to the Mech it is sent to

-- Support Shared
local setBaseCmdDesc = {
	id 		= CMD_SET_BASE,
	type	= CMDTYPE.ICON_UNIT,
	name 	= GG.Pad("Assign", "Base", 12),
	action	= "setbase",
	tooltip = "Set the base outpost",
	cursor	= "Guard", -- TODO: custom cursor?
}
GG.setBaseCmdDesc = setBaseCmdDesc

-- Resupply and repair orders are given by clicking on a Mech (DefaultCommand below), the Orders panel leaves
-- every action that begins with support_ out. Deploying has buttons over the unit (mcl_gui_outpost_menu.lua)
local resupplyCmdDesc = {
	id 		= CMD_RESUPPLY,
	type	= CMDTYPE.ICON_UNIT,
	name 	= GG.Pad("Resupply", "Ammo", 12),
	action	= "support_resupply",
	tooltip = "Resupply ammunition to a combat unit",
	cursor	= "Resupply",
}

local rtbCmdDesc = {
	id 		= GG.CustomCommands.GetCmdID("CMD_DEPOSIT"),
	type	= CMDTYPE.ICON,
	name 	= GG.Pad("Restock", "Crates", 12),
	action	= "rtb",
	tooltip = "Returns to mechbay to restock to 6 ammo crates",
}

local repairCmdDesc = {
	id 		= CMD_FIELDREPAIR,
	type	= CMDTYPE.ICON_UNIT,
	name 	= GG.Pad("Repair", "Mech", 12),
	action	= "support_repair",
	tooltip = "Repair a battlemech in the field",
	cursor	= "Repair",
}

local guardCmdDesc = {
	id 		= CMD.GUARD,
	type	= CMDTYPE.ICON_UNIT,
	name 	= GG.Pad(10, "Guard"),
	action	= "guard",
	tooltip = "Follow a friendly unit",
	cursor	= "Guard",
}

local deployCmdDesc = {
	id 		= GG.CustomCommands.GetCmdID("CMD_SUPPORT_DEPLOY"),
	type	= CMDTYPE.ICON,
	name 	= GG.Pad("Deploy", "Support", 12),
	action	= "support_deploy",
	tooltip = "Deploy here: a J-27 resupplies the Mechs around it, a Savior becomes a mobile Mech Bay",
}

local undeployCmdDesc = {
	id 		= GG.CustomCommands.GetCmdID("CMD_SUPPORT_UNDEPLOY"),
	type	= CMDTYPE.ICON,
	name 	= GG.Pad("Undeploy", 12),
	action	= "support_undeploy",
	tooltip = "Pack up, to be able to drive again",
}

-- J-27
local J27_ID = UnitDefNames["j27"].id
local CMD_RESUPPLY = GG.CustomCommands.GetCmdID("CMD_RESUPPLY")
-- Savior
local SAVIOR_ID = UnitDefNames["savior"].id
local CMD_FIELDREPAIR = GG.CustomCommands.GetCmdID("CMD_FIELDREPAIR")

-- The work itself, and the unit rules params support_state (0 mobile, 1 deploying, 2 deployed, 3 undeploying) and
-- support_crates, are in scripts/Vehicle.lua
local supportJobs = {} -- supportID = {mechID = mechID, near = bool, frame = n}
local notWhileDeployed = {
	[CMD.MOVE] = true, [CMD.FIGHT] = true, [CMD.PATROL] = true, [CMD.GUARD] = true,
	[rtbCmdDesc.id] = true, [CMD_RESUPPLY] = true, [CMD_FIELDREPAIR] = true, [GetCmdID("CMD_TURN")] = true,
}

local supportDescs = { -- bought from the Dropship, see outpost_dropZone.lua
	[J27_ID] = {guardCmdDesc, GG.setBaseCmdDesc, rtbCmdDesc, resupplyCmdDesc, deployCmdDesc, undeployCmdDesc},
	[SAVIOR_ID] = {guardCmdDesc, GG.setBaseCmdDesc, repairCmdDesc, deployCmdDesc, undeployCmdDesc}, -- and Get Out
}

-- Command Descriptions
local getOutCmdDesc = {
	id 		= GetCmdID("CMD_MECHBAY_GETOUT"),
	type	= CMDTYPE.ICON,
	name 	= GG.Pad("Get","Out"),
	action	= "mechbay_out",
	tooltip = "Emergency unload",
}
table.insert(supportDescs[SAVIOR_ID], getOutCmdDesc)
GG.getOutCmdDesc = getOutCmdDesc -- scripts/Anims/DropshipRamps.lua adds it while Mechs are inside
local sellMechCmdDesc = {
	id 		= GetCmdID("CMD_MECHBAY_SELLMECH"),
	type	= CMDTYPE.ICON,
	name 	= GG.Pad("Sell","Mech","(+C)"),
	action	= "mechbay_sell", -- LuaUI finds these by action (mcl_gui_outpost_menu.lua), so keep them different
	tooltip = "Sells the mech for C-Bills",
}
GG.sellMechCmdDesc = sellMechCmdDesc -- for DropshipRamps.lua too

local function SalePrice(mechID)
	return UnitDefs[GetUnitDefID(mechID)].metalCost * (modOptions and modOptions.sell or 0.75)
end
local scrapMechCmdDesc = {
	id 		= GetCmdID("CMD_MECHBAY_SCRAPMECH"),
	type	= CMDTYPE.ICON,
	name 	= GG.Pad("Scrap","Mech", "(+S)"),
	action	= "mechbay_scrap",
	tooltip = "Scraps the mech for Salvage",
}

-- Variables
-- Mechbay menu
local START_POSITION = 9
local GET_OUT_POSITION = START_POSITION
local SELL_POSITION = START_POSITION + 1
--local SCRAP_POSITION = START_POSITION + 2

local typeStrings = {"structural", "mobility", "tactical", "offensive", "defensive", "omni", "ammo"}
local typeStringAliases = {
	["ammo"] 		= GG.Pad(10,"Special", "Ammo"),
	["mobility"] 	= GG.Pad(10,"Engine", "Mods"), 
	["tactical"] 	= GG.Pad(10,"System", "Mods"), 
	["offensive"] 	= GG.Pad(10,"Weapon", "Mods"),
	["defensive"] 	= GG.Pad(10,"Armour", "Mods"),
	["structural"] 	= GG.Pad(10,"Chassis", "Mods"),
	["omni"]		= GG.Pad(10, "Omni", "Configs"),
}

local currMenu = {}
local menuCmdDescs = {}
local menuCmdIDs = {}
for i, typeString in ipairs(typeStrings) do
	local cmdID = GetCmdID("CMD_MENU_" .. typeString:upper())
	menuCmdDescs[i] = {
		id     = cmdID,
		type   = CMDTYPE.ICON,
		name   = typeStringAliases[typeString],
		action = 'menu' .. typeString,
		tooltip = "Modify " .. typeStringAliases[typeString]:sub(1, typeStringAliases[typeString]:find("\n")-1) .. " capabilities of the mech",
	}
	menuCmdIDs[cmdID] = typeString
end

local CMD_MENU_OMNI = GetCmdID("CMD_MENU_OMNI")
menuCmdDescs[7].tooltip = "Select omnimech weapon loadout configuration"
--menuCmdDescs[5].disabled = true
--menuCmdDescs[7].hidden = true

-- Mods
local mechBays = {} -- mechBayID = level
GG.mechBays = mechBays
local hiddenMods = {} -- unitDefID = {[i] = true, etc}

-- Omni
local S = {COLOURS.salvage .. "S"}
local EMPTY_TABLE = {}

local omniCache = {} -- unitDefID = unitNameSansConfig
local omniConfigs = {} -- [unitNameSansConfig]["a"] = true
local omniOrder = {"p", "a", "b", "c", "d", "e", "f", "g", "h"} -- TODO: maybe autogen this


-- Dropships repair and rearm Mechs too, scripts/Anims/DropshipRamps.lua does the rest
local CMD_BOARD = GetCmdID("CMD_BOARD_DROPSHIP") -- what the engine's load order becomes
local BOARD_GOAL = 8 -- how close to the goal is close enough
local boardGoals = {} -- [mechID] = {x, z, frame it was set}

-- Is there anything to repair, or room for more ammo?
local function MechNeedsService(mechID)
	local health, maxHealth = Spring.GetUnitHealth(mechID)
	if health < maxHealth then return true end
	local info = GG.lusHelper[GetUnitDefID(mechID)]
	for limb in pairs(info.limbHPs) do
		if (Spring.GetUnitRulesParam(mechID, "limb_hp_" .. limb) or 100) < 100 then return true end
	end
	local env = GetScriptEnv(mechID)
	for weaponID, ammoType in pairs(info.ammoTypes) do -- ammo comes in bursts, the last few rounds may not fit
		if env.currAmmo[ammoType] and env.currAmmo[ammoType] + (info.burstLengths[weaponID] or 1) <= env.maxAmmo[ammoType] then
			return true
		end
	end
	return false
end

local function OrderAboard(mechID, mechDefID, teamID, shipID, options)
	local problem
	if not GG.mechCache[mechDefID] then
		problem = "Only Mechs can be repaired in a Dropship"
	elseif not GetScriptEnv(shipID).BoardingOpen() then
		problem = "The Dropship is not open for loading"
	elseif not MechNeedsService(mechID) then
		problem = UnitDefs[mechDefID].humanName .. " needs no repairs or ammo"
	end
	if problem then
		SendMessageToTeam(teamID, problem)
	else
		DelayCall(Spring.GiveOrderToUnit, {mechID, CMD_BOARD, {shipID}, options.coded}, 1)
	end
end

local function CheckOmniOptions(unitID, teamID, cmdID)
	local salvage = GG.GetTeamResource(teamID, "salvage")
	local cmdDescs = GetUnitCmdDescs(unitID) or EMPTY_TABLE
	for cmdDescID = 1, #cmdDescs do
		local buildDefID = cmdDescs[cmdDescID].id
		local cmdDesc = cmdDescs[cmdDescID]
		if cmdDesc.id ~= cmdID and omniCache[-cmdDesc.id] then
			local currParam = cmdDesc.params[1] or ""
			local sCost
			if buildDefID < 0 then -- a build order
				sCost = IsNoCostEnabled() and 0 or tonumber(UnitDefs[-buildDefID].customParams.omniswapcost or 5)
			end
			if buildDefID < 0 
			and sCost > salvage and (currParam == "" or currParam == S[1]) then
				EditUnitCmdDesc(unitID, cmdDescID, {disabled = true, params = S})
			else
				if cmdDesc.disabled then -- and currParam == S[1] then
					EditUnitCmdDesc(unitID, cmdDescID, {disabled = false, params = EMPTY_TABLE})
				end
			end
		end
	end
end

local function ShowOmniMenu(unitID, tOrF)
	for i, cmdDesc in ipairs(GetUnitCmdDescs(unitID)) do
		if cmdDesc.id == CMD_MENU_OMNI then
			EditUnitCmdDesc(unitID, i, {hidden = not tOrF})
		elseif menuCmdIDs[cmdDesc.id] then
			if cmdDesc.action == "menuammo" then
				EditUnitCmdDesc(unitID, i, {hidden = false})
			else
				EditUnitCmdDesc(unitID, i, {hidden = tOrF})
			end
		end
	end
end

local function ShowOmniOptions(unitID, mechDefID, name, tOrF)
	-- always clear the old ones first, or choosing the omni menu again would list every config twice
	for config, cmdDesc in pairs(omniConfigs[name]) do
		local i = FindUnitCmdDesc(unitID, cmdDesc.id)
		if i then -- only remove if we find it, otherwise find can be nil but remove still works
			RemoveUnitCmdDesc(unitID, i)
		end
	end
	if tOrF then
		for i, letter in ipairs(omniOrder) do
			local cmdDesc = omniConfigs[name][letter]
			if cmdDesc and cmdDesc.id ~= -mechDefID then
				InsertUnitCmdDesc(unitID, cmdDesc)
			end
		end
		CheckOmniOptions(unitID, GetUnitTeam(unitID))
	end
end

local function SetMechBayLevel(unitID, level)
	mechBays[unitID] = level
	if level == 1 then
		for i, cmdDesc in ipairs(menuCmdDescs) do
			InsertUnitCmdDesc(unitID, START_POSITION + 1 +i, cmdDesc) -- +1 for Sell
		end
		local transporting = GetUnitIsTransporting(unitID)
		local mechID = transporting and transporting[1]
		local omni = false
		if mechID then
			omni = omniCache[GetUnitDefID(mechID)] ~= nil
			ShowOmniMenu(unitID, omni)
		end
	elseif level == 3 then -- Harden the mechbay
		--EditUnitCmdDesc(unitID, SCRAP_POSITION, {disabled = false})
	end
end
GG.SetMechBayLevel = SetMechBayLevel

local function ShowModsByType(unitID, modType, mechID)
	local cmdID = modType and GetCmdID("CMD_MENU_" .. modType:upper())
	local mechDefID = mechID and GetUnitDefID(mechID)
	if mechDefID == CRATE_ID then return end
	for i, cmdDesc in ipairs(GetUnitCmdDescs(unitID)) do
		local cmdDescID = cmdDesc.id
		if not mechID then
			local hide = (cmdDescID > 0 -- not a support vehicle
						and GG.appDefTypes[cmdDescID] ~= "upgrades" -- not the upgrade buttons
						and cmdDescID ~= GetCmdID("CMD_MECHBAY_GETOUT")
						and cmdDescID ~= GetCmdID("CMD_MECHBAY_SELLMECH"))
						or 
						(cmdDescID < 0 
						and omniCache[-cmdDescID] ~= nil)
			EditUnitCmdDesc(unitID, i, {hidden = hide})
		elseif cmdDescID == cmdID then
			EditUnitCmdDesc(unitID, i, {texture = 'bitmaps/ui/selected.png'})
		elseif menuCmdIDs[cmdDescID] and menuCmdIDs[cmdDescID] ~= CMD_MENU_OMNI then 
			EditUnitCmdDesc(unitID, i, {texture = 'bitmaps/ui/filter.png'})
		elseif GG.appDefTypes[cmdDescID] == "mods" and not hiddenMods[mechDefID][cmdDescID] then
			EditUnitCmdDesc(unitID, i, {hidden = GG.appDefs[cmdDesc.id].menu ~= modType}) -- eww
		elseif cmdDescID < 0 then -- support vehicles
			EditUnitCmdDesc(unitID, i, {hidden = true})
		end
	end
	if mechID and mechBays[unitID] and omniCache[mechDefID] then
		ShowOmniOptions(unitID, mechDefID, omniCache[mechDefID], modType == "omni")
	end
end

local function RemoveTransportCmds(unitID)
	local toRemove = {CMD.LOAD_UNITS, CMD.UNLOAD_UNITS}
	for _, cmdID in pairs(toRemove) do
		local cmdDescID = Spring.FindUnitCmdDesc(unitID, cmdID)
		if cmdDescID then
			Spring.RemoveUnitCmdDesc(unitID, cmdDescID)
		end
	end
end

-- Whether a support vehicle can be sent to this Mech
local function IsSupportTarget(unitID, mechID)
	return mechID and Spring.ValidUnitID(mechID) and not Spring.GetUnitIsDead(mechID) and GG.mechCache[GetUnitDefID(mechID)]
		and Spring.GetUnitAllyTeam(mechID) == Spring.GetUnitAllyTeam(unitID) and not Spring.GetUnitTransporter(mechID)
end

local function SupportState(unitID)
	return Spring.GetUnitRulesParam(unitID, "support_state") or 0
end

local function CallSupport(unitID, func, ...)
	local env = GetScriptEnv(unitID)
	return CallAsUnit(unitID, env[func], ...)
end

function gadget:UnitCreated(unitID, unitDefID, teamID, builderID)
	if unitDefID == MECHBAY_ID then
		RemoveTransportCmds(unitID)
		InsertUnitCmdDesc(unitID, GET_OUT_POSITION, getOutCmdDesc)
		InsertUnitCmdDesc(unitID, SELL_POSITION, sellMechCmdDesc)
		SetMechBayLevel(unitID, 1)
		ShowModsByType(unitID, "none", nil) -- don't show any mods until a mech gets in
	elseif GG.dropShipCache[unitDefID] == "mech" then -- Mechs are sent to it, it doesn't fetch them
		for _, cmdID in pairs({CMD.LOAD_UNITS, CMD.UNLOAD_UNITS}) do
			local cmdDescID = FindUnitCmdDesc(unitID, cmdID)
			if cmdDescID then RemoveUnitCmdDesc(unitID, cmdDescID) end
		end
	elseif supportDescs[unitDefID] then
		GG.ChangeSupportLance(teamID, unitID, 1)
		RemoveTransportCmds(unitID)
		GG.ClearDefaultCmds(unitID)
		GG.AddSupportCmds(unitID, supportDescs[unitDefID])
	end
end

function gadget:UnitDestroyed(unitID, unitDefID, teamID)
	mechBays[unitID] = nil
	supportJobs[unitID] = nil
	boardGoals[unitID] = nil
	if supportDescs[unitDefID] then
		if Spring.GetUnitRulesParam(unitID, "support_ring") == 1 then GG.KillDecals("support" .. unitID) end
		GG.ChangeSupportLance(teamID, unitID, -1)
	end
end

function gadget:UnitLoaded(unitID, unitDefID, unitTeam, transportID, transportTeam)
	if mechBays[transportID] and mechBays[transportID] >= 1 and unitDefID ~= CRATE_ID then
		-- update mod status for this mech
		GG.UpdateUnitApps(transportID, unitDefID, "mods")
		ShowModsByType(transportID, currMenu[unitID] or "chassis", unitID)
		-- hide irrelevant mods
		for cmdID in pairs(hiddenMods[unitDefID]) do
			EditUnitCmdDesc(transportID, FindUnitCmdDesc(transportID, cmdID), {hidden = true})
		end
		ShowOmniMenu(transportID, omniCache[unitDefID] ~= nil)
	end
end

function gadget:UnitUnloaded(unitID, unitDefID, unitTeam, transportID, transportTeam)
	if mechBays[transportID] and mechBays[transportID] >= 1 then
		-- reset menu
		if omniCache[unitDefID] then
			ShowOmniMenu(transportID, false)
		end
		GG.UpdateUnitApps(transportID, unitDefID, "mods")
		ShowModsByType(transportID, "none", nil)
	end
end


function gadget:UnitGiven(unitID, unitDefID, newTeam, oldTeam)
	if mechBays[unitID] then
		ShowModsByType(unitID, "none", nil)	
	elseif supportDescs[unitDefID] then
		GG.ChangeSupportLance(newTeam, unitID, 1)
		GG.ChangeSupportLance(oldTeam, unitID, -1)
	end
end

function gadget:AllowCommand(unitID, unitDefID, teamID, cmdID, cmdParams, cmdOptions)
	if cmdID == CMD.LOAD_ONTO and GG.dropShipCache[GetUnitDefID(cmdParams[1] or -1) or -1] == "mech" then
		OrderAboard(unitID, unitDefID, teamID, cmdParams[1], cmdOptions)
		return false
	elseif GG.dropShipCache[unitDefID] == "mech" then
		if cmdID == getOutCmdDesc.id then
			CallAsUnit(unitID, GetScriptEnv(unitID).GetOut)
			return false
		elseif cmdID == sellMechCmdDesc.id then -- only those in for repairs, not what it brought from orbit
			local cBills = 0
			for _, mechID in ipairs(CallAsUnit(unitID, GetScriptEnv(unitID).TakeForSale)) do
				cBills = cBills + SalePrice(mechID)
				DestroyUnit(mechID, false, true)
			end
			if cBills > 0 then
				GG.ChangeTeamResource(teamID, "cbills", cBills)
				GG.PlaySoundForTeam(teamID, "Chaching", 10)
			end
			return false
		end
		return cmdID ~= CMD.LOAD_UNITS and cmdID ~= CMD.UNLOAD_UNITS and cmdID ~= CMD.UNLOAD_UNIT
	elseif unitDefID == MECHBAY_ID then
		if cmdID == getOutCmdDesc.id then
			env = GetScriptEnv(unitID)
			if env and env.script and env.script.TransportDrop then
				local transporting = GetUnitIsTransporting(unitID)
				if transporting then
					CallAsUnit(unitID, env.script.TransportDrop, transporting[1])
					return true
				end
			end
			return false
		elseif cmdID == sellMechCmdDesc.id then
			local transporting = GetUnitIsTransporting(unitID)
			if transporting[1] then
				local cBills = SalePrice(transporting[1])
				env = GetScriptEnv(unitID)
				CallAsUnit(unitID, env.script.TransportDrop, transporting[1])
				DestroyUnit(transporting[1], false, true)
				GG.ChangeTeamResource(teamID, "cbills", cBills)
				GG.PlaySoundForTeam(teamID, "Chaching", 10)
				return true
			end
			return false
		elseif cmdID == scrapMechCmdDesc.id then
			local transporting = Spring.GetUnitIsTransporting(unitID)
			if transporting[1] then
				local salvage = UnitDefs[GetUnitDefID(transporting[1])].customParams.tonnage * (modOptions and modOptions.scrap or 1)
				env = GetScriptEnv(unitID)
				CallAsUnit(unitID, env.script.TransportDrop, transporting[1])
				DestroyUnit(transporting[1], false, true)
				GG.ChangeTeamResource(teamID, "salvage", salvage)
				return true
			end
			return false
		elseif menuCmdIDs[cmdID] then
			env = GetScriptEnv(unitID)
			env.autoGetOut = false or GG.AI_TEAMS[teamID] -- don't disable autoGetOut if it is on an AI team
			currMenu[unitID] = menuCmdIDs[cmdID]
			local mechID = (GetUnitIsTransporting(unitID) or {})[1]
			ShowModsByType(unitID, menuCmdIDs[cmdID], mechID)
			--if mechID and omniCache[GetUnitDefID(mechID)] then
				--ShowOmniOptions(unitID, omniCache[GetUnitDefID(mechID)], cmdID == CMD_MENU_OMNI)
			--end
		elseif cmdID < 0 then 
			local transporting = GetUnitIsTransporting(unitID)
			if transporting[1] then  -- an omni config
				local cost = (IsNoCostEnabled() and 0) or tonumber(UnitDefs[-cmdID].customParams.omniswapcost or 5)
				if GG.GetTeamResource(teamID, "salvage") >= cost then
					GG.ChangeTeamResource(teamID, "salvage", -cost)
					local x,y,z = GetUnitPosition(unitID)
					local newID = CreateUnit(-cmdID, x,y,z, 0, teamID, false, false)
					local oldID = transporting[1]
					SetUnitExperience(newID, Spring.GetUnitExperience(oldID))
					SetUnitHealth(newID, Spring.GetUnitHealth(oldID))
					GG.CloneMechApps(oldID, Spring.GetUnitDefID(oldID), newID, -cmdID)
					env = GetScriptEnv(unitID)
					CallAsUnit(unitID, env.script.TransportDrop, transporting[1])
					DestroyUnit(oldID, false, true)
					CallAsUnit(unitID, env.script.TransportPickup, newID)
					ShowModsByType(unitID, currMenu[unitID], newID)
					GG.ChangeTeamResource(teamID, "tonnage", -UnitDefs[-cmdID].customParams.tonnage)
					CheckOmniOptions(unitID, teamID, cmdID)
				else
					SendMessageToTeam(teamID, "Insufficient salvage!")
					GG.PlaySoundForTeam(teamID, "bb_insufficient_salvage", 1)
				end
			end
		end
	elseif supportDescs[unitDefID] then -- a support vehicle
		local repair = cmdID == CMD_FIELDREPAIR
		local resupply = cmdID == CMD_RESUPPLY 
		local state = SupportState(unitID)
		if repair or resupply then
			-- only Savior can FIELDREPAIR, only J27 can RESUPPLY
			if state > 0 or not (repair and unitDefID == SAVIOR_ID or resupply and unitDefID == J27_ID) then return false end
			local targetID = cmdParams[1]
			if not IsSupportTarget(unitID, targetID) then return false end
			local reason = CallSupport(unitID, "WhyNotSupport", targetID)
			if reason then
				SendMessageToTeam(teamID, reason)
				return false
			end
			if not cmdOptions.shift then supportJobs[unitID] = nil end
		elseif cmdID == CMD.STOP then
			supportJobs[unitID] = nil
			CallSupport(unitID, "StopJob")
		elseif cmdID == deployCmdDesc.id then
			if state > 0 then return false end
			if unitDefID == J27_ID and Spring.GetUnitRulesParam(unitID, "support_crates") == 0 then
				SendMessageToTeam(teamID, "J-27 is out of ammunition crates")
				return false
			end
			CallSupport(unitID, "Deploy")
		elseif cmdID == undeployCmdDesc.id then
			if state ~= 2 then return false end
			CallSupport(unitID, "UnDeploy")
		elseif cmdID == getOutCmdDesc.id then
			if unitDefID ~= SAVIOR_ID or not (GetUnitIsTransporting(unitID) or {})[1] then return false end
			CallAsUnit(unitID, GetScriptEnv(unitID).script.TransportDrop)
		elseif cmdID == CMD.LOAD_UNITS or cmdID == CMD.UNLOAD_UNITS or cmdID == CMD.UNLOAD_UNIT then
			return false -- the Mechs come to it
		elseif state > 0 and notWhileDeployed[cmdID] then
			return false
		elseif cmdID == CMD_SET_BASE then
			local yardID = cmdParams[1]
			if mechBays[yardID] then -- it is a bay, afterall
				GG.AssociateSupport(yardID, teamID, unitID)
				return true
			end
			return false
		end
	elseif cmdID == CMD.LOAD_ONTO and GetUnitDefID(cmdParams[1]) == SAVIOR_ID then
		if not GG.mechCache[unitDefID] then return false end
		if SupportState(cmdParams[1]) ~= 2 then
			SendMessageToTeam(teamID, "That Savior is not deployed")
			return false
		end
	end
	return true
end

function gadget:CommandFallback(unitID, unitDefID, teamID, cmdID, cmdParams, cmdOptions)
	if cmdID == CMD_FIELDREPAIR or cmdID == CMD_RESUPPLY then
		local targetID = cmdParams[1]
		local job = supportJobs[unitID]
		if not job or job.mechID ~= targetID then
			job = {mechID = targetID}
			supportJobs[unitID] = job
		end
		if job.deployed then -- a Savior, until it has folded up again
			if SupportState(unitID) > 0 then return true, false end
			supportJobs[unitID] = nil
			return true, true
		elseif not IsSupportTarget(unitID, targetID) then
			supportJobs[unitID] = nil
			return true, true
		end
		local n = GetGameFrame()
		if Spring.GetUnitSeparation(unitID, targetID, true) < SUPPORT_DIST + (job.near and 20 or 0) then -- close enough
			if cmdID == CMD_FIELDREPAIR then -- it unfolds, then its script fetches the Mech
				CallSupport(unitID, "Deploy", targetID)
				job.deployed = true
				return true, false
			end
			if not job.near then
				job.near = true
				Spring.ClearUnitGoal(unitID)
			end
			local done = CallSupport(unitID, "SupplyMech", targetID, math.min(n - (job.frame or n), 30) / 30)
			job.frame = n
			if done then supportJobs[unitID] = nil end
			return true, done
		else -- not close enough yet, keep going
			job.near = false
			local x,y,z = Spring.GetUnitBasePosition(targetID)
			if not job.x or (x - job.x)^2 + (z - job.z)^2 > 900 or n > job.goalFrame + 60 then
				job.x, job.z, job.goalFrame = x, z, n
				Spring.SetUnitMoveGoal(unitID, x, y, z, SUPPORT_DIST - 20)
			end
			return true, false
		end
	elseif cmdID == CMD_BOARD then
		local shipID = cmdParams[1]
		local env = Spring.ValidUnitID(shipID) and not Spring.GetUnitIsDead(shipID) and GetScriptEnv(shipID)
		local x, z
		if env and env.Boarding and not Spring.GetUnitTransporter(unitID) then
			x, z = CallAsUnit(shipID, env.Boarding, unitID)
		end
		local last = boardGoals[unitID]
		if not x then -- it left, there is no way in, or this Mech is aboard
			boardGoals[unitID] = nil
			if last and not Spring.GetUnitTransporter(unitID) then Spring.ClearUnitGoal(unitID) end
			return true, true
		end
		if not last or math.abs(last[1] - x) + math.abs(last[2] - z) > 4 or GetGameFrame() - last[3] > 45 then
			boardGoals[unitID] = {x, z, GetGameFrame()}
			Spring.SetUnitMoveGoal(unitID, x, Spring.GetGroundHeight(x, z), z, BOARD_GOAL)
		end
		return true, false
	end
end

function gadget:GameFrame(n)
	if n % 30 == 5 then -- once a second
		for mechBayID, level in pairs(mechBays) do
			local teamID = GetUnitTeam(mechBayID) -- TODO: cache this, we no longer need level here
			GG.CheckBuildOptions(mechBayID, teamID, GG.remainingSupportSlots[teamID])
			CheckOmniOptions(mechBayID, teamID)
		end
	end
end

function gadget:Initialize()
	GetScriptEnv = Spring.UnitScript.GetScriptEnv
	CallAsUnit = Spring.UnitScript.CallAsUnit
	for _,unitID in ipairs(Spring.GetAllUnits()) do
		local teamID = Spring.GetUnitTeam(unitID)
		local unitDefID = Spring.GetUnitDefID(unitID)
		gadget:UnitCreated(unitID, unitDefID, teamID)
	end
	local modInclude = VFS.Include("LuaRules/Configs/perk_defs.lua")["mods"]
	for unitDefID in pairs(GG.mechCache) do
		local unitDef = UnitDefs[unitDefID]
		if unitDef.customParams.omni then
			local config = unitDef.name:sub(-1)
			local name = unitDef.name:sub(1,-2)
			omniCache[unitDefID] = name
			omniConfigs[name] = omniConfigs[name] or {}
			omniConfigs[name][config] = {
				id = -unitDef.id, 
				tooltip = unitDef.humanName .. "\n" .. unitDef.tooltip .. "\n" .. COLOURS.salvage .. "Salvage cost: " .. tonumber(unitDef.customParams.omniswapcost or 5), 
				action = "omniswap",--name..config,
			}
		end
		hiddenMods[unitDefID] = {} 
		for i, modDef in ipairs(modInclude) do
			-- ...check if the perk is valid and cache the result
			local show = modDef.applyTo(unitDefID)
			if not show then
				hiddenMods[unitDefID][modDef.cmdDesc.id] = true
			end
		end
	end
	Spring.AssignMouseCursor("Resupply", "cursorrearm")
	Spring.SetCustomCommandDrawData(CMD_RESUPPLY, "Resupply", {1,0.7,0.9,0.8}, true)
	Spring.SetCustomCommandDrawData(CMD_FIELDREPAIR, "repair", {1,0.7,0.9,0.8}, true)
	Spring.SetCustomCommandDrawData(CMD_BOARD, CMD.LOAD_ONTO, {0.3,1,0.3,0.8}, true)
end

else
--	UNSYNCED

local J27_ID = UnitDefNames["j27"].id
local SAVIOR_ID = UnitDefNames["savior"].id
local MECH_ACTIONS = {[J27_ID] = "support_resupply", [SAVIOR_ID] = "support_repair"}
local mechCmds = {} -- [unitDefID] = cmdID of that action

-- With only J-27s or only Saviors selected, clicking on a friendly Mech sends them to it
function gadget:DefaultCommand(targetType, targetID)
	local selected = Spring.GetSelectedUnits()
	local supportDefID = selected[1] and Spring.GetUnitDefID(selected[1])
	local action = MECH_ACTIONS[supportDefID]
	if not action then return end
	local mobile = false
	for _, unitID in ipairs(selected) do
		if Spring.GetUnitDefID(unitID) ~= supportDefID then return end
		mobile = mobile or (Spring.GetUnitRulesParam(unitID, "support_state") or 0) == 0
	end
	if targetType ~= "unit" then return end -- let engine handle it
	local targetDef = UnitDefs[Spring.GetUnitDefID(targetID) or -1]
	if not Spring.IsUnitAllied(targetID) then return end
	if not (mobile and targetDef and targetDef.customParams.baseclass == "mech") then return CMD.MOVE end
	if not mechCmds[supportDefID] then
		for _, cmdDesc in ipairs(Spring.GetUnitCmdDescs(selected[1]) or {}) do
			if cmdDesc.action == action then mechCmds[supportDefID] = cmdDesc.id end
		end
	end
	return mechCmds[supportDefID]
end

end