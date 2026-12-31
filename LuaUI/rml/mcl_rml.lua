--------------------------------------------------------------------------------
--  MCL RmlUi shared setup  (replaces what api_chili.lua did for Chili)
--
--  Every MCL RmlUi widget starts with:
--      local MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
--      if not MCLUI then return end  -- or RemoveWidget in Initialize
--
--  The first include creates the shared "mcl" context and caches the helper
--  table in WG.MCLUI; later includes return the cached table.
--
--  Why not LuaUI/rml_setup.lua: on a dev install LuaUI runs RAW_FIRST, so the
--  engine's own D:\Spring\LuaUI\rml_setup.lua shadows a game file of that name.
--
--  What it provides:
--    MCLUI.context                     the shared RmlUi context ("mcl")
--    MCLUI.LoadDocument(path, model)   open a data model + document, Show() it
--    MCLUI.CloseDocument(doc, model)   clean shutdown counterpart
--    MCLUI.ShowInStartup(doc)          keep it on screen while the match startup hides the rest
--    MCLUI.IsAbove(x, y)               is the mouse over an MCL RmlUi panel?
--    MCLUI.MakeDraggable(el, store, key)  H+drag moves the panel, position
--                                      saved in `store[key]` (widget config)
--    MCLUI.MakeResizable(el, grips, getScale, setScale, store, key)
--                                      H+drag corner grips scale the panel
--    MCLUI.IsHudKeyDown()              is H held (and not being typed)? The panels follow
--                                      it on the next Poll, see MCLUI.IsMoveMode
--    MCLUI.IsDragging()                is a panel being moved or resized? True until
--                                      the mouse button is up
--    MCLUI.EndDrag()                   leave that panel where it is now and save it
--    MCLUI.OnPanelPress(key, fn)       fn(mouse_x, mouse_y) on any mouse press on
--                                      an MCL panel (fn = nil removes it)
--    MCLUI.Poll()                      call from widget:Update (cheap, once/frame)
--    MCLUI.UpdateScale()               call from widget:ViewResize
--
--    MCLUI.ColorCodesToRml(str)        Spring "\255rgb" colour codes -> RML spans
--    MCLUI.Escape(str)                 escape text for RML
--    MCLUI.EnableDebugger()            attach the RmlUi DOM debugger
--  Debug: /luaui mcl_rmldebug (registered by the MCL RmlUi widgets).
--------------------------------------------------------------------------------

if not RmlUi then
	return nil
end

if WG.MCLUI and WG.MCLUI.context then
	return WG.MCLUI
end

local CONTEXT_NAME = "mcl"
local BASE_W, BASE_H = 1920, 1080

local MCLUI = {}

--------------------------------------------------------------------------------
-- Fonts. The engine already loads FreeSans Bold (closest match to the Chili
-- Robocracy skin font, Nimbus Sans L Bold). HandelGothic is MCL's own face.
--------------------------------------------------------------------------------

RmlUi.LoadFontFace("fonts/HandelGothic.ttf", false)            -- "Handel Gothic"
RmlUi.LoadFontFace("LuaUI/Fonts/bt_oldstyle.ttf", false)       -- "Battletech Oldstyle"
RmlUi.LoadFontFace("fonts/Anta-Regular.ttf", false)            -- "Anta"
RmlUi.LoadFontFace("fonts/Numans-Regular.ttf", false)          -- "Numans"

RmlUi.SetMouseCursorAlias("default", "cursornormal")

--------------------------------------------------------------------------------
-- Context and scaling: 1dp = 1px at 1920x1080, times the ui_scale setting.
--------------------------------------------------------------------------------

local context = RmlUi.GetContext(CONTEXT_NAME) or RmlUi.CreateContext(CONTEXT_NAME)
if not context then
	Spring.Echo("[MCL RmlUi] could not create the '" .. CONTEXT_NAME .. "' context")
	return nil
end
MCLUI.context = context

function MCLUI.UpdateScale()
	local vsx, vsy = Spring.GetViewGeometry()
	local userScale = Spring.GetConfigFloat("ui_scale", 1)
	local ratio = math.min(vsx / BASE_W, vsy / BASE_H) * userScale
	context.dp_ratio = math.floor(ratio * 100) / 100
end
MCLUI.UpdateScale()

--------------------------------------------------------------------------------
-- Documents
--------------------------------------------------------------------------------

local trackedDocs = {}   -- doc -> true, used for the move-mode class (H)
local pressListeners = {} -- key -> fn, see MCLUI.OnPanelPress
local finishDrag         -- saves the panel being moved or resized, see MCLUI.EndDrag
local guiHidden = false  -- F5 hide-interface state, see MCLUI.Poll
local startup = false    -- hidden for the match startup (mcl_gui_flagRadiusAlt.lua)
local startupDocs = {}   -- doc -> true, these stay during it, see MCLUI.ShowInStartup

local function IsDocHidden(doc)
	return guiHidden and not (startup and startupDocs[doc] or false)
end

-- Presses on RmlUi panels never reach widget:MousePress or Spring.GetMouseState,
-- so popups that close on an outside click also need to hear about these.
function MCLUI.OnPanelPress(key, fn)
	pressListeners[key] = fn
end

-- model: { name = "unique_model_name", data = {initial table} } or nil.
-- Returns doc, modelHandle. KEEP the model handle alive while the doc is open.
function MCLUI.LoadDocument(path, model, scope)
	local handle
	if model then
		handle = context:OpenDataModel(model.name, model.data)
		if not handle then
			Spring.Echo("[MCL RmlUi] failed to open data model " .. tostring(model.name))
			return nil
		end
	end
	local doc = context:LoadDocument(path, scope or {})
	if not doc then
		Spring.Echo("[MCL RmlUi] failed to load " .. tostring(path))
		if model then
			context:RemoveDataModel(model.name)
		end
		return nil
	end
	doc:AddEventListener("mousedown", function(event)
		local p = event.parameters
		for _, fn in pairs(pressListeners) do fn(p.mouse_x, p.mouse_y) end
	end, false)
	doc:Show()
	trackedDocs[doc] = true
	if IsDocHidden(doc) then doc:SetClass("mcl-gui-hidden", true) end
	return doc, handle
end

-- For a setup screen that can still be open when the match starts and the rest of
-- the interface is hidden.
function MCLUI.ShowInStartup(doc)
	startupDocs[doc] = true
	doc:SetClass("mcl-gui-hidden", IsDocHidden(doc))
end

function MCLUI.CloseDocument(doc, modelName)
	if doc then
		trackedDocs[doc] = nil
		startupDocs[doc] = nil
		MCLUI.EndDrag()
		finishDrag = nil -- its dragend may never come
		doc:Close()
	end
	if modelName then
		context:RemoveDataModel(modelName)
	end
end

--------------------------------------------------------------------------------
-- Is the mouse over an MCL panel? (replaces WG.Chili.Screen0:IsAbove)
-- Panels are the only elements with pointer-events: auto, so any hovered
-- element other than a document/body root means "over UI".
--------------------------------------------------------------------------------

function MCLUI.IsAbove()
	return context:IsMouseInteracting()
end

--------------------------------------------------------------------------------
-- Dragging. Hold H and drag any panel registered here. While H is held
-- every tracked document gets the class "mcl-move" on its body; mcl.rcss then
-- turns dragging on for panels and off for the controls inside them.
--------------------------------------------------------------------------------

local HUD_KEY = string.byte("h")
local moveMode = false
local lastPollFrame = -1

-- The key's state is read, not its events, so it can't stick.
function MCLUI.IsHudKeyDown()
	return Spring.GetKeyState(HUD_KEY) and not Spring.IsUserWriting()
end

function MCLUI.IsDragging()
	return finishDrag ~= nil
end

-- For whoever is about to move the mouse pointer, which would drag the panel along.
function MCLUI.EndDrag()
	if finishDrag then finishDrag() end
end

local function SetPanelPos(el, x, y)
	local vsx, vsy = Spring.GetViewGeometry()
	local w, h = el.offset_width or 0, el.offset_height or 0
	x = math.max(0, math.min(vsx - w, x))
	y = math.max(0, math.min(vsy - h, y))
	el.style.left = string.format("%dpx", math.floor(x + 0.5))
	el.style.top = string.format("%dpx", math.floor(y + 0.5))
	el.style.right = "auto"
	el.style.bottom = "auto"
	return x, y
end

-- store: a table the widget returns from GetConfigData; key: name inside it.
-- Positions are saved as fractions of the screen so they survive resizes.
function MCLUI.MakeDraggable(el, store, key)
	if not el then return end
	local startMX, startMY, startX, startY, lastX, lastY

	local function finish()
		if not startMX then return end
		startMX = nil
		if store then
			local vsx, vsy = Spring.GetViewGeometry()
			store[key] = { lastX / vsx, lastY / vsy }
		end
	end

	if store and store[key] then
		local vsx, vsy = Spring.GetViewGeometry()
		SetPanelPos(el, store[key][1] * vsx, store[key][2] * vsy)
	end

	el:AddEventListener("dragstart", function(event)
		-- panels only move with H held; any other drag that bubbles up here
		-- (e.g. a mech tile dragged in the Unit Deck) must not move the panel
		if not moveMode then
			startMX = nil
			return
		end
		-- a drag that starts on a resize grip resizes; it must never move the panel
		local target = event.target_element
		if target and target ~= el and target:IsClassSet("mcl-grip") then
			startMX = nil
			return
		end
		local p = event.parameters
		startMX, startMY = p.mouse_x, p.mouse_y
		startX, startY = el.absolute_left, el.absolute_top
		lastX, lastY = startX, startY
		finishDrag = finish
	end, false)

	el:AddEventListener("drag", function(event)
		if not startMX then return end
		local p = event.parameters
		lastX, lastY = SetPanelPos(el, startX + (p.mouse_x - startMX), startY + (p.mouse_y - startMY))
	end, false)

	el:AddEventListener("dragend", function()
		finish()
		if finishDrag == finish then finishDrag = nil end
	end, false)
end

-- Corner resizing for a panel that scales uniformly (all inner sizes in % or em).
-- grips: { tl = el, tr = el, bl = el, br = el } (any subset), elements with class
-- mcl-grip (shown and draggable while H is held). getScale() returns the
-- current scale, setScale(s) applies it. The opposite corner stays put. Scale is
-- kept between minScale (default 1: the panel's normal size is its smallest) and
-- whatever still fits on screen. Position and scale are saved to store[key] and
-- store[key .. "_scale"].
function MCLUI.MakeResizable(el, grips, getScale, setScale, store, key, minScale)
	if not el then return end
	minScale = minScale or 1
	for corner, grip in pairs(grips) do
		local startMX, startMY, s0, L, T, W, H, lastX, lastY
		local right = corner:find("r") ~= nil
		local bottom = corner:find("b") ~= nil

		local function finish()
			if not startMX then return end
			startMX = nil
			if store then
				local vsx, vsy = Spring.GetViewGeometry()
				if lastX then store[key] = { lastX / vsx, lastY / vsy } end
				store[key .. "_scale"] = getScale()
			end
			lastX, lastY = nil, nil
		end

		grip:AddEventListener("dragstart", function(event)
			event:StopPropagation() -- don't also start moving the panel
			local p = event.parameters
			startMX, startMY = p.mouse_x, p.mouse_y
			s0 = getScale()
			L, T = el.absolute_left, el.absolute_top
			W, H = el.offset_width, el.offset_height
			finishDrag = finish
		end, false)

		grip:AddEventListener("drag", function(event)
			event:StopPropagation()
			if not startMX or not W or W <= 0 or H <= 0 then return end
			local p = event.parameters
			local dx, dy = p.mouse_x - startMX, p.mouse_y - startMY
			-- outward movement on either axis counts the same, pixel for pixel, so
			-- horizontal and vertical drags grow and shrink the panel equally
			local outX = right and dx or -dx
			local outY = bottom and dy or -dy
			local vsx, vsy = Spring.GetViewGeometry()
			local k = (W + H + outX + outY) / (W + H)
			-- grow only as far as the screen allows on the dragged sides, so the
			-- opposite corner never has to move
			local roomX = right and (vsx - L) or (L + W)
			local roomY = bottom and (vsy - T) or (T + H)
			local kMax = math.min(roomX / W, roomY / H)
			local s = math.max(minScale, math.min(s0 * k, s0 * kMax))
			k = s / s0
			local x = right and L or (L + W - W * k)
			local y = bottom and T or (T + H - H * k)
			setScale(s)
			el.style.left = string.format("%dpx", math.floor(x + 0.5))
			el.style.top = string.format("%dpx", math.floor(y + 0.5))
			el.style.right = "auto"
			el.style.bottom = "auto"
			lastX, lastY = x, y
		end, false)

		grip:AddEventListener("dragend", function(event)
			event:StopPropagation()
			finish()
			if finishDrag == finish then finishDrag = nil end
		end, false)
	end
end

-- Forget a saved position (e.g. from a "reset UI" action).
function MCLUI.ResetPosition(store, key)
	if store then store[key] = nil end
end

function MCLUI.IsMoveMode()
	return moveMode
end

function MCLUI.Poll()
	local frame = Spring.GetDrawFrame()
	if frame == lastPollFrame then return end
	lastPollFrame = frame

	-- F5 (hideinterface) stops LuaUI DrawScreen but not RmlUi, so hide our
	-- documents ourselves. mcl.rcss: body.mcl-gui-hidden { display: none; }
	local hidden = Spring.IsGUIHidden and Spring.IsGUIHidden() or false
	local inStartup = WG.MCLStartup or false
	if hidden ~= guiHidden or inStartup ~= startup then
		guiHidden, startup = hidden, inStartup
		for doc in pairs(trackedDocs) do
			doc:SetClass("mcl-gui-hidden", IsDocHidden(doc))
		end
	end

	local held = MCLUI.IsHudKeyDown()
	if held ~= moveMode then
		moveMode = held
		for doc in pairs(trackedDocs) do
			doc:SetClass("mcl-move", moveMode)
		end
	end
end

--------------------------------------------------------------------------------
-- Text: Spring colour codes ("\255" .. r .. g .. b) to RML spans, so widgets
-- can keep building their strings the way they did for gl.Text / font:Print
-- and show them through a data-rml binding. Everything else is escaped.
--------------------------------------------------------------------------------

local ESCAPES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }
local byte, sub, format, concat = string.byte, string.sub, string.format, table.concat

function MCLUI.Escape(text)
	return (tostring(text or ""):gsub('[&<>"]', ESCAPES))
end

function MCLUI.ColorCodesToRml(text)
	text = tostring(text or "")
	if not text:find("[\255\008]") then
		return MCLUI.Escape(text)
	end
	local out, n, open = {}, 0, false
	local i, len, runStart = 1, #text, 1
	local function flush(upto)
		if upto >= runStart then
			n = n + 1
			out[n] = MCLUI.Escape(sub(text, runStart, upto))
		end
	end
	while i <= len do
		local c = byte(text, i)
		if c == 255 and i + 3 <= len then
			flush(i - 1)
			if open then n = n + 1; out[n] = "</span>" end
			n = n + 1
			out[n] = format('<span style="color: #%02x%02x%02x;">', byte(text, i + 1), byte(text, i + 2), byte(text, i + 3))
			open = true
			i = i + 4
			runStart = i
		elseif c == 8 then -- colour reset
			flush(i - 1)
			if open then n = n + 1; out[n] = "</span>"; open = false end
			i = i + 1
			runStart = i
		else
			i = i + 1
		end
	end
	flush(len)
	if open then n = n + 1; out[n] = "</span>" end
	return concat(out)
end

--------------------------------------------------------------------------------
-- Debugger toggle
--------------------------------------------------------------------------------

-- The engine has no "debugger off": once attached it stays until LuaUI reloads.
function MCLUI.EnableDebugger()
	RmlUi.SetDebugContext(CONTEXT_NAME)
	Spring.Echo("[MCL RmlUi] DOM debugger attached to the '" .. CONTEXT_NAME .. "' context")
end

WG.MCLUI = MCLUI
return MCLUI
