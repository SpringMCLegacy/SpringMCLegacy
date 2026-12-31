-- The bay: two ramps, each carrying a support rig that slides up and down on its posts. Under the beam of
-- each rig hang a torch and a hand on carriages; each ramp has a small tool arm for the legs.
-- With a Mech inside, the rigs settle at the height it calls for and work their way up and down it, while
-- the arms pick spots on its hull (info.hullBoxes, from unit_script_helper.lua) and reach for them.

-- Tuning
local RIG_TOP = 22			-- how far the rigs slide up, also where they wait for the next Mech
local RIG_STEP = 9			-- height between two stops, in elmos
local RIG_SPEED = 11		-- elmos a second, on average
local ARM_SPEED = 90		-- degrees a second, on average
local STOP_TIME = 8		-- seconds of work between two moves of the rigs; every arm keeps going from spot to spot
local BEAM_CLEARANCE = 1	-- room between the beams and the shoulders of a wide Mech
local SPOT_DEPTH = -0.5		-- how far out of the box round a piece its spots are; the boxes are a little bigger than the hull
local TORCH_HEAT = "weld"	-- LuaRules/Configs/fx_explosion_fxs.lua: spark shower, glow and light of a torch

-- Constants
local BAY_RESTORE = 5000 -- 5 seconds
local LINGER = 3 * 30 -- frames a Mech stays when there is nothing left to do for it (checked once a second, so 4 s at most, and never over 5)
local SIG_EXIT = 1
local SIG_ANIM = 2
local RAMP_OUT = 10 -- how far each half of the bay slides out as it opens
local STEP = 2 -- frames between two steps of a movement

-- Variables
local deployed = false
local bayReady = false
local closing = false -- folding up or folded up, because of a hit
local hitAgain = false -- since then
local armsOut = false -- the arms have been at work since they were last folded
local rad, abs, max, min = math.rad, math.abs, math.max, math.min
local sin, cos, sqrt, random = math.sin, math.cos, math.sqrt, math.random
local atan2, acos, pi = math.atan2, math.acos, math.pi

local passengerDefID
local passengerInfo
local passengerEnv

local repaired = false
local resupplied = false
local restored = false
local occupied = false
local modWork = false -- a module was just fitted or taken off,
local fitting = false -- and the arms are at work on it

---------------------------------------------------------------------
-- Joints
---------------------------------------------------------------------
-- A joint remembers where it is, so a movement can be broken off at any time and the next one goes on from there
local function Joint(pieceName, axis, slides)
	return {piece = piece(pieceName), axis = axis, slides = slides, at = 0}
end

local function SetJoint(joint, value, frames)
	local speed = abs(value - joint.at) * 30 / frames
	if speed < 0.0001 then return end
	joint.at = value
	if joint.slides then
		Move(joint.piece, joint.axis, value, speed)
	else
		Turn(joint.piece, joint.axis, value, speed)
	end
end

-- Moves joints to their goals together, starting and stopping gently. goals: {joint, value, joint, value, ...}
-- eachStep: called after every step
local function Glide(goals, seconds, eachStep)
	local from = {}
	for i = 1, #goals, 2 do from[i] = goals[i].at end
	local steps = max(1, math.floor(seconds * 30 / STEP + 0.5))
	for s = 1, steps do
		local t = s / steps
		t = t * t * (3 - 2 * t)
		for i = 1, #goals, 2 do
			SetJoint(goals[i], from[i] + (goals[i + 1] - from[i]) * t, STEP)
		end
		Sleep(STEP * 33)
		if eachStep then eachStep(s) end
	end
end

local ramps, folds, rigs = {}, {}, {}
for i, side in ipairs({"r", "l"}) do
	ramps[i] = Joint("ramp" .. side, x_axis, true)
	folds[i] = Joint("ramp" .. side .. "foldfront", x_axis)
	folds[i + 2] = Joint("ramp" .. side .. "foldrear", x_axis)
	rigs[i] = Joint("support" .. side .. "upper", y_axis, true)
end

local function RigHeight() return rigs[1].at end

---------------------------------------------------------------------
-- Arms: where their joints have to go to put the tip somewhere
---------------------------------------------------------------------
-- Positions are in the space of the model, as it is with the bay open; side is 1 for +x, -1 for -x.
-- A pose is a list of values for arm.joints, in their order.
local arms = {}

-- An arm under the beam. pose: carriage along the beam, turn of the carriage, shoulder, elbow, telescope,
-- fingers (closed 1, open -1), wrist
local function BeamArm(name, side, z, forearm, isTorch)
	local arm = {
		side = side, x = side * 21.95, y = 48.7, z = z, upper = 17.45, forearm = forearm, torch = isTorch, beam = true,
		-- front and rear arm keep to their own half of the beam
		zMin = z > 0 and 2.5 or -17, zMax = z > 0 and 17 or -2.5,
		joints = {
			Joint(name .. "attach", z_axis, true), Joint(name .. "attach", y_axis), Joint(name .. "upper", z_axis),
			Joint(name .. "lower", z_axis), Joint(name .. "mid", y_axis, true),
		},
	}
	if isTorch then
		arm.spark = piece(name .. "spark")
	else
		arm.fingers = {Joint(name .. "fingers1", z_axis, true), Joint(name .. "fingers2", z_axis, true)}
		arm.wrist = Joint(name .. "joint", y_axis)
	end
	arm.packed = {0, 0, 0, 0, 0}
	-- folded up under the beam, elbow out, so nothing hangs in the way of a Mech coming in
	arm.folded = {0, 0, side * rad(72), -side * rad(148), 0}
	arms[#arms + 1] = arm
end

-- In the plane of the arm: a and b are the angles of the shoulder (inward) and the elbow (further inward)
local function BeamArmPoints(arm, pose, rig)
	local sx, sy, sz = arm.x, arm.y + rig, arm.z + pose[1]
	local a, b = -arm.side * pose[3], -arm.side * pose[4]
	local hx, hz = -arm.side * cos(pose[2]), arm.side * sin(pose[2])
	local upper = arm.upper - pose[5]
	local ex, ey, ez = sx + hx * sin(a) * upper, sy - cos(a) * upper, sz + hz * sin(a) * upper
	return sx, sy, sz, ex, ey, ez,
		ex + hx * sin(a + b) * arm.forearm, ey - cos(a + b) * arm.forearm, ez + hz * sin(a + b) * arm.forearm
end

local function BeamArmReach(arm, x, y, z, rig, carriage)
	carriage = min(max(carriage, arm.zMin), arm.zMax)
	local dx, dy, dz = x - arm.x, y - arm.y - rig, z - carriage
	local inward = -arm.side * dx
	if inward < 0.5 then return end
	local turn = atan2(arm.side * dz, inward)
	if abs(turn) > rad(80) then return end
	local across = sqrt(dx * dx + dz * dz)
	local reach2 = across * across + dy * dy
	for telescope = 0, 6, 3 do -- pulls itself in when the spot is close
		local u, f = arm.upper - telescope, arm.forearm
		local c = (reach2 - u * u - f * f) / (2 * u * f)
		if c < 0.985 and c > -0.8 then
			local b = acos(c)
			local a = atan2(across, -dy) - atan2(f * sin(b), u + f * cos(b))
			if a > rad(-86) and a < rad(40) then
				return {carriage - arm.z, turn, -arm.side * a, -arm.side * b, telescope}
			end
		end
	end
end

-- A tool arm on a ramp. It lies in a slot in the ramp's outer side; once out of there its mast stands beside the ramp,
-- where it only slides along it, between the struts of the posts, and leans along it. The mast never turns:
-- the arm on top of it swivels to reach over the ramp from outside.
-- pose: slide along the ramp, mast up, swivel on top of the mast, bend of the arm
local TOOL_OUT = 5.3 -- clear of the side of the ramp
local TOOL_ASIDE = 1.3 -- the arm sits this far beside the mast's foot
local function RampArm(name, side, z, forearm)
	local arm = {
		side = side, x = side * (17.3 + RAMP_OUT + TOOL_OUT + TOOL_ASIDE), y = 1, z = z, upper = 17.5, forearm = forearm, torch = true,
		zMin = -17, zMax = 17,
		lean = pi / 2, way = 1, -- mast angle, and which way along the ramp it stands from its work; FindSpot varies them
		out = Joint(name .. "upper", x_axis, true),
		joints = {
			Joint(name .. "upper", z_axis, true), Joint(name .. "upper", x_axis), Joint(name .. "mid", z_axis),
			Joint(name .. "lower", x_axis),
		},
		spark = piece(name .. "spark"),
		fingers = {Joint(name .. "finger1", y_axis), Joint(name .. "finger2", y_axis)},
	}
	arm.packed = {0, 0, 0, 0}
	arm.folded = {0, side * rad(90), 0, -side * rad(90)} -- standing, along the ramp
	arms[#arms + 1] = arm
end

local function RampArmPoints(arm, pose)
	local side = arm.side
	local z = arm.z + pose[1]
	local sm, cm = sin(pose[2]), cos(pose[2])
	local ey, ez = arm.y + side * sm * arm.upper, z - side * cm * arm.upper
	-- the arm, as seen from the mast
	local across = side * sin(pose[4])
	local vx, vy, vz = -across * sin(pose[3]), across * cos(pose[3]), -side * cos(pose[4])
	local f = arm.forearm
	return arm.x, arm.y, z, arm.x, ey, ez, arm.x + f * vx, ey + f * (vy * cm - vz * sm), ez + f * (vy * sm + vz * cm)
end

-- Also returns how far short of the spot the arm falls: it can't reach the legs of a narrow Mech, so it only points there
local function RampArmReach(arm, x, y, z)
	local side = arm.side
	local mast = side * arm.lean
	local sm, cm = sin(mast), cos(mast)
	local f = arm.forearm
	local dx, dy = x - arm.x, y - arm.y - side * sm * arm.upper
	if -side * dx < 6 then return end
	local short = 0
	local dz = f * f - dx * dx - dy * dy
	if dz >= 0 then
		dz = arm.way * sqrt(dz)
	else
		local way = sqrt(dx * dx + dy * dy)
		short = way - f
		dx, dy, dz = dx * f / way, dy * f / way, 0
	end
	local slide = z - dz + side * cm * arm.upper
	if slide < arm.zMin or slide > arm.zMax then return end
	local vy, vz = dy * cm + dz * sm, dz * cm - dy * sm
	local bend = acos(min(max(-side * vz / f, -1), 1))
	if bend < rad(15) or bend > rad(140) then return end
	return {slide - arm.z, mast, atan2(dx, -vy), -side * bend}, short
end

BeamArm("supportrtorch", 1, -10.1, 20, true)
BeamArm("supportrhand", 1, 11, 18, false)
BeamArm("supportltorch", -1, 11, 20, true)
BeamArm("supportlhand", -1, -10.1, 18, false)
RampArm("ramprtool", 1, 16.3, 16)
RampArm("rampltool", -1, -17.5, 15)

---------------------------------------------------------------------
-- The Mech in the bay
---------------------------------------------------------------------
local hull = {}			-- boxes round the pieces of the Mech, in the space of the bay
local rigLow, rigHigh = 0, RIG_TOP
local NO_HULL = {{x1 = -10, y1 = 4, z1 = -8, x2 = 10, y2 = 30, z2 = 8}} -- for anything without boxes of its own

local function MeasurePassenger(passengerID)
	hull = {}
	local top, shoulders = 0, 0
	for i, box in ipairs(passengerInfo.hullBoxes or NO_HULL) do
		-- a passenger stands on the base piece
		local b = {
			x = (box.x1 + box.x2) / 2, y = (box.y1 + box.y2) / 2 + 1, z = (box.z1 + box.z2) / 2 - 0.6, -- middle
			hx = (box.x2 - box.x1) / 2, hy = (box.y2 - box.y1) / 2, hz = (box.z2 - box.z1) / 2, -- half its size
			limb = box.limb,
		}
		hull[i] = b
		top = max(top, b.y + b.hy)
		if abs(b.x) + b.hx > 16 then shoulders = max(shoulders, b.y + b.hy) end -- under a beam
	end
	rigLow = min(max(shoulders - 47 + BEAM_CLEARANCE, 0), RIG_TOP)
	rigHigh = min(max(top - 34, rigLow), RIG_TOP)
end

-- The pieces fill their boxes like a cushion, not up into the corners
local function InHull(x, y, z, margin)
	for i = 1, #hull do
		local b = hull[i]
		local u = (x - b.x) / (b.hx + margin)
		if u > -1 and u < 1 then
			local v = (y - b.y) / (b.hy + margin)
			local w = (z - b.z) / (b.hz + margin)
			u, v, w = u * u, v * v, w * w
			if u * u + v * v + w * w < 1 then return true end
		end
	end
	return false
end

local function LineHitsHull(x1, y1, z1, x2, y2, z2, last)
	for i = 0, 5 do
		local t = i / 5 * last
		if InHull(x1 + (x2 - x1) * t, y1 + (y2 - y1) * t, z1 + (z2 - z1) * t, 0.8) then return true end
	end
	return false
end

-- last: how much of the forearm to look at; its tip may touch
-- wedged: the hull reaches up round the arm's mount, so only the forearm can stay clear of it
local function PoseHitsHull(arm, pose, rig, last, wedged)
	local x1, y1, z1, x2, y2, z2, x3, y3, z3 = (arm.beam and BeamArmPoints or RampArmPoints)(arm, pose, rig)
	return LineHitsHull(x2, y2, z2, x3, y3, z3, last) or not wedged and LineHitsHull(x1, y1, z1, x2, y2, z2, 1)
end

-- where an arm waits while this Mech is in: folded away, but turned aside or folded tighter if the Mech is in the way
local function FindRest(arm)
	arm.rest = arm.folded
	if not arm.beam then return end
	for _, bend in ipairs{148, 158, 168} do
		for _, slide in ipairs{0, 5, 10} do
			for _, turn in ipairs{0, 25, -25, 50, -50} do
				local pose = {(arm.z > 0 and 1 or -1) * slide, rad(turn), arm.side * rad(72), -arm.side * rad(bend), 0}
				if not PoseHitsHull(arm, pose, rigHigh, 1) then
					arm.rest = pose
					return
				end
			end
		end
	end
end

local function PathHitsHull(arm, from, to, rig)
	local pose = {}
	for i = 1, 4 do
		for j = 1, #to do pose[j] = from[j] + (to[j] - from[j]) * i / 5 end
		if PoseHitsHull(arm, pose, rig, 1) then return true end
	end
	return false
end

local function PoseNow(arm)
	local pose = {}
	for i, joint in ipairs(arm.joints) do pose[i] = joint.at end
	return pose
end

local function PoseGoals(arm, pose)
	local goals = {}
	local slowest = 0
	for i, joint in ipairs(arm.joints) do
		goals[#goals + 1] = joint
		goals[#goals + 1] = pose[i]
		local way = abs(pose[i] - joint.at)
		slowest = max(slowest, joint.slides and way / RIG_SPEED or way / rad(ARM_SPEED))
	end
	return goals, max(slowest, 0.3)
end

local function Reach(arm, x, y, z, rig, carriage)
	if arm.beam then return BeamArmReach(arm, x, y, z, rig, carriage) end
	return RampArmReach(arm, x, y, z)
end

-- Looks for a spot on the hull that the arm can get at from outside with the rig at this height.
-- Returns the pose just off the spot, and the poses along a short seam across it.
-- If there is none it settles for getting as near to the hull as it can: an arm at rest looks idle.
local function FindSpot(arm, rig, passengerID)
	local side = arm.side
	local front = arm.z > 0 and 1 or -1
	local nearest, near, nearWedged = nil, 100, false
	for try = 1, 200 do
		local wedged = try > 140 and arm.beam
		if wedged and nearest and not nearWedged then break end
		local b = hull[random(#hull)]
		-- damaged limbs first
		local health = b.limb and Spring.GetUnitRulesParam(passengerID, "limb_hp_" .. b.limb)
		if (health and health < 100) or try > 20 or random() < 0.5 then
			-- a point on the box, -1 to 1 along each side, on the half of the Mech that the arm looks after
			local u, v, w = random() * 1.3 - 0.65, random() * 1.3 - 0.65, front * (random() * 1.2 - 0.4)
			local nx, ny, nz, sx, sy, sz = 0, 0, 0, 0, 0, 0 -- away from the hull, and along the seam
			local face = random()
			if face < 0.5 then
				u, nx = side * (1 - v ^ 4 - w ^ 4) ^ 0.25, side
				sz, sy = 1, random() - 0.5
			elseif face < 0.9 or not arm.beam then
				w, nz = front * (1 - u ^ 4 - v ^ 4) ^ 0.25, front
				sx, sy = 1, random() - 0.5
			else
				v, ny = (1 - u ^ 4 - w ^ 4) ^ 0.25, 1
				sx = 1
			end
			local x, y, z = b.x + u * b.hx + nx * SPOT_DEPTH, b.y + v * b.hy + ny * SPOT_DEPTH, b.z + w * b.hz + nz * SPOT_DEPTH
			if y > 5 and side * x > -3 and (not arm.beam or front * z > -4) and not InHull(x + nx, y + ny, z + nz, 0) then
				-- the carriage goes over the spot, or stands off to its side
				local carriage = z + nz * 5 + front * random() * 5
				if random() < 0.5 then carriage = arm.beam and front * 17 or z + random(-12, 12) end
				if not arm.beam then arm.lean, arm.way = rad(random(70, 110)), random() < 0.5 and 1 or -1 end
				local at, short = Reach(arm, x, y, z, rig, carriage)
				local off = at and Reach(arm, x + nx * 6, y + ny * 6, z + nz * 6, rig, carriage)
				if short and short > 0 then
					if y > 36 or short > 1 + try * 0.1 then -- the nearest spots first
						at, off = nil, nil
					else -- swing in from the side
						off = {at[1], at[2], at[3] + side * rad(20), at[4]}
					end
				end
				if off and not PoseHitsHull(arm, at, rig, 0.88, wedged) and not PoseHitsHull(arm, off, rig, 1, wedged) then
					local seam = {at}
					for i = -1, 1, 2 do
						local pose = Reach(arm, x + sx * i * 2, y + sy * i * 2, z + sz * i * 2, rig, carriage)
						if pose and not PoseHitsHull(arm, pose, rig, 0.88, wedged) then seam[#seam + 1] = pose end
					end
					return off, seam
				end
				local gap = 1 + random() * 11
				if try > 30 and gap < near then
					local pose = Reach(arm, x + nx * gap, y + ny * gap, z + nz * gap, rig, carriage)
					if pose and not PoseHitsHull(arm, pose, rig, 1, wedged) then nearest, near, nearWedged = pose, gap, wedged end
				end
			end
		end
	end
	if nearest then return nearest, {nearest, far = near > 5} end
	if arm.beam then -- boxed in: work at whatever is right in front of it
		local pose
		for try = 1, 40 do
			local out = random(15, 60)
			pose = {front * random(0, 6), rad(random(-30, 30)), side * rad(out), -side * rad(out + random(35, 75)), 0}
			if not PoseHitsHull(arm, pose, rig, 1, try > 25) then break end
			pose = nil
		end
		if not pose then return end
		local seam = {pose, {pose[1] + 1.5, pose[2], pose[3], pose[4], 0}}
		return {pose[1], pose[2], pose[3] + side * rad(12), pose[4], 0}, seam
	end
end

---------------------------------------------------------------------
-- Work
---------------------------------------------------------------------
local busyArms = 0
local armsDue = 0 -- how many have put in their time at this height

local function Working()
	return modWork or fitting or not (repaired and restored and resupplied)
end

local function GoTo(arm, pose, rig)
	if PathHitsHull(arm, PoseNow(arm), pose, rig) then
		Glide(PoseGoals(arm, arm.rest))
		if not Working() then return end
	end
	Glide(PoseGoals(arm, pose))
end

local function Sparks(arm)
	return function(step)
		if step % 2 == 0 then
			local x, y, z = Spring.GetUnitPiecePosDir(unitID, arm.spark)
			GG.ExplosionFX(TORCH_HEAT, x, y, z)
			if step % 6 == 0 then GG.EmitSfxName(unitID, arm.spark, "sparks") end -- embers
		end
	end
end

local function Weld(arm, seam)
	if arm.beam then PlaySound("MechbayWelding") end
	local sparks = not seam.far and Sparks(arm) or nil
	Glide({}, 0.5, sparks)
	for i = 2, #seam do
		if not Working() then return end
		local goals = PoseGoals(arm, seam[i])
		Glide(goals, 0.7, sparks)
	end
	if random() < 0.5 then Glide(PoseGoals(arm, seam[1]), 0.6, sparks) end
end

-- the hands grab something and work it loose, or fast
local function Wrench(arm, seam)
	Glide({arm.fingers[1], 0.9, arm.fingers[2], -0.9}, 0.3)
	for i = 1, random(2, 3) do
		if not Working() then break end
		Glide({arm.wrist, rad(random(35, 80))}, 0.45)
		Glide({arm.wrist, rad(-random(5, 40))}, 0.3)
	end
	Glide({arm.fingers[1], -0.6, arm.fingers[2], 0.6, arm.wrist, 0}, 0.3)
end

local function WorkArm(arm, passengerID, rig, seconds)
	Sleep(random(1, 10) * 33) -- not all in step
	local stopAt = Spring.GetGameFrame() + seconds * 30
	local due = false
	local off, seam
	-- those who are done early go on at the same spot until the last one is, then all fold away together
	while Working() and armsDue < #arms do
		if not due or not off then off, seam = FindSpot(arm, rig, passengerID) end
		if off then
			if not arm.torch then Glide({arm.fingers[1], -0.6, arm.fingers[2], 0.6}, 0.2) end
			GoTo(arm, off, rig)
			if not Working() then break end
			Glide(PoseGoals(arm, seam[1]))
			if arm.torch then Weld(arm, seam) else Wrench(arm, seam) end
			Glide(PoseGoals(arm, off))
		else
			Sleep(200)
		end
		if not due and Spring.GetGameFrame() >= stopAt then
			due = true
			armsDue = armsDue + 1
		end
	end
	Glide(PoseGoals(arm, arm.rest))
	busyArms = busyArms - 1
end

local function MoveRigs(height)
	local way = abs(height - RigHeight())
	if way < 0.5 then return end
	PlaySound("Hydraulic")
	Glide({rigs[1], height, rigs[2], height}, max(way / RIG_SPEED, 0.6))
end

-- every arm out of the way; pose: "folded" with the bay open, "packed" as in the crate
local function StowArms(pose, seconds)
	local goals = {}
	local slowest = seconds or 0
	for _, arm in ipairs(arms) do
		local armGoals, time = PoseGoals(arm, arm[pose])
		for i = 1, #armGoals do goals[#goals + 1] = armGoals[i] end
		slowest = max(slowest, time)
		if arm.fingers then
			local open = (pose ~= "packed" and not arm.beam) and rad(35) or 0
			goals[#goals + 1], goals[#goals + 2] = arm.fingers[1], -open
			goals[#goals + 1], goals[#goals + 2] = arm.fingers[2], open
		end
		if arm.wrist then goals[#goals + 1], goals[#goals + 2] = arm.wrist, 0 end
	end
	Glide(goals, slowest)
	if pose == "folded" then armsOut = false end
end

local function SlideTools(out, seconds)
	local goals = {}
	for _, arm in ipairs(arms) do
		if arm.out then goals[#goals + 1], goals[#goals + 2] = arm.out, out and arm.side * TOOL_OUT or 0 end
	end
	Glide(goals, seconds)
end

-- as in the crate
local function PackArms()
	if armsOut then StowArms("folded") end -- else straight down, also from halfway through opening
	StowArms("packed", 1)
	SlideTools(false, 0.6)
end

local function StandBy(pose)
	StartThread(MoveRigs, RIG_TOP)
	StowArms(pose)
	while RigHeight() < RIG_TOP - 0.01 do Sleep(66) end
end

function MechBayRepair(passengerID)
	SetSignalMask(SIG_ANIM)
	armsOut = true
	MeasurePassenger(passengerID)
	for _, arm in ipairs(arms) do FindRest(arm) end
	StowArms("rest")
	local stops = math.ceil((rigHigh - rigLow) / RIG_STEP)
	local stop, way = stops, -1
	while true do
		repeat
			PlaySound("MechbayWorking")
			fitting, modWork = modWork, false
			local rig = stops > 0 and rigLow + (rigHigh - rigLow) * stop / stops or rigHigh
			StartThread(MoveRigs, rig) -- the arms unfold meanwhile
			busyArms, armsDue = #arms, 0
			-- no need to fold the arms away so often if the rigs stay where they are
			local seconds = (stops == 0 and not fitting) and STOP_TIME * 2 or STOP_TIME
			for _, arm in ipairs(arms) do StartThread(WorkArm, arm, passengerID, rig, seconds) end
			while busyArms > 0 do Sleep(100) end
			fitting = false
			-- down the Mech and up again
			if stop + way < 0 or stop + way > stops then way = -way end
			stop = min(max(stop + way, 0), stops)
			if not Spring.GetUnitIsTransporting(unitID)[1] then return script.TransportDrop() end -- it died in here
		until not Working()
		StandBy("rest")
		while not Working() do
			Sleep(300)
			if not Spring.GetUnitIsTransporting(unitID)[1] then return script.TransportDrop() end
		end
	end
end

local function Rest()
	SetSignalMask(SIG_ANIM)
	StandBy("folded")
end

-- unit_perks.lua calls this when a module is fitted or removed
function MechBayFitModule()
	modWork = true
end

---------------------------------------------------------------------
-- Opening and closing
---------------------------------------------------------------------
function Deploy()
	deployed = true
	SetSignalMask(BAY_RESTORE) -- a hit from now on closes the bay again
	MechBayOpen()
end

function MechBayOpen()
	PlaySound("Hydraulic")
	Glide({ramps[1], RAMP_OUT, ramps[2], -RAMP_OUT}, 1.2)
	StartThread(MoveRigs, RIG_TOP)
	SlideTools(true, 0.6)
	StowArms("folded", 2)
	Glide({folds[1], rad(179), folds[2], rad(179), folds[3], rad(-179), folds[4], rad(-179)}, 2.4)
	PlaySound("Thunk")
	bayReady = true
	Spring.UnitScript.SetUnitValue(COB.ACTIVATION, 1)
end

function MechBayClose()
	script.TransportDrop()
	bayReady = false
	Signal(SIG_ANIM)
	Signal(BAY_RESTORE)
	SetSignalMask(BAY_RESTORE)
	StartThread(PackArms)
	Glide({folds[1], 0, folds[2], 0, folds[3], 0, folds[4], 0}, 2)
	MoveRigs(0)
	Glide({ramps[1], 0, ramps[2], 0}, 1.2)
	repeat -- stay shut for as long as the hits keep coming
		hitAgain = false
		Sleep(BAY_RESTORE)
	until not hitAgain
	closing = false
	MechBayOpen()
end

function script.HitByWeapon()
	hitAgain = true
	if deployed and not closing then -- not while still in its crate
		closing = true
		StartThread(MechBayClose)
	end
end

-- Localisations
local GetUnitDefID	= Spring.GetUnitDefID
local GetUnitHealth	= Spring.GetUnitHealth
local SetUnitHealth	= Spring.SetUnitHealth
-- Constants
local REPAIR_RATE = 0.05
local LIMB_REPAIR_RATE = REPAIR_RATE

autoGetOut = true -- off while the player has the Modify Mech window open (outpost_mechBay.lua)

-- One round a second, until there is nothing left to do and the Mech has to leave. The rounds go on while the player
-- modifies the Mech, so whatever a module adds is filled up too
local function Service(passengerID)
	SetSignalMask(SIG_EXIT)
	local idleSince
	while true do
		local curHP, maxHP = GetUnitHealth(passengerID)
		if not curHP then return script.TransportDrop() end -- it died in here
		repaired = curHP >= maxHP
		if not repaired then SetUnitHealth(passengerID, min(curHP + maxHP * REPAIR_RATE, maxHP)) end
		restored = true
		if passengerEnv and passengerEnv.limbHPControl then -- N.B. currently this runs for all mechs
			for limb, limbMax in pairs(passengerInfo.limbHPs) do
				if passengerEnv.limbHPControl(limb, 0) < limbMax * 0.999 then
					restored = false
					Spring.UnitScript.CallAsUnit(passengerID, passengerEnv.limbHPControl, limb, -limbMax * LIMB_REPAIR_RATE)
				end
			end
		end
		resupplied = true
		if passengerEnv and passengerEnv.ChangeAmmo then
			for weaponNum, ammoType in pairs(passengerInfo.ammoTypes) do
				local amount = passengerInfo.burstLengths[weaponNum] or 1
				if Spring.UnitScript.CallAsUnit(passengerID, passengerEnv.ChangeAmmo, ammoType, amount) then resupplied = false end
			end
		end
		local n = Spring.GetGameFrame()
		if not autoGetOut or modWork or fitting or not (repaired and restored and resupplied) then
			idleSince = nil
		elseif not idleSince then
			idleSince = n
		elseif n - idleSince >= LINGER then
			return script.TransportDrop(passengerID)
		end
		Sleep(1000)
	end
end

---------------------------------------------------------------------
-- Coming and going. The bay blocks the ground, so a Mech is led through it: it lines up in front of either end,
-- walks in, and out at the front. Those who have to wait keep clear of both ends.
---------------------------------------------------------------------
local LANE = 95			-- both ends of the way through, from the middle
local QUEUE_DIST = 180	-- where the others wait for their turn
local EXIT_DIST = 200	-- where a Mech without orders goes afterwards, more or less
local WALK_TURN = rad(150) / 30 -- a frame
local WALK_TIME = 12 * 30 -- frames, far more than the slowest one needs to walk in or out
local CMD_BOARD = GG.CustomCommands.GetCmdID("CMD_BOARD_DROPSHIP")
local boarders = {}		-- [mechID] = {time = first, seen = last frame its order was alive, side = , best = nearest it came to that end, bestTime = }
local guest				-- whose turn it is
local walking			-- the Mech on its way in or out

local function Alive(id)
	return id and Spring.ValidUnitID(id) and not Spring.GetUnitIsDead(id)
end

local function IsBoarding(id)
	return Alive(id) and boarders[id] and Spring.GetGameFrame() - boarders[id].seen < 45
end

local function LanePoint(side, dist)
	local x, _, z = Spring.GetUnitPosition(unitID)
	local dx, dz = Spring.GetVectorFromHeading(Spring.GetUnitHeading(unitID))
	return x + dx * side * dist, z + dz * side * dist
end

local function CanStand(id, side, objects) -- in front of (1) or behind (-1) the bay
	local x, z = LanePoint(side, LANE)
	if x < 24 or z < 24 or x > Game.mapSizeX - 24 or z > Game.mapSizeZ - 24 then return false end
	return Spring.TestMoveOrder(GetUnitDefID(id), x, Spring.GetGroundHeight(x, z), z, 0, 0, 0, true, objects or false)
end

local function HeadingDiff(from, to) -- the short way round
	return (to - from + pi) % (2 * pi) - pi
end

local function TurnStep(id, goal)
	local heading = Spring.GetUnitHeading(id) / 32768 * pi
	local diff = HeadingDiff(heading, goal)
	if abs(diff) > 0.01 then
		heading = HeadingDiff(0, heading + min(max(diff, -WALK_TURN), WALK_TURN))
		Spring.SetUnitCOBValue(id, COB.HEADING, math.floor(heading / pi * 32768 + 0.5))
	end
	return abs(diff)
end

-- Other code can end the MoveCtrl of a Mech under way: a new speed (perk, lost leg, see GG.SpeedChange), the end of a turn or
-- of an overheat shutdown. It would stand there for ever, and nobody else could use the bay
local function KeepHold(id)
	if Spring.MoveCtrl.IsEnabled(id) then return end
	Spring.MoveCtrl.Enable(id)
	Spring.MoveCtrl.SetTrackGround(id, true)
end

-- both return whether it got there; goOn: checked at every step
local function WalkTo(id, toX, toZ, goOn)
	local pace = min(max(UnitDefs[GetUnitDefID(id)].speed * 0.6, 25), 55) / 30
	local giveUp = Spring.GetGameFrame() + WALK_TIME
	while walking == id and GG.bayWalkers[unitID] == id and Alive(id) and (not goOn or goOn()) do -- it's no longer ours if the bay dies
		KeepHold(id)
		local x, _, z = Spring.GetUnitPosition(id)
		if Spring.GetGameFrame() > giveUp then -- whatever it is that keeps it from walking
			Spring.MoveCtrl.SetPosition(id, toX, Spring.GetGroundHeight(toX, toZ), toZ)
			return true
		end
		local dx, dz = toX - x, toZ - z
		local dist = sqrt(dx * dx + dz * dz)
		if dist < pace then return true end
		local speed = TurnStep(id, atan2(dx, dz)) < rad(35) and pace or 0
		Spring.MoveCtrl.SetVelocity(id, dx / dist * speed, 0, dz / dist * speed)
		Sleep(33)
	end
	return false
end

local function TurnTo(id, heading, goOn)
	KeepHold(id)
	Spring.MoveCtrl.SetVelocity(id, 0, 0, 0)
	while walking == id and GG.bayWalkers[unitID] == id and Alive(id) and (not goOn or goOn()) do -- it's no longer ours if the bay dies
		KeepHold(id)
		if TurnStep(id, heading) < WALK_TURN then return true end
		Sleep(33)
	end
	return false
end

local function TakeOver(id)
	SetSignalMask(0) -- nothing may stop this halfway, a hit on the bay neither
	walking = id
	GG.bayWalkers[unitID] = id -- outpost_mechBay.lua lets go of it if the bay dies
	Spring.MoveCtrl.Enable(id)
	Spring.MoveCtrl.SetTrackGround(id, true)
	local env = Spring.UnitScript.GetScriptEnv(id)
	if env and env.script.StartMoving then Spring.UnitScript.CallAsUnit(id, env.script.StartMoving, false) end
end

local function LetGo(id)
	if walking == id then walking = nil end
	GG.LetGoOfWalker(unitID)
end

local function WalkIn(id, side)
	local function GoOn() -- unless it is called away or the bay has to close
		local order = Spring.GetUnitCommands(id, 1)[1]
		return bayReady and order and order.id == CMD_BOARD and order.params[1] == unitID
	end
	TakeOver(id)
	local x, _, z = Spring.GetUnitPosition(unitID)
	local inside = WalkTo(id, x, z, GoOn) and TurnTo(id, Spring.GetUnitHeading(unitID) / 32768 * pi, GoOn)
	boarders[id], guest = nil, nil
	if inside then
		LetGo(id)
		script.TransportPickup(id)
		Spring.GiveOrderToUnit(id, CMD.REMOVE, {CMD_BOARD}, {"alt"})
	else
		if Alive(id) then GG.HoldOrders(id) end
		WalkTo(id, LanePoint(side, LANE))
		LetGo(id)
		if Alive(id) then GG.ReleaseOrders(id) end
	end
end

local function WalkOut(id)
	local side = (CanStand(id, 1, true) or not CanStand(id, -1, true)) and 1 or -1
	GG.HoldOrders(id)
	TakeOver(id)
	WalkTo(id, LanePoint(side, LANE))
	LetGo(id)
	if not Alive(id) then return end
	if not GG.ReleaseOrders(id) then
		local x, z = LanePoint(side, EXIT_DIST) -- out of the way of the next one
		x, z = x + random(-70, 70), z + random(-70, 70)
		Spring.SetUnitMoveGoal(id, x, Spring.GetGroundHeight(x, z), z, 20)
	end
end

-- is there nobody in it or on the way in?
function BayFree()
	return bayReady and not walking and not (guest and IsBoarding(guest))
end

-- outpost_mechBay.lua calls this all the time while a Mech has the order to come in. Returns where it should go, and true
-- if it should stay where it is; nothing if it can't get in
function Boarding(id)
	local n = Spring.GetGameFrame()
	local bayX, _, bayZ = Spring.GetUnitPosition(unitID)
	local x, _, z = Spring.GetUnitPosition(id)
	if id == walking then return x, z, true end
	if not IsBoarding(id) then boarders[id] = {time = n, failed = {}} end
	local me = boarders[id]
	me.seen = n
	if BayFree() then -- first come, first served
		guest = nil
		for otherID, other in pairs(boarders) do
			if not IsBoarding(otherID) then
				boarders[otherID] = nil
			elseif Spring.GetUnitSeparation(unitID, otherID, true) < QUEUE_DIST * 2.5 and
			(not guest or other.time < boarders[guest].time or (other.time == boarders[guest].time and otherID < guest)) then
				guest = otherID
			end
		end
	end
	if id == guest and bayReady and not walking then
		if not me.side then -- the nearer end
			local nearest
			for side = -1, 1, 2 do
				local endX, endZ = LanePoint(side, LANE)
				local dist = sqrt((x - endX) ^ 2 + (z - endZ) ^ 2)
				if not me.failed[side] and (not nearest or dist < nearest) and CanStand(id, side) then nearest, me.side = dist, side end
			end
			if not me.side then
				boarders[id], guest = nil, nil
				return
			end
			me.best, me.bestTime = nearest, n
		end
		local endX, endZ = LanePoint(me.side, LANE)
		local dist = sqrt((x - endX) ^ 2 + (z - endZ) ^ 2)
		if dist < me.best - 5 then me.best, me.bestTime = dist, n end
		if (dist < 16 or (dist < 45 and n - me.bestTime > 60)) and not Spring.MoveCtrl.IsEnabled(id) then
			StartThread(WalkIn, id, me.side)
			return x, z, true
		elseif n - me.bestTime > 300 then -- something is in the way there, try the other end
			me.failed[me.side], me.side = true, nil
		end
		return endX, endZ
	end
	-- wait for its turn, beside the bay
	local dx, dz = x - bayX, z - bayZ
	local dist = sqrt(dx * dx + dz * dz)
	local ahead = HeadingDiff(Spring.GetUnitHeading(unitID) / 32768 * pi, atan2(dx, dz)) -- 0 is in front, pi behind
	local clear = min(max(abs(ahead), rad(50)), rad(130))
	if clear == abs(ahead) and dist > QUEUE_DIST - 60 and dist < QUEUE_DIST + 60 then return x, z, true end
	ahead = Spring.GetUnitHeading(unitID) / 32768 * pi + (ahead < 0 and -clear or clear)
	return bayX + sin(ahead) * QUEUE_DIST, bayZ + cos(ahead) * QUEUE_DIST
end

function script.TransportPickup (passengerID)
	if crateID and crateID == passengerID then return end
	if bayReady then
		repaired = false
		resupplied = false
		restored = false
		passengerDefID = GetUnitDefID(passengerID)
		passengerInfo = GG.lusHelper[passengerDefID]
		passengerEnv = Spring.UnitScript.GetScriptEnv(passengerID)
		if passengerEnv then
			Spring.UnitScript.CallAsUnit(passengerID, passengerEnv.script.StopMoving)
		end
		-- TODO: pickup animation
		Spring.UnitScript.AttachUnit(base, passengerID)
		bayReady = false
		occupied = true
		modWork, fitting = false, false
		autoGetOut = true
		StartThread(Service, passengerID)
		Signal(SIG_ANIM)
		StartThread(MechBayRepair, passengerID)
	end
end

function script.TransportDrop (passengerID, x, y, z)
	if crateID and crateID == passengerID then return end
	local isTransporting = Spring.GetUnitIsTransporting(unitID)
	local carrying = isTransporting and #isTransporting > 0
	if carrying or occupied then -- occupied but not carrying: the mech died in here
		Signal(SIG_EXIT) -- kill repair threads
		passengerID = passengerID or (carrying and isTransporting[1])
		if carrying and passengerID and Spring.ValidUnitID(passengerID) and not Spring.GetUnitIsDead(passengerID) then
			Spring.UnitScript.DropUnit(passengerID)
			StartThread(WalkOut, passengerID)
		end
		-- reset states
		occupied = false
		bayReady = true
		repaired = false
		resupplied = false
		restored = false
		Signal(SIG_ANIM)
		StartThread(Rest)
	end
	autoGetOut = true
end