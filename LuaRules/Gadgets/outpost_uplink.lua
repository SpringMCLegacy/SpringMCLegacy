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
		cooldown	= 200 * 30,
		delay		= 10 * 30,
		area		= STRIKE_AREAS.uplink_nac,
		sound 		= WeaponDefNames["nac10"].fireSound[1].name:lower(),
		cost		= 8000,
	},
	[2] = { -- NPPC
		id 			= WeaponDefNames["nppc"].id,
		burst		= 5,
		reload		= 3.5 * 30,
		salvo 		= 3,
		cooldown	= 250 * 30,
		delay		= 10 * 30,
		area		= STRIKE_AREAS.uplink_nppc,
		coverEdge	= true, -- every part of the circle must be inside some shot's area of effect
		sound		= WeaponDefNames["nppc"].fireSound[1].name:lower(),
		cost		= 12000,
	},
	[3] = { -- NL45
		id 			= UnitDefNames["naval_laser"].id,
		cooldown	= 300 * 30,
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
local NL45_SOUND = WeaponDefNames["nl45"].fireSound[1]
local LASER_HEIGHT = 5000 -- must match scripts/Fake.lua and NL45's range in weapons/BLs.lua
local BEAM_FRAMES = math.max(1, floor((WeaponDefNames["nl45"].beamtime or 14) * 30 + 0.5)) -- the whole attack is one beam
local ARM_TIMEOUT = 45		-- frames to wait for the beam to start before trying from another spot
local ARM_TRIES = 6
local SWEEP_FILL = 1.0		-- before its turns are rounded off, the asterisk's lines span this fraction of the circle's diameter
local TARGET_CUT = 300		-- the beam goes back and forth along a line this long through a target, so it scars the
							-- ground on both sides; NL45's area of effect (radius 225) keeps the target in the blast throughout
local TARGET_SPEED = 2.5	-- elmos per frame along that line
local TRAVEL_SPEED = 12		-- elmos per frame on the way to the next target
local SPEED_CHANGE = 0.6	-- most the speed changes per frame
local SMOOTHING = 9			-- frames; higher rounds the beam's turns more and spreads its speed changes over longer
local SMOOTH_STAGES = 3
local SMOOTH_LAG = SMOOTH_STAGES * (SMOOTHING - 1) -- how far the beam trails its path, in frames
local SOUND_FRAMES = 96		-- length of NL45's firing sound, which is repeated for as long as the beam burns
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
--local DEBUG_LASER = true -- infolog lines while the laser is being tuned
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
		SetTeamRulesParam(teamID, "UPLINK_ARTILLERY", artyCanFire[teamID])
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
-- Naval Laser: an invisible platform 5000 elmos up (unit naval_laser, scripts/Fake.lua) fires one
-- continuous beam that lasts the whole attack. The engine fixes a beam's direction when it starts,
-- so the beam is started straight down and then steered by moving the platform: the point it burns
-- is always right below the platform, and never leaves the strike circle.
-- It goes to the most important static target still alive in the circle (outposts, then heavy
-- turrets, then turrets) and burns back and forth across it until it is destroyed, then sweeps on to
-- the next. With none left it draws an asterisk through the circle's centre in one stroke.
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
	for i = 1, #found do found[i] = {id = found[i][1], defID = GetUnitDefID(found[i][1])} end
	return found
end

-- unitIDs are reused, so a dead target's ID can come back as another unit anywhere on the map
local function IsLaserTarget(laser, target)
	local unitID = target.id
	if not ValidUnitID(unitID) or GetUnitIsDead(unitID) or GetUnitDefID(unitID) ~= target.defID then return false end
	if AreTeamsAllied(laser.teamID, GetUnitTeam(unitID)) then return false end
	local x, _, z = GetUnitPosition(unitID)
	local dx, dz = x - laser.cx, z - laser.cz
	return dx * dx + dz * dz <= laser.radius * laser.radius
end

local function SetGoal(laser, x, z, speed)
	local dx, dz = x - laser.cx, z - laser.cz
	local d = sqrt(dx * dx + dz * dz)
	if d > laser.radius then -- stay inside the circle
		x, z = laser.cx + dx * laser.radius / d, laser.cz + dz * laser.radius / d
	end
	laser.goalX, laser.goalZ, laser.goalSpeed = x, z, speed
end

-- The asterisk (three lines 60 degrees apart) in one stroke: its six ends in the order the beam
-- visits them, across a line, along the rim to the next line, across that one, and so on round.
local STAR_ENDS = {0, 180, 240, 60, 120, 300}
local function StarEnd(laser, i)
	local a = laser.angle + math.rad(STAR_ENDS[i])
	local r = laser.radius * SWEEP_FILL
	return laser.cx + r * cos(a), laser.cz + r * sin(a)
end

-- Chooses where the beam goes next: called when it has reached its goal or its target is gone
local function NextGoal(laser)
	local target
	for _, t in ipairs(laser.targets) do -- most important first
		if IsLaserTarget(laser, t) then
			target = t
			break
		end
	end
	if target then
		local x, _, z = GetUnitPosition(target.id)
		local speed = TARGET_SPEED
		if target ~= laser.target then -- a new one: go to the near end of a line through it
			local ux, uz = x - laser.x, z - laser.z
			local d = sqrt(ux * ux + uz * uz)
			if d < 1 then
				local a = random() * 2 * pi
				ux, uz, d = cos(a), sin(a), 1
			end
			laser.ux, laser.uz, laser.side = ux / d, uz / d, -1
			speed = TRAVEL_SPEED
		else -- cross it to the other end
			laser.side = -laser.side
		end
		laser.target, laser.star = target, nil
		local s = laser.side * TARGET_CUT / 2
		SetGoal(laser, x + laser.ux * s, z + laser.uz * s, speed)
	else
		-- three lines and the two rim stretches between them add up to 8 radii
		local speed = 8 * SWEEP_FILL * laser.radius / (BEAM_FRAMES - 15 - SMOOTH_LAG) -- 15: getting up to speed
		if laser.star then
			laser.star = (laser.star - 1 + laser.starStep) % #STAR_ENDS + 1
		else -- join the asterisk at its nearest end
			local best
			for i = 1, #STAR_ENDS do
				local x, z = StarEnd(laser, i)
				local d = (x - laser.x) ^ 2 + (z - laser.z) ^ 2
				if not best or d < best then best, laser.star = d, i end
			end
			laser.starStep = laser.star % 2 == 1 and 1 or -1 -- the way round that crosses this end's line first
			speed = math.max(speed, TRAVEL_SPEED)
		end
		laser.target = nil
		local x, z = StarEnd(laser, laser.star)
		SetGoal(laser, x, z, speed)
	end
end

-- laser.x, laser.z run along the exact path, corners and all. The beam trails that point through a
-- chain of averages, each easing towards the one before it, so its direction and speed only ever
-- change gradually. An average of points inside the circle is inside it too.
local function PlaceLaser(laserID, laser, x, z, jump)
	laser.x, laser.z = x, z
	local trail = laser.trail
	for i = 1, SMOOTH_STAGES do
		local p = trail[i]
		if jump then
			p[1], p[2] = x, z
		else
			p[1], p[2] = p[1] + (x - p[1]) / SMOOTHING, p[2] + (z - p[2]) / SMOOTHING
		end
		x, z = p[1], p[2]
	end
	MoveCtrlSetPosition(laserID, x, laser.y, z)
end

-- Moves to the next goal while the beam is off and starts the beam there, pointing straight down
local function ArmBeam(laserID, laser, frame)
	NextGoal(laser)
	PlaceLaser(laserID, laser, laser.goalX, laser.goalZ, true)
	SetUnitTarget(laserID, laser.x, GetGroundHeight(laser.x, laser.z), laser.z, false, true)
	laser.phase = "armed"
	laser.fired = false
	laser.armReload = GetUnitWeaponState(laserID, 1, "reloadFrame")
	laser.frame = frame
end

local function MoveBeam(laserID, laser)
	if laser.target and not IsLaserTarget(laser, laser.target) then NextGoal(laser) end -- destroyed: sweep on from here
	local change = laser.goalSpeed - laser.speed
	laser.speed = laser.speed + math.max(-SPEED_CHANGE, math.min(SPEED_CHANGE, change))
	local dx, dz = laser.goalX - laser.x, laser.goalZ - laser.z
	local d = sqrt(dx * dx + dz * dz)
	if d <= laser.speed then
		PlaceLaser(laserID, laser, laser.goalX, laser.goalZ)
		NextGoal(laser)
	else
		PlaceLaser(laserID, laser, laser.x + dx * laser.speed / d, laser.z + dz * laser.speed / d)
	end
end

local function UpdateLaser(laserID, laser, frame)
	if laser.phase == "new" then
		ArmBeam(laserID, laser, frame)
	elseif laser.phase == "armed" then
		local reloadFrame = GetUnitWeaponState(laserID, 1, "reloadFrame")
		if laser.fired or (reloadFrame and laser.armReload and reloadFrame ~= laser.armReload) then -- the beam has started
			--if DEBUG_LASER then
				--local px, py, pz, dx, dy, dz = Spring.GetUnitWeaponVectors(laserID, 1)
				--Spring.Echo(string.format("[Orbital laser] beam fired (hit seen: %s): muzzle y %.0f, ground %.0f, dir %.2f %.2f %.2f, range %.0f",
					--tostring(laser.fired), py or -1, GetGroundHeight(px or 0, pz or 0), dx or 0, dy or 0, dz or 0,
					--GetUnitWeaponState(laserID, 1, "range") or -1))
			--end
			-- the beam burns on in the same direction without a target: drop it so the weapon
			-- does not start another beam when this one ends
			SetUnitTarget(laserID, nil)
			laser.phase = "firing"
			laser.frame = frame
			laser.speed = 0
			MoveBeam(laserID, laser)
		elseif frame - laser.frame > ARM_TIMEOUT then -- could not fire (should not happen)
			SetUnitTarget(laserID, nil)
			laser.tries = laser.tries + 1
			if laser.tries < ARM_TRIES then
				ArmBeam(laserID, laser, frame)
			else
				laser.phase = "done"
				laser.frame = frame
			end
		end
	elseif laser.phase == "firing" then
		local burned = frame - laser.frame
		if burned < BEAM_FRAMES then
			MoveBeam(laserID, laser)
			-- the engine plays the sound once, as the beam starts
			if burned % SOUND_FRAMES == 0 then GG.PlaySoundAtUnit(laserID, NL45_SOUND.name, NL45_SOUND.volume) end
		else
			--if DEBUG_LASER then
				--Spring.Echo(string.format("[Orbital laser] beam ended: %d ground/unit hits", laser.hits))
			--end
			laser.phase = "done"
			laser.frame = frame + 30 -- let the beam fade before removing the platform
		end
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
	local trail = {}
	for i = 1, SMOOTH_STAGES do trail[i] = {x, z} end
	lasers[laserID] = {
		teamID = teamID,
		cx = x, cz = z, radius = radius,
		x = x, y = GetGroundHeight(x, z) + LASER_HEIGHT, z = z, -- on the path the platform follows
		trail = trail, -- see PlaceLaser
		targets = FindLaserTargets(teamID, x, z, radius),
		angle = random() * 2 * pi, -- direction of the asterisk's first line
		tries = 0,
		hits = 0,
		phase = "new",
	}
end

function gadget:Explosion(weaponDefID, px, py, pz, attackerID)
	local laser = attackerID and lasers[attackerID]
	if laser then
		laser.hits = laser.hits + 1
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

-- counted so the targeting widget can tell that a strike was turned down
local function RefuseStrike(teamID)
	SetTeamRulesParam(teamID, "UPLINK_REFUSED", (Spring.GetTeamRulesParam(teamID, "UPLINK_REFUSED") or 0) + 1)
	return false
end

local function ArtyStrike(unitID, teamID, x, y, z, cost, strikeType, radius)
	local canFireFrame = artyCanFire[teamID]
	local currFrame = GetGameFrame()
	local weapInfo = artyWeaponInfo[strikeType]
	if canFireFrame and canFireFrame > currFrame then -- still cooling
		local minutes, seconds = FramesToMinutesAndSeconds(canFireFrame - currFrame)
		Spring.SendMessageToTeam(teamID, "Not yet! " .. minutes .. " min " .. seconds .. " seconds left")
		return RefuseStrike(teamID)
	end
	local money = GG.GetTeamResource(teamID, "cbills")
	if money < cost then  -- not enough C-Bills (TODO: Should never get this far, button disabled by unit_purchasing.lua?)
		GG.PlaySoundForTeam(teamID, "bb_insufficient_cbills", 1)
		Spring.SendMessageToTeam(teamID, "Not enough C-Bills for artillery strike!")
		return RefuseStrike(teamID)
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
