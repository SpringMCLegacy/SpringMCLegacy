-- Modified by zvero + ChatGPT
VFS.Include("LuaRules/Includes/utilities.lua", nil, VFS.ZIP)

local PROFILE_PATH 
local hoverMap
if Game then
	PROFILE_PATH = "maps/flagConfig/" .. Game.mapName .. "_profile.lua"
	if VFS.FileExists(PROFILE_PATH) then
		_, env = VFS.Include(PROFILE_PATH)
		hoverMap = env.hovers
	end
end

-- TEST (2026-12-19): smaller, flimsier aerofighters. Set to false to undo; the normal-size models are untouched.
-- When on, aerofighters use objects3d/aero/<model>_s66.s3o (66% size copies) and get half HP.
local AERO_SIZE_TEST = true
local AERO_TEST_HP_MULT = 0.5

local function GetWeight(mass)
	mass = tonumber(mass)
	local light = mass < 40
	local medium = not light and mass < 60
	local heavy = not light and not medium and mass < 80
	local assault = not light and not medium and not heavy
	local weight = light and "light" or medium and "medium" or heavy and "heavy" or "assault"
	return weight
end


local roleSensors = {
	["hturret"]			= {radar = 1000,	sector = 15},
	["aero"]			= {radar = 1000,	sector = 25},
	["scout"] 			= {radar = 1500,	sector = 80},
	["ewar"] 			= {radar = 1500,	sector = 80},
	["skirmisher"] 		= {radar = 1500,	sector = 65},
	["striker"] 		= {radar = 1500,	sector = 70},
	["juggernaut"] 		= {radar = 1500,	sector = 70},
	["ambusher"] 		= {radar = 1500,	sector = 70},
	["brawler"] 		= {radar = 1500,	sector = 70},
	["multirole"] 		= {radar = 1500,	sector = 55},
	["generalist"] 		= {radar = 1500,	sector = 55},
	["vanguard"] 		= {radar = 1500,	sector = 55},
	["sniper"]			= {radar = 1500,	sector = 45},
	["missile support"]	= {radar = 1500,	sector = 45},
	["missile boat"]	= {radar = 1500,	sector = 45},
}

local menuRoleAlias = {
	["scout"]			= "fast",
	["skirmisher"]		= "fast",
	["ewar"]			= "fast",
	
	["striker"]			= "cqb",
	["juggernaut"]		= "cqb",
	["ambusher"]		= "cqb",	
	["brawler"]			= "cqb",
	
	["multirole"] 		= "flexible",
	["generalist"] 		= "flexible",
	["vanguard"] 		= "flexible",
	
	["sniper"]			= "ranged",
	["missile support"]	= "ranged",
	["missile boat"]	= "ranged",
}

local function GetSpeedColoured(speed)
	local speedString = "\nSpeed: "
	if speed < 50 then -- red
		speedString = speedString .. "\255\255\001\001"
	elseif speed < 70 then -- orange
		speedString = speedString .. "\255\255\128\001"
	elseif speed < 90 then -- yellow
		speedString = speedString .. "\255\255\255\001"
	else -- green
		speedString = speedString .. "\255\001\255\001"
	end
	return speedString .. speed .. "\255\255\255\255 km/h"
end

local function GetHeatsinksColoured(sinks, double)
	local heatString = "\tHeatsinks: "
	local mult = double and 2 or 1
	if sinks * mult < 11 then -- red
		heatString = heatString .. "\255\255\001\001"
	elseif sinks * mult  < 16 then -- orange
		heatString = heatString .. "\255\255\128\001"
	elseif sinks * mult  < 21 then -- yellow
		heatString = heatString .. "\255\255\255\001"
	else -- green
		heatString = heatString .. "\255\001\255\001"
	end
	return heatString .. sinks .. "\255\255\255\255 " .. (double and "Double" or "Single")
end

local function GetRole(roleString)
	for role, info in pairs(roleSensors) do
		if roleString:lower():find(role) then
			return role
		end
	end
	return
end

local modOptions = Spring.GetModOptions()
if not modOptions.startcbills then -- load via file
	local raw = VFS.Include("modoptions.lua", nil, VFS.ZIP)
	for i, v in ipairs(raw) do
		if v.type ~= "section" then
			modOptions[v.key] = v.def
		end
	end
end


local VALID_SIDES = {}
for sideNum, sideName in pairs(Sides) do
	VALID_SIDES[sideName] = true
end

local function RecursiveReplaceStrings(t, name, side, replacedMap)
	if (replacedMap[t]) then
		return  -- avoid recursion / repetition
	end
	replacedMap[t] = true
	local changes = {}
	for k, v in pairs(t) do
		if (type(v) == 'string') then
			t[k] = v:gsub("<SIDE>", side):gsub("<NAME>", name)
		end
		if (type(v) == 'table') then
			RecursiveReplaceStrings(v, name, side, replacedMap)
		end
	end 
end

local function ReplaceStrings(t, name)
	local side = ""
	local replacedMap = {}
	for _, sideName in pairs(Sides) do
		if name:find(sideName) == 1 then
			side = sideName
			break
		end
	end
	RecursiveReplaceStrings(t, name, side, replacedMap)
end

local GameConstants = VFS.Include("gamedata/GameConstants.lua", nil, VFS.ZIP)
local ammoPerTon = lowerkeys(GameConstants.ammoTypes)
local partsList	= GameConstants.partsList

local spawnTable = {
	regular = {
		light = {},
		medium = {},
		heavy = {},
		assault = {},
	},
	apc = {
		light = {},
		medium = {},
		heavy = {},
		assault = {},
	},
	arty = {
		light = {},
		medium = {},
		heavy = {},
		assault = {},
	},
	vtol = {
		light = {},
		medium = {},
		heavy = {},
		assault = {},
	},
}
					
-- DROPZONES, Bot Buddy factories & aero control
local DROPZONE_UDS = {} --DZ_IDS = {shortSideName = unitDef}
local DROPZONE_BUILDOPTIONS = {} -- D_B = {shortSideName = {unitname1, ...}}

local BUDDY_FACTORY_UD
local GROUND_VEHICLES = {} -- V_S = {shortSideName = {unitname1, ...}}
local GROUND_HOUSE_REMOVE = {} -- V_R = {shortSideName = {oldUnitName = newUnitName}}

local ALLTERRAIN_VEHICLES = {} -- H_S = {shortSideName = {unitname1, ...}}
local ALLTERRAIN_HOUSE_REMOVE = {} -- H_R = {shortSideName = {oldUnitName = newUnitName}}

local AEROCON_UD
local AEROCON_BUILDOPTIONS = {}

for i, sideName in pairs(Sides) do
	DROPZONE_BUILDOPTIONS[sideName] = {}
	GROUND_HOUSE_REMOVE[sideName] = {}
	ALLTERRAIN_HOUSE_REMOVE[sideName] = {}

	table.copy(spawnTable, GROUND_HOUSE_REMOVE[sideName])
	table.copy(spawnTable, ALLTERRAIN_HOUSE_REMOVE[sideName])
	GROUND_VEHICLES[sideName] = {
		{}, -- light & medium factory level 1
		{}, -- heavy factory level 2
		{}, -- assault factory level 3
	}
	ALLTERRAIN_VEHICLES[sideName] = {
		{}, -- light hover factory level 1
		{}, -- medium hover factory level 2
		{}, -- vtols factory level 3
	}
	for i = 1, 3 do 
		table.copy(spawnTable, GROUND_VEHICLES[sideName][i])
		table.copy(spawnTable, ALLTERRAIN_VEHICLES[sideName][i])
	end
end

local TCONTROL_UD
local TCONTROL_BUILDOPTIONS = {}

for name, ud in pairs(UnitDefs) do
	-- Replace all occurences of <SIDE> and <NAME> with the respective values
	ReplaceStrings(ud, ud.unitname or name)
	if not ud.customparams then
		ud.customparams = {}
	end
	local cp = ud.customparams
	local buildPic = VFS.FileExists("unitpics/" .. name .. ".png", VFS.ZIP)
	if cp.baseclass == "mech" and not buildPic and not ud.buildPic then Spring.Echo("[UnitDefs_post.lua]:" .. name .. " has no buildpic file!") end

	--[[if cp.mods then
		Spring.Echo(name, "has", #(cp.mods), "mods")
	end]]
	-- override nochasecategories so units don't do anything.
	--ud.category = (ud.category or "") .. " all"
	--ud.nochasecategory = (ud.nochasecategory or "") .. " all"
	local speed = (ud.maxvelocity or 0) * 30
	if speed > 0 or ud.canfly then
		ud.cantbetransported = false
	end
	if cp then
		if not ud.objectname then
			local modelName = name
			local factionPrefix = name:sub(1, 2)
			local neutralModelClass = cp.dropship or cp.baseclass == "mech" or cp.baseclass == "vehicle" or cp.baseclass == "vtol" or cp.baseclass == "aero"
			if neutralModelClass and name:sub(3, 3) == "_" and (VALID_SIDES[factionPrefix] or factionPrefix == "jf" or factionPrefix == "mc") then
				modelName = name:sub(4)
			end
			local function ModelPath(model)
				if cp.dropship then
					return "dropship/" .. model .. ".s3o"
				elseif cp.baseclass then
					return cp.baseclass .. "/" .. (cp.baseclass == "mech" and (ud.name:gsub(" ", "") .. "/") or "") .. model .. ".s3o"
				end
			end
			ud.objectname = ModelPath(modelName)
			-- Safety net: if the unprefixed model is missing but the old faction-prefixed one is present, use it and say so.
			if ud.objectname and modelName ~= name and not VFS.FileExists("objects3d/" .. ud.objectname, VFS.ZIP) then
				local prefixedPath = ModelPath(name)
				if VFS.FileExists("objects3d/" .. prefixedPath, VFS.ZIP) then
					Spring.Echo("[UnitDefs_post.lua]: " .. name .. " has no unprefixed model " .. ud.objectname .. ", falling back to " .. prefixedPath)
					ud.objectname = prefixedPath
				end
			end
			if cp.dropship then
				cp.normaltex = cp.normaltex or "unittextures/normals/" .. ud.name .. "_Normals.dds"
			end
		end
		if cp.ignoreatbeacon then
			ud.power = ud.power or 1 -- shutup about low power, Recoil
		end
	end
	if cp and cp.baseclass then -- mech, vehicle, apc, vtol, infantry
		local normalname = (cp.baseclass == "outpost" and name) or ud.name:gsub(" ", "")
		cp.normaltex = cp.normaltex or "unittextures/normals/" .. normalname .. "_Normals.dds"
		ud.name = ud.name .. " " .. (cp.variant or "") -- concatenate variant code to name
		cp.infocard = {}
		if partsList[cp.baseclass] then -- infantry don't exist but won't show up on unitcard anwyay
			for _, partName in pairs(partsList[cp.baseclass]) do
				cp.infocard[partName] = "bitmaps/ui/infocard/" .. cp.baseclass .. "/" .. ud.name .. "/" .. partName .. ".png"
				if not VFS.FileExists(cp.infocard[partName]) then
					--Spring.Echo("WARNING: unitdefs_post.lua; No custom infocard piece (" .. partName .. ") for unit " .. ud.name)
					cp.infocard[partName] = "bitmaps/ui/infocard/" .. cp.baseclass .. "/dummy_" .. partName .. ".png"
				else
					--Spring.Echo("SUCCESS: unitdefs_post.lua; Found custom infocard piece (" .. partName .. ") for unit " .. ud.name)
				end
			end
		end
		if cp.tonnage then
			ud.mass = (cp.tonnage or 0) * 100
			if cp.armor then
				ud.maxdamage = cp.tonnage / 10 + cp.armor * 1000
			end
			cp.weightclass = GetWeight(cp.tonnage)
		end
		if cp.speed then
			ud.maxvelocity = tonumber(cp.speed or 0) / (cp.baseclass == "mech" and 20 or 30) -- convert kph to game speed
			--cp.torsoturnspeed = cp.speed * 5
		end
		if cp.maxammo then
			for ammoType, tons in pairs(cp.maxammo) do
				if ammoPerTon[ammoType] then
					cp.maxammo[ammoType] = tons * ammoPerTon[ammoType] * (modOptions.ammomult or 1)
				else
					Spring.Echo("ERROR: unitdefs_post.lua; unknown ammoType (" .. ammoType .. ") for " .. ud.name)
				end
			end
		end
		if cp.baseclass == "mech" or cp.baseclass == "aero" then
			ud.buildCostEnergy = (tonumber(cp.tonnage) or 0)
			-- scale prices by a multiplier -- from an origin of 4000
			local priceMult = modOptions.pricemult
			ud.buildCostMetal = (cp.price or 0) * priceMult -- (4000 * (priceMult - 1)))
			ud.power = ud.buildCostMetal * (ud.buildCostEnergy > 0 and ud.buildCostEnergy or 1)
			if cp.jumpjets then
				ud.description = ud.description .. " \255\001\179\214[JUMP]"
			end
			if cp.masc then
				ud.description = ud.description .. " \255\128\026\179[MASC]"
			end
			if cp.omni then
				cp.omniswapcost = math.floor(ud.buildCostMetal / 500)
			end
		elseif cp.baseclass == "infantry" then
			ud.radardistance = 1000 -- no sensors
			ud.power = 1
			--cp.sectorangle = 180
		elseif cp.baseclass == "outpost" then
			ud.buildcostmetal = ud.buildcostmetal * (modOptions.outpostmult or 1)
			ud.power = ud.buildcostmetal
		else -- vehicle, vtol, apc?
			ud.buildCostMetal = (cp.price or 100) * modOptions.pricemult
			if cp.support and cp.needsoutpost then -- ordered from the Dropship like mechs, so they use up tonnage too
				ud.buildCostEnergy = tonumber(cp.tonnage) or 0
			end
		end
	end
	if cp.normaltex and not VFS.FileExists(cp.normaltex) then 
		if (cp.baseclass and cp.baseclass ~= "mech") and not name:find("dropzone") then -- for now, ignore all mechs due to how many are untextured
			Spring.Log("unitdefs_post.lua", "Warning", name .. " seems to be missing it's normaltex (" .. cp.normaltex .. ")")
		end
		cp.normaltex = nil 
	end

	if cp.wheels and not cp.uniformbin then
		cp.uniformbin = "defaultunit" -- disable treads shader
	end
	ud.power = ud.power or cp.tonnage or ud.buildcostmetal
	-- set maxvelocity by modoption
	ud.maxvelocity = (ud.maxvelocity or 0) * (modOptions.speed or 0.65)
	ud.turninplace = not cp.wheels
	ud.turninplacespeedlimit = (tonumber(ud.maxvelocity) or 0) * (cp.wheels and 0.5 or 1 )
	
	-- calculate reverse, acceleration, brake and turning speed based on maxvelocity
	ud.maxreversevelocity = ud.maxvelocity / (cp.wheels and 2.5 or 1.5)
	ud.acceleration = ud.maxvelocity / (cp.wheels and 8 or 4)
	if cp.baseclass == "vtol" then
		-- the engine holds a gunship's height with its acceleration too: above about 0.4 it keeps
		-- overshooting and the VTOL bobs several times a second
		ud.acceleration = math.min(ud.maxvelocity / 20, 0.35)
	end
	ud.brakerate = ud.maxvelocity / (cp.wheels and 50 or 25)
	ud.turnrate = ud.maxvelocity * (cp.wheels and 100 or 200) * (modOptions.turn or 1)
	cp.torsoturnspeed = cp.torsoturnspeed or (ud.maxvelocity * 50 * (modOptions.torso or 2)) -- for now keep this independent of turnrate so we can tweak them separately

	-- Deal with sensors
	if not name:find("decal") then -- everything
		if cp.dropship then
			ud.radardistance = 1500
			ud.sightdistance = 0
			ud.airsightdistance = ud.radardistance
		end
		ud.sightdistance = ud.sightdistance or modOptions.mechsight
		if cp.baseclass == "mech" then -- mechs only
			table.insert(ud.weapons, {name = "sight"})
			
			cp.role = GetRole(ud.description)
			if cp.role then
				cp.menu = menuRoleAlias[cp.role]
				--Spring.Echo("[unitdefs_post.lua]: Unit (" .. name .. ") has role (" .. cp.role .. ")")
			else
				Spring.Echo("Warning [unitdefs_post.lua]: Unit (" .. name .. ") has no known role (" .. ud.description .. ")")
			end
			cp.sectorangle = (cp.sectorangle or (cp.role and roleSensors[cp.role].sector)) * modOptions.sectorangle
			ud.radardistance = roleSensors[cp.role].radar * modOptions.radar
			ud.losemitheight = cp.cockpitheight or (ud.mass / 10)
			ud.radaremitheight = 100
			ud.seismicsignature = cp.tonnage / 10
			ud.airsightdistance = ud.radardistance
		elseif cp.baseclass == "vehicle" then
			-- Basic 360-degree vehicle radar: unidentified contacts only.
			-- Preserve explicit vehicle-specific radar configurations.
			ud.radardistance = ud.radardistance or (650 * modOptions.radar)
		elseif cp.baseclass == "turret" and cp.slotcost == 2 then
			table.insert(ud.weapons, {name = "sight"})
			ud.radardistance = roleSensors["hturret"].radar * modOptions.radar
			ud.airsightdistance = ud.radardistance
			cp.sectorangle = (cp.sectorangle or roleSensors["hturret"].sector) * modOptions.sectorangle
		elseif cp.baseclass == "aero" and not cp.dropship then
			table.insert(ud.weapons, {name = "sight"})
			ud.losemitheight = cp.cockpitheight or 20
			ud.radardistance = roleSensors["aero"].radar * modOptions.radar
			ud.airsightdistance = ud.radardistance
			cp.sectorangle = (cp.sectorangle or roleSensors["aero"].sector) * modOptions.sectorangle
		else -- everything but mechs
			ud.seismicsignature = 0
			ud.airsightdistance = ud.airsightdistance or ud.radardistance or ud.sightdistance
			ud.radardistance = ud.radardistance or 0
		end
		if cp.ecm then
			ud.radardistancejam	= ud.radardistancejam or 500
			ud.description = (ud.description or "") .. " \255\128\128\128[ECM]"
		end
		if cp.bap then
			ud.radaremitheight = 1000
			ud.airsightdistance = ud.radardistance
			ud.description = ud.description .. " \255\001\255\001[BAP]"
		end
	end
	-- Mechs leave a footprint per footfall instead of a track (scripts/Anims/MechGait.lua)
	if cp.baseclass == "mech" then
		ud.leavetracks = false
	end
	-- track strength should be 2x tonnage
	if ud.leavetracks then
		ud.trackstrength = (cp.tonnage or 20)
		cp.trackwidth = 1 - ((cp.trackwidth or 46)/512)
	end
	local weapons = ud.weapons
	local weaponCounts = {}
	local firstNonTracker = 64
	if weapons then
		for i, weapon in pairs(weapons) do
			local weapName = weapon.name
			local weapNameL = weapName:lower()
			weaponCounts[weapName] = (weaponCounts[weapName] or 0) + 1
			if firstNonTracker > i and (not weapNameL:find("arrow") and not weapNameL:find("lrm")) then
				firstNonTracker = i
			end
			if weapNameL == "ams" or weapNameL == "lams" then
				weapon.maxangledif = 360
				ud.description = ud.description .. " \255\230\160\016[AMS]"
			elseif weapNameL == "lab" then -- against orbital strikes and Cruise Missiles
				weapon.maxangledif = 360
				ud.description = ud.description .. " \255\255\096\064[LAB]"
			elseif weapNameL == "narc" then
				weapon.onlytargetcategory = "narctag"			
				ud.description = ud.description .. " \255\255\255\001[NARC]"
			elseif weapNameL == "tag" then
				weapon.onlytargetcategory = "narctag"			
				ud.description = ud.description .. " \255\255\051\051[TAG]"
			elseif cp.sectorangle and i == #weapons then -- sight
				weapon.onlytargetcategory = "nevertargetanythingever"
			else
				if cp.baseclass == "mech" then
					--[[ Give all mechs 179d torso twist
					weapon.maxangledif = 179
					end]]
					if i ~= 1 and i ~= #weapons then -- don't slave primary or sight weapon
						 -- don't overwrite unitdef, nor slave non-tracking weapons to tracking missiles
						if not weapon.slaveto then
							if i < firstNonTracker and (weapNameL:find("arrow") or weapNameL:find("lrm")) then
								weapon.slaveto = 1
							elseif i > firstNonTracker then
								weapon.slaveto = firstNonTracker
							end
							--Spring.Echo(ud.name, "slave weapon", i, "to", weapon.slaveto)
						end
					end
				elseif cp.baseclass == vehicle then
					if not weapon.onlytargetcategory then
						weapon.onlytargetcategory = "ground"
					end
					cpwheelspeed = ud.maxvelocity * 166
				--elseif cp.baseclass == turret then
				--	if not weapon.onlytargetcategory then
				--		weapon.onlytargetcategory = "notbeacon"
				--	end
				end
				if weapon.onlytargetcategory ~= "air" then 
					weapon.onlytargetcategory = (weapon.onlytargetcategory or "") .. " notbeacon"
				end
				weapon.badtargetcategory = (weapon.badtargetcategory or "") .. " dropship structure"
				-- Only Air Defense Arrows may target aircraft. Non-mechs can't take the AD ammo module,
				-- so lock their Arrows to ground targets here; mechs are checked at runtime
				-- (unit_setTarget AllowWeaponTarget, Mech.lua BlockShot).
				if weapNameL == "arrowiv" and cp.baseclass ~= "mech" then
					weapon.onlytargetcategory = "ground"
				end
			end
		end
		cp.weaponCounts = weaponCounts -- stick this in here for weapondefs_post
	end
	if cp.speed then
		ud.description = (ud.description or "") .. GetSpeedColoured(cp.speed)
		if cp.heatlimit then
			local double = false
			if cp.mods then
				for i, mod in pairs(cp.mods) do
					double = mod == "doubleheatsinks"
				end
			end
			ud.description = ud.description .. GetHeatsinksColoured(cp.heatlimit, double)
		end
	end
	
	-- Automatically build dropship buildmenus
	local side = name:sub(1, 2)
	
	if (cp.baseclass == "mech" or cp.baseclass == "vehicle" or cp.baseclass == "vtol" or cp.baseclass == "outpost") then
		ud.category = ud.category .. " narctag"
		if VALID_SIDES[side] then
			if not ud.canfly and not ud.movestate then
				ud.movestate = 0 -- Set default move state to Hold Position, unless already specified
			end
			if cp.baseclass == "mech" then -- add only mechs to Dropship buildoptions
				table.insert(DROPZONE_BUILDOPTIONS[side], name)
			else -- a vehicle
				ud.icontype = "vehicle" .. cp.weightclass
				local startTier = ((cp.weightclass == "light" or cp.weightclass == "medium") and 1) or (cp.weightclass == "heavy" and 2) or 3
				local hover = ud.movementclass == "HOVER"
				local vtol = cp.baseclass == "vtol"
				local class = (ud.transportcapacity and "apc") or (cp.artillery and "arty") or (vtol and "vtol") or "regular"
				if cp.replaces then
					if hover or vtol then
						ALLTERRAIN_HOUSE_REMOVE[side][class][cp.weightclass][cp.replaces] = true
					else
						GROUND_HOUSE_REMOVE[side][class][cp.weightclass][cp.replaces] = true
					end
				end
				for i = startTier, 3 do
					if hover or vtol then
						table.insert(ALLTERRAIN_VEHICLES[side][i][class][cp.weightclass], name)
					else
						table.insert(GROUND_VEHICLES[side][i][class][cp.weightclass], name)
					end
				end
				ud.maxdamage = ud.maxdamage * 0.5
			end
		end
	elseif cp.baseclass == "turret" then
		ud.category = ud.category .. " narctag"
		table.insert(TCONTROL_BUILDOPTIONS, name)
		ud.levelground = false
	elseif cp.baseclass == "aero" and not cp.dropship then
		table.insert(AEROCON_BUILDOPTIONS, name)
		if AERO_SIZE_TEST and not cp.spawnattarget and ud.objectname and ud.objectname:lower():find("^aero/") then
			local small = ud.objectname:gsub("%.[sS]3[oO]$", "_s66.s3o")
			if VFS.FileExists("objects3d/" .. small, VFS.ZIP) then
				ud.objectname = small
			else
				Spring.Echo("[UnitDefs_post.lua]: AERO_SIZE_TEST: no small model " .. small .. " for " .. name .. ", keeping full size")
			end
			if ud.maxdamage then ud.maxdamage = ud.maxdamage * AERO_TEST_HP_MULT end
		end
	end
	
	if cp.support and cp.needsoutpost then -- every faction can order these
		for _, sideName in pairs(Sides) do
			table.insert(DROPZONE_BUILDOPTIONS[sideName], name)
		end
	end
	
	if name:find("dropzone") then
		DROPZONE_UDS[side] = ud
	elseif name == "botbuddy_factory" then
		BUDDY_FACTORY_UD = ud
	end
		
	if name == "beacon" or cp.baseclass == "outpost" or cp.dropship then 
		if name == "beacon" then
			BEACON_UD = ud 
			ud.canselfdestruct = false
		elseif name == "outpost_turretcontrol" then
			TCONTROL_UD = ud
		elseif name == "outpost_aircon" then
			AEROCON_UD = ud
		elseif cp.dropship or name:find("dropzone") then
			ud.canselfdestruct = false
			ud.levelground = false
		end
		ud.canattack = ud.canattack or ud.weapons or false
		ud.canmove = ud.canmove or false
		ud.canpatrol = ud.canpatrol or false
		ud.canguard = ud.canguard or false
		ud.canfight = ud.canfight or false
		ud.canrepeat = ud.canrepeat or false
		
		ud.canrepair = false
		ud.canrestore = false
		ud.canassist = false
		ud.canreclaim = false
	end
end

-- Generate Mercenary Outfit Mech definitions from the existing faction variants.
-- Each unique XX_Chassis_Variant produces one MC_Chassis_Variant. The source
-- definition is selected deterministically, while retaining its already-resolved
-- model, corpse, weapons and other processed data.
if VALID_SIDES["mc"] then
	local mercMechSources = {}

	for name, ud in pairs(UnitDefs) do
		local cp = ud.customparams
		local side = name:sub(1, 2)

		if cp and cp.baseclass == "mech" and side ~= "mc" and VALID_SIDES[side] then
			local identity = name:sub(4)
			if not mercMechSources[identity] or name < mercMechSources[identity] then
				mercMechSources[identity] = name
			end
		end
	end

	for identity, sourceName in pairs(mercMechSources) do
		local mercName = "mc_" .. identity

		if not UnitDefs[mercName] then
			local mercDef = {}
			table.copy(UnitDefs[sourceName], mercDef)

			mercDef.unitname = mercName
			mercDef.buildpic = mercName .. ".png"

			UnitDefs[mercName] = mercDef
			table.insert(DROPZONE_BUILDOPTIONS["mc"], mercName)
		end
	end
end

-- Bot Buddy's turrets are the deployable turrets (not TAG) without their drop base: the same weapons and
-- stats, with a model that sits on units/buildings/BotBuddy_Turret.lua or, the heavy ones, BotBuddy_HeavyTurret.lua.
-- customparams.mounted makes Turret.lua skip the drop from orbit.
local mountedTurrets = {}
for name, ud in pairs(UnitDefs) do
	local cp = ud.customparams
	if cp and cp.baseclass == "turret" and name ~= "turret_tag" then
		mountedTurrets[name] = ud
	end
end
for name, source in pairs(mountedTurrets) do
	local ud = {}
	table.copy(source, ud)
	ud.unitname = "botbuddy_" .. name
	local heavy = tonumber(source.customparams.slotcost) == 2
	ud.name = heavy and "Militia Heavy Turret" or "Militia Turret"
	ud.icontype = "building_turret"
	ud.objectname = "BotBuddy/Turret/BotBuddy_" .. name:gsub("^t", "T") .. ".s3o"
	ud.buildpic = source.buildpic or (name .. ".png")
	ud.footprintx, ud.footprintz = 2, 2
	ud.collisionvolumescales = heavy and "28 20 32" or "16 14 18"
	ud.collisionvolumeoffsets = "0 0 0"
	ud.cantbetransported = true
	ud.customparams.mounted = true
	UnitDefs["botbuddy_" .. name] = ud
end

local function sorter(a, b)
	local tonnageA = tonumber(UnitDefs[a].customparams.tonnage)
	local tonnageB = tonumber(UnitDefs[b].customparams.tonnage)
	if tonnageA == tonnageB then-- if they are the same, alphabetize
		return a < b
	else -- order by tonnage
		return  tonnageA < tonnageB
	end		
end

for side, dropZoneOptions in pairs(DROPZONE_BUILDOPTIONS) do
	table.sort(dropZoneOptions, sorter)
	DROPZONE_UDS[side]["buildoptions"] = dropZoneOptions
end

-- remove replaced versions in all tiers
-- GROUND_HOUSE_REMOVE[side][cp.weightclass][cp.replaces] = true
-- GROUND_HOUSE_REMOVE sideName = {light = {unitName = true, unitName2 = true , ... }, medium = {...}, ...}

for side, sideTable in pairs(GROUND_HOUSE_REMOVE) do
	for tier = 1, 3 do
		for class, weightTable in pairs(sideTable) do
			for weightClass, weightTable in pairs(weightTable) do
				for removed in pairs(weightTable) do
					table.removeElement(GROUND_VEHICLES[side][tier][class][weightClass], removed)
				end			
			end
		end
	end
end
for side, sideTable in pairs(ALLTERRAIN_HOUSE_REMOVE) do
	for tier = 1, 3 do
		for class, weightTable in pairs(sideTable) do
			for weightClass, weightTable in pairs(weightTable) do
				for removed in pairs(weightTable) do
					table.removeElement(ALLTERRAIN_VEHICLES[side][tier][class][weightClass], removed)
				end			
			end
		end
	end
end

table.sort(TCONTROL_BUILDOPTIONS)
TCONTROL_UD["buildoptions"] = TCONTROL_BUILDOPTIONS
table.sort(AEROCON_BUILDOPTIONS)
AEROCON_UD["buildoptions"] = AEROCON_BUILDOPTIONS
-- what the Bot Buddy's factories can build at each level, see LuaRules/Gadgets/ai_botBuddy.lua
BUDDY_FACTORY_UD.customparams.groundvehicles = GROUND_VEHICLES
BUDDY_FACTORY_UD.customparams.allterrainvehicles = ALLTERRAIN_VEHICLES

-- Mechs with a hand-made wreck model fall into that wreck's pose when they die and leave that model
-- (scripts/Anims/MechWreckPose.lua, Gamedata/wreckposes.lua): customparams.wreckpose names their entry.
do
	local poses = VFS.FileExists("gamedata/wreckposes.lua") and VFS.Include("gamedata/wreckposes.lua") or {}
	for name, ud in pairs(UnitDefs) do
		local cp = ud.customparams
		if cp and cp.baseclass == "mech" and ud.objectname then
			local poseKey = ud.objectname:lower():gsub("^.*[/\\]", ""):gsub("%.s3o$", "")
			if poses[poseKey] then cp.wreckpose = poseKey end
		end
	end
end

for name, ud in pairs(UnitDefs) do
	local cp = ud.customparams
	-- convert all customparams subtables back into strings for Spring
	if cp then
		for k, v in pairs (cp) do
			if type(v) == "table" or type(v) == "boolean" then
				cp[k] = table.serialize(v)
			end
		end
	end
end