--pieces
local crate_base, crate_top, crate_right, crate_left, crate_front, crate_back = piece ("crate_base", "crate_top", "crate_right", "crate_left", "crate_front", "crate_back")

local rad = math.rad
local CRATE_SPEED = math.rad(50)
-- The open crate sinks into the ground and is gone about 4.3 seconds after it starts to open
local SINK_DEPTH = 8 -- elmos
local SINK_TIME = 1.4 -- seconds

function Unloaded(ry)
	Spring.SetUnitNoSelect(unitID, true)
	StartThread(Unpack, ry)
end

function Unpack(ry)
	if ry then
		Turn(crate_base, y_axis, (ry and ry - math.pi/2) or 0)
	end
	-- Wait for delivery van to bug out
	Sleep(2000)
	-- Unpack the crate
	PlaySound("outpost_unbox")
	Turn(crate_front, x_axis, rad(45), CRATE_SPEED)
	Turn(crate_back, x_axis, rad(-45), CRATE_SPEED)
	Turn(crate_left, z_axis, rad(45), CRATE_SPEED)
	Turn(crate_right, z_axis, rad(-45), CRATE_SPEED)
	WaitForTurn(crate_right, z_axis)
	WaitForTurn(crate_left, z_axis)
	WaitForTurn(crate_back, x_axis)
	WaitForTurn(crate_front, x_axis)
	Turn(crate_front, x_axis, rad(90), CRATE_SPEED * 2)
	Turn(crate_back, x_axis, rad(-90), CRATE_SPEED * 2)
	Turn(crate_left, z_axis, rad(90), CRATE_SPEED * 2)
	Turn(crate_right, z_axis, rad(-90), CRATE_SPEED * 2)
	WaitForTurn(crate_right, z_axis)
	WaitForTurn(crate_left, z_axis)
	WaitForTurn(crate_back, x_axis)
	WaitForTurn(crate_front, x_axis)
	Turn(crate_top, z_axis, rad(-45), CRATE_SPEED)
	WaitForTurn(crate_top, z_axis)
	Turn(crate_top, z_axis, rad(-90), CRATE_SPEED * 2)
	
	-- Let the sands of time cover the crate
	WaitForTurn(crate_top, z_axis)
	Sleep(300)
	Move(crate_base, y_axis, -SINK_DEPTH, SINK_DEPTH / SINK_TIME)
	WaitForMove(crate_base, y_axis)
	Spring.DestroyUnit(unitID, false, true)
end

function script.Create()
	Spring.SetUnitNoSelect(unitID, true)
	Spring.SetUnitBlocking(unitID, false, false, false, false, false, false, false)
	GG.ClearCmdDescs(unitID)
	--[[if not Spring.GetUnitTransporter(unitID) then
		Unloaded()
	end]]
end

function script.Killed(recentDamage, maxHealth)
end
