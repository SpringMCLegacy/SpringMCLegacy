function gadget:GetInfo()
	return {
		name      = "Unit - Battle Armor Hops",
		desc      = "Battle Armor move by quick, short jump-jet hops and circle their targets while firing",
		author    = "Claude (for MCL)",
		date      = "2026-12-18",
		license   = "GNU GPL v2 or later",
		layer     = 30, -- after the drone launcher (layer 28) that spawns and loads squads
		enabled   = true,
	}
end

if not gadgetHandler:IsSyncedCode() then
	return false
end

--------------------------------------------------------------------------------
-- Every Battle Armor unit (customParams.baseclass == "infantry": Clan Elementals and Inner Sphere Standard
-- alike) is driven by this one gadget. The engine still does the pathing and the orders; this gadget takes
-- the unit off the ground in a short ballistic hop (MoveCtrl, like unit_jumpjets.lua) every 0 to 1 second:
--   * travelling: hops follow the engine's path, each one jittered sideways so the squad is hard to lead
--   * fighting:   hops circle the target at weapon range, often flipping direction or darting in and out
-- Between hops the unit only walks at a fraction of its speed. Animation hooks are in
-- scripts/Anims/BattleArmor.lua (BA_Crouch, BA_Launch, BA_Land).
--------------------------------------------------------------------------------

-- Tuning (distances in elmos; an Elemental is 13 elmos tall). Per-unit overrides through unitDef
-- customParams: bahopmin, bahopmax, bahopspeed.
local CFG = {
	hopMin         = 75,    -- shortest hop
	hopMax         = 340,   -- longest hop
	hopSpeedMin    = 3.0,   -- horizontal speed in the air, elmos per frame (v1 was 5.5..8: too flea-like)
	hopSpeedMax    = 4.4,
	arcMin         = 0.28,  -- apex height as a fraction of the hop length (high arcs = hang time)
	arcMax         = 0.75,
	arcFloor       = 16,    -- lowest apex
	minAirFrames   = 16,
	maxAirFrames   = 50,
	redirectChance = 0.55,  -- chance of a mid-air jet kick that changes course...
	redirect2Chance = 0.3,  -- ...and of a second one after that
	redirectMin    = 0.35,  -- course change, radians either way
	redirectMax    = 0.95,
	redirectKick   = 0.6,   -- upward speed the kick adds (elmos per frame), stretching the hang time
	crouchFrames   = 8,     -- wind-up before take-off
	combatPause    = 60,    -- longest wait on the ground between hops in a fight (frames, 30 = 1 s)
	travelPause    = 60,    -- longest wait between hops when just travelling
	pauseCurve     = 1.3,   -- > 1 makes short waits more common
	walkSpeedMult  = 0.35,  -- ground speed between hops, fraction of the unitDef speed
	engageMin      = 0.45,  -- circling radius, fraction of the primary weapon's range
	engageMax      = 0.85,
	engageChase    = 1.6,   -- start circling once the target is within this many weapon ranges
	flipChance     = 0.3,   -- chance per hop to reverse the circling direction
	dartChance     = 0.2,   -- chance per hop to dart straight in or out instead of circling
	travelJitter   = 0.5,   -- radians either side of the path a travel hop may veer
	spacing        = 16,    -- keep landing spots this far from squad-mates' landing spots
	goalSlack      = 30,    -- walk (don't hop) the last bit to a move goal closer than this
	failsToWalk    = 6,     -- after this many hops in a row can't find a landing spot...
	walkFrames     = 60,    -- ...walk at full speed this long before trying again
	maxWaterDepth  = 2,     -- BA movedef depth: no landing in deeper water
}

local MoveCtrl          = Spring.MoveCtrl
local mcEnable          = MoveCtrl.Enable
local mcDisable         = MoveCtrl.Disable
local mcSetPosition     = MoveCtrl.SetPosition
local mcSetRotation     = MoveCtrl.SetRotation
local mcSetHeading      = MoveCtrl.SetHeading
local mcSetGMTData      = MoveCtrl.SetGroundMoveTypeData
local mcSetVelocity     = MoveCtrl.SetVelocity

local spGetUnitBasePosition   = Spring.GetUnitBasePosition
local spGetUnitVelocity       = Spring.GetUnitVelocity
local spGetUnitHeading        = Spring.GetUnitHeading
local spGetUnitDefID          = Spring.GetUnitDefID
local spGetUnitIsDead         = Spring.GetUnitIsDead
local spValidUnitID           = Spring.ValidUnitID
local spGetUnitTransporter    = Spring.GetUnitTransporter
local spGetUnitWeaponTarget   = Spring.GetUnitWeaponTarget
local spGetUnitMoveTypeData   = Spring.GetUnitMoveTypeData
local spGetUnitCurrentCommand = Spring.GetUnitCurrentCommand
local spGetUnitCommands       = Spring.GetUnitCommands
local spGetGroundHeight       = Spring.GetGroundHeight
local spTestMoveOrder         = Spring.TestMoveOrder
local spSetUnitLeaveTracks    = Spring.SetUnitLeaveTracks
local spSetUnitRulesParam     = Spring.SetUnitRulesParam
-- Spring.UnitScript.GetScriptEnv / CallAsUnit are installed by the LUS gadget (unit_script.lua) after this
-- file loads, so look them up when called

local random, sqrt, sin, cos, atan2, abs, max, min, floor, pi =
	math.random, math.sqrt, math.sin, math.cos, math.atan2, math.abs, math.max, math.min, math.floor, math.pi
local TWO_PI = 2 * pi
local CMD_ATTACK = CMD.ATTACK
local MAP_X, MAP_Z = Game.mapSizeX, Game.mapSizeZ

local baDefs = {}  -- unitDefID = {hopMin, hopMax, speedMin, speedMax, range, walkSpeed, fullSpeed}
local units = {}   -- unitID = state
local landings = {} -- unitID = {x, z} of where each airborne/crouching unit will land

local Redirect -- below

local function Rand(a, b) return a + (b - a) * random() end

local function Dist2(ax, az, bx, bz)
	local dx, dz = ax - bx, az - bz
	return sqrt(dx * dx + dz * dz)
end

-- shortest signed difference between two angles
local function AngleDiff(a, b)
	local d = (b - a) % TWO_PI
	if d > pi then d = d - TWO_PI end
	return d
end

-- unit heading as an angle (0 = facing +z), from the engine's 16-bit heading
local function HeadingAngle(unitID)
	return (spGetUnitHeading(unitID) or 0) * pi / 32768
end

local function SetFacing(unitID, angle)
	if mcSetHeading then
		local h = floor(((angle + pi) % TWO_PI - pi) * 32768 / pi + 0.5)
		if h > 32767 then h = 32767 elseif h < -32768 then h = -32768 end
		mcSetHeading(unitID, h)
	else
		mcSetRotation(unitID, 0, angle, 0)
	end
end

local function CallScript(unitID, name, ...)
	local lus = Spring.UnitScript
	local env = lus.GetScriptEnv and lus.GetScriptEnv(unitID)
	if env and env[name] then
		lus.CallAsUnit(unitID, env[name], ...)
	end
end

local function SetWalkSpeed(unitID, def, full)
	local speed = full and def.fullSpeed or def.walkSpeed
	pcall(mcSetGMTData, unitID, {maxSpeed = speed, maxWantedSpeed = speed})
end

--------------------------------------------------------------------------------
-- Where to go
--------------------------------------------------------------------------------

local function TargetOf(unitID, numWeapons)
	if spGetUnitCurrentCommand then
		local cmdID, _, _, p1, p2 = spGetUnitCurrentCommand(unitID)
		if cmdID == CMD_ATTACK and p1 and not p2 and spValidUnitID(p1) and not spGetUnitIsDead(p1) then
			return p1
		end
	else
		local cmds = spGetUnitCommands(unitID, 1)
		local c = cmds and cmds[1]
		if c and c.id == CMD_ATTACK and #c.params == 1 and spValidUnitID(c.params[1]) and not spGetUnitIsDead(c.params[1]) then
			return c.params[1]
		end
	end
	for w = 1, numWeapons do
		local targetType, _, targetID = spGetUnitWeaponTarget(unitID, w)
		if targetType == 1 and targetID and spValidUnitID(targetID) and not spGetUnitIsDead(targetID) then
			return targetID
		end
	end
end

local function Field(t, a, b)
	local v = t[a]
	if v == nil then v = t[b] end
	return tonumber(v)
end

-- the point the engine is walking the unit towards (next path waypoint) and its final goal, if it is moving
local function Heading(unitID, x, z)
	local md = spGetUnitMoveTypeData and spGetUnitMoveTypeData(unitID)
	local wx, wz, gx, gz, active
	if md then
		local ps = md.progressState
		active = (ps == "active" or ps == 1)
		wx, wz = Field(md, "currwaypointx", "currWayPointX"), Field(md, "currwaypointz", "currWayPointZ")
		gx, gz = Field(md, "goalx", "goalPosX"), Field(md, "goalz", "goalPosZ")
	end
	if not gx and spGetUnitCurrentCommand then -- fall back on the order's own map position
		local cmdID, _, _, p1, p2, p3 = spGetUnitCurrentCommand(unitID)
		if cmdID and p3 then gx, gz = p1, p3 end
	end
	local vx, _, vz = spGetUnitVelocity(unitID)
	local speed = vx and sqrt(vx * vx + vz * vz) or 0
	if not active and speed < 0.15 then return nil end
	local goalDist = gx and Dist2(x, z, gx, gz)
	if goalDist and goalDist < CFG.goalSlack then return nil end
	if wx and Dist2(x, z, wx, wz) > 8 then
		return atan2(wx - x, wz - z), goalDist
	elseif gx and goalDist then
		return atan2(gx - x, gz - z), goalDist
	elseif speed >= 0.15 then
		return atan2(vx, vz), goalDist
	end
end

--------------------------------------------------------------------------------
-- Is that a good place to land?
--------------------------------------------------------------------------------

local function LandingOK(unitID, unitDefID, sx, sy, sz, gx, gz, apex)
	if gx < 16 or gz < 16 or gx > MAP_X - 16 or gz > MAP_Z - 16 then return false end
	local gy = spGetGroundHeight(gx, gz)
	if gy < -CFG.maxWaterDepth then return false end
	if spTestMoveOrder and not spTestMoveOrder(unitDefID, gx, gy, gz) then return false end
	for otherID, spot in pairs(landings) do
		if otherID ~= unitID and Dist2(gx, gz, spot[1], spot[2]) < CFG.spacing then return false end
	end
	-- clear the ground along the way: raise the arc over bumps and walls, up to a limit
	local maxApex = max(40, Dist2(sx, sz, gx, gz) * 0.7)
	for i = 1, 7 do
		local f = i / 8
		local x, z = sx + (gx - sx) * f, sz + (gz - sz) * f
		local need = (spGetGroundHeight(x, z) + 4 - (sy + (gy - sy) * f)) / (4 * f * (1 - f))
		if need > apex then
			if need > maxApex then return false end
			apex = need
		end
	end
	return true, gy, apex
end

--------------------------------------------------------------------------------
-- Planning a hop
--------------------------------------------------------------------------------

local function Apex(dist, sy, gy)
	return max(CFG.arcFloor, dist * Rand(CFG.arcMin, CFG.arcMax)) + max(0, gy - sy) * 0.5
end

-- circle the target: returns landing x, z, facing angle (towards the target)
local function CirclePlans(s, def, x, z, tx, tz)
	local plans = {}
	local r = max(1, Dist2(x, z, tx, tz))
	local R = def.range
	local bearing = atan2(x - tx, z - tz)
	if random() < CFG.flipChance then s.circleDir = -s.circleDir end
	for attempt = 1, 6 do
		local dir = (attempt % 2 == 1) and s.circleDir or -s.circleDir
		local want = R * Rand(CFG.engageMin, CFG.engageMax)
		local nr, nb
		if random() < CFG.dartChance or r > R * CFG.engageMax * 1.15 then
			-- dart in or out (and close in when out of range), still a little sideways
			nr = (r > want) and max(want, r - Rand(def.hopMin, def.hopMax)) or min(want + 0.15 * R, r + Rand(def.hopMin, def.hopMax))
			nb = bearing + dir * Rand(0.05, 0.3)
		else
			nr = r + (want - r) * 0.6 + Rand(-0.1, 0.1) * R
			local len = Rand(def.hopMin, def.hopMax)
			nb = bearing + dir * min(1.4, max(0.2, len / max(nr, 1)))
		end
		nr = max(nr, 30)
		local gx, gz = tx + nr * sin(nb), tz + nr * cos(nb)
		-- keep each hop a hop: not too short or long
		local len = Dist2(x, z, gx, gz)
		if len > def.hopMax * 1.2 then
			local f = def.hopMax / len
			gx, gz = x + (gx - x) * f, z + (gz - z) * f
		end
		plans[#plans + 1] = {gx, gz, atan2(tx - gx, tz - gz)}
	end
	return plans
end

local function TravelPlans(def, x, z, angle, goalDist)
	local plans = {}
	for attempt = 1, 5 do
		local spread = CFG.travelJitter * (1 - (attempt - 1) * 0.2)
		local a = angle + Rand(-spread, spread)
		local len = Rand(def.hopMin, def.hopMax) * (1 - (attempt - 1) * 0.15)
		if goalDist then len = min(len, goalDist + 10) end
		plans[#plans + 1] = {x + len * sin(a), z + len * cos(a), a}
	end
	return plans
end

local function StartHop(unitID, s, def, frame)
	local x, y, z = spGetUnitBasePosition(unitID)
	if not x then return false end
	local plans, fighting
	local targetID = TargetOf(unitID, def.numWeapons)
	if targetID then
		local tx, _, tz = spGetUnitBasePosition(targetID)
		if tx and Dist2(x, z, tx, tz) < def.range * CFG.engageChase then
			plans = CirclePlans(s, def, x, z, tx, tz)
			fighting = true
		end
	end
	if not plans then
		local angle, goalDist = Heading(unitID, x, z)
		if not angle then return nil end -- nowhere to go: stand
		plans = TravelPlans(def, x, z, angle, goalDist)
	end
	for _, p in ipairs(plans) do
		local gx, gz, facing = p[1], p[2], p[3]
		local dist = Dist2(x, z, gx, gz)
		if dist >= 12 then
			local gyGuess = spGetGroundHeight(gx, gz)
			local apex = Apex(dist, y, gyGuess)
			local ok, gy
			ok, gy, apex = LandingOK(unitID, s.unitDefID, x, y, z, gx, gz, apex)
			if ok then
				local speed = Rand(def.speedMin, def.speedMax)
				s.sx, s.sy, s.sz = x, y, z
				s.gx, s.gy, s.gz = gx, gy, gz
				s.apex = apex
				s.air = max(CFG.minAirFrames, min(CFG.maxAirFrames, floor(dist / speed + 0.5)))
				s.hspeed = speed
				s.targetID = fighting and targetID or nil
				-- mid-air course changes: when (fraction of the first arc), and how many
				s.redirects = 0
				if random() < CFG.redirectChance then
					s.redirects = (random() < CFG.redirect2Chance) and 2 or 1
				end
				s.redirectAt = floor(s.air * Rand(0.3, 0.55))
				s.face0 = HeadingAngle(unitID)
				s.face1 = facing
				s.fighting = fighting
				-- hop direction in the unit's frame at take-off-facing (left, forward), for the animation
				local dx, dz = (gx - x) / dist, (gz - z) / dist
				local fa = facing
				s.lx = dx * cos(fa) - dz * sin(fa)
				s.lz = dx * sin(fa) + dz * cos(fa)
				landings[unitID] = {gx, gz}
				s.state, s.t = "crouch", 0
				mcEnable(unitID)
				mcSetVelocity(unitID, 0, 0, 0)
				spSetUnitLeaveTracks(unitID, false)
				CallScript(unitID, "BA_Crouch", CFG.crouchFrames, s.lx, s.lz)
				spSetUnitRulesParam(unitID, "hopping", 1)
				return true
			end
		end
	end
	return false
end

local function EndHop(unitID, s, frame, aborted)
	landings[unitID] = nil
	if s.state ~= "ground" then
		if not aborted and s.gx then
			mcSetPosition(unitID, s.gx, s.gy, s.gz)
		end
		mcSetVelocity(unitID, 0, 0, 0)
		mcDisable(unitID)
		spSetUnitLeaveTracks(unitID, true)
		CallScript(unitID, "BA_Land", s.lx or 0, s.lz or 1)
		spSetUnitRulesParam(unitID, "hopping", 0)
	end
	s.state, s.t = "ground", 0
	local pause = (s.fighting and CFG.combatPause or CFG.travelPause) * random() ^ CFG.pauseCurve
	s.nextHop = frame + floor(pause)
end

-- mid-air jet kick: a new arc from where the unit is now, veering off to a new landing spot
Redirect = function(unitID, s, def)
	s.redirects = s.redirects - 1
	local f = s.t / s.air
	local x = s.sx + (s.gx - s.sx) * f
	local z = s.sz + (s.gz - s.sz) * f
	local y = s.sy + (s.gy - s.sy) * f + 4 * f * (1 - f) * s.apex
	local vy = ((s.gy - s.sy) + 4 * (1 - 2 * f) * s.apex) / s.air -- current climb rate
	local rx, rz = s.gx - x, s.gz - z
	local rest = sqrt(rx * rx + rz * rz)
	local heading = atan2(rx, rz)
	local side = (random() < 0.5) and 1 or -1
	for attempt = 1, 4 do
		local a = heading + side * Rand(CFG.redirectMin, CFG.redirectMax)
		local len = max(25, min(def.hopMax, rest * Rand(0.8, 1.3)))
		local gx, gz = x + len * sin(a), z + len * cos(a)
		local n = max(10, min(CFG.maxAirFrames, floor(len / s.hspeed + 0.5)))
		local gy0 = spGetGroundHeight(gx, gz)
		-- arc that leaves with the current climb rate plus the kick
		local apex = max(3, ((max(vy, 0) + CFG.redirectKick) * n - (gy0 - y)) / 4)
		local ok, gy, newApex = LandingOK(unitID, s.unitDefID, x, y, z, gx, gz, apex)
		if ok then
			s.sx, s.sy, s.sz = x, y, z
			s.gx, s.gy, s.gz = gx, gy, gz
			s.apex, s.air, s.t = newApex, n, 0
			s.redirectAt = floor(n * Rand(0.35, 0.55))
			landings[unitID] = {gx, gz}
			s.face0 = s.face1
			local tx, _, tz
			if s.targetID and spValidUnitID(s.targetID) and not spGetUnitIsDead(s.targetID) then
				tx, _, tz = spGetUnitBasePosition(s.targetID)
			end
			s.face1 = tx and atan2(tx - gx, tz - gz) or a
			local dx, dz = sin(a), cos(a)
			s.lx = dx * cos(s.face1) - dz * sin(s.face1)
			s.lz = dx * sin(s.face1) + dz * cos(s.face1)
			CallScript(unitID, "BA_Redirect", n, s.lx, s.lz)
			return true
		end
		side = -side
	end
	return false
end

--------------------------------------------------------------------------------
-- Per frame
--------------------------------------------------------------------------------

local function Update(unitID, s, frame)
	local def = baDefs[s.unitDefID]
	if s.state == "crouch" then
		s.t = s.t + 1
		if s.t >= CFG.crouchFrames then
			s.state, s.t = "air", 0
			CallScript(unitID, "BA_Launch", s.air, s.lx, s.lz)
		end
	elseif s.state == "air" then
		s.t = s.t + 1
		if s.redirects > 0 and s.t == s.redirectAt and s.t < s.air - 6 then
			Redirect(unitID, s, def)
		end
		local f = s.t / s.air
		if f >= 1 then
			SetFacing(unitID, s.face1)
			EndHop(unitID, s, frame)
			return
		end
		local x = s.sx + (s.gx - s.sx) * f
		local z = s.sz + (s.gz - s.sz) * f
		local y = s.sy + (s.gy - s.sy) * f + 4 * f * (1 - f) * s.apex
		mcSetPosition(unitID, x, y, z)
		-- velocity along the arc, so the unit is drawn smoothly between frames
		local inv = 1 / s.air
		mcSetVelocity(unitID, (s.gx - s.sx) * inv, ((s.gy - s.sy) + 4 * (1 - 2 * f) * s.apex) * inv, (s.gz - s.sz) * inv)
		-- swing round to the new facing in the first part of the hop
		local turn = min(1, f / 0.4)
		SetFacing(unitID, s.face0 + AngleDiff(s.face0, s.face1) * turn)
	else -- on the ground
		if s.walkUntil then
			if frame < s.walkUntil then return end
			s.walkUntil = nil
			s.slowed = false
		end
		if not s.slowed then
			SetWalkSpeed(unitID, def, false)
			s.slowed = true
		end
		if frame < s.nextHop then return end
		local started = StartHop(unitID, s, def, frame)
		if started then
			s.fails = 0
		elseif started == nil then -- nothing to do
			s.nextHop = frame + 6
			s.fails = 0
		else -- wanted to hop but found nowhere to land
			s.fails = s.fails + 1
			s.nextHop = frame + 4
			if s.fails >= CFG.failsToWalk then
				s.fails = 0
				s.walkUntil = frame + CFG.walkFrames
				SetWalkSpeed(unitID, def, true)
			end
		end
	end
end

function gadget:GameFrame(frame)
	for unitID, s in pairs(units) do
		if (not spValidUnitID(unitID)) or spGetUnitIsDead(unitID) then
			units[unitID] = nil
			landings[unitID] = nil
		elseif spGetUnitTransporter(unitID) then
			if s.state ~= "ground" then EndHop(unitID, s, frame, true) end
			s.nextHop = frame + 15
			s.slowed = false -- set again once on the ground
		else
			Update(unitID, s, frame)
		end
	end
end

--------------------------------------------------------------------------------
-- Bookkeeping
--------------------------------------------------------------------------------

function gadget:UnitCreated(unitID, unitDefID)
	if not baDefs[unitDefID] then return end
	units[unitID] = {
		unitDefID = unitDefID,
		state = "ground",
		t = 0,
		nextHop = Spring.GetGameFrame() + 15,
		fails = 0,
		circleDir = (random() < 0.5) and 1 or -1,
		slowed = false,
	}
end

function gadget:UnitLoaded(unitID)
	local s = units[unitID]
	if s and s.state ~= "ground" then
		EndHop(unitID, s, Spring.GetGameFrame(), true)
	end
end

function gadget:UnitDestroyed(unitID)
	units[unitID] = nil
	landings[unitID] = nil
end

function gadget:Initialize()
	for unitDefID, ud in pairs(UnitDefs) do
		local cp = ud.customParams
		if cp.baseclass == "infantry" and ud.speed > 0 then
			local range = 0
			for w = 1, #ud.weapons do
				local wd = WeaponDefs[ud.weapons[w].weaponDef]
				if wd and w == 1 then range = wd.range end -- circle at the primary weapon's range
			end
			if range <= 0 then range = 300 end
			local speedMult = tonumber(cp.bahopspeed) or 1
			baDefs[unitDefID] = {
				hopMin = tonumber(cp.bahopmin) or CFG.hopMin,
				hopMax = tonumber(cp.bahopmax) or CFG.hopMax,
				speedMin = CFG.hopSpeedMin * speedMult,
				speedMax = CFG.hopSpeedMax * speedMult,
				range = range,
				numWeapons = #ud.weapons,
				fullSpeed = ud.speed,
				walkSpeed = ud.speed * CFG.walkSpeedMult,
			}
		end
	end
	for _, unitID in ipairs(Spring.GetAllUnits()) do
		gadget:UnitCreated(unitID, spGetUnitDefID(unitID))
	end
end

function gadget:Shutdown()
	for unitID, s in pairs(units) do
		if spValidUnitID(unitID) and not spGetUnitIsDead(unitID) then
			if s.state ~= "ground" then EndHop(unitID, s, 0, true) end
			if not spGetUnitTransporter(unitID) then SetWalkSpeed(unitID, baDefs[s.unitDefID], true) end
		end
	end
end
