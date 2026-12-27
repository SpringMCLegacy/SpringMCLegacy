-- MechGait.lua: shared procedural walk, turn and jump animation for every mech.
--
-- Included by each scripts/Anims/Mechs/<Chassis>.lua after that file sets an optional GAIT table
-- of overrides. Replaces the old hand-keyed Turn() tables, which were mostly copies of a few originals
-- and whose leg speed had no relation to how fast the unit moved (feet slid).
--
-- How it works
--  * On first use it reads the model: pelvis -> [l|r]upperleg -> (optional midleg) -> lowerleg -> foot
--    (or toe pieces when a model has no foot), found by hierarchy so mislabelled pieces still work.
--    From the rest pose it measures thigh/shin lengths, hip height and whether the knee bends
--    forward (normal) or backward (bird/reverse-knee legs). Nothing is hand-entered per mech.
--  * Every frame a two-bone IK solve places each ankle on a target. A planted foot's target moves
--    back by exactly the distance the unit moved that frame (read from its real velocity), so a foot
--    on the ground never slides, whatever the speed: running, MASC, TSM, leg damage, slopes, modoptions.
--  * Step length grows with speed up to what the legs can reach; cadence = speed / stride.
--  * Planted feet counter-rotate when the mech turns, swing feet arc up and roll heel-to-toe,
--    the pelvis bobs, leans into the walk and sways over the planted leg. Feet follow the terrain.
--  * Jumps (PreJump/StartJump/HalfJump/StopJump) use the same IK: crouch, push off, tuck, reach for
--    the ground, absorb the landing (deeper for heavier mechs), then walk on.
--
-- Tuning: put any of the keys of DEFAULTS below in the chassis file's GAIT table, e.g.
--    GAIT = { cadence = 0.7, bob = 1.3 }
-- Numbers ending in "Scale" or noted "x" multiply the automatic value; others replace it.

local GAIT = GAIT or {}

local sin, cos, atan2, sqrt, abs, acos = math.sin, math.cos, math.atan2, math.sqrt, math.abs, math.acos
local min, max, floor, pi = math.min, math.max, math.floor, math.pi
local TWO_PI = 2 * pi
local COB_TO_RAD = TWO_PI / 65536

local spGetGameFrame        = Spring.GetGameFrame
local spGetUnitVelocity     = Spring.GetUnitVelocity
local spGetUnitDirection    = Spring.GetUnitDirection
local spGetUnitHeading      = Spring.GetUnitHeading
local spGetUnitBasePosition = Spring.GetUnitBasePosition
local spGetUnitPiecePosDir  = Spring.GetUnitPiecePosDir
local spGetGroundHeight     = Spring.GetGroundHeight
local spGetUnitTransporter  = Spring.GetUnitTransporter
local chassis = unitDef.name:sub(4, (unitDef.name:find("_", 4) or 0) - 1):lower() -- names the footprint image

local function clamp(v, lo, hi) if v < lo then return lo elseif v > hi then return hi end return v end
local function lerp(a, b, t) return a + (b - a) * t end
local function smooth(t) t = clamp(t, 0, 1) return t * t * (3 - 2 * t) end
-- Rotation in the piece y/z plane, same sense as Turn(piece, x_axis, a): negative swings a hanging leg forward.
local function rotYZ(y, z, a) local c, s = cos(a), sin(a) return y * c - z * s, y * s + z * c end
local function angleYZ(y0, z0, y1, z1) return atan2(y0 * z1 - z0 * y1, y0 * y1 + z0 * z1) end

----------------------------------------------------------------------------------------------------
-- Settings. Values in "x R" are fractions of leg reach (thigh + shin), "x H" of hip height.
----------------------------------------------------------------------------------------------------
local DEFAULTS = {
	duty        = 0.52, -- share of each step cycle a foot is planted while walking (0.5 = always one foot down)
	runDuty     = 0.16, -- duty at a flat-out run: below 0.5 both feet leave the ground between strides
	cadence     = nil,  -- step cycles per second the mech prefers (auto: 0.75 light .. 0.55 assault).
	                    -- Faster movement first lengthens the stride, then adds airborne bounds, and only
	                    -- then steps quicker.
	cadenceScale= 1,
	walkCadence = 1.6,  -- quickest walking cadence, x cadence, before the mech starts to bound
	stepMin     = 0.3,  -- shortest stance travel, x R (slow walking takes short steps)
	stepMax     = nil,  -- longest walking stance travel, x R (auto: what the legs cover with the hip bob below)
	stepScale   = 1,    -- multiplies the step length the speed asks for
	stand       = nil,  -- how far toward straight the legs stand while walking: 0 = model's rest pose,
	                    -- 1 = straight (auto 0.7 for normal knees, 0 for bird legs)
	lift        = nil,  -- swing foot height, x H (auto 0.2 light .. 0.15 assault)
	runLift     = 1.4,  -- lift multiplier at full run
	turnLift    = 0.6,  -- lift multiplier when stepping round on the spot
	bob         = nil,  -- how far the hip drops from mid-stance to footfall while walking, x H
	                    -- (auto 0.11 light .. 0.14 assault). Also sets how long walking steps can be.
	bobScale    = 1,
	runBob      = 2.4,  -- step length when running, as a multiple of bob's walking drop
	sweep       = nil,  -- degrees a leg may swing forward or back of straight down when walking, x1.25 running
	                    -- (auto: 40 normal knees, 30 bird legs)
	flat        = nil,  -- 0..1: how level the hip stays through a step. 0 vaults over a stiff leg; 1 keeps
	                    -- the hip level so the knee flexes instead (auto: 0 normal knees, 0.75 bird legs)
	pushBack    = 0.15, -- at a run the planted foot pushes this far further behind the hip, x R
	toeOff      = 0.12, -- at a run the heel lifts this high as the foot pushes off behind, x R
	hop         = 0.07, -- how high the body floats between running strides, x H
	roll        = nil,  -- degrees the torso sways over the planted leg (auto 1.5 light .. 3 assault)
	lean        = nil,  -- degrees of forward lean at full speed (auto 1.5 light .. 0.75 assault)
	footRoll    = 16,   -- degrees of toe-off / heel-strike roll in the swing
	toeCurl     = 12,   -- degrees front toes curl while the foot is in the air
	twistMax    = 40,   -- degrees a planted leg may twist while the mech turns
	abduct      = true, -- splay a planted leg sideways to keep the foot put while the mech turns
	terrain     = true, -- feet follow uneven ground
	terrainMax  = 0.3,  -- largest ground offset a foot adapts to, x H
	terrainLag  = 0.4,  -- seconds the hip takes to settle to a new ground level (smooths slopes)
	jumpCrouch  = 0.28, -- crouch before a jump, x H
	landCrouch  = nil,  -- crouch on landing, x H (auto 0.18 light .. 0.32 assault)
	rollSign    = 1,    -- set to -1 if the torso sways away from the planted leg
	stompSound  = "stomp",
	stompCEG    = "stomp_dust",
	footprints  = true, -- leave a print where each foot lands (bitmaps/Tracks/foot_<chassis>.png)
}
local cfg = {}

----------------------------------------------------------------------------------------------------
-- Model analysis
----------------------------------------------------------------------------------------------------
-- The leg chains are found once per unitDef by unit_script_helper.lua (GetMechLegs), which
-- scans every piece in its UnitCreated loop and stores the result in GG.lusHelper[unitDefID].gait.

local legs, pelvisPiece, torsoPiece, P = {}, nil, nil, {y = 0, z = 0}
local H, R = 30, 30           -- average hip height / leg reach
local baseSpeed = 30           -- elmos per second
local weight = 0.5             -- 0 = 20t light .. 1 = 100t assault
local enabled, initialised = false, false

-- per-unit copy of a leg from the lusHelper data, plus its runtime state
local function buildLeg(src)
	if not src then return nil end
	local leg = {}
	for k, v in pairs(src) do leg[k] = v end -- piece lists are shared read-only
	leg.sideSign = (leg.hx >= 0) and 1 or -1
	leg.boxSign = 1
	leg.x, leg.z, leg.y, leg.pitch, leg.twist, leg.g = 0, 0, 0, 0, 0, 0
	leg.swing, leg.sp, leg.sp0, leg.z0, leg.x0, leg.landZ, leg.peak = false, 0, 0, 0, 0, 0, 0
	return leg
end

-- how far above its rest height (negative: below) the hip can be with the ankle dz forward of rest
-- and the leg at its walking length
local hMid, curDuty, gBase, pelvisYs, legK, stanceC = 0, 0.6, 0, 0, 1, 0
local function HipRoom(leg, dz, dy)
	local zz = leg.dz0 + dz
	local h2 = leg.walkLen * leg.walkLen - zz * zz
	if h2 <= 0 then return leg.dy0 + (dy or 0) end
	return sqrt(h2) + leg.dy0 + (dy or 0)
end

-- crouch (positive = hip lower) a leg needs to put its ankle dz forward of rest
local function crouchNeeded(leg, dz)
	local reach = 0.96 * leg.R
	local h = reach * reach - (leg.dz0 + dz) ^ 2
	if h <= 0 then return -leg.dy0 end
	return max(0, -leg.dy0 - sqrt(h))
end

local lastT = {}
local frameDt = 1
local function SetTurn(p, axis, a, frames)
	if not p then return end
	local k = p * 4 + axis
	local prev = lastT[k] or 0
	local d = abs(a - prev)
	if d < 0.0005 then return end
	lastT[k] = a
	Turn(p, axis, a, d * 30 / (frames or frameDt))
end
local lastPelvisY = 0
local function SetPelvisY(y, frames)
	local d = abs(y - lastPelvisY)
	if d < 0.005 then return end
	lastPelvisY = y
	Move(pelvisPiece, y_axis, y, d * 30 / (frames or frameDt))
end

-- Engine axis conventions, checked once per unit by turning a hip and watching the foot move
-- (falls back to these defaults if piece positions can't be read back straight away).
local sign = {x = 1, y = 1, z = nil, xmap = 1}
-- rotate a model-space vector so its heading on the map increases by a
local function rotHeading(x, z, a)
	local c, s = cos(a), sin(a)
	return x * c + sign.xmap * z * s, -sign.xmap * x * s + z * c
end

local function Calibrate()
	local gp = Spring.GetUnitPiecePosition
	if not gp then return end
	local leg = legs[1]
	local hx, hy, hz = gp(unitID, leg.upper)
	local fx, fy, fz = gp(unitID, leg.foot)
	if not (hx and fx) then return end
	-- use the same x as the engine reports (some setups mirror model x)
	if abs(fx) > 0.5 and abs(leg.ax) > 0.5 and (fx > 0) ~= (leg.ax > 0) then
		for i = 1, 2 do local l = legs[i]; l.hx, l.ax, l.boxSign = -l.hx, -l.ax, -1 end
	end
	local dx, dy, dz = fx - hx, fy - hy, fz - hz
	local function delta(axis, a)
		Turn(leg.upper, axis, a)
		local x, y, z = gp(unitID, leg.foot)
		Turn(leg.upper, axis, 0)
		return x - fx, y - fy, z - fz
	end
	local _, _, mz = delta(x_axis, 0.3)
	local _, ez = rotYZ(dy, dz, 0.3)
	ez = ez - dz
	if abs(mz) < 0.2 * abs(ez) then return end -- piece positions don't update at once: keep defaults
	sign.x = (mz * ez > 0) and 1 or -1
	local mx2, _, mz2 = delta(y_axis, 0.3)
	local ex, ez2 = dx * cos(0.3) + dz * sin(0.3) - dx, -dx * sin(0.3) + dz * cos(0.3) - dz
	if abs(ex) + abs(ez2) > 0.2 and abs(mx2) + abs(mz2) > 0.1 then
		sign.y = (mx2 * ex + mz2 * ez2 >= 0) and 1 or -1
	end
	local mx3 = delta(z_axis, 0.2)
	if abs(mx3) > 0.02 * abs(dy) then sign.z = (mx3 > 0) and 1 or -1 end
	local wx, _, wz = spGetUnitPiecePosDir(unitID, leg.foot)
	local bx, _, bz = spGetUnitBasePosition(unitID)
	local frx, _, frz = spGetUnitDirection(unitID)
	if wx and bx and frx and abs(fx) > 0.5 then
		local side = (wx - bx) * frz - (wz - bz) * frx
		if abs(side) > 0.3 then sign.xmap = (side * fx >= 0) and 1 or -1 end
	end
	for i = 1, 2 do legs[i].sideSign = (legs[i].hx >= 0) and 1 or -1 end
end

local function Init()
	initialised = true
	local g = info and info.gait -- from unit_script_helper.lua
	if not g then
		Spring.Echo("MechGait: " .. unitDef.name .. " has no usable leg chain, walk animation disabled")
		return
	end
	pelvisPiece = g.pelvis
	torsoPiece = g.torso
	P.y, P.z = g.pelvisY, g.pelvisZ
	legs[1] = buildLeg(g.legs[1])
	legs[2] = buildLeg(g.legs[2])
	if not (legs[1] and legs[2]) then
		Spring.Echo("MechGait: " .. unitDef.name .. " has no usable leg chain, walk animation disabled")
		legs = {}
		return
	end
	legs[1].offset, legs[2].offset = 0, 0.5
	H = (-legs[1].dy0 - legs[2].dy0) / 2
	R = (legs[1].R + legs[2].R) / 2
	baseSpeed = max(10, unitDef.speed or 30)
	weight = clamp(((tonumber(unitDef.customParams and unitDef.customParams.tonnage) or 50) - 20) / 80, 0, 1)

	for k, v in pairs(DEFAULTS) do cfg[k] = v end
	cfg.cadence  = lerp(0.75, 0.55, weight)
	cfg.lift     = lerp(0.2, 0.15, weight)
	cfg.bob      = lerp(0.11, 0.14, weight)
	cfg.roll     = lerp(1.5, 3, weight)
	cfg.lean     = lerp(1.5, 0.75, weight)
	cfg.landCrouch = lerp(0.18, 0.32, weight)
	for k, v in pairs(GAIT) do cfg[k] = v end
	cfg.cadence = cfg.cadence * cfg.cadenceScale
	cfg.bob = cfg.bob * cfg.bobScale
	twistLimit = math.rad(cfg.twistMax)

	-- the length each leg walks at: between its rest pose and nearly straight
	for i = 1, 2 do
		local leg = legs[i]
		local st = cfg.stand or (leg.reverse and 0 or 0.7)
		local rest = sqrt(leg.dy0 ^ 2 + leg.dz0 ^ 2)
		leg.walkLen = min(0.97 * leg.R, rest + st * max(0, 0.97 * leg.R - rest))
		leg.flat = cfg.flat or (leg.reverse and 0.75 or 0)
		leg.reach = min(0.998 * leg.R, max(0.97 * leg.R, rest)) -- never less than the rest pose needs
	end
	hMid = min(HipRoom(legs[1], 0), HipRoom(legs[2], 0))
	-- short thighs (some bird legs) swing a long way for a small change in hip-to-foot distance:
	-- lift those feet less and don't let them sink into the stride
	legK = clamp(min(legs[1].l1 / legs[1].R, legs[2].l1 / legs[2].R) / 0.4, 0.5, 1)
	-- longest stance whose ends drop the hip no more than the given amount below mid-stance
	-- ...and whose ends don't swing the leg further than the sweep angle from straight down
	local function longest(drop, sweepScale)
		local Lmax = 0.2 * R
		for L = 0.2 * R, 1.6 * R, 0.02 * R do
			local low = min(HipRoom(legs[1], L / 2), HipRoom(legs[1], -L / 2), HipRoom(legs[2], L / 2), HipRoom(legs[2], -L / 2))
			if hMid - low > drop * H then return Lmax end
			for i = 1, 2 do
				local leg = legs[i]
				local lim = sin(math.rad(min(80, (cfg.sweep or (leg.reverse and 30 or 40)) * sweepScale))) * leg.walkLen
				if abs(leg.dz0 + L / 2) > lim or abs(leg.dz0 - L / 2) > lim then return Lmax end
			end
			Lmax = L
		end
		return Lmax
	end
	cfg.stepMaxRun = cfg.stepMax and cfg.stepMax * R * 1.25 or longest(cfg.bob * cfg.runBob, 1.25)
	cfg.stepMax = cfg.stepMax and cfg.stepMax * R or longest(cfg.bob, 1)
	curDuty = cfg.duty
	cfg.stepMin = min(cfg.stepMin * R, cfg.stepMax)
	Calibrate()
	enabled = true
end

----------------------------------------------------------------------------------------------------
-- Pose solve: pelvis offsets + ankle targets -> piece rotations
----------------------------------------------------------------------------------------------------
local pose = {pelvisY = 0, pitch = 0, roll = 0}
local twistLimit = math.rad(30)
local ikClamped = 0 -- debug counter: frames a target was out of reach

-- ankle target in model space, in the leg's own (twisted) plane, and the sideways splay it needs
local function LegTarget(leg)
	-- foot target relative to the hip
	local tx, tzr = leg.ax + leg.x - leg.hx, leg.az + leg.z - leg.hz
	local ox = leg.ax - leg.hx
	-- leg yaw: when the foot is well ahead of or behind the hip, aim the leg's plane at it (exact);
	-- near the hip that is ill-defined, so use the twist that keeps the foot's heading on the ground
	local w = clamp((abs(tzr) - 0.12 * R) / (0.2 * R), 0, 1)
	local twist = 0
	if w > 0 then
		local zl = sqrt(max(0, tx * tx + tzr * tzr - ox * ox))
		if tzr < 0 then zl = -zl end
		local psi = atan2(tx, tzr) - atan2(ox, zl)
		if psi > pi then psi = psi - TWO_PI elseif psi < -pi then psi = psi + TWO_PI end
		twist = clamp(lerp(twist, sign.y * psi, w), -twistLimit, twistLimit)
	end
	leg.twistOut = twist
	-- seen from inside the twisted leg
	local a = sign.y * twist
	local c, sn = cos(a), sin(a)
	tx, tzr = tx * c - tzr * sn, tx * sn + tzr * c
	local lateral = tx - ox -- sideways error the leg must splay out to reach
	local beta = 0
	if sign.z and cfg.abduct then beta = math.asin(clamp(lateral / -leg.dy0, -0.45, 0.45)) end
	-- splaying a leg that is already angled outward also raises or lowers its foot, so take that back out
	local ty = leg.ay + leg.y + leg.g - (ox * sin(beta) + leg.dy0 * (cos(beta) - 1))
	return ty, leg.hz + tzr, beta
end

-- how far the hip must drop for this leg to reach its current target
local function LegCrouch(leg)
	local ty, tz = LegTarget(leg)
	local dy, dz = ty - leg.hy, tz - leg.hz
	local reach = leg.reach
	local h = reach * reach - dz * dz
	if h <= 0 then return -dy end
	return -dy - sqrt(h) -- negative: the hip could rise that far
end

local function SolveLeg(leg, frames)
	local ty, tz, beta = LegTarget(leg)
	-- hip after the pelvis moved and pitched
	local hy, hz = rotYZ(leg.hy - P.y, leg.hz - P.z, pose.pitch)
	hy, hz = hy + P.y + pose.pelvisY, hz + P.z
	-- target relative to the hip, in the pelvis frame
	local ry, rz = rotYZ(ty - hy, tz - hz, -pose.pitch)
	local d = sqrt(ry * ry + rz * rz)
	local dmax, dmin = 0.999 * leg.R, abs(leg.l1 - leg.l2) + 0.01
	if d > dmax or d < dmin then
		ikClamped = ikClamped + 1
		if DEBUG_GAIT then Spring.Echo("clamp", leg.side, leg.swing, d < dmin and "short" or "long", d, dmin, dmax) end
		local nd = clamp(d, dmin, dmax)
		if d < 1e-6 then ry, rz, d = -nd, 0, nd else ry, rz = ry * nd / d, rz * nd / d d = nd end
	end
	local cosA = clamp((leg.l1 * leg.l1 + d * d - leg.l2 * leg.l2) / (2 * leg.l1 * d), -1, 1)
	local alpha = acos(cosA)
	local th = leg.reverse and alpha or -alpha
	local uy, uz = ry / d, rz / d
	local kty, ktz = rotYZ(uy * leg.l1, uz * leg.l1, th)
	local sy, sz = ry - kty, rz - ktz
	local a1 = angleYZ(leg.t0y, leg.t0z, kty, ktz)
	local a2 = angleYZ(leg.s0y, leg.s0z, sy, sz) - a1
	local a3 = leg.pitch - pose.pitch - a1 - a2
	local xs = sign.x
	SetTurn(leg.upper, x_axis, xs * a1, frames)
	SetTurn(leg.upper, y_axis, leg.twistOut, frames)
	if sign.z and cfg.abduct then SetTurn(leg.upper, z_axis, sign.z * beta, frames) end
	SetTurn(leg.lower, x_axis, xs * a2, frames)
	SetTurn(leg.foot, x_axis, xs * a3, frames)
	for i = 1, #leg.footExtras do SetTurn(leg.footExtras[i], x_axis, xs * a3, frames) end
	local p = leg.pitch
	local front = -max(0, p) * 0.9 + (leg.swing and math.rad(cfg.toeCurl) * sin(pi * clamp((leg.sp - leg.sp0) / (1 - leg.sp0), 0, 1)) or 0)
	local back = -min(0, p) * 0.9
	for i = 1, #leg.frontToes do SetTurn(leg.frontToes[i], x_axis, xs * front, frames) end
	for i = 1, #leg.backToes do SetTurn(leg.backToes[i], x_axis, xs * back, frames) end
end

local function ApplyPose(frames)
	SetPelvisY(pose.pelvisY, frames)
	SetTurn(pelvisPiece, x_axis, sign.x * pose.pitch, frames)
	SetTurn(torsoPiece, z_axis, pose.roll, frames)
	SolveLeg(legs[1], frames)
	SolveLeg(legs[2], frames)
end

----------------------------------------------------------------------------------------------------
-- Gait state
----------------------------------------------------------------------------------------------------
local walkReq, turnReq = false, false
local phase = 0
local crouch, bob, lean, roll, activity = 0, 0, 0, 0, 0
local lastFrame, lastHeading
local jump = nil -- {stage, t}
-- Riding a dropship's ramp/pad: the engine moves an attached unit with the transporter piece and
-- reports zero velocity, so the walk measures motion relative to the carrier instead.
local carried = {id = nil, x = 0, y = 0, z = 0, idle = 0}

local function CarriedVelocity(carrier, frames)
	local x, y, z = spGetUnitBasePosition(unitID)
	local tx, ty, tz = spGetUnitBasePosition(carrier)
	if not (x and tx) then return 0, 0, 0 end
	x, y, z = x - tx, y - ty, z - tz
	local vx, vy, vz = 0, 0, 0
	if carried.id == carrier then
		vx, vy, vz = (x - carried.x) / frames, (y - carried.y) / frames, (z - carried.z) / frames
		-- an instant piece reset (Move without speed) is a teleport, not a step
		if vx * vx + vy * vy + vz * vz > (3 * baseSpeed / 30) ^ 2 then vx, vy, vz = 0, 0, 0 end
	end
	carried.id, carried.x, carried.y, carried.z = carrier, x, y, z
	return vx, vy, vz
end

local function Stomp(leg)
	if PlaySound and cfg.stompSound then PlaySound(cfg.stompSound) end
	if GG.EmitSfxName and cfg.stompCEG then GG.EmitSfxName(unitID, leg.foot, cfg.stompCEG) end
end

-- leave a print where the foot lands, dz forward of its rest position (drawn by unit_script_utilities.lua)
local function Footprint(leg, dz)
	local box = leg.footBox
	if not (cfg.footprints and box and GG.SpawnFootprint) or spGetUnitTransporter(unitID) then return end
	local bx, by, bz = spGetUnitBasePosition(unitID)
	local fx, _, fz = spGetUnitDirection(unitID)
	if not (bx and fx) then return end
	local n = sqrt(fx * fx + fz * fz)
	if n < 0.1 or by > spGetGroundHeight(bx, bz) + 6 then return end -- standing on something, not on the ground
	fx, fz = fx / n, fz / n
	local left, fwd = box.x * leg.boxSign * sign.xmap, box.z + dz
	GG.SpawnFootprint(chassis, left > 0, bx + fx * fwd + fz * left, bz + fz * fwd - fx * left, fx, fz, box.length, box.width, weight)
end

local function UpdateTerrain(leg, by)
	if not cfg.terrain or jump or carried.id then leg.g = leg.g * 0.7 return end -- the ramp is not the ground
	local x, _, z = spGetUnitPiecePosDir(unitID, leg.foot)
	if not x then return end
	local lim = cfg.terrainMax * H
	local g = clamp(spGetGroundHeight(x, z) - by, -lim, lim)
	leg.g = leg.g + (g - leg.g) * 0.6
end

-- returns true while there is still something to animate
local function StepGait(frames, dt)
	local carrier = spGetUnitTransporter(unitID)
	local vx, vy, vz
	if carrier then
		vx, vy, vz = CarriedVelocity(carrier, frames)
	else
		carried.id = nil
		vx, vy, vz = spGetUnitVelocity(unitID)
		vy = 0
	end
	local fx, fy, fz = spGetUnitDirection(unitID)
	-- forward speed, elmos per frame (on a tilted ramp the slope counts too)
	local vf = (vx or 0) * (fx or 0) + (vy or 0) * (fy or 0) + (vz or 0) * (fz or 1)
	local ds = vf * frames
	local speed = abs(vf) * 30
	local heading = spGetUnitHeading(unitID) or 0
	local dh = lastHeading and (heading - lastHeading) or 0
	if dh > 32768 then dh = dh - 65536 elseif dh < -32768 then dh = dh + 65536 end
	dh = dh * COB_TO_RAD
	lastHeading = heading
	local l1, l2 = legs[1], legs[2]

	local moving = speed > 0.6
	local turning = turnReq or abs(dh) > 0.002 * frames
	local settled = (not l1.swing) and (not l2.swing) and abs(l1.z) < 0.04 * R and abs(l2.z) < 0.04 * R
	local run = clamp((speed / baseSpeed - 1) / 0.5, 0, 1)

	-- stride: lengthen steps first, then bound (both feet up between strides), only then step faster
	local dutyTarget = cfg.duty
	local strideWant = speed / cfg.cadence * cfg.stepScale
	local walkStride = cfg.stepMax / cfg.duty
	if strideWant > walkStride then -- longest walking steps: step quicker, up to the walking limit
		strideWant = max(walkStride, speed / (cfg.cadence * cfg.walkCadence) * cfg.stepScale)
	end
	if moving and strideWant > walkStride then -- beyond that: bound, longer strides with both feet up
		local u = clamp((strideWant - walkStride) / walkStride, 0, 1)
		local lim = lerp(cfg.stepMax, cfg.stepMaxRun, u)
		dutyTarget = clamp(lim / strideWant, cfg.runDuty, cfg.duty)
	end
	curDuty = curDuty + (dutyTarget - curDuty) * min(1, dt * 3)
	local duty = curDuty
	local runness = clamp((cfg.duty - duty) / max(0.01, cfg.duty - cfg.runDuty), 0, 1)
	local dphi, landZ = 0, 0
	local stepLen = 0
	stanceC = 0
	if moving then
		stepLen = clamp(duty * strideWant, cfg.stepMin, lerp(cfg.stepMax, cfg.stepMaxRun, runness))
		local sgn = (ds >= 0) and 1 or -1
		stanceC = -sgn * cfg.pushBack * R * runness
		local nominal = abs(ds) / (stepLen / duty)
		-- a planted foot must lift before it passes the back of its step (matters while accelerating)
		local need = 0
		for i = 1, 2 do
			local leg = legs[i]
			if not leg.swing then
				local phi = phase + leg.offset
				phi = phi - floor(phi)
				local remPhase = (sgn > 0) and (duty - phi) or phi
				local remDist = sgn * (leg.z - stanceC) + stepLen / 2
				need = max(need, abs(ds) * remPhase / max(remDist, 0.02 * R))
			end
		end
		dphi = sgn * min(max(nominal, need), nominal * 4 + 0.02, 0.45)
		landZ = stanceC + sgn * stepLen / 2
	elseif turning or not settled then
		ds = 0
		dphi = cfg.cadence * dt * (turning and 1 or 1.3)
	end
	local stepping = dphi ~= 0
	if not stepping and settled then phase = duty / 2 end -- next start: left foot mid-stance, right foot steps first
	activity = lerp(activity, (moving and min(1, speed / (0.5 * baseSpeed))) or (stepping and 0.35) or 0, min(1, dt * 5))

	phase = phase + dphi
	phase = phase - floor(phase)
	local lift = cfg.lift * H * legK * lerp(1, cfg.runLift, max(run, runness)) * (moving and 1 or cfg.turnLift)
	local sgnMove = (ds >= 0) and 1 or -1
	for i = 1, 2 do
		local leg = legs[i]
		local phi = phase + leg.offset
		phi = phi - floor(phi)
		local swing = stepping and phi >= duty or (leg.swing and not stepping)
		if swing ~= leg.swing then
			if swing then
				-- fraction of the swing already used up by the phase (non-zero only when starting mid-cycle)
				local sp0 = (dphi >= 0) and (phi - duty) / (1 - duty) or (1 - phi) / (1 - duty)
				sp0 = clamp(sp0 - abs(dphi) / (1 - duty), 0, 0.9)
				leg.swing, leg.sp, leg.sp0, leg.z0, leg.x0, leg.twist0, leg.peak = true, sp0, sp0, leg.z, leg.x, leg.twist, 0
				leg.y0, leg.pitch0 = leg.y, leg.pitch
			else
				leg.swing = false
				if leg.peak and leg.peak > 0.05 * R then
					Stomp(leg)
					Footprint(leg, leg.landZ - ds) -- it already moves back with the ground this frame
				end
				leg.z, leg.x, leg.y, leg.pitch, leg.peak = leg.landZ, 0, 0, 0, 0
			end
		end
		if leg.swing then
			leg.sp = leg.sp + abs(dphi) / (1 - duty)
			local q = clamp((leg.sp - leg.sp0) / (1 - leg.sp0), 0, 1)
			leg.landZ = landZ
			leg.z = lerp(leg.z0, landZ, smooth(q))
			leg.y = (leg.y0 or 0) * (1 - smooth(q)) + lift * sin(pi * q)
			leg.peak = max(leg.peak or 0, leg.y)
			local dir = moving and (ds >= 0 and 1 or -1) or 0.3
			leg.pitch = (leg.pitch0 or 0) * (1 - smooth(q)) + math.rad(cfg.footRoll) * sin(TWO_PI * q) * dir
			leg.x = lerp(leg.x0, 0, smooth(q))
			leg.twist = lerp(leg.twist0, 0, smooth(q))
		else
			-- a planted foot stays put on the ground: in the mech's frame it moves back by the distance
			-- travelled and swings round the centre by the angle the mech turned
			local X, Z = rotHeading(leg.ax + leg.x, leg.az + leg.z, -dh)
			leg.x = clamp(X - leg.ax, -0.4 * R, 0.4 * R)
			leg.z = clamp(Z - leg.az - ds, -0.75 * R, 0.75 * R)
			-- running: the heel lifts as the foot pushes off far behind the hip
			local back = moving and -(leg.z - stanceC) * sgnMove or 0
			local t = (stepLen > 0) and clamp((back - 0.1 * stepLen) / (0.4 * stepLen), 0, 1) or 0
			t = t * t * runness
			leg.y = cfg.toeOff * R * t
			leg.pitch = math.rad(cfg.footRoll) * 1.5 * t * sgnMove
			-- the foot keeps its heading on the ground: twist the leg against the turn
			leg.twist = clamp(leg.twist - dh * sign.xmap * sign.y, -twistLimit, twistLimit)
		end
	end

	-- body height. Walking vaults over a stiff planted leg: the hip is highest mid-stance and lowest
	-- as the feet swap. Running sinks into the planted leg and floats with both feet up between strides.
	local half = stepLen / 2
	local hEnd = min(HipRoom(l1, stanceC + half), HipRoom(l2, stanceC + half))
	local hLow = min(hEnd, HipRoom(l1, stanceC - half), HipRoom(l2, stanceC - half))
	local rb = clamp((0.5 - duty) / 0.12, 0, 1)
	local h
	for i = 1, 2 do
		local leg = legs[i]
		if not leg.swing then
			local phi = phase + leg.offset
			phi = phi - floor(phi)
			local runH = hEnd - cfg.bob * 0.6 * legK * H * sin(pi * clamp(phi / duty, 0, 1))
			local walkH = lerp(HipRoom(leg, leg.z, leg.y), hLow, leg.flat)
			local hh = lerp(walkH, runH, rb)
			h = h and min(h, hh) or hh
		end
	end
	if not h then -- both feet up
		local p = phase + l1.offset
		p = p - floor(p)
		if p >= 0.5 then p = p - 0.5 end
		local t = clamp((p - duty) / max(0.01, 0.5 - duty), 0, 1)
		h = hEnd + cfg.hop * H * rb * 4 * t * (1 - t)
	end
	h = h - (1 - activity) * hMid -- ease out of and back into the model's rest pose
	-- ground: the hip follows the lower foot's ground, smoothed so slopes don't make it limp
	local _, by = spGetUnitBasePosition(unitID)
	if by then
		UpdateTerrain(l1, by)
		UpdateTerrain(l2, by)
	end
	gBase = gBase + (min(l1.g, l2.g) - gBase) * min(1, dt / max(0.05, cfg.terrainLag))
	local groundY = min(gBase, 0.1 * H)
	local y = h + groundY
	pelvisYs = pelvisYs + (y - pelvisYs) * min(1, 0.6 * frames)
	y = pelvisYs
	-- never stretch a planted leg past its reach
	for i = 1, 2 do
		local leg = legs[i]
		if not leg.swing then y = min(y, -LegCrouch(leg)) end
	end
	crouch = -(y - groundY) -- hip drop from standing height on this ground
	lean = lerp(lean, math.rad(cfg.lean) * (moving and min(1, speed / baseSpeed) * (vf >= 0 and 1 or -0.5) or 0), min(1, dt * 4))
	-- positive while the left foot is planted; tilt the torso's top toward that side
	roll = math.rad(cfg.roll) * activity * sin(TWO_PI * phase) * l1.sideSign * -(sign.z or 1) * cfg.rollSign

	pose.pelvisY = y
	pose.pitch = lean
	pose.roll = roll
	ApplyPose(frames)

	-- carried with a walk ordered (cargo about to go down the ramp): wait up to 1.5 s for the pad to move
	if carrier and walkReq then
		carried.idle = moving and 0 or carried.idle + frames
	end
	local busy = moving or turning or turnReq or not settled
		or (carrier and walkReq and carried.idle < 45)
		or abs(crouch) > 0.01 * H or abs(lean) > 0.002 or activity > 0.02 or abs(l1.x) + abs(l2.x) > 0.02
		or abs(l1.g - (l1.gPrev or 0)) + abs(l2.g - (l2.gPrev or 0)) > 0.02 * frames
	l1.gPrev, l2.gPrev = l1.g, l2.g
	return busy
end

----------------------------------------------------------------------------------------------------
-- Jumps: a few target poses eased toward each frame
----------------------------------------------------------------------------------------------------
local jp = {drop = 0, fy = 0, fz = 0, pitch = 0}
local function StepJump(frames, dt)
	-- the landing has to be over when the mech may walk again (landingPause, set by Mech.lua's StopJump)
	local landFrames = clamp(landingPause or 25, 8, 25)
	jump.t = jump.t + frames
	local s, t = jump.stage, jump.t
	local tgt, k
	if s == "crouch" then
		tgt, k = {drop = cfg.jumpCrouch * H, fy = 0, fz = 0, pitch = 0}, 0.35
	elseif s == "launch" then
		if t > 4 then jump.stage, jump.t = "air", 0 end
		tgt, k = {drop = -0.02 * H, fy = 0, fz = -0.05 * R, pitch = 0.25}, 0.55
	elseif s == "air" then
		tgt, k = {drop = 0, fy = 0.2 * H, fz = -0.12 * R, pitch = 0.3}, 0.12
	elseif s == "brace" then
		tgt, k = {drop = 0.04 * H, fy = 0, fz = 0.1 * R, pitch = -0.15}, 0.08
	elseif s == "land" then
		if t <= 4 then
			tgt, k = {drop = cfg.landCrouch * H, fy = 0, fz = jp.fz, pitch = 0}, 0.6
		else
			tgt, k = {drop = 0, fy = 0, fz = jp.fz, pitch = 0}, 1 - 0.1 ^ (1 / (landFrames - 4))
		end
	end
	local kk = 1 - (1 - k) ^ frames
	for key, v in pairs(tgt) do jp[key] = jp[key] + (v - jp[key]) * kk end
	for i = 1, 2 do
		local leg = legs[i]
		leg.z = jp.fz + (i == 1 and 0.03 or -0.03) * R * (s == "air" and 1 or 0)
		leg.y, leg.pitch, leg.swing, leg.x = jp.fy, jp.pitch, false, leg.x * 0.8
		leg.g = 0
		local need = crouchNeeded(leg, leg.z) - leg.y
		if need > jp.drop then jp.drop = need end
	end
	pose.pelvisY = -jp.drop
	pose.pitch = lean * 0.5
	pose.roll = 0
	ApplyPose(frames)
	if s == "land" and t > landFrames then
		jump = nil
		crouch = jp.drop
		pelvisYs = -jp.drop
		phase = 0.3 -- left foot mid-stance, right about to step
		lastHeading = spGetUnitHeading(unitID)
	end
	return true
end

----------------------------------------------------------------------------------------------------
-- Driver: one animation thread per unit, started on demand, ends when the mech is at rest.
----------------------------------------------------------------------------------------------------
local looping = false
local alive = true -- false once a live reload has replaced this copy of the code

local function RestPose()
	for k in pairs(lastT) do
		local p, axis = floor(k / 4), k % 4
		SetTurn(p, axis, 0, 8)
	end
	SetPelvisY(0, 8)
end

local function Loop()
	-- a loop that hasn't ticked for a while is dead: the engine drops a sleeping thread when a gadget
	-- error makes unit_script.lua miss the frame it was due to wake on, so don't wait for it forever
	if (looping and spGetGameFrame() - lastFrame < 8) or not alive then return end
	if not initialised then Init() end
	if not enabled then return end
	looping = true
	if not jump and not legs[1].swing and not legs[2].swing and abs(legs[1].z) + abs(legs[2].z) < 0.08 * R then
		phase = cfg.duty / 2 -- start: left foot mid-stance, right foot takes the first step
	end
	lastFrame = spGetGameFrame()
	lastHeading = spGetUnitHeading(unitID)
	while true do
		Sleep(33)
		if not alive then looping = false return end
		local f = spGetGameFrame()
		local frames = clamp(f - lastFrame, 1, 4)
		lastFrame = f
		frameDt = frames
		local ok, busy = pcall(jump and StepJump or StepGait, frames, frames / 30)
		if not ok then
			Spring.Echo("MechGait error on " .. unitDef.name .. ": " .. tostring(busy))
			enabled = false
			busy = false
		end
		if not busy then break end
	end
	if jump or abs(legs[1].g) + abs(legs[2].g) < 0.05 then
		RestPose()
		crouch, lean, activity, pelvisYs, gBase = 0, 0, 0, 0, 0
	end -- on uneven ground the feet stay where the ground put them
	looping = false
end

-- Entry points called by Mech.lua (always through StartThread)
function anim_Walk()
	walkReq = true
	carried.idle = 0
	Loop()
end

function anim_Turn(clockwise)
	turnReq = true
	Loop()
end

function anim_Reset()
	walkReq, turnReq = false, false
	Loop()
end

local function StartJumpStage(stage)
	if not alive then return end
	if not initialised then Init() end
	if not enabled then return end
	if not jump then jp.drop, jp.fy, jp.fz, jp.pitch = crouch, 0, 0, 0 end
	jump = {stage = stage, t = 0}
	if stage == "land" then -- both feet hit the ground
		for i = 1, 2 do Footprint(legs[i], jp.fz) end
	end
	Loop()
end

function anim_PreJump() StartJumpStage("crouch") end
function anim_StartJump() StartJumpStage("launch") end
function anim_HalfJump() StartJumpStage("brace") end
function anim_StopJump() StartJumpStage("land") end

-- debug/inspection
function GaitDebug()
	if not initialised then Init() end
	return {enabled = enabled, legs = legs, H = H, R = R, cfg = cfg, clamped = ikClamped, phase = phase, duty = curDuty, pelvisY = pose.pelvisY, hMid = hMid}
end

-- Live reload (LuaRules/Gadgets/dev_gaitReload.lua, "/luarules gaitreload"): stop this copy's
-- animation thread and put the legs back in the rest pose so the freshly loaded code starts clean.
function GaitShutdown()
	alive = false
	for k in pairs(lastT) do
		Turn(floor(k / 4), k % 4, 0)
	end
	lastT = {}
	if pelvisPiece then
		Move(pelvisPiece, y_axis, 0)
		lastPelvisY = 0
	end
end

-- Death (scripts/Anims/MechWreckPose.lua): stop walking where the legs are, without snapping back to
-- the rest pose, and hand over what the fall animation needs.
function GaitDeathKit()
	if not initialised then Init() end
	alive = false -- the walk loop exits at its next frame
	if not enabled then return nil end
	jump = nil
	return {
		legs = legs, sign = sign, pose = pose, P = P, H = H, R = R, weight = weight, cfg = cfg,
		pelvis = pelvisPiece, torso = torsoPiece,
		ApplyPose = ApplyPose, SetTurn = SetTurn,
		Stomp = Stomp,
	}
end
