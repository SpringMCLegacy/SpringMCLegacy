function gadget:GetInfo()
	return {
		name = "Game - Radar",
		desc = "Controls unit sensors including LOS sectors, radar and jammers",
		author = "FLOZi (C. Lawrence)",
		date = "02/02/2011",
		license = "GNU GPL v2",
		layer = 3, -- must be after lus_helper
		enabled = true,
	}
end

if (gadgetHandler:IsSyncedCode()) then
--SYNCED

-- Localisations
local modOptions = Spring.GetModOptions()

local DelayCall = GG.Delay.DelayCall
local SetUnitRulesParam	= Spring.SetUnitRulesParam
-- Synced Read
local GetGameFrame 						= Spring.GetGameFrame
local GetTeamInfo						= Spring.GetTeamInfo
local GetTeamList						= Spring.GetTeamList
local GetUnitAllyTeam					= Spring.GetUnitAllyTeam
local GetUnitIsActive 					= Spring.GetUnitIsActive
local GetUnitIsDead 					= Spring.GetUnitIsDead
local GetUnitLosState					= Spring.GetUnitLosState
local GetUnitPiecePosDir 				= Spring.GetUnitPiecePosDir
local GetUnitPosErrorParams				= Spring.GetUnitPosErrorParams
local GetUnitPosition					= Spring.GetUnitPosition
local GetUnitRulesParam					= Spring.GetUnitRulesParam
local GetUnitTransporter				= Spring.GetUnitTransporter
local GetUnitsInCylinder				= Spring.GetUnitsInCylinder
local TraceRayGroundBetweenPositions	= Spring.TraceRayGroundBetweenPositions
local ValidUnitID						= Spring.ValidUnitID
-- Synced Ctrl
local EditUnitCmdDesc					= Spring.EditUnitCmdDesc
local FindUnitCmdDesc 					= Spring.FindUnitCmdDesc
local InsertUnitCmdDesc					= Spring.InsertUnitCmdDesc
local RemoveUnitCmdDesc					= Spring.RemoveUnitCmdDesc
local SetUnitCOBValue					= Spring.SetUnitCOBValue
local SetUnitLosMask 					= Spring.SetUnitLosMask
local SetUnitLosState 					= Spring.SetUnitLosState
local SetUnitPosErrorParams				= Spring.SetUnitPosErrorParams
local SetUnitRulesParam					= Spring.SetUnitRulesParam
local SetUnitSensorRadius				= Spring.SetUnitSensorRadius
-- Unsynced Ctrl
-- Constants

local FRAME_FUDGE = 16
local NO_ENGINE_DRIFT = 1000000 -- slow updates until the engine picks a radar error by itself
local SECTOR_RADIUS = tonumber(modOptions and modOptions.sectorrange or 1000)

local mobileUnitDefs = {}
local mobileUnits = {}
local aeroUnits = {}
local visionCache = {} -- visionCache[unitDefID] = {x = sectorVectorX, z = sectorVectorZ, sight = lastWeaponNum}
GG.visionCache = visionCache
for unitDefID, unitDef in pairs(UnitDefs) do
	local cp = unitDef.customParams
	if cp.sectorangle then
		local angle = tonumber(cp.sectorangle) -- defaults in unitdefs_post
		local s1x, s1z = GG.Vector.SectorVectorsFromAngle(math.rad(angle), unitDef.losRadius)
		visionCache[unitDefID] = {
			x = s1x,
			z = s1z,
			sight = #unitDef.weapons, -- always make the sight weapon the last one
			losHeight = unitDef.losHeight,
			radarHeight = unitDef.radarHeight,
		}
		mobileUnitDefs[unitDefID] = true
	elseif cp.baseclass == "vehicle" then
		mobileUnitDefs[unitDefID] = true
	elseif unitDef.name == "noise" then
		mobileUnitDefs[unitDefID] = true
	end
end

-- Variables
local inRadarUnits = {}
local outRadarUnits = {}
local inAutoLos = {}

local unitSectorRadii = {} -- unitSectorRadii[unitID] = length
GG.unitSectorRadii = unitSectorRadii
local allyJammers = {} -- allyJammers[allyTeam][unitID] = radius
GG.allyJammers = allyJammers
local allyBAPs = {} -- allyBAPs[allyTeam][unitID] = radius
GG.allyBAPs = allyBAPs
local jammerCache = {} -- unitID = true
GG.jammerCache = jammerCache
local angels = {} -- angels[unitID] = true
GG.angels = angels
local bloodHounds ={}
GG.bloodHounds = bloodHounds

local allyTeams = Spring.GetAllyTeamList()
local numAllyTeams = #allyTeams
local teamsInAllyTeams = {}
local livingTeams = GetTeamList()
local deadTeams = {}
local allyTeamMechs = {}

local sectorUnits = {}
local prevSectorUnits = {}
for i = 1, numAllyTeams do
	local allyTeam = allyTeams[i]
	inAutoLos[allyTeam] = {}
	inRadarUnits[allyTeam] = {}
	outRadarUnits[allyTeam] = {}
	allyJammers[allyTeam] = {}
	allyBAPs[allyTeam] = {}
	teamsInAllyTeams[allyTeam] = GetTeamList(allyTeam)
	sectorUnits[allyTeam] = {}
	prevSectorUnits[allyTeam] = {}
	allyTeamMechs[allyTeam] = {}
end

local narcUnits = {}
local bapUnits = {} -- bapUnits[unitID] = {gameframe, allyTeam}
local ecmUnits = {} -- ecmUnits[unitID] = {gameframe, allyTeam}
local eccmUnits = {} -- eccmUnits[unitID] = {gameframe, allyTeam}, inside an enemy ECM bubble
local emitters = {} -- emitters[allyTeam][unitID] = {x, z, radius, angel}, ECM at work this frame

-- cache los tables (table creation is expensive!)
local prevLosTrue = {prevLos = true, contRadar=true}
local prevLosOnly = {los = false, prevLos = true, radar = false, contRadar = true}
local losTrue = {los = true}
local losFalseRestTrue = {los = false, prevLos = true, radar = true, contRadar = true}
local fullLOS = {los = true, prevLos = true, radar = true, contRadar = true}
local engineControl = {los = false, prevLos = true, radar = false, contRadar = true}

local function GetUnitUnderJammer(unitID)
	return (GetUnitRulesParam(unitID, "FRIENDLY_ECM") or 0) + FRAME_FUDGE >= GetGameFrame() 
end
GG.GetUnitUnderJammer = GetUnitUnderJammer

-- inside an enemy ECM bubble. Not the same as showing the ECM effect (ENEMY_ECM), which a unit
-- with a probe also does at a distance
local function GetUnitUnderECCM(unitID)
	return eccmUnits[unitID] ~= nil or (GetUnitRulesParam(unitID, "ECM_POD") or 0) >= GetGameFrame()
end
GG.GetUnitUnderECCM = GetUnitUnderECCM

local function CoverWithECM(unitID, n, allyTeam, angel)
	local info = ecmUnits[unitID]
	if info and info[1] == n and info[3] then return end -- Angel ECM beats Guardian ECM where both reach
	SetUnitRulesParam(unitID, "FRIENDLY_ECM", n, {inlos = true})
	ecmUnits[unitID] = {n, allyTeam, angel}
end

local function ShowECM(unitID, n)
	if (GetUnitRulesParam(unitID, "ENEMY_ECM") or 0) < n then -- a Narc ECM pod sets it ahead
		SetUnitRulesParam(unitID, "ENEMY_ECM", n, {inlos = true})
	end
end

-- helper functions for LUS
local function SetUnitSectorRadius(unitID, mult)
	unitSectorRadii[unitID] = unitSectorRadii[unitID] * mult
	SetUnitRulesParam(unitID, "sectorradius", unitSectorRadii[unitID])
end
GG.SetUnitSectorRadius = SetUnitSectorRadius

local function SetUnitECMRadius(unitID, mult, absolute, pieceNum)
	local allyTeam = GetUnitAllyTeam(unitID)
	local newValue = absolute or ((allyJammers[allyTeam][unitID] or 500) * (mult or 1))
	allyJammers[allyTeam][unitID] = newValue
	jammerCache[unitID] = true
	SetUnitSensorRadius(unitID, "radarJammer", newValue)
	--GG.ECMBubble(unitID, pieceNum or 1, newValue) -- TODO: disabled as luarules lups does not follow unit visibility
	SetUnitRulesParam(unitID, "FXOFF", 0, {public = true})
end
GG.SetUnitECMRadius = SetUnitECMRadius

local function ResetLosStates(unitID, allyTeam) -- TODO:need to check los/radar status properly here rather than hard reset
	-- don't reset for turrets or outposts etc, they remain always visible once detected by whatever means
	if ValidUnitID(unitID) and not GetUnitIsDead(unitID) and mobileUnits[unitID] then
		--Spring.Echo("Reset los states for", unitID, UnitDefs[Spring.GetUnitDefID(unitID)].name)
		SetUnitLosMask(unitID, allyTeam, engineControl)
		SetUnitLosState(unitID, allyTeam, prevLosTrue)
	end
end	

local function NARC(unitID, allyTeam, duration)
	local narcFrame = GetGameFrame() + duration
	narcUnits[unitID] = {frame = narcFrame, allyTeam = allyTeam}
	SetUnitLosState(unitID, allyTeam, {los=true, prevLos=true, radar=true, contRadar=true} ) 
	SetUnitLosMask(unitID, allyTeam, {los=true, prevLos=false, radar=false, contRadar=false} )	
	-- Set rules param here so that widgets know the unit is NARCed, value points to the frame NARC runs out
	SetUnitRulesParam(unitID, "NARC", narcFrame, {inlos = true})
end
GG.NARC = NARC

local function DeNARC(unitID, allyTeam, force)
	if not GetUnitIsDead(unitID) and narcUnits[unitID] and (narcUnits[unitID].frame <= GetGameFrame() + 1 or force) then
		local silent = narcUnits[unitID].silent
		narcUnits[unitID] = nil
		-- unset rules param
		SetUnitRulesParam(unitID, "NARC", -1, {inlos = true})
		if not silent then ResetLosStates(unitID, allyTeam) end
	end
end
GG.DeNARC = DeNARC

-----------------------------------------
-- Stealth Armour
-----------------------------------------
-- Its own switch. On: the radar goes off and stays off, and the mech's ECM suite covers only itself.
-- An EMI hit (GG.ppcUnits) stops the ECM suite and with it the stealth, until it wears off.
local CMD_STEALTH = GG.CustomCommands.GetCmdID("CMD_STEALTH")
local stealthCmdDesc = {
	id = CMD_STEALTH,
	type = CMDTYPE.ICON_MODE,
	action = 'stealth',
	tooltip = "Stealth Armour hides this Mech with its ECM suite, and attackers are 50% less accurate. Keeps the radar off, so lock-on missiles can't be fired",
	params = {0, GG.Pad(10,"Stealth", "Off"), GG.Pad(10,"Stealth", "On")},
}
GG.stealthCmdDesc = stealthCmdDesc
local hasStealthMod = {} -- unitID = true
local stealthOn = {} -- unitID = {radar = true if it goes back on afterwards}
GG.stealthOn = stealthOn
GG.stealthActive = {} -- unitID = true, switched on and not knocked out by EMI

local switching = false
local function SetRadar(unitID, on)
	switching = true -- the engine gives the unit an order for it, which AllowCommand has to let through
	SetUnitCOBValue(unitID, COB.ACTIVATION, on and 1 or 0)
	switching = false
end

-- what the radar switch shows
local function ShowRadar(unitID, on, locked)
	local index = FindUnitCmdDesc(unitID, CMD.ONOFF)
	if not index then return end
	GG.onOffCmdDesc.params[1] = on and 1 or 0
	EditUnitCmdDesc(unitID, index, {params = GG.onOffCmdDesc.params, disabled = locked})
end

local function SetStealth(unitID, on)
	on = on and true or false
	if on == (stealthOn[unitID] ~= nil) then return end
	if on then
		stealthOn[unitID] = {radar = GetUnitIsActive(unitID)}
		GG.stealthActive[unitID] = not GG.ppcUnits[unitID] or nil
		SetRadar(unitID, false)
		ShowRadar(unitID, false, true)
	else
		local radar = stealthOn[unitID].radar
		stealthOn[unitID] = nil
		GG.stealthActive[unitID] = nil
		SetRadar(unitID, radar)
		ShowRadar(unitID, radar, false)
	end
	SetUnitRulesParam(unitID, "FXOFF", (on or GG.ppcUnits[unitID]) and 1 or 0, {public = true})
	local index = FindUnitCmdDesc(unitID, CMD_STEALTH)
	if index then
		stealthCmdDesc.params[1] = on and 1 or 0
		EditUnitCmdDesc(unitID, index, {params = stealthCmdDesc.params})
	end
end
GG.SetStealth = SetStealth

local function EnableStealth(unitID, tOrF)
	local index = FindUnitCmdDesc(unitID, CMD_STEALTH)
	if tOrF and not index then
		stealthCmdDesc.params[1] = 0
		InsertUnitCmdDesc(unitID, stealthCmdDesc)
		local menu = GG.currMenu[unitID]
		if menu then GG.ShowMechMenu(unitID, Spring.GetUnitDefID(unitID), menu) end
	elseif not tOrF then
		SetStealth(unitID, false)
		if index then RemoveUnitCmdDesc(unitID, index) end
	end
	hasStealthMod[unitID] = tOrF or nil
end
GG.EnableStealth = EnableStealth

local function UpdateStealth()
	for unitID in pairs(stealthOn) do
		GG.stealthActive[unitID] = not GG.ppcUnits[unitID] or nil
		-- dropships and mech bays switch the radar on when they let a mech out
		if GetUnitIsActive(unitID) then SetRadar(unitID, false) end
	end
end

function gadget:AllowCommand(unitID, unitDefID, teamID, cmdID, cmdParams, cmdOptions)
	if cmdID == CMD_STEALTH then
		if hasStealthMod[unitID] and GetUnitRulesParam(unitID, "shutdown") ~= 1 then
			SetStealth(unitID, cmdParams[1] == 1)
		end
		return false -- keep the command queue
	elseif GG.mechCache[unitDefID] and cmdID == CMD.ONOFF and not switching then
		if GetUnitRulesParam(unitID, "shutdown") == 1 or stealthOn[unitID] then return false end
		ShowRadar(unitID, cmdParams[1] == 1, false)
	end
	-- everything else
	return true
end

-----------------------------------------
-- Radar error: how far a radar blip, and with it the shots at it, may be off
-----------------------------------------
-- The engine moves blips by a vector of its own for each unit times a size for each ally team. The
-- vectors are steered from here, so every enemy of a unit sees the same movement.
local RADAR_ERROR = 32  -- elmos at most
local HIDDEN_ERROR = 96 -- elmos at most, for units only an Active Probe can find: radar off, ECM or stealth
local DRIFT_TIME = 110  -- frames a blip takes to drift to its next place (the engine's own: 225)
local DRIFT_CHECK = 5   -- frames between two looks at each unit
local drifting = {} -- unitID = {next = frame, hidden = bool}

local function IsHidden(unitID)
	if ecmUnits[unitID] then return true end
	return not GetUnitIsActive(unitID) and not aeroUnits[unitID]
end

local function UpdateDrift(n)
	for unitID in pairs(mobileUnits) do
		local drift = drifting[unitID]
		local hidden = IsHidden(unitID)
		if (not drift or n >= drift.next or hidden ~= drift.hidden) and ValidUnitID(unitID) then
			-- anywhere in the circle, all places as likely
			local angle = math.random() * 2 * math.pi
			local dist = math.sqrt(math.random()) * (hidden and HIDDEN_ERROR / RADAR_ERROR or 1)
			local tx, tz = math.cos(angle) * dist, math.sin(angle) * dist
			if drift then
				local x, y, z = GetUnitPosErrorParams(unitID)
				SetUnitPosErrorParams(unitID, x, y, z, (tx - x) / DRIFT_TIME, -y / DRIFT_TIME, (tz - z) / DRIFT_TIME, NO_ENGINE_DRIFT)
			else
				drift = {}
				drifting[unitID] = drift
				SetUnitPosErrorParams(unitID, tx, 0, tz, 0, 0, 0, NO_ENGINE_DRIFT)
			end
			drift.next = n + DRIFT_TIME
			drift.hidden = hidden
		end
	end
end

function gadget:Initialize()
	for i = 1, numAllyTeams do
		Spring.SetRadarErrorParams(allyTeams[i], RADAR_ERROR)
	end
end

local warnings = {
	[UnitDefNames["outpost_launcher"].id] = "bb_enemy_launcher_detected",
	[UnitDefNames["outpost_artillery"].id] = "bb_enemy_artillery_detected",
	[UnitDefNames["outpost_uplink"].id] = "bb_enemy_uplink_detected",
}

function gadget:UnitEnteredRadar(unitID, unitTeam, allyTeam, unitDefID)
	--Spring.Echo("UERadar:", unitID, unitTeam, UnitDefs[unitDefID].name)
	if not mobileUnitDefs[unitDefID] then
		-- statics are perma-visible
		if GG.outpostDefs[unitDefID] then
			Script.LuaRules.OutpostVisible(unitID, unitDefID, unitTeam, allyTeam)
		end
		DelayCall(SetUnitLosState, {unitID, allyTeam, fullLOS}, 1)
		DelayCall(SetUnitLosMask, {unitID, allyTeam, fullLOS}, 1) -- don't let engine update any los status
		local warning = warnings[unitDefID]
		if warning then
			local x,y,z = GetUnitPosition(unitID)
			for i, teamID in pairs(GetTeamList(allyTeam)) do
				GG.PlaySoundForTeam(teamID, warning, 1)
				SendToUnsynced("MESSAGE", teamID, x,y,z)
			end
		end
	end
end


function gadget:UnitEnteredLos(unitID, unitTeam, allyTeam, unitDefID)
	--Spring.Echo("UELOS:", unitID, unitTeam, UnitDefs[unitDefID].name)
	if mobileUnitDefs[unitDefID] and not sectorUnits[allyTeam][unitID] then
		inAutoLos[allyTeam][unitID] = true
	end
end

function gadget:UnitLeftLos(unitID, unitTeam, allyTeam, unitDefID)
	--Spring.Echo("ULLOS:", unitID, unitTeam, UnitDefs[unitDefID].name)
	if mobileUnitDefs[unitDefID] then
		inAutoLos[allyTeam][unitID] = nil
	end
end

function gadget:UnitCreated(unitID, unitDefID, teamID)
	local ud = UnitDefs[unitDefID]
	local jamRadius = ud.jammerRadius
	if jamRadius > 0 then
		local allyTeam = select(6, GetTeamInfo(teamID))
		SetUnitECMRadius(unitID, nil, jamRadius)
	end
	if ud.customParams.bap then
		local allyTeam = select(6, GetTeamInfo(teamID))
		allyBAPs[allyTeam][unitID] = Spring.GetUnitSensorRadius(unitID, "radar") -- can be perked! TODO: update this via perk side too
	end
	if mobileUnitDefs[unitDefID] then
		mobileUnits[unitID] = true
		aeroUnits[unitID] = ud.canFly or nil
	end
	if visionCache[unitDefID] then -- a mech or hturret... something with a sector!
		if not visionCache[unitDefID].cockpit then 
			visionCache[unitDefID].cockpit = GG.lusHelper[unitDefID].cockpit
			local losHeight = visionCache[unitDefID].losHeight
			local pieceMap = Spring.GetUnitPieceMap(unitID)
			if pieceMap.cockpit then
				local px, py, pz = Spring.GetUnitPiecePosition(unitID, pieceMap.cockpit)
				local mx, my, mz = Spring.GetUnitPiecePosition(unitID, pieceMap.torso or pieceMap.body or pieceMap.base)
				local pCent = (py-my-losHeight)/losHeight * 100
				if pCent > 5 then
					Spring.Echo("[game_radar.lua]", ud.name, "Unit losHeight is", losHeight, "but cockpit is at", py-my, "% error is ", pCent)
				end
			else
				Spring.Echo("[game_radar.lua", ud.name, "is in visionCache but does not have a cockpit piece?")
			end
		end
		unitSectorRadii[unitID] = SECTOR_RADIUS
		allyTeamMechs[GetUnitAllyTeam(unitID)][unitID] = visionCache[unitDefID]
	end
	for i = 1, numAllyTeams do
		local allyTeam = allyTeams[i]
		SetUnitLosMask(unitID, allyTeam, prevLosTrue)
		SetUnitLosState(unitID, allyTeam, prevLosTrue)
	end
end

function gadget:UnitDestroyed(unitID, unitDefID, teamID)
	for i = 1, numAllyTeams do
		local allyTeam = allyTeams[i]
		ResetLosStates(unitID, allyTeam) -- as called via UnitGiven too
		allyJammers[allyTeam][unitID] = nil
	end
	mobileUnits[unitID] = nil
	aeroUnits[unitID] = nil
	drifting[unitID] = nil
	eccmUnits[unitID] = nil
	narcUnits[unitID] = nil
	bapUnits[unitID] = nil
	ecmUnits[unitID] = nil
	jammerCache[unitID] = nil
	angels[unitID] = nil
	bloodHounds[unitID] = nil
	allyTeamMechs[GetUnitAllyTeam(unitID)][unitID] = nil
	SetUnitRulesParam(unitID, "FRIENDLY_ECM", 0)
	SetUnitRulesParam(unitID, "ENEMY_ECM", 0)
	-- armour
	GG.stealthActive[unitID] = nil
	stealthOn[unitID] = nil
	unitSectorRadii[unitID] = nil
	hasStealthMod[unitID] = nil
end

function gadget:UnitGiven(unitID, unitDefID, newTeam, oldTeam)
	local hadStealth = hasStealthMod[unitID]
	SetStealth(unitID, false)
	gadget:UnitDestroyed(unitID, unitDefID, oldTeam)
	hasStealthMod[unitID] = hadStealth
	gadget:UnitCreated(unitID, unitDefID, newTeam)
end

function gadget:GameFrame(n)
	UpdateStealth()
	-- reset any BAP'd units before re-checking los & radar states
	for bapped, data in pairs(bapUnits) do
		if data[1] < n - FRAME_FUDGE then
			if ValidUnitID(bapped) and not GetUnitIsDead(bapped) then
				ResetLosStates(bapped, data[2]) -- unit is no longer under BAP, need to reset to use rest of checks
			end
			bapUnits[bapped] = nil
		end
	end
	-- reset friendly ECM lists
	for ecmed, data in pairs(ecmUnits) do
		if data[1] < n - FRAME_FUDGE then
			ecmUnits[ecmed] = nil
		end
	end
	-- reset enemy ECCM lists
	for eccmed, data in pairs(eccmUnits) do
		if data[1] < n - FRAME_FUDGE then
			eccmUnits[eccmed] = nil
		end
	end	
	for i = 1, numAllyTeams do
		local allyTeam = allyTeams[i]
		-- Firstly all sector mechs
		for unitID, info in pairs(allyTeamMechs[allyTeam]) do
			if not inAutoLos[allyTeam][unitID] and ValidUnitID(unitID) and not GetUnitIsDead(unitID) and not GetUnitTransporter(unitID) then
				local x, _, z = GetUnitPosition(unitID)
				local inRadius = GetUnitsInCylinder(x, z, unitSectorRadii[unitID]) -- use current sensor radius here as perks can change it
				if not info.cockpit then Spring.Echo("Oh shit, ", UnitDefs[Spring.GetUnitDefID(unitID)].name, "seems to have no cockpit") else
					local v1x, v1z, v2x, v2z = GG.Vector.SectorVectorsFromUnitPiece(unitID, info.cockpit, info.x, info.z)
					for _, enemyID in pairs(inRadius) do -- may not actually be enemy? should check allyteam prior to this?
						local unitAllyTeam = GetUnitAllyTeam(enemyID)
						if enemyID ~= unitID and unitAllyTeam ~= allyTeam -- not an allied unit
						and mobileUnits[enemyID] -- is mobile
						and not GetUnitTransporter(enemyID) -- Not current in a dropship
						then
							local _, _, _, ex, ey, ez = GetUnitPosition(enemyID, true) -- midpos
							local inSector = GG.Vector.IsInsideSectorVector(ex, ez, x, z, v1x, v1z, v2x, v2z)
							if inSector then
								--Spring.Echo("inSector yes", enemyID, UnitDefs[Spring.GetUnitDefID(enemyID)].name)
								-- check it is really this unit sector giving them los
								--local rayTrace = GetUnitWeaponHaveFreeLineOfFire(unitID, info.sight, enemyID)
								local sx, sy, sz = GetUnitPiecePosDir(unitID, info.cockpit)
								local rayTraceHitGround = TraceRayGroundBetweenPositions(sx, sy, sz, ex, ey, ez)
								if not rayTraceHitGround then
									SetUnitLosState(enemyID, allyTeam, fullLOS)
									SetUnitLosMask(enemyID, allyTeam, fullLOS)
									sectorUnits[allyTeam][enemyID] = true
									--Spring.Echo("rayTrace yes", enemyID, UnitDefs[Spring.GetUnitDefID(enemyID)].name)
								else
									--Spring.Echo("rayTrace no", enemyID, UnitDefs[Spring.GetUnitDefID(enemyID)].name)
								end
							end
						end
					end
				end
			end
		end
		for enemyID in pairs(prevSectorUnits[allyTeam]) do
			if not sectorUnits[allyTeam][enemyID] then
				-- unit was previously in a sector but is now not inside a sector, reset
				ResetLosStates(enemyID, allyTeam)
			end
		end
		-- Now deal with ECM units
		emitters[allyTeam] = {}
		for unitID, ecmRadius in pairs(allyJammers[allyTeam]) do
			-- only active non-PPC'd units can utilise ECM. Stealth Armour runs on the suite too, with
			-- the radar off, but hides nobody except the mech itself
			local stealth = GG.stealthActive[unitID]
			if not GG.ppcUnits[unitID] and (stealth or GetUnitIsActive(unitID)) and not GetUnitTransporter(unitID) then
				local x, _, z = GetUnitPosition(unitID)
				emitters[allyTeam][unitID] = {x = x, z = z, radius = stealth and 0 or ecmRadius, angel = angels[unitID]}
				if stealth then
					CoverWithECM(unitID, n, allyTeam, angels[unitID])
				else
					for _, teamID in pairs(livingTeams) do 
						if not deadTeams[teamID] then
							local nearbyUnits = GetUnitsInCylinder(x, z, ecmRadius, teamID)
							--Spring.Echo("Jammer", unitID, "(", UnitDefs[Spring.GetUnitDefID(unitID)].name, ")")
							for _, nearbyID in pairs(nearbyUnits) do
								local unitAllyTeam = GetUnitAllyTeam(nearbyID)
								--Spring.Echo("nearby to", unitID, "(", UnitDefs[Spring.GetUnitDefID(unitID)].name, ")", nearbyID, UnitDefs[Spring.GetUnitDefID(nearbyID)].name)
								if unitAllyTeam == allyTeam then -- is an allied unit, including the ECM source itself
									CoverWithECM(nearbyID, n, allyTeam, angels[unitID])
								else -- under enemy ECCM
									--Spring.Echo("Duncan 'am BLIND!", UnitDefs[Spring.GetUnitDefID(nearbyID)].name)
									eccmUnits[nearbyID] = {n, allyTeam}--, angels[unitID]}
									-- units with a probe only show it by the rules for probes below
									if not allyBAPs[unitAllyTeam][nearbyID] then ShowECM(nearbyID, n) end
								end
							end
						end
					end
				end
			end
		end
	end
	-- Then BAP units, once every team's ECM is known
	--   Beagle: radar-off units, but nothing under any ECM
	--   Bloodhound: also units under Guardian ECM, not under Angel ECM
	-- A probe that an ECM bubble in its range defeats shows the ECM effect, except that a Beagle
	-- doesn't notice Angel ECM
	for i = 1, numAllyTeams do
		local allyTeam = allyTeams[i]
		for unitID, bapRadius in pairs(allyBAPs[allyTeam]) do
			-- only active units can utilise BAP
			if GetUnitIsActive(unitID) and not GetUnitTransporter(unitID) then
				local x, _, z = GetUnitPosition(unitID)
				local bloodHound = bloodHounds[unitID] or false
				local nearbyUnits = GetUnitsInCylinder(x, z, bapRadius)
				for _, enemyID in pairs(nearbyUnits) do
					local unitAllyTeam = GetUnitAllyTeam(enemyID)
					if enemyID ~= unitID and unitAllyTeam ~= allyTeam -- not an allied unit
					and mobileUnits[enemyID]
					and not sectorUnits[allyTeam][enemyID] then -- not already visible in sector
						local ecmInfo = ecmUnits[enemyID]
						-- without ECM, only consider radar-off units (Engine handles radar-on)
						if (ecmInfo and bloodHound and not ecmInfo[3]) or (not ecmInfo and not GetUnitIsActive(enemyID)) then
							bapUnits[enemyID] = {n, allyTeam}
							SetUnitLosState(enemyID, allyTeam, losFalseRestTrue) 
							SetUnitLosMask(enemyID, allyTeam, losFalseRestTrue)	-- let lua handle radar state for this unit
						end
					end
				end
				for j = 1, numAllyTeams do
					if allyTeams[j] ~= allyTeam then
						for _, bubble in pairs(emitters[allyTeams[j]]) do
							if (bubble.angel or false) == bloodHound
							and (bubble.x - x)^2 + (bubble.z - z)^2 <= (bubble.radius + bapRadius)^2 then
								ShowECM(unitID, n)
							end
						end
					end
				end
			end
		end
		-- cleanup for next frame
		table.copy(sectorUnits[allyTeam], prevSectorUnits[allyTeam])
		sectorUnits[allyTeam] = {}
	end
	-- really finally, check NARC as it should override anything else, except ECM: that silences the beacon
	-- for as long as it covers the unit
	for unitID, info in pairs(narcUnits) do
		if ValidUnitID(unitID) and not GetUnitIsDead(unitID) then
			if not ecmUnits[unitID] then
				info.silent = false
				SetUnitLosState(unitID, info.allyTeam, fullLOS) 
				SetUnitLosMask(unitID, info.allyTeam, fullLOS)
			elseif not info.silent then
				info.silent = true
				if not prevSectorUnits[info.allyTeam][unitID] then ResetLosStates(unitID, info.allyTeam) end
			end
		end
	end
	if n % DRIFT_CHECK == 0 then UpdateDrift(n) end
	if Spring.IsGameOver() then
		gadgetHandler:RemoveGadget()
	end
end

function gadget:TeamDied(teamID)
	deadTeams[teamID] = true
	livingTeams[teamID] = false
end

else
-- UNSYNCED
return false end