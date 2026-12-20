function widget:GetInfo()
  return {
    name      = "MC:L - Tickets & Resources",
    desc      = "Displays Current Team Tickets and Resources",
    author    = "FLOZi",
    date      = "06/04/2011",
    license   = "GNU GPL, v2",
    layer     = -1,
    enabled   = true  --  loaded by default?
  }
end

-- 2026-12: drawn with RmlUi (LuaUI/rml/ticket_counter.rml) instead of
-- gl font:Print. The text is still built with Spring colour codes below and
-- converted to RML by MCLUI.ColorCodesToRml. Ctrl+drag moves each block.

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

local UPLINK_ID = UnitDefNames["outpost_uplink"].id
local AIRCON_ID = UnitDefNames["outpost_aircon"].id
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
local GetGameSeconds 	= Spring.GetGameSeconds
local GetTeamResources	= Spring.GetTeamResources
local GetTeamRulesParam	= Spring.GetTeamRulesParam

local allyTeams = Spring.GetAllyTeamList()
for i = 1, #allyTeams do
	local allyTeam = allyTeams[i]
	allyBeaconCounts[allyTeam] = 0
	if allyTeam == GAIA_ALLY_ID then allyTeams[i] = nil; break end
end
local xMax, yMax = Spring.GetViewGeometry()
local playerAllyTeams = {} -- allyTeamID = {name1, name2 ...}
local allyTeamColours = {}
local colors = {}
colors.red = "\255\255\101\101"
colors.yellow = "\255\255\255\001"
colors.green = "\255\001\255\001"
colors.white = "\255\255\255\255"
colors.black = "\255\001\001\001"
colors.grey = "\255\160\160\160"
colors.slategray = "\255\198\226\255"
colors.teamGreen = "\255\153\204\000"
colors.teamRed = "\255\172\089\089"

local allyTicketTexts = {}
local ticketWidth = 0
local cBillsText = "C-Bills: " .. colors.grey .. 0
local salvageText = "Salvage: " .. colors.slategray .. 0
local tonnageText= "Tonnage: " .. colors.yellow .. 0
local c3Text = "C3 Limit:" .. colors.white .. 0
local aeroC3Text = ""
local gameTime = "Time: 0:00:00"
local dropTime = "Dropship: 00:00"
local artyTime = ""
local haveArty = 0
local haveAirCon = 0
local fps = "fps: " .. colors.white .. GetFPS()
local tempAmbient = ""
local tempWater = ""
local MAX_TEMP = 150

local function FramesToMinutesAndSeconds(frames)
	local gameSecs = floor(frames / 30)
	local minutes = format("%02d",  floor(gameSecs / 60))
	local seconds = format("%02d", gameSecs % 60)
	return minutes, seconds
end

local function TicketText()
	for i = 1, #allyTeams do
		local allyTeam = allyTeams[i]
		local tickets = GetGameRulesParam("tickets" .. allyTeam) or START_TICKETS
		local playerName = playerAllyTeams[allyTeam] and playerAllyTeams[allyTeam][1] or "EnemyTeam"
		ticketWidth = math.max(ticketWidth, playerName:len() + 64)
		if tickets > START_TICKETS * 0.75 then
			tickets = colors.green .. tickets
		elseif tickets > START_TICKETS * 0.25 then
			tickets = colors.yellow .. tickets
		elseif tickets == 0 then
			tickets = colors.black .. tickets
		else
			tickets = colors.red .. tickets
		end
		local textCol = allyTeamColours[allyTeam] or allyTeam == MY_ALLY_ID and colors.teamGreen or colors.teamRed
		local ticketText = textCol .. playerName .. " [".. (allyBeaconCounts[allyTeam] or 0) .. "]" ..colors.white .. ": "  .. tickets
		allyTicketTexts[allyTeam] = ticketText
	end
end


function BeaconUpdate(allyTeam, new)
	allyBeaconCounts[allyTeam] = new
end

local function FloatTo128(num)
	return string.char(string.format("%03d",math.max(num * 255, 1)))
end

local function RGBtoString(r, g, b)
	local rgb = {r, g, b}
	return '\255' .. FloatTo128(rgb[1]) .. FloatTo128(rgb[2]) .. FloatTo128(rgb[3])
end

local function GetTempColour(temp)
	local g = temp > 0 and (MAX_TEMP-temp)/MAX_TEMP or 0.01
	local temp = math.max(temp+50, 0) -- ensure +ve
	local r = temp/MAX_TEMP
	local b = (MAX_TEMP - temp)/MAX_TEMP
	return RGBtoString(r, g, b)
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
	SetField("cbills", cBillsText)
	SetField("salvage", salvageText)
	SetField("tonnage", tonnageText)
	SetField("c3", c3Text)
	SetField("aero_c3", aeroC3Text)
	SetField("drop_time", dropTime)
	SetField("arty_time", artyTime)
	local arty = (haveArty or 0) > 0
	if model.have_arty ~= arty then model.have_arty = arty end
	SetField("temp_ambient", tempAmbient)
	SetField("temp_water", tempWater)
	SetField("game_time", gameTime)
	SetField("fps", fps)

	-- ticket lines, in allyTeam order like the old y = 18 * (allyTeam + 4)
	local order = {}
	for allyTeam in pairs(allyTicketTexts) do order[#order + 1] = allyTeam end
	table.sort(order)
	local key = ""
	local lines = {}
	for i = 1, #order do
		local text = allyTicketTexts[order[i]]
		key = key .. text .. "\n"
		lines[i] = MCLUI.ColorCodesToRml(text)
	end
	if lastValues.tickets ~= key then
		lastValues.tickets = key
		model.tickets = lines
	end
end

function widget:GameStart()--Preload()
	local ambTemp = GetGameRulesParam("MAP_TEMP_AMBIENT") or 20
	local watTemp = GetGameRulesParam("MAP_TEMP_WATER") or 10
	tempAmbient = "Ambient: " .. GetTempColour(ambTemp) .. ambTemp .. colors.white .. " \'C"
	tempWater = "Water: " .. GetTempColour(watTemp) .. watTemp .. colors.white .. " \'C"
	UpdateDocument()
end

function widget:Initialize()
	local playerList = Spring.GetPlayerList()
	for i, playerID in ipairs(playerList) do
		local name, active, spectator, teamID, allyTeamID = Spring.GetPlayerInfo(playerID)
		if not spectator then
			if not playerAllyTeams[allyTeamID] then
				playerAllyTeams[allyTeamID] = {}
			end
			table.insert(playerAllyTeams[allyTeamID], name)
			if not allyTeamColours[allyTeamID] then
				allyTeamColours[allyTeamID] = RGBtoString(Spring.GetTeamColor(playerID))
			end
		end
	end
	clockConfig = Spring.GetConfigInt('ShowClock')
	fpsConfig = Spring.GetConfigInt('ShowFPS')
	Spring.SendCommands("resbar 0", "clock 0", "fps 0", "togglelos 1")
	TicketText()
	haveArty = Spring.GetTeamUnitsCounts(MY_TEAM_ID)[UPLINK_ID] or 0
	haveAirCon = Spring.GetTeamUnitsCounts(MY_TEAM_ID)[AIRCON_ID] or 0
	for _, unitID in pairs(Spring.GetAllUnits()) do
		widget:UnitCreated(unitID, Spring.GetUnitDefID(unitID), Spring.GetUnitTeam(unitID))
	end
	if Spring.GetGameFrame() > 0 then
		widget:GameStart()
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
			cbills = "", salvage = "", tonnage = "", c3 = "", aero_c3 = "",
			drop_time = "", arty_time = "", have_arty = false,
			tickets = {},
			temp_ambient = "", temp_water = "", game_time = "", fps = "",
		},
	})
	if not document then
		widgetHandler:RemoveWidget()
		return
	end
	for _, id in ipairs({"res", "tonnage", "timers", "tickets"}) do
		MCLUI.MakeDraggable(document:GetElementById(id), savedPositions, id)
	end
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

function widget:Update()
	if MCLUI then MCLUI.Poll() end
end

function widget:PlayerChanged()
	MY_TEAM_ID = Spring.GetMyTeamID()
	MY_ALLY_ID = select(6, Spring.GetTeamInfo(MY_TEAM_ID))
	haveArty = Spring.GetTeamUnitsCounts(MY_TEAM_ID)[UPLINK_ID] or 0 
	haveAirCon = Spring.GetTeamUnitsCounts(MY_TEAM_ID)[AIRCON_ID] or 0 
end

function widget:UnitCreated(unitID, unitDefID, teamID)
	if teamID == MY_TEAM_ID then
		if unitDefID == UPLINK_ID then
			haveArty = haveArty + 1
		elseif unitDefID == AIRCON_ID then
			haveAirCon = haveAirCon + 1
		end
	end
end


function widget:UnitDestroyed(unitID, unitDefID, teamID)
	if teamID == MY_TEAM_ID then
		if unitDefID == UPLINK_ID then
			haveArty = haveArty - 1
		elseif unitDefID == AIRCON_ID then
			haveAirCon = haveAirCon - 1
		end
	end
end

function widget:GameFrame(n)
	if n % 30 == 0 then
		local gameSecs = GetGameSeconds()
		local hours = format("%d",  floor(gameSecs / 3600))
		local minutes = format("%02d",  floor(gameSecs / 60))
		local seconds = format("%02d", gameSecs % 60)
		gameTime = "Time: " .. colors.white .. hours .. colors.white .. ":" .. colors.white .. minutes .. colors.white .. ":" .. colors.white .. seconds
		local coolDownFrame = tonumber(GetTeamRulesParam(MY_TEAM_ID, "DROPSHIP_COOLDOWN") or 0)
		local countColour
		if coolDownFrame >= 0 then
			local frames = math.max(coolDownFrame - n, 0)
			countColour = frames == 0 and colors.green or colors.red		
			minutes, seconds = FramesToMinutesAndSeconds(frames)
		else -- dropship is currently ingame
			countColour = colors.red
			minutes, seconds = "00", "00"
		end
		dropTime = "Dropship: " .. countColour .. minutes .. colors.white .. ":" .. countColour ..seconds		
		if haveArty > 0 then
			frames = math.max(tonumber(GetTeamRulesParam(MY_TEAM_ID, "UPLINK_ARTILLERY") or 0) - n, 0)
			countColour = frames == 0 and colors.green or colors.red
			minutes, seconds = FramesToMinutesAndSeconds(frames)
			artyTime = "Artillery: " .. countColour .. minutes .. colors.white .. ":" .. countColour .. seconds
		else
			artyTime = ""
		end
		fps = "fps: " .. colors.white .. GetFPS()
		local cBills = tonumber(GetTeamRulesParam(MY_TEAM_ID, "cbills") or 0) --floor(GetTeamResources(MY_TEAM_ID, "metal"))
		cBillsText = "C-Bills: " .. colors.grey .. cBills
		local salvage = tonumber(GetTeamRulesParam(MY_TEAM_ID, "salvage") or 0)
		salvageText = "Salvage: " .. colors.slategray .. salvage
		local tonnage = tonumber(GetTeamRulesParam(MY_TEAM_ID, "tonnage") or 0)
		local maxTonnage = tonumber(GetTeamRulesParam(MY_TEAM_ID, "max_tonnage") or 10000)
		maxTonnage = floor(maxTonnage) 
		tonnage = floor(maxTonnage - (tonnage))
		tonnageText = "Tonnage: " .. colors.yellow .. tonnage .. colors.white .. " / " .. colors.yellow .. maxTonnage
		
		local maxC3 = (GetTeamRulesParam(MY_TEAM_ID, "LANCES") or 1) * 4
		local c3 = maxC3 - (GetTeamRulesParam(MY_TEAM_ID, "TEAM_SLOTS_REMAINING") or 4)
		c3Text = "C3 Limit: " .. colors.white .. c3 .. colors.white .. " / " .. colors.white .. maxC3
		
		if haveAirCon > 0 then
			local maxAeroC3 = 6 -- For now this is fixed
			local aeroC3 = maxAeroC3 - (GetTeamRulesParam(MY_TEAM_ID, "TEAM_AERO_SLOTS_REMAINING") or 6)
			c3Text = c3Text .. " : " .. colors.white .. aeroC3 .. colors.white .. " / " .. colors.white .. maxAeroC3
		end
		TicketText()
		UpdateDocument()
	end
end

function widget:ViewResize(viewSizeX, viewSizeY)
	xMax, yMax = viewSizeX, viewSizeY
	if MCLUI then MCLUI.UpdateScale() end
end
