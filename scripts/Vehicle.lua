-- Vehicle Script
-- useful global stuff
info = GG.lusHelper[unitDefID]

moving = false

-- localised API functions
local SetUnitRulesParam = Spring.SetUnitRulesParam
local GetUnitSeparation = Spring.GetUnitSeparation
local GetUnitCommands   = Spring.GetUnitCommands
local GetUnitLastAttackedPiece = Spring.GetUnitLastAttackedPiece
-- localised GG functions
local GetUnitDistanceToPoint = GG.GetUnitDistanceToPoint

function PlaySound(sound, volume, channel)
	GG.PlaySoundAtUnit(unitID, sound, volume, channel)
end

-- includes
include "smokeunit.lua"
include "aimShare.lua" -- one weapon at a time turns the main turret, see that file

-- Info from lusHelper gadget
numWeapons = info.numWeapons
heatLimit = info.heatLimit
baseCoolRate = info.coolRate
local coolRate = baseCoolRate
local inWater = false
local activated = true
local lastFiredWeapon = 0

local missileWeaponIDs = info.missileWeaponIDs
local flareOnShots = info.flareOnShots
local jammableIDs = info.jammableIDs
local launcherIDs = info.launcherIDs
local barrelRecoils = info.barrelRecoilDist
local burstLengths = info.burstLengths
local firingHeats = info.firingHeats
local ammoTypes = info.ammoTypes
local minRanges = info.minRanges
local spinSpeeds = info.spinSpeeds
local spinUpTimes = info.spinUpTimes
local maxAmmo = info.maxAmmo
local currAmmo = {} -- copy maxAmmo table into currAmmo
for k,v in pairs(maxAmmo) do 
	currAmmo[k] = v 
	SetUnitRulesParam(unitID, "ammo_" .. k, 100)
end
local amsIDs = info.amsIDs
local hover = info.hover
local wheeled = unitDef.customParams.wheels
local vtol = info.vtol
local aero = info.aero
local mainTurretIDs = info.mainTurretIDs
local turretOnTurretIDs = info.turretOnTurretIDs
local turretOnTurretSides = info.turretOnTurretSides

local weaponProgenitors = info.weaponProgenitors
local limbHPs = {}
local steerWheels = {[1] = true, [info.numWheels/2+1] = true}
-- Mobility damage: every destroyed wheel (wheeled units) or track (tracked units) lowers top speed
-- and adds a hull wobble. Speed never reaches 0: half the parts lost = 60%, all lost = 25%,
-- linear in between, so any wheel count scales the same way.
local MOBILITY_HALF_MULT = 0.6
local MOBILITY_MIN_MULT = 0.25
local mobilityPerSide = 0 -- wheels or tracks per side
if not (hover or vtol or aero) then
	mobilityPerSide = wheeled and (info.numWheels / 2) or 1
end
local mobilityLost = {l = 0, r = 0}
local mobilityMult = 1 -- from wheel/track damage
local taskSpeedMult = 1 -- from scripted tasks (salvage load etc.)
local speedHeld = false -- true while a script holds the unit with MoveCtrl (deploy, transport)
local bodyLean = 0 -- resting roll of the hull towards the more damaged side
local mobilityWobbling = false
for limb,limbHP in pairs(info.limbHPs) do -- copy table from defaults
	limbHPs[limb] = limbHP
	SetUnitRulesParam(unitID, "limb_hp_" .. limb, 100)
end

--Turning/Movement Locals
local TURRET_SPEED = info.turretTurnSpeed
local TURRET_2_SPEED = info.turret2TurnSpeed
local ELEVATION_SPEED = info.elevationSpeed
local BARREL_SPEED = info.barrelRecoilSpeed
local SPIN_WAIT_MULT = 5 -- how many times spinSpeed to wait
local WHEEL_SPEED = info.wheelSpeed
local WHEEL_ACCEL = info.wheelAccel
local RESTORE_DELAY = Spring.UnitScript.GetLongestReloadTime(unitID) * 2

local currLaunchPoint = 1
local currHeatLevel = 0
local excessHeat = 0
SetUnitRulesParam(unitID, "heat", 0)
SetUnitRulesParam(unitID, "excess_heat", 0)

--piece defines
local body, turret = piece ("body", "turret")

local wheels = {}
local trackr, trackl, wakepoint, rotor
if hover then
	wakepoint = piece ("wakepoint")
elseif vtol then
	include "anims/vtol.lua" -- hull attitude, rotors, rotor wash and engine sounds
elseif aero then
	-- no op
else
	trackr, trackl = piece ("trackr", "trackl")
	for i = 1, info.numWheels do
		wheels[i] = piece ("wheel"..i)
	end
end

local wakepoint = piece ("wakepoint")

local flares = {}
local turrets = {}
local mantlets = {}
local barrels = {}
local launchers = {}
local launchPoints = {}
local currPoints = {}
local spinners = {}
local playerDisabled = {}
for weaponID = 1, info.numWeapons do
	if missileWeaponIDs[weaponID] then
		if launcherIDs[weaponID] then
			launchers[weaponID] = piece("launcher_" .. weaponID)
		end
		launchPoints[weaponID] = {}
		currPoints[weaponID] = 1
		for i = 1, burstLengths[weaponID] do
			launchPoints[weaponID][i] = piece("launchpoint_" .. weaponID .. "_" .. i)
		end	
	elseif weaponID then
		flares[weaponID] = piece ("flare_" .. weaponID)
	end
	if info.turretIDs[weaponID] then
		turrets[weaponID] = piece("turret_" .. weaponID)
	end
	if info.mantletIDs[weaponID] then
		mantlets[weaponID] = piece("mantlet_" .. weaponID)
	end
	if spinSpeeds[weaponID] then
		spinners[weaponID] = {
			pieceNum = piece("barrels_" .. weaponID),
			state = 0,
			wait = math.deg(spinSpeeds[weaponID]) * SPIN_WAIT_MULT,
			upWait = spinUpTimes[weaponID] or math.deg(spinSpeeds[weaponID]) * SPIN_WAIT_MULT, -- 0 = fires at once
		}
	elseif info.barrelIDs[weaponID] then
		barrels[weaponID] = piece("barrel_" .. weaponID)
	end
	playerDisabled[weaponID] = false
	SetUnitRulesParam(unitID, "weapon_" .. weaponID, "active")
end

local SIG_RESTORE = {} -- one restore thread for the whole vehicle, killed whenever any weapon aims
local function RestoreAfterDelay()
	Signal(SIG_RESTORE)
	SetSignalMask(SIG_RESTORE)
	Spring.SetUnitRulesParam(unitID, "fighting", 1)
	Sleep(RESTORE_DELAY)
	if turret then
		AimShareReset(turret)
		AimShareTurn(turret, 0, TURRET_SPEED)
	end
	for id in pairs(mantlets) do
		Turn(mantlets[id], x_axis, 0, ELEVATION_SPEED)
	end
	for id in pairs(launchers) do
		Turn(launchers[id], x_axis, 0, ELEVATION_SPEED)
	end
	Spring.SetUnitRulesParam(unitID, "fighting", 0)
	GG.Embark(unitID)
	--Spring.Echo(unitID, "RestoreAfterDelay called GG.Embark")
end

-- non-local function called by gadgets/game_ammo.lua
function ChangeAmmo(ammoType, amount) 
	local newAmmoLevel = currAmmo[ammoType] + amount -- amount is a -ve to deduct
	if newAmmoLevel <= maxAmmo[ammoType] then
		currAmmo[ammoType] = newAmmoLevel
		SetUnitRulesParam(unitID, "ammo_" .. ammoType, 100 * newAmmoLevel / maxAmmo[ammoType])
		return true -- Ammo was changed
	end
	return false -- Ammo was not changed
end

local function SpinBarrels(weaponID, start)
	local spinfo = spinners[weaponID]
	Signal(spinfo)
	SetSignalMask(spinfo)
	if start and spinfo.state == 0 then
		if spinfo.upWait > 0 then
			spinfo.state = 1
			Spin(spinfo.pieceNum, z_axis, spinSpeeds[weaponID], spinSpeeds[weaponID] / SPIN_WAIT_MULT)
			Sleep(spinfo.upWait) -- spin up wait
		else
			Spin(spinfo.pieceNum, z_axis, spinSpeeds[weaponID])
		end
		spinfo.state = 2
	elseif not start and spinfo.state > 0 then
		Sleep(spinfo.wait) -- spin down wait
		StopSpin(spinfo.pieceNum, z_axis, spinSpeeds[weaponID]/10)
		spinfo.state = 0
	end
end

function ChangeHeat(amount)
	currHeatLevel = currHeatLevel + amount
	if currHeatLevel > heatLimit then
		excessHeat = excessHeat + currHeatLevel - heatLimit
		currHeatLevel = heatLimit
		if excessHeat >= heatLimit then
			Spring.DestroyUnit(unitID, true)
		end
	elseif currHeatLevel < 0 then
		currHeatLevel = 0
	end
	SetUnitRulesParam(unitID, "heat", math.floor(100 * currHeatLevel / heatLimit))
	SetUnitRulesParam(unitID, "excess_heat", math.floor(100 * excessHeat / heatLimit))
end

local function CoolOff()
	local min = math.min
	-- localised API functions
	local AddUnitSeismicPing = Spring.AddUnitSeismicPing
	local GetGameFrame = Spring.GetGameFrame
	local GetGroundHeight = Spring.GetGroundHeight
	local GetUnitBasePosition = Spring.GetUnitBasePosition
	local SetUnitWeaponState = Spring.SetUnitWeaponState
	-- lusHelper info
	local reloadTimes = info.reloadTimes
	local numWeapons = info.numWeapons
	local waterCoolRate = info.waterCoolRate
	local hasEcm = info.hasEcm
	-- variables	
	local heatElevated = false
	local heatCritical = false
	while true do
		local heatElevatedLimit = 0.5 * heatLimit
		local heatCriticalLimit = 0.9 * heatLimit
		coolRate = baseCoolRate -- reset coolRate in case of perk
		if inWater then
			local x, _, z = GetUnitBasePosition(unitID)
			local depth = min(4, GetGroundHeight(x, z) / -10)
			coolRate = baseCoolRate * waterCoolRate * depth
		end
		if currHeatLevel > heatCriticalLimit then 
			if not heatCritical then -- either elevated->critical or normal->critical
				heatElevated = false
				heatCritical = true
				-- halt weapon fire here
				for weaponID = 1, numWeapons do
					SetUnitWeaponState(unitID, weaponID, {reloadTime = 99999, reloadFrame = 99999})
				end
			end
		elseif currHeatLevel > heatElevatedLimit then
			if heatCritical and not heatElevated then -- critical -> elevated
				heatElevated = true
				excessHeat = excessHeat / 2
			elseif not heatElevated then -- normal -> elevated
				heatElevated = true
				-- reduce weapon rate here
				for weaponID = 1, numWeapons do
					local reload = reloadTimes[weaponID] * 2
					SetUnitWeaponState(unitID, weaponID, {reloadTime = reload})
				end
			end
		else
			if heatCritical then -- critical->elevated->normal
				-- reset weapon rate here
				for weaponID = 1, numWeapons do
					local currFrame = GetGameFrame()
					SetUnitWeaponState(unitID, weaponID, {reloadTime = reloadTimes[weaponID], reloadFrame = currFrame + reloadTimes[weaponID] * 30})
				end
			elseif heatElevated then -- elevated->normal
				-- reset weapon rate here
				for weaponID = 1, numWeapons do
					SetUnitWeaponState(unitID, weaponID, {reloadTime = reloadTimes[weaponID]})
				end
			end
			heatCritical = false
			heatElevated = false
			excessHeat = 0 -- if we managed to return to normal heat, remove all excess
		end
		ChangeHeat(-coolRate)
		if hasEcm and not moving then
			AddUnitSeismicPing(unitID, 20)
		end
		Sleep(1000) -- cools once per second
	end
end

local SIG_WAKE = 2 ^ (info.numWeapons + 1)
local function HoverWake(water)
	Signal(SIG_WAKE)
	SetSignalMask(SIG_WAKE)

	while true do
		GG.EmitSfxName(unitID, wakepoint, "hover_dust")
		Sleep(100)
	end
end

function script.setSFXoccupy(terrainType)
	if vtol or aero then return end
	if terrainType == 2 or terrainType == 1 then -- water
		inWater = true
	else
		inWater = false
		coolRate = baseCoolRate
	end
	if wakepoint then
		StartThread(HoverWake, inWater)
	end
end

function ToggleWeapon(weaponID, code)
	-- codes are: 1: destroyed, 2: repaired, nil implies player toggle
	if not code then
		playerDisabled[weaponID] = not playerDisabled[weaponID]
		SetUnitRulesParam(unitID, "weapon_" .. weaponID, playerDisabled[weaponID] and "disabled" or "active")
	elseif code == 1 then
		SetUnitRulesParam(unitID, "weapon_" .. weaponID, "destroyed")
	elseif code == 2 then
		-- restore to previous setting
		SetUnitRulesParam(unitID, "weapon_" .. weaponID, playerDisabled[weaponID] and "disabled" or "active")
	end
end

function SmokeLimb(limb, piece)
	local maxHealth = info.limbHPs[limb] / 100
	while not limb:find("wheel") do -- only smoke if it is not a wheel
		local health = limbHPs[limb]/maxHealth
		if (health <= 66) then -- only smoke if less then 2/3rd limb maxhealth left
			EmitSfx(piece, SFX.CEG + info.numWeapons + 2)
			EmitSfx(piece, SFX.CEG + info.numWeapons + 3)
		end
		Sleep(20*health + 150)
	end
end

function FallOver(dir, angle)
	Spring.MoveCtrl.Enable(unitID)
	local dir = (dir == "l") and -1 or 1
	Turn(body, z_axis, dir * math.rad(angle))
end

-- applies the combined damage and task speed multipliers
function ApplySpeed()
	if speedHeld then return end
	GG.SpeedChange(unitID, unitDefID, taskSpeedMult * mobilityMult)
end

local WOBBLE_YAW_MAX = math.rad(5) -- hull swing either side, all parts lost
local WOBBLE_ROLL_MAX = math.rad(3)
local WOBBLE_PITCH_MAX = math.rad(1.5)
local LEAN_MAX = math.rad(4) -- resting lean with one whole side gone
local function MobilityFraction()
	if mobilityPerSide <= 0 then return 0 end
	return (mobilityLost.l + mobilityLost.r) / (mobilityPerSide * 2)
end

local function MobilityWobble()
	local sign = 1
	while true do
		local frac = MobilityFraction()
		if frac > 0 and moving then
			-- swings get wider and quicker the more wheels/tracks are gone
			local halfPeriod = 0.9 - 0.45 * frac -- seconds per swing
			local yaw = WOBBLE_YAW_MAX * frac * sign * (0.6 + 0.4 * math.random())
			local roll = bodyLean + WOBBLE_ROLL_MAX * frac * sign * (0.5 + 0.5 * math.random())
			local pitch = WOBBLE_PITCH_MAX * frac * (math.random() * 2 - 1)
			Turn(body, y_axis, yaw, 2 * WOBBLE_YAW_MAX * frac / halfPeriod)
			Turn(body, z_axis, roll, (2 * WOBBLE_ROLL_MAX * frac + LEAN_MAX) / halfPeriod)
			Turn(body, x_axis, pitch, 2 * WOBBLE_PITCH_MAX * frac / halfPeriod)
			Sleep(math.floor(halfPeriod * 1000))
			sign = -sign
		else
			-- parked (or fully repaired): settle onto the resting lean
			Turn(body, y_axis, 0, WOBBLE_YAW_MAX)
			Turn(body, z_axis, bodyLean, LEAN_MAX)
			Turn(body, x_axis, 0, WOBBLE_PITCH_MAX)
			Sleep(250)
			if frac <= 0 and bodyLean == 0 then
				mobilityWobbling = false
				return
			end
		end
	end
end

-- delta: +1 part destroyed, -1 part repaired
local function MobilityChanged(side, delta)
	if mobilityPerSide <= 0 then return end
	mobilityLost[side] = math.max(0, math.min(mobilityPerSide, mobilityLost[side] + delta))
	local frac = MobilityFraction()
	if frac <= 0.5 then
		mobilityMult = 1 - (1 - MOBILITY_HALF_MULT) * frac / 0.5
	else
		mobilityMult = MOBILITY_HALF_MULT - (MOBILITY_HALF_MULT - MOBILITY_MIN_MULT) * (frac - 0.5) / 0.5
	end
	bodyLean = LEAN_MAX * (mobilityLost.r - mobilityLost.l) / mobilityPerSide
	SetUnitRulesParam(unitID, "mobility_mult", mobilityMult)
	--Spring.Echo(unitDef.name, "mobility lost", mobilityLost.l, mobilityLost.r, "speed mult", mobilityMult)
	ApplySpeed()
	if not mobilityWobbling and (frac > 0 or bodyLean ~= 0) then
		mobilityWobbling = true
		StartThread(MobilityWobble)
	end
end

local trackWheelLost = {} -- side => wheel number hidden along with that track
function hideLimbPieces(limb, hide)
	local limbWeapons = EMPTY -- can safely use EMPTY here as will be replaced, not modified
	local rootPiece = piece(limb)
	if limb == "turret" then
		limbWeapons = mainTurretIDs
		Spring.SetUnitMidAndAimPos(unitID, 0, 0, 0, 0, -1, 0, true)
	elseif limb:find("wheel") then
		local wheelNum = limb:sub(6,-1)
		local side = "r"
		if tonumber(wheelNum) > (info.numWheels/2) then -- left
			side = "l"
		end
		if wheeled then
			MobilityChanged(side, hide and 1 or -1)
		end
	elseif limb:find("track") then
		local side = limb:sub(6,-1)
		if not wheeled then
			MobilityChanged(side, hide and 1 or -1)
		end
		RecursiveHide(rootPiece, hide) -- hide track first
		-- also blow off one road wheel on that side, and bring the same one back on repair
		if hide or not trackWheelLost[side] then
			local half = info.numWheels / 2
			trackWheelLost[side] = half >= 1 and math.random(1, half) + ((side == "l" and half) or 0) or nil
		end
		rootPiece = trackWheelLost[side] and wheels[trackWheelLost[side]]
		if not hide then trackWheelLost[side] = nil end
		if not rootPiece then return end
	else  -- assume limb is a wing or rotor
		if hide then
			SetUnitValue(COB.CRASHING, 1)
		end
	end
	RecursiveHide(rootPiece, hide)
	if hide then
		GG.ExplosionFX("limbexplode", Spring.GetUnitPiecePosDir(unitID, rootPiece))
		Explode(rootPiece, SFX.FIRE + SFX.SMOKE + SFX.RECURSIVE)
		for id, valid in pairs(limbWeapons) do
			if valid then
				local weapDef = WeaponDefs[unitDef.weapons[id].weaponDef]
				--Spring.Echo(unitDef.humanName .. ": " .. weapDef.name .. " destroyed!")
				ToggleWeapon(id, 1)
			end
		end
	else
		for id, valid in pairs(limbWeapons) do
			if valid then
				local weapDef = WeaponDefs[unitDef.weapons[id].weaponDef]
				ToggleWeapon(id, 2)
			end
		end		
	end
end

function limbHPControl(limb, damage)
	local currHP = limbHPs[limb]
	--Spring.Echo(limb, currHP, damage)
	if currHP and currHP > 0 or damage < 0 then
		local newHP = math.min(limbHPs[limb] - damage, info.limbHPs[limb]) -- don't allow HP above max
		if newHP < 0 then 
			hideLimbPieces(limb, true)
			newHP = 0
		elseif currHP == 0 then -- can only get here if damage < 0 i.e. repairing
			hideLimbPieces(limb, false)
		end
		limbHPs[limb] = newHP
		SetUnitRulesParam(unitID, "limb_hp_" .. limb, newHP/info.limbHPs[limb]*100)
	end
	return currHP
end

function script.HitByWeapon(x, z, weaponID, damage)
	local wd = WeaponDefs[weaponID]
	if not wd then return damage end
	if SupportHit then SupportHit() end -- a deployed Savior shuts its platform
	local heatDamage = wd.customParams.heatdamage or 0
	--Spring.Echo(wd.customParams.heatdamage)
	ChangeHeat(heatDamage)
	local hitPiece = GetUnitLastAttackedPiece(unitID) or ""
	local module = info.progenitorMap[hitPiece] or "body"
	local limbMult = GG.limbMults[weaponID] or 1
	local mult = 1
	if module == "body" then 
		return damage
	elseif module == "turret" then
		mult = 0.5 -- still apply 50% of the damage to main unit too
		limbHPControl(module, damage) -- MG does not get bonus vs turret
		return damage * mult
	elseif wheeled and hitPiece:find("wheel") then
		mult = 0.1 -- apply only 10% damage
	elseif hitPiece:find("track") then
		mult = 0.1 -- apply only 10% damage
	else -- turret, wing or rotor
		mult = 0.5 -- still apply 50% of the damage to main unit too
	end
	limbHPControl(module, damage * limbMult)
	return damage * mult
end

local cargo = {}
local link = piece("link")
--[[local function Unload(targetID)
	Spring.GiveOrderToUnit(unitID, CMD.STOP, {}, {})
	for i = 1, #cargo do
		local cargoID = cargo[i]
		Spring.UnitScript.AttachUnit(link, cargoID)
		Sleep(60)
		Spring.UnitScript.DropUnit(cargoID)
		Spring.GiveOrderToUnit(cargoID, CMD.ATTACK, {targetID}, {})
		cargo[i] = nil
	end
end]]

function script.TransportPickup(cargoID)
	cargo[#cargo + 1] = cargoID
	Spring.UnitScript.AttachUnit(-1, cargoID)
end

local closeRange = unitDef.losRadius --WeaponDefs[unitDef.weapons[1].weaponDef].range * 0.9
local function Wobble()
	local angleX, angleZ
	local ROCK_ANGLE = 4
	local ROCK_SPEED = math.rad(2.0)
	while true do
		angleX = math.rad(math.random(-ROCK_ANGLE, ROCK_ANGLE))
		angleZ = math.rad(math.random(-ROCK_ANGLE, ROCK_ANGLE))
		
    	Turn(body, x_axis, angleX, ROCK_SPEED)
    	Turn(body, z_axis, angleZ, ROCK_SPEED)
    	WaitForTurn(body, x_axis)
    	WaitForTurn(body, z_axis)
    	Turn(body, x_axis, 0, ROCK_SPEED / 2)
    	Turn(body, z_axis, 0, ROCK_SPEED / 2)
		
    	Sleep(50)
	end
end

local deployed = false
	
function Load(passengerID)
	Spring.UnitAttach(unitID, passengerID, -1)
	--cargo[#cargo + 1] = passengerID
	cargo[passengerID] = true
	deployed = false
end

local function UnLoad(targetID)
	deployed = true
	-- TODO: Animation
	local count = 0
	--Spring.Echo("Target ID is", targetID)
	for passengerID in pairs(cargo) do
		Spring.SetUnitRulesParam(passengerID, "APC", unitID, {["public"] = true})
		Spring.SetUnitLoadingTransport(passengerID, unitID)
		Spring.UnitDetach(passengerID)
		count = count + 1
		Sleep(500)
	end
	GG.DisEmbark(unitID, cargo, targetID, count)
	--cargo = nil -- reset cargo container, so we get a clean roster when they re-embark (perhaps some died :()
end

if unitDef.name == "brv" then
	local STRETCH_SPEED = TURRET_SPEED * 2
	local ARM_FOLD = math.rad(45) -- without a wreck: the upper arm points up, the forearm down to the bed, both this steep
	
	local turret, pitchRef = piece("turret", "pitchref")
	local lArm = {}
	local rArm = {}
	local lHand, rHand = piece("lhand", "rhand")
	for i = 1, 4 do
		lArm[i] = piece("larm" .. i)
		rArm[i] = piece("rarm" .. i)
	end
	local lFinger = {}
	local rFinger = {}
	for i = 1, 4 do
		lFinger[i] = piece("lfinger" .. i)
		rFinger[i] = piece("rfinger" .. i)
	end
	local link = piece("link")
	local bed, lBedWall, rBedWall = piece("bed", "lbedwall", "rbedwall")
	
	-- The trailer: the hitch drags it along and it stands on the ground with its own two bogies, so it cuts
	-- corners, swings in behind the tractor and follows the terrain by itself. See TrailerFollow
	local TRAILER_MAX_YAW = math.rad(65)	-- to the tractor, more than that and it is swung round with it
	local TRAILER_SMOOTH = 0.25				-- of its tilt, per frame. 1 = every bump at once
	local BOGIE_STEER, BOGIE_PITCH, BOGIE_ROLL = math.rad(10), math.rad(14), math.rad(6) -- limits
	local BOGIE_TRAVEL = 4					-- how far the suspension moves up and down
	local FRONT_STEER = math.rad(25)		-- the front tracks of the tractor
	local TRACK_X, TRACK_Z = 16.5, 9		-- where a bogie touches the ground: half its width and length
	local TRACTOR_Z = 15					-- half the length the tractor stands on
	local hitch = piece("hitch")
	local axles = {piece("axle1", "axle2")}
	local steerL, steerR = piece("steerl", "steerr")
	local atan2, sqrt, abs, sin, cos, asin, atan = math.atan2, math.sqrt, math.abs, math.sin, math.cos, math.asin, math.atan
	local min, max = math.min, math.max
	local GetGroundHeight = Spring.GetGroundHeight
	-- which way the trailer points in the world: its left, up and front
	local trailerX, trailerY, trailerZ = {1, 0, 0}, {0, 1, 0}, {0, 0, 1}
	
	local function Clamp(value, limit)
		return max(-limit, min(limit, value))
	end
	
	-- seen from the trailer
	local function TrailerSpace(dx, dy, dz)
		return dx * trailerX[1] + dy * trailerX[2] + dz * trailerX[3],
			dx * trailerY[1] + dy * trailerY[2] + dz * trailerY[3],
			dx * trailerZ[1] + dy * trailerZ[2] + dz * trailerZ[3]
	end
	
	function TrailerFollow()
		local maxStep = 3 * unitDef.speed / 30 -- further than that in a frame: it was put somewhere else
		-- the pieces in the model, the bogies counted from the hitch backwards
		local _, hitchY, hitchZ = Spring.GetUnitPiecePosition(unitID, hitch)
		local axleDist = {}
		for i = 1, 2 do
			local _, _, z = Spring.GetUnitPiecePosition(unitID, axles[i])
			axleDist[i] = hitchZ - z
		end
		local _, bodyY = Spring.GetUnitPiecePosition(unitID, body)
		local _, _, steerZ = Spring.GetUnitPiecePosition(unitID, steerL)
		local wheelBase = 2 * steerZ
		local length = (axleDist[1] + axleDist[2]) / 2 -- the point between the bogies follows the hitch
		
		local lastX, lastY, lastZ, lastYaw = 0, -10000, 0, 0
		local axleX, axleZ, trailerYaw = 0, 0, 0
		local slope, roll, steer, ramp = 0, 0, 0, 0
		local bogies = {{steer = 0, pitch = 0, roll = 0, y = 0}, {steer = 0, pitch = 0, roll = 0, y = 0}}
		local still = 0
		
		-- On the ramp of a Dropship there is only the ground below it to be found, so there the trailer
		-- takes the heights the tractor had at the same place
		local travelled, trail, lastLifted = 0, {}, -10000
		local function Height(x, z, behind)
			local ground = GetGroundHeight(x, z)
			local s = travelled - behind
			if s > lastLifted then return ground end
			for i = #trail, 1, -1 do
				if trail[i].s <= s or i == 1 then
					return trail[i].y and max(ground, trail[i].y) or ground
				end
			end
			return ground
		end
		
		-- in one frame, but as a movement, so that it stays smooth at high frame rates
		local current = {}
		local function Set(func, pieceNum, axis, goal, jump)
			local key = pieceNum * 10 + axis + (func == Move and 5 or 0)
			local change = goal - (current[key] or 0)
			if func == Turn then change = (change + math.pi) % (2 * math.pi) - math.pi end
			if jump then
				func(pieceNum, axis, goal)
			elseif abs(change) > 0.0001 then
				func(pieceNum, axis, goal, abs(change) * 30)
			end
			current[key] = goal
		end
		
		while true do
			local x, y, z = Spring.GetUnitPosition(unitID)
			local front, up = Spring.GetUnitVectors(unitID)
			local yaw = atan2(front[1], front[3])
			local dx, dz = x - lastX, z - lastZ
			local step = sqrt(dx * dx + dz * dz)
			local turned = (yaw - lastYaw + math.pi) % (2 * math.pi) - math.pi
			still = (step > 0.01 or abs(turned) > 0.0005 or abs(y - lastY) > 0.01) and 0 or still + 1
			if still < 30 then -- a while longer, for the smoothing
				local climb = abs(y - lastY)
				local jump = step > maxStep or climb > 20 or climb > 1 + 1.5 * step and Spring.GetUnitTransporter(unitID)
				local lifted = y > GetGroundHeight(x, z) + 1.5
				travelled = travelled + step
				if jump then trail = {} end
				if lifted then lastLifted = travelled end
				if travelled - lastLifted < 150 and (not trail[1] or travelled - trail[#trail].s > 3) then
					trail[#trail + 1] = {s = travelled, y = lifted and y}
					if #trail > 60 then table.remove(trail, 1) end
				end
				
				-- the Dropship carries it down the ramp without tilting it, so the tractor does that itself
				local goal = 0
				if travelled - lastLifted < TRACTOR_Z then
					local back = Height(x - front[1] * TRACTOR_Z, z - front[3] * TRACTOR_Z, TRACTOR_Z)
					local ahead = max(GetGroundHeight(x + front[1] * TRACTOR_Z, z + front[3] * TRACTOR_Z), 2 * y - back)
					goal = Clamp(atan((ahead - back) / (2 * TRACTOR_Z)), math.rad(40))
				end
				ramp = jump and 0 or abs(goal - ramp) < 0.001 and goal or ramp + (goal - ramp) * TRAILER_SMOOTH
				Set(Turn, body, x_axis, -ramp, jump)
				local c, s = cos(ramp), sin(ramp)
				local bx, by, bz = x + up[1] * bodyY, y + up[2] * bodyY, z + up[3] * bodyY
				for i = 1, 3 do
					front[i], up[i] = front[i] * c + up[i] * s, up[i] * c - front[i] * s
				end
				local toHitch = hitchY - bodyY
				local hx, hy, hz = bx + up[1] * toHitch + front[1] * hitchZ, by + up[2] * toHitch + front[2] * hitchZ, bz + up[3] * toHitch + front[3] * hitchZ
				if jump then -- straight behind the tractor
					axleX, axleZ = hx - sin(yaw) * length, hz - cos(yaw) * length
				end
				
				-- sideways: the hitch pulls the bogies along
				local angle = (atan2(hx - axleX, hz - axleZ) - yaw + math.pi) % (2 * math.pi) - math.pi
				local forward = (dx * front[1] + dz * front[3])
				if forward < 0 and not jump then -- backing up: a good driver keeps it straight
					angle = angle * (1 - min(0.5, -forward / length * 2.5))
				end
				angle = Clamp(angle, TRAILER_MAX_YAW)
				local dirX, dirZ = sin(yaw + angle), cos(yaw + angle)
				local swing = jump and 0 or (yaw + angle - trailerYaw + math.pi) % (2 * math.pi) - math.pi
				trailerYaw = yaw + angle
				axleX, axleZ = hx - dirX * length, hz - dirZ * length
				
				-- the ground below the bogies
				for i = 1, 2 do
					local b, dist = bogies[i], axleDist[i]
					local bx, bz, behind = hx - dirX * dist, hz - dirZ * dist, dist - hitchZ
					local sideX, sideZ, alongX, alongZ = dirZ * TRACK_X, -dirX * TRACK_X, dirX * TRACK_Z, dirZ * TRACK_Z
					local lf = Height(bx + sideX + alongX, bz + sideZ + alongZ, behind - TRACK_Z)
					local rf = Height(bx - sideX + alongX, bz - sideZ + alongZ, behind - TRACK_Z)
					local lb = Height(bx + sideX - alongX, bz + sideZ - alongZ, behind + TRACK_Z)
					local rb = Height(bx - sideX - alongX, bz - sideZ - alongZ, behind + TRACK_Z)
					b.height = (lf + rf + lb + rb) / 4
					b.slopeZ = (lf + rf - lb - rb) / (4 * TRACK_Z)
					b.slopeX = (lf + lb - rf - rb) / (4 * TRACK_X)
				end
				local smooth = jump and 1 or TRAILER_SMOOTH
				local rise = hitchY * sqrt(1 + slope * slope) -- of the hitch above the ground on a slope
				slope = slope + ((hy - rise - (bogies[1].height + bogies[2].height) / 2) / length - slope) * smooth
				roll = roll + ((bogies[1].slopeX + bogies[2].slopeX) / 2 - roll) * smooth
				
				-- which way it points
				local n = 1 / sqrt(1 + slope * slope)
				local fx, fy, fz = dirX * n, slope * n, dirZ * n
				local lx, ly, lz = dirZ, roll, -dirX
				local dot = lx * fx + ly * fy + lz * fz
				lx, ly, lz = lx - fx * dot, ly - fy * dot, lz - fz * dot
				n = 1 / sqrt(lx * lx + ly * ly + lz * lz)
				lx, ly, lz = lx * n, ly * n, lz * n
				trailerX, trailerZ = {lx, ly, lz}, {fx, fy, fz}
				trailerY = {fy * lz - fz * ly, fz * lx - fx * lz, fx * ly - fy * lx}
				
				-- the same seen from the tractor
				local leftX, leftY, leftZ = up[2] * front[3] - up[3] * front[2], up[3] * front[1] - up[1] * front[3], up[1] * front[2] - up[2] * front[1]
				local fromX, fromY, fromZ = fx * leftX + fy * leftY + fz * leftZ, fx * up[1] + fy * up[2] + fz * up[3], fx * front[1] + fy * front[2] + fz * front[3]
				Set(Turn, hitch, y_axis, atan2(fromX, fromZ), jump)
				Set(Turn, hitch, x_axis, -asin(Clamp(fromY, 1)), jump)
				Set(Turn, hitch, z_axis, atan2(lx * up[1] + ly * up[2] + lz * up[3], trailerY[1] * up[1] + trailerY[2] * up[2] + trailerY[3] * up[3]), jump)
				
				-- the bogies steer into the turn and take up what the trailer itself can't follow
				for i = 1, 2 do
					local b, dist = bogies[i], axleDist[i]
					if step > 0.1 then
						b.steer = b.steer + (Clamp(atan((length - dist) * swing / step), BOGIE_STEER) - b.steer) * 0.15
					end
					b.pitch = b.pitch + (Clamp(atan(b.slopeZ) - atan(slope), BOGIE_PITCH) - b.pitch) * smooth
					b.roll = b.roll + (Clamp(atan(b.slopeX) - atan(roll), BOGIE_ROLL) - b.roll) * smooth
					b.y = b.y + (Clamp(b.height - (hy - rise - slope * dist), BOGIE_TRAVEL) - b.y) * smooth
					Set(Turn, axles[i], y_axis, b.steer, jump)
					Set(Turn, axles[i], x_axis, -b.pitch, jump)
					Set(Turn, axles[i], z_axis, b.roll, jump)
					Set(Move, axles[i], y_axis, b.y, jump)
				end
				if jump then turned = 0 end
				steer = steer + (Clamp(atan2(wheelBase * turned * (forward < 0 and -1 or 1), max(step, 0.1)), FRONT_STEER) - steer) * 0.2
				Set(Turn, steerL, y_axis, steer, jump)
				Set(Turn, steerR, y_axis, steer, jump)
				lastX, lastY, lastZ, lastYaw = x, y, z, yaw
			end
			Sleep(30) -- every game frame
		end
	end
	
	function SetupArms(reset, sleepDelay)
		Sleep(sleepDelay or 1)
		--TURRET_SPEED = info.turretTurnSpeed
		--ELEVATION_SPEED = info.elevationSpeed
		-- TODO: setup the customparams
--		STRETCH_SPEED = TURRET_SPEED * 2
		--TURRET_SPEED = TURRET_SPEED / 4
		--ELEVATION_SPEED = ELEVATION_SPEED / 4
		
		Turn(turret, y_axis, math.pi, reset and TURRET_SPEED)
		Turn(bed, y_axis, math.pi) -- for correct rotation when attached
		Turn(lArm[1], x_axis, -ARM_FOLD, reset and ELEVATION_SPEED)
		Turn(rArm[1], x_axis, -ARM_FOLD, reset and ELEVATION_SPEED)
		Turn(lArm[2], x_axis, 2 * ARM_FOLD, reset and ELEVATION_SPEED)
		Turn(rArm[2], x_axis, 2 * ARM_FOLD, reset and ELEVATION_SPEED)
		for i = 1, 4 do
			Turn(lFinger[i], x_axis, 0, ELEVATION_SPEED)
			Turn(rFinger[i], x_axis, 0, ELEVATION_SPEED)
		end
		Turn(lBedWall, z_axis, 0, ELEVATION_SPEED)
		Turn(rBedWall, z_axis, 0, ELEVATION_SPEED)
	end

	local function GrabIt(featureID)	
		local fMass = FeatureDefs[Spring.GetFeatureDefID(featureID)].mass
		local slowDown = 2000/fMass
		local pelvis = Spring.GetFeaturePieceMap(featureID).pelvis
		local fx, fy, fz = Spring.GetFeaturePiecePosDir(featureID, pelvis)
		fy = fy + 10
		
		local x,y,z = Spring.GetUnitPiecePosDir(unitID, turret)
		local tx, _, tz = TrailerSpace(fx-x, fy-y, fz-z) -- the arms stand on the trailer, not on the tractor
		local heading = atan2(tx, tz)
		
		-- get arm into position
		Turn(turret, y_axis, heading, TURRET_SPEED)
		WaitForTurn(turret, y_axis)
		for i = 1, 4 do
			Turn(lFinger[i], x_axis, math.rad(35) * (-1)^i, ELEVATION_SPEED)
			Turn(rFinger[i], x_axis, math.rad(35) * (-1)^i, ELEVATION_SPEED)
		end
		Turn(lArm[1], x_axis, 0, ELEVATION_SPEED)
		Turn(rArm[1], x_axis, 0, ELEVATION_SPEED)
		Turn(lArm[2], x_axis, math.rad(25), ELEVATION_SPEED)
		Turn(rArm[2], x_axis, math.rad(25), ELEVATION_SPEED)
		WaitForTurn(rArm[2], x_axis)
		
		x,y,z = Spring.GetUnitPiecePosDir(unitID, pitchRef)
		local dist = GG.Vector.DistanceBetween(x,y,z,fx,fy,fz)
		local _, ty = TrailerSpace(fx-x, fy-y, fz-z)
		local pitch = asin(-ty/dist)
		--Spring.Echo("heading", math.deg(heading), "pitch", math.deg(pitch), "distance", dist)

		Turn(lArm[2], x_axis, pitch, ELEVATION_SPEED*2)
		Turn(rArm[2], x_axis, pitch, ELEVATION_SPEED*2)
		WaitForTurn(rArm[2], x_axis)
		for i = 3, 4 do
			Move(lArm[i], z_axis, (dist-30) / 3, STRETCH_SPEED)
			Move(rArm[i], z_axis, (dist-30) / 3, STRETCH_SPEED)
		end
		WaitForMove(rArm[4], z_axis)
		for i = 1, 4 do
			Turn(lFinger[i], x_axis, 0, ELEVATION_SPEED)
			Turn(rFinger[i], x_axis, 0, ELEVATION_SPEED)
		end
		WaitForTurn(rFinger[4], x_axis)
		GG.FeatureAttach(unitID, link, featureID)
		
		-- picked up, move over bed
		Turn(lBedWall, z_axis, -math.rad(90), ELEVATION_SPEED)
		Turn(rBedWall, z_axis, math.rad(90), ELEVATION_SPEED)
		Turn(lArm[1], x_axis, -math.rad(65), ELEVATION_SPEED * slowDown)
		Turn(rArm[1], x_axis, -math.rad(65), ELEVATION_SPEED * slowDown)
		Turn(lArm[2], x_axis, math.rad(65), ELEVATION_SPEED * slowDown)
		Turn(rArm[2], x_axis, math.rad(65), ELEVATION_SPEED * slowDown)
		WaitForTurn(rArm[2], x_axis)
		for i = 3, 4 do
			Move(lArm[i], z_axis, 2, STRETCH_SPEED * slowDown)
			Move(rArm[i], z_axis, 2, STRETCH_SPEED * slowDown)
		end
		WaitForMove(rArm[4], z_axis)
		Turn(turret, y_axis, math.pi, TURRET_SPEED * slowDown)
		WaitForTurn(turret, y_axis)
		-- lower to bed
		--[[Turn(lHand, x_axis, -math.rad(25), ELEVATION_SPEED * slowDown)
		Turn(rHand, x_axis, -math.rad(25), ELEVATION_SPEED * slowDown)
		Turn(rArm[2], x_axis, math.rad(25), ELEVATION_SPEED * slowDown)
		Turn(lArm[2], x_axis, math.rad(25), ELEVATION_SPEED * slowDown)
		WaitForTurn(rArm[2], x_axis)]]
		Turn(rArm[1], x_axis, 0, ELEVATION_SPEED * slowDown)
		Turn(lArm[1], x_axis, 0, ELEVATION_SPEED * slowDown)
		Turn(lHand, x_axis, 0, ELEVATION_SPEED * slowDown)
		Turn(rHand, x_axis, 0, ELEVATION_SPEED * slowDown)
		--WaitForTurn(rHand, x_axis)
		Turn(rArm[2], x_axis, 0, ELEVATION_SPEED * slowDown)
		Turn(lArm[2], x_axis, 0, ELEVATION_SPEED * slowDown)
		WaitForTurn(rArm[2], x_axis)
		--[[for i = 1, 4 do
			Turn(lFinger[i], x_axis, math.rad(35) * (-1)^i, ELEVATION_SPEED)
			Turn(rFinger[i], x_axis, math.rad(35) * (-1)^i, ELEVATION_SPEED)
		end
		WaitForTurn(rFinger[4], x_axis)]]
		GG.FeatureAttach(unitID, piece("bed"), featureID)
		-- allow to drive off with speed based on weight
		taskSpeedMult = (12000 - fMass)/10000
		ApplySpeed()
		for i = 3, 4 do
			Move(lArm[i], z_axis, 0, STRETCH_SPEED * slowDown)
			Move(rArm[i], z_axis, 0, STRETCH_SPEED * slowDown)
		end
	end
	
	function UnloadFeature(featureID)
		taskSpeedMult = 1
		ApplySpeed()
		StartThread(SetupArms, true)
	end
	
	function RecoverFeature(featureID)
		taskSpeedMult = 0.0001
		ApplySpeed()
		StartThread(GrabIt, featureID)
	end
end

if unitDef.name == "excavator" then -- ai_botBuddy.lua calls these around a construction job
	local turret, arm, shovel = piece("turret", "armr1", "shovel")
	local ARM_SPEED, SHOVEL_SPEED = math.rad(28), math.rad(70)
	local SIG_DIG = {}
	
	local function Dig(x, z)
		Signal(SIG_DIG)
		SetSignalMask(SIG_DIG)
		while true do
			local ux, _, uz = Spring.GetUnitPosition(unitID)
			local heading = math.atan2(x - ux, z - uz) - GG.Vector.HeadingToRadians(Spring.GetUnitHeading(unitID))
			-- reach down and scoop
			Turn(turret, y_axis, heading + math.rad(math.random(-25, 25)), TURRET_SPEED)
			WaitForTurn(turret, y_axis)
			Turn(arm, x_axis, math.rad(16), ARM_SPEED)
			Turn(shovel, x_axis, math.rad(20), SHOVEL_SPEED)
			WaitForTurn(arm, x_axis)
			Turn(shovel, x_axis, -math.rad(45), SHOVEL_SPEED)
			WaitForTurn(shovel, x_axis)
			-- lift, swing and tip it out
			Turn(arm, x_axis, -math.rad(28), ARM_SPEED)
			WaitForTurn(arm, x_axis)
			Turn(turret, y_axis, heading + math.rad(math.random(-25, 25)), TURRET_SPEED)
			WaitForTurn(turret, y_axis)
			Turn(shovel, x_axis, math.rad(40), SHOVEL_SPEED * 1.5)
			WaitForTurn(shovel, x_axis)
			Sleep(400)
		end
	end
	
	function StartDig(x, z)
		StartThread(Dig, x, z)
	end
	
	function StopDig()
		Signal(SIG_DIG)
		Turn(turret, y_axis, 0, TURRET_SPEED)
		Turn(arm, x_axis, 0, ARM_SPEED)
		Turn(shovel, x_axis, 0, SHOVEL_SPEED)
	end
end

function script.Create()
	if wakepoint then
		local fxStages = { {1, "hovercraft", EMPTY}, }
		GG.EmitLupsSfxArray(unitID, fxStages)
		StartThread(Wobble)
	end
	if unitDef.name == "brv" then
		StartThread(SetupArms) -- folded from the start, in the Dropship already
		StartThread(TrailerFollow)
	end
	
	-- set engagement range to weapon 1 range
	Spring.SetUnitMaxRange(unitID, closeRange)
	StartThread(SmokeUnit, {body})
	for limb in pairs(limbHPs) do
		StartThread(SmokeLimb, limb, piece(limb) or body)
	end
	StartThread(CoolOff)
	if vtol then
		StartThread(VTOLFlight, body, 20 * WHEEL_SPEED)
	end
end

local SIG_SOUNDS = 2^15
function VehicleSFX()
	Signal(SIG_SOUNDS)
	SetSignalMask(SIG_SOUNDS)
	while moving do
		PlaySound("vehicle_moving")
		Sleep(2003) -- file is 2s 3ms
	end
end

local THRESHOLD = math.rad(0.5)
local HITCH_MAX_Y = info.hitchMaxY
local GetUnitHeading = Spring.GetUnitHeading
function SteerCheck()
	local currHeading = GetUnitHeading(unitID, true)
	local steerL = piece("steerl") -- TODO: generalise this
	local steerR = piece("steerr")
	while moving do
		local newHeading = GetUnitHeading(unitID, true)
		local delta = newHeading - currHeading
		if math.abs(delta) > THRESHOLD then
			--Spring.Echo("Turning!")
			if steerL and steerR then
				Turn(steerL, y_axis, delta * HITCH_MAX_Y/4, WHEEL_SPEED/5)
				Turn(steerR, y_axis, delta * HITCH_MAX_Y/4, WHEEL_SPEED/5)
			else
				for wheelNum in pairs (steerWheels) do
					--Spring.Echo("Turn wheel", wheelNum, "to", math.deg(delta))
					Turn(wheels[wheelNum], y_axis, delta * HITCH_MAX_Y/4, WHEEL_SPEED/5)
				end
			end
		else
			if steerL and steerR then
				Turn(steerL, y_axis, 0, WHEEL_SPEED/2.5)
				Turn(steerR, y_axis, 0, WHEEL_SPEED/2.5)
			else
				for wheelNum in pairs (steerWheels) do
					Turn(wheels[wheelNum], y_axis, 0, WHEEL_SPEED/2.5)
				end			
			end
		end
		currHeading = newHeading
		Sleep(30) -- every game frame
	end
end

function script.StartMoving()
	for i = 1, #wheels do
		Spin(wheels[i], x_axis, WHEEL_SPEED, WHEEL_ACCEL)
	end
	moving = true
	if not vtol and not aero then
		StartThread(VehicleSFX)
		if (wheeled or piece("steerl")) and not TrailerFollow then -- TODO: this is gross
			StartThread(SteerCheck)
		end
	end
end

function script.StopMoving()
	Signal(SIG_SOUNDS)
	for i = 1, #wheels do
		StopSpin(wheels[i], x_axis, WHEEL_ACCEL * 10)
	end
	moving = false
end

function script.Activate()
	Spring.SetUnitStealth(unitID, false)
	activated = true
end

function script.Deactivate()
	Spring.SetUnitStealth(unitID, true)
	activated = false
end

local GetGameFrame = Spring.GetGameFrame
local volleyFrame = -100000 -- when the current volley of chain fired guns started
local function ChainFireFrames(weaponID)
	return math.floor((info.chainFireDelays[weaponID] or 0) * 0.03 + 0.5)
end

local function WeaponCanFire(weaponID)
	if playerDisabled[weaponID] or weaponID == numWeapons + 1 then
		return false
	end
	if mainTurretIDs[weaponID] and limbHPs["turret"] <= 0 then
		return false
	end
	if amsIDs[weaponID] then -- check AMS after limbs
		return true
	end
	if jammableIDs[weaponID] and not activated then
		return false
	end
	local ammoType = ammoTypes[weaponID]
	if ammoType and (currAmmo[ammoType] or 0) < (burstLengths[weaponID] or 0) then
		if spinSpeeds[weaponID] then
			StartThread(SpinBarrels, weaponID, false)
		end
		SetUnitRulesParam(unitID, "outofammo", 1)
		return false
	else
		if spinSpeeds[weaponID] then
			local spinState = spinners[weaponID].state
			if spinState < 1 then
				StartThread(SpinBarrels, weaponID, true)
				spinState = spinners[weaponID].state -- already 2 without a spin up time
			end
			return spinState == 2 -- can't fire until spun up
		end
		return true
	end
end
		
function script.AimWeapon(weaponID, heading, pitch)
	Signal(2 ^ weaponID) -- 2 'to the power of' weapon ID
	SetSignalMask(2 ^ weaponID)
	Signal(SIG_RESTORE)
	local onMainTurret = false
	-- use a weapon-specific turret if it exists
	if turretOnTurretIDs[weaponID] then
		WaitForTurn(turret, y_axis)
		local targetType, user, info = Spring.GetUnitWeaponTarget(unitID, weaponID)
		local tx, tz
		if targetType == 1 then -- unit
			tx, _, tz = Spring.GetUnitPosition(info)
		elseif targetType == 2 then
			tx = info[1]
			tz = info[3]
		elseif targetType == 3 then -- a projectile
			tx, _, tz = Spring.GetProjectilePosition(info)
		end
		if not tx then return false end -- somehow can still end up here
		local x, _, z = Spring.GetUnitPiecePosDir(unitID, turrets[weaponID])
		local angle = (math.rad(90) - math.atan(math.abs(tx - x), math.abs(tz - z))) * (turretOnTurretSides[weaponID] * 25)
		--Spring.Echo(weaponID, tx - x, tz - z, math.deg(angle))
		Turn(turrets[weaponID], y_axis, angle, TURRET_2_SPEED * 5)
		WaitForTurn(turrets[weaponID], y_axis)
	elseif turrets[weaponID] then
		Turn(turrets[weaponID], y_axis, heading, TURRET_2_SPEED)
	elseif mainTurretIDs[weaponID] and turret then -- otherwise use main
		-- only one weapon at a time turns the main turret (see aimShare.lua)
		if not AimShareClaim(turret, weaponID, heading, TURRET_SPEED, weaponID == numWeapons + 1) then
			return false -- turret is aimed at another target; don't fire sideways
		end
		onMainTurret = true
	elseif amsIDs[weaponID] then 
		Turn(flares[weaponID], y_axis, heading, TURRET_SPEED * 10)
		Turn(flares[weaponID], x_axis, -pitch, ELEVATION_SPEED * 50)
		WaitForTurn(flares[weaponID], y_axis)
		return WeaponCanFire(weaponID)
	end
	if mantlets[weaponID] then
		Turn(mantlets[weaponID], x_axis, -pitch, ELEVATION_SPEED)
	elseif missileWeaponIDs[weaponID] then -- yeah it happens if, in this case, launchpoint_1_# are attached to launcher_1 but launchpoint_2_# and 3 are attached to launcher_1 as well
		if launchers[weaponID] then
			Turn(launchers[weaponID], x_axis, -pitch, ELEVATION_SPEED)
		elseif weaponID > 1 and launchers[1] then
			Turn(launchers[1], x_axis, -pitch, ELEVATION_SPEED)
		else
			for i = 1, burstLengths[weaponID] do
				Turn(launchPoints[weaponID][i], x_axis, -pitch, ELEVATION_SPEED)
			end
		end
	elseif flares[weaponID] then -- TODO: 'else' should be sufficient here
		Turn(flares[weaponID], x_axis, -pitch, ELEVATION_SPEED)
	end
	if piece(weaponProgenitors[weaponID]) then -- ick
		WaitForTurn(piece(weaponProgenitors[weaponID]), y_axis)
	end
	if mantlets[weaponID] then
		WaitForTurn(mantlets[weaponID], x_axis)
	end
	StartThread(RestoreAfterDelay)
	if onMainTurret then
		-- WaitForTurn ends when the turret stops, which may be at another weapon's heading
		WaitForTurn(turret, y_axis)
		if not AimShareOnTarget(turret, weaponID, heading) then
			return false
		end
	end
	local canFire = WeaponCanFire(weaponID)
	if onMainTurret and not canFire and not spinSpeeds[weaponID] then
		AimShareRelease(turret, weaponID)
	end
	return canFire
end

-- game_weapons.lua aims an AMS with this. Returns the piece the shot comes from, false while it is still turning,
-- nothing if it can't fire
function AimAMS(weaponID, x, y, z)
	if not flares[weaponID] or not WeaponCanFire(weaponID) then return end
	return AimAtPoint(turrets[weaponID] or flares[weaponID], flares[weaponID], x, y, z, TURRET_SPEED * 10, ELEVATION_SPEED * 50) and flares[weaponID]
end

local ROCK_SPEED = math.rad(5000/info.tonnage) -- heavier units should rock less
local RESTORE_SPEED = math.rad(20)

function script.RockUnit(x,z)
	if barrelRecoils[lastFiredWeapon] then
		if vtol then return VTOLKick(0.048 * z, 0.048 * x) end
		local base = body -- TODO:
		Turn(base, x_axis,  0.048 * z, ROCK_SPEED)
		Turn(base, z_axis, 0.048 * x, ROCK_SPEED)

		WaitForTurn(base, z_axis)
		WaitForTurn(base, x_axis)

		Turn(base, z_axis, bodyLean, RESTORE_SPEED)
		Turn(base, x_axis, 0, RESTORE_SPEED)
	end
end

function script.BlockShot(weaponID, targetID, userTarget)
	if amsIDs[weaponID] then return false end
	-- chainfiredelays are counted from the first gun's shot. Not a Sleep in AimWeapon: the engine
	-- re-aims every 15 frames, which kills the sleep, so delays of 0.5 seconds or more never fired
	if GetGameFrame() < volleyFrame + ChainFireFrames(weaponID) then return true end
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
			-- ECM and stealth don't stop the shot, but the missiles go astray
			GG.NoteMissileLock(unitID, unitDef.weapons[weaponID].weaponDef, targetID)
		end
	end
	GG.StealthPenalty(unitID, weaponID, unitDef.weapons[weaponID].weaponDef, targetID)
	--if #cargo > 0 then StartThread(Unload, targetID) end
	return false
end

function script.FireWeapon(weaponID)
	volleyFrame = GetGameFrame() - ChainFireFrames(weaponID)
	local targetType, user, targetID = Spring.GetUnitWeaponTarget(unitID, weaponID)
	if targetType == 1 then
		if unitDef.customParams.support then
			-- a Savior with a gun: neither unloads its Mech nor drives closer by itself
		elseif unitDef.transportCapacity > 0 then -- apc
			if not deployed then
				StartThread(UnLoad, targetID)
			end
			--[[if not (Spring.GetUnitRulesParam(unitID, "dronesout") == 1) then
				GG.LaunchDroneAsWeapon(unitID, teamID, targetID, "cl_elemental_prime", 5, body, 0, 90)
			end]]
		else
			local dist = Spring.GetUnitSeparation(unitID, targetID)
			--Spring.Echo("Distance to target is", dist)
			if dist > closeRange then -- we need to get closer
				--Spring.Echo("Mooooooooove closerrrrrr")
				local x,y,z = Spring.GetUnitPosition(targetID)
				Spring.SetUnitMoveGoal(unitID, x, y, z, closeRange)
			end
		end
	end
	ChangeHeat(firingHeats[weaponID])
	if barrels[weaponID] and barrelRecoils[weaponID] then
		Move(barrels[weaponID], z_axis, -barrelRecoils[weaponID], BARREL_SPEED)
		WaitForMove(barrels[weaponID], z_axis)
		Move(barrels[weaponID], z_axis, 0, 10)
	end
	local ammoType = ammoTypes[weaponID]
	if ammoType then
		ChangeAmmo(ammoType, -burstLengths[weaponID])
	end
	if not missileWeaponIDs[weaponID] and not flareOnShots[weaponID] and flares[weaponID] then
		EmitSfx(flares[weaponID], SFX.CEG + weaponID)
	end
	lastFiredWeapon = weaponID
end

function script.Shot(weaponID)
	if missileWeaponIDs[weaponID] then
		EmitSfx(launchPoints[weaponID][currPoints[weaponID]], SFX.CEG + weaponID)
        currPoints[weaponID] = currPoints[weaponID] + 1
        if currPoints[weaponID] > burstLengths[weaponID] then 
			currPoints[weaponID] = 1
        end
	elseif flareOnShots[weaponID] then
		if not flares[weaponID] then Spring.Echo(unitDef.name, "sonofabitch") end
		EmitSfx(flares[weaponID], SFX.CEG + weaponID)
	end
	if spinSpeeds[weaponID] then
		ChangeHeat(firingHeats[weaponID])
	end
end

function script.EndBurst(weaponID)
	if spinSpeeds[weaponID] then
		StartThread(SpinBarrels, weaponID, false)
	end
end

function script.AimFromWeapon(weaponID) 
	return turret or body
end

function script.QueryWeapon(weaponID) 
	if missileWeaponIDs[weaponID] then
		return launchPoints[weaponID][currPoints[weaponID]]
	elseif weaponID == numWeapons + 1 then -- Sight
		return 1 --cockpit
	else
		return flares[weaponID] or turret or piece("bomb")
	end
end

if unitDef.customParams.support then -- TODO: mech/outpost style includes?
	
	-- Shared support anims
	local crateID
	function EnCrate()
		local crateLink = piece("cratelink") or 1
		local x,y,z = Spring.GetUnitBasePosition(unitID)
		crateID = Spring.CreateUnit(cp.cratetype or "crate", x,y,z, 0, teamID, false, false)
		Spring.UnitAttach(unitID, crateID, crateLink, true)
	end
	
	function Unloaded(ry, callerID)
		GG.Delay.DelayCall(Spring.MoveCtrl.Enable, {unitID}, 5) -- don't allow moving until crate is unfolded
		GG.Delay.DelayCall(Spring.MoveCtrl.Disable, {unitID}, 5 * 30)
		GG.AssociateSupport(callerID, teamID, unitID)
		if crateID then
			env = Spring.UnitScript.GetScriptEnv(crateID)
			Spring.UnitScript.CallAsUnit(crateID, env.Unloaded)
			Spring.UnitDetach(crateID)
		end
		if unitDef.name == "brv" then
			StartThread(SetupArms, true, 5000)
		end
	end
	
	-- Called when it has driven down the ramp of the Dropship
	local function DriveOut()
		Sleep(3000) -- clear of the ramp
		if unitDef.name == "brv" then
			StartThread(SetupArms, true)
		end
		GG.FindSupportBase(teamID, unitID)
	end
	
	function DroveOut()
		StartThread(DriveOut)
	end
	
	-- Savior & J-27: deployed in the field, or sent to one Mech (orders: outpost_mechBay.lua)
	-- In a function of its own, because this script is near Lua's limit of 200 local variables
	local function SetupDeploying()
	-- Tuning
	local REPAIR_RATE = 0.0375		-- of max HP a second, 75% of a Mech Bay (Outpost_MechBay.lua); body and limbs
	local SUPPLY_RATE = 0.6			-- of a Mech Bay, for the Mechs that happen to be near a J-27; the one it was sent to gets all of it
	local SUPPLY_RADIUS = 105		-- of the circle on the ground: GG.SUPPORT_REACH and about half a truck and half a Mech
	local MAX_CRATES = 6
	local RESTORE_TIME = 5000		-- a hit shuts the Savior's platform until there were none for this long, like the bay
	local BOARD_TIME = 40			-- seconds a Mech gets to reach the platform
	local PLATFORM_SPEED = ELEVATION_SPEED * 2 -- of the Savior's flaps; the bed and its sides move at half of it
	local TURN_SPEED = 80			-- degrees a second: a Savior turning its back to the Mech it was sent to
	local MECH_TURN_SPEED = math.rad(120) -- a Mech on the platform turning its back to the truck
	local CRATE_SLIDE = 4.5			-- how far a deployed J-27 slides its crates out to the sides
	local CRATE_SPEED = 7			-- elmos a second
	-- Constants
	local CMD_DEPOSIT = GG.CustomCommands.GetCmdID("CMD_DEPOSIT")
	local MOBILE, DEPLOYING, DEPLOYED, UNDEPLOYING = 0, 1, 2, 3 -- unit rules param support_state, also for the UI
	local SIG_FOLD, SIG_WORK, SIG_BOARD, SIG_SHUT = {}, {}, {}, {}
	local isSavior = unitDef.name == "savior"
	local isJ27 = unitDef.name == "j27"
	local RING_CODE = "support" .. unitID
	-- Variables
	local supportState = MOBILE
	local jobMech -- the Mech it deployed for; it folds up again once that one is done
	local jobOrdered -- by the player, not because the Mech stood near it
	local jobStopped -- by an order while it was still unfolding
	local passengerID, passengerInfo, passengerEnv
	local boarder -- on its way onto the platform
	local bedReady, shut, hitAgain = false, false, false
	local ammoLeft = MAX_CRATES
	local crateUsed = 0 -- how much of the open crate the circle has given away, in full loads of a Mech
	local credits = {} -- [mechID] = seconds' worth of Mech Bay supplies it is due
	
	local function SetState(state)
		supportState = state
		SetUnitRulesParam(unitID, "support_state", state)
	end
	
	local function IsHere(mechID) -- alive and on the ground
		return mechID and Spring.ValidUnitID(mechID) and not Spring.GetUnitIsDead(mechID) and not Spring.GetUnitTransporter(mechID)
	end
	
	-- Savior: the platform. The bed stands up, its sides swing out and the flaps close round the Mech
	local bed, bedL, bedR, flapL1, flapL2, flapR1, flapR2, mechlink
	if isSavior then
		bed, bedL, bedR = piece("bed", "bedl", "bedr")
		flapL1, flapL2, flapR1, flapR2 = piece("flapl1", "flapl2", "flapr1", "flapr2")
		mechlink = piece("mechlink")
	end
	
	local function TurnFlaps(degrees, speed)
		Turn(flapL1, z_axis, math.rad(degrees), speed)
		Turn(flapL2, z_axis, math.rad(degrees), speed)
		Turn(flapR1, z_axis, math.rad(-degrees), speed)
		Turn(flapR2, z_axis, math.rad(-degrees), speed)
		WaitForTurn(flapR2, z_axis)
	end
	
	local function OpenPlatform()
		PlaySound("Hydraulic")
		Turn(bedL, z_axis, math.rad(-60), PLATFORM_SPEED/2)
		Turn(bedR, z_axis, math.rad(60), PLATFORM_SPEED/2)
		WaitForTurn(bedR, z_axis)
		TurnFlaps(179, PLATFORM_SPEED)
		TurnFlaps(230, PLATFORM_SPEED)
		PlaySound("Thunk")
	end
	
	local function ShutPlatform()
		PlaySound("Hydraulic")
		TurnFlaps(179, PLATFORM_SPEED)
		TurnFlaps(0, PLATFORM_SPEED)
		Turn(bedL, z_axis, 0, PLATFORM_SPEED/2)
		Turn(bedR, z_axis, 0, PLATFORM_SPEED/2)
		WaitForTurn(bedR, z_axis)
	end
	
	local function Heading(id) -- in radians
		return Spring.GetUnitHeading(id) / 32768 * math.pi
	end
	
	local function HeadingDiff(from, to) -- the short way round, in radians
		return (to - from + math.pi) % (2 * math.pi) - math.pi
	end
	
	-- turns the truck on the spot until the platform is on the side of the Mech, wherever that goes meanwhile
	local rearTurned = true
	local function TurnRearTo(mechID)
		SetSignalMask(SIG_FOLD)
		local step = math.rad(TURN_SPEED) / 30
		while IsHere(mechID) do
			local x, _, z = Spring.GetUnitPosition(unitID)
			local mx, _, mz = Spring.GetUnitPosition(mechID)
			local heading = Heading(unitID)
			local diff = HeadingDiff(heading, math.atan2(x - mx, z - mz))
			if math.abs(diff) < step then break end
			heading = HeadingDiff(0, heading + (diff > 0 and step or -step))
			SetUnitValue(COB.HEADING, math.floor(heading / math.pi * 32768 + 0.5))
			Sleep(33)
		end
		rearTurned = true
	end
	
	-- J-27: the crates
	-- Slides them out of the bed or back in, a pair at a time from the rear
	local function SlideCrates(out)
		for i = 1, MAX_CRATES, 2 do
			local pair = out and MAX_CRATES - i or i
			local left, right = piece("ammo" .. pair), piece("ammo" .. (pair + 1))
			if ammoLeft >= pair then PlaySound("Hydraulic") end
			Move(left, x_axis, out and -CRATE_SLIDE or 0, CRATE_SPEED)
			Move(right, x_axis, out and CRATE_SLIDE or 0, CRATE_SPEED)
			WaitForMove(right, x_axis)
		end
		PlaySound("Thunk")
	end
	
	local function UseCrate()
		if ammoLeft <= 0 then return end
		Hide(piece("ammo" .. ammoLeft)) -- TODO: cache in a table
		ammoLeft = ammoLeft - 1
		--Spring.Echo("I've got", ammoLeft, "left, base is", GG.GetSupportBase(unitID))
		SetUnitRulesParam(unitID, "support_crates", ammoLeft)
	end
	
	local function Restock()
		Sleep(33) -- not from inside the order that used up the last crate
		--Spring.Echo("Awwww gees, I'm all out, best RTB!", GG.GetSupportBase(unitID))
		Spring.GiveOrderToUnit(unitID, CMD_DEPOSIT, {}, {})
	end
	
	-- Gives a Mech what the bay gives it in a second: one burst for each weapon.
	-- Returns how much of a full load that was, 0 when it has all it can carry
	local function GiveBursts(mechID)
		local mechInfo = GG.lusHelper[Spring.GetUnitDefID(mechID)]
		local mechEnv = Spring.UnitScript.GetScriptEnv(mechID)
		if not (mechInfo and mechEnv and mechEnv.ChangeAmmo and mechEnv.currAmmo) then return 0 end
		local kinds, share = 0, 0
		for ammoType in pairs(mechEnv.currAmmo) do kinds = kinds + 1 end
		for weaponNum, ammoType in pairs(mechInfo.ammoTypes) do
			local current, full = mechEnv.currAmmo[ammoType], mechEnv.maxAmmo[ammoType]
			if current and full and current < full then
				local amount = math.min(mechInfo.burstLengths[weaponNum] or 1, full - current)
				if Spring.UnitScript.CallAsUnit(mechID, mechEnv.ChangeAmmo, ammoType, amount) then
					share = share + amount / full / kinds
				end
			end
		end
		return share
	end
	
	local function NeedsAmmo(mechID)
		local mechEnv = Spring.UnitScript.GetScriptEnv(mechID)
		for ammoType, current in pairs(mechEnv and mechEnv.currAmmo or {}) do
			if current < (mechEnv.maxAmmo[ammoType] or 0) then return true end
		end
		return false
	end
	
	-- due: seconds of Mech Bay time to add
	local function Supply(mechID, due)
		local credit = (credits[mechID] or 0) + due
		local share = 0
		while credit >= 1 do
			credit = credit - 1
			share = share + GiveBursts(mechID)
		end
		credits[mechID] = credit
		return share
	end
	
	-- A deployed J-27: supplies every friendly Mech near it, a crate for each full load given, until all of them are full
	local function SupplyCircle()
		SetSignalMask(SIG_WORK)
		local x, _, z = Spring.GetUnitPosition(unitID)
		local allyTeam = Spring.GetUnitAllyTeam(unitID)
		local idle = 0
		while ammoLeft > 0 and idle < 2 do
			idle = idle + 1
			for _, mechID in ipairs(Spring.GetUnitsInCylinder(x, z, SUPPLY_RADIUS * 2)) do
				if ammoLeft > 0 and GG.mechCache[Spring.GetUnitDefID(mechID)] and Spring.GetUnitAllyTeam(mechID) == allyTeam
				and IsHere(mechID) and Spring.GetUnitSeparation(unitID, mechID, true, true) <= GG.SUPPORT_REACH and NeedsAmmo(mechID) then
					idle = 0
					crateUsed = crateUsed + Supply(mechID, jobOrdered and mechID == jobMech and 1 or SUPPLY_RATE)
					SetUnitRulesParam(mechID, "yard_repair", Spring.GetGameFrame()) -- "supported" status icon (gui_mcl_healthbar.lua)
					if crateUsed >= 1 then
						crateUsed = crateUsed - 1
						UseCrate()
					end
				end
			end
			Sleep(1000)
		end
		UnDeploy() -- and off to the bay if it is empty
	end
	
	local function RefillAmmoAnim()
		local baseID = GG.GetSupportBase(unitID)
		crateUsed = 0
		while ammoLeft < MAX_CRATES do
			Sleep(1000)
			local dist = Spring.ValidUnitID(baseID) and Spring.GetUnitSeparation(unitID, baseID, true)
			if not dist or dist > 200 then return end -- it was called away
			if ammoLeft < MAX_CRATES then
				ammoLeft = ammoLeft + 1
				Show(piece("ammo" .. ammoLeft)) -- TODO: cache in a table
				SetUnitRulesParam(unitID, "support_crates", ammoLeft)
			end
		end
	end
	
	function RefillAmmoCrates() -- by outpost_salvageYard.lua, on arrival at the bay
		StartThread(RefillAmmoAnim)
	end
	
	-- Savior: the Mech
	local function NeedsRepair(mechID)
		local curHP, maxHP = Spring.GetUnitHealth(mechID)
		if curHP < maxHP then return true end
		local mechEnv = Spring.UnitScript.GetScriptEnv(mechID)
		for limb, limbMax in pairs(GG.lusHelper[Spring.GetUnitDefID(mechID)].limbHPs) do
			local limbHP = mechEnv and mechEnv.limbHPControl(limb, 0) or 0
			if limbHP > 0 and limbHP < limbMax then return true end -- 0 is a lost limb, a job for a Mech Bay
		end
		return false
	end
	
	-- Why this unit can't do anything for that Mech, nil if it can
	function WhyNotSupport(mechID)
		if isJ27 then
			if ammoLeft == 0 then return "J-27 is out of ammunition crates" end
			if not NeedsAmmo(mechID) then return "That Mech has all the ammunition it can carry" end
		elseif not NeedsRepair(mechID) then
			return "That Mech has no damage a Savior can repair"
		end
	end
	
	local function Weld()
		SetSignalMask(SIG_WORK)
		local radius = Spring.GetUnitRadius(passengerID) * 0.6
		local height = Spring.GetUnitHeight(passengerID)
		while true do
			-- the flaps work along the hull
			local reach = math.rad(math.random(205, 250))
			Turn(flapL1, z_axis, reach, ELEVATION_SPEED/3)
			Turn(flapR2, z_axis, -reach, ELEVATION_SPEED/3)
			reach = math.rad(math.random(205, 250))
			Turn(flapL2, z_axis, reach, ELEVATION_SPEED/3)
			Turn(flapR1, z_axis, -reach, ELEVATION_SPEED/3)
			PlaySound("MechbayWelding")
			local x, y, z = Spring.GetUnitPiecePosDir(unitID, mechlink)
			local angle = math.random() * 2 * math.pi
			x, z = x + math.sin(angle) * radius, z + math.cos(angle) * radius
			y = y + height * (0.2 + 0.6 * math.random())
			for i = 1, 10 do
				GG.ExplosionFX("weld", x, y + i * 0.3, z)
				Sleep(133)
			end
			Sleep(math.random(5, 15) * 100)
		end
	end
	
	local function Repair()
		SetSignalMask(SIG_WORK)
		local mechID = passengerID
		StartThread(Weld)
		while true do
			if Spring.GetUnitTransporter(mechID) ~= unitID then return script.TransportDrop() end -- it died in here
			if not NeedsRepair(mechID) then break end
			local curHP, maxHP = Spring.GetUnitHealth(mechID)
			Spring.SetUnitHealth(mechID, math.min(curHP + maxHP * REPAIR_RATE, maxHP))
			for limb, limbMax in pairs(passengerInfo.limbHPs) do
				if passengerEnv.limbHPControl and passengerEnv.limbHPControl(limb, 0) > 0 then
					Spring.UnitScript.CallAsUnit(mechID, passengerEnv.limbHPControl, limb, -limbMax * REPAIR_RATE)
				end
			end
			Sleep(1000)
		end
		Sleep(1000)
		script.TransportDrop(mechID)
	end
	
	local function TakeAboard(mechID)
		boarder = nil
		passengerID = mechID
		passengerInfo = GG.lusHelper[Spring.GetUnitDefID(mechID)]
		passengerEnv = Spring.UnitScript.GetScriptEnv(mechID) or {}
		if passengerEnv.script then
			Spring.UnitScript.CallAsUnit(mechID, passengerEnv.script.StopMoving)
		end
		-- it walked in facing the truck, now it turns round to stand with its back to it
		local facing = HeadingDiff(Heading(unitID), Heading(mechID))
		Turn(mechlink, y_axis, facing)
		Spring.UnitScript.AttachUnit(mechlink, mechID)
		Turn(mechlink, y_axis, math.pi, MECH_TURN_SPEED)
		StartThread(Repair)
	end
	
	-- Walks a Mech onto the platform, once that is free
	local function Board(mechID)
		SetSignalMask(SIG_BOARD)
		local walking, close = false, 0
		for i = 1, BOARD_TIME * 4 do
			if not IsHere(mechID) then break end
			local dist
			if bedReady and not passengerID and (not boarder or boarder == mechID) then
				local x, y, z = Spring.GetUnitPiecePosDir(unitID, mechlink)
				if not walking then
					boarder = mechID
					Spring.GiveOrderToUnit(mechID, CMD.STOP, {}, {})
				elseif i % 4 == 0 then
					local order = Spring.GetUnitCommands(mechID, 1)[1]
					if order and not order.options.internal then break end -- it was called away
				end
				if not walking or i % 4 == 0 then Spring.SetUnitMoveGoal(mechID, x, y, z, 8) end
				walking = true
				local mx, _, mz = Spring.GetUnitPosition(mechID)
				dist = math.sqrt((mx - x) ^ 2 + (mz - z) ^ 2)
				if dist < 80 then close = close + 1 end
				if dist < 20 or close > 24 then return TakeAboard(mechID) end -- right there, or can't get any nearer
			end
			Sleep(250)
		end
		if boarder == mechID then boarder = nil end
		if jobMech == mechID then UnDeploy() end
	end
	
	local function CloseUp() -- under fire
		SetSignalMask(SIG_SHUT)
		bedReady = false
		script.TransportDrop()
		if supportState ~= DEPLOYED then return end -- its job is over, it folds up instead
		ShutPlatform()
		repeat -- stay shut for as long as the hits keep coming
			hitAgain = false
			Sleep(RESTORE_TIME)
		until not hitAgain
		OpenPlatform()
		bedReady, shut = true, false
	end
	
	function SupportHit()
		hitAgain = true
		if isSavior and supportState == DEPLOYED and not shut then
			shut = true
			StartThread(CloseUp)
		end
	end
	
	-- Deploying
	local function Unfold()
		SetSignalMask(SIG_FOLD)
		SetState(DEPLOYING)
		if isSavior then
			PlaySound("Hydraulic")
			if jobMech then
				rearTurned = false
				StartThread(TurnRearTo, jobMech)
			end
			Turn(bed, x_axis, math.rad(-90), PLATFORM_SPEED/2)
			WaitForTurn(bed, x_axis)
			OpenPlatform()
			while not rearTurned do Sleep(100) end
			bedReady = true
		else
			SlideCrates(true)
			local x, _, z = Spring.GetUnitPosition(unitID)
			SetUnitRulesParam(unitID, "support_ring", 1) -- so outpost_mechBay.lua can clean up
			GG.SpawnDecal("decal_yard", x, z, SUPPLY_RADIUS, nil, nil, RING_CODE, Spring.GetUnitAllyTeam(unitID))
		end
		SetState(DEPLOYED)
		if jobStopped then
			UnDeploy()
		elseif jobMech then
			StartThread(isJ27 and SupplyCircle or Board, jobMech)
		end
	end
	
	-- mechID: the Mech to fold out for
	function Deploy(mechID, ordered)
		if supportState ~= MOBILE then return end
		jobMech, jobOrdered, jobStopped = mechID, ordered, false
		script.StopMoving()
		Spring.ClearUnitGoal(unitID)
		GG.SpeedChange(unitID, unitDefID, 0)
		Spring.MoveCtrl.Enable(unitID)
		speedHeld = true
		StartThread(Unfold)
	end
	
	-- Another order: packs up, whatever it was doing
	function CallOff()
		if supportState == DEPLOYING then
			jobStopped = true
		else
			UnDeploy()
		end
	end
	
	local function Fold(dropped)
		SetSignalMask(SIG_FOLD)
		SetState(UNDEPLOYING)
		Signal(SIG_WORK)
		Signal(SIG_BOARD)
		Signal(SIG_SHUT)
		jobMech, boarder = nil, nil
		bedReady, shut = false, false
		if isSavior then
			dropped = passengerID or dropped
			script.TransportDrop()
			if dropped then Sleep(2500) end -- let it walk clear
			ShutPlatform()
			PlaySound("Hydraulic")
			Turn(bed, x_axis, 0, PLATFORM_SPEED/2)
			WaitForTurn(bed, x_axis)
		else
			SetUnitRulesParam(unitID, "support_ring", 0)
			GG.KillDecals(RING_CODE)
			credits = {}
			SlideCrates(false)
		end
		Spring.MoveCtrl.Disable(unitID)
		speedHeld = false
		ApplySpeed()
		SetState(MOBILE)
		GG.SupportFolded(unitID)
		if isJ27 and ammoLeft == 0 then StartThread(Restock) end
	end
	
	function UnDeploy(dropped)
		if supportState == DEPLOYED then StartThread(Fold, dropped) end
	end
	
	function script.TransportPickup() end -- they only come aboard through Board()
	
	function script.TransportDrop()
		if not passengerID then return end
		Signal(SIG_WORK) -- kill repair threads
		local mechID = passengerID
		passengerID = nil
		if Spring.ValidUnitID(mechID) and Spring.GetUnitTransporter(mechID) == unitID and not Spring.GetUnitIsDead(mechID) then
			Spring.UnitScript.DropUnit(mechID)
			-- bug out over there, away from the back of the truck
			local x, _, z = Spring.GetUnitPosition(unitID)
			local dx, dz = Spring.GetVectorFromHeading(Spring.GetUnitHeading(unitID))
			Spring.SetUnitMoveGoal(mechID, x - 150 * dx, 0, z - 150 * dz, 30)
		end
		if supportState == DEPLOYED then
			StartThread(TurnFlaps, 230, ELEVATION_SPEED/2) -- as they were
			local nextMech = not shut and GG.NextPatient(unitID)
			if nextMech then -- no need to fold up in between
				jobMech = nextMech
				StartThread(Board, nextMech)
			else
				UnDeploy(true)
			end
		end
	end
	
	end
	SetupDeploying()
	
	-- Salvager
	local CRANE_Y = math.rad(30)
	Spring.SetUnitNanoPieces(unitID, {piece("crane_wrist2")})
	if unitDef.isBuilder then
	function script.StartBuilding(heading, pitch)
		--Spring.Echo("StartBuilding!")
		-- TODO: unfold anim and waits
		Turn(piece("crane_turret"), y_axis, heading, CRANE_Y * 3)
		Turn(piece("crane_base"), x_axis, math.rad(80), CRANE_Y)
		Turn(piece("crane_arm1"), x_axis, math.rad(-95), CRANE_Y * 3)
		WaitForTurn(piece("crane_turret"), y_axis)
		WaitForTurn(piece("crane_arm1"), x_axis)
		--WaitForTurn(piece("crane_sleeve"), x_axis)
		Turn(piece("crane_sleeve"), x_axis, math.rad(130), CRANE_Y * 3)
		WaitForTurn(piece("crane_sleeve"), x_axis)
		Turn(piece("crane_sleeve"), x_axis, math.rad(240), CRANE_Y * 6)
		WaitForTurn(piece("crane_sleeve"), x_axis)
		Move(piece("crane_arm2"), z_axis, -10, CRANE_Y * 30)
		Turn(piece("crane_wrist2"), z_axis, math.rad(90), CRANE_Y * 3)
		Turn(piece("crane_claw1"), x_axis, math.rad(45), CRANE_Y)
		Turn(piece("crane_claw2"), x_axis, math.rad(-45), CRANE_Y)
		WaitForTurn(piece("crane_wrist2"), z_axis)
		SetUnitValue(COB.INBUILDSTANCE, 1)
	end
	
	function script.StopBuilding()
		--Spring.Echo("StopBuilding!")
		SetUnitValue(COB.INBUILDSTANCE, 0)
		-- TODO: fold up anim
		Turn(piece("crane_claw2"), x_axis, 0, CRANE_Y)
		Turn(piece("crane_claw1"), x_axis, 0, CRANE_Y)
		Turn(piece("crane_wrist2"), z_axis, 0, CRANE_Y * 3)
		Move(piece("crane_arm2"), z_axis, 0, CRANE_Y * 30)
		WaitForTurn(piece("crane_wrist2"), z_axis)
		Turn(piece("crane_sleeve"), x_axis, math.rad(130), CRANE_Y * 3)
		WaitForTurn(piece("crane_sleeve"), x_axis)
		Turn(piece("crane_sleeve"), x_axis, 0, CRANE_Y * 3)
		WaitForTurn(piece("crane_sleeve"), x_axis)
		Turn(piece("crane_turret"), y_axis, 0, CRANE_Y * 3)
		Turn(piece("crane_base"), x_axis, 0, CRANE_Y)
		Turn(piece("crane_arm1"), x_axis, 0, CRANE_Y * 3)
		WaitForTurn(piece("crane_turret"), y_axis)
		WaitForTurn(piece("crane_arm1"), x_axis)
	end
	
	function GenSalvage(amount)
		for i = 1, amount do
			Explode(piece("crane_base"), SFX.FIRE + SFX.SMOKE)
		end
	end
	end
end


function script.Killed(recentDamage, maxHealth)
	if excessHeat >= heatLimit then
		--Spring.Echo("NUUUUUUUUUUUKKKKKE")
	end
	if turret and limbHPs["turret"] > 0 then -- still have a turret, blow it off to leave a beautiful corpse
		limbHPControl("turret", maxHealth * 100)
	end
	--local severity = recentDamage / maxHealth * 100
	--if severity <= 25 then
	--	Explode(body, math.bit_or({SFX.BITMAPONLY, SFX.BITMAP1}))
	--	return 1
	--elseif severity <= 50 then
	--	Explode(body, math.bit_or({SFX.FALL, SFX.BITMAP1}))
	--	return 2
	--else
	--	Explode(body, math.bit_or({SFX.FALL, SFX.SMOKE, SFX.FIRE, SFX.EXPLODE_ON_HIT, SFX.BITMAP1}))
	--	return 3
	--end
	if unitDef.isBuilder then
		local attackerID = Spring.GetUnitLastAttacker(unitID)
		local numSalvage = math.floor(Spring.GetUnitHarvestStorage(unitID) / 100) * GG.PinataLevel(attackerID) + 1 -- always produce at least 1
		GenSalvage(numSalvage)
	end
	
	return 1
end
