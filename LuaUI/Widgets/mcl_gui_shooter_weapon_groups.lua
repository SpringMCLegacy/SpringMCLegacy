--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
--
--  MCL Shooter Weapon Group Selector
--  Revision 5 (RmlUi)
--
--  Companion LuaUI widget for gui_shooter_control_r45.lua.
--
--  Adds a compact 1-7 selector in the strip immediately above the Unit Card
--  weapon list. mcl_gui_unitcard.lua continues to own the actual
--  single-column weapon buttons and native CMD_WEAPON_TOGGLE behavior.
--
--  1-7 = persistent Shooter weapon groups for the current Mech loadout (each
--  starts with every weapon on). Shooter's 0/N key (all weapons) lights none.
--
--  The selector is visible only during Shooter Control. It is clickable only
--  while Shooter Control's Alt configuration mode is active; keyboard
--  selection remains owned by gui_shooter_control_r45.lua.
--
--  r5: drawn with RmlUi instead of Chili (LuaUI/rml/shooter_weapon_groups.rml,
--  styles in LuaUI/rml/mcl.rcss). Outside Alt config mode the selector no
--  longer swallows clicks.
--  r6: 7 groups, no N button; the strip is anchored to the Unit Card's #wg-slot
--  (WG.MCLUnitCardGroupSlot) so it moves with the card instead of floating.
--
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

function widget:GetInfo()
    return {
        name      = "MCL Shooter Weapon Groups r4",
        desc      = "Compact 1-7 weapon-group selector on the Unit Card for Shooter Control",
        author    = "SpringMCLegacy",
        date      = "2026",
        license   = "GPLv2 or later",
        layer     = 6,
        enabled   = true,
    }
end

local RML_FILE   = "LuaUI/rml/shooter_weapon_groups.rml"
local MODEL_NAME = "mcl_shooter_weapon_groups"

local GROUP_COUNT = 7      -- must match gui_shooter_control.lua WEAPON_GROUP_COUNT

local MCLUI = nil
local document = nil
local model = nil          -- data model handle: must stay referenced while open
local shown = false
local savedPositions = {}  -- old Ctrl+drag position (unused since r6, kept in config)
local panel = nil
local lastRect = nil

-- Follow the Unit Card: put the strip on the card's slot above the weapon list.
local function AnchorToCard()
    local slotFn = WG.MCLUnitCardGroupSlot
    local l, t, w, h, s
    if slotFn then
        local ok
        ok, l, t, w, h, s = pcall(slotFn)
        if not ok then l = nil end
    end
    s = tonumber(s) or 1
    local key = l and string.format("%d,%d,%d,%d,%.2f", l, t, w, h, s) or "none"
    if key == lastRect or not panel then return end
    lastRect = key
    local style = panel.style
    if l then
        style.left = l .. "px"
        style.top = t .. "px"
        style.width = w .. "px"
        style.height = h .. "px"
        style.right = "auto"
        style["font-size"] = string.format("%.2fdp", 13 * s) -- grow with the card
    else
        -- card hidden or missing: back to the stylesheet's spot
        style.left = nil; style.top = nil; style.width = nil; style.height = nil; style.right = nil
        style["font-size"] = nil
    end
end

local function GetShooter()
    return WG and WG.MCLShooterControl
end

local function ShooterIsActive()
    local shooter = GetShooter()

    if not shooter or not shooter.IsActive then
        return false
    end

    local ok, result = pcall(shooter.IsActive)
    return ok and result == true
end

local function ShooterIsConfigMode()
    local shooter = GetShooter()

    if not shooter or not shooter.IsConfigMode then
        return false
    end

    local ok, result = pcall(shooter.IsConfigMode)
    return ok and result == true
end

local function GetActiveGroup()
    local shooter = GetShooter()

    if not shooter or not shooter.GetActiveWeaponGroup then
        return 0
    end

    local ok, result = pcall(shooter.GetActiveWeaponGroup)

    if not ok then
        return 0
    end

    result = tonumber(result) or 0

    if result < 0 or result > GROUP_COUNT then
        return 0
    end

    return math.floor(result)
end

local function SelectGroup(groupNum)
    local shooter = GetShooter()

    if
        not shooter
        or not shooter.SelectWeaponGroup
        or not ShooterIsConfigMode()
        or (MCLUI and MCLUI.IsMoveMode()) -- Ctrl+click is for moving the panel
    then
        return
    end

    pcall(
        shooter.SelectWeaponGroup,
        groupNum
    )
end

local function SetShown(shouldShow)
    if not document or shouldShow == shown then
        return
    end

    if shouldShow then
        document:Show()
    else
        document:Hide()
    end
    shown = shouldShow
end

-- Writes go through the model handle, which only re-renders what changed.
local function RefreshPresentation()
    if not model then
        return
    end

    local activeGroup = GetActiveGroup()
    local configMode = ShooterIsConfigMode()

    if model.active_group ~= activeGroup then
        model.active_group = activeGroup
    end
    if model.config_mode ~= configMode then
        model.config_mode = configMode
    end
end

function widget:Initialize()
    MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)

    if not MCLUI then
        Spring.Echo("[" .. widget:GetInfo().name .. "] RmlUi is not available")
        widgetHandler:RemoveWidget()
        return
    end

    document, model = MCLUI.LoadDocument(RML_FILE, {
        name = MODEL_NAME,
        data = {
            active_group = 0,
            config_mode = false,
            select = function(event, groupNum)
                SelectGroup(tonumber(groupNum) or 0)
            end,
        },
    })

    if not document then
        widgetHandler:RemoveWidget()
        return
    end

    panel = document:GetElementById("wg-panel")

    shown = true
    SetShown(false)

    widgetHandler:AddAction("mcl_rmldebug", function()
        MCLUI.EnableDebugger()
        return true
    end, nil, "t")
end

function widget:Update(dt)
    if not document then
        return
    end

    MCLUI.Poll()

    local active = ShooterIsActive()

    SetShown(active)

    if active then
        -- stay above the card, which comes to the front when clicked
        document:PullToFront()
        AnchorToCard()
        RefreshPresentation()
    end
end

function widget:ViewResize()
    if MCLUI then
        MCLUI.UpdateScale()
    end
end

function widget:GetConfigData()
    return { positions = savedPositions }
end

function widget:SetConfigData(data)
    if type(data) == "table" and type(data.positions) == "table" then
        savedPositions = data.positions
    end
end

function widget:Shutdown()
    widgetHandler:RemoveAction("mcl_rmldebug")
    if MCLUI then
        MCLUI.CloseDocument(document, model and MODEL_NAME)
    end
    document = nil
    model = nil
    shown = false
end
