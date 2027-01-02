-- aimShare.lua: lets several weapons share one aim piece (a mech's torso, a vehicle's
-- or turret's main turret) without fighting over it.
--
-- The bug this fixes: every weapon turned the shared piece towards its own target, and
-- WaitForTurn only waits until the piece stops. So with two targets, weapon A turned the
-- torso to target A, weapon B turned it on to target B, A's WaitForTurn ended with the
-- torso facing B, and A fired at its own target anyway. Recoil launches the shot from the
-- flare straight at the target, so it left the barrel at up to 90 degrees.
--
-- Now one weapon at a time owns the piece and turns it (the first to aim, unless another
-- weapon's target is much closer, or it stops aiming / can't fire). Any other weapon may fire only
-- when its own target lies within AIM_SHARE_TOLERANCE of where the piece is turned to;
-- otherwise it holds fire and is pointed at the owner's target instead, so all the
-- weapons on the piece end up shooting the same thing.
--
-- While a mech has a priority target (an attack order or set-target, SmartBot sets one in every fight), the
-- torso belongs to the weapons that can shoot it. A weapon that can't, but has something else
-- in reach, may borrow the torso for one shot every few seconds (see MayGlance). Before, such a
-- weapon and the others took the torso from each other several times a second.
--
-- Player-ordered targets (attack orders, direct control) keep the old behaviour: they
-- always take the piece and are never held back.

local AIM_SHARE_TOLERANCE = math.rad(8)
local AIM_SHARE_CLAIM_FRAMES = 45 -- an owner that has not re-aimed for this long lets go
local AIM_SHARE_CLOSER_TAKEOVER = 0.6 -- a weapon whose target is this much closer than the
                                      -- owner's takes the piece over (deal with the nearest threat)

local AIM_GLANCE_GAP = 180 -- frames between two glances, when one weapon borrows the piece for a shot at another target
local AIM_GLANCE_TIME = 45 -- a glance is over after the shot, or after this many frames

local AIM_GLIDE_TOLERANCE = math.rad(4) -- a gliding piece this close to the target counts as aimed
local AIM_GLIDE_MAX_LEAD = math.rad(8) -- how far a gliding piece may run ahead of the last aim

local GetGameFrame = Spring.GetGameFrame
local GetUnitWeaponTarget = Spring.GetUnitWeaponTarget
local GetUnitSeparation = Spring.GetUnitSeparation
local SetUnitTarget = Spring.SetUnitTarget
local PI, TWO_PI = math.pi, 2 * math.pi

local aimShares = {}

local function GetAimShare(sharedPiece)
	local share = aimShares[sharedPiece]
	if not share then
		share = {goal = 0, owner = nil, ownerFrame = -1000, ownerSoft = false}
		aimShares[sharedPiece] = share
	end
	return share
end

local function AngleDiff(a, b)
	local d = (a - b) % TWO_PI
	if d > PI then d = TWO_PI - d end
	return d
end

-- Every turn of a shared piece around y must go through here, so the goal stays known.
function AimShareTurn(sharedPiece, heading, speed)
	GetAimShare(sharedPiece).goal = heading
	Turn(sharedPiece, y_axis, heading, speed)
end

-- Turns a shared piece so that it keeps moving until the next aim, glideFrames from now.
-- At full speed it would snap to each new heading and then stand still until the next aim,
-- which looks like twitching. So it is led by how fast the target has been moving across,
-- and turned just fast enough to arrive there as the next aim comes in.
local function AimShareGlide(sharedPiece, heading, speed, glideFrames)
	local share = GetAimShare(sharedPiece)
	local frame = GetGameFrame()
	local elapsed = frame - (share.glideFrame or -1000)
	if elapsed < glideFrames and AngleDiff(heading, share.goal) <= AIM_GLIDE_TOLERANCE then
		return -- another weapon has just set it gliding to the same target
	end
	local moved = (heading - share.goal + PI) % TWO_PI - PI
	local rate = 0 -- radians per frame
	if elapsed <= glideFrames * 3 and math.abs(moved) <= speed / 30 * elapsed then
		rate = ((share.glideRate or 0) + moved / elapsed) / 2
	end
	share.goal, share.glideFrame, share.glideRate = heading, frame, rate
	local frames = glideFrames + 1 -- one spare, or it would stop just before the next aim
	local lead = math.max(-AIM_GLIDE_MAX_LEAD, math.min(AIM_GLIDE_MAX_LEAD, rate * frames))
	local _, yaw = Spring.UnitScript.GetPieceRotation(sharedPiece)
	Turn(sharedPiece, y_axis, heading + lead, math.min(speed, AngleDiff(heading + lead, yaw) * 30 / frames))
end

-- For a gliding piece, instead of WaitForTurn: waits until it points at the last aim.
function AimShareWaitForGlide(sharedPiece)
	local share = GetAimShare(sharedPiece)
	while AngleDiff(select(2, Spring.UnitScript.GetPieceRotation(sharedPiece)), share.goal) > AIM_GLIDE_TOLERANCE do
		Sleep(1)
	end
end

local parentPieces = {}
-- Turns an AMS at a point: yawPiece around y, pitchPiece around x. True once it points there.
-- For game_weapons.lua ("Missile interception"), through AimAMS in the unit scripts.
function AimAtPoint(yawPiece, pitchPiece, x, y, z, yawSpeed, pitchSpeed, facing)
	local px, py, pz = Spring.GetUnitPiecePosDir(unitID, pitchPiece)
	local fx, _, fz = Spring.GetUnitDirection(unitID)
	local dx, dy, dz = x - px, y - py, z - pz
	local heading = math.atan2(dx, dz) - math.atan2(fx, fz) - (facing or 0)
	if not parentPieces[yawPiece] then
		local parents = {}
		local map = Spring.GetUnitPieceMap(unitID)
		local info = Spring.GetUnitPieceInfo(unitID, yawPiece)
		while info and map[info.parent] do
			parents[#parents + 1] = map[info.parent]
			info = Spring.GetUnitPieceInfo(unitID, map[info.parent])
		end
		parentPieces[yawPiece] = parents
	end
	for _, parent in ipairs(parentPieces[yawPiece]) do -- a torso it sits on may be turned
		heading = heading - select(2, Spring.UnitScript.GetPieceRotation(parent))
	end
	local _, yaw = Spring.UnitScript.GetPieceRotation(yawPiece)
	AimShareTurn(yawPiece, heading, yawSpeed)
	Turn(pitchPiece, x_axis, -math.atan2(dy, math.sqrt(dx * dx + dz * dz)), pitchSpeed)
	return AngleDiff(yaw, heading) < AIM_SHARE_TOLERANCE
end

-- Runs one frame later (not inside the engine's aim call): point a weapon that was held
-- back at the owner's target. Started from AimWeapon, so the weapon's next aim kills it.
local function FollowOwnerTarget(weaponID, ownerID)
	Sleep(1)
	local ownerType, _, ownerTarget = GetUnitWeaponTarget(unitID, ownerID)
	if ownerType ~= 1 or not ownerTarget then return end -- only follow unit targets
	local myType, myUser, myTarget = GetUnitWeaponTarget(unitID, weaponID)
	if myUser or (myType == 1 and myTarget == ownerTarget) then return end
	SetUnitTarget(unitID, ownerTarget, false, false, weaponID)
end

-- True when weaponID's target is a unit much closer than the owner's target unit.
local function TargetMuchCloser(weaponID, ownerID)
	local myType, _, myTarget = GetUnitWeaponTarget(unitID, weaponID)
	local ownerType, _, ownerTarget = GetUnitWeaponTarget(unitID, ownerID)
	if myType ~= 1 or ownerType ~= 1 or myTarget == ownerTarget then return false end
	local myDist = GetUnitSeparation(unitID, myTarget, true)
	local ownerDist = GetUnitSeparation(unitID, ownerTarget, true)
	return myDist and ownerDist and myDist < ownerDist * AIM_SHARE_CLOSER_TAKEOVER or false
end

local function Reloaded(weaponID)
	return (Spring.GetUnitWeaponState(unitID, weaponID, "reloadFrame") or 0) <= GetGameFrame()
end

-- May weaponID borrow the piece from the weapons that are on the unit's priority target?
local function MayGlance(share, weaponID, frame)
	return frame - (share.glanceFrame or -1000) >= AIM_GLANCE_GAP and Reloaded(weaponID)
end

-- Call from AimWeapon before turning anything. Returns:
--   "own"  this weapon owns the piece and has started turning it to heading
--   "ride" another weapon owns it and is already aiming close enough to this target
--   false  another weapon owns it and aims elsewhere: return false from AimWeapon
-- soft = true for a weapon that should never hold the piece against others (sight cone).
-- glideFrames = frames between two aims, to turn the piece smoothly (see AimShareGlide).
function AimShareClaim(sharedPiece, weaponID, heading, speed, soft, glideFrames)
	local share = GetAimShare(sharedPiece)
	local frame = GetGameFrame()
	local _, isUser = GetUnitWeaponTarget(unitID, weaponID)
	local owner = share.owner
	if share.glance then
		if frame - share.glanceFrame > AIM_GLANCE_TIME or owner ~= share.glance or not Reloaded(share.glance) then
			share.glance, share.glanceFrame = nil, frame -- shot fired: back to the priority target
			if owner == weaponID and not isUser then
				share.owner = nil
				return false
			end
		elseif owner ~= weaponID then
			return AngleDiff(heading, share.goal) <= AIM_SHARE_TOLERANCE and "ride" or false
		end
	elseif not isUser and not soft and glideFrames and owner and owner ~= weaponID
		and frame - share.ownerFrame <= AIM_SHARE_CLAIM_FRAMES and select(2, GetUnitWeaponTarget(unitID, owner)) then
		if AngleDiff(heading, share.goal) <= AIM_SHARE_TOLERANCE then return "ride" end
		if not MayGlance(share, weaponID, frame) then return false end
		share.glance, share.glanceFrame = weaponID, frame
		owner = nil
	end
	if not isUser and owner and owner ~= weaponID
		and frame - share.ownerFrame <= AIM_SHARE_CLAIM_FRAMES
		and (soft or not share.ownerSoft)
		and (soft or not TargetMuchCloser(weaponID, owner)) then
		if AngleDiff(heading, share.goal) <= AIM_SHARE_TOLERANCE then
			return "ride"
		end
		if not soft then
			StartThread(FollowOwnerTarget, weaponID, owner)
		end
		return false
	end
	-- weapons under the same player order lead the target differently: one of them turns the piece
	if glideFrames and isUser and owner and owner ~= weaponID
		and frame - share.ownerFrame <= glideFrames then
		local myType, _, myTarget = GetUnitWeaponTarget(unitID, weaponID)
		local ownerType, ownerUser, ownerTarget = GetUnitWeaponTarget(unitID, owner)
		if ownerUser and ((myType == 1 and ownerType == 1 and myTarget == ownerTarget)
			or AngleDiff(heading, share.goal) <= AIM_SHARE_TOLERANCE) then
			return "ride"
		end
	end
	share.owner = weaponID
	share.ownerFrame = frame
	share.ownerSoft = soft and true or false
	-- in direct control unit_shooter_control.lua turns the torso as well, don't pull against it
	-- (the lane direction it publishes is 0, 0 once the player lets go)
	local laneX = Spring.GetUnitRulesParam(unitID, "shooter_lane_dir_x") or 0
	local laneZ = Spring.GetUnitRulesParam(unitID, "shooter_lane_dir_z") or 0
	if glideFrames and laneX == 0 and laneZ == 0 then
		AimShareGlide(sharedPiece, heading, speed, glideFrames)
	else
		AimShareTurn(sharedPiece, heading, speed)
	end
	return "own"
end

-- After WaitForTurn: is the piece really turned to within tolerance of this heading?
function AimShareOnTarget(sharedPiece, weaponID, heading)
	local _, isUser = GetUnitWeaponTarget(unitID, weaponID)
	if isUser then return true end
	return AngleDiff(heading, GetAimShare(sharedPiece).goal) <= AIM_SHARE_TOLERANCE
end

-- A weapon that can't fire for now (no ammo, disabled, target in min range...) lets go.
function AimShareRelease(sharedPiece, weaponID)
	local share = aimShares[sharedPiece]
	if share and share.owner == weaponID then
		share.owner = nil
	end
end

-- Nobody is aiming any more (used by the restore-to-centre threads).
function AimShareReset(sharedPiece)
	local share = aimShares[sharedPiece]
	if share then share.owner = nil end
end
