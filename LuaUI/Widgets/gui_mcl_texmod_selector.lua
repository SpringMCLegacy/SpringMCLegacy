--------------------------------------------------------------------------------
-- MCL radial start-of-match paint-scheme selector
-- Author: zvero + ChatGPT
--------------------------------------------------------------------------------

function widget:GetInfo()
	return {
		name = "MCL Paint Scheme Selector",
		desc = "Radial faction paint-scheme selector for match setup",
		author = "zvero + ChatGPT",
		date = "2026-09-04",
		license = "GNU GPL, v2 or later",
		layer = 1000,
		enabled = true,
	}
end

local TEXMOD = VFS.Include("LuaRules/Configs/mcl_texmods.lua", nil, VFS.ZIP)
local sideData = TEXMOD.LoadSideData()
local texmodData = TEXMOD.LoadTexmodData()
local MSG_PREFIX = "MCLTEXMOD|"
local DEBUG_MSG_PREFIX = "MCLTEXMODALL|"

--------------------------------------------------------------------------------
-- Tuning
--------------------------------------------------------------------------------

local SIDE_POLL_INTERVAL = 0.10
local SIDE_STABLE_DELAY = 0.45
local PENDING_TIMEOUT = 1.25
local INITIAL_GRACE = 0.35
local SELECTION_TIMEOUT = 15.0

local PREVIEW_DIR = "bitmaps/ui/texmods/"
-- 2026-12 (MCL): drawn with RmlUi (LuaUI/rml/texmod_selector.rml) instead of gl.
-- Same layout, timings, hover and keys; geometry below still drives both the
-- document and the hit test. RmlUi needs premultiplied PNGs, so previews come
-- from LuaUI/rml/skin/texmods/ when a copy is there (re-copy if art changes).
local RML_FILE   = "LuaUI/rml/texmod_selector.rml"
local MODEL_NAME = "mcl_texmod_selector"
local RML_PREVIEW_DIR = "LuaUI/rml/skin/texmods/"
local MAX_ENTRIES = 24 -- model rows are padded to this, never shrunk
local MCLUI, document, model
local shownKey
local PickAt -- defined below UpdateDocument
local BASE_INNER_RADIUS = 82
local BASE_OUTER_RADIUS = 250
local BASE_PREVIEW_RADIUS = 158
local BASE_PREVIEW_SIZE = 64
local BASE_TEXT_RADIUS = 218
local BASE_TITLE_OFFSET = 310
local BASE_STATUS_OFFSET = 287
local BASE_CENTER_RADIUS = 65
local WEDGE_GAP_RADIANS = math.rad(2.0)
local WEDGE_SEGMENTS = 14

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local myTeamID
local effectiveSide = ""
local effectiveSideEntry
local effectiveSideSource = "none"
local allowedTexmods = {TEXMOD.DEFAULT_TEXMOD}
local previewPaths = {}
local missingPreviewLogged = {}
local observedStartUnit
local stableElapsed = 0
local elapsed = 0
local selectionElapsed = 0
local pollAccumulator = 0
local menuVisible = false
local completed = false
local pendingSelection
local pendingElapsed = 0
local hoveredIndex
local currentSelection = TEXMOD.DEFAULT_TEXMOD
local debugAll = false
local factionHandoff = {directLaunch = false, waiting = false}
local vsx, vsy = 1, 1
local scale = 1
local centerX, centerY = 0, 0
local innerRadius, outerRadius, previewRadius, previewSize, textRadius, centerRadius = 0, 0, 0, 0, 0, 0
local titleOffset, statusOffset = 0, 0

local sin = math.sin
local cos = math.cos
local atan2 = math.atan2
local sqrt = math.sqrt
local pi = math.pi
local twoPi = pi * 2
local floor = math.floor
local ceil = math.ceil
local max = math.max
local min = math.min

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

local function GetFactionChangeState()
	return WG and WG.MCLFactionChange
end

local function PrettyName(name)
	if name == TEXMOD.DEFAULT_TEXMOD then
		return "TEAM"
	end
	return TEXMOD.GetTexmodDisplayName(name, texmodData)
end

local function CanonicalSideCaption()
	if debugAll then
		return "SELECT PAINT SCHEME  -  DEBUG: ALL TEXMODS"
	end
	if effectiveSide == "" then
		return "SELECT PAINT SCHEME"
	end
	return "SELECT PAINT SCHEME  -  " .. tostring(effectiveSide)
end

local function RefreshGeometry()
	vsx, vsy = Spring.GetViewGeometry()
	scale = max(0.72, min(1.45, vsy / 1080))
	centerX = vsx * 0.5
	centerY = vsy * 0.5
	innerRadius = BASE_INNER_RADIUS * scale
	outerRadius = BASE_OUTER_RADIUS * scale
	previewRadius = BASE_PREVIEW_RADIUS * scale
	previewSize = BASE_PREVIEW_SIZE * scale
	textRadius = BASE_TEXT_RADIUS * scale
	centerRadius = BASE_CENTER_RADIUS * scale
	titleOffset = BASE_TITLE_OFFSET * scale
	statusOffset = BASE_STATUS_OFFSET * scale
end

local function BuildPreviewCache()
	previewPaths = {}
	for i = 1, #allowedTexmods do
		local texmod = allowedTexmods[i]
		local path = PREVIEW_DIR .. texmod .. ".png"
		if VFS.FileExists(path) then
			previewPaths[texmod] = path
		elseif texmod ~= TEXMOD.DEFAULT_TEXMOD and not missingPreviewLogged[texmod] then
			missingPreviewLogged[texmod] = true
			--Spring.Echo("[MCL TexMods] No preview image for '" .. tostring(texmod) .. "' at " .. path .. "; using text-only radial entry.")
		end
	end
end

local function FindHoveredIndex(mx, my)
	if not menuVisible or #allowedTexmods == 0 then
		return nil
	end
	local dx = mx - centerX
	local dy = my - centerY
	local dist = sqrt(dx * dx + dy * dy)
	if dist < innerRadius or dist > outerRadius then
		return nil
	end

	local count = #allowedTexmods
	local sector = twoPi / count
	local start = (pi * 0.5) - (sector * 0.5)
	local angle = atan2(dy, dx)
	while angle < start do angle = angle + twoPi end
	while angle >= start + twoPi do angle = angle - twoPi end
	local index = floor((angle - start) / sector) + 1
	if index < 1 then index = 1 end
	if index > count then index = count end
	return index
end

local function RefreshSelectionState()
	local value = Spring.GetTeamRulesParam(myTeamID, TEXMOD.TEAM_RULE_PARAM)
	currentSelection = TEXMOD.NormalizeTexmod(value)
end

local function RefreshEffectiveSide(force)
	local startUnit = Spring.GetTeamRulesParam(myTeamID, TEXMOD.START_UNIT_RULE_PARAM)
	local side, sideEntry, source = TEXMOD.GetEffectiveTeamSide(myTeamID, sideData)

	local changed = force
		or startUnit ~= observedStartUnit
		or side ~= effectiveSide
		or sideEntry ~= effectiveSideEntry

	if not changed then
		return false
	end

	observedStartUnit = startUnit
	effectiveSide = side or ""
	effectiveSideEntry = sideEntry
	effectiveSideSource = source or "none"
	allowedTexmods = debugAll and TEXMOD.GetAllTexmods(texmodData) or TEXMOD.GetAllowedTexmods(effectiveSide, texmodData, effectiveSideEntry)
	BuildPreviewCache()
	stableElapsed = 0
	selectionElapsed = 0
	menuVisible = false
	pendingSelection = nil
	pendingElapsed = 0
	RefreshSelectionState()

	--Spring.Echo(string.format(
		--"[MCL TexMods] Paint selector resolved faction '%s' via %s; %d paint option(s).",
		--tostring(effectiveSide), tostring(effectiveSideSource), #allowedTexmods
	--))
	return true
end

local function FinishSelector()
	completed = true
	menuVisible = false
	hoveredIndex = nil
	pendingSelection = nil
	pendingElapsed = 0
	selectionElapsed = 0
end

local function SelectTexmod(texmod)
	texmod = TEXMOD.NormalizeTexmod(texmod)
	pendingSelection = texmod
	pendingElapsed = 0
	Spring.SendLuaRulesMsg((debugAll and DEBUG_MSG_PREFIX or MSG_PREFIX) .. texmod)

	-- Team is initialized before the selector appears, so this is already
	-- authoritative even if no rules-param transition is observable.
	if texmod == TEXMOD.DEFAULT_TEXMOD
		and TEXMOD.NormalizeTexmod(Spring.GetTeamRulesParam(myTeamID, TEXMOD.TEAM_RULE_PARAM)) == TEXMOD.DEFAULT_TEXMOD
	then
		FinishSelector()
	end
end

local function RestartSelector(allMode)
	debugAll = allMode == true
	completed = false
	menuVisible = false
	hoveredIndex = nil
	pendingSelection = nil
	pendingElapsed = 0
	selectionElapsed = 0
	stableElapsed = 0
	elapsed = INITIAL_GRACE
	pollAccumulator = 0

	-- A testing restart deliberately returns the force to the normal Team texture
	-- first, then presents the same selector again. This makes repeated texture
	-- swaps easy to verify without restarting the match.
	Spring.SendLuaRulesMsg(MSG_PREFIX .. TEXMOD.DEFAULT_TEXMOD)
	RefreshEffectiveSide(true)
	if debugAll then
		--Spring.Echo("[MCL TexMods] /texmodall opened the debug selector with every configured paint scheme and reset this team to 'Team'.")
	else
		--Spring.Echo("[MCL TexMods] /texmod restarted faction paint selection and reset this team to 'Team'.")
	end
end

-- Shared by the /texmod and /texmodall actions registered in Initialize and by
-- TextCommand (the /luaui texmod path).
local function HandleTexmodCommand(name)
	local cheatsEnabled = Spring.IsCheatingEnabled and Spring.IsCheatingEnabled() or false
	if not cheatsEnabled then
		Spring.Echo("[MCL TexMods] /" .. name .. " requires /cheat.")
		return true
	end

	RestartSelector(name == "texmodall")
	return true
end

local function DrawPreview(texmod, x, y, size, hovered)
	local path = previewPaths[texmod]
	if not path then
		return
	end

	local half = size * 0.5
	gl.Color(1, 1, 1, hovered and 1 or 0.92)
	gl.Texture(path)
	gl.TexRect(x - half, y - half, x + half, y + half)
	gl.Texture(false)

	gl.Color(0.9, 0.9, 0.9, hovered and 0.95 or 0.55)
	gl.LineWidth((hovered and 2.0 or 1.0) * scale)
	gl.BeginEnd(GL.LINE_LOOP, function()
		gl.Vertex(x - half, y - half)
		gl.Vertex(x + half, y - half)
		gl.Vertex(x + half, y + half)
		gl.Vertex(x - half, y + half)
	end)
end

local function DrawRingWedge(index, hovered)
	local count = #allowedTexmods
	local sector = twoPi / count
	local centerAngle = (pi * 0.5) + ((index - 1) * sector)
	local half = (sector * 0.5) - WEDGE_GAP_RADIANS
	if half < 0.02 then half = sector * 0.46 end
	local a0 = centerAngle - half
	local a1 = centerAngle + half

	-- The wedge itself is the hover cue. Keep every entry the same neutral grey,
	-- then brighten the full fill subtly under the mouse instead of emphasizing
	-- only the perimeter.
	gl.Color(0.55, 0.55, 0.55, hovered and 0.18 or 0.10)

	gl.BeginEnd(GL.TRIANGLE_STRIP, function()
		for step = 0, WEDGE_SEGMENTS do
			local t = step / WEDGE_SEGMENTS
			local a = a0 + ((a1 - a0) * t)
			local c = cos(a)
			local s = sin(a)
			gl.Vertex(centerX + c * innerRadius, centerY + s * innerRadius)
			gl.Vertex(centerX + c * outerRadius, centerY + s * outerRadius)
		end
	end)

	-- A faint static perimeter remains only to separate neighboring wedges; it is
	-- deliberately unaffected by hover/current selection state.
	gl.Color(0.82, 0.82, 0.82, 0.18)
	gl.LineWidth(1.0 * scale)
	gl.BeginEnd(GL.LINE_STRIP, function()
		for step = 0, WEDGE_SEGMENTS do
			local t = step / WEDGE_SEGMENTS
			local a = a0 + ((a1 - a0) * t)
			gl.Vertex(centerX + cos(a) * outerRadius, centerY + sin(a) * outerRadius)
		end
	end)

	local texmod = allowedTexmods[index]
	local imageX = centerX + cos(centerAngle) * previewRadius
	local imageY = centerY + sin(centerAngle) * previewRadius
	local imageSize = previewSize
	if count >= 11 then
		imageSize = imageSize * 0.72
	elseif count >= 9 then
		imageSize = imageSize * 0.84
	end
	DrawPreview(texmod, imageX, imageY, imageSize, hovered)

	local labelX = centerX + cos(centerAngle) * textRadius
	local labelY = centerY + sin(centerAngle) * textRadius
	local caption = PrettyName(texmod)
	local fontSize = max(10, floor((count >= 10 and 11 or count >= 8 and 12 or 14) * scale))
	gl.Color(1, 1, 1, 1)
	gl.Text(caption, labelX, labelY - (fontSize * 0.35), fontSize, "oc")
end

local function DrawCenter()
	gl.Color(0.55, 0.55, 0.55, 0.10)
	gl.BeginEnd(GL.TRIANGLE_FAN, function()
		gl.Vertex(centerX, centerY)
		for i = 0, 48 do
			local a = (i / 48) * twoPi
			gl.Vertex(centerX + cos(a) * centerRadius, centerY + sin(a) * centerRadius)
		end
	end)

	gl.Color(0.75, 0.75, 0.75, 0.65)
	gl.LineWidth(1.5 * scale)
	gl.BeginEnd(GL.LINE_LOOP, function()
		for i = 0, 47 do
			local a = (i / 48) * twoPi
			gl.Vertex(centerX + cos(a) * centerRadius, centerY + sin(a) * centerRadius)
		end
	end)

	local centerCaption
	if pendingSelection then
		centerCaption = "APPLYING\n" .. PrettyName(pendingSelection)
	else
		centerCaption = PrettyName(currentSelection) .. "\nCURRENT"
	end

	local line1, line2 = centerCaption:match("([^\n]+)\n(.+)")
	gl.Color(1, 1, 1, 1)
	gl.Text(line1 or centerCaption, centerX, centerY + 5 * scale, 15 * scale, "oc")
	if line2 then
		gl.Color(0.75, 0.75, 0.75, 1)
		gl.Text(line2, centerX, centerY - 16 * scale, 10 * scale, "oc")
	end
end

--------------------------------------------------------------------------------
-- Call-ins
--------------------------------------------------------------------------------

function widget:Initialize()
	local spectator = Spring.GetSpectatingState()
	if spectator or Spring.IsReplay() then
		widgetHandler:RemoveWidget(widget)
		return
	end

	myTeamID = Spring.GetMyTeamID()
	debugAll = false
	widgetHandler:AddAction("texmod", function() return HandleTexmodCommand("texmod") end, nil, "t")
	widgetHandler:AddAction("texmodall", function() return HandleTexmodCommand("texmodall") end, nil, "t")
	factionHandoff.directLaunch = Spring.GetGameRulesParam
		and Spring.GetGameRulesParam("runningWithoutScript") == 1
	do
		local factionState = GetFactionChangeState()
		factionHandoff.waiting = factionHandoff.directLaunch
			and factionState ~= nil
			and factionState.active == true
	end
	RefreshGeometry()
	RefreshEffectiveSide(true)

	MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
	if not MCLUI then
		Spring.Echo("[MCL TexMods] RmlUi is not available")
		widgetHandler:RemoveWidget(widget)
		return
	end
	local entries = {}
	for i = 1, MAX_ENTRIES do
		entries[i] = { show = false, show_img = false, src = "", hovered = false,
			img_x = 0, img_y = 0, img_size = 0, text_x = 0, text_y = 0, font = 10, label = "" }
	end
	document, model = MCLUI.LoadDocument(RML_FILE, {
		name = MODEL_NAME,
		data = {
			visible = false,
			title = "", status = "", footer = "", center1 = "", center2 = "",
			entries = entries,
			pick = function(event) PickAt(event) end,
		},
	})
	if not document then
		widgetHandler:RemoveWidget(widget)
		return
	end
	MCLUI.ShowInStartup(document) -- in a quick start this can still be open when the match begins

	if factionHandoff.waiting then
		--Spring.Echo("[MCL TexMods] Direct launch detected; waiting for MC:L Faction Change to complete before opening paint selection.")
	else
		--Spring.Echo("[MCL TexMods] Paint selector waiting for a resolved faction.")
	end
end

function widget:ViewResize()
	RefreshGeometry()
	if MCLUI then MCLUI.UpdateScale() end
end

local function UpdateState(dt)
	if completed then return end
	dt = dt or 0

	-- In direct spring.exe/Recoil launches, the faction wheel is the first setup
	-- stage. Stay completely dormant while that wheel is active. Its direct-launch
	-- path marks itself complete and retires its screen/input after the player's
	-- explicit faction click; that state transition is the handoff boundary.
	if factionHandoff.directLaunch then
		local factionState = GetFactionChangeState()
		if factionState and factionState.active == true then
			factionHandoff.waiting = true
			menuVisible = false
			selectionElapsed = 0
			return
		elseif factionHandoff.waiting then
			-- The faction widget sends its synced side change before closing. When it
			-- reports an explicit direct-launch choice, wait until that shortName is
			-- visible through the public TeamRulesParam as well. This prevents the
			-- paint wheel from validating against the previous faction for one frame.
			local expectedSide = factionState and factionState.complete and factionState.side
			if type(expectedSide) == "string" and expectedSide ~= "" then
				local publishedSide = Spring.GetTeamRulesParam(myTeamID, TEXMOD.SIDE_RULE_PARAM)
				if string.lower(tostring(publishedSide or "")) ~= string.lower(expectedSide) then
					return
				end
			end

			factionHandoff.waiting = false
			menuVisible = false
			hoveredIndex = nil
			pendingSelection = nil
			pendingElapsed = 0
			selectionElapsed = 0
			elapsed = 0
			stableElapsed = 0
			pollAccumulator = 0
			RefreshEffectiveSide(true)
			--Spring.Echo("[MCL TexMods] Faction selection completed; paint selection is now active for the resolved faction.")
			return
		end
	end

	elapsed = elapsed + dt
	stableElapsed = stableElapsed + dt
	pollAccumulator = pollAccumulator + dt

	if pollAccumulator >= SIDE_POLL_INTERVAL then
		pollAccumulator = 0
		RefreshEffectiveSide(false)
		RefreshSelectionState()
	end

	if pendingSelection then
		pendingElapsed = pendingElapsed + dt
		local selected = TEXMOD.NormalizeTexmod(Spring.GetTeamRulesParam(myTeamID, TEXMOD.TEAM_RULE_PARAM))
		if selected == pendingSelection then
			FinishSelector()
			return
		elseif pendingElapsed >= PENDING_TIMEOUT then
			Spring.Echo(string.format(
				"[MCL TexMods] Paint selection '%s' was not accepted; keeping '%s'.",
				tostring(pendingSelection), tostring(selected)
			))
			pendingSelection = nil
			pendingElapsed = 0
		end
	end

	if menuVisible then
		selectionElapsed = selectionElapsed + dt
		if not pendingSelection and selectionElapsed >= SELECTION_TIMEOUT then
			--Spring.Echo("[MCL TexMods] Paint selection timed out after 15 seconds; using Team.")
			SelectTexmod(TEXMOD.DEFAULT_TEXMOD)
		end
		return
	end

	if elapsed < INITIAL_GRACE or stableElapsed < SIDE_STABLE_DELAY then
		return
	end

	-- A resolved faction with no configured alternates needs no interaction. Team
	-- remains the default. Direct-launch faction selection has already completed
	-- before this point, while lobby/multiplayer setups arrive with a faction set.
	if debugAll or effectiveSideEntry then
		if #allowedTexmods <= 1 then
			--Spring.Echo("[MCL TexMods] No alternate texmods for faction '" .. tostring(effectiveSide) .. "'; using Team.")
			FinishSelector()
			return
		end
		selectionElapsed = 0
		menuVisible = true
	end
end

local function RmlPreview(texmod)
	local path = previewPaths[texmod]
	if not path then return nil end
	if VFS.FileExists(RML_PREVIEW_DIR .. texmod .. ".png") then
		return "/" .. RML_PREVIEW_DIR .. texmod .. ".png"
	end
	return "/" .. path
end

-- Grey wedges (0.10, hovered 0.18) with 2 degree gaps, as a conic-gradient.
-- gl angles run counter-clockwise from +x with entry 1 on top; CSS conic
-- angles run clockwise from the top, so entry i sits at -(i-1) sectors.
local function WedgeGradient(alpha, hoverAlpha, grey)
	local count = #allowedTexmods
	local sector = 360 / count
	local gap = math.deg(WEDGE_GAP_RADIANS)
	if sector * 0.5 - gap < math.deg(0.02) then gap = sector * 0.04 end
	local stops = {}
	for j = 0, count - 1 do
		local index = ((count - j) % count) + 1
		local a = alpha
		if hoverAlpha and index == hoveredIndex then a = hoverAlpha end
		local col = string.format("#%02x%02x%02x%02x", grey, grey, grey, floor(a * 255 + 0.5))
		local s0, s1 = j * sector, (j + 1) * sector
		stops[#stops + 1] = string.format("#00000000 %.3fdeg, #00000000 %.3fdeg, %s %.3fdeg, %s %.3fdeg, #00000000 %.3fdeg",
			s0, s0 + gap, col, s0 + gap, col, s1 - gap, s1 - gap)
	end
	return string.format("conic-gradient(from %.3fdeg, %s, #00000000 360deg)", -0.5 * sector, table.concat(stops, ", "))
end

local function Px(v) return string.format("%dpx", floor(v + 0.5)) end

-- Push the current state into the document (only what changed).
local function UpdateDocument()
	if not model then return end
	local show = menuVisible and not completed
	if model.visible ~= show then model.visible = show end
	if not show then shownKey = nil return end

	local count = #allowedTexmods
	local key = table.concat(allowedTexmods, ",") .. "|" .. vsx .. "x" .. vsy .. "|" .. tostring(hoveredIndex)
	if key ~= shownKey then
		shownKey = key
		local size = outerRadius * 2
		local radial = document:GetElementById("radial")
		if radial then
			radial.style.left = Px(centerX - outerRadius)
			radial.style.top = Px((vsy - centerY) - outerRadius)
			radial.style.width = Px(size)
			radial.style.height = Px(size)
		end
		local ring = document:GetElementById("ring")
		if ring then
			ring.style["border-radius"] = Px(outerRadius)
			ring.style.decorator = WedgeGradient(0.10, 0.18, 140)
			ring.style["mask-image"] = string.format("radial-gradient(circle closest-side, #00000000 %.2f%%, #000000ff %.2f%%)",
				100 * innerRadius / outerRadius, 100 * innerRadius / outerRadius)
		end
		local rim = document:GetElementById("rim")
		if rim then
			rim.style["border-radius"] = Px(outerRadius)
			rim.style.decorator = WedgeGradient(0.18, nil, 209)
			local edge = 100 * (outerRadius - max(1, scale)) / outerRadius
			rim.style["mask-image"] = string.format("radial-gradient(circle closest-side, #00000000 %.2f%%, #000000ff %.2f%%)", edge, edge)
		end
		local center = document:GetElementById("center")
		if center then
			center.style.left = Px(outerRadius - centerRadius)
			center.style.top = Px(outerRadius - centerRadius)
			center.style.width = Px(centerRadius * 2)
			center.style.height = Px(centerRadius * 2)
			center.style["border-radius"] = Px(centerRadius)
			center.style["border-width"] = Px(max(1, 1.5 * scale))
		end
		local c1, c2 = document:GetElementById("center1"), document:GetElementById("center2")
		if c1 then c1.style.top = Px(centerRadius - 5 * scale - 15 * scale * 0.8) c1.style["font-size"] = Px(15 * scale) end
		if c2 then c2.style.top = Px(centerRadius + 16 * scale - 10 * scale * 0.8) c2.style["font-size"] = Px(10 * scale) end
		local function Caption(id, up, fontSize)
			local el = document:GetElementById(id)
			if el then
				el.style.top = Px(outerRadius - up - fontSize * scale * 0.8)
				el.style["font-size"] = Px(fontSize * scale)
			end
		end
		Caption("title", titleOffset, 22)
		Caption("status", statusOffset, 12)
		Caption("footer", -titleOffset + 18 * scale, 11)

		local entries = {}
		local sector = twoPi / max(1, count)
		local imageSize = previewSize
		if count >= 11 then
			imageSize = imageSize * 0.72
		elseif count >= 9 then
			imageSize = imageSize * 0.84
		end
		local fontSize = max(10, floor((count >= 10 and 11 or count >= 8 and 12 or 14) * scale))
		for i = 1, MAX_ENTRIES do
			local texmod = allowedTexmods[i]
			if texmod then
				local centerAngle = (pi * 0.5) + ((i - 1) * sector)
				local src = RmlPreview(texmod)
				entries[i] = {
					show = true, show_img = src ~= nil, src = src or "",
					hovered = i == hoveredIndex,
					img_x = floor(outerRadius + cos(centerAngle) * previewRadius - imageSize * 0.5 + 0.5),
					img_y = floor(outerRadius - sin(centerAngle) * previewRadius - imageSize * 0.5 + 0.5),
					img_size = floor(imageSize + 0.5),
					text_x = floor(outerRadius + cos(centerAngle) * textRadius + 0.5),
					text_y = floor(outerRadius - sin(centerAngle) * textRadius - fontSize * 0.5 + 0.5),
					font = fontSize,
					label = PrettyName(texmod),
				}
			else
				entries[i] = { show = false, show_img = false, src = "", hovered = false,
					img_x = 0, img_y = 0, img_size = 0, text_x = 0, text_y = 0, font = 10, label = "" }
			end
		end
		model.entries = entries
	end

	local title = CanonicalSideCaption()
	local status = debugAll and "Debug mode: showing every paint scheme in Gamedata/texmods.lua" or "Choose a force paint scheme - missing overrides use the model's native texture"
	local remaining = max(0, ceil(SELECTION_TIMEOUT - selectionElapsed))
	local footer = "LMB SELECT     ESC KEEP CURRENT     TEAM DEFAULT IN " .. remaining .. "s"
	local center1, center2
	if pendingSelection then
		center1, center2 = "APPLYING", PrettyName(pendingSelection)
	else
		center1, center2 = PrettyName(currentSelection), "CURRENT"
	end
	if model.title ~= title then model.title = title end
	if model.status ~= status then model.status = status end
	if model.footer ~= footer then model.footer = footer end
	if model.center1 ~= center1 then model.center1 = center1 end
	if model.center2 ~= center2 then model.center2 = center2 end
end

-- Left click on the menu (RmlUi gets clicks before widgets now).
PickAt = function(event)
	if not menuVisible or completed then return end
	local p = event and event.parameters or {}
	if p.button and p.button ~= 0 then return end -- RmlUi: 0 = left
	local index = FindHoveredIndex(p.mouse_x or -1, vsy - (p.mouse_y or -1))
	if index then
		SelectTexmod(allowedTexmods[index])
	end
end

--[==[ 2026-12: old gl drawing and mouse handling, replaced by RmlUi above
function widget:DrawScreen()
	if not menuVisible or completed then return end

	local mx, my = Spring.GetMouseState()
	hoveredIndex = FindHoveredIndex(mx, my)

	-- Dim only enough to visually separate the radial setup menu from the world.
	gl.Color(0, 0, 0, 0.08)
	gl.Rect(0, 0, vsx, vsy)

	gl.Color(1, 1, 1, 1)
	gl.Text(CanonicalSideCaption(), centerX, centerY + titleOffset, 22 * scale, "oc")
	gl.Color(0.72, 0.72, 0.72, 1)
	gl.Text(debugAll and "Debug mode: showing every paint scheme in Gamedata/texmods.lua" or "Choose a force paint scheme - missing overrides use the model's native texture", centerX, centerY + statusOffset, 12 * scale, "oc")

	for i = 1, #allowedTexmods do
		DrawRingWedge(i, i == hoveredIndex)
	end

	DrawCenter()

	local remaining = max(0, ceil(SELECTION_TIMEOUT - selectionElapsed))
	gl.Color(0.68, 0.68, 0.68, 1)
	gl.Text("LMB SELECT     ESC KEEP CURRENT     TEAM DEFAULT IN " .. remaining .. "s", centerX, centerY - titleOffset + 18 * scale, 11 * scale, "oc")
	gl.Color(1, 1, 1, 1)
	gl.LineWidth(1)
	gl.Texture(false)
end

function widget:MousePress(mx, my, button)
	if not menuVisible or completed then
		return false
	end
	if button ~= 1 then
		return true
	end

	local index = FindHoveredIndex(mx, my)
	if index then
		SelectTexmod(allowedTexmods[index])
	end
	return true
end

function widget:MouseMove(mx, my)
	if menuVisible and not completed then
		hoveredIndex = FindHoveredIndex(mx, my)
	end
end
--]==]

function widget:Update(dt)
	if not model then return end
	MCLUI.Poll()
	UpdateState(dt)
	if menuVisible and not completed then
		local mx, my = Spring.GetMouseState()
		hoveredIndex = FindHoveredIndex(mx, my)
	end
	UpdateDocument()
end

function widget:Shutdown()
	if MCLUI then
		MCLUI.CloseDocument(document, model and MODEL_NAME)
	end
	document, model = nil, nil
end

function widget:KeyPress(key)
	if not menuVisible or completed then
		return false
	end
	if key == 27 then
		FinishSelector()
		return true
	end
	return true
end

function widget:TextCommand(command)
	local normalized = string.lower(tostring(command or ""))
	normalized = string.match(normalized, "^%s*(.-)%s*$") or normalized
	if normalized ~= "texmod" and normalized ~= "texmodall" then
		return false
	end

	return HandleTexmodCommand(normalized)
end

function widget:IsAbove(mx, my)
	return menuVisible and not completed
end

function widget:GetTooltip(mx, my)
	if not menuVisible or not hoveredIndex then return nil end
	local texmod = allowedTexmods[hoveredIndex]
	local preview = previewPaths[texmod] and " Preview: " .. previewPaths[texmod] .. "." or ""
	if texmod == TEXMOD.DEFAULT_TEXMOD then
		return "Team: disable texture overrides and use each model's native texture." .. preview
	end
	local display = TEXMOD.GetTexmodDisplayName(texmod, texmodData)
	return display .. " (" .. texmod .. "): use *_" .. texmod .. ".dds where available; otherwise try the faction override, then the model's native texture." .. preview
end
