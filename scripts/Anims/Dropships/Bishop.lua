-- Include AeroDyne movement
include ("anims/dropshipaerodyne.lua")
-- Unit-specific pieces only declared here, generic dropship pieces in main script
local body = piece("body")
--local cargoDoor1, cargoDoor2 = piece("cargodoor1", "cargodoor2")
--local attachment = piece("attachment")
local DOOR_SPEED = math.rad(60)
local BOOM_SPEED = 25

function WeaponCanFire(weaponID)
	return not noFiring
end

function GetAngleFromTarget()
	if beaconID then
		ANGLE = select(2, Spring.GetUnitRotation(beaconID)) + math.rad(30) + math.rad(math.random(0, 5) * 60)
		UX = math.cos(ANGLE) * RADIAL_DIST
		UZ = math.sin(ANGLE) * RADIAL_DIST
	end
end

function Setup()
	-- Put pieces into starting pos
	for _, exhaust in ipairs(hExhaustLarges) do
		Turn(exhaust, x_axis, math.rad(180))
	end	
	for _, exhaust in ipairs(vExhausts) do
		Turn(exhaust, x_axis, math.rad(89))
	end	
	for _, exhaust in ipairs(hExhausts) do
		Turn(exhaust, y_axis, math.rad(180))
	end	
end

function Crashed()
	CutEngines()
	local x,y,z = Spring.GetUnitPosition(unitID)
	for i = 1, 5 do
		GG.GroundDust("dropship_heavy_dust", x,y,z, 0,1,0, 0,1, unitID)
	end
	GG.GroundDust("mech_jump_dust", x,y,z, 0,1,0, 0,1, unitID)
	--Sleep(3000)
	local engine1, engine2, engine3, engine4 = piece("engine1", "engine2", "engine3", "engine4")
	Explode(engine1, SFX.SHATTER)
	Explode(engine2, SFX.SHATTER)
	Explode(engine3, SFX.SHATTER)
	Explode(engine4, SFX.SHATTER)
	Explode(body, SFX.SHATTER)
	-- delay next dropship by extra 60 seconds
	Spring.DestroyUnit(unitID, true, false)
end

function TouchDown()
	PlaySound("dropship_stomp")
	StartThread(Crashed)
end

--[[function LandingGearUp()
end]]

ENGINES = { -- a thin, faint trail from every engine; the heavy smoke is for the big dropships
	tilt = { -- the four nacelles
		{pieces = {hExhausts[1], hExhausts[2], hExhausts[3], hExhausts[4]}, effect = "dropship_main_engine", width = 9, length = 150, wash = 0.2, trail = "dropship_light_trail", trailSize = 1.6},
	},
	main = {{pieces = {hExhausts[5], hExhausts[6]}, effect = "dropship_main_engine", width = 5, length = 90, wash = 0, trail = "dropship_light_trail", trailSize = 2}},
}
HAZE_PIECES = hExhausts
ENGINE_STAGES = {
	[0] = {main = {0, 1}, tilt = {0, 1}, heat = body, haze = "strong"}, -- entry: cold until the braking burn
	[1] = {main = {0.12, 1}, tilt = {0.15, 1}, haze = "weak"},
	[2] = {main = {0.12, 1}, tilt = {0.15, 1}},
	[3] = {main = {0.12, 0.6}, tilt = {0.4, 1}, winds = body}, -- hovering on the nacelles
	[4] = {main = {0.5, 0.85}, tilt = {0.5, 0.85}, haze = "strong"},
	[5] = {main = 1, tilt = 1}, -- burn to orbit
}

local function Refund()
	if cargo[1] and not Spring.GetUnitIsDead(cargo[1]) then
		local cargoDefID = Spring.GetUnitDefID(cargo[1])
		if cargoDefID then
			GG.ChangeTeamResource(teamID, "cbills", UnitDefs[cargoDefID].metalCost)
			Spring.DestroyUnit(cargo[1], false, true)
			GG.PlaySoundForTeam(teamID, "bb_outpost_refund", 1)
		end
	end
end

local legsUp = false
local function FoldLegs()
	Sleep(1000)
	PlaySound("dropship_doorclose")
	local LEG_SPEED = math.rad(15)
	for i = 1, 2 do
		Turn(piece("leg_" .. i), z_axis, -math.rad(65), LEG_SPEED * 4)
		Turn(piece("foot_" .. i), z_axis, -math.rad(25), LEG_SPEED * 2)
	end
	for i = 3, 4 do
		Turn(piece("leg_" .. i), z_axis, math.rad(65), LEG_SPEED * 4)
		Turn(piece("foot_" .. i), z_axis, math.rad(25), LEG_SPEED * 2)
	end
end

function TakeOff(bugOut)
	if stage > 3 and cargo[1] and not Spring.GetUnitIsDead(cargo[1]) then  -- in case we are told to BugOut, ignore it if already exiting
		Refund()
		return 
	end
	-- Lift off and ease forwards towards the exit vector
	PlaySound("dropship_liftoff")
	if stage < 3 then stage = 3 end
	local x, y, z = Spring.GetUnitPosition(unitID)
	local dirX, dirZ = math.sin(flight.yaw), math.cos(flight.yaw)
	FlyLeg{x = x + dirX * 150, y = math.max(y, GY) + 170, z = z + dirZ * 150, vx = dirX * 6, vy = 4, vz = dirZ * 6,
		frames = 75, pitch = math.rad(-8), tilt = math.rad(12),
		onFrame = function()
			local _, height = Spring.GetUnitPosition(unitID)
			if not cargo[1] and not legsUp and height > y + 1 then -- Cargo is down and we are rising, fold up once clear of it
				legsUp = true
				StartThread(FoldLegs)
			end
		end}
	for i = 1, 4 do
		Turn(piece("engine" .. i), x_axis, 0, DOOR_SPEED)
	end
	TiltEngines(0)
	-- Take off!
	stage = 4
	FlyToOrbit(270, 100, 0.45, function()
		stage = 5
		PlaySound("dropship_burn")
	end)
	-- We're out of the atmosphere, bye bye!
	if bugOut and cargo[1] and not Spring.GetUnitIsDead(cargo[1]) then
		Refund()
	end
	Spring.DestroyUnit(unitID, false, true)
end


function Drop()
	Signal(Drop)
	SetSignalMask(Drop)
	-- Move us up to the drop position
	Spring.MoveCtrl.Enable(unitID)
	Spring.MoveCtrl.SetPosition(unitID, TX + UX, TY + DROP_HEIGHT, TZ + UZ)
	Sleep(60)
	local cargoID = cargo[1]
	if not cargoID then return end -- weird bug at endgame
	Spring.UnitScript.AttachUnit(cargoPieces[1], cargoID)
	-- Come in hot over the target, then buttonhook round to face back the way we came
	local dirX, dirZ = UX / RADIAL_DIST, UZ / RADIAL_DIST -- direction of the approach
	local ENTRY_DIST = 4500
	FlightStart(body, TX - dirX * ENTRY_DIST, TY + DROP_HEIGHT, TZ - dirZ * ENTRY_DIST, math.atan2(dirX, dirZ), math.rad(-50),
		dirX * 25, -90, dirZ * 25)
	PlaySound("dropship_entry")
	--GG.PlaySoundForTeam(teamID, "BB_Dropship_Inbound", 1)
	local function CargoLost()
		return Spring.GetUnitIsDead(cargoID) ~= false
	end
	local function Unsafe() -- only proceed if the beacon is still ours and is secure
		return CargoLost() or not (beaconID and Spring.GetUnitTeam(beaconID) == teamID and tonumber(Spring.GetUnitRulesParam(beaconID, "secure")) == 1)
	end
	-- Swoop down from orbit
	local gateX, gateZ = TX - dirX * 1000, TZ - dirZ * 1000
	local gateY = math.max(TY + HOVER_HEIGHT, Spring.GetGroundHeight(gateX, gateZ) + 150)
	local bugOut = FlyLeg{x = gateX, y = gateY, z = gateZ, vx = dirX * 18, vy = -3, vz = dirZ * 18,
		frames = 190, pitch = math.rad(-5), tilt = math.rad(15), clearance = 150,
		onFrame = function(s)
			if s > 0.7 and stage == 0 then
				stage = 1
			elseif s > 0.85 and stage == 1 then
				stage = 2
			end
			return CargoLost()
		end}
	-- Nose up and brake hard, sliding past the target as the turn starts
	if not bugOut then
		PlaySound("dropship_rumble")
		for i = 1, 4 do
			Turn(piece("engine" .. i), x_axis, -math.rad(89), DOOR_SPEED)
		end
		TiltEngines(1)
		local turning = false
		bugOut = FlyLeg{x = TX + dirX * 110, y = GY + 190, z = TZ + dirZ * 110, vx = -dirX * 0.5, vy = -1.5, vz = -dirZ * 0.5,
			frames = 105, tilt = math.rad(48), clearance = 100,
			onFrame = function(s)
				if s > 0.45 and not turning then
					turning = true
					FlightTurn((math.random(2) == 1 and 1 or -1) * math.pi, 150)
				end
				return CargoLost()
			end}
	end
	-- Finish the turn whilst settling onto the target
	if not bugOut and not Unsafe() then
		PlaySound("dropship_rumble")
		PlaySound("dropship_dooropen")
		stage = 3
		bugOut = FlyLeg{x = TX, y = GY + 15, z = TZ, vy = -0.6, frames = 125, tilt = math.rad(15), onFrame = Unsafe}
		if not bugOut then
			-- We're in place. Halt and lower the cargo!
			FlightStop()
			PlaySound("dropship_rumble")
			UnloadCargo()
		end
	else
		bugOut = true
	end
	if bugOut and not CargoLost() then
		GG.OutpostDeliveryResult(cargoID, false)
	end
	-- Take off!
	TakeOff(bugOut)
end

function UnloadCargo()
	local cargoID = cargo[1]
	Spring.MoveCtrl.SetRelativeVelocity(unitID, 0, 0, 0)
	_, y, _ = Spring.GetUnitPosition(unitID)
	local LEG_SPEED = math.rad(15)
	for i = 1, 2 do
		Turn(piece("leg_" .. i), z_axis, math.rad(20), LEG_SPEED)
	end
	for i = 3, 4 do
		Turn(piece("leg_" .. i), z_axis, -math.rad(20), LEG_SPEED)
	end
	--WaitForTurn(piece("leg_4"), z_axis)
	if Spring.ValidUnitID(cargoID) and not Spring.GetUnitIsDead(cargoID) then -- might be empty on /give testing
		PlaySound("stomp")
		local nearCorpses = Spring.GetFeaturesInCylinder(TX, TZ, 50)
		for i, fID in pairs(nearCorpses) do
			local fx,fy,fz = Spring.GetFeaturePosition(fID)
			SpawnCEG("he_medium", fx, fy, fz)
			Spring.DestroyFeature(fID)
		end
		local front, up, right = Spring.GetUnitVectors(unitID)
		GG.SpawnDecal("decal_outpost", TX, TZ, nil, ANGLE)--math.atan2(front[1], front[3]))
		for i = 1, 5 do
			GG.GroundDust("mech_jump_dust", TX,TY,TZ, 0,1,0, 0,1, unitID)
			Sleep(60)
		end
		Spring.UnitScript.DropUnit(cargoID)
		cargo[1] = nil
		GG.OutpostDeliveryResult(cargoID, true)
		Spring.SetUnitBlocking(cargoID, true, true, true, true, true, true, true)
		-- Let the cargo know it is unloaded
		env = Spring.UnitScript.GetScriptEnv(cargoID)
		if env and env.Unloaded then
			Spring.UnitScript.CallAsUnit(cargoID, env.Unloaded, ANGLE, callerID)
			-- Let the beacon know outpost is ready
			env = Spring.UnitScript.GetScriptEnv(callerID)
			if env and env.ChangeType then -- there was a crash here, beacon point died by DFA, should not happen now but just in case!
				Spring.UnitScript.CallAsUnit(callerID, env.ChangeType, true)
			end
		end
	end
	Sleep(1500)

	--WaitForMove(booms[3], y_axis)
	--Turn(cargoDoor1, z_axis, 0, DOOR_SPEED)
	--Turn(cargoDoor2, z_axis, 0, DOOR_SPEED)
	--WaitForTurn(cargoDoor2, z_axis)
end