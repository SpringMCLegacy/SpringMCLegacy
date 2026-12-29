function gadget:GetInfo()
	return {
		name = "Unit - Abilities",
		desc = "Unit Special Abilities",
		author = "FLOZi (C. Lawrence)",
		date = "01/08/2014",
		license = "GNU GPL v2",
		layer = 5,
		enabled = true
	}
end

if (gadgetHandler:IsSyncedCode()) then
--SYNCED

-- Localisations
local activeRunToggles = {}

-- Synced Read
local GetUnitCmdDescs 		= Spring.GetUnitCmdDescs

-- Synced Ctrl
local EditUnitCmdDesc		= Spring.EditUnitCmdDesc
local InsertUnitCmdDesc		= Spring.InsertUnitCmdDesc
local FindUnitCmdDesc		= Spring.FindUnitCmdDesc

-- Unsynced Ctrl

-- Constants

local CMD_RUN_TOGGLE = GG.CustomCommands.GetCmdID("CMD_RUN_TOGGLE")

local CMD_FLUSH = GG.CustomCommands.GetCmdID("CMD_FLUSH")
local coolantUnitDefs = {}
local coolantUnits = {}
local autoCoolantUnits = {}
GG.autoCoolantUnits = autoCoolantUnits
-- Variables

local function EnableCoolantFlush(unitID, tOrF)
	coolantUnits[unitID] = tOrF
	--EditUnitCmdDesc(unitID, FindUnitCmdDesc(unitID, CMD_FLUSH), {disabled = not tOrF})
end
GG.EnableCoolantFlush = EnableCoolantFlush

local function EnableAutoCoolant(unitID, tOrF)
	autoCoolantUnits[unitID] = tOrF
end
GG.EnableAutoCoolant = EnableAutoCoolant

local CMD_RUN = GG.CustomCommands.GetCmdID("CMD_RUNFAST")
local runCmdDesc = {
	id = GG.CustomCommands.GetCmdID("CMD_RUNFAST"),
	name = 'run',
	action = 'run',
	type	= CMDTYPE.ICON_MAP,
	cursor	= "run",
}

local function ChangeMoveData(unitDefID, mult)
	local ud = UnitDefs[unitDefID]
	return {
		turnRate = ud.turnRate * mult,
		accRate = ud.maxAcc * mult,
		decRate = ud.maxDec * (mult > 1 and mult or 100), -- if we are slowing down, we need to force deceleration from our higher velocity
		maxSpeed = ud.speed * mult,
		maxReverseSpeed = ud.rSpeed * (mult > 1 and 1 or mult), -- allow reducing reverse speed for damage but not increasing it for running
		maxWantedSpeed = ud.speed * mult,
	}
end

-- Walking: half of whatever speed the unit would otherwise have, for direct control
-- (unit_shooter_control.lua). SpeedChange still gets the full speeds, they are kept here.
local WALK_SPEED = 0.5
local SPEEDS = {"maxSpeed", "maxReverseSpeed", "maxWantedSpeed"}
local walking = {} -- [unitID] = {maxSpeed = , maxReverseSpeed = , maxWantedSpeed = , ending = true/nil}

local function WalkValues(unitID, values)
	local full, slowed = walking[unitID], {}
	for key, value in pairs(values) do slowed[key] = value end
	for _, key in ipairs(SPEEDS) do
		if values[key] then
			full[key] = values[key]
			slowed[key] = values[key] * WALK_SPEED
		end
	end
	return slowed
end

-- Jumps and shutdowns hold the unit with MoveCtrl; until then its speed can't be set.
local function EndWalking(unitID)
	local full = walking[unitID]
	if not full or not full.ending then return end
	if not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID) then
		walking[unitID] = nil
	elseif Spring.MoveCtrl.IsEnabled(unitID) then
		GG.Delay.DelayCall(EndWalking, {unitID}, 5)
	else
		full.ending = nil
		walking[unitID] = nil
		Spring.MoveCtrl.SetGroundMoveTypeData(unitID, full)
	end
end

local function SetWalking(unitID, on)
	local full = walking[unitID]
	if full then
		if on then
			full.ending = nil
		elseif not full.ending then
			full.ending = true
			EndWalking(unitID)
		end
	elseif on and not Spring.MoveCtrl.IsEnabled(unitID) then
		local data = Spring.GetUnitMoveTypeData(unitID)
		local values = {}
		for _, key in ipairs(SPEEDS) do values[key] = data[key] end
		walking[unitID] = {}
		Spring.MoveCtrl.SetGroundMoveTypeData(unitID, WalkValues(unitID, values))
	end
end
GG.SetWalking = SetWalking

function SpeedChange(unitID, unitDefID, mult, values)
	env = Spring.UnitScript.GetScriptEnv(unitID)
	if Spring.ValidUnitID(unitID) and not Spring.GetUnitIsDead(unitID) and env and not env.jumping and UnitDefs[unitDefID].speed > 0 then
		-- It shouldn't happen, but, to really nail it:
		Spring.MoveCtrl.Disable(unitID)
		--Spring.Echo("debug SpeedChange:", UnitDefs[unitDefID].name)
		values = values or ChangeMoveData(unitDefID, mult)
		if walking[unitID] then values = WalkValues(unitID, values) end
		if not pcall(Spring.MoveCtrl.SetGroundMoveTypeData, unitID, values) then
			Spring.Echo("unit_abilities debug:", unitDefID, unitDefID and UnitDefs[unitDefID].name) -- fw_spider_sdr7m, la_starslayer_sty3c called 6 times in a frame? JJ after perking?
		end
	end
end
GG.SpeedChange = SpeedChange

function gadget:Initialize()
	-- Support /luarules reload
	for _,unitID in ipairs(Spring.GetAllUnits()) do
		local teamID = Spring.GetUnitTeam(unitID)
		local unitDefID = Spring.GetUnitDefID(unitID)
		gadget:UnitCreated(unitID, unitDefID, teamID)
	end
	-- centralise key bindings
	Spring.SendCommands({"bind c flush"})
	Spring.SendCommands({"bind v runtoggle"})
	Spring.SendCommands({"bind j jump"})
	Spring.SendCommands({"bind t turn"})
	Spring.SendCommands({"bind r onoff"})
	-- holding H is for moving the HUD's panels (LuaUI/rml/mcl_rml.lua)
	Spring.SendCommands({"unbind Any+h sharedialog"})
	Spring.SendCommands({"bind Shift+h sharedialog"})
	Spring.SendCommands({"bind y settarget"})
	Spring.SendCommands({"bind w wait"})
	Spring.SendCommands({"bind alt+t track"})
	Spring.SendCommands({"unbindkeyset ctrl+c"})
	Spring.SendCommands({"bind ctrl+c select AllMap+_NameContain_Dropzone+_ClearSelection_SelectOne+'"})
	Spring.SendCommands({"unbindkeyset ctrl+s"})
	Spring.SendCommands({"bind ctrl+s submit_order"})
	Spring.SendCommands({"unbindkeyset ctrl+x"})
	Spring.SendCommands({"bind ctrl+x menunext"})
	Spring.SendCommands({"unbindkeyset ctrl+z"})
	Spring.SendCommands({"bind ctrl+z menuprevious"})
	--Spring.AssignMouseCursor("run", "cursorrun", true, false)
	--Spring.SetCustomCommandDrawData(CMD_RUN, "run", {1,0.5,0,.8})
end
	

function gadget:AllowCommand(unitID, unitDefID, teamID, cmdID, cmdParams, cmdOptions)
	if GG.mechCache[unitDefID] then
		if cmdID == CMD_RUN then
			--Spring.Echo("Tramps like us, baby we were borrrn to ruuun!")
			env = Spring.UnitScript.GetScriptEnv(unitID)
			Spring.UnitScript.CallAsUnit(unitID, env.Run, true)
			--SpeedChange(unitID, unitDefID, 1.5)
			--Spring.SetUnitMoveGoal(unitID, cmdParams[1], cmdParams[2], cmdParams[3], 50, 1.5)
			return false
		elseif cmdID == CMD.MOVE then
			--Spring.Echo("Harold Bishop power walk")
			env = Spring.UnitScript.GetScriptEnv(unitID)
			Spring.UnitScript.CallAsUnit(unitID, env.Run, false)
			--SpeedChange(unitID, unitDefID, 1)
			return true
		elseif cmdID == CMD_RUN_TOGGLE then
			--Spring.Echo("CMD_RUN_TOGGLE: recieved")
			local super = Spring.GetUnitRulesParam(unitID, "supercharger") 
			local masc = Spring.GetUnitRulesParam(unitID, "masc")
			--Spring.Echo("unit_abilities.lua CMD_RUN_TOGGLE", UnitDefs[unitDefID].name, super, masc)
			if super or masc then
				env = Spring.UnitScript.GetScriptEnv(unitID)
				if cmdParams[1] == 1 then--and not activeRunToggles[unitID] then -- toggle on
					--Spring.Echo("CMD_RUN_TOGGLE: set on")
					--[[if (Spring.GetUnitRulesParam(unitID, "excess_heat") or 0) > 0 then
						return false -- don't allow overheated mechs to toggle on
					end]]	
					activeRunToggles[unitID] = true
				elseif activeRunToggles[unitID] then -- toggle off
					--Spring.Echo("CMD_RUN_TOGGLE: set off")
					activeRunToggles[unitID] = false
				end
				if masc then
					Spring.UnitScript.CallAsUnit(unitID, env.EnableMASC, activeRunToggles[unitID])
				end
				if super then
					Spring.UnitScript.CallAsUnit(unitID, env.EnableSuperCharger, activeRunToggles[unitID])
				end
				local paramsToUse = ((super and masc) and GG.superMASCParams) 
							or (super and GG.superChargerParams)
							or (masc and GG.mascParams)
				paramsToUse[1] = cmdParams[1]
				EditUnitCmdDesc(unitID, FindUnitCmdDesc(unitID, CMD_RUN_TOGGLE), { params = paramsToUse})
				return true
			else 
				return false 
			end
		elseif cmdID == CMD_FLUSH then 
			if coolantUnits[unitID] then
				env = Spring.UnitScript.GetScriptEnv(unitID)
				Spring.UnitScript.CallAsUnit(unitID, env.FlushCoolant)
			end
			return false -- don't clear other commands in the queue
		end
	end
	return true
end

else
-- UNSYNCED
return false end