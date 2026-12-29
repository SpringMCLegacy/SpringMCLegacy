function widget:GetInfo()
  return {
    name      = "MC:L - Tickets & Resources",
    desc      = "Tickets panel (resources: mcl_gui_dropzone.lua, clock and temperature: mcl_gui_minimap.lua, artillery timer: mcl_gui_orders.lua)",
    author    = "FLOZi",
    date      = "06/04/2011",
    license   = "GNU GPL, v2",
    layer     = -1,
    enabled   = true  --  loaded by default?
  }
end

-- 2026-12: drawn with RmlUi (LuaUI/rml/ticket_counter.rml) instead of
-- gl font:Print. The tickets are a panel in the style of the Dropship panel. H+drag moves it.
-- A side with several players lists them with their factions under its bar.
-- Spectators click a side or a player to watch that player's team.

local RML_FILE   = "LuaUI/rml/ticket_counter.rml"
local MODEL_NAME = "mcl_ticket_counter"
local MCLUI, document, model
local savedPositions = {}

local modOptions
if (Spring.GetModOptions) then
  modOptions = Spring.GetModOptions()
end
local START_TICKETS = tonumber(modOptions.start_tickets) or 100
local GAIA_TEAM_ID = Spring.GetGaiaTeamID()
local GAIA_ALLY_ID = select(6, Spring.GetTeamInfo(GAIA_TEAM_ID))
local MY_TEAM_ID = Spring.GetMyTeamID()
local MY_ALLY_ID = select(6, Spring.GetTeamInfo(MY_TEAM_ID))

local BEACON_ID = UnitDefNames["beacon"].id

local allyBeaconCounts = {}

-- user settings
local clockConfig
local fpsConfig

-- localisations
-- lua
local floor 			= math.floor
local format			= string.format
-- SyncedRead
local GetFPS 			= Spring.GetFPS
local GetGameRulesParam	= Spring.GetGameRulesParam
local GetTeamRulesParam	= Spring.GetTeamRulesParam

local allyTeams = Spring.GetAllyTeamList()
for i = 1, #allyTeams do
	local allyTeam = allyTeams[i]
	allyBeaconCounts[allyTeam] = 0
	if allyTeam == GAIA_ALLY_ID then allyTeams[i] = nil; break end
end
local xMax, yMax = Spring.GetViewGeometry()
local rosters = {} -- allyTeamID = {{team, name, color, human}, ...}, one per player or AI
local factionNames = {} -- short name = full name
for _, side in pairs(VFS.Include("gamedata/sidedata.lua", nil, VFS.ZIP)) do
	factionNames[side.shortName:lower()] = side.name
end
local ticketRows = {} -- one row of the panel per allyTeam
local ticketKey = ""  -- what the rows show, to only write them on a change
local fps = "fps: " .. GetFPS()

-- Who plays on each side. Not read again once the match runs, so players who
-- drop out stay listed.
local function ReadRosters()
	for i = 1, #allyTeams do
		local roster = {}
		for _, teamID in ipairs(Spring.GetTeamList(allyTeams[i])) do
			local r, g, b = Spring.GetTeamColor(teamID)
			local color = format("#%02x%02x%02x", floor(r * 255), floor(g * 255), floor(b * 255))
			local _, _, _, isAI = Spring.GetTeamInfo(teamID)
			local found = false
			for _, playerID in ipairs(Spring.GetPlayerList(teamID)) do
				local name, _, spectator = Spring.GetPlayerInfo(playerID)
				if not spectator and not isAI then
					roster[#roster + 1] = { team = teamID, name = name, color = color, human = true }
					found = true
				end
			end
			if not found then
				local name = isAI and select(2, Spring.GetAIInfo(teamID))
				if not name or name == "" then name = Spring.GetTeamLuaAI(teamID) end
				if not name or name == "" then name = "No player" end
				roster[#roster + 1] = { team = teamID, name = name, color = color }
			end
		end
		rosters[allyTeams[i]] = roster
	end
end

-- Before the start the faction of an enemy may have changed without us being told.
local function FactionName(teamID, spectating)
	local side = GetTeamRulesParam(teamID, "side")
	if not side and (spectating or Spring.AreTeamsAllied(MY_TEAM_ID, teamID)) then
		side = select(5, Spring.GetTeamInfo(teamID))
	end
	side = tostring(side or ""):lower()
	if factionNames[side] then return factionNames[side] end
	for _, name in pairs(factionNames) do
		if name:lower() == side then return name end
	end
	return ""
end

local function UpdateTickets()
	local rows, key = {}, ""
	local spectating = Spring.GetSpectatingState()
	for i = 1, #allyTeams do
		local allyTeam = allyTeams[i]
		local tickets = tonumber(GetGameRulesParam("tickets" .. allyTeam) or START_TICKETS)
		local level = "#ff5a48"
		if tickets > START_TICKETS * 0.75 then
			level = "#01ff01"
		elseif tickets > START_TICKETS * 0.25 then
			level = "#ffff01"
		elseif tickets <= 0 then
			level = "#808080"
		end
		local roster = rosters[allyTeam]
		local first = roster[1] or { name = "", color = "#808080" }
		for _, entry in ipairs(roster) do
			if entry.human then first = entry; break end
		end
		local several = #roster > 1
		local color = first.color
		if not first.human and not spectating then
			color = allyTeam == MY_ALLY_ID and "#99cc00" or "#ac5959"
		end
		local players, watch = {}, nil -- watch: the first team still in the game
		for j, entry in ipairs(roster) do
			local _, _, dead = Spring.GetTeamInfo(entry.team)
			if not watch and not dead then watch = entry.team end
			if several then
				players[j] = {
					team = entry.team,
					name = entry.name,
					color = entry.color,
					faction = FactionName(entry.team, spectating),
					dead = dead and true or false,
					current = spectating and entry.team == MY_TEAM_ID,
				}
				key = key .. entry.name .. players[j].faction .. tostring(dead) .. tostring(players[j].current) .. ","
			end
		end
		rows[i] = {
			name = several and "Team " .. i or (first.human or spectating) and first.name or "Enemy Team",
			color = color,
			team = watch or first.team or -1,
			current = spectating and allyTeam == MY_ALLY_ID,
			players = players,
			beacons = tostring(allyBeaconCounts[allyTeam] or 0),
			tickets = tostring(tickets),
			level = level,
			fill = math.max(0, math.min(100, floor(100 * tickets / START_TICKETS + 0.5))),
		}
		key = key .. rows[i].name .. rows[i].color .. rows[i].team .. tostring(rows[i].current) .. rows[i].beacons .. "/" .. tickets .. ";"
	end
	ticketRows = rows
	return key
end


function BeaconUpdate(allyTeam, new)
	allyBeaconCounts[allyTeam] = new
end

-- Push the current strings into the RmlUi data model; only changed fields
-- are written so RmlUi only re-lays-out what changed.
local lastValues = {}
local function SetField(key, text)
	if lastValues[key] ~= text then
		lastValues[key] = text
		model[key] = MCLUI.ColorCodesToRml(text)
	end
end

local function UpdateDocument()
	if not model then return end
	SetField("fps", fps)
	local spectating = Spring.GetSpectatingState()
	if model.spectating ~= spectating then model.spectating = spectating end
	local key = UpdateTickets()
	if ticketKey ~= key then
		ticketKey = key
		model.tickets = ticketRows
	end
end

function widget:Initialize()
	ReadRosters()
	clockConfig = Spring.GetConfigInt('ShowClock')
	fpsConfig = Spring.GetConfigInt('ShowFPS')
	Spring.SendCommands("resbar 0", "clock 0", "fps 0", "togglelos 1")
	-- beacons already held, when LuaUI is reloaded during a match
	for i = 1, #allyTeams do
		local count = 0
		for _, teamID in ipairs(Spring.GetTeamList(allyTeams[i])) do
			count = count + (tonumber(GetTeamRulesParam(teamID, "beacons") or 0) or 0)
		end
		allyBeaconCounts[allyTeams[i]] = count
	end
	widgetHandler:RegisterGlobal("BEACONUPDATE", BeaconUpdate)

	MCLUI = VFS.Include("LuaUI/rml/mcl_rml.lua", nil, VFS.ZIP)
	if not MCLUI then
		Spring.Echo("[MC:L - Tickets & Resources] RmlUi is not available")
		widgetHandler:RemoveWidget()
		return
	end
	document, model = MCLUI.LoadDocument(RML_FILE, {
		name = MODEL_NAME,
		data = {
			tickets = {},
			fps = "", spectating = false,
			-- a spectator picked a side or a player
			watch = function(_, teamID)
				teamID = tonumber(teamID) or -1
				if teamID < 0 or MCLUI.IsMoveMode() or not Spring.GetSpectatingState() then return end
				Spring.SelectUnitArray({}) -- or gui_spectate_selected_team.lua follows the old selection
				Spring.SendCommands("specteam " .. teamID)
			end,
		},
	})
	if not document then
		widgetHandler:RemoveWidget()
		return
	end
	MCLUI.MakeDraggable(document:GetElementById("tickets_panel"), savedPositions, "tickets_panel")
	UpdateDocument()
end

function widget:Shutdown()
	Spring.SetConfigInt('ShowClock', clockConfig)
	Spring.SetConfigInt('ShowFPS', fpsConfig)
	widgetHandler:DeregisterGlobal("BEACONUPDATE")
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

local sinceUpdate = 0
function widget:Update(dt)
	if MCLUI then MCLUI.Poll() end
	sinceUpdate = sinceUpdate + dt
	if sinceUpdate > 0.5 then -- also before the start and while paused
		sinceUpdate = 0
		if Spring.GetGameFrame() < 1 then ReadRosters() end
		fps = "fps: " .. GetFPS()
		UpdateDocument()
	end
end

function widget:PlayerChanged()
	MY_TEAM_ID = Spring.GetMyTeamID()
	MY_ALLY_ID = select(6, Spring.GetTeamInfo(MY_TEAM_ID))
	UpdateDocument()
end

function widget:ViewResize(viewSizeX, viewSizeY)
	xMax, yMax = viewSizeX, viewSizeY
	if MCLUI then MCLUI.UpdateScale() end
end
