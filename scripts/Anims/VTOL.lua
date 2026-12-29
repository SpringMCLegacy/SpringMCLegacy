-- VTOL FLIGHT, included by Vehicle.lua for baseclass vtol
-- The engine moves and turns the unit but keeps the hull level, so everything seen here is on the body piece:
--   * nose down to get going, a little nose down at speed, nose up to brake, banked into turns and side slips
--   * the hull hangs under the rotor: it swings about the hub and settles like a pendulum
--   * drifts gently in the hover, dead level on the ground
--   * rotors spool up before it lifts, spin down after it lands, and it tumbles when a rotor is shot off
--   * rotor wash on the ground when low
--   * startup, loop and stop sounds follow the engine
local CRUISE_PITCH = math.rad(9) -- nose down at top speed
local SURGE_PITCH = math.rad(20) -- on top of that while speeding up, or nose up while braking
local BANK = math.rad(30) -- into turns, and sideways flight
local MAX_PITCH, MAX_ROLL = math.rad(24), math.rad(32)
local LAG = 0.05 -- how fast the hull gets used to a new velocity (per frame), lower leans for longer
local SWING_DAMPING = 0.7 -- below 1 swings past level a little before settling
local SWAY_PITCH, SWAY_ROLL, SWAY_YAW = math.rad(1.6), math.rad(2.2), math.rad(2) -- in the hover
local SWAY_BOB = 2 -- elmos up and down

local SPOOL_UP, SPOOL_DOWN = 45, 110 -- frames from stopped to full speed and back
local CRASH_ROTOR = 0.35 -- rotor speed left while crashing

local WASH_HEIGHT = 110 -- elmos above the ground where the rotor starts to raise dust
local WASH_STRENGTH = 0.4 -- of mech_jet_dust, 1 is an assault mech's jump jets
local WASH_PERIOD = 3 -- frames

-- The sounds are cut to fit this: a loop played every LOOP_FRAMES joins up with itself
local LOOP_FRAMES = 28
local STARTUP_FRAMES = 55
local SOUND_VOLUME = 15 + (info.tonnage or 25) / 2 -- times gain in Gamedata/sounds.lua; light ones carry nearly as far as heavy ones

local sin, cos, abs, min, max = math.sin, math.cos, math.abs, math.min, math.max
local GetGroundHeight = Spring.GetGroundHeight
local GetUnitDirection = Spring.GetUnitDirection
local GetUnitMoveTypeData = Spring.GetUnitMoveTypeData
local GetUnitPosition = Spring.GetUnitPosition
local GetUnitVelocity = Spring.GetUnitVelocity

local pitch, roll, yaw, pitchRate, rollRate = 0, 0, 0, 0, 0
local swing = max(4, min(7, 8.2 - 0.13 * (info.tonnage or 25))) -- light ones are twitchier

local function Clamp(value, limit)
	return max(-limit, min(limit, value))
end

-- Turn and Move only blend between frames when given a speed
local function EaseTurn(pieceNum, axis, from, to)
	if from ~= to then Turn(pieceNum, axis, to, abs(to - from) * 30.03) end
end

local function EaseMove(pieceNum, axis, from, to)
	if from ~= to then Move(pieceNum, axis, to, abs(to - from) * 30.03) end
end

-- knock the hull, it swings back by itself
function VTOLKick(pitchKick, rollKick)
	pitchRate = pitchRate + pitchKick * swing * 2
	rollRate = rollRate + rollKick * swing * 2
end

function VTOLFlight(body, rotorSpeed)
	local rotors = {}
	for name, axis in pairs({x = x_axis, y = y_axis, z = z_axis}) do
		for i = 1, info.numRotors[name] do
			rotors[#rotors + 1] = {pieceNum = piece("rotor" .. name .. i), axis = axis, speed = i % 2 == 1 and rotorSpeed or -rotorSpeed}
		end
	end
	local function SpinRotors(rotor)
		for _, r in ipairs(rotors) do
			Spin(r.pieceNum, r.axis, r.speed * rotor)
		end
	end
	-- the hull swings about the main rotor's hub, not about wherever the model's origin is
	local hub = piece("rotory1") and Spring.GetUnitPieceInfo(unitID, piece("rotory1"))
	local hubY, hubZ = 0, 0
	if hub and hub.offset then hubY, hubZ = hub.offset[2], hub.offset[3] end

	local topSpeed = max(0.1, (unitDef.speed or 0) / 30)
	local phase = math.random() * 100
	local rotor, state, climbRate = nil, "landed", nil
	local slowClimb = false
	local lagX, lagZ = 0, 0 -- the velocity the hull is used to
	local bobY, moveY, moveZ = 0, 0, 0
	local engine, nextSound = false, 0

	while true do
		local frame = Spring.GetGameFrame()
		local moveType = GetUnitMoveTypeData(unitID)
		if moveType and moveType.aircraftState then -- none while something else holds it with MoveCtrl
			state = moveType.aircraftState
			climbRate = climbRate or moveType.altitudeRate
		else
			slowClimb = false
		end
		local crashing, landed = state == "crashing", state == "landed"
		local x, y, z = GetUnitPosition(unitID)
		local ground = GetGroundHeight(x, z)
		local altitude = y - max(0, ground)

		-- rotors
		local wanted = landed and 0 or crashing and CRASH_ROTOR or 1
		if not rotor then -- just created
			rotor = wanted
			engine = wanted == 1
			SpinRotors(rotor)
		elseif rotor ~= wanted then
			if rotor < wanted then
				rotor = min(wanted, rotor + 1 / SPOOL_UP)
			else
				rotor = max(wanted, rotor - 1 / SPOOL_DOWN)
			end
			SpinRotors(rotor)
		end
		-- no lift until they are up to speed
		if climbRate and moveType and moveType.aircraftState then
			if state == "takeoff" and rotor < 1 then
				slowClimb = true
				Spring.MoveCtrl.SetGunshipMoveTypeData(unitID, "altitudeRate", max(0.02, climbRate * rotor ^ 3))
			elseif slowClimb then
				slowClimb = false
				Spring.MoveCtrl.SetGunshipMoveTypeData(unitID, "altitudeRate", climbRate)
			end
		end

		-- sounds: a change waits for the playing one to end, so they join up
		if frame >= nextSound then
			if landed or crashing then
				if engine then
					engine = false
					PlaySound("vtol_stop", SOUND_VOLUME)
				end
			elseif not engine then
				engine = true
				PlaySound("vtol_startup", SOUND_VOLUME)
				nextSound = frame + STARTUP_FRAMES
			else
				PlaySound("vtol_loop", SOUND_VOLUME)
				nextSound = frame + LOOP_FRAMES
			end
		end

		-- where the hull wants to be
		local vx, _, vz = GetUnitVelocity(unitID)
		local fx, _, fz = GetUnitDirection(unitID)
		local length = max(0.01, math.sqrt(fx * fx + fz * fz))
		fx, fz = fx / length, fz / length
		lagX, lagZ = lagX + (vx - lagX) * LAG, lagZ + (vz - lagZ) * LAG
		local ax, az = vx - lagX, vz - lagZ
		local speed = (vx * fx + vz * fz) / topSpeed
		local slip = (vz * fx - vx * fz) / topSpeed -- to starboard
		local surge = (ax * fx + az * fz) / topSpeed
		local turn = (az * fx - ax * fz) / topSpeed
		local wantPitch, wantRoll, wantYaw, bob = 0, 0, 0, 0
		if crashing then
			local t = frame / 30 + phase
			wantPitch = math.rad(14) + math.rad(16) * sin(t * 4.1)
			wantRoll = math.rad(28) * sin(t * 3.3 + 1)
			wantYaw = yaw
		elseif not landed then
			-- eases in and out near the ground, so it lifts off and sets down level
			local air = max(0, min(1, altitude / 60))
			wantPitch = Clamp(CRUISE_PITCH * speed + SURGE_PITCH * surge, MAX_PITCH) * air
			wantRoll = Clamp(BANK * (turn + 0.5 * slip), MAX_ROLL) * air
			local sway = air * max(0, 1 - 1.5 * abs(speed))
			local t = frame / 30 + phase
			wantPitch = wantPitch + sway * SWAY_PITCH * (0.6 * sin(t * 1.1) + 0.4 * sin(t * 1.9 + 2))
			wantRoll = wantRoll + sway * SWAY_ROLL * (0.6 * sin(t * 0.9 + 1) + 0.4 * sin(t * 1.7))
			wantYaw = sway * SWAY_YAW * sin(t * 0.6 + 4)
			bob = sway * SWAY_BOB * sin(t * 1.3 + 3)
		end

		-- swing towards it
		pitchRate = pitchRate + (swing * swing * (wantPitch - pitch) - 2 * SWING_DAMPING * swing * pitchRate) / 30
		rollRate = rollRate + (swing * swing * (wantRoll - roll) - 2 * SWING_DAMPING * swing * rollRate) / 30
		if landed and abs(pitch) + abs(roll) + abs(pitchRate) + abs(rollRate) < 0.001 then
			pitchRate, rollRate = -pitch * 30, -roll * 30 -- at rest, nothing left to animate
		end
		local newPitch, newRoll = pitch + pitchRate / 30, roll + rollRate / 30
		local newYaw = yaw + (wantYaw - yaw) * 0.05
		if landed and abs(newYaw) < 0.001 then newYaw = 0 end
		local s, c = sin(newPitch), cos(newPitch)
		bobY = bobY + (bob - bobY) * 0.1
		if landed and abs(bobY) < 0.01 then bobY = 0 end
		local newY = bobY + hubY - hubY * c + hubZ * s
		local newZ = hubZ - hubY * s - hubZ * c
		EaseTurn(body, x_axis, pitch, newPitch)
		EaseTurn(body, z_axis, roll, newRoll)
		EaseTurn(body, y_axis, yaw, newYaw)
		EaseMove(body, y_axis, moveY, newY)
		EaseMove(body, z_axis, moveZ, newZ)
		pitch, roll, yaw, moveY, moveZ = newPitch, newRoll, newYaw, newY, newZ

		-- rotor wash
		if frame % WASH_PERIOD == 0 and altitude < WASH_HEIGHT and rotor > 0.3 then
			local strength = WASH_STRENGTH * rotor * rotor * (1 - altitude / WASH_HEIGHT)
			if strength > 0.02 then
				GG.GroundDust("mech_jet_dust", x, max(0, ground), z, 0, 1, 0, 0, strength, unitID)
			end
		end
		Sleep(33) -- every game frame
	end
end
