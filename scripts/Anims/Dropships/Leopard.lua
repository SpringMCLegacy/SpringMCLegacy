-- Include AeroDyne movement
include ("anims/dropshipaerodyne.lua")
-- Unit-specific pieces only declared here, generic dropship pieces in main script
local body = piece ("hull")
local cargoDoor1, cargoDoor2 = piece("cargodoor1", "cargodoor2")
local attachment = piece("attachment")
local gearDown = false

function WeaponCanFire(weaponID)
	if missileWeaponIDs[weaponID] then return stage == 3 end
	return not noFiring
end

function Setup()
	-- Put pieces into starting pos
	for _, exhaust in ipairs(vExhaustLarges) do
		Turn(exhaust, x_axis, math.rad(89))
	end	
	for _, exhaust in ipairs(vExhausts) do
		Turn(exhaust, x_axis, math.rad(89))
	end	
	for _, exhaust in ipairs(hExhaustLarges) do
		Turn(exhaust, y_axis, math.rad(180))
	end
	noFiring = true
end

function TurretOut(out)
	Signal(1)
	Turn(turrets[1], y_axis, 0, TURRET_SPEED)
	WaitForTurn(turrets[1], y_axis)
	Move(turrets[1], y_axis, out and 7 or 0, 10)
	WaitForMove(turrets[1], y_axis)
	noFiring = not out
end

function LandingGearDown()
	Move(gears[1].gear, y_axis, -20, 20)
	for i = 2, 3 do
		Move(gears[i].gear, y_axis, -9, 10)
	end
	Turn(gears[1].gear, x_axis, math.rad(9), math.rad(3))
	WaitForMove(gears[1].gear, y_axis)
	StartThread(TurretOut, true)
end

function TouchDown()
	landed = true
	PlaySound("dropship_stomp")
	if crashing then
		Spring.DestroyUnit(unitID, true)
	else
		CutEngines()
		for i = 1, 3 do
			GG.EmitSfxName(unitID, gears[i].gear, "mech_jump_dust")
		end
		local victims = Spring.GetUnitsInCylinder(TX, TZ, 180)
		for i, victimID in pairs(victims) do
			-- squash enemies only, never our own side
			if victimID ~= unitID and not Spring.AreTeamsAllied(Spring.GetUnitTeam(unitID), Spring.GetUnitTeam(victimID)) and not GG.InvincibleUnit(Spring.GetUnitDefID(victimID)) and not Spring.GetUnitTransporter(victimID) then
				Spring.DestroyUnit(victimID, true, false)
			end
		end
	end
end

function LandingGearUp()
	StartThread(TurretOut, false)
	Move(gears[1].gear, y_axis, 0, 5)
	Turn(gears[1].gear, x_axis, 0, math.rad(3))
	for i = 2, 3 do
		Move(gears[i].gear, y_axis, 0, 2)
	end
	WaitForMove(gears[1].gear, y_axis)
end

ENGINES = {
	main = {
		{pieces = {hExhaustLarges[1]}, effect = "dropship_main_engine", width = 11, length = 210, wash = 0.5, trailSize = 3},
		{pieces = {hExhaustLarges[2], hExhaustLarges[3]}, effect = "dropship_main_engine", width = 11, length = 210, wash = 0, trailSize = 3},
	},
	lift = {{pieces = vExhausts, effect = "dropship_lift_engine", width = 8, length = 75, wash = 0.12}},
}
HAZE_PIECES = hExhaustLarges
ENGINE_STAGES = {
	[0] = {main = {0, 1}, lift = {0, 1}, heat = body, haze = "strong"}, -- entry: cold until the braking burn
	[1] = {main = {0.12, 1}, lift = {0.1, 1}, haze = "weak"},
	[2] = {main = {0.12, 1}, lift = {0.2, 1}},
	[3] = {main = {0.12, 0.5}, lift = {0.4, 1}, winds = body}, -- setting down, and heaving off again
	[4] = {main = {0.5, 0.85}, lift = {0, 0.8}, haze = "strong"},
	[5] = {main = 1}, -- burn to orbit
}

-- No real hangar: aerofighters appear from inside the hull and vanish into it.
-- See DropshipSpheroid.lua, outpost_airCon.lua calls these for every dropship
HANGAR = {height = 45, radius = 80, doorTime = 0}
hangarUsers = 0
leaving = false

function HangarState()
	if crashing or stage > 3 then return end
	if leaving then return "leaving" end
	if stage < 2 then return "falling" end -- still on its way at full speed
	return BoardingOpen() and "open" or "landing"
end

function HangarUse(use)
	hangarUsers = math.max(0, hangarUsers + (use and 1 or -1))
end

function TakeOff(bugout)
	leaving = true
	StartThread(LandingGearUp)
	StartEngines()
	PlaySound("dropship_liftoff")
	GG.PlaySoundForTeam(teamID, "bb_dropship_departing", 1)
	local x, y, z = Spring.GetUnitPosition(unitID)
	local dirX, dirZ = math.sin(flight.yaw), math.cos(flight.yaw)
	if not bugout then -- heave up off the ground, then slowly gather way
		stage = 3
		FlyLeg{x = x, y = y + 90, z = z, vx = dirX * 0.5, vy = 1.5, vz = dirZ * 0.5, frames = 105, pitch = math.rad(-2)}
		FlyLeg{x = x + dirX * 300, y = y + 350, z = z + dirZ * 300, vx = dirX * 6, vy = 3, vz = dirZ * 6,
			frames = 120, pitch = math.rad(-8), tilt = math.rad(6)}
	end
	stage = 4
	PlaySound("dropship_liftoff")
	FlyToOrbit(360, 90, 0.5, function()
		stage = 5
		PlaySound("dropship_burn")
		local DZID = GG.teamDropZones[teamID]
		env = Spring.UnitScript.GetScriptEnv(DZID)
		if env then env.ClearTheDeck(false) end
	end)
	-- We're out of the atmosphere, bye bye!
	if bugout then
		for i, cargoID in pairs(cargo) do
			GG.ChangeTeamResource(teamID, "cbills", UnitDefs[Spring.GetUnitDefID(cargoID)].metalCost)
			Spring.DestroyUnit(cargoID, false, true)
		end
		GG.PlaySoundForTeam(teamID, "bb_reinforcements_refund", 1)
	end
	Spring.DestroyUnit(unitID, false, true)
end

-- CARGO CODE
include ("anims/dropshipramps.lua")
local DOOR_SPEED = math.rad(90)
RAMPS = {}
for i = 1, 4 do -- a bay with a door of its own for each Mech, two on either side
	local door = piece("door" .. i)
	local side = i <= 2 and 1 or -1
	RAMPS[i] = {
		link = piece("link" .. i), linkAxis = x_axis, linkOut = side * 50, pad = cargoPieces[i], padOut = 75,
		slope = math.rad(25), side = side * math.rad(90), pace = 1.2, pause = 3000,
		Open = function()
			Turn(door, z_axis, (i % 2 == 1 and -1 or 1) * math.rad(140), DOOR_SPEED)
			WaitForTurn(door, z_axis)
		end,
		Close = function()
			Turn(door, z_axis, 0, DOOR_SPEED/3)
			WaitForTurn(door, z_axis)
		end,
	}
end

function Drop()
	Signal(Drop)
	SetSignalMask(Drop)
	-- Too big for acrobatics: a long curving descent, turning wide onto the final approach
	local dirX, dirZ = -UX / RADIAL_DIST, -UZ / RADIAL_DIST -- direction of the final approach
	local GATE_DIST = 1700
	local HOVER_HEIGHT = 200
	local gateX, gateZ = TX - dirX * GATE_DIST, TZ - dirZ * GATE_DIST
	local gateY = math.max(TY + HOVER_HEIGHT + 220, Spring.GetGroundHeight(gateX, gateZ) + 200)
	local offset = (math.random(2) == 1 and 1 or -1) * math.rad(50)
	local inX = dirX * math.cos(offset) + dirZ * math.sin(offset)
	local inZ = dirZ * math.cos(offset) - dirX * math.sin(offset)
	FlightStart(body, gateX - inX * 3800, TY + DROP_HEIGHT, gateZ - inZ * 3800, math.atan2(inX, inZ), math.rad(-50),
		inX * 18, -75, inZ * 18)
	-- Begin the drop
	PlaySound("dropship_entry", 5)
	GG.PlaySoundForTeam(teamID, "BB_Dropship_Inbound", 1)
	FlyLeg{x = gateX, y = gateY, z = gateZ, vx = dirX * 13, vy = -2, vz = dirZ * 13,
		frames = 250, pitch = math.rad(-6), tilt = math.rad(18), follow = true, clearance = 200,
		onFrame = function(s)
			if s > 0.7 and stage == 0 then
				stage = 1
			elseif s > 0.85 and stage == 1 then
				stage = 2
			end
		end}
	local DZID = GG.teamDropZones[teamID]
	env = Spring.UnitScript.GetScriptEnv(DZID)
	if env then env.ClearTheDeck(true) end
	PlaySound("dropship_rumble")
	-- Long, heavy flare to a near stop over the target
	FlyLeg{x = TX, y = TY + 60, z = TZ, vy = -1, frames = 255, pitch = math.rad(-2), tilt = math.rad(9), clearance = 110,
		onFrame = function(s)
			if s > 0.6 and not gearDown then
				gearDown = true
				StartThread(LandingGearDown)
			end
		end}
	-- only proceed if the beacon is still ours --and is secure
	if Spring.GetUnitTeam(beaconID) == Spring.GetUnitTeam(unitID) then --and Spring.GetUnitRulesParam(beaconID, "secure") == 1 then
		-- We're over the target area, reduce height!
		PlaySound("dropship_rumble")
		stage = 3
		FlyLeg{x = TX, y = GY, z = TZ, vy = -0.7, frames = 75}
		-- We're in place. Halt and lower the cargo!
		FlightStop()
		PlaySound("dropship_rumble")
		TouchDown() -- not called by engine as not falling under gravity
		UnloadCargo()
	else -- bugging out
		TakeOff(true) -- skip checks and get right to booster
	end
end