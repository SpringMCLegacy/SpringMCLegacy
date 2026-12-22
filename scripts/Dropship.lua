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
up = false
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
		GG.SetSquad(cargoID, teamID) -- will ignore non-vehicles
		Spring.SetUnitCOBValue(cargoID, COB.ACTIVATION, 0)
		env = Spring.UnitScript.GetScriptEnv(cargoID)
		if env.ParentBeacon then
			Spring.UnitScript.CallAsUnit(cargoID, env.ParentBeacon, targetID, beaconID)
		end
		if env.EnCrate then
			Spring.UnitScript.CallAsUnit(cargoID, env.EnCrate)
		end
	end
end

-- AERODYNE FLIGHT (Leopard, Avenger, Bishop, Mark VII)
-- The unit itself only carries position and yaw, pitch and roll are applied to the body piece.
-- Velocity is set every frame towards the next point on the path, so motion stays smooth and
-- one leg always starts with the velocity the last one ended with.
FRAME = 33 -- ms, one sim frame
flight = {yaw = 0, pitch = 0, roll = 0, vx = 0, vy = 0, vz = 0}

function Smooth(s)
	s = math.max(0, math.min(1, s))
	return s * s * s * (s * (s * 6 - 15) + 10)
end

function FlightStart(bodyPiece, x, y, z, yaw, pitch, vx, vy, vz)
	flight.body, flight.yaw, flight.pitch, flight.roll = bodyPiece, yaw, pitch, 0
	flight.vx, flight.vy, flight.vz = vx, vy, vz
	flight.turn = nil
	Spring.MoveCtrl.Enable(unitID)
	Spring.MoveCtrl.SetPosition(unitID, x, y, z)
	Spring.MoveCtrl.SetGravity(unitID, 0)
	Spring.MoveCtrl.SetRelativeVelocity(unitID, 0, 0, 0)
	Spring.MoveCtrl.SetVelocity(unitID, 0, 0, 0)
	Spring.MoveCtrl.SetRotation(unitID, 0, yaw, 0)
	Turn(bodyPiece, x_axis, pitch)
	Turn(bodyPiece, z_axis, 0)
end

-- yaw by angle (radians, + is to port) over a number of frames, carries on across legs
function FlightTurn(angle, frames)
	flight.turn = {from = flight.yaw, angle = angle, frame = 0, frames = frames}
end

function FlightStop()
	flight.vx, flight.vy, flight.vz = 0, 0, 0
	Spring.MoveCtrl.SetVelocity(unitID, 0, 0, 0)
end

-- move by one frame and ease the attitude towards the wanted pitch & roll
local function FlightStep(vx, vy, vz, pitch, roll, ease)
	while crashing do Sleep(1000) end -- shot down, HitByWeapon has control now
	local turn = flight.turn
	if turn then
		turn.frame = turn.frame + 1
		flight.yaw = turn.from + turn.angle * Smooth(turn.frame / turn.frames)
		if turn.frame >= turn.frames then flight.turn = nil end
	end
	flight.pitch = flight.pitch + (pitch - flight.pitch) * ease
	flight.roll = flight.roll + (roll - flight.roll) * ease
	flight.vx, flight.vy, flight.vz = vx, vy, vz
	Spring.MoveCtrl.SetVelocity(unitID, vx, vy, vz)
	Spring.MoveCtrl.SetRotation(unitID, 0, flight.yaw, 0)
	Turn(flight.body, x_axis, flight.pitch)
	Turn(flight.body, z_axis, flight.roll)
	Sleep(FRAME)
end

-- Fly a smooth curve from wherever we are now to leg.x,y,z, arriving with velocity leg.vx,vy,vz after leg.frames
-- leg.pitch: pitch to settle at (negative is nose up), leg.tilt: most the craft leans into braking and turning
-- leg.follow: point the nose along the path, leg.clearance: stay this far above the terrain on the way
-- leg.onFrame(s): called every frame with progress 0 to 1, return true to abort the leg
-- returns true if aborted
function FlyLeg(leg)
	local x0, y0, z0 = Spring.GetUnitPosition(unitID)
	local vx0, vy0, vz0 = flight.vx, flight.vy, flight.vz
	local frames = leg.frames
	local function Path(s, p0, v0, p1, v1) -- quintic, no acceleration at either end
		local s3 = s * s * s
		local h = s3 * (10 - 15 * s + 6 * s * s)
		return p0 + (p1 - p0) * h
			+ v0 * frames * (s - s3 * (6 - 8 * s + 3 * s * s))
			+ v1 * frames * s3 * (-4 + 7 * s - 3 * s * s)
	end
	local function Point(s)
		return Path(s, x0, vx0, leg.x, leg.vx or 0), Path(s, y0, vy0, leg.y, leg.vy or 0), Path(s, z0, vz0, leg.z, leg.vz or 0)
	end
	local pitch0, pitch1, tilt = flight.pitch, leg.pitch or 0, leg.tilt or 0
	local lift = 0
	for n = 1, frames do
		local s = n / frames
		if leg.onFrame and leg.onFrame(s) then return true end
		local x, y, z = Point(s)
		if leg.clearance then -- look ahead for hills
			local wanted = 0
			for ahead = 0, 30, 10 do
				local px, py, pz = Point(math.min(1, (n + ahead) / frames))
				wanted = math.max(wanted, Spring.GetGroundHeight(px, pz) + leg.clearance - py)
			end
			lift = lift + (wanted - lift) * 0.1
			y = y + lift * (1 - Smooth((s - 0.7) / 0.3))
		end
		local cx, cy, cz = Spring.GetUnitPosition(unitID)
		local vx, vy, vz = x - cx, y - cy, z - cz
		-- lean the lift jets against the acceleration
		local ax, az = vx - flight.vx, vz - flight.vz
		local sin, cos = math.sin(flight.yaw), math.cos(flight.yaw)
		local LIFT = 0.3
		local leanPitch = math.atan2(ax * sin + az * cos, LIFT)
		local leanRoll = -math.atan2(ax * cos - az * sin, LIFT)
		leanPitch = math.max(-tilt, math.min(tilt, leanPitch))
		leanRoll = math.max(-tilt, math.min(tilt, leanRoll))
		if leg.follow and (vx * vx + vz * vz) > 1 then
			local diff = (math.atan2(vx, vz) - flight.yaw + math.pi) % (2 * math.pi) - math.pi
			flight.yaw = flight.yaw + diff * 0.15
		end
		FlightStep(vx, vy, vz, pitch0 + (pitch1 - pitch0) * Smooth(s) + leanPitch, leanRoll, 0.12)
	end
	return false
end

-- Accelerate away and pull up into a near vertical climb to orbit
-- topSpeed in elmos per frame, burnAt: progress at which the main burn starts and onBurn is called
function FlyToOrbit(frames, topSpeed, burnAt, onBurn)
	local vx0, vy0, vz0 = flight.vx, flight.vy, flight.vz
	local speed = math.sqrt(vx0 * vx0 + vy0 * vy0 + vz0 * vz0)
	local speed0 = speed
	local pitch0 = flight.pitch
	local climb0 = math.max(0, math.atan2(vy0, math.sqrt(vx0 * vx0 + vz0 * vz0))) -- already climbing? carry on from there
	local burning = false
	flight.turn = nil
	for n = 1, frames do
		local s = n / frames
		if not burning and s >= burnAt then
			burning = true
			onBurn()
		end
		-- gentle at first, then the burn builds up
		speed = speed0 + (topSpeed - speed0) * (0.15 * s + 0.85 * s * s * s)
		local climb = climb0 + (math.rad(82) - climb0) * Smooth(s / (burnAt * 1.4))
		local nose = math.rad(82) * Smooth((n + 15) / (frames * burnAt * 1.4)) -- nose leads the flight path
		local blend = Smooth(n / 60)
		local fwd = speed * math.cos(climb)
		local vx = vx0 + (fwd * math.sin(flight.yaw) - vx0) * blend
		local vy = vy0 + (speed * math.sin(climb) - vy0) * blend
		local vz = vz0 + (fwd * math.cos(flight.yaw) - vz0) * blend
		FlightStep(vx, vy, vz, pitch0 * (1 - blend) - nose, 0, 0.12)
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
	local x,y,z = Spring.GetUnitPosition(unitID)
	y = Spring.GetGroundHeight(x,z) + 5
	for i = 1, 5 do
		Spring.SpawnCEG("dropship_heavy_dust", x,y,z)
	end
	Spring.SpawnCEG("mech_jump_dust", x,y,z)
	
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