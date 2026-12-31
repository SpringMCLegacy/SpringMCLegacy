function widget:GetInfo()
	return {
		name      = "MCL Outpost Menu",
		desc      = "Buttons over outpost points and outposts, and the windows they open (#240)",
		author    = "SpringMCLegacy",
		date      = "2026-12-22",
		license   = "GNU GPL v2",
		layer     = 5,
		enabled   = true,
	}
end

-- Everything on offer, its order and its affordability come from the unit's own
-- command descriptions, and picking something gives that same command, so the
-- regular gadget rules apply.
--
-- DEPLOY OUTPOST: on a selected outpost point, or on every empty point of a selected
-- beacon. It is grey while an ordered outpost is on its way (DEPLOYING) or its
-- dropship gave up (CANCELLED), following the "outpost_state" rules param that
-- game_outposts.lua keeps on the point.
--
-- SET DROPZONE: on a selected beacon that isn't the Dropzone. No window, it gives the
-- beacon's own Dropzone order (outpost_dropZone.lua checks it and says if it can't).
--
-- On a selected outpost: one button per menu in OUTPOST_MENUS that it has something
-- for. To give outposts another menu, add it to MENUS and OUTPOST_MENUS.
--   UPGRADE OUTPOST: any outpost with upgrades (perk_defs.lua) it doesn't have yet.
--   DEPLOY TURRETS: Turret Control Node. Picking a turret starts the normal placement.
--   Heavy turrets are always listed, locked until that node has the upgrade.
--   SORTIES: Aerofighter Control Tower, grey until an aerofighter is ready. A tile for each
--   ready one, Shift picks several. DESIGNATE TARGET keeps the window open and waits for a
--   click on the map: left sends them there, right cancels. outpost_airCon.lua gets the order
--   as a Lua message; the tower's own "aero_sortie" command only brings the cursor.
--   MODIFY MECH: Mech Bay with a mech in it. The buttons above the window are the bay's
--   own mod menus (outpost_mechBay.lua): six for most mechs, Omni Configs and Special
--   Ammo for an omnimech. The gadget shows the chosen menu's mods on the bay, and those
--   are the tiles. Left click installs, right click removes, the window stays open.
--   The bay is told while the window is open, so that it doesn't send the mech out.
--   GET OUT, SELL MECH: Mech Bay with a mech in it. No window.
--
-- A selected Savior with a mech on it has GET OUT too. J-27s and Saviors deploy by
-- themselves (outpost_mechBay.lua).
--
-- The buttons make way while a window is open or a building is being placed, and only
-- show with the camera within BUTTON_RANGE of the distance where units turn to icons.
--
-- A beacon and its outpost slots (points without a landed outpost) select as one.
--
-- A drag that catches Mechs, support vehicles or aerofighters selects only those.

local RML_FILE   = "LuaUI/rml/outpost_menu.rml"
local MODEL_NAME = "mcl_outpost_menu"
local ICON_DIR   = "/LuaUI/rml/skin/outposts/" -- premultiplied, cut to the hexagon
local MODULE_DIR = "/LuaUI/rml/skin/modules/"  -- the same hexagon without a symbol

local BEACON_ID       = UnitDefNames["beacon"].id
local BEACON_POINT_ID = UnitDefNames["beacon_point"].id
local MECHBAY_ID      = UnitDefNames["outpost_mechbay"].id
local AIRCON_ID       = UnitDefNames["outpost_aircon"].id
local MAX_AEROS, AERO_READY = 6, 2 -- as in outpost_airCon.lua

local SAVIOR_ID       = UnitDefNames["savior"].id

local BUTTON_RANGE   = 0.66 -- of the outpost points' icon distance
local ICON_MULT      = VFS.Include("Gamedata/icontypes.lua", nil, VFS.ZIP).beaconpoint.distance
local BUTTON_SPACING = 38   -- dp between the middles of two stacked buttons
local COLUMN_SPACING = 178  -- dp between the middles of two buttons side by side
local TWO_COLUMNS    = 4    -- an outpost with this many buttons or more shows them in two columns
local REFRESH_TIME   = 0.25 -- s, affordability check while the window is open
local ORDER_GRACE    = 0.5  -- s, show DEPLOYING while the order itself goes through
local PLACE_TIMEOUT  = 1    -- s, how long to wait for the build command after a selection change

local FREE, DEPLOYING, CANCELLED, LANDED = 0, 1, 2, 3 -- outpost_state, as in game_outposts.lua
local BUTTON_TEXT = { [FREE] = "DEPLOY OUTPOST", [DEPLOYING] = "DEPLOYING", [CANCELLED] = "CANCELLED" }

-- upgrades (by action) with a picture of their own; the rest show their outpost
local UPGRADE_PICS = {
	perkairconassault   = "/unitpics/Dropship_Avenger.png",
	perkmechbay_2       = "/unitpics/J27.png",
	perkturretcontrol_2 = "/unitpics/HTurret_Sniper.png",
}

local OUTPOST_DEFS = {} -- unitDefIDs of every outpost, in a fixed order
for unitDefID, ud in pairs(UnitDefs) do
	if ud.customParams.baseclass == "outpost" then OUTPOST_DEFS[#OUTPOST_DEFS + 1] = unitDefID end
end
table.sort(OUTPOST_DEFS)

local CONTROLLABLE_DEFS = {} -- [unitDefID] = true: what a drag picks over everything else
for unitDefID, ud in pairs(UnitDefs) do
	local cp = ud.customParams
	local support = cp.support and ud.name ~= "excavator" -- the Militia's, not the player's
	if cp.baseclass == "mech" or support or (cp.baseclass == "aero" and not cp.dropship) then
		CONTROLLABLE_DEFS[unitDefID] = true
	end
end

local spGetUnitRulesParam = Spring.GetUnitRulesParam
local spGetUnitTeam       = Spring.GetUnitTeam

local MCLUI, document, model
local buttons = {}     -- [button] = {unitID, kind or action, busy, text, offset, column}
local maxButtons = 0   -- model arrays never shrink
local maxItems = 0
local lastButtonKey, lastItemKey
local openUnit         -- unitID the window is open for
local openKind         -- its key in MENUS
local entries = {}     -- [tile] = {cmdID, name, tip, cost, locked, done, src, newrow, label, costText, removable}
local categories = {}  -- [button] = {cmdID, text, active}, above the Modify Mech window
local category         -- cmdID of the chosen one
local categoryPending = false -- chosen, but the bay doesn't show its mods yet
local modifiedMech     -- the mech the window is showing mods for
local maxCategories = 0
local lastCategoryKey
local hovered
local refreshTimer = 0
local ordered = {}     -- [pointID] = clock time of our order
local upgradesLeft = {} -- [outpostID] = {time, bool}
local lastSelected = {} -- [beaconID or pointID] = true, as of the last LinkSelection
local placing          -- {cmdID, deadline}: build command to activate
local chosenAeros = {} -- [asset id] = true, in the Sorties window
local designating = false -- waiting for the click on their target
local sortieCmdID
local mouseWasDown = false
local beforeDrag       -- [unitID] = true, selection when the left button went down

local function Set(key, value)
	if model[key] ~= value then model[key] = value end
end

local function Commas(n)
	local s = string.format("%d", math.floor(n + 0.5))
	local count
	repeat
		s, count = s:gsub("^(%d+)(%d%d%d)", "%1,%2")
	until count == 0
	return s
end

--------------------------------------------------------------------------------
-- What each window offers
--------------------------------------------------------------------------------

local function UnitPic(ud)
	local pic = ud.buildpicname
	return "/unitpics/" .. ((pic and pic ~= "") and pic or (ud.name .. ".png"))
end

local function OutpostEntries(pointID)
	local list = {}
	for _, desc in ipairs(Spring.GetUnitCmdDescs(pointID) or {}) do
		local name = desc.action == "outpost" and desc.texture and desc.texture:match("([%w_]+)%.png$")
		local ud = name and UnitDefNames[name]
		if ud then
			list[#list + 1] = { cmdID = desc.id, name = ud.humanName, tip = ud.tooltip, cost = ud.metalCost,
				locked = desc.disabled and true or false, src = ICON_DIR .. name .. ".png" }
		end
	end
	return list
end

local function TurretEntries(nodeID)
	local list = {}
	local free = spGetUnitRulesParam(nodeID, "turret_slots") or 0
	for _, desc in ipairs(Spring.GetUnitCmdDescs(nodeID) or {}) do
		local ud = desc.id < 0 and UnitDefs[-desc.id]
		if ud and ud.customParams.baseclass == "turret" then
			local slots = tonumber(ud.customParams.slotcost) or 1
			-- outpost_turretControl.lua hides the heavies until the node is upgraded
			local tip
			if desc.hidden then
				tip = "Requires the Heavy Turrets upgrade."
			elseif slots > free then
				tip = "Not enough free control slots."
			end
			tip = string.format("Uses %d control slot%s, %d free.%s", slots, slots == 1 and "" or "s", free, tip and ("\n" .. tip) or "")
			list[#list + 1] = { cmdID = desc.id, name = ud.tooltip, tip = tip, cost = ud.metalCost, slots = slots,
				locked = (desc.disabled or desc.hidden or slots > free) and true or false, src = UnitPic(ud) }
		end
	end
	table.sort(list, function(a, b)
		if a.slots ~= b.slots then return a.slots < b.slots end
		if a.cost ~= b.cost then return a.cost < b.cost end
		return a.name < b.name
	end)
	for i = 2, #list do
		list[i].newrow = list[i].slots ~= list[i - 1].slots
	end
	return list
end

local function UpgradeEntries(outpostID)
	local all, byName = {}, {}
	local outpostPic = UnitPic(UnitDefs[Spring.GetUnitDefID(outpostID)])
	for _, desc in ipairs(Spring.GetUnitCmdDescs(outpostID) or {}) do
		if desc.action and desc.action:find("^perk") then
			-- unit_perks.lua puts the state in the name, the requirement and price in the tooltip
			local name = desc.name:gsub("%s+", " "):gsub("^ ", "")
			local done = name:find("(Installed)", 1, true) ~= nil
			name = name:gsub("%s*%(.*$", ""):gsub(" $", "")
			local tip = desc.tooltip:match("^[^\n]*")
			local requires = desc.tooltip:match("%[ Requires%s*(.-)%s*%]")
			if requires and not done then tip = tip:gsub("%.?%s*$", "") .. ". Requires " .. requires .. "." end
			local e = { cmdID = desc.id, name = name, tip = tip, cost = tonumber(desc.tooltip:match("cost: (%d+)")) or 0,
				done = done, locked = not done and desc.disabled and true or false,
				src = UPGRADE_PICS[desc.action] or outpostPic, requires = requires and requires:gsub("%s", "") }
			all[#all + 1] = e
			byName[name:gsub("%s", "")] = e
		end
	end
	-- "leads" draws the triangle, for real prerequisites only. An upgrade that needs one
	-- this outpost can't get is switched off in perk_defs.lua, so it is left out.
	local list = {}
	for _, e in ipairs(all) do
		local prerequisite = e.requires and byName[e.requires]
		if prerequisite then prerequisite.leads = true end
		if prerequisite or not e.requires then list[#list + 1] = e end
	end
	return list
end

local function HasUpgradesLeft(outpostID)
	local now = os.clock()
	local cached = upgradesLeft[outpostID]
	if not cached or now - cached.time > REFRESH_TIME then
		cached = { time = now, left = false }
		for _, e in ipairs(UpgradeEntries(outpostID)) do cached.left = cached.left or not e.done end
		upgradesLeft[outpostID] = cached
	end
	return cached.left
end

local function HasTurretSlots(outpostID) -- set once a Turret Control Node has unpacked
	return spGetUnitRulesParam(outpostID, "turret_slots") ~= nil
end

-- the mech in a Mech Bay or on a Savior (while unpacking, the bay carries its crate)
local function LoadedMech(outpostID)
	local unitDefID = Spring.GetUnitDefID(outpostID)
	if unitDefID ~= MECHBAY_ID and unitDefID ~= SAVIOR_ID then return end
	local mechID = (Spring.GetUnitIsTransporting(outpostID) or {})[1]
	local ud = mechID and UnitDefs[Spring.GetUnitDefID(mechID) or -1]
	return ud and ud.customParams.baseclass == "mech" and mechID or nil
end

local function HasMech(outpostID)
	return LoadedMech(outpostID) ~= nil
end

-- the mod menus the bay offers for its mech, and which one is showing
local function CategoryList(bayID)
	local list = {}
	for _, desc in ipairs(Spring.GetUnitCmdDescs(bayID) or {}) do
		if desc.action and desc.action:find("^menu") and not desc.hidden then
			list[#list + 1] = { cmdID = desc.id, text = desc.name:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""):upper(),
				active = (desc.texture or ""):find("selected.png", 1, true) ~= nil }
		end
	end
	return list
end

local function ModuleEntry(desc)
	-- unit_perks.lua adds the state to the name as a last line in brackets
	local words, state = {}, nil
	for line in desc.name:gmatch("[^\n]+") do
		line = line:gsub("^%s+", ""):gsub("%s+$", "")
		if line:find("^%(") then state = line elseif line ~= "" then words[#words + 1] = line end
	end
	local done, conflict, full = state == "(Applied)", state == "(Conflict)", state == "(Fully Modded)"
	local tip = desc.tooltip:match("^[^\n]*")
	local builtIn = tip:find("^Pre%-built") ~= nil -- part of the mech, can't be removed
	if done and not builtIn then
		tip = tip .. "\nRight-click to remove it."
	elseif conflict then
		tip = tip .. "\nReplaces the installed module it conflicts with."
	end
	local cost = tonumber(desc.tooltip:match("cost: ([%d%.]+)")) or 0
	return { cmdID = desc.id, name = table.concat(words, " "), label = table.concat(words, "\n"), tip = tip,
		costText = builtIn and "Built in" or done and "Installed" or full and "Fully modded" or ("Salvage: " .. Commas(cost)),
		done = done or builtIn, removable = done and not builtIn, locked = not (done or builtIn) and desc.disabled and true or false,
		src = MODULE_DIR .. ((done or builtIn) and "module_installed" or conflict and "module_conflict" or "module") .. ".png" }
end

local function ModuleEntries(bayID)
	local list = {}
	if categoryPending then return list end
	for _, desc in ipairs(Spring.GetUnitCmdDescs(bayID) or {}) do
		local ud = desc.action == "omniswap" and UnitDefs[-desc.id]
		if desc.hidden then
			-- another menu's, or doesn't fit this mech
		elseif ud then -- "AV1-O (Cfg A)" -> "Cfg A"
			local variant = ud.customParams.variant or ud.humanName
			list[#list + 1] = { cmdID = desc.id, name = ud.humanName, label = variant:match("%((.-)%)") or variant, tip = ud.tooltip,
				costText = "Salvage: " .. Commas(tonumber(ud.customParams.omniswapcost) or 5),
				locked = desc.disabled and true or false, src = MODULE_DIR .. "module.png" }
		elseif desc.action and desc.action:find("^mod") then
			list[#list + 1] = ModuleEntry(desc)
		end
	end
	return list
end

local function IsAircon(outpostID)
	return Spring.GetUnitDefID(outpostID) == AIRCON_ID
end

local function AeroWeapons(ud)
	local names, counts = {}, {}
	for i = 1, #ud.weapons do
		local wd = WeaponDefs[ud.weapons[i].weaponDef]
		if wd and wd.name:lower() ~= "sight" then
			local name = (wd.description and wd.description ~= "") and wd.description or wd.name
			if not counts[name] then names[#names + 1] = name end
			counts[name] = (counts[name] or 0) + 1
		end
	end
	for i, name in ipairs(names) do names[i] = counts[name] .. " x " .. name end
	return table.concat(names, ", ")
end

-- one per ready aerofighter. AERO_n = "id:unitDefID:state:from:till:unitID:hull %", see Publish in outpost_airCon.lua
local function SortieEntries()
	local list, kept = {}, {}
	for i = 1, MAX_AEROS do
		local text = tostring(Spring.GetTeamRulesParam(Spring.GetMyTeamID(), "AERO_" .. i) or "")
		local id, unitDefID, state, hull = text:match("^(%d+):(%d+):(%d+):%d+:%d+:%d+:(%d+)$")
		local ud = id and UnitDefs[tonumber(unitDefID)]
		if ud and tonumber(state) == AERO_READY then
			id, hull = tonumber(id), tonumber(hull)
			kept[id] = chosenAeros[id]
			local delay = tonumber(ud.customParams.entrydelay) or 15
			list[#list + 1] = { cmdID = id, name = ud.humanName, tip = ud.energyCost .. " t. " .. AeroWeapons(ud), delay = delay,
				costText = "Arrives in " .. delay .. " s", done = chosenAeros[id] or false, src = UnitPic(ud), label = hull < 100 and ("Hull " .. hull .. "%") or "" }
		end
	end
	chosenAeros = kept
	return list
end

local function NoneReady() return #SortieEntries() == 0 end

-- w, h: dp, same as #menu in outpost_menu.rml. No h = a list, ROW_H per entry.
-- tiles: how many fit in h; the window grows a row of 4 at a time for more (special ammo
-- of the Marik Orion ON1-MB, 12, and Raven RVN-3M, 9).
-- top: dp above the window taken by its category buttons (#categories).
-- entries(unitID): what the window offers. For outposts also button, its caption, and
-- available(unitID), whether to show it. action instead of entries: no window, the
-- button gives the unit's command with that action.
local LIST_H, ROW_H = 38, 90 -- a row of tiles is as high as a row of the list
local MENUS = {
	outposts = { w = 380, h = 380, entries = OutpostEntries, title = "Deploy outpost", tip = "Point at an outpost to see what it does." },
	turrets  = { w = 470, h = 380, button = "DEPLOY TURRETS", available = HasTurretSlots, entries = TurretEntries, title = "Deploy turrets", tip = "Point at a turret to see its details." },
	sorties  = { w = 470, h = 220, tiles = 5, button = "SORTIES", available = IsAircon, busy = NoneReady, entries = SortieEntries, title = "Available sorties", tip = "Pick an aerofighter, hold Shift for more than one. Then designate their target." },
	upgrades = { w = 420, button = "UPGRADE OUTPOST", available = HasUpgradesLeft, entries = UpgradeEntries },
	modules  = { w = 380, h = 350, tiles = 8, top = 80, button = "MODIFY MECH", available = HasMech, entries = ModuleEntries, title = "Modify mech", tip = "Point at a module to see what it does.", none = "Nothing here fits this mech." },
	getout   = { button = "GET OUT", available = HasMech, action = "mechbay_out" },
	sellmech = { button = "SELL MECH", available = HasMech, action = "mechbay_sell" },
}
local OUTPOST_MENUS = { "upgrades", "sorties", "turrets", "modules", "sellmech", "getout" } -- top to bottom

--------------------------------------------------------------------------------
-- Buttons
--------------------------------------------------------------------------------

local function GetState(pointID)
	local state = spGetUnitRulesParam(pointID, "outpost_state") or FREE
	if state == FREE and ordered[pointID] and os.clock() - ordered[pointID] < ORDER_GRACE then
		return DEPLOYING
	end
	return state
end

local function IsMine(unitID)
	return spGetUnitTeam(unitID) == Spring.GetMyTeamID() and not Spring.GetUnitIsDead(unitID)
end

-- a unit's place on screen, in RmlUi pixels (y down): buttons and window centre on it
local function ScreenPos(unitID)
	local x, y, z = Spring.GetUnitPosition(unitID)
	if not x then return end
	local _, vsy = Spring.GetViewGeometry()
	local sx, sy, sz = Spring.WorldToScreenCoords(x, y, z)
	return math.floor(sx + 0.5), math.floor(vsy - sy + 0.5), sz
end

-- centred on the unit, kept on screen
local function PlaceMenu()
	local bx, by, sz = ScreenPos(openUnit)
	if not bx then return end
	local vsx, vsy = Spring.GetViewGeometry()
	local dp = MCLUI.context.dp_ratio
	local kind = MENUS[openKind]
	local extraRows = kind.tiles and math.max(0, math.ceil((#entries - kind.tiles) / 4)) or 0
	local w, h = kind.w * dp, ((kind.h or LIST_H + ROW_H * #entries) + ROW_H * extraRows) * dp
	local top = (kind.top or 0) * dp
	local menu = document:GetElementById("menu")
	menu.style.height = string.format("%dpx", h)
	if designating then -- stays with the tower, so that it doesn't cover what the player scrolls to
		if sz >= 1 then bx = -10 * w end -- behind the camera
		menu.style.left, menu.style.top = string.format("%dpx", bx - w / 2), string.format("%dpx", by - h / 2)
		return
	end
	menu.style.left = string.format("%dpx", math.max(0, math.min(vsx - w, bx - w / 2)))
	menu.style.top = string.format("%dpx", math.max(top, math.min(vsy - h, by - h / 2)))
end

-- the engine draws a unit as an icon beyond UnitIconDist * sqrt(750) * its icon's distance
-- (slots are measured from their beacon, so its buttons all show and hide together)
local function InRange(unitID)
	local range = BUTTON_RANGE * Spring.GetConfigInt("UnitIconDist", 200) * math.sqrt(750) * ICON_MULT
	local x, y, z = Spring.GetUnitPosition(spGetUnitRulesParam(unitID, "parent_beacon") or unitID)
	if not x then return false end
	local cx, cy, cz = Spring.GetCameraPosition()
	return (x - cx) ^ 2 + (y - cy) ^ 2 + (z - cz) ^ 2 < range * range
end

-- When the left button comes up: if it caught any Mechs, support vehicles or aerofighters,
-- drop whatever else it caught. Units kept from before by shift or ctrl stay selected.
local function FilterDrag(left)
	if left then
		if not beforeDrag then
			beforeDrag = {}
			for _, unitID in ipairs(Spring.GetSelectedUnits()) do beforeDrag[unitID] = true end
		end
		return
	elseif not beforeDrag then
		return
	end
	local _, ctrl, _, shift = Spring.GetModKeyState()
	local before = (ctrl or shift) and beforeDrag or {}
	beforeDrag = nil
	local selected = Spring.GetSelectedUnits()
	local keep, caught = {}, false
	for _, unitID in ipairs(selected) do
		local controllable = CONTROLLABLE_DEFS[Spring.GetUnitDefID(unitID)]
		caught = caught or (controllable and not before[unitID])
		if controllable or before[unitID] then keep[#keep + 1] = unitID end
	end
	if caught and #keep < #selected then Spring.SelectUnitArray(keep) end
end

-- Selecting a beacon or any of its slots selects them all; shift or ctrl clicking one
-- out of the selection drops them all.
local function LinkSelection()
	local selected = Spring.GetSelectedUnitsSorted()
	local now, groups = {}, {}
	for _, beaconID in ipairs(selected[BEACON_ID] or {}) do
		now[beaconID] = true
		groups[beaconID] = {}
	end
	for _, pointID in ipairs(selected[BEACON_POINT_ID] or {}) do
		now[pointID] = true
		local beaconID = spGetUnitRulesParam(pointID, "parent_beacon")
		if beaconID then groups[beaconID] = {} end
	end
	if not next(now) or Spring.GetSpectatingState() then
		lastSelected = now
		return
	end
	local function AddMember(group, unitID)
		if group and IsMine(unitID) and not Spring.GetUnitNoSelect(unitID) then group[#group + 1] = unitID end
	end
	for beaconID, group in pairs(groups) do AddMember(group, beaconID) end
	for _, pointID in ipairs(Spring.GetTeamUnitsByDefs(Spring.GetMyTeamID(), BEACON_POINT_ID) or {}) do
		if GetState(pointID) ~= LANDED then AddMember(groups[spGetUnitRulesParam(pointID, "parent_beacon")], pointID) end
	end
	local _, ctrl, _, shift = Spring.GetModKeyState()
	local add, drop = {}, {}
	for _, group in pairs(groups) do
		local missing, lost, gained = {}, false, false
		for _, unitID in ipairs(group) do
			if not now[unitID] then
				missing[#missing + 1] = unitID
				lost = lost or lastSelected[unitID]
			elseif not lastSelected[unitID] then
				gained = true
			end
		end
		if #missing > 0 then
			local remove = (ctrl or shift) and lost and not gained
			for _, unitID in ipairs(remove and group or missing) do
				if remove then drop[unitID] = true else add[#add + 1] = unitID end
				now[unitID] = not remove or nil
			end
		end
	end
	if next(drop) then
		local keep = {}
		for _, unitID in ipairs(Spring.GetSelectedUnits()) do
			if not drop[unitID] then keep[#keep + 1] = unitID end
		end
		Spring.SelectUnitArray(keep)
	end
	if #add > 0 then Spring.SelectUnitArray(add, true) end
	lastSelected = now
end

local function FindButtons()
	local found = {}
	if Spring.GetSpectatingState() then return found end
	local selected = Spring.GetSelectedUnitsSorted()
	local seen = {}
	local function AddPoint(pointID)
		if seen[pointID] or not IsMine(pointID) then return end
		local state = GetState(pointID)
		if state == LANDED then return end
		seen[pointID] = true
		found[#found + 1] = { unitID = pointID, kind = "outposts", busy = state ~= FREE, text = BUTTON_TEXT[state] or "", offset = 0 }
	end
	for _, pointID in ipairs(selected[BEACON_POINT_ID] or {}) do AddPoint(pointID) end
	if selected[BEACON_ID] then
		local isSelected = {}
		for _, beaconID in ipairs(selected[BEACON_ID]) do isSelected[beaconID] = true end
		for _, pointID in ipairs(Spring.GetTeamUnitsByDefs(Spring.GetMyTeamID(), BEACON_POINT_ID) or {}) do
			if isSelected[spGetUnitRulesParam(pointID, "parent_beacon")] then AddPoint(pointID) end
		end
		for _, beaconID in ipairs(selected[BEACON_ID]) do
			-- outpost_dropZone.lua marks the beacon that is the Dropzone
			if IsMine(beaconID) and spGetUnitRulesParam(beaconID, "dropzone") ~= 1 then
				found[#found + 1] = { unitID = beaconID, action = "dropzone", busy = false, text = "SET DROPZONE", offset = 0 }
			end
		end
	end
	for _, unitDefID in ipairs(OUTPOST_DEFS) do
		for _, outpostID in ipairs(selected[unitDefID] or {}) do
			if IsMine(outpostID) and not Spring.GetUnitTransporter(outpostID) then -- not on the dropship any more
				local first = #found + 1
				for _, kind in ipairs(OUTPOST_MENUS) do
					if MENUS[kind].available(outpostID) then
						found[#found + 1] = { unitID = outpostID, kind = kind, action = MENUS[kind].action, busy = MENUS[kind].busy and MENUS[kind].busy() or false,
							text = MENUS[kind].button, offset = 0 }
					end
				end
				-- stacked around the outpost, in two columns (read left to right) if there are many
				local count = #found - first + 1
				local columns = count >= TWO_COLUMNS and 2 or 1
				local rows = math.ceil(count / columns)
				for i = 0, count - 1 do
					local b = found[first + i]
					b.offset = math.floor(i / columns) - (rows - 1) / 2
					b.column = i % columns - (columns - 1) / 2
				end
			end
		end
	end
	for _, saviorID in ipairs(selected[SAVIOR_ID] or {}) do
		if IsMine(saviorID) and HasMech(saviorID) then
			found[#found + 1] = { unitID = saviorID, action = MENUS.getout.action, busy = false, text = MENUS.getout.button, offset = 0 }
		end
	end
	return found
end

local function UpdateButtons()
	buttons = FindButtons()
	local vsx, vsy = Spring.GetViewGeometry()
	local spacing = BUTTON_SPACING * MCLUI.context.dp_ratio
	local columnSpacing = COLUMN_SPACING * MCLUI.context.dp_ratio
	local _, activeCmd = Spring.GetActiveCommand()
	local building = placing or (activeCmd and activeCmd < 0) -- keep the ground free for the placement click
	local rows, key = {}, {}
	maxButtons = math.max(maxButtons, #buttons)
	for i = 1, maxButtons do
		local row = { show = false, x = 0, y = 0, busy = false, text = "" }
		local b = buttons[i]
		if b and not building and InRange(b.unitID) then
			local x, y, sz = ScreenPos(b.unitID)
			if x and sz < 1 and x > 0 and x < vsx and y > 0 and y < vsy then
				row = { show = true, x = math.floor(x + (b.column or 0) * columnSpacing + 0.5), y = math.floor(y + b.offset * spacing + 0.5), busy = b.busy, text = b.text }
			end
		end
		rows[i] = row
		key[i] = row.show and (row.x .. "," .. row.y .. row.text) or "-"
	end
	key = table.concat(key, " ")
	if key ~= lastButtonKey then
		lastButtonKey = key
		model.buttons = rows
	end
end

--------------------------------------------------------------------------------
-- Window
--------------------------------------------------------------------------------

local function CostText(e)
	return e.costText or e.done and "Installed" or ("C-Bills: " .. Commas(e.cost))
end

local function ShowInfo()
	local e = hovered and entries[hovered]
	local menu = MENUS[openKind]
	local tip = menu and menu.tip
	if openKind == "sorties" then
		local count, delay = 0, 0
		for _, aero in ipairs(entries) do
			if aero.done then count, delay = count + 1, math.max(delay, aero.delay) end
		end
		Set("can_designate", count > 0)
		if designating then
			tip = "Left-click a target, right-click to cancel."
		elseif count > 0 then
			tip = count .. " selected, arriving in " .. delay .. " s."
		end
	end
	Set("info_name", e and e.name or (menu and menu.title) or "")
	Set("info_tip", e and e.tip or (menu and #entries == 0 and not categoryPending and menu.none) or tip or "")
	Set("info_cost", e and CostText(e) or "")
	Set("info_locked", (e and e.locked) or false)
end

-- The bay's own command switches the menu. It also stops a repaired mech from walking
-- out by itself, so the mech stays until GET OUT.
local function SelectCategory(cmdID)
	category = cmdID
	hovered = nil
	Spring.GiveOrderToUnit(openUnit, cmdID, {}, {})
end

local function RefreshCategories()
	categories = CategoryList(openUnit)
	local chosen, active
	for _, c in ipairs(categories) do
		if c.cmdID == category then chosen = c end
		if c.active then active = c end
	end
	-- just opened, or an omnimech was swapped for another config: (re)select
	local mechID = LoadedMech(openUnit)
	if #categories > 0 and (not chosen or mechID ~= modifiedMech) then
		chosen = chosen or active or categories[1]
		modifiedMech = mechID
		SelectCategory(chosen.cmdID)
	end
	categoryPending = not (chosen and chosen.active)
	Set("one_row", #categories <= 3) -- omnimechs: two
	local rows, key = {}, {}
	maxCategories = math.max(maxCategories, #categories)
	for i = 1, maxCategories do
		local c = categories[i]
		rows[i] = { show = c ~= nil, text = c and c.text or "", on = c ~= nil and c == chosen }
		key[i] = c and (c.cmdID .. (c == chosen and "+" or "")) or "-"
	end
	key = table.concat(key, " ")
	if key ~= lastCategoryKey then
		lastCategoryKey = key
		model.categories = rows
	end
end

-- true if there is anything on offer
local function RefreshEntries()
	if openKind == "modules" then RefreshCategories() end
	entries = MENUS[openKind].entries(openUnit)
	if #entries == 0 and openKind ~= "modules" then return false end
	local rows, key = {}, {}
	maxItems = math.max(maxItems, #entries)
	for i = 1, maxItems do
		local e = entries[i]
		rows[i] = { show = e ~= nil, src = e and e.src or (ICON_DIR .. "outpost_uplink.png"),
			name = e and e.name or "", label = e and e.label or "", tip = e and e.tip or "", cost = e and CostText(e) or "",
			locked = e and e.locked or false, done = e and e.done or false, leads = e and e.leads or false, newrow = e and e.newrow or false }
		key[i] = e and (e.cmdID .. (e.locked and "L" or "") .. (e.done and "D" or "") .. (e.label and e.label .. e.src or "")) or "-"
	end
	key = table.concat(key, " ")
	if key ~= lastItemKey then
		lastItemKey = key
		model.items = rows
	end
	ShowInfo()
	return true
end

local function TellBay(open)
	if openKind == "modules" and openUnit then Spring.SendLuaRulesMsg("mcl_bay:" .. openUnit .. (open and ":1" or ":0")) end
end

local function CloseMenu()
	TellBay(false)
	openUnit, openKind = nil, nil
	hovered = nil
	category, modifiedMech, categoryPending = nil, nil, false
	chosenAeros, designating = {}, false
	Set("designating", false)
	Set("open", false)
end

local function PressButton(button)
	local b = buttons[button]
	if MCLUI.IsMoveMode() or not b or b.busy or not IsMine(b.unitID) then return end
	if b.action then -- no window, straight to the unit's command with that action
		for _, desc in ipairs(Spring.GetUnitCmdDescs(b.unitID) or {}) do
			if desc.action == b.action then
				Spring.GiveOrderToUnit(b.unitID, desc.id, {}, {})
				return
			end
		end
		return
	end
	openUnit, openKind = b.unitID, b.kind
	TellBay(true)
	hovered = nil
	if not RefreshEntries() then
		CloseMenu()
		return
	end
	Set("kind", openKind)
	PlaceMenu()
	refreshTimer = 0
	Set("open", true)
	document:PullToFront()
end

local function PressCategory(button)
	local c = categories[button]
	if MCLUI.IsMoveMode() or not openUnit or not c or c.cmdID == category then return end
	SelectCategory(c.cmdID)
	RefreshEntries()
end

-- a mod on (left click) or off (right click) the mech; the window stays open for more
local function OrderModule(tile, remove)
	local e = entries[tile]
	if MCLUI.IsMoveMode() or not openUnit or not e then return end
	local cmdID = e.cmdID
	RefreshEntries() -- the last click may have used up the salvage or replaced a mod
	e = entries[tile]
	if not e or e.cmdID ~= cmdID then return end
	if remove and e.removable then
		Spring.GiveOrderToUnit(openUnit, cmdID, {}, { "right" })
	elseif not remove and not e.locked and not e.done then
		Spring.GiveOrderToUnit(openUnit, cmdID, {}, {})
	end
end

-- a click picks one aerofighter, Shift adds more
local function PickAero(tile)
	local e = entries[tile]
	if MCLUI.IsMoveMode() or not e then return end
	local was = chosenAeros[e.cmdID]
	if not select(4, Spring.GetModKeyState()) then
		if next(chosenAeros, next(chosenAeros)) then was = false end -- one out of several
		chosenAeros = {}
	end
	chosenAeros[e.cmdID] = not was or nil
	RefreshEntries()
end

local function Designate()
	if MCLUI.IsMoveMode() or not openUnit or not next(chosenAeros) or designating then return end
	for _, desc in ipairs(Spring.GetUnitCmdDescs(openUnit) or {}) do
		if desc.action == "aero_sortie" then sortieCmdID = desc.id end
	end
	if not sortieCmdID then return end
	if Spring.GetSelectedUnitsCount() > 1 then Spring.SelectUnitArray({ openUnit }) end
	placing = { cmdID = sortieCmdID, deadline = os.clock() + PLACE_TIMEOUT }
	designating = true
	Set("designating", true)
	ShowInfo()
end

-- the click on the map: an enemy, or a place to patrol. Over a friendly unit that is where it stands
local function SendSortie(params)
	local ids = {}
	for id in pairs(chosenAeros) do ids[#ids + 1] = id end
	local x, _, z = params[1], params[2], params[3]
	local targetID = not z and x
	if targetID and Spring.IsUnitAllied(targetID) then
		x, _, z = Spring.GetUnitPosition(targetID)
		targetID = nil
	end
	if #ids > 0 and (targetID or z) then
		local target = targetID and ("u:" .. targetID) or string.format("g:%d:%d", x, z)
		Spring.SendLuaRulesMsg("mcl_aero:sortie:" .. table.concat(ids, ",") .. ":" .. target)
	end
	CloseMenu()
end

local function Order(tile)
	if openKind == "modules" then return OrderModule(tile, false) end
	if openKind == "sorties" then return PickAero(tile) end
	local e = entries[tile]
	if MCLUI.IsMoveMode() or not openUnit or not e or e.locked or e.done then return end
	if openKind == "turrets" then
		-- the build command goes to every selected node, so narrow it to this one
		if Spring.GetSelectedUnitsCount() > 1 then Spring.SelectUnitArray({ openUnit }) end
		placing = { cmdID = e.cmdID, deadline = os.clock() + PLACE_TIMEOUT }
	else
		Spring.GiveOrderToUnit(openUnit, e.cmdID, {}, {})
		if openKind == "outposts" then ordered[openUnit] = os.clock() end
	end
	CloseMenu()
end

-- the command list follows a selection change a moment later, so keep trying briefly
local function StartPlacing()
	local index = Spring.GetSelectedUnitsCount() == 1 and Spring.GetCmdDescIndex(placing.cmdID)
	if index and Spring.SetActiveCommand(index) or os.clock() > placing.deadline then
		placing = nil
	end
end

-- a press on any MCL panel: close unless it is on the window
local function PanelPress(x, y)
	if not openUnit or designating then return end
	local el = document:GetElementById("menu")
	local top = (MENUS[openKind].top or 0) * MCLUI.context.dp_ratio
	if x >= el.absolute_left and x <= el.absolute_left + el.offset_width
	and y >= el.absolute_top - top and y <= el.absolute_top + el.offset_height then
		return
	end
	CloseMenu()
end

--------------------------------------------------------------------------------
-- Call-ins
--------------------------------------------------------------------------------

function widget:Initialize()
	MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
	if not MCLUI then
		Spring.Echo("[MCL Outpost Menu] RmlUi is not available")
		widgetHandler:RemoveWidget()
		return
	end
	document, model = MCLUI.LoadDocument(RML_FILE, {
		name = MODEL_NAME,
		data = {
			open = false,
			kind = "outposts",
			buttons = {},
			items = {},
			categories = {},
			one_row = false,
			can_designate = false, designating = false,
			designate = function() Designate() end,
			info_name = "", info_tip = "", info_cost = "", info_locked = false,
			open_menu = function(event, index) PressButton((tonumber(index) or -1) + 1) end,
			order = function(event, index) Order((tonumber(index) or -1) + 1) end,
			press_tile = function(event, index) -- "click" is left only; RmlUi buttons: 0 left, 1 right
				if openKind == "modules" and tonumber(event.parameters.button) == 1 then
					OrderModule((tonumber(index) or -1) + 1, true)
				end
			end,
			open_category = function(event, index) PressCategory((tonumber(index) or -1) + 1) end,
			hover = function(event, index)
				hovered = (tonumber(index) or -1) + 1
				ShowInfo()
			end,
			unhover = function(event, index)
				if hovered == (tonumber(index) or -1) + 1 then
					hovered = nil
					ShowInfo()
				end
			end,
		},
	})
	if not document then
		widgetHandler:RemoveWidget()
		return
	end
	MCLUI.OnPanelPress("outpost_menu", PanelPress)
end

function widget:Update(dt)
	if not document then return end
	MCLUI.Poll()

	-- presses that reach the engine were not on a panel, so they are outside
	local _, _, left, middle, right = Spring.GetMouseState()
	local down = left or middle or right
	if down and not mouseWasDown and openUnit and not designating then CloseMenu() end
	mouseWasDown = down

	FilterDrag(left)
	LinkSelection()
	if placing then
		StartPlacing()
	elseif designating and not (left or right) and select(2, Spring.GetActiveCommand()) ~= sortieCmdID then -- cancelled
		designating = false
		Set("designating", false)
		if openUnit then ShowInfo() end
	end
	UpdateButtons()

	if openUnit then
		-- deselected, captured, already taken or fully upgraded: nothing left to buy here
		local valid = false
		for _, b in ipairs(buttons) do
			valid = valid or (b.unitID == openUnit and b.kind == openKind and not b.busy)
		end
		refreshTimer = refreshTimer + dt
		if not valid then
			CloseMenu()
			return
		end
		PlaceMenu() -- follow the unit when the camera moves
		if refreshTimer >= REFRESH_TIME or categoryPending then
			refreshTimer = 0
			RefreshEntries()
		end
	end
end

-- An outpost bought from the engine's order menu goes to every selected point. With the
-- slots of a beacon selected together that would buy one for each, so send it to one.
function widget:CommandNotify(cmdID, params)
	if cmdID == sortieCmdID then
		if designating then SendSortie(params) end
		Spring.SetActiveCommand(0) -- with Shift down it would stay
		return true
	end
	local selectedPoints = Spring.GetSelectedUnitsSorted()[BEACON_POINT_ID]
	if not selectedPoints or #selectedPoints < 2 then return false end
	local isOutpost = false
	for _, desc in ipairs(Spring.GetUnitCmdDescs(selectedPoints[1]) or {}) do
		isOutpost = isOutpost or (desc.id == cmdID and desc.action == "outpost")
	end
	if not isOutpost then return false end
	for _, pointID in ipairs(selectedPoints) do
		if IsMine(pointID) and GetState(pointID) == FREE then
			Spring.GiveOrderToUnit(pointID, cmdID, {}, {})
			ordered[pointID] = os.clock()
			break
		end
	end
	return true
end

function widget:UnitDestroyed(unitID)
	upgradesLeft[unitID] = nil
	ordered[unitID] = nil
end

function widget:ViewResize()
	if MCLUI then MCLUI.UpdateScale() end
	if openUnit then CloseMenu() end
end

function widget:Shutdown()
	TellBay(false)
	if MCLUI then
		MCLUI.OnPanelPress("outpost_menu", nil)
		MCLUI.CloseDocument(document, model and MODEL_NAME)
	end
	document = nil
	model = nil
end
