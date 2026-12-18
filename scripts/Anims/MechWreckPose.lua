-- MechWreckPose.lua: death falls that end in the pose of the mech's hand-made wreck model.
--
-- Included by scripts/Mech.lua. For mechs whose wreck model (objects3d/Mech/<Chassis>/Corpse/...)
-- has the same pieces as the live model, Gamedata/wreckposes.lua holds every piece's pose in that
-- wreck (made by the generator in the project files, mech-death/wreckposes/gen.py), and
-- unit_script_helper.lua resolves it per unit type as info.wreckPose. script.Killed calls
-- MechWreckPoseFall(...): the mech falls into exactly that pose, then the wreck model takes its
-- place (lost arms hidden on it). Mechs without a wreck model leave a standing corpse (Mech.lua).
--
-- The pose data is rotation matrices; the engine's Turn/Move axis conventions are measured on the
-- spot from Spring.GetUnitPieceMatrix, so nothing depends on guessing them.

local sin, cos, abs, sqrt, atan2, asin, pi = math.sin, math.cos, math.abs, math.sqrt, math.atan2, math.asin, math.pi
local max, min = math.max, math.min
local function clamp(v, lo, hi) if v < lo then return lo elseif v > hi then return hi end return v end
local spGetUnitPieceMatrix = Spring.GetUnitPieceMatrix
local SCRIPT_AXES = {x_axis, y_axis, z_axis}

-- 3x3 matrices: row-major tables {m11, m12, m13, m21, ...}
local function Mul(a, b)
	local r = {}
	for i = 0, 2 do
		for j = 1, 3 do
			r[i * 3 + j] = a[i * 3 + 1] * b[j] + a[i * 3 + 2] * b[3 + j] + a[i * 3 + 3] * b[6 + j]
		end
	end
	return r
end
local function Tr(a) return {a[1], a[4], a[7], a[2], a[5], a[8], a[3], a[6], a[9]} end
local function MulV(a, v)
	return {a[1] * v[1] + a[2] * v[2] + a[3] * v[3], a[4] * v[1] + a[5] * v[2] + a[6] * v[3], a[7] * v[1] + a[8] * v[2] + a[9] * v[3]}
end
local function E(m, i, j) return m[(i - 1) * 3 + j] end
-- right-handed rotation about axis k (1..3)
local function Rot(k, a)
	local c, s = cos(a), sin(a)
	if k == 1 then return {1, 0, 0, 0, c, -s, 0, s, c}
	elseif k == 2 then return {c, 0, s, 0, 1, 0, -s, 0, c}
	else return {c, -s, 0, s, c, 0, 0, 0, 1} end
end
local function Diff(a, b) local d = 0 for i = 1, 9 do d = max(d, abs(a[i] - b[i])) end return d end

-- quaternions {w, x, y, z} for blending rotations
local function Quat(m)
	local tr = m[1] + m[5] + m[9]
	local w, x, y, z
	if tr > 0 then
		local s = sqrt(tr + 1) * 2
		w, x, y, z = 0.25 * s, (m[8] - m[6]) / s, (m[3] - m[7]) / s, (m[4] - m[2]) / s
	elseif m[1] > m[5] and m[1] > m[9] then
		local s = sqrt(1 + m[1] - m[5] - m[9]) * 2
		w, x, y, z = (m[8] - m[6]) / s, 0.25 * s, (m[2] + m[4]) / s, (m[3] + m[7]) / s
	elseif m[5] > m[9] then
		local s = sqrt(1 + m[5] - m[1] - m[9]) * 2
		w, x, y, z = (m[3] - m[7]) / s, (m[2] + m[4]) / s, 0.25 * s, (m[6] + m[8]) / s
	else
		local s = sqrt(1 + m[9] - m[1] - m[5]) * 2
		w, x, y, z = (m[4] - m[2]) / s, (m[3] + m[7]) / s, (m[6] + m[8]) / s, 0.25 * s
	end
	return {w, x, y, z}
end
local function QuatMat(q)
	local w, x, y, z = q[1], q[2], q[3], q[4]
	return {
		1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w),
		2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w),
		2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y),
	}
end
local function Slerp(a, b, t)
	local d = a[1] * b[1] + a[2] * b[2] + a[3] * b[3] + a[4] * b[4]
	local bs = 1
	if d < 0 then d, bs = -d, -1 end
	local wa, wb
	if d > 0.9995 then
		wa, wb = 1 - t, t
	else
		local th = math.acos(d)
		local s = sin(th)
		wa, wb = sin((1 - t) * th) / s, sin(t * th) / s
	end
	local q = {}
	for i = 1, 4 do q[i] = wa * a[i] + wb * bs * b[i] end
	local l = sqrt(q[1] * q[1] + q[2] * q[2] + q[3] * q[3] + q[4] * q[4])
	for i = 1, 4 do q[i] = q[i] / l end
	return q
end

----------------------------------------------------------------------------------------------------
-- engine conventions, measured once per unit type (all units of a type share the same model)
----------------------------------------------------------------------------------------------------
local colMajor = true
-- a piece's model-space rotation and position
local function ModelMat(p)
	local m = {spGetUnitPieceMatrix(unitID, p)}
	if #m < 16 then return nil end
	local function at(i, j) -- row i, column j (1-based)
		if colMajor then return m[(j - 1) * 4 + i] else return m[(i - 1) * 4 + j] end
	end
	return {at(1, 1), at(1, 2), at(1, 3), at(2, 1), at(2, 2), at(2, 3), at(3, 1), at(3, 2), at(3, 3)},
		{at(1, 4), at(2, 4), at(3, 4)}
end
-- a piece's rotation and position relative to its parent piece
local parentOf = {}
local function Rel(p)
	local R, t = ModelMat(p)
	if not R then return nil end
	local q = parentOf[p]
	if not q then return R, t end
	local Rp, tp = ModelMat(q)
	local RpT = Tr(Rp)
	return Mul(RpT, R), MulV(RpT, {t[1] - tp[1], t[2] - tp[2], t[3] - tp[3]})
end

-- conv.turn[a] = {k = engine axis, s = sign} for script axis a; conv.order = script axes in the
-- order their rotations multiply; conv.move[a] = {k, s}; conv.flip[k] = s3o -> engine axis sign
local function Calibrate(c, pose)
	local conv = {turn = {}, move = {}, flip = {}}
	local function zero()
		for a = 1, 3 do Turn(c, SCRIPT_AXES[a], 0); Move(c, SCRIPT_AXES[a], 0) end
	end
	zero()
	local R0, t0 = Rel(c)
	for a = 1, 3 do
		Turn(c, SCRIPT_AXES[a], 0.5)
		local R = Rel(c)
		local best, bk, bs = math.huge, 1, 1
		for k = 1, 3 do
			for s = -1, 1, 2 do
				local d = Diff(R, Rot(k, 0.5 * s))
				if d < best then best, bk, bs = d, k, s end
			end
		end
		conv.turn[a] = {k = bk, s = bs}
		Turn(c, SCRIPT_AXES[a], 0)
	end
	local ang = {0.3, 0.5, 0.7}
	for a = 1, 3 do Turn(c, SCRIPT_AXES[a], ang[a]) end
	local R = Rel(c)
	local best
	for _, o in ipairs({{1, 2, 3}, {1, 3, 2}, {2, 1, 3}, {2, 3, 1}, {3, 1, 2}, {3, 2, 1}}) do
		local P = {1, 0, 0, 0, 1, 0, 0, 0, 1}
		for i = 1, 3 do
			local a = o[i]
			P = Mul(P, Rot(conv.turn[a].k, conv.turn[a].s * ang[a]))
		end
		local d = Diff(P, R)
		if not best or d < best then best, conv.order = d, o end
	end
	zero()
	for a = 1, 3 do
		Move(c, SCRIPT_AXES[a], 1)
		local _, t = Rel(c)
		local d = {t[1] - t0[1], t[2] - t0[2], t[3] - t0[3]}
		local bk = 1
		for k = 2, 3 do if abs(d[k]) > abs(d[bk]) then bk = k end end
		conv.move[a] = {k = bk, s = (d[bk] >= 0) and 1 or -1}
		Move(c, SCRIPT_AXES[a], 0)
	end
	-- s3o vs engine axes: compare the measured rest offsets of all pieces with the model file's
	local votes = {0, 0, 0}
	for p, e in pairs(pose.pieces) do
		if parentOf[p] then
			for a = 1, 3 do Turn(p, SCRIPT_AXES[a], 0); Move(p, SCRIPT_AXES[a], 0) end
			local _, t = Rel(p)
			for k = 1, 3 do
				if abs(e.o[k]) > 0.5 then votes[k] = votes[k] + ((t[k] * e.o[k] >= 0) and 1 or -1) end
			end
		end
	end
	for k = 1, 3 do conv.flip[k] = (votes[k] >= 0) and 1 or -1 end
	return conv
end

-- script-axis Turn angles giving rotation R (engine), as near the previous angles as possible
local function Angles(conv, R)
	local o = conv.order
	local k1, k2, k3 = conv.turn[o[1]].k, conv.turn[o[2]].k, conv.turn[o[3]].k
	local cyc = (k2 == k1 % 3 + 1)
	local e = cyc and 1 or -1
	local p2 = asin(clamp(e * E(R, k1, k3), -1, 1))
	local p1 = atan2(-e * E(R, k2, k3), E(R, k3, k3))
	local p3 = atan2(-e * E(R, k1, k2), E(R, k1, k1))
	local out = {}
	out[o[1]] = p1 * conv.turn[o[1]].s
	out[o[2]] = p2 * conv.turn[o[2]].s
	out[o[3]] = p3 * conv.turn[o[3]].s
	return out
end

local function Wrap(a) return (a + pi) % (2 * pi) - pi end

----------------------------------------------------------------------------------------------------
-- the fall
----------------------------------------------------------------------------------------------------
-- dir: {x, z} model-space direction to fall in (nil: the way the wreck model lies)
-- rush: 0..1 how fast it was moving. Returns the heading change (radians, model space) for the wreck.
function MechWreckPoseFall(dir, rush)
	local pose = info and info.wreckPose
	if not (pose and spGetUnitPieceMatrix) then return nil end
	parentOf = info.pieceParent or {}
	local kit = GaitDeathKit and GaitDeathKit() -- stops the walk cycle
	local root
	for p in pairs(pose.pieces) do if not parentOf[p] then root = p end end
	if not root then return nil end

	do -- matrix layout: the translation sits in the 4th column (column-major: 13..15, row-major: 4, 8, 12)
		local m = {spGetUnitPieceMatrix(unitID, root)}
		colMajor = (abs(m[4] or 0) + abs(m[8] or 0) + abs(m[12] or 0)) < 1e-4
	end
	-- where every piece is now (before calibration moves anything)
	local start = {}
	for p in pairs(pose.pieces) do
		local R, t = Rel(p)
		if not R then return nil end
		start[p] = {q = Quat(R), t = t}
	end
	-- calibrate on a child of the root
	local c
	for p in pairs(pose.pieces) do if parentOf[p] == root then c = p break end end
	if not c then return nil end
	local conv = GG.MechWreckConv
	if not conv then
		conv = Calibrate(c, pose)
		GG.MechWreckConv = conv
	end
	local F = conv.flip

	-- turn the whole wreck about the vertical so it lies the way the mech falls
	local yaw = 0
	if dir and pose.fall then
		local fx, fz = F[1] * pose.fall[1], F[3] * pose.fall[2]
		if fx * fx + fz * fz > 0.1 and (dir[1] ~= 0 or dir[2] ~= 0) then
			yaw = Wrap(atan2(dir[1], dir[2]) - atan2(fx, fz))
			-- the body can twist a little as it goes, not spin round: a fall the opposite way to the
			-- wreck model's keeps the model's own direction
			if abs(yaw) > 2 * pi / 3 then yaw = 0 else yaw = clamp(yaw, -pi / 3, pi / 3) end
		end
	end
	local Y = Rot(2, yaw)

	-- targets (engine space, relative to the parent)
	local target, restOff = {}, {}
	for p, e in pairs(pose.pieces) do
		local r = e.r
		local R = {r[1] * F[1] * F[1], r[2] * F[1] * F[2], r[3] * F[1] * F[3],
			r[4] * F[2] * F[1], r[5] * F[2] * F[2], r[6] * F[2] * F[3],
			r[7] * F[3] * F[1], r[8] * F[3] * F[2], r[9] * F[3] * F[3]}
		local T = {F[1] * (e.o[1] + e.t[1]), F[2] * (e.o[2] + e.t[2]), F[3] * (e.o[3] + e.t[3])}
		if p == root then R, T = Mul(Y, R), MulV(Y, T) end
		target[p] = {q = Quat(R), t = T}
		restOff[p] = {F[1] * e.o[1], F[2] * e.o[2], F[3] * e.o[3]}
	end

	-- timing: the legs go first, the body follows accelerating like a falling weight, the arms trail
	local desc = info.pieceDescendants or {}
	local delay = {}
	local function mark(p, d) if p then delay[p] = d for _, q in ipairs(desc[p] or {}) do delay[q] = d end end end
	local torso = kit and kit.torso or piece("torso")
	mark(torso, 0.08)
	mark(piece("lupperarm"), 0.16)
	mark(piece("rupperarm"), 0.16)
	local w = (kit and kit.weight) or 0.5
	local T = (1.1 + 0.4 * w) * (1 - 0.25 * clamp(rush or 0, 0, 1))
	local n = max(8, math.floor(T * 30 + 0.5))

	local last = {}
	for p, s in pairs(start) do
		last[p] = {ang = Angles(conv, QuatMat(s.q)), t = s.t}
	end
	local function Apply(p, R, Tv, frames)
		local ang = Angles(conv, R)
		local l = last[p]
		for a = 1, 3 do
			local d = Wrap(ang[a] - l.ang[a])
			Turn(p, SCRIPT_AXES[a], ang[a], max(0.01, abs(d) * 30 / frames * 1.05))
			l.ang[a] = ang[a]
		end
		local off = restOff[p]
		local pos = {Tv[1] - off[1], Tv[2] - off[2], Tv[3] - off[3]}
		for a = 1, 3 do
			local mv = conv.move[a]
			local v = mv.s * pos[mv.k]
			local lv = mv.s * (l.t[mv.k] - off[mv.k])
			Move(p, SCRIPT_AXES[a], v, max(0.01, abs(v - lv) * 30 / frames * 1.05))
		end
		l.t = Tv
	end

	-- mesh box corners of each piece (engine axes)
	local box = {}
	for p, e in pairs(pose.pieces) do
		local b = e.b
		if b then
			local cs = {}
			for i = 0, 7 do
				local x = (i % 2 == 0) and b[1] or b[4]
				local y = (math.floor(i / 2) % 2 == 0) and b[2] or b[5]
				local z = (i >= 4) and b[3] or b[6]
				cs[#cs + 1] = {F[1] * x, F[2] * y, F[3] * z}
			end
			box[p] = cs
		end
	end
	-- lowest point of a pose (model space), to keep limbs from swinging through the ground
	local function Lowest(pose)
		local world, low = {}, math.huge
		local function W(p)
			if world[p] then return world[p] end
			local e = pose[p]
			local q = parentOf[p]
			local res
			if q and pose[q] then
				local pw = W(q)
				res = {R = Mul(pw.R, e.R), t = (function(v) return {pw.t[1] + v[1], pw.t[2] + v[2], pw.t[3] + v[3]} end)(MulV(pw.R, e.t))}
			else
				res = {R = e.R, t = e.t}
			end
			world[p] = res
			return res
		end
		for p in pairs(pose) do
			local w = W(p)
			low = min(low, w.t[2])
			local b = box[p]
			if b then -- the corners of the piece's mesh box
				for i = 1, 8 do
					local c = b[i]
					low = min(low, w.t[2] + w.R[4] * c[1] + w.R[5] * c[2] + w.R[6] * c[3])
				end
			end
		end
		return low
	end
	local final = {}
	for p, g in pairs(target) do final[p] = {R = QuatMat(g.q), t = g.t} end
	local first = {}
	for p, st in pairs(start) do first[p] = {R = QuatMat(st.q), t = st.t} end
	local floor = min(Lowest(final), Lowest(first))

	for f = 1, n do
		local t = f / n
		local frame = {}
		for p, s in pairs(start) do
			local d = delay[p] or 0
			local u = clamp((t - d) / (1 - d), 0, 1)
			if p ~= root and not delay[p] then
				u = 1 - (1 - u) * (1 - u) -- legs: buckle early, settle as the body lands
			else
				u = u * u -- body and arms: accelerate into the ground
			end
			local g = target[p]
			frame[p] = {R = QuatMat(Slerp(s.q, g.q, u)),
				t = {s.t[1] + (g.t[1] - s.t[1]) * u, s.t[2] + (g.t[2] - s.t[2]) * u, s.t[3] + (g.t[3] - s.t[3]) * u}}
		end
		local lift = floor - Lowest(frame)
		if lift > 0 then frame[root].t[2] = frame[root].t[2] + lift end
		for p, e in pairs(frame) do Apply(p, e.R, e.t, 1) end
		Sleep(33)
	end
	-- impact
	if kit and kit.legs and kit.legs[1] and kit.Stomp then kit.Stomp(kit.legs[1]) end
	if kit and kit.cfg and kit.cfg.stompCEG and GG.EmitSfxName and torso then GG.EmitSfxName(unitID, torso, kit.cfg.stompCEG) end
	Sleep(100)
	return yaw
end

-- Replace the fallen mech with its hand-made wreck model (the feature def made in weapondefs_post.lua),
-- turned by yaw (from MechWreckPoseFall) so it lies the way the mech fell, with lost arms hidden.
function MechWreckPoseSpawn(yaw, featureName, hiddenNames)
	local pose = info and info.wreckPose
	local x, y, z = Spring.GetUnitBasePosition(unitID)
	local front, _, right = Spring.GetUnitVectors(unitID)
	-- which way the model's +x points on the map (right or left), from a piece off the centre line
	local sx = 1
	for p in pairs(pose and pose.pieces or {}) do
		local mx = Spring.GetUnitPiecePosition(unitID, p)
		if mx and abs(mx) > 1 then
			local wx, _, wz = Spring.GetUnitPiecePosDir(unitID, p)
			local d = (wx - x) * right[1] + (wz - z) * right[3]
			sx = (d * mx >= 0) and 1 or -1
			break
		end
	end
	local c, s = cos(yaw or 0), sin(yaw or 0)
	local fx = c * front[1] + s * sx * right[1]
	local fz = c * front[3] + s * sx * right[3]
	local heading = Spring.GetHeadingFromVector(fx, fz)
	local featureID = Spring.CreateFeature(featureName, x, Spring.GetGroundHeight(x, z), z, heading, Spring.GetUnitTeam(unitID))
	if featureID and hiddenNames and next(hiddenNames) then
		local map = Spring.GetFeaturePieceMap(featureID) or {}
		local alias = pose and pose.alias or {}
		for name in pairs(hiddenNames) do
			local wname = alias[name] or name
			local p = map[wname] or map[wname:lower()]
			if p then Spring.SetFeaturePieceVisible(featureID, p, false) end
		end
	end
	return featureID
end
