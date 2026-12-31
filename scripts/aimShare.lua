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
-- Player-ordered targets (attack orders, direct control) keep the old behaviour: they
-- always take the piece and are never held back.

local AIM_SHARE_TOLERANCE = math.rad(8)
local AIM_SHARE_CLAIM_FRAMES = 45 -- an owner that has not re-aimed for this long lets go
local AIM_SHARE_CLOSER_TAKEOVER = 0.6 -- a weapon whose target is this much closer than the
                                      -- owner's takes the piece over (deal with the nearest threat)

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

-- Call from AimWeapon before turning anything. Returns:
--   "own"  this weapon owns the piece and has started turning it to heading
--   "ride" another weapon owns it and is already aiming close enough to this target
--   false  another weapon owns it and aims elsewhere: return false from AimWeapon
-- soft = true for a weapon that should never hold the piece against others (sight cone).
function AimShareClaim(sharedPiece, weaponID, heading, speed, soft)
	local share = GetAimShare(sharedPiece)
	local frame = GetGameFrame()
	local _, isUser = GetUnitWeaponTarget(unitID, weaponID)
	local owner = share.owner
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
	share.owner = weaponID
	share.ownerFrame = frame
	share.ownerSoft = soft and true or false
	AimShareTurn(sharedPiece, heading, speed)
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
