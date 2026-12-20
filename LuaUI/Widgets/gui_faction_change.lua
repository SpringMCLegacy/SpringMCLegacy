function widget:GetInfo()
    return {
        name      = 'MC:L Faction Change',
        desc      = 'Adds buttons to switch faction at the game beggining',
        author    = 'Niobium (adapted to s44 by Jose Luis Cercos-Pita, adapted to MCL by FLOZi), zvero + ChatGPT',
        date      = 'May 2011',
        license   = 'GNU GPL v2',
        layer     = -100,
        enabled   = true,
    }
end
--------------------------------------------------------------------------------
-- Var
--------------------------------------------------------------------------------
-- 2026-12 (MCL): the wheel is drawn with RmlUi (LuaUI/rml/faction_change.rml)
-- instead of gl display lists. Same layout, colours, badges and click rules.
-- Hold Ctrl and drag to move it (was: right/middle mouse drag). The faction
-- badges on start positions (DrawWorld) are still drawn in the world with gl.
local RML_FILE   = "LuaUI/rml/faction_change.rml"
local MODEL_NAME = "mcl_faction_change"
local MCLUI, document, model
local savedPositions = {}
--local wWidth, wHeight = Spring.GetWindowGeometry()
--local px, py = 0.4*wWidth, 0.4*wHeight

--------------------------------------------------------------------------------
-- Speedups
--------------------------------------------------------------------------------
local teamList = Spring.GetTeamList()
local myTeamID = Spring.GetMyTeamID()
local glTexCoord = gl.TexCoord
local glVertex = gl.Vertex
local glColor = gl.Color
local glRect = gl.Rect
local glTexture = gl.Texture
local glTexRect = gl.TexRect
local glDepthTest = gl.DepthTest
local glBeginEnd = gl.BeginEnd
local GL_QUADS = GL.QUADS
local GL_TRIANGLE_FAN = GL.TRIANGLE_FAN
local glPushMatrix = gl.PushMatrix
local glPopMatrix = gl.PopMatrix
local glTranslate = gl.Translate
local glBeginText = gl.BeginText
local glEndText = gl.EndText
local glText = gl.Text
local glCallList = gl.CallList
local glCreateList = gl.CreateList
local glDeleteList = gl.DeleteList
local spGetTeamStartPosition = Spring.GetTeamStartPosition
local spGetTeamInfo = Spring.GetTeamInfo
local spGetTeamRulesParam = Spring.GetTeamRulesParam
local spSetTeamRulesParam = Spring.SetTeamRulesParam
local spGetGroundHeight = Spring.GetGroundHeight
local spSendLuaRulesMsg = Spring.SendLuaRulesMsg
local spGetSpectatingState = Spring.GetSpectatingState
-- local spGetSideData = Spring.GetSideData  -- Overloaded by a custom sidedata
local amNewbie = (spGetTeamRulesParam(myTeamID, 'isNewbie') == 1)
local mySide = select(5, spGetTeamInfo(myTeamID))

-- Shared LuaUI state used by the paint selector for a clean direct-launch handoff.
-- This does not affect synced faction selection or multiplayer setup behavior.
local factionState = WG.MCLFactionChange or {}
WG.MCLFactionChange = factionState

local factionChangeList

local RADIUS = 128

local SIDEDATA = {
    --[[[1] = {
        sideName = "random team (gm)",
    },]]
}
local N_AXIS = 0
local N_ALLIES = 0
local N_NEUTRAL = 0
local factions = VFS.Include("gamedata/sidedata.lua")
-- Parse axis forces
for _, faction in ipairs(factions) do
    if faction.techBase and faction.techBase == "CL" then
        SIDEDATA[#SIDEDATA + 1] = {
            sideName = string.lower(faction.shortName),
        }
        N_AXIS = N_AXIS + 1
    end
end
-- Parse allies forces
for _, faction in ipairs(factions) do
    if faction.techBase and faction.techBase == "IS" then
        SIDEDATA[#SIDEDATA + 1] = {
            sideName = string.lower(faction.shortName),
        }
        N_ALLIES = N_ALLIES + 1
    end
end
-- Parse neutral forces
for _, faction in ipairs(factions) do
    if (faction.techBase == nil) or (faction.techBase == "neutral") then
        SIDEDATA[#SIDEDATA + 1] = {
            sideName = string.lower(faction.shortName),
        }
        N_NEUTRAL = N_NEUTRAL + 1
    end
end
--------------------------------------------------------------------------------
-- Functions
--------------------------------------------------------------------------------
local function QuadVerts(x, y, z, r)
    glTexCoord(0, 0); glVertex(x - r, y, z - r)
    glTexCoord(1, 0); glVertex(x + r, y, z - r)
    glTexCoord(1, 1); glVertex(x + r, y, z + r)
    glTexCoord(0, 1); glVertex(x - r, y, z + r)
end

function spGetSideData()
    return SIDEDATA
end
function getTeamName()
    local side = mySide
    if side == "" then
        --side = "random team (gm)"
    end
    return side
end

function getTeamNumber()
    local side = getTeamName()
    local sidedata = spGetSideData()
    for i=1,#sidedata do
        if side == sidedata[i].sideName then
            return i
        end
    end

    -- Error, return 0, and let's see
    return 0
end
function getTeamNameByNumber(teamNum)
    local sidedata = spGetSideData()
    while teamNum < 1 do
        teamNum = teamNum + #sidedata
    end
    while teamNum > #sidedata do
        teamNum = teamNum - #sidedata
    end

    local side = sidedata[teamNum].sideName
    -- Convert the "OVNI" into a random team
    if side == "random team (gm)" then
        side = ""
    end
    return side
end
function readAll(file)
    local f = io.open(file, "rb")
    local content = f:read("*all")
    f:close()
    return content
end
--------------------------------------------------------------------------------
-- Callins
--------------------------------------------------------------------------------
function widget:DrawWorld()
    glColor(1, 1, 1, 0.5)
    glDepthTest(false)
    for i = 1, #teamList do
        local teamID = teamList[i]
        local tsx, tsy, tsz = spGetTeamStartPosition(teamID)
        if tsx and tsx > 0 then
            local side = spGetTeamRulesParam(teamID, 'side')
            if side == "" or side == 0 or side == nil then
                -- No idea why it takes 0 value after choosing random team...
                side = "random team (gm)"
            else
                glTexture('LuaUI/Images/faction_change/' .. side .. '.png')
                glBeginEnd(GL_QUADS, QuadVerts, tsx, spGetGroundHeight(tsx, tsz), tsz, 80)
            end
        end
    end
    glTexture(false)
end
-- Wheel geometry, as fractions of the wheel (R = 1). Same maths as the old
-- FactionChangeList: angle 0 at the top, clockwise, neutrals centred on top.
local function WheelModel()
    local sidedata = spGetSideData()
    local n = #sidedata
    local rr = math.pi / n                 -- badge size / R
    local first = 0.5 * (N_NEUTRAL + 1) * (2.0 * math.pi / n)
    local factionsData = {}
    local sel = getTeamNumber()
    local selLeft, selTop, selSize = 0, 0, 0
    for i = 1, n do
        local a = first + (i - 1) * 2.0 * math.pi / n
        local cx = 50 + 50 * (1 - 0.7 * rr) * math.sin(a)  -- % from the left
        local cy = 50 - 50 * (1 - 0.7 * rr) * math.cos(a)  -- % from the top
        local size = 50 * rr
        factionsData[i] = {
            src = "/LuaUI/rml/skin/faction/" .. sidedata[i].sideName:lower() .. ".png",
            left = cx - 0.5 * size, top = cy - 0.5 * size, size = size,
        }
        if sel == i then
            selSize = 1.5 * size
            selLeft, selTop = cx - 0.5 * selSize, cy - 0.5 * selSize
        end
    end
    return factionsData, sel > 0, selLeft, selTop, selSize
end

-- Red (Clan) and blue (Inner Sphere) sectors, as before; neutral part clear.
local function WheelDecorator()
    local n = #spGetSideData()
    local da = 360 / n
    local a0 = 0.5 * N_NEUTRAL * da
    local a1 = a0 + N_AXIS * da
    local a2 = a1 + N_ALLIES * da
    return string.format(
        "conic-gradient(#00000000 0deg, #00000000 %.3fdeg, #80000080 %.3fdeg, #80000080 %.3fdeg, " ..
        "#00008080 %.3fdeg, #00008080 %.3fdeg, #00000000 %.3fdeg, #00000000 360deg)",
        a0, a0, a1, a1, a2, a2)
end

local function RefreshWheel()
    if not model then return end
    local factionsData, selShow, selLeft, selTop, selSize = WheelModel()
    model.factions = factionsData
    model.sel_show = selShow
    model.sel_left, model.sel_top, model.sel_size = selLeft, selTop, selSize
end

-- Which sector (faction index) is the mouse over? nil outside the wheel.
-- Same rule as a click (PickAt). mx, my in RmlUi coordinates (top-left).
local function SectorAt(mx, my)
    local wheel = document and document:GetElementById("wheel")
    if not wheel then return nil end
    local R = 0.5 * wheel.offset_width
    local rx = mx - (wheel.absolute_left + R)
    local ry = (wheel.absolute_top + R) - my
    if R <= 0 or rx*rx + ry*ry >= R*R then return nil end
    local n = #spGetSideData()
    local da = 2.0 * math.pi / n
    local a = math.atan2(rx, ry) - 0.5 * N_NEUTRAL * da
    if a < 0.0 then a = a + 2.0 * math.pi end
    return math.floor(a / da) + 1
end

-- Mouse-over highlight: the hovered sector brightened with the paint wheel's
-- hover grey (0.55 grey at 0.18 alpha), drawn as a one-sector conic-gradient.
local hoveredSector
local function UpdateHover()
    local hover = document and document:GetElementById("hover")
    if not hover then return end
    local sector
    if model and model.visible and not MCLUI.IsMoveMode() then
        local mx, my = Spring.GetMouseState()
        local _, vsy = Spring.GetViewGeometry()
        sector = SectorAt(mx, vsy - my)
    end
    if sector == hoveredSector then return end
    hoveredSector = sector
    if not sector then
        hover.style.decorator = "none"
        return
    end
    local n = #spGetSideData()
    local da = 360 / n
    local s0 = 0.5 * N_NEUTRAL * da + (sector - 1) * da
    hover.style.decorator = string.format(
        "conic-gradient(from %.3fdeg, #8c8c8c2e 0deg, #8c8c8c2e %.3fdeg, #00000000 %.3fdeg, #00000000 360deg)",
        s0, da, da)
end

local function HideWheel()
    if model then model.visible = false end
end

-- Click on the wheel: which sector? (same rule as the old MousePress)
local function PickAt(event)
    if Spring.GetGameRulesParam("runningWithoutScript") == 1 and factionState.complete then
        return
    end
    -- Spectator check before any action
    if spGetSpectatingState() then
        widgetHandler:RemoveWidget(widget)
        return
    end
    local wheel = document and document:GetElementById("wheel")
    if not wheel or MCLUI.IsMoveMode() then return end
    local p = event and event.parameters or {}
    local R = 0.5 * wheel.offset_width
    local rx = (p.mouse_x or 0) - (wheel.absolute_left + R)
    local ry = (wheel.absolute_top + R) - (p.mouse_y or 0)  -- up is positive, as in gl
    if R <= 0 or rx*rx + ry*ry >= R*R then
        return
    end
    -- Get the new team
    local n = #spGetSideData()
    local da = 2.0 * math.pi / (n - 0)
    local a0 = 0.5 * N_NEUTRAL * da     -- Neutrals are placed at top
    local a = math.atan2(rx, ry) - a0
    if a < 0.0 then
        a = a + 2.0 * math.pi
    end
    local i = math.floor(a / da) + 1
    mySide = getTeamNameByNumber(i)
    spSendLuaRulesMsg('\138' .. mySide)

    -- When Recoil is launched directly, faction choice is the first setup step.
    -- Treat the first explicit faction click as completion and hand control to the
    -- TexMod selector. Lobby/multiplayer behaviour is intentionally unchanged.
    if Spring.GetGameRulesParam("runningWithoutScript") == 1 then
        factionState.side = mySide
        factionState.complete = true
        factionState.active = false
        HideWheel()
        return
    end
    RefreshWheel()
end

function widget:Update()
    if not model then return end
    MCLUI.Poll()
    UpdateHover()
    -- Spectator check
    if spGetSpectatingState() then
        widgetHandler:RemoveWidget(self)
    end
end

function widget:ViewResize()
    if MCLUI then MCLUI.UpdateScale() end
end

function widget:GetConfigData()
    return { positions = savedPositions }
end

function widget:SetConfigData(data)
    if type(data) == "table" and type(data.positions) == "table" then
        savedPositions = data.positions
    end
end

--[==[ 2026-12: old gl wheel, replaced by the RmlUi document above
function widget:DrawScreen()

    -- In direct-launch setup, the first explicit faction click completes this
    -- screen-stage. Keep DrawWorld alive for the existing start-position faction
    -- markers, but retire the faction wheel so the paint selector can take over.
    if Spring.GetGameRulesParam("runningWithoutScript") == 1 and factionState.complete then
        return
    end

    -- Spectator check
    if spGetSpectatingState() then
        widgetHandler:RemoveWidget(self)
        return
    end

    -- Positioning
    glPushMatrix()
    glTranslate(px, py, 0)
    --call list
    if factionChangeList then
        glCallList(factionChangeList)
    else
        factionChangeList = glCreateList(FactionChangeList)
    end
    glPopMatrix()


end

function DrawCircle(a0, a1, n)
    local da = a1 - a0
    local r = RADIUS
    glVertex(r, r)
    for i=0,n do
        local a = a0 + i * da / n
        glVertex(
            r + (r * math.sin(a)),
            r + (r * math.cos(a))
        )
    end
end
function FactionChangeList()
    -- Panel (Divided in Axis/Allies/Neutral)
    local sidedata = spGetSideData()
    local n = #sidedata
    local da = 2.0 * math.pi / (n - 0)  -- Random is placed at mid
    local a0 = 0.5 * N_NEUTRAL * da     -- Neutrals are placed at top
    local a1 = a0 + N_AXIS * da
    glColor(0.5, 0, 0, 0.5)
    glBeginEnd(GL_TRIANGLE_FAN, DrawCircle, a0, a1, N_AXIS * 4)
    local a0 = a1
    local a1 = a0 + N_ALLIES * da
    glColor(0, 0, 0.5, 0.5)
    glBeginEnd(GL_TRIANGLE_FAN, DrawCircle, a0, a1, N_ALLIES * 4)
    --[[local a0 = a1
    local a1 = a0 + N_NEUTRAL * da
    glColor(0, 0, 0, 0.5)
    glBeginEnd(GL_TRIANGLE_FAN, DrawCircle, a0, a1, N_NEUTRAL * 4)]]
    -- Place random at mid
    local selTeam = getTeamNumber()
    local R = RADIUS
    local r = math.pi * R / (n - 0)
    glColor(1, 1, 1, 1)
    --[[glTexture('LuaUI/Images/faction_change/' .. sidedata[1].sideName .. '.png')
    glTexRect(R - 0.5 * r, R - 0.5 * r,
              R + 0.5 * r, R + 0.5 * r)
    glTexture(false)
    if selTeam == 1 then
        glTexture('LuaUI/Images/faction_change/Selected Team.png')
        glTexRect(R - 0.5 * r, R - 0.5 * r,
                  R + 0.5 * r, R + 0.5 * r)
        glTexture(false)
    end]]
    -- And the rest of factions all around
    local a0 = 0.5 * (N_NEUTRAL + 1) * da  -- Neutrals are placed at top
    for i=1,n do
        local ii = i - 1
        x = R + ((R - 0.7 * r) * math.sin(a0 + ii * 2.0 * math.pi / (n - 0)))
        y = R + ((R - 0.7 * r) * math.cos(a0 + ii * 2.0 * math.pi / (n - 0)))
        glTexture('LuaUI/Images/faction_change/' .. sidedata[i].sideName:lower() .. '.png')
        glTexRect(x - 0.5 * r, y - 0.5 * r,
                  x + 0.5 * r, y + 0.5 * r)
        glTexture(false)
        if selTeam == i then
            glTexture('LuaUI/Images/faction_change/Selected Team.png')
            glTexRect(x - 0.75 * r, y - 0.75 * r,
                      x + 0.75 * r, y + 0.75 * r)
            glTexture(false)
        end
    end
end
function widget:MousePress(mx, my, mButton)

    if Spring.GetGameRulesParam("runningWithoutScript") == 1 and factionState.complete then
        return false
    end

    -- Check we are on the circle
    local R = RADIUS
    local rx = mx - (px + R)
    local ry = my - (py + R)
    if rx*rx + ry*ry >= R*R then
        return
    end

    if (mButton == 2 or mButton == 3) then
        -- Dragging
        return true
    end

    -- Spectator check before any action
    if spGetSpectatingState() then
        widgetHandler:RemoveWidget(self)
        return false
    end
    -- Check if we are selecting a new team
    local sidedata = spGetSideData()
    local n = #sidedata
    local r = math.pi * R / (n - 0)
    --[[if rx*rx + ry*ry <= 0.25 * R * R then
        -- That's the midddle faction (random team)
        mySide = getTeamNameByNumber(1)
        spSendLuaRulesMsg('\138' .. mySide)
        if factionChangeList then
            glDeleteList(factionChangeList)
        end
        factionChangeList = glCreateList(FactionChangeList)
        return true
    end]]
    -- Get the new team
    local da = 2.0 * math.pi / (n - 0)
    local a0 = 0.5 * N_NEUTRAL * da     -- Neutrals are placed at top
    local a = math.atan2(rx, ry) - a0
    if a < 0.0 then
        a = a + 2.0 * math.pi
    end
    local i = math.floor(a / da) + 1
    mySide = getTeamNameByNumber(i)
    spSendLuaRulesMsg('\138' .. mySide)

    -- When Recoil is launched directly, faction choice is the first setup step.
    -- Treat the first explicit faction click as completion and hand control to the
    -- TexMod selector. Lobby/multiplayer behaviour is intentionally unchanged.
    if Spring.GetGameRulesParam("runningWithoutScript") == 1 then
        factionState.side = mySide
        factionState.complete = true
        factionState.active = false
        if factionChangeList then
            glDeleteList(factionChangeList)
            factionChangeList = nil
        end
        return true
    end

    if factionChangeList then
        glDeleteList(factionChangeList)
    end
    factionChangeList = glCreateList(FactionChangeList)
    return true
end
function widget:MouseMove(mx, my, dx, dy, mButton)
    if Spring.GetGameRulesParam("runningWithoutScript") == 1 and factionState.complete then
        return
    end

    -- Dragging
    if mButton == 2 or mButton == 3 then
        px = px + dx
        py = py + dy
    end
end
--]==]

function widget:Initialize()
    factionState.active = false
    factionState.complete = false
    factionState.side = nil

    if spGetSpectatingState() or
        Spring.GetGameFrame() > 0 or
        not (Game.startPosType == 2 or Spring.GetGameRulesParam("runningWithoutScript") == 1) or
        amNewbie then
        factionState.available = false
        widgetHandler:RemoveWidget(self)
        return
    end

    factionState.available = true
    factionState.active = true

    -- Check that game_setup.lua has a faction already set
    spSendLuaRulesMsg('\138' .. mySide)

    MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
    if not MCLUI then
        Spring.Echo("[Faction Change] RmlUi is not available")
        widgetHandler:RemoveWidget(self)
        return
    end
    local factionsData, selShow, selLeft, selTop, selSize = WheelModel()
    document, model = MCLUI.LoadDocument(RML_FILE, {
        name = MODEL_NAME,
        data = {
            visible = true,
            factions = factionsData,
            sel_show = selShow, sel_left = selLeft, sel_top = selTop, sel_size = selSize,
            pick = function(event) PickAt(event) end,
        },
    })
    if not document then
        widgetHandler:RemoveWidget(self)
        return
    end
    local wheel = document:GetElementById("wheel")
    if wheel then
        wheel.style.decorator = WheelDecorator()
        MCLUI.MakeDraggable(wheel, savedPositions, "wheel")
    end
end
function widget:GameStart()
    widgetHandler:RemoveWidget(self)
end

function widget:Shutdown()
    factionState.active = false
    if MCLUI then
        MCLUI.CloseDocument(document, model and MODEL_NAME)
    end
    document, model = nil, nil
end
