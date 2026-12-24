-- Include AeroDyne movement
include ("anims/dropshipaerodyne.lua")
-- Unit-specific pieces only declared here, generic dropship pieces in main script
local body = piece ("body")
local cargoDoor1, cargoDoor2 = piece("cargodoor1", "cargodoor2")
local attachment = piece("attachment")
local bayOpen = false
function WeaponCanFire(weaponID)
	return (weaponID == 22 and bayOpen) or stage > 0
	--if missileWeaponIDs[weaponID] then return stage == 4
	--else return true
	--end
end

function Setup()
	-- Put pieces into starting pos
	for _, exhaust in ipairs(vExhaustLarges) do
		Turn(exhaust, x_axis, math.rad(89))
	end	
	for _, exhaust in ipairs(vExhausts) do
		Turn(exhaust, x_axis, math.rad(89))
	end	
	for _, exhaust in ipairs(hExhausts) do
		Turn(exhaust, y_axis, math.rad(180))
	end	
end


function TouchDown()
	PlaySound("dropship_stomp")
	if crashing then
		Spring.DestroyUnit(unitID, true)
	end
end

function fx()
	Signal(fx)
	SetSignalMask(fx)

	if stage == 0 then
		GG.EmitLupsSfx(unitID, "dropship_hull_heat", body, {repeatEffect = 3})
		GG.EmitLupsSfx(unitID, "dropship_hull_heat", body, {repeatEffect = 3, delay = 10})
		GG.EmitLupsSfx(unitID, "dropship_hull_heat", body, {repeatEffect = 2, delay = 20})
		for _, exhaust in ipairs(hExhausts) do
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust)
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust, {delay = 20})
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust, {delay = 40})
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust",  exhaust, {id = "hExhaustsJets", repeatEffect = true, width = 30, length = 150})
		end
		for _, exhaust in ipairs(vExhaustLarges) do
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "vExhaustsLargesJets", width = 65, length = 115})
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
		GG.RemoveLupsSfx(unitID, "vExhaustsLargesJets")
		for _, exhaust in ipairs(hExhausts) do
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_weak", exhaust)
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_weak", exhaust, {delay = 20})
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_weak", exhaust, {delay = 40})
		end
		for _, exhaust in ipairs(vExhaustLarges) do
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "vExhaustsLargesJets", replace = true, width = 40, length = 90})
		end
		for _, exhaust in ipairs(vExhausts) do
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "vExhaustsJets", width = 25, length = 70})
		end
	end
	while stage == 1 do
		Sleep(30)
	end
	if stage == 2 then
		GG.RemoveLupsSfx(unitID, "hExhaustsJets")
		for _, exhaust in ipairs(hExhausts) do
			GG.BlendJet(99, unitID, exhaust, "hExhaustsJets")
		end
	end
	while stage == 2 do
		Sleep(30)
	end
	if stage == 3 then
		GG.RemoveLupsSfx(unitID, "vExhaustsJets")
		GG.RemoveLupsSfx(unitID, "vExhaustsLargesJets")
		for _, exhaust in ipairs(vExhausts) do
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "vExhaustsJets"})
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
		for _, exhaust in ipairs(hExhausts) do
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust)
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust, {delay = 20})
			GG.EmitLupsSfx(unitID, "dropship_horizontal_jitter_strong", exhaust, {delay = 40})
		end
		local time = 114
		for t = 0, (time/3) do
			local i = t / (time/3)
			for _, exhaust in ipairs(hExhausts) do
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
		for _, exhaust in ipairs(vExhaustLarges) do
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", exhaust, {id = "vExhaustsLargesJets", length = 80, width = 45})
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
		GG.RemoveLupsSfx(unitID, "vExhaustsLargesJets")
		GG.RemoveLupsSfx(unitID, "vExhaustsJets")
	end
	while stage == 5 do
		for _, exhaust in ipairs(hExhausts) do
			EmitSfx(exhaust, CEG + 2)
			EmitSfx(exhaust, CEG + 3)
		end
		Sleep(30)
	end
end

function TakeOff()
	if crashing then return end
	stage = 4
	PlaySound("dropship_liftoff")
	-- carry on from however we were flying, moving any pitch and bank from the unit to the body
	local x, y, z = Spring.GetUnitPosition(unitID)
	local vx, vy, vz = Spring.GetUnitVelocity(unitID)
	local front, _, right = Spring.GetUnitVectors(unitID)
	FlightStart(body, x, y, z, math.atan2(front[1], front[3]), -math.asin(math.max(-1, math.min(1, front[2]))), vx, vy, vz)
	flight.roll = -math.asin(math.max(-1, math.min(1, right[2])))
	Turn(body, z_axis, flight.roll)
	FlyToOrbit(300, 100, 0.45, function()
		stage = 5
		PlaySound("dropship_burn")
	end)
	-- We're out of the atmosphere, bye bye!
	--Spring.DestroyUnit(unitID, false, true)
	GG.RetreatPlane(unitID, unitDefID, teamID)
end

function TakeOffThread()
	StartThread(TakeOff)
end

function Drop()
	Signal(Drop)
	SetSignalMask(Drop)
	local dirX, dirZ = -UX / RADIAL_DIST, -UZ / RADIAL_DIST -- direction of the approach
	local FINAL_SPEED = 15
	FlightStart(body, TX + UX, GY + DROP_HEIGHT, TZ + UZ, math.atan2(dirX, dirZ), math.rad(-50), dirX * 20, -90, dirZ * 20)
	-- Begin the drop
	PlaySound("dropship_entry")
	--GG.PlaySoundForTeam(teamID, "BB_Dropship_Inbound", 1)
	-- Dive in and pull out level at cruise height and speed, ready to be handed over to free flight
	local ordered = false
	FlyLeg{x = TX - dirX * 250, y = GY + HOVER_HEIGHT, z = TZ - dirZ * 250, vx = dirX * FINAL_SPEED, vz = dirZ * FINAL_SPEED,
		frames = 270, tilt = math.rad(10), clearance = 200,
		onFrame = function(s)
			if s > 0.55 and stage == 0 then
				stage = 1
			elseif s > 0.7 and stage == 1 then
				stage = 2
			end
			if s > 0.7 and not ordered then
				ordered = true
				PlaySound("dropship_rumble")
				Spring.GiveOrderToUnit(unitID, CMD.FIGHT, {TX, 0, TZ}, {})
			end
		end}
	Turn(body, x_axis, 0, math.rad(20))
	Turn(body, z_axis, 0, math.rad(20))
	Spring.MoveCtrl.Disable(unitID)
	local dx, dy, dz = Spring.GetUnitDirection(unitID)
	dx, dy, dz = GG.Vector.Normalized(dx, dy, dz)
	Spring.SetUnitVelocity(unitID, FINAL_SPEED * dx, FINAL_SPEED * dy, FINAL_SPEED * dz)
	--Sleep(20000)
	--Spring.MoveCtrl.Enable(unitID)
	--[[Spring.Echo("POWPOWPOWPOW")
	for i = 5, 0 do
		Spring.Echo(i)
		Spring.MoveCtrl.SetRotation(unitID, math.rad(i * 6), 0, 0)
		Explode(body, SFX.FALL)
		Sleep(2500)
	end
	Sleep(500)]]
	--TakeOff()
end