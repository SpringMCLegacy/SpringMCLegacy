
function widget:GetInfo()
  return {
    name      = "MC:L - Aircraft Selection Buttons",
    desc      = "Automatically creates selection buttons for newly entered aircraft.",
    author    = "Ray Modified by Godde, Szunti, kmar",
    date      = "Sep 6, 2011",
    license   = "GNU GPL, v2 or later",
    layer     = 0,
    enabled   = true  --  loaded by default?
  }
end

-----------------------------
-- Customisable parameters
-----------------------------
local MAX_ICONS = 15
local ICON_SIZE_X = 80
local ICON_SIZE_Y = 80
local CONDENSE = false -- show one icon for all planes of same type
local POSITION_X = 0.5 -- horizontal centre of screen
local POSITION_Y = 0.175 -- near bottom, not used
local useModels = false

-- 2026-12 (MCL): drawn with RmlUi (LuaUI/rml/plane_select.rml) instead of gl.
-- Same buttons (build pic, health bar, fuel, stack count), same clicks: left
-- selects (Shift adds), middle selects and moves the camera there. The row
-- stays centred at the bottom until it is moved with Ctrl+drag.
local RML_FILE   = "LuaUI/rml/plane_select.rml"
local MODEL_NAME = "mcl_plane_select"
local MCLUI, document, model
local savedPositions = {}
local hoveredIcon -- 0-based index of the button under the mouse, or nil
local lastIconsKey
local EmptyIcon, BuildIcons, ClickIcon -- defined further down
local Press = {} -- button press in progress: index, button

-------------------------------------------------------------------------------
-- Localisations
-------------------------------------------------------------------------------

local floor                    = math.floor
local fmod                     = math.fmod
local insert                   = table.insert

----------------
-- OpenGL
----------------
local glBlending               = gl.Blending
local glBlendFunc              = gl.BlendFunc
local glClear                  = gl.Clear
local glColor                  = gl.Color
local glCulling                = gl.Culling
local glDepthMask              = gl.DepthMask
local glDepthTest              = gl.DepthTest
local glLighting               = gl.Lighting
local glMaterial               = gl.Material
local glPopMatrix              = gl.PopMatrix
local glPushMatrix             = gl.PushMatrix
local glRect                   = gl.Rect
local glRotate                 = gl.Rotate
local glScale                  = gl.Scale
local glScissor                = gl.Scissor
local glShape                  = gl.Shape
local glTexRect                = gl.TexRect
local glText                   = gl.Text
local glTexture                = gl.Texture
local glTranslate              = gl.Translate
local glUnit                   = gl.Unit
local glUnitShape              = gl.UnitShape
local glDrawGroundCircle	   = gl.DrawGroundCircle


-----------------
-- Unsynced Read
-----------------
local GetUnitDefDimensions   = Spring.GetUnitDefDimensions
local GetUnitDefID           = Spring.GetUnitDefID
local GetUnitHealth 		 = Spring.GetUnitHealth
local GetUnitRulesParam 	 = Spring.GetUnitRulesParam
local GetMyTeamID            = Spring.GetMyTeamID
local GetTeamUnitsSorted     = Spring.GetTeamUnitsSorted
local GetModKeyState         = Spring.GetModKeyState
local GetMouseState          = Spring.GetMouseState
local GetUnitPosition        = Spring.GetUnitPosition

--------------------
-- Unsynced Control
--------------------
local SelectUnitArray        = Spring.SelectUnitArray
local SendCommands           = Spring.SendCommands

-----------------------------------------------------
-- Constants
-----------------------------------------------------
local MINIMAP_X_MUL          = 1/(Game.mapX*512)
local MINIMAP_Y_MUL          = 1/(Game.mapY*512)

-----------------
-- OpenGl
-----------------
local GL_FRONT                  = GL.FRONT
local GL_LINE_LOOP              = GL.LINE_LOOP
local GL_QUADS                  = GL.QUADS
local GL_ONE                    = GL.ONE
local GL_ONE_MINUS_SRC_ALPHA    = GL.ONE_MINUS_SRC_ALPHA
local GL_SRC_ALPHA              = GL.SRC_ALPHA
local GL_DEPTH_BUFFER_BIT       = GL.DEPTH_BUFFER_BIT

--require("colors.lua")

---------------------------------------------------------------------------
-- Variables
-------------------------------------------------------------------------------

local DrawUnitIcons
local vsx, vsy = widgetHandler:GetViewSizes()

function widget:ViewResize(viewSizeX, viewSizeY)
  vsx = viewSizeX
  vsy = viewSizeY
  lastIconsKey = nil
  if MCLUI then MCLUI.UpdateScale() end
end

local X_MIN = 0
local X_MAX = 0
local Y_MIN = 0
local Y_MAX = 0
local drawTable = {}
local PlaneList = {}
local activePress = false
-------------------------------------------------------------------------------
-------------------------------------------------------------------------------

local function IsPlane(unitID)
	local udef = GetUnitDefID(unitID)
	local ud = UnitDefs[udef]
	if ud.canFly == true and not ud.customParams.dropship then  --- can fly
		return true
    end
	return false
end

-- The buttons are RmlUi elements now; the index under the mouse comes from
-- their mouseover/mouseout events. Returns -1 when the mouse is not on one.
local function MouseOverIcon(x, y)
	if not drawTable or not hoveredIcon or not drawTable[hoveredIcon + 1] then return -1 end
	return hoveredIcon
end

-- Unit pictures: same lookup as the engine's build pictures (see Unit Deck).
local unitPicCache = {}
local function UnitPic(unitDefID)
	local pic = unitPicCache[unitDefID]
	if pic then return pic end
	local ud = UnitDefs[unitDefID]
	pic = ""
	if ud then
		if ud.buildpicname and ud.buildpicname ~= "" then
			pic = "/unitpics/" .. ud.buildpicname
		else
			for _, ext in ipairs({".dds", ".png", ".pcx", ".bmp"}) do
				if VFS.FileExists("unitpics/" .. ud.name .. ext) then
					pic = "/unitpics/" .. ud.name .. ext
					break
				end
			end
		end
	end
	unitPicCache[unitDefID] = pic
	return pic
end

--[==[ 2026-12: old gl drawing, replaced by the RmlUi document
local function DrawBoxes(number)
	glColor({ 0, 0, 0, 0.65 })
	X_MIN = POSITION_X*vsx-0.5*number*ICON_SIZE_X
	X_MAX = POSITION_X*vsx+0.5*number*ICON_SIZE_X
	Y_MIN = 0 + 16  --POSITION_Y*vsy+0.5*ICON_SIZE_Y
	Y_MAX = Y_MIN + ICON_SIZE_Y  --POSITION_Y*vsy-0.5*ICON_SIZE_Y
	local X1 = X_MIN
	local ct = 0
	while (ct < number) do
		ct = ct + 1
		local X2 = X1 + ICON_SIZE_X

		glShape(GL_LINE_LOOP, {
	    { v = { X1, Y_MIN } },
	    { v = { X2, Y_MIN } },
	    { v = { X2, Y_MAX } },
	    { v = { X1, Y_MAX } },
		})
		X1 = X2

	end
end

local function SetupModelDrawing()
  glDepthTest(true)
  glDepthMask(true)
  glCulling(GL_FRONT)
  glLighting(true)
  glBlending(false)
  glMaterial({
    ambient  = { 1.0, 1.0, 1.0, 1.0 },
    diffuse  = { 1.0, 1.0, 1.0, 1.0 },
    emission = { 0.0, 0.0, 0.0, 1.0 },
    specular = { 0.3, 0.2, 0.2, 1.0 },
    shininess = 16.0
  })
end


local function RevertModelDrawing()
  glBlending(true)
  glLighting(false)
  glCulling(false)
  glDepthMask(false)
  glDepthTest(false)
end

local function CenterUnitDef(unitDefID)
  local ud = UnitDefs[unitDefID]
  if (not ud) then
    return
  end
  if (not ud.dimensions) then
    ud.dimensions = GetUnitDefDimensions(unitDefID)
  end
  if (not ud.dimensions) then
    return
  end

  local d = ud.dimensions
  local xSize = (d.maxx - d.minx)
  local ySize = (d.maxy - d.miny)
  local zSize = (d.maxz - d.minz)

  local hSize -- maximum horizontal dimension
  if (xSize > zSize) then hSize = xSize else hSize = zSize end

  -- aspect ratios
  local mAspect = hSize / ySize
  local vAspect = ICON_SIZE_X / ICON_SIZE_Y

  -- scale the unit to the box (maxspect)
  local scale
  if (mAspect > vAspect) then
    scale = (ICON_SIZE_X / hSize)
  else
    scale = (ICON_SIZE_Y / ySize)
  end
  scale = scale * 0.8
  glScale(scale, scale, scale)

  -- translate to the unit's midpoint
  local xMid = 0.5 * (d.maxx + d.minx)
  local yMid = 0.5 * (d.maxy + d.miny)
  local zMid = 0.5 * (d.maxz + d.minz)
  glTranslate(-xMid, -yMid, -zMid)
end



local function DrawUnitModels(number)
	if not drawTable then
		return -1
	end

	local ct = 0
	local X1, X2
	glTexture(false)
	SetupModelDrawing()

	glScissor(true)
	while (ct < number) do
		ct = ct + 1

		glPushMatrix()
		X1 = X_MIN+(ICON_SIZE_X*(ct-1))
		X2 = X1+ICON_SIZE_X

		glScissor(X1, Y_MIN, X2 - X1, Y_MAX - Y_MIN)

		glTranslate(0.5*(X2+X1), 0.5*(Y_MAX+Y_MIN), 0)
		glRotate(-90.0, 1, 0, 0)

		CenterUnitDef(drawTable[ct].unitDefID)

		glUnitShape(drawTable[ct].unitDefID, GetMyTeamID())

		glScissor(false)
		glPopMatrix()

		if CONDENSE then
			local NumberCondensed = #drawTable[ct].units
			if NumberCondensed > 1 then
				glText(NumberCondensed, (X1 + X2) * 0.5, Y_MAX + 2, ICON_SIZE_Y * 0.25, "oc")
			end

		end
	end
	RevertModelDrawing()
end

local function DrawUnitBuildPics(number)
	if not drawTable then
		return -1
	end

	local ct = 0
	local X1, X2
	X1 = X_MIN

	glColor(1,1,1,1)
	while (ct < number) do
		ct = ct + 1
		X2 = X1+ICON_SIZE_X

		glTexture("#" .. drawTable[ct].unitDefID)
		glTexRect(X1, Y_MIN, X2, Y_MAX)
		glTexture(false)

		X1 = X2

		if CONDENSE then
			local NumberCondensed = #drawTable[ct].units
			if NumberCondensed > 1 then
				glText(NumberCondensed, (X1 - ICON_SIZE_X / 2), Y_MAX + 2,ICON_SIZE_Y * 0.25, "oc")
			end
			--++kmar 07-01-2016 added fuel indicator for unstacked aircraft
		else


			local sHP, sMaxHP = GetUnitHealth(drawTable[ct].units)
			local sRatio = sHP/sMaxHP

			if sRatio > 0.75 then
				glColor(0,1,0)
			else
				if sRatio > 0.5 then
					glColor(1,1,0)
				else
					glColor(1,0,0)
				end
			end
			glRect( X1 - ICON_SIZE_X, Y_MAX, X1 - ICON_SIZE_X*(1 - (sHP/sMaxHP) ), Y_MAX - 4)
			glColor(1,1,1)
			local sFuel = floor(GetUnitRulesParam(drawTable[ct].units, "fuel") or 0)
			glText(sFuel, X1, Y_MIN + 2,ICON_SIZE_Y * 0.18, "or")
			----kmar 07-01-2016
		end

	end
end

local function MouseOverIcon(x, y)
	if not drawTable then return -1 end

	local NumOfIcons = #drawTable
	if (x < X_MIN)   then return -1 end
	if (x > X_MAX)   then return -1 end
	if (y < Y_MIN)   then return -1 end
	if (y > Y_MAX)   then return -1 end

	local icon = floor((x-X_MIN)/ICON_SIZE_X)
	if (icon < 0) then
		icon = 0
	end
	if (icon >= NumOfIcons) then
		icon = (NumOfIcons - 1)
	end
	return icon
end


function DrawIconQuad(iconPos, color)
  local X1 = X_MIN + (ICON_SIZE_X * iconPos)
  local X2 = X1 + ICON_SIZE_X

  glColor(color)
  glBlendFunc(GL_SRC_ALPHA, GL_ONE)
  glShape(GL_QUADS, {
    { v = { X1, Y_MIN } },
    { v = { X2, Y_MIN } },
    { v = { X2, Y_MAX } },
    { v = { X1, Y_MAX } },
  })

  glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA)
end
--]==]

------------------------------------------------------------------------------------------------------------------------------------
------------------------------------------------------------------------------------------------------------------------------------
------------------------------------------------------------------------------------------------------------------------------------
local Clicks = {}
local mouseOnUnitID = nil


function widget:Initialize()
	if useModels then
		DrawUnitIcons = DrawUnitModels
	else
		DrawUnitIcons = DrawUnitBuildPics
	end

	MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
	if not MCLUI then
		Spring.Echo("[Aircraft Selection Buttons] RmlUi is not available")
		widgetHandler:RemoveWidget(self)
		return
	end
	local icons = {}
	for i = 1, MAX_ICONS do icons[i] = EmptyIcon() end
	-- RmlUi mouse buttons: 0 left, 1 right, 2 middle (gl call-ins: 1 left, 2 middle)
	local RML_BUTTON = { [0] = 1, [2] = 2 }
	document, model = MCLUI.LoadDocument(RML_FILE, {
		name = MODEL_NAME,
		data = {
			count = 0,
			width = 140,
			icons = icons,
			press = function(event, index)
				local p = event and event.parameters or {}
				Press.index, Press.button = tonumber(index), RML_BUTTON[tonumber(p.button) or 0]
			end,
			release = function(event, index)
				local p = event and event.parameters or {}
				local button = RML_BUTTON[tonumber(p.button) or 0]
				if MCLUI.IsMoveMode() then Press.index = nil return end
				if Press.index and Press.index == tonumber(index) and button and button == Press.button then
					ClickIcon(Press.index, button)
				end
				Press.index = nil
			end,
			hover = function(event, index) hoveredIcon = tonumber(index) end,
			unhover = function(event, index) if hoveredIcon == tonumber(index) then hoveredIcon = nil end end,
		},
	})
	if not document then
		widgetHandler:RemoveWidget(self)
		return
	end
	MCLUI.MakeDraggable(document:GetElementById("planes"), savedPositions, "planes")
--[[
  local _, _, spec = Spring.GetPlayerInfo(Spring.GetMyPlayerID())
  if spec then
   -- WG.RemoveWidget(self)
   -- return false
  end
]]--

end

--[[function widget:GetConfigData(data)
  return {
    position_x = POSITION_X,
    position_y = POSITION_Y,
    max_icons = MAX_ICONS
  }
end

function widget:SetConfigData(data)
  POSITION_X = data.position_x or POSITION_X
	POSITION_Y = data.position_y or POSITION_Y
	MAX_ICONS = data.max_icons or MAX_ICONS
end]]


function widget:Update()
	PlaneList = {}
	local myUnits = GetTeamUnitsSorted(GetMyTeamID())
	local unitCount = 0
	for unitDefID, unitTable in pairs(myUnits) do
		if type(unitTable) == 'table' then
			for count, unitID in pairs(unitTable) do
				if count ~= 'n' and IsPlane(unitID) then
					unitCount = unitCount + 1
					if PlaneList[unitDefID] then
						insert(PlaneList[unitDefID], unitID)
					else
						PlaneList[unitDefID] = {unitID}
					end
				end
			end
		else

		end
	end

	if unitCount >= MAX_ICONS then
		CONDENSE = true
	else
		CONDENSE = false
	end

	if model then
		MCLUI.Poll()
		BuildIcons()
	end

end



--[[function widget:TweakMouseMove(x, y, dx, dy, button)
	local right = (x + (0.5*MAX_ICONS*ICON_SIZE_X))/vsx
	local left = (x - (0.5*MAX_ICONS*ICON_SIZE_X))/vsx
	local top = (y + (0.5*ICON_SIZE_Y))/vsy
	local bottom = (y - (0.5*ICON_SIZE_Y))/vsy
	if right > 1 then
		right = 1
		left = 1 - (MAX_ICONS*ICON_SIZE_X)/vsx
	end
	if left < 0 then
		left = 0
		right = (MAX_ICONS*ICON_SIZE_X)/vsx
	end
	if top > 1 then
		top = 1
		bottom = 1 - ICON_SIZE_Y/vsy
	end
	if bottom < 0 then
		bottom = 0
		top = ICON_SIZE_Y/vsy
	end

	POSITION_X = 0.5*(right+left)
	POSITION_Y = 0.5*(top+bottom)
end

function widget:TweakMousePress(x, y, button)
	local iconNum = MouseOverIcon(x, y)
  if iconNum >= 0 then return true end
end

function widget:MouseWheel(up, value)
	if not widgetHandler:InTweakMode() then return false end

	local x,y,_,_,_ = Spring.GetMouseState()
	local iconNum = MouseOverIcon(x, y)
  if iconNum < 0 then return false end

	if up then
		MAX_ICONS = MAX_ICONS + 1
	else
		MAX_ICONS = MAX_ICONS - 1
		if MAX_ICONS < 1 then MAX_ICONS = 1 end
	end
	return true
end]]

-- What used to be drawn every frame: build drawTable, push it to the
-- document when something shown changed.
-- Aerofighter deck width in dp: 102dp per tile (see plane_select.rml), at
-- least as wide as the AEROFIGHTER tab.
local function DeckWidth(n)
	return math.max(140, n * 102 + 6)
end

EmptyIcon = function()
	return { show = false, pic = "", name = "", hp_show = false, hp_pct = 0, hp_color = "#00ff00ff", hp_text = "",
		fuel_show = false, fuel = "", count_show = false, count = "" }
end

BuildIcons = function()
	local noOfIcons = 0
	drawTable = {}

	for unitDefID, units in pairs(PlaneList) do
		if CONDENSE then
			insert(drawTable, {unitDefID = unitDefID, units = units})
			noOfIcons = noOfIcons + 1
		else
			for _, unitID in pairs(units) do
				insert(drawTable, {unitDefID = unitDefID, units = unitID})
			end
			noOfIcons = noOfIcons + #units
		end
	end
	if noOfIcons > MAX_ICONS then
		noOfIcons = MAX_ICONS
	end

	local icons, keyParts = {}, {}
	for ct = 1, MAX_ICONS do
		local entry = ct <= noOfIcons and drawTable[ct]
		local icon = EmptyIcon()
		if entry then
			icon.show = true
			icon.pic = UnitPic(entry.unitDefID)
			icon.name = UnitDefs[entry.unitDefID] and UnitDefs[entry.unitDefID].humanName or ""
			if CONDENSE then
				local NumberCondensed = #entry.units
				if NumberCondensed > 1 then
					icon.count_show, icon.count = true, tostring(NumberCondensed)
				end
			else
				--++kmar 07-01-2016 added fuel indicator for unstacked aircraft
				local sHP, sMaxHP = GetUnitHealth(entry.units)
				if sHP and sMaxHP and sMaxHP > 0 then
					local sRatio = sHP/sMaxHP
					icon.hp_show = true
					icon.hp_pct = floor(sRatio * 100)
					icon.hp_color = (sRatio > 0.75 and "#00ff00ff") or (sRatio > 0.5 and "#ffff00ff") or "#ff0000ff"
					icon.hp_text = tostring(floor(sHP))
				end
				icon.fuel_show = true
				icon.fuel = tostring(floor(GetUnitRulesParam(entry.units, "fuel") or 0))
			end
			keyParts[#keyParts + 1] = icon.pic .. ":" .. icon.hp_text .. ":" .. icon.fuel .. ":" .. icon.count
		end
		icons[ct] = icon
	end

	local key = noOfIcons .. "|" .. table.concat(keyParts, ",")
	if key == lastIconsKey or not model then return end
	local countChanged = model.count ~= noOfIcons
	lastIconsKey = key
	model.icons = icons
	model.count = noOfIcons
	model.width = DeckWidth(noOfIcons)
	-- centred along the bottom until the player moves it
	if countChanged and not savedPositions.planes and document then
		local bar = document:GetElementById("planes")
		if bar then
			local vsx = Spring.GetViewGeometry()
			local dp = (MCLUI.context and MCLUI.context.dp_ratio) or 1
			bar.style.left = string.format("%dpx", floor((vsx - DeckWidth(noOfIcons) * dp) * 0.5 + 0.5))
		end
	end
end

ClickIcon = function(iconNum, button)
	local entry = drawTable[iconNum+1]
	if not entry then return end
	local unitID = entry.units
	local unitDefID = entry.unitDefID

	if type(unitID) == 'table' then
		if Clicks[unitDefID] then
			Clicks[unitDefID] = Clicks[unitDefID] + 1
		else
			Clicks[unitDefID] = 1
		end
		unitID = unitID[fmod(Clicks[unitDefID], #unitID)+1]
	end

	local alt, ctrl, meta, shift = GetModKeyState()

	if (button == 1) then -- left mouse
		SelectUnitArray({unitID}, shift) -- ++kmar 05-01-2016 - allow shift clicking to append
	elseif (button == 2) then -- middle mouse
		SelectUnitArray({unitID}, shift) -- ++kmar 05-01-2016
		SendCommands({"viewselection"})
	end
end

--[==[ 2026-12: old DrawScreen
function widget:DrawScreen()

	--[[if widgetHandler:InTweakMode() then
		DrawBoxes(MAX_ICONS)
		local line1 = "Idle cons tweak mode"
		local line2 = "Click and drag here to move icons around, hover over icons and move mouse wheel to change max number of icons"
		gl.Text(line1, POSITION_X*vsx, POSITION_Y*vsy, 15, "c")
		gl.Text(line2, POSITION_X*vsx, (POSITION_Y*vsy)-10, 10, "c")
		return
	end]]

	local noOfIcons = 0
	drawTable = {}

	for unitDefID, units in pairs(PlaneList) do
		if CONDENSE then
			insert(drawTable, {unitDefID = unitDefID, units = units})
			noOfIcons = noOfIcons + 1
		else
			for _, unitID in pairs(units) do
				insert(drawTable, {unitDefID = unitDefID, units = unitID})
			end
			noOfIcons = noOfIcons + #units
		end


	end
	if noOfIcons > MAX_ICONS then
		noOfIcons = MAX_ICONS
	elseif noOfIcons == 0 then
		return
	end
	glClear(GL_DEPTH_BUFFER_BIT)

	DrawBoxes(noOfIcons)
	DrawUnitIcons(noOfIcons)

	local x, y, lb, mb, rb = GetMouseState()
	local icon = MouseOverIcon(x, y)
	if (icon >= 0) then
		if (lb or mb or rb) then
			DrawIconQuad(icon, { 1, 0, 0, 0.333 })
		else
			DrawIconQuad(icon, { 0, 0.1, 0.8, 0.433 })
		end
	end

end
--]==]
--]]

function widget:DrawWorld()
	-- 104 bug: attempt to call method 'InTweakMode' (a nil value)
	local inTweak
	if widgetHandler.InTweakMode then
		inTweak = widgetHandler:InTweakMode()
	else
		inTweak = widgetHandler.tweakMode
	end
	if inTweak then return -1 end

	local x,y,_,_,_ = GetMouseState()
	local iconNum = MouseOverIcon(x, y)
  if iconNum < 0 then
		mouseOnUnitID = nil
		return -1
	end

	local unitID = drawTable[iconNum+1].units
	local unitDefID = drawTable[iconNum+1].unitDefID
	if Clicks[unitDefID] == nil then
		Clicks[unitDefID] = 1
	end
	if type(unitID) == 'table' then
		unitID = unitID[fmod(Clicks[unitDefID]+1, #unitID)+1]
	end

	mouseOnUnitID = unitID
	-- hilight the unit we are about to click on
	--glUnit(unitID, true)
	local ux, uy, uz = GetUnitPosition(mouseOnUnitID)

	-- should help for cases when currently selected plane dies
	--[[if ux and uy and uz then
		glDrawGroundCircle( ux, uy, uz, 3200, 24 ) --++kmar 07-01-2016 Might be a bit over kill, although a 8 sided circle isn't hard to draw i think
		glDrawGroundCircle( ux, uy, uz, 1600, 20 ) --and no, this is not how i imagined it, but it is kinda more usefull then how i imagined it
		glDrawGroundCircle( ux, uy, uz, 800, 16 )
		glDrawGroundCircle( ux, uy, uz, 400, 12 )
		glDrawGroundCircle( ux, uy, uz, 200, 8 )
	end]]
end

function widget:DrawInMiniMap(sx, sz)
	if not mouseOnUnitID then return -1 end

	local ux, uy, uz = GetUnitPosition(mouseOnUnitID)
  if (not ux or not uy or not uz) then
    return
  end
	local xr = ux*MINIMAP_X_MUL
	local yr = 1 - uz*MINIMAP_Y_MUL --might fix minimap rectangle highlighting
	glColor(1,0,0)
	--glRect((xr*sx)-2, (yr*sz)-2, (xr*sx)+2, (yr*sz)+2) --++kmar 07-01-2016 changed a rectangle on the minimap to a huge cross to be way more noticable when in panic
	glRect(xr*sx, 0, (xr*sx)+1, Game.mapY*512)
	glRect(0, yr*sz, Game.mapX*512, (yr*sz)+1)
end


--[==[ 2026-12: old MousePress/MouseRelease, clicks now come from RmlUi (ClickIcon)
function widget:MousePress(x, y, button)
  local icon = MouseOverIcon(x, y)
  activePress = (icon >= 0)
  return activePress
end


function widget:MouseRelease(x, y, button)
  if not activePress then return -1 end
  activePress = false

  local iconNum = MouseOverIcon(x, y)
	if iconNum < 0 then return -1 end

  local unitID = drawTable[iconNum+1].units
	local unitDefID = drawTable[iconNum+1].unitDefID

	if type(unitID) == 'table' then
		if Clicks[unitDefID] then
			Clicks[unitDefID] = Clicks[unitDefID] + 1
		else
			Clicks[unitDefID] = 1
		end
		unitID = unitID[fmod(Clicks[unitDefID], #unitID)+1]
	end

  local alt, ctrl, meta, shift = GetModKeyState()

  if (button == 1) then -- left mouse
  	SelectUnitArray({unitID}, shift) -- ++kmar 05-01-2016 - allow shift clicking to append
  elseif (button == 2) then -- middle mouse
    SelectUnitArray({unitID}, shift) -- ++kmar 05-01-2016
    SendCommands({"viewselection"})
  end

  return -1
end
--]==]

function widget:GetTooltip(x, y)
  local iconNum = MouseOverIcon(x, y)
  local entry = drawTable[iconNum+1]
  if not entry then return nil end -- icon list changed under the mouse
  local units = entry.units
	if type(units) == 'table' then
		units = units[1]
	end
  local unitDefID = units and GetUnitDefID(units)
  local ud = unitDefID and UnitDefs[unitDefID]
  if not ud then return nil end -- the plane died or the ID is stale
  return ud.humanName .. "\nLeft mouse: select unit\nMiddle mouse: move to unit\n"
end

function widget:Shutdown()
	if MCLUI then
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

function widget:IsAbove(x, y)
  if MouseOverIcon(x, y) == -1 then
    return false
  else
   return true
  end
end

function echo(msg)
	if type(msg) == 'string' or type(msg) == 'number' then
		SendCommands({"echo " .. msg})
	elseif type(msg) == 'table' then
		SendCommands({"echo echo failed on table"})
	else
		SendCommands({"echo broke :-"})
	end
end
