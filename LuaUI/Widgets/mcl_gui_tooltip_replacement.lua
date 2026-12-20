--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
--
--  file:    gui_tooltip.lua
--  brief:   recolors some of the tooltip info
--  author:  Dave Rodgers
--
--  Copyright (C) 2007.
--  Licensed under the terms of the GNU GPL, v2 or later.
--
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

function widget:GetInfo()
  return {
    name      = "MC:L - Tooltip Replacement",
    desc      = "A colorful tooltip modification",
    author    = "trepan",
    date      = "Jan 8, 2007",
    license   = "GNU GPL, v2 or later",
    layer     = -4,    --  must be initialized after widgets it replaces!
    enabled   = true,  --  loaded by default?
    handler   = true,
  }
end


-- modified by quantum to use the mod fonthandler and supress the default
-- tooltip widget

-- modified by Tobi for Spring: 1944 to:
--  * not use the mod fonthandler by default
--  * not enable the "Tooltip" widget in widget:Initialize()
--  * replace not only "Tooltip", but also "Tooltip Replacement" widget
--  * "Energy cost 0 " is removed (nothing costs logistics after all)
--  * "Metal" is replaced by "Command"
--  * "Energy" is replaced by "Logistics"

-- 2026-12: drawn with RmlUi (LuaUI/rml/tooltip.rml) instead of gl.Text. The
-- colour substitutions are unchanged; MCLUI.ColorCodesToRml turns the result
-- into RML. Ctrl+drag moves it.

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

local RML_FILE   = "LuaUI/rml/tooltip.rml"
local MODEL_NAME = "mcl_tooltip"
local MCLUI, document, model
local savedPositions = {}
local lastTooltip

-- Automatically generated local definitions

local glColor                 = gl.Color
local glText                  = gl.Text
local spGetCurrentTooltip     = Spring.GetCurrentTooltip
local spGetSelectedUnitsCount = Spring.GetSelectedUnitsCount
local spSendCommands          = Spring.SendCommands
local glTexture               = gl.Texture


--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

include("colors.h.lua")

local fontSize = 14
local ySpace   = 4
local yStep    = fontSize + ySpace
local gap      = 4

local fh = false
local fontName  = LUAUI_DIRNAME.."Fonts/FreeSansBold_14"
if (fh) then
  fh = fontHandler.UseFont(fontName)
end
if (fh) then
  fontSize  = fontHandler.GetFontSize()
  yStep     = fontHandler.GetFontYStep() + 2
end

local currentTooltip = ''

local found

--------------------------------------------------------------------------------

local vsx, vsy = widgetHandler:GetViewSizes()



local function Replace(widgetName)
  for i, widget in ipairs(widgetHandler.widgets) do
    if (widget:GetInfo().name == widgetName) then
      widgetHandler:RemoveWidget(widget)
      return
    end
  end
end

--------------------------------------------------------------------------------

function widget:Initialize()
  MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
  if not MCLUI then
    Spring.Echo("[MC:L - Tooltip Replacement] RmlUi is not available")
    widgetHandler:RemoveWidget(widget)
    return
  end
  document, model = MCLUI.LoadDocument(RML_FILE, {
    name = MODEL_NAME,
    data = { lines = {} },
  })
  if not document then
    widgetHandler:RemoveWidget(widget)
    return
  end
  MCLUI.MakeDraggable(document:GetElementById("tooltip"), savedPositions, "tooltip")

  spSendCommands({"tooltip 0"})
  --if (Spring.GetGameSeconds() > 1) then
  --  spSendCommands{"luaui enablewidget Tooltip"}
  --end
end


function widget:Shutdown()
  spSendCommands({"tooltip 1"})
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

function widget:ViewResize(viewSizeX, viewSizeY)
  vsx = viewSizeX
  vsy = viewSizeY
  if MCLUI then MCLUI.UpdateScale() end
end


--------------------------------------------------------------------------------

local magic = '\001'

function widget:WorldTooltip(ttType, data1, data2, data3)
  if (ttType == 'feature') then
    local fColor = "\255\255\128\255" 
    local fd = FeatureDefs[Spring.GetFeatureDefID(data1)]
    local description = fd.tooltip
    if description then return fColor .. description end
    return fColor .. fd.name
  end
end


if (true) then
  --widget.WorldTooltip = nil
end


--------------------------------------------------------------------------------
local replaced

function widget:Update()
  if not model then return end
  MCLUI.Poll()

  if ((widgetHandler.knownWidgets.Tooltip or {}).active) then
    Replace"Tooltip"
    spSendCommands{"tooltip 0"}
    replaced = true
  end
  if ((widgetHandler.knownWidgets["Tooltip Replacement"] or {}).active) then
    Replace"Tooltip Replacement"
    spSendCommands{"tooltip 0"}
    replaced = true
  end

  local tooltip = spGetCurrentTooltip()
  if tooltip == lastTooltip then return end
  lastTooltip = tooltip

  local white = "\255\255\255\255"
  local bland = "\255\211\219\255"
  local mSub, eSub

  if (tooltip:sub(1, #magic) == magic) then
    tooltip = 'WORLD TOOLTIP:  ' .. tooltip
  end

  tooltip, mSub = tooltip:gsub(bland.."Me",   "\255\1\255\255Me")
  tooltip, eSub = tooltip:gsub(bland.."En", "  \255\255\255\1En")
  --MCL specific substitutions
  tooltip = tooltip:gsub("Metal", "\255\160\160\160C-Bills")
  tooltip = tooltip:gsub("Energy", "\255\255\255\001Tonnage")
  --end of MCL specific substitutions
  tooltip = tooltip:gsub("Hotkeys:", "\255\255\128\128Hotkeys:\255\128\192\255")
  local unitTip = ((mSub + eSub) == 2)

  -- five fixed rows, top to bottom, like the old (4 - i) * yStep layout
  local lines = {}
  local i = 0
  for line in tooltip:gmatch("([^\n]*)\n?") do
    if i >= 5 then break end
    if (unitTip and (i == 0)) then
      line = "\255\255\128\255" .. line -- first line colour
    else
      line = "\255\255\255\255" .. line
    end
    lines[i + 1] = MCLUI.ColorCodesToRml(line)
    i = i + 1
  end
  for j = i + 1, 5 do lines[j] = "" end
  model.lines = lines
end


--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
