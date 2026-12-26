function widget:GetInfo()
	return {
		name		= "MC:L - Uplink Strike Area",
		desc		= "Area targeting for Orbital Uplink strikes: impact zone at the cursor; click to fire at the default size, or hold and drag to size it and release to fire",
		author		= "Claude for MCL",
		date		= "19/12/2026",
		license		= "GNU GPL v2",
		layer		= 0,
		enabled		= true,
	}
end

-- Radius limits and colours come from the same file the synced gadget uses
-- (LuaRules/Gadgets/outpost_uplink.lua), keyed by the command's action name.
local STRIKE_AREAS = VFS.Include("LuaRules/Configs/uplink_strikes.lua", nil, VFS.ZIP)

-- Hologram look. The ring is geometry with a fixed world thickness. The hazard stripes and scan lines
-- are a tileable texture laid in world units from the zone's centre, so a bigger zone shows more
-- stripes instead of bigger ones. IMPACT ZONE (bt_oldstyle) is a decal of fixed world size.
-- All artwork is white and tinted with the strike's colour. Textures: project orbital-strikes/make_impact_zone.py.
local TILE_TEXTURE	= "bitmaps/ui/impact_zone_tile.png"
local TEXT_TEXTURE	= "bitmaps/ui/impact_zone_text.png"
local TILE_SIZE		= 192	-- elmos covered by one stripe tile (4 stripes)
local TEXT_W, TEXT_H = 380, 190	-- elmos covered by the text decal
local FADE_X, FADE_Z = 240, 130	-- stripes fade out inside this ellipse, behind the text
local RING_HALF		= 4		-- half the ring's thickness, elmos
local RING_GLOW		= 14	-- glow width either side of the ring
local MESH_STEP		= 30	-- radial spacing of the stripe mesh (it follows the terrain)
local SEGMENTS		= 72
local LIFT			= 4		-- elmos above the ground

local spGetActiveCommand	= Spring.GetActiveCommand
local spGetActiveCmdDesc	= Spring.GetActiveCmdDesc
local spSetActiveCommand	= Spring.SetActiveCommand
local spGetMouseState		= Spring.GetMouseState
local spTraceScreenRay		= Spring.TraceScreenRay
local spGiveOrder			= Spring.GiveOrder
local spGetModKeyState		= Spring.GetModKeyState
local spGetTimer			= Spring.GetTimer
local spDiffTimers			= Spring.DiffTimers
local glColor				= gl.Color
local glTexture				= gl.Texture
local glBlending			= gl.Blending
local glDepthTest			= gl.DepthTest
local glDrawGroundQuad		= gl.DrawGroundQuad
local glBeginEnd			= gl.BeginEnd
local glVertex				= gl.Vertex
local glTexCoord			= gl.TexCoord
local spGetGroundHeight		= Spring.GetGroundHeight
local spGetMyTeamID			= Spring.GetMyTeamID
local spGetTeamRulesParam	= Spring.GetTeamRulesParam
local GL_QUAD_STRIP			= GL.QUAD_STRIP
local GL_SRC_ALPHA			= GL.SRC_ALPHA
local GL_ONE				= GL.ONE
local GL_ONE_MINUS_SRC_ALPHA = GL.ONE_MINUS_SRC_ALPHA
local sqrt, max, min, sin, cos, ceil, pi = math.sqrt, math.max, math.min, math.sin, math.cos, math.ceil, math.pi

local DRAG_DEADZONE = 8	-- pixels the mouse must move while held before the drag sizes the zone
local FLASH_TIME	= 1.6	-- seconds the zone flashes and fades once the strike is called, refused or cancelled
local FLASH_SHARP	= 0.75	-- of which this long is spent on the three sharp flashes
local CALLED_COLOUR	= {0.1, 1, 0.2}		-- green: the strike is on its way
local REFUSED_COLOUR	= {1, 0.12, 0.08}	-- red: cancelled, or it can't be carried out
local ANSWER_TIME	= 5		-- seconds to wait for the gadget's answer before taking the strike as refused

local area		-- STRIKE_AREAS entry of the active strike command, or nil
local cmdID		-- its command ID
local centre	-- {x, y, z} while the button is held after placing the zone
local pressX, pressY	-- screen position of that press
local resizing	-- true once the held mouse has left the dead zone
local radius	-- current radius
local cursor	-- {x, y, z} ground position under the cursor
local startTimer = spGetTimer()
local flash		-- {x, z, r, timer, colour}: the zone just called, refused or cancelled
local pending	-- the zone just ordered, until the gadget has accepted or refused the strike

local function Reset()
	centre, pressX, pressY, resizing = nil, nil, nil, false
	radius = area and area.defaultRadius
end

local function GroundUnderMouse(mx, my)
	local kind, pos = spTraceScreenRay(mx, my, true)
	if kind == "ground" and pos then
		return pos
	end
end

local function Flash(x, z, r, colour)
	flash = {x, z, r, spGetTimer(), colour}
end

-- outpost_uplink.lua moves UPLINK_ARTILLERY on when it accepts a strike and counts up
-- UPLINK_REFUSED when it turns one down
local function StrikeAnswers(teamID)
	return spGetTeamRulesParam(teamID, "UPLINK_ARTILLERY"), spGetTeamRulesParam(teamID, "UPLINK_REFUSED")
end

local function CheckPending()
	local ready, refused = StrikeAnswers(pending.teamID)
	local colour
	if ready ~= pending.ready then -- first: with several uplinks selected one fires and the others are refused
		colour = CALLED_COLOUR
	elseif refused ~= pending.refused or spDiffTimers(spGetTimer(), pending.timer) > ANSWER_TIME then
		colour = REFUSED_COLOUR
	end
	if colour then
		Flash(pending.x, pending.z, pending.r, colour)
		pending = nil
	end
end

local function Fire()
	local _, ctrl, _, shift = spGetModKeyState()
	local opts = {}
	if shift then opts[#opts + 1] = "shift" end
	if ctrl then opts[#opts + 1] = "ctrl" end
	local teamID = spGetMyTeamID()
	local ready, refused = StrikeAnswers(teamID)
	pending = {x = centre[1], z = centre[3], r = radius, colour = area.colour, timer = spGetTimer(),
		teamID = teamID, ready = ready, refused = refused}
	flash = nil
	spGiveOrder(cmdID, {centre[1], centre[2], centre[3], radius}, opts)
	spSetActiveCommand(nil)
	area, cmdID = nil, nil -- so Update does not take the end of the command for a cancel
	Reset()
end

function widget:Update()
	if pending then CheckPending() end
	local cmdIndex, activeID = spGetActiveCommand()
	local newArea
	if activeID then
		local desc = spGetActiveCmdDesc(cmdIndex)
		newArea = desc and desc.action and STRIKE_AREAS[desc.action]
	end
	if newArea ~= area or (newArea and activeID ~= cmdID) then
		local pos = area and not newArea and (centre or cursor)
		if pos then Flash(pos[1], pos[3], radius, REFUSED_COLOUR) end -- the command ended without firing
		area, cmdID = newArea, newArea and activeID or nil
		Reset()
	end
	if not area then return end
	local mx, my = spGetMouseState()
	cursor = GroundUnderMouse(mx, my) or cursor
end

function widget:MousePress(mx, my, button)
	if not area then return false end
	--local screen = WG.Chili and WG.Chili.Screen0
	--if screen and screen.IsAbove and screen:IsAbove(mx, my) then return false end -- a click on the UI
	-- 2026-12: the UI is RmlUi now (Chili removed)
	if WG.MCLUI and WG.MCLUI.IsAbove() then return false end -- a click on the UI
	if button == 1 then
		local pos = GroundUnderMouse(mx, my)
		if not pos then return true end -- clicked the sky or off the map: ignore, keep the command
		centre = {pos[1], pos[2], pos[3]}
		pressX, pressY = mx, my
		resizing = false
		radius = area.defaultRadius
		return true -- capture the mouse: MouseMove / MouseRelease come to us
	elseif button == 3 and centre then -- right click while sizing: drop the zone, keep the command
		Flash(centre[1], centre[3], radius, REFUSED_COLOUR)
		Reset()
		return true
	end
	return false -- right click with nothing placed: the engine cancels the command as usual
end

function widget:MouseMove(mx, my, dx, dy, button)
	if not (area and centre) then return end
	if not resizing then
		local ddx, ddy = mx - pressX, my - pressY
		resizing = ddx * ddx + ddy * ddy > DRAG_DEADZONE * DRAG_DEADZONE
	end
	if resizing then
		local pos = GroundUnderMouse(mx, my)
		if pos then
			local gx, gz = pos[1] - centre[1], pos[3] - centre[3]
			radius = max(area.minRadius, min(area.maxRadius, sqrt(gx * gx + gz * gz)))
		end
	end
end

function widget:MouseRelease(mx, my, button)
	if button == 1 and area and centre then
		Fire() -- a plain click fires at the default size, a drag at the dragged size
	end
	return -1
end

local cosT, sinT = {}, {}
for i = 0, SEGMENTS do
	cosT[i], sinT[i] = cos(2 * pi * i / SEGMENTS), sin(2 * pi * i / SEGMENTS)
end

-- The stripe mesh: rings of vertices out to just inside the ring, with ground heights, texture
-- coordinates and the text fade baked in. Rebuilt only when the zone moves or resizes.
-- Two caches: the zone being placed and the one ordered or flashing can be on screen together.
local meshCache = {}
local function BuildMesh(cx, cz, r, slot)
	local cache = meshCache[slot]
	if cache and cache.x == cx and cache.z == cz and cache.r == r then return cache.mesh end
	local mesh
	local rEnd = r - RING_HALF - 2
	local n = ceil(rEnd / MESH_STEP)
	mesh = {}
	for k = 0, n do
		local rr = rEnd * k / n
		local ring = {}
		for i = 0, SEGMENTS do
			local dx, dz = rr * cosT[i], rr * sinT[i]
			local ex, ez = dx / FADE_X, dz / FADE_Z
			local fade = 0.12 + 0.88 * max(0, min(1, (sqrt(ex * ex + ez * ez) - 0.8) / 0.5))
			local x, z = cx + dx, cz + dz
			ring[i] = {x, spGetGroundHeight(x, z) + LIFT, z, dx / TILE_SIZE, dz / TILE_SIZE, fade}
		end
		mesh[k] = ring
	end
	meshCache[slot] = {x = cx, z = cz, r = r, mesh = mesh}
	return mesh
end

local function StripeVerts(m, c, alpha)
	for k = 0, #m - 1 do
		local a, b = m[k], m[k + 1]
		glBeginEnd(GL_QUAD_STRIP, function()
			for i = 0, SEGMENTS do
				local v = a[i]
				glColor(c[1], c[2], c[3], alpha * v[6]); glTexCoord(v[4], v[5]); glVertex(v[1], v[2], v[3])
				v = b[i]
				glColor(c[1], c[2], c[3], alpha * v[6]); glTexCoord(v[4], v[5]); glVertex(v[1], v[2], v[3])
			end
		end)
	end
end

-- Untextured band between radii r0 and r1, alpha a0 at r0 fading to a1 at r1.
local function BandVerts(cx, cz, r0, r1, c, a0, a1)
	for i = 0, SEGMENTS do
		local x, z = cx + r0 * cosT[i], cz + r0 * sinT[i]
		glColor(c[1], c[2], c[3], a0); glVertex(x, spGetGroundHeight(x, z) + LIFT, z)
		x, z = cx + r1 * cosT[i], cz + r1 * sinT[i]
		glColor(c[1], c[2], c[3], a1); glVertex(x, spGetGroundHeight(x, z) + LIFT, z)
	end
end

local function DrawZone(cx, cz, r, c, alpha, slot)
	glTexture(TILE_TEXTURE)
	StripeVerts(BuildMesh(cx, cz, r, slot or 1), c, alpha)
	glTexture(TEXT_TEXTURE)
	glColor(c[1], c[2], c[3], alpha)
	glDrawGroundQuad(cx - TEXT_W / 2, cz - TEXT_H / 2, cx + TEXT_W / 2, cz + TEXT_H / 2, false, 0, 0, 1, 1)
	glTexture(false)
	local g = 0.55 * alpha
	glBeginEnd(GL_QUAD_STRIP, BandVerts, cx, cz, r - RING_HALF, r + RING_HALF, c, alpha, alpha)			-- ring
	glBeginEnd(GL_QUAD_STRIP, BandVerts, cx, cz, r + RING_HALF, r + RING_HALF + RING_GLOW, c, g, 0)		-- outer glow
	glBeginEnd(GL_QUAD_STRIP, BandVerts, cx, cz, r - RING_HALF, r - RING_HALF - RING_GLOW, c, g, 0)		-- inner glow
	glBeginEnd(GL_QUAD_STRIP, BandVerts, cx, cz, r - 21, r - 19, c, 0.45 * alpha, 0.45 * alpha)			-- thin inner ring
end

-- Three sharp flashes, green or red, then the zone fades away.
local function DrawFlash()
	local t = spDiffTimers(spGetTimer(), flash[4])
	if t >= FLASH_TIME then flash = nil return end
	local alpha
	if t < FLASH_SHARP then
		alpha = 0.6 + 0.4 * cos(t * 2 * pi / 0.25)
	else
		alpha = 1 - (t - FLASH_SHARP) / (FLASH_TIME - FLASH_SHARP)
	end
	glBlending(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA)
	DrawZone(flash[1], flash[2], flash[3], flash[5], alpha, 2)
	glBlending(GL_SRC_ALPHA, GL_ONE)
	DrawZone(flash[1], flash[2], flash[3], flash[5], alpha * 0.5, 2)
end

local function DrawPending()
	glBlending(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA)
	DrawZone(pending.x, pending.z, pending.r, pending.colour, 0.85, 2)
	glBlending(GL_SRC_ALPHA, GL_ONE)
	DrawZone(pending.x, pending.z, pending.r, pending.colour, 0.85 * 0.3, 2)
end

function widget:DrawWorldPreUnit()
	if not (area or flash or pending) then return end
	glDepthTest(false)
	if pending then DrawPending() elseif flash then DrawFlash() end
	local pos = area and (centre or cursor)
	-- a zone dropped while sizing flashes where the cursor is: keep the next one out of its way
	if flash and not centre and spDiffTimers(spGetTimer(), flash[4]) < FLASH_SHARP then pos = nil end
	if not pos then
		glBlending(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA)
		glColor(1, 1, 1, 1)
		return
	end
	local c = area.colour
	local t = spDiffTimers(spGetTimer(), startTimer)
	local alpha = 0.85 + 0.07 * sin(t * 2.0) -- slow, gentle pulse (no flicker)

	glBlending(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA)
	DrawZone(pos[1], pos[3], radius, c, alpha)
	glBlending(GL_SRC_ALPHA, GL_ONE) -- additive pass for the glow
	DrawZone(pos[1], pos[3], radius, c, alpha * 0.3)
	if centre and resizing then -- faint outer limit while sizing
		glBlending(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA)
		glColor(c[1], c[2], c[3], 0.3)
		gl.LineWidth(1)
		gl.DrawGroundCircle(pos[1], pos[2], pos[3], area.maxRadius, 64)
	end
	glBlending(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA)
	glColor(1, 1, 1, 1)
end
