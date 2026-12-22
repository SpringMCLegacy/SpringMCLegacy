function widget:GetInfo()
	return {
		name      = "Unit Card",
		desc      = "Displays unit information.",
		author    = "Smoth + zvero + ChatGPT",
		date      = "Jan, 2014",
		license   = "PD",
		layer     = 5,
		enabled   = true  -- loaded by default?
	}
end

--spring stuffs
local spGetSelectedUnits	= Spring.GetSelectedUnits
local spGetUnitDefID		= Spring.GetUnitDefID
local spGetUnitRulesParam	= Spring.GetUnitRulesParam
local spGetUnitHealth		= Spring.GetUnitHealth
local spGiveOrderToUnit		= Spring.GiveOrderToUnit
local spGetUnitWeaponState	= Spring.GetUnitWeaponState
local spGetGameFrame		= Spring.GetGameFrame
local spGetFrameTimeOffset	= Spring.GetFrameTimeOffset

local green	= { 0.0, 1.0, 0.0, 1.0}
local darkGreen	= { 0.0, 0.7, 0.0, 1.0}
local white	= { 1.0, 1.0, 1.0, 1.0}
local grey	= { 0.4, 0.4, 0.4, 1.0}
local red	= { 1.0, 0.0, 0.0, 1.0}
local black = { 0.0, 0.0, 0.0, 1.0}
local clear = { 0.0, 0.0, 0.0, 0.0}
local olive = { 0.25, 0.3, 0.1, 1.0}

-- 2026-12: drawn with RmlUi (LuaUI/rml/unit_card.rml) instead of Chili. The
-- weapon reload colours (empty bed / loaded fill per status) now live in that
-- file. Same layout, paper doll, heat warning, bars, ammo and weapon toggles.
-- Hold Ctrl and drag the card to move it; the spot is saved.
local RML_FILE   = "LuaUI/rml/unit_card.rml"
local MODEL_NAME = "mcl_unit_card"
local MCLUI, document, model
local savedPositions = {}

local GameConstants = VFS.Include("gamedata/GameConstants.lua", nil, VFS.ZIP)
local ammoTypesInclude = GameConstants.ammoTypes
local ammoTypes = {}
for ammoType, _ in pairs(ammoTypesInclude) do
	ammoTypes[ammoType:lower()] = "ammo_" .. ammoType:lower()
end

local jumpJetsColor	= { 0.3, 0.5, 1.0, 1.0}
local HPColor		= { 0.0, 0.5, 1.0, 1.0}
local XPColor		= white
-- done so we are not frequently building a new table for colors
local chestColorTable		= green
local colortable			= green
local heatColorTable		= clear


-- current mech
local currentUnitDefId
local currentUnitType
local currentUnitId
local lastUnitId

-- list for mech parts. Used to determine what parts are
-- displayed in card and what the image is named
local GameConstants = VFS.Include("gamedata/GameConstants.lua", nil, VFS.ZIP)
local partsList	= GameConstants.partsList

local currentPartsList	= {}

local partsParamList	= {	arm_left	= "limb_hp_left_arm",
							arm_right	= "limb_hp_right_arm",
							leg_left	= "limb_hp_left_leg",
							leg_right	= "limb_hp_right_leg",
							turret		= "limb_hp_turret",
							rotor		= "limb_hp_rotor",
							left_wing	= "limb_hp_lwing",
							right_wing	= "limb_hp_rwing",
							track_left	= "limb_hp_trackl",
							track_right	= "limb_hp_trackr",}

-- Wheeled vehicles have no real tracks: their track_left/track_right show the
-- combined HP of all wheels on that side (Vehicle.lua: wheelN > numWheels/2 = left).
local currentWheels -- {left = {params}, right = {params}} for a wheeled unit, else nil
local function FindWheels(unitID, unitDefId)
	local ud = unitDefId and UnitDefs[unitDefId]
	if not (ud and ud.customParams and ud.customParams.wheels) then return nil end
	local count = 0
	while spGetUnitRulesParam(unitID, "limb_hp_wheel" .. (count + 1)) do
		count = count + 1
	end
	if count == 0 then return nil end
	local wheels = {left = {}, right = {}}
	for i = 1, count do
		local side = (i > count / 2) and wheels.left or wheels.right
		side[#side + 1] = "limb_hp_wheel" .. i
	end
	return wheels
end

local function PartHealth(unitID, partName)
	if currentWheels and (partName == "track_left" or partName == "track_right") then
		local params = partName == "track_left" and currentWheels.left or currentWheels.right
		if #params > 0 then
			-- every wheel has the same max HP, so the side total is the mean percentage
			local sum = 0
			for i = 1, #params do
				sum = sum + (spGetUnitRulesParam(unitID, params[i]) or 100)
			end
			return sum / #params
		end
	end
	return spGetUnitRulesParam(unitID, partsParamList[partName]) or 100
end

local CMD_WEAPON_TOGGLE = Spring.GetGameRulesParam("CMD_WEAPON_TOGGLE")

-- stores all known ammo types for this mech
local ammoNameCache		= {}

local dangerZONE	= false
local phase			= 0

local maxWeaponCount = 32;
local GAME_SPEED = (Game and Game.gameSpeed) or 30

-- because concatination creates strings in mem that can flood the garbage collector
-- we are going to use this lookuptable to mittigate the string building
local weapon_Lookup	= {}

for i=1,maxWeaponCount do
	weapon_Lookup[i] = "weapon_" .. i
end

-------------------------------------------------------------------------------------
-- Function to read string into table
-------------------------------------------------------------------------------------
local function StringToTable(input)
   return loadstring("return " .. (input or "{}"))()
end

-------------------------------------------------------------------------------------
-- Reload helpers
-------------------------------------------------------------------------------------
local function Clamp01(value)
	if value <= 0 then
		return 0
	elseif value >= 1 then
		return 1
	end
	return value
end

local function SafeGetUnitWeaponState(unitID, weaponNum, stateName)
	if not spGetUnitWeaponState then
		return nil
	end

	local ok, value = pcall(spGetUnitWeaponState, unitID, weaponNum, stateName)
	if ok and type(value) == "number" then
		return value
	end

	return nil
end

-- Return the best live estimate of the complete reload cycle in simulation
-- frames. Current Recoil exposes reloadTimeXP as the weapon reload time after
-- the owning unit's reload-speed/experience modifier, in seconds. reloadTime
-- and the static WeaponDef value are retained only as compatibility fallbacks.
local function GetWeaponReloadDurationFrames(unitID, weaponNum, weaponDefID, remainingFrames)
	local candidates = {}

	local reloadTimeXP = SafeGetUnitWeaponState(unitID, weaponNum, "reloadTimeXP")
	if reloadTimeXP and reloadTimeXP > 0 then
		candidates[#candidates + 1] = reloadTimeXP * GAME_SPEED
	end

	local legacyReloadTime = SafeGetUnitWeaponState(unitID, weaponNum, "reloadTime")
	if legacyReloadTime and legacyReloadTime > 0 then
		candidates[#candidates + 1] = legacyReloadTime * GAME_SPEED
	end

	local weaponDef = weaponDefID and WeaponDefs[weaponDefID]
	if weaponDef then
		local staticReload = weaponDef.reloadTime or weaponDef.reloadtime or weaponDef.reload
		if type(staticReload) == "number" and staticReload > 0 then
			candidates[#candidates + 1] = staticReload * GAME_SPEED
		end
	end

	-- A full reload duration cannot be shorter than the amount of reload still
	-- remaining. This also rejects a value if an older engine exposes a field
	-- with different semantics than current Recoil documentation.
	for i = 1, #candidates do
		local frames = candidates[i]
		if frames >= remainingFrames - 1 then
			return math.max(frames, remainingFrames)
		end
	end

	-- Last-resort fallback. This means a weapon first selected midway through a
	-- reload begins at 0%, but still reaches 100% exactly at reloadFrame. On
	-- current Recoil builds the live duration fields above should be available.
	return math.max(remainingFrames, 1)
end

local function GetCurrentFrameTime()
	local gameFrame = spGetGameFrame and spGetGameFrame() or 0

	-- Interpolate between simulation frames when the engine provides a render
	-- offset. Reload readiness itself remains anchored to reloadFrame.
	if spGetFrameTimeOffset then
		local ok, offset = pcall(spGetFrameTimeOffset)
		if ok and type(offset) == "number" then
			gameFrame = gameFrame + offset
		end
	end

	return gameFrame
end

local function GetWeaponReloadProgress(unitID, weaponNum, weaponDefID, gameFrame)
	local reloadFrame = SafeGetUnitWeaponState(unitID, weaponNum, "reloadFrame")

	if not reloadFrame or reloadFrame <= gameFrame then
		return 1
	end

	local remainingFrames = reloadFrame - gameFrame
	local durationFrames = GetWeaponReloadDurationFrames(
		unitID,
		weaponNum,
		weaponDefID,
		remainingFrames
	)

	if not durationFrames or durationFrames <= 0 then
		return 1
	end

	return Clamp01(1 - (remainingFrames / durationFrames))
end

-------------------------------------------------------------------------------------
-- RmlUi helpers
-------------------------------------------------------------------------------------
local function ColorHex(c)
	local function b(v) return math.floor(Clamp01(v or 0) * 255 + 0.5) end
	return string.format("#%02x%02x%02x%02x", b(c[1]), b(c[2]), b(c[3]), b(c[4] == nil and 1 or c[4]))
end
local CLEAR_HEX = ColorHex(clear)

-- write a top-level model value only when it changed
local function Set(key, value)
	if model and model[key] ~= value then
		model[key] = value
	end
end

-------------------------------------------------------------------------------------
-- weapons shown on the card: { [i] = {weaponNum, weaponDefID} }
-------------------------------------------------------------------------------------
-- Model arrays never shrink while the card is open: RmlUi rows bound to an index
-- that just vanished log "Could not get value from data variable" and an empty
-- "image-color: ;" on the frame a unit or team changes. Spare rows get show=false.
local arrayHigh = { weapons = 0, parts = 0, ammo = 0, perks = 0 }
local function PadRows(name, rows, blank)
	local n = #rows
	for i = 1, n do rows[i].show = true end
	if n > arrayHigh[name] then arrayHigh[name] = n end
	for i = n + 1, arrayHigh[name] do rows[i] = blank() end
	return rows
end
local function BlankWeapon() return { show = false, caption = "", status = "disabled", fill = 0, fill_inner = 100 } end
local function BlankAmmo() return { show = false, name = "", pct = 0 } end

local shownWeapons = {}
local weaponRows = {}       -- model rows, rebuilt per unit
local weaponRowsKey         -- change detection for per-frame updates

local function WeaponRowState(unitID, weaponNum, weaponDefID, gameFrame)
	local status = spGetUnitRulesParam(unitID, weapon_Lookup[weaponNum])
	if status ~= "active" and status ~= "disabled" and status ~= "destroyed" then
		status = "disabled"
	end
	local progress
	if status == "destroyed" then
		-- A destroyed weapon has no tactically meaningful reload state.
		progress = 1
	else
		progress = GetWeaponReloadProgress(unitID, weaponNum, weaponDefID, gameFrame)
	end
	-- 0.5% steps: smooth enough, and ready weapons cause no document updates
	local fill = math.floor(progress * 200 + 0.5) / 2
	return status, fill
end

local function UpdateWeaponRows(unitID, gameFrame)
	local changed = false
	for i = 1, #shownWeapons do
		local w = shownWeapons[i]
		local status, fill = WeaponRowState(unitID, w[1], w[2], gameFrame)
		local row = weaponRows[i]
		if row.status ~= status or row.fill ~= fill then
			row.status = status
			row.fill = fill
			row.fill_inner = fill > 0 and (10000 / fill) or 100
			changed = true
		end
	end
	if changed or weaponRowsKey ~= unitID then
		weaponRowsKey = unitID
		model.weapons = weaponRows
	end
end

local function ToggleWeapon(weaponNum)
	if MCLUI and MCLUI.IsMoveMode() then return end -- Ctrl+click moves the card
	if currentUnitId and spGetUnitRulesParam(currentUnitId, weapon_Lookup[weaponNum]) ~= "destroyed" then
		spGiveOrderToUnit(currentUnitId, CMD_WEAPON_TOGGLE, {weaponNum}, {})
		-- weapon status is authoritative on the synced side; Update() will read it
	end
end

-------------------------------------------------------------------------------------
-- Sets damage values on parts display
-------------------------------------------------------------------------------------
-- premultiplied-alpha copies of bitmaps/ui/infocard/<type>/dummy_*.png (RmlUi blends
-- premultiplied; the originals have white transparent pixels that flood the doll)
-- shown with RmlUi's own <img>: the engine's <texture> element often stayed blank
-- until its picture was set a second time
local PARTS_DIR = "/LuaUI/rml/skin/infocard/"
local function BlankPart() return { show = false, src = PARTS_DIR .. "mech/dummy_torso.png", color = CLEAR_HEX } end

local lastPartsKey
local function MechPartStatus(chestColorTable)
	local rows, keyParts = {}, {}
	for partId, partName in pairs(currentPartsList)do
		local colour
		-- check to ensure this part has been paired with a param
		if partsParamList[partName] then
			local partHealth 	= PartHealth(currentUnitId, partName)
			colortable	= {((100 - partHealth)/100), (partHealth/100), 0 ,1}
			-- part destroyed
			if partHealth <1 then
				colortable = black
			end
			colour = ColorHex(colortable)
		else
			colour = ColorHex(chestColorTable)
		end
		rows[partId] = { src = PARTS_DIR .. currentUnitType .. "/dummy_" .. partName .. ".png", color = colour }
		keyParts[partId] = partName .. colour
	end
	local key = table.concat(keyParts, ",")
	if key ~= lastPartsKey then
		lastPartsKey = key
		model.parts = PadRows("parts", rows, BlankPart)
	end
end

-------------------------------------------------------------------------------------
-- constrols strobing effect used by the heat warning
-------------------------------------------------------------------------------------
local function HeatPulse()
	phase = phase + 0.2
	if dangerZONE == true then -- LANA! LAAAAAAAAAANA!
		local pulseValue = .5+.5*math.sin(phase)
		local inversePulseValue = .5*math.sin(phase/2)
		Set("warning_color", ColorHex({pulseValue, 0,  0, 1}))
		Set("danger_color", ColorHex({(inversePulseValue)+0.5,(0.5*inversePulseValue)+0.5,0,1}))
		Set("danger_text", "DANGER")
	else
		Set("warning_color", CLEAR_HEX)
		Set("danger_text", "")
	end
end

-------------------------------------------------------------------------------------
-- heat, jump, xp and ammo
-------------------------------------------------------------------------------------
-- Status markers under the name: the same icons, order and rules as the ones over
-- mechs (gui_mcl_healthbar.lua shares them as WG.MCLUnitAuras). XP is not in the
-- strip; a perk lights up the XP button on the damage display instead.
-- premultiplied copies of bitmaps/icons/*.png (see PARTS_DIR)
-------------------------------------------------------------------------------------
local MARKER_DIR = "/LuaUI/rml/skin/icons/"
local markerRows = {} -- one row per marker type, always the same length
local lastMarkersKey
local lastMarkerFrame
local function UpdateMarkers(unitID)
	local auras = WG.MCLUnitAuras
	if not auras then return end
	local active = unitID and auras.Compute(unitID)
	local keyParts = {}
	local i = 0
	for _, auraType in ipairs(auras.order) do
		if auraType ~= "xp" then
			i = i + 1
			local aura = active and active[auraType]
			local show = (aura and aura.value and aura.value > 0) and true or false
			markerRows[i] = { show = show, src = MARKER_DIR .. auraType .. ".png" }
			keyParts[i] = show and "1" or "0"
		end
	end
	local xp = active and active.xp
	local perk = (xp and xp.value and xp.value > 0) and true or false
	local key = table.concat(keyParts) .. (perk and "P" or "")
	if key ~= lastMarkersKey then
		lastMarkersKey = key
		model.markers = markerRows
		model.perk = perk
	end
end

-------------------------------------------------------------------------------------
local lastAmmoKey
local function UpdateStats(health, maxHealth)
	chestColorTable	= {((maxHealth - health)/maxHealth), (health/maxHealth), 0 ,1}
	MechPartStatus(chestColorTable)

	Set("jump", math.floor(Clamp01((spGetUnitRulesParam(currentUnitId, "jump_reload_bar") or 0) / 100) * 1000) / 10)
	Set("xp", math.floor(Clamp01((spGetUnitRulesParam(currentUnitId, "perk_xp") or 0) / 100) * 1000) / 10)

	-- update ammo display when units have ammo (bars run 0-100 like Chili's)
	local rows, keyParts = {}, {}
	if ammoNameCache[currentUnitDefId] then
		for k,v in pairs(ammoNameCache[currentUnitDefId])do
			local value = 0
			if ammoTypes[v] then
				value = tonumber(spGetUnitRulesParam(currentUnitId, ammoTypes[v])) or 0
			else
				Spring.Echo("ammo type:", v, "is new, please edit the table ammoTypes in mcl_gui_unitcard.lua")
			end
			local pct = math.max(0, math.min(100, value))
			rows[k] = { name = v, pct = pct }
			keyParts[k] = v .. pct
		end
	end
	local key = table.concat(keyParts, ",")
	if key ~= lastAmmoKey then
		lastAmmoKey = key
		model.ammo = PadRows("ammo", rows, BlankAmmo)
	end

	local heat			= spGetUnitRulesParam(currentUnitId, "heat") or 0
	local excessHeat	= spGetUnitRulesParam(currentUnitId, "excess_heat") or 0

	if heat >10 then
		heatColorTable	= { heat/100, (100-heat)/100, 0, 1}
	else
		heatColorTable	= clear
	end

	dangerZONE = excessHeat > 50
	HeatPulse()

	Set("heat_color", ColorHex(heatColorTable))
	Set("heat", math.floor(math.max(0, math.min(100, heat)) * 10) / 10)
	Set("excess_heat", math.floor(math.max(0, math.min(100, excessHeat)) * 10) / 10)
	if heat > 50 then
		Set("screen_color", ColorHex(heatColorTable))
	else
		Set("screen_color", CLEAR_HEX)
	end
end

-------------------------------------------------------------------------------------
-- Initializes unit stats when the selected unit changes
-------------------------------------------------------------------------------------
local function FillCardStats()
	if currentUnitId and spGetUnitDefID(currentUnitId) then
		local health, maxHealth	= spGetUnitHealth(currentUnitId)
		local currentDef		= UnitDefs[currentUnitDefId]
		local weapons			= currentDef.weapons
		local weaponCount		= #weapons
		if currentDef.customParams.sectorangle then
			weaponCount = weaponCount - 1 -- skip special 'Sight' weapon (last)
		end
		colortable				= green

		Set("name", UnitDefs[currentUnitDefId].humanName)

		shownWeapons, weaponRows = {}, {}
		for weaponNum = 1, math.min(weaponCount, maxWeaponCount) do
			local weaponUnitDef = weapons[weaponNum]
			local weaponDefID = weaponUnitDef.weaponDef
			shownWeapons[weaponNum] = { weaponNum, weaponDefID }
			weaponRows[weaponNum] = {
				caption = WeaponDefs[weaponDefID].description or "",
				status = "", fill = -1, fill_inner = 100,
			}
		end
		PadRows("weapons", weaponRows, BlankWeapon)
		weaponRowsKey = nil
		UpdateWeaponRows(currentUnitId, GetCurrentFrameTime())

		if health and maxHealth and maxHealth > 0 then
			UpdateStats(health, maxHealth)
		end
	end
end

-------------------------------------------------------------------------------------
-- Init
-------------------------------------------------------------------------------------
-- Card scale: the card is 15% x 35% of the screen at scale 1 and every inner
-- size is in % or em of the card's font-size (10dp), so these three set it all.
local CARD_W, CARD_H, CARD_FONT = 15, 35, 10
local cardScale = 1
local nameFont -- Spring font used to measure the unit name (FitName)
local function SetCardScale(s)
	cardScale = math.max(1, s or 1)
	local card = document and document:GetElementById("card")
	if not card then return end
	card.style.width = string.format("%.3f%%", CARD_W * cardScale)
	card.style.height = string.format("%.3f%%", CARD_H * cardScale)
	card.style["font-size"] = string.format("%.2fdp", CARD_FONT * cardScale)
end

-------------------------------------------------------------------------------------
-- Perk window (#232): the XP button slides it out of the side of the card. Its rows
-- are the mech's own perk commands (unit_perks.lua keeps their name, level text and
-- disabled state up to date), and picking one gives that same command.
-------------------------------------------------------------------------------------
local PERK_W = 30          -- em, same as #perk-window in unit_card.rml
local PERK_SLIDE_TIME = 0.2 -- seconds
local perkCmds = {}        -- [row] = cmdID if it can be bought now, else false
local perksWanted = false  -- open (or opening)
local perkSlide = 0        -- 0 closed .. 1 fully out
local lastPerksKey
local mouseWasDown = false

local function BlankPerk() return { show = false, name = "", level = 0, tip = "", status = "locked", src = "/bitmaps/ui/perks/deadshot.png" } end

local function RefreshPerks()
	local descs = currentUnitType == "mech" and currentUnitId and Spring.GetUnitCmdDescs(currentUnitId)
	local mine = descs and Spring.GetUnitTeam(currentUnitId) == Spring.GetMyTeamID() and not Spring.GetSpectatingState()
	local rows, keyParts = {}, {}
	perkCmds = {}
	for _, desc in ipairs(descs or {}) do
		if desc.action and desc.action:find("^perk") then
			-- names are padded for the order menu, with the level added in brackets
			local text = desc.name:gsub("%s+", " ")
			local trained = text:find("(Trained)", 1, true) ~= nil
			-- the window draws three hexagons: every perk has 3 levels (perk_defs.lua)
			local level = trained and 3 or tonumber(text:match("%((%d+) of")) or 0
			local status = (trained and "trained") or (mine and not desc.disabled and "available") or "locked"
			local i = #rows + 1
			perkCmds[i] = status == "available" and desc.id
			rows[i] = {
				name = text:gsub("%(.-%)", ""):match("^%s*(.-)%s*$"),
				level = level,
				tip = desc.tooltip or "",
				status = status,
				src = "/" .. (desc.texture or "bitmaps/ui/perks/deadshot.png"),
			}
			keyParts[i] = desc.id .. status .. text
		end
	end
	local xp = spGetUnitRulesParam(currentUnitId or -1, "perk_xp") or 0
	Set("perk_button", #rows > 0)
	Set("perk_title", (model.perk and "Perk point available") or ("Pilot perks  XP " .. math.floor(xp) .. "%"))
	local key = table.concat(keyParts, ",")
	if key ~= lastPerksKey then
		lastPerksKey = key
		model.perks = PadRows("perks", rows, BlankPerk)
	end
	return #rows > 0
end

local function ClosePerks(instantly)
	perksWanted = false
	if instantly then
		perkSlide = 0
		Set("perk_open", false)
	end
end

local function TogglePerks()
	if MCLUI.IsMoveMode() then return end -- Ctrl+click moves the card
	if perksWanted then
		ClosePerks()
	elseif RefreshPerks() then
		perksWanted = true
	end
end

local function PickPerk(row)
	if MCLUI.IsMoveMode() or not perksWanted then return end
	local cmdID = perkCmds[row]
	if cmdID and currentUnitId then
		spGiveOrderToUnit(currentUnitId, cmdID, {}, {})
		ClosePerks()
	end
end

-- a press on any MCL panel: close unless it is on the window or its button
local function PerkPanelPress(x, y)
	if not perksWanted or MCLUI.IsMoveMode() then return end
	for _, id in ipairs({"perk-slide", "perk-box"}) do
		local el = document:GetElementById(id)
		if el and x >= el.absolute_left and x <= el.absolute_left + el.offset_width
		and y >= el.absolute_top and y <= el.absolute_top + el.offset_height then
			return
		end
	end
	ClosePerks()
end

local function UpdatePerkSlide(dt)
	-- presses that reach the engine were not on a panel, so they are outside
	local _, _, left, middle, right = Spring.GetMouseState()
	local down = left or middle or right
	if down and not mouseWasDown then ClosePerks() end
	mouseWasDown = down

	local target = perksWanted and 1 or 0
	if perkSlide == target then return end
	local step = (dt or 0) / PERK_SLIDE_TIME
	perkSlide = perksWanted and math.min(1, perkSlide + step) or math.max(0, perkSlide - step)
	local slide = document:GetElementById("perk-slide")
	local width = PERK_W * (1 - (1 - perkSlide) ^ 2) -- ease out
	-- left of the card, or right of it when the card sits too close to the left edge
	local dp = (MCLUI.context and MCLUI.context.dp_ratio) or 1
	local toLeft = document:GetElementById("card").absolute_left >= PERK_W * CARD_FONT * cardScale * dp
	slide:SetClass("right", not toLeft)
	slide.style.left = toLeft and "auto" or "100%"
	slide.style.right = toLeft and "100%" or "auto"
	slide.style.width = string.format("%.2fem", width)
	Set("perk_open", perkSlide > 0)
end

function widget:Initialize()
	local tempAmmoTable	= {}
	for unitDefId, unitDef in pairs(UnitDefs)do
		if unitDef.customParams and unitDef.customParams.maxammo then
			tempAmmoTable[unitDefId] =	StringToTable(unitDef.customParams.maxammo)
		end
	end

	for unitDefId,_ in pairs(UnitDefs)do
		local counter = 1
		--not all units may have ammo ratings
		if tempAmmoTable[unitDefId] then
			ammoNameCache[unitDefId] = {}
			for k,v in pairs(tempAmmoTable[unitDefId])do
				ammoNameCache[unitDefId][counter] = k
				counter = counter+1
			end
		end
	end

	MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
	if not MCLUI then
		Spring.Echo("[Unit Card] RmlUi is not available")
		widgetHandler:RemoveWidget()
		return
	end

	document, model = MCLUI.LoadDocument(RML_FILE, {
		name = MODEL_NAME,
		data = {
			visible = false,
			name = "No Mech Selected",
			parts = {},
			screen_color = CLEAR_HEX,
			warning_color = CLEAR_HEX,
			danger_color = CLEAR_HEX,
			danger_text = "",
			weapons = {},
			heat = 0, heat_color = CLEAR_HEX, excess_heat = 0,
			jump = 0, xp = 0,
			ammo = {},
			markers = {}, perk = false,
			perks = {}, perk_button = false, perk_open = false, perk_title = "",
			toggle_perks = function() TogglePerks() end,
			pick_perk = function(event, index) PickPerk((tonumber(index) or -1) + 1) end,
			toggle_weapon = function(event, index)
				local row = shownWeapons[(tonumber(index) or -1) + 1]
				if row then ToggleWeapon(row[1]) end
			end,
		},
	})
	if not document then
		widgetHandler:RemoveWidget()
		return
	end
	local card = document:GetElementById("card")
	MCLUI.OnPanelPress("unit_card_perks", PerkPanelPress)
	MCLUI.MakeDraggable(card, savedPositions, "card")
	-- Ctrl + corner grips scale the whole card; its normal size is the minimum
	SetCardScale(tonumber(savedPositions.card_scale) or 1)
	MCLUI.MakeResizable(card, {
			tl = document:GetElementById("grip-tl"), tr = document:GetElementById("grip-tr"),
			bl = document:GetElementById("grip-bl"), br = document:GetElementById("grip-br"),
		},
		function() return cardScale end, SetCardScale, savedPositions, "card")
end

local function ShowCard(show)
	Set("visible", show)
end

-- Where the weapon-group buttons go: the strip above the weapon list. Returns
-- left, top, width, height in pixels, or nil while the card is hidden.
-- Used by mcl_gui_shooter_weapon_groups.lua so the buttons move with the card.
local function GroupSlotRect()
	if not (document and model and model.visible) then return nil end
	local slot = document:GetElementById("wg-slot")
	if not slot or slot.offset_width <= 0 then return nil end
	return slot.absolute_left, slot.absolute_top, slot.offset_width, slot.offset_height, cardScale
end
WG.MCLUnitCardGroupSlot = GroupSlotRect

function widget:Shutdown()
	WG.MCLUnitCardGroupSlot = nil
	if nameFont then gl.DeleteFont(nameFont) nameFont = nil end
	if MCLUI then
		MCLUI.OnPanelPress("unit_card_perks", nil)
		MCLUI.CloseDocument(document, model and MODEL_NAME)
	end
	document, model = nil, nil
end

function widget:GetConfigData()
	return { positions = savedPositions }
end

function widget:SetConfigData(data)
	if type(data) == "table" and type(data.positions) == "table" then
		savedPositions = data.positions
	end
end

function widget:ViewResize()
	if MCLUI then MCLUI.UpdateScale() end
end

-------------------------------------------------------------------------------------
-- update
-------------------------------------------------------------------------------------
-- 2026-12 (Aidan): the unit name always fits the card. Reading the laid-out
-- width back from RmlUi lags behind style changes (sizes jittered), so the
-- text is measured with the same font through Spring's font engine instead:
-- width = GetTextWidth(name) * font px. Recomputed only when the name, the
-- card scale or the screen changes. NAME_EM matches #name in unit_card.rml.
local NAME_EM = 2.2
local NAME_ROOM = 0.85 -- share of the card width the name may use
local nameKey
local function FitName()
	local nameEl = document:GetElementById("name")
	if not nameEl then return end
	local name = tostring(model.name or "")
	local vsx = Spring.GetViewGeometry()
	local dp = (MCLUI.context and MCLUI.context.dp_ratio) or 1
	local key = name .. "|" .. cardScale .. "|" .. vsx .. "|" .. dp
	if key == nameKey then return end
	if not nameFont then
		nameFont = gl.LoadFont("LuaUI/Fonts/bt_oldstyle.ttf", 32, 0, 0)
		if not nameFont then return end
	end
	nameKey = key
	local namePx = NAME_EM * CARD_FONT * cardScale * dp
	local textW = nameFont:GetTextWidth(name) * namePx
	local room = vsx * CARD_W * cardScale / 100 * NAME_ROOM
	local fit = (textW > room and textW > 0) and (room / textW) or 1
	nameEl.style["font-size"] = string.format("%.3fem", NAME_EM * fit)
end

function widget:Update(s)
	if not model then return end
	MCLUI.Poll()
	FitName()
	UpdatePerkSlide(s)

	local health, maxHealth

	--if we have anything selected
	local currentUnits = spGetSelectedUnits()
	--if we have only 1 unit selected
	--if #currentUnits == 1 then
	--	WG.currentUnitId = currentUnits[1]
	--end
	-- 2026-12 (Aidan): the card only shows a selected unit; nothing selected
	-- empties it. With several selected it keeps the shown unit if it is still
	-- one of them, otherwise shows the first.
	if #currentUnits == 0 then
		WG.currentUnitId = nil
	elseif not (WG.currentUnitId and Spring.IsUnitSelected(WG.currentUnitId)) then
		WG.currentUnitId = currentUnits[1]
	end

	--only once, only on unit change
	if WG.currentUnitId ~= lastUnitId then
		lastUnitId			= WG.currentUnitId
		currentUnitId		= WG.currentUnitId
		currentUnitDefId	= currentUnitId and spGetUnitDefID(currentUnitId)
		local unitDef		= currentUnitDefId and UnitDefs[currentUnitDefId]
		local unitType		= unitDef and unitDef.customParams.baseclass

		if unitType then
			ShowCard(true)
			-- changes image set based on type.
			currentUnitType	= unitType
			currentPartsList	= partsList[unitType] or {}
			currentWheels		= FindWheels(currentUnitId, currentUnitDefId)
			lastPartsKey = nil
			FillCardStats()
			UpdateMarkers(currentUnitId)
			ClosePerks(true)
			RefreshPerks()
			-- a new unit starts at the top of its (scrollable) weapon list
			local list = document and document:GetElementById("weapon-list")
			if list then list.scroll_top = 0 end
		else
			ClosePerks(true)
			ShowCard(false) -- nothing (or no card-type unit) selected
		end
	-- not a new unit lets update it's stats.
	elseif currentUnitId and spGetUnitDefID(currentUnitId) then
		UpdateWeaponRows(currentUnitId, GetCurrentFrameTime())
		-- markers twice a second, like the floating icons (AURA_INTERVAL 30 frames)
		local frame = spGetGameFrame and spGetGameFrame() or 0
		if not lastMarkerFrame or frame - lastMarkerFrame >= 15 or frame < lastMarkerFrame then
			lastMarkerFrame = frame
			UpdateMarkers(currentUnitId)
			RefreshPerks()
		end
		health, maxHealth	= spGetUnitHealth(currentUnitId)
		if maxHealth and health > 0 then
			UpdateStats(health, maxHealth)
		else
			ShowCard(false)
		end
	end
end
