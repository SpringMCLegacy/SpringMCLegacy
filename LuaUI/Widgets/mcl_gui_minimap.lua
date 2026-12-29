function widget:GetInfo()
	return {
		name      = "MCL Minimap",
		desc      = "Minimap panel: map on a hex background, mouse wheel zoom, time, ambient temperature",
		author    = "SpringMCLegacy",
		date      = "2026-12-28",
		license   = "GNU GPL v2",
		layer     = -10, -- its clicks come before those of the widgets that act on the ground
		enabled   = true,
		handler   = true, -- for widgetHandler:CommandNotify, see GiveOrder
	}
end

-- The panel (LuaUI/rml/minimap.rml) is the frame and the row with the time and the ambient
-- temperature (which were in mcl_gui_ticketCounter.lua). The map in it is still the engine's own
-- minimap, so icons, fog of war, sensor rings and the DrawInMiniMap call-ins work as before.
-- The engine runs it in "slave mode": it keeps the picture up to date and this widget draws it.
-- That also takes away the engine's frame and its move, resize, minimize and maximize buttons.
--
-- Mouse wheel over the panel: zoom at the pointer. Middle button: the camera goes there.
-- Showing the whole map, the engine handles left and right clicks as it always did. It can't
-- handle them for a part of the map, so zoomed in this widget selects units and gives orders.
--
-- While zoomed, the engine's picture has to be as large as the whole map at that zoom to be
-- sharp. The engine only gets that size while it renders the picture (DrawGenesis to
-- DrawWorldPreUnit); the rest of the time its minimap is where the panel is on screen.

local RML_FILE = "LuaUI/rml/minimap.rml"
local MODEL_NAME = "mcl_minimap"

local MAX_ZOOM = 5
local ZOOM_STEP = 1.25
local CLICK_RADIUS = 8 -- dp, how far from its icon a unit can be clicked while zoomed
local DRAG_START = 4   -- px
local MAX_TEMP = 150   -- degrees from the blue to the red end of the temperature's colour

local HEX_TEXTURE = "bitmaps/maphex.png" -- as behind the Mechs in the Dropship panel; repeats seamlessly
local HEX_ASPECT = 1076 / 1254
local HEX_TILE = 144   -- dp, width of the picture (8 hexagons)
local HEX_SHADE = 0.4  -- brightness, 1 = as in the picture

local MAP_X, MAP_Z = Game.mapSizeX, Game.mapSizeZ

local MCLUI, document, model
local config = { positions = {} }

local vsx, vsy = Spring.GetViewGeometry()
local panel, inner      -- on screen, in px from the bottom left: {x, y, w, h}; inner is without the frame
local zoom = 1
local centreX, centreZ = 0.5, 0.5 -- what is in the middle of the panel, as fractions of the map
local map = { x = 0, y = 0, w = 1, h = 1 } -- the whole map at this zoom, in px on screen
local drag              -- the press being handled: {button, x, y, ...}

local floor, max, min, sqrt = math.floor, math.max, math.min, math.sqrt

--------------------------------------------------------------------------------
-- Geometry
--------------------------------------------------------------------------------

local function ReadRect(element)
	local w, h = element.offset_width or 0, element.offset_height or 0
	if w < 2 or h < 2 then return nil end -- no layout yet
	local left, top = floor(element.absolute_left + 0.5), floor(element.absolute_top + 0.5)
	local right, bottom = floor(element.absolute_left + w + 0.5), floor(element.absolute_top + h + 0.5)
	return { x = left, y = vsy - bottom, w = right - left, h = bottom - top }
end

local function Inside(rect, x, y)
	return rect and x >= rect.x and x < rect.x + rect.w and y >= rect.y and y < rect.y + rect.h
end

-- size of the whole map in the panel at zoom 1
local function FitSize()
	local scale = min(inner.w / MAP_X, inner.h / MAP_Z)
	return MAP_X * scale, MAP_Z * scale
end

-- one axis: where the map starts, counted from the edge of the panel
local function Offset(size, room, centre)
	if size <= room then return (room - size) / 2 end
	return max(room - size, min(0, room / 2 - centre * size))
end

local function PlaceMap()
	local fitW, fitH = FitSize()
	-- the engine can't make its picture larger than the screen
	zoom = max(1, min(zoom, MAX_ZOOM, vsx / fitW, vsy / fitH))
	map.w, map.h = floor(fitW * zoom + 0.5), floor(fitH * zoom + 0.5)
	map.x = inner.x + floor(Offset(map.w, inner.w, centreX) + 0.5)
	map.y = inner.y + inner.h - floor(Offset(map.h, inner.h, centreZ) + 0.5) - map.h
	-- at the edge of the map the panel can't be centred on the wanted spot: keep where it really is
	centreX = (inner.x + inner.w / 2 - map.x) / map.w
	centreZ = (map.y + map.h - inner.y - inner.h / 2) / map.h
end

local function Zoomed()
	return zoom > 1
end

local function SetEngineRect(x, y, w, h)
	local ex, ey, ew, eh = Spring.GetMiniMapGeometry()
	if ex ~= x or ey ~= y or ew ~= w or eh ~= h then gl.ConfigMiniMap(x, y, w, h) end
end

-- where the engine takes clicks for its minimap, and what it tells other widgets
local function SetEngineToScreen()
	local rect = Zoomed() and inner or map
	SetEngineRect(rect.x, rect.y, rect.w, rect.h)
end

local function ToWorld(x, y)
	local fx = max(0, min(1, (x - map.x) / map.w))
	local fz = max(0, min(1, (map.y + map.h - y) / map.h))
	return fx * MAP_X, fz * MAP_Z
end

local function ToScreen(x, z)
	return map.x + x / MAP_X * map.w, map.y + map.h - z / MAP_Z * map.h
end

--------------------------------------------------------------------------------
-- Selecting and ordering while zoomed
--------------------------------------------------------------------------------

local function UnitAt(x, y, allegiance)
	local mx, mz = ToWorld(x, y)
	local radius = CLICK_RADIUS * MCLUI.context.dp_ratio * MAP_X / map.w
	local best, bestDist
	-- only gives units this player can see or has on radar
	for _, unitID in ipairs(Spring.GetUnitsInCylinder(mx, mz, radius, allegiance) or {}) do
		local ux, _, uz = Spring.GetUnitPosition(unitID)
		if ux and not Spring.GetUnitNoSelect(unitID) and not Spring.GetUnitNoMinimap(unitID) then
			local dist = (ux - mx) ^ 2 + (uz - mz) ^ 2
			if not best or dist < bestDist then best, bestDist = unitID, dist end
		end
	end
	return best
end

local function Select(x, y)
	local _, _, _, shift = Spring.GetModKeyState()
	local _, _, fullSelect = Spring.GetSpectatingState()
	local allegiance = fullSelect and Spring.ALL_UNITS or Spring.MY_UNITS
	local units = {}
	if drag.moved then
		local x1, z1 = ToWorld(drag.x, drag.y)
		local x2, z2 = ToWorld(x, y)
		for _, unitID in ipairs(Spring.GetUnitsInRectangle(min(x1, x2), min(z1, z2), max(x1, x2), max(z1, z2), allegiance)) do
			if not Spring.GetUnitNoSelect(unitID) then units[#units + 1] = unitID end
		end
	else
		units[1] = UnitAt(x, y, allegiance)
	end
	Spring.SelectUnitArray(units, shift)
end

local function GiveOrder(cmdID, params, right)
	local alt, ctrl, meta, shift = Spring.GetModKeyState()
	if Spring.GetInvertQueueKey() then shift = not shift end
	local coded = (alt and CMD.OPT_ALT or 0) + (ctrl and CMD.OPT_CTRL or 0) + (meta and CMD.OPT_META or 0)
		+ (shift and CMD.OPT_SHIFT or 0) + (right and CMD.OPT_RIGHT or 0)
	local options = { coded = coded, alt = alt, ctrl = ctrl, meta = meta, shift = shift, right = right or false }
	-- Spring.GiveOrder doesn't ask the widgets, a click in the world does
	if not widgetHandler:CommandNotify(cmdID, params, options) then
		Spring.GiveOrder(cmdID, params, coded)
	end
	return shift
end

local TAKES_UNIT = {
	[CMDTYPE.ICON_UNIT] = true, [CMDTYPE.ICON_UNIT_OR_MAP] = true, [CMDTYPE.ICON_UNIT_OR_AREA] = true,
	[CMDTYPE.ICON_UNIT_FEATURE_OR_AREA] = true, [CMDTYPE.ICON_UNIT_OR_RECTANGLE] = true,
}
local TAKES_AREA = {
	[CMDTYPE.ICON_AREA] = true, [CMDTYPE.ICON_UNIT_OR_AREA] = true, [CMDTYPE.ICON_UNIT_FEATURE_OR_AREA] = true,
}

local function DragRadius(x, y)
	if not drag.moved then return 0 end
	return sqrt((x - drag.x) ^ 2 + (y - drag.y) ^ 2) * MAP_X / map.w
end

-- the command picked from the order menu or by hotkey, for the spot where the button went down
local function GiveActiveCommand(x, y)
	local index, cmdID, cmdType = Spring.GetActiveCommand()
	if cmdID ~= drag.cmdID then return end
	local wx, wz = ToWorld(drag.x, drag.y)
	local params = { wx, Spring.GetGroundHeight(wx, wz), wz }
	local unitID = TAKES_UNIT[cmdType] and not drag.moved and UnitAt(x, y)
	if unitID then
		params = { unitID }
	elseif cmdType == CMDTYPE.ICON_UNIT or cmdType == CMDTYPE.ICON_UNIT_OR_RECTANGLE then
		return
	elseif TAKES_AREA[cmdType] then
		params[4] = DragRadius(x, y)
	elseif cmdID < 0 then
		local facing = Spring.GetBuildFacing()
		params = { Spring.Pos2BuildPos(-cmdID, params[1], params[2], params[3], facing) }
		params[4] = facing
	end
	if not GiveOrder(cmdID, params) then Spring.SetActiveCommand(nil) end
end

-- what a right click there does: attack an enemy, guard a friend, else move
local function DefaultCommand(x, y)
	if Spring.GetSelectedUnitsCount() == 0 then return end
	local unitID = UnitAt(x, y)
	if unitID then
		local cmdID = Spring.IsUnitAllied(unitID) and CMD.GUARD or CMD.ATTACK
		if Spring.GetCmdDescIndex(cmdID) then return cmdID, { unitID } end
	end
	if Spring.GetCmdDescIndex(CMD.MOVE) then
		local wx, wz = ToWorld(x, y)
		return CMD.MOVE, { wx, Spring.GetGroundHeight(wx, wz), wz }
	end
end

--------------------------------------------------------------------------------
-- Mouse
--------------------------------------------------------------------------------

local function MoveCamera(x, y)
	local wx, wz = ToWorld(x, y)
	Spring.SetCameraTarget(wx, Spring.GetGroundHeight(wx, wz), wz, 0)
end

local function OnMap(x, y)
	return Inside(inner, x, y) and Inside(map, x, y)
end

function widget:IsAbove(x, y)
	if not Inside(panel, x, y) or Spring.IsGUIHidden() then return false end
	return Zoomed() or not OnMap(x, y) -- else it is the engine's
end

function widget:GetTooltip(x, y)
	-- never empty: the engine would look the text up for its own, not zoomed minimap
	if not OnMap(x, y) then return " " end
	local unitID = UnitAt(x, y)
	if unitID then return Spring.GetUnitTooltip(unitID) end
	local wx, wz = ToWorld(x, y)
	return string.format("Pos %d %d Elevation %d", wx, wz, Spring.GetGroundHeight(wx, wz)) -- as the engine's
end

function widget:MouseWheel(up, value)
	local x, y = Spring.GetMouseState()
	if not Inside(panel, x, y) or Spring.IsGUIHidden() then return false end
	if drag then return true end
	local wx, wz = ToWorld(x, y)
	zoom = max(1, zoom * (up and ZOOM_STEP or 1 / ZOOM_STEP))
	if zoom < 1.01 then zoom = 1 end
	PlaceMap() -- for the new size; the spot under the pointer then goes back under the pointer
	centreX = wx / MAP_X + (inner.x + inner.w / 2 - x) / map.w
	centreZ = wz / MAP_Z + (y - inner.y - inner.h / 2) / map.h
	PlaceMap()
	SetEngineToScreen()
	return true
end

function widget:MousePress(x, y, button)
	if drag then return true end -- a second button during a drag
	if not Inside(panel, x, y) or Spring.IsGUIHidden() then return false end
	if not OnMap(x, y) then return true end -- frame or black bar, don't click what is behind it
	if button == 2 then
		drag = { button = 2 }
		MoveCamera(x, y)
		return true
	end
	if not Zoomed() then return false end -- the engine's
	local _, activeID = Spring.GetActiveCommand()
	if button == 1 then
		drag = { button = 1, x = x, y = y, cmdID = activeID }
	elseif button == 3 then
		if activeID then
			Spring.SetActiveCommand(nil)
		else
			local cmdID, params = DefaultCommand(x, y)
			if cmdID then GiveOrder(cmdID, params, true) end
		end
	end
	return true
end

function widget:MouseMove(x, y, dx, dy, button)
	if not drag then return end
	if drag.button == 2 then
		if OnMap(x, y) then MoveCamera(x, y) end
	elseif not drag.moved then
		drag.moved = max(math.abs(x - drag.x), math.abs(y - drag.y)) >= DRAG_START
	end
end

function widget:MouseRelease(x, y, button)
	if drag and button == drag.button then
		if button == 1 then
			x = max(inner.x, min(inner.x + inner.w - 1, x))
			y = max(inner.y, min(inner.y + inner.h - 1, y))
			if drag.cmdID then GiveActiveCommand(x, y) else Select(x, y) end
		end
		drag = nil
	end
	return -1
end

--------------------------------------------------------------------------------
-- Time and temperature
--------------------------------------------------------------------------------

local function Set(key, value)
	if model[key] ~= value then model[key] = value end
end

local function TempColour(temp)
	local function Channel(value) return floor(max(0, min(1, value)) * 255) end
	local warmth = max(temp + 50, 0)
	-- never below 0.35: pure dark blue can't be read on the dark panel
	return string.format("#%02x%02x%02xff", Channel(max(0.35, warmth / MAX_TEMP)),
		Channel(max(0.35, temp > 0 and (MAX_TEMP - temp) / MAX_TEMP or 0)), Channel(max(0.35, (MAX_TEMP - warmth) / MAX_TEMP)))
end

local function UpdateReadouts()
	local secs = floor(Spring.GetGameSeconds())
	Set("time", string.format("%d:%02d:%02d", floor(secs / 3600), floor(secs / 60) % 60, secs % 60))
	local temp = tonumber(Spring.GetGameRulesParam("MAP_TEMP_AMBIENT") or 20)
	Set("temp", temp .. " °C")
	Set("temp_color", TempColour(temp))
end

--------------------------------------------------------------------------------
-- Call-ins
--------------------------------------------------------------------------------

function widget:Initialize()
	MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
	if MCLUI then
		document, model = MCLUI.LoadDocument(RML_FILE, {
			name = MODEL_NAME,
			data = { time = "0:00:00", temp = "", temp_color = "#ffffffff" },
		})
	end
	if not document then
		Spring.Echo("[MCL Minimap] no panel, the engine's minimap stays as it is")
		widgetHandler:RemoveWidget(widget)
		return
	end
	MCLUI.MakeDraggable(document:GetElementById("minimap"), config.positions, "minimap")
	gl.SlaveMiniMap(true)
end

function widget:Update()
	if not document then return end
	MCLUI.Poll()
	UpdateReadouts()
	local newInner = ReadRect(document:GetElementById("map"))
	if not newInner then return end
	inner = newInner
	panel = ReadRect(document:GetElementById("minimap"))
	-- the overview camera and old key bindings still minimize or maximize it
	local _, _, _, _, minimized, maximized = Spring.GetMiniMapGeometry()
	if minimized then Spring.SendCommands("minimap minimize 0") end
	if maximized then Spring.SendCommands("minimap maximize 0") end
	PlaceMap()
	SetEngineToScreen()
end

function widget:DrawGenesis()
	if inner and Zoomed() then SetEngineRect(0, 0, map.w, map.h) end
end

function widget:DrawWorldPreUnit()
	if inner and Zoomed() then SetEngineToScreen() end
end

local function DrawDrag()
	local x, y = Spring.GetMouseState()
	if not drag.cmdID then
		gl.Color(1, 1, 1, 0.8)
		gl.PolygonMode(GL.FRONT_AND_BACK, GL.LINE)
		gl.Rect(drag.x, drag.y, x, y)
		gl.PolygonMode(GL.FRONT_AND_BACK, GL.FILL)
		return
	end
	local _, _, cmdType = Spring.GetActiveCommand()
	if TAKES_AREA[cmdType] then
		local radius = DragRadius(x, y) * map.w / MAP_X
		gl.Color(1, 0.7, 0.1, 0.8)
		gl.BeginEnd(GL.LINE_LOOP, function()
			for i = 0, 31 do
				local a = i * math.pi / 16
				gl.Vertex(drag.x + math.cos(a) * radius, drag.y + math.sin(a) * radius)
			end
		end)
	end
end

-- shows behind the readouts, and beside the map where its shape differs from the panel's
local function DrawBackground()
	local x2, y2 = inner.x + inner.w, inner.y + inner.h
	local margin = panel.x + panel.w - x2 -- the frame, the same on every side
	-- a little under the frame, so nothing shows through between them
	local x1, y1 = inner.x - 1, panel.y + margin - 1
	x2, y2 = x2 + 1, y2 + 1
	local tile = HEX_TILE * MCLUI.context.dp_ratio
	gl.Color(HEX_SHADE, HEX_SHADE, HEX_SHADE, 1)
	gl.Texture(HEX_TEXTURE)
	gl.TexRect(x1, y1, x2, y2, 0, 0, (x2 - x1) / tile, (y2 - y1) / (tile * HEX_ASPECT))
	gl.Texture(false)
end

function widget:DrawScreen()
	if not inner then return end
	DrawBackground()

	-- the engine clips its part of the drawing (camera outline, markers) to its own rectangle
	gl.Scissor(inner.x, inner.y, inner.w, inner.h)
	gl.PushMatrix()
	gl.Translate(map.x, map.y, 0)
	gl.Scale(map.w, map.h, 1)
	gl.Color(1, 1, 1, 1)
	gl.DrawMiniMap(false)
	gl.PopMatrix()

	if drag and drag.moved then
		gl.Scissor(inner.x, inner.y, inner.w, inner.h)
		gl.Texture(false)
		DrawDrag()
	end
	gl.Scissor(false)
	gl.Color(1, 1, 1, 1)

	-- the engine shows the right pointer for its own minimap only
	if Zoomed() and Spring.GetSelectedUnitsCount() > 0 then
		local x, y = Spring.GetMouseState()
		if OnMap(x, y) and not MCLUI.IsAbove() then
			local index, activeID = Spring.GetActiveCommand()
			if not activeID then index = Spring.GetCmdDescIndex(DefaultCommand(x, y) or CMD.MOVE) end
			local desc = index and Spring.GetActiveCmdDesc(index)
			if desc then Spring.SetMouseCursor(desc.cursor or desc.name) end
		end
	end
end

function widget:ViewResize()
	vsx, vsy = Spring.GetViewGeometry()
	if MCLUI then MCLUI.UpdateScale() end
end

function widget:GetConfigData()
	return config
end

function widget:SetConfigData(data)
	if type(data) == "table" and type(data.positions) == "table" then config.positions = data.positions end
end

function widget:Shutdown()
	if not document then return end
	MCLUI.CloseDocument(document, MODEL_NAME)
	document, model = nil, nil
	gl.SlaveMiniMap(false)
	Spring.SendCommands("minimap geometry " .. Spring.GetConfigString("MiniMapGeometry", "2 2 200 200"))
end
