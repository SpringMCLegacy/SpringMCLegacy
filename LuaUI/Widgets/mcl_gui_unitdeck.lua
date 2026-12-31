function widget:GetInfo()
	return {
		name      = "Unit Deck",
		desc      = "Displays mech units.",
		author    = "Smoth",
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
local spGetGroupUnits		= Spring.GetGroupUnits
local spSendCommands		= Spring.SendCommands

local green	= { 0.0, 1.0, 0.0, 1.0}
local white	= { 1.0, 1.0, 1.0, 1.0}
local grey	= { 0.4, 0.4, 0.4, 1.0}
local darkGrey	= { 0.2, 0.2, 0.2, 1.0}
local black = { 0.0, 0.0, 0.0, 1.0}
local clear = { 0.0, 0.0, 0.0, 0.0}
local olive = { 0.25, 0.3, 0.1, 1.0}
local red = { 1.0, 0.1, 0.1, 1.0}

-- 2026-12: drawn with RmlUi (LuaUI/rml/unit_deck.rml) instead of Chili. Same
-- tabs, 2x2 tiles, clicks and double-clicks. Hold H and drag to move it.
local RML_FILE   = "LuaUI/rml/unit_deck.rml"
local MODEL_NAME = "mcl_unit_deck"
local MCLUI, document, model
local savedPositions = {}

local currentLance  = 1
local maxLance = 1
local sLance = false

-- 2026-12-28 (Aidan): the tiles show the unit's own cutout with its damage, as the
-- Unit Card does, instead of the build picture. One picture per tile.
local Doll = VFS.Include("LuaUI/rml/mcl_doll.lua", nil, VFS.ZIP)
local DAMAGE_STEP = 0.02 -- redraw a cutout when a part's health changed this much
local tileDolls = {}
local tileUnits = {} -- unit shown by each tile

-- 2026-12-28 (Aidan): the tiles look like the Mech cards of the Dropship panel
-- (dropzone.rml), with bars for health, heat and ammo in place of weight and price.
local tonShots = {} -- shots per ton by ammo type, as customParams spells it
for ammoType, shots in pairs(VFS.Include("gamedata/GameConstants.lua", nil, VFS.ZIP).ammoTypes) do
	tonShots[ammoType:lower()] = shots
end

-- what a card shows of a kind of unit: chassis, variant, tons of each ammo type
local cardInfos = {}
local function CardInfo(unitDefID)
	local info = cardInfos[unitDefID]
	if info then return info end
	local ud = UnitDefs[unitDefID]
	local cp = ud.customParams
	-- unitdefs_post.lua puts the variant behind the name
	local name, variant = ud.humanName, cp.variant or ""
	if variant ~= "" and name:sub(-#variant) == variant then name = name:sub(1, -#variant - 2) end
	info = { name = name, variant = variant, ammo = {}, tons = 0 }
	local maxAmmo = cp.maxammo and loadstring("return " .. cp.maxammo)
	for ammoType, shots in pairs(maxAmmo and maxAmmo() or {}) do
		local tons = shots / (tonShots[ammoType:lower()] or shots)
		if tons > 0 then
			info.ammo["ammo_" .. ammoType:lower()] = tons
			info.tons = info.tons + tons
		end
	end
	cardInfos[unitDefID] = info
	return info
end

-- Font size (dp) that fits the chassis name in the space right of the cutout.
local NAME_SIZE = 12.5
local NAME_RIGHT = 6

-- The cutout's box is 3:4 (Aidan, 2026-12-31: in a narrow one the big Mechs came out
-- smaller than a Locust). Its height follows the screen, so its width is set from here.
-- A tile is 8.2% x 10.2% of the screen, see #deck and LayoutTiles. All in dp.
local BOX_INSET, BOX_GAP = 5, 4 -- .tile .box and the space to the text
local function BoxWidth()
	local vsx, vsy = Spring.GetViewGeometry()
	local dp = MCLUI.context.dp_ratio
	local tileWidth, tileHeight = vsx * 0.082 / dp, vsy * 0.102 / dp
	return math.floor(math.min((tileHeight - 2 * BOX_INSET) * 0.75, tileWidth * 0.55) + 0.5), tileWidth
end

local nameFont
local function NameSize(info)
	local vsx = Spring.GetViewGeometry()
	local dp = MCLUI.context.dp_ratio
	local key = vsx .. ":" .. BoxWidth() .. ":" .. dp
	if info.sizeKey ~= key then
		info.sizeKey, info.size = key, NAME_SIZE .. "dp"
		nameFont = nameFont or gl.LoadFont("fonts/Anta-Regular.ttf", 32, 0, 0)
		if nameFont then
			local box, tileWidth = BoxWidth()
			local room = tileWidth - BOX_INSET - box - BOX_GAP - NAME_RIGHT
			local width = nameFont:GetTextWidth(info.name)
			info.size = string.format("%.1fdp", math.max(7, math.min(NAME_SIZE, room / math.max(width, 0.1))))
		end
	end
	return info.size
end

local lanceNames	= {"ALPHA", "BRAVO", "CHARLIE", "S"}
--adding reverse lookup
for k,v in pairs(lanceNames)do
	lanceNames[v]=k
end

local lances = {}
for i = 1, 4 do
	lances[i] = {}
end

-- 2026-12-23 (Aidan): tab 5 (A / AERO) shows the aerofighters. They are not a
-- lance: gui_plane_autoselect.lua keeps the list and handles the tile clicks
-- (WG.MCLAeroDeck), so lances[5] stays empty.
local AERO = 5
lances[AERO] = {}
local MAX_TILES = 15 -- same as MAX_ICONS there; more than 4 scroll sideways
local aeroCount = 0

-- unit IDs shown in the tiles of the current lance
local unitIdCache = {}

-------------------------------------------------------------------------------------
-- lance tabs: "current" (green), "available" (black) or "locked" (red)
-------------------------------------------------------------------------------------
local function LanceAvailable(lance)
	if lance == 4 then return sLance end
	if lance == AERO then return aeroCount > 0 end
	return maxLance >= lance
end

-- 2026-12 (Aidan): a disabled (locked) lance can be opened to look at its mechs
-- ("viewlocked": red tab, white text, red tint over the tiles) but nothing in it
-- can be selected, dragged, or receive a mech.
local function RefreshTabs()
	if not model then return end
	local states = {}
	for lance = 1, AERO do
		local available = LanceAvailable(lance)
		if lance == currentLance then
			states[lance] = available and "current" or "viewlocked"
		else
			states[lance] = available and "available" or "locked"
		end
	end
	model.tab_state = states
	model.locked = not LanceAvailable(currentLance)
end

-- Shift+click on a tile, as on the map: adds the unit to the selection, or takes it
-- out if it is in there. Returns true if it was added. The aerofighter tiles use it too.
local function ToggleSelected(unitID)
	local units, found = {}, false
	for _, id in ipairs(spGetSelectedUnits()) do
		if id == unitID then found = true else units[#units + 1] = id end
	end
	if not found then units[#units + 1] = unitID end
	Spring.SelectUnitArray(units)
	return not found
end

local function SelectLance(counter)
	if counter ~= currentLance then
		local strip = document and document:GetElementById("strip")
		if strip then strip.scroll_left = 0 end
		if WG.MCLAeroDeck then WG.MCLAeroDeck.Hover(nil) end
	end
	currentLance = counter
	if counter == AERO then
		if aeroCount > 0 and WG.MCLAeroDeck then WG.MCLAeroDeck.SelectAll() end
	elseif LanceAvailable(counter) then
		spSendCommands("group" .. currentLance)
		Spring.SelectUnitArray(lances[currentLance])
	end
	RefreshTabs()
end

-------------------------------------------------------------------------------------
-- Init
-------------------------------------------------------------------------------------
local MY_TEAM = Spring.GetMyTeamID()
local MECH_DEFIDS = {}

-- 2026-12: lances[n] is a list with no gaps (slot order from the C3 gadget, see
-- SetLanceOrder), so tiles always fill left to right, top to bottom.
local function CleanLance(unitID, lance)
	if not lances[lance] then return end
	for slot = #lances[lance], 1, -1 do
		if lances[lance][slot] == unitID then
			--Spring.Echo("CleanLance team:", Spring.GetMyTeamID(), "unit:", unitID, lance, "slot", slot)
			table.remove(lances[lance], slot)
		end
	end
	if lance == 4 then
		sLance = tonumber(Spring.GetTeamRulesParam(MY_TEAM, "SUPPORT_LANCE") or 0) > 0
	end
end

local function SetLance(unitID, lanceNum)
	lanceNum = tonumber(lanceNum)
	if not lanceNum or not lances[lanceNum] then return end
	for slot = 1, #lances[lanceNum] do
		if lances[lanceNum][slot] == unitID then return end -- already there
	end
	lances[lanceNum][#lances[lanceNum] + 1] = unitID
	--Spring.Echo("SetLance team:", Spring.GetMyTeamID(), "unit:", unitID, lanceNum, "slot", #lances[lanceNum])
	-- clean other lances
	if lanceNum == 4 then 
		sLance = true
		-- easy out for support lance
		return 
	end
	for lance = 1, 3 do
		if lance ~= lanceNum then
			CleanLance(unitID, lance) -- (was returning after the first other lance)
		end
	end
end

-- The C3 gadget's slot order for a lance (unitIDs, slot 1 first). Sent after
-- every change: deploys, deaths, drags and the disabled-lance fallback.
local function SetLanceOrder(lance, ...)
	lance = tonumber(lance)
	if not lance or not lances[lance] then return end
	local order = {}
	for i = 1, select("#", ...) do
		local unitID = select(i, ...)
		if unitID then order[#order + 1] = unitID end
	end
	lances[lance] = order
end

local function SetMaxLance(newMaxLance)
	maxLance = newMaxLance
	RefreshTabs()
end

local function SetSupportLance(yesOrNo)
	sLance = yesOrNo
	RefreshTabs()
end

local function EmptyTiles()
	local tiles = {}
	for i = 1, MAX_TILES do
		tiles[i] = { present = false, name = "", bars = true, hp_pct = 0, heat_pct = 0, heat_color = "#000000ff", hot = false, transported = false, selected = false,
			variant = "", name_size = NAME_SIZE .. "dp", ammo_show = false, ammo_pct = 0,
			fuel_show = false, fuel = "", count_show = false, count = "",
			left = "0%", top = "0%", width = "48%", height = "48%" }
	end
	return tiles
end

-- total ammo left, every type counted by its weight in tons
local function TileAmmo(tile, unitID, info)
	tile.ammo_show = info.tons > 0
	if info.tons == 0 then return "-" end
	local left = 0
	for param, tons in pairs(info.ammo) do
		left = left + tons * math.max(0, math.min(100, spGetUnitRulesParam(unitID, param) or 0))
	end
	tile.ammo_pct = math.ceil(left / info.tons) -- 0 only when everything is empty
	return tile.ammo_pct
end

-- heat bar of a tile: amber when cool, red when hot, blinking when the Unit Card
-- says DANGER
local function TileHeat(tile, unitID)
	local heat = math.max(0, math.min(100, spGetUnitRulesParam(unitID, "heat") or 0))
	tile.heat_pct = math.floor(heat)
	tile.heat_color = string.format("#ff%02x%02xff", math.floor(1.79 * (100 - heat)), math.floor(0.26 * (100 - heat)))
	tile.hot = (spGetUnitRulesParam(unitID, "excess_heat") or 0) > 50
	return tile.heat_pct .. (tile.hot and "!" or "")
end

-- names and the bars under health; returns a key that changes when they do
local function FillCard(tile, unitID)
	local info = CardInfo(spGetUnitDefID(unitID))
	tile.name, tile.variant, tile.name_size = info.name, info.variant, NameSize(info)
	-- a unit in a transport is selected through the transport
	tile.selected = Spring.IsUnitSelected(Spring.GetUnitTransporter(unitID) or unitID)
	return tostring(tile.selected) .. ":" .. tile.name_size .. ":" .. TileHeat(tile, unitID) .. ":" .. TileAmmo(tile, unitID, info)
end

-- Place count tiles on the strip and return its width. Up to 4 fill the deck
-- as 2 x 2 or 4 x 1; the rest carry on in extra columns to the right, and the
-- strip scrolls sideways (#strip in unit_deck.rml).
local function LayoutTiles(tiles, count, row)
	local visible = row and 4 or 2
	local cols = visible
	if count > 4 then
		cols = row and count or 2 + math.ceil((count - 4) / 2)
	end
	for i = 1, count do
		local col, line = i - 1, 0
		if not row then
			if i <= 4 then
				col, line = (i - 1) % 2, math.floor((i - 1) / 2)
			else
				col, line = 2 + math.floor((i - 5) / 2), (i - 5) % 2
			end
		end
		local tile = tiles[i]
		tile.left = string.format("%.3f%%", (col + 0.02) * 100 / cols)
		tile.width = string.format("%.3f%%", 96 / cols)
		tile.top = (line == 0) and "2%" or "50%"
		tile.height = row and "96%" or "48%"
	end
	return string.format("%.3f%%", cols * 100 / visible)
end

-- Two rows of two <-> one row of four. The deck keeps its bottom-right corner
-- where it is (it lives in the bottom-right of the screen by default).
-- Sizes match #deck / #deck.row in unit_deck.rml (fractions of the screen).
local DECK_SIZE = { grid = {0.171, 0.25}, row = {0.342, 0.14375} }
local function ToggleRows()
	if not model then return end
	local deck = document and document:GetElementById("deck")
	local row = not model.single_row
	if deck then
		local vsx, vsy = Spring.GetViewGeometry()
		local right = deck.absolute_left + deck.offset_width
		local bottom = deck.absolute_top + deck.offset_height
		local size = row and DECK_SIZE.row or DECK_SIZE.grid
		local x = math.max(0, math.min(vsx - size[1] * vsx, right - size[1] * vsx))
		local y = math.max(0, math.min(vsy - size[2] * vsy, bottom - size[2] * vsy))
		deck.style.left = string.format("%dpx", math.floor(x + 0.5))
		deck.style.top = string.format("%dpx", math.floor(y + 0.5))
		deck.style.right = "auto"
		deck.style.bottom = "auto"
		savedPositions.deck = { x / vsx, y / vsy }
	end
	model.single_row = row
	savedPositions.deck_row = row
end

-------------------------------------------------------------------------------------
-- 2026-12 (Aidan): drag a mech tile to another slot of its lance, or onto the
-- Alpha/Bravo/Charlie tab of another enabled lance to move it there for real.
-- The C3 gadget (outpost_c3Array.lua RecvLuaMsg) makes the change and sends the
-- new order back. Disabled lances can't be dragged from or into; S is left out.
-------------------------------------------------------------------------------------
local tileDrag -- { unitID, el, mx, my }
local dragEndTimer

local function InRect(el, x, y)
	if not el then return false end
	local l, t = el.absolute_left, el.absolute_top
	return x >= l and x < l + el.offset_width and y >= t and y < t + el.offset_height
end

-- where a tile dropped at (x, y) goes: lance, slot (nil = nowhere)
local function DropTarget(x, y)
	for lance = 1, 3 do
		if lance ~= currentLance and InRect(document:GetElementById("tab" .. lance), x, y) then
			return lance, #lances[lance] + 1
		end
	end
	local area = document:GetElementById("lance")
	if InRect(area, x, y) then
		local fx = (x - area.absolute_left) / area.offset_width
		local fy = (y - area.absolute_top) / area.offset_height
		local slot
		if model.single_row then
			slot = math.floor(fx * 4) + 1
		else
			slot = math.floor(fy * 2) * 2 + math.floor(fx * 2) + 1
		end
		slot = math.max(1, math.min(slot, 4, #lances[currentLance]))
		return currentLance, slot
	end
end

local function DropAllowed(lance)
	if not lance or not LanceAvailable(lance) then return false end
	return lance == currentLance or #lances[lance] < 4
end

local function MarkTabs(target)
	for lance = 1, 3 do
		local tab = document:GetElementById("tab" .. lance)
		if tab then
			tab:SetClass("drop-ok", lance == target and lance ~= currentLance and DropAllowed(lance))
			tab:SetClass("drop-no", lance == target and lance ~= currentLance and not DropAllowed(lance))
		end
	end
end

local function TileOf(el)
	while el and not el:IsClassSet("tile") do
		if el:IsClassSet("mcl-hud") then return nil end
		el = el.parent_node
	end
	return el
end

local function DragRecent()
	return tileDrag or (dragEndTimer and Spring.DiffTimers(Spring.GetTimer(), dragEndTimer) < 0.3)
end

local function SetupTileDrag()
	local area = document:GetElementById("lance")
	if not area then return end
	area:AddEventListener("dragstart", function(event)
		local tile = TileOf(event.target_element)
		if not tile then return end
		event:StopPropagation() -- the deck itself only moves with H
		local index = tonumber(tile:GetAttribute("slot"))
		local unitID = index and lances[currentLance][index + 1]
		if MCLUI.IsMoveMode() or currentLance > 3 or not LanceAvailable(currentLance) or not unitID then return end
		local p = event.parameters
		tileDrag = { unitID = unitID, el = tile, mx = p.mouse_x, my = p.mouse_y }
		tile:SetClass("dragging", true)
	end, false)
	area:AddEventListener("drag", function(event)
		event:StopPropagation()
		if not tileDrag then return end
		local p = event.parameters
		tileDrag.el.style.transform = string.format("translate(%dpx, %dpx)", p.mouse_x - tileDrag.mx, p.mouse_y - tileDrag.my)
		MarkTabs((DropTarget(p.mouse_x, p.mouse_y)))
	end, false)
	area:AddEventListener("dragend", function(event)
		event:StopPropagation()
		if not tileDrag then return end
		local p = event.parameters
		local drag = tileDrag
		tileDrag = nil
		dragEndTimer = Spring.GetTimer()
		drag.el.style.transform = nil
		drag.el:SetClass("dragging", false)
		MarkTabs(nil)
		local lance, slot = DropTarget(p.mouse_x, p.mouse_y)
		if not DropAllowed(lance) then return end
		if lance == currentLance and lances[lance][slot] == drag.unitID then return end
		Spring.SendLuaRulesMsg(string.format("mcl_lance_move:%d:%d:%d", drag.unitID, lance, slot))
	end, false)
end

function widget:Initialize()
	MY_TEAM = Spring.GetMyTeamID()
	for unitDefID, ud in pairs(UnitDefs) do
		if ud.customParams.baseclass == "mech" then
			MECH_DEFIDS[unitDefID] = true
		end
	end
	WG.MECH_DEFIDS = MECH_DEFIDS -- make available to other widgets
		
	widgetHandler:RegisterGlobal('SetLance', SetLance)
	widgetHandler:RegisterGlobal('CleanLance', CleanLance)
	widgetHandler:RegisterGlobal('SetMaxLance', SetMaxLance)
	widgetHandler:RegisterGlobal('SetSupportLance', SetSupportLance)
	widgetHandler:RegisterGlobal('SetLanceOrder', SetLanceOrder)

	MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
	if not MCLUI then
		Spring.Echo("[Unit Deck] RmlUi is not available")
		widgetHandler:RemoveWidget()
		return
	end

	document, model = MCLUI.LoadDocument(RML_FILE, {
		name = MODEL_NAME,
		data = {
			tab_state = {"current", "locked", "locked", "locked", "locked"},
			aero = false, -- the aerofighter tab is open
			strip_width = "100%",
			locked = false,
			tiles = EmptyTiles(),
			box_width = "75dp", text_left = "84dp",
			single_row = savedPositions.deck_row == true,
			toggle_rows = function()
				ToggleRows()
			end,
			select_lance = function(event, lance)
				SelectLance(tonumber(lance) or 1)
			end,
			view_lance = function()
				if not LanceAvailable(currentLance) then return end
				spSendCommands("viewselection")
			end,
			select_unit = function(event, index)
				if currentLance == AERO then return end -- see aero_press/aero_release
				local unitID = unitIdCache[(tonumber(index) or 0) + 1]
				if not unitID or MCLUI.IsMoveMode() or DragRecent() or not LanceAvailable(currentLance) then return end
				-- a mech riding in a dropship is selected through its transport
				local transport = Spring.GetUnitTransporter(unitID)
				local _, _, _, shift = Spring.GetModKeyState()
				if shift then
					if ToggleSelected(transport or unitID) then WG.currentUnitId = unitID end
					return
				end
				WG.currentUnitId = unitID
				spSendCommands("selectunits clear +" .. (transport or WG.currentUnitId))
			end,
			track_unit = function()
				local _, _, _, shift = Spring.GetModKeyState()
				if shift or DragRecent() or not LanceAvailable(currentLance) then return end
				spSendCommands("viewselection")
				spSendCommands("track")
			end,
			-- aerofighter tiles: left selects (Shift adds), middle also moves the camera
			aero_press = function(event, index)
				if currentLance ~= AERO or not WG.MCLAeroDeck then return end
				WG.MCLAeroDeck.Press(index, event.parameters.button)
			end,
			aero_release = function(event, index)
				if currentLance ~= AERO or not WG.MCLAeroDeck or MCLUI.IsMoveMode() then return end
				WG.MCLAeroDeck.Release(index, event.parameters.button, ToggleSelected)
			end,
			aero_hover = function(event, index)
				if currentLance == AERO and WG.MCLAeroDeck then WG.MCLAeroDeck.Hover(index) end
			end,
			aero_unhover = function(event, index)
				if WG.MCLAeroDeck then WG.MCLAeroDeck.Unhover(index) end
			end,
		},
	})
	if not document then
		widgetHandler:RemoveWidget()
		return
	end
	-- the deck got wider on 2026-12-31 (was 15% / 30%): a spot saved before that moves
	-- left once, so that the right edge stays where it was
	if savedPositions.deck and not savedPositions.deck_wide then
		local row = savedPositions.deck_row == true
		savedPositions.deck[1] = math.max(0, savedPositions.deck[1] - (row and 0.042 or 0.021))
	end
	savedPositions.deck_wide = true
	MCLUI.MakeDraggable(document:GetElementById("deck"), savedPositions, "deck")
	SetupTileDrag()
	-- the mouse wheel scrolls the tiles sideways when there are more than fit
	local strip = document:GetElementById("strip")
	if strip then
		strip:AddEventListener("mousescroll", function(event)
			local p = event.parameters
			local delta = (p.wheel_delta_y or 0) + (p.wheel_delta_x or 0)
			event:StopPropagation()
			strip.scroll_left = strip.scroll_left + delta * strip.client_width * 0.25
		end, false)
	end
	RefreshTabs()
end

function widget:Shutdown()
	widgetHandler:DeregisterGlobal('SetLance')
	widgetHandler:DeregisterGlobal('CleanLance')
	widgetHandler:DeregisterGlobal('SetMaxLance')
	widgetHandler:DeregisterGlobal('SetSupportLance')
	widgetHandler:DeregisterGlobal('SetLanceOrder')
	if MCLUI then
		MCLUI.CloseDocument(document, model and MODEL_NAME)
	end
	document, model = nil, nil
	for _, pic in pairs(tileDolls) do Doll.FreePicture(pic) end
	tileDolls = {}
	Doll.Free()
	if nameFont then gl.DeleteFont(nameFont) nameFont = nil end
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
-- function updates lance preview of units for the currently displayed lance
-------------------------------------------------------------------------------------
local lastTilesKey
local shownBox

local function ShowTiles(tiles, count, key)
	key = currentLance .. "|" .. tostring(model.single_row) .. "|" .. key
	if key == lastTilesKey then return end
	lastTilesKey = key
	model.strip_width = LayoutTiles(tiles, count, model.single_row)
	model.tiles = tiles
	model.aero = currentLance == AERO
end

local function UpdateAeros()
	local icons, count, key = {}, 0, ""
	if WG.MCLAeroDeck then icons, count, key = WG.MCLAeroDeck.Get() end
	count = math.min(count, MAX_TILES)
	if (count > 0) ~= (aeroCount > 0) then
		aeroCount = count
		RefreshTabs() -- the tab is red while there are no aircraft
	end
	aeroCount = count
	if currentLance ~= AERO then return end
	if count == 0 and WG.MCLAeroDeck then WG.MCLAeroDeck.Hover(nil) end
	local tiles = EmptyTiles()
	tileUnits = {}
	for i = 1, count do
		local icon, tile = icons[i], tiles[i]
		tile.present = true
		tile.bars, tile.hp_pct = icon.hp_show, icon.hp_pct -- a stack has no bars
		tileUnits[i] = icon.unitID
		if spGetUnitDefID(icon.unitID) then key = key .. "," .. FillCard(tile, icon.unitID) end
		tile.ammo_show = tile.ammo_show and tile.bars
		tile.fuel_show, tile.fuel = icon.fuel_show, icon.fuel
		tile.count_show, tile.count = icon.count_show, icon.count
	end
	ShowTiles(tiles, count, key)
end

local function updateLance()
	local groupUnits = lances[currentLance] -- spGetGroupUnits(currentLance)
	local tiles = EmptyTiles()
	local keyParts = {}
	for unitNumber = 1, MAX_TILES do
		unitIdCache[unitNumber] = nil
	end
	tileUnits = {}
	
	-- update all the units in the lance, ensure they have some health
	for unitNumber,unitId in ipairs(groupUnits)do
		if unitNumber <= MAX_TILES then
			local unitDefId		= spGetUnitDefID(unitId)
			local currentDef 	= UnitDefs[unitDefId]
			
			unitIdCache[unitNumber] = unitId
			
			if currentDef then
				local health, maxHealth	= spGetUnitHealth(unitId)
				health, maxHealth = health or 0, maxHealth or 1
				local tile = tiles[unitNumber]
				tile.present = true
				tile.hp_pct = math.floor(health/maxHealth*100)
				tileUnits[unitNumber] = unitId
				tile.transported = Spring.GetUnitTransporter(unitId) and true or false
				keyParts[#keyParts + 1] = unitNumber .. ":" .. unitDefId .. ":" .. tile.hp_pct .. ":" .. FillCard(tile, unitId) .. ":" .. tostring(tile.transported)
			end
			-- else: just a catch all, this was happening after a unit was dead/removed
		else
			local unitDefId		= spGetUnitDefID(unitId)
			local currentDef 	= UnitDefs[unitDefId]
			if unitDefId and currentDef then
				Spring.Echo("you have more than the lance supports in group #" .. currentLance, unitNumber, currentDef.name)
			end
		end
	end

	-- only touch the document when something shown actually changed
	ShowTiles(tiles, math.min(#groupUnits, MAX_TILES), table.concat(keyParts, ","))
end

-------------------------------------------------------------------------------------
-- update
-------------------------------------------------------------------------------------
function widget:Update()
	if not model then return end
	MCLUI.Poll()
	local box = BoxWidth()
	if box ~= shownBox then
		shownBox = box
		model.box_width, model.text_left = box .. "dp", BOX_INSET + box + BOX_GAP .. "dp"
	end
	UpdateAeros()
	if currentLance ~= AERO then updateLance() end
end

-- the cutouts: made here because the engine only allows rendering in a draw call-in
function widget:DrawScreen()
	if not document then return end
	for i, unitID in pairs(tileUnits) do
		local el = document:GetElementById("doll" .. i)
		local health, maxHealth = spGetUnitHealth(unitID)
		if el and health and maxHealth > 0 then
			local pic = tileDolls[i] or { flat = true }
			tileDolls[i] = pic
			if pic.unitID ~= unitID then Doll.Build(pic, unitID) end
			Doll.UpdateHealth(pic, health / maxHealth, DAMAGE_STEP)
			Doll.Draw(pic, el)
		end
	end
end

function widget:PlayerChanged()
	local teamID = Spring.GetMyTeamID()
	if teamID ~= MY_TEAM then
		MY_TEAM = teamID
		-- proceed to rebuild the deck
		local allTheUnits = Spring.GetTeamUnitsSorted(teamID)
		local mechsToLance = {}
		for unitDefID, unitTable in pairs(allTheUnits) do
			if unitDefID and MECH_DEFIDS[unitDefID] then
				for _, unitID in pairs(unitTable) do
					mechsToLance[unitID] = true
				end
			end
		end
		-- first delete all existing lances
		for i = 1, 3 do
			lances[i] = {}
		end
		-- then rebuild using the rules params, in slot order
		local sorted = {}
		for mechID in pairs(mechsToLance) do
			sorted[#sorted + 1] = mechID
		end
		local function SlotOf(id) return tonumber(spGetUnitRulesParam(id, "LANCE_SLOT")) or 99 end
		table.sort(sorted, function(a, b)
			local sa, sb = SlotOf(a), SlotOf(b)
			if sa ~= sb then return sa < sb end
			return a < b
		end)
		for _, mechID in ipairs(sorted) do
			SetLance(mechID, spGetUnitRulesParam(mechID, "LANCE"))
		end
		maxLance = tonumber(Spring.GetTeamRulesParam(teamID, "LANCES") or 1) -- unset for a side without any yet
		SetMaxLance(maxLance)
		sLance = (tonumber(Spring.GetTeamRulesParam(teamID, "SUPPORT_LANCE") or 0)) > 0
		SetSupportLance(sLance)
	end
end