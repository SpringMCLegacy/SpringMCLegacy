function gadget:GetInfo()
	return {
		name		= "Outpost - Orbital Uplink",
		desc		= "Controls Orbital Uplink's abilities",
		author		= "FLOZi (C. Lawrence)",
		date		= "22/08/13",
		license 	= "GNU GPL v2",
		layer		= 5, -- after unit_perks
		enabled	= true	--	loaded by default?
	}
end

if gadgetHandler:IsSyncedCode() then
--	SYNCED

-- localisations
--SyncedRead
local GetGameFrame			= Spring.GetGameFrame
local GetUnitPosition		= Spring.GetUnitPosition
local GetUnitTeam			= Spring.GetUnitTeam
local GetUnitDefID			= Spring.GetUnitDefID
local GetUnitIsDead			= Spring.GetUnitIsDead
local GetUnitsInCylinder	= Spring.GetUnitsInCylinder
local GetGroundHeight		= Spring.GetGroundHeight
local GetTeamList			= Spring.GetTeamList
local AreTeamsAllied		= Spring.AreTeamsAllied
local ValidUnitID			= Spring.ValidUnitID
--SyncedCtrl
local CreateUnit			= Spring.CreateUnit
local DestroyUnit			= Spring.DestroyUnit
local InsertUnitCmdDesc		= Spring.InsertUnitCmdDesc
local EditUnitCmdDesc		= Spring.EditUnitCmdDesc
local FindUnitCmdDesc		= Spring.FindUnitCmdDesc
local RemoveUnitCmdDesc		= Spring.RemoveUnitCmdDesc
local SetUnitRulesParam		= Spring.SetUnitRulesParam
local SetTeamRulesParam		= Spring.SetTeamRulesParam
local SpawnProjectile		= Spring.SpawnProjectile
local SetUnitTarget			= Spring.SetUnitTarget
local MoveCtrlSetPosition	= Spring.MoveCtrl.SetPosition
local MoveCtrlSetVelocity	= Spring.MoveCtrl.SetVelocity

local sqrt, sin, cos, pi, floor, random = math.sqrt, math.sin, math.cos, math.pi, math.floor, math.random

-- GG
local FramesToMinutesAndSeconds = GG.FramesToMinutesAndSeconds
local DelayCall				 = GG.Delay.DelayCall

-- Constants
local COLOURS = GG.GameConstants.colours
local GAIA_TEAM_ID = Spring.GetGaiaTeamID()
local BEACON_ID = UnitDefNames["beacon"].id
local UPLINK_ID = UnitDefNames["outpost_uplink"].id

-- strike areas (radius limits), shared with the targeting widget
local STRIKE_AREAS = VFS.Include("LuaRules/Configs/uplink_strikes.lua", nil, VFS.ZIP)

local artyWeaponInfo = {
	[1] = { -- NAC/10
		id 			= WeaponDefNames["nac10"].id,
		burst 		= 5,
		reload		= 3 * 30,
		salvo 		= 3,
		cooldown	= 50 * 30,
		delay		= 10 * 30,
		area		= STRIKE_AREAS.uplink_nac,
		sound 		= WeaponDefNames["nac10"].fireSound[1].name:lower(),
		cost		= 8000,
	},
	[2] = { -- NPPC
		id 			= WeaponDefNames["nppc"].id,
		burst		= 4,
		reload		= 3.5 * 30,
		salvo 		= 4,
		cooldown	= 75 * 30,
		delay		= 10 * 30,
		area		= STRIKE_AREAS.uplink_nppc,
		coverEdge	= true, -- every part of the circle must be inside some shot's area of effect
		sound		= WeaponDefNames["nppc"].fireSound[1].name:lower(),
		cost		= 12000,
	},
	[3] = { -- NL45
		id 			= UnitDefNames["naval_laser"].id,
		cooldown	= 90 * 30,
		delay		= 10 * 30,
		area		= STRIKE_AREAS.uplink_nl,
		--sound		= WeaponDefNames["nac40"].fireSound[1].name:lower() .. ".wav",
		cost		= 16000,
	}
}

local uplinkLevels = {} -- uplinkLevels[uplinkID] = 1, 2 or 3
GG.uplinkLevels = uplinkLevels

-- ARTY
local ARTY_HEIGHT = 10000
local artyLastFired = {} -- artyLastFired[teamID] = gameFrame
local artyCanFire = {} -- artyCanFire[teamID] = gameFrame
GG.artyCanFire = artyCanFire

-- LASER
local NL45_ID = WeaponDefNames["nl45"].id
local LASER_HEIGHT = 5000 -- must match scripts/Fake.lua and NL45's range in weapons/BLs.lua
local BEAM_FRAMES = math.max(1, floor((WeaponDefNames["nl45"].beamtime or 4) * 30 + 0.5)) -- one continuous beam
local NUM_BEAMS = 3
local BEAM_GAP = 15			-- frames between beams while the platform repositions
local ARM_TIMEOUT = 45		-- give up on a beam that has not fired after this many frames
local SWEEP_FILL = 0.9		-- an asterisk cut spans this fraction of the circle's diameter
local TARGET_CUT = 300		-- a beam on a target cuts a line this long through it, so it scars the ground on
							-- both sides; NL45's area of effect (radius 225) keeps the target in the blast throughout
local TARGET_CLASS_PRIORITY = {} -- [unitDefID] = 1 outpost, 2 heavy turret, 3 turret (lower fires first)
for unitDefID, ud in pairs(UnitDefs) do
	local cp = ud.customParams
	if cp.baseclass == "outpost" then
		TARGET_CLASS_PRIORITY[unitDefID] = 1
	elseif cp.baseclass == "turret" then
		TARGET_CLASS_PRIORITY[unitDefID] = (tonumber(cp.slotcost or 1) or 1) >= 2 and 2 or 3
	end
end
local lasers = {} -- lasers[laserID] = state, see SpawnLaser
--local DEBUG_LASER = true -- infolog lines per beam while the laser is being tuned
local GetUnitWeaponState = Spring.GetUnitWeaponState

-- ASSAULT
local ASSAULT_COST = 36000

-- Variables
local nacCmdDesc = {
	id 		= GG.CustomCommands.GetCmdID("CMD_UPLINK_NAC", artyWeaponInfo[1].cost),
	type	= CMDTYPE.ICON_AREA,
	name 	= GG.Pad("Naval AC","Strike"),
	action	= "uplink_nac",
	tooltip = "Area bombardment with heavy Naval AutoCannon. Click to place, move the mouse to size the area, click again to fire. Explosive damage with large area of effect. " .. COLOURS.cbills .. "C-Bill cost: " .. artyWeaponInfo[1].cost,
	cursor	= "Attack",
}
local nppcCmdDesc = {
	id 		= GG.CustomCommands.GetCmdID("CMD_UPLINK_NPPCC", artyWeaponInfo[2].cost),
	type	= CMDTYPE.ICON_AREA,
	name 	= GG.Pad("Naval PPC","Strike"),
	action	= "uplink_nppc",
	tooltip = "Area bombardment with heavy Naval Particle Projector Cannon. Click to place, move the mouse to size the area, click again to fire. Disrupts sensors and generates heat across the whole area; a wider area spreads it thinner. " .. COLOURS.cbills .. "C-Bill cost: " .. artyWeaponInfo[2].cost,
	cursor	= "Attack",
	hidden	= true,
}
local nlCmdDesc = {
	id 		= GG.CustomCommands.GetCmdID("CMD_UPLINK_NL", artyWeaponInfo[3].cost),
	type	= CMDTYPE.ICON_AREA,
	name 	= GG.Pad("Naval Laser","Strike"),
	action	= "uplink_nl",
	tooltip = "Heavy Naval Laser. Click to place, move the mouse to size the search area, click again to fire. Burns enemy outposts, then heavy turrets, then turrets in the area; with none there it sweeps the area in a star pattern. " .. COLOURS.cbills .. "C-Bill cost: " .. artyWeaponInfo[3].cost,
	cursor	= "Attack",
	hidden	= true,
}

local function UplinkUpgrade(unitID, level)
	uplinkLevels[unitID] = level
	if level == 2 then
		--EditUnitCmdDesc(unitID, FindUnitCmdDesc(unitID, aeroCmdDesc.id), {hidden = false})
		EditUnitCmdDesc(unitID, FindUnitCmdDesc(unitID, nppcCmdDesc.id), {hidden = false})
	elseif level == 3 then
		--EditUnitCmdDesc(unitID, FindUnitCmdDesc(unitID, assaultCmdDesc.id), {hidden = false})
		EditUnitCmdDesc(unitID, FindUnitCmdDesc(unitID, nlCmdDesc.id), {hidden = false})
	end
end
GG.UplinkUpgrade = UplinkUpgrade

function gadget:UnitCreated(unitID, unitDefID, teamID, builderID)
	local unitDef = UnitDefs[unitDefID]
	local cp = unitDef.customParams
	if unitDefID == UPLINK_ID then
		InsertUnitCmdDesc(unitID, nacCmdDesc)
		InsertUnitCmdDesc(unitID, nppcCmdDesc)
		InsertUnitCmdDesc(unitID, nlCmdDesc)
		--InsertUnitCmdDesc(unitID, aeroCmdDesc)
		--InsertUnitCmdDesc(unitID, assaultCmdDesc)
		uplinkLevels[unitID] = 1
	end
end

function gadget:UnitUnloaded(unitID, unitDefID, teamID, transportID, transportTeam)
	if unitDefID == UPLINK_ID then
		artyCanFire[teamID] = Spring.GetGameFrame()
	end
end

function gadget:UnitGiven(unitID, unitDefID, newTeam, oldTeam)
	if unitDefID == UPLINK_ID then
		artyCanFire[newTeam] = artyCanFire[oldTeam] or GetGameFrame()
		SetTeamRulesParam(newTeam, "UPLINK_ARTILLERY", artyCanFire[newTeam])
	end
end

-- Even spread of n points over a disc of radius r (Vogel / sunflower spiral), in random order
-- so the shells do not land as a visible spiral. Each point gets a small jitter.
local GOLDEN_ANGLE = pi * (3 - sqrt(5))
local function SpreadPoints(n, r)
	local points = {}
	local turn = random() * 2 * pi
	local spacing = n > 0 and r * sqrt(pi / n) or 0 -- typical distance between neighbours
	for i = 1, n do
		local d = r * sqrt((i - 0.5) / n)
		local a = turn + i * GOLDEN_ANGLE
		local jx, jz = (random() - 0.5) * 0.3 * spacing, (random() - 0.5) * 0.3 * spacing
		points[i] = {d * cos(a) + jx, d * sin(a) + jz}
	end
	for i = n, 2, -1 do -- shuffle
		local j = random(i)
		points[i], points[j] = points[j], points[i]
	end
	return points
end

local function ArtyShot(strikeType, unitID, teamID, x,y,z)
	local projParams = {}
	projParams.gravity = -3 + math.random()
	projParams.pos = {x, y, z}
	projParams["end"] = {x, y - ARTY_HEIGHT, z}
	--projParams.ttl = 600
	projParams.owner = unitID
	projParams.team = teamID
	SpawnProjectile(artyWeaponInfo[strikeType].id, projParams)
	GG.PlaySoundForTeam(teamID, artyWeaponInfo[strikeType].sound, 1)
end

-------------------------------------------------------------------------------
-- Naval Laser: an invisible platform 5000 elmos up (unit naval_laser, scripts/Fake.lua) fires
-- NUM_BEAMS continuous beams. The engine fixes a beam's direction when it starts, so a beam
-- aimed straight down while the platform drifts cuts a line along the ground.
-- Each beam burns the most important static target still alive in the circle (outposts, then
-- heavy turrets, then turrets) with a short cut through it. With none left it cuts the next line of an asterisk through
-- the circle's centre (three cuts 60 degrees apart).
-------------------------------------------------------------------------------
local function FindLaserTargets(teamID, cx, cz, radius)
	local found = {}
	for _, unitID in ipairs(GetUnitsInCylinder(cx, cz, radius)) do
		local prio = TARGET_CLASS_PRIORITY[GetUnitDefID(unitID)]
		if prio and not AreTeamsAllied(teamID, GetUnitTeam(unitID)) then
			local x, _, z = GetUnitPosition(unitID)
			local dx, dz = x - cx, z - cz
			found[#found + 1] = {unitID, prio, dx * dx + dz * dz}
		end
	end
	table.sort(found, function(a, b)
		if a[2] ~= b[2] then return a[2] < b[2] end
		return a[3] < b[3] -- nearer the centre first
	end)
	for i = 1, #found do found[i] = found[i][1] end
	return found
end

local function ArmBeam(laserID, laser, frame)
	-- most important target still standing
	local targetID
	for _, unitID in ipairs(laser.targets) do
		if ValidUnitID(unitID) and not GetUnitIsDead(unitID) then
			targetID = unitID
			break
		end
	end
	local tx, tz
	if targetID then -- short cut through the target, in a random direction
		local x, _, z = GetUnitPosition(targetID)
		local a = random() * 2 * pi
		local ux, uz = cos(a), sin(a)
		tx, tz = x - ux * TARGET_CUT / 2, z - uz * TARGET_CUT / 2
		laser.vx, laser.vz = ux * TARGET_CUT / BEAM_FRAMES, uz * TARGET_CUT / BEAM_FRAMES
	else -- next cut of the asterisk
		local a = laser.angle + laser.sweeps * pi / 3
		local ux, uz = cos(a), sin(a)
		local length = 2 * laser.radius * SWEEP_FILL
		tx, tz = laser.cx - ux * length / 2, laser.cz - uz * length / 2
		laser.vx, laser.vz = ux * length / BEAM_FRAMES, uz * length / BEAM_FRAMES
		laser.sweeps = laser.sweeps + 1
	end
	local ty = GetGroundHeight(tx, tz)
	MoveCtrlSetVelocity(laserID, 0, 0, 0)
	MoveCtrlSetPosition(laserID, tx, ty + LASER_HEIGHT, tz) -- straight above, so the beam points down
	SetUnitTarget(laserID, tx, ty, tz, false, true)
	laser.phase = "armed"
	laser.fired = false
	laser.hits = 0
	laser.armReload = GetUnitWeaponState(laserID, 1, "reloadFrame")
	laser.frame = frame
end

local function NextBeam(laserID, laser, frame)
	--if DEBUG_LASER then
		--Spring.Echo(string.format("[Orbital laser] beam %d ended: %d ground/unit hits", laser.beams + 1, laser.hits or 0))
	--end
	laser.beams = laser.beams + 1
	MoveCtrlSetVelocity(laserID, 0, 0, 0)
	if laser.beams >= NUM_BEAMS then
		laser.phase = "done"
		laser.frame = frame + 30 -- let the last beam fade before removing the platform
	else
		laser.phase = "gap"
		laser.frame = frame + BEAM_GAP
	end
end

local function UpdateLaser(laserID, laser, frame)
	if laser.phase == "gap" then
		if frame >= laser.frame then ArmBeam(laserID, laser, frame) end
	elseif laser.phase == "armed" then
		local reloadFrame = GetUnitWeaponState(laserID, 1, "reloadFrame")
		if laser.fired or (reloadFrame and laser.armReload and reloadFrame ~= laser.armReload) then -- the beam has started
			--if DEBUG_LASER then
				--local px, py, pz, dx, dy, dz = Spring.GetUnitWeaponVectors(laserID, 1)
				--Spring.Echo(string.format("[Orbital laser] beam %d fired (hit seen: %s): muzzle y %.0f, ground %.0f, dir %.2f %.2f %.2f, range %.0f",
					--laser.beams + 1, tostring(laser.fired), py or -1, GetGroundHeight(px or 0, pz or 0), dx or 0, dy or 0, dz or 0,
					--GetUnitWeaponState(laserID, 1, "range") or -1))
			--end
			-- the beam keeps its direction for its whole length: drop the target so the weapon
			-- does not start another beam before we reposition, and start the drift
			SetUnitTarget(laserID, nil)
			MoveCtrlSetVelocity(laserID, laser.vx, 0, laser.vz)
			laser.phase = "firing"
			laser.frame = frame + BEAM_FRAMES
		elseif frame - laser.frame > ARM_TIMEOUT then -- could not fire (should not happen): skip this beam
			SetUnitTarget(laserID, nil)
			NextBeam(laserID, laser, frame)
		end
	elseif laser.phase == "firing" then
		if frame >= laser.frame then NextBeam(laserID, laser, frame) end
	elseif laser.phase == "done" then
		if frame >= laser.frame then
			lasers[laserID] = nil
			DestroyUnit(laserID, false, true)
		end
	end
end

local function SpawnLaser(defID, teamID, x, y, z, radius)
	local laserID = CreateUnit(defID, x, y, z, 0, teamID, false, false)
	if not laserID then return end
	lasers[laserID] = {
		cx = x, cz = z, radius = radius,
		targets = FindLaserTargets(teamID, x, z, radius),
		angle = random() * 2 * pi, -- direction of the first asterisk cut
		sweeps = 0,
		beams = 0,
		phase = "gap",
		frame = GetGameFrame(),
	}
end

function gadget:Explosion(weaponDefID, px, py, pz, attackerID)
	local laser = attackerID and lasers[attackerID]
	if laser then
		laser.hits = (laser.hits or 0) + 1
		if laser.phase == "armed" then laser.fired = true end
	end
	return false
end

function gadget:GameFrame(n)
	for laserID, laser in pairs(lasers) do
		if ValidUnitID(laserID) then
			UpdateLaser(laserID, laser, n)
		else
			lasers[laserID] = nil
		end
	end
end

function gadget:UnitDestroyed(unitID)
	lasers[unitID] = nil
end

local function ClampRadius(strikeType, radius)
	local area = artyWeaponInfo[strikeType].area
	radius = tonumber(radius) or area.defaultRadius
	return math.max(area.minRadius, math.min(area.maxRadius, radius))
end

local function ArtyStrike(unitID, teamID, x, y, z, cost, strikeType, radius)
	local canFireFrame = artyCanFire[teamID]
	local currFrame = GetGameFrame()
	local weapInfo = artyWeaponInfo[strikeType]
	if canFireFrame and canFireFrame > currFrame then -- still cooling
		local minutes, seconds = FramesToMinutesAndSeconds(canFireFrame - currFrame)
		Spring.SendMessageToTeam(teamID, "Not yet! " .. minutes .. " min " .. seconds .. " seconds left")
		return false
	end
	local money = GG.GetTeamResource(teamID, "cbills")
	if money < cost then  -- not enough C-Bills (TODO: Should never get this far, button disabled by unit_purchasing.lua?)
		GG.PlaySoundForTeam(teamID, "bb_insufficient_cbills", 1)
		Spring.SendMessageToTeam(teamID, "Not enough C-Bills for artillery strike!")
		return false
	end
	GG.ChangeTeamResource(teamID, "cbills", -cost)
	artyCanFire[teamID] = currFrame + weapInfo.cooldown
	SetTeamRulesParam(teamID, "UPLINK_ARTILLERY", currFrame + weapInfo.cooldown) -- frame this team can fire arty again
	radius = ClampRadius(strikeType, radius)
	local lastDelay = 0
	if strikeType < 3 then -- artillery style: shells spread evenly over the circle
		local shots = weapInfo.salvo * (weapInfo.burst or 1)
		local spreadRadius = radius
		if weapInfo.coverEdge then -- pull the impacts in so their area of effect still reaches the rim
			local aoeRadius = WeaponDefs[weapInfo.id].damageAreaOfEffect -- already a radius
			spreadRadius = math.max(0, radius - 0.6 * aoeRadius)
		end
		local points = SpreadPoints(shots, spreadRadius)
		local k = 0
		for i = 1, weapInfo.salvo do
			for j = 1, (weapInfo.burst or 1) do
				k = k + 1
				local dx, dz = points[k][1], points[k][2]
				lastDelay = math.random(15)
				DelayCall(ArtyShot, {strikeType, unitID, teamID, x + dx, y + ARTY_HEIGHT, z + dz}, weapInfo.delay + (i-1) * (weapInfo.reload or 0) + lastDelay)
			end
		end
	else -- spawn a fully armed and operational battle-station
		DelayCall(SpawnLaser, {weapInfo.id, teamID, x, y, z, radius}, weapInfo.delay)
	end
	GG.PlaySoundForTeam(teamID, "bb_orbitalstrike_inbound", 1)
	DelayCall(GG.PlaySoundForTeam, {teamID, "bb_orbitalstrike_available_in_60", 1}, weapInfo.delay + lastDelay + 30 * 8) -- fudge for time to fall from orbit after spawned
	DelayCall(GG.PlaySoundForTeam, {teamID, "bb_orbitalstrike_available", 1}, weapInfo.cooldown)
	-- let all enemies know
	GG.PlaySoundForTeam(teamID, "bb_Enemy_Orbital_Inbound", 1, true)
	return true
end

-- params are {x, y, z, radius} from the area command (LuaUI/Widgets/mcl_gui_uplink_area.lua or
-- the engine's own drag), or {x, y, z} (SmartBot): the default radius is used then
function gadget:AllowCommand(unitID, unitDefID, teamID, cmdID, cmdParams, cmdOptions)
	if unitDefID == UPLINK_ID then
		local x, y, z, radius = cmdParams[1], cmdParams[2], cmdParams[3], cmdParams[4]
		if cmdID == nacCmdDesc.id then
			return ArtyStrike(unitID, teamID, x, y, z, Spring.IsNoCostEnabled() and 0 or artyWeaponInfo[1].cost, 1, radius)
		elseif cmdID == nppcCmdDesc.id then
			return ArtyStrike(unitID, teamID, x, y, z, Spring.IsNoCostEnabled() and 0 or artyWeaponInfo[2].cost, 2, radius)
		elseif cmdID == nlCmdDesc.id then
			return ArtyStrike(unitID, teamID, x, y, z, Spring.IsNoCostEnabled() and 0 or artyWeaponInfo[3].cost, 3, radius)
		end
	end
	return true
end

function gadget:Initialize()
	Script.SetWatchExplosion(NL45_ID, true)
	for _,unitID in ipairs(Spring.GetAllUnits()) do
		local teamID = Spring.GetUnitTeam(unitID)
		local unitDefID = Spring.GetUnitDefID(unitID)
		gadget:UnitCreated(unitID, unitDefID, teamID)
	end
end

else
--	UNSYNCED
return false end
