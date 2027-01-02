function gadget:GetInfo()
	return {
		name = "LUS - Helper",
		desc = "Parses UnitDef and Model data for LUS",
		author = "FLOZi (C. Lawrence)",
		date = "20/02/2011", -- 25 today ;_;
		license = "GNU GPL v2",
		layer = 2, -- must be after flagManager
		enabled = true
	}
end

if (gadgetHandler:IsSyncedCode()) then
--SYNCED

-- Localisations
local modOptions = Spring.GetModOptions()
local wreckPoses -- Gamedata/wreckposes.lua, loaded on first use
-- Synced Read
local GetUnitPieceInfo 		= Spring.GetUnitPieceInfo
local GetUnitPieceMap		= Spring.GetUnitPieceMap

-- Variables
GG.lusHelper = {}

-- functions for determining weapon placement
local function GetArmMasterWeapon(input)
	local lowestID = 32
	for weaponID, valid in pairs(input) do
		if valid then
			if weaponID < lowestID then lowestID = weaponID end
		end
	end
	return lowestID
end

local function IsPieceAncestor(unitID, pieceName, ancestor, strict)
	local pieceMap = GetUnitPieceMap(unitID)
	local parent = GetUnitPieceInfo(unitID, pieceMap[pieceName]).parent
	if (strict and parent == ancestor) or (not strict and parent:find(ancestor)) then 
		return true, parent
	elseif parent == "[null]" then
		return false, parent
	else
		return IsPieceAncestor(unitID, parent, ancestor, strict)
	end
end

local function FindPieceProgenitor(unitID, pieceName, extra)
	-- order matters here, we want to return turret even if that turret is then attached to body
	local progenitors = {"lwing", "rwing", "rotory", "turret", "emitter", "trackr", "trackl", "body"}
	if extra then
		table.insert(progenitors, 1, extra) -- put any extra pieces at the start (highest priority)
	end
	for _, progenitor in ipairs(progenitors) do
		if pieceName:find(progenitor) then return pieceName end -- return the piece
		local found, parent = IsPieceAncestor(unitID, pieceName, progenitor, false)
		if found then return parent end 
	end
	return nil
end

-- boxes round the pieces of a mech's hull, in model space: what the arms of the Mech Bay reach for
-- (scripts/Anims/Outposts/Outpost_MechBay.lua reads info.hullBoxes)
local function GetHullBoxes(pieceMap, pieceInfos, limbTrees)
	local boxes = {}
	for name, num in pairs(pieceMap) do
		local inf = pieceInfos[name]
		local lo, hi = inf.min, inf.max
		if lo and hi and not inf.isEmpty then
			local sx, sy, sz = hi[1] - lo[1], hi[2] - lo[2], hi[3] - lo[3]
			-- leave out antennas and other bits
			local thin = (sx < 1.5 and 1 or 0) + (sy < 1.5 and 1 or 0) + (sz < 1.5 and 1 or 0)
			if sx >= 0 and sy >= 0 and sz >= 0 and thin < 2 and math.max(sx, sy, sz) >= 3 then
				local x, y, z, guard = 0, 0, 0, 0
				while inf and guard < 32 do
					local o = inf.offset or {0, 0, 0}
					x, y, z = x + (o[1] or 0), y + (o[2] or 0), z + (o[3] or 0)
					local parent = inf.parent
					if not parent or parent == "" or parent == inf.name then break end
					inf = pieceInfos[parent]
					guard = guard + 1
				end
				local limb
				for limbName, tree in pairs(limbTrees) do
					if tree[num] then limb = limbName end
				end
				boxes[#boxes + 1] = {x1 = x + lo[1], y1 = y + lo[2], z1 = z + lo[3], x2 = x + hi[1], y2 = y + hi[2], z2 = z + hi[3], limb = limb, num = num}
			end
		end
	end
	table.sort(boxes, function(a, b) return a.num < b.num end) -- same order for every player
	return boxes[1] and boxes or nil
end

-- mech leg analysis for the walk animation (scripts/Anims/MechGait.lua reads info.gait)
-- pieceInfos[pieceName] = GetUnitPieceInfo result, gathered in UnitCreated's piece loop
local function GetMechLegs(unitID, pieceMap, pieceInfos)
	-- model-space rest position (sum of offsets up the parent chain)
	local function RestPos(name)
		local x, y, z, guard = 0, 0, 0, 0
		local inf = pieceInfos[name]
		if inf and not inf.offset and Spring.GetUnitPiecePosition then -- older engines: read the posed position (still at rest)
			return Spring.GetUnitPiecePosition(unitID, pieceMap[name])
		end
		while inf and guard < 32 do
			local o = inf.offset or {0, 0, 0}
			x, y, z = x + (o[1] or 0), y + (o[2] or 0), z + (o[3] or 0)
			local parent = inf.parent
			if not parent or parent == "" or parent == inf.name then break end
			inf = pieceInfos[parent]
			guard = guard + 1
		end
		return x, y, z
	end
	local function Children(name)
		local inf = pieceInfos[name]
		return (inf and inf.children) or {}
	end
	local function FindDescendant(name, pattern, depth)
		depth = depth or 0
		if depth > 4 then return nil end
		for _, c in ipairs(Children(name)) do
			if c:lower():find(pattern) then return c end
		end
		for _, c in ipairs(Children(name)) do
			local found = FindDescendant(c, pattern, depth + 1)
			if found then return found end
		end
		return nil
	end
	-- the foot's outline seen from above, in model space, for the footprints: centre x/z, length, width
	local function FootBox(names)
		local x1, x2, z1, z2 = math.huge, -math.huge, math.huge, -math.huge
		local function Add(name)
			local inf = pieceInfos[name]
			if not (inf and inf.offset and inf.min and inf.max) then return end
			if not inf.isEmpty then
				local x, _, z = RestPos(name)
				x1, x2 = math.min(x1, x + inf.min[1]), math.max(x2, x + inf.max[1])
				z1, z2 = math.min(z1, z + inf.min[3]), math.max(z2, z + inf.max[3])
			end
			for _, c in ipairs(Children(name)) do Add(c) end
		end
		for _, name in ipairs(names) do Add(name) end
		if x2 <= x1 or z2 <= z1 then return nil end
		return {x = (x1 + x2) / 2, z = (z1 + z2) / 2, length = z2 - z1, width = x2 - x1}
	end
	local function BuildLeg(side)
		local upperName = side .. "upperleg"
		if not pieceMap[upperName] then return nil end
		local lowerName = FindDescendant(upperName, "lowerleg")
		if not lowerName then return nil end
		local leg = {side = side, upper = pieceMap[upperName], lower = pieceMap[lowerName], footExtras = {}, frontToes = {}, backToes = {}}
		local footName
		for _, c in ipairs(Children(lowerName)) do
			if c:lower():find("foot") then footName = c break end
		end
		if not footName then -- no foot piece: the first toe-like child is the end of the leg (e.g. Strider)
			for _, c in ipairs(Children(lowerName)) do
				if c:lower():find("toe") then footName = c break end
			end
		end
		if not footName then return nil end
		leg.foot = pieceMap[footName]
		local footPieces = {footName}
		for _, c in ipairs(Children(lowerName)) do -- other toes hanging off the shin (e.g. Enfield) stay level too
			local lc = c:lower()
			if c ~= footName and (lc:find("toe") or lc:find("foot")) then
				leg.footExtras[#leg.footExtras + 1] = pieceMap[c]
				footPieces[#footPieces + 1] = c
			end
		end
		leg.footBox = FootBox(footPieces)
		local hx, hy, hz = RestPos(upperName)
		local _, ky, kz = RestPos(lowerName)
		local fx, fy, fz = RestPos(footName)
		for _, c in ipairs(Children(footName)) do
			if c:lower():find("toe") then
				local _, _, tz = RestPos(c)
				if tz > fz + 0.3 then leg.frontToes[#leg.frontToes + 1] = pieceMap[c]
				elseif tz < fz - 0.3 then leg.backToes[#leg.backToes + 1] = pieceMap[c] end
			end
		end
		leg.hx, leg.hy, leg.hz = hx, hy, hz
		leg.ax, leg.ay, leg.az = fx, fy, fz
		leg.t0y, leg.t0z = ky - hy, kz - hz
		leg.s0y, leg.s0z = fy - ky, fz - kz
		leg.l1 = math.sqrt(leg.t0y ^ 2 + leg.t0z ^ 2)
		leg.l2 = math.sqrt(leg.s0y ^ 2 + leg.s0z ^ 2)
		leg.R = leg.l1 + leg.l2
		leg.dy0, leg.dz0 = fy - hy, fz - hz
		if leg.l1 < 0.5 or leg.l2 < 0.5 or leg.dy0 > -1 then return nil end
		-- knee side: perpendicular distance of the knee from the hip-ankle line; near-straight legs count as normal
		local d0 = math.sqrt(leg.dy0 ^ 2 + leg.dz0 ^ 2)
		local perp = (leg.dy0 * leg.t0z - leg.dz0 * leg.t0y) / d0
		leg.reverse = perp > 0.13 * leg.R -- straight-ish legs (Fafnir, Longbow, Urbanmech) bend like knees
		return leg
	end
	if not pieceMap.pelvis then return nil end
	local left, right = BuildLeg("l"), BuildLeg("r")
	if not (left and right) then return nil end
	local _, py, pz = RestPos("pelvis")
	return {pelvis = pieceMap.pelvis, torso = pieceMap.torso, pelvisY = py, pelvisZ = pz, legs = {left, right}}
end

-- Battle Armor leg analysis for the hop animation (scripts/Anims/BattleArmor.lua reads info.ba)
-- BA legs end at the shin (no foot piece): the shin reaches from the knee to the ground (model y = 0)
local function GetBALegs(unitID, pieceMap, pieceInfos)
	local function RestPos(name)
		local x, y, z, guard = 0, 0, 0, 0
		local inf = pieceInfos[name]
		while inf and guard < 32 do
			local o = inf.offset or {0, 0, 0}
			x, y, z = x + (o[1] or 0), y + (o[2] or 0), z + (o[3] or 0)
			local parent = inf.parent
			if not parent or parent == "" or parent == inf.name then break end
			inf = pieceInfos[parent]
			guard = guard + 1
		end
		return x, y, z
	end
	local function Child(name, pattern)
		local inf = pieceInfos[name]
		for _, c in ipairs((inf and inf.children) or {}) do
			if c:lower():find(pattern) then return c end
		end
	end
	if not (pieceMap.pelvis and pieceMap.lupperleg and pieceMap.rupperleg) then return nil end
	local ba = {pelvis = "pelvis", torso = pieceMap.torso and "torso", jets = {}}
	for _, side in ipairs({"l", "r"}) do
		local upper = side .. "upperleg"
		local lower = Child(upper, "lowerleg")
		if not lower then return nil end
		local _, hy, hz = RestPos(upper)
		local _, ky, kz = RestPos(lower)
		ba[side .. "upper"], ba[side .. "lower"] = upper, lower
		ba.thigh = math.max(ba.thigh or 0, math.sqrt((ky - hy) ^ 2 + (kz - hz) ^ 2))
		ba.shin = math.max(ba.shin or 0, ky)
		ba.hipY = math.max(ba.hipY or 0, hy)
	end
	for name in pairs(pieceMap) do
		if name:find("^jet%d") then ba.jets[#ba.jets + 1] = name end
	end
	table.sort(ba.jets)
	for _, arm in ipairs({"lupperarm", "rupperarm"}) do
		if pieceMap[arm] then ba[arm] = arm end
	end
	if ba.thigh < 0.3 or ba.shin < 0.3 then return nil end
	return ba
end

function gadget:UnitCreated(unitID, unitDefID, teamID, builderID)
	local info = GG.lusHelper[unitDefID]
	local ud = UnitDefs[unitDefID]
	local cp = ud.customParams
	info.builderID = builderID
	if info.firstTime == nil then
		info.firstTime = true -- only do this step once
		-- Parse Model Data
		local pieceMap = GetUnitPieceMap(unitID)
		local progenitorMap = {} -- pieceName => progenitor
		local weaponProgenitors = {} -- weaponProgenitors[weaponID] = pieceName
		
		-- mech, vehicle or dropship
		local launcherIDs = {}
		local numLaunchers = 0
		local barrelIDs = {}
		
		-- vehicle or dropship
		local turretIDs = {} -- weapon housed in turret_<weaponnum>
		local mantletIDs = {}
		
		-- vehicle only
		local mainTurretIDs = {} -- weapons housed in main turret
		local turretOnTurretIDs = {} -- turrets on top of main turret, FU Behemoth!
		local turretOnTurretSides = {}
		local numWheels = 0
		-- vtol vehicle only
		local numRotors = {x = 0, y = 0, z = 0}
		
		-- mech only
		local leftArmIDs = {}
		local rightArmIDs = {}
		local numJets = 0
		local pieceInfos = {} -- pieceName => GetUnitPieceInfo, for the leg analysis
		
		-- HTurret only
		local missileIDs = {} -- visible missile models i.e. Arrow / ADA
		local numMissiles = 0
		local launcherDoorIDs = {} -- missile launcher doors
		
		-- dropship only
		local numVExhausts = 0
		local numVExhaustLarges = 0
		local numHExhausts = 0
		local numHExhaustLarges = 0
		local numGears = 0
		local numDusts = 0
		local numBooms = 0
		local numCargoPieces = 0
		local trackEmitterIDs = {}
		
		for pieceName, pieceNum in pairs(pieceMap) do
			local pieceInfo = GetUnitPieceInfo(unitID, pieceNum)
			pieceInfos[pieceName] = pieceInfo
			local parent = pieceInfo["parent"]
			local weapNumPos = pieceName:find("_") or 0
			local weapNumEndPos = pieceName:find("_", weapNumPos+1) or 0
			local weaponNum = tonumber(pieceName:sub(weapNumPos+1,weapNumEndPos-1))
			progenitorMap[pieceName] = FindPieceProgenitor(unitID, pieceName, cp.wheels and "wheel")
			if weaponNum and not weaponProgenitors[weaponNum] then
				weaponProgenitors[weaponNum] = progenitorMap[pieceName]
				--Spring.Echo(UnitDefs[unitDefID].name, "weapon num:", weaponNum, "progenitor:", weaponProgenitors[weaponNum])
			end
			-- Find launcher pieces
			if pieceName:find("launcher_") then
				launcherIDs[weaponNum] = true
				numLaunchers = numLaunchers + 1
			elseif pieceName:find("launcherdoor_") then
				launcherDoorIDs[weaponNum] = true
			elseif pieceName:find("missile_%d") then
				missileIDs[weaponNum] = true
				numMissiles = numMissiles + 1
			-- Find turret pieces (numbered ones only, the militia turret base has a "turret_attach")
			elseif weaponNum and pieceName:find("turret_") then
				turretIDs[weaponNum] = true
				turretOnTurretIDs[weaponNum] = IsPieceAncestor(unitID, pieceName, "turret", true) -- strict check
				if turretOnTurretIDs[weaponNum] then
					turretOnTurretSides[weaponNum] = (Spring.GetUnitPieceInfo(unitID, pieceNum)["offset"][1] > 0) and -1 or 1
				end
			-- Find mantlet pieces
			elseif pieceName:find("mantlet_") then
				mantletIDs[weaponNum] = true
			-- Find track emitter pieces
			elseif pieceName:find("emitter_") then
				trackEmitterIDs[weaponNum] = true
			-- Find barrel pieces
			elseif pieceName:find("barrel_") then
				barrelIDs[weaponNum] = true
				leftArmIDs[weaponNum] = leftArmIDs[weaponNum] or IsPieceAncestor(unitID, pieceName, "lupperarm")
				rightArmIDs[weaponNum] = rightArmIDs[weaponNum] or IsPieceAncestor(unitID, pieceName, "rupperarm")
			-- assign flare weaponIDs to left or right arms
			elseif pieceName:find("flare_") then
				leftArmIDs[weaponNum] = leftArmIDs[weaponNum] or IsPieceAncestor(unitID, pieceName, "lupperarm")
				rightArmIDs[weaponNum] = rightArmIDs[weaponNum] or IsPieceAncestor(unitID, pieceName, "rupperarm")
				mainTurretIDs[weaponNum] = weaponProgenitors[weaponNum] == "turret"
			-- assign launchpoint weaponIDs to left or right arms
			elseif pieceName:find("launchpoint_") then
				leftArmIDs[weaponNum] = leftArmIDs[weaponNum] or IsPieceAncestor(unitID, pieceName, "lupperarm")
				rightArmIDs[weaponNum] = rightArmIDs[weaponNum] or IsPieceAncestor(unitID, pieceName, "rupperarm")
				mainTurretIDs[weaponNum] = weaponProgenitors[weaponNum] == "turret"
			-- Find the number of wheels
			elseif pieceName:find("wheel") then
				numWheels = numWheels + 1
			-- Find the number of rotors
			elseif pieceName:find("rotor") then
				if pieceName:find("x") then
					numRotors.x = numRotors.x + 1
				elseif pieceName:find("y") then
					numRotors.y = numRotors.y + 1
				elseif pieceName:find("z") then
					numRotors.z = numRotors.z + 1
				end
			-- Find the number of jumpjets (jet1, jet2... only, the Avatar also has "ljumpjet" housings)
			elseif pieceName:find("^jet%d") then
				numJets = numJets + 1
			-- Find the number of large vertical exhausts
			elseif pieceName:find("vexhaustlarge") then
				numVExhaustLarges = numVExhaustLarges + 1
			-- Find the number of vertical exhausts
			elseif pieceName:find("vexhaust") then
				numVExhausts = numVExhausts + 1
			-- Find the number of large horizontal exhausts
			elseif pieceName:find("hexhaustlarge") then
				numHExhaustLarges = numHExhaustLarges + 1
			-- Find the number of horizontal exhausts
			elseif pieceName:find("hexhaust") then
				numHExhausts = numHExhausts + 1
			-- Find the number of dust emitters
			elseif pieceName:find("dust") then
				numDusts = numDusts + 1
			-- Find the number of landing gears
			elseif pieceName:match("gear%d+.-") then
				numGears = math.max(numGears, pieceName:match("%d+")) -- just pick the highest number we find, because there's all manner of gear parts
			-- Find the number of booms
			elseif pieceName:find("boom") then
				numBooms = numBooms + 1
			-- Find the number of Cargo attachments
			elseif pieceName:find("cargopiece") then
				numCargoPieces = numCargoPieces + 1
			end
		end
		
		if cp.baseclass == "mech" then
			info.rightArmMasterID = GetArmMasterWeapon(rightArmIDs)
			info.leftArmMasterID = GetArmMasterWeapon(leftArmIDs)
			info.rightArmIDs = rightArmIDs
			info.leftArmIDs = leftArmIDs
			info.gait = GetMechLegs(unitID, pieceMap, pieceInfos) -- walk animation leg chains, see MechGait.lua
			-- pieces each lost limb takes with it (arms from the shoulder, legs from the knee), for wrecks
			-- (scripts/Mech.lua Killed): limbTrees[limb] = {[pieceIndex] = pieceName}
			local function Tree(name, out)
				if not (name and pieceMap[name]) or out[pieceMap[name]] then return out end
				out[pieceMap[name]] = name
				local inf = pieceInfos[name]
				for _, child in ipairs((inf and inf.children) or {}) do Tree(child, out) end
				return out
			end
			local function NameOf(p)
				for name, num in pairs(pieceMap) do if num == p then return name end end
			end
			local g = info.gait
			info.limbTrees = {
				left_arm = Tree("lupperarm", {}),
				right_arm = Tree("rupperarm", {}),
				left_leg = Tree(g and g.legs[1] and NameOf(g.legs[1].lower) or "llowerleg", {}),
				right_leg = Tree(g and g.legs[2] and NameOf(g.legs[2].lower) or "rlowerleg", {}),
			}
			info.hullBoxes = GetHullBoxes(pieceMap, pieceInfos, info.limbTrees)
			-- every piece's descendants (not itself), for the death fall (scripts/Anims/MechWreckPose.lua)
			info.pieceDescendants = {}
			for name, num in pairs(pieceMap) do
				local list = {}
				for p in pairs(Tree(name, {})) do
					if p ~= num then list[#list + 1] = p end
				end
				table.sort(list)
				info.pieceDescendants[num] = list
			end
			-- each piece's parent piece (nil for the root)
			info.pieceParent = {}
			for name, num in pairs(pieceMap) do
				local inf = pieceInfos[name]
				local parent = inf and inf.parent and pieceMap[inf.parent]
				if parent and parent ~= num then info.pieceParent[num] = parent end
			end
			-- the pose of the hand-made wreck model, if it matches this model (Gamedata/wreckposes.lua,
			-- picked in unitdefs_post.lua): the death fall ends in it (scripts/Anims/MechWreckPose.lua)
			if cp.wreckpose then
				wreckPoses = wreckPoses or VFS.Include("gamedata/wreckposes.lua") or {}
				local src = wreckPoses[cp.wreckpose]
				if src then
					local pcs = {}
					for name, e in pairs(src.pieces) do
						local num = pieceMap[name] or pieceMap[name:lower()]
						if num then pcs[num] = e end
					end
					info.wreckPose = {corpse = src.corpse, fall = src.fall, alias = src.alias or {}, pieces = pcs}
				end
			end
		elseif cp.baseclass == "infantry" then -- Battle Armor: scripts/Infantry.lua + scripts/Anims/BattleArmor.lua
			info.arms = (pieceMap.lupperarm and pieceMap.rupperarm) and true or nil
			info.rightArmMasterID = GetArmMasterWeapon(rightArmIDs)
			info.leftArmMasterID = GetArmMasterWeapon(leftArmIDs)
			info.rightArmIDs = rightArmIDs
			info.leftArmIDs = leftArmIDs
			info.ba = GetBALegs(unitID, pieceMap, pieceInfos)
		end
			info.cockpit = pieceMap["cockpit"]
		--elseif cp.dropship then
			info.trackEmitterIDs = trackEmitterIDs
			info.numHExhausts = numHExhausts
			info.numHExhaustLarges = numHExhaustLarges
			info.numVExhausts = numVExhausts
			info.numVExhaustLarges = numVExhaustLarges
			info.numGears = numGears
			info.numDusts = numDusts
			info.numBooms = numBooms
			info.numCargoPieces = numCargoPieces
		--end

		info.progenitorMap = progenitorMap
		info.weaponProgenitors = weaponProgenitors
		info.launcherIDs = launcherIDs
		info.launcherDoorIDs = launcherDoorIDs
		info.missileIDs = missileIDs
		if numMissiles > 0 then
			info.numMissiles = numMissiles
			for weaponID in pairs(launcherIDs) do
				-- overwrite weapon burstLength if we have visible missile pieces
				info.burstLengths[weaponID] = numMissiles / numLaunchers -- can't use #launchers as will give highest weaponID, not size
			end
		end
		info.turretIDs = turretIDs
		info.mainTurretIDs = mainTurretIDs
		info.turretOnTurretIDs = turretOnTurretIDs
		info.turretOnTurretSides = turretOnTurretSides
		info.mantletIDs = mantletIDs
		info.barrelIDs = barrelIDs
		info.numWheels = numWheels
		for i = 1, numWheels do -- now that we know how many wheels there are we can setup limbHPs
			info.limbHPs["wheel" .. i] = ud.health * 0.01
		end
		info.numRotors = numRotors
		info.jumpjets = numJets
	end
end

function gadget:GamePreload()
	-- Parse UnitDef Data
	for unitDefID, unitDef in pairs(UnitDefs) do
		local preload = unitDef.model.midx -- access model to force preloading
		local info = {}
		local cp = unitDef.customParams
		local weapons = unitDef.weapons
		
		-- Parse UnitDef Weapon Data
		local missileWeaponIDs = {}
		local jammableIDs = {}
		local amsIDs = {}
		local burstLengths = {}
		local firingHeats = {}		
		local reloadTimes = {}
		local ammoTypes = {}
		local ammoTypeWeapCounts = {}
		local minRanges = {}
		local spinSpeeds = {}
		local spinUpTimes = {}
		local flareOnShots = {}
		local minpitchs = {}
		for i = 1, #weapons do
			local weaponInfo = weapons[i]
			local weaponDef = WeaponDefs[weaponInfo.weaponDef]
			reloadTimes[i] = weaponDef.reload
			burstLengths[i] = weaponDef.salvoSize
			firingHeats[i] = (weaponDef.customParams.heatgenerated or 0) * 0.5
			ammoTypes[i] = weaponDef.customParams.ammotype -- intentionally nil otherwise
			if ammoTypes[i] then
				ammoTypeWeapCounts[ammoTypes[i]] = (ammoTypeWeapCounts[ammoTypes[i]] or 0) + 1
			end
			minRanges[i] = tonumber(weaponDef.customParams.minrange) -- intentionally nil otherwise
			spinSpeeds[i] = weaponDef.customParams.spinspeed and math.rad(weaponDef.customParams.spinspeed)
			spinUpTimes[i] = tonumber(weaponDef.customParams.spinuptime) -- ms, intentionally nil otherwise
			if weaponDef.type == "MissileLauncher" and weaponDef.name ~= "narc" then --burstLengths[i] > 1 then
				missileWeaponIDs[i] = true
			end
			if weaponDef.interceptor > 0 then
				amsIDs[i] = true
			end
			jammableIDs[i] = string.tobool(weaponDef.customParams.jammable)
			flareOnShots[i] = string.tobool(weaponDef.customParams.flareonshot)
		end
		-- WeaponDef Level Info
		info.missileWeaponIDs = missileWeaponIDs
		info.flareOnShots = flareOnShots
		info.reloadTimes = reloadTimes
		info.burstLengths = burstLengths
		info.firingHeats = firingHeats
		info.ammoTypes = ammoTypes
		info.ammoTypeWeapCounts = ammoTypeWeapCounts
		info.minRanges = minRanges
		info.spinSpeeds = spinSpeeds
		info.spinUpTimes = spinUpTimes
		info.jammableIDs = jammableIDs
		info.amsIDs = amsIDs
		
		-- UnitDef Level Info
		-- General
		info.hasEcm = string.tobool(cp.hasecm)
		info.numWeapons = #weapons - (cp.sectorangle and 1 or 0)
		info.maxAmmo = table.unserialize(cp.maxammo)
		info.minpitches = table.unserialize(cp.minpitches)
		-- Temperatures
		local MapTemps = GG.MapTemperatures
		if MapTemps then -- purely for dumb loading bug
			local mapAmbientTempMult = 0.9 ^ (MapTemps.ambient / 20)
			local waterSign = MapTemps.ambient - MapTemps.water < 0 and -1 or 1
			local mapWaterTempMult = waterSign * 0.9 ^ (waterSign * MapTemps.water / 10)
			info.heatLimit = (tonumber(cp.heatlimit) or 50) * (modOptions.heatlimit or 1)
			info.coolRate = info.heatLimit / 25 * mapAmbientTempMult * (modOptions.coolrate or 1)
			info.waterCoolRate = mapWaterTempMult
		end
		-- Mechs
		--info.jumpjets = GG.jumpDefs[unitDefID] ~= nil
		info.torsoTurnSpeed = math.rad(tonumber(cp.torsoturnspeed) or 100) --* (modOptions and tonumber(modOptions.torso) or 1)
		info.elevationSpeed = math.rad(tonumber(cp.elevationspeed) or math.deg(info.torsoTurnSpeed))
		-- Limb HPs
		info.limbHPs = {}
		if cp.baseclass == "mech" then
			info.limbHPs["left_leg"] = unitDef.health * 0.25
			info.limbHPs["right_leg"] = unitDef.health * 0.25
			info.limbHPs["left_arm"] = unitDef.health * 0.15
			info.limbHPs["right_arm"] = unitDef.health * 0.15
			-- coolant
			info.maxAmmo["coolant"] = 100
			info.ammoTypes[-1] = "coolant"
			info.burstLengths[-1] = 20	
		elseif cp.baseclass == "vehicle" then
			info.limbHPs["turret"] = unitDef.health * 1.0
			info.limbHPs["trackl"] = unitDef.health * 0.1
			info.limbHPs["trackr"] = unitDef.health * 0.1
		elseif cp.baseclass == "vtol" then
			info.limbHPs["rotory1"] = unitDef.health * 0.1 -- 0.01
			info.limbHPs["rotory2"] = unitDef.health * 0.1 -- 0.01
		elseif cp.baseclass == "aero" then
			info.limbHPs["lwing"] =	 unitDef.health * 0.5
			info.limbHPs["rwing"] = unitDef.health * 0.5
		end
		-- Vehicles
		info.hover = unitDef.moveDef.family == "hover"
		info.vtol = cp.baseclass == "vtol"
		info.aero = unitDef.canFly and not info.vtol
		--info.turrets = table.unserialize(cp.turrets)
		info.turretTurnSpeed = math.rad(tonumber(cp.turretturnspeed) or 75)
		info.turret2TurnSpeed = math.rad(tonumber(cp.turret2turnspeed) or 75)
		info.barrelRecoilSpeed = (tonumber(cp.barrelrecoilspeed) or 100)
		info.barrelRecoilDist = table.unserialize(cp.barrelrecoildist)
		info.chainFireDelays = table.unserialize(cp.chainfiredelays)
		info.wheelSpeed = math.rad(tonumber(cp.wheelspeed) or 100)
		info.hitchMaxY = tonumber(cp.hitchmaxy or 30)
		info.wheelAccel = math.rad(tonumber(cp.wheelaccel) or info.wheelSpeed * 2)
		info.tonnage = tonumber(cp.tonnage)
		-- And finally, stick it in GG for the script to access
		GG.lusHelper[unitDefID] = info
	end
end

function gadget:Initialize()
	gadget:GamePreload()
	for _,unitID in ipairs(Spring.GetAllUnits()) do
		local teamID = Spring.GetUnitTeam(unitID)
		local unitDefID = Spring.GetUnitDefID(unitID)
		gadget:UnitCreated(unitID, unitDefID, teamID)
	end
end

else
-- UNSYNCED
return false end