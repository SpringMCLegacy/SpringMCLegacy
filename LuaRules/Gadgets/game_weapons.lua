function gadget:GetInfo()
	return {
		name 	= "Game - Weapons",
		desc 	= "Weapon and special ammo behaviours",
		author 	= "FLOZi (C. Lawrence)",
		date 	= "25/07/25", -- Though just a refactor of code from a span of many years
		license = "GNU GPL, v2 or later",
		layer 	= 4, -- after game_radar
		enabled = true,
	}
end

if (gadgetHandler:IsSyncedCode()) then
-- SYNCED
-- Localisations
-- SyncedRead
local GetGameFrame						= Spring.GetGameFrame
local GetProjectilePosition 			= Spring.GetProjectilePosition
local GetProjectileTarget				= Spring.GetProjectileTarget
local GetProjectileVelocity				= Spring.GetProjectileVelocity
local GetUnitDefID						= Spring.GetUnitDefID
local GetUnitIsDead						= Spring.GetUnitIsDead
local GetUnitLastAttackedPiece			= Spring.GetUnitLastAttackedPiece
local GetUnitPosition					= Spring.GetUnitPosition
local GetUnitRulesParam					= Spring.GetUnitRulesParam
local GetUnitSensorRadius				= Spring.GetUnitSensorRadius
local GetUnitSeparation					= Spring.GetUnitSeparation
local GetUnitTeam						= Spring.GetUnitTeam
local GetUnitVelocity					= Spring.GetUnitVelocity
local GetUnitWeaponHaveFreeLineOfFire 	= Spring.GetUnitWeaponHaveFreeLineOfFire
local GetUnitWeaponState 				= Spring.GetUnitWeaponState
local GetTeamInfo						= Spring.GetTeamInfo
local ValidUnitID						= Spring.ValidUnitID
-- SyncedCtrl
local DeleteProjectile					= Spring.DeleteProjectile
local SetProjectileCollision 			= Spring.SetProjectileCollision
local SetProjectileIgnoreTrackingError 	= Spring.SetProjectileIgnoreTrackingError
local SetProjectileTarget				= Spring.SetProjectileTarget
local SetUnitRulesParam					= Spring.SetUnitRulesParam
local SetUnitSensorRadius				= Spring.SetUnitSensorRadius
local SetUnitWeaponState 				= Spring.SetUnitWeaponState
local SpawnProjectile					= Spring.SpawnProjectile
-- GG
local DelayCall							= GG.Delay.DelayCall

-- Constants
local ARROW_CLUSTER_ID = WeaponDefNames["arrowiv_cluster"].id
local FRAME_FUDGE = 16
local GAUSS_ID = WeaponDefNames["gauss"].id
local NARC_ID = WeaponDefNames["narc"].id
local NARC_DURATION = 30 * 30 -- 30 seconds
Spring.SetGameRulesParam("NARC_DURATION", NARC_DURATION)
local PPC_DURATION = 5 * 30 -- 5 seconds
local NPPC_DURATION = 10 * 30 -- 10 seconds, for the Orbital Uplink's Naval PPC
local PPC_ACCURACY = 1.75 -- 75% less accuracy, oof
local PPC_IDS = {}
for weaponDefID, weaponDef in pairs(WeaponDefs) do
	if weaponDef.name:find("ppc") then -- TODO: cp.weaponclass instead?
		PPC_IDS[weaponDefID] = true
	end
end
GG.PPC_IDS = PPC_IDS
local SILVERBULLET_DEF = WeaponDefNames["silverbullet"]
local TAG_ID = WeaponDefNames["tag"].id
-- Lock-on missiles under ECM each fly to a place of their own, up to this far from the target
local ECM_SCATTER = 90 -- elmos
local NARC_SCATTER = 40 -- the same for NARC beacons, which come one at a time
local STEALTH_SPREAD = 1.5 -- shots at a mech with Stealth Armour on spread this much wider, 50% less accurate
-- weaponDefID = customParams, weapons that need a lock: LRM, ATM, MML, Streak SRM, NARC
local seekerWeapons = {}
for weaponDefID, weaponDef in pairs(WeaponDefs) do
	local cp = weaponDef.customParams
	if weaponDef.tracks and string.tobool(cp.jammable) and cp.weaponclass ~= "arrowiv" then
		seekerWeapons[weaponDefID] = cp
	end
end

-- Variables
local limbMults = {}
GG.limbMults = limbMults -- for scripts
local invincibleDefs = {}
local tracking = {}
local contTAG = {}
local arrows = {}
local newSeekers = {} -- [proID] = {ownerID, weaponDefID}, looked at on the next frame
local seekers = {} -- [proID] = {targetID, ownerID, ammo = "homing" or nil, jammed}, lock-on missiles in flight

local ppcEmits = {}
local ppcSensorTypes = {"radarJammer"} -- "radar", "seismic", 
local unitSensorRadii = {} -- unitSensorRadii[unitID] = {radar = a, seismic = b ...}
local unitWeaponAccuracies = {} -- unitWeaponAccuracys[unitID] = {[1] = a, [2] = b, ...}
local ppcUnits = {} -- ppcUnits[unitID] = gameframe
GG.ppcUnits = ppcUnits -- for game_radar
local artemisUnits = {} -- [unitID][weaponType] = true
GG.artemisUnits = artemisUnits
local emiUnits = {} -- unitID = true, PPCs with EMI Overcharge
local spreadUnits = {} -- spreadUnits[unitID] = {[weapNum] = sprayAngle before the Stealth Armour penalty}

local lbx = {}
local silverBulletUnits = {}
local airTargets = {}
GG.airTargets = airTargets

local unitSpecialAmmos = {} -- [unitID][weaponType] = ammoName
GG.unitSpecialAmmos = unitSpecialAmmos -- for Thunder spawning
local unitArmours = {} -- unitID = true

-- helper functions for LUS
local function IsUnitJammed(unitID) -- covered by friendly ECM or its own Stealth Armour
	return GG.stealthActive[unitID] or GG.GetUnitUnderJammer(unitID) or false
end

-- a beacon under ECM stays on the unit, but is silent until it leaves the ECM
local function IsUnitNARCed(unitID)
	return (GetUnitRulesParam(unitID, "NARC") or 0) > 0 and not IsUnitJammed(unitID)
end
GG.IsUnitNARCed = IsUnitNARCed

local function IsUnitTAGed(unitID)
	return (GetUnitRulesParam(unitID, "TAG") or 0) + FRAME_FUDGE >= GetGameFrame()
end
GG.IsUnitTAGed = IsUnitTAGed

-- Does ECM keep this unit's lock-on missiles from tracking the target? Either the target is covered,
-- or the shooter is a mech inside an enemy bubble. A TAG only helps ammo that homes on it.
local function IsLockJammed(unitID, targetID, weaponClass)
	if not IsUnitJammed(targetID) and not (unitID and GG.mechCache[GetUnitDefID(unitID) or -1] and GG.GetUnitUnderECCM(unitID)) then
		return false
	end
	local ammos = unitID and weaponClass and unitSpecialAmmos[unitID]
	local ammo = ammos and ammos[weaponClass]
	return not (ammo == "homing" and IsUnitTAGed(targetID)) and not (ammo == "arad" and GG.jammerCache[targetID])
end
GG.IsLockJammed = IsLockJammed

local function IsImmuneToECM(cp, unitID, targetID) -- MMLs switch to short range missiles, which don't lock on
	local dist = cp.ecmminrange and GetUnitSeparation(unitID, targetID, true)
	return dist and dist <= tonumber(cp.ecmminrange) or false
end

-- For BlockShot of the unit scripts: shows on both units whether the missiles have a lock. They fire either way.
local function NoteMissileLock(unitID, weaponDefID, targetID)
	local cp = seekerWeapons[weaponDefID]
	if cp and IsLockJammed(unitID, targetID, cp.weaponclass) and not IsImmuneToECM(cp, unitID, targetID) then
		SetUnitRulesParam(unitID, "MISSILE_TARGET_JAMMED", GetGameFrame(), {inlos = true})
	else
		SetUnitRulesParam(targetID, "ENEMY_MISSILE_LOCK", GetGameFrame(), {inlos = true})
	end
end
GG.NoteMissileLock = NoteMissileLock

-- Shots at a mech with its Stealth Armour on spread wider. For BlockShot, which comes before every salvo:
-- targetID nil or any other target takes the penalty off again. It goes on the spray angle, since a moving
-- shooter's "accuracy" is the weaponDef's and can't be changed; a and s are the usual errors of aim and
-- spray, and both together come out STEALTH_SPREAD times as wide.
local function StealthPenalty(unitID, weapNum, weaponDefID, targetID)
	local spread = spreadUnits[unitID]
	local before = spread and spread[weapNum]
	if targetID and GG.stealthActive[targetID] then
		if before then return end
		local a = GetUnitWeaponState(unitID, weapNum, "accuracy") or WeaponDefs[weaponDefID].accuracy
		local s = GetUnitWeaponState(unitID, weapNum, "sprayAngle") or 0
		local m2 = STEALTH_SPREAD * STEALTH_SPREAD
		spreadUnits[unitID] = spread or {}
		spreadUnits[unitID][weapNum] = s
		SetUnitWeaponState(unitID, weapNum, "sprayAngle", math.sqrt(m2 * s * s + (m2 - 1) * a * a))
	elseif before then
		spread[weapNum] = nil
		SetUnitWeaponState(unitID, weapNum, "sprayAngle", before)
	end
end
GG.StealthPenalty = StealthPenalty

local function EnableArmour(unitID, apply, armourType)
	unitArmours[unitID] = apply and armourType or nil
end
GG.EnableArmour = EnableArmour

local function EnableAmmo(unitID, apply, weaponType, ammoName, weapNum)
	unitSpecialAmmos[unitID] = unitSpecialAmmos[unitID] or {}
	unitSpecialAmmos[unitID][weaponType] = apply and ammoName or nil
end
GG.EnableAmmo = EnableAmmo

local function IsTargetArtemised(unitID, targetID, weaponType)
	if IsLockJammed(unitID, targetID) then return false end
	local info = GG.visionCache[GetUnitDefID(unitID)]-- TODO: might be better ways to do this now, only needs #ud.weapons
	if not info then return false end
	local dist = GetUnitSeparation(unitID, targetID)
	local rayTrace = GetUnitWeaponHaveFreeLineOfFire(unitID, info.sight, targetID)
	--Spring.Echo("Is target artemised?", artemisUnits[unitID], dist,GG.unitSectorRadii[unitID], rayTrace)
	return artemisUnits[unitID] and artemisUnits[unitID][weaponType] and (dist and dist <= GG.unitSectorRadii[unitID]) and rayTrace -- compare num with nil
end
GG.IsTargetArtemised = IsTargetArtemised

local function EnableArtemis(unitID, weaponType, tOrF)
	artemisUnits[unitID] = artemisUnits[unitID] or {}
	artemisUnits[unitID][weaponType] = tOrF
end
GG.EnableArtemis = EnableArtemis

local function EnableSilverBullet(unitID, tOrF)
	silverBulletUnits[unitID] = tOrF
end
GG.EnableSilverBullet = EnableSilverBullet
-----------------------------------------
-- PPC
-----------------------------------------
local function FinishPPC(unitID)
	if ppcUnits[unitID] and ppcUnits[unitID] <= GetGameFrame() then
		for _, sensorType in pairs(ppcSensorTypes) do
			SetUnitSensorRadius(unitID, sensorType, unitSensorRadii[unitID][sensorType])
		end
		for weapNum, accuracy in pairs(unitWeaponAccuracies[unitID]) do
			SetUnitWeaponState(unitID, weapNum, "accuracy", accuracy)
		end
		ppcUnits[unitID] = nil
		SetUnitRulesParam(unitID, "PPC_HIT", -1, {inlos = true})
		SetUnitRulesParam(unitID, "FXOFF", GG.stealthOn[unitID] and 1 or 0, {public = true})
		unitSensorRadii[unitID] = nil
		unitWeaponAccuracies[unitID] = nil
	end
end

local function ApplyPPC(unitID, unitDefID, duration)
	if not ppcUnits[unitID] then -- not yet under PPC effects
		unitSensorRadii[unitID] = {}
		for _, sensorType in pairs(ppcSensorTypes) do
			-- perks change radii so can't rely on unitdef values
			unitSensorRadii[unitID][sensorType] = GetUnitSensorRadius(unitID, sensorType)
			SetUnitSensorRadius(unitID, sensorType, 0) -- ECM disabled altogether
		end
		unitWeaponAccuracies[unitID] = {}
		local unitWeapons = UnitDefs[unitDefID].weapons
		for weapNum, info in pairs(unitWeapons) do
			local currAccuracy = GetUnitWeaponState(unitID, weapNum, "accuracy")
			unitWeaponAccuracies[unitID][weapNum] = currAccuracy
			SetUnitWeaponState(unitID, weapNum, "accuracy", currAccuracy * PPC_ACCURACY)
		end
	end
	local delay = math.floor((GetUnitRulesParam(unitID, "insulation") or 1) * (duration or PPC_DURATION))
	-- a PPC hit doesn't cut short what is left of a Naval PPC's
	ppcUnits[unitID] = math.max(ppcUnits[unitID] or 0, GetGameFrame() + delay)
	SetUnitRulesParam(unitID, "PPC_HIT", ppcUnits[unitID], {inlos = true})
	SetUnitRulesParam(unitID, "FXOFF", 1, {public = true})
	DelayCall(FinishPPC, {unitID}, delay)
end
GG.ApplyPPC = ApplyPPC

local function EnableEMI(unitID, tOrF)
	emiUnits[unitID] = tOrF or nil
end
GG.EnableEMI = EnableEMI

-- a PPC fired inside its minimum range with the Inhibitor Override: EMI Overcharge hits the shooter too
local function InhibitorBacklash(unitID, unitDefID)
	if emiUnits[unitID] then ApplyPPC(unitID, unitDefID) end
end
GG.InhibitorBacklash = InhibitorBacklash

-- Small sparks that dance across units under EMI
local SPARK_EVERY = 3 -- frames between two rounds of sparks on a unit
local SPARKS = 2 -- in a round
local SPARK_SIZE = 9 -- elmos a spark reaches at most, to each side
local pieceLists = {} -- unitDefID -> pieces with something to hit, no flares and the like
local function SparkPieces(unitID, unitDefID)
	local list = pieceLists[unitDefID]
	if not list then
		list = {}
		for name, piece in pairs(Spring.GetUnitPieceMap(unitID)) do
			local sx, sy, sz = Spring.GetUnitPieceCollisionVolumeData(unitID, piece)
			if sx and math.min(sx, sy, sz) > 2 and not name:find("flare") and not name:find("launchpoint") then
				list[#list + 1] = {piece, math.min(sx, sy, sz) * 0.5}
			end
		end
		table.sort(list, function(a, b) return a[1] < b[1] end) -- the same order for everyone
		pieceLists[unitDefID] = list
	end
	return list
end

local function Sparks(n)
	if not GG.LightningFX then return end
	for unitID in pairs(ppcUnits) do
		if (n + unitID) % SPARK_EVERY == 0 and ValidUnitID(unitID) and not GetUnitIsDead(unitID) and not Spring.GetUnitTransporter(unitID) then
			local list = SparkPieces(unitID, GetUnitDefID(unitID))
			for i = 1, SPARKS do
				local pick = list[1] and list[math.random(#list)]
				if pick then
					local x, y, z = Spring.GetUnitPiecePosDir(unitID, pick[1])
					-- from one spot on the outside of the piece to another close by
					local a = math.random() * 2 * math.pi
					local b = a + (math.random() < 0.5 and -1 or 1) * (0.5 + math.random() * 0.6)
					local r = pick[2] + 2
					local h = (math.random() - 0.5) * r
					GG.LightningFX("emi", x + math.cos(a) * r, y + h, z + math.sin(a) * r,
						x + math.cos(b) * (r + 1), y + h + (math.random() - 0.5) * 2 * SPARK_SIZE, z + math.sin(b) * (r + 1))
				end
			end
		end
	end
end

-----------------------------------------
-- Homing missiles (Smart LRM, Homing Arrow, ARAD LRM, AD Arrow)
-----------------------------------------
-- A lock-on missile that lost its lock to ECM: a place around the target of its own, which it keeps
local function Scatter(proID, targetID, radius)
	local x, _, z = GetUnitPosition(targetID)
	local angle = math.random() * 2 * math.pi
	local dist = (radius or ECM_SCATTER) * math.sqrt(math.random())
	x, z = x + math.cos(angle) * dist, z + math.sin(angle) * dist
	SetProjectileTarget(proID, x, Spring.GetGroundHeight(x, z) + (radius and 15 or 0), z)
end

local ArrowArcHome -- a homing Arrow already in flight found its TAG, see below

local function SetMissileTarget(proID, info)
	--Spring.Echo("SetMissileTarget", proID, info.targetID, info.ownerID, info.weaponclass, info.artemisOnly)
	if info.targetID and ValidUnitID(info.targetID) and not GetUnitIsDead(info.targetID) -- target is alive
    and info.ownerID and ValidUnitID(info.ownerID) and not GetUnitIsDead(info.ownerID) then -- owner is alive
		--Spring.Echo("SetMissileTarget", proID, UnitDefs[GetUnitDefID(info.targetID)].name, UnitDefs[GetUnitDefID(info.ownerID)].name, info.weaponclass, info.artemisOnly)
		if ((IsUnitNARCed(info.targetID) or IsUnitTAGed(info.targetID)) and not info.artemisOnly)
		or (info.artemisOnly and IsTargetArtemised(info.ownerID, info.targetID, info.weaponclass)) 
		or (info.arad or info.ad) then
			--Spring.Echo("Target is tagged", info.weaponclass, contTAG[proID] and "continuous lock" or "lock reaquired!")
			if info.arrow and not contTAG[proID] then ArrowArcHome(proID) end
			contTAG[proID] = true -- re-establish TAG if lost
			--SetProjectileTarget(proID, targetID)
			local _,_,_,_,_,_,x,y,z = GetUnitPosition(info.targetID, true, true)
			--Spring.Echo(x,y,z)
			local vx, vy, vz = GetUnitVelocity(info.targetID)
			SetProjectileTarget(proID, x+vx,y+vy+1.5,z+vz)
		elseif contTAG[proID] then -- continuous TAG up to here
			--Spring.Echo("Target TAG lost")
			contTAG[proID] = false
			if info.weaponclass ~= "arrowiv" and IsLockJammed(info.ownerID, info.targetID, info.weaponclass)
			or info.weaponclass == "arrowiv" and IsUnitJammed(info.targetID) then
				Scatter(proID, info.targetID)
			elseif info.weaponclass == "lrm" and not info.artemisOnly then -- like any other LRM
				SetProjectileIgnoreTrackingError(proID, false)
				SetProjectileTarget(proID, info.targetID, string.byte('u'))
				seekers[proID] = {targetID = info.targetID, ownerID = info.ownerID, ammo = "homing", weaponclass = "lrm"}
				arrows[proID] = nil
			else
				local x,y,z = GetUnitPosition(info.targetID)
				SetProjectileTarget(proID, x,y,z)
			end
		end
	else -- target is dead, stop tracking altogether
		arrows[proID] = nil
	end
end


local function ChangeMissile(proID, proOwnerID, wd, artemisOnly, lostTargetID)
	local targetType, targetID = GetProjectileTarget(proID)
	if lostTargetID then targetType, targetID = string.byte('u'), lostTargetID end -- it was sent astray by ECM
	if targetType == string.byte('u') then -- unit target, info is ID
		local weaponClass = wd.customParams.weaponclass
		local arad = GG.jammerCache[targetID] and unitSpecialAmmos[proOwnerID][weaponClass] == "arad"
		local ad = unitSpecialAmmos[proOwnerID][weaponClass] == "ad" and airTargets[targetID]
		if ((IsUnitNARCed(targetID) or IsUnitTAGed(targetID)) and not artemisOnly) 
		or (artemisOnly and IsTargetArtemised(proOwnerID, targetID, weaponClass)) 
		or (arad or ad) then
			local x,y,z = GetProjectilePosition(proID)
			local vx, vy, vz = GetProjectileVelocity(proID)
			local _,_,_, _,_,_,tx, ty, tz = GetUnitPosition(targetID, true, true)
			--Spring.Echo("Arrow detected a TAG!", vx,vy,vz)
			local newProID = SpawnProjectile(wd.id, {
				pos = {x,y,z},
				speed = {vx, vy, vz},
				["error"] = {0, 0, 0},
				spread = {0, 0, 0},
				owner = proOwnerID,
				team = GetUnitTeam(proOwnerID),
				tracking = 8000, --?
				ttl = 100,
				["end"] = {tx, ty, tz},
			})
			local info = {
				["targetID"] = targetID,
				["ownerID"] = proOwnerID,
				["weaponclass"] = wd.customParams.weaponclass,
				["artemisOnly"] = artemisOnly,
				["arad"] = arad,
				["ad"] = ad,
			}
			arrows[newProID] = info
			SetMissileTarget(newProID, info)
			SetProjectileIgnoreTrackingError(newProID, true)
			DeleteProjectile(proID)
			seekers[proID], newSeekers[proID] = nil, nil
			return true
		elseif weaponClass == "arrowiv" and unitSpecialAmmos[proOwnerID][weaponClass] == "homing" then
			-- nothing to home on yet: it flies like a plain Arrow until its target is TAGed
			arrows[proID] = {targetID = targetID, ownerID = proOwnerID, weaponclass = weaponClass, arrow = true}
		end
	end
end

-- Lock-on missiles in flight. The engine flies them to their target; under ECM they go astray, and find it
-- again when the ECM is gone. Homing LRMs switch to their guided version when the target is TAGed.
local function UpdateSeeker(proID, info)
	local targetID, ownerID = info.targetID, info.ownerID
	if not GetProjectilePosition(proID) or not ValidUnitID(targetID) or GetUnitIsDead(targetID) then
		seekers[proID] = nil
		return
	end
	if not (ownerID and ValidUnitID(ownerID)) then ownerID = nil end
	if info.ammo == "homing" and ownerID and (IsUnitTAGed(targetID) or IsUnitNARCed(targetID)) then
		if ChangeMissile(proID, ownerID, WeaponDefNames["lrm_guided"], nil, targetID) then return end
	end
	local jammed = IsLockJammed(ownerID, targetID, info.weaponclass)
	if jammed == (info.jammed or false) then return end
	info.jammed = jammed
	if jammed then
		Scatter(proID, targetID, info.weaponclass == "narc" and NARC_SCATTER)
	else
		SetProjectileTarget(proID, targetID, string.byte('u'))
	end
end

local function AddSeeker(proID, proOwnerID, weaponDefID)
	local cp = seekerWeapons[weaponDefID]
	if arrows[proID] then return end -- a guided one, looked after by SetMissileTarget
	local targetType, targetID = GetProjectileTarget(proID)
	if targetType ~= string.byte('u') or not GetProjectilePosition(proID) then return end
	if not (proOwnerID and ValidUnitID(proOwnerID)) then proOwnerID = nil end
	if proOwnerID and IsImmuneToECM(cp, proOwnerID, targetID) then return end
	local ammos = proOwnerID and unitSpecialAmmos[proOwnerID]
	seekers[proID] = {targetID = targetID, ownerID = proOwnerID, weaponclass = cp.weaponclass, ammo = ammos and ammos[cp.weaponclass]}
end

-----------------------------------------
-- Cluster weapons (LBX, SilverBullet, Cluster & Thunder Arrow)
-----------------------------------------
local function SpawnCluster(proID, proOwnerID, clusterWD, spray, sprayMult, vMult, down)
	local x,y,z = GetProjectilePosition(proID)
	local vx, vy, vz = GetProjectileVelocity(proID)
	local teamID = GetUnitTeam(proOwnerID)
	if down then
		vx = vx * 0.5
		vy = vy * 0.5
		vz = vz * 0.5
		local newProID = SpawnProjectile(ARROW_CLUSTER_ID, { -- TODO: unhardcode the name
			pos = {x,y,z},
			speed = {vx, vy * 0.1, vz},
			owner = proOwnerID,
			team = teamID,
		})
	end
	DeleteProjectile(proID)
	spray = math.ceil((spray or math.asin(clusterWD.sprayAngle) * 140) * (sprayMult or 1))
	vMult = vMult or 0.5
	-- spawn the cluster munuitions
	for i = 1, clusterWD.projectiles do
		SpawnProjectile(clusterWD.id, {
			pos = {x,y,z},
			speed = {(vx+math.random(-spray,spray))*vMult, (vy-math.random(spray))*vMult, (vz+math.random(-spray,spray))*vMult},
			owner = proOwnerID,
			team = teamID,
		})
	end	
end


function RangeToTarget(proID, proOwnerID, clusterWD, tx, tz, range2)
	if tracking[proID] then
		local x, _, z = GetProjectilePosition(proID)
		local dist2 = (x-tx)^2 + (z-tz)^2
		--Spring.Echo("RangeToTarget", dist2, range2)
		if dist2 < range2 then
			SpawnCluster(proID, proOwnerID, clusterWD, nil, 2.5, 0.25, true)
		else
			DelayCall(RangeToTarget, {proID, proOwnerID, clusterWD, tx, tz, range2}, 15)
		end
	end
end


-----------------------------------------
-- Arrow IV and Cruise Missile high arc (non-ADA Arrows)
-----------------------------------------
-- Every non-ADA Arrow (ArrowIV, and the ArrowIV_Guided that ChangeMissile spawns for
-- homing / ARAD ammo) is put under Lua move control when it is created and flown on a
-- vertical parabola from the launcher to the aim point. The parabola's slope at the aim
-- point is at least DIVE_ANGLE whatever the height difference, and it is lifted over
-- terrain on the way. Past the aim point the missile keeps its last velocity until it
-- hits something. Homing Arrows re-read their projectile target every frame
-- (SetMissileTarget keeps it on the TAGed / NARCed unit) and the arc bends towards it
-- without changing the dive at the end. ADArrow / A2AArrow and cluster bomblets are
-- left to the engine. Aidan, 2026-12-18: only ADA may target aircraft; all other Arrows
-- come down at 45 degrees or steeper.
-- Cruise Missiles climb straight up first, then fly one wide curve (a cubic Bezier: vertical where it leaves the
-- climb, CRUISE_DIVE where it lands) and carry on past the aim point as Arrows do. They land dead on, as before.
local ArrowArcWatch, ArrowArcCreated, ArrowArcDestroyed, ArrowArcFrame
do
	-- Tuning
	local DIVE_ANGLE      = math.rad(50)  -- minimum impact angle below horizontal (Aidan: 45 or steeper)
	local MIN_LAUNCH_TAN  = 0.3           -- never launch flatter than ~17 degrees, even at a target far below
	local MIN_ARC_FRAC    = 0.15          -- arc bulge at least this fraction of the horizontal distance
	local TERRAIN_CLEAR   = 40            -- elmos the arc keeps above the ground between launcher and target
	local TERRAIN_SAMPLES = 16
	local TAIL_FRAMES     = 120           -- frames a missile may fly on past its aim point before it is detonated
	local HOMING_BEND     = 0.08          -- share of the way an Arrow bends each frame towards a TAG it found in flight
	local LEAD_TARGETS    = true          -- unguided Arrows lead moving unit targets (the engine's own aim did too)

	-- Cruise Missile (the climb was 2500 elmos when the engine flew it)
	local CRUISE_CLIMB    = 1250          -- elmos straight up before it turns over
	local CRUISE_DIVE     = math.rad(80)  -- impact angle below horizontal, 90 would be straight down
	local CRUISE_ARC      = 0.28          -- how far the curve carries on upwards out of the climb, as a share of the distance
	local CRUISE_PLUNGE   = 0.5           -- how long and steep the plunge is, as a share of the distance
	local CRUISE_MIN_ARC  = 500           -- the least of either in elmos, for targets close by

	local DIVE_TAN = math.tan(DIVE_ANGLE)
	local CRUISE_DIVE_COT = 1 / math.tan(CRUISE_DIVE)

	-- Localised API (the rest are localised at the top of the file)
	local GetGroundHeight          = Spring.GetGroundHeight
	local GetUnitWeaponTarget      = Spring.GetUnitWeaponTarget
	local GetFeaturePosition       = Spring.GetFeaturePosition
	local SetProjectileMoveControl = Spring.SetProjectileMoveControl
	local SetProjectilePosition    = Spring.SetProjectilePosition
	local SetProjectileVelocity    = Spring.SetProjectileVelocity
	local SetProjectileTimeToLive  = Spring.SetProjectileTimeToLive

	local sqrt, max, min, random, pi, cos, sin = math.sqrt, math.max, math.min, math.random, math.pi, math.cos, math.sin

	local BYTE_UNIT    = string.byte('u')
	local BYTE_GROUND  = string.byte('g')
	local BYTE_FEATURE = string.byte('f')

	-- weaponDefID -> {guided = bool, cruise = bool, v0, vmax, acc}
	local arcDefs = {}
	for _, name in ipairs({"arrowiv", "arrowiv_guided", "cruisemissile"}) do
		local wd = WeaponDefNames[name]
		if wd then
			arcDefs[wd.id] = {
				guided = wd.tracks and true or false,
				cruise = name == "cruisemissile",
				v0     = max(wd.startvelocity or 0, 0.3),
				vmax   = max(wd.projectilespeed or 0, 1),
				acc    = max(wd.weaponAcceleration or 0, 0),
			}
		end
	end

	local arcPending = {} -- proID -> {ownerID, weaponDefID}, set up on the next GameFrame once other gadgets are done with it
	local arcArrows = {} -- proID -> flight state

	--------------------------------------------------------------------------------
	-- Helpers
	--------------------------------------------------------------------------------

	local function UnitAimPos(unitID)
		local _, _, _, _, _, _, ax, ay, az = GetUnitPosition(unitID, true, true)
		return ax, ay, az
	end

	-- Current aim point of a projectile, from its engine target
	local function ProjectileAimPoint(proID)
		local targetType, target = GetProjectileTarget(proID)
		if targetType == BYTE_UNIT then
			if ValidUnitID(target) then
				local x, y, z = UnitAimPos(target)
				return x, y, z, target
			end
		elseif targetType == BYTE_GROUND then
			if type(target) == "table" and (target[1] ~= 0 or target[3] ~= 0) then
				return target[1], target[2], target[3]
			end
		elseif targetType == BYTE_FEATURE then
			local x, y, z = GetFeaturePosition(target)
			if x then return x, y, z end
		end
		return nil
	end

	-- weapon number on the owner that fires this weaponDef (first match)
	local weapNumCache = {} -- unitDefID -> {weaponDefID -> num}
	local function OwnerWeaponNum(ownerID, weaponDefID)
		local unitDefID = ownerID and GetUnitDefID(ownerID)
		if not unitDefID then return nil end
		local cache = weapNumCache[unitDefID]
		if not cache then
			cache = {}
			for num, w in ipairs(UnitDefs[unitDefID].weapons) do
				if not cache[w.weaponDef] then cache[w.weaponDef] = num end
			end
			weapNumCache[unitDefID] = cache
		end
		return cache[weaponDefID]
	end

	-- y(u) = y0 + h*u + 4*A*u*(1-u), u = horizontal fraction of the way to the aim point
	-- slope at the aim point = (h - 4A)/D, which DIVE_TAN bounds from below.
	local function ArcBulge(x0, y0, z0, dx, dz, D, h)
		local A = max((h + D * DIVE_TAN) / 4, (D * MIN_LAUNCH_TAN - h) / 4, D * MIN_ARC_FRAC)
		-- lift the arc over any hill between launcher and target
		for i = 1, TERRAIN_SAMPLES - 1 do
			local u = i / TERRAIN_SAMPLES
			local gy = GetGroundHeight(x0 + dx * u, z0 + dz * u)
			local need = (gy + TERRAIN_CLEAR - (y0 + h * u)) / (4 * u * (1 - u))
			if need > A then A = need end
		end
		return A
	end

	local function ArcLengthEstimate(D, h, A)
		local len, steps = 0, 8
		local px, py = 0, 0
		for i = 1, steps do
			local u = i / steps
			local x, y = D * u, h * u + 4 * A * u * (1 - u)
			len = len + sqrt((x - px)^2 + (y - py)^2)
			px, py = x, y
		end
		return len
	end

	local function FlightFrames(info, len)
		-- time to cover len while accelerating v0 -> vmax at acc
		local v0, vmax, acc = info.v0, info.vmax, info.acc
		if acc <= 0 then return len / v0 end
		local tAcc = (vmax - v0) / acc
		local dAcc = (v0 + vmax) * 0.5 * tAcc
		if len <= dAcc then
			return (-v0 + sqrt(v0 * v0 + 2 * acc * len)) / acc
		end
		return tAcc + (len - dAcc) / vmax
	end

	-- Where a flight is at u (0 = start of the arc, 1 = aim point)
	local function ArcPos(a, u)
		if a.cruise then
			local w = 1 - u
			local s = u * u * (3 * w * a.back + u) -- share of the way there: the control points are at 0, 0, back and 1
			return a.x0 + a.dx * s,
			       a.y0 + 3 * u * w * (w * a.up + u * a.down) + u * u * u * a.h,
			       a.z0 + a.dz * s
		end
		-- homing offset fades in with smoothstep so the dive angle at u = 1 is unchanged
		local s = u * u * (3 - 2 * u)
		return a.x0 + a.dx * u + a.ox * s,
		       a.y0 + a.h * u + 4 * a.A * u * (1 - u) + a.oy * s,
		       a.z0 + a.dz * u + a.oz * s
	end

	-- elmos flown per unit of u
	local function ArcRate(a, u)
		local run, slope = a.D, nil
		if a.cruise then
			local w = 1 - u
			run = a.D * 3 * u * (2 * w * a.back + u * (1 - a.back))
			slope = 3 * (w * w * a.up + 2 * u * w * (a.down - a.up) + u * u * (a.h - a.down))
		else
			slope = a.h + 4 * a.A * (1 - 2 * u)
		end
		return max(sqrt(run * run + slope * slope), 1)
	end

	--------------------------------------------------------------------------------
	-- Setup
	--------------------------------------------------------------------------------

	local function SetupCruise(proID, def, x0, y0, z0, tx, ty, tz)
		local dx, dz = tx - x0, tz - z0
		local D = sqrt(dx * dx + dz * dz)
		y0 = y0 + CRUISE_CLIMB
		local a = {
			cruise = true, def = def,
			x0 = x0, y0 = y0, z0 = z0, -- top of the climb, where the arc starts
			dx = dx, dz = dz, D = D, h = ty - y0,
			climb = CRUISE_CLIMB,      -- elmos of it left
			u = 0, v = def.v0,
			px = x0, py = y0 - CRUISE_CLIMB, pz = z0,
			vx = 0, vy = 0, vz = 0,
			tail = 0,
		}
		-- heights of the two control points over y0
		a.up = max(D * CRUISE_ARC, CRUISE_MIN_ARC)
		a.down = max(D * CRUISE_PLUNGE, CRUISE_MIN_ARC) + max(a.h, 0)
		local lift = 0 -- over any hill on the way
		a.back = 1 - min((a.down - a.h) * CRUISE_DIVE_COT / max(D, 1), 0.5)
		for i = 1, TERRAIN_SAMPLES - 1 do
			local u = i / TERRAIN_SAMPLES
			local x, y, z = ArcPos(a, u)
			lift = max(lift, (GetGroundHeight(x, z) + TERRAIN_CLEAR - y) / (3 * u * (1 - u)))
		end
		a.up, a.down = a.up + lift, a.down + lift
		a.back = 1 - min((a.down - a.h) * CRUISE_DIVE_COT / max(D, 1), 0.5)

		local len = CRUISE_CLIMB
		for i = 0, 15 do len = len + ArcRate(a, (i + 0.5) / 16) / 16 end
		SetProjectileTimeToLive(proID, math.ceil(FlightFrames(def, len)) + TAIL_FRAMES)
		arcArrows[proID] = a
	end

	local function SetupArrow(proID, ownerID, weaponDefID)
		local def = arcDefs[weaponDefID]
		local x0, y0, z0 = GetProjectilePosition(proID)
		if not x0 then return end
		local tx, ty, tz, targetUnitID = ProjectileAimPoint(proID)
		if not tx then
			-- engine gave no usable target: fall back to the launcher's own target
			local weapNum = OwnerWeaponNum(ownerID, weaponDefID)
			if weapNum and ValidUnitID(ownerID) then
				local tType, _, target = GetUnitWeaponTarget(ownerID, weapNum)
				if tType == 1 and ValidUnitID(target) then
					tx, ty, tz = UnitAimPos(target)
					targetUnitID = target
				elseif tType == 2 and type(target) == "table" then
					tx, ty, tz = target[1], target[2], target[3]
				end
			end
		end
		if not tx then
			SetProjectileMoveControl(proID, false) -- leave it to the engine
			return
		end

		if def.cruise then
			-- where its side sees the target (a radar blip is off), as it was at launch
			if targetUnitID then
				local x, _, z = CallAsTeam(Spring.GetProjectileTeamID(proID), GetUnitPosition, targetUnitID)
				if x then tx, tz = x, z end
				ty = GetGroundHeight(tx, tz)
			end
			SetupCruise(proID, def, x0, y0, z0, tx, ty, tz)
			return
		end

		if not def.guided then
			local dist = sqrt((tx - x0)^2 + (ty - y0)^2 + (tz - z0)^2)
			-- lead a moving unit target by the expected flight time
			if LEAD_TARGETS and targetUnitID then
				local vx, vy, vz = GetUnitVelocity(targetUnitID)
				if vx then
					local Dg = sqrt((tx - x0)^2 + (tz - z0)^2)
					local A = ArcBulge(x0, y0, z0, tx - x0, tz - z0, Dg, ty - y0)
					local t = FlightFrames(def, ArcLengthEstimate(Dg, ty - y0, A))
					tx, tz = tx + vx * t, tz + vz * t
					ty = max(ty + vy * t, GetGroundHeight(tx, tz))
				end
			end
			-- launcher inaccuracy (keeps the PPC accuracy penalty)
			local accuracy = WeaponDefs[weaponDefID].accuracy or 0
			local weapNum = OwnerWeaponNum(ownerID, weaponDefID)
			if weapNum and ValidUnitID(ownerID) then
				accuracy = GetUnitWeaponState(ownerID, weapNum, "accuracy") or accuracy
			end
			if targetUnitID and GG.stealthActive[targetUnitID] then accuracy = accuracy * STEALTH_SPREAD end
			if accuracy > 0 then
				local r = accuracy * dist * sqrt(random())
				local a = random() * 2 * pi
				tx, tz = tx + r * cos(a), tz + r * sin(a)
				ty = max(ty, GetGroundHeight(tx, tz))
			end
		end

		local dx, dz = tx - x0, tz - z0
		local D = sqrt(dx * dx + dz * dz)
		if D < 1 then
			SetProjectileMoveControl(proID, false)
			return
		end
		local h = ty - y0
		local A = ArcBulge(x0, y0, z0, dx, dz, D, h)
		local frames = FlightFrames(def, ArcLengthEstimate(D, h, A))
		-- keep the engine from timing it out mid-arc (ttl also drives the trail CEG)
		SetProjectileTimeToLive(proID, math.ceil(frames) + TAIL_FRAMES)

		arcArrows[proID] = {
			guided = def.guided, def = def,
			x0 = x0, y0 = y0, z0 = z0,
			dx = dx, dz = dz, D = D, h = h, A = A,
			tx = tx, ty = ty, tz = tz, -- aim point the arc was built for
			ox = 0, oy = 0, oz = 0,    -- homing offset of the current aim point from it
			u = 0, v = def.v0,
			px = x0, py = y0, pz = z0,
			vx = 0, vy = 0, vz = 0,
			tail = 0,
		}
	end

	--------------------------------------------------------------------------------
	-- Flight
	--------------------------------------------------------------------------------

	local function StepArrow(proID, a)
		if a.u >= 1 then
			-- past the aim point: carry on in a straight line until something is hit
			a.tail = a.tail + 1
			if a.tail > TAIL_FRAMES then
				SetProjectileCollision(proID)
				arcArrows[proID] = nil
				return
			end
			local nx, ny, nz = a.px + a.vx, a.py + a.vy, a.pz + a.vz
			SetProjectilePosition(proID, nx, ny, nz)
			SetProjectileVelocity(proID, a.vx, a.vy, a.vz)
			a.px, a.py, a.pz = nx, ny, nz
			return
		end

		if a.guided then
			local cx, cy, cz = ProjectileAimPoint(proID)
			if cx then
				local bend = a.bend and HOMING_BEND or 1
				a.ox = a.ox + (cx - a.tx - a.ox) * bend
				a.oy = a.oy + (cy - a.ty - a.oy) * bend
				a.oz = a.oz + (cz - a.tz - a.oz) * bend
			end
		end

		local def = a.def
		a.v = min(def.vmax, a.v + def.acc)

		local dist = a.v
		if a.climb then -- Cruise Missile, still going straight up
			if a.climb > dist then
				a.climb = a.climb - dist
				local ny = a.y0 - a.climb
				SetProjectilePosition(proID, a.x0, ny, a.z0)
				SetProjectileVelocity(proID, 0, dist, 0)
				a.py = ny
				return
			end
			dist = dist - a.climb
			a.climb = nil
		end

		-- advance u so the missile covers dist elmos along the arc this frame
		local uMid = min(1, a.u + 0.5 * dist / ArcRate(a, a.u))
		local u = a.u + dist / ArcRate(a, uMid)

		local nx, ny, nz
		if u >= 1 then
			nx, ny, nz = ArcPos(a, 1)
			u = 1
		else
			nx, ny, nz = ArcPos(a, u)
		end
		local vx, vy, vz = nx - a.px, ny - a.py, nz - a.pz
		if u >= 1 then
			-- keep full speed along the final dive direction for the tail
			local len = sqrt(vx * vx + vy * vy + vz * vz)
			if len > 0.01 then
				local k = a.v / len
				vx, vy, vz = vx * k, vy * k, vz * k
			end
		end
		SetProjectilePosition(proID, nx, ny, nz)
		-- velocity points along the arc: it orients the model and the engine sweeps
		-- pos -> pos + velocity for unit / feature hits this frame
		SetProjectileVelocity(proID, vx, vy, vz)
		a.u = u
		a.px, a.py, a.pz = nx, ny, nz
		a.vx, a.vy, a.vz = vx, vy, vz
	end


	function ArrowArcWatch()
		for weaponDefID in pairs(arcDefs) do
			Script.SetWatchProjectile(weaponDefID, true)
		end
	end

	-- take it off the engine's flight model now; the arc is built on the next GameFrame,
	-- once ChangeMissile / Shooter Control have finished retargeting or replacing it
	function ArrowArcCreated(proID, ownerID, weaponDefID)
		if not arcDefs[weaponDefID] then return end
		SetProjectileMoveControl(proID, true)
		arcPending[proID] = {ownerID, weaponDefID}
	end

	-- a plain Arrow with homing ammo: from now on it follows its projectile target
	function ArrowArcHome(proID)
		local a = arcArrows[proID]
		if a and not a.guided then a.guided, a.bend = true, true end
	end

	function ArrowArcDestroyed(proID)
		arcPending[proID] = nil
		arcArrows[proID] = nil
	end

	function ArrowArcFrame()
		for proID, p in pairs(arcPending) do
			arcPending[proID] = nil
			SetupArrow(proID, p[1], p[2])
		end
		for proID, a in pairs(arcArrows) do
			if GetProjectilePosition(proID) then
				StepArrow(proID, a)
			else
				arcArrows[proID] = nil
			end
		end
	end
end

------------------------------------------
-- Missile interception: AMS, LAMS and the LAB (Laser Anti-Bombardment System)
------------------------------------------
-- The numbers are in LuaRules/Configs/interception.lua. The engine never fires any of these (interceptor = 2, and
-- nothing is targetable = 2): it finds a new target only twice a second.
-- AMS and LAMS: every gun takes the nearest enemy missile nobody is shooting at, turns to it (AimAMS in the unit
-- scripts, which also say whether the gun works), leads it and fires a shell. A missile is destroyed only when a shell
-- gets to it. LAMS, and AMS with the Laser AMS module, fire beams, which get there at once.
-- LAB: aimed (AimBeam in scripts/Turret.lua), drawn and scored here altogether.
local InterceptCreated, InterceptDestroyed, InterceptUnit, InterceptWatch, InterceptFrame
do
	local CONFIG = VFS.Include("LuaRules/Configs/interception.lua", nil, VFS.ZIP)
	local LAB = CONFIG.lab
	local MIN_AGE = 2		-- frames a missile has to be in the air before it is shot at
	local UNIT_RADIUS = 25	-- a missile arrives this far from its target's middle
	local SHELL_SPEED = WeaponDefNames["ams"].projectilespeed
	local TARGET_UNIT = string.byte("u")
	local BEAM_FRAMES = 2	-- how long a beam drawn here lasts, it is drawn anew every frame

	local GetGroundHeight		= Spring.GetGroundHeight
	local GetProjectileTeamID	= Spring.GetProjectileTeamID
	local GetUnitIsStunned		= Spring.GetUnitIsStunned
	local GetUnitPiecePosDir	= Spring.GetUnitPiecePosDir
	local CallAsUnit			= Spring.UnitScript.CallAsUnit
	local random, sqrt, ceil, huge = math.random, math.sqrt, math.ceil, math.huge
	local TARGET_PROJECTILE, TARGET_GROUND = string.byte("p"), string.byte("g")

	local guns = {}			-- [weaponDefID] = "ams" or "lams"
	local unitGuns = {}		-- [unitDefID] = {{weapon number, weaponDefID, "ams" or "lams"}, ...}
	local missileDefs = {}	-- [weaponDefID] = {arrow}
	local strikeDefs = {}	-- [weaponDefID] = "naval" or "cruise", for the LAB
	local labDefs = {}		-- [unitDefID] = weapon number
	local LAMS_ID, LAB_ID = WeaponDefNames["lams"].id, WeaponDefNames["lab"].id

	local missiles = {}		-- [proID] = {ally, arrow, born, hits, claimed = frame until which a shell is on its way}
	local shells = {}		-- [proID] = {ally, config, x, y, z}
	local gunners = {}		-- [unitID] = {ally, guns = {{weapon, defID, kind, range, next = frame}, ...}}
	local strikes = {}		-- [proID] = {team, kind, burnt = {[labID] = true}}
	local labs = {}			-- [unitID] = state of a LAB
	local laserAMS = {}		-- [unitID] = true: has the Laser AMS module
	GG.laserAMS = laserAMS
	local drawing = false	-- a beam is being made here

	for id, wd in pairs(WeaponDefs) do
		if wd.name == "ams" or wd.name == "hams" then
			guns[id] = "ams"
		elseif wd.name == "lams" then
			guns[id] = "lams"
		elseif wd.name == "cruisemissile" then
			strikeDefs[id] = "cruise"
		elseif wd.name == "nac10" or wd.name == "nac40" or wd.name == "nppc" then
			strikeDefs[id] = "naval"
		elseif wd.type == "MissileLauncher" or wd.type == "StarburstLauncher" then
			missileDefs[id] = {
				arrow = wd.name == "arrowiv" or wd.name == "arrowiv_guided" or wd.name == "adarrow" or wd.name == "a2aarrow",
			}
		end
	end
	for id, ud in pairs(UnitDefs) do
		for i, weapon in ipairs(ud.weapons) do
			if guns[weapon.weaponDef] then
				unitGuns[id] = unitGuns[id] or {}
				table.insert(unitGuns[id], {i, weapon.weaponDef, guns[weapon.weaponDef]})
			elseif weapon.weaponDef == LAB_ID then
				labDefs[id] = i
			end
		end
	end

	local allyTeams = {}
	local function AllyTeam(teamID)
		if not allyTeams[teamID] then allyTeams[teamID] = select(6, GetTeamInfo(teamID)) end
		return allyTeams[teamID]
	end

	local function PlayShot(unitID, state, config, n)
		if n < (state.nextSound or 0) then return end
		state.nextSound = n + config.soundGap
		GG.PlaySoundAtUnit(unitID, config.sound, config.volume)
	end

	local function DrawBeam(weaponDefID, unitID, x1, y1, z1, x2, y2, z2)
		local alpha = 255 * WeaponDefs[weaponDefID].intensity
		drawing = true
		local proID = SpawnProjectile(weaponDefID, {
			pos = {x1, y1, z1},
			["end"] = {x2, y2, z2},
			ttl = BEAM_FRAMES,
			startAlpha = alpha,
			endAlpha = alpha,
			owner = unitID,
			team = GetUnitTeam(unitID),
		})
		drawing = false
		return proID
	end

	function InterceptCreated(proID, ownerID, weaponDefID)
		if drawing then return end
		local def = missileDefs[weaponDefID]
		if def then
			missiles[proID] = {ally = AllyTeam(GetProjectileTeamID(proID)), arrow = def.arrow, born = GetGameFrame(), hits = 0, claimed = 0}
		elseif strikeDefs[weaponDefID] then
			strikes[proID] = {team = GetProjectileTeamID(proID), kind = strikeDefs[weaponDefID], burnt = {}}
		end
	end

	function InterceptDestroyed(proID)
		missiles[proID] = nil
		shells[proID] = nil
		strikes[proID] = nil
	end

	-- without a unitDefID: the unit is gone
	function InterceptUnit(unitID, unitDefID)
		laserAMS[unitID] = nil
		gunners[unitID] = nil
		if unitDefID and unitGuns[unitDefID] then
			local list = {}
			for i, gun in ipairs(unitGuns[unitDefID]) do
				list[i] = {weapon = gun[1], defID = gun[2], kind = gun[3], range = WeaponDefs[gun[2]].range, next = 0}
			end
			gunners[unitID] = list
		end
		labs[unitID] = unitDefID and labDefs[unitDefID] and {weapon = labDefs[unitDefID]} or nil
	end

	-- the Laser AMS module (LuaRules/Configs/perk_defs.lua)
	function GG.EnableLaserAMS(unitID, enable)
		laserAMS[unitID] = enable or nil
	end

	function InterceptWatch()
		for _, defs in ipairs({guns, missileDefs, strikeDefs}) do
			for weaponDefID in pairs(defs) do Script.SetWatchProjectile(weaponDefID, true) end
		end
	end

	-- the blast of an Arrow or anything bigger would still reach the ground, so only the effect is left of it
	local function BlowUp(proID, effect)
		local x, y, z = GetProjectilePosition(proID)
		DeleteProjectile(proID)
		if x and GG.ExplosionFX then GG.ExplosionFX(effect, x, y, z) end
	end

	-- where the missiles are, how fast they move, and when they arrive (nobody shoots at one it can't get to in time)
	local function MoveMissiles(n)
		for proID, m in pairs(missiles) do
			local x, y, z = GetProjectilePosition(proID)
			if not x then
				missiles[proID] = nil
			else
				m.ox, m.oy, m.oz = m.x or x, m.y or y, m.z or z
				m.x, m.y, m.z = x, y, z
				m.vx, m.vy, m.vz = x - m.ox, y - m.oy, z - m.oz
				m.eta = nil
			end
		end
	end

	local function Arrival(proID, m)
		if not m.eta then
			local kind, target = GetProjectileTarget(proID)
			local tx, ty, tz
			if kind == TARGET_GROUND then
				tx, ty, tz = target[1], target[2], target[3]
			elseif kind == TARGET_UNIT then
				local _
				_, _, _, tx, ty, tz = GetUnitPosition(target, true)
			end
			local speed = sqrt(m.vx * m.vx + m.vy * m.vy + m.vz * m.vz)
			m.eta = tx and speed > 0 and (sqrt((m.x - tx) ^ 2 + (m.y - ty) ^ 2 + (m.z - tz) ^ 2) - UNIT_RADIUS) / speed or huge
		end
		return m.eta
	end

	-- the blow a missile takes from a shell or a beam
	local function HitMissile(proID, m, config)
		m.hits = m.hits + 1
		if m.arrow then
			if m.hits >= config.arrowHits then
				missiles[proID] = nil
				BlowUp(proID, "he_large")
			end
		else
			missiles[proID] = nil
			SetProjectileCollision(proID)
		end
	end

	-- a shell hits the first enemy missile that it comes within radius of
	local function MoveShells()
		for shellID, s in pairs(shells) do
			local x, y, z = GetProjectilePosition(shellID)
			if x then
				local best, bestT
				for proID, m in pairs(missiles) do
					if m.ally ~= s.ally then
						local radius = m.arrow and s.config.arrowRadius or s.config.radius
						-- both move in a straight line during the frame: when are they closest?
						local rx, ry, rz = s.x - m.ox, s.y - m.oy, s.z - m.oz
						local ux, uy, uz = x - m.x - rx, y - m.y - ry, z - m.z - rz
						local uu = ux * ux + uy * uy + uz * uz
						local t = uu > 0 and -(rx * ux + ry * uy + rz * uz) / uu or 0
						t = t < 0 and 0 or t > 1 and 1 or t
						rx, ry, rz = rx + ux * t, ry + uy * t, rz + uz * t
						if rx * rx + ry * ry + rz * rz < radius * radius and (not best or t < bestT) then
							best, bestT = proID, t
						end
					end
				end
				s.x, s.y, s.z = x, y, z
				if best then
					shells[shellID] = nil
					HitMissile(best, missiles[best], s.config)
					SetProjectileCollision(shellID)
				end
			else
				shells[shellID] = nil
			end
		end
	end

	-- the ground in the way of a shot
	local function Blocked(x, y, z, tx, ty, tz)
		for i = 1, 5 do
			local f = i / 6
			if GetGroundHeight(x + (tx - x) * f, z + (tz - z) * f) > y + (ty - y) * f then return true end
		end
	end

	local function FireGun(unitID, gun, config, laser, best, env, n, ally)
		local m = missiles[best]
		local speed = WeaponDefs[gun.defID].projectilespeed
		-- where it will be when a shell gets there
		local x, y, z = gun.x, gun.y, gun.z
		local tx, ty, tz, t = m.x, m.y, m.z, 0
		if not laser then
			for _ = 1, 3 do
				t = sqrt((tx - x) ^ 2 + (ty - y) ^ 2 + (tz - z) ^ 2) / speed
				tx, ty, tz = m.x + m.vx * t, m.y + m.vy * t, m.z + m.vz * t
			end
		end
		local piece = CallAsUnit(unitID, env.AimAMS, gun.weapon, tx, ty, tz)
		if not piece then return end
		x, y, z = GetUnitPiecePosDir(unitID, piece)
		gun.x, gun.y, gun.z = x, y, z
		if Blocked(x, y, z, tx, ty, tz) then
			m.claimed = n + 5 -- somebody else may have a better view
			return
		end
		gun.next = n + config.gap
		PlayShot(unitID, gun, config, n)
		local dx, dy, dz = tx - x, ty - y, tz - z
		local d = sqrt(dx * dx + dy * dy + dz * dz)
		if d < 1 then return end
		local s = config.spread * d
		dx, dy, dz = dx + s * (random() + random() - 1), dy + s * (random() + random() - 1), dz + s * (random() + random() - 1)
		if laser then
			DrawBeam(LAMS_ID, unitID, x, y, z, x + dx, y + dy, z + dz)
			if (x + dx - tx) ^ 2 + (y + dy - ty) ^ 2 + (z + dz - tz) ^ 2 < (m.arrow and config.arrowRadius or config.radius) ^ 2 then HitMissile(best, m, config) end
			return
		end
		m.claimed = n + t + 1
		local f = speed / sqrt(dx * dx + dy * dy + dz * dz)
		drawing = true
		local shellID = SpawnProjectile(gun.defID, {
			pos = {x, y, z},
			speed = {dx * f, dy * f, dz * f},
			ttl = ceil(gun.range / speed) + 2,
			gravity = -1e-6, -- (0 would be the map's)
			owner = unitID,
			team = GetUnitTeam(unitID),
		})
		drawing = false
		if shellID then shells[shellID] = {ally = ally, config = config, x = x, y = y, z = z} end
		CallAsUnit(unitID, env.script.Shot, gun.weapon) -- the muzzle flash
	end

	local function FireGuns(unitID, list, n)
		local laserModule = laserAMS[unitID]
		local _, _, _, ux, uy, uz = GetUnitPosition(unitID, true)
		if not ux then return end
		local ally = AllyTeam(GetUnitTeam(unitID))
		local env
		for _, gun in ipairs(list) do
			if n >= gun.next then
				local laser = laserModule or gun.kind == "lams"
				local config = laser and CONFIG.lams or CONFIG.ams
				if not gun.x or (gun.x - ux) ^ 2 + (gun.z - uz) ^ 2 > 1e4 then gun.x, gun.y, gun.z = ux, uy, uz end
				local best, bestDist = nil, gun.range * gun.range
				for proID, m in pairs(missiles) do
					if m.ally ~= ally and m.claimed <= n and n - m.born >= MIN_AGE then
						local d = (m.x - ux) ^ 2 + (m.y - uy) ^ 2 + (m.z - uz) ^ 2
						if d < bestDist and (laser or Arrival(proID, m) > sqrt(d) / SHELL_SPEED) then best, bestDist = proID, d end
					end
				end
				if best then
					env = env or Spring.UnitScript.GetScriptEnv(unitID)
					if env and env.AimAMS then FireGun(unitID, gun, config, laser, best, env, n, ally) end
				end
			end
		end
	end

	-- the next round for a LAB: the one that lands soonest, first those no LAB is on yet, last of all those it has
	-- already burnt to no avail
	local function PickStrike(unitID, lab)
		local x, _, z = GetUnitPosition(unitID)
		local ally = AllyTeam(GetUnitTeam(unitID))
		local best, bestScore
		for proID, s in pairs(strikes) do
			if AllyTeam(s.team) ~= ally then
				local px, py, pz = GetProjectilePosition(proID)
				local score
				if s.kind == "naval" then -- straight down
					if px and (px - x) ^ 2 + (pz - z) ^ 2 < LAB.radius ^ 2 then
						score = py - GetGroundHeight(px, pz)
					end
				elseif px and (px - x) ^ 2 + (pz - z) ^ 2 < LAB.reach ^ 2 and py - GetGroundHeight(px, pz) > LAB.cruise.height then
					local kind, target = GetProjectileTarget(proID)
					local tx, tz = px, pz
					if kind == TARGET_GROUND then
						tx, tz = target[1], target[3]
					elseif kind == string.byte("u") then
						tx, _, tz = GetUnitPosition(target)
					end
					if tx and (tx - x) ^ 2 + (tz - z) ^ 2 < LAB.radius ^ 2 then
						score = sqrt((px - tx) ^ 2 + (pz - tz) ^ 2)
					end
				end
				if score then
					if s.burnt[unitID] then
						score = score + 2e6
					elseif s.lab and s.lab ~= unitID and labs[s.lab] and labs[s.lab].target == proID then
						score = score + 1e6
					end
					if not best or score < bestScore then best, bestScore = proID, score end
				end
			end
		end
		return best
	end

	local function UpdateLAB(unitID, lab, n)
		if n - (lab.lastBeam or n) > 1 then lab.x, lab.lastBeam = nil, nil end
		local s = strikes[lab.target or -1]
		if not s or s.burnt[unitID] then
			local target = not GetUnitIsStunned(unitID) and PickStrike(unitID, lab) or nil
			if target ~= lab.target then
				lab.target, lab.burnt, lab.swing = target, 0, lab.x and LAB.swing or 0
			end
			s = strikes[target or -1]
			if not s then
				lab.x = nil
				return
			end
			s.lab = unitID
		end
		local tx, ty, tz = GetProjectilePosition(lab.target)
		if not tx then return end
		if lab.swing > 0 then -- the beam sweeps over from the last one
			local f = 1 / lab.swing
			tx, ty, tz = lab.x + (tx - lab.x) * f, lab.y + (ty - lab.y) * f, lab.z + (tz - lab.z) * f
			lab.swing = lab.swing - 1
		else
			lab.burnt = lab.burnt + 1
		end
		lab.x, lab.y, lab.z = tx, ty, tz
		local env = Spring.UnitScript.GetScriptEnv(unitID)
		local piece = env and env.AimBeam and CallAsUnit(unitID, env.AimBeam, lab.weapon, tx, ty, tz)
		if not piece then
			lab.target, lab.x = nil, nil
			return
		end
		local x, y, z = GetUnitPiecePosDir(unitID, piece)
		local beam = DrawBeam(LAB_ID, unitID, x, y, z, tx, ty, tz)
		if beam then Spring.SetProjectileAlwaysVisible(beam, true) end
		lab.lastBeam = n
		PlayShot(unitID, lab, LAB, n)
		local config = LAB[s.kind]
		if lab.burnt >= config.burn and not s.burnt[unitID] then
			s.burnt[unitID] = true
			if random() < config.chance then
				BlowUp(lab.target, s.kind == "cruise" and "he_xxlarge" or "he_large")
			end
		end
	end

	function InterceptFrame(n)
		if next(missiles) then
			MoveMissiles(n)
			MoveShells()
			for unitID, list in pairs(gunners) do
				if not GetUnitIsStunned(unitID) then FireGuns(unitID, list, n) end
			end
		end
		if next(strikes) then
			for unitID, lab in pairs(labs) do UpdateLAB(unitID, lab, n) end
		end
	end
end

function gadget:ProjectileCreated(proID, proOwnerID, weaponID)
	InterceptCreated(proID, proOwnerID, weaponID)
	ArrowArcCreated(proID, proOwnerID, weaponID)
	local wd = WeaponDefs[weaponID]
	local unitDefID = proOwnerID and GetUnitDefID(proOwnerID)
	local changed = false -- replaced by a guided version
	--Spring.Echo("PC", proID, proOwnerID, weaponID, unitDefID, GG.mechCache[unitDefID], GG.turretDefIDs[unitDefID], unitSpecialAmmos[proOwnerID])
	-- Mech only Special Ammos
	if unitDefID and (GG.mechCache[unitDefID] or GG.turretDefIDs[unitDefID]) and unitSpecialAmmos[proOwnerID] then
		if wd and wd.name == "arrowiv" then
			--Spring.Echo("ProjectileCreated found an arrow")
			local ammoType = unitSpecialAmmos[proOwnerID]["arrowiv"]
			if ammoType == "homing" 
			or ammoType == "arad" then
				--Spring.Echo("ProjectileCreated found a homing arrow")
				ChangeMissile(proID, proOwnerID, WeaponDefNames["arrowiv_guided"])
			elseif	ammoType == "ad" then
				local targetType, info = GetProjectileTarget(proID)
				if airTargets[info] then
					ChangeMissile(proID, proOwnerID, WeaponDefNames["adarrow"])
				end
			elseif ammoType == "cluster" 
			or ammoType == "thunder" then
				local vx, vy, vz = GetProjectileVelocity(proID)
				local targetType, info = GetProjectileTarget(proID)
				local tx,ty,tz
				if targetType == string.byte('u') then -- unit target, info is ID
					tx,ty,tz = GetUnitPosition(info)
				else -- TODO: assuming ground, but engine gives all 0s for the pos table :(
					--Spring.Echo(targetType, string.byte("g"), info, more)
					tx,ty,tz = unpack(info)
				end
				tracking[proID] = true
				RangeToTarget(proID, proOwnerID, WeaponDefNames[ammoType], tx, tz, 650^2)
			end
		elseif wd and wd.customParams.weaponclass == "lrm" then
			if unitSpecialAmmos[proOwnerID]["lrm"] == "homing" 
			or unitSpecialAmmos[proOwnerID]["lrm"] == "arad"
			or (artemisUnits[proOwnerID] and artemisUnits[proOwnerID]["lrm"]) then
				changed = ChangeMissile(proID, proOwnerID, WeaponDefNames["lrm_guided"], artemisUnits[proOwnerID] and artemisUnits[proOwnerID]["lrm"])
			end
		elseif wd and wd.customParams.weaponclass == "srm" then
			if artemisUnits[proOwnerID] and artemisUnits[proOwnerID]["srm"] then
				changed = ChangeMissile(proID, proOwnerID, WeaponDefNames["srm_guided"], artemisUnits[proOwnerID] and artemisUnits[proOwnerID]["srm"])
			end
		elseif weaponID == GAUSS_ID and proOwnerID and silverBulletUnits[proOwnerID] then
			SpawnCluster(proID, proOwnerID, SILVERBULLET_DEF)
		end
	end
	if seekerWeapons[weaponID] and not changed then newSeekers[proID] = {proOwnerID, weaponID} end
	-- LBX cluster shot
	local lbxInfo = lbx[weaponID]
	if lbxInfo then -- vehicles might have LBX
		--Spring.Echo("LBX Fired!")
		local targetType, info = GetProjectileTarget(proID)
		local tx,ty,tz
		if targetType == string.byte('u') then -- unit target, info is ID
			tx,ty,tz = GetUnitPosition(info)
		else -- TODO: assuming ground, but engine gives all 0s for the pos table :(
			--Spring.Echo(targetType, string.byte("g"), info, more)
			tx,ty,tz = unpack(info)
		end
		if GG.GetUnitDistanceToPoint(proOwnerID, tx, ty, tz) < lbxInfo[3] then
			--Spring.Echo("Close range, switch to cluster!")
			-- delete old projectile and fire cluster instead
			SpawnCluster(proID, proOwnerID, lbxInfo[1], lbxInfo[2])
		end
	-- PPC emit points for lightning
	elseif PPC_IDS[weaponID] then
		local x,y,z = GetProjectilePosition(proID)
		ppcEmits[proID] = {x, y, z}
	end
end	


function gadget:ProjectileDestroyed(proID)
	newSeekers[proID] = nil
	seekers[proID] = nil
	ArrowArcDestroyed(proID)
	tracking[proID] = nil
	arrows[proID] = nil
	contTAG[proID] = nil
	ppcEmits[proID] = nil -- layer must be set to after game_radar
	InterceptDestroyed(proID)
end



local MINE_ID = WeaponDefNames["mine"].id
GG.MINE_ID = MINE_ID -- for mech.lua
local MINE_DEF_ID = UnitDefNames["mine"].id
function gadget:UnitCreated(unitID, unitDefID, teamID)
	local ud = UnitDefs[unitDefID]
	airTargets[unitID] = ud.springCategories.air
	InterceptUnit(unitID, unitDefID)
	if GG.mechCache[unitDefID] then
		unitSpecialAmmos[unitID] = {}
	end
end

local function InvincibleUnit(unitDefID) -- TODO: cache this better, single customparam?
	return invincibleDefs[unitDefID]
end
GG.InvincibleUnit = InvincibleUnit

function gadget:UnitPreDamaged(unitID, unitDefID, unitTeam, damage, paralyzer, weaponID, projectileID, attackerID, attackerDefID, attackerTeam)
	-- Don't allow any damage to beacons or dropzones
	if InvincibleUnit(unitDefID) then return 0 end
	 -- disallow mines blowing up mines
	if weaponID == MINE_ID then	return unitDefID == MINE_DEF_ID and 0 or damage end
	-- ignore none weapons
	if not attackerID then return damage end
	
	-- Armour & Ammo Mods
	local weaponDef = weaponID and WeaponDefs[weaponID]
	local heatDamage = weaponDef and weaponDef.customParams.heatdamage
	local speedChange
	-- Ammos
	local specialAmmos = unitSpecialAmmos[attackerID]
	local specialAmmo = nil
	if specialAmmos then
		local weaponType = weaponDef.customParams.weaponclass
		specialAmmo = specialAmmos[weaponType]
		if specialAmmo == "inferno" then
			damage = 0
			heatDamage = 2
		elseif specialAmmo == "armourpiercing" and not unitArmours[unitID] == "hard" then
			damage = damage * 1.25
		elseif specialAmmo == "magpulse" then
			damage = 0
			heatDamage = 1
			ApplyPPC(unitID, unitDefID)
		elseif specialAmmo == "thunder" then
			damage = unitDefID == MINE_DEF_ID and 0 or damage * 0.75
		elseif specialAmmo == "bola" then
			speedChange = 0.01
		elseif specialAmmo == "explosivepod" then
			damage = 400
		elseif specialAmmo == "ecm" then
			damage = 0
		elseif specialAmmo == "tandem" and not unitArmours[unitID] == "hard" then
			damage = damage * 2
		end
	end
	-- Armours
	if heatDamage and not (unitArmours[unitID] == "heat") then
		env = Spring.UnitScript.GetScriptEnv(unitID)
		if env and env.ChangeHeat then -- dropships don't track heat
			Spring.UnitScript.CallAsUnit(unitID, env.ChangeHeat, heatDamage)
		end
	end
	if unitArmours[unitID] == "reactive" and weaponDef.weaponType == "MissileLauncher" then
		damage = damage * 0.75
	elseif unitArmours[unitID] == "ferro" then
		damage = damage * 0.88
	elseif unitArmours[unitID] == "hard" then
		damage = damage * 0.75
	elseif unitArmours[unitID] == "reflec" then
		local energy = weaponDef.customParams.weaponclass == "energy"
		if energy then
			damage = damage * 0.75
		end
	end
	
	-- NARCs
	if weaponID == NARC_ID then
		-- Don't allow dropships to be NARCed
		if GG.dropShipCache[unitDefID] then return 0 end
		if specialAmmo == "bola" then
			--Spring.Echo("speed change now", Spring.GetGameFrame())
			GG.SpeedChange(unitID, unitDefID, 0.1)
			DelayCall(GG.SpeedChange, {unitID, unitDefID, 1}, 5*30)
		elseif specialAmmo == "explosivepod" then
			return damage
		elseif specialAmmo == "thermite" then
			if unitArmours[unitID] == "heat" then return 0 end 
			env = Spring.UnitScript.GetScriptEnv(unitID)
			if env and env.ChangeHeat then -- dropships don't track heat
				local info = {unitID, env.ChangeHeat, 0.1} -- only build the table once
				local pieceNum = env.piece(GetUnitLastAttackedPiece(unitID) or "torso")
				local fxInfo = {unitID, pieceNum, "sparks"}
				-- lol this is silly
				for i = 1, NARC_DURATION, 30 do
					DelayCall(Spring.UnitScript.CallAsUnit, info, i)
					DelayCall(GG.EmitSfxName, fxInfo, i)
				end
			end
		elseif specialAmmo == "haywire" then
			GG.setWeaponClassAttribute(unitID, "all", "accuracy", 2)
			DelayCall(GG.setWeaponClassAttribute, {unitID, "all", "accuracy", 0.5}, NARC_DURATION)
		elseif specialAmmo == "ecm" then
			local x,y,z = GetUnitPosition(unitID)
			if x then
				SetUnitRulesParam(unitID, "ECM_POD", GetGameFrame() + NARC_DURATION)
				local ecmBeacon = Spring.CreateUnit("narc_ecm", x, y, z, 0, attackerTeam)
				Spring.UnitAttach(unitID, ecmBeacon, 0)
				SetUnitRulesParam(unitID, "ENEMY_ECM", GetGameFrame() + FRAME_FUDGE + NARC_DURATION)
				DelayCall(Spring.DestroyUnit, {ecmBeacon}, NARC_DURATION)
			end
		else -- regular NARC
			--if GG.GetUnitUnderJammer(unitID, unitTeam) then return 0 end
			local allyTeam = select(6, GetTeamInfo(attackerTeam))
			-- do the NARC, delay the deNARC
			local duration = GetUnitRulesParam(attackerID, "NARC_DURATION") or NARC_DURATION
			GG.NARC(unitID, allyTeam, duration)
			DelayCall(GG.DeNARC, {unitID, allyTeam}, duration)
		end
		-- NARC does 0 damage
		return 0
	elseif weaponID == TAG_ID then
		-- Don't allow dropships to be TAGed
		if not GG.dropShipCache[unitDefID] then
			SetUnitRulesParam(unitID, "TAG", GetGameFrame(), {inlos = true})
			--Spring.Echo("I AM BEING TAGGED!")
		end
		return 0
	elseif PPC_IDS[weaponID] then
		if weaponDef.name == "nppc" then
			ApplyPPC(unitID, unitDefID, NPPC_DURATION)
		elseif emiUnits[attackerID] then
			ApplyPPC(unitID, unitDefID)
		end
		if attackerID and projectileID and ppcEmits[projectileID] then 
			--Spring.Echo("Let there be light")
			local x,y,z = GetProjectilePosition(projectileID)
			if x then -- can be nil sometimes?
				local ox, oy, oz = unpack(ppcEmits[projectileID])
				if weaponDef.name ~= "nppc" and GG.LightningFX then -- drawn by fx_explosions_gl4.lua
					GG.LightningFX(weaponDef.customParams.explosionfx, ox, oy+5, oz, x, y, z)
				else
					local params = {
						["pos"]={ox,oy+5,oz}, 
						["end"] = {x,y,z}, 
						["owner"] = attackerID,
						["ttl"] = 1,
					}
					for i = 1, 6 do
						DelayCall(SpawnProjectile, {WeaponDefNames["ppc_fx"].id, params}, (i-1) * 2)
					end
				end
				GG.PlaySoundAtUnit(unitID, "sounds/weapons/ppc_connect.wav", 5, x - ox, y - oy, z - oz, "sfx")
			end
		end
	end
	return damage, 1
end

function gadget:UnitDestroyed(unitID, unitDefID, teamID)
	InterceptUnit(unitID)
	ppcUnits[unitID] = nil
	emiUnits[unitID] = nil
	spreadUnits[unitID] = nil
	airTargets[unitID] = nil
	-- armour
	unitArmours[unitID] = nil
	unitSpecialAmmos[unitID] = nil
end

function gadget:Initialize()
	ArrowArcWatch()
	InterceptWatch()
	for id, wd in pairs(WeaponDefs) do
		if wd.name ~= "sight" then Script.SetWatchAllowTarget(id, true) end -- TODO:move to set_target, can it be filtered down?
		
		local cp = wd.customParams
		local weaponClass = cp and cp.weaponclass
		if weaponClass == "lrm" or weaponClass == "arrowiv" or weaponClass == "srm" -- potential homing or cluster missiles
		or weaponClass == "lbx" -- LBX shotgun
		or wd.name == "gauss" then -- 'Silver Bullet' shotgun
			Script.SetWatchProjectile(id, true)
			if weaponClass == "lbx" then
				local clusterName = wd.name .. "_cluster"
				local clusterDef = WeaponDefNames[clusterName]
				lbx[id] = {
					clusterDef,
					math.asin(clusterDef.sprayAngle) * 140, -- a rough reproduction of engine spray 
					clusterDef.range,
				}
			end
		end
		if seekerWeapons[id] then Script.SetWatchProjectile(id, true) end
		limbMults[id] = cp.limbMults
	end
	for id, ud in pairs(UnitDefs) do
		local cp = ud.customParams
		invincibleDefs[id] = cp.invincible
	end
end

function gadget:GameFrame(n)
	for proID, info in pairs(newSeekers) do
		newSeekers[proID] = nil
		AddSeeker(proID, info[1], info[2])
	end
	for proID, info in pairs(seekers) do
		UpdateSeeker(proID, info)
	end
	Sparks(n)
	for proID, info in pairs(arrows) do
		SetMissileTarget(proID, info)
	end
	ArrowArcFrame() -- after SetMissileTarget so homing Arrows steer to this frame's aim point
	InterceptFrame(n)
end

else
-- Unsynced
return false end