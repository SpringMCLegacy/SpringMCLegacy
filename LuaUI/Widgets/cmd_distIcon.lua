function widget:GetInfo()
	return {
		name = "MC:L - Icon Distance",
		desc = "Sets Icon Distance to a suitable level for MC:L, and hides unit icons while the UI is hidden (F5)",
		author = "Craig Lawrence",
		date = "09-12-2008",
		license = "Public Domain",
		layer = 1,
		enabled = true
	}
end

local ICON_DIST = 150
-- While the UI is hidden, push the icon distance out so far that units in sight always
-- draw as models. The engine's own UnitIconsHideWithUI setting only covers screen-space
-- icons (UnitIconsAsUI); the world-space icons MC:L uses ignore it.
-- Third-person direct control draws models only as well. The radar icons are switched off
-- there by cus_gl4.lua, which also draws the models of the units out of sight.
local HIDDEN_ICON_DIST = 100000

local unitIconDist = 0
local guiHidden = false
local modelsOnly = false
local iconsOff = {} -- unitID -> true for units whose icon this widget switched off

local spGetAllUnits = Spring.GetAllUnits
local spSetUnitIconDraw = Spring.SetUnitIconDraw
local spUnitIconGetDraw = Spring.UnitIconGetDraw

-- Radar-only blips stay icons whatever the distance, so switch their icons off too.
-- Only units that still draw an icon are touched, and only those are switched back on.
local function HideAllIcons()
	for _, unitID in ipairs(spGetAllUnits()) do
		if not iconsOff[unitID] and spUnitIconGetDraw(unitID) then
			spSetUnitIconDraw(unitID, false)
			iconsOff[unitID] = true
		end
	end
end

local function RestoreIcons()
	for unitID in pairs(iconsOff) do
		if Spring.ValidUnitID(unitID) then
			spSetUnitIconDraw(unitID, true)
		end
	end
	iconsOff = {}
end

local function SetModelsOnly(on)
	if on ~= modelsOnly then
		modelsOnly = on
		Spring.SendCommands("disticon " .. (on and HIDDEN_ICON_DIST or ICON_DIST))
	end
end

local function SetGuiHidden(hidden)
	guiHidden = hidden
	if hidden then
		HideAllIcons()
	else
		RestoreIcons()
	end
end

local function IsThirdPerson()
	local shooter = WG.MCLShooterControl
	return (shooter and shooter.IsThirdPerson()) or false
end

function widget:Initialize()
	unitIconDist = Spring.GetConfigInt('UnitIconDist')
	Spring.SendCommands("disticon " .. ICON_DIST)
	if Spring.IsGUIHidden() then
		SetModelsOnly(true)
		SetGuiHidden(true)
	end
end

local checkTimer = 0
function widget:Update(dt)
	local hidden = Spring.IsGUIHidden()
	SetModelsOnly(hidden or IsThirdPerson())
	if hidden ~= guiHidden then
		SetGuiHidden(hidden)
	elseif hidden then
		-- catch units created or spotted while the UI is hidden
		checkTimer = checkTimer + dt
		if checkTimer > 0.25 then
			checkTimer = 0
			HideAllIcons()
		end
	end
end

function widget:UnitDestroyed(unitID)
	iconsOff[unitID] = nil
end

function widget:Shutdown()
	RestoreIcons()
	Spring.SetConfigInt('UnitIconDist', unitIconDist)
end
