-- Battle Armor animations, shared by every Battle Armor model (Clan Elemental, Inner Sphere Standard).
-- Included by scripts/Infantry.lua. Movement itself is LuaRules/Gadgets/unit_baHop.lua: Battle Armor move
-- mostly by short jump-jet hops, and that gadget calls BA_Crouch / BA_Launch / BA_Land below for each hop.
-- Leg lengths and piece names come from unit_script_helper.lua (info.ba); nothing here scans the model.

local ba = info.ba or {}
local sin, cos, acos, abs, max, min, sqrt = math.sin, math.cos, math.acos, math.abs, math.max, math.min, math.sqrt
local random = math.random

local pelvis = piece(ba.pelvis or "pelvis")
local lupperleg, llowerleg = piece(ba.lupper or "lupperleg"), piece(ba.llower or "llowerleg")
local rupperleg, rlowerleg = piece(ba.rupper or "rupperleg"), piece(ba.rlower or "rlowerleg")
local jetPieces = {}
for i, name in ipairs(ba.jets or {}) do jetPieces[i] = piece(name) end

local THIGH = ba.thigh or 3.9
local SHIN = ba.shin or 2.4
local LEG = THIGH + SHIN

-- Rotation signs. Defaults match the BA models (negative x swings a thigh forward); BA_Init checks them on
-- the live unit by turning a piece and reading where the knee went.
local sign = {fwd = -1, roll = 1}

hopping = false -- non-local: Infantry.lua's StartMoving/StopMoving leave the legs alone while it is set

local GetPieceRotation = Spring.UnitScript.GetPieceRotation
local GetPieceTranslation = Spring.UnitScript.GetPieceTranslation

local function TurnIn(p, axis, target, seconds)
	local cur = 0
	if GetPieceRotation then
		local r = {GetPieceRotation(p)}
		cur = r[axis == x_axis and 1 or axis == y_axis and 2 or 3] or 0
	end
	local d = abs(target - cur)
	if d < 0.001 then
		Turn(p, axis, target)
	else
		Turn(p, axis, target, d / max(seconds, 0.02))
	end
end

local function MoveIn(p, axis, target, seconds)
	local cur = 0
	if GetPieceTranslation then
		local t = {GetPieceTranslation(p)}
		cur = t[axis == x_axis and 1 or axis == y_axis and 2 or 3] or 0
	end
	local d = abs(target - cur)
	if d < 0.001 then
		Move(p, axis, target)
	else
		Move(p, axis, target, d / max(seconds, 0.02))
	end
end

-- feet straight under the hips with the hip lowered by drop: thigh pitch (forward) and knee bend, radians
local function Bend(drop)
	local D = min(LEG - 0.001, max(abs(THIGH - SHIN) + 0.05, LEG - drop))
	local t = acos(max(-1, min(1, (THIGH * THIGH + D * D - SHIN * SHIN) / (2 * THIGH * D))))
	local inner = acos(max(-1, min(1, (THIGH * THIGH + SHIN * SHIN - D * D) / (2 * THIGH * SHIN))))
	return t, math.pi - inner
end

-- deepest crouch that keeps the thighs within 65 degrees of vertical (short-thighed models get there fast)
local MAX_DROP = 0.4
for d = 0.02, 0.4, 0.01 do
	if Bend(d * LEG) > rad(65) then MAX_DROP = d - 0.01 break end
end

-- pose: drop (fraction of leg length, ground stance) or thigh/knee (radians, airborne), lean forward and
-- roll left in radians, splay = how far one leg leads the other (radians, for a running stance)
local function Pose(p, seconds)
	local thigh, knee
	if p.thigh then
		thigh, knee = p.thigh, p.knee
	else
		thigh, knee = Bend(min(p.drop or 0, MAX_DROP) * LEG)
	end
	local lean, roll, splay = p.lean or 0, p.roll or 0, p.splay or 0
	-- the pelvis leans the whole body; thighs take the lean back out so the feet stay put
	TurnIn(pelvis, x_axis, -sign.fwd * lean, seconds)
	TurnIn(pelvis, z_axis, sign.roll * roll, seconds)
	TurnIn(lupperleg, x_axis, sign.fwd * (thigh + lean + splay), seconds)
	TurnIn(rupperleg, x_axis, sign.fwd * (thigh + lean - splay), seconds)
	TurnIn(llowerleg, x_axis, -sign.fwd * (knee + max(0, splay) * 0.8), seconds)
	TurnIn(rlowerleg, x_axis, -sign.fwd * (knee + max(0, -splay) * 0.8), seconds)
	TurnIn(lupperleg, z_axis, -sign.roll * roll, seconds)
	TurnIn(rupperleg, z_axis, -sign.roll * roll, seconds)
	if p.thigh then
		MoveIn(pelvis, y_axis, 0, seconds)
	else
		-- the thighs cancel the lean and roll, so the legs stand vertical and only the bend lowers the hip
		local legH = THIGH * cos(thigh) + SHIN * cos(knee - thigh)
		MoveIn(pelvis, y_axis, legH - LEG, seconds)
	end
end

local READY = {drop = 0.04, lean = rad(4)}

-- one small blue flame per nozzle, pointing straight down, that leaves a smoke puff where it was:
-- emitted every frame while the jets burn, the puffs make the trail (effects/Mech_Jumps/ba_jumpjet.tdf)
local GetPiecePosDir, SpawnCEG = Spring.GetUnitPiecePosDir, Spring.SpawnCEG
local function Jets()
	for i = 1, #jetPieces do
		local x, y, z = GetPiecePosDir(unitID, jetPieces[i])
		if x then SpawnCEG("ba_jumpjet", x, y, z, 0, -1, 0) end
	end
end

-- check the rotation signs on this unit's model: turn a piece, see which way the knee moved in the world
function BA_Init()
	local gp = Spring.GetUnitPiecePosDir
	local frx, _, frz = Spring.GetUnitDirection(unitID)
	if not (gp and frx) then return end
	local function KneeDelta(p, axis, a)
		local x0, _, z0 = gp(unitID, llowerleg)
		Turn(p, axis, a)
		local x1, _, z1 = gp(unitID, llowerleg)
		Turn(p, axis, 0)
		if not (x0 and x1) then return 0, 0 end
		local dx, dz = x1 - x0, z1 - z0
		return dx * frx + dz * frz, dx * frz - dz * frx -- forward, left
	end
	local f = KneeDelta(lupperleg, x_axis, 0.4)
	if abs(f) > 0.05 * THIGH then sign.fwd = (f > 0) and 1 or -1 end
	local _, l = KneeDelta(pelvis, z_axis, 0.3)
	-- the knee hangs below the hip: if it swings right, the body above leans left
	if abs(l) > 0.02 * LEG then sign.roll = (l < 0) and 1 or -1 end
end

-- ground stance between hops: a quick, light jog (the gadget keeps walking slow, hops do the travelling)
function anim_Walk()
	if hopping then return end -- before Signal: don't cut a hop short
	Signal(SIG_ANIMATE)
	SetSignalMask(SIG_ANIMATE)
	local stride = rad(28)
	while true do
		Pose({drop = 0.09, lean = rad(10), splay = stride}, 0.16)
		Sleep(160)
		Pose({drop = 0.05, lean = rad(10), splay = 0}, 0.08)
		Sleep(80)
		Pose({drop = 0.09, lean = rad(10), splay = -stride}, 0.16)
		Sleep(160)
		Pose({drop = 0.05, lean = rad(10), splay = 0}, 0.08)
		Sleep(80)
	end
end

function anim_Turn(clockwise)
	if hopping then return end
	StartThread(anim_Walk)
end

function anim_Reset()
	if hopping then return end
	Signal(SIG_ANIMATE)
	SetSignalMask(SIG_ANIMATE)
	Pose(READY, 0.2)
	Sleep(200)
	-- restless: shift weight while waiting for the next hop
	while true do
		Sleep(400 + random(0, 500))
		Pose({drop = 0.03 + random() * 0.06, lean = rad(2 + random(0, 6)), roll = rad(random(-4, 4))}, 0.3)
	end
end

-- Hop phases, called by unit_baHop.lua. lx, lz = hop direction in the unit's own frame (left, forward).
local function Crouch(frames, lx, lz)
	Signal(SIG_ANIMATE)
	SetSignalMask(SIG_ANIMATE)
	local secs = max(1, frames) / 30
	Pose({drop = 0.28, lean = rad(14 + 16 * lz), roll = rad(16 * lx)}, secs)
end

-- in the air: knees tucked and leaning into the hop while the jets burn, then legs reach down for the
-- landing; the jets fire again for a moment just before touch-down to brake
local function Fly(frames, lx, lz, burn)
	local tuckFrames = max(2, math.floor(frames * 0.55))
	Pose({thigh = rad(62), knee = rad(100), lean = rad(6 + 22 * lz), roll = rad(22 * lx)}, min(0.2, tuckFrames / 30))
	for i = 1, frames do
		if i <= burn or i > frames - 4 then Jets() end
		if i == tuckFrames then
			Pose({thigh = rad(24), knee = rad(34), lean = rad(-4 + 6 * lz), roll = rad(-6 * lx)}, max(1, frames - i) / 30)
		end
		Sleep(33)
	end
end

local function Launch(frames, lx, lz)
	Signal(SIG_ANIMATE)
	SetSignalMask(SIG_ANIMATE)
	-- kick off: legs drive straight
	Pose({drop = -0.02, lean = rad(10 + 14 * lz), roll = rad(14 * lx)}, 0.07)
	Jets()
	Sleep(66)
	Fly(max(1, frames - 2), lx, lz, math.floor(frames * 0.35))
end

-- mid-air jet kick onto a new course: a short burn, body swings to lean the new way
local function Redirect(frames, lx, lz)
	Signal(SIG_ANIMATE)
	SetSignalMask(SIG_ANIMATE)
	Fly(frames, lx, lz, 6)
end

local function Land(lx, lz)
	Signal(SIG_ANIMATE)
	SetSignalMask(SIG_ANIMATE)
	Pose({drop = 0.32, lean = rad(12 + 6 * lz), roll = rad(-8 * lx)}, 0.07)
	Sleep(100)
	Pose({drop = 0.1, lean = rad(8)}, 0.18)
	Sleep(180)
	hopping = false
	if moving then
		StartThread(anim_Walk)
	else
		StartThread(anim_Reset)
	end
end

function BA_Crouch(frames, lx, lz)
	hopping = true
	StartThread(Crouch, frames, lx or 0, lz or 1)
end

function BA_Launch(frames, lx, lz)
	hopping = true
	StartThread(Launch, frames, lx or 0, lz or 1)
end

function BA_Redirect(frames, lx, lz)
	hopping = true
	StartThread(Redirect, frames, lx or 0, lz or 1)
end

function BA_Land(lx, lz)
	StartThread(Land, lx or 0, lz or 1)
end
