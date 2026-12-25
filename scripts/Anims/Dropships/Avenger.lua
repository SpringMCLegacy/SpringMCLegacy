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

ENGINES = {
	main = {
		{pieces = {hExhausts[1]}, effect = "dropship_main_engine", width = 10, length = 210, wash = 0.3, trailSize = 2.2},
		{pieces = {hExhausts[2], hExhausts[3]}, effect = "dropship_main_engine", width = 10, length = 210, wash = 0, trailSize = 2.2},
	},
	lift = {
		{pieces = vExhaustLarges, effect = "dropship_lift_engine", width = 9, length = 90, wash = 0.2},
		{pieces = vExhausts, effect = "dropship_lift_engine", width = 6, length = 65, wash = 0.1},
	},
}
HAZE_PIECES = hExhausts
ENGINE_STAGES = {
	[0] = {main = {0, 1}, lift = {0, 1}, heat = body, haze = "strong"}, -- entry: cold until the braking burn
	[1] = {main = {0.2, 1}, lift = {0, 1}, haze = "weak"},
	[2] = {main = {0.38, 1}, lift = {0, 0.8}}, -- also the whole time in free flight
	[4] = {main = {0.5, 0.85}, lift = {0, 0.8}, haze = "strong"},
	[5] = {main = 1}, -- burn to orbit
}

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
	flight.ax, flight.ay, flight.az = 0, 0, 0 -- free flight: engines at cruise
	flight.pitch = 0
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