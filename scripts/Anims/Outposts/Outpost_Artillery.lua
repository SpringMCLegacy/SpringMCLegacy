-- Artillery pieces
local barrel_1, barrelend, breechblock, hydraulic, casing = piece ("barrel_1", "barrelend", "breechblock", "hydraulic", "casing")
local rammoarm, rammorail, rammobin, rammo, rammotray, rram = piece ("rammoarm", "rammorail", "rammobin", "rammo", "rammotray", "rram")
local lammoarm, lammorail, lammobin, lammo, lammotray, lram = piece ("lammoarm", "lammorail", "lammobin", "lammo", "lammotray", "lram")
	
function Setup()
	Move(barrelend, z_axis, -30)
	Hide(casing)
	Hide(rammoarm)
	Hide(lammoarm)
	Hide(rammorail)
	Hide(lammorail)
end

function Deploy()
	Show(rammoarm)
	Show(lammoarm)
	Show(rammorail)
	Show(lammorail)
	PlaySound("Clicks")
	for i = 1, 2 do
		Turn(legs[i], z_axis, math.rad(90), CRATE_SPEED * 4)
	end
	for i = 3, 4 do
		Turn(legs[i], z_axis, math.rad(-90), CRATE_SPEED * 4)
	end
	Sleep(400)
	PlaySound("Thunk")
	Sleep(500)
	for i = 1,4 do
		Spin(screwheads[i], x_axis, math.rad(200), math.rad(25))
	end
	for i = 1,4 do	
		Move(screws[i], y_axis, -10, CRATE_SPEED * 12)
	end
	PlaySound("Drill")
	Sleep(2500)
	for i = 1,4 do
		StopSpin(screwheads[i], x_axis, math.rad(100))
	end
	Sleep(500)
	PlaySound("Whir")
	Move(barrelend, z_axis, 0, CRATE_SPEED * 15)
	WaitForMove(barrelend, z_axis)
	noFiring = false
	Spring.SetUnitRulesParam(unitID, "weapon_1", "active")
	Spring.UnitScript.SetUnitValue(COB.ACTIVATION, 1)
end

-- Reload animation timing
-- The loading sequence is timed against the weapon's real reload (LongTom: 12 s),
-- so the breech is closed again just before the gun can fire. If the reload is
-- longer than the sequence, the crew idles first; if shorter, the sequence speeds up.
local RELOAD_SIGNAL = 64
local TURN_SPEED = CRATE_SPEED * 4
local MOVE_SPEED = CRATE_SPEED * 20
local RELOAD_MARGIN_MS = 300 -- finish this long before the weapon is ready
-- Length of the sequence below at base speed: 9 quarter turns, 2 tray moves (17),
-- 4 rammer moves (10) and 3100 ms of pauses
local NOMINAL_MS = 1000 * (9 * (math.pi / 2) / TURN_SPEED + 2 * 17 / MOVE_SPEED + 4 * 10 / MOVE_SPEED) + 3100

local function GetReloadBudget(shotFrame)
	local now = Spring.GetGameFrame()
	local readyFrame = Spring.GetUnitWeaponState(unitID, 1, "reloadFrame")
	if not readyFrame or readyFrame <= now then
		local reloadTime = Spring.GetUnitWeaponState(unitID, 1, "reloadTime") or WeaponDefs[unitDef.weapons[1].weaponDef].reload
		readyFrame = (shotFrame or now) + reloadTime * Game.gameSpeed
	end
	return (readyFrame - now) * 1000 / Game.gameSpeed - RELOAD_MARGIN_MS
end

function Reload(shotFrame)
	Signal(RELOAD_SIGNAL)
	SetSignalMask(RELOAD_SIGNAL)
	local rad = math.rad
	-- In case an earlier reload was cut short
	Show(rammo)
	Show(lammo)
	Move(rram, z_axis, 0)
	Move(lram, z_axis, 0)

	local budget = GetReloadBudget(shotFrame)
	local k = 1 -- animation speed multiplier
	if budget > NOMINAL_MS then
		Sleep(budget - NOMINAL_MS)
	elseif budget > 0 then
		k = NOMINAL_MS / budget
	else
		k = 10
	end
	local turnSpeed = TURN_SPEED * k
	local moveSpeed = MOVE_SPEED * k
	local function Pause(ms) Sleep(ms / k) end

	--RELOAD anim
	--Open breech and eject used casing
	Turn(breechblock, x_axis, rad(90), turnSpeed)
	PlaySound("Breech_Open")
	WaitForTurn(breechblock, x_axis)
	Explode(piece("casing"), SFX.SMOKE + SFX.FALL)
	Pause(500)
	--Pull out trays
	Move(lammotray, z_axis, -17, moveSpeed)
	Move(rammotray, z_axis, -17, moveSpeed)
	PlaySound("Gear_Small")
	WaitForMove(lammotray, z_axis)
	WaitForMove(rammotray, z_axis)
	Pause(200)
	--Right Tray projectile
	PlaySound("Whir_Small")
	Turn(rammoarm, y_axis, rad(-90), turnSpeed)
	Turn(rammorail, y_axis, rad(90), turnSpeed)
	WaitForTurn(rammoarm, y_axis)
	Turn(rammoarm, y_axis, rad(-180), turnSpeed)
	Turn(rammorail, y_axis, rad(180), turnSpeed)
	WaitForTurn(rammoarm, y_axis)
	Move(rram, z_axis, 10, moveSpeed)
	PlaySound("Hydraulic")
	WaitForMove(rram, z_axis)
	Hide(rammo)
	PlaySound("Shell")
	Pause(500)
	Move(rram, z_axis, 0, moveSpeed)
	PlaySound("Hydraulic")
	WaitForMove(rram, z_axis)
	Pause(200)
	PlaySound("Whir_Small")
	Turn(rammoarm, y_axis, rad(-90), turnSpeed)
	Turn(rammorail, y_axis, rad(90), turnSpeed)
	WaitForTurn(rammoarm, y_axis)
	Turn(rammoarm, y_axis, rad(0), turnSpeed)
	Turn(rammorail, y_axis, rad(0), turnSpeed)
	WaitForTurn(rammoarm, y_axis)
	Pause(200)
	
	--Left Tray, Propellant
	PlaySound("Whir_Small")
	Turn(lammoarm, y_axis, rad(90), turnSpeed)
	Turn(lammorail, y_axis, rad(-90), turnSpeed)
	WaitForTurn(lammoarm, y_axis)
	Turn(lammoarm, y_axis, rad(180), turnSpeed)
	Turn(lammorail, y_axis, rad(-180), turnSpeed)
	WaitForTurn(lammoarm, y_axis)
	Move(lram, z_axis, 10, moveSpeed)
	PlaySound("Hydraulic")
	WaitForMove(lram, z_axis)
	Hide(lammo)
	PlaySound("Shell")
	Pause(500)
	Move(lram, z_axis, 0, moveSpeed)
	PlaySound("Hydraulic")
	WaitForMove(lram, z_axis)
	Pause(200)
	PlaySound("Whir_Small")
	Turn(lammoarm, y_axis, rad(90), turnSpeed)
	Turn(lammorail, y_axis, rad(-90), turnSpeed)
	WaitForTurn(lammoarm, y_axis)
	Turn(lammoarm, y_axis, rad(0), turnSpeed)
	Turn(lammorail, y_axis, rad(0), turnSpeed)
	WaitForTurn(lammoarm, y_axis)
	Pause(200)
	--END RELOAD anim
	
	Turn(breechblock, x_axis, rad(0), turnSpeed)
	PlaySound("Breech_Close")
	Pause(100)
	Move(lammotray, z_axis, 0, moveSpeed)
	Move(rammotray, z_axis, 0, moveSpeed)
	PlaySound("Gear_Small")
	WaitForMove(lammotray, z_axis)
	WaitForMove(rammotray, z_axis)
	Show(rammo)
	Show(lammo)
	WaitForTurn(breechblock, x_axis)
	Pause(500)
end
