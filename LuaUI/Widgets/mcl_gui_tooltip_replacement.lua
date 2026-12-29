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
-- into RML. H+drag moves it.
-- 2026-12-28: a panel that is always on screen, as wide as the dropship panel
-- and right under it. Long lines wrap, and long texts get a smaller font.

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

local RML_FILE   = "LuaUI/rml/tooltip.rml"
local MODEL_NAME = "mcl_tooltip"
local MCLUI, document, model
local savedPositions = {}
local lastTooltip

local spGetCurrentTooltip = Spring.GetCurrentTooltip
local spSendCommands      = Spring.SendCommands

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

-- all in dp, the room is that of #text in tooltip.rml
local ROOM_W, ROOM_H = 364, 96
local TITLE = { font = 15, row = 19 }   -- .title in tooltip.rml
local SIZES = {                         -- largest that fits is used
  { font = 13,   row = 18 },
  { font = 12,   row = 16 },
  { font = 11,   row = 13.5 },
  { font = 10,   row = 12 },
  { font = 9,    row = 10.5 },
}
local titleFont, textFont               -- only to measure with

--------------------------------------------------------------------------------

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
    data = { text = "", font = "13dp", row = "18dp" },
  })
  if not document then
    widgetHandler:RemoveWidget(widget)
    return
  end
  MCLUI.MakeDraggable(document:GetElementById("tooltip"), savedPositions, "panel")
  titleFont = gl.LoadFont("fonts/Anta-Regular.ttf", 32, 0, 0)
  textFont  = gl.LoadFont("fonts/Numans-Regular.ttf", 32, 0, 0)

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
  if titleFont then gl.DeleteFont(titleFont) end
  if textFont then gl.DeleteFont(textFont) end
  titleFont, textFont = nil, nil
end

function widget:GetConfigData()
  return { positions = savedPositions }
end

function widget:SetConfigData(data)
  if type(data) == "table" and type(data.positions) == "table" then
    savedPositions = data.positions
    savedPositions.tooltip = nil -- where the text without a panel was
  end
end

function widget:ViewResize(viewSizeX, viewSizeY)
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
-- Fitting the text into the panel

-- width in dp, colour codes don't count
local function TextWidth(font, text, size)
  text = text:gsub("\255...", "")
  return (font and font:GetTextWidth(text) or #text * 0.6) * size
end

-- how many rows RmlUi needs for a line
local function CountRows(line, size)
  if TextWidth(textFont, line, size) <= ROOM_W then return 1 end
  local rows, used = 1, 0
  local space = TextWidth(textFont, " ", size)
  for word in line:gmatch("%S+") do
    local width = TextWidth(textFont, word, size)
    if used > 0 and used + space + width > ROOM_W then
      rows, used = rows + 1, width
    else
      used = used + (used > 0 and space or 0) + width
    end
  end
  return rows
end

local function ShowLines(lines)
  while lines[#lines] and lines[#lines]:gsub("\255...", ""):find("^%s*$") do lines[#lines] = nil end
  -- a short first line is the name of the thing
  local titled = #lines > 1 and TextWidth(titleFont, lines[1], TITLE.font) <= ROOM_W
  local size
  for _, try in ipairs(SIZES) do
    size = try
    local height = titled and TITLE.row or 0
    for i = titled and 2 or 1, #lines do height = height + CountRows(lines[i], size.font) * size.row end
    if height <= ROOM_H then break end
  end
  local rml = {}
  for i, line in ipairs(lines) do
    rml[i] = '<div class="' .. (titled and i == 1 and "title" or "line") .. '">' .. MCLUI.ColorCodesToRml(line) .. '</div>'
  end
  model.font, model.row = size.font .. "dp", size.row .. "dp"
  model.text = table.concat(rml)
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
  local mSub, eSub, income

  if (tooltip:sub(1, #magic) == magic) then
    tooltip = 'WORLD TOOLTIP:  ' .. tooltip
  end

  -- the engine's "Metal: +0.0/-0.0" and "Energy: +0.0/-0.0" lines mean nothing in MCL
  tooltip, income = tooltip:gsub("\n"..bland.."%a+: \255...%+[^\n]*", "")

  tooltip, mSub = tooltip:gsub(bland.."Me",   "\255\1\255\255Me")
  tooltip, eSub = tooltip:gsub(bland.."En", "  \255\255\255\1En")
  --MCL specific substitutions
  tooltip = tooltip:gsub("Metal", "\255\160\160\160C-Bills")
  tooltip = tooltip:gsub("Energy", "\255\255\255\001Tonnage")
  --end of MCL specific substitutions
  tooltip = tooltip:gsub("Hotkeys:", "\255\255\128\128Hotkeys:\255\128\192\255")
  local unitTip = income > 0 or ((mSub + eSub) == 2)

  local lines = {}
  for line in tooltip:gmatch("[^\n]+") do
    if (unitTip and (#lines == 0)) then
      line = "\255\255\128\255" .. line -- first line colour
    else
      line = "\255\255\255\255" .. line
    end
    lines[#lines + 1] = line
  end
  ShowLines(lines)
end


--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
