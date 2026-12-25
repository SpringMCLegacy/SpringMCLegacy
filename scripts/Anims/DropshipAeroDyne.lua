-- AERODYNE FLIGHT (Leopard, Avenger, Bishop, Mark VII)
-- The unit itself only carries position and yaw, pitch and roll are applied to the body piece.
-- Velocity is set every frame towards the next point on the path, so motion stays smooth and
-- one leg always starts with the velocity the last one ended with.
FRAME = 33 -- ms, one sim frame
flight = {yaw = 0, pitch = 0, roll = 0, vx = 0, vy = 0, vz = 0, ax = 0, ay = 0, az = 0} -- a: smoothed acceleration, for the engines

function Smooth(s)
	s = math.max(0, math.min(1, s))
	return s * s * s * (s * (s * 6 - 15) + 10)
end

function FlightStart(bodyPiece, x, y, z, yaw, pitch, vx, vy, vz)
	flight.body, flight.yaw, flight.pitch, flight.roll = bodyPiece, yaw, pitch, 0
	flight.vx, flight.vy, flight.vz = vx, vy, vz
	flight.ax, flight.ay, flight.az = 0, 0, 0
	flight.turn = nil
	Spring.MoveCtrl.Enable(unitID)
	Spring.MoveCtrl.SetPosition(unitID, x, y, z)
	Spring.MoveCtrl.SetGravity(unitID, 0)
	Spring.MoveCtrl.SetRelativeVelocity(unitID, 0, 0, 0)
	Spring.MoveCtrl.SetVelocity(unitID, 0, 0, 0)
	Spring.MoveCtrl.SetRotation(unitID, 0, yaw, 0)
	Turn(bodyPiece, x_axis, pitch)
	Turn(bodyPiece, z_axis, 0)
end

-- yaw by angle (radians, + is to port) over a number of frames, carries on across legs
function FlightTurn(angle, frames)
	flight.turn = {from = flight.yaw, angle = angle, frame = 0, frames = frames}
end

function FlightStop()
	flight.vx, flight.vy, flight.vz = 0, 0, 0
	flight.ax, flight.ay, flight.az = 0, 0, 0
	Spring.MoveCtrl.SetVelocity(unitID, 0, 0, 0)
end

-- move by one frame and ease the attitude towards the wanted pitch & roll
local function FlightStep(vx, vy, vz, pitch, roll, ease)
	while crashing do Sleep(1000) end -- shot down, HitByWeapon has control now
	local turn = flight.turn
	if turn then
		turn.frame = turn.frame + 1
		flight.yaw = turn.from + turn.angle * Smooth(turn.frame / turn.frames)
		if turn.frame >= turn.frames then flight.turn = nil end
	end
	flight.pitch = flight.pitch + (pitch - flight.pitch) * ease
	flight.roll = flight.roll + (roll - flight.roll) * ease
	flight.ax = flight.ax + (vx - flight.vx - flight.ax) * 0.2
	flight.ay = flight.ay + (vy - flight.vy - flight.ay) * 0.2
	flight.az = flight.az + (vz - flight.vz - flight.az) * 0.2
	flight.vx, flight.vy, flight.vz = vx, vy, vz
	Spring.MoveCtrl.SetVelocity(unitID, vx, vy, vz)
	Spring.MoveCtrl.SetRotation(unitID, 0, flight.yaw, 0)
	Turn(flight.body, x_axis, flight.pitch)
	Turn(flight.body, z_axis, flight.roll)
	Sleep(FRAME)
end

-- Fly a smooth curve from wherever we are now to leg.x,y,z, arriving with velocity leg.vx,vy,vz after leg.frames
-- leg.pitch: pitch to settle at (negative is nose up), leg.tilt: most the craft leans into braking and turning
-- leg.follow: point the nose along the path, leg.clearance: stay this far above the terrain on the way
-- leg.onFrame(s): called every frame with progress 0 to 1, return true to abort the leg
-- returns true if aborted
function FlyLeg(leg)
	local x0, y0, z0 = Spring.GetUnitPosition(unitID)
	local vx0, vy0, vz0 = flight.vx, flight.vy, flight.vz
	local frames = leg.frames
	local function Path(s, p0, v0, p1, v1) -- quintic, no acceleration at either end
		local s3 = s * s * s
		local h = s3 * (10 - 15 * s + 6 * s * s)
		return p0 + (p1 - p0) * h
			+ v0 * frames * (s - s3 * (6 - 8 * s + 3 * s * s))
			+ v1 * frames * s3 * (-4 + 7 * s - 3 * s * s)
	end
	local function Point(s)
		return Path(s, x0, vx0, leg.x, leg.vx or 0), Path(s, y0, vy0, leg.y, leg.vy or 0), Path(s, z0, vz0, leg.z, leg.vz or 0)
	end
	local pitch0, pitch1, tilt = flight.pitch, leg.pitch or 0, leg.tilt or 0
	local lift = 0
	for n = 1, frames do
		local s = n / frames
		if leg.onFrame and leg.onFrame(s) then return true end
		local x, y, z = Point(s)
		if leg.clearance then -- look ahead for hills
			local wanted = 0
			for ahead = 0, 30, 10 do
				local px, py, pz = Point(math.min(1, (n + ahead) / frames))
				wanted = math.max(wanted, Spring.GetGroundHeight(px, pz) + leg.clearance - py)
			end
			lift = lift + (wanted - lift) * 0.1
			y = y + lift * (1 - Smooth((s - 0.7) / 0.3))
		end
		local cx, cy, cz = Spring.GetUnitPosition(unitID)
		local vx, vy, vz = x - cx, y - cy, z - cz
		-- lean the lift jets against the acceleration
		local ax, az = vx - flight.vx, vz - flight.vz
		local sin, cos = math.sin(flight.yaw), math.cos(flight.yaw)
		local LIFT = 0.3
		local leanPitch = math.atan2(ax * sin + az * cos, LIFT)
		local leanRoll = -math.atan2(ax * cos - az * sin, LIFT)
		leanPitch = math.max(-tilt, math.min(tilt, leanPitch))
		leanRoll = math.max(-tilt, math.min(tilt, leanRoll))
		if leg.follow and (vx * vx + vz * vz) > 1 then
			local diff = (math.atan2(vx, vz) - flight.yaw + math.pi) % (2 * math.pi) - math.pi
			flight.yaw = flight.yaw + diff * 0.15
		end
		FlightStep(vx, vy, vz, pitch0 + (pitch1 - pitch0) * Smooth(s) + leanPitch, leanRoll, 0.12)
	end
	return false
end

-- Accelerate away and pull up into a near vertical climb to orbit
-- topSpeed in elmos per frame, burnAt: progress at which the main burn starts and onBurn is called
function FlyToOrbit(frames, topSpeed, burnAt, onBurn)
	local vx0, vy0, vz0 = flight.vx, flight.vy, flight.vz
	local speed = math.sqrt(vx0 * vx0 + vy0 * vy0 + vz0 * vz0)
	local speed0 = speed
	local pitch0 = flight.pitch
	local climb0 = math.max(0, math.atan2(vy0, math.sqrt(vx0 * vx0 + vz0 * vz0))) -- already climbing? carry on from there
	local burning = false
	flight.turn = nil
	for n = 1, frames do
		local s = n / frames
		if not burning and s >= burnAt then
			burning = true
			onBurn()
		end
		-- gentle at first, then the burn builds up
		speed = speed0 + (topSpeed - speed0) * (0.15 * s + 0.85 * s * s * s)
		local climb = climb0 + (math.rad(82) - climb0) * Smooth(s / (burnAt * 1.4))
		local nose = math.rad(82) * Smooth((n + 15) / (frames * burnAt * 1.4)) -- nose leads the flight path
		local blend = Smooth(n / 60)
		local fwd = speed * math.cos(climb)
		local vx = vx0 + (fwd * math.sin(flight.yaw) - vx0) * blend
		local vy = vy0 + (speed * math.sin(climb) - vy0) * blend
		local vz = vz0 + (fwd * math.cos(flight.yaw) - vz0) * blend
		FlightStep(vx, vy, vz, pitch0 * (1 - blend) - nose, 0, 0.12)
	end
end

-- ENGINE THROTTLE, used by the engines in Dropship.lua
local FULL_THRUST, FULL_LIFT = 0.8, 0.5 -- acceleration at full throttle, elmos per frame per frame
local HOVER_ACCEL = 120 / 900
local WING_SPEED = 14 -- wings carry the ship from here up, elmos per frame

-- throttle needed along the nose and along the belly for what the ship is doing right now
function ThrustNeeded()
	local sinY, cosY = math.sin(flight.yaw), math.cos(flight.yaw)
	local sinP, cosP = math.sin(flight.pitch), math.cos(flight.pitch) -- negative pitch is nose up
	local wings = math.min(1, (flight.vx * flight.vx + flight.vz * flight.vz) / (WING_SPEED * WING_SPEED))
	local forward = flight.ax * sinY + flight.az * cosY
	local rise = flight.ay + HOVER_ACCEL * (1 - wings)
	local main = forward * cosP - rise * sinP
	local lift = forward * sinP + rise * cosP
	return math.sqrt(math.max(0, main) / FULL_THRUST), math.sqrt(math.max(0, lift) / FULL_LIFT)
end
