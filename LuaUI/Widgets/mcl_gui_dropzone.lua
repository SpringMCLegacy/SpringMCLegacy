function widget:GetInfo()
	return {
		name      = "MCL Dropzone",
		desc      = "Dropship panel: resources, limits, dropship and orders",
		author    = "SpringMCLegacy",
		date      = "2026-12-28",
		license   = "GNU GPL v2",
		layer     = 5,
		enabled   = true,
		handler   = true, -- widgetHandler:RemoveWidget(widget) below needs it
	}
end

-- The dropship panel (LuaUI/rml/dropzone.rml) is always on screen, whatever is selected.
-- From top to bottom: resources and limits, the dropship, what can be ordered (type in the
-- column, role in the row, a card per unit) and the order that is being put together.
--
-- Prices, limits and locks are the gadgets' business: what can be bought is read from the
-- Dropzone's own command descriptions (outpost_dropZone.lua, unit_perks.lua) and buying
-- something gives that same command. The Dropzone itself can't be selected, only the
-- beacon it stands on (mcl_gui_outpost_menu.lua).
--
-- Supports and aerofighters come out of the same order as the mechs, but have limits of
-- their own and need an outpost to work from (customParams.needsoutpost).

local RML_FILE   = "LuaUI/rml/dropzone.rml"
local MODEL_NAME = "mcl_dropzone"

local REFRESH_TIME = 0.1 -- s

-- what the cards and the order show of a unit: "DefRender" (like the unitpics) or
-- "DefPicture" (the flat cutout of the Unit Card)
local PICTURES = "DefRender"

local LANCE_SIZE = 4
local MAX_AERO_SLOTS = 6 -- fixed, as in outpost_airCon.lua
local MAX_SUPPORTS = 4 -- fixed, as in outpost_salvageYard.lua
local TIERS = { "leopard", "union", "overlord" } -- dropZoneLevels in outpost_dropZone.lua
local TIER_NAMES = { "Leopard", "Union", "Overlord" }
local UPGRADES = { [2] = "perkdropshipupgradeunion", [3] = "perkdropshipupgradeoverlord" }
local HEAVY_TIER, HEAVY_TONS = 2, 60 -- the dropship that unlocks heavy and assault mechs

local ORDER_TYPES = {
	{ name = "Mechs",    icon = "mechs",    baseclass = "mech" },
	{ name = "Supports", icon = "supports", baseclass = "vehicle", limit = "Support vehicles" },
	{ name = "Aero",     icon = "aero",     baseclass = "aero", limit = "Aerofighters", tier = 2 }, -- AERO_TIER in outpost_dropZone.lua
}
local MECH, SUPPORT, AERO = 1, 2, 3
local OUTPOST_LABELS = { outpost_salvageyard = "Salvage Yard", outpost_mechbay = "Mech Bay", outpost_aircon = "Aero Control" } -- short, for the cards

-- customParams.menu of the mechs (menuRoleAlias in unitdefs_post.lua)
local ROLES = {
	{ key = "fast",     name = "RECON", color = "#35c3ffff" },
	{ key = "cqb",      name = "CLOSE", color = "#ff6a45ff" },
	{ key = "flexible", name = "MULTI", color = "#7ddc4aff" },
	{ key = "ranged",   name = "LONG",  color = "#c58bffff" },
	{ name = "ALL", color = "#ffb31aff" },
}
local ROLE_COLOR = {}
for _, role in ipairs(ROLES) do ROLE_COLOR[role.key or ""] = role.color end

-- names for customParams.mods, as short as the info window needs them. Others show their key.
local MOD_LABELS = {
	endosteel = "Endo Steel", ferrofibrousarmour = "Ferro Fibrous", stealtharmour = "Stealth Armor",
	doubleheatsinks = "Double Heatsinks", xlengine = "XL Engine", lightengine = "Light Engine",
	jumpjets = "Jumpjets", masc = "MASC", tsm = "Triple Myomer", case = "CASE",
	beagle = "Beagle Probe", guardian = "Guardian ECM", targetingcomputer = "Targeting Computer",
	artemislrm = "Artemis LRM FCS", artemissrm = "Artemis SRM FCS",
	c3master = "C3 Master", c3slave = "C3 Slave", ammoarrowhoming = "Homing Arrows",
}
-- customParams that stand for equipment, shown if the mods don't have it yet
local MOD_PARAMS = { jumpjets = "jumpjets", masc = "masc", bap = "beagle", ecm = "guardian" }

local AIRCON_ID = UnitDefNames["outpost_aircon"].id
local DROPZONE_DEFS = {}
for unitDefID, ud in pairs(UnitDefs) do
	if ud.name:find("_dropzone$") then DROPZONE_DEFS[#DROPZONE_DEFS + 1] = unitDefID end
end

local spGetTeamRulesParam = Spring.GetTeamRulesParam
local spGetUnitRulesParam = Spring.GetUnitRulesParam

local MCLUI, Doll, document, model
local config = { positions = {} }

local myTeam
local dropzoneID       -- nil while the team has none
local dropzoneDefID    -- also remembers the last one
local refreshTimer = 1
local state = {}       -- see ReadState
local lastOrder        -- the order as it was before the dropship took off
local cargoSeen        -- the dropship is here and has or had units aboard
local units = {}       -- [i] = {unitDefID, name, ...}: everything the Dropzone sells, one card each
local queue = {}       -- [i] = unitDefID: the order, one entry per mech
local orderType, role = 1, #ROLES -- ALL
local hovered          -- unitDefID under the mouse
local maxCards, maxQueue, maxInfoRows = 0, 0, 0 -- model arrays never shrink
local lastKeys = {}
local dolls = {}       -- ["card-pic 1"] = {src, resend}

local function Set(key, value)
	if model[key] ~= value then model[key] = value end
end

-- arrays only go to the document when something in them changed
local function SetArray(name, rows, key)
	if lastKeys[name] ~= key then
		lastKeys[name] = key
		model[name] = rows
		return true
	end
end

local function Commas(n)
	local s = string.format("%d", math.floor(n + 0.5))
	local count
	repeat
		s, count = s:gsub("^(%d+)(%d%d%d)", "%1,%2")
	until count == 0
	return s
end

local function TeamParam(name, default)
	-- a parameter nobody has set yet gives no value at all, which tonumber refuses
	return tonumber(spGetTeamRulesParam(myTeam, name) or default)
end

--------------------------------------------------------------------------------
-- Catalogue
--------------------------------------------------------------------------------

local function WeaponList(ud)
	local names, counts = {}, {}
	for i = 1, #ud.weapons do
		local wd = WeaponDefs[ud.weapons[i].weaponDef]
		if wd and wd.name:lower() ~= "sight" then
			local name = (wd.description and wd.description ~= "") and wd.description or wd.name
			name = name:gsub("^TAG Laser$", "TAG"):gsub("^NARC Missile$", "NARC")
			if name:find("Laser$") then name = wd.name:upper() end -- MBL is what players know, not "MLaser"
			if not counts[name] then names[#names + 1] = name end
			counts[name] = (counts[name] or 0) + 1
		end
	end
	for i, name in ipairs(names) do
		names[i] = counts[name] .. " x " .. name
	end
	return names
end

local function EquipmentList(cp)
	local list, seen = {}, {}
	local function Item(mod)
		if not seen[mod] then
			seen[mod] = true
			list[#list + 1] = "- " .. (MOD_LABELS[mod] or mod)
		end
	end
	for mod in (cp.mods or ""):gmatch("[\"'](.-)[\"']") do Item(mod) end -- a table written out as text
	for param, mod in pairs(MOD_PARAMS) do
		if cp[param] and cp[param] ~= "false" and cp[param] ~= "0" then Item(mod) end
	end
	return #list > 0 and list or { "None" }
end

local function BuildCatalogue()
	units = {}
	hovered = nil
	for _, unitDefID in ipairs(UnitDefs[dropzoneDefID].buildOptions) do -- sorted by tonnage in unitdefs_post.lua
		local ud = UnitDefs[unitDefID]
		local cp = ud.customParams
		for i, kind in ipairs(ORDER_TYPES) do
			if kind.baseclass == cp.baseclass then
				-- unitdefs_post.lua puts the variant behind the name
				local name, variant = ud.humanName, cp.variant or ""
				if variant ~= "" and name:sub(-#variant) == variant then name = name:sub(1, -#variant - 2) end
				if variant == "" and #name > 12 then name, variant = name:match("^(%S+)%s*(.-)%s*$") end -- "J-27 Ordnance Transport"
				-- without the coloured tags that unitdefs_post.lua adds, like [JUMP]
				local roleText = ud.tooltip:match("^[^\n]*"):gsub("%s*\255...%b[]", ""):gsub("\255...", "")
				local outpost = cp.needsoutpost and UnitDefNames[cp.needsoutpost]
				units[#units + 1] = { unitDefID = unitDefID, type = i, name = name, variant = variant,
					fullName = ud.humanName, outpost = outpost, roleText = roleText, weapons = WeaponList(ud), equipment = cp.baseclass == "vehicle" and {} or EquipmentList(cp), role = cp.menu,
					speed = tonumber(cp.speed), armor = tonumber(cp.armor), sinks = cp.baseclass ~= "vehicle" and tonumber(cp.heatlimit) or nil,
					heavy = cp.baseclass == "mech" and ud.energyCost >= HEAVY_TONS, cost = ud.metalCost, tons = ud.energyCost }
			end
		end
	end
	maxCards = math.max(maxCards, #units)
end

--------------------------------------------------------------------------------
-- State of the Dropzone
--------------------------------------------------------------------------------

local function FindDesc(action)
	return dropzoneID and state.descs and state.descs[action]
end

local function ReadState()
	myTeam = Spring.GetMyTeamID()
	local s = { playing = not Spring.GetSpectatingState(), noCost = Spring.IsNoCostEnabled(),
		order = {}, orderSize = 0, orderTons = 0, orderCost = 0, orderKinds = { 0, 0, 0 } }
	dropzoneID = (Spring.GetTeamUnitsByDefs(myTeam, DROPZONE_DEFS) or {})[1]
	local defID = dropzoneID and Spring.GetUnitDefID(dropzoneID)
	if not defID and not dropzoneDefID then
		-- none yet: show the faction's catalogue all the same
		local side = spGetTeamRulesParam(myTeam, "side")
		local ud = side and UnitDefNames[tostring(side):lower() .. "_dropzone"]
		defID = ud and ud.id
	end
	if defID and defID ~= dropzoneDefID then
		dropzoneDefID = defID
		state = s
		BuildCatalogue()
	end

	s.cbills  = TeamParam("cbills", 0)
	s.salvage = TeamParam("salvage", 0)
	s.maxTons = math.floor(TeamParam("max_tonnage", 0))
	s.tons    = math.floor(s.maxTons - TeamParam("tonnage", s.maxTons)) -- in the field and on order
	s.lances  = TeamParam("LANCES", 1)
	s.freeSlots = TeamParam("TEAM_SLOTS_REMAINING", LANCE_SIZE)
	s.tier    = TeamParam("DROPSHIP_TIER", 1)
	if (Spring.GetTeamUnitDefCount(myTeam, AIRCON_ID) or 0) > 0 then
		s.aero = MAX_AERO_SLOTS - TeamParam("TEAM_AERO_SLOTS_REMAINING", MAX_AERO_SLOTS)
	end
	s.supports = TeamParam("SUPPORT_LANCE", 0)

	local side = dropzoneDefID and UnitDefs[dropzoneDefID].name:match("^(.-)_dropzone$")
	s.ship = side and UnitDefNames[side .. "_dropship_" .. TIERS[s.tier]]
	s.flying = TeamParam("STATUS", 0) == 1
	s.sent = dropzoneID and spGetUnitRulesParam(dropzoneID, "order_sent") == 1 or false
	s.wait = s.flying and 0 or math.max(0, TeamParam("DROPSHIP_COOLDOWN", 0) - Spring.GetGameFrame())

	-- the Dropzone's commands: by action, build options by unitDefID
	s.descs = {}
	-- the Dropzone keeps its queue during the flight: that is what the dropship is bringing
	local onOrder = {}
	for _, desc in ipairs(dropzoneID and Spring.GetUnitCmdDescs(dropzoneID) or {}) do
		if desc.id < 0 then
			s.descs[-desc.id] = desc
			local count = tonumber(desc.params and desc.params[1]) or 0
			if count > 0 and UnitDefs[-desc.id] then onOrder[-desc.id] = count end
		elseif desc.action then
			s.descs[desc.action] = desc
		end
	end
	if not s.flying then
		s.order, lastOrder, cargoSeen = onOrder, onOrder, false
		for _, unit in ipairs(units) do
			local count = onOrder[unit.unitDefID]
			if count then
				s.orderSize = s.orderSize + count
				s.orderTons = s.orderTons + count * unit.tons
				s.orderCost = s.orderCost + count * (s.noCost and 0 or unit.cost)
				s.orderKinds[unit.type] = s.orderKinds[unit.type] + count
			end
		end
	else
		-- in transit until everybody has left the ship. Mechs that come back in for repairs don't count
		local ship = s.ship and (Spring.GetTeamUnitsByDefs(myTeam, s.ship.id) or {})[1]
		local cargo = ship and #(Spring.GetUnitIsTransporting(ship) or {}) or 0
		local delivered = ship and Spring.GetUnitRulesParam(ship, "delivered") == 1
		cargoSeen = cargoSeen or cargo > 0
		if not (cargoSeen and (cargo == 0 or delivered)) then
			s.transit = next(onOrder) and onOrder or lastOrder
		end
	end
	state = s
end

local function Price(unit) return state.noCost and 0 or unit.cost end
local function Poor(unit) return not state.noCost and unit.cost > state.cbills end

local function OutpostMissing(unit)
	return unit.outpost and (Spring.GetTeamUnitDefCount(myTeam, unit.outpost.id) or 0) == 0
end

-- what the card says instead of a price while something has to be built first
local function LockedBy(unit)
	if unit.heavy and state.tier < HEAVY_TIER then return TIER_NAMES[HEAVY_TIER] end
	if OutpostMissing(unit) then return OUTPOST_LABELS[unit.outpost.name] or unit.outpost.humanName end
end

local function TypeOpen(i)
	if state.tier < (ORDER_TYPES[i].tier or 1) then return false end
	for _, unit in ipairs(units) do
		if unit.type == i then return true end
	end
	return false
end

-- why a unit can't be ordered right now, nil if it can
local function Refusal(unit)
	if not state.playing then return "Spectating" end
	if not dropzoneID then return "No Dropzone" end
	if unit.heavy and state.tier < HEAVY_TIER then return "Requires a " .. TIER_NAMES[HEAVY_TIER] .. " dropship" end
	if not TypeOpen(unit.type) then return "Requires a " .. TIER_NAMES[ORDER_TYPES[unit.type].tier] .. " dropship" end
	if OutpostMissing(unit) then return "Requires: " .. unit.outpost.humanName:gsub("%s+$", "") end
	if state.flying then return "Dropship in flight" end
	if not state.descs[unit.unitDefID] then return "Not available" end
	local kinds = state.orderKinds
	if unit.type == MECH and state.freeSlots - kinds[MECH] < 1 then return "No free C3 slot" end
	if unit.type == SUPPORT and state.supports + kinds[SUPPORT] >= MAX_SUPPORTS then return "Support vehicle limit reached" end
	if unit.type == AERO and (state.aero or 0) + kinds[AERO] >= MAX_AERO_SLOTS then return "Aerofighter limit reached" end
	if unit.tons > state.maxTons - state.tons then return "Over the tonnage limit" end
	if Poor(unit) then return "Not enough C-Bills" end
end

local function NextUpgrade()
	local tier = state.tier + 1
	if not UPGRADES[tier] then return end
	local desc = FindDesc(UPGRADES[tier])
	local cost = desc and (state.noCost and 0 or tonumber(desc.tooltip:match("cost: (%d+)")))
	local ready = state.playing and desc and cost and not desc.disabled and not state.flying and cost <= state.cbills
	return tier, desc, cost, ready and true or false
end

--------------------------------------------------------------------------------
-- Panel
--------------------------------------------------------------------------------

-- colour of the hexagons behind the units: grey with a touch of the team's colour, like the
-- faction backgrounds of the unitpics
local TINT_SHARE, TINT_LIGHT = 0.4, 0.55
local function Tint()
	local r, g, b = Spring.GetTeamColor(myTeam)
	local brightest = math.max(r or 1, g or 1, b or 1, 0.01)
	local function Channel(value)
		return math.floor(255 * TINT_LIGHT * (1 - TINT_SHARE + TINT_SHARE * (value or 1) / brightest) + 0.5)
	end
	return string.format("#%02x%02x%02xff", Channel(r), Channel(g), Channel(b))
end

local function UnitPic(ud)
	if not ud then return "" end
	return "/unitpics/" .. ((ud.buildpicname or "") ~= "" and ud.buildpicname or ud.name .. ".png")
end

-- Share of its health the dropship has: of the ship itself while it is on the map, else what
-- it left with plus what it has repaired since (kept by game_dropships.lua)
local function HullShare()
	if not state.ship then return 0 end
	local id, maxHealth = state.ship.id, state.ship.health
	local unitID = (Spring.GetTeamUnitsByDefs(myTeam, id) or {})[1]
	local health
	if unitID then
		health, maxHealth = Spring.GetUnitHealth(unitID)
	else
		health = tonumber(spGetTeamRulesParam(myTeam, "DROPSHIP_HP_" .. id) or maxHealth)
		local away = Spring.GetGameFrame() - TeamParam("DROPSHIP_HP_FRAME_" .. id, 0)
		health = math.max(0, health) + away * tonumber(Spring.GetGameRulesParam("DROPSHIP_REGEN") or 1)
	end
	if not health or maxHealth <= 0 then return 0 end
	return math.max(0, math.min(1, health / maxHealth))
end

local function UpdateTop()
	local s = state
	Set("tint", Tint())
	Set("cbills", Commas(s.cbills))
	Set("salvage", Commas(s.salvage))
	Set("tons", tostring(s.tons - s.orderTons))
	Set("tons_order", s.orderTons > 0 and ("+" .. s.orderTons) or "")
	Set("tons_max", "/" .. s.maxTons)
	Set("tons_full", s.maxTons > 0 and s.tons >= s.maxTons)
	local slots = s.lances * LANCE_SIZE
	Set("c3", tostring(slots - s.freeSlots))
	Set("c3_order", s.orderKinds[MECH] > 0 and ("+" .. s.orderKinds[MECH]) or "")
	Set("c3_max", "/" .. slots)
	Set("c3_full", s.freeSlots - s.orderKinds[MECH] < 1)

	-- the dropship: its health while it is here, else how far it is with refuelling
	local seconds = math.ceil(s.wait / 30)
	local clock = string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
	local status, color = "READY", "#00ff00ff"
	if not dropzoneID then
		status, color = "NO DROPZONE", "#909090ff"
	elseif s.flying then
		status, color = "IN FLIGHT", "#ffb31aff"
	elseif seconds > 0 then
		status, color = (s.sent and "DEPLOYS IN " or "RETURNS IN ") .. clock, "#ff5a48ff"
	elseif s.sent then
		status, color = "DEPLOYING", "#ffb31aff"
	end
	Set("ship_name", TIER_NAMES[s.tier])
	Set("ship_pic", UnitPic(s.ship))
	Set("ship_status", status)
	Set("ship_color", color)
	local hull = HullShare()
	Set("ship_fill", math.floor(hull * 200 + 0.5) / 2)
	Set("hull_color", hull > 0.5 and "#00d800ff" or hull > 0.25 and "#ffb31aff" or "#ff3020ff")
	local tier, _, cost, ready = NextUpgrade()
	Set("upgrade", tier and TIER_NAMES[tier] or "")
	Set("upgrade_pic", UnitPic(tier and s.ship and UnitDefNames[s.ship.name:gsub(TIERS[s.tier] .. "$", TIERS[tier])]))
	Set("upgrade_cost", cost and Commas(cost) or "")
	Set("upgrade_ready", ready or false)
end

local function UpdateCards()
	if not TypeOpen(orderType) then orderType = MECH end
	local limit = ORDER_TYPES[orderType].limit -- supports and aeros have no roles, their limit stands there instead
	Set("limit_name", limit or "")
	if limit then
		local used, max = state.supports, MAX_SUPPORTS
		if orderType == AERO then used, max = state.aero or 0, MAX_AERO_SLOTS end
		local ordered = state.orderKinds[orderType]
		Set("limit_used", tostring(used))
		Set("limit_order", ordered > 0 and ("+" .. ordered) or "")
		Set("limit_max", "/" .. max)
	end
	local rows, key = {}, {}
	for i = 1, maxCards do
		local unit = units[i]
		local row = { show = false, name = "", variant = "", tons = "", price = "", count = "", color = "#00000000",
			long_name = false, long_variant = false, ordered = false, refused = false, locked = false, poor = false }
		if unit then
			local count = state.order[unit.unitDefID]
			row.show = unit.type == orderType and (orderType ~= MECH or not ROLES[role].key or ROLES[role].key == unit.role)
			row.name, row.variant, row.tons = unit.name, unit.variant, unit.tons .. " t"
			row.long_name, row.long_variant = #unit.name > 10, #unit.variant > 10
			local lockedBy = LockedBy(unit)
			row.locked = lockedBy ~= nil
			row.price = lockedBy or Commas(Price(unit))
			row.poor = row.locked or Poor(unit)
			row.color = ROLE_COLOR[unit.role] or row.color
			row.count = count and tostring(count) or ""
			row.ordered = count ~= nil
			row.refused = Refusal(unit) ~= nil
		end
		rows[i] = row
		key[i] = table.concat({ unit and unit.unitDefID or 0, row.show and 1 or 0, row.price, row.count, row.poor and 1 or 0, row.refused and 1 or 0 }, ",")
	end
	SetArray("cards", rows, table.concat(key, " "))

	local types = {}
	key = {}
	for i, kind in ipairs(ORDER_TYPES) do
		local used = TypeOpen(i)
		types[i] = { name = kind.name, src = "skin/dropzone/" .. kind.icon .. ".png", current = i == orderType, off = not used }
		key[i] = (types[i].current and "c" or "") .. (used and "u" or "")
	end
	SetArray("types", types, table.concat(key, " "))
	rows = {}
	for i, r in ipairs(ROLES) do rows[i] = { name = r.name, color = r.color, current = i == role } end
	SetArray("roles", rows, tostring(role))
end

local function UpdateOrder()
	queue = {}
	local tons, cost = 0, 0
	for _, unit in ipairs(units) do
		for _ = 1, (state.transit or state.order)[unit.unitDefID] or 0 do
			queue[#queue + 1] = unit.unitDefID
			tons = tons + unit.tons
			cost = cost + Price(unit)
		end
	end
	Set("transit", state.transit ~= nil and #queue > 0)
	maxQueue = math.max(maxQueue, #queue)
	local rows = {}
	for i = 1, maxQueue do rows[i] = { show = queue[i] ~= nil } end
	SetArray("queue", rows, #queue .. " " .. maxQueue)
	Set("order_size", #queue .. (#queue == 1 and " Unit" or " Units"))
	Set("order_tons", tons .. " t")
	Set("order_cost", Commas(cost))
	local open = state.playing and dropzoneID and not state.flying
	Set("deploy", state.sent and not state.flying and "CANCEL DEPLOYMENT" or "DEPLOY DROPSHIP")
	Set("can_deploy", open and (state.sent or state.orderSize > 0) or false)
	Set("sent", state.sent and not state.flying)
	Set("can_clear", open and state.orderSize > 0 or false)
end

-- details of the unit under the mouse, beside the panel
local function UpdateInfo()
	local unit
	for _, u in ipairs(units) do
		if u.unitDefID == hovered then unit = u end
	end
	Set("info", unit ~= nil)
	if not unit then return end
	Set("info_name", unit.fullName)
	Set("info_role", unit.roleText)
	Set("info_tons", string.format("%d", unit.tons))
	Set("info_speed", unit.speed and string.format("%d kph", unit.speed) or "-")
	Set("info_armor", unit.armor and string.format("%g t", unit.armor) or "-")
	Set("info_sinks", unit.sinks and string.format("%d", unit.sinks) or "")
	local count = math.max(#unit.weapons, #unit.equipment)
	Set("info_loadout", count > 0)
	maxInfoRows = math.max(maxInfoRows, count)
	local rows = {}
	for i = 1, maxInfoRows do
		rows[i] = { show = i <= count, weapon = unit.weapons[i] or "", item = unit.equipment[i] or "" }
	end
	SetArray("info_rows", rows, unit.unitDefID .. " " .. maxInfoRows)
	Set("info_note", Refusal(unit) or "")
	local panel = document:GetElementById("panel")
	Set("info_left", panel.absolute_left + panel.offset_width / 2 > Spring.GetViewGeometry() / 2)
end

local function Refresh()
	ReadState()
	UpdateTop()
	UpdateCards()
	UpdateOrder()
	UpdateInfo()
end

-- The pictures (rml/mcl_doll.lua, shared with the Unit Card and the Unit Deck). A <texture>
-- gets its src twice because it has been seen to stay blank after the first time.
local function ShowDoll(key, el, unitDefID)
	local pic = dolls[key]
	if not pic then
		pic = {}
		dolls[key] = pic
	end
	local tex = unitDefID and Doll[PICTURES](unitDefID, math.floor(el.offset_width + 0.5), math.floor(el.offset_height + 0.5))
	if pic.src ~= tex then
		pic.src, pic.resend = tex, tex ~= nil
		if tex then el:SetAttribute("src", tex) end
		el.style.visibility = tex and "visible" or "hidden"
	elseif pic.resend then
		pic.resend = false
		el:SetAttribute("src", tex)
	end
end

local function ShowDolls()
	for name, list in pairs({ ["card-pic"] = units, ["queue-pic"] = queue }) do
		local elements = document:QuerySelectorAll("." .. name) -- not a table: no ipairs
		for i = 1, #elements do
			local el = elements[i]
			local slot = (tonumber(el:GetAttribute("slot")) or -1) + 1
			local entry = list[slot]
			if el.offset_width >= 8 then -- 0 while its card is hidden
				ShowDoll(name .. slot, el, type(entry) == "table" and entry.unitDefID or entry)
			end
		end
	end
end

--------------------------------------------------------------------------------
-- Orders
--------------------------------------------------------------------------------

local function Give(cmdID, right)
	-- the Dropzone can't be selected (outpost_dropZone.lua), and the engine drops a widget's
	-- orders to such a unit, so lift that for the order
	Spring.SetUnitNoSelect(dropzoneID, false)
	Spring.GiveOrderToUnit(dropzoneID, cmdID, {}, right and { "right" } or {})
	Spring.SetUnitNoSelect(dropzoneID, true)
	refreshTimer = REFRESH_TIME -- show the result as soon as it is there
end

local function Add(unitDefID)
	ReadState()
	for _, unit in ipairs(units) do
		if unit.unitDefID == unitDefID and not Refusal(unit) then Give(-unitDefID) end
	end
end

local function Remove(unitDefID)
	ReadState()
	if state.playing and dropzoneID and not state.flying and state.order[unitDefID] then Give(-unitDefID, true) end
end

local function ClearOrder()
	ReadState()
	if not state.playing or not dropzoneID or state.flying then return end
	for unitDefID, count in pairs(state.order) do
		for _ = 1, count do Give(-unitDefID, true) end
	end
end

local function Deploy()
	Refresh()
	local desc = FindDesc("submit_order")
	if desc and model.can_deploy then Give(desc.id, state.sent) end
end

local function Upgrade()
	ReadState()
	local _, desc, _, ready = NextUpgrade()
	if ready then Give(desc.id) end
end

--------------------------------------------------------------------------------
-- Call-ins
--------------------------------------------------------------------------------

-- "it_index" of a data-for loop to a Lua index
local function Index(index) return (tonumber(index) or -1) + 1 end

-- clicks don't count while H is held: that moves the panel
local function Click(fn)
	return function(event, index)
		if not MCLUI.IsMoveMode() then fn(index and Index(index), event) end
	end
end

local function Hover(fn)
	return function(_, index)
		hovered = fn(Index(index))
		UpdateInfo()
	end
end

function widget:Initialize()
	MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
	if not MCLUI then
		Spring.Echo("[MCL Dropzone] RmlUi is not available")
		widgetHandler:RemoveWidget(widget)
		return
	end
	if VFS.FileExists("LuaUI/rml/mcl_doll.lua", VFS.ZIP) then
		Doll = VFS.Include("LuaUI/rml/mcl_doll.lua", nil, VFS.ZIP)
	end
	document, model = MCLUI.LoadDocument(RML_FILE, {
		name = MODEL_NAME,
		data = {
			cbills = "0", salvage = "0",
			tons = "0", tons_order = "", tons_max = "", tons_full = false,
			c3 = "0", c3_order = "", c3_max = "", c3_full = false,
			ship_name = "", ship_pic = "", ship_status = "", ship_color = "#ffffffff", ship_fill = 0, hull_color = "#00d800ff",
			upgrade = "", upgrade_pic = "", upgrade_cost = "", upgrade_ready = false,
			types = {}, roles = {}, cards = {}, queue = {},
			limit_name = "", limit_used = "", limit_order = "", limit_max = "", transit = false,
			order_size = "", order_tons = "", order_cost = "",
			deploy = "DEPLOY DROPSHIP", can_deploy = false, sent = false, can_clear = false,
			info = false, info_left = false, info_name = "", info_role = "", info_note = "",
			info_tons = "", info_speed = "", info_armor = "", info_sinks = "", info_loadout = false, info_rows = {}, tint = "#8a8a8aff",

			pick_type = Click(function(i)
				if ORDER_TYPES[i] and TypeOpen(i) and i ~= orderType then
					orderType = i
					document:GetElementById("cards").scroll_top = 0
				end
				Refresh()
			end),
			pick_role = Click(function(i)
				role = i
				document:GetElementById("cards").scroll_top = 0
				Refresh()
			end),
			-- mousedown, for both buttons (RmlUi: 0 left, 1 right); "click" is left only
			press_card = Click(function(i, event)
				local button = tonumber(event.parameters.button)
				if not units[i] then return end
				if button == 0 then Add(units[i].unitDefID) elseif button == 1 then Remove(units[i].unitDefID) end
			end),
			press_queue = Click(function(i, event)
				if queue[i] and tonumber(event.parameters.button) == 1 then Remove(queue[i]) end
			end),
			press_deploy = Click(Deploy),
			press_clear = Click(ClearOrder),
			press_upgrade = Click(Upgrade),
			hover_card = Hover(function(i) return units[i] and units[i].unitDefID end),
			hover_queue = Hover(function(i) return queue[i] end),
			unhover = Hover(function() end),
		},
	})
	if not document then
		widgetHandler:RemoveWidget(widget)
		return
	end
	MCLUI.MakeDraggable(document:GetElementById("panel"), config.positions, "dropship")
	-- the mouse wheel scrolls the order sideways, as in the Unit Deck
	local strip = document:GetElementById("queue")
	strip:AddEventListener("mousescroll", function(event)
		local p = event.parameters
		event:StopPropagation()
		strip.scroll_left = strip.scroll_left + ((p.wheel_delta_y or 0) + (p.wheel_delta_x or 0)) * strip.client_width * 0.25
	end, false)
end

function widget:Update(dt)
	if not document then return end
	MCLUI.Poll()
	refreshTimer = refreshTimer + dt
	if refreshTimer >= REFRESH_TIME then
		refreshTimer = 0
		Refresh()
	end
end

function widget:DrawScreen()
	if document and Doll then ShowDolls() end
end

function widget:PlayerChanged()
	dropzoneDefID = nil -- a spectator may be looking at another faction now
	refreshTimer = REFRESH_TIME
end

function widget:ViewResize()
	if MCLUI then MCLUI.UpdateScale() end
end

function widget:GetConfigData()
	return config
end

function widget:SetConfigData(data)
	if type(data) == "table" and type(data.positions) == "table" then config.positions = data.positions end
end

function widget:Shutdown()
	if MCLUI then MCLUI.CloseDocument(document, model and MODEL_NAME) end
	document, model = nil, nil
	if Doll then Doll.Free() end
end
