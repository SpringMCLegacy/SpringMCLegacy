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

--[[local fxStages = {

}]]

function fx()
	Signal(fx)
	SetSignalMask(fx)

	if stage == 0 then
		GG.EmitLupsSfx(unitID, "dropship_hull_heat", body, {repeatEffect = 3})
		GG.EmitLupsSfx(unitID, "dropship_hull_heat", body, {repeatEffect = 3, delay = 10})
		GG.EmitLupsSfx(unitID, "dropship_hull_heat", body, {repeatEffect = 2, delay = 20})
		for _, exhaust in ipairs(hExhaustLarges) do
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust)
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust, {delay = 20})
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust, {delay = 40})
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust",  exhaust, {id = "hExhaustsJets", repeatEffect = true, width = 30, length = 150})
		end
		for _, exhaust in ipairs(vExhausts) do
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "vExhaustsJets", width = 50, length = 95})
		end
	end
	while stage == 0 do
		Sleep(30)
	end
	if stage == 1 then
		GG.RemoveLupsSfx(unitID, "vExhaustsJets")
		for _, exhaust in ipairs(hExhaustLarges) do
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_weak", exhaust)
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_weak", exhaust, {delay = 20})
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_weak", exhaust, {delay = 40})
		end
		for _, exhaust in ipairs(vExhausts) do
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "vExhaustsJets", width = 25, length = 40})
		end
	end
	while stage == 1 do
		Sleep(30)
	end
	if stage == 2 then
		GG.RemoveLupsSfx(unitID, "hExhaustsJets")
		for _, exhaust in ipairs(hExhaustLarges) do
			GG.BlendJet(99, unitID, exhaust, "hExhaustsJets")
		end
	end
	while stage == 2 do
		Sleep(30)
	end
	if stage == 3 then
		GG.RemoveLupsSfx(unitID, "vExhaustsJets")
		for _, exhaust in ipairs(vExhausts) do
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "vExhaustsJets", width = 20, length = 30})
		end
		GG.EmitLupsSfx(unitID, "exhaust_ground_winds", body, {repeatEffect = 4, delay = 125})
		GG.EmitLupsSfx(unitID, "exhaust_ground_winds", body, {repeatEffect = 4, delay = 125 + 80})
	end
	while stage == 3 do
		--SpawnCEG("dropship_heavy_dust", TX, TY, TZ)
		Sleep(30)
	end
	if stage == 4 then
		GG.RemoveLupsSfx(unitID, "hExhaustsJets")
		GG.RemoveLupsSfx(unitID, "vExhaustsJets")
		GG.RemoveLupsSfx(unitID, "vExhaustsLargeJets")
		for _, exhaust in ipairs(hExhaustLarges) do
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust)
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust, {delay = 20})
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust, {delay = 40})
		end
		local time = 114
		for t = 0, (time/3) do
			local i = t / (time/3)
			for _, exhaust in ipairs(hExhaustLarges) do
				if (i == 1) then
					GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "hExhaustsJets", repeatEffect = true, delay = t*3, width = 110, length = 350})
				elseif (i > 0.33) then
					GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "hExhaustsJets", life = 2, delay = t*3, width = i * 110, length = i * 350})
					GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "hExhaustsJets", life = 1, delay = t*3+2, width = i * 100, length = i * 300})
				else
					GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "hExhaustsJets", life = 1, delay = t*3,   width = i * 110, length = i * 350})
					GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "hExhaustsJets", life = 2, delay = t*3+1, width = i * 80, length = i * 190})
				end
			end
		end
		for i, exhaust in ipairs(vExhausts) do
			if (i % 2 == 1) then
				GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "vExhaustsJets", length = 85, width = 55})
			else
				GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "vExhaustsJets"})
			end
		end
	end
	while stage == 4 do
		Sleep(30)
	end
	if stage == 5 then
		GG.RemoveLupsSfx(unitID, "vExhaustsJets")
	end
	while stage == 5 do
		for _, exhaust in ipairs(hExhaustLarges) do
			EmitSfx(exhaust, CEG + 2)
			EmitSfx(exhaust, CEG + 3)
		end
		Sleep(30)
	end
end

doors = {}
links = {}
for i = 1,4 do
	doors[i] = piece("door" .. i)
	links[i] = piece("link" .. i)
end


function TakeOff(bugout)
	StartThread(LandingGearUp)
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

local WAIT_TIME = 10000
local DOOR_SPEED = math.rad(90)
local x, _ ,z = Spring.GetUnitPosition(unitID)

local cargoLeft

function UnloadMech(i, lastMech)
	Signal(2 ^ (i + 1 + #weapons))
	SetSignalMask(2 ^ (i + 1 + #weapons))
	local env = Spring.UnitScript.GetScriptEnv(cargo[i])
	if env and env.script and env.script.StartMoving then -- TODO: shouldn't be required, maybe if cargo died?
		Spring.UnitScript.CallAsUnit(cargo[i], env.script.StartMoving, false)
		Spring.SetUnitCOBValue(cargo[i], COB.ACTIVATION, 1)
	end
	local currUnitDef = UnitDefs[Spring.GetUnitDefID(cargo[i])]
	local moveSpeed = currUnitDef.speed * 1.2
	local pieceNum = (i-1) % 4 +1
	-- Move to the ramp
	Spring.UnitScript.AttachUnit(cargoPieces[pieceNum], cargo[i])
	Move(links[pieceNum], x_axis, (i <= 2 and 1 or -1) * 50, moveSpeed)
	WaitForMove(links[pieceNum], x_axis)
	-- We already moved to the edge, proceed down the ramp
	Move(cargoPieces[pieceNum], z_axis, (i <= 2 and -1 or 1) and 75, moveSpeed) -- 65
	WaitForMove(cargoPieces[pieceNum], z_axis)
	Spring.UnitScript.DropUnit(cargo[i])
	Spring.SetUnitBlocking(cargo[i], true, true, true, true, true, true, true)
	-- change bugout depending on side of leopard
	local dx, _, dz = Spring.GetUnitDirection(unitID)
	local UNLOAD_X = x + 300 * dz * (i <= 2 and 1 or -1)
	local UNLOAD_Z = z + 300 * dx * (i <= 2 and -1 or 1)
	Spring.GiveOrderToUnit(cargo[i], CMD.MOVE, {UNLOAD_X, 0, UNLOAD_Z}, {"alt"})
	--Spring.MarkerAddPoint(UNLOAD_X, 0, UNLOAD_Z)
	Sleep(1000)
	Move(cargoPieces[pieceNum], z_axis, 0)
	Move(links[pieceNum], x_axis, 0)
	PlaySound("dropship_doorclose")
	Turn(doors[pieceNum], z_axis, 0, DOOR_SPEED/3)
	WaitForTurn(doors[pieceNum], z_axis)
	if i == lastMech then -- This was the last mech out
		Sleep(2000)
		TakeOff()
	end
end

function UnloadCargo()
	cargoLeft = numCargo
	PlaySound("dropship_dooropen")
	local numCargoAnim = math.min(numCargo, 4) -- in case of more than 4 mechs 
	for i = 1, numCargoAnim do
		Turn(links[i], y_axis, (i <= 2 and 1 or -1) * math.rad(90)) -- bad argument #1 to 'Turn' (number expected, got nil), happens when > 4 mechs transported
		Turn(doors[i], z_axis, (i % 2 == 1 and -1 or 1) * math.rad(140), DOOR_SPEED)
	end
	WaitForTurn(doors[numCargoAnim], z_axis)
	for i = 1, numCargoAnim do
		Turn(links[i], x_axis, math.rad(25))
		Turn(cargoPieces[i], x_axis, -math.rad(25))
	end
	for i = 1, numCargo do
		StartThread(UnloadMech, i, numCargo)
	end	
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