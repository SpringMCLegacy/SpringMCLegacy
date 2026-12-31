function gadget:GetInfo()
	return {
		name      = "Unit - Aerofighter Flight Model",
		desc      = "Flies aerofighters with a Lua flight model: momentum and energy, bank-to-turn, g-limits and proper strafing runs",
		author    = "Claude (for MCL)",
		date      = "2026-12-19",
		license   = "GNU GPL v2 or later",
		layer     = 10, -- after outpost_airCon (layer 5), which sets up each sortie as it spawns
		enabled   = true,
	}
end

if not gadgetHandler:IsSyncedCode() then
	return false
end

--------------------------------------------------------------------------------
-- The engine's own aircraft code (StrafeAirMoveType) turns by yawing flat, flips through loops at several
-- hundred degrees a second and has no inertia: thrust and drag are so strong that speed is the same climbing,
-- diving or turning. Slowing its rates down to anything realistic makes its autopilot fly into the ground on
-- strafing runs, so this gadget takes the flying over instead.
--
-- Every aerofighter (customParams.baseclass == "aero", not a dropship, not a spawn-at-target sortie) is taken
-- over one frame after it spawns and flown here, once per frame, as a point mass with:
--   * momentum and energy: thrust, drag and gravity along the flight path, so climbs and hard turns bleed
--     speed and dives build it up
--   * bank-to-turn: the plane rolls its lift onto the direction it wants to go, then pulls, limited by a
--     roll rate, a g-limit and the lift available at its current speed (slow = sluggish)
--   * attack runs on ground targets: turn in at cruise height, a shallow dive on the target, break off at the
--     unit's strafeDistance, extend, then come round again (level turn or Immelmann)
--   * pursuit with lead on air targets
--   * terrain avoidance that pulls up in time for the plane's real turning circle
-- The engine still runs the orders: moves, patrols, fights (including picking targets on the way), attacks
-- and the retreat to the map edge all stay with its command AI, and the weapons aim and fire as before.
-- That is why this does not use MoveCtrl (the engine's aircraft command AI stops working under MoveCtrl).
-- Instead the engine's own aircraft movement is neutered (no control surfaces, no gravity, no thrust, no
-- drag) so all it does is carry the unit along the velocity set here each frame; the little it still does
-- (lining the velocity up with the nose, wing drag) is worked out in advance and cancelled.
--
-- Tuning: CFG and CLASS below. Per-unit overrides through unitDef customParams:
--   flightgmax (g), flightroll (degrees per second), flightthrust (thrust to weight), flightalt (cruise height)
--   noflightmodel = true to leave a unit to the engine.
-- Set ENABLED = false to hand every aero back to the engine's flight code.
--------------------------------------------------------------------------------

local ENABLED = true

local CFG = {
	gravity        = 0.066,  -- flight gravity in elmos per frame^2: sets turn radii and energy (see CLASS)
	inducedDrag    = 0.015,  -- drag from pulling g, as a fraction of max thrust at 1 g and full speed
	cornerSpeed    = 0.8,    -- full g available from this fraction of top speed up; less below (lift ~ v^2)
	maxSpeedMult   = 1.6,    -- dives can't go faster than this times top speed
	minSpeedMult   = 0.2,
	stallSpeed     = 0.4,    -- below this fraction of top speed with the nose up, push it down to recover
	negativeG      = -1.5,   -- hardest push over
	cruiseG        = 3.0,    -- g-limit when just flying somewhere (turns get harder when attacking)
	turnGain       = 0.08,   -- per frame: wanted turn rate = turnGain * angle off (radians)
	rollDamping    = 0.8,    -- < 1: start easing off the roll a little early, so the bank doesn't overshoot
	rollAccelFrames = 7,     -- frames to reach full roll rate
	gOnsetFrames   = 20,     -- frames to go from 0 to full g
	aoaPerG        = 0.018,  -- radians of nose-up per g at corner speed (visual only)
	aoaMax         = 0.18,
	minAGL         = 55,     -- terrain clearance the pull-up logic keeps
	reactFrames    = 5,      -- pull-up warning margin, in frames of descent
	cruiseAltMult  = 1.5,    -- cruise height above ground = unitDef.wantedHeight (cruiseAlt) * this, like the engine
	maxClimb       = 0.42,   -- sine of the steepest climb / descent when just changing height (~25 deg)
	maxDive        = 0.62,   -- sine of the steepest attack dive (~38 deg)
	runInRangeMult = 1.6,    -- start the attack dive this many times the longest weapon range out...
	runInMin       = 1400,   -- ...but no closer than this
	runInAngle     = 0.5,    -- radians: target must be this close to the nose to start a run
	overshootAngle = 1.3,    -- radians: target this far off the nose during a run = missed, go round
	breakClimb     = 0.5,    -- sine of the climb angle when breaking off (30 deg)
	extendFrames   = 75,     -- fly away at least this long after a pass before turning back
	extendMaxFrames = 300,
	reattackMult   = 2.2,    -- turn back once break distance + this many turning radii + lineUpDist out
	lineUpDist     = 600,    -- (or after extendMaxFrames)
	immelmannChance = 0.35,  -- chance to come round with an Immelmann instead of a level turn
	immelmannSpeed = 0.85,   -- only with at least this fraction of top speed
	airLead        = 0.6,    -- fraction of full lead used when chasing aircraft
	airBreakDist   = 110,    -- break away from an air target closer than this
	airBandLow     = 0.6,    -- dogfight altitude band, in cruise heights above the ground: no lower than this...
	airBandHigh    = 1.8,    -- ...and no higher than this (chase a target above it only with a shallow climb)
	airChaseClimb  = 0.5,    -- sine of the steepest climb after an air target (~30 deg), at full energy
	airEnergyLow   = 0.75,   -- below this fraction of corner speed a plane won't climb at all in a dogfight (unloads to gain speed)
	airEnergyHigh  = 1.15,   -- at this fraction of corner speed it may climb at airChaseClimb
	ceilingMargin  = 350,    -- stay this far below the engine's height cap (map's highest point + 5 x wantedHeight)
	orbitRadiusMult = 2.5,   -- idle planes circle at this many cruise turning radii
	mapMargin      = 400,    -- steer back to the map once this far outside it (except when retreating)
}

-- by tonnage: light <= 35 t, medium <= 60 t, heavy above
local CLASS = {
	light  = {gMax = 7.0, roll = 220, thrust = 0.85},
	medium = {gMax = 6.0, roll = 170, thrust = 0.70},
	heavy  = {gMax = 4.5, roll = 120, thrust = 0.60},
}

--------------------------------------------------------------------------------
-- Speedups
--------------------------------------------------------------------------------

local sqrt, abs, min, max = math.sqrt, math.abs, math.min, math.max
local sin, cos, acos, asin, atan2 = math.sin, math.cos, math.acos, math.asin, math.atan2
local random, pi = math.random, math.pi

local spGetUnitPosition       = Spring.GetUnitPosition
local spGetUnitVelocity       = Spring.GetUnitVelocity
local spGetUnitDirection      = Spring.GetUnitDirection
local spGetUnitDefID          = Spring.GetUnitDefID
local spGetUnitCurrentCommand = Spring.GetUnitCurrentCommand
local spGetUnitWeaponTarget   = Spring.GetUnitWeaponTarget
local spGetUnitIsStunned      = Spring.GetUnitIsStunned
local spGetUnitIsDead         = Spring.GetUnitIsDead
local spValidUnitID           = Spring.ValidUnitID
local spGetGroundHeight       = Spring.GetGroundHeight
local spSetUnitDirection      = Spring.SetUnitDirection
local spGetAllUnits           = Spring.GetAllUnits
local spGetUnitMoveTypeData   = Spring.GetUnitMoveTypeData

local spSetUnitVelocity       = Spring.SetUnitVelocity
local spSetAirMoveTypeData    = Spring.MoveCtrl.SetAirMoveTypeData

local CMD_ATTACK = CMD.ATTACK
local CMD_MOVE   = CMD.MOVE
local CMD_PATROL = CMD.PATROL
local CMD_FIGHT  = CMD.FIGHT
local CMD_GUARD  = CMD.GUARD

local MAP_X = Game.mapSizeX
local mapTop = 0 -- highest ground on the map (the engine caps aircraft at this + 5 x wantedHeight)
local function UpdateMapTop()
	local _, maxH, _, curMaxH = Spring.GetGroundExtremes()
	mapTop = curMaxH or maxH or 0
end
local MAP_Z = Game.mapSizeZ
local G = CFG.gravity

--------------------------------------------------------------------------------
-- Per-unitDef performance
--------------------------------------------------------------------------------

local aeroDefs = {} -- unitDefID = performance table

local function Clamp01(v)
	return (v < 0 and 0) or (v > 1 and 1) or v
end

local function WeaponRange(ud)
	local best = 0
	for _, w in ipairs(ud.weapons or {}) do
		local wd = WeaponDefs[w.weaponDef]
		if wd and wd.name ~= "sight" and not wd.name:find("sight") and wd.type ~= "AircraftBomb" then
			best = max(best, wd.range or 0)
		end
	end
	return best > 0 and best or 600
end

for unitDefID, ud in pairs(UnitDefs) do
	local cp = ud.customParams or {}
	if cp.baseclass == "aero" and not cp.dropship and not cp.spawnattarget and not cp.noflightmodel
	and ud.canFly and not ud.hoverAttack and (ud.speed or 0) > 0 then
		local tons = tonumber(cp.tonnage) or 50
		local class = (tons <= 35 and CLASS.light) or (tons <= 60 and CLASS.medium) or CLASS.heavy
		local vMax = ud.speed / 30
		local gMax = tonumber(cp.flightgmax) or class.gMax
		local thrust = (tonumber(cp.flightthrust) or class.thrust) * G -- max thrust as an acceleration
		local induced = CFG.inducedDrag * thrust
		local rollMax = math.rad(tonumber(cp.flightroll) or class.roll) / 30
		local strafe = tonumber(cp.strafedistance) or 400
		local range = WeaponRange(ud)
		aeroDefs[unitDefID] = {
			ud        = ud,
			-- what the neutered engine movetype still does each frame (see EngineStep)
			wingDrag     = Clamp01(ud.wingDrag or 0.07),
			wingAngle    = ud.wingAngle or 0.08,
			frontToSpeed = ud.frontToSpeed or 0.1,
			speedToFront = ud.speedToFront or 0.07,
			vMax      = vMax,
			vCorner   = vMax * CFG.cornerSpeed,
			gMax      = gMax,
			thrust    = thrust,
			induced   = induced,
			parasitic = (thrust - induced) / (vMax * vMax), -- so that full thrust at 1 g holds exactly vMax
			rollMax   = rollMax,
			rollAccel = rollMax / CFG.rollAccelFrames,
			gOnset    = gMax / CFG.gOnsetFrames,
			cruiseAlt = tonumber(cp.flightalt) or ((ud.wantedHeight or 300) * CFG.cruiseAltMult),
			breakDist = strafe,
			range     = range,
			runIn     = max(CFG.runInMin, range * CFG.runInRangeMult),
			-- turning radius at top speed and full g (level turn), used for spacing decisions
			radius    = vMax * vMax / (G * sqrt(gMax * gMax - 1)),
			cruiseRadius = vMax * vMax / (G * sqrt(CFG.cruiseG * CFG.cruiseG - 1)),
		}
	end
end

--------------------------------------------------------------------------------
-- Vector helpers (plain numbers, no tables, so nothing to garbage collect)
--------------------------------------------------------------------------------

local function Norm(x, y, z)
	local l = sqrt(x * x + y * y + z * z)
	if l < 1e-9 then return 0, 0, 0, 0 end
	return x / l, y / l, z / l, l
end

local function Dot(ax, ay, az, bx, by, bz)
	return ax * bx + ay * by + az * bz
end

local function Cross(ax, ay, az, bx, by, bz)
	return ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx
end

-- rotate vector v about unit axis k by angle a (Rodrigues)
local function Rotate(vx, vy, vz, kx, ky, kz, a)
	local c, s = cos(a), sin(a)
	local cx, cy, cz = Cross(kx, ky, kz, vx, vy, vz)
	local d = Dot(kx, ky, kz, vx, vy, vz) * (1 - c)
	return vx * c + cx * s + kx * d, vy * c + cy * s + ky * d, vz * c + cz * s + kz * d
end

local function Clamp(v, lo, hi)
	return (v < lo and lo) or (v > hi and hi) or v
end

-- highest ground (water counts as ground) under the flight path over the next ~2 seconds
local function GroundAhead(x, z, vx, vz)
	local h = max(spGetGroundHeight(x, z), 0)
	for i = 1, 4 do
		local t = i * 15
		h = max(h, spGetGroundHeight(x + vx * t, z + vz * t))
	end
	return h
end

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local NEUTERED_ACC = 0.0001 -- the engine movetype's thrust while we fly the plane (0 would leave its drag on)

local planes = {}   -- unitID = state
local pending = {}  -- unitID = unitDefID, taken over next frame (once outpost_airCon has placed it)
local grounded = {} -- unitID = unitDefID, handed back to the engine to land; taken again once flying
local setDirectionFull = true -- false if this engine's SetUnitDirection can't take a right vector

local function TakeOver(unitID, unitDefID)
	local def = ENABLED and aeroDefs[unitDefID]
	if not def or not spValidUnitID(unitID) or spGetUnitIsDead(unitID) then return end
	local x, y, z = spGetUnitPosition(unitID)
	if not x then return end
	local vx, vy, vz = spGetUnitVelocity(unitID)
	local fx, fy, fz, v = Norm(vx or 0, vy or 0, vz or 0)
	if v < 0.1 then
		fx, fy, fz = spGetUnitDirection(unitID)
		fx, fy, fz = Norm(fx, fy * 0.3, fz)
	end
	if fx == 0 and fy == 0 and fz == 0 then fx, fy, fz = 0, 0, 1 end
	-- lift points up, perpendicular to the flight path
	local ux, uy, uz = Norm(-fx * fy, 1 - fy * fy, -fz * fy)
	if uy <= 0 then ux, uy, uz = 0, 1, 0 end
	local speed = Clamp(v, def.vMax * 0.6, def.vMax * 1.05)
	planes[unitID] = {
		def = def, unitDefID = unitDefID,
		fx = fx, fy = fy, fz = fz,   -- flight path (unit velocity direction)
		ux = ux, uy = uy, uz = uz,   -- lift direction (unit up, perpendicular to the flight path)
		v = speed,                   -- airspeed, elmos per frame
		p = 0,                       -- roll rate, radians per frame
		n = 1,                       -- load factor, g
		mode = "cruise", modeFrames = 0,
		cruiseAlt = def.cruiseAlt + random(-20, 40),
		ceiling = mapTop + (def.ud.wantedHeight or 300) * 5,
		breakDist = def.breakDist * (0.85 + random() * 0.3),
		runIn = def.runIn * (0.85 + random() * 0.3),
		target = nil,
	}
	-- neuter the engine's flight: no control surfaces, no gravity, (almost) no thrust, then re-set the top
	-- speed so the engine recomputes its drag from the tiny thrust (which zeroes it). turnRadius is what the
	-- command AI uses to call a move order done, so give it ours.
	local ok = pcall(spSetAirMoveTypeData, unitID, {maxAileron = 0, maxElevator = 0, maxRudder = 0, myGravity = 0, maxAcc = NEUTERED_ACC, turnRadius = def.cruiseRadius * 0.6})
	ok = ok and pcall(spSetAirMoveTypeData, unitID, "maxSpeed", def.ud.speed)
	if not ok then
		planes[unitID] = nil
		Spring.Echo("[unit_aeroFlight] could not take over unit " .. unitID .. " (" .. def.ud.name .. "): left to the engine")
		return
	end
	spSetUnitVelocity(unitID, fx * speed, fy * speed, fz * speed)
end

local function Release(unitID)
	local s = planes[unitID]
	if s then
		planes[unitID] = nil
		if spValidUnitID(unitID) and not spGetUnitIsDead(unitID) then
			-- give the engine its own flight values back (maxAcc first, then maxSpeed to recompute its drag)
			local ud = s.def.ud
			pcall(spSetAirMoveTypeData, unitID, {maxAileron = ud.maxAileron, maxElevator = ud.maxElevator, maxRudder = ud.maxRudder,
				myGravity = ud.myGravity, maxAcc = ud.maxAcc, turnRadius = ud.turnRadius})
			pcall(spSetAirMoveTypeData, unitID, "maxSpeed", ud.speed)
		end
	end
	pending[unitID] = nil
end

--------------------------------------------------------------------------------
-- What does the plane want? Reads the order it is on.
-- Returns kind ("attack", "goto" or "idle"), x, y, z, targetUnitID, targetIsAir
--------------------------------------------------------------------------------

local function AttackTargetPos(tid, x, y, z, s)
	local tx, ty, tz = spGetUnitPosition(tid)
	if not tx then return nil end
	local tdid = spGetUnitDefID(tid)
	local tud = tdid and UnitDefs[tdid]
	local isAir = tud and tud.canFly or false
	-- lead the target
	local tvx, tvy, tvz = spGetUnitVelocity(tid)
	if tvx then
		local d = sqrt((tx - x) ^ 2 + (ty - y) ^ 2 + (tz - z) ^ 2)
		local t = d / max(s.v, 1) * (isAir and CFG.airLead or 0.5)
		tx, ty, tz = tx + tvx * t, ty + (isAir and tvy * t or 0), tz + tvz * t
	end
	return tx, ty, tz, isAir
end

local function ReadOrders(unitID, s, x, y, z)
	local cmdID, _, _, p1, p2, p3, p4 = spGetUnitCurrentCommand(unitID)
	if cmdID == CMD_ATTACK then
		if p1 and not p2 then -- a unit
			local tx, ty, tz, isAir = AttackTargetPos(p1, x, y, z, s)
			if tx then return "attack", tx, ty, tz, p1, isAir end
		elseif p3 then
			if p4 and p4 > 0 then -- area attack: go for whatever the weapons picked
				local ttype, _, target = spGetUnitWeaponTarget(unitID, 1)
				if ttype == 1 and target then
					local tx, ty, tz, isAir = AttackTargetPos(target, x, y, z, s)
					if tx then return "attack", tx, ty, tz, target, isAir end
				end
			end
			return "attack", p1, max(p2, spGetGroundHeight(p1, p3)), p3, nil, false
		end
	elseif cmdID == CMD_GUARD and p1 then
		local gx, _, gz = spGetUnitPosition(p1)
		if gx then return "goto", gx, 0, gz end
	elseif (cmdID == CMD_MOVE or cmdID == CMD_PATROL or cmdID == CMD_FIGHT) and p3 then
		return "goto", p1, p2, p3
	elseif cmdID and p3 then -- anything else with a map position
		return "goto", p1, p2, p3
	end
	return "idle"
end

--------------------------------------------------------------------------------
-- Guidance: where to point, how hard to pull. Returns a wanted flight direction (dx, dy, dz), the g-limit
-- for the manoeuvre and, for scripted manoeuvres, an explicit lift direction to hold.
--------------------------------------------------------------------------------

-- fly towards (gx, gz) at the plane's cruise height
local function CruiseTo(s, x, y, z, gx, gz, groundH)
	local dx, dz = gx - x, gz - z
	local hd = sqrt(dx * dx + dz * dz)
	if hd < 1 then dx, dz, hd = s.fx, s.fz, 1 end
	dx, dz = dx / hd, dz / hd
	local wantY = groundH + s.cruiseAlt
	local climb = Clamp((wantY - y) / (s.v * 45), -CFG.maxClimb, CFG.maxClimb)
	local h = sqrt(1 - climb * climb)
	return dx * h, climb, dz * h, hd
end

local function SetMode(s, mode)
	if s.mode ~= mode then
		s.mode = mode
		s.modeFrames = 0
	end
end

local function Guidance(unitID, s, x, y, z, groundH)
	local def = s.def
	local kind, tx, ty, tz, tid, isAir = ReadOrders(unitID, s, x, y, z)
	s.throttle = 1
	local agl = y - groundH
	local hfx, _, hfz = Norm(s.fx, 0, s.fz)
	if hfx == 0 and hfz == 0 then hfx, hfz = 0, 1 end

	-- way off the map and not on the way out: come back
	if kind ~= "goto" and (x < -CFG.mapMargin or z < -CFG.mapMargin or x > MAP_X + CFG.mapMargin or z > MAP_Z + CFG.mapMargin) then
		local dx, dy, dz = CruiseTo(s, x, y, z, MAP_X * 0.5, MAP_Z * 0.5, groundH)
		return dx, dy, dz, CFG.cruiseG
	end

	if kind == "attack" then
		local rx, ry, rz = tx - x, ty - y, tz - z
		local dist = sqrt(rx * rx + ry * ry + rz * rz)
		local hd = sqrt(rx * rx + rz * rz)
		local ax, az = rx / max(hd, 1), rz / max(hd, 1)
		local offNose = acos(Clamp(ax * hfx + az * hfz, -1, 1)) -- horizontal angle from heading to target

		if isAir then -- dogfight: pure pursuit with lead, break away if about to collide
			s.mode = "air"
			if dist < CFG.airBreakDist then
				if not (s.airBreak and s.airBreak > 0) then s.breakSide = nil end
				s.airBreak = 20
			end
			local bandLow, bandHigh = groundH + s.cruiseAlt * CFG.airBandLow, groundH + s.cruiseAlt * CFG.airBandHigh
			bandHigh = min(bandHigh, s.ceiling - CFG.ceilingMargin)
			if s.airBreak and s.airBreak > 0 then
				-- break past it: low planes break level, high ones dive away (trading height for speed, never climbing)
				s.airBreak = s.airBreak - 1
				local by = (y > bandHigh - 100) and -0.35 or ((agl < s.cruiseAlt) and 0.15 or 0)
				-- turn off to the side it is already on (keep going forward, don't reverse into it)
				local side = (hfx * az - hfz * ax) >= 0 and 1 or -1
				s.breakSide = s.breakSide or side
				local sx, sz = -az * s.breakSide, ax * s.breakSide
				local dx, dy, dz = Norm(hfx * 0.6 + sx * 0.8, by, hfz * 0.6 + sz * 0.8)
				return dx, dy, dz, def.gMax
			end
			local hl = max(hd, 1)
			local dx, dz = rx / hl, rz / hl
			local dy = ry / hl -- slope to the target
			-- only climb after it with the energy to do so: a slow plane unloads and turns flat instead
			local energy = Clamp01((s.v / def.vCorner - CFG.airEnergyLow) / (CFG.airEnergyHigh - CFG.airEnergyLow))
			local climbMax = CFG.airChaseClimb * energy
			-- stay in the dogfight band: above it, ease back down whatever the target does; below it, come up
			if y > bandHigh then
				climbMax = min(climbMax, Clamp((bandHigh - y) / (s.v * 45), -CFG.maxDive, 0))
			end
			-- dive after it only as steeply as the height left allows (about two seconds to the floor of the band)
			local diveMax = Clamp((agl - s.cruiseAlt * 0.4) / (max(s.v, 1) * 60), 0, CFG.maxDive)
			if y < bandLow then
				climbMax = max(climbMax, 0.25) -- too low: come up even when slow
			end
			local sl = Clamp(dy / sqrt(1 + dy * dy), -diveMax, climbMax) -- sine of the wanted climb
			local h = sqrt(1 - sl * sl)
			dx, dy, dz = dx * h, sl, dz * h
			s.throttle = (dist < def.range * 0.4 and Dot(s.fx, s.fy, s.fz, rx / dist, ry / dist, rz / dist) > 0.9) and 0.5 or 1
			return dx, dy, dz, def.gMax
		end

		-- ground attack state machine: turnin -> runin -> break -> extend -> (immelmann ->) turnin
		local mode = s.mode
		if mode ~= "turnin" and mode ~= "runin" and mode ~= "break" and mode ~= "extend" and mode ~= "immelmann" and mode ~= "rollout" then
			mode = "turnin"
			SetMode(s, mode)
		end

		if mode == "turnin" then
			if offNose < CFG.runInAngle and hd <= s.runIn and hd > s.breakDist * 1.3 then
				SetMode(s, "runin")
				mode = "runin"
			elseif hd < s.breakDist * 2 and offNose > CFG.runInAngle then
				SetMode(s, "extend") -- too close to line up, open the distance first
				mode = "extend"
			else
				local dx, dy, dz = CruiseTo(s, x, y, z, tx, tz, groundH)
				return dx, dy, dz, def.gMax
			end
		end

		if mode == "runin" then
			if dist < s.breakDist or offNose > CFG.overshootAngle then
				SetMode(s, "break")
				mode = "break"
			else
				-- dive straight at the target, no steeper than maxDive
				local dx, dy, dz = rx / dist, ry / dist, rz / dist
				if dy < -CFG.maxDive then
					local h = sqrt(1 - CFG.maxDive * CFG.maxDive) / max(sqrt(dx * dx + dz * dz), 1e-6)
					dx, dy, dz = dx * h, -CFG.maxDive, dz * h
				end
				return dx, dy, dz, def.gMax
			end
		end

		if mode == "break" then
			-- wings level, pull up and away over the target
			if (s.fy > 0.15 and agl > s.cruiseAlt * 0.5) or s.modeFrames > 90 then
				SetMode(s, "extend")
				mode = "extend"
			else
				local h = sqrt(1 - CFG.breakClimb * CFG.breakClimb)
				return hfx * h, CFG.breakClimb, hfz * h, def.gMax
			end
		end

		if mode == "extend" then
			-- far enough to turn round (two radii) and still have room to line up a dive
			local far = hd > s.breakDist + def.radius * CFG.reattackMult + CFG.lineUpDist
			if (s.modeFrames > CFG.extendFrames and far) or s.modeFrames > CFG.extendMaxFrames then
				-- a half loop gains about two pull-up radii of height: only if that stays under the height cap
				local loopTop = y + 2.2 * s.v * s.v / (G * max(def.gMax - 1, 1))
				if offNose > 2.0 and s.v > def.vMax * CFG.immelmannSpeed and agl > s.cruiseAlt * 0.6
					and loopTop < s.ceiling - CFG.ceilingMargin and random() < CFG.immelmannChance then
					SetMode(s, "immelmann")
					mode = "immelmann"
				else
					SetMode(s, "turnin")
					local dx, dy, dz = CruiseTo(s, x, y, z, tx, tz, groundH)
					return dx, dy, dz, def.gMax
				end
			else
				-- keep going straight, back up to cruise height
				local dx, dy, dz = CruiseTo(s, x, y, z, x + hfx * 1000, z + hfz * 1000, groundH)
				return dx, dy, dz, CFG.cruiseG
			end
		end

		if mode == "immelmann" then
			-- half loop: hold the wings where they are and pull until heading back the other way
			-- over the top: inverted, nose back near the horizon
			if (s.uy < 0 and s.fy < 0.35) or s.v < def.vMax * 0.4 or s.modeFrames > 150 then
				SetMode(s, "rollout")
				mode = "rollout"
			else
				return nil, nil, nil, def.gMax, s.ux, s.uy, s.uz
			end
		end

		if mode == "rollout" then
			-- half roll back to upright, then carry on with the attack
			if s.uy > 0.85 or s.modeFrames > 45 then
				SetMode(s, "turnin")
				local dx, dy, dz = CruiseTo(s, x, y, z, tx, tz, groundH)
				return dx, dy, dz, def.gMax
			end
			local ux, uy, uz = Norm(-s.fx * s.fy, 1 - s.fy * s.fy, -s.fz * s.fy)
			return nil, nil, nil, 1.0, ux, uy, uz
		end
	end

	-- not attacking
	if s.mode ~= "cruise" then
		SetMode(s, "cruise")
	end
	if kind == "goto" then
		s.orbitX = nil
		local dx, dz = tx - x, tz - z
		local hd = sqrt(dx * dx + dz * dz)
		local offNose = acos(Clamp((dx * hfx + dz * hfz) / max(hd, 1), -1, 1))
		-- waypoint inside the turning circle: fly on a little before turning, so we don't orbit it
		if hd < def.cruiseRadius * 1.5 and offNose > 1.2 then
			local ex, ey, ez = CruiseTo(s, x, y, z, x + hfx * 1000, z + hfz * 1000, groundH)
			return ex, ey, ez, CFG.cruiseG
		end
		local ex, ey, ez = CruiseTo(s, x, y, z, tx, tz, groundH)
		return ex, ey, ez, CFG.cruiseG
	end

	-- idle: circle where we are
	if not s.orbitX then
		local r = def.cruiseRadius * CFG.orbitRadiusMult
		s.orbitX, s.orbitZ = x + hfx * r, z + hfz * r
		s.orbitX = Clamp(s.orbitX, r, MAP_X - r)
		s.orbitZ = Clamp(s.orbitZ, r, MAP_Z - r)
	end
	local r = def.cruiseRadius * CFG.orbitRadiusMult
	local a = atan2(z - s.orbitZ, x - s.orbitX) + 0.6
	local dx, dy, dz = CruiseTo(s, x, y, z, s.orbitX + cos(a) * r, s.orbitZ + sin(a) * r, groundH)
	return dx, dy, dz, CFG.cruiseG
end

--------------------------------------------------------------------------------
-- Flight: control law + physics, once per frame
--------------------------------------------------------------------------------

-- One frame of what the neutered engine movetype (StrafeAirMoveType::UpdateAirPhysics with zero controls,
-- gravity and drag) still does to the velocity we set: a tiny thrust along the nose, the nose easing towards
-- the velocity, wing drag, and the velocity easing towards the nose.
local function EngineStep(def, sx, sy, sz, bx, by, bz, cx, cy, cz)
	local ls = sqrt(sx * sx + sy * sy + sz * sz)
	sx, sy, sz = sx + bx * NEUTERED_ACC, sy + by * NEUTERED_ACC, sz + bz * NEUTERED_ACC
	local inv = 1 / (ls + 0.1)
	local fts = def.frontToSpeed
	local nbx, nby, nbz = bx + (sx * inv - bx) * fts, by + (sy * inv - by) * fts, bz + (sz * inv - bz) * fts
	local wa = def.wingAngle
	local wx, wy, wz = cx * (1 - wa) - nbx * wa, cy * (1 - wa) - nby * wa, cz * (1 - wa) - nbz * wa
	local k = Dot(wx, wy, wz, sx, sy, sz) * def.wingDrag
	sx, sy, sz = sx - wx * k, sy - wy * k, sz - wz * k
	local stf = def.speedToFront
	return sx + (nbx * ls - sx) * stf, sy + (nby * ls - sy) * stf, sz + (nbz * ls - sz) * stf
end

-- the velocity to set so that after the engine's step the unit moves by (vx, vy, vz)
local function Precompensate(def, vx, vy, vz, bx, by, bz, cx, cy, cz)
	local sx, sy, sz = vx, vy, vz
	for _ = 1, 3 do
		local ox, oy, oz = EngineStep(def, sx, sy, sz, bx, by, bz, cx, cy, cz)
		sx, sy, sz = sx + (vx - ox), sy + (vy - oy), sz + (vz - oz)
	end
	return sx, sy, sz
end

-- roll rate that reaches the wanted bank without overshooting, given how fast roll rate can change
local function RollRateFor(err, def)
	local rate = min(def.rollMax, sqrt(2 * def.rollAccel * abs(err)) * CFG.rollDamping, abs(err))
	return err < 0 and -rate or rate
end

local function Fly(unitID, s)
	local def = s.def
	local x, y, z = spGetUnitPosition(unitID)
	if not x then
		planes[unitID] = nil
		return
	end
	s.modeFrames = s.modeFrames + 1

	local v = s.v
	local fx, fy, fz = s.fx, s.fy, s.fz
	local ux, uy, uz = s.ux, s.uy, s.uz

	-- lift available at this speed
	local nAvail = min(def.gMax, def.gMax * (v / def.vCorner) ^ 2)

	local groundH = GroundAhead(x, z, fx * v, fz * v)
	local agl = y - groundH

	-- the engine caps height: if it held us down, we are flying level, not climbing
	if fy > 0 and y >= s.ceiling - 2 then
		fx, fy, fz = Norm(fx, 0, fz)
		local d = Dot(ux, uy, uz, fx, fy, fz)
		ux, uy, uz = Norm(ux - d * fx, uy - d * fy, uz - d * fz)
		if ux == 0 and uy == 0 and uz == 0 then ux, uy, uz = 0, 1, 0 end
		s.fx, s.fy, s.fz, s.ux, s.uy, s.uz = fx, fy, fz, ux, uy, uz
	end

	local dx, dy, dz, gLimit, hx, hy, hz = Guidance(unitID, s, x, y, z, groundH)

	-- nothing climbs into the height cap: level off below it (like the ground check, but from above)
	local roof = s.ceiling - CFG.ceilingMargin
	if y > roof - 300 and not hx then
		local hdl = sqrt(dx * dx + dz * dz)
		local sl = dy / max(sqrt(dx * dx + dy * dy + dz * dz), 1e-6)
		local slMax = Clamp((roof - y) / (max(v, 1) * 30), -CFG.maxDive, CFG.maxClimb)
		if sl > slMax then
			local hfx, hfz = dx / max(hdl, 1e-6), dz / max(hdl, 1e-6)
			if hdl < 1e-6 then hfx, _, hfz = Norm(fx, 0, fz) end
			local h = sqrt(1 - slMax * slMax)
			dx, dy, dz = hfx * h, slMax, hfz * h
		end
	elseif hx and y > roof and s.mode == "immelmann" then
		SetMode(s, "rollout")
	end

	-- stalling nose-up: lower the nose and fly out of it
	if v < def.vMax * CFG.stallSpeed and fy > 0.2 then
		if s.mode == "immelmann" then SetMode(s, "rollout") end
		local hfx, _, hfz = Norm(fx, 0, fz)
		if hfx == 0 and hfz == 0 then hfx, _, hfz = Norm(-ux, 0, -uz) end
		dx, dy, dz, gLimit, hx = hfx * 0.94, -0.34, hfz * 0.94, def.gMax, nil
	end

	-- terrain: would a full pull-up still clear the ground?
	-- (diving, the plane keeps speeding up while it rolls upright and pulls: allow for ~15% more)
	local vPull = (fy < 0) and v * (1 - 0.3 * fy) or v
	local pullR = vPull * vPull / (G * max(nAvail - 1, 0.5))
	local need = CFG.minAGL
	if fy < 0 then
		-- frames to roll the lift back up, then the pull-out arc itself
		local rollFrames = acos(Clamp(uy, -1, 1)) / def.rollMax
		local onsetFrames = max(nAvail - s.n, 0) / def.gOnset * 0.5
		need = need + pullR * (1 - sqrt(1 - fy * fy)) - fy * v * (CFG.reactFrames + rollFrames + onsetFrames)
	end
	if agl < need then
		if s.mode == "runin" then SetMode(s, "break") end
		local hfx, _, hfz = Norm(fx, 0, fz)
		local h = sqrt(1 - CFG.breakClimb * CFG.breakClimb)
		dx, dy, dz, gLimit, hx = hfx * h, CFG.breakClimb, hfz * h, def.gMax, nil
	end

	local stunned = spGetUnitIsStunned(unitID)
	local nCmd, pCmd = 1, 0
	if stunned then
		nCmd, pCmd = 1, 0
	elseif hx then
		-- scripted manoeuvre: put the lift where we're told and pull
		local c = Dot(ux, uy, uz, hx, hy, hz)
		local sn = Dot(hx, hy, hz, Cross(fx, fy, fz, ux, uy, uz))
		local err = atan2(sn, c)
		pCmd = RollRateFor(err, def)
		nCmd = gLimit * max(c, 0)
	else
		-- wings-level frame: u0 = lift straight up (as far as the flight path allows), r0 = right wing
		local hl = sqrt(1 - fy * fy) -- cos of the climb angle
		local u0x, u0y, u0z
		if hl > 0.05 then
			u0x, u0y, u0z = -fx * fy / hl, hl, -fz * fy / hl
		else -- going straight up or down: "level" is wherever the lift points now
			u0x, u0y, u0z = ux, uy, uz
		end
		local r0x, r0y, r0z = Cross(fx, fy, fz, u0x, u0y, u0z)
		-- how far off, and which way, is the wanted direction?
		local cosT = Clamp(Dot(fx, fy, fz, dx, dy, dz), -1, 1)
		local theta = acos(cosT)
		local eSide = Dot(dx, dy, dz, r0x, r0y, r0z)
		local eUp = Dot(dx, dy, dz, u0x, u0y, u0z)
		local hdx, _, hdz = Norm(dx, 0, dz)
		local headingOff = acos(Clamp((fx * hdx + fz * hdz) / max(hl, 1e-3), -1, 1))
		if headingOff > 1.0 and abs(fy) < 0.5 then
			-- big heading change: turn round in the horizontal, not over the top
			local side = (eSide > 0.02 and 1) or (eSide < -0.02 and -1) or s.turnSide or 1
			s.turnSide = side
			eSide, eUp = side, Clamp(eUp, -0.3, 0.3)
		end
		local el = sqrt(eSide * eSide + eUp * eUp)
		if el > 1e-6 then eSide, eUp = eSide / el, eUp / el else eSide, eUp = 0, 0 end
		local nLim = min(gLimit or def.gMax, nAvail)
		local wMax = G * nLim / max(v, 0.1)
		local w = (theta > pi * 0.5) and wMax or min(wMax, CFG.turnGain * theta)
		local aSide, aUp = v * w * eSide, v * w * eUp
		-- nose down only as hard as pushing to negativeG allows with the wings level
		aUp = max(aUp, G * (CFG.negativeG - hl))
		-- lift = wanted turn acceleration + what holds the path up against gravity
		local liftUp = aUp + G * hl
		local tx, ty, tz, nReq
		if liftUp < 0 and abs(aSide) < 0.5 * G then
			-- push over with the wings level (and roll upright first if we're not)
			tx, ty, tz = u0x, u0y, u0z
			nReq = liftUp / G
		else
			local lx, ly, lz = aSide * r0x + liftUp * u0x, aSide * r0y + liftUp * u0y, aSide * r0z + liftUp * u0z
			local lift
			tx, ty, tz, lift = Norm(lx, ly, lz)
			nReq = lift / G
			if lift == 0 then tx, ty, tz = u0x, u0y, u0z end
		end
		-- roll the lift onto the wanted direction, pull (or push) once it's there
		local c = Dot(ux, uy, uz, tx, ty, tz)
		local sn = Dot(tx, ty, tz, Cross(fx, fy, fz, ux, uy, uz))
		local err = atan2(sn, c)
		pCmd = RollRateFor(err, def)
		nCmd = nReq * max(c, 0)
		-- mid-roll, keep enough lift to hold the nose up
		if nReq > 0 and abs(err) > 0.35 and uy > 0.3 then
			nCmd = max(nCmd, min(hl / uy, 2) * 0.9)
		end
		nCmd = Clamp(nCmd, CFG.negativeG, nLim)
	end
	nCmd = Clamp(nCmd, CFG.negativeG, nAvail)

	-- roll and g onset are not instant
	local p = s.p + Clamp(pCmd - s.p, -def.rollAccel, def.rollAccel)
	local n = s.n + Clamp(nCmd - s.n, -def.gOnset * 1.5, def.gOnset)
	s.p, s.n = p, n

	-- roll: turn the lift vector about the flight path (positive = right wing down)
	if p ~= 0 then
		ux, uy, uz = Rotate(ux, uy, uz, fx, fy, fz, p)
	end

	-- speed: thrust - drag - induced drag - gravity along the path
	local throttle = s.throttle or 1
	local vRel = def.vMax / max(v, def.vMax * 0.3)
	local accel = def.thrust * throttle - def.parasitic * v * v - def.induced * n * n * vRel * vRel - G * fy
	local newV = Clamp(v + accel, def.vMax * CFG.minSpeedMult, def.vMax * CFG.maxSpeedMult)

	-- direction: lift and the cross-path part of gravity bend the flight path
	local ax = n * G * ux + fx * fy * G
	local ay = n * G * uy - G + fy * fy * G
	local az = n * G * uz + fz * fy * G
	local nfx, nfy, nfz = Norm(fx * v + ax, fy * v + ay, fz * v + az)
	-- keep the lift vector perpendicular to the new path
	local d = Dot(ux, uy, uz, nfx, nfy, nfz)
	ux, uy, uz = Norm(ux - d * nfx, uy - d * nfy, uz - d * nfz)
	if ux == 0 and uy == 0 and uz == 0 then ux, uy, uz = Norm(-nfx * nfy, 1 - nfy * nfy, -nfz * nfy) end

	s.fx, s.fy, s.fz = nfx, nfy, nfz
	s.ux, s.uy, s.uz = ux, uy, uz
	s.v = newV

	-- never into the ground
	local vy = nfy * newV
	if y + vy < groundH + 10 and vy < 0 then
		vy = 0
	end

	-- body: the flight path plus a little angle of attack when pulling
	local aoa = Clamp(CFG.aoaPerG * n * (def.vCorner / max(newV, 0.1)) ^ 2, -CFG.aoaMax * 0.4, CFG.aoaMax)
	local ca, sa = cos(aoa), sin(aoa)
	local bfx, bfy, bfz = Norm(nfx * ca + ux * sa, nfy * ca + uy * sa, nfz * ca + uz * sa)
	local bux, buy, buz = Norm(ux * ca - nfx * sa, uy * ca - nfy * sa, uz * ca - nfz * sa)
	local rx, ry, rz = Norm(Cross(bfx, bfy, bfz, bux, buy, buz))
	if setDirectionFull then
		if not pcall(spSetUnitDirection, unitID, bfx, bfy, bfz, rx, ry, rz) then
			setDirectionFull = false
			Spring.Echo("[unit_aeroFlight] SetUnitDirection takes no right vector on this engine: aeros won't show their bank")
		end
	end
	if not setDirectionFull then
		spSetUnitDirection(unitID, bfx, bfy, bfz)
		bux, buy, buz = Norm(-bfx * bfy, 1 - bfy * bfy, -bfz * bfy) -- what the engine makes of it
	end

	local sx, sy, sz = Precompensate(def, nfx * newV, vy, nfz * newV, bfx, bfy, bfz, bux, buy, buz)
	spSetUnitVelocity(unitID, sx, sy, sz)
end

--------------------------------------------------------------------------------
-- Legs: fixed paths in and out of a dropship's hangar and through the atmosphere, flown on MoveCtrl since
-- they start or end inside a hull or far above the engine's height cap. outpost_airCon.lua calls these.
-- The callbacks get true when the leg was flown to its end, false if the plane was lost or had to break off.
--------------------------------------------------------------------------------

local LEG = {
	launchFrames  = 52,    -- out of the hangar
	launchRun     = 320,   -- to this far from the hull
	launchSpeed   = 0.85,  -- all speeds as a fraction of top speed
	gateRun       = 380,   -- lined up with the hangar this far from the hull
	gateSpeed     = 0.55,
	dockSpeed     = 0.3,
	diveRate      = 10,    -- mean descent from a hangar high above the ground, elmos per frame
	entryFrames   = 200,   -- from orbit
	entryHeight   = 9000,
	entryBack     = 2200,  -- it starts this far behind the Dropzone, seen from the target
	entryFall     = -75,
	climbFrames   = 240,   -- back to orbit
	climbHeight   = 10000,
	climbRun      = 2600,
	climbSpeed    = 95,
	bankG         = 0.12,  -- higher: less bank in the turns
	clearance     = 90,    -- over the ground on the way to the hangar
}

local legs = {} -- unitID = leg

-- leg = {x, y, z, vx, vy, vz = where it ends and how fast, frames, abort = function() break off?, clearance, done,
-- level = it still has the ship's vertical speed: the nose doesn't follow that}
local function StartLeg(unitID, leg)
	local s, old = planes[unitID], legs[unitID]
	leg.x0, leg.y0, leg.z0 = spGetUnitPosition(unitID)
	if leg.from then
		leg.x0, leg.y0, leg.z0, leg.vx0, leg.vy0, leg.vz0 = unpack(leg.from)
	elseif old then
		leg.vx0, leg.vy0, leg.vz0 = old.nowX, old.nowY, old.nowZ
	elseif s then
		leg.vx0, leg.vy0, leg.vz0 = s.fx * s.v, s.fy * s.v, s.fz * s.v
	else
		leg.vx0, leg.vy0, leg.vz0 = spGetUnitVelocity(unitID)
	end
	leg.nowX, leg.nowY, leg.nowZ = leg.vx0, leg.vy0, leg.vz0
	leg.n, leg.lift, leg.aSide, leg.unitDefID = 0, 0, old and old.aSide or 0, spGetUnitDefID(unitID)
	planes[unitID], pending[unitID], grounded[unitID] = nil, nil, nil
	legs[unitID] = leg
	Spring.MoveCtrl.Enable(unitID)
	Spring.MoveCtrl.SetGravity(unitID, 0)
	Spring.MoveCtrl.SetPosition(unitID, leg.x0, leg.y0, leg.z0)
end

local function EndLeg(unitID, leg, finished)
	legs[unitID] = nil
	if finished and leg.next then
		leg.next()
	elseif not (finished and leg.last) then -- back to free flight
		Spring.MoveCtrl.Disable(unitID)
		spSetUnitVelocity(unitID, leg.nowX, leg.nowY, leg.nowZ)
		pending[unitID] = leg.unitDefID
	end
	if leg.done then leg.done(finished) end
end

local FlyLeg
function FlyLeg(unitID, leg)
	if leg.abort and leg.abort() then
		EndLeg(unitID, leg, false)
		return
	end
	if leg.n >= leg.frames then
		EndLeg(unitID, leg, true)
		if legs[unitID] then return FlyLeg(unitID, legs[unitID]) end -- straight on with the next one
		return
	end
	leg.n = leg.n + 1
	local frames = leg.frames
	local function Path(s, p0, v0, p1, v1) -- quintic, no acceleration at either end
		local s3 = s * s * s
		return p0 + (p1 - p0) * s3 * (10 - 15 * s + 6 * s * s)
			+ v0 * frames * (s - s3 * (6 - 8 * s + 3 * s * s))
			+ v1 * frames * s3 * (-4 + 7 * s - 3 * s * s)
	end
	local s = leg.n / frames
	local x, y, z = Path(s, leg.x0, leg.vx0, leg.x, leg.vx), Path(s, leg.y0, leg.vy0, leg.y, leg.vy), Path(s, leg.z0, leg.vz0, leg.z, leg.vz)
	if leg.clearance then -- hills
		local wanted = 0
		for ahead = 0, 40, 10 do
			local t = min(1, (leg.n + ahead) / frames)
			local px, pz = Path(t, leg.x0, leg.vx0, leg.x, leg.vx), Path(t, leg.z0, leg.vz0, leg.z, leg.vz)
			wanted = max(wanted, spGetGroundHeight(px, pz) + leg.clearance - Path(t, leg.y0, leg.vy0, leg.y, leg.vy))
		end
		leg.lift = leg.lift + (wanted - leg.lift) * 0.1
		y = y + leg.lift * Clamp((1 - s) * 4, 0, 1)
	end
	local cx, cy, cz = spGetUnitPosition(unitID)
	local vx, vy, vz = x - cx, y - cy, z - cz
	Spring.MoveCtrl.SetVelocity(unitID, vx, vy, vz)

	-- nose along the path, banked into the turns
	local fx, fy, fz, speed = Norm(vx, leg.level and vy * s * s or vy, vz)
	if speed > 0.5 then
		local hl = sqrt(fx * fx + fz * fz)
		if hl > 0.02 then leg.hx, leg.hz = fx / hl, fz / hl end
		local hx, hz = leg.hx or 0, leg.hz or 1
		local rx, ry, rz = Cross(hx, 0, hz, 0, 1, 0) -- right wing, level
		leg.aSide = leg.aSide + ((vx - leg.nowX) * rx + (vz - leg.nowZ) * rz - leg.aSide) * 0.12
		local bank = Clamp(atan2(leg.aSide, LEG.bankG), -1.2, 1.2)
		rx, ry, rz = Rotate(rx, ry, rz, fx, fy, fz, bank)
		if setDirectionFull then spSetUnitDirection(unitID, fx, fy, fz, rx, ry, rz) else spSetUnitDirection(unitID, fx, fy, fz) end
	end
	leg.nowX, leg.nowY, leg.nowZ = vx, vy, vz
end

local function TopSpeed(unitID)
	return UnitDefs[spGetUnitDefID(unitID)].speed / 30
end

local function CruiseHeight(unitID, x, z)
	local ud = UnitDefs[spGetUnitDefID(unitID)]
	local def = aeroDefs[ud.id]
	return max(spGetGroundHeight(x, z), 0) + (def and def.cruiseAlt or (ud.wantedHeight or 300) * CFG.cruiseAltMult)
end

-- the hangar opens on both flanks of the ship
local function Flank(shipID)
	local _, _, right = Spring.GetUnitVectors(shipID)
	local rx, _, rz = Norm(right[1], 0, right[3])
	return rx, rz
end

-- dx, dz: which way it is going, index: they take turns between the two sides. done: once it is clear of the ship
local function LeaveHangar(unitID, shipID, hangar, dx, dz, index, done)
	local sx, sy, sz = spGetUnitPosition(shipID)
	local _, shipV = spGetUnitVelocity(shipID)
	local ox, oz = Flank(shipID)
	if (ox * dx + oz * dz < 0) ~= (index % 2 == 0) then ox, oz = -ox, -oz end
	local vMax = TopSpeed(unitID)
	local y0 = sy + hangar.height
	local inside, outside = hangar.radius * 0.3, hangar.radius + LEG.launchRun
	local speed = vMax * LEG.launchSpeed
	local x1, z1 = sx + ox * outside, sz + oz * outside
	local y1 = max(y0 + shipV * LEG.launchFrames * 0.45, spGetGroundHeight(sx, sz) + hangar.height,
		spGetGroundHeight(x1, z1) + LEG.clearance)
	StartLeg(unitID, {
		from = {sx + ox * inside, y0, sz + oz * inside, ox * vMax * 0.4, shipV, oz * vMax * 0.4},
		x = x1, y = y1, z = z1, vx = ox * speed, vy = 0, vz = oz * speed,
		frames = LEG.launchFrames, done = done, level = true,
		next = function()
			local cruise = CruiseHeight(unitID, x1, z1)
			local drop = y1 - cruise
			if drop < 500 then -- low enough
				Spring.MoveCtrl.Disable(unitID)
				spSetUnitVelocity(unitID, ox * speed, 0, oz * speed)
				pending[unitID] = spGetUnitDefID(unitID)
				return
			end
			-- down to where it can fly by itself
			local frames = math.ceil(max(90, drop / LEG.diveRate))
			local run = vMax * frames * 0.95
			local x2, z2 = x1 + (ox * 0.35 + dx * 0.65) * run, z1 + (oz * 0.35 + dz * 0.65) * run
			StartLeg(unitID, {
				x = x2, y = CruiseHeight(unitID, x2, z2), z = z2, vx = dx * vMax, vy = 0, vz = dz * vMax,
				frames = frames, clearance = LEG.clearance,
			})
		end,
	})
end

-- stillOpen(): is the hangar still there? done(true): it is inside
local function EnterHangar(unitID, shipID, hangar, stillOpen, done)
	local x, y, z = spGetUnitPosition(unitID)
	local sx, sy, sz = spGetUnitPosition(shipID)
	local ox, oz = Flank(shipID)
	if ox * (x - sx) + oz * (z - sz) < 0 then ox, oz = -ox, -oz end
	local vMax = TopSpeed(unitID)
	local gate = hangar.radius + LEG.gateRun
	local gx, gz = sx + ox * gate, sz + oz * gate
	local dist = sqrt((gx - x) ^ 2 + (gz - z) ^ 2)
	local speed = vMax * LEG.gateSpeed
	local hy = sy + hangar.height
	StartLeg(unitID, {
		x = gx, y = max(hy, spGetGroundHeight(gx, gz) + LEG.clearance), z = gz, vx = -ox * speed, vy = 0, vz = -oz * speed,
		frames = math.ceil(max(100, dist / (vMax * 0.75))), clearance = LEG.clearance,
		abort = function() return not stillOpen() end,
		next = function()
			local inside = hangar.radius * 0.2
			local slow = vMax * LEG.dockSpeed
			StartLeg(unitID, {
				x = sx + ox * inside, y = hy, z = sz + oz * inside, vx = -ox * slow, vy = 0, vz = -oz * slow,
				frames = math.ceil((gate - inside) / ((speed + slow) * 0.5)), last = true,
				abort = function() return not spValidUnitID(shipID) or spGetUnitIsDead(shipID) end,
				done = done,
			})
		end,
	})
	legs[unitID].done = function(finished)
		if not finished then done(false) end
	end
end

-- drop from orbit to cruise height at x, z, heading dx, dz
local function EnterAtmosphere(unitID, x, z, dx, dz, first, done)
	local vMax = TopSpeed(unitID)
	local y = CruiseHeight(unitID, x, z)
	StartLeg(unitID, {
		from = {x - dx * LEG.entryBack, y + LEG.entryHeight, z - dz * LEG.entryBack, dx * vMax, LEG.entryFall, dz * vMax},
		x = x, y = y, z = z, vx = dx * vMax, vy = 0, vz = dz * vMax,
		frames = LEG.entryFrames, clearance = 200, done = done,
	})
	for delay = 0, 20, 10 do
		GG.EmitLupsSfx(unitID, "dropship_hull_heat", 1, {count = 40, pos = {0,0,0}, repeatEffect = 3, delay = delay})
	end
	if first then Spring.PlaySoundFile("dropship_entry", 1, x, y, z) end
end

-- pull up into a near vertical climb, done: out of the atmosphere
local function LeaveAtmosphere(unitID, done)
	local x, y, z = spGetUnitPosition(unitID)
	local vx, _, vz = spGetUnitVelocity(unitID)
	local hx, _, hz = Norm(vx, 0, vz)
	if hx == 0 and hz == 0 then hz = 1 end
	StartLeg(unitID, {
		x = x + hx * LEG.climbRun, y = y + LEG.climbHeight, z = z + hz * LEG.climbRun,
		vx = hx * 12, vy = LEG.climbSpeed, vz = hz * 12,
		frames = LEG.climbFrames, last = true,
		done = function(finished) if finished then done() end end,
	})
	Spring.PlaySoundFile("dropship_burn", 0.6, x, y, z)
end

--------------------------------------------------------------------------------
-- Callins
--------------------------------------------------------------------------------

function gadget:UnitCreated(unitID, unitDefID)
	if aeroDefs[unitDefID] then
		pending[unitID] = unitDefID
	end
end

function gadget:UnitDestroyed(unitID)
	planes[unitID] = nil
	pending[unitID] = nil
	grounded[unitID] = nil
	local leg = legs[unitID]
	legs[unitID] = nil
	if leg and leg.done then leg.done(false) end
end

function gadget:GameFrame(n)
	for unitID, unitDefID in pairs(pending) do
		pending[unitID] = nil
		TakeOver(unitID, unitDefID)
	end
	-- a plane the engine wants to land (or crash) goes back to the engine until it flies again
	if n % 300 == 0 then
		UpdateMapTop() -- terraforming can raise the cap
		for _, s in pairs(planes) do s.ceiling = mapTop + (s.def.ud.wantedHeight or 300) * 5 end
	end
	if n % 15 == 0 then
		for unitID, s in pairs(planes) do
			local md = spGetUnitMoveTypeData(unitID)
			local state = md and md.aircraftState
			if state == "landing" or state == "landed" or state == "crashing" then
				local unitDefID = s.unitDefID
				Release(unitID)
				grounded[unitID] = unitDefID
			end
		end
		for unitID, unitDefID in pairs(grounded) do
			local md = spValidUnitID(unitID) and spGetUnitMoveTypeData(unitID)
			if not md then
				grounded[unitID] = nil
			elseif md.aircraftState == "flying" then
				grounded[unitID] = nil
				pending[unitID] = unitDefID
			end
		end
	end
	for unitID, s in pairs(planes) do
		Fly(unitID, s)
	end
	if next(legs) then
		local flying = {}
		for unitID in pairs(legs) do flying[#flying + 1] = unitID end
		for _, unitID in ipairs(flying) do
			if legs[unitID] then FlyLeg(unitID, legs[unitID]) end
		end
	end
end

function gadget:Initialize()
	UpdateMapTop()
	if not next(aeroDefs) then
		gadgetHandler:RemoveGadget()
		return
	end
	-- /luarules reload: take over aeros already in the air
	for _, unitID in ipairs(spGetAllUnits()) do
		local unitDefID = spGetUnitDefID(unitID)
		if aeroDefs[unitDefID] then
			pending[unitID] = unitDefID
		end
	end
end

function gadget:Shutdown()
	for unitID in pairs(planes) do
		Release(unitID)
	end
end

-- other gadgets can hand a plane back to the engine (or take it again)
GG.AeroFlight = {
	Release = Release,
	TakeOver = function(unitID)
		local unitDefID = spGetUnitDefID(unitID)
		if aeroDefs[unitDefID] then pending[unitID] = unitDefID end
	end,
	IsFlown = function(unitID) return planes[unitID] ~= nil end,
	LeaveHangar = LeaveHangar,
	EnterHangar = EnterHangar,
	EnterAtmosphere = EnterAtmosphere,
	LeaveAtmosphere = LeaveAtmosphere,
}
