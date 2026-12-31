function gadget:GetInfo()
	return {
		name		= "AI - Militia",
		desc		= "Every player's militia ally: builds its own bases, runs its own simulated economy and fights with its own vehicles",
		author		= "Claude, for zverofaust",
		date		= "26/12/26",
		license 	= "GNU GPL v2",
		layer		= 4, -- after game_spawn, game_flagManager and unit_script_helper
		enabled		= true,
	}
end

-- One Bot Buddy per playing team, whether a human or SmartBot runs that team. It is not part of
-- SmartBot: it has its own units, gives all of their orders itself and lets nobody else command
-- them (AllowCommand). The player's C-Bills, tonnage and salvage are never read or changed.
-- Every setting is in LuaRules/Configs/bot_buddy.lua. Issue #224.
--
-- With the modoption bot_buddy off there are no bases and no economy. The Vehicle Pad outpost is back
-- (outpost_vehiclePad.lua delivers its vehicles) and this gadget only leads those vehicles: a team's pad
-- takes the place of the HQ and the Factory. BASES tells the two apart.

if not gadgetHandler:IsSyncedCode() then
	local SELECTABLE = true -- false: the Militia's units can't be selected by their own side (Aidan, 2026-12-30: allow it)
	-- With false, not so for its enemies: the engine skips such a unit under the
	-- mouse altogether, and they have to be able to click on it to attack it
	local militia = {}

	local function Apply(unitID)
		if not Spring.ValidUnitID(unitID) then return end
		local own = not SELECTABLE and (Spring.GetSpectatingState() or Spring.GetUnitAllyTeam(unitID) == Spring.GetMyAllyTeamID())
		Spring.SetUnitNoSelect(unitID, own)
	end

	function gadget:PlayerChanged(playerID)
		if playerID ~= Spring.GetMyPlayerID() then return end
		for unitID in pairs(militia) do Apply(unitID) end
	end

	function gadget:Initialize()
		gadgetHandler:AddSyncAction("MILITIA_UNIT", function(_, unitID, alive)
			militia[unitID] = alive or nil
			if alive then Apply(unitID) end
		end)
	end
	return
end

local modOptions = Spring.GetModOptions()
local PAD_ID = UnitDefNames["outpost_vehiclepad"] and UnitDefNames["outpost_vehiclepad"].id -- only there with the modoption off
local BASES = not PAD_ID

local cfg = VFS.Include("LuaRules/Configs/bot_buddy.lua")
-- looked up when called: this file is read before api_delay.lua, so GG.Delay does not exist yet
local function DelayCall(...) return GG.Delay.DelayCall(...) end
local GetGroundHeight = Spring.GetGroundHeight
local GetUnitPosition = Spring.GetUnitPosition
local GetUnitHealth = Spring.GetUnitHealth
local GetUnitDefID = Spring.GetUnitDefID
local GetUnitTeam = Spring.GetUnitTeam
local GetUnitRulesParam = Spring.GetUnitRulesParam
local SetUnitRulesParam = Spring.SetUnitRulesParam
local GetUnitsInCylinder = Spring.GetUnitsInCylinder
local random, floor, ceil, max, min, sqrt, abs = math.random, math.floor, math.ceil, math.max, math.min, math.sqrt, math.abs

local GAIA_TEAM_ID = Spring.GetGaiaTeamID()
local MAP_X, MAP_Z = Game.mapSizeX, Game.mapSizeZ
local SQUARE = 16 -- elmos per footprint square (UnitDefs[].xsize counts half squares)
local PUBLIC, ALLIED = {public = true}, {allied = true}
local EMPTY = {}
local FACINGS = {[0] = {0, 1}, {1, 0}, {0, -1}, {-1, 0}} -- facing -> where the front points
local ARMY_CAP = tonumber(modOptions.bot_buddy_units) or cfg.armyCap -- lower when many teams play, see armyTotal
local INCOME_MULT = tonumber(modOptions.bot_buddy_income) or 1

local BEACON_ID = UnitDefNames["beacon"].id
local BEACON_POINT_ID = UnitDefNames["beacon_point"].id
local EXCAVATOR_ID = UnitDefNames[cfg.excavator.unit].id
local SALVAGER_ID = UnitDefNames[cfg.salvager.unit].id
local CMD_SUPPORT = GG.CustomCommands.GetCmdID("CMD_SUPPORT") -- APC scripts order their own squad loads

local BB = {} -- all functions, so the file stays clear of Lua's limit on locals
local buddies = {}    -- [teamID] = buddy
local owned = {}      -- [unitID] = buddy that runs this unit
local beacons = {}    -- [beaconID] = {x, z, radius}
local slots = {}      -- [beacon_pointID] = {x, z}
local typeOf = {}     -- [unitDefID] = "hq", "factory", ...
local halfSize = {}   -- [type] = half the width of the footprint in elmos
local combatDefs = {} -- [unitDefID] = {power, speed, class, move}
local structures = {} -- [unitID] = {id, half, hitFrame, worker}: the players' Outposts and turrets
local spots = {}      -- metal spots {x, z, rich, ownerID}
local seenBuildings = {} -- [allyTeam][unitID] = {x, z, type}: enemy buildings our side has seen
local YARD_NEAR, YARD_FAR = 80, 145 -- parking ring around a repair yard, inside its radius
local IS_TURRET = {turret = true, heavyturret = true} -- types with a gun unit on top
local guns = {}       -- [unitID of the gun on a turret] = its foundation in buddy.buildings
local exiting = {}    -- [unitID] = drive out of the factory
local ordering = false -- true while this gadget gives an order
local unselectable = {} -- [unitID] = true once the players' side knows that nobody may select it
local creating = false -- true while this gadget creates a unit
local frame = 0

for name, info in pairs(cfg.buildings) do
	local ud = UnitDefNames[info.unit]
	info.id, info.name = ud.id, name
	typeOf[ud.id] = name
	halfSize[name] = ud.xsize * 4 -- xsize is in 8 elmo squares
end

-- the ranges between which a long-range support vehicle (cfg.army.standoff) stands still and fires;
-- nil for everything that fights up close. It has to be able to use all of its long-range weapons
local function StandoffRange(ud)
	local role = (ud.tooltip or ""):match("^[^\n]*")
	local support = false
	for _, word in ipairs(cfg.army.standoff.roles) do support = support or role:find(word, 1, true) ~= nil end
	if not support or ud.canFly then return end
	local far, near
	for _, weapon in ipairs(ud.weapons) do
		local wd = WeaponDefs[weapon.weaponDef]
		if wd.range >= cfg.army.standoff.minRange then
			far = min(far or cfg.army.standoff.maxRange, wd.range * cfg.army.standoff.share)
			near = max(near or 0, tonumber(wd.customParams.minrange) or 0)
		end
	end
	return far, near
end

for unitDefID, ud in pairs(UnitDefs) do
	local cp = ud.customParams
	if (cp.baseclass == "vehicle" or cp.baseclass == "vtol") and not cp.support and unitDefID ~= EXCAVATOR_ID then
		local tons = tonumber(cp.tonnage) or 20
		combatDefs[unitDefID] = {
			power = tons, speed = tonumber(cp.speed) or 50,
			id = unitDefID, air = ud.canFly, price = ud.metalCost, weight = cp.weightclass,
			move = ud.canFly and "air" or (ud.moveDef and ud.moveDef.smClass == 2 and "hover") or "tank", -- 2 = the engine's hover class
		}
		combatDefs[unitDefID].far, combatDefs[unitDefID].near = StandoffRange(ud)
	elseif cp.baseclass == "mech" then
		combatDefs[unitDefID] = {power = 2 * (tonumber(cp.tonnage) or 50), mech = true}
	elseif cp.baseclass == "turret" or (cp.baseclass == "outpost" and ud.weapons and #ud.weapons > 0) then
		combatDefs[unitDefID] = {power = 30, static = true}
	end
end

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

local function Dist(x1, z1, x2, z2)
	local dx, dz = x1 - x2, z1 - z2
	return sqrt(dx * dx + dz * dz)
end

local function Alive(unitID)
	return unitID and Spring.ValidUnitID(unitID) and not Spring.GetUnitIsDead(unitID)
end

local function Order(unitID, cmdID, params, options)
	ordering = true
	Spring.GiveOrderToUnit(unitID, cmdID, params, options or EMPTY)
	ordering = false
end

-- heading = the exact way a building looks, if not straight along its facing
local function Create(name, x, z, facing, teamID, heading)
	creating = true
	local unitID = Spring.CreateUnit(name, x, GetGroundHeight(x, z), z, facing, teamID)
	if unitID and heading then Spring.SetUnitHeadingAndUpDir(unitID, heading, 0, 1, 0) end
	creating = false
	return unitID
end

-- a building's heading: its facing and a bit of a tilt, so a base doesn't look drawn with a ruler.
-- The footprint (what blocks the ground) stays square to the map, the engine can't turn that
local function Tilted(facing)
	local heading = facing * 16384 + floor((random() * 2 - 1) * cfg.layout.tilt / 90 * 16384)
	return (heading + 32768) % 65536 - 32768
end

-- calls a function of the unit's own script (scripts/Building.lua, scripts/Vehicle.lua)
local function CallScript(unitID, name, ...)
	local env = Spring.UnitScript.GetScriptEnv(unitID)
	if env and env[name] then
		return Spring.UnitScript.CallAsUnit(unitID, env[name], ...)
	end
end

-- nobody can select this unit. Told to the unsynced part from GameFrame, which is not listening yet during /luarules reload
local function NoSelect(unitID)
	unselectable[unitID] = unselectable[unitID] or false
end
GG.MilitiaNoSelect = NoSelect -- for the squads of APCs, see unit_droneLauncher.lua

local function IsEnemyTeam(ally, teamID)
	return teamID ~= GAIA_TEAM_ID and select(6, Spring.GetTeamInfo(teamID)) ~= ally
end

local function CanSee(unitID, ally)
	return Spring.IsUnitInLos(unitID, ally) or Spring.IsUnitInRadar(unitID, ally)
end

-- total strength, count and nearest of the enemies this side can see around a point
function BB.EnemiesNear(ally, x, z, radius, groundOnly)
	local power, count, nearest, nearestDist = 0, 0, nil, radius + 1
	for _, unitID in ipairs(GetUnitsInCylinder(x, z, radius)) do
		local info = combatDefs[GetUnitDefID(unitID)]
		if info and not (groundOnly and info.air) and IsEnemyTeam(ally, GetUnitTeam(unitID)) and CanSee(unitID, ally) then
			local health, maxHealth = GetUnitHealth(unitID)
			power = power + info.power * (0.4 + 0.6 * (health or 1) / (maxHealth or 1))
			count = count + 1
			local ux, _, uz = GetUnitPosition(unitID)
			local d = Dist(x, z, ux, uz)
			if d < nearestDist then nearest, nearestDist = unitID, d end
		end
	end
	return power, count, nearest
end

-- what a long-range support vehicle should fire at from where it is: the target it has got already, or else
-- the nearest enemy (buildings only if there is nothing else). The second result is true if enemies are
-- in range but all of them too close for its weapons
function BB.StandoffTarget(buddy, u)
	local best, bestDist, crowded
	for _, unitID in ipairs(GetUnitsInCylinder(u.x, u.z, u.info.far)) do
		local unitDefID = GetUnitDefID(unitID)
		local info = combatDefs[unitDefID]
		if ((info and not info.air) or typeOf[unitDefID]) and IsEnemyTeam(buddy.ally, GetUnitTeam(unitID)) and CanSee(unitID, buddy.ally) then
			local ux, _, uz = GetUnitPosition(unitID)
			local d = Dist(u.x, u.z, ux, uz)
			if d < u.info.near then
				crowded = true
			else
				if unitID == u.standoff then return unitID end
				if not info then d = d + 10000 end
				if not best or d < bestDist then best, bestDist = unitID, d end
			end
		end
	end
	return best, crowded and not best
end

function BB.BeaconRadius(beaconID, info)
	info.radius = GetUnitRulesParam(beaconID, "BEACON_CAP_RADIUS") or info.radius
	return info.radius
end

-- is this point in a beacon's circle (plus a margin)? Vehicles that wait stay out of there
function BB.InBeacon(x, z, margin)
	for beaconID, info in pairs(beacons) do
		if Dist(x, z, info.x, info.z) < BB.BeaconRadius(beaconID, info) + margin then return true end
	end
	return false
end

-- direction from a place to the enemy
function BB.Front(buddy, x, z)
	local dx, dz = (buddy.enemyX or MAP_X / 2) - x, (buddy.enemyZ or MAP_Z / 2) - z
	local d = max(1, sqrt(dx * dx + dz * dz))
	return dx / d, dz / d
end

-- finished HQs, home first: each one is the middle of a base
function BB.Bases(buddy)
	local bases = {}
	for _, b in pairs(buddy.buildings) do
		if b.type == "hq" and b.level > 0 then bases[#bases + 1] = b end
	end
	table.sort(bases, function(a, b)
		local da, db = Dist(a.x, a.z, buddy.x, buddy.z), Dist(b.x, b.z, buddy.x, buddy.z)
		return da == db and a.id < b.id or da < db
	end)
	return bases
end

-- most of a kind this Buddy may own: more for every base after the first
function BB.Limit(buddy, kind)
	local info = cfg.buildings[kind]
	if kind == "hq" then
		return max(1, min(cfg.bases.max, max(2, floor(cfg.bases.total / max(1, GG.numActiveTeams or 1)))))
	end
	return info.max + max(0, buddy.count.hq - 1) * (info.perBase or 0)
end

-- the base a place belongs to
function BB.BaseOf(bases, x, z)
	local best, bestDist
	for _, base in ipairs(bases) do
		local d = Dist(x, z, base.x, base.z)
		if not best or d < bestDist then best, bestDist = base, d end
	end
	return best, bestDist
end

--------------------------------------------------------------------------------
-- Where vehicles can drive. Like SmartBot's jump navigation: the map is cut into cells, every
-- cell is tested with Spring.TestMoveOrder and neighbours are joined into numbered regions.
-- Two places can reach each other if they are in the same region. Built over a few frames.
-- (Spring.RequestPath is NOT used, it crashed the engine.)
--------------------------------------------------------------------------------

local NAV_MIN_CELL, NAV_MAX_CELLS, NAV_TESTS_PER_FRAME = 48, 176, 2500
local nav = {} -- nav.tank, nav.hover = {cell, nx, nz, region = {}, pass = {}}
local navJob

local function NavBuild(unitDefID)
	local cell = max(NAV_MIN_CELL, ceil(max(MAP_X, MAP_Z) / NAV_MAX_CELLS))
	local nx, nz = floor(MAP_X / cell), floor(MAP_Z / cell)
	local tests = 0
	local function Passable(x, z)
		tests = tests + 1
		if tests % NAV_TESTS_PER_FRAME == 0 then coroutine.yield() end
		if x < 24 or z < 24 or x > MAP_X - 24 or z > MAP_Z - 24 then return false end
		return Spring.TestMoveOrder(unitDefID, x, GetGroundHeight(x, z), z, 0, 0, 0, true, false, true) == true
	end
	local pass, region, count = {}, {}, 0
	for j = 0, nz - 1 do
		for i = 0, nx - 1 do
			pass[j * nx + i] = Passable((i + 0.5) * cell, (j + 0.5) * cell)
		end
	end
	local result = {tester = unitDefID, cell = cell, nx = nx, nz = nz, pass = pass, region = region, right = {}, down = {}}
	for j = 0, nz - 1 do
		for i = 0, nx - 1 do
			local idx = j * nx + i
			if pass[idx] then
				local x, z = (i + 0.5) * cell, (j + 0.5) * cell
				result.right[idx] = i < nx - 1 and pass[idx + 1] and Passable(x + cell / 3, z) and Passable(x + cell * 2 / 3, z)
				result.down[idx] = j < nz - 1 and pass[idx + nx] and Passable(x, z + cell / 3) and Passable(x, z + cell * 2 / 3)
			end
		end
	end
	for start = 0, nx * nz - 1 do
		if pass[start] and not region[start] then
			count = count + 1
			BB.Flood(result, start, function(idx) region[idx] = count end)
			if count % 40 == 1 then coroutine.yield() end
		end
	end
	result.regions = count
	return result
end

-- breadth first walk over the joined cells from one cell; visit(cell index, steps)
function BB.Flood(map, start, visit)
	local nx, right, down = map.nx, map.right, map.down
	local seen, queue, steps = {[start] = true}, {start}, {0}
	local first = 1
	while queue[first] do
		local idx, step = queue[first], steps[first]
		first = first + 1
		visit(idx, step)
		for n = 1, 4 do
			local nextIdx
			if n == 1 then nextIdx = right[idx] and idx + 1
			elseif n == 2 then nextIdx = idx % nx > 0 and right[idx - 1] and idx - 1
			elseif n == 3 then nextIdx = down[idx] and idx + nx
			else nextIdx = down[idx - nx] and idx - nx end
			if nextIdx and not seen[nextIdx] then
				seen[nextIdx] = true
				queue[#queue + 1] = nextIdx
				steps[#steps + 1] = step + 1
			end
		end
	end
end

-- nearest drivable cell within two cells of a point: index, region
function BB.Cell(map, x, z)
	local ci = max(0, min(map.nx - 1, floor(x / map.cell)))
	local cj = max(0, min(map.nz - 1, floor(z / map.cell)))
	for ring = 0, 2 do
		for dj = -ring, ring do
			for di = -ring, ring do
				if max(abs(di), abs(dj)) == ring then
					local i, j = ci + di, cj + dj
					if i >= 0 and j >= 0 and i < map.nx and j < map.nz and map.region[j * map.nx + i] then
						return j * map.nx + i, map.region[j * map.nx + i]
					end
				end
			end
		end
	end
end

-- can a vehicle with this kind of movement ("tank", "hover", "air") get from one place to the other?
function BB.Reaches(move, x1, z1, x2, z2)
	local map = nav[move]
	if move == "air" or not map or map.regions == 0 then return true end
	local _, r1 = BB.Cell(map, x1, z1)
	local _, r2 = BB.Cell(map, x2, z2)
	return r1 ~= nil and r1 == r2
end

function BB.NavStep()
	if not navJob then
		if not nav.tank then
			navJob = {move = "tank", co = coroutine.create(NavBuild), arg = EXCAVATOR_ID}
		elseif not nav.hover then
			for unitDefID, info in pairs(combatDefs) do
				if info.move == "hover" then
					navJob = {move = "hover", co = coroutine.create(NavBuild), arg = unitDefID}
					break
				end
			end
		end
		if not navJob then return true end
	end
	local ok, result = coroutine.resume(navJob.co, navJob.arg)
	if not ok then
		Spring.Echo("[Militia] drivability map for " .. navJob.move .. " failed: " .. tostring(result))
		nav[navJob.move], navJob = {regions = 0}, nil
	elseif coroutine.status(navJob.co) == "dead" then
		nav[navJob.move], navJob = result, nil
	end
	return false
end

--------------------------------------------------------------------------------
-- Metal spots
--------------------------------------------------------------------------------

function BB.FindMetalSpots()
	local c = cfg.metalSpots
	local size = Game.metalMapSquareSize or 16
	local mx, mz = floor(MAP_X / size), floor(MAP_Z / size)
	if Spring.GetMetalMapSize then
		local x, z = Spring.GetMetalMapSize()
		mx, mz = x or mx, z or mz
	end
	local metal, visited, found, sum = {}, {}, {}, 0
	for z = 0, mz - 1 do
		for x = 0, mx - 1 do
			local amount = Spring.GetMetalAmount(x, z) or 0
			if amount > 0 then metal[z * mx + x] = amount end
		end
	end
	local function Add(x, z, amount)
		if #found >= c.max then return end
		for _, spot in ipairs(found) do
			if Dist(x, z, spot.x, spot.z) < c.merge then return end
		end
		found[#found + 1] = {x = x, z = z, amount = amount}
		sum = sum + amount
	end
	for start = 0, mx * mz - 1 do
		if metal[start] and not visited[start] then
			local queue, first = {start}, 1
			visited[start] = true
			local wx, wz, total = 0, 0, 0
			while queue[first] do
				local idx = queue[first]
				first = first + 1
				local x, z = idx % mx, floor(idx / mx)
				local amount = metal[idx]
				wx, wz, total = wx + x * amount, wz + z * amount, total + amount
				for dz = -1, 1 do
					for dx = -1, 1 do
						local nIdx = (z + dz) * mx + x + dx
						if x + dx >= 0 and x + dx < mx and z + dz >= 0 and z + dz < mz and metal[nIdx] and not visited[nIdx] then
							visited[nIdx] = true
							queue[#queue + 1] = nIdx
						end
					end
				end
			end
			if #queue <= c.patchCells then
				Add((wx / total + 0.5) * size, (wz / total + 0.5) * size, total)
			else -- a whole field of metal
				local step = c.patchSpacing
				for _, idx in ipairs(queue) do
					local x, z = (idx % mx + 0.5) * size, (floor(idx / mx) + 0.5) * size
					if x % step < size and z % step < size then Add(x, z, total / #queue * 20) end
				end
			end
		end
	end
	if #found < 2 * max(1, GG.numActiveTeams or 1) then -- no metal on this map
		local function Around(x, z, radius)
			for i = 1, c.perBeacon do
				local angle = 2 * math.pi * (i / c.perBeacon) + (x + z) % 6
				local sx, sz = x + math.sin(angle) * (radius + c.beaconOffset), z + math.cos(angle) * (radius + c.beaconOffset)
				if sx > cfg.layout.edge and sz > cfg.layout.edge and sx < MAP_X - cfg.layout.edge and sz < MAP_Z - cfg.layout.edge then
					Add(sx, sz, 1)
				end
			end
		end
		found, sum = {}, 0
		for beaconID, info in pairs(beacons) do
			Around(info.x, info.z, BB.BeaconRadius(beaconID, info))
		end
	end
	for i, spot in ipairs(found) do -- rich and poor spots differ, within limits
		spot.rich = max(0.75, min(1.4, spot.amount / (sum / #found)))
	end
	--Spring.Echo("[Militia] metal spots:", #found)
	return found
end

--------------------------------------------------------------------------------
-- Choosing where to build
--------------------------------------------------------------------------------

-- centre and half sizes of the strip in front of a factory door
local function ExitStrip(b)
	local info = cfg.buildings.factory
	local dir = FACINGS[(b.facing + (info.exit == "back" and 2 or 0)) % 4]
	local half, length = halfSize.factory, cfg.layout.exitLength / 2
	return b.x + dir[1] * (half + length), b.z + dir[2] * (half + length),
		dir[1] ~= 0 and length or half, dir[2] ~= 0 and length or half, dir
end

-- is the ground free for this building? Everything but the engine's own terrain and blocking test
function BB.SpaceFree(kind, x, z, facing)
	local L = cfg.layout
	local half = halfSize[kind]
	if x < L.edge or z < L.edge or x > MAP_X - L.edge or z > MAP_Z - L.edge then return false end
	for beaconID, info in pairs(beacons) do
		if kind ~= "extractor" and Dist(x, z, info.x, info.z) < BB.BeaconRadius(beaconID, info) + half + L.beaconGap then return false end
		if Dist(x, z, info.x, info.z) < half + 70 then return false end
	end
	for _, slot in pairs(slots) do
		if max(abs(x - slot.x), abs(z - slot.z)) < half + L.outpostGap then return false end
	end
	if kind ~= "extractor" then
		for _, spot in ipairs(spots) do
			if max(abs(x - spot.x), abs(z - spot.z)) < half + halfSize.extractor + L.spotGap then return false end
		end
	end
	local strip = kind == "factory" and {ExitStrip({x = x, z = z, facing = facing})}
	for _, buddy in pairs(buddies) do
		for _, list in ipairs({buddy.buildings, buddy.planned}) do
			for _, b in pairs(list) do
				local need = half + halfSize[b.type] + L.gap
				if max(abs(x - b.x), abs(z - b.z)) < need then return false end
				if b.type == "factory" then
					local sx, sz, hx, hz = ExitStrip(b)
					if abs(x - sx) < hx + half and abs(z - sz) < hz + half then return false end
				end
				if strip and abs(b.x - strip[1]) < strip[3] + halfSize[b.type] and abs(b.z - strip[2]) < strip[4] + halfSize[b.type] then
					return false
				end
			end
		end
	end
	return true
end

-- the engine's test: 2 = free, 1 = only a feature or a vehicle in the way, 0 = no
function BB.GroundFree(kind, x, z, facing)
	local result = Spring.TestBuildOrder(cfg.buildings[kind].id, x, GetGroundHeight(x, z), z, facing)
	return result == 2 or (result == 1 and kind == "extractor")
end

function BB.ExitClear(buddy, x, z, facing)
	local sx, sz, _, _, dir = ExitStrip({x = x, z = z, facing = facing})
	local edge = halfSize.factory + 50
	return BB.Reaches("tank", x + dir[1] * edge, z + dir[2] * edge, buddy.x, buddy.z) and BB.Reaches("tank", sx, sz, buddy.x, buddy.z)
		and Spring.TestMoveOrder(EXCAVATOR_ID, sx, GetGroundHeight(sx, sz), sz, 0, 0, 0, true, false, true)
end

-- facings to try, best first. Turrets and a factory's door tend to look towards the enemy, but not always;
-- everything else any way it likes
function BB.Facings(buddy, kind, x, z)
	local frontX, frontZ = BB.Front(buddy, x or buddy.x, z or buddy.z)
	local variety = cfg.layout.variety[kind] or 10
	local flip = (kind == "factory" and cfg.buildings.factory.exit == "back") and -1 or 1
	local list = {}
	for facing = 0, 3 do
		list[#list + 1] = {facing = facing, score = flip * (FACINGS[facing][1] * frontX + FACINGS[facing][2] * frontZ) + variety * random()}
	end
	table.sort(list, function(a, b) return a.score > b.score end)
	return list
end

local TOWARDS_FRONT = {factory = 1, yard = 0.5, hq = 0, powerplant = -0.8, silo = -0.6, refinery = -0.4}

-- base = the HQ to build around; nil = whichever base has the fewest of these
function BB.FindSite(buddy, kind, base)
	local L = cfg.layout
	local best, bestScore, found = nil, math.huge, 0
	if not base then
		local bases, have = BB.Bases(buddy), {}
		for _, list in ipairs({buddy.buildings, buddy.planned}) do
			for _, b in pairs(list) do
				local near = b.type == kind and BB.BaseOf(bases, b.x, b.z)
				if near then have[near] = (have[near] or 0) + 1 end
			end
		end
		local fewest
		for i, candidate in ipairs(bases) do
			local n = (have[candidate] or 0) / (i == 1 and 2 or 1) + random() * 0.5 -- home gets about twice as many
			if not fewest or n < fewest then base, fewest = candidate, n end
		end
		base = base or buddy
	end
	local facings = BB.Facings(buddy, kind, base.x, base.z)
	local frontX, frontZ = BB.Front(buddy, base.x, base.z)
	for ring = 0, floor((L.radius - 120) / 50) do
		local r = 120 + ring * 50
		local samples = max(8, floor(r / 28))
		local phase = random() * 2 * math.pi
		for s = 1, samples do
			local angle = phase + 2 * math.pi * s / samples
			local x = floor((base.x + math.sin(angle) * r) / SQUARE + 0.5) * SQUARE
			local z = floor((base.z + math.cos(angle) * r) / SQUARE + 0.5) * SQUARE
			local ahead = (x - base.x) * frontX + (z - base.z) * frontZ
			local score = r - (TOWARDS_FRONT[kind] or 0) * ahead
			if score < bestScore and not BB.Blacklisted(buddy, x, z) and BB.Reaches("tank", x, z, buddy.x, buddy.z) then
				for f = 1, (kind == "factory" and 4 or 1) do
					local facing = facings[f].facing
					if BB.SpaceFree(kind, x, z, facing) and BB.GroundFree(kind, x, z, facing)
						and (kind ~= "factory" or BB.ExitClear(buddy, x, z, facing)) then
						best, bestScore, found = {x = x, z = z, facing = facing}, score, found + 1
						break
					end
				end
			end
		end
		if best and r > bestScore + 300 then break end -- nothing further out can be better
		if found > 25 then break end
	end
	return best
end

-- where the next turret does most good: next to something valuable that few turrets cover, on the enemy's side of it
-- next to the building, or around the beacon, that needs one most
-- An Excavator at ex, ez does not cross the map for it if there is a place nearby
function BB.FindTurretSite(buddy, base, kind, ex, ez)
	local T = cfg.turrets
	local bases = BB.Bases(buddy)
	local places = {}
	for id, b in pairs(buddy.buildings) do
		if T.protect[b.type] and b.level > 0 and (not base or BB.BaseOf(bases, b.x, b.z) == base) then
			places[#places + 1] = {id = id, x = b.x, z = b.z, half = halfSize[b.type], value = T.protect[b.type], cover = T.cover, hitFrame = b.hitFrame}
		end
	end
	if not base then
		for id, info in pairs(beacons) do
			if Alive(id) and GetUnitTeam(id) == buddy.team then
				local radius = BB.BeaconRadius(id, info)
				places[#places + 1] = {id = id, x = info.x, z = info.z, half = radius, value = T.protect.beacon, cover = radius + T.distance}
			end
		end
	end
	local best, bestScore
	for _, b in ipairs(places) do
		local value = b.value
		if (buddy.noTurret[b.id] or 0) <= frame then
			for _, list in ipairs({buddy.buildings, buddy.planned}) do
				for _, t in pairs(list) do
					if t.type == kind and Dist(t.x, t.z, b.x, b.z) < b.cover then value = value / 2 end
				end
			end
			if b.hitFrame and frame - b.hitFrame < 180 * 30 then value = value * 2 end
			value = value * (0.8 + 0.4 * random()) / (1 + Dist(ex, ez, b.x, b.z) / 1500)
			if (not best or value > bestScore) and not BB.Blacklisted(buddy, b.x, b.z)
				and BB.EnemiesNear(buddy.ally, b.x, b.z, 900) == 0 then
				best, bestScore = b, value
			end
		end
	end
	if not best then return end
	local frontX, frontZ = BB.Front(buddy, best.x, best.z)
	local front = math.atan2(frontX, frontZ)
	local near = best.half + halfSize[kind] + cfg.layout.gap + 12
	for side = 0, 1 do -- towards the enemy first, then all the way round
		for r = near, max(near + 64, T.distance), 32 do
			for i = side * 5, side == 0 and 4 or 12 do
				local angle = front + (i % 2 == 0 and 1 or -1) * ceil(i / 2) * math.pi / 12 * (side + 1)
				local x = floor((best.x + math.sin(angle) * r) / SQUARE + 0.5) * SQUARE
				local z = floor((best.z + math.cos(angle) * r) / SQUARE + 0.5) * SQUARE
				if not BB.Blacklisted(buddy, x, z) and BB.Reaches("tank", x, z, buddy.x, buddy.z)
					and BB.SpaceFree(kind, x, z, 0) and BB.GroundFree(kind, x, z, 0) then
					return {x = x, z = z, facing = BB.Facings(buddy, kind, x, z)[1].facing}
				end
			end
		end
	end
	buddy.noTurret[best.id] = frame + (kind == "turret" and 240 or 60) * 30 -- no room around this one
end

-- the nearest beacon our player holds that has no base yet
function BB.FreeBeacon(buddy)
	local best, bestDist
	for beaconID, info in pairs(beacons) do
		if Alive(beaconID) and GetUnitTeam(beaconID) == buddy.team and (buddy.noBase[beaconID] or 0) < frame then
			local taken = false
			for _, list in ipairs({buddy.buildings, buddy.planned}) do
				for _, b in pairs(list) do
					if b.type == "hq" and Dist(b.x, b.z, info.x, info.z) < cfg.bases.claim then taken = true end
				end
			end
			local d = not taken and BB.DriveDist(buddy, info.x, info.z)
			if d and (not best or d < bestDist) and BB.EnemiesNear(buddy.ally, info.x, info.z, 1500) == 0 then
				best, bestDist = beaconID, d
			end
		end
	end
	return best
end

-- the best free metal spot: near home, not next to an enemy, not on an enemy Buddy's doorstep
function BB.FindSpot(buddy)
	local best, bestScore, bestSite = nil, math.huge, nil
	for i, spot in ipairs(spots) do
		if not Alive(spot.ownerID) and not spot.plannedBy and not BB.Blacklisted(buddy, spot.x, spot.z) then
			local d = BB.DriveDist(buddy, spot.x, spot.z)
			if d and d / spot.rich < bestScore then
				local enemyDist = math.huge
				for _, other in pairs(buddies) do
					if other.ally ~= buddy.ally and other.x then enemyDist = min(enemyDist, BB.DriveDist(other, spot.x, spot.z) or math.huge) end
				end
				if d <= enemyDist * cfg.contestRatio and BB.EnemiesNear(buddy.ally, spot.x, spot.z, 900) == 0 then
					local site = BB.SpotSite(spot)
					if site then best, bestScore, bestSite = spot, d / spot.rich, site end
				end
			end
		end
	end
	return best, bestSite
end

local SPOT_OFFSETS = {{0, 0}, {16, 0}, {-16, 0}, {0, 16}, {0, -16}, {32, 0}, {-32, 0}, {0, 32}, {0, -32}, {32, 32}, {-32, 32}, {32, -32}, {-32, -32}}
function BB.SpotSite(spot)
	for _, o in ipairs(SPOT_OFFSETS) do
		local x, z = floor((spot.x + o[1]) / 8 + 0.5) * 8, floor((spot.z + o[2]) / 8 + 0.5) * 8
		if BB.SpaceFree("extractor", x, z, 0) and BB.GroundFree("extractor", x, z, 0) then
			return {x = x, z = z, facing = random(0, 3)}
		end
	end
end

local floodFrame = 0

-- driving distance from a Buddy's nearest HQ; nil where its Excavators can't go
function BB.DriveDist(buddy, x, z)
	local map = nav.tank
	local places, best = BB.Bases(buddy), nil
	if #places == 0 then places[1] = buddy end
	local idx = map and map.regions > 0 and BB.Cell(map, x, z)
	for i, place in ipairs(places) do
		local d
		if not map or map.regions == 0 then
			d = Dist(place.x, place.z, x, z)
		else
			if not place.distances and (i == 1 or floodFrame ~= frame) then -- a new base can wait for a frame of its own
				floodFrame = frame
				local start = BB.Cell(map, place.x, place.z)
				place.distances = {}
				if start then
					BB.Flood(map, start, function(cell, steps) place.distances[cell] = steps * map.cell end)
				end
			end
			d = idx and place.distances and place.distances[idx]
		end
		if d and (not best or d < best) then best = d end
	end
	return best
end

function BB.Blacklist(buddy, x, z, seconds)
	buddy.blacklist[#buddy.blacklist + 1] = {x = x, z = z, untilFrame = frame + seconds * 30}
end

function BB.Blacklisted(buddy, x, z)
	for i = #buddy.blacklist, 1, -1 do
		local entry = buddy.blacklist[i]
		if entry.untilFrame < frame then
			table.remove(buddy.blacklist, i)
		elseif Dist(x, z, entry.x, entry.z) < 90 then
			return true
		end
	end
	return false
end

--------------------------------------------------------------------------------
-- Economy
--------------------------------------------------------------------------------

-- finished buildings of a type, and all of them (going up or planned as well)
function BB.Recount(buddy)
	local count, ready = {}, {}
	for name in pairs(cfg.buildings) do count[name], ready[name] = 0, 0 end
	local output, use, futureOutput, futureUse, storage = 0, 0, 0, 0, 0
	for _, b in pairs(buddy.buildings) do
		local info = cfg.buildings[b.type]
		count[b.type] = count[b.type] + 1
		if b.level > 0 then
			ready[b.type] = ready[b.type] + 1
			if info.storage then storage = storage + info.storage[b.level] end
		end
		local now, later = info.power[b.level] or 0, info.power[b.upgrading or max(b.level, 1)]
		if b.type == "powerplant" then
			output, futureOutput = output + now, futureOutput + later
		else
			use, futureUse = use + now, futureUse + later
		end
	end
	for _, b in pairs(buddy.planned) do
		count[b.type] = count[b.type] + 1
		local power = cfg.buildings[b.type].power[1]
		if b.type == "powerplant" then futureOutput = futureOutput + power else futureUse = futureUse + power end
	end
	buddy.count, buddy.ready = count, ready
	buddy.output, buddy.use, buddy.futureOutput, buddy.futureUse = output, use, futureOutput, futureUse
	buddy.storage = max(storage, 800)
	buddy.power = use > 0 and min(1, output / use) or 1 -- share of the needed power that is there
end

-- Strength of a Buddy for the balance: army, and what stands behind it
function BB.Strength(buddy)
	local power = cfg.balance.base
	for unitID, u in pairs(buddy.army) do power = power + u.power end
	for _, b in pairs(buddy.buildings) do power = power + 8 * b.level end
	return power
end

function BB.Balance(buddy)
	local total, count = 0, 0
	for _, other in pairs(buddies) do
		if other.ally ~= buddy.ally and other.x then
			total, count = total + BB.Strength(other), count + 1
		end
	end
	if count == 0 then return 1 end
	local c = cfg.balance
	return max(c.min, min(c.max, (total / count / BB.Strength(buddy)) ^ c.power))
end

function BB.Income(buddy, dt)
	local metal, refining, refineValue = 0, 0, 0
	for _, b in pairs(buddy.buildings) do
		local info = cfg.buildings[b.type]
		if b.type == "extractor" and b.level > 0 then
			metal = metal + info.rate[b.level] * (b.rich or 1)
		elseif b.type == "refinery" and b.level > 0 then
			refining = refining + info.rate[b.level]
			refineValue = refineValue + info.rate[b.level] * info.cbills[b.level]
		end
	end
	local mult = INCOME_MULT * buddy.power
	buddy.metalIncome = metal * mult
	if buddy.ready.hq > 0 then
		buddy.metal = buddy.metal + cfg.baseIncome.metal * dt
		buddy.cbills = buddy.cbills + cfg.baseIncome.cbills * dt
	end
	buddy.metal = buddy.metal + buddy.metalIncome * dt
	-- refineries: all they can, less while saving for a building
	if refining > 0 then
		local amount = refining * buddy.power * dt
		if buddy.cbills > cfg.rich then
			amount = 0 -- enough of those, keep the metal for building
		elseif buddy.metal < (buddy.saving or 0) + 150 then
			amount = min(amount, buddy.metalIncome * dt * cfg.spareRefine)
		end
		amount = max(0, min(amount, buddy.metal))
		buddy.metal = buddy.metal - amount
		buddy.cbills = buddy.cbills + amount * refineValue / refining * buddy.balance
	end
	buddy.refineRate = refining
	buddy.metal = min(buddy.metal, buddy.storage)
end

function BB.PublishStats(buddy)
	local function Set(name, value) Spring.SetTeamRulesParam(buddy.team, "bb_" .. name, floor(value), ALLIED) end
	Set("metal", buddy.metal)
	Set("metal_max", buddy.storage)
	Set("cbills", buddy.cbills)
	Set("power_output", buddy.output)
	Set("power_use", buddy.use)
	Set("army", buddy.armyCount)
end

--------------------------------------------------------------------------------
-- What to build next
--------------------------------------------------------------------------------

function BB.PowerShort(buddy, extraUse)
	return buddy.futureOutput < (buddy.futureUse + (extraUse or 0)) * (1 + cfg.powerMargin)
end

function BB.UpgradeCandidate(buddy, kind, maxLevel)
	local best
	for _, b in pairs(buddy.buildings) do
		if b.type == kind and b.level > 0 and b.level < (maxLevel or 3) and not b.upgrading and not b.reserved
			and (not best or b.level < best.level) then
			best = b
		end
	end
	return best
end

-- what the bases after the first are still missing, see cfg.bases.build
function BB.BaseWishes(buddy, Want)
	local bases = BB.Bases(buddy)
	if #bases < 2 then return end
	local have = {}
	for _, base in ipairs(bases) do have[base] = {} end
	for _, list in ipairs({buddy.buildings, buddy.planned}) do
		for _, b in pairs(list) do
			local near = have[BB.BaseOf(bases, b.x, b.z)]
			near[b.type] = (near[b.type] or 0) + 1
		end
	end
	for i = 2, #bases do
		local need = {}
		for _, kind in ipairs(cfg.bases.build) do
			need[kind] = (need[kind] or 0) + 1
			if (have[bases[i]][kind] or 0) < need[kind] and buddy.count[kind] < BB.Limit(buddy, kind)
				and (buddy.noSite[kind .. bases[i].id] or 0) <= frame then
				Want(kind, bases[i])
				break
			end
		end
	end
end

-- the heavy turrets a base should have, most important first. See cfg.turrets.heavy
function BB.HeavyGoal(buddy, base)
	local H = cfg.turrets.heavy
	local minutes = (frame - buddy.startFrame) / 1800
	local goal = {}
	local function Add(list)
		for _, unit in ipairs(list) do goal[#goal + 1] = unit end
	end
	Add(H.every)
	if base.groundFrame and frame - base.groundFrame < H.frontTime * 30 then Add(H.front) end
	local faction = H.faction and H.faction .. (GG.teamSide[buddy.team] or "")
	if faction and UnitDefNames[faction] then Add({faction}) end -- the Clans have none
	if buddy.enemyAir then Add(H.air) end
	if minutes > H.lateAfter then Add(H.late) end
	return goal
end

-- the first heavy turret of its goal that a base has not got; also how many are missing, less those on the way
function BB.HeavyMissing(buddy, base, except)
	local bases, have, planned = BB.Bases(buddy), {}, 0
	for _, list in ipairs({buddy.buildings, buddy.planned}) do
		for _, b in pairs(list) do
			if b.type == "heavyturret" and b ~= except and BB.BaseOf(bases, b.x, b.z) == base then
				local gun = b.gun and UnitDefs[GetUnitDefID(b.gun)].name
				if gun then have[gun] = (have[gun] or 0) + 1 else planned = planned + 1 end
			end
		end
	end
	local first, missing = nil, 0
	for _, unit in ipairs(BB.HeavyGoal(buddy, base)) do
		if (have[unit] or 0) == 0 then
			first, missing = first or unit, missing + 1
		else
			have[unit] = have[unit] - 1
		end
	end
	return first, missing - planned
end

function BB.HeavyWishes(buddy, Want, minutes)
	if minutes < cfg.turrets.heavy.after or buddy.ready.factory == 0 then return end
	for _, base in ipairs(BB.Bases(buddy)) do
		local _, missing = BB.HeavyMissing(buddy, base)
		if missing > 0 and (buddy.noSite["heavyturret" .. base.id] or 0) <= frame then Want("heavyturret", base) end
	end
end

-- Returns a list of wishes, most important first: {type =, base =, beaconID = } or {upgrade = building}
function BB.Wishes(buddy)
	local count, ready = buddy.count, buddy.ready
	local minutes = (frame - buddy.startFrame) / 1800
	local wishes = {}
	local function Want(kind, base, beaconID)
		if count[kind] < BB.Limit(buddy, kind) then wishes[#wishes + 1] = {type = kind, base = base, beaconID = beaconID} end
	end
	local function Upgrade(kind, maxLevel)
		local b = BB.UpgradeCandidate(buddy, kind, maxLevel)
		if b then wishes[#wishes + 1] = {upgrade = b} end
	end

	if count.hq == 0 then Want("hq") end
	if BB.PowerShort(buddy) then
		if count.powerplant >= 5 then Upgrade("powerplant") end
		Want("powerplant")
	end
	if count.extractor < 2 then Want("extractor") end
	local turrets = cfg.turrets.early
	if count.turret < turrets[1] then Want("turret") end
	if count.factory == 0 then Want("factory") end
	if count.refinery == 0 then Want("refinery") end
	if count.extractor < 4 then Want("extractor") end
	if count.turret < turrets[2] then Want("turret") end
	if count.yard == 0 then Want("yard") end
	if count.extractor < 6 then Want("extractor") end
	-- a new base at a beacon our player has taken, one at a time
	if minutes > cfg.bases.after and ready.factory > 0 and ready.extractor >= 5 and count.hq == ready.hq
		and frame > (buddy.nextBase or 0) and count.hq < BB.Limit(buddy, "hq") then
		local beaconID = BB.FreeBeacon(buddy)
		if beaconID then Want("hq", nil, beaconID) end
	end
	-- turrets and the Extractors that pay for everything take turns
	local turretGoal = turrets[2] + floor(minutes * cfg.turrets.perMinute)
	if count.turret < min(turretGoal, count.extractor) then Want("turret") end
	if count.extractor < 5 + minutes * 0.7 then Want("extractor") end
	if minutes > 6 then Upgrade("extractor", 2) end
	if buddy.cbills < cfg.rich * 0.2 and count.refinery < 1 + count.extractor / 6 then Want("refinery") end -- vehicles need them
	BB.HeavyWishes(buddy, Want, minutes)
	if count.turret < turretGoal then Want("turret") end
	if buddy.storage < 3500 and ready.extractor >= 4 then Want("silo") end
	-- C-Bills running low: refine more. Plenty of them: more factories
	if buddy.cbills < cfg.rich * 0.6 and buddy.metalIncome > buddy.refineRate * 0.8 then
		Upgrade("refinery", 2)
		if count.refinery < 1 + count.extractor / 5 then Want("refinery") end
	end
	if buddy.cbills > cfg.rich * 0.75 and count.factory < 1 + floor(minutes / 5) then Want("factory") end
	BB.BaseWishes(buddy, Want)
	if minutes > 4 then Upgrade("factory", 2) end
	if buddy.metal > buddy.storage * 0.85 then Want("silo") end
	if minutes > 9 then Upgrade("factory", 3) end
	if minutes > 8 then Upgrade("yard", 2) end
	if minutes > 10 then Upgrade("hq", 2) end
	if minutes > 12 then
		if buddy.futureOutput < buddy.futureUse * 1.35 then Upgrade("powerplant") end
		if count.extractor < 5 + minutes then Want("extractor") end
		Upgrade("extractor")
		Upgrade("refinery")
		if count.yard < 2 then Want("yard") end
		Upgrade("yard")
		Upgrade("silo")
		Upgrade("hq")
	end
	Want("extractor")
	return wishes
end

-- picks work for an Excavator; pays for it. nil = nothing to do or saving up
function BB.ChooseJob(buddy, e)
	local ex, _, ez = GetUnitPosition(e.id)
	-- sites whose Excavator died, then buildings that got shot up
	local best, bestDist = nil, math.huge
	for id, b in pairs(buddy.buildings) do
		if (b.level == 0 or b.upgrading) and not b.worker and not BB.Blacklisted(buddy, b.x, b.z) then
			local d = Dist(ex, ez, b.x, b.z) - (b.level == 0 and 2000 or 0)
			if d < bestDist then best, bestDist = {kind = "resume", b = b}, d end
		end
	end
	if not best then
		for id, b in pairs(buddy.buildings) do
			if b.level > 0 and not b.worker and BB.Health(b) < 0.7 and frame - (b.hitFrame or -9999) > 240
				and not BB.Blacklisted(buddy, b.x, b.z) then
				local d = Dist(ex, ez, b.x, b.z)
				if d < bestDist and d < 4000 then best, bestDist = {kind = "repair", b = b}, d end
			end
		end
	end
	best = best or BB.FriendlyRepair(buddy, ex, ez)
	if best then return best end

	buddy.saving = nil
	return BB.NewWork(buddy, ex, ez) or BB.Assist(buddy, ex, ez)
end

-- the nearest Outpost or turret of a player on our side that got shot up, by the same rules as our own buildings
function BB.FriendlyRepair(buddy, x, z)
	local share, helping = cfg.excavator.helpShare, 0
	if share <= 0 then return end
	for _, e in pairs(buddy.excavators) do
		if e.job and e.job.b and e.job.b.friendly then helping = helping + 1 end
	end
	if helping >= max(1, floor(buddy.excavatorCount * share)) then return end
	local best, bestDist = nil, 4000
	for id, s in pairs(structures) do
		if not s.worker and BB.IsFriendly(buddy, id) and BB.Health(s) < 0.7 and frame - (s.hitFrame or -9999) > 240 then
			s.x, _, s.z = GetUnitPosition(id)
			local d = Dist(x, z, s.x, s.z)
			if d < bestDist and not BB.Blacklisted(buddy, s.x, s.z) and BB.Reaches("tank", x, z, s.x, s.z) then best, bestDist = s, d end
		end
	end
	return best and {kind = "repair", b = best}
end

function BB.IsFriendly(buddy, unitID)
	return structures[unitID] ~= nil and Alive(unitID) and not Spring.GetUnitTransporter(unitID)
		and select(6, Spring.GetTeamInfo(GetUnitTeam(unitID))) == buddy.ally
end

-- lends a hand at the nearest site that somebody else is working on
function BB.Assist(buddy, x, z)
	local best, bestDist = nil, 2500
	for _, b in pairs(buddy.buildings) do
		if (b.level == 0 or b.upgrading) and b.worker and b.progress < 0.8 then
			local d = Dist(x, z, b.x, b.z)
			if d < bestDist then best, bestDist = b, d end
		end
	end
	return best and {kind = "assist", b = best}
end

function BB.NewWork(buddy, ex, ez)
	for _, wish in ipairs(BB.Wishes(buddy)) do
		local kind = wish.type or wish.upgrade.type
		local info = cfg.buildings[kind]
		local cost = wish.type and info.metal or info.upgradeMetal[wish.upgrade.level]
		local extra = 0
		if kind ~= "powerplant" then
			extra = wish.type and info.power[1] or info.power[wish.upgrade.level + 1] - info.power[wish.upgrade.level]
		end
		local siteKey = wish.base and kind .. wish.base.id or kind
		local noSite = wish.type and not wish.beaconID and (buddy.noSite[siteKey] or 0) > frame
		if not noSite then
			if extra > 0 and buddy.count.powerplant < BB.Limit(buddy, "powerplant") and BB.PowerShort(buddy, extra)
				and (buddy.noSite.powerplant or 0) <= frame then
				wish, kind, info = {type = "powerplant"}, "powerplant", cfg.buildings.powerplant
				cost, siteKey = info.metal, "powerplant"
			end
			if buddy.metal < cost then
				buddy.saving = cost
				return
			end
			if wish.upgrade then
				buddy.metal = buddy.metal - cost
				return {kind = "upgrade", b = wish.upgrade, level = wish.upgrade.level, cost = cost}
			end
			local site, spot
			if kind == "extractor" then
				spot, site = BB.FindSpot(buddy)
			elseif IS_TURRET[kind] then
				site = BB.FindTurretSite(buddy, wish.base, kind, ex, ez)
			elseif wish.beaconID then
				local x, z = BB.FirstSite(buddy, wish.beaconID)
				if x and BB.Reaches("tank", x, z, buddy.x, buddy.z) and not BB.Blacklisted(buddy, x, z) then
					site = {x = x, z = z, facing = BB.Facings(buddy, kind, x, z)[1].facing}
				else
					buddy.noBase[wish.beaconID] = frame + 120 * 30
				end
			else
				site = BB.FindSite(buddy, kind, wish.base)
			end
			if site then
				buddy.metal = buddy.metal - cost
				local plan = {type = kind, x = site.x, z = site.z, facing = site.facing, spot = spot}
				if spot then spot.plannedBy = buddy.team end
				buddy.planned[#buddy.planned + 1] = plan
				BB.Recount(buddy)
				return {kind = "build", plan = plan, cost = cost}
			end
			if not wish.beaconID then
				buddy.noSite[siteKey] = frame + ((kind == "extractor" or IS_TURRET[kind]) and 20 or 60) * 30
			end
		end
	end
end

function BB.DropPlan(buddy, plan)
	if plan.spot then plan.spot.plannedBy = nil end
	for i = #buddy.planned, 1, -1 do
		if buddy.planned[i] == plan then table.remove(buddy.planned, i) end
	end
end

-- stops an Excavator's job; a building or upgrade that was started stays and is picked up again later
function BB.EndJob(buddy, e, refund)
	local job = e.job
	e.job, e.working = nil, false
	if not job then return end
	if job.b then
		if job.b.worker == e.id then job.b.worker = nil end
		if job.b.reserved == e.id then job.b.reserved = nil end
	end
	if job.plan then BB.DropPlan(buddy, job.plan) end
	if refund and job.cost and not job.started then buddy.metal = buddy.metal + job.cost end
	if Alive(e.id) then CallScript(e.id, "StopDig") end
	BB.Recount(buddy)
end

--------------------------------------------------------------------------------
-- Buildings
--------------------------------------------------------------------------------

-- which gun: every base keeps its share of anti-air and anti-missile turrets, see cfg.turrets.special
function BB.ChooseGun(buddy, turret)
	local T = cfg.turrets
	local bases = BB.Bases(buddy)
	local base, number = BB.BaseOf(bases, turret.x, turret.z), 1
	if turret.type == "heavyturret" then return base and BB.HeavyMissing(buddy, base, turret) or T.heavy.front[1] end
	local have = {}
	for _, b in pairs(buddy.buildings) do
		if b.type == "turret" and b ~= turret and BB.BaseOf(bases, b.x, b.z) == base then
			number = number + 1
			if b.gun then
				local name = UnitDefs[GetUnitDefID(b.gun)].name
				have[name] = (have[name] or 0) + 1
			end
		end
	end
	for _, special in ipairs(T.special) do
		local every = buddy.enemyAir and special.everyAir or special.every
		if number >= special.first and (have[special.unit] or 0) < 1 + floor((number - special.first) / every) then return special.unit end
	end
	return BB.Pick(T.units, function() return true end)
end

-- the gun is a second unit in the same place: a model can only use one pair of textures
function BB.MountGun(buddy, b)
	for _, unitID in ipairs(GetUnitsInCylinder(b.x, b.z, 8)) do -- after /luarules reload it is there already
		if UnitDefs[GetUnitDefID(unitID)].customParams.mounted then b.gun = unitID end
	end
	if not b.gun then
		b.gun = Create(BB.ChooseGun(buddy, b), b.x, b.z, b.facing, buddy.team, Spring.GetUnitHeading(b.id))
		if not b.gun then return end
		SetUnitRulesParam(b.gun, "bb_build", b.level > 0 and 1 or 0, PUBLIC)
	end
	Spring.SetUnitBlocking(b.gun, false) -- the foundation does that; shots still hit it
	guns[b.gun], owned[b.gun] = b, buddy
	NoSelect(b.gun)
	if b.level > 0 then CallScript(b.gun, "Arm") end
end

-- share of the health left; a turret is as healthy as the worse half of it
function BB.Health(b)
	local health, maxHealth = GetUnitHealth(b.id)
	local share = health and health / maxHealth or 1
	if b.gun and Alive(b.gun) then
		health, maxHealth = GetUnitHealth(b.gun)
		share = min(share, health / maxHealth)
	end
	return share
end

-- gives back a share of the full health
function BB.Heal(b, share)
	for _, unitID in ipairs({b.id, b.gun}) do
		if Alive(unitID) then
			local health, maxHealth = GetUnitHealth(unitID)
			Spring.SetUnitHealth(unitID, min(maxHealth, health + maxHealth * share))
		end
	end
end

function BB.AddBuilding(buddy, unitID, kind, x, z, facing, level)
	local b = {id = unitID, type = kind, x = x, z = z, facing = facing, level = level, progress = level > 0 and 1 or 0}
	buddy.buildings[unitID] = b
	owned[unitID] = buddy
	NoSelect(unitID)
	GG.ClearCmdDescs(unitID)
	SetUnitRulesParam(unitID, "bb_level", level, PUBLIC)
	if kind == "extractor" then
		for _, spot in ipairs(spots) do
			if Dist(x, z, spot.x, spot.z) < cfg.metalSpots.merge * 0.75 then
				spot.ownerID, spot.plannedBy = unitID, nil
				b.spot, b.rich = spot, spot.rich
				break
			end
		end
		b.rich = b.rich or 0 -- off a metal spot there is nothing to dig
	elseif IS_TURRET[kind] then
		BB.MountGun(buddy, b)
	end
	BB.Recount(buddy)
	return b
end

-- how much of the building shows: cus_gl4.lua hides everything above this share of its height
local function SetRise(b, progress)
	SetUnitRulesParam(b.id, "bb_build", progress, PUBLIC)
	if b.gun and Alive(b.gun) then SetUnitRulesParam(b.gun, "bb_build", progress, PUBLIC) end
end

function BB.StartSite(buddy, plan)
	local info = cfg.buildings[plan.type]
	if plan.spot and Alive(plan.spot.ownerID) then return end
	if not BB.GroundFree(plan.type, plan.x, plan.z, plan.facing) then return end
	local half = halfSize[plan.type]
	if plan.type == "extractor" then -- trees and rubble on the metal have to go
		for _, featureID in ipairs(Spring.GetFeaturesInRectangle(plan.x - half, plan.z - half, plan.x + half, plan.z + half)) do
			Spring.DestroyFeature(featureID)
		end
	end
	local unitID = Create(info.unit, plan.x, plan.z, plan.facing, buddy.team, Tilted(plan.facing))
	if not unitID then return end
	BB.DropPlan(buddy, plan)
	local b = BB.AddBuilding(buddy, unitID, plan.type, plan.x, plan.z, plan.facing, 0)
	for _, id in ipairs({unitID, b.gun}) do
		local _, maxHealth = GetUnitHealth(id)
		Spring.SetUnitHealth(id, maxHealth * 0.1)
	end
	SetRise(b, 0)
	return b
end

function BB.Finish(buddy, b)
	if b.level == 0 then
		b.level = 1
		SetRise(b, 1)
		if b.gun then CallScript(b.gun, "Arm") end
		if b.type == "hq" then buddy.nextBase = frame + cfg.bases.pause * 30 end
	else
		b.level, b.upgrading = b.upgrading, nil
	end
	b.progress = 1
	SetUnitRulesParam(b.id, "bb_level", b.level, PUBLIC)
	CallScript(b.id, "SetLevel", b.level)
	BB.Recount(buddy)
end

-- moves a site or an upgrade along
function BB.Construct(buddy, b, dt)
	local info = cfg.buildings[b.type]
	local seconds = b.level == 0 and info.time or info.upgradeTime[b.level]
	local step = min(dt / seconds, 1 - b.progress)
	b.progress = b.progress + step
	if b.level == 0 then
		BB.Heal(b, 0.9 * step)
		SetRise(b, b.progress)
	else
		CallScript(b.id, "SetUpgradeProgress", b.upgrading - 1, b.progress)
	end
	if b.progress > 0.9999 then
		BB.Finish(buddy, b)
		return true
	end
end

function BB.Dust(b)
	local half = halfSize[b.type] + 6
	local ground = GetGroundHeight(b.x, b.z)
	local top = b.level == 0 and (Spring.GetUnitHeight(b.id) or 40) * b.progress or 15
	for i = 1, cfg.dust.puffs do
		local x, z = random(-half, half), random(-half, half)
		if i < cfg.dust.puffs then -- most of it around the walls, the last one over the top
			if random() < 0.5 then x = x < 0 and -half or half else z = z < 0 and -half or half end
		end
		Spring.SpawnCEG(cfg.dust.effect, b.x + x, ground + random() * top + (i == cfg.dust.puffs and top or 0), b.z + z, 0, 1, 0)
	end
end

--------------------------------------------------------------------------------
-- Excavators
--------------------------------------------------------------------------------

function BB.AddExcavator(buddy, unitID)
	buddy.excavators[unitID] = {id = unitID, checkFrame = frame, stuck = 0, move = "tank"}
	buddy.excavatorCount = buddy.excavatorCount + 1
	owned[unitID] = buddy
	NoSelect(unitID)
	GG.ClearCmdDescs(unitID)
end

function BB.JobPlace(job)
	local place = job.plan or job.b
	return place.x, place.z, place.half or halfSize[place.type]
end

-- closer = it stopped short, bring it right up to the wall
function BB.SendExcavator(buddy, e, closer)
	local x, z, half = BB.JobPlace(e.job)
	local ex, _, ez = GetUnitPosition(e.id)
	local d = max(1, Dist(ex, ez, x, z))
	-- park on the side it comes from; after getting stuck, try the other sides
	local angle = math.atan2(ex - x, ez - z) + e.stuck * 1.6
	local sin, cos = math.sin(angle), math.cos(angle)
	local off = (half + (closer and 6 or cfg.excavator.park)) / max(abs(sin), abs(cos)) -- the footprint is a square
	local gx, gz = x + sin * off, z + cos * off
	Order(e.id, CMD.MOVE, {gx, GetGroundHeight(gx, gz), gz})
	e.checkFrame, e.checkDist, e.closer = frame, d, closer
end

-- the health in percent of the worst track, wheel, turret... of a vehicle; 0 = it has lost one
function BB.WorstLimb(unitID)
	local worst = 100
	local info = GG.lusHelper[GetUnitDefID(unitID)]
	for limb in pairs(info and info.limbHPs or EMPTY) do
		worst = min(worst, GetUnitRulesParam(unitID, "limb_hp_" .. limb) or 100)
	end
	return worst
end

-- an Excavator that lost a component drops everything and goes to a Repair Yard; true = it is on its way or there
function BB.ExcavatorRepairs(buddy, e, ex, ez)
	local yard = e.repairing and buddy.buildings[e.repairing]
	if not yard then
		e.repairing = nil
		if BB.WorstLimb(e.id) > 0 or not BB.SendToYard(buddy, e) then return false end -- without a yard it works on: somebody has to build one
		e.fleeUntil = nil
		BB.EndJob(buddy, e, true)
		return true
	end
	local health, maxHealth = GetUnitHealth(e.id)
	local done = cfg.army.repairDone
	if health >= maxHealth * done and BB.WorstLimb(e.id) >= done * 100 then
		e.repairing = nil
		return false
	end
	if Dist(ex, ez, yard.x, yard.z) > cfg.buildings.yard.radius - 10
		and (Spring.GetUnitCommandCount(e.id) == 0 or frame - e.orderFrame > 600) then
		BB.Park(e, yard.x, yard.z, YARD_NEAR, YARD_FAR)
	end
	return true
end

function BB.ExcavatorTick(buddy, e, dt)
	local ex, _, ez = GetUnitPosition(e.id)
	if BB.ExcavatorRepairs(buddy, e, ex, ez) then return end
	if e.fleeUntil then
		if e.fleeUntil > frame then return end
		e.fleeUntil = nil
		Order(e.id, CMD.STOP, EMPTY)
	end
	local b = e.job and e.job.b
	if b and not buddy.buildings[b.id] and not (b.friendly and BB.IsFriendly(buddy, b.id)) then BB.EndJob(buddy, e) end
	if not e.job then
		if (e.nextLook or 0) > frame then return end
		e.job = BB.ChooseJob(buddy, e)
		if not e.job then
			e.nextLook = frame + 45
			-- nothing to do: wait at home rather than out in the open
			if Dist(ex, ez, buddy.x, buddy.z) > 900 and Spring.GetUnitCommandCount(e.id) == 0 then
				Order(e.id, CMD.MOVE, {buddy.x + random(-250, 250), 0, buddy.z + random(-250, 250)})
			end
			return
		end
		if e.job.b and e.job.kind ~= "assist" then
			e.job.b.worker = e.id
			if e.job.kind == "upgrade" then e.job.b.reserved = e.id end
		end
		e.stuck, e.working = 0, false
		BB.SendExcavator(buddy, e)
		return
	end
	local job = e.job
	if job.b and job.kind ~= "repair" and (job.kind ~= "upgrade" or job.started) and job.b.level > 0 and not job.b.upgrading then -- somebody finished it
		BB.EndJob(buddy, e)
		return
	end
	local x, z, half = BB.JobPlace(job)
	if not e.working then
		local d = max(abs(ex - x), abs(ez - z)) - half -- distance from the wall
		local idle = Spring.GetUnitCommandCount(e.id) == 0 and frame - e.checkFrame > 30
		local ready = d < cfg.excavator.reach
		if idle and not ready and d < cfg.excavator.farReach then
			if not e.closer then
				BB.SendExcavator(buddy, e, true)
				return
			end
			ready = true -- something is in the way, this has to do
		end
		if d < 8 and job.kind == "build" then ready = false end -- standing on the site
		if ready then
			if job.kind == "build" then
				local b = BB.StartSite(buddy, job.plan)
				if not b then -- something got in the way
					BB.Blacklist(buddy, x, z, 60)
					BB.EndJob(buddy, e, true)
					return
				end
				job.b, job.plan, job.started = b, nil, true
				b.worker = e.id
			elseif job.kind == "upgrade" then
				if job.b.upgrading or job.b.level ~= job.level then -- somebody else did it in the meantime
					BB.EndJob(buddy, e, true)
					return
				end
				job.started = true
				job.b.reserved = nil
				job.b.upgrading, job.b.progress = job.b.level + 1, 0
				BB.Recount(buddy)
			end
			e.working = true
			Order(e.id, CMD.STOP, EMPTY)
			CallScript(e.id, "StartDig", x, z)
		elseif frame - e.checkFrame > 240 then
			local now = Dist(ex, ez, x, z)
			if now > e.checkDist - 40 then
				e.stuck = e.stuck + 1
				if e.stuck > 3 then
					BB.Blacklist(buddy, x, z, 180)
					BB.EndJob(buddy, e, true)
					return
				end
				BB.SendExcavator(buddy, e)
			end
			e.checkFrame, e.checkDist = frame, now
		elseif Spring.GetUnitCommandCount(e.id) == 0 and frame - e.checkFrame > 45 then
			e.stuck = e.stuck + 1
			if e.stuck > 5 then
				BB.Blacklist(buddy, x, z, 180)
				BB.EndJob(buddy, e, true)
			else
				BB.SendExcavator(buddy, e)
			end
		end
		return
	end
	-- at work
	if job.kind == "repair" then
		BB.Heal(job.b, cfg.excavator.repairRate / 100 * dt)
		if BB.Health(job.b) >= 1 then BB.EndJob(buddy, e) end
	elseif BB.Construct(buddy, job.b, dt) then
		BB.EndJob(buddy, e)
	end
end

--------------------------------------------------------------------------------
-- Factories
--------------------------------------------------------------------------------

local function Pick(weights, allowed)
	local total = 0
	for key, weight in pairs(weights) do
		if allowed(key) then total = total + weight end
	end
	if total <= 0 then return end
	local roll = random() * total
	for key, weight in pairs(weights) do
		if allowed(key) then
			roll = roll - weight
			if roll <= 0 then return key end
		end
	end
end

BB.Pick = Pick -- for BB.ChooseGun

function BB.ChooseVehicle(buddy, level)
	local make = cfg.production[level]
	local pools = buddy.pools
	local allTerrain = not buddy.groundWar or random() < cfg.production.allTerrain
	-- heavies last longest, so without a limit they pile up in the army however few are built
	local have, room = {}, {}
	for _, u in pairs(buddy.army) do have[u.info.weight] = (have[u.info.weight] or 0) + 1 end
	for _, b in pairs(buddy.buildings) do
		local info = b.product and b.product.army and combatDefs[b.product.def.id]
		if info then have[info.weight] = (have[info.weight] or 0) + 1 end
	end
	for w in pairs(make.weights) do
		local share = cfg.production.share[w]
		room[w] = not share or (have[w] or 0) < max(1, floor(ARMY_CAP * share + 0.5))
	end
	for try = 1, 6 do
		local class = buddy.airWar and "vtol" or Pick(make.class, function() return true end)
		local pool = (allTerrain or class == "vtol") and pools.allTerrain or pools.ground
		local lists = pool[level][class]
		local weight = lists and Pick(make.weights, function(w) return room[w] and lists[w] and #lists[w] > 0 end)
		if weight then
			local odds = {}
			for _, name in ipairs(lists[weight]) do odds[name] = cfg.production.favour[name:match("_(.+)$")] or 1 end
			local ud = UnitDefNames[Pick(odds, function() return true end)]
			if ud then return ud end
		end
	end
	local lists = (allTerrain and pools.allTerrain or pools.ground)[level].regular -- whatever there is
	for _, w in ipairs({"light", "medium", "heavy", "assault"}) do
		local names = lists[w]
		if names and #names > 0 then return UnitDefNames[names[random(#names)]] end
	end
end

function BB.ExcavatorsWanted(buddy)
	local c = cfg.excavator
	local more = max(0, buddy.ready.hq - 1)
	return max(c.min, min(c.max, c.min + floor(buddy.count.extractor / c.perExtractors)) + more)
end

--------------------------------------------------------------------------------
-- Salvagers: wrecks and Salvage piles go to the player's Salvage Yard, which pays out Salvage for them,
-- or to a Repair Yard for some C-Bills. outpost_salvageYard.lua keeps the lists and loads the piles
--------------------------------------------------------------------------------

function BB.AddSalvager(buddy, unitID)
	buddy.salvagers[unitID] = {id = unitID, move = "tank", orderFrame = frame}
	buddy.salvagerCount = buddy.salvagerCount + 1
	owned[unitID] = buddy
	NoSelect(unitID)
	GG.ClearCmdDescs(unitID)
end

-- where a Salvager at this place takes its load: x, z, the player's Salvage Yard or else a Repair Yard
function BB.DropOff(buddy, x, z)
	local best, bestDist
	for _, unitID in ipairs(Spring.GetTeamUnitsByDefs(buddy.team, UnitDefNames["outpost_salvageyard"].id) or EMPTY) do
		if Alive(unitID) and not Spring.GetUnitTransporter(unitID) then -- landed
			local yx, _, yz = GetUnitPosition(unitID)
			local d = Dist(x, z, yx, yz)
			if (not best or d < bestDist) and BB.Reaches("tank", x, z, yx, yz) then
				best, bestDist = {x = yx, z = yz, outpost = unitID, half = UnitDefs[GetUnitDefID(unitID)].xsize * 4}, d
			end
		end
	end
	if best then return best end
	for _, b in pairs(buddy.buildings) do
		if b.type == "yard" and b.level > 0 then
			local d = Dist(x, z, b.x, b.z)
			if (not best or d < bestDist) and BB.Reaches("tank", x, z, b.x, b.z) then best, bestDist = {x = b.x, z = b.z}, d end
		end
	end
	return best
end

-- calls check(featureID, x, z, pile) for all salvage near a place that is not in an enemy's hands
function BB.EachSalvage(buddy, home, check)
	local c = cfg.salvager
	local function Look(featureID, pile)
		local x, _, z = Spring.GetFeaturePosition(featureID)
		if not x or Dist(x, z, home.x, home.z) > c.range or (buddy.noSalvage[featureID] or 0) > frame
			or GG.IsBeingRecovered(featureID) or not BB.Reaches("tank", x, z, home.x, home.z) then return end
		for beaconID, info in pairs(beacons) do
			if Dist(x, z, info.x, info.z) < c.danger and Alive(beaconID) and IsEnemyTeam(buddy.ally, GetUnitTeam(beaconID)) then return end
		end
		check(featureID, x, z, pile)
	end
	for featureID in pairs(GG.SalvagePiles) do Look(featureID, true) end
	for featureID in pairs(GG.SalvageWrecks) do Look(featureID, false) end
end

-- the closest salvage that no other Salvager is after; within = no further away than that
function BB.FindSalvage(buddy, s, x, z, home, within)
	local taken = {}
	for _, other in pairs(buddy.salvagers) do
		if other ~= s and other.target then taken[other.target.id] = true end
	end
	local list = {}
	BB.EachSalvage(buddy, home, function(featureID, fx, fz, pile)
		local d = Dist(x, z, fx, fz)
		if not taken[featureID] and d < (within or math.huge) then
			list[#list + 1] = {id = featureID, x = fx, z = fz, pile = pile, dist = d + Dist(fx, fz, home.x, home.z) * 0.5}
		end
	end)
	table.sort(list, function(a, b) return a.dist == b.dist and a.id < b.id or a.dist < b.dist end)
	for i = 1, min(#list, 8) do
		if BB.EnemiesNear(buddy.ally, list[i].x, list[i].z, cfg.salvager.danger) == 0 then return list[i] end
	end
end

function BB.SalvagersWanted(buddy)
	if frame < (buddy.salvagerLook or 0) then return buddy.salvagersWanted end
	buddy.salvagerLook, buddy.salvagersWanted = frame + 300, 0
	local home = buddy.armyCount >= cfg.salvager.minArmy and BB.DropOff(buddy, buddy.x, buddy.z)
	if home then
		local sources = 0
		BB.EachSalvage(buddy, home, function() sources = sources + 1 end)
		buddy.salvagersWanted = min(cfg.salvager.max, ceil(sources / cfg.salvager.perSource))
	end
	return buddy.salvagersWanted
end

function BB.SendSalvager(s, cmdID, params)
	Order(s.id, cmdID, params)
	s.orderFrame, s.checkFrame, s.checkX = frame, frame, nil
end

function BB.SalvagerTick(buddy, s)
	local x, _, z = GetUnitPosition(s.id)
	if BB.ExcavatorRepairs(buddy, s, x, z) then
		s.target, s.home = nil, nil
		return
	end
	if s.fleeUntil then
		if s.fleeUntil > frame then return end
		s.fleeUntil = nil
	end
	local c = cfg.salvager
	local load, room = Spring.GetUnitHarvestStorage(s.id)
	local share = load / room
	local idle = Spring.GetUnitCommandCount(s.id) == 0 and frame - s.orderFrame > 45
	-- stands still for 20 seconds though it has somewhere to be
	local stuck = false
	if not s.checkX or Dist(x, z, s.checkX, s.checkZ) > 40 or load ~= s.checkLoad then
		s.checkFrame, s.checkX, s.checkZ, s.checkLoad = frame, x, z, load
	else
		stuck = frame - s.checkFrame > 600
	end

	if s.home then -- on the way back
		local home = s.home
		if home.outpost and not Alive(home.outpost) then s.home = nil return end
		local d = Dist(x, z, home.x, home.z)
		-- if other vehicles are in the way at the yard, next to it has to do
		if d < (home.outpost and home.half + c.unload or cfg.buildings.yard.radius) or (stuck and d < 300) then
			if home.outpost then
				GG.DepositSalvage(s.id, home.outpost)
			else
				buddy.cbills = buddy.cbills + share * (c.cbills[1] + random() * (c.cbills[2] - c.cbills[1])) * INCOME_MULT
				Spring.SetUnitHarvestStorage(s.id, 0)
			end
			s.home, s.nextLook = nil, frame + 60
		elseif idle or stuck then
			s.home = nil -- think again
		end
		return
	end

	local target = s.target
	if target then
		local gone = not Spring.ValidFeatureID(target.id) or GG.IsBeingRecovered(target.id)
		if not gone and share < 1 and not stuck and not idle then return end
		if not gone and share < 1 then buddy.noSalvage[target.id] = frame + c.retry * 30 end -- could not get there
		s.target = nil
	elseif (s.nextLook or 0) > frame then
		return
	end

	s.nextLook = frame + 90
	local home = BB.DropOff(buddy, x, z)
	if home and share < c.full then
		target = BB.FindSalvage(buddy, s, x, z, home, load > 0 and c.nearby)
		if target then
			s.target = target
			if target.pile then
				BB.SendSalvager(s, CMD.MOVE, {target.x, GetGroundHeight(target.x, target.z), target.z})
			else
				BB.SendSalvager(s, CMD.RECLAIM, {Game.maxUnits + target.id})
			end
			return
		end
	end
	if home and load > 0 then
		s.home = home
		if home.outpost then
			local d = max(1, Dist(x, z, home.x, home.z)) -- up to the side it comes from
			local gx, gz = home.x + (x - home.x) / d * (home.half + 35), home.z + (z - home.z) / d * (home.half + 35)
			BB.SendSalvager(s, CMD.MOVE, {gx, GetGroundHeight(gx, gz), gz})
		else
			BB.Park(s, home.x, home.z, YARD_NEAR, YARD_FAR)
			s.checkX = nil
		end
	elseif Dist(x, z, buddy.x, buddy.z) > 900 and Spring.GetUnitCommandCount(s.id) == 0 then -- nothing to do: wait at home
		BB.SendSalvager(s, CMD.MOVE, {buddy.x + random(-250, 250), 0, buddy.z + random(-250, 250)})
	end
end

function BB.FactoryTick(buddy, b, dt)
	local info, level = cfg.buildings.factory, b.level
	if not b.product then
		if buddy.excavatorCount + buddy.excavatorsQueued < BB.ExcavatorsWanted(buddy) then
			if buddy.metal >= cfg.excavator.metal then
				buddy.metal = buddy.metal - cfg.excavator.metal
				buddy.excavatorsQueued = buddy.excavatorsQueued + 1
				b.product = {def = UnitDefs[EXCAVATOR_ID], time = cfg.excavator.time, done = 0}
			end
			if buddy.excavatorCount < 2 then return end -- nothing else until there are builders again
		end
		local ud = UnitDefs[SALVAGER_ID]
		if not b.product and buddy.cbills >= ud.metalCost and buddy.salvagerCount + buddy.salvagersQueued < BB.SalvagersWanted(buddy) then
			buddy.cbills = buddy.cbills - ud.metalCost
			buddy.salvagersQueued = buddy.salvagersQueued + 1
			b.product = {def = ud, time = cfg.production.time + cfg.production.timePerPrice * ud.metalCost / 1000, done = 0, salvager = true}
		end
		if not b.product and buddy.armyCount + buddy.armyQueued < ARMY_CAP then
			if not b.wish or frame > b.wishFrame + 900 then -- saved half a minute for it: think again
				b.wish, b.wishFrame = BB.ChooseVehicle(buddy, level), frame
			end
			local ud = b.wish
			if ud and buddy.cbills >= ud.metalCost then
				buddy.cbills = buddy.cbills - ud.metalCost
				buddy.armyQueued = buddy.armyQueued + 1
				b.wish = nil
				b.product = {def = ud, time = cfg.production.time + cfg.production.timePerPrice * ud.metalCost / 1000, done = 0, army = true}
			end
		end
	end
	local product = b.product
	CallScript(b.id, "SetWorking", product ~= nil)
	if not product then return end
	product.done = product.done + dt * info.speed[level] * buddy.power * (product.army and buddy.balance or 1)
	if product.done >= product.time and BB.DriveOut(buddy, b, product) then
		b.product = nil -- still counted until it is out of the door, see DriveStep
	end
end

function BB.DropProduct(buddy, product)
	if product.army then
		buddy.armyQueued = buddy.armyQueued - 1
	elseif product.salvager then
		buddy.salvagersQueued = buddy.salvagersQueued - 1
	else
		buddy.excavatorsQueued = buddy.excavatorsQueued - 1
	end
end

-- the factories have no moving parts, so a finished vehicle drives out through the closed door
function BB.DriveOut(buddy, b, product)
	local heading = Spring.GetUnitHeading(b.id) -- the way the door really looks, with the tilt
	if cfg.buildings.factory.exit == "back" then heading = heading < 0 and heading + 32768 or heading - 32768 end
	local dir = {math.sin(heading / 32768 * math.pi), math.cos(heading / 32768 * math.pi)}
	local edge = halfSize.factory + 45
	for _, unitID in ipairs(GetUnitsInCylinder(b.x + dir[1] * edge, b.z + dir[2] * edge, 34)) do
		if unitID ~= b.id and not UnitDefs[GetUnitDefID(unitID)].canFly then
			BB.ClearDoor(buddy, unitID, b, dir)
			return false -- wait until the vehicle before it is out of the way
		end
	end
	local unitID = Create(product.def.name, b.x, b.z, floor(heading / 16384 + 0.5) % 4, buddy.team, heading)
	if not unitID then return false end
	owned[unitID] = buddy
	Spring.MoveCtrl.Enable(unitID)
	Spring.SetUnitBlocking(unitID, false)
	exiting[unitID] = {buddy = buddy, x = b.x, z = b.z, dx = dir[1], dz = dir[2], gone = 0, length = edge + 20, speed = 0.8, product = product}
	local env = Spring.UnitScript.GetScriptEnv(unitID)
	if env and env.script and env.script.StartMoving then
		Spring.UnitScript.CallAsUnit(unitID, env.script.StartMoving)
	end
	return true
end

function BB.ClearDoor(buddy, unitID, b, dir)
	if owned[unitID] == buddy and not exiting[unitID] and (Spring.GetUnitCommandCount(unitID) or 0) == 0 then
		local x, z = b.x + dir[1] * 330 + random(-120, 120), b.z + dir[2] * 330 + random(-120, 120)
		Order(unitID, CMD.MOVE, {x, GetGroundHeight(x, z), z})
	end
end

function BB.DriveStep(unitID, exit)
	exit.gone = exit.gone + exit.speed
	local x, z = exit.x + exit.dx * exit.gone, exit.z + exit.dz * exit.gone
	Spring.MoveCtrl.SetPosition(unitID, x, GetGroundHeight(x, z), z)
	if exit.gone < exit.length then return end
	exiting[unitID] = nil
	Spring.SetUnitBlocking(unitID, true, true)
	Spring.MoveCtrl.Disable(unitID)
	BB.DropProduct(exit.buddy, exit.product)
	if exit.product.army then
		BB.AddToArmy(exit.buddy, unitID)
	elseif exit.product.salvager then
		BB.AddSalvager(exit.buddy, unitID)
	else
		BB.AddExcavator(exit.buddy, unitID)
	end
	local gx, gz = x + exit.dx * 150, z + exit.dz * 150
	Order(unitID, CMD.MOVE, {gx, GetGroundHeight(gx, gz), gz})
end

-- no Factory and no Excavator left: the HQ puts one together
function BB.HQTick(buddy, b, dt)
	if buddy.excavatorCount + buddy.excavatorsQueued > 0 or buddy.ready.factory > 0 then
		b.emergency = nil
		return
	end
	b.emergency = (b.emergency or 0) + dt
	if b.emergency < cfg.excavator.hqTime then return end
	b.emergency = nil
	BB.SpawnExcavators(buddy, b, 1)
end

function BB.SpawnExcavators(buddy, b, count)
	local r = halfSize.hq + 45
	for i = 0, 15 do
		local angle = math.atan2(buddy.frontX, buddy.frontZ) + (i % 2 == 0 and 1 or -1) * ceil(i / 2) * math.pi / 8 + 0.2
		local x, z = b.x + math.sin(angle) * r, b.z + math.cos(angle) * r
		if count > 0 and Spring.TestMoveOrder(EXCAVATOR_ID, x, GetGroundHeight(x, z), z, 0, 0, 0, true, true, true) then
			local unitID = Create(cfg.excavator.unit, x, z, random(0, 3), buddy.team)
			if unitID then
				BB.AddExcavator(buddy, unitID)
				count = count - 1
			end
		end
	end
end

--------------------------------------------------------------------------------
-- Repair yards
--------------------------------------------------------------------------------

function BB.RepairVehicle(unitID, percent, isMech)
	local health, maxHealth = GetUnitHealth(unitID)
	Spring.SetUnitHealth(unitID, min(maxHealth, health + maxHealth * percent / 100))
	local info = GG.lusHelper[GetUnitDefID(unitID)]
	if not info then return end
	for limb, limbHealth in pairs(info.limbHPs) do -- tracks, wheels, turret, rotors
		local left = GetUnitRulesParam(unitID, "limb_hp_" .. limb)
		if left and left < 100 and not (isMech and left <= 0) then
			CallScript(unitID, "limbHPControl", limb, -limbHealth * percent / 100)
		end
	end
	if isMech then return end -- lost limbs and ammo: that is what the Mech Bay is for
	for ammoType, amount in pairs(info.maxAmmo) do
		if ammoType ~= "coolant" then
			local left = GetUnitRulesParam(unitID, "ammo_" .. ammoType) or 100
			if left < 100 then
				CallScript(unitID, "ChangeAmmo", ammoType, amount * min(percent * 2, 100 - left) / 100)
			end
		end
	end
	SetUnitRulesParam(unitID, "outofammo", 0)
end

-- a Mech with anything a yard can mend
function BB.MechHurt(unitID)
	local health, maxHealth = GetUnitHealth(unitID)
	if health < maxHealth then return true end
	local info = GG.lusHelper[GetUnitDefID(unitID)]
	for limb in pairs(info and info.limbHPs or EMPTY) do
		local left = GetUnitRulesParam(unitID, "limb_hp_" .. limb)
		if left and left > 0 and left < 100 then return true end
	end
	return false
end

function BB.YardTick(buddy, b, dt)
	local info = cfg.buildings.yard
	if not b.ring then -- hazard stripes on the ground show how far it reaches, to our own side
		b.ring = "militia_yard" .. b.id
		GG.SpawnDecal("decal_yard", b.x, b.z, info.radius, nil, nil, b.ring, buddy.ally)
	end
	local busy, mechs, first, same = 0, 0, nil, false
	local queue = {}
	for _, unitID in ipairs(GetUnitsInCylinder(b.x, b.z, info.radius)) do -- Excavators first, the base waits for them
		if owned[unitID] and owned[unitID].excavators[unitID] then table.insert(queue, 1, unitID) else queue[#queue + 1] = unitID end
	end
	for _, unitID in ipairs(queue) do
		local other = owned[unitID]
		local working = false
		if other then
			if busy < info.slots[b.level] and other.ally == buddy.ally and (other.army[unitID] or other.excavators[unitID] or other.salvagers[unitID]) then
				local health, maxHealth = GetUnitHealth(unitID)
				local u = other.army[unitID] or other.excavators[unitID] or other.salvagers[unitID]
				if health < maxHealth or u.repairing then
					busy, working = busy + 1, true
					BB.RepairVehicle(unitID, info.repair[b.level] * buddy.power * dt)
				end
			end
		elseif mechs < info.mechSlots[b.level] then -- the players' Mechs
			local def = combatDefs[GetUnitDefID(unitID)]
			if def and def.mech and select(6, Spring.GetTeamInfo(GetUnitTeam(unitID))) == buddy.ally
				and not Spring.GetUnitTransporter(unitID) and BB.MechHurt(unitID) then
				mechs, working = mechs + 1, true
				BB.RepairVehicle(unitID, info.mechRepair[b.level] * buddy.power * dt, true)
				SetUnitRulesParam(unitID, "yard_repair", frame) -- for its "supported" status icon (gui_mcl_healthbar.lua)
			end
		end
		if working then
			first = first or unitID
			if unitID == b.patient then same = true end
		end
	end
	if not same and b.patient ~= first then -- the crane stays with one until it is done
		b.patient = first
		CallScript(b.id, "SetPatient", first)
	end
end

--------------------------------------------------------------------------------
-- Army
--------------------------------------------------------------------------------

function BB.AddToArmy(buddy, unitID)
	local info = combatDefs[GetUnitDefID(unitID)]
	buddy.army[unitID] = {id = unitID, power = info.power, speed = info.speed, move = info.move, info = info}
	buddy.armyCount = buddy.armyCount + 1
	owned[unitID] = buddy
	NoSelect(unitID)
	GG.ClearCmdDescs(unitID)
end

-- the kind of ground vehicles that decides where the army waits, and a unit to test the ground with
function BB.Walker(buddy)
	if BASES or buddy.groundWar or not nav.hover or not nav.hover.tester then return "tank", EXCAVATOR_ID end
	return "hover", nav.hover.tester -- nothing but hovers gets anywhere on this map
end

-- what the player told a Vehicle Pad with the Militia Director upgrade: the order and where that is now
function BB.PlayerOrder(buddy)
	local order = GG.MilitiaOrders and GG.MilitiaOrders[buddy.team]
	if not order then return end
	if order.unitID then
		if not Alive(order.unitID) then return end
		local x, _, z = GetUnitPosition(order.unitID)
		return order, x, z
	end
	return order, order.x, order.z
end

-- the place new vehicles gather at: our side's beacon closest to the enemy that is not under attack
function BB.ForwardBase(buddy)
	local x, z, best = buddy.x, buddy.z, nil
	local move = BB.Walker(buddy)
	for beaconID, info in pairs(beacons) do
		if Alive(beaconID) and GetUnitTeam(beaconID) ~= GAIA_TEAM_ID and not IsEnemyTeam(buddy.ally, GetUnitTeam(beaconID)) then
			local d = math.huge -- how far from the nearest beacon of the enemy
			for otherID, other in pairs(beacons) do
				if Alive(otherID) and IsEnemyTeam(buddy.ally, GetUnitTeam(otherID)) then d = min(d, Dist(info.x, info.z, other.x, other.z)) end
			end
			if (not best or d < best) and BB.Reaches(move, info.x, info.z, buddy.x, buddy.z)
				and BB.EnemiesNear(buddy.ally, info.x, info.z, cfg.army.alertRadius) == 0 then
				x, z, best = info.x, info.z, d
			end
		end
	end
	return x, z
end

-- where vehicles wait for the rest of their squadron: in front of the foremost beacon, on ground they can
-- drive on, outside every beacon's circle. Or wherever the player wants them
function BB.RallyPoint(buddy)
	local order, ox, oz = BB.PlayerOrder(buddy)
	if order and not order.attack then return ox, oz end
	if buddy.rally and frame < buddy.rallyFrame + 900 then return buddy.rally.x, buddy.rally.z end
	local best
	local move, tester = BB.Walker(buddy)
	local cx, cz = BB.ForwardBase(buddy)
	local front = math.atan2(BB.Front(buddy, cx, cz))
	for i = 0, 8 do
		local angle = front + (i % 2 == 0 and 1 or -1) * ceil(i / 2) * math.pi / 7
		for r = 1150, 250, -75 do
			local x, z = cx + math.sin(angle) * r, cz + math.cos(angle) * r
			if not best and x > 100 and z > 100 and x < MAP_X - 100 and z < MAP_Z - 100 and not BB.InBeacon(x, z, 180)
				and BB.Reaches(move, x, z, buddy.x, buddy.z)
				and Spring.TestMoveOrder(tester, x, GetGroundHeight(x, z), z, 0, 0, 0, true, false, true) then
				best = {x = x, z = z}
			end
		end
	end
	best = best or {x = buddy.x, z = buddy.z}
	buddy.rally, buddy.rallyFrame = best, frame
	return best.x, best.z
end

local function GoTo(u, cmdID, x, z, scatter)
	local a, r = random() * 2 * math.pi, sqrt(random()) * (scatter or 0)
	x = max(40, min(MAP_X - 40, x + math.sin(a) * r))
	z = max(40, min(MAP_Z - 40, z + math.cos(a) * r))
	Order(u.id, cmdID, {x, GetGroundHeight(x, z), z})
	u.orderFrame, u.holding = frame, false
end

-- sends a vehicle to wait somewhere around a point, but not in a beacon's circle (unless the point is in one)
function BB.Park(u, x, z, near, far)
	local inside = BB.InBeacon(x, z, 0)
	local tester = not BASES and u.move == "hover" and u.info.id or EXCAVATOR_ID
	for try = 1, 12 do
		local a, r = random() * 2 * math.pi, near + random() * (far - near)
		local px, pz = x + math.sin(a) * r, z + math.cos(a) * r
		if px > 60 and pz > 60 and px < MAP_X - 60 and pz < MAP_Z - 60 and (inside or not BB.InBeacon(px, pz, 40))
			and BB.Reaches(u.move, px, pz, x, z)
			and Spring.TestMoveOrder(tester, px, GetGroundHeight(px, pz), pz, 0, 0, 0, true, true, true) then
			GoTo(u, CMD.MOVE, px, pz)
			return
		end
	end
	GoTo(u, CMD.MOVE, x, z, far)
end

-- sends a damaged vehicle to the nearest repair yard it can reach; false = there is none
function BB.SendToYard(buddy, u)
	if (u.noRepair or 0) > frame then return false end
	local x, _, z = GetUnitPosition(u.id)
	local best, bestDist
	for _, b in pairs(buddy.buildings) do
		if b.type == "yard" and b.level > 0 then
			local d = Dist(x, z, b.x, b.z)
			if (not best or d < bestDist) and BB.Reaches(u.move, x, z, b.x, b.z) then best, bestDist = b, d end
		end
	end
	if not best then return false end
	BB.LeaveGroup(u)
	u.repairing, u.repairFrame = best.id, frame
	BB.Park(u, best.x, best.z, YARD_NEAR, YARD_FAR)
	return true
end

function BB.Members(group)
	local members, power, x, z = {}, 0, 0, 0
	for unitID, u in pairs(group.units) do
		local ux, _, uz = GetUnitPosition(unitID)
		u.x, u.z = ux, uz
		members[#members + 1] = u
		power, x, z = power + u.power, x + ux, z + uz
	end
	local n = max(1, #members)
	return members, power, x / n, z / n
end

function BB.NewGroup(buddy, mission, units, target)
	local group = {mission = mission, units = {}, target = target, started = frame, power = 0, state = "go"}
	for _, u in ipairs(units) do
		group.units[u.id] = u
		u.group = group
		group.power = group.power + u.power
	end
	group.size = #units
	buddy.groups[#buddy.groups + 1] = group
	return group
end

function BB.LeaveGroup(u)
	if u.group then
		u.group.units[u.id] = nil
		u.group = nil
	end
	u.holding, u.standoff = false, nil
end

function BB.Disband(buddy, group)
	for _, u in pairs(group.units) do u.group, u.standoff = nil, nil end
	group.units = {}
	group.over = true
end

-- the whole group must be able to drive there
function BB.GroupReaches(units, x, z)
	for _, u in ipairs(units) do
		local ux, _, uz = GetUnitPosition(u.id)
		if not BB.Reaches(u.move, ux, uz, x, z) then return false end
	end
	return true
end

local TARGET_VALUE = {hq = 1.3, factory = 1.6, extractor = 1.2, refinery = 1.3, powerplant = 1.3, silo = 0.9, yard = 1.1, turret = 0.7, heavyturret = 0.8}

-- enemy buildings we have seen, enemy beacons (everybody can see who owns those) and, when
-- nothing else is known, the enemy Buddies' homes
function BB.Targets(buddy, only)
	local targets = {}
	for unitID, seen in pairs(seenBuildings[buddy.ally] or EMPTY) do
		if Alive(unitID) and (not only or seen.type == only) then
			targets[#targets + 1] = {x = seen.x, z = seen.z, unitID = unitID, value = TARGET_VALUE[seen.type]}
		end
	end
	if only and BASES then return targets end -- without bases raids go for beacons as well
	for beaconID, info in pairs(beacons) do
		if Alive(beaconID) and IsEnemyTeam(buddy.ally, GetUnitTeam(beaconID)) and frame > (buddy.foundEmpty[beaconID] or 0) then
			targets[#targets + 1] = {x = info.x, z = info.z, beaconID = beaconID, value = 1.5}
		end
	end
	for _, other in pairs(buddies) do
		if other.ally ~= buddy.ally and other.x and other.count.hq > 0 then
			targets[#targets + 1] = {x = other.x, z = other.z, value = 0.8}
		end
	end
	return targets
end

function BB.PickTarget(buddy, units, only, x, z, old)
	local best, bestScore
	for _, target in ipairs(BB.Targets(buddy, only)) do
		local value = target.value
		for _, group in ipairs(buddy.groups) do -- spread out: every squadron a target of its own
			if group.mission ~= "scout" and not group.over and group.target ~= old
				and Dist(group.target.x, group.target.z, target.x, target.z) < 700 then value = value * 0.4 end
		end
		for _, place in ipairs(buddy.repelled) do -- too strong for us a moment ago
			if place.ends > frame and Dist(place.x, place.z, target.x, target.z) < 900 then value = value * 0.3 end
		end
		local score = value * (0.6 + 0.8 * random()) / (1500 + Dist(x, z, target.x, target.z))
		if (not best or score > bestScore) and BB.GroupReaches(units, target.x, target.z) then
			best, bestScore = target, score
		end
	end
	return best
end

-- a waypoint off to one side, so squadrons come at a target from different directions
function BB.Flank(buddy, units, target, side, fromX, fromZ)
	local dx, dz = target.x - fromX, target.z - fromZ
	local d = max(1, Dist(0, 0, dx, dz))
	for off = min(2200, d * 0.45), 500, -300 do
		local x = fromX + dx * 0.6 + side * -dz / d * off
		local z = fromZ + dz * 0.6 + side * dx / d * off
		if x > 200 and z > 200 and x < MAP_X - 200 and z < MAP_Z - 200 and BB.GroupReaches(units, x, z) then
			return {x = x, z = z}
		end
	end
end

function BB.PlanMissions(buddy)
	local A = cfg.army
	local pool = {}
	for _, u in pairs(buddy.army) do
		if not u.group and not u.repairing then pool[#pool + 1] = u end
	end
	table.sort(pool, function(a, b) return a.id < b.id end)
	buddy.poolSize = #pool
	local x, z = BB.RallyPoint(buddy)
	
	local order, ox, oz = BB.PlayerOrder(buddy)
	if order then -- the player decides: either everybody waits at the rally point, or everybody attacks one place
		if not order.attack then return end
		local able = {}
		for _, u in ipairs(pool) do
			if BB.GroupReaches({u}, ox, oz) then able[#able + 1] = u end
		end
		for _, units in ipairs(BB.Squadrons(able, A.squadMax)) do BB.NewGroup(buddy, "attack", units, {x = ox, z = oz}).ordered = true end
		return
	end

	-- a scout: the lightest quick one goes to look at the place nobody has looked at for longest
	if #pool > 1 and frame > buddy.nextScout then
		buddy.nextScout = frame + A.scoutPause * 30
		local scout
		for _, u in ipairs(pool) do
			if not u.info.air and (not scout or u.power / u.speed < scout.power / scout.speed) then scout = u end
		end
		local place, oldest = nil, math.huge
		for _, spot in ipairs(spots) do
			local when = (buddy.scouted[spot] or -random(0, 9000)) + 2 * Dist(spot.x, spot.z, x, z) * 0.1
			if when < oldest and scout and BB.GroupReaches({scout}, spot.x, spot.z) then place, oldest = spot, when end
		end
		if place then
			buddy.scouted[place] = frame
			BB.NewGroup(buddy, "scout", {scout}, place)
			for i, u in ipairs(pool) do if u == scout then table.remove(pool, i) break end end
		end
	end

	-- squadrons: quick ones together and slow ones together, off as soon as there are enough of them
	buddy.squadSize = buddy.squadSize or random(A.squadMin, A.squadMax)
	if #pool < A.squadMin then
		buddy.poolFrame = nil
		return
	end
	buddy.poolFrame = buddy.poolFrame or frame
	if #pool < buddy.squadSize and frame - buddy.poolFrame < A.squadWait * 30 then return end
	table.sort(pool, function(a, b) return a.speed == b.speed and a.id < b.id or a.speed > b.speed end)
	for _, units in ipairs(BB.Squadrons(pool, buddy.squadSize)) do
		BB.NextMission(buddy, BB.NewGroup(buddy, "attack", units, {x = x, z = z}), units, x, z)
	end
	buddy.squadSize, buddy.poolFrame = nil, nil
end

-- cuts a list of vehicles into squadrons of about this size. A single one left over waits for the next squadron
function BB.Squadrons(units, size)
	local squadrons = {}
	for first = 1, #units, size do
		local squadron = {}
		for i = first, min(#units, first + size - 1) do squadron[#squadron + 1] = units[i] end
		if #squadron >= cfg.army.squadMin then squadrons[#squadrons + 1] = squadron end
	end
	return squadrons
end

-- somewhere to go for a squadron without a target: a beacon or metal spot out in front of our base
function BB.PatrolPlace(buddy, units, x, z)
	local best, bestScore
	local home = Dist(buddy.x, buddy.z, buddy.enemyX, buddy.enemyZ)
	for _, list in ipairs({beacons, spots}) do
		for _, place in pairs(list) do
			local d = Dist(place.x, place.z, buddy.enemyX, buddy.enemyZ)
			if d < home * 0.75 and d > 1200 and Dist(place.x, place.z, x, z) > 900 then
				local score = random() - 0.5 * d / max(1, home)
				if (not best or score > bestScore) and BB.GroupReaches(units, place.x, place.z) then best, bestScore = place, score end
			end
		end
	end
	return best and {x = best.x, z = best.z}
end

-- gives a squadron its next target, wherever it is now. It only goes back if there is nothing at all to do
function BB.NextMission(buddy, group, units, x, z)
	local A = cfg.army
	local quick = true
	for _, u in ipairs(units) do
		quick = quick and u.speed >= A.raidSpeed
		u.orderFrame, u.attacking, u.standoff, u.holding = nil, nil, nil, false
	end
	local old, target = group.target, nil
	group.mission = "attack"
	if quick and random() < A.raidChance then
		target = BB.PickTarget(buddy, units, "extractor", x, z, old)
		if target then group.mission = "raid" end
	end
	target = target or BB.PickTarget(buddy, units, nil, x, z, old)
	if not target then
		target = BB.PatrolPlace(buddy, units, x, z)
		group.mission = "patrol"
	end
	if not target then
		BB.Retreat(buddy, group)
		return
	end
	group.target, group.started, group.quiet, group.size, group.power = target, frame, 0, #units, 0
	for _, u in ipairs(units) do group.power = group.power + u.power end
	group.waypoint = nil
	if Dist(x, z, target.x, target.z) > 2500 and random() < A.flankChance then
		group.waypoint = BB.Flank(buddy, units, target, random(2) == 1 and 1 or -1, x, z)
	end
end

-- puts a vehicle that is on its own into the nearest squadron with room for it
function BB.JoinSquadron(buddy, u, x, z, distance, mission)
	local best, bestDist = nil, distance
	for _, group in ipairs(buddy.groups) do
		if group ~= u.group and not group.over and group.state ~= "retreat" and group.mission ~= "scout" and (not mission or group.mission == mission) then
			local members, _, gx, gz = BB.Members(group)
			local d = Dist(x, z, gx, gz)
			if #members > 0 and #members < cfg.army.squadMax and d < bestDist and BB.Reaches(u.move, x, z, gx, gz) then best, bestDist = group, d end
		end
	end
	if not best then return false end
	BB.LeaveGroup(u)
	best.units[u.id], u.group = u, best
	best.power, best.size = best.power + u.power, best.size + 1
	u.orderFrame, u.attacking = nil, nil
	return true
end

function BB.Retreat(buddy, group)
	group.state = "retreat"
	group.stateFrame = frame
	local x, z = BB.RallyPoint(buddy)
	local units = {}
	for _, u in pairs(group.units) do units[#units + 1] = u end
	for _, u in ipairs(units) do -- the damaged ones straight to the yard
		local health, maxHealth = GetUnitHealth(u.id)
		if health >= maxHealth * cfg.army.repairIdle or not BB.SendToYard(buddy, u) then BB.Park(u, x, z, 0, 220) end
	end
end

function BB.GroupTick(buddy, group)
	local A = cfg.army
	local members, power, cx, cz = BB.Members(group)
	if #members == 0 then
		group.over = true
		return
	end
	if #members == 1 and group.mission ~= "scout" and not group.ordered and BB.JoinSquadron(buddy, members[1], cx, cz, 4000) then
		group.over = true
		return
	end
	local rx, rz = BB.RallyPoint(buddy)
	if group.state == "retreat" then
		if Dist(cx, cz, rx, rz) < 700 or frame - group.stateFrame > 60 * 30 then
			BB.Disband(buddy, group)
		else
			for _, u in ipairs(members) do
				if (Spring.GetUnitCommandCount(u.id) or 0) == 0 and Dist(u.x, u.z, rx, rz) > 400 then BB.Park(u, rx, rz, 0, 220) end
			end
		end
		return
	end

	local enemyPower, enemyCount, nearest = BB.EnemiesNear(buddy.ally, cx, cz, A.sight)
	local friends = power
	for otherID, other in pairs(buddy.army) do -- another squadron close by counts too
		if other.group ~= group and other.x and Dist(cx, cz, other.x, other.z) < A.sight then friends = friends + other.power end
	end
	local target = group.waypoint or group.target
	if group.mission ~= "defend" then
		if enemyPower > friends * A.retreatRatio or (group.size > 2 and power < group.power * A.retreatLosses)
			or (group.mission == "scout" and enemyPower > power) then
			if group.mission ~= "scout" then
				for i = #buddy.repelled, 1, -1 do if buddy.repelled[i].ends <= frame then table.remove(buddy.repelled, i) end end
				table.insert(buddy.repelled, {x = group.target.x, z = group.target.z, ends = frame + A.repelled * 30})
			end
			BB.Retreat(buddy, group)
			return
		end
	end
	local toTarget = Dist(cx, cz, target.x, target.z)
	if group.waypoint and (toTarget < 500 or frame - group.started > 90 * 30) then
		group.waypoint = nil
		for _, u in ipairs(members) do u.orderFrame = nil end
		target = group.target
		toTarget = Dist(cx, cz, target.x, target.z)
	end

	-- mission done?
	if group.ordered then group.started, group.quiet = frame, 0 end -- not before the player says so
	local targetGone = group.target.unitID and not Alive(group.target.unitID)
	if not group.waypoint and toTarget < 550 and enemyCount == 0 and group.mission == "patrol" then targetGone = true end
	if group.target.beaconID and not IsEnemyTeam(buddy.ally, GetUnitTeam(group.target.beaconID)) then targetGone = true end
	if not group.waypoint and not group.ordered and toTarget < 550 and enemyCount == 0 and not (group.target.unitID and not targetGone) then
		group.quiet = (group.quiet or 0) + 1
	else
		group.quiet = 0
	end
	if group.quiet > 6 and group.target.beaconID then
		-- nobody home, and a Buddy can't capture it: don't camp there
		buddy.foundEmpty[group.target.beaconID] = frame + cfg.army.emptyBeacon * 30
	end
	if targetGone or group.quiet > 6 or frame - group.started > 6 * 60 * 30 then
		if group.mission == "scout" or #members < A.squadMin then
			BB.Retreat(buddy, group)
		else
			BB.NextMission(buddy, group, members, cx, cz) -- straight on to the next one
		end
		return
	end

	for _, u in ipairs(members) do
		local commands = Spring.GetUnitCommandCount(u.id) or 0
		local d = Dist(u.x, u.z, target.x, target.z)
		local fireAt, crowded
		if u.info.far and group.mission ~= "scout" then fireAt, crowded = BB.StandoffTarget(buddy, u) end
		if fireAt then
			-- long-range support stops where it is and fires. It needs an order to attack for that: vehicles are
			-- on Hold Position, so on a fight order they drive on whenever the launcher isn't lined up yet
			if u.standoff ~= fireAt or commands == 0 then Order(u.id, CMD.ATTACK, {fireAt}) end
			u.standoff, u.attacking, u.holding, u.orderFrame = fireAt, nil, false, nil
		elseif crowded then
			u.standoff, u.holding, u.orderFrame = nil, false, nil
			if commands == 0 or frame - (u.backFrame or -9999) > 150 then
				local bd = max(1, Dist(u.x, u.z, rx, rz))
				local step = min(bd, u.info.near)
				Order(u.id, CMD.MOVE, {u.x + (rx - u.x) / bd * step, 0, u.z + (rz - u.z) / bd * step})
				u.backFrame = frame
			end
		elseif (GetUnitRulesParam(u.id, "deployed") or 0) > 0 then -- an APC with its squad out follows the squad
			u.orderFrame = nil
		elseif u.holding then
			if toTarget - d < A.spread * 0.4 or enemyCount > 0 or frame - u.holdFrame > 20 * 30 then
				GoTo(u, CMD.FIGHT, target.x, target.z, 160)
				u.waited = frame
			end
		elseif enemyCount == 0 and not u.info.air and #members > 1 and toTarget - d > A.spread and d > 900
			and frame - (u.waited or -9999) > 300 then
			Order(u.id, CMD.STOP, EMPTY)
			u.holding, u.holdFrame = true, frame
		elseif group.target.unitID and not targetGone and not group.waypoint and d < 900 and enemyCount == 0 then
			if u.attacking ~= group.target.unitID or commands == 0 then
				Order(u.id, CMD.ATTACK, {group.target.unitID})
				u.attacking, u.orderFrame = group.target.unitID, frame
			end
		elseif not u.orderFrame or (commands == 0 and d > 250) or (u.attacking and enemyCount > 0) then
			u.attacking, u.standoff = nil, nil
			GoTo(u, group.mission == "scout" and CMD.MOVE or CMD.FIGHT, target.x, target.z, 160)
		end
	end
end

-- somebody is at one of our buildings or beacons: send enough to deal with it
function BB.Defend(buddy, x, z)
	local A = cfg.army
	local enemyPower, count = BB.EnemiesNear(buddy.ally, x, z, A.alertRadius)
	if count == 0 then return end
	if select(2, BB.EnemiesNear(buddy.ally, x, z, A.alertRadius, true)) > 0 then -- this base is at the front: artillery for it
		local base, d = BB.BaseOf(BB.Bases(buddy), x, z)
		if base and d < cfg.turrets.heavy.frontDistance then base.groundFrame = frame end
	end
	local sent = 0
	for _, group in ipairs(buddy.groups) do
		if group.mission == "defend" and not group.over and Dist(group.target.x, group.target.z, x, z) < A.alertRadius then
			for _, u in pairs(group.units) do sent = sent + u.power end
		end
	end
	-- vehicles that wait for a squadron one by one, squadrons as a whole. A squadron further away
	-- only turns round if we can't do without it
	local helpers = {}
	for _, u in pairs(buddy.army) do
		if not u.repairing and not u.group then
			local ux, _, uz = GetUnitPosition(u.id)
			local d = Dist(ux, uz, x, z)
			if d < A.defendRange * 2 and BB.Reaches(u.move, ux, uz, x, z) then
				helpers[#helpers + 1] = {id = u.id, u = u, power = u.power, d = d}
			end
		end
	end
	for _, group in ipairs(buddy.groups) do
		if not group.over and not group.ordered and group.state ~= "retreat" and group.mission ~= "defend" and group.mission ~= "scout" then
			local members, power, gx, gz = BB.Members(group)
			local d = Dist(gx, gz, x, z)
			if #members > 0 and d < A.defendRange and BB.GroupReaches(members, x, z) then
				helpers[#helpers + 1] = {id = members[1].id, group = group, members = members, power = power, d = d, far = d > A.defendRange * 0.4}
			end
		end
	end
	table.sort(helpers, function(a, b) return a.d == b.d and a.id < b.id or a.d < b.d end)
	local units = {}
	for _, helper in ipairs(helpers) do
		if sent > enemyPower * (helper.far and 0.8 or 1.6) then break end
		sent = sent + helper.power
		if helper.u then
			units[#units + 1] = helper.u
		else
			local group = helper.group
			group.mission, group.target, group.waypoint, group.started, group.quiet = "defend", {x = x, z = z}, nil, frame, 0
			for _, u in ipairs(helper.members) do u.orderFrame, u.attacking, u.holding = nil, nil, false end
		end
	end
	for first = 1, #units, A.squadMax do
		local squadron = {}
		for i = first, min(#units, first + A.squadMax - 1) do
			units[i].orderFrame = nil
			squadron[#squadron + 1] = units[i]
		end
		local ux, _, uz = GetUnitPosition(squadron[1].id)
		if #squadron > 1 or not BB.JoinSquadron(buddy, squadron[1], ux, uz, 2500, "defend") then
			BB.NewGroup(buddy, "defend", squadron, {x = x, z = z})
		end
	end
end

function BB.WatchAssets(buddy)
	-- a few places each time round
	if not buddy.watch or #buddy.watch == 0 then
		buddy.watch = {}
		for _, b in pairs(buddy.buildings) do buddy.watch[#buddy.watch + 1] = {b.x, b.z} end
		for beaconID, info in pairs(beacons) do
			if Alive(beaconID) and select(6, Spring.GetTeamInfo(GetUnitTeam(beaconID))) == buddy.ally then
				buddy.watch[#buddy.watch + 1] = {info.x, info.z}
			end
		end
	end
	for i = 1, min(max(6, ceil(#buddy.watch / 8)), #buddy.watch) do
		local place = table.remove(buddy.watch)
		BB.Defend(buddy, place[1], place[2])
	end
end

function BB.ArmyTick(buddy)
	local A = cfg.army
	BB.WatchAssets(buddy)
	local order = BB.PlayerOrder(buddy)
	if order ~= buddy.order then -- the player changed their mind: everybody but the defenders is free again
		buddy.order = order
		for _, group in ipairs(buddy.groups) do
			if group.mission ~= "defend" then
				for unitID, u in pairs(group.units) do
					u.orderFrame, u.attacking, u.holding = nil, nil, false
					if (GetUnitRulesParam(unitID, "deployed") or 0) == 0 then Order(unitID, CMD.STOP, EMPTY) end
				end
				BB.Disband(buddy, group)
			end
		end
	end
	local rx, rz = BB.RallyPoint(buddy)
	local rallyInBeacon = BB.InBeacon(rx, rz, 0)
	for unitID, u in pairs(buddy.army) do
		local health, maxHealth = GetUnitHealth(unitID)
		local x, _, z = GetUnitPosition(unitID)
		u.x, u.z = x, z
		local dry = GetUnitRulesParam(unitID, "outofammo") == 1
		if u.repairing then
			local yard = buddy.buildings[u.repairing]
			if not yard or (health >= maxHealth * A.repairDone and not dry) or frame - u.repairFrame > A.repairTime * 30 then
				u.repairing = nil
				u.noRepair = frame + 40 * 30
				BB.Park(u, rx, rz, 0, 200)
			elseif Dist(x, z, yard.x, yard.z) > cfg.buildings.yard.radius - 10 and (Spring.GetUnitCommandCount(unitID) or 0) == 0 then
				BB.Park(u, yard.x, yard.z, YARD_NEAR, YARD_FAR)
			end
		elseif (dry or health < maxHealth * (u.group and A.repairAt or A.repairIdle)) and BB.SendToYard(buddy, u) then
			-- on its way
		elseif not u.group and (Dist(x, z, rx, rz) > 600 or (not rallyInBeacon and BB.InBeacon(x, z, 0))) and (Spring.GetUnitCommandCount(unitID) or 0) == 0 then
			BB.Park(u, rx, rz, 0, 260)
		end
	end
	BB.PlanMissions(buddy)
	for i = #buddy.groups, 1, -1 do
		local group = buddy.groups[i]
		if not group.over then BB.GroupTick(buddy, group) end
		if group.over then table.remove(buddy.groups, i) end
	end
end

--------------------------------------------------------------------------------
-- Start, defeat and the clock
--------------------------------------------------------------------------------

-- a free place for the first HQ just outside the beacon's circle, away from the middle of the map
function BB.FirstSite(buddy, beaconID)
	local info = beacons[beaconID]
	local radius = BB.BeaconRadius(beaconID, info)
	-- the first base on the side away from the middle of the map, later ones on the side towards home
	local away = buddy.x and buddy.count.hq > 0 and math.atan2(buddy.x - info.x, buddy.z - info.z)
		or math.atan2(info.x - MAP_X / 2, info.z - MAP_Z / 2)
	for _, strict in ipairs({true, false}) do
		for r = radius + halfSize.hq + cfg.layout.beaconGap + 10, radius + 1100, 60 do
			for i = 0, 23 do
				local angle = away + (i % 2 == 0 and 1 or -1) * ceil(i / 2) * math.pi / 12
				local x = floor((info.x + math.sin(angle) * r) / SQUARE + 0.5) * SQUARE
				local z = floor((info.z + math.cos(angle) * r) / SQUARE + 0.5) * SQUARE
				if BB.SpaceFree("hq", x, z, 0) and BB.GroundFree("hq", x, z, 0)
					and (not strict or BB.Reaches("tank", x, z, info.x, info.z)) then
					return x, z
				end
			end
		end
	end
end

-- is there a texture of this vehicle in its nation's paint? cus_gl4.lua looks in the same places
function BB.Painted(name, faction)
	local data = VFS.LoadFile(UnitDefNames[name].modelpath, VFS.ZIP)
	if not data or #data < 48 then return false end
	local b1, b2, b3, b4 = data:byte(45, 48) -- where the .s3o keeps the name of its first texture
	local texture = data:match("^%Z+", b1 + b2 * 256 + b3 * 65536 + b4 * 16777216 + 1)
	if not texture then return false end
	local stem = texture:gsub("%.[dD][dD][sS]$", ""):gsub("_Team$", "")
	local base = stem:match("^(.+)_%u%u$")
	return VFS.FileExists("unittextures/texmods/" .. faction .. "/" .. stem .. "_" .. faction .. ".dds", VFS.ZIP)
		or (base ~= nil and VFS.FileExists("unittextures/" .. base .. "_" .. faction .. ".dds", VFS.ZIP))
end

function BB.LoadPools(side)
	local cp = UnitDefs[cfg.buildings.factory.id].customParams
	local ground = table.unserialize(cp.groundvehicles)[side]
	local allTerrain = table.unserialize(cp.allterrainvehicles)[side]
	-- only vehicles in the nation's paint: one without it shows up in plain team colour. A nation that has
	-- none at all (the Clans, so far) keeps everything
	local painted, any = {}, false
	for _, levels in ipairs({ground, allTerrain}) do
		for _, classes in ipairs(levels) do
			for _, weights in pairs(classes) do
				for _, names in pairs(weights) do
					for _, name in ipairs(names) do
						if painted[name] == nil then painted[name] = BB.Painted(name, side:upper()) end
						any = any or painted[name]
					end
				end
			end
		end
	end
	if any then
		for _, levels in ipairs({ground, allTerrain}) do
			for _, classes in ipairs(levels) do
				for _, weights in pairs(classes) do
					for weight, names in pairs(weights) do
						local keep = {}
						for _, name in ipairs(names) do
							if painted[name] then keep[#keep + 1] = name end
						end
						weights[weight] = keep
					end
				end
			end
		end
	end
	return {ground = ground, allTerrain = allTerrain}
end

-- points the base at the nearest enemy start
function BB.FindFront(buddy)
	local best, bestDist = {x = MAP_X / 2, z = MAP_Z / 2}, math.huge
	buddy.groundWar, buddy.airWar = false, true -- can tracks get to an enemy, or nothing but VTOLs?
	for teamID, pos in pairs(GG.teamStarts or EMPTY) do
		if teamID ~= buddy.team and IsEnemyTeam(buddy.ally, teamID) then
			local d = Dist(buddy.x, buddy.z, pos.x, pos.z)
			if d < bestDist then best, bestDist = pos, d end
			if BB.Reaches("tank", buddy.x, buddy.z, pos.x, pos.z) then buddy.groundWar, buddy.airWar = true, false end
			if BB.Reaches("hover", buddy.x, buddy.z, pos.x, pos.z) then buddy.airWar = false end
		end
	end
	buddy.enemyX, buddy.enemyZ = best.x, best.z
	buddy.frontX, buddy.frontZ = BB.Front(buddy, buddy.x, buddy.z)
end

function BB.Settle(buddy, beaconID)
	local x, z = BB.FirstSite(buddy, beaconID)
	if not x then
		Spring.Echo("[Militia] no room for an HQ near the beacon of team " .. buddy.team)
		return
	end
	buddy.x, buddy.z, buddy.distances, buddy.rally = x, z, nil, nil
	BB.FindFront(buddy)
	local facing = BB.Facings(buddy, "hq")[1].facing
	local unitID = Create(cfg.buildings.hq.unit, x, z, facing, buddy.team, Tilted(facing))
	if not unitID then return end
	local b = BB.AddBuilding(buddy, unitID, "hq", x, z, facing, 1)
	CallScript(unitID, "SetWorking", true)
	BB.SpawnExcavators(buddy, b, cfg.start.excavators)
	buddy.metal = max(buddy.metal, cfg.start.metal)
	buddy.cbills = max(buddy.cbills, cfg.start.cbills)
	buddy.lostFrame = nil
end

-- without bases: home is the team's Vehicle Pad nearest to where it started, or that start while there is none
function BB.FindHome(buddy)
	local start = GG.teamStarts[buddy.team]
	local home, x, z, bestDist = 0, start.x, start.z, nil
	for _, unitID in ipairs(Spring.GetTeamUnitsByDefs(buddy.team, PAD_ID)) do
		if Alive(unitID) and not Spring.GetUnitTransporter(unitID) then -- not on its way down any more
			local px, _, pz = GetUnitPosition(unitID)
			local d = Dist(px, pz, start.x, start.z)
			if not bestDist or d < bestDist then home, x, z, bestDist = unitID, px, pz, d end
		end
	end
	if home == buddy.home then return end
	buddy.home, buddy.x, buddy.z, buddy.distances, buddy.rally = home, x, z, nil, nil
	BB.FindFront(buddy)
end

function BB.NewBuddy(teamID)
	local side = GG.teamSide[teamID] or Spring.GetTeamRulesParam(teamID, "side")
	local buddy = {
		team = teamID, ally = select(6, Spring.GetTeamInfo(teamID)), side = side, pools = BASES and BB.LoadPools(side) or nil,
		metal = 0, cbills = 0, metalIncome = 0, refineRate = 0, storage = 800, power = 1, balance = 1,
		buildings = {}, planned = {}, excavators = {}, army = {}, groups = {}, blacklist = {}, noSite = {}, noTurret = {}, repelled = {}, scouted = {}, foundEmpty = {}, noBase = {},
		salvagers = {}, salvagerCount = 0, salvagersQueued = 0, salvagersWanted = 0, noSalvage = {},
		excavatorCount = 0, excavatorsQueued = 0, armyCount = 0, armyQueued = 0,
		startFrame = frame, nextScout = frame + 45 * 30, frontX = 0, frontZ = 1,
	}
	buddies[teamID] = buddy
	ARMY_CAP = min(ARMY_CAP, max(8, floor(cfg.armyTotal / max(1, GG.numActiveTeams or 1))))
	BB.Recount(buddy)
	return buddy
end

-- nothing left that could build: the militia sends a new HQ to one of the team's beacons
function BB.CheckLost(buddy)
	if not cfg.respawnDelay then return end
	if buddy.count.hq > 0 or buddy.ready.factory > 0 or buddy.excavatorCount > 0 then
		buddy.lostFrame = nil
		return
	end
	buddy.lostFrame = buddy.lostFrame or frame
	if frame - buddy.lostFrame < cfg.respawnDelay * 30 then return end
	for beaconID, info in pairs(beacons) do
		if Alive(beaconID) and GetUnitTeam(beaconID) == buddy.team and BB.EnemiesNear(buddy.ally, info.x, info.z, 1500) == 0 then
			buddy.lostFrame = frame -- try again later if there is no room
			BB.Settle(buddy, beaconID)
			return
		end
	end
end

function BB.Remove(buddy, unitID)
	local b = buddy.buildings[unitID]
	if guns[unitID] then -- half a turret is no use: the other half goes as well
		local base = guns[unitID]
		guns[unitID], base.gun = nil, nil
		DelayCall(function() if Alive(base.id) then Spring.DestroyUnit(base.id, false, true) end end, EMPTY, 1)
	elseif b then
		buddy.buildings[unitID] = nil
		if b.gun then
			local gunID = b.gun
			guns[gunID], b.gun = nil, nil
			DelayCall(function() if Alive(gunID) then Spring.DestroyUnit(gunID, false, true) end end, EMPTY, 1)
		elseif b.type == "hq" and b.x == buddy.x and b.z == buddy.z then -- home is gone: the next base takes over
			local nextHome = BB.Bases(buddy)[1]
			if nextHome then
				buddy.x, buddy.z, buddy.distances, buddy.rally = nextHome.x, nextHome.z, nil, nil
				BB.FindFront(buddy)
			end
		end
		if b.spot then
			b.spot.ownerID = nil
			BB.Blacklist(buddy, b.spot.x, b.spot.z, 75) -- let things calm down first
		end
		if b.product then BB.DropProduct(buddy, b.product) end
		if b.ring then GG.KillDecals(b.ring) end
		if b.worker and buddy.excavators[b.worker] then BB.EndJob(buddy, buddy.excavators[b.worker]) end
		BB.Recount(buddy)
	elseif buddy.excavators[unitID] then
		local e = buddy.excavators[unitID]
		if e.job then
			local x, z = BB.JobPlace(e.job)
			BB.Blacklist(buddy, x, z, 60)
			BB.EndJob(buddy, e, true)
		end
		buddy.excavators[unitID] = nil
		buddy.excavatorCount = buddy.excavatorCount - 1
	elseif buddy.salvagers[unitID] then
		local target = buddy.salvagers[unitID].target
		if target then buddy.noSalvage[target.id] = frame + cfg.salvager.retry * 30 end
		buddy.salvagers[unitID] = nil
		buddy.salvagerCount = buddy.salvagerCount - 1
	elseif buddy.army[unitID] then
		BB.LeaveGroup(buddy.army[unitID])
		buddy.army[unitID] = nil
		buddy.armyCount = buddy.armyCount - 1
	end
	if exiting[unitID] then
		BB.DropProduct(buddy, exiting[unitID].product)
		exiting[unitID] = nil
	end
	owned[unitID] = nil
end

-- Bot Buddy units that were not made by a Buddy: /give, and what a Vehicle Pad's dropship brings
function BB.Adopt(unitID, unitDefID, teamID)
	local buddy = buddies[teamID]
	if not buddy or not buddy.x or owned[unitID] or not Alive(unitID) or Spring.GetUnitTransporter(unitID) then return end
	if typeOf[unitDefID] then
		local x, _, z = GetUnitPosition(unitID)
		-- after /luarules reload a building still knows its level and how far it had got
		local progress = GetUnitRulesParam(unitID, "bb_build") or 1
		local level = progress < 1 and 0 or max(1, GetUnitRulesParam(unitID, "bb_level") or 1)
		BB.AddBuilding(buddy, unitID, typeOf[unitDefID], x, z, Spring.GetUnitBuildFacing(unitID) or 0, level).progress = progress
	elseif unitDefID == EXCAVATOR_ID then
		BB.AddExcavator(buddy, unitID)
	elseif unitDefID == SALVAGER_ID then
		BB.AddSalvager(buddy, unitID)
	else
		BB.AddToArmy(buddy, unitID)
	end
end

-- called by unit_droneLauncher.lua when an APC has its squad back on board
GG.Wander = function(unitID)
	local buddy = owned[unitID]
	if buddy and buddy.army[unitID] and Alive(unitID) then
		SetUnitRulesParam(unitID, "deployed", 0)
		buddy.army[unitID].orderFrame = nil
	end
end
GG.BotBuddies = buddies
-- for outpost_vehiclePad.lua: what a side can field, and whether a team has all the vehicles it may have
GG.MilitiaVehicles = BB.LoadPools
GG.MilitiaFull = function(teamID)
	return buddies[teamID] ~= nil and buddies[teamID].armyCount >= ARMY_CAP
end

function gadget:UnitCreated(unitID, unitDefID, teamID)
	if unitDefID == BEACON_ID then
		local x, _, z = GetUnitPosition(unitID)
		beacons[unitID] = {x = x, z = z, radius = 460}
		if not BASES then spots[#spots + 1] = beacons[unitID] end -- without metal spots scouts go to the beacons
		if teamID ~= GAIA_TEAM_ID and not buddies[teamID] and GG.teamStarts and GG.teamStarts[teamID] then
			-- a little later: by then every beacon and outpost slot is there
			BB.NewBuddy(teamID).settleAt = {frame = frame + 45, beaconID = unitID}
		end
	elseif unitDefID == BEACON_POINT_ID then
		local x, _, z = GetUnitPosition(unitID)
		slots[unitID] = {x = x, z = z}
	elseif not creating and ((BASES and (typeOf[unitDefID] or unitDefID == EXCAVATOR_ID or unitDefID == SALVAGER_ID)) or (combatDefs[unitDefID] and combatDefs[unitDefID].move)) then
		DelayCall(BB.Adopt, {unitID, unitDefID, teamID}, 1)
	end
	BB.AddStructure(unitID, unitDefID)
end

function BB.AddStructure(unitID, unitDefID)
	local ud = UnitDefs[unitDefID]
	local cp = ud.customParams
	if BASES and (cp.baseclass == "outpost" or cp.baseclass == "turret") and not cp.mounted then
		structures[unitID] = {id = unitID, half = ud.xsize * 4, friendly = true}
	end
end

-- off the Vehicle Pad's dropship and under command from now on
function gadget:UnitUnloaded(unitID, unitDefID, teamID)
	if not BASES and combatDefs[unitDefID] and combatDefs[unitDefID].move then
		DelayCall(BB.Adopt, {unitID, unitDefID, teamID}, 1)
	end
end

function gadget:UnitDestroyed(unitID, unitDefID, teamID)
	beacons[unitID] = nil
	slots[unitID] = nil
	structures[unitID] = nil
	if typeOf[unitDefID] then
		for _, seen in pairs(seenBuildings) do seen[unitID] = nil end
	end
	if owned[unitID] then BB.Remove(owned[unitID], unitID) end
	if unselectable[unitID] then SendToUnsynced("MILITIA_UNIT", unitID, false) end
	unselectable[unitID] = nil
end

function gadget:UnitEnteredLos(unitID, unitTeam, allyTeam, unitDefID)
	unitDefID = unitDefID or GetUnitDefID(unitID)
	local ud = UnitDefs[unitDefID]
	if ud.canFly and #ud.weapons > 0 and not ud.customParams.dropship and IsEnemyTeam(allyTeam, GetUnitTeam(unitID)) then
		for _, buddy in pairs(buddies) do -- aircraft about: more anti-air turrets from now on
			if buddy.ally == allyTeam then buddy.enemyAir = true end
		end
	end
	if typeOf[unitDefID] and IsEnemyTeam(allyTeam, GetUnitTeam(unitID)) then
		local x, _, z = GetUnitPosition(unitID)
		seenBuildings[allyTeam] = seenBuildings[allyTeam] or {}
		seenBuildings[allyTeam][unitID] = {x = x, z = z, type = typeOf[unitDefID]}
	end
end

function gadget:UnitDamaged(unitID, unitDefID, teamID, damage, paralyzer, weaponDefID, projectileID, attackerID, attackerDefID, attackerTeam)
	local buddy = owned[unitID]
	local base = buddy and buddy.buildings[unitID]
	if base and base.gun and Alive(base.gun) then -- only the gun has a health bar: it shows the worse half of the turret
		local health, maxHealth = GetUnitHealth(unitID)
		local gunHealth, gunMax = GetUnitHealth(base.gun)
		if health > 0 and gunHealth / gunMax > health / maxHealth then Spring.SetUnitHealth(base.gun, gunMax * health / maxHealth) end
	end
	local structure = structures[unitID]
	if structure and attackerTeam and attackerTeam ~= teamID and not Spring.AreTeamsAllied(attackerTeam, teamID) then structure.hitFrame = frame end
	if not buddy or not attackerTeam or not IsEnemyTeam(buddy.ally, attackerTeam) then return end
	local b, e = buddy.buildings[unitID] or guns[unitID], buddy.excavators[unitID] or buddy.salvagers[unitID]
	if b then
		b.hitFrame = frame
		if frame > (buddy.alarmFrame or 0) then
			buddy.alarmFrame = frame + 60
			DelayCall(function(_, x, z) BB.Defend(buddy, x, z) end, {false, b.x, b.z}, 1)
		end
	elseif e and not e.fleeUntil and not e.repairing and buddy.x then
		e.fleeUntil = frame + cfg.excavator.fleeTime * 30
		if e.target then buddy.noSalvage[e.target.id] = frame + cfg.salvager.retry * 30 end
		e.target, e.home = nil, nil -- a Salvager
		BB.EndJob(buddy, e, true)
		DelayCall(function()
			if Alive(unitID) and e.fleeUntil then Order(unitID, CMD.MOVE, {buddy.x + random(-150, 150), 0, buddy.z + random(-150, 150)}) end
		end, EMPTY, 1)
	end
end

-- nobody but this gadget commands a Bot Buddy's units
function gadget:AllowCommand(unitID, unitDefID, teamID, cmdID)
	if owned[unitID] then
		return ordering or cmdID == CMD_SUPPORT
	end
	return true
end

function gadget:AllowUnitTransfer(unitID, unitDefID, oldTeam, newTeam, capture)
	return not owned[unitID]
end

function gadget:TeamDied(teamID)
	local buddy = buddies[teamID]
	if not buddy then return end
	local units = {}
	for unitID, owner in pairs(owned) do
		if owner == buddy then units[#units + 1] = unitID end
	end
	buddies[teamID] = nil
	for _, unitID in ipairs(units) do
		if Alive(unitID) then DelayCall(Spring.DestroyUnit, {unitID, true}, random(1, 90)) end
	end
end

local WORK_FRAMES, SLOW_FRAMES, ARMY_FRAMES = 5, 15, 45

function gadget:GameFrame(n)
	frame = n
	for unitID, told in pairs(unselectable) do
		if not told then
			unselectable[unitID] = true
			SendToUnsynced("MILITIA_UNIT", unitID, true)
		end
	end
	local navReady = nav.done
	if not navReady then
		navReady = BB.NavStep()
		nav.done = navReady
	end
	for unitID, exit in pairs(exiting) do BB.DriveStep(unitID, exit) end
	for teamID, buddy in pairs(buddies) do
		if buddy.settleAt then
			if navReady and not BASES then
				buddy.settleAt, buddy.startFrame = nil, n
				BB.FindHome(buddy)
			elseif navReady and n >= buddy.settleAt.frame then
				if #spots == 0 then spots = BB.FindMetalSpots() end
				local beaconID = buddy.settleAt.beaconID
				buddy.settleAt, buddy.startFrame = nil, n
				if Alive(beaconID) then BB.Settle(buddy, beaconID) end
				break -- one a frame, this looks at a lot of ground
			end
		elseif not BASES then
			local tick = n + teamID * 7
			if tick % 30 == 0 then BB.FindHome(buddy) end
			if tick % ARMY_FRAMES == 0 and buddy.armyCount > 0 then BB.ArmyTick(buddy) end
		elseif buddy.x then
			local tick = n + teamID * 7
			if tick % WORK_FRAMES == 0 then
				for _, e in pairs(buddy.excavators) do BB.ExcavatorTick(buddy, e, WORK_FRAMES / 30) end
			end
			if tick % cfg.dust.every == 0 then
				for _, e in pairs(buddy.excavators) do
					if e.working and e.job and e.job.b and e.job.b.level == 0 then BB.Dust(e.job.b) end
				end
			end
			if tick % SLOW_FRAMES == 0 then
				local dt = SLOW_FRAMES / 30
				if tick % (SLOW_FRAMES * 10) == 0 then buddy.balance = BB.Balance(buddy) end
				BB.Income(buddy, dt)
				for _, s in pairs(buddy.salvagers) do BB.SalvagerTick(buddy, s) end
				for id, b in pairs(buddy.buildings) do
					if b.level > 0 then
						if b.type == "factory" then BB.FactoryTick(buddy, b, dt)
						elseif b.type == "yard" then BB.YardTick(buddy, b, dt)
						elseif b.type == "hq" then BB.HQTick(buddy, b, dt)
						elseif not b.running and b.type == "extractor" then
							b.running = true
							CallScript(id, "SetWorking", b.rich > 0)
						end
						if b.type == "hq" and not b.running then
							b.running = true
							CallScript(id, "SetWorking", true)
						end
					end
				end
			end
			if tick % 30 == 0 then
				BB.PublishStats(buddy)
				BB.CheckLost(buddy)
			end
			if tick % ARMY_FRAMES == 0 then BB.ArmyTick(buddy) end
		end
	end
end

-- /luarules reload: pick up what is already on the map
function gadget:Initialize()
	for _, unitID in ipairs(Spring.GetAllUnits()) do
		local unitDefID = GetUnitDefID(unitID)
		if unitDefID == BEACON_ID or unitDefID == BEACON_POINT_ID then
			gadget:UnitCreated(unitID, unitDefID, GetUnitTeam(unitID))
		else
			BB.AddStructure(unitID, unitDefID)
		end
	end
	if Spring.GetGameFrame() < 1 then return end
	frame = Spring.GetGameFrame()
	while not BB.NavStep() do end
	nav.done = true
	if BASES then spots = BB.FindMetalSpots() end
	for teamID, buddy in pairs(buddies) do
		if not BASES then
			buddy.settleAt = nil
			BB.FindHome(buddy)
		end
		for _, unitID in ipairs(Spring.GetTeamUnits(teamID)) do
			if typeOf[GetUnitDefID(unitID)] == "hq" then
				local x, _, z = GetUnitPosition(unitID)
				buddy.x, buddy.z, buddy.settleAt = x, z, nil
				buddy.metal, buddy.cbills = cfg.start.metal, cfg.start.cbills
				BB.FindFront(buddy)
			end
		end
		if buddy.x then
			for _, unitID in ipairs(Spring.GetTeamUnits(teamID)) do
				local unitDefID = GetUnitDefID(unitID)
				if (BASES and (typeOf[unitDefID] or unitDefID == EXCAVATOR_ID or unitDefID == SALVAGER_ID)) or (combatDefs[unitDefID] and combatDefs[unitDefID].move) then
					Spring.MoveCtrl.Disable(unitID)
					BB.Adopt(unitID, unitDefID, teamID)
				end
			end
		end
	end
end
