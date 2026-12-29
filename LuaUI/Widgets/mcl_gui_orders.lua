function widget:GetInfo()
	return {
		name      = "MCL Orders",
		desc      = "The orders of the selected units, a drawer under the Unit Card",
		author    = "SpringMCLegacy",
		date      = "2026-12-28",
		license   = "GNU GPL v2",
		layer     = 6, -- after the Unit Card
		enabled   = true,
		handler   = true, -- for widgetHandler.commands
	}
end

-- Replaces the engine's order menu, which LuaUI/main.lua switches off. The engine still
-- works out the commands of the selection (widgetHandler.commands) and handles the
-- hotkeys and the cursor; this only shows those commands and gives or activates them.
--
-- Settings (fire state, movement, radar...) show all their states, so a click goes
-- straight to one. Orders with an icon are in ORDERS. Anything else a selected unit can
-- do and no other panel shows (strikes, sorties, salvage...) is listed below them, so a
-- new command shows up here by itself. To move one to a panel of its own, add it to
-- ShownElsewhere.

local RML_FILE   = "LuaUI/rml/orders.rml"
local MODEL_NAME = "mcl_orders"
local ICON_DIR   = "/LuaUI/rml/skin/orders/" -- made by orders-panel/make_icons.py, premultiplied

local MAX_H        = 20   -- em, the tallest it gets, then the orders scroll; the room made under the card
local FRAME_H      = 3.8  -- em of that around the rows: frames and margins
local MODE_H       = 2    -- em, one settings row (.mode in orders.rml)
local INDENT       = 1.2  -- em narrower than the card at both sides, as the card's side drawers
local FRAME_LINE   = 4    -- dp from the card's edge to the line of its frame, where the drawer starts
local FONT         = 10   -- dp, its font-size at the card's normal scale
local REFRESH_TIME = 0.25 -- s, for the states of a mixed selection

-- by command ID, top to bottom
local MODES = {
	{ id = CMD.FIRE_STATE, name = "Fire",   states = { "Hold", "Return", "At Will" } },
	{ id = CMD.MOVE_STATE, name = "Move",   states = { "Hold", "Maneuver", "Roam" } },
	{ id = CMD.ONOFF,      name = "Radar",  states = { "Off", "On", "Stealth" } },
	{ id = CMD.REPEAT,     name = "Repeat", states = { "Off", "On" } },
}
-- by action, left to right in rows of four
local ORDERS = {
	{ action = "move",         name = "Move",         icon = "move" },
	{ action = "fight",        name = "Fight",        icon = "fight" },
	{ action = "patrol",       name = "Patrol",       icon = "patrol" },
	{ action = "guard",        name = "Guard",        icon = "guard" },
	{ action = "attack",       name = "Attack",       icon = "attack" },
	{ action = "settarget",    name = "Set Target",   icon = "settarget", tip = "Set the target to fire at first, a unit or a location" },
	{ action = "canceltarget", name = "Clear Target", icon = "cleartarget" },
	{ action = "stop",         name = "Stop",         icon = "stop" },
	{ action = "turn",         name = "Turn",         icon = "turn" },
	{ action = "jump",         name = "Jump",         icon = "jump" },
	{ action = "runtoggle",    name = "MASC",         icon = "run" }, -- a setting, but only on or off
}
local modeByID, orderByAction = {}, {}
for i, m in ipairs(MODES) do m.place = i; modeByID[m.id] = m end
for i, o in ipairs(ORDERS) do o.place = i; orderByAction[o.action] = o end

-- the Orbital Uplink's strikes, by action. They share one cooldown: until it is over a bar
-- across them says when they are available
local STRIKES = VFS.Include("LuaRules/Configs/uplink_strikes.lua", nil, VFS.ZIP)

local MECHBAY_ID = UnitDefNames["outpost_mechbay"].id

local MCLUI, document, model
local shown = { modes = {}, orders = {}, abilities = {} } -- [row] = {id, tip, off...}, what is on screen
local lastKeys = {}
local maxRows = { modes = 0, orders = 0, abilities = 0 } -- model arrays never shrink
local dirty = true
local refreshTimer = 0
local lastRect        -- the card's place on screen: left, top, width, height, scale
local lastPlace
local waited = 0      -- refreshes since the card was last seen
local hovered         -- {list, row} under the mouse
local hoverTip
local wasActive
local config = {}     -- made_room: the card was moved up once, see Place

local function Set(key, value)
	if model[key] ~= value then model[key] = value end
end

--------------------------------------------------------------------------------
-- Reading the commands
--------------------------------------------------------------------------------

-- names are padded and broken for the engine's square buttons, some are coloured
local function Clean(text)
	return ((text or ""):gsub("\255...", ""):gsub("\008", ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

local function Commas(n)
	local s = string.format("%d", math.floor(n + 0.5))
	local count
	repeat
		s, count = s:gsub("^(%d+)(%d%d%d)", "%1,%2")
	until count == 0
	return s
end

-- seconds until this team can call the next strike, see outpost_uplink.lua
local function StrikeWait()
	local ready = tonumber(Spring.GetTeamRulesParam(Spring.GetMyTeamID(), "UPLINK_ARTILLERY") or 0)
	return math.max(0, math.ceil((ready - Spring.GetGameFrame()) / 30))
end

local function HotKey(action)
	for _, key in ipairs(Spring.GetActionHotKeys(action) or {}) do
		key = key:gsub("Any%+", ""):gsub("sc_", "")
		if not key:find(",") then return (key:gsub("^%l", string.upper):gsub("%+(%l)", function(c) return "+" .. c:upper() end)) end
	end
end

-- commands with a panel of their own: pilot perks and installed mods on the Unit Card,
-- the Dropship panel, and the outpost menu (mcl_gui_outpost_menu.lua)
local function ShownElsewhere(cmd, selected)
	local action = cmd.action or ""
	if cmd.id < 0 then
		local ud = UnitDefs[-cmd.id]
		return not ud or ud.customParams.baseclass == "turret" or action == "omniswap"
	end
	return action:find("^perk") or action:find("^mod") or action:find("^mechbay_") or action:find("^support_")
		or action == "outpost" or action == "dropzone"
		or action == "menuissueorder" or action == "menupilotperks" or action == "menuviewmods"
		or (action:find("^menu") and selected[MECHBAY_ID])
end

-- which states the selected units are in: [cmdID] = {[state] = true}
local function ReadStates()
	local states = {}
	for _, unitID in ipairs(Spring.GetSelectedUnits()) do
		for _, desc in ipairs(Spring.GetUnitCmdDescs(unitID) or {}) do
			if desc.type == CMDTYPE.ICON_MODE then
				local state = tonumber(desc.params[1])
				states[desc.id] = states[desc.id] or {}
				if state then states[desc.id][state] = true end
			end
		end
	end
	return states
end

local function ModeRow(cmd, states)
	local mode = modeByID[cmd.id]
	local on = states[cmd.id] or {}
	local n = math.min(3, #cmd.params - 1)
	local mixed = next(on) ~= nil and next(on, (next(on))) ~= nil
	local row = { id = cmd.id, place = mode and mode.place or #MODES + 1, off = cmd.disabled and true or false,
		tip = Clean(cmd.tooltip), action = cmd.action, name = mode and mode.name or "Type", n = n, width = math.floor(1000 / math.max(1, n)) / 10 }
	for i = 1, 3 do
		row["text" .. i] = i <= n and (mode and mode.states[i] or Clean(cmd.params[i + 1])) or ""
		row["on" .. i] = on[i - 1] and not mixed or false
		row["some" .. i] = on[i - 1] and mixed or false
	end
	return row
end

local function OrderRow(cmd, states)
	local order = orderByAction[cmd.action]
	local row = { id = cmd.id, place = order.place, off = cmd.disabled and true or false, action = cmd.action,
		tip = order.tip or Clean(cmd.tooltip), name = order.name, src = ICON_DIR .. order.icon .. ".png", lit = false }
	if cmd.type == CMDTYPE.ICON_MODE then -- MASC, Supercharger or both
		row.lit = (states[cmd.id] or {})[1] or false
		row.toggle = row.lit and 0 or 1
		row.name = Clean(cmd.params[2]):gsub(" Off$", ""):gsub("Super Charger", "Supercharger")
	end
	local key = HotKey(cmd.action)
	row.key = key and #key == 1 and key or "" -- longer ones only in the tooltip
	return row
end

local function AbilityRow(cmd)
	local tip = (cmd.tooltip or ""):gsub("\r", "")
	local row = { id = cmd.id, action = cmd.action, off = cmd.disabled and true or false, tip = tip, right = true,
		name = Clean(cmd.name), note = "", src = "", pic = false, cost = false, lit = false }
	local cost = tonumber(Clean(tip):match("C%-Bill cost: (%d+)"))
	local texture = cmd.texture or ""
	if cmd.id < 0 then -- something to build or recover
		local ud = UnitDefs[-cmd.id]
		local queued = tonumber(cmd.params[1])
		row.name = (row.name == "Recover" and "Recover " or "") .. ud.humanName .. (queued and queued > 0 and (" x" .. queued) or "")
		row.src = "/unitpics/" .. ((ud.buildpicname or "") ~= "" and ud.buildpicname or (ud.name .. ".png"))
		cost = tonumber(Clean(tip):match("cost: (%d+)")) or ud.metalCost
	elseif (cmd.action or ""):find("^sortie_") then -- name = "2\nReady", outpost_airCon.lua
		local count, status = row.name:match("^(%d+) (.*)$")
		row.name = tip:match("^Call (.-) %- ") or row.name
		row.note = status and (status .. (tonumber(count) > 0 and (" x" .. count) or "")) or ""
		row.src = "/" .. texture
	elseif cmd.id == CMD.STOCKPILE then -- name = "ready/ordered"
		row.name, row.note = "Build Missile", "Stock " .. row.name
	elseif (cmd.action or ""):find("^menu") then
		row.lit = texture:find("selected.png", 1, true) ~= nil
	end
	if cost then
		row.note = (row.note ~= "" and row.note .. "  " or "") .. Commas(cost)
		row.cost = true
	end
	row.pic = row.src ~= ""
	row.long = #row.name > (row.pic and 13 or 17)
	return row
end

local function ByPlace(a, b)
	if a.place ~= b.place then return a.place < b.place end
	return a.id < b.id
end

local BLANK = {
	modes = { show = false, name = "", n = 0, width = 33, off = false, text1 = "", text2 = "", text3 = "",
		on1 = false, on2 = false, on3 = false, some1 = false, some2 = false, some3 = false },
	orders = { show = false, name = "", key = "", src = ICON_DIR .. "move.png", lit = false, active = false, off = false },
	abilities = { show = false, name = "", note = "", src = ICON_DIR .. "move.png", pic = false, cost = false, long = false, lit = false, active = false, off = false },
}

-- to the model, only if something changed
local function Show(list, rows)
	shown[list] = rows
	maxRows[list] = math.max(maxRows[list], #rows)
	local out, key = {}, {}
	for i = 1, maxRows[list] do
		out[i] = {}
		for field, blank in pairs(BLANK[list]) do
			local value = rows[i] and rows[i][field]
			if field == "show" then value = rows[i] ~= nil end
			if value == nil or (field == "src" and value == "") then value = blank end
			out[i][field] = value
			key[#key + 1] = tostring(value)
		end
	end
	key = table.concat(key, "|")
	if key ~= lastKeys[list] then
		lastKeys[list] = key
		model[list] = out
	end
end

local function Refresh()
	dirty = false
	local selected = Spring.GetSelectedUnitsSorted()
	local count = Spring.GetSelectedUnitsCount()
	local modes, orders, abilities = {}, {}, {}
	local wait = 0 -- s, for the strikes
	local totals = false -- the running totals of an order menu are only of use next to something to buy
	if count > 0 and not Spring.GetSpectatingState() then
		local states = ReadStates()
		-- under direct control only the radar takes orders (gui_shooter_control.lua)
		local shooter = WG.MCLShooterControl
		local direct = shooter and shooter.IsActive and shooter.IsActive() or false
		for _, cmd in ipairs(widgetHandler.commands or {}) do
			local row
			if cmd.hidden or cmd.type == CMDTYPE.NEXT or cmd.type == CMDTYPE.PREV or ShownElsewhere(cmd, selected) then
				-- not here
			elseif orderByAction[cmd.action] then
				row = OrderRow(cmd, states)
				orders[#orders + 1] = row
			elseif cmd.type == CMDTYPE.ICON_MODE then
				row = ModeRow(cmd, states)
				modes[#modes + 1] = row
			else
				row = AbilityRow(cmd)
				if STRIKES[cmd.action] then
					wait = StrikeWait()
					row.off = row.off or wait > 0
				end
				totals = totals or (cmd.id < 0 and cmd.action ~= "resurrectmech")
				abilities[#abilities + 1] = row
			end
			if row and direct and cmd.id ~= CMD.ONOFF then row.off = true end
		end
	end
	if not totals then
		for i = #abilities, 1, -1 do
			local action = abilities[i].action
			if action == "submit_order" or action == "menunext" or action == "menuprevious" then table.remove(abilities, i) end
		end
	end
	table.sort(modes, ByPlace)
	table.sort(orders, ByPlace)
	local _, activeID = Spring.GetActiveCommand()
	wasActive = activeID
	for _, list in ipairs({ orders, abilities }) do
		for _, row in ipairs(list) do row.active = activeID == row.id end
	end
	Show("modes", modes)
	Show("orders", orders)
	Show("abilities", abilities)
	Set("wait", wait > 0 and string.format("AVAILABLE IN %d:%02d", math.floor(wait / 60), wait % 60) or "")
	Set("inset", #orders + #abilities > 0)
	document:GetElementById("rows").style["max-height"] = string.format("%.1fem", MAX_H - FRAME_H - MODE_H * #modes)
	return #modes + #orders + #abilities > 0
end

--------------------------------------------------------------------------------
-- Clicks and tooltips
--------------------------------------------------------------------------------

-- As if the engine's own button was pressed: gives the order, or starts picking a target.
local function Activate(cmdID, right)
	local index = Spring.GetCmdDescIndex(cmdID)
	if not index then return end
	local alt, ctrl, meta, shift = Spring.GetModKeyState()
	Spring.SetActiveCommand(index, right and 3 or 1, not right, right, alt, ctrl, meta, shift)
	dirty = true
end

local function Press(list, i, right)
	local row = shown[list][i]
	if MCLUI.IsMoveMode() or not row or row.off then return end
	if row.toggle then
		Spring.GiveOrder(row.id, { row.toggle }, {})
	else
		Activate(row.id, right)
	end
end

local function PressMode(i, state)
	local row = shown.modes[i]
	if MCLUI.IsMoveMode() or not row or row.off then return end
	Spring.GiveOrder(row.id, { state }, {})
end

local function UpdateTip()
	local row = hovered and model.visible and shown[hovered.list][hovered.row]
	hoverTip = nil
	if not row then return end
	local key = HotKey(row.action)
	hoverTip = row.tip .. (key and ("\nHotkey: " .. key) or "")
end

-- the tooltip panel shows whatever the engine calls the current tooltip
function widget:IsAbove()
	return hoverTip ~= nil
end

function widget:GetTooltip()
	return hoverTip or ""
end

--------------------------------------------------------------------------------
-- Docking to the Unit Card
--------------------------------------------------------------------------------

local function Place()
	local rect = WG.MCLUnitCardRect
	local left, top, width, height, scale
	if rect then left, top, width, height, scale = rect() end
	if left then
		-- the card used to stand where this panel goes, right on top of the Unit Deck
		if not config.made_room then
			config.made_room = true
			WG.MCLUnitCardMoveUp(MAX_H * FONT * scale * MCLUI.context.dp_ratio)
			return false -- its new place is known next frame
		end
		lastRect = { left, top, width, height, scale }
		waited = 0
	else -- a unit without a card: where it was last, or its spot in the stylesheet
		waited = waited + 1
		if not lastRect and waited > 2 then
			local vsx, vsy = Spring.GetViewGeometry()
			lastRect = { 0.85 * vsx, 0.4 * vsy, 0.15 * vsx, 0.35 * vsy, 1 }
		end
	end
	if not lastRect then return false end
	left, top, width, height, scale = unpack(lastRect)
	local _, vsy = Spring.GetViewGeometry()
	local em = FONT * scale * MCLUI.context.dp_ratio
	-- out of the card's bottom edge, or out of its top edge if there is no room under it
	local line = FRAME_LINE * MCLUI.context.dp_ratio
	local y = top + height - line
	local up = y + MAX_H * em > vsy + 1 and top + line - MAX_H * em >= 0
	if up then y = vsy - top - line end
	local key = string.format("%d,%d,%d,%.2f,%s", left, y, width, scale, tostring(up))
	if key ~= lastPlace then
		lastPlace = key
		local panel = document:GetElementById("panel")
		local style = panel.style
		panel:SetClass("up", up)
		style.left = string.format("%dpx", left + INDENT * em)
		style.width = string.format("%dpx", width - 2 * INDENT * em)
		style.top = up and "auto" or string.format("%dpx", y)
		style.bottom = up and string.format("%dpx", y) or "auto"
		style["font-size"] = string.format("%.2fdp", FONT * scale)
	end
	return true
end

--------------------------------------------------------------------------------
-- Call-ins
--------------------------------------------------------------------------------

function widget:Initialize()
	MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
	if not MCLUI then
		Spring.Echo("[MCL Orders] RmlUi is not available")
		widgetHandler:RemoveWidget(widget)
		return
	end
	document, model = MCLUI.LoadDocument(RML_FILE, {
		name = MODEL_NAME,
		data = {
			visible = false, inset = false, wait = "",
			modes = {}, orders = {}, abilities = {},
			press = function(_, list, i) Press(tostring(list), tonumber(i) + 1, false) end,
			press_right = function(event, i)
				if tonumber(event.parameters.button) == 1 then Press("abilities", tonumber(i) + 1, true) end
			end,
			press_mode = function(_, i, state) PressMode(tonumber(i) + 1, tonumber(state)) end,
			hover = function(_, list, i)
				hovered = list and { list = tostring(list), row = tonumber(i) + 1 } or nil
				UpdateTip()
			end,
		},
	})
	if not document then
		widgetHandler:RemoveWidget(widget)
	end
end

function widget:CommandsChanged()
	dirty = true
end

function widget:Update(dt)
	if not document then return end
	MCLUI.Poll()
	refreshTimer = refreshTimer + dt
	local _, activeID = Spring.GetActiveCommand()
	if dirty or refreshTimer >= REFRESH_TIME or activeID ~= wasActive then
		refreshTimer = 0
		local any = Refresh()
		Set("visible", any and Place())
		UpdateTip()
	elseif model.visible then
		Place()
	end
end

function widget:ViewResize()
	if MCLUI then MCLUI.UpdateScale() end
	lastPlace = nil
end

function widget:GetConfigData()
	return config
end

function widget:SetConfigData(data)
	if type(data) == "table" then config = data end
end

function widget:Shutdown()
	if MCLUI then MCLUI.CloseDocument(document, model and MODEL_NAME) end
	document, model = nil, nil
end
