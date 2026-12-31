-- Custom anims & functions for Union


function Setup()
	-- Put pieces into starting pos
	Turn(vExhaustLarges[1], x_axis, math.rad(90), 0)
	for i = 1, info.numVExhausts do
		Turn(vExhausts[i], x_axis, math.rad(90), 0)
	end
	-- Legs Setup
	for i = 1,info.numGears do
		local angle = (i == 2 or i == 3) and rad(45) or rad(225)
		local angleDir = i % 2 == 0 and angle or -angle
		local angle2 = rad(80)
		gearAngles[i] = -angleDir
		Turn(gears[i].door, y_axis, angleDir)
		Turn(gears[i].joint, y_axis, angleDir)
		Turn(gears[i].joint, x_axis, angle2)
		Move(gears[i].joint, y_axis, -13)
	end
	-- weapon pieces too
	for id, turret in pairs(turrets) do
		Turn(turret, y_axis, math.rad(-45 * id))
	end
	-- 1, 3, 5, 7 -> 2n - 1, .'. (id + 1)/2
	for id, trackEmitter in pairs(trackEmitters) do
		Turn(trackEmitter, y_axis, math.rad(90 * ((id + 1)/2 - 1)))
	end
end

function LandingGearDown() 
	-- anims are similar to Overload, numGears easily parameterised but...
	-- but angles and speeds differ as well
	SPEED = math.rad(60) -- 40
	for i = 1, info.numGears do -- Doors open
		Turn(gears[i].door, x_axis, math.rad(60), SPEED * 5)
	end
	WaitForTurn(gears[info.numGears].door, x_axis)
	Sleep(2500)
	for i = 1, info.numGears do -- feet into deploy position
		Turn(gears[i].joint, x_axis, math.rad(5), SPEED)
	end
	WaitForTurn(gears[info.numGears].joint, x_axis)
	for i = 1, info.numGears do -- joint and feet rotate out
		Turn(gears[i].joint, x_axis, math.rad(-80), SPEED)
		Turn(gears[i].gear, x_axis, math.rad(50), SPEED)
	end
	WaitForTurn(gears[info.numGears].joint, x_axis)
	for i = 1, info.numGears do -- joint raises and locks into position
		Move(gears[i].joint, y_axis, 0, 15)
		Turn(gears[i].joint, x_axis, math.rad(-115), SPEED)
		Turn(gears[i].gear, x_axis, math.rad(85), SPEED)
	end
	WaitForTurn(gears[info.numGears].gear, x_axis)
	Turn(piece("missile_doors"), y_axis, math.rad(16), math.rad(4))
end

function LandingGearUp()
	-- custom for same reason as LandingGearDown
	Turn(piece("missile_doors"), y_axis, 0, math.rad(4))
	SPEED = math.rad(40)

	for i = 1, info.numGears do -- joint lowers and unlocks
		Move(gears[i].joint, y_axis, -13, 15)
		Turn(gears[i].joint, x_axis, math.rad(-80), SPEED)
		Turn(gears[i].gear, x_axis, math.rad(50), SPEED)
	end
	WaitForTurn(gears[info.numGears].gear, x_axis)
	for i = 1, info.numGears do -- joint and feet rotate in
		Turn(gears[i].joint, x_axis, math.rad(5), SPEED)
		Turn(gears[i].gear, x_axis, 0, SPEED)
	end
	WaitForTurn(gears[info.numGears].joint, x_axis)
	for i = 1, info.numGears do -- feet into stowed position
		Turn(gears[i].joint, x_axis, math.rad(80), SPEED)
	end	
	for i = 1, info.numGears do -- Doors close
		Turn(gears[i].door, x_axis, 0, SPEED)
	end
	WaitForTurn(gears[info.numGears].door, x_axis)
	--Spring.Echo("ROCKET FULL ASCENT BURN NOW!")
	Spring.MoveCtrl.SetGravity(unitID, -4 * GRAVITY)
end

-- Global to be picked up by functions in the include, what could go wrong?
-- (Sorry hokomoko)
BURN_HEIGHT = 2500
APPROACH_HEIGHT = 600--925
V_START = -60
V_BURNSTART = -45
V_BURNEND = -1
CONVERSION = 30 * 30 / 130
include ("anims/dropshipspheroid.lua")
ENGINES = {
	main = {{pieces = vExhaustLarges, effect = "dropship_main_engine", width = 23, length = 330, wash = 0.9, trailSize = 3.8}},
	lift = {{pieces = vExhausts, effect = "dropship_lift_engine", width = 14, length = 180, wash = 0.1}},
}

-- CARGO CODE
include ("anims/dropshipramps.lua")
local link, pad, main_door, hanger_door, vtol_pad = piece ("link", "pad", "main_door", "hanger_door", "vtol_pad")
local DOOR_SPEED = math.rad(90)

HANGAR = {height = 202, radius = 130, doorTime = 60, Door = function(open)
	Turn(hanger_door, y_axis, open and math.rad(90) or 0, DOOR_SPEED * 0.5)
end}

RAMPS = {{
	link = link, linkAxis = z_axis, linkOut = 73, pad = pad, padOut = 100, vtolPad = vtol_pad,
	slope = math.rad(35), side = 0, pace = 0.8, pause = 2000,
	Open = function()
		Turn(main_door, x_axis, math.rad(110), DOOR_SPEED)
		HANGAR.withRamp = true
		HangarDoor()
		Turn(vtol_pad, y_axis, math.rad(90), DOOR_SPEED * 10)
		WaitForTurn(main_door, x_axis)
	end,
	Close = function()
		StartThread(DeployWeapons, false)
		Turn(main_door, x_axis, 0, DOOR_SPEED/2)
		HANGAR.withRamp = false
		HangarDoor()
		WaitForTurn(hanger_door, y_axis)
		WaitForTurn(main_door, x_axis)
	end,
}}
