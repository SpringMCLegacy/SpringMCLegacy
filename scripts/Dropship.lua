-- useful global stuff
weapons = unitDef.weapons
info = GG.lusHelper[unitDefID]

-- Localisations
SpawnCEG = Spring.SpawnCEG
GetUnitDistanceToPoint = GG.GetUnitDistanceToPoint
deg, rad = math.deg, math.rad

--piece defines

-- Landing Gear Pieces
gears = {}
gearAngles = {}
for i = 1,info.numGears do
	gears[i] = {
		door  = piece("gear" .. i .. "_door"),
		joint = piece("gear" .. i .. "_joint"),
		gear  = piece("gear" .. i)
	}
end

-- loading booms
booms = {}
for i = 1,info.numBooms do
	booms[i] = piece("boom" .. i)
end
cargoPieces = {}
for i = 1,info.numCargoPieces do
	cargoPieces[i] = piece("cargopiece" .. i)
end

-- Exhaust Pieces
vExhaustLarges = {}
for i = 1,info.numVExhaustLarges do
	vExhaustLarges[i] = piece("vexhaustlarge" .. i)
end
vExhausts = {}
for i = 1,info.numVExhausts do
	vExhausts[i] = piece("vexhaust" .. i)
end
hExhaustLarges = {}
for i = 1,info.numHExhaustLarges do
	hExhaustLarges[i] = piece("hexhaustlarge" .. i)
end
hExhausts = {}
for i = 1,info.numHExhausts do
	hExhausts[i] = piece("hexhaust" .. i)
end

-- Constants
HOVER_HEIGHT = unitDef.customParams.hoverheight or 0
DROP_HEIGHT = 10000 + HOVER_HEIGHT
GRAVITY = 120/Game.gravity -- TODO: map default is actually 130, but all the aero dropships were coded with this in mind
TX, TY, TZ = Spring.GetUnitPosition(unitID)
GY = Spring.GetGroundHeight(TX, TZ)
CEG = SFX.CEG + #weapons

-- use HEADING if you want the unit to face towards map centre
local HALF_MAP_X = Game.mapSizeX/2
local HALF_MAP_Z = Game.mapSizeZ/2
local facing = math.abs(HALF_MAP_X - TX) > math.abs(HALF_MAP_Z - TZ)
			and ((TX > HALF_MAP_X) and 3 or 1)
			or ((TZ > HALF_MAP_Z) and 2 or 0)
			
HEADING = facing * 16384 + math.random(-1820, 1820)

-- use ANGLE if you want the unit to fly in at a random angle
RADIAL_DIST = unitDef.customParams.radialdist or 0
ANGLE = math.rad(math.random(6)*60+31)

UX = math.cos(ANGLE) * RADIAL_DIST
UZ = -math.sin(ANGLE) * RADIAL_DIST

-- Variables
stage = 0
noFiring = false
touchDown = false
beaconID = nil
callerID = nil
cargo = {}
numCargo = 0

function LoadCargo(cargoID, callerUnitID, callerBeaconID)
	if cargoID and Spring.ValidUnitID(cargoID) and not Spring.GetUnitIsDead(cargoID) then
		--Spring.Echo("Loading", cargoID, "of type", UnitDefs[Spring.GetUnitDefID(cargoID)].name)
		beaconID = callerBeaconID
		callerID = callerUnitID
		numCargo = numCargo + 1
		cargo[numCargo] = cargoID
		Spring.UnitScript.AttachUnit(--[[cargoPieces[numCargo] or]] -1, cargoID)
		Spring.SetUnitCOBValue(cargoID, COB.ACTIVATION, 0)
		env = Spring.UnitScript.GetScriptEnv(cargoID)
		if env.ParentBeacon then
			Spring.UnitScript.CallAsUnit(cargoID, env.ParentBeacon, targetID, beaconID)
		end
		if env.EnCrate and unitDef.customParams.dropship ~= "mech" then -- the big ships have a ramp to drive down
			Spring.UnitScript.CallAsUnit(cargoID, env.EnCrate)
		end
	end
end

-- Tell a support vehicle it has left the ship, so that it goes to work
function CargoOut(cargoID)
	local env = Spring.UnitScript.GetScriptEnv(cargoID)
	if env and env.DroveOut then
		Spring.UnitScript.CallAsUnit(cargoID, env.DroveOut)
	end
end

-- Aerofighters are not units while they are aboard: on landing they join the team's sorties
local aeros = {} -- unitDefIDs

function LoadAero(aeroDefID, callerUnitID, callerBeaconID)
	beaconID = callerBeaconID
	callerID = callerUnitID
	aeros[#aeros + 1] = aeroDefID
end

function UnloadAeros()
	if #aeros > 0 then GG.DeliverAeros(teamID, aeros) end
	aeros = {}
end

function AerosLost(refund)
	for _, aeroDefID in ipairs(aeros) do
		GG.ChangeTeamResource(teamID, "tonnage", UnitDefs[aeroDefID].energyCost)
		if refund then GG.ChangeTeamResource(teamID, "cbills", UnitDefs[aeroDefID].metalCost) end
	end
	aeros = {}
end

-- ENGINES
-- Each ship's file fills in ENGINES and ENGINE_STAGES, fx() below runs them.
-- ENGINES[group] = list of {pieces = , effect = , width = nozzle radius, length = flame at full throttle, ...}
-- Groups: main (push forwards), lift (push up), tilt (on nacelles that swing between the two, see TiltEngines).
-- ENGINE_STAGES[stage] = {main = , lift = , tilt = , heat = , haze = , winds = , fx = }
--   main, lift, tilt: throttle 0 to 1, or {min, max} to follow the thrust the flight path needs
--   heat: hull heat, haze: "strong" or "weak" shimmer behind HAZE_PIECES, winds: shimmer blown along the ground
--   fx: anything else to do when the stage starts
ENGINES = {}
ENGINE_STAGES = {}
HAZE_PIECES = {}
local ENGINE_STEP = 4 -- frames between throttle changes
local SPOOL_UP, SPOOL_DOWN, SPOOL_CUT = 0.13, 0.13, 0.34 -- most the throttle can change per step
local throttles = {} -- group -> throttle now
local engineTilt, engineTiltGoal = 0, 0
enginesCut = false

function Haze(strength)
	for _, exhaust in ipairs(HAZE_PIECES) do
		for delay = 0, 40, 20 do
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_" .. strength, exhaust, {id = "exhaustHaze", delay = delay})
		end
	end
end

-- shut everything down, on the ground
function CutEngines()
	enginesCut = true
	GG.RemoveLupsSfx(unitID, "exhaustHaze")
end

function StartEngines()
	enginesCut = false
	Haze("weak")
end

-- the nacelles are swinging to vertical (1) or to horizontal (0)
function TiltEngines(vertical)
	engineTiltGoal = vertical
end

-- throttle needed for what the ship is doing right now, DropshipAeroDyne.lua replaces this
-- the others fly on MoveCtrl gravity and use fixed throttles
function ThrustNeeded()
	return 0, 0
end

local function RunEngines()
	local limits = ENGINE_STAGES[stage] or {}
	local needed = {}
	needed.main, needed.lift = ThrustNeeded()
	engineTilt = engineTilt + math.max(-0.09, math.min(0.09, engineTiltGoal - engineTilt)) -- as long as the nacelles take
	needed.tilt = needed.main + (needed.lift - needed.main) * engineTilt
	local off = enginesCut or crashing
	for group, nozzles in pairs(ENGINES) do
		local now = throttles[group] or 0
		local limit = limits[group] or 0
		local goal = type(limit) == "table" and math.max(limit[1], math.min(limit[2], needed[group])) or limit
		if off or not limits[group] then goal = 0 end
		local change = math.max((off or goal == 0) and -SPOOL_CUT or -SPOOL_DOWN, math.min(SPOOL_UP, goal - now))
		-- leave tiny corrections alone, unless they are the last step to full or to out
		if math.abs(change) > 0.02 or (change ~= 0 and (goal == 0 or goal == 1)) then
			now = now + change
			throttles[group] = now
			for _, nozzle in ipairs(nozzles) do
				for _, exhaust in ipairs(nozzle.pieces) do
					GG.SetJetThrottle(unitID, nozzle.effect, exhaust, now, ENGINE_STEP, nozzle)
				end
			end
		end
	end
end

function fx()
	Signal(fx)
	SetSignalMask(fx)
	local lastStage
	local step = 0
	while true do
		if stage ~= lastStage then
			lastStage = stage
			local new = ENGINE_STAGES[stage] or {}
			if new.heat then
				GG.EmitLupsSfx(unitID, "dropship_hull_heat", new.heat, {repeatEffect = 3})
				GG.EmitLupsSfx(unitID, "dropship_hull_heat", new.heat, {repeatEffect = 3, delay = 10})
				GG.EmitLupsSfx(unitID, "dropship_hull_heat", new.heat, {repeatEffect = 2, delay = 20})
			end
			if new.haze then Haze(new.haze) end
			if new.winds then
				GG.EmitLupsSfx(unitID, "exhaust_ground_winds", new.winds, {repeatEffect = 4, delay = 125})
				GG.EmitLupsSfx(unitID, "exhaust_ground_winds", new.winds, {repeatEffect = 4, delay = 125 + 80})
			end
			if new.fx then StartThread(new.fx) end
			step = 0
		end
		if step == 0 then RunEngines() end
		step = (step + 1) % ENGINE_STEP
		Sleep(33) -- one sim frame
	end
end

include ("anims/dropships/" .. unitDef.name:sub(unitDef.name:match("^.*()_") + 1, -1) .. ".lua")

-- WEAPON CONTROL

-- localised API functions
local GetUnitSeparation 		= Spring.GetUnitSeparation
local GetUnitCommands   		= Spring.GetUnitCommands
-- localised GG functions
local GetUnitUnderJammer = GG.GetUnitUnderJammer
local IsUnitNARCed = GG.IsUnitNARCed
local IsUnitTAGed = GG.IsUnitTAGed

-- Info from lusHelper gadget
missileWeaponIDs = info.missileWeaponIDs
local jammableIDs = info.jammableIDs
local missileWeaponIDs = info.missileWeaponIDs
local flareOnShots = info.flareOnShots
local jammableIDs = info.jammableIDs
local launcherIDs = info.launcherIDs
local barrelRecoils = info.barrelRecoilDist
local burstLengths = info.burstLengths
local minRanges = info.minRanges
local amsIDs = info.amsIDs
local mainTurretIDs = info.mainTurretIDs
local weaponProgenitors = info.weaponProgenitors

TURRET_SPEED = math.rad(30)
ELEVATION_SPEED = math.rad(60)

-- weapons pieces

-- non local as moved in Setup()
turrets = {}
trackEmitters = {} 
local flares = {}
local multiFlares = {}

local mantlets = {}
local barrels = {}
local launchers = {}
local launchPoints = {}
local currPoints = {}
local missileSignals = {}
local extraSignals = {}

for weaponID = 1, info.numWeapons do
	if missileWeaponIDs[weaponID] then
		if launcherIDs[weaponID] then
			launchers[weaponID] = piece("launcher_" .. weaponID)
		end
		missileSignals[weaponID] = {}
		if piece("launchpoint_" .. weaponID .. "_1") then -- launchpoints exist, use them
			launchPoints[weaponID] = {}
			currPoints[weaponID] = 1
			for i = 1, burstLengths[weaponID] do
				launchPoints[weaponID][i] = piece("launchpoint_" .. weaponID .. "_" .. i)
			end	
		end
	elseif weaponID then -- TODO: should just be else?
		if weaponID == 1 and unitDef.name:find("overlord") then -- TODO: terrible, just terrible
			multiFlares[weaponID] = {}
			currPoints[weaponID] = 1
			for i = 1, 4 do
				multiFlares[weaponID][i] = piece("flare_" .. weaponID .. "_" .. i)
			end
		end
		flares[weaponID] = piece ("flare_" .. weaponID)
		if weaponID > 25 then
			extraSignals[weaponID] = {}
		end
	end
	if info.turretIDs[weaponID] then
		turrets[weaponID] = piece("turret_" .. weaponID)
	end
	if info.mantletIDs[weaponID] then
		mantlets[weaponID] = piece("mantlet_" .. weaponID)
	end
	if info.barrelIDs[weaponID] then
		barrels[weaponID] = piece("barrel_" .. weaponID)
	end
	if info.trackEmitterIDs[weaponID] then
		trackEmitters[weaponID] = piece("emitter_" .. weaponID)
	end
end

function script.Create()
	Spring.SetUnitAlwaysVisible(unitID, true)
	--Spring.SetUnitNoSelect(unitID, true)
	Setup()
	StartThread(fx)
	StartThread(Drop)
end

--[[function BugOut()
	--Spring.Echo("Oh shit, buggin' out!")
	Signal(0) -- kill anything with a numerical signal mask
	Signal() -- kill everything else
	StartThread(TakeOff)
end]]


function script.AimWeapon(weaponID, heading, pitch)
	if noFiring then return false end
	if weaponID < 25 then
		Signal(2 ^ (weaponID - 1))
		SetSignalMask(2 ^ (weaponID - 1))
	elseif missileWeaponIDs[weaponID] then -- can only use 24 weapons in this way, so LRM are seperate
		Signal(missileSignals[weaponID])
		SetSignalMask(missileSignals[weaponID])
	else -- LAMS
		Signal(extraSignals[weaponID])
		SetSignalMask(extraSignals[weaponID])
	end
	if amsIDs[weaponID] then 
		return true
	end
	-- use a weapon-specific turret if it exists
	if trackEmitters[weaponID] then -- LBLs
		Turn(trackEmitters[weaponID], y_axis, heading, TURRET_SPEED)
		WaitForTurn(trackEmitters[weaponID], y_axis)
	elseif turrets[weaponID] then
		Turn(turrets[weaponID], y_axis, heading, TURRET_SPEED)
	elseif mainTurretIDs[weaponID] then -- otherwise use main
		Turn(turret, y_axis, heading, TURRET_SPEED)
	elseif weaponProgenitors[weaponID] then
		-- no-op, we let the progenitor do heading aiming
	elseif flares[weaponID] then
		Turn(flares[weaponID], y_axis, heading)
	end
	if mantlets[weaponID] then
		if info.minpitches[weaponID] and pitch < info.minpitches[weaponID] then 
			return false 
		end
		Turn(mantlets[weaponID], x_axis, -pitch, ELEVATION_SPEED)
	elseif missileWeaponIDs[weaponID] then -- yeah it happens if, in this case, launchpoint_1_# are attached to launcher_1 but launchpoint_2_# and 3 are attached to launcher_1 as well
		if launchers[weaponID] then
			Turn(launchers[weaponID], x_axis, -pitch, ELEVATION_SPEED)
		elseif weaponID > 1 and launchers[1] then
			Turn(launchers[1], x_axis, -pitch, ELEVATION_SPEED)
		elseif launchPoints[weaponID] then
			for i = 1, burstLengths[weaponID] do
				Turn(launchPoints[weaponID][i], x_axis, -pitch, ELEVATION_SPEED)
			end
		end
	elseif flares[weaponID] then
		Turn(flares[weaponID], x_axis, -pitch)
	end
	if weaponProgenitors[weaponID] then
		WaitForTurn(piece(weaponProgenitors[weaponID]), y_axis)
	end
	if mantlets[weaponID] then
		WaitForTurn(mantlets[weaponID], x_axis)
	end
	return WeaponCanFire(weaponID)
end

function script.BlockShot(weaponID, targetID, userTarget)
	if amsIDs[weaponID] then return false end
	local minRange = minRanges[weaponID]
	if minRange then
		local distance
		if targetID then
			distance = GetUnitSeparation(unitID, targetID, true)
		elseif userTarget then
			local cmd = GetUnitCommands(unitID, 1)[1]
			if cmd.id == CMD.ATTACK then
				local tx,ty,tz = unpack(cmd.params)
				distance = GetUnitDistanceToPoint(unitID, tx, ty, tz, false)
			end
		end
		if distance < minRange then return true end
	end
	local jammable = jammableIDs[weaponID]
	if jammable then
		if targetID then
			local jammed = GetUnitUnderJammer(targetID) and (not IsUnitNARCed(targetID)) and (not IsUnitTAGed(targetID))
			if jammed then
				--Spring.Echo("Can't fire weapon " .. weaponID .. " as target is jammed")
				Spring.SetUnitRulesParam(unitID, "MISSILE_TARGET_JAMMED", Spring.GetGameFrame(), {inlos = true})
				return true 
			else
				Spring.SetUnitRulesParam(targetID, "ENEMY_MISSILE_LOCK", Spring.GetGameFrame(), {inlos = true})
			end
		end
	end
	--if #cargo > 0 then StartThread(Unload, targetID) end
	return false
end

function script.FireWeapon(weaponID)
	if barrels[weaponID] and barrelRecoils[weaponID] then
		Move(barrels[weaponID], z_axis, -barrelRecoils[weaponID], BARREL_SPEED)
		WaitForMove(barrels[weaponID], z_axis)
		Move(barrels[weaponID], z_axis, 0, 10)
	end
	if not missileWeaponIDs[weaponID] and not flareOnShots[weaponID] and not multiFlares[weaponID] then
		EmitSfx(flares[weaponID], SFX.CEG + weaponID)
	end
end

function script.Shot(weaponID)
	if missileWeaponIDs[weaponID] and launchPoints[weaponID] then
		EmitSfx(launchPoints[weaponID][currPoints[weaponID]], SFX.CEG + weaponID)
        currPoints[weaponID] = currPoints[weaponID] + 1
        if currPoints[weaponID] > burstLengths[weaponID] then 
			currPoints[weaponID] = 1
        end
	elseif multiFlares[weaponID] then
		currPoints[weaponID] = currPoints[weaponID] + 1
        if currPoints[weaponID] > burstLengths[weaponID] then 
			currPoints[weaponID] = 1
        end
	elseif 	missileWeaponIDs[weaponID] then
		EmitSfx(launchers[weaponID], SFX.CEG + weaponID)
	elseif flareOnShots[weaponID] then
		if not flares[weaponID] then Spring.Echo("script Dropship.lua, no flare for weapon", weaponID) else
			EmitSfx(flares[weaponID], SFX.CEG + weaponID)
		end
	end
end

function script.AimFromWeapon(weaponID) 
	return trackEmitters[weaponID] or turrets[weaponID] or launchers[weaponID] or flares[weaponID] or 1
end

function script.QueryWeapon(weaponID) 
	if missileWeaponIDs[weaponID] then
		return launchPoints[weaponID] and launchPoints[weaponID][currPoints[weaponID]] or launchers[weaponID] or 1
	elseif multiFlares[weaponID] then
		return multiFlares[weaponID][currPoints[weaponID]] or 1
	else
		return flares[weaponID] or 1
	end
end

crashing = false
landed = false
function script.HitByWeapon(x, z, weaponID, damage)
	if damage > Spring.GetUnitHealth(unitID) and not landed then
		if not crashing then
			crashing = true
			for i, cargoID in ipairs(cargo) do
				local inTransit = Spring.GetUnitTransporter(cargoID) == unitID
				if inTransit then -- only destroy it if we're still carrying it
					Spring.DestroyUnit(cargoID, false, true)
				end
			end
			Signal() -- should kill ALL threads
			--Signal(1)
			--Signal(fx)
			Spring.MoveCtrl.Enable(unitID)
			Spring.MoveCtrl.SetRelativeVelocity(unitID, 0, 0, unitDef.customParams.dropship == "mech" and 0 or 3)
			Spring.MoveCtrl.SetGravity(unitID, 1.4 * GRAVITY)	
			Spring.MoveCtrl.SetCollideStop(unitID, true)
			Spring.MoveCtrl.SetTrackGround(unitID, true)
			return 1
		end
		return 0 -- do no further damage until we are landed
	end
end

function script.Killed()
	AerosLost(false)
	local x,y,z = Spring.GetUnitPosition(unitID)
	y = Spring.GetGroundHeight(x,z) + 5
	for i = 1, 5 do
		GG.GroundDust("dropship_heavy_dust", x,y,z, 0,1,0, 0,1, unitID)
	end
	GG.GroundDust("mech_jump_dust", x,y,z, 0,1,0, 0,1, unitID)
	
	Explode(piece("hull") or piece("body"), SFX.SHATTER)
	for _, turret in pairs(turrets) do
		Explode(turret, SFX.FIRE + SFX.FALL + SFX.RECURSIVE)	
	end
	for _, gear in pairs(gears) do
		Explode(gear.gear, SFX.FIRE + SFX.FALL + SFX.RECURSIVE)
		if gear.joint then
			Explode(gear.joint, SFX.FIRE + SFX.FALL + SFX.RECURSIVE)	
			Explode(gear.door, SFX.FIRE + SFX.FALL + SFX.RECURSIVE)	
		end
	end
	
	if unitDef.customParams.dropship == "mech" then
		-- TODO: this awful hack no longer works, and always visible still doesn't work either, yay.
		-- This is a really awful hack , built on top of another hack. 
		-- There's some issue with alwaysVisible not working (http://springrts.com/mantis/view.php?id=4483)
		-- So instead make the owner the decal unit spawned by the teams starting beacon, as it can never die
		local nukeID = Spring.SpawnProjectile(WeaponDefNames["meltdown"].id, {pos = {x,y,z}, owner = unitID, team = teamID, ttl = 20})
		Spring.SetProjectileAlwaysVisible(nukeID, true)
		GG.NotifyDropshipDied(teamID) -- let flagManager know you screwed up, Mechcommander
		return 0 -- no corpse if you were just atomised in a fusion explosion
	end
	
	return 1
end