function gadget:GetInfo()
	return {
		name		= "SmartBot",
		desc		= "Spam",
		author		= "FLOZi (C. Lawrence)",
		date		= "19/07/14",
		license 	= "GNU GPL v2",
		layer		= 10,
		enabled	= true,	--	loaded by default?
	}
end



if gadgetHandler:IsSyncedCode() then
--	SYNCED

local modOptions = Spring.GetModOptions()
local difficulty = tonumber(modOptions and modOptions.ai_difficulty or "2")
if difficulty > 3 then difficulty = 3 end -- 1 Regular, 2 Banker (c-bill cheats), 3 Veteran (Banker + tighter lances)
local VETERAN = difficulty >= 3

local sideMechs = {} -- sideMechs[sideShortName] = {mechDefID1, mechDefID2, ...}
local sideJumpers = {} -- sideJumpers[sideShortName] = {jumperDefID1, jumperDefID2, ...}
local sideAssaults = {} -- sideAssaults[sideShortName] = {assaultDefID1, assaultDefID2, ...}

local EMPTY_TABLE = {}
local AI_TEAMS = {}
local BEACON_ID = UnitDefNames["beacon"].id
local DROPZONE_IDS = GG.DROPZONE_IDS

local AI_OUTPOST_OPTIONS = {
	"OUTPOST_C3ARRAY",
	"OUTPOST_GARRISON",
	"OUTPOST_UPLINK",
	"OUTPOST_AIRCON",
	"OUTPOST_EWAR",
	"OUTPOST_SENSOR",
	"OUTPOST_MECHBAY",
	--"OUTPOST_SALVAGEYARD",
	"OUTPOST_ARTILLERY",
	"OUTPOST_LAUNCHER",
	"OUTPOST_TURRETCONTROL",
}
if UnitDefNames["outpost_vehiclepad"] then -- only in a game without Militia
	table.insert(AI_OUTPOST_OPTIONS, "OUTPOST_VEHICLEPAD")
end

local AI_OUTPOST_DEFS = {}
for i, name in pairs(AI_OUTPOST_OPTIONS) do
	AI_OUTPOST_DEFS[name] = UnitDefNames[name:lower()].id
end

--local DelayCall = GG.Delay.DelayCall
local CMD_JUMP = GG.CustomCommands.GetCmdID("CMD_JUMP")

-- PERK_JUMP_EFFICIENCY was removed from perk_defs; Parkour (shorter jump start delay) suits RunAndJump best
local PERK_JUMP = GG.CustomCommands.GetCmdID("PERK_PARKOUR")

local desired = {"CMD_SEND_ORDER", "CMD_DROPZONE", -- mech purchasing
				"CMD_DROPZONE_2", "CMD_DROPZONE_3", -- dropship upgrading
				"CMD_JUMP", "CMD_MASC", -- mech behaviour
				"CMD_OUTPOST_C3ARRAY", "CMD_OUTPOST_MECHBAY", 
				"CMD_OUTPOST_VEHICLEPAD", "CMD_OUTPOST_EWAR", "CMD_OUTPOST_SENSOR", "CMD_OUTPOST_GARRISON", "CMD_OUTPOST_ARTILLERY", --"CMD_OUTPOST_SALVAGEYARD", 
				"CMD_OUTPOST_UPLINK", "CMD_OUTPOST_AIRCON", "CMD_OUTPOST_LAUNCHER", "CMD_OUTPOST_TURRETCONTROL", 
				 }
local AI_CMDS = {}
for _, cmd in pairs(desired) do
	local cmdID, cost = GG.CustomCommands.GetCmdID(cmd)
	AI_CMDS[cmd] = {["id"] = cmdID, ["cost"] = cost}
end

local dropZoneIDs = {}
local orderSizes = {}

local flagSpots = {} --VFS.Include("maps/flagConfig/" .. Game.mapName .. "_profile.lua")

local teamOutpostCounts = {} -- teamOutpostCounts[teamID] = {c3_id = 1, uplink_id = 1} etc
local teamOutpostIDs = {} -- teamOutpostIDs[teamID] = {unitDefID1 = {unit1 = true, ...}, ...}

local teamDropshipOutposts = {} -- teamDropshipOutposts[teamID] = 1
local teamBeacons = {} -- teamBeacons[teamID] = {beaconID1, beaconID2, ...}
local beaconOutpostCounts = {} -- beaconOutpostCounts[beaconID] = 3
local beaconIDs = {}

local teamMechCounts = {} -- teamMechCounts[myTeamID] = number
local teamTargets = {} -- teamTargets[teamID] = {unitID = true, ...}

local function CostSort(unitDefID1, unitDefID2)
	return UnitDefs[unitDefID1].metalCost < UnitDefs[unitDefID2].metalCost
end

local function SimpleReverseSearch(sideTable, mCost, tCost)
	for i = #sideTable, 1, -1 do
		local unitDefID = sideTable[i]
		local foundMCost = UnitDefs[unitDefID].metalCost
		local foundTCost = UnitDefs[unitDefID].energyCost
		--Spring.Echo("I have " .. mCost .. "cbills and " .. tCost .. "tonnage.", UnitDefs[unitDefID].name .. " costs ", foundMCost, foundTCost)
		if foundMCost <= mCost and foundTCost <= tCost then return unitDefID end
	end
	return false -- no affordable mech!
end

local function TeamResourceChange(team, resource, change)
	
end
GG.AI = {}
GG.AI.TeamResourceChange = TeamResourceChange

local teamMechsNeedingBays = {} -- teamMechsNeedingBays[unitID] = true, cleared when the mech leaves a mechbay or dies
local TAC = {} -- tactical tuning values (a table to stay under Lua's 200-local limit)

local function MechNeedsBay(unitID, teamID, longRangeWeapon)
	-- scripts/Mech.lua calls this for every team; only AI mechs should be steered or have their range cut
	if not AI_TEAMS[teamID] then return end
	-- lance mechs: the lance layer decides (CheckRetreats) whether lost ammo or a limb is worth leaving the fight for
	if TAC.IsLanceMech and TAC.IsLanceMech(unitID) then return end
	--Spring.Echo("Mech", unitID, "from team", teamID, "needs a mechbay")
	if longRangeWeapon then
		--Spring.Echo("Oh noes, I am out of ammos, setting maxrange to half")
		Spring.SetUnitMaxRange(unitID, longRangeWeapon / 2)
	end
	if teamMechsNeedingBays[unitID] then return end -- on its way already, UnitIdleCheck keeps it going
	teamMechsNeedingBays[unitID] = true
	TAC.SendHome(unitID, teamID)
end

local function OutpostVisible(unitID, unitDefID, unitTeam, allyTeam)
	for _, teamID in pairs(Spring.GetTeamList(allyTeam)) do
		if AI_TEAMS[teamID] and teamID ~= unitTeam then
			--Spring.Echo("Spotted an enemy", UnitDefs[unitDefID].name, "for team", teamID)
			teamTargets[teamID][unitID] = UnitDefs[unitDefID].name -- TODO: instead make this a priority queue based on unitDefID?
		end
	end
end

function gadget:Initialize()
	gadgetHandler:RegisterGlobal('MechNeedsBay', MechNeedsBay)
	gadgetHandler:RegisterGlobal('OutpostVisible', OutpostVisible)
end

function gadget:GamePreload()
	-- Initialise unit limit for all AI teams.
	local name = gadget:GetInfo().name
	for _,t in ipairs(Spring.GetTeamList()) do
		teamOutpostIDs[t] = {}
		for _, name in pairs(AI_OUTPOST_OPTIONS) do
			teamOutpostIDs[t][name] = {}
		end
		teamOutpostCounts[t] = {}
		for name, id in pairs(AI_OUTPOST_DEFS) do
			teamOutpostCounts[t][id] = 0
		end
		--Spring.Echo("PARP", t, name, Spring.GetTeamLuaAI(t), select(4, Spring.GetTeamInfo(t)))
		if Spring.GetTeamLuaAI(t) ==  name then
			AI_TEAMS[t] = true
		end
		teamBeacons[t] = {}
		teamMechCounts[t] = 0
		teamTargets[t] = {}
	end
	GG.AI_TEAMS = AI_TEAMS
	-- modoption ai_untextured off: only order mechs whose texture is made. Checks the texture the model itself names, as
	-- some chassis share one (Hunchback IIC uses the Hunchback's) and some untextured mechs do have a wreck model.
	-- This can't move to unitdefs_post.lua: VFS.LoadFile there cuts binary files off at the first zero byte.
	local allowUntextured = tostring(modOptions and modOptions.ai_untextured)
	local texturedOnly = allowUntextured == "0" or allowUntextured == "false"
	local S3O_TEX1_OFFSET = 44 -- where the s3o header keeps the file offset of the first texture's name
	local modelTextured = {} -- modelTextured[modelpath] = true/false
	local untexturedMechs = {} -- untexturedMechs[sideShortName] = {mechDefID1, ...} left out of sideMechs
	local function HasTexture(modelPath)
		if modelTextured[modelPath] == nil then
			local texture
			local data = VFS.LoadFile(modelPath, VFS.ZIP)
			if data and #data >= S3O_TEX1_OFFSET + 4 then
				local b1, b2, b3, b4 = data:byte(S3O_TEX1_OFFSET + 1, S3O_TEX1_OFFSET + 4)
				local offset = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
				texture = offset > 0 and data:match("^%Z+", offset + 1)
			end
			modelTextured[modelPath] = texture and VFS.FileExists("unittextures/" .. texture, VFS.ZIP) or false
		end
		return modelTextured[modelPath]
	end
	for unitDefID, unitDef in pairs(UnitDefs) do
		local side = unitDef.name:sub(1,2)
		-- identify all jump mechs by faction
		if unitDef.customParams.jumpjets then
			if not sideJumpers[side] then sideJumpers[side] = {} end
			table.insert(sideJumpers[side], unitDefID)
			--Spring.Echo("Adding jumper mech", unitDef.name, "to", side)
		end
		if unitDef.customParams.baseclass == "mech" and texturedOnly and not HasTexture(unitDef.modelpath) then
			if not untexturedMechs[side] then untexturedMechs[side] = {} end
			table.insert(untexturedMechs[side], unitDefID)
		elseif unitDef.customParams.baseclass == "mech" then
			if not sideMechs[side] then sideMechs[side] = {} end
			table.insert(sideMechs[side], unitDefID)
			-- identify all assault mechs by faction
			if GG.GetWeight(tonumber(unitDef.customParams.tonnage) or 0) == "assault"  then
				if not sideAssaults[side] then sideAssaults[side] = {} end
				table.insert(sideAssaults[side], unitDefID)
				--Spring.Echo("Adding assault mech", unitDef.name, "to", side)
			end
		end
	end
	for side, mechTable in pairs(untexturedMechs) do
		if not sideMechs[side] then -- better untextured mechs than none at all
			Spring.Echo("SmartBot: no textured mechs found for " .. side .. ", using untextured ones")
			sideMechs[side] = mechTable
		end
	end
	for side, mechTable in pairs(sideMechs) do
		table.sort(mechTable, CostSort)
		--Spring.Echo("Cheapest mech for " .. side .. " is " .. mechTable[1] .. " at " .. UnitDefs[mechTable[1]].metalCost)
	end
end

local pendingOutpostPoints = {} -- pendingOutpostPoints[outpostPointID] = true while an AI order for that point is queued

local function FreeOutpostPoint(beaconID)
	for _, outpostPointID in ipairs(GG.beaconOutpostPointIDs[beaconID] or EMPTY_TABLE) do
		if not GG.outpostIDs[outpostPointID] and not pendingOutpostPoints[outpostPointID] then
			return outpostPointID
		end
	end
end

local function OrderOutpost(beaconID, outpostPointID, teamID, cmdID)
	pendingOutpostPoints[outpostPointID] = nil
	-- the point may have been captured or outposted since the order was queued
	if not Spring.ValidUnitID(outpostPointID) or Spring.GetUnitTeam(outpostPointID) ~= teamID or GG.outpostIDs[outpostPointID] then
		return
	end
	Spring.GiveOrderToUnit(outpostPointID, cmdID, EMPTY_TABLE, EMPTY_TABLE)
	-- game_outposts books the point (outpostIDs[point] = true) only when it accepts the order
	if GG.outpostIDs[outpostPointID] then
		beaconOutpostCounts[beaconID] = (beaconOutpostCounts[beaconID] or 0) + 1
	end
end

--------------------------------------------------------------------------------
-- LANCE COMBAT LAYER
-- Groups AI mechs into lances of up to 4 that attack beacons not held by our
-- allyteam and fall back to defend our own beacons when enemies show up.
-- On top of that: retreat and repair, focus fire, counter-buying, beacon
-- ranking, flanking, strikes timed with pushes, a roaming scout, saving for
-- waves, personalities, momentum and tunable human-like sloppiness.
-- Values marked GUESS are first-pass tuning numbers and want play-testing.
--------------------------------------------------------------------------------

local LANCE_SIZE = 4
local LANCE_TICK = 2 * 30 -- re-evaluate every lance every 2s
-- Aidan 2026-12-19: no standing about at the dropship. Mechs dropped together leave together
-- after a few seconds; a lone mech joins the nearest short lance (MergeLoneMech).
local LANCE_FORM_WAIT = 4 * 30 -- was 30s (40s Veteran)
local LANCE_FORM_WAIT_SOLO = 4 * 30 -- was 60s
-- Lances get one long Fight order straight to the objective (no stop-and-wait steps).
local LANCE_REORDER = 30 * 30 -- GUESS: refresh a lance's order every 30s in case someone got stuck
local LANCE_GATHER_RADIUS = 250 -- GUESS: "close enough" to a regroup point
local SLOW_SPEED = 40 -- mechs slower than this (customparams speed, kph) are not bought and never join a lance; only Urbanmechs (30) today
local LANCE_SUPPORT_OFFSET = 150 -- GUESS: fire support trails the lance centre by this much
local LANCE_HOLD_TIME = 10 * 30 -- GUESS: hold a newly taken beacon for 10s before moving on
local DEFAULT_CAP_RADIUS = 460 -- fallback when a beacon has no BEACON_CAP_RADIUS rules param (game_flagManager CAP_RADIUS)
TAC.AWARE_RADIUS = 1000 -- GUESS: how far a lance looks when sizing up a fight
TAC.RESPOND_RADIUS = 1800 -- GUESS: shoot back at a visible attacker up to this far away
TAC.UNDER_FIRE_TIME = 8 * 30 -- a lance counts as "in a fight" for 8s after taking damage
TAC.ASSIST_RADIUS = 1500 -- GUESS: idle/moving lances this close to a fight go and help
TAC.FALLBACK_TIME = 20 * 30 -- GUESS: how long an outgunned lance disengages before trying again
TAC.FLANK_ENGAGE = 250 -- GUESS: fast mechs swing this far round a focus target's side
TAC.STUCK_CHECK_TIME = 45 * 30 -- GUESS: no progress toward a beacon for 45s means we can't get there
TAC.STUCK_MIN_PROGRESS = 200 -- elmos of progress that count as "getting closer"
TAC.UNREACHABLE_TIME = 180 * 30 -- GUESS: skip an unreachable beacon for 3 minutes
local CMD_UNIT_SET_TARGET = GG.CustomCommands.GetCmdID("CMD_UNIT_SET_TARGET")
local CMD_UNIT_CANCEL_TARGET = GG.CustomCommands.GetCmdID("CMD_UNIT_CANCEL_TARGET")
local teamUnreachable = {} -- teamUnreachable[teamID][beaconID] = frame until which it's skipped
local function MarkUnreachable(teamID, beaconID)
	teamUnreachable[teamID] = teamUnreachable[teamID] or {}
	teamUnreachable[teamID][beaconID] = Spring.GetGameFrame() + TAC.UNREACHABLE_TIME
end
local function IsUnreachable(teamID, beaconID)
	local t = teamUnreachable[teamID]
	return t and t[beaconID] and t[beaconID] > Spring.GetGameFrame()
end

local THREAT_RADIUS_MULT = 2 -- enemies within this many cap radii of our beacon count as a threat

local FOCUS_RADIUS = 700 -- GUESS: lance picks a shared target among visible enemies this close to its centre
local FLANK_DISTANCE = 500 -- GUESS: a second lance on the same beacon swings this far to the side
local FLANK_COMMIT = 700 -- GUESS: within this distance of the beacon the flanking lance goes straight in
local PUSH_STRIKE_RANGE = 2000 -- GUESS: uplink strikes favour a beacon once an attacking lance is this close to it (they take 16 s to land)
local RETREAT_REJOIN_HP = 0.8 -- GUESS: retreating mechs rejoin at 80% health
local RETREAT_MAX_TIME = 75 * 30 -- GUESS: or after 75s, healed or not
local SCOUT_MIN_ARMY = 5 -- GUESS: only spare a roaming scout once the team has this many mechs
local SCOUT_STANDOFF = 450 -- GUESS: scout stops this far short of an enemy beacon
local SCOUT_RETREAT_HP = 0.5 -- GUESS: scout comes home below 50% health
local WAVE_MAX_WAIT = 150 * 30 -- GUESS: never save for a wave longer than 150s
local MOMENTUM_DECAY = 0.97 -- per lance tick (2s), so a swing fades over about a minute
local MOMENTUM_KILL, MOMENTUM_LOSS, MOMENTUM_BEACON = 0.08, 0.08, 0.2 -- GUESS
local REGROUP_TIME = 30 * 30 -- GUESS: how long a regroup lasts after a run of losses

-- Human-like sloppiness, 0 (none) to 1: scatter on strike placement and the odd
-- poor target or purchase. Default per difficulty, scaled by modoption ai_sloppiness (percent).
local SLOPPINESS_BY_DIFFICULTY = {0.6, 0.4, 0} -- GUESS: Regular, Banker, Veteran (off)
local SLOPPINESS = SLOPPINESS_BY_DIFFICULTY[difficulty] or 0.4
do
	local pct = tonumber(modOptions and modOptions.ai_sloppiness)
	if pct then SLOPPINESS = math.max(0, math.min(1, SLOPPINESS * pct / 100)) end
end
local STRIKE_SCATTER = 300 -- GUESS: elmos of strike scatter at sloppiness 1
local POOR_TARGET_CHANCE = 0.15 -- GUESS: at sloppiness 1, chance a lance picks a random beacon / random focus target
local POOR_BUY_CHANCE = 0.2 -- GUESS: at sloppiness 1, chance a purchase ignores the role mix

local function Sloppy(chance)
	return SLOPPINESS > 0 and math.random() < chance * SLOPPINESS
end

local function ScatterPoint(x, z)
	if SLOPPINESS <= 0 then return x, z end
	local r = STRIKE_SCATTER * SLOPPINESS * math.random()
	local a = math.random() * 2 * math.pi
	x = math.max(16, math.min(Game.mapSizeX - 16, x + r * math.cos(a)))
	z = math.max(16, math.min(Game.mapSizeZ - 16, z + r * math.sin(a)))
	return x, z
end

-- role groups, read from the mech's description (e.g. "Medium Missile Boat")
local ROLE_FRONT, ROLE_SUPPORT, ROLE_FAST = 1, 2, 3
local ROLE_MIX = { -- GUESS: default target share of the army for each role group
	[ROLE_FRONT] = 0.5,
	[ROLE_SUPPORT] = 0.3,
	[ROLE_FAST] = 0.2,
}

-- Personalities, one picked at random per AI team. All GUESS values.
--  defendShare: most of the deployed lances that may be pulled back to defend
--  retreatHP: health fraction at which a mech pulls out to repair
--  waveSave: multiplier on the money saved up before an order goes out
--  formWait: multiplier on how long a partial lance waits at the dropzone
--  avoid: how much visible enemy strength at a beacon puts it off
--  neutralBonus: how much it prefers grabbing neutral beacons
--  pile: whether lances converge on one target
--  regroupAt: momentum below which lances fall back and regroup
local PERSONALITIES = {
	aggressive = {defendShare = 0.25, retreatHP = 0.2, waveSave = 0.6, formWait = 0.5, avoid = 0.3, neutralBonus = 0, pile = true, regroupAt = -0.7,
		mix = {0.6, 0.2, 0.2}},
	turtle = {defendShare = 0.75, retreatHP = 0.45, waveSave = 1.4, formWait = 1.5, avoid = 1.5, neutralBonus = 200, pile = false, regroupAt = -0.25,
		mix = {0.4, 0.45, 0.15}},
	raider = {defendShare = 0.34, retreatHP = 0.4, waveSave = 0.8, formWait = 0.75, avoid = 2.0, neutralBonus = 600, pile = false, regroupAt = -0.4,
		mix = {0.35, 0.2, 0.45}},
	balanced = {defendShare = 0.5, retreatHP = 0.35, waveSave = 1.0, formWait = 1.0, avoid = 1.0, neutralBonus = 200, pile = false, regroupAt = -0.45,
		mix = {ROLE_MIX[1], ROLE_MIX[2], ROLE_MIX[3]}},
}
local PERSONALITY_NAMES = {"aggressive", "turtle", "raider", "balanced"}
-- enemy:own strength ratio at which a lance disengages (GUESS)
PERSONALITIES.aggressive.outgunned = 2.2
PERSONALITIES.turtle.outgunned = 1.4
PERSONALITIES.raider.outgunned = 1.1
PERSONALITIES.balanced.outgunned = 1.6
local teamPersona = {} -- teamPersona[teamID] = personality table

local function GetPersona(teamID)
	local persona = teamPersona[teamID]
	if not persona then
		local name = PERSONALITY_NAMES[math.random(1, #PERSONALITY_NAMES)]
		persona = PERSONALITIES[name]
		teamPersona[teamID] = persona
		--Spring.Echo("SmartBot team " .. teamID .. " personality: " .. name)
	end
	return persona
end

-- Momentum: rises with kills and captures, falls with losses, fades over time
local teamMomentum = {} -- teamMomentum[teamID] = -1..1
local teamRegroupUntil = {} -- teamRegroupUntil[teamID] = frame
local function MomentumChange(teamID, delta)
	if not AI_TEAMS[teamID] then return end
	teamMomentum[teamID] = math.max(-1, math.min(1, (teamMomentum[teamID] or 0) + delta))
end

local mechRoles = {} -- mechRoles[unitDefID] = ROLE_*
local function GetMechRole(unitDefID)
	local role = mechRoles[unitDefID]
	if role then return role end
	local desc = (UnitDefs[unitDefID].tooltip or ""):lower()
	if desc:find("missile boat") or desc:find("sniper") or desc:find("artillery") or desc:find("support") then
		role = ROLE_SUPPORT
	elseif desc:find("scout") or desc:find("skirmish") then
		role = ROLE_FAST
	else -- brawler, vanguard, striker and anything unlabelled
		role = ROLE_FRONT
	end
	mechRoles[unitDefID] = role
	return role
end

local teamRoleCounts = {} -- teamRoleCounts[teamID][role] = alive mechs of that role

local function RoleCountChange(teamID, unitDefID, delta)
	if not AI_TEAMS[teamID] then return end
	local counts = teamRoleCounts[teamID]
	if not counts then
		counts = {0, 0, 0}
		teamRoleCounts[teamID] = counts
	end
	local role = GetMechRole(unitDefID)
	counts[role] = math.max(0, counts[role] + delta)
end

-- Counter-buying: what each allyteam has seen the enemy field
local enemySeen = {} -- enemySeen[allyTeam][unitID] = role

local function NoteEnemySeen(unitID, unitTeam, allyTeam, unitDefID)
	local ud = UnitDefs[unitDefID]
	if not ud or ud.customParams.baseclass ~= "mech" then return end
	enemySeen[allyTeam] = enemySeen[allyTeam] or {}
	enemySeen[allyTeam][unitID] = GetMechRole(unitDefID)
end

-- target mix = personality mix, nudged against what the enemy fields
local function GetRoleMix(teamID)
	local mix = GetPersona(teamID).mix
	local seen = enemySeen[select(6, Spring.GetTeamInfo(teamID))]
	local e = {0, 0, 0}
	local total = 0
	if seen then
		for _, role in pairs(seen) do
			e[role] = e[role] + 1
			total = total + 1
		end
	end
	if total < 3 then return mix end -- not enough intel yet
	e[1], e[2], e[3] = e[1] / total, e[2] / total, e[3] / total
	-- GUESS: heavy enemy front line -> more fire support to out-range it;
	-- lots of enemy fire support -> more fast mechs to dive it;
	-- lots of enemy fast mechs -> more front line to soak and brawl them
	local out = {
		mix[1] + 0.3 * (e[3] - 0.2),
		mix[2] + 0.3 * (e[1] - 0.5),
		mix[3] + 0.3 * (e[2] - 0.3),
	}
	local sum = 0
	for i = 1, 3 do
		out[i] = math.max(0.05, out[i])
		sum = sum + out[i]
	end
	for i = 1, 3 do out[i] = out[i] / sum end
	return out
end

-- Pick a mech for the role furthest below its target share. pending holds the
-- roles already added to the current order so one batch is balanced too.
local function PickMechByRole(teamID, side, cBills, tonnage, pending, noJump)
	local mechs = sideMechs[side]
	if not mechs or #mechs == 0 then return false end
	local counts = teamRoleCounts[teamID] or {0, 0, 0}
	local mix = GetRoleMix(teamID)
	local total = 0
	local have = {}
	for role = 1, 3 do
		have[role] = (counts[role] or 0) + (pending[role] or 0)
		total = total + have[role]
	end
	-- order roles by deficit (biggest shortfall first)
	local roleOrder = {ROLE_FRONT, ROLE_SUPPORT, ROLE_FAST}
	if Sloppy(POOR_BUY_CHANCE) then
		-- poor trade: ignore the mix this time
		for i = #roleOrder, 2, -1 do
			local j = math.random(1, i)
			roleOrder[i], roleOrder[j] = roleOrder[j], roleOrder[i]
		end
	else
		table.sort(roleOrder, function(a, b)
			return (mix[a] * (total + 1) - have[a]) > (mix[b] * (total + 1) - have[b])
		end)
	end
	-- same random budget idea as before, so spending pace is similar, but floored at the cheapest mech we'd
	-- actually buy (the cheapest overall is a too-slow Urbanmech, so low rolls used to buy nothing at all)
	local cheapest = math.huge
	for _, unitDefID in ipairs(mechs) do
		local ud = UnitDefs[unitDefID]
		if (tonumber(ud.customParams.speed) or 999) >= SLOW_SPEED then cheapest = math.min(cheapest, ud.metalCost) end
	end
	if cheapest > cBills then return false end -- it would only be refused
	local budget = math.max(cheapest, cBills * math.random(5, 95) / 100)
	local wantJump = not noJump and TAC.WantJumpers(teamID) -- cliff beacons about: jumpjet mechs only, if we can
	for pass = 1, 2 do
		for _, role in ipairs(roleOrder) do
			local affordable = {}
			for i = #mechs, 1, -1 do -- mechs are sorted cheapest first
				local unitDefID = mechs[i]
				local ud = UnitDefs[unitDefID]
				if GetMechRole(unitDefID) == role and ud.metalCost <= budget and ud.energyCost <= tonnage
					and (tonumber(ud.customParams.speed) or 999) >= SLOW_SPEED and (not wantJump or ud.customParams.jumpjets) then
					table.insert(affordable, unitDefID)
					if #affordable == 3 then break end -- GUESS: choose among the 3 dearest affordable
				end
			end
			if #affordable > 0 then
				local unitDefID = affordable[math.random(1, #affordable)]
				pending[role] = (pending[role] or 0) + 1
				return unitDefID
			end
		end
		if budget >= cBills then break end
		budget = cBills -- the random roll was too low for anything: try again with everything we have
	end
	if wantJump then return PickMechByRole(teamID, side, cBills, tonnage, pending, true) end -- no jumper affordable
	return false
end

-- Saving for waves: hold purchases until a lance worth of mechs can go out together
local sideMedianCost = {}
local teamLastOrderFrame = {}
local function ShouldBuyNow(teamID, side)
	local frame = Spring.GetGameFrame()
	local slots = GG.TeamSlotsRemaining(teamID) or 0
	if slots <= 0 then return true end
	if TAC.MechsAwaitShip(teamID) then -- only the dropship can repair them, and it only comes with an order
		teamLastOrderFrame[teamID] = frame
		return true
	end
	if (teamMechCounts[teamID] or 0) < 2 then -- emergency: nearly nothing on the field
		teamLastOrderFrame[teamID] = frame
		return true
	end
	if frame - (teamLastOrderFrame[teamID] or 0) > WAVE_MAX_WAIT then
		teamLastOrderFrame[teamID] = frame
		return true
	end
	local mechs = sideMechs[side]
	if not sideMedianCost[side] then
		sideMedianCost[side] = UnitDefs[mechs[math.ceil(#mechs / 2)]].metalCost
	end
	local momentum = teamMomentum[teamID] or 0
	-- pressing (high momentum) spends sooner, regrouping (low) saves a little longer
	local need = math.min(slots, LANCE_SIZE) * sideMedianCost[side] * GetPersona(teamID).waveSave * (1 - 0.3 * momentum)
	if difficulty > 1 then need = need * 0.5 end -- Banker/Veteran get 1500 per mech ordered on top
	if GG.GetTeamResource(teamID, "cbills") >= need then
		teamLastOrderFrame[teamID] = frame
		return true
	end
	return false
end

local teamLances = {} -- teamLances[teamID] = {lance, ...}
local unitLance = {} -- unitLance[unitID] = lance
local teamFormingLance = {} -- teamFormingLance[teamID] = lance still gathering at the dropzone
local retreating = {} -- retreating[unitID] = frame the retreat started
local beaconGuards = {} -- beaconGuards[unitID] = true for slow mechs parked on a beacon
local teamScout = {} -- teamScout[teamID] = unitID of the roaming scout

local function NewLance(teamID)
	local lance = {
		teamID = teamID,
		members = {}, -- members[unitID] = unitDefID
		count = 0,
		state = "forming", -- forming, attack, defend, hold, regroup
		formedFrame = Spring.GetGameFrame(),
	}
	return lance
end

local function LanceRemoveUnit(unitID)
	local lance = unitLance[unitID]
	if not lance then return end
	unitLance[unitID] = nil
	if lance.members[unitID] then
		lance.members[unitID] = nil
		lance.count = lance.count - 1
	end
end

local function LanceAddUnit(unitID, unitDefID, teamID)
	LanceRemoveUnit(unitID)
	local lance = teamFormingLance[teamID]
	if not lance then
		lance = NewLance(teamID)
		teamFormingLance[teamID] = lance
		teamLances[teamID] = teamLances[teamID] or {}
		table.insert(teamLances[teamID], lance)
	end
	lance.members[unitID] = unitDefID
	lance.count = lance.count + 1
	unitLance[unitID] = lance
	if lance.count == 1 then
		lance.formedFrame = Spring.GetGameFrame()
	end
	if lance.count >= LANCE_SIZE then
		teamFormingLance[teamID] = nil
		lance.state = "attack"
		lance.target = nil
	end
end

local function HealthFrac(unitID)
	local hp, maxHP = Spring.GetUnitHealth(unitID)
	if not hp or not maxHP or maxHP <= 0 then return 1 end
	return hp / maxHP
end

-- members that can take orders right now (alive, not retreating, not heading to/inside a mech bay)
local function LanceActiveMembers(lance)
	local active = {}
	for unitID, unitDefID in pairs(lance.members) do
		if Spring.ValidUnitID(unitID) and not Spring.GetUnitIsDead(unitID) then
			-- skip mechs on their way to a mech bay (only if the team still has one) or inside one
			if not retreating[unitID] and not Spring.GetUnitTransporter(unitID) then
				active[unitID] = unitDefID
			end
		else
			lance.members[unitID] = nil
			lance.count = lance.count - 1
			unitLance[unitID] = nil
			retreating[unitID] = nil
		end
	end
	return active
end

local function LanceCentre(active)
	local sx, sz, n = 0, 0, 0
	for unitID in pairs(active) do
		local x, _, z = Spring.GetUnitPosition(unitID)
		if x then
			sx, sz, n = sx + x, sz + z, n + 1
		end
	end
	if n == 0 then return nil end
	return sx / n, sz / n, n
end

local function BeaconCapRadius(beaconID)
	return Spring.GetUnitRulesParam(beaconID, "BEACON_CAP_RADIUS") or DEFAULT_CAP_RADIUS
end

local function Dist2D(x1, z1, x2, z2)
	return math.sqrt((x1 - x2)^2 + (z1 - z2)^2)
end

-- visible, hostile, ground-moving units in a circle (no beacons, no aircraft)
local function VisibleEnemiesNear(teamID, myAlly, x, z, radius)
	local list = {}
	for _, unitID in ipairs(Spring.GetUnitsInCylinder(x, z, radius)) do
		local unitTeam = Spring.GetUnitTeam(unitID)
		if unitTeam and not Spring.AreTeamsAllied(unitTeam, teamID) and Spring.IsUnitInLos(unitID, myAlly) then
			local unitDefID = Spring.GetUnitDefID(unitID)
			local ud = unitDefID and UnitDefs[unitDefID]
			if ud and unitDefID ~= BEACON_ID and ud.canMove and not ud.canFly and not Spring.GetUnitIsDead(unitID) then
				list[#list + 1] = unitID
			end
		end
	end
	return list
end

-- number of outposts built on a beacon (more outposts = more valuable target)
local function BeaconOutposts(beaconID)
	local points = GG.beaconOutpostPointIDs and GG.beaconOutpostPointIDs[beaconID]
	local n = 0
	if points and GG.outpostIDs then
		for _, pointID in pairs(points) do
			if GG.outpostIDs[pointID] then n = n + 1 end
		end
	end
	return n
end

-- beacons still on the map, split into ours (allied) and targets (neutral or enemy)
local function GetBeaconsFor(teamID)
	local ours, targets = {}, {}
	local myAlly = select(6, Spring.GetTeamInfo(teamID))
	local gaiaTeam = Spring.GetGaiaTeamID()
	for beaconID in pairs(beaconIDs) do
		if Spring.ValidUnitID(beaconID) and not Spring.GetUnitIsDead(beaconID) then
			local beaconTeam = Spring.GetUnitTeam(beaconID)
			local x, _, z = Spring.GetUnitPosition(beaconID)
			local entry = {id = beaconID, x = x, z = z, team = beaconTeam, neutral = (beaconTeam == gaiaTeam)}
			if Spring.GetUnitAllyTeam(beaconID) == myAlly then
				table.insert(ours, entry)
			else
				table.insert(targets, entry)
			end
		else
			beaconIDs[beaconID] = nil
		end
	end
	return ours, targets, myAlly
end

-- our beacons with visible enemy units nearby, biggest threat first
local function GetThreatenedBeacons(teamID, ours, myAlly)
	local threatened = {}
	for _, beacon in ipairs(ours) do
		local radius = BeaconCapRadius(beacon.id) * THREAT_RADIUS_MULT
		local threat = #VisibleEnemiesNear(teamID, myAlly, beacon.x, beacon.z, radius)
		if threat > 0 then
			beacon.threat = threat
			table.insert(threatened, beacon)
		end
	end
	table.sort(threatened, function(a, b) return a.threat > b.threat end)
	return threatened
end

-- Beacon ranking: distance, visible enemy strength, outposts (income/value), enemy dropzone
local function PickAttackTarget(lance, cx, cz, targets, lances, myAlly)
	local reachable = {}
	for _, beacon in ipairs(targets) do
		-- skip beacons some member can neither walk into nor jump onto (cliff beacons get jump squads)
		if not IsUnreachable(lance.teamID, beacon.id) and TAC.LanceCanTake(lance, beacon) then reachable[#reachable + 1] = beacon end
	end
	targets = reachable
	if #targets == 0 then return nil end
	local ctr = lance.counter
	if ctr and Spring.GetGameFrame() >= ctr.untilFrame then lance.counter, ctr = nil, nil end
	if not ctr and Sloppy(POOR_TARGET_CHANCE) then -- poor trade: a random beacon
		return targets[math.random(1, #targets)]
	end
	local teamID = lance.teamID
	local persona = GetPersona(teamID)
	local pile = VETERAN or persona.pile
	local best, bestScore
	for _, beacon in ipairs(targets) do
		local others = 0
		for _, other in ipairs(lances) do
			if other ~= lance and other.target == beacon.id then
				others = others + 1
			end
		end
		local score = Dist2D(cx, cz, beacon.x, beacon.z)
		local strength = #VisibleEnemiesNear(teamID, myAlly, beacon.x, beacon.z, BeaconCapRadius(beacon.id) * THREAT_RADIUS_MULT)
		if ctr then
			-- counter-attack: the enemy beacon nearest the one we just held, and don't shy away from defenders
			score = 0.3 * score + 0.7 * Dist2D(ctr.x, ctr.z, beacon.x, beacon.z)
			strength = strength * 0.4
		end
		score = score + 350 * strength * persona.avoid -- GUESS
		score = score - 250 * BeaconOutposts(beacon.id) -- GUESS: outposted beacons are worth more
		if beacon.team and GG.dropZoneBeaconIDs and GG.dropZoneBeaconIDs[beacon.team] == beacon.id then
			score = score - 600 -- GUESS: hitting their dropzone beacon hurts them most
		end
		if beacon.neutral then
			score = score - persona.neutralBonus
		end
		if lance.jumpSquad and TAC.IsCliff(teamID, beacon) then
			score = score - 1500 -- GUESS: jump squads go for what the others can't reach
		end
		if pile then
			score = score - 2000 * others -- GUESS: converge on one target
		elseif beacon.neutral then
			score = score + 1500 * others -- GUESS: spread out over neutral beacons
		else
			score = score - 500 * others -- GUESS: pile onto enemy beacons someone is already hitting
		end
		if not bestScore or score < bestScore then
			best, bestScore = beacon, score
		end
	end
	return best
end

local function ClampMap(x, z)
	return math.max(16, math.min(Game.mapSizeX - 16, x)), math.max(16, math.min(Game.mapSizeZ - 16, z))
end

-- One long Fight order per mech straight to the destination. A flanking lance gets
-- a Fight to its flank point with the objective queued behind it. Mechs travel at
-- their own speed; nobody waits for the slowest.
local function OrderLanceTo(lance, active, cx, cz, tx, tz, beaconID)
	local dist = Dist2D(cx, cz, tx, tz)
	local dx, dz = 0, 0
	if dist > 0 then
		dx, dz = (tx - cx) / dist, (tz - cz) / dist
	end
	local fx, fz
	if lance.flank and lance.flank ~= 0 and dist > FLANK_COMMIT then
		fx, fz = ClampMap(tx - dz * FLANK_DISTANCE * lance.flank - dx * 200, tz + dx * FLANK_DISTANCE * lance.flank - dz * 200)
	end
	lance.waypoint = {x = tx, z = tz}
	lance.waypointFrame = Spring.GetGameFrame()
	for unitID, unitDefID in pairs(active) do
	  -- jumpers whose destination needs (or is quicker by) a jump get a jump route instead
	  if not TAC.InCombat(unitID) and not TAC.MoveVia(unitID, unitDefID, lance.teamID, tx, tz, CMD.FIGHT,
			beaconID and BeaconCapRadius(beaconID) * TAC.WALK_REACH_MULT or 200) then
		Spring.GiveOrderToUnit(unitID, CMD_UNIT_CANCEL_TARGET, EMPTY_TABLE, EMPTY_TABLE) -- drop any old priority target
		local back = GetMechRole(unitDefID) == ROLE_SUPPORT and LANCE_SUPPORT_OFFSET or 0
		-- small per-unit spread so the lance doesn't stack on one point
		local ox, oz = math.random(-60, 60), math.random(-60, 60)
		local px, pz = ClampMap(tx - dx * back + ox, tz - dz * back + oz)
		if fx then
			local qx, qz = ClampMap(fx + ox, fz + oz)
			Spring.GiveOrderToUnit(unitID, CMD.FIGHT, {qx, Spring.GetGroundHeight(qx, qz), qz}, EMPTY_TABLE)
			Spring.GiveOrderToUnit(unitID, CMD.FIGHT, {px, Spring.GetGroundHeight(px, pz), pz}, {"shift"})
		else
			Spring.GiveOrderToUnit(unitID, CMD.FIGHT, {px, Spring.GetGroundHeight(px, pz), pz}, EMPTY_TABLE)
			local short = TAC.pathShort[unitID]
			if beaconID and not (short and short[1] == beaconID and Spring.GetGameFrame() - short[6] < TAC.CLIFF_STUCK_TIME) then
				TAC.pathCheck[unitID] = {lance.teamID, beaconID, tx, tz, Spring.GetGameFrame()} -- read its real path in a moment
			end
		end
	  end
	end
	lance.focus = nil -- the FIGHT order replaced any focus attack
end

-- true when the lance needs a (fresh) order: never ordered, a member went idle,
-- or the periodic refresh is due
local function LanceWaypointReached(lance, active)
	if not lance.waypoint then return true end
	return Spring.GetGameFrame() - (lance.waypointFrame or 0) > LANCE_REORDER
end

-- Focus fire and tactical awareness helpers
local function ToBool(v)
	return v == true or v == "true" or v == "1" or v == 1
end

-- visible hostile units that can fight: anything mobile on the ground plus armed structures
local function VisibleHostilesNear(teamID, myAlly, x, z, radius)
	local list = {}
	for _, unitID in ipairs(Spring.GetUnitsInCylinder(x, z, radius)) do
		local unitTeam = Spring.GetUnitTeam(unitID)
		if unitTeam and not Spring.AreTeamsAllied(unitTeam, teamID) and Spring.IsUnitInLos(unitID, myAlly) and not Spring.GetUnitIsDead(unitID) then
			local unitDefID = Spring.GetUnitDefID(unitID)
			local ud = unitDefID and UnitDefs[unitDefID]
			if ud and unitDefID ~= BEACON_ID and not ud.canFly and (ud.canMove or (ud.weapons and #ud.weapons > 0)) then
				list[#list + 1] = unitID
			end
		end
	end
	return list
end

local function UnitPower(unitID)
	local hp = Spring.GetUnitHealth(unitID) or 0
	local ud = UnitDefs[Spring.GetUnitDefID(unitID) or -1]
	return hp * (0.5 + math.min(2, ((ud and ud.metalCost) or 0) / 20000)) -- GUESS: health weighted by c-bill value
end

-- our lance's strength vs. what it can see around it
local function LanceStrengths(lance, active, cx, cz, myAlly)
	local mine = 0
	for unitID in pairs(active) do mine = mine + UnitPower(unitID) end
	local theirs = 0
	local hostiles = VisibleHostilesNear(lance.teamID, myAlly, cx, cz, TAC.AWARE_RADIUS)
	for _, unitID in ipairs(hostiles) do theirs = theirs + UnitPower(unitID) end
	return mine, theirs, #hostiles
end

-- units that stop a beacon being captured: anything of the holder's allyteam inside
-- the capture radius that the flag manager doesn't ignore (outposts, mechs...)
local function CapBlockers(beaconID, bx, bz, myAlly)
	local list = {}
	local beaconAlly = Spring.GetUnitAllyTeam(beaconID)
	if not beaconAlly or beaconAlly == myAlly then return list end
	for _, unitID in ipairs(Spring.GetUnitsInCylinder(bx, bz, BeaconCapRadius(beaconID))) do
		if unitID ~= beaconID and Spring.GetUnitAllyTeam(unitID) == beaconAlly and not Spring.GetUnitIsDead(unitID)
			and not Spring.GetUnitTransporter(unitID) and (Spring.IsUnitInLos(unitID, myAlly) or Spring.IsUnitInRadar(unitID, myAlly)) then
			local unitDefID = Spring.GetUnitDefID(unitID)
			local ud = unitDefID and UnitDefs[unitDefID]
			if ud and unitDefID ~= BEACON_ID and not ud.canFly and not ToBool(ud.customParams.ignoreatbeacon) then
				list[#list + 1] = unitID
			end
		end
	end
	return list
end

-- PER-MECH COMBAT LOOP
-- Every 0.5s, every lance mech with an enemy near it picks its own target and its own
-- position. It keeps the target as a priority target (the game's set-target), so it keeps
-- shooting while it moves. Rules:
--  * it only stands still when it is at its optimal range, cool, and nobody is hitting it
--  * the moment it takes fire it moves: side-steps and circles at its fighting range
--  * when it runs hot it withdraws out of the target's reach, cools, then comes back
--  * optimal range is where the bulk (70%) of the DPS from weapons with ammo left reaches
--  * it closes in if it loses line of sight on its target
--  * role sets the style: skirmish (scouts/skirmishers: hit, break contact, re-attack from a
--    new angle), brawl (brawlers/vanguards/strikers: chase down what they can kill),
--    support (missile boats/snipers: hold range, back off when rushed)
TAC.THREAT_DPS = 300 -- GUESS: damage per second of an average mech
TAC.THREAT_WEIGHT = 0.3 -- GUESS: target score bonus for a unit as dangerous as an average mech
TAC.THREAT_REACH = 1.1 -- units that can't shoot are ignored while one that can is within this many times weapon range
TAC.HARMLESS_MULT = 10000 -- weapons that pick their own target rate units that can't shoot this much worse
TAC.ATTACKER_BONUS = 0.3 -- GUESS: target score bonus for the unit that hit this mech last
TAC.REACH_WEIGHT = 0.5 -- GUESS: target score bonus for a target all our guns reach
TAC.TARGET_HOLD = 3 * 30 -- GUESS: a new target is kept this long unless another is far better...
TAC.HOLD_BONUS = 0.6 -- GUESS: ...by this much
TAC.FOCUS_BONUS = 0.9 -- GUESS: target score bonus for the target the lance shoots together
TAC.MICRO_TICK = 15 -- frames between updates (0.5s)
TAC.IDEAL_DPS_SHARE = 0.7 -- GUESS: optimal range = longest range at which 70% of the mech's DPS still reaches
TAC.IDEAL_RANGE_MARGIN = 0.85 -- sit a bit inside that range
TAC.RANGE_SLACK = 60 -- "at range" tolerance
TAC.MOVE_REFRESH = 45 -- re-issue the move at least every 1.5s while moving
TAC.AMMO_EMPTY = 5 -- % ammo below which a weapon is treated as dry
TAC.AMMO_LOW = 15 -- GUESS: below this, a weapon is dry if Mech.lua also says a burst can't be fired
TAC.PRIMARY_SHARE = 0.35 -- GUESS: a weapon with this share of the mech's DPS is its main gun
TAC.CRIPPLED_SHARE = 0.5 -- GUESS: leave the fight when less than half the firepower can still fire
TAC.BAY_RETRY = 10 * 30 -- re-route a retreating mech to a (now free) mech bay every 10s
TAC.BAY_WAIT = 250 -- GUESS: wait this far from a busy mech bay
TAC.KITE_MARGIN = 150 -- GUESS: how far outside the target's reach to stand when keeping away
TAC.UNDER_FIRE_UNIT = 5 * 30 -- a mech counts as under fire for 5s after a hit
TAC.STRAFE_STEP = 0.3 -- GUESS: radians per update a mech circles its target while under fire
TAC.STRAFE_FLIP = {45, 105} -- GUESS: frames between changes of strafe direction (random in range)
TAC.ENGAGE_MULT = 1.6 -- look for targets within this many times the mech's max range
TAC.CHARGE_NOISE = 200 -- GUESS: how precisely a lance guesses where unseen fire comes from
TAC.COOL_AT = {brawl = 90, support = 80, skirmish = 75} -- GUESS: % heat at which each style withdraws to cool
TAC.COOL_DONE = 35 -- GUESS: % heat at which it re-engages
TAC.SKIRMISH_ATTACK = {120, 180} -- GUESS: frames a skirmisher stays in for a firing pass
TAC.SKIRMISH_BREAK = {90, 135} -- GUESS: frames it breaks contact before the next pass
TAC.SKIRMISH_HURT = 0.06 -- GUESS: health lost during one pass that ends it early
TAC.BRAWL_CLOSE = 0.6 -- brawlers fight at this fraction of their optimal range
TAC.BRAWL_CHASE = 0.45 -- ...and close to this when the target is pulling away
TAC.SUPPORT_RUSHED = 0.65 -- support backs off when an enemy is inside this fraction of its optimal range
-- movement legs: a mech commits to one point on the ring around its target and walks it out
TAC.LEG_MIN = 170 -- GUESS: a manoeuvring leg is at least this long (short hops left mechs turning on the spot)
TAC.LEG_DONE = 50 -- leg finished when this close to its end point
TAC.LEG_TIME = {75, 120} -- GUESS: frames before a new leg is picked anyway (2.5-4s)
TAC.LEG_SWING = {0.5, 1.0} -- GUESS: radians a leg swings around the target while manoeuvring
TAC.LEG_FLIP_CHANCE = 0.35 -- GUESS: chance each new leg reverses the circling direction
TAC.LEG_TARGET_SHIFT = 150 -- re-plan if the target has moved this far since the leg began
TAC.JAM_PENALTY = 1.5 -- GUESS: target score penalty (x share of DPS that is jammable) for an ECM-covered target
TAC.JAM_MEMORY = 2 * 30 -- Mech.lua's MISSILE_TARGET_JAMMED counts as current for 2s
TAC.STEALTH_PENALTY = 0.4 -- GUESS: target score penalty for a mech with its Stealth Armour on
TAC.STEALTH_JAM_SHARE = 0.35 -- GUESS: a mech with more of its firepower in lock-on missiles keeps its radar on
TAC.STEALTH_TIME = 10 * 30 -- GUESS: leave the Stealth Armour switch alone for 10s after using it
TAC.COUNTER_TIME = 60 * 30 -- GUESS: after a successful defence, counter-attack for 60s
TAC.COUNTER_MOMENTUM = 0.5 -- GUESS: extra aggression while counter-attacking
TAC.CLEAR_RADIUS_MULT = 2.5 -- GUESS: within this many capture radii of its target beacon, a lance hunts what blocks the capture
TAC.BLOCKER_BONUS = {brawl = 0.8, support = 1.0, skirmish = 0.5} -- GUESS: target score bonus for a capture blocker, by style

local mechWeaponInfo = {} -- mechWeaponInfo[unitDefID] = {weapons = {...}, maxRange = n}
local function GetWeaponInfo(unitDefID)
	local info = mechWeaponInfo[unitDefID or -1]
	if info then return info end
	info = {weapons = {}, maxRange = 0, totalDps = 0}
	local ud = unitDefID and UnitDefs[unitDefID]
	for idx, w in ipairs((ud and ud.weapons) or EMPTY_TABLE) do
		local wd = WeaponDefs[w.weaponDef]
		if wd and (wd.range or 0) > 50 and not ((wd.interceptor or 0) ~= 0) then
			local dmg = (wd.damages and (wd.damages[0] or wd.damages.default)) or 0
			local dps = dmg * (wd.salvoSize or 1) * (wd.projectiles or 1) / math.max(0.1, wd.reload or 1)
			local cp = wd.customParams or EMPTY_TABLE
			local jam = cp.jammable
			jam = jam == true or jam == "true" or jam == "1" or jam == 1
			local entry = {idx = idx, range = wd.range, dps = math.max(dps, 1), ammo = cp.ammotype, minRange = tonumber(cp.minrange), jam = jam}
			info.weapons[#info.weapons + 1] = entry
			info.maxRange = math.max(info.maxRange, wd.range)
			info.totalDps = info.totalDps + entry.dps
			if not info.primary or entry.dps > info.primary.dps then info.primary = entry end
		end
	end
	-- only a weapon carrying a big share of the firepower counts as "the main gun"
	if info.primary and info.primary.dps < info.totalDps * TAC.PRIMARY_SHARE then info.primary = nil end
	if unitDefID then mechWeaponInfo[unitDefID] = info end
	return info
end

-- can this weapon fire? Mech.lua marks weapon_N "destroyed" when its limb is shot off
TAC.WeaponUp = function(unitID, w)
	if not unitID then return true end
	local state = Spring.GetUnitRulesParam(unitID, "weapon_" .. w.idx)
	if state == "destroyed" or state == "disabled" then return false end
	if w.ammo then
		local pct = Spring.GetUnitRulesParam(unitID, "ammo_" .. w.ammo) or 100
		if pct <= TAC.AMMO_EMPTY then return false end
		-- outofammo is set when any weapon can't fire a full burst; trust it for nearly empty bins
		if pct <= TAC.AMMO_LOW and Spring.GetUnitRulesParam(unitID, "outofammo") == 1 then return false end
	end
	return true
end

-- crippled: main gun gone (lost arm, empty bin) or most firepower gone. Returns crippled, usable share
TAC.Crippled = function(unitID, unitDefID)
	local info = GetWeaponInfo(unitDefID)
	if info.totalDps <= 0 then return false, 1 end
	local up = 0
	for _, w in ipairs(info.weapons) do
		if TAC.WeaponUp(unitID, w) then up = up + w.dps end
	end
	local share = up / info.totalDps
	if share < TAC.CRIPPLED_SHARE then return true, share end
	if info.primary and not TAC.WeaponUp(unitID, info.primary) then return true, share end
	return false, share
end

-- does ECM or Stealth Armour send our lock-on missiles astray against this target? As game_weapons.lua sees it
TAC.TargetJammed = function(unitID, target)
	return GG.IsLockJammed and GG.IsLockJammed(unitID, target) or false
end

-- share of this mech's working firepower that ECM can send astray
TAC.JamShare = function(unitID, unitDefID)
	local info = GetWeaponInfo(unitDefID)
	local up, jam = 0, 0
	for _, w in ipairs(info.weapons) do
		if TAC.WeaponUp(unitID, w) then
			up = up + w.dps
			if w.jam then jam = jam + w.dps end
		end
	end
	if up <= 0 then return 0 end
	return jam / up
end

-- optimal and max range from the weapons that can still fire (nil if nothing can fire)
-- jammed: leave out the missiles that need a lock, for a target under ECM or while our own radar is off
local function IdealRange(info, unitID, jammed)
	local list, total = {}, 0
	for _, w in ipairs(info.weapons) do
		if TAC.WeaponUp(unitID, w) and not (jammed and w.jam) then
			list[#list + 1] = w
			total = total + w.dps
		end
	end
	if total <= 0 then return nil end
	table.sort(list, function(a, b) return a.range > b.range end)
	local acc, minR = 0, 0
	for _, w in ipairs(list) do
		acc = acc + w.dps
		if w.minRange then minR = math.max(minR, w.minRange) end
		if acc >= total * TAC.IDEAL_DPS_SHARE then
			return math.max(w.range * TAC.IDEAL_RANGE_MARGIN, minR * 1.2), list[1].range
		end
	end
	return list[#list].range * TAC.IDEAL_RANGE_MARGIN, list[1].range
end

local micro = {} -- micro[unitID] = per-mech combat state
TAC.MicroState = function(unitID)
	local st = micro[unitID]
	if not st then
		st = {angle = 0, strafe = (unitID % 2 == 0) and 1 or -1, flipAt = 0, phase = "attack", phaseUntil = 0}
		micro[unitID] = st
	end
	return st
end

TAC.Style = function(unitDefID)
	local role = GetMechRole(unitDefID)
	if role == ROLE_FAST then return "skirmish" end
	if role == ROLE_SUPPORT then return "support" end
	return "brawl"
end

TAC.SetFire = function(unitID, st, hold)
	if hold and not st.holdFire then
		st.holdFire = true
		Spring.GiveOrderToUnit(unitID, CMD.FIRE_STATE, {0}, EMPTY_TABLE)
	elseif not hold and st.holdFire then
		st.holdFire = false
		Spring.GiveOrderToUnit(unitID, CMD.FIRE_STATE, {2}, EMPTY_TABLE)
	end
end

-- enemies our side can see OR has on radar: mechs fire at radar contacts, so the combat loop must handle them too
-- (otherwise the engine's Fight order parks the mech and it trades shots standing still)
TAC.HostilesNear = function(teamID, myAlly, x, z, radius)
	local list = {}
	for _, unitID in ipairs(Spring.GetUnitsInCylinder(x, z, radius)) do
		local unitTeam = Spring.GetUnitTeam(unitID)
		if unitTeam and not Spring.AreTeamsAllied(unitTeam, teamID) and not Spring.GetUnitIsDead(unitID)
			and (Spring.IsUnitInLos(unitID, myAlly) or Spring.IsUnitInRadar(unitID, myAlly)) then
			local unitDefID = Spring.GetUnitDefID(unitID)
			local ud = unitDefID and UnitDefs[unitDefID]
			if ud and unitDefID ~= BEACON_ID and not ud.canFly and not GG.dropShipCache[unitDefID] and (ud.canMove or (ud.weapons and #ud.weapons > 0)) then
				list[#list + 1] = unitID
			end
		end
	end
	return list
end

-- How dangerous a kind of unit is: 0 for one that can't shoot (Excavators, Salvagers, most outposts),
-- else 0.3 to 1 by its firepower. An average mech is 1.
TAC.threat = {}
TAC.Threat = function(unitDefID)
	local threat = TAC.threat[unitDefID or -1]
	if threat then return threat end
	local dps = 0
	local ud = UnitDefs[unitDefID or -1]
	for _, w in ipairs((ud and ud.weapons) or EMPTY_TABLE) do
		local wd = WeaponDefs[w.weaponDef]
		local dmg = wd and wd.damages and wd.damages[0] or 0
		if dmg > 1 and wd.range > 50 and (wd.interceptor or 0) == 0 and wd.customParams.weaponclass ~= "sight" then
			dps = dps + dmg * (wd.salvoSize or 1) * (wd.projectiles or 1) / math.max(0.1, wd.reload or 1)
		end
	end
	-- dropships are armed, but tough, and soon gone: not worth a fight
	threat = dps > 0 and not GG.dropShipCache[unitDefID] and math.max(0.3, math.min(1, dps / TAC.THREAT_DPS)) or 0
	if unitDefID then TAC.threat[unitDefID] = threat end
	return threat
end

-- for unit_setTarget.lua: weapons of our mechs that pick for themselves leave harmless units for last too,
-- and never turn to one in the middle of a fight (nil)
GG.SmartBotTargetMult = function(unitID, target, setTarget)
	if not AI_TEAMS[Spring.GetUnitTeam(unitID)] then return 1 end
	if TAC.Threat(Spring.GetUnitDefID(target)) > 0 then return 1 end
	if tonumber(setTarget) and TAC.Threat(Spring.GetUnitDefID(setTarget)) > 0 then return nil end
	return TAC.HARMLESS_MULT
end

-- only the dangerous ones, or if there are none, all but the dropships
TAC.Threats = function(units)
	local list, rest = {}, {}
	for _, unitID in ipairs(units) do
		local unitDefID = Spring.GetUnitDefID(unitID)
		if TAC.Threat(unitDefID) > 0 then
			list[#list + 1] = unitID
		elseif not GG.dropShipCache[unitDefID] then
			rest[#rest + 1] = unitID
		end
	end
	return #list > 0 and list or rest
end

-- pick this mech's own target: lance focus if it's reachable, else what suits its style
TAC.PickTarget = function(unitID, unitDefID, lance, myAlly, ux, uz, ideal, myMax, style, st, frame)
	local candidates = TAC.HostilesNear(lance.teamID, myAlly, ux, uz, math.max(myMax * TAC.ENGAGE_MULT, 700))
	local jamShare = TAC.JamShare(unitID, unitDefID)
	local recentJam = st.target and frame and frame - (Spring.GetUnitRulesParam(unitID, "MISSILE_TARGET_JAMMED") or -99999) < TAC.JAM_MEMORY
	local focus = lance.focus
	if focus and Spring.ValidUnitID(focus) and not Spring.GetUnitIsDead(focus)
		and (Spring.IsUnitInLos(focus, myAlly) or Spring.IsUnitInRadar(focus, myAlly)) then
		local found = false
		for _, c in ipairs(candidates) do if c == focus then found = true end end
		if not found then candidates[#candidates + 1] = focus end -- e.g. an outpost blocking a capture
	end
	-- near the beacon we're taking: everything that stops the capture is a target, outposts included
	local blockers = lance.blockers
	if blockers then
		local have = {}
		for _, c in ipairs(candidates) do have[c] = true end
		for c in pairs(blockers) do
			if not have[c] and Spring.ValidUnitID(c) and not Spring.GetUnitIsDead(c) then candidates[#candidates + 1] = c end
		end
	end
	-- a fight comes first: while something dangerous is in reach of us or we are in reach of it, nothing else counts
	local dangerous = {}
	for _, c in ipairs(candidates) do
		local cDef = Spring.GetUnitDefID(c)
		if TAC.Threat(cDef) > 0 then
			local cx, _, cz = Spring.GetUnitPosition(c)
			if cx and Dist2D(ux, uz, cx, cz) < math.max(myMax, GetWeaponInfo(cDef).maxRange) * TAC.THREAT_REACH then
				dangerous[#dangerous + 1] = c
			end
		end
	end
	if #dangerous > 0 then candidates = dangerous end
	local weapons = GetWeaponInfo(unitDefID).weapons
	local myPower = UnitPower(unitID)
	local best, bestScore
	for _, c in ipairs(candidates) do
		local cx, _, cz = Spring.GetUnitPosition(c)
		if cx then
			local d = Dist2D(ux, uz, cx, cz)
			local cDef = Spring.GetUnitDefID(c)
			local score = d / math.max(myMax, 1)
			if c == focus then score = score - TAC.FOCUS_BONUS end
			if c == st.target then -- don't flip targets every tick
				score = score - ((frame or 0) - (st.targetFrame or -99999) < TAC.TARGET_HOLD and TAC.HOLD_BONUS or 0.3)
			end
			score = score - TAC.THREAT_WEIGHT * TAC.Threat(cDef)
			if c == st.hitBy and (frame or 0) - (st.hitFrame or -99999) < TAC.UNDER_FIRE_UNIT then score = score - TAC.ATTACKER_BONUS end
			local total, reach = 0, 0 -- share of our firepower that gets there from here
			for _, w in ipairs(weapons) do
				if TAC.WeaponUp(unitID, w) then
					total = total + w.dps
					if d <= w.range and d >= (w.minRange or 0) then reach = reach + w.dps end
				end
			end
			if total > 0 then score = score - TAC.REACH_WEIGHT * reach / total end
			if blockers and blockers[c] then score = score - TAC.BLOCKER_BONUS[style] * blockers[c] end
			local jammed = jamShare > 0 and (TAC.TargetJammed(unitID, c) or (recentJam and c == st.target))
			if jammed then score = score + TAC.JAM_PENALTY * jamShare end -- prefer anything the missiles can lock
			if GG.stealthActive[c] then score = score + TAC.STEALTH_PENALTY end -- hard to hit with anything
			local hp = HealthFrac(c)
			if style == "brawl" then
				score = score - 0.8 * (1 - hp) - ((UnitPower(c) < myPower) and 0.5 or 0) -- things it can take down
			elseif style == "skirmish" then
				if cDef and GetMechRole(cDef) == ROLE_SUPPORT then score = score - 0.4 end -- harass the artillery
				if UnitPower(c) > myPower * 1.5 then score = score + 0.5 end -- don't duel heavies
				score = score - 0.3 * (1 - hp)
			else -- support: whatever is in its band, or rushing it
				if d < ideal * TAC.SUPPORT_RUSHED then score = score - 0.5 end
				score = score - 0.4 * (1 - hp)
			end
			if not bestScore or score < bestScore then best, bestScore = c, score end
		end
	end
	return best
end

-- Stealth Armour: on for the fight, unless the mech lives off lock-on missiles, which need its radar
TAC.CMD_STEALTH = GG.CustomCommands.GetCmdID("CMD_STEALTH")
TAC.Stealth = function(unitID, unitDefID, st, frame, on)
	if on == (st.stealth or false) or frame < (st.stealthNext or 0) then return end
	if not Spring.FindUnitCmdDesc(unitID, TAC.CMD_STEALTH) then return end
	if on and TAC.JamShare(unitID, unitDefID) > TAC.STEALTH_JAM_SHARE then return end
	st.stealth, st.stealthNext = on, frame + TAC.STEALTH_TIME
	Spring.GiveOrderToUnit(unitID, TAC.CMD_STEALTH, {on and 1 or 0}, EMPTY_TABLE)
end

-- one mech, one update. Returns true while it is fighting.
TAC.MicroMech = function(lance, unitID, unitDefID, myAlly, frame)
	local ux, _, uz = Spring.GetUnitPosition(unitID)
	if not ux then return false end
	local st = TAC.MicroState(unitID)
	local style = TAC.Style(unitDefID)
	local heat = Spring.GetUnitRulesParam(unitID, "heat") or 0
	local ideal, myMax = IdealRange(GetWeaponInfo(unitDefID), unitID, st.stealth)
	myMax = myMax or GetWeaponInfo(unitDefID).maxRange
	local target = TAC.PickTarget(unitID, unitDefID, lance, myAlly, ux, uz, ideal or myMax, myMax, style, st, frame)
	if not target then
		TAC.Stealth(unitID, unitDefID, st, frame, false) -- look around with the radar again
		if st.engaged then -- fight's over for this mech: hand it back to the lance
			st.engaged, st.target, st.leg = false, nil, nil
			TAC.SetFire(unitID, st, false)
			Spring.GiveOrderToUnit(unitID, CMD_UNIT_CANCEL_TARGET, EMPTY_TABLE, EMPTY_TABLE)
			lance.waypoint = nil
		end
		return false
	end
	if target ~= st.target then
		st.target, st.targetFrame = target, frame
		Spring.GiveOrderToUnit(unitID, CMD_UNIT_SET_TARGET, {target}, EMPTY_TABLE)
	end
	st.engaged = true
	if TAC.TargetJammed(unitID, target) then -- under ECM: range from the guns that still hit it
		ideal = IdealRange(GetWeaponInfo(unitDefID), unitID, true) or ideal
	end
	local counter = lance.counter and frame < lance.counter.untilFrame
	local tx, _, tz = Spring.GetUnitPosition(target)
	local d = Dist2D(ux, uz, tx, tz)
	local theirReach = GetWeaponInfo(Spring.GetUnitDefID(target)).maxRange
	local underFire = frame - (st.hitFrame or -99999) < TAC.UNDER_FIRE_UNIT
	local hp = HealthFrac(unitID)

	if d < math.max(theirReach, myMax) * 1.2 then TAC.Stealth(unitID, unitDefID, st, frame, true) end
	-- heat cycle: withdraw out of reach, hold fire, come back when cool
	if not st.cooling and heat >= TAC.COOL_AT[style] then
		st.cooling = true
		st.leg = nil -- pull out now
	elseif st.cooling and heat <= TAC.COOL_DONE then
		st.cooling = false
		st.strafe = -st.strafe -- come back in from a different angle
		st.leg = nil
	end
	TAC.SetFire(unitID, st, st.cooling or not ideal)

	local desired
	local mustMove = underFire
	if st.cooling or not ideal then
		desired = theirReach + TAC.KITE_MARGIN -- out of its reach (CheckRetreats sends a dry mech to rearm)
		mustMove = true
	elseif style == "skirmish" then
		-- hit and run: a short firing pass, then break contact and come back from a new angle
		if frame >= st.phaseUntil or (st.phase == "attack" and (st.phaseHP or hp) - hp >= TAC.SKIRMISH_HURT) then
			-- counter-attacking: longer passes, shorter breaks
			if st.phase == "attack" then
				st.phase, st.phaseUntil = "break", frame + math.floor(math.random(TAC.SKIRMISH_BREAK[1], TAC.SKIRMISH_BREAK[2]) * (counter and 0.5 or 1))
				st.strafe = -st.strafe
			else
				st.phase, st.phaseUntil, st.phaseHP = "attack", frame + math.floor(math.random(TAC.SKIRMISH_ATTACK[1], TAC.SKIRMISH_ATTACK[2]) * (counter and 1.5 or 1)), hp
				st.strafe = -st.strafe -- next pass from the other side
			end
			st.leg = nil
		end
		if st.phase == "break" then
			desired = math.max(ideal, theirReach) + TAC.KITE_MARGIN
		else
			desired = ideal
		end
		mustMove = true -- skirmishers never park
	elseif style == "brawl" then
		desired = ideal * TAC.BRAWL_CLOSE
		if st.lastD and d > st.lastD + 15 then desired = ideal * TAC.BRAWL_CHASE end -- it's pulling away: run it down
		if lance.plan == "break" then desired = theirReach + TAC.KITE_MARGIN mustMove = true end
	else -- support
		desired = ideal
		if ideal > theirReach + 80 or lance.plan == "kite" then
			desired = math.max(ideal, math.min(myMax * 0.95, theirReach + TAC.KITE_MARGIN)) -- keep it at arm's length
		end
		if lance.plan == "break" then desired = math.max(desired, theirReach + TAC.KITE_MARGIN) mustMove = true end
	end
	if (lance.plan == "push" or counter) and style ~= "support" and not st.cooling then desired = desired * 0.85 end
	st.lastD = d

	-- line of sight: if our side can't see it, get close enough to see it ourselves
	local losR = (UnitDefs[unitDefID].losRadius or myMax)
	if not Spring.IsUnitInLos(target, myAlly) then
		desired = math.min(desired, losR * 0.85)
		mustMove = true
	end

	if st.jumpUntil and frame < st.jumpUntil then return true end -- mid jump: let it land
	-- the one time it stands still: at optimal range, cool, and nobody is hitting it
	local atRange = math.abs(d - desired) < TAC.RANGE_SLACK
	if atRange and not mustMove and heat < TAC.COOL_AT[style] - 20 then
		if st.leg then
			Spring.GiveOrderToUnit(unitID, CMD.MOVE, {ux, Spring.GetGroundHeight(ux, uz), uz}, EMPTY_TABLE)
			st.leg = nil
		end
		return true
	end
	-- otherwise walk a committed leg: a point on the ring at the desired range, swung around the target
	-- while manoeuvring. A new leg when this one is done, stale, or the situation changed.
	local leg = st.leg
	if not leg or frame >= leg.untilFrame or leg.target ~= target or (mustMove and not leg.must)
		or Dist2D(ux, uz, leg.x, leg.z) < TAC.LEG_DONE
		or Dist2D(tx, tz, leg.tx, leg.tz) > TAC.LEG_TARGET_SHIFT
		or math.abs(desired - leg.desired) > math.max(80, leg.desired * 0.25) then
		if mustMove and math.random() < TAC.LEG_FLIP_CHANCE then st.strafe = -st.strafe end
		local base = math.atan2(uz - tz, ux - tx)
		local swing = mustMove and (TAC.LEG_SWING[1] + math.random() * (TAC.LEG_SWING[2] - TAC.LEG_SWING[1])) or 0
		if d - desired > 300 then swing = swing * 0.5 end -- far off: mostly close in, a little off-axis
		local px, pz
		for _ = 1, 6 do
			px, pz = ClampMap(tx + math.cos(base + st.strafe * swing) * desired, tz + math.sin(base + st.strafe * swing) * desired)
			if not mustMove or Dist2D(ux, uz, px, pz) >= TAC.LEG_MIN then break end
			swing = swing + 0.3 -- too short a hop: swing further round
		end
		st.leg = {x = px, z = pz, tx = tx, tz = tz, target = target, desired = desired, must = mustMove,
			untilFrame = frame + math.random(TAC.LEG_TIME[1], TAC.LEG_TIME[2])}
		-- jumpjet mechs jump long legs: closing in, breaking away, changing angle
		local jx, jz
		if UnitDefs[unitDefID].customParams.jumpjets then
			jx, jz = TAC.MicroJump(unitID, unitDefID, st, ux, uz, px, pz, frame, (underFire and hp < 0.45) or lance.plan == "break")
		end
		if jx then
			st.leg.x, st.leg.z, st.leg.untilFrame = jx, jz, frame + TAC.JUMP_HOLD
		elseif UnitDefs[unitDefID].customParams.jumpjets and TAC.NavOrder(unitID, unitDefID, px, pz, 150, CMD.MOVE) then
			-- can't walk there (up on a plateau, say): walk to a take-off point and jump across
			st.jumpUntil = frame + 2 * TAC.JUMP_HOLD
			st.leg.untilFrame = st.jumpUntil
			Spring.GiveOrderToUnit(unitID, CMD_UNIT_SET_TARGET, {target}, EMPTY_TABLE) -- NavOrder dropped it
		else
			Spring.GiveOrderToUnit(unitID, CMD.MOVE, {px, Spring.GetGroundHeight(px, pz), pz}, EMPTY_TABLE)
		end
	end
	return true
end

-- is this mech currently run by the combat loop (so lance move orders leave it alone)?
TAC.InCombat = function(unitID)
	local st = micro[unitID]
	return st and st.engaged
end

-- Lance plan from a weighted look at the fight instead of one threshold:
-- strength, range edge, heat, health, momentum and personality.
--  push: close in (we're stronger, or they out-range us and we can take them)
--  kite: we out-range them, keep them at arm's length
--  hold: even fight, everyone at their own optimal range
--  break: losing, disengage toward friends
local function AssessLance(lance, active, cx, cz, myAlly, persona, momentum)
	local mine, theirs, n = LanceStrengths(lance, active, cx, cz, myAlly)
	if n == 0 or mine <= 0 then lance.plan = nil return nil end
	local ourIdeal, members, hot, hp = 0, 0, 0, 0
	for unitID, unitDefID in pairs(active) do
		local ideal = IdealRange(GetWeaponInfo(unitDefID), unitID) or 0
		ourIdeal = ourIdeal + ideal
		members = members + 1
		if (Spring.GetUnitRulesParam(unitID, "heat") or 0) > 70 then hot = hot + 1 end
		hp = hp + HealthFrac(unitID)
	end
	ourIdeal, hot, hp = ourIdeal / members, hot / members, hp / members
	local theirMax, seen = 0, 0
	for _, unitID in ipairs(VisibleHostilesNear(lance.teamID, myAlly, cx, cz, TAC.AWARE_RADIUS)) do
		theirMax = theirMax + GetWeaponInfo(Spring.GetUnitDefID(unitID)).maxRange
		seen = seen + 1
	end
	theirMax = seen > 0 and theirMax / seen or 0
	local rangeEdge = ourIdeal - theirMax -- > 0: we out-range them
	local ratio = (mine / math.max(theirs, 1)) * (1 + 0.25 * (momentum or 0)) * (1 - 0.3 * hot) * (0.6 + 0.4 * hp)
	local breakAt = 1 / (persona.outgunned or 1.6)
	if lance.state == "defend" then breakAt = breakAt / 1.5 end
	local plan
	if ratio < breakAt and not (rangeEdge > 150 and ratio > breakAt * 0.6) then
		plan = "break"
	elseif rangeEdge > 150 then
		plan = ratio > 1.6 and "push" or "kite"
	elseif rangeEdge < -150 then
		plan = ratio > 0.8 and "push" or "break" -- out-ranged: close fast or leave, never sit and take it
	elseif ratio > 1.25 then
		plan = "push"
	else
		plan = "hold"
	end
	lance.plan = plan
	return plan
end

-- the lance's shared target: each mech weighs it heavily but picks for itself
local function IssueFocus(lance, active, best)
	lance.focus = best
	lance.waypoint = nil -- move order gets re-issued as soon as the fight is done
	local frame = Spring.GetGameFrame()
	local myAlly = select(6, Spring.GetTeamInfo(lance.teamID))
	for unitID, unitDefID in pairs(active) do
		TAC.MicroMech(lance, unitID, unitDefID, myAlly, frame)
	end
end

-- Focus fire: the whole lance shoots the weakest / most valuable visible enemy nearby,
-- and shoots back at long-range attackers it can see
local function LanceFocusFire(lance, active, cx, cz, myAlly)
	local frame = Spring.GetGameFrame()
	local enemies = TAC.Threats(VisibleEnemiesNear(lance.teamID, myAlly, cx, cz, FOCUS_RADIUS))
	if #enemies == 0 then
		local attacker = lance.attacker
		if attacker and frame - (lance.underFire or -99999) < TAC.UNDER_FIRE_TIME and Spring.ValidUnitID(attacker)
			and not Spring.GetUnitIsDead(attacker) and Spring.IsUnitInLos(attacker, myAlly) then
			local ax, _, az = Spring.GetUnitPosition(attacker)
			if ax and Dist2D(cx, cz, ax, az) < TAC.RESPOND_RADIUS then enemies = {attacker} end
		end
	end
	local current = lance.focus
	if current and Spring.ValidUnitID(current) and not Spring.GetUnitIsDead(current) and Spring.IsUnitInLos(current, myAlly) then
		local x, _, z = Spring.GetUnitPosition(current)
		local cud = UnitDefs[Spring.GetUnitDefID(current) or -1]
		local keepRadius = (current == lance.attacker) and TAC.RESPOND_RADIUS or FOCUS_RADIUS * 1.5
		-- keep a structure focus only while no mobile enemy needs shooting
		-- ...and a unit that can't shoot only while nothing that can is near
		local harmless = enemies[1] and TAC.Threat(Spring.GetUnitDefID(current)) == 0 and TAC.Threat(Spring.GetUnitDefID(enemies[1])) > 0
		if x and Dist2D(cx, cz, x, z) < keepRadius and not harmless and ((cud and cud.canMove) or #enemies == 0) then
			return true
		end
	end
	lance.focus = nil
	if #enemies == 0 then return false end
	local best
	if Sloppy(POOR_TARGET_CHANCE) then -- poor trade: shoot whatever
		best = enemies[math.random(1, #enemies)]
	else
		local bestScore
		for _, unitID in ipairs(enemies) do
			local ud = UnitDefs[Spring.GetUnitDefID(unitID)]
			local value = math.min(1, (ud.metalCost or 0) / 20000) -- GUESS: c-bill value scale
			local score = HealthFrac(unitID) - 0.4 * value -- GUESS: low health first, then value
			if not bestScore or score < bestScore then
				best, bestScore = unitID, score
			end
		end
	end
	if not best then return false end
	IssueFocus(lance, active, best)
	return true
end

-- at an enemy beacon with nothing mobile to shoot: destroy whatever blocks the capture, nearest first
local function LanceClearBlockers(lance, active, target, cx, cz, myAlly)
	local blockers = CapBlockers(target.id, target.x, target.z, myAlly)
	local best, bestDist
	for _, unitID in ipairs(blockers) do
		local x, _, z = Spring.GetUnitPosition(unitID)
		local d = x and Dist2D(cx, cz, x, z) or math.huge
		if not bestDist or d < bestDist then best, bestDist = unitID, d end
	end
	if not best then return false end
	IssueFocus(lance, active, best)
	return true
end

-- a lance's current focus target for this team, for air sorties
local function TeamFocusTarget(teamID)
	for _, lance in ipairs(teamLances[teamID] or EMPTY_TABLE) do
		local focus = lance.focus
		if focus and Spring.ValidUnitID(focus) and not Spring.GetUnitIsDead(focus) then
			return focus
		end
	end
end

-- Strikes are picked by weight from what the uplink has unlocked, in upgrade order. The commands are
-- looked up by name: their place in the uplink's menu moves when other gadgets add or remove buttons.
TAC.UPLINK_STRIKES = {
	{cmd = "CMD_UPLINK_NAC",   weight = 65}, -- Naval AC
	{cmd = "CMD_UPLINK_NPPCC", weight = 27}, -- Naval PPC (sic, the name outpost_uplink.lua registers)
	{cmd = "CMD_UPLINK_NL",    weight = 8},  -- Naval Laser
}
TAC.UPLINK_UPGRADES = {"PERK_UPLINK_2", "PERK_UPLINK_3"} -- [current level] = upgrade to buy next

-- returns a strike as {name, cmdID, cost}, or nil if there is none this team can pay for
TAC.PickStrike = function(uplinkID, teamID)
	local level = (GG.uplinkLevels and GG.uplinkLevels[uplinkID]) or 1
	local cBills = GG.GetTeamResource(teamID, "cbills")
	local options, total = {}, 0
	for i = 1, math.min(level, #TAC.UPLINK_STRIKES) do
		local strike = TAC.UPLINK_STRIKES[i]
		local cmdID = GG.CustomCommands.IDs[strike.cmd]
		local cost = cmdID and GG.CommandCosts[cmdID]
		if cost and (difficulty > 1 or cBills >= cost) then -- Banker/Veteran cheat in the shortfall
			total = total + strike.weight
			options[#options + 1] = {name = strike.cmd, cmdID = cmdID, cost = cost, total = total}
		end
	end
	local roll = math.random() * total
	for _, option in ipairs(options) do
		if roll <= option.total then return option end
	end
end

-- Uplink strikes: the picker below looks for the best place on the whole map, near a beacon or not. It only
-- uses what the allyteam knows: what it sees, has on radar, or saw a moment ago (TAC.strikeContacts).
-- Each candidate spot is worth the C-Bills of enemy units the strike should destroy there, less our own.
TAC.STRIKE_TICK = 4 * 30 -- how often a ready uplink looks for a target
TAC.STRIKE_BAR = 8000 -- GUESS: C-Bills of expected damage that make a strike worthwhile as soon as it is ready...
TAC.STRIKE_BAR_MIN = 0.5 -- GUESS: ...falling to this share of it...
TAC.STRIKE_PATIENCE = 120 * 30 -- GUESS: ...after this long without a target that good
TAC.STRIKE_SPOTS = 15 -- how many candidate spots get the full calculation
TAC.STRIKE_MEMORY = 20 * 30 -- GUESS: mobile units that dropped out of sight are remembered this long
TAC.STRIKE_LEAD = 16 -- seconds from the order to the middle of the bombardment (10 s delay, fall, 3 salvos)
TAC.STRIKE_FRIENDLY = 1.5 -- GUESS: C-Bills of our own units count this much more than the enemy's
TAC.STRIKE_FALLOFF = 0.6 -- average share of a shell's damage across its area of effect
TAC.STRIKE_LASER_ON_TARGET = 0.6 -- GUESS: share of the laser's burn that lands on its targets, not between them
TAC.STRIKE_PUSH_BONUS = 1.5 -- GUESS: enemies at a beacon one of our lances is about to attack
TAC.STRIKE_DEFEND_BONUS = 1.3 -- GUESS: enemies around a beacon of ours
TAC.STRIKE_REPEAT = 0.2 -- GUESS: enemies already under a strike of our side
TAC.STRIKE_WORTH = { -- GUESS: value beyond the price, for units that hurt us from afar or run the enemy's economy
	outpost_uplink = 1.75, outpost_c3array = 1.4, outpost_mechbay = 1.3, outpost_artillery = 1.2,
	botbuddy_hq = 1.5, botbuddy_factory = 1.3,
}
-- shots and salvos are artyWeaponInfo's in outpost_uplink.lua
TAC.STRIKE_SHELLS = {
	CMD_UPLINK_NAC   = {weapon = WeaponDefNames["nac10"].id, shots = 15, area = "uplink_nac"},
	CMD_UPLINK_NPPCC = {weapon = WeaponDefNames["nppc"].id, shots = 15, area = "uplink_nppc", pullIn = 0.6}, -- aimed this many AoE radii inside the rim
	CMD_UPLINK_NL    = {weapon = WeaponDefNames["nl45"].id, laser = true, area = "uplink_nl"},
}
TAC.STRIKE_AREAS = VFS.Include("LuaRules/Configs/uplink_strikes.lua", nil, VFS.ZIP)
TAC.strikeContacts = {} -- [allyTeam][unitID] = what we know of an enemy unit
TAC.strikesFalling = {} -- [allyTeam] = {{x, z, radius, untilFrame}, ...}
TAC.strikePlan = {} -- [teamID] = {name, cmdID, cost}, the strike picked for the next target

-- C-Bill value of a unit as a strike target, or nil for what a strike can't or needn't hit
TAC.StrikeValue = function(unitDefID)
	local ud = UnitDefs[unitDefID]
	local class = ud.customParams.baseclass
	if ud.canFly or ud.customParams.dropship
	or not (class == "mech" or class == "vehicle" or class == "infantry" or class == "outpost" or class == "turret" or class == "building") then
		return nil
	end
	return ud.metalCost * (TAC.STRIKE_WORTH[ud.name] or 1)
end

-- Refresh what an allyteam knows of enemy ground units
TAC.UpdateStrikeContacts = function(teamID, myAlly, frame)
	local contacts = TAC.strikeContacts[myAlly]
	if not contacts then
		contacts = {}
		TAC.strikeContacts[myAlly] = contacts
	end
	local radarError = Spring.GetRadarErrorParams(myAlly) or 0
	for _, unitID in ipairs(Spring.GetAllUnits()) do
		local los = Spring.IsUnitInLos(unitID, myAlly)
		if los or Spring.IsUnitInRadar(unitID, myAlly) then
			local unitDefID = Spring.GetUnitDefID(unitID)
			local value = TAC.StrikeValue(unitDefID)
			local unitTeam = Spring.GetUnitTeam(unitID)
			if not value or Spring.GetUnitIsDead(unitID) or Spring.GetUnitTransporter(unitID)
			or unitTeam == Spring.GetGaiaTeamID() or Spring.AreTeamsAllied(unitTeam, teamID) then
				contacts[unitID] = nil
			else
				local x, _, z = Spring.GetUnitPosition(unitID)
				if not los then -- the radar blip, not the unit
					local ex, _, ez = Spring.GetUnitPosErrorParams(unitID, myAlly)
					x, z = x + (ex or 0) * radarError, z + (ez or 0) * radarError
				end
				local c = contacts[unitID]
				if not c or c.unitDefID ~= unitDefID then
					c = {unitDefID = unitDefID, value = value, static = not UnitDefs[unitDefID].canMove, vx = 0, vz = 0, pace = 0,
						health = UnitDefs[unitDefID].health}
					contacts[unitID] = c
				elseif frame > c.frame and not c.static then
					-- smoothed drift in elmos per second: a mech circling in a fight hardly drifts, one on the march does
					local dt = (frame - c.frame) / 30
					local new = c.tracked and 0.4 or 1
					c.vx = (1 - new) * c.vx + new * (x - c.x) / dt
					c.vz = (1 - new) * c.vz + new * (z - c.z) / dt
					c.pace = (1 - new) * c.pace + new * Dist2D(x, z, c.x, c.z) / dt -- how much it moves about, wherever to
					c.tracked = true
				end
				c.x, c.z, c.frame, c.los = x, z, frame, los
				if los then c.health = Spring.GetUnitHealth(unitID) or c.health end
			end
		end
	end
	for unitID, c in pairs(contacts) do -- outposts and turrets stay visible once found
		if frame - c.frame > (c.static and 0 or TAC.STRIKE_MEMORY) then contacts[unitID] = nil end
	end
	return contacts
end

-- a contact we could see is gone for certain; others are only forgotten in time
TAC.StrikeContactDied = function(unitID)
	for _, contacts in pairs(TAC.strikeContacts) do
		if contacts[unitID] and contacts[unitID].los then contacts[unitID] = nil end
	end
end

-- damage one unit can expect from a shell strike of this radius, at distance d from its centre
TAC.StrikeDamage = function(strike, radius, d, unitDefID)
	local wd = WeaponDefs[strike.weapon]
	local aoe = wd.damageAreaOfEffect -- a radius
	local spread = math.max(1, radius - (strike.pullIn or 0) * aoe)
	local inside = math.max(0, math.min(1, (spread + aoe - d) / (2 * aoe)))
	local hits = strike.shots * math.min(1, (aoe / spread) ^ 2) * inside
	return hits * TAC.STRIKE_FALLOFF * (wd.damages[UnitDefs[unitDefID].armorType] or wd.damages[0])
end

-- a destroyed unit is worth its full value, a damaged one less than its share
TAC.StrikeGain = function(value, damage, health)
	local share = math.min(1, damage / math.max(1, health))
	return value * share * (0.6 + 0.4 * share)
end

-- Expected gain of a strike at a spot. targets, friends: see FindStrike
TAC.ScoreStrike = function(strike, x, z, radius, targets, friends)
	local score = 0
	if strike.laser then -- burns the outposts and turrets in the circle one after the other
		local wd = WeaponDefs[strike.weapon]
		local burn = wd.damages[0] * TAC.STRIKE_LASER_ON_TARGET
		local inside = {}
		for _, t in ipairs(targets) do
			if t.static and t.order and Dist2D(x, z, t.x, t.z) < radius then inside[#inside + 1] = t end
		end
		table.sort(inside, function(a, b)
			if a.order ~= b.order then return a.order < b.order end -- the order outpost_uplink.lua takes them in
			return a.id < b.id
		end)
		for _, t in ipairs(inside) do
			score = score + TAC.StrikeGain(t.value, burn, t.health)
			burn = math.max(0, burn - t.health)
		end
		if score == 0 then return 0 end
	else
		for _, t in ipairs(targets) do
			local d = Dist2D(x, z, t.x, t.z)
			if d < radius + 300 then
				-- the further it may have wandered by then, the less likely it is still in the circle
				local chance = radius * radius / (radius * radius + t.unsure * t.unsure)
				score = score + chance * TAC.StrikeGain(t.value, TAC.StrikeDamage(strike, radius, d, t.unitDefID), t.health)
			end
		end
		if score == 0 then return 0 end
	end
	for _, f in ipairs(friends) do
		local d = math.min(Dist2D(x, z, f.x, f.z), Dist2D(x, z, f.mx, f.mz), Dist2D(x, z, f.ex, f.ez))
		if d < radius + 300 then
			local damage
			if strike.laser then
				damage = d < radius + 225 and f.health * 0.5 or 0
			else
				damage = TAC.StrikeDamage(strike, radius, d, f.unitDefID)
			end
			score = score - TAC.STRIKE_FRIENDLY * TAC.StrikeGain(f.value, damage, f.health)
		end
	end
	return score
end

-- the best spot for a strike: x, z, radius, score
TAC.FindStrike = function(teamID, myAlly, strike, contacts, frame)
	-- beacons our lances are about to attack, and our own
	local pushes = {}
	for allyTeamID in pairs(AI_TEAMS) do
		if Spring.AreTeamsAllied(allyTeamID, teamID) then
			for _, lance in ipairs(teamLances[allyTeamID] or EMPTY_TABLE) do
				if lance.state == "attack" and lance.count > 0 and lance.lastCX and lance.target and Spring.ValidUnitID(lance.target) then
					local bx, _, bz = Spring.GetUnitPosition(lance.target)
					if Dist2D(lance.lastCX, lance.lastCZ, bx, bz) < PUSH_STRIKE_RANGE then
						pushes[#pushes + 1] = {x = bx, z = bz}
					end
				end
			end
		end
	end
	local ours = GetBeaconsFor(teamID)

	-- a strike already on its way
	local falling = TAC.strikesFalling[myAlly] or EMPTY_TABLE
	for i = #falling, 1, -1 do
		if falling[i].untilFrame < frame then table.remove(falling, i) end
	end

	local lead = TAC.STRIKE_LEAD
	local targets = {}
	for unitID, c in pairs(contacts) do
		local t = {id = unitID, unitDefID = c.unitDefID, health = c.health, static = c.static, value = c.value, x = c.x, z = c.z, unsure = 0}
		if c.static then
			local class = UnitDefs[c.unitDefID].customParams.baseclass
			t.order = class == "outpost" and 1 or class == "turret" and 2 or nil -- the laser takes nothing else for a target
		else
			local ahead = lead + (frame - c.frame) / 30
			local dx, dz = c.vx * ahead, c.vz * ahead
			t.x = math.max(0, math.min(Game.mapSizeX, c.x + dx))
			t.z = math.max(0, math.min(Game.mapSizeZ, c.z + dz))
			t.unsure = (0.3 * math.sqrt(c.vx * c.vx + c.vz * c.vz) + 0.35 * c.pace) * ahead + 10 * (frame - c.frame) / 30 -- GUESS
		end
		local bonus = 1
		for _, b in ipairs(ours) do
			if Dist2D(t.x, t.z, b.x, b.z) < BeaconCapRadius(b.id) * THREAT_RADIUS_MULT then bonus = TAC.STRIKE_DEFEND_BONUS break end
		end
		for _, b in ipairs(pushes) do
			if Dist2D(t.x, t.z, b.x, b.z) < PUSH_STRIKE_RANGE * 0.4 then bonus = TAC.STRIKE_PUSH_BONUS break end
		end
		for _, s in ipairs(falling) do
			if Dist2D(t.x, t.z, s.x, s.z) < s.radius then bonus = bonus * TAC.STRIKE_REPEAT break end
		end
		t.value = t.value * bonus
		targets[#targets + 1] = t
	end
	if #targets == 0 then return end
	table.sort(targets, function(a, b) return a.id < b.id end) -- pairs() order must not decide anything

	local friends = {}
	for _, allyTeamID in ipairs(Spring.GetTeamList(myAlly)) do
		for _, unitID in ipairs(Spring.GetTeamUnits(allyTeamID)) do
			local unitDefID = Spring.GetUnitDefID(unitID)
			local value = TAC.StrikeValue(unitDefID)
			if value and not Spring.GetUnitTransporter(unitID) then
				local x, _, z = Spring.GetUnitPosition(unitID)
				local vx, _, vz = Spring.GetUnitVelocity(unitID) -- elmos per frame
				vx, vz = (vx or 0) * 30 * lead, (vz or 0) * 30 * lead
				friends[#friends + 1] = {unitDefID = unitDefID, value = value, health = Spring.GetUnitHealth(unitID) or 1,
					x = x, z = z, mx = x + vx / 2, mz = z + vz / 2, ex = x + vx, ez = z + vz} -- now, half way and as it lands
			end
		end
	end

	-- roughly where the value is: the best few spots get a proper look
	local seeds, tried = {}, {}
	for _, seed in ipairs(targets) do
		local cell = math.floor(seed.x / 200) .. "," .. math.floor(seed.z / 200)
		if not tried[cell] and (not strike.laser or seed.order) then
			tried[cell] = true
			seed.rough = 0
			for _, t in ipairs(targets) do
				if (seed.x - t.x) ^ 2 + (seed.z - t.z) ^ 2 < 160000 then
					seed.rough = seed.rough + t.value * 160000 / (160000 + t.unsure * t.unsure)
				end
			end
			seeds[#seeds + 1] = seed
		end
	end
	table.sort(seeds, function(a, b)
		if a.rough ~= b.rough then return a.rough > b.rough end
		return a.id < b.id
	end)

	-- try each of them, and the centre of value of the group around it, with a few sizes of circle
	local area = TAC.STRIKE_AREAS[strike.area]
	local radii = {area.minRadius, (area.minRadius + area.maxRadius) / 2, area.maxRadius}
	local bestX, bestZ, bestRadius, bestScore
	for i = 1, math.min(#seeds, TAC.STRIKE_SPOTS) do
		local seed = seeds[i]
		for _, radius in ipairs(radii) do
			local sx, sz, sum = 0, 0, 0
			for _, t in ipairs(targets) do
				if Dist2D(seed.x, seed.z, t.x, t.z) < radius then
					sx, sz, sum = sx + t.x * t.value, sz + t.z * t.value, sum + t.value
				end
			end
			if sum > 0 then
				local x, z = sx / sum, sz / sum
				local score = TAC.ScoreStrike(strike, x, z, radius, targets, friends)
				if not bestScore or score > bestScore then
					bestX, bestZ, bestRadius, bestScore = x, z, radius, score
				end
			end
			local score = TAC.ScoreStrike(strike, seed.x, seed.z, radius, targets, friends)
			if not bestScore or score > bestScore then
				bestX, bestZ, bestRadius, bestScore = seed.x, seed.z, radius, score
			end
		end
	end
	return bestX, bestZ, bestRadius, bestScore
end

-- Called every TAC.STRIKE_TICK. Banker/Veteran only cheat in the shortfall of a strike they fire.
TAC.UplinkStrike = function(teamID, frame)
	local uplinkID
	for unitID in pairs(teamOutpostIDs[teamID]["OUTPOST_UPLINK"]) do
		if Spring.ValidUnitID(unitID) and not Spring.GetUnitIsDead(unitID) then uplinkID = unitID break end
	end
	if not uplinkID then return end
	local myAlly = select(6, Spring.GetTeamInfo(teamID))
	local contacts = TAC.UpdateStrikeContacts(teamID, myAlly, frame) -- also while cooling down, to know who is moving where
	local readyFrame = GG.artyCanFire and GG.artyCanFire[teamID]
	if not readyFrame or readyFrame > frame then return end

	-- stay with one kind of strike until it is fired, so waiting for a target doesn't change the mix
	local cBills = GG.GetTeamResource(teamID, "cbills")
	local plan = TAC.strikePlan[teamID]
	if not plan or (difficulty == 1 and cBills < plan.cost) then
		plan = TAC.PickStrike(uplinkID, teamID)
		TAC.strikePlan[teamID] = plan
		if not plan then return end
	end
	local x, z, radius, score = TAC.FindStrike(teamID, myAlly, TAC.STRIKE_SHELLS[plan.name], contacts, frame)
	local waited = math.min(1, (frame - readyFrame) / TAC.STRIKE_PATIENCE)
	if not score or score < TAC.STRIKE_BAR * (1 - (1 - TAC.STRIKE_BAR_MIN) * waited) then
		if TAC.STRIKE_SHELLS[plan.name].laser and (score or 0) <= 0 then
			TAC.strikePlan[teamID] = nil -- no outpost or turret in reach of the laser: something else
		end
		return
	end
	if cBills < plan.cost then GG.ChangeTeamResource(teamID, "cbills", plan.cost - cBills) end
	x, z = ScatterPoint(x, z) -- human-like imperfect aim (none on Veteran)
	--Spring.Echo("SmartBot strike", teamID, plan.name, math.floor(x), math.floor(z), radius, math.floor(score))
	Spring.GiveOrderToUnit(uplinkID, plan.cmdID, {x, Spring.GetGroundHeight(x, z), z, radius}, EMPTY_TABLE)
	TAC.strikePlan[teamID] = nil
	TAC.strikesFalling[myAlly] = TAC.strikesFalling[myAlly] or {}
	table.insert(TAC.strikesFalling[myAlly], {x = x, z = z, radius = radius, untilFrame = frame + 25 * 30})
end

-- fold a lance down to one mech into the nearest other active lance with room
local function MergeLoneMech(teamID, lance, lances)
	local unitID, unitDefID = next(lance.members)
	if not unitID then return end
	local ux, _, uz = Spring.GetUnitPosition(unitID)
	local best, bestDist
	for _, other in ipairs(lances) do
		if other ~= lance and other.state ~= "forming" and other.count < LANCE_SIZE
			and (not other.jumpSquad or UnitDefs[unitDefID].customParams.jumpjets) then -- walkers would stall a jump squad
			local ox, oz = LanceCentre(LanceActiveMembers(other))
			if ox and ux then
				local d = Dist2D(ux, uz, ox, oz)
				if not bestDist or d < bestDist then
					best, bestDist = other, d
				end
			end
		end
	end
	if best then
		LanceRemoveUnit(unitID)
		best.members[unitID] = unitDefID
		best.count = best.count + 1
		unitLance[unitID] = best
		best.waypoint = nil
	end
end

local function NearestOwnSpot(teamID, ours, x, z)
	local best, bestDist
	for _, beacon in ipairs(ours) do
		local d = Dist2D(x, z, beacon.x, beacon.z)
		if not bestDist or d < bestDist then best, bestDist = beacon, d end
	end
	if best then return best.x, best.z end
	local dz = dropZoneIDs[teamID]
	if dz and Spring.ValidUnitID(dz) then
		local dx, _, dzz = Spring.GetUnitPosition(dz)
		return dx, dzz
	end
end

TAC.IsLanceMech = function(unitID) return unitLance[unitID] ~= nil end

-- REPAIRS: our own mech bays and those of allies. Without any, mechs wait at the dropzone and are repaired in the
-- dropship when it lands (scripts/Anims/DropshipRamps.lua), until a mech bay becomes available
TAC.CMD_BOARD = GG.CustomCommands.GetCmdID("CMD_BOARD_DROPSHIP") -- what outpost_mechBay.lua turns the load order into
TAC.SHIP_WAIT = 480 -- wait this far from the middle of the dropzone, clear of the ship and its ramps

-- nearest free mech bay, nearest mech bay of any kind and how far that is
TAC.FindMechbay = function(teamID, x, z)
	local freeBay, freeD, anyBay, anyD
	for bayID in pairs(GG.mechBays) do
		if Spring.ValidUnitID(bayID) and not Spring.GetUnitIsDead(bayID)
			and not Spring.GetUnitTransporter(bayID) -- still being delivered
			and Spring.AreTeamsAllied(Spring.GetUnitTeam(bayID), teamID) then
			local bx, _, bz = Spring.GetUnitPosition(bayID)
			local d = Dist2D(x, z, bx, bz)
			local cargo = Spring.GetUnitIsTransporting(bayID)
			if not (cargo and cargo[1]) and (not freeD or d < freeD) then freeBay, freeD = bayID, d end
			if not anyD or d < anyD then anyBay, anyD = bayID, d end
		end
	end
	return freeBay, anyBay, anyD
end

-- our dropship, if mechs can walk in now
TAC.OpenShip = function(teamID)
	if not TAC.shipDefIDs then
		TAC.shipDefIDs = {}
		for unitDefID, kind in pairs(GG.dropShipCache) do
			if kind == "mech" then table.insert(TAC.shipDefIDs, unitDefID) end
		end
	end
	for _, shipID in ipairs(Spring.GetTeamUnitsByDefs(teamID, TAC.shipDefIDs) or EMPTY_TABLE) do
		local env = not Spring.GetUnitIsDead(shipID) and Spring.UnitScript.GetScriptEnv(shipID)
		if env and env.BoardingOpen and env.BoardingOpen() then return shipID end
	end
end

TAC.IsBoarding = function(unitID)
	for _, cmd in ipairs(Spring.GetUnitCommands(unitID, 10) or EMPTY_TABLE) do
		if cmd.id == TAC.CMD_BOARD then return true end
	end
	return false
end

-- is anyone waiting at the dropzone for the dropship to repair it?
TAC.MechsAwaitShip = function(teamID)
	local hx, hz = TAC.HomePos(teamID)
	if not hx or not dropZoneIDs[teamID] then return false end
	if not TAC.NeedsMechbay(teamID) or TAC.MechbayBeacon(teamID) then return false end -- a mech bay is coming, or worth saving for
	local _, anyBay = TAC.FindMechbay(teamID, hx, hz)
	if anyBay then return false end
	for _, lance in ipairs(TAC.Lances(teamID)) do
		for unitID in pairs(lance.members) do
			if TAC.IsRetreating(unitID) and Spring.ValidUnitID(unitID) and not Spring.GetUnitTransporter(unitID) then
				local x, _, z = Spring.GetUnitPosition(unitID)
				if Dist2D(x, z, hx, hz) < TAC.SHIP_WAIT * 2 then return true end
			end
		end
	end
	return false
end
TAC.Lances = function(teamID) return teamLances[teamID] or EMPTY_TABLE end
TAC.IsRetreating = function(unitID) return retreating[unitID] ~= nil end

-- a place to wait for the dropship, on the side the mech comes from and not all on one spot
TAC.ShipWaitPos = function(unitID, x, z, hx, hz)
	local unitDefID = Spring.GetUnitDefID(unitID)
	local angle = math.atan2(x - hx, z - hz) + ((unitID * 0.618) % 1 - 0.5) * 1.2
	for _, off in ipairs({0, 0.6, -0.6, 1.2, -1.2, 1.8, -1.8, 2.5, -2.5}) do
		local wx, wz = hx + math.sin(angle + off) * TAC.SHIP_WAIT, hz + math.cos(angle + off) * TAC.SHIP_WAIT
		if TAC.Passable(unitDefID, wx, wz) then return wx, wz end
	end
	return hx, hz
end

-- walk (or jump, if there is no other way) to a mech bay or dropship and go in
TAC.LoadOnto = function(unitID, transportID)
	local bx, _, bz = Spring.GetUnitPosition(transportID)
	if bx and TAC.NavOrder(unitID, Spring.GetUnitDefID(unitID), bx, bz, 250, CMD.MOVE) then -- jump down/over to it first
		Spring.GiveOrderToUnit(unitID, CMD.LOAD_ONTO, {transportID}, TAC.SHIFT)
	else
		Spring.GiveOrderToUnit(unitID, CMD.LOAD_ONTO, {transportID}, EMPTY_TABLE)
	end
end

-- send a mech to repair: a free mech bay, else wait beside the nearest busy one, else the dropzone and
-- the dropship, else (no dropzone) the nearest own beacon
TAC.SendHome = function(unitID, teamID, ours)
	local x, _, z = Spring.GetUnitPosition(unitID)
	if not x or Spring.GetUnitTransporter(unitID) then return end
	local freeBay, anyBay, anyD = TAC.FindMechbay(teamID, x, z)
	if not freeBay and TAC.IsBoarding(unitID) then return end
	local st = micro[unitID]
	if st then -- stop holding fire, shoot back on the way out
		TAC.SetFire(unitID, st, false)
		st.engaged, st.cooling = false, false
	end
	if freeBay then
		teamMechsNeedingBays[unitID] = true -- flag cleared on unload
		TAC.LoadOnto(unitID, freeBay)
	elseif anyBay then
		teamMechsNeedingBays[unitID] = true
		local bx, _, bz = Spring.GetUnitPosition(anyBay)
		local f = math.min(1, TAC.BAY_WAIT / math.max(anyD, 1))
		local wx, wz = ClampMap(bx + (x - bx) * f, bz + (z - bz) * f)
		if not TAC.MoveVia(unitID, nil, teamID, wx, wz, CMD.MOVE, 250) then
			Spring.GiveOrderToUnit(unitID, CMD.MOVE, {wx, Spring.GetGroundHeight(wx, wz), wz}, EMPTY_TABLE)
		end
	else
		local rx, rz
		if dropZoneIDs[teamID] and Spring.ValidUnitID(dropZoneIDs[teamID]) then
			local ship = TAC.OpenShip(teamID)
			if ship then
				TAC.LoadOnto(unitID, ship)
				return
			end
			local hx, hz = TAC.HomePos(teamID)
			if Dist2D(x, z, hx, hz) < TAC.SHIP_WAIT * 1.4 and Dist2D(x, z, hx, hz) > TAC.SHIP_WAIT * 0.7 then return end -- it is waiting there
			rx, rz = TAC.ShipWaitPos(unitID, x, z, hx, hz)
		else
			rx, rz = NearestOwnSpot(teamID, ours or GetBeaconsFor(teamID), x, z)
		end
		if rx and not TAC.MoveVia(unitID, nil, teamID, rx, rz, CMD.MOVE, 300) then
			Spring.GiveOrderToUnit(unitID, CMD.MOVE, {rx, Spring.GetGroundHeight(rx, rz), rz}, EMPTY_TABLE)
		end
	end
end

-- Retreat and repair: badly damaged, dry or crippled mechs leave the fight for a mech bay, or the dropship
local function CheckRetreats(teamID, lance, ours)
	local frame = Spring.GetGameFrame()
	local persona = GetPersona(teamID)
	local threshold = persona.retreatHP
	if (teamMomentum[teamID] or 0) < persona.regroupAt then threshold = threshold + 0.1 end
	local openShip = TAC.OpenShip(teamID)
	if openShip then -- not wanted while there is a mech bay
		local _, anyBay = TAC.FindMechbay(teamID, 0, 0)
		openShip = not anyBay
	end
	for unitID in pairs(lance.members) do
		if Spring.ValidUnitID(unitID) and not Spring.GetUnitIsDead(unitID) then
			local hp = HealthFrac(unitID)
			local started = retreating[unitID]
			local t = threshold + ((lance.plan == "break") and 0.1 or 0) - ((lance.plan == "push") and 0.05 or 0)
			-- crippled: out of ammo for the main gun, lost the arm carrying it, or under half firepower left
			local crippled = TAC.Crippled(unitID, lance.members[unitID])
			local inBay = Spring.GetUnitTransporter(unitID)
			if started then
				if not inBay and not crippled and (hp >= RETREAT_REJOIN_HP or (hp >= t and frame - started > RETREAT_MAX_TIME)) then
					retreating[unitID] = nil -- back into the lance
					teamMechsNeedingBays[unitID] = nil
					lance.waypoint = nil
				elseif not inBay and ((frame - started) % TAC.BAY_RETRY < LANCE_TICK -- a bay may have come free (or been built)
					or (openShip and not TAC.IsBoarding(unitID))) then -- the dropship doesn't stay for long
					TAC.SendHome(unitID, teamID, ours)
				end
			elseif (hp < t or crippled) and not inBay then
				retreating[unitID] = frame
				TAC.SendHome(unitID, teamID, ours)
			end
		end
	end
end

-- Roaming scout: one fast mech spots for the long-range mechs
local function UpdateScout(teamID, targets, ours)
	local scoutID = teamScout[teamID]
	if scoutID and (not Spring.ValidUnitID(scoutID) or Spring.GetUnitIsDead(scoutID)) then
		teamScout[teamID], scoutID = nil, nil
	end
	if not scoutID then
		if (teamMechCounts[teamID] or 0) < SCOUT_MIN_ARMY then return end
		-- pick the fastest FAST-role mech, preferring ones whose description says scout
		local best, bestScore
		for _, lance in ipairs(teamLances[teamID] or EMPTY_TABLE) do
			for unitID, unitDefID in pairs(lance.members) do
				if GetMechRole(unitDefID) == ROLE_FAST and not retreating[unitID] and not teamMechsNeedingBays[unitID] then
					local ud = UnitDefs[unitDefID]
					local score = (ud.speed or 0) + (((ud.tooltip or ""):lower():find("scout")) and 1000 or 0)
					if not bestScore or score > bestScore then best, bestScore = unitID, score end
				end
			end
		end
		if not best then return end
		LanceRemoveUnit(best)
		teamScout[teamID], scoutID = best, best
		Spring.GiveOrderToUnit(best, CMD.FIRE_STATE, {1}, EMPTY_TABLE) -- return fire only, it's here to look
	end
	local x, _, z = Spring.GetUnitPosition(scoutID)
	if not x then return end
	if HealthFrac(scoutID) < SCOUT_RETREAT_HP or teamMechsNeedingBays[scoutID] then
		-- hurt: go home and become an ordinary lance mech again
		teamScout[teamID] = nil
		Spring.GiveOrderToUnit(scoutID, CMD.FIRE_STATE, {2}, EMPTY_TABLE)
		retreating[scoutID] = Spring.GetGameFrame()
		TAC.SendHome(scoutID, teamID, ours)
		LanceAddUnit(scoutID, Spring.GetUnitDefID(scoutID), teamID)
		return
	end
	if (Spring.GetUnitCommandCount and Spring.GetUnitCommandCount(scoutID) or 0) > 0 then return end
	-- idle: next look-out point, short of a random non-allied beacon
	if #targets == 0 then return end
	local beacon = targets[math.random(1, #targets)]
	local d = Dist2D(x, z, beacon.x, beacon.z)
	local tx, tz = beacon.x, beacon.z
	if d > SCOUT_STANDOFF then
		tx = beacon.x + (x - beacon.x) / d * SCOUT_STANDOFF + math.random(-150, 150)
		tz = beacon.z + (z - beacon.z) / d * SCOUT_STANDOFF + math.random(-150, 150)
	end
	tx = math.max(16, math.min(Game.mapSizeX - 16, tx))
	tz = math.max(16, math.min(Game.mapSizeZ - 16, tz))
	if not TAC.MoveVia(scoutID, nil, teamID, tx, tz, CMD.MOVE, 250) then
		Spring.GiveOrderToUnit(scoutID, CMD.MOVE, {tx, Spring.GetGroundHeight(tx, tz), tz}, EMPTY_TABLE)
	end
end

-- where a lance in trouble should fall back to: the nearest other lance that isn't
-- itself falling back, else the nearest own beacon / dropzone
local function NearestFriendlySpot(teamID, lance, lances, ours, cx, cz)
	local bx, bz, bestDist
	for _, other in ipairs(lances) do
		if other ~= lance and other.lastCX and other.state ~= "fallback" and other.count > 0 then
			local d = Dist2D(cx, cz, other.lastCX, other.lastCZ)
			if not bestDist or d < bestDist then bx, bz, bestDist = other.lastCX, other.lastCZ, d end
		end
	end
	if bx then return bx, bz end
	return NearestOwnSpot(teamID, ours, cx, cz)
end

-- fire coming from something we can't see: charge toward it or get out of its sight
local function LanceRespondUnseen(lance, active, cx, cz, myAlly, ours)
	local frame = Spring.GetGameFrame()
	local attacker = lance.attacker
	if not attacker or frame - (lance.underFire or -99999) >= TAC.UNDER_FIRE_TIME then return false end
	if not Spring.ValidUnitID(attacker) or Spring.GetUnitIsDead(attacker) or Spring.IsUnitInLos(attacker, myAlly) then return false end
	local ax, _, az = Spring.GetUnitPosition(attacker)
	if not ax or Dist2D(cx, cz, ax, az) > 3000 then return false end
	if frame - (lance.respondFrame or -99999) < 5 * 30 then return true end -- already responding
	lance.respondFrame = frame
	ax, az = ClampMap(ax + math.random(-TAC.CHARGE_NOISE, TAC.CHARGE_NOISE), az + math.random(-TAC.CHARGE_NOISE, TAC.CHARGE_NOISE))
	local hp, n = 0, 0
	for unitID in pairs(active) do hp, n = hp + HealthFrac(unitID), n + 1 end
	if n > 0 and hp / n > 0.45 then
		-- healthy enough: run at it so it's inside our guns
		for unitID in pairs(active) do
			if not TAC.InCombat(unitID) and not TAC.MoveVia(unitID, active[unitID], lance.teamID, ax, az, CMD.FIGHT, 250) then
				Spring.GiveOrderToUnit(unitID, CMD.FIGHT, {ax, Spring.GetGroundHeight(ax, az), az}, EMPTY_TABLE)
			end
		end
	else
		-- too beaten up: back away from it toward friends
		local fx, fz = NearestOwnSpot(lance.teamID, ours, cx, cz)
		if fx then
			for unitID in pairs(active) do
				if not TAC.InCombat(unitID) and not TAC.MoveVia(unitID, active[unitID], lance.teamID, fx, fz, CMD.MOVE, 250) then
					Spring.GiveOrderToUnit(unitID, CMD.MOVE, {fx, Spring.GetGroundHeight(fx, fz), fz}, EMPTY_TABLE)
				end
			end
		end
	end
	lance.waypoint, lance.waypointFrame = {x = ax, z = az}, frame
	return true
end

--------------------------------------------------------------------------------
-- JUMP-AWARE NAVIGATION
-- One reachability system for everything the lances do. At game start (and every
-- 10 min) a coarse walkability map is built in the background for each mech move
-- class: every grid cell is tested with Spring.TestMoveOrder, neighbouring cells are
-- joined where a walker can cross between them, and each connected group becomes a
-- numbered region. Two places are walkable for that class only if they share a region.
-- (Spring.RequestPath is NOT used: calling it from this gadget crashed the engine, Dec 2026.)
-- Built on that:
--  * a lance only picks a beacon every member can reach, on foot or by jumping
--  * every order to a jumpjet mech goes through TAC.NavOrder: if the destination is in
--    another region it walks to the best take-off point, jumps across (the arc is
--    checked against the terrain the same way unit_jumpjets checks it) and carries
--    on, chaining hops if one isn't enough. This is also how jumpers get back down.
--  * jump squads: beacons our walkers can't reach get a few jumpers pulled from lances
--  * tactical jumps in combat (TAC.MicroJump) and forward hops on long transits
-- A lance that stalls 45s short of a beacon still marks it unwalkable for its move
-- classes, in case the map is wrong somewhere.
--------------------------------------------------------------------------------
TAC.CMD_JUMP = GG.CustomCommands.GetCmdID("CMD_JUMP")
TAC.SHIFT = {"shift"}
--TAC.DEBUG_JUMP = true -- echo map builds and jump squads (set false once happy)
TAC.NAV_MAX_CELLS = 160 -- the walkability grid is at most this many cells a side
TAC.NAV_MIN_CELL = 48 -- ...and cells are at least this many elmos
TAC.NAV_TESTS_PER_FRAME = 1500 -- GUESS: terrain tests per game frame while a map builds
TAC.NAV_REFRESH = 10 * 60 * 30 -- rebuild the maps every 10 min (craters, deformation)
TAC.WALK_REACH_MULT = 0.85 -- standing this close (x cap radius) to a beacon counts as being at it
TAC.JUMP_RANGE_MARGIN = 0.85 -- plan jumps at this fraction of the jump range
TAC.CLIFF_STUCK_TIME = 10 * 60 * 30 -- a walking lance stalled on a beacon marks it unwalkable for 10 min
TAC.JUMP_SQUAD_MIN = 2 -- GUESS: jumpers sent to an undefended beacon walkers can't reach
TAC.JUMP_SQUAD_MAX = 3 -- GUESS: ...and to a defended one
TAC.JUMP_SQUADS_MAX = 2 -- GUESS: jump squads a team runs at once
TAC.JUMP_WANT = 3 -- GUESS: while such beacons exist, prefer buying jumpers until we have this many
TAC.JUMP_HEAT_OK = 35 -- jump in combat only below this heat % (unit_jumpjets refuses at 50)
TAC.JUMP_HEAT_URGENT = 45 -- ...or below this when escaping
TAC.JUMP_MICRO_MIN = 220 -- GUESS: only jump combat legs longer than this
TAC.JUMP_MICRO_CHANCE = 0.6 -- GUESS: chance a long combat leg is jumped instead of walked
TAC.JUMP_MICRO_GAP = 3 * 30 -- GUESS: extra wait after the jump reload before the next combat jump
TAC.JUMP_HOLD = 3 * 30 -- the combat loop leaves a mech alone this long after ordering a jump
TAC.TRANSIT_HOPS = true -- jumpers hop forward on long moves when cool and nobody is near
TAC.TRANSIT_HEAT_OK = 20
TAC.TRANSIT_CLEAR = 900 -- no visible enemy within this of the mech for a transit hop
TAC.NAV_FAIL_TIME = 20 * 30 -- after finding no jump route to a place, don't look again for 20s
-- Path check: a couple of seconds after a lance mech is sent to a beacon we read the path the
-- engine is actually walking it along (Spring.GetUnitEstimatedPath: reads the unit's own path,
-- requests nothing). The pathfinder ends a path at the closest reachable point when the goal
-- can't be reached, so a path ending outside the capture circle means "not on foot" right away,
-- even where the coarse map was wrong (walls, outposts, narrow ledges). Until the search is done
-- the path is just start->goal, which reads as reachable, so the check can only ever say "no".
TAC.PATH_CHECK_DELAY = 2 * 30 -- read the path this long after the order
TAC.PATH_CHECK_MAX = 20 * 30 -- give up on a check after this long
TAC.pathCheck = {} -- pathCheck[unitID] = {teamID, beaconID, bx, bz, frame}
TAC.pathShort = {} -- pathShort[unitID] = {beaconID, x, z (where its path ends), bx, bz, frame}
TAC.nav = {} -- nav[moveName] = {cell, nx, nz, region = {idx = r}, cells = {r = {idx, ...}}, frame}
TAC.navJob = nil -- {moveName, co} map being built
TAC.navFail = {} -- navFail[unitID] = {x, z, frame}
TAC.cliffStuck = {} -- cliffStuck[teamID][moveName][beaconID] = frame until which it counts as unwalkable
TAC.teamCliffs = {} -- teamCliffs[teamID] = non-allied beacons our walkers can't reach, last lance tick

TAC.MoveName = function(unitDefID)
	local ud = UnitDefs[unitDefID]
	local md = ud and ud.moveDef
	return md and md.name
end

-- movement classes our mechs use (SMALLMECH / LARGEMECH today) and one mech of each
TAC.MechMoves = function()
	if TAC.mechMoves then return TAC.mechMoves end
	local set = {}
	for unitDefID, ud in pairs(UnitDefs) do
		if ud.customParams.baseclass == "mech" then
			local name = TAC.MoveName(unitDefID)
			if name and not set[name] then set[name] = unitDefID end
		end
	end
	TAC.mechMoves = set
	return set
end

-- where our mechs arrive: the dropzone, else the start position
TAC.HomePos = function(teamID)
	local dz = dropZoneIDs[teamID]
	if dz and Spring.ValidUnitID(dz) then
		local x, _, z = Spring.GetUnitPosition(dz)
		if x then return x, z end
	end
	local x, _, z = Spring.GetTeamStartPosition(teamID)
	if x and x > 0 then return x, z end
end

TAC.Passable = function(unitDefID, x, z)
	if x < 16 or z < 16 or x > Game.mapSizeX - 16 or z > Game.mapSizeZ - 16 then return false end
	local ok, res = pcall(Spring.TestMoveOrder, unitDefID, x, Spring.GetGroundHeight(x, z), z, 0, 0, 0, true, false, true)
	return ok and res == true
end

-- builds one move class's map; runs as a coroutine, a slice per frame
TAC.NavBuild = function(moveName, unitDefID)
	local cell = math.max(TAC.NAV_MIN_CELL, math.ceil(math.max(Game.mapSizeX, Game.mapSizeZ) / TAC.NAV_MAX_CELLS))
	local nx, nz = math.floor(Game.mapSizeX / cell), math.floor(Game.mapSizeZ / cell)
	local tests = 0
	local function P(x, z)
		tests = tests + 1
		if tests >= TAC.NAV_TESTS_PER_FRAME then
			tests = 0
			coroutine.yield()
		end
		return TAC.Passable(unitDefID, x, z)
	end
	local pass = {}
	for j = 0, nz - 1 do
		for i = 0, nx - 1 do
			pass[j * nx + i] = P((i + 0.5) * cell, (j + 0.5) * cell)
		end
	end
	-- can a walker cross from one cell centre to the next? test every ~16 elmos (2 map squares)
	local samples = math.max(2, math.ceil(cell / 16))
	local function Cross(x1, z1, x2, z2)
		for s = 1, samples - 1 do
			local f = s / samples
			if not P(x1 + (x2 - x1) * f, z1 + (z2 - z1) * f) then return false end
		end
		return true
	end
	local right, down = {}, {}
	for j = 0, nz - 1 do
		for i = 0, nx - 1 do
			local idx = j * nx + i
			if pass[idx] then
				local x, z = (i + 0.5) * cell, (j + 0.5) * cell
				if i < nx - 1 and pass[idx + 1] then right[idx] = Cross(x, z, x + cell, z) end
				if j < nz - 1 and pass[idx + nx] then down[idx] = Cross(x, z, x, z + cell) end
			end
		end
	end
	local region, cells, nreg = {}, {}, 0
	for idx = 0, nx * nz - 1 do
		if pass[idx] and not region[idx] then
			nreg = nreg + 1
			region[idx] = nreg
			local list, head = {idx}, 1
			while head <= #list do
				local c = list[head]
				head = head + 1
				local i, j = c % nx, math.floor(c / nx)
				if right[c] and not region[c + 1] then region[c + 1] = nreg list[#list + 1] = c + 1 end
				if i > 0 and right[c - 1] and not region[c - 1] then region[c - 1] = nreg list[#list + 1] = c - 1 end
				if down[c] and not region[c + nx] then region[c + nx] = nreg list[#list + 1] = c + nx end
				if j > 0 and down[c - nx] and not region[c - nx] then region[c - nx] = nreg list[#list + 1] = c - nx end
			end
			cells[nreg] = list
		end
		if idx % 5000 == 0 then coroutine.yield() end
	end
	return {cell = cell, nx = nx, nz = nz, region = region, cells = cells, regions = nreg, frame = Spring.GetGameFrame(), circ = {}, links = {}}
end

-- called every frame: builds the maps one move class at a time, refreshes them every NAV_REFRESH
TAC.NavStep = function()
	local job = TAC.navJob
	if not job then
		if not Spring.TestMoveOrder then return end
		local frame = Spring.GetGameFrame()
		for moveName, unitDefID in pairs(TAC.MechMoves()) do
			local nav = TAC.nav[moveName]
			if not nav or frame - nav.frame > TAC.NAV_REFRESH then
				job = {moveName = moveName, started = frame, co = coroutine.create(function() return TAC.NavBuild(moveName, unitDefID) end)}
				TAC.navJob = job
				break
			end
		end
		if not job then return end
	end
	local ok, res = coroutine.resume(job.co)
	if not ok then
		Spring.Echo("SmartBot: walkability map for " .. job.moveName .. " failed: " .. tostring(res))
		TAC.nav[job.moveName] = {frame = Spring.GetGameFrame(), failed = true, cells = {}, region = {}, circ = {}, links = {}, cell = 64, nx = 0, nz = 0}
		TAC.navJob = nil
	elseif coroutine.status(job.co) == "dead" then
		if res.regions == 0 then -- nothing passable at all: terrain test not working here, don't trust it
			res.failed = true
			Spring.Echo("SmartBot: walkability map for " .. job.moveName .. " found no walkable ground; jump routes off, path checks still on")
		end
		TAC.nav[job.moveName] = res
		TAC.navJob = nil
		--if TAC.DEBUG_JUMP then
			--Spring.Echo("SmartBot: walkability map for " .. job.moveName .. ": " .. res.nx .. "x" .. res.nz .. " cells of " .. res.cell
				--.. ", " .. res.regions .. " regions, built in " .. (Spring.GetGameFrame() - job.started) .. " frames")
		--end
	end
end

-- region (number) at a point for this move class; nil if no map yet, false if nowhere walkable nearby
TAC.RegionAt = function(moveName, x, z)
	local nav = moveName and TAC.nav[moveName]
	if not nav or nav.failed or not x then return nil end
	local c, nx, nz = nav.cell, nav.nx, nav.nz
	local i = math.max(0, math.min(nx - 1, math.floor(x / c)))
	local j = math.max(0, math.min(nz - 1, math.floor(z / c)))
	local r = nav.region[j * nx + i]
	if r then return r, nav end
	-- on a slope or an edge: the nearest walkable cell within two cells
	for ring = 1, 2 do
		local best, bd
		for di = -ring, ring do
			for dj = -ring, ring do
				if math.max(math.abs(di), math.abs(dj)) == ring then
					local ii, jj = i + di, j + dj
					if ii >= 0 and jj >= 0 and ii < nx and jj < nz then
						local rr = nav.region[jj * nx + ii]
						local d = di * di + dj * dj
						if rr and (not bd or d < bd) then best, bd = rr, d end
					end
				end
			end
		end
		if best then return best, nav end
	end
	return false, nav
end

-- set of regions with a walkable cell within radius of (x, z); nil if no map yet
TAC.CircleRegions = function(moveName, x, z, radius)
	local nav = moveName and TAC.nav[moveName]
	if not nav or nav.failed then return nil end
	local key = math.floor(x / 16) .. ":" .. math.floor(z / 16) .. ":" .. math.floor(radius)
	local set = nav.circ[key]
	if set then return set end
	set = {}
	local c = nav.cell
	local n = math.ceil(radius / c)
	local ci, cj = math.floor(x / c), math.floor(z / c)
	for di = -n, n do
		for dj = -n, n do
			local ii, jj = ci + di, cj + dj
			if ii >= 0 and jj >= 0 and ii < nav.nx and jj < nav.nz
				and Dist2D((ii + 0.5) * c, (jj + 0.5) * c, x, z) <= radius then
				local r = nav.region[jj * nav.nx + ii]
				if r then set[r] = true end
			end
		end
	end
	if not next(set) then
		local r = TAC.RegionAt(moveName, x, z)
		if r then set[r] = true end
	end
	nav.circ[key] = set
	return set
end

-- does the jump arc from s to g clear the terrain? (same test as unit_jumpjets' Jump())
TAC.JumpClear = function(unitDefID, sx, sz, gx, gz)
	local jd = GG.jumpDefs and GG.jumpDefs[unitDefID]
	if not jd then return false end
	local sy, gy = Spring.GetGroundHeight(sx, sz), Spring.GetGroundHeight(gx, gz)
	local n = math.max(2, math.ceil(Dist2D(sx, sz, gx, gz) / 16))
	for k = 1, n - 1 do
		local t = k / n
		local x, z = sx + (gx - sx) * t, sz + (gz - sz) * t
		if Spring.GetGroundHeight(x, z) - 30 > sy + (gy - sy) * t + (1 - (2 * t - 1) ^ 2) * jd.height then return false end
	end
	return true
end

TAC.CanLand = function(unitDefID, x, z)
	if x < 32 or z < 32 or x > Game.mapSizeX - 32 or z > Game.mapSizeZ - 32 then return false end
	return TAC.Passable(unitDefID, x, z) and Spring.TestBuildOrder(unitDefID, x, Spring.GetGroundHeight(x, z), z, 1) > 0
end

TAC.JumpRange = function(unitID, unitDefID)
	local jd = GG.jumpDefs and GG.jumpDefs[unitDefID]
	if not jd then return nil end
	return ((unitID and Spring.GetUnitRulesParam(unitID, "jumpRange")) or jd.range) * TAC.JUMP_RANGE_MARGIN
end

TAC.JumpReady = function(unitID, heatMax)
	if (Spring.GetUnitRulesParam(unitID, "jump_reload_bar") or 100) < 100 then return false end
	return (Spring.GetUnitRulesParam(unitID, "heat") or 0) < heatMax
end

-- all take-off/landing pairs from region fromR into region toR within range (cached per map build)
TAC.JumpLinks = function(moveName, unitDefID, range, fromR, toR)
	local nav = TAC.nav[moveName]
	local jd = GG.jumpDefs and GG.jumpDefs[unitDefID]
	if not nav or nav.failed or not jd or not fromR or not toR then return EMPTY_TABLE end
	local key = fromR .. ">" .. toR .. ":" .. math.floor(range / 25) .. ":" .. math.floor(jd.height)
	local list = nav.links[key]
	if list then return list end
	list = {}
	local A, B = nav.cells[fromR] or EMPTY_TABLE, nav.cells[toR] or EMPTY_TABLE
	-- walk the smaller region's cells and look across from each
	local small, otherR, flip = A, toR, false
	if #B < #A then small, otherR, flip = B, fromR, true end
	local c, nx, nz = nav.cell, nav.nx, nav.nz
	local stride = math.max(1, math.ceil(#small / 1500))
	for s = 1, #small, stride do
		local idx = small[s]
		local x, z = (idx % nx + 0.5) * c, (math.floor(idx / nx) + 0.5) * c
		local found = 0
		for _, rf in ipairs({0.45, 0.7, 0.95}) do
			for k = 0, 15 do
				local ang = (k / 16 + rf) * 2 * math.pi
				local qx, qz = x + range * rf * math.cos(ang), z + range * rf * math.sin(ang)
				local qi, qj = math.floor(qx / c), math.floor(qz / c)
				if qi >= 0 and qj >= 0 and qi < nx and qj < nz and nav.region[qj * nx + qi] == otherR then
					local ax, az, bx, bz = x, z, qx, qz
					if flip then ax, az, bx, bz = qx, qz, x, z end
					if TAC.CanLand(unitDefID, bx, bz) and TAC.JumpClear(unitDefID, ax, az, bx, bz) then
						list[#list + 1] = {ax, az, bx, bz}
						found = found + 1
						if found >= 3 then break end
					end
				end
			end
				if found >= 3 then break end
		end
		if #list >= 600 then break end -- plenty to choose from
	end
	nav.links[key] = list
	return list
end

-- no single jump will do: walk to the edge of our region nearest the target, then hop
-- greedily toward it (up to 4 hops), until we land somewhere the target is walkable from
TAC.HopChain = function(moveName, unitDefID, range, ur, set, ux, uz, tx, tz, sx, sz, radius)
	local cx, cz = sx, sz -- start point given (where its real path ends): hop from there into the circle
	if not cx then
		local nav = TAC.nav[moveName]
		local cells = nav and nav.cells[ur]
		if not cells then return nil end
		local c, nx = nav.cell, nav.nx
		local bd
		cx, cz = ux, uz
		local stride = math.max(1, math.ceil(#cells / 3000))
		for s = 1, #cells, stride do
			local idx = cells[s]
			local x, z = (idx % nx + 0.5) * c, (math.floor(idx / nx) + 0.5) * c
			local d = Dist2D(x, z, tx, tz)
			if not bd or d < bd then cx, cz, bd = x, z, d end
		end
	end
	local hops = {}
	for _ = 1, 4 do
		local best, bx, bz
		for _, rf in ipairs({0.5, 0.75, 1.0}) do
			for k = 0, 15 do
				local ang = k / 16 * 2 * math.pi
				local qx, qz = cx + range * rf * math.cos(ang), cz + range * rf * math.sin(ang)
				local d = Dist2D(qx, qz, tx, tz)
				if (not best or d < best) and TAC.CanLand(unitDefID, qx, qz) and TAC.JumpClear(unitDefID, cx, cz, qx, qz) then
					best, bx, bz = d, qx, qz
				end
			end
		end
		if not best or best >= Dist2D(cx, cz, tx, tz) - 50 then return nil end -- no progress
		hops[#hops + 1] = {cx, cz, bx, bz}
		if sx then
			if Dist2D(bx, bz, tx, tz) <= radius then return hops end
		else
			local r = TAC.RegionAt(moveName, bx, bz)
			if r and set[r] then return hops end
		end
		cx, cz = bx, bz
	end
	return nil
end

-- Order a jumpjet mech to (tx, tz). Returns false (caller gives the normal order) when it
-- can walk there, we can't tell, or there's no jump route. cmd is the order at the end.
TAC.NavOrder = function(unitID, unitDefID, tx, tz, radius, cmd)
	local range = TAC.JumpRange(unitID, unitDefID)
	if not range then return false end
	local moveName = TAC.MoveName(unitDefID)
	local ux, _, uz = Spring.GetUnitPosition(unitID)
	if not ux then return false end
	local frame = Spring.GetGameFrame()
	radius = radius or 150
	-- its real path to this place stopped short (path check): jump from where the path ends
	local short = TAC.pathShort[unitID]
	if short and frame - short[6] < TAC.CLIFF_STUCK_TIME and Dist2D(short[4], short[5], tx, tz) < radius + 100 then
		local hops = TAC.HopChain(moveName, unitDefID, range, nil, nil, ux, uz, tx, tz, short[2], short[3], radius)
		if hops then
			Spring.GiveOrderToUnit(unitID, CMD_UNIT_CANCEL_TARGET, EMPTY_TABLE, EMPTY_TABLE)
			if Dist2D(ux, uz, short[2], short[3]) > 60 then
				Spring.GiveOrderToUnit(unitID, CMD.MOVE, {short[2], Spring.GetGroundHeight(short[2], short[3]), short[3]}, EMPTY_TABLE)
			end
			for i, h in ipairs(hops) do
				Spring.GiveOrderToUnit(unitID, TAC.CMD_JUMP, {h[3], Spring.GetGroundHeight(h[3], h[4]), h[4]},
					(i == 1 and Dist2D(ux, uz, short[2], short[3]) <= 60) and EMPTY_TABLE or TAC.SHIFT)
			end
			Spring.GiveOrderToUnit(unitID, cmd or CMD.FIGHT, {tx, Spring.GetGroundHeight(tx, tz), tz}, TAC.SHIFT)
			return true
		end
	end
	local ur = TAC.RegionAt(moveName, ux, uz)
	if not ur then return false end
	local set = TAC.CircleRegions(moveName, tx, tz, radius)
	if not set or set[ur] or not next(set) then return false end -- walkable, or nowhere to stand there
	local fail = TAC.navFail[unitID]
	if fail and frame - fail[3] < TAC.NAV_FAIL_TIME and Dist2D(fail[1], fail[2], tx, tz) < 200 then return false end
	local best, bestScore
	for r in pairs(set) do
		for _, l in ipairs(TAC.JumpLinks(moveName, unitDefID, range, ur, r)) do
			local s = Dist2D(ux, uz, l[1], l[2]) + Dist2D(l[3], l[4], tx, tz)
			if not bestScore or s < bestScore then best, bestScore = l, s end
		end
	end
	local hops = best and {best} or TAC.HopChain(moveName, unitDefID, range, ur, set, ux, uz, tx, tz)
	if not hops then
		TAC.navFail[unitID] = {tx, tz, frame}
		return false
	end
	Spring.GiveOrderToUnit(unitID, CMD_UNIT_CANCEL_TARGET, EMPTY_TABLE, EMPTY_TABLE)
	local opts, cx, cz = EMPTY_TABLE, ux, uz
	for _, h in ipairs(hops) do
		if Dist2D(cx, cz, h[1], h[2]) > 60 then
			Spring.GiveOrderToUnit(unitID, CMD.MOVE, {h[1], Spring.GetGroundHeight(h[1], h[2]), h[2]}, opts)
			opts = TAC.SHIFT
		end
		Spring.GiveOrderToUnit(unitID, TAC.CMD_JUMP, {h[3], Spring.GetGroundHeight(h[3], h[4]), h[4]}, opts)
		opts, cx, cz = TAC.SHIFT, h[3], h[4]
	end
	Spring.GiveOrderToUnit(unitID, cmd or CMD.FIGHT, {tx, Spring.GetGroundHeight(tx, tz), tz}, TAC.SHIFT)
	return true
end

-- a jumper on a long walk, cool and alone: hop forward toward (tx, tz), landing somewhere
-- the destination is still walkable from. Returns true if it jumped.
TAC.TransitHop = function(unitID, unitDefID, teamID, tx, tz, radius, cmd)
	if not TAC.TRANSIT_HOPS then return false end
	local range = TAC.JumpRange(unitID, unitDefID)
	if not range or not TAC.JumpReady(unitID, TAC.TRANSIT_HEAT_OK) then return false end
	local ux, _, uz = Spring.GetUnitPosition(unitID)
	if not ux then return false end
	local d = Dist2D(ux, uz, tx, tz)
	if d < range * 1.6 then return false end
	local myAlly = select(6, Spring.GetTeamInfo(teamID))
	if #VisibleEnemiesNear(teamID, myAlly, ux, uz, TAC.TRANSIT_CLEAR) > 0 then return false end
	local moveName = TAC.MoveName(unitDefID)
	local set = TAC.CircleRegions(moveName, tx, tz, radius or 150)
	local base = math.atan2(tz - uz, tx - ux)
	for _, off in ipairs({0, 0.25, -0.25, 0.5, -0.5}) do
		local qx, qz = ux + math.cos(base + off) * range * 0.9, uz + math.sin(base + off) * range * 0.9
		local r = TAC.RegionAt(moveName, qx, qz)
		if (not set or (r and set[r])) and TAC.CanLand(unitDefID, qx, qz) and TAC.JumpClear(unitDefID, ux, uz, qx, qz) then
			Spring.GiveOrderToUnit(unitID, CMD_UNIT_CANCEL_TARGET, EMPTY_TABLE, EMPTY_TABLE)
			Spring.GiveOrderToUnit(unitID, TAC.CMD_JUMP, {qx, Spring.GetGroundHeight(qx, qz), qz}, EMPTY_TABLE)
			Spring.GiveOrderToUnit(unitID, cmd or CMD.FIGHT, {tx, Spring.GetGroundHeight(tx, tz), tz}, TAC.SHIFT)
			return true
		end
	end
	return false
end

-- any move order for a lance mech: jumpers get a jump route (or a transit hop) when it helps
TAC.MoveVia = function(unitID, unitDefID, teamID, x, z, cmd, radius)
	unitDefID = unitDefID or Spring.GetUnitDefID(unitID)
	if not unitDefID or not UnitDefs[unitDefID].customParams.jumpjets then return false end
	return TAC.NavOrder(unitID, unitDefID, x, z, radius, cmd) or TAC.TransitHop(unitID, unitDefID, teamID, x, z, radius, cmd)
end

-- Combat jump: called when the combat loop picks a new leg to (px, pz). Jumps it instead of
-- walking when the leg is long, the jets are ready and the mech is cool enough; always when
-- escaping. Returns the landing point if it jumped.
TAC.MicroJump = function(unitID, unitDefID, st, ux, uz, px, pz, frame, urgent)
	if frame < (st.nextJump or 0) then return nil end
	local range = TAC.JumpRange(unitID, unitDefID)
	if not range or not TAC.JumpReady(unitID, urgent and TAC.JUMP_HEAT_URGENT or TAC.JUMP_HEAT_OK) then return nil end
	local len = Dist2D(ux, uz, px, pz)
	if len < TAC.JUMP_MICRO_MIN then return nil end
	if not urgent and math.random() > TAC.JUMP_MICRO_CHANCE then return nil end
	local f = math.min(1, range / len)
	for _, nudge in ipairs({0, 0.15, -0.15, 0.3, -0.3}) do
		local ang = math.atan2(pz - uz, px - ux) + nudge
		local qx, qz = ClampMap(ux + math.cos(ang) * len * f, uz + math.sin(ang) * len * f)
		if TAC.CanLand(unitDefID, qx, qz) and TAC.JumpClear(unitDefID, ux, uz, qx, qz) then
			Spring.GiveOrderToUnit(unitID, TAC.CMD_JUMP, {qx, Spring.GetGroundHeight(qx, qz), qz}, EMPTY_TABLE)
			st.jumpUntil = frame + TAC.JUMP_HOLD
			st.nextJump = frame + ((Spring.GetUnitRulesParam(unitID, "jumpReload") or 10) * 30) + TAC.JUMP_MICRO_GAP
			return qx, qz
		end
	end
	return nil
end

-- can this mech get into the beacon's capture circle: "walk", "jump" or nil
TAC.UnitReach = function(teamID, unitID, unitDefID, beacon)
	local moveName = TAC.MoveName(unitDefID)
	if not moveName then return "walk" end
	local x, z
	if unitID then
		local _
		x, _, z = Spring.GetUnitPosition(unitID)
	end
	if not x then x, z = TAC.HomePos(teamID) end
	local s = TAC.cliffStuck[teamID] and TAC.cliffStuck[teamID][moveName]
	local stuck = s and s[beacon.id] and s[beacon.id] > Spring.GetGameFrame()
	local ur = TAC.RegionAt(moveName, x, z)
	local set = TAC.CircleRegions(moveName, beacon.x, beacon.z, BeaconCapRadius(beacon.id) * TAC.WALK_REACH_MULT)
	local jumper = UnitDefs[unitDefID].customParams.jumpjets
	if not ur or not set then -- no map yet: old behaviour, unless a lance already stalled there
		if stuck then return jumper and "jump" or nil end
		return "walk"
	end
	if not next(set) then return nil end -- nowhere in the circle a mech of this class can stand
	if set[ur] and not stuck then return "walk" end
	if jumper then
		if stuck and set[ur] then return "jump" end -- the map says walkable but the lance couldn't: try the jets
		local range = TAC.JumpRange(unitID, unitDefID)
		for r in pairs(set) do
			if #TAC.JumpLinks(moveName, unitDefID, range, ur, r) > 0 then return "jump" end
		end
	end
	return nil
end

TAC.LanceCanTake = function(lance, beacon)
	for unitID, unitDefID in pairs(lance.members) do
		if not TAC.UnitReach(lance.teamID, unitID, unitDefID, beacon) then return false end
	end
	return true
end

-- a beacon some kind of walking mech can't reach from our dropzone
TAC.IsCliff = function(teamID, beacon)
	for _, unitDefID in pairs(TAC.MechMoves()) do
		if TAC.UnitReach(teamID, nil, unitDefID, beacon) ~= "walk" then return true end
	end
	return false
end

-- a walking lance stalled short of a beacon: treat it as unwalkable for the classes in that lance
TAC.MarkCliff = function(teamID, lance, beaconID)
	local byTeam = TAC.cliffStuck[teamID] or {}
	TAC.cliffStuck[teamID] = byTeam
	for _, unitDefID in pairs(lance.members) do
		local name = TAC.MoveName(unitDefID)
		if name then
			byTeam[name] = byTeam[name] or {}
			byTeam[name][beaconID] = Spring.GetGameFrame() + TAC.CLIFF_STUCK_TIME
		end
	end
end

TAC.MarkCliffMove = function(teamID, moveName, beaconID)
	if not moveName then return end
	local byTeam = TAC.cliffStuck[teamID] or {}
	TAC.cliffStuck[teamID] = byTeam
	byTeam[moveName] = byTeam[moveName] or {}
	byTeam[moveName][beaconID] = Spring.GetGameFrame() + TAC.CLIFF_STUCK_TIME
end

-- read the paths of mechs recently sent to beacons (see PATH_CHECK_DELAY above)
TAC.CheckPaths = function(teamID)
	if not Spring.GetUnitEstimatedPath then return end
	local frame = Spring.GetGameFrame()
	for unitID, c in pairs(TAC.pathCheck) do
		if c[1] == teamID then
			local age = frame - c[5]
			if age > TAC.PATH_CHECK_MAX or not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID) then
				TAC.pathCheck[unitID] = nil
			elseif age >= TAC.PATH_CHECK_DELAY then
				local ok, pts = pcall(Spring.GetUnitEstimatedPath, unitID)
				if ok and type(pts) == "table" and #pts >= 2 then
					local last = pts[#pts]
					local capR = Spring.ValidUnitID(c[2]) and BeaconCapRadius(c[2]) or DEFAULT_CAP_RADIUS
					if Dist2D(last[1], last[3], c[3], c[4]) > capR * TAC.WALK_REACH_MULT + 32 then
						-- its path stops short: this mech can't walk into that beacon's circle
						local unitDefID = Spring.GetUnitDefID(unitID)
						local moveName = TAC.MoveName(unitDefID)
						local known = moveName and TAC.cliffStuck[teamID] and TAC.cliffStuck[teamID][moveName]
						known = known and known[c[2]] and known[c[2]] > frame
						TAC.MarkCliffMove(teamID, moveName, c[2])
						TAC.pathShort[unitID] = {c[2], last[1], last[3], c[3], c[4], frame}
						local lance = unitLance[unitID]
						if lance then lance.waypoint = nil end -- re-plan on this tick
						--if TAC.DEBUG_JUMP and not known then
							--Spring.Echo("SmartBot: path check: " .. (UnitDefs[unitDefID] and UnitDefs[unitDefID].name or "?") .. " can't walk to beacon "
								--.. c[2] .. " (path ends " .. math.floor(Dist2D(last[1], last[3], c[3], c[4])) .. " short)")
						--end
					end
					if #pts > 2 then TAC.pathCheck[unitID] = nil end -- a real path was read: done
				end
			end
		end
	end
end

TAC.HasJumper = function(lance)
	for _, unitDefID in pairs(lance.members) do
		if UnitDefs[unitDefID].customParams.jumpjets then return true end
	end
	return false
end

-- Pull jumpjet mechs out of lances into a squad for each beacon our walkers can't reach.
TAC.AssignJumpSquads = function(teamID, lances, targets, myAlly)
	local cliffs = {}
	for _, beacon in ipairs(targets) do
		if not IsUnreachable(teamID, beacon.id) and TAC.IsCliff(teamID, beacon) then cliffs[#cliffs + 1] = beacon end
	end
	TAC.teamCliffs[teamID] = #cliffs
	local squads, covered = 0, {}
	for _, lance in ipairs(lances) do
		if lance.jumpSquad and #cliffs == 0 and not lance.target then
			lance.jumpSquad = nil -- nothing left only jumpers can reach: an ordinary lance again
		end
		if lance.jumpSquad and lance.count > 0 then squads = squads + 1 end
		if lance.target and (lance.state == "attack" or lance.state == "hold") then covered[lance.target] = true end
	end
	if #cliffs == 0 then return end
	local hx, hz = TAC.HomePos(teamID)
	if hx then
		table.sort(cliffs, function(a, b) return Dist2D(hx, hz, a.x, a.z) < Dist2D(hx, hz, b.x, b.z) end)
	end
	for _, beacon in ipairs(cliffs) do
		if squads >= TAC.JUMP_SQUADS_MAX then return end
		if not covered[beacon.id] then
			local defenders = #VisibleEnemiesNear(teamID, myAlly, beacon.x, beacon.z, BeaconCapRadius(beacon.id) * THREAT_RADIUS_MULT)
			local want = defenders > 0 and TAC.JUMP_SQUAD_MAX or TAC.JUMP_SQUAD_MIN
			local cands = {}
			if defenders <= TAC.JUMP_SQUAD_MAX then -- don't feed a squad into a fortress
				for _, lance in ipairs(lances) do
					if not lance.jumpSquad and (lance.state == "attack" or lance.state == "hold" or lance.state == "forming") then
						for unitID, unitDefID in pairs(LanceActiveMembers(lance)) do
							if UnitDefs[unitDefID].customParams.jumpjets and not TAC.InCombat(unitID) and HealthFrac(unitID) > 0.5
								and not TAC.Crippled(unitID, unitDefID) and TAC.UnitReach(teamID, unitID, unitDefID, beacon) then
								local x, _, z = Spring.GetUnitPosition(unitID)
								if x then cands[#cands + 1] = {id = unitID, defID = unitDefID, d = Dist2D(x, z, beacon.x, beacon.z)} end
							end
						end
					end
				end
			end
			if #cands > 0 and (defenders == 0 or #cands >= 2) then
				table.sort(cands, function(a, b) return a.d < b.d end)
				local squad = NewLance(teamID)
				squad.state, squad.target, squad.flank, squad.jumpSquad = "attack", beacon.id, 0, true
				for i = 1, math.min(want, #cands) do
					local c = cands[i]
					LanceRemoveUnit(c.id)
					squad.members[c.id] = c.defID
					squad.count = squad.count + 1
					unitLance[c.id] = squad
				end
				table.insert(lances, squad)
				squads = squads + 1
				covered[beacon.id] = true
				--if TAC.DEBUG_JUMP then
					--Spring.Echo("SmartBot: team " .. teamID .. " sends " .. squad.count .. " jumpjet mech(s) to beacon " .. beacon.id
						--.. " (walkers can't reach it)" .. (defenders > 0 and (", " .. defenders .. " defenders") or ""))
				--end
			end
		end
	end
end

-- while beacons only jumpers can reach are about and we have few jumpers, lean purchases toward them
TAC.WantJumpers = function(teamID)
	if (TAC.teamCliffs[teamID] or 0) == 0 then return false end
	local n = 0
	for _, lance in ipairs(teamLances[teamID] or EMPTY_TABLE) do
		for _, unitDefID in pairs(lance.members) do
			if UnitDefs[unitDefID].customParams.jumpjets then n = n + 1 end
		end
	end
	return n < TAC.JUMP_WANT
end

local function UpdateTeamLances(teamID)
	local lances = teamLances[teamID]
	if not lances then return end
	local frame = Spring.GetGameFrame()
	local persona = GetPersona(teamID)
	teamMomentum[teamID] = (teamMomentum[teamID] or 0) * MOMENTUM_DECAY
	local momentum = teamMomentum[teamID]
	local pressing = momentum > 0.4 -- GUESS

	-- launch a partial forming lance if it has waited long enough
	local forming = teamFormingLance[teamID]
	if forming then
		local waited = frame - forming.formedFrame
		local waitMult = persona.formWait * (pressing and 0.5 or 1)
		if (forming.count >= 2 and waited > LANCE_FORM_WAIT * waitMult) or (forming.count >= 1 and waited > LANCE_FORM_WAIT_SOLO * waitMult) then
			teamFormingLance[teamID] = nil
			forming.state = "attack"
			forming.target = nil
		end
	end

	-- drop empty lances, merge lone survivors
	for i = #lances, 1, -1 do
		local lance = lances[i]
		LanceActiveMembers(lance) -- prunes dead members
		if lance.count <= 0 then
			if teamFormingLance[teamID] == lance then teamFormingLance[teamID] = nil end
			table.remove(lances, i)
		elseif lance.count == 1 and lance.state ~= "forming" and #lances > 1 and not (lance.jumpSquad and lance.target) then
			MergeLoneMech(teamID, lance, lances)
			if lance.count <= 0 then table.remove(lances, i) end
		end
	end

	local ours, targets, myAlly = GetBeaconsFor(teamID)
	local threatened = GetThreatenedBeacons(teamID, ours, myAlly)

	UpdateScout(teamID, targets, ours)

	-- momentum: after a run of losses, pull back and regroup for a while
	if momentum < persona.regroupAt and not (teamRegroupUntil[teamID] and frame < teamRegroupUntil[teamID] + REGROUP_TIME) then
		teamRegroupUntil[teamID] = frame + REGROUP_TIME
		for _, lance in ipairs(lances) do
			if lance.state == "attack" or lance.state == "hold" then
				lance.state, lance.target, lance.waypoint = "regroup", nil, nil
			end
		end
	end

	-- assign defenders: nearest free lance to each threatened beacon, capped by personality
	local deployed = 0
	for _, lance in ipairs(lances) do
		if lance.state ~= "forming" then deployed = deployed + 1 end
	end
	local defendShare = persona.defendShare * (pressing and 0.5 or 1)
	local maxDefenders = math.max(1, math.floor(deployed * defendShare + 0.5))
	local defending = {}
	for _, lance in ipairs(lances) do
		if lance.state == "defend" then
			-- keep defending while that beacon is still under threat
			local still = false
			for _, beacon in ipairs(threatened) do
				if beacon.id == lance.target then still = true end
			end
			if still then
				defending[lance.target] = true
			else
				-- held it: strike back toward where they came from instead of wandering off
				local bx, _, bz
				if lance.target and Spring.ValidUnitID(lance.target) then bx, _, bz = Spring.GetUnitPosition(lance.target) end
				if bx then lance.counter = {x = bx, z = bz, untilFrame = frame + TAC.COUNTER_TIME} end
				lance.state, lance.target, lance.waypoint, lance.progressDist = "attack", nil, nil, nil
			end
		end
	end
	local numDefending = 0
	for _ in pairs(defending) do numDefending = numDefending + 1 end
	for _, beacon in ipairs(threatened) do
		if numDefending >= maxDefenders then break end
		if not defending[beacon.id] then
			local best, bestDist
			for _, lance in ipairs(lances) do
				if lance.state == "attack" or lance.state == "hold" or lance.state == "regroup" then
					local cx, cz = LanceCentre(LanceActiveMembers(lance))
					if cx then
						local d = Dist2D(cx, cz, beacon.x, beacon.z)
						if not bestDist or d < bestDist then best, bestDist = lance, d end
					end
				end
			end
			if best then
				best.state, best.target, best.waypoint, best.flank = "defend", beacon.id, nil, 0
				defending[beacon.id] = true
				numDefending = numDefending + 1
			end
		end
	end

	-- beacons our walkers can't reach: read fresh paths, then send jumpjet mechs
	TAC.CheckPaths(teamID)
	TAC.AssignJumpSquads(teamID, lances, targets, myAlly)

	-- which lances are in a fight right now (from what they reported last tick)
	local fights = {}
	for _, lance in ipairs(lances) do
		if lance.state ~= "forming" and lance.lastCX and lance.count > 0
			and (lance.focus or frame - (lance.underFire or -99999) < TAC.UNDER_FIRE_TIME) then
			fights[#fights + 1] = lance
		end
	end

	-- move every lance
	for _, lance in ipairs(lances) do
		CheckRetreats(teamID, lance, ours)
		local active = LanceActiveMembers(lance)
		local cx, cz = LanceCentre(active)
		if cx then
			lance.lastCX, lance.lastCZ = cx, cz
		end
		if cx and lance.state == "forming" then
			LanceFocusFire(lance, active, cx, cz, myAlly) -- defend the dropzone while gathering
		elseif cx then
			-- outgunned: disengage as a group toward friends, then try again
			if lance.state ~= "fallback" and lance.state ~= "regroup" then
				local counterBonus = (lance.counter and frame < lance.counter.untilFrame) and TAC.COUNTER_MOMENTUM or 0
				local plan = AssessLance(lance, active, cx, cz, myAlly, persona, momentum + (pressing and 0.3 or 0) + counterBonus)
				if plan == "break" then
					lance.state, lance.fallbackUntil, lance.target, lance.focus, lance.assist = "fallback", frame + TAC.FALLBACK_TIME, nil, nil, nil
					local fx, fz = NearestFriendlySpot(teamID, lance, lances, ours, cx, cz)
					if fx then
						for unitID, unitDefID in pairs(active) do
							local jx
							if UnitDefs[unitDefID].customParams.jumpjets then -- jump clear first if the jets are ready
								local ux, _, uz = Spring.GetUnitPosition(unitID)
								if ux then jx = TAC.MicroJump(unitID, unitDefID, TAC.MicroState(unitID), ux, uz, fx, fz, frame, true) end
							end
							if jx then
								Spring.GiveOrderToUnit(unitID, CMD.MOVE, {fx, Spring.GetGroundHeight(fx, fz), fz}, TAC.SHIFT)
							elseif not TAC.MoveVia(unitID, unitDefID, teamID, fx, fz, CMD.MOVE, 250) then
								Spring.GiveOrderToUnit(unitID, CMD.MOVE, {fx, Spring.GetGroundHeight(fx, fz), fz}, EMPTY_TABLE)
							end
						end
					end
					lance.waypoint, lance.waypointFrame = {x = fx or cx, z = fz or cz}, frame
				end
			end
			if lance.state == "fallback" and frame >= (lance.fallbackUntil or 0) then
				lance.state, lance.waypoint, lance.progressDist = "attack", nil, nil
			end

			-- regroup: gather at the nearest own beacon until the regroup window ends
			if lance.state == "regroup" then
				if frame >= (teamRegroupUntil[teamID] or 0) then
					lance.state, lance.target = "attack", nil
				else
					local rx, rz = NearestOwnSpot(teamID, ours, cx, cz)
					if rx and LanceWaypointReached(lance, active) and Dist2D(cx, cz, rx, rz) > LANCE_GATHER_RADIUS then
						lance.flank = 0
						OrderLanceTo(lance, active, cx, cz, rx, rz)
					end
					LanceFocusFire(lance, active, cx, cz, myAlly)
				end
			end

			-- assist: a lance not in a fight goes to help a nearby lance that is
			if (lance.state == "attack" or lance.state == "hold") and not lance.focus
				and frame - (lance.underFire or -99999) >= TAC.UNDER_FIRE_TIME then
				for _, other in ipairs(fights) do
					if other ~= lance and other.state ~= "fallback" and Dist2D(cx, cz, other.lastCX, other.lastCZ) < TAC.ASSIST_RADIUS then
						lance.state, lance.assist, lance.waypoint = "assist", other, nil
						break
					end
				end
			end
			if lance.state == "assist" then
				local other = lance.assist
				local stillFighting = other and other.count > 0 and other.lastCX and other.state ~= "fallback"
					and (other.focus or frame - (other.underFire or -99999) < TAC.UNDER_FIRE_TIME)
				if not stillFighting then
					lance.state, lance.assist, lance.waypoint, lance.progressDist = "attack", nil, nil, nil
				else
					local engaged = LanceFocusFire(lance, active, cx, cz, myAlly)
					if not engaged and (LanceWaypointReached(lance, active) or frame - (lance.waypointFrame or 0) > 10 * 30) then
						lance.flank = 0
						OrderLanceTo(lance, active, cx, cz, other.lastCX, other.lastCZ)
					end
				end
			end

			-- validate current target
			local target
			if lance.target and Spring.ValidUnitID(lance.target) then
				local x, _, z = Spring.GetUnitPosition(lance.target)
				target = {id = lance.target, x = x, z = z}
			end
			if lance.state == "attack" and target and Spring.GetUnitAllyTeam(target.id) == myAlly then
				-- we took it: hold a moment so it can be outposted / defended, then move on
				lance.state, lance.holdUntil = "hold", frame + (pressing and 0 or LANCE_HOLD_TIME)
			end
			if lance.state ~= "attack" then lance.blockers = nil end
			if lance.state == "hold" and frame >= (lance.holdUntil or 0) then
				lance.state, lance.target, target = "attack", nil, nil
			end
			if lance.state == "attack" and target and not TAC.LanceCanTake(lance, target) then
				lance.target, lance.waypoint, lance.progressDist, target = nil, nil, nil, nil -- a member can't get there after all
			end
			if lance.state == "attack" and not target then
				local beacon = PickAttackTarget(lance, cx, cz, targets, lances, myAlly)
				if beacon then
					lance.target, lance.waypoint, lance.progressDist, lance.blockers = beacon.id, nil, nil, nil
					target = beacon
					-- flanking: if another lance already has this target, come in from a side
					local others = 0
					for _, other in ipairs(lances) do
						if other ~= lance and other.target == beacon.id and other.state == "attack" then others = others + 1 end
					end
					lance.flank = (others == 0) and 0 or ((others % 2 == 1) and 1 or -1)
				end
			end

			if lance.state == "attack" or lance.state == "defend" or lance.state == "hold" then
				-- shoot first: shared target, or whoever is shooting at us
				local engaged = LanceFocusFire(lance, active, cx, cz, myAlly) or LanceRespondUnseen(lance, active, cx, cz, myAlly, ours) or lance.microEngaged
				if target and lance.state ~= "hold" then
					local capR = BeaconCapRadius(target.id)
					local d = Dist2D(cx, cz, target.x, target.z)
					-- closing on an enemy beacon: what blocks the capture is fair game for every mech (combat loop
					-- weighs them), and becomes the lance's shared target whenever no enemy mech is the focus
					lance.blockers = nil
					if lance.state == "attack" and d < capR * TAC.CLEAR_RADIUS_MULT then
						local list = CapBlockers(target.id, target.x, target.z, myAlly)
						if #list > 0 then
							lance.blockers = {}
							for _, b in ipairs(list) do
								local bud = UnitDefs[Spring.GetUnitDefID(b) or -1]
								lance.blockers[b] = (bud and bud.canMove) and 0.4 or 1 -- outposts get the full pull
							end
							local f = lance.focus
							local fud = f and Spring.ValidUnitID(f) and UnitDefs[Spring.GetUnitDefID(f) or -1]
							if not (fud and fud.canMove) then
								engaged = LanceClearBlockers(lance, active, target, cx, cz, myAlly) or engaged
							end
						end
					end
					if not engaged and LanceWaypointReached(lance, active) then
						OrderLanceTo(lance, active, cx, cz, target.x, target.z, target.id)
					end
					-- can't get there? give up on this beacon for a while and pick another
					if lance.state == "attack" then
						if engaged then
							lance.progressFrame = frame
						elseif not lance.progressDist or d < lance.progressDist - TAC.STUCK_MIN_PROGRESS then
							lance.progressDist, lance.progressFrame = d, frame
						elseif frame - (lance.progressFrame or frame) > TAC.STUCK_CHECK_TIME and d > capR * 1.05 then -- was 1.5: lances clumped at a cliff foot just outside the circle never counted as stuck
							local allJump = true
							for _, udid in pairs(lance.members) do
								if not UnitDefs[udid].customParams.jumpjets then allJump = false end
							end
							if lance.jumpSquad or allJump then
								MarkUnreachable(teamID, target.id) -- even jumping didn't get us there
							else
								TAC.MarkCliff(teamID, lance, target.id) -- walkers can't: leave it to a jump squad
							end
							lance.target, lance.waypoint, lance.progressDist = nil, nil, nil
						end
					end
				elseif not target and lance.state == "attack" and not engaged then
					-- nothing left to take: hunt the nearest enemy
					local unitID = next(active)
					local enemyID = unitID and Spring.GetUnitNearestEnemy(unitID, 99999, true)
					if enemyID and LanceWaypointReached(lance, active) then
						local ex, _, ez = Spring.GetUnitPosition(enemyID)
						if ex then OrderLanceTo(lance, active, cx, cz, ex, ez) end
					end
				end
			end
		end
	end
end

-- every 0.5s: each lance mech near an enemy runs its own combat loop
local function UpdateTeamMicro(teamID)
	local frame = Spring.GetGameFrame()
	local myAlly = select(6, Spring.GetTeamInfo(teamID))
	for _, lance in ipairs(teamLances[teamID] or EMPTY_TABLE) do
		local any = false
		for unitID, unitDefID in pairs(LanceActiveMembers(lance)) do
			if lance.state == "fallback" then
				local st = micro[unitID]
				if st and st.engaged then -- disengaging as a group: let the fallback order stand
					st.engaged, st.target, st.leg, st.cooling = false, nil, nil, false
					TAC.SetFire(unitID, st, false)
				end
			elseif TAC.MicroMech(lance, unitID, unitDefID, myAlly, frame) then
				any = true
			end
		end
		lance.microEngaged = any
	end
end

-- a member went idle: force its lance to re-issue orders on the next tick.
-- Returns true if the lance layer owns this mech (forming lances just wait).
local function LanceUnitIdle(unitID)
	local lance = unitLance[unitID]
	if lance then
		lance.waypoint = nil
		lance.focus = nil
		return true
	end
	for _, scoutID in pairs(teamScout) do
		if scoutID == unitID then return true end -- the scout picks its next point on the tick
	end
	if beaconGuards[unitID] then return true end -- stays put on its beacon
	return false
end

-- a mech came out of a dropship or mech bay: rejoin its old lance or join the forming one
local function LanceUnitReady(unitID, unitDefID, teamID)
	retreating[unitID] = nil
	if (tonumber(UnitDefs[unitDefID].customParams.speed) or 999) < SLOW_SPEED then
		-- too slow to keep up with anyone: guard the nearest beacon we own
		beaconGuards[unitID] = true
		local x, _, z = Spring.GetUnitPosition(unitID)
		local ours = GetBeaconsFor(teamID)
		local gx, gz = NearestOwnSpot(teamID, ours, x, z)
		if gx then
			Spring.GiveOrderToUnit(unitID, CMD.FIGHT, {gx, Spring.GetGroundHeight(gx, gz), gz}, EMPTY_TABLE)
		end
		return
	end
	local lance = unitLance[unitID]
	if lance and lance.count > 0 then
		lance.waypoint = nil
	else
		LanceAddUnit(unitID, unitDefID, teamID)
	end
end

-- momentum and intel bookkeeping, called from UnitDestroyed / UnitGiven
local function LanceOnUnitDestroyed(unitID, unitDefID, teamID, attackerTeam)
	TAC.pathCheck[unitID], TAC.pathShort[unitID], TAC.navFail[unitID] = nil, nil, nil
	retreating[unitID] = nil
	micro[unitID] = nil
	beaconGuards[unitID] = nil
	for _, seen in pairs(enemySeen) do seen[unitID] = nil end
	local ud = UnitDefs[unitDefID]
	if not ud or ud.customParams.baseclass ~= "mech" then return end
	if AI_TEAMS[teamID] then MomentumChange(teamID, -MOMENTUM_LOSS) end
	if attackerTeam and AI_TEAMS[attackerTeam] and not Spring.AreTeamsAllied(teamID, attackerTeam) then
		MomentumChange(attackerTeam, MOMENTUM_KILL)
	end
end

-- a lance member took damage: remember it's in a fight and who's shooting
local function LanceOnUnitDamaged(unitID, unitTeam, attackerID, attackerTeam)
	if attackerTeam and not Spring.AreTeamsAllied(unitTeam, attackerTeam) and unitLance[unitID] then
		local st = TAC.MicroState(unitID)
		st.hitFrame = Spring.GetGameFrame() -- this mech starts moving
		if attackerID then st.hitBy = attackerID end
	end
	local lance = unitLance[unitID]
	if not lance or not attackerTeam or Spring.AreTeamsAllied(unitTeam, attackerTeam) then return end
	lance.underFire = Spring.GetGameFrame()
	if attackerID then lance.attacker = attackerID end
end

local function LanceOnUnitGiven(unitID, unitDefID, newTeam, oldTeam)
	if unitDefID ~= BEACON_ID then return end
	if AI_TEAMS[newTeam] then MomentumChange(newTeam, MOMENTUM_BEACON) end
	if AI_TEAMS[oldTeam] then MomentumChange(oldTeam, -MOMENTUM_BEACON) end
end
--------------------------------------------------------------------------------
-- END LANCE COMBAT LAYER
--------------------------------------------------------------------------------

-- STRATEGIC OUTPOST PLACEMENT ---------------------------------------------------------------
-- Every one of our beacons gets a "frontness" from 0 (safe rear) to 1 (front line): how close it is to
-- enemy-held beacons (neutral ones count as half a threat), ranked against our other beacons and also
-- measured in absolute distance, plus a bump if enemies are at the beacon right now.
-- Each outpost type then scores the beacon by its role:
--   front line (defence):       Garrison, Turret Control
--   near the front (support):   Mech Bay, Sensor, EWAR, Artillery, Vehicle Pad
--   deep rear (protect these):  Aircon, C3 Array, Uplink, Cruise Missile Launcher
-- All values here are GUESSES to tune in playtests. Functions live in TAC to stay under the 200-local limit.
TAC.FRONT_NEAR = 1500 -- an enemy beacon this close makes ours fully front line
TAC.FRONT_FAR_MIN = 5000 -- ...and this far (or half the map diagonal if bigger) makes it fully rear
TAC.NEUTRAL_DIST_MULT = 1.6 -- neutral beacons count as if this much further away than enemy ones
TAC.FRONT_THREAT_BONUS = 0.35 -- added to frontness while enemies are at the beacon
TAC.ARTY_REACH = 7500 * 0.9 -- Long Tom range 7500: only worth it if an enemy beacon is in reach
TAC.LAUNCHER_REACH = 13000 * 0.95 -- cruise missile range 13000
TAC.SENSOR_USEFUL = 4500 -- sensor/EWAR radar 2500: further than this from the enemy they see/jam little
--TAC.DEBUG_OUTPOSTS = false -- true: echo each outpost choice with the beacon's frontness

-- SPENDING: mechs come first. Outposts, outpost upgrades, turrets and (Regular) cruise missiles only spend
-- C-Bills above what the next wave of mechs needs, outposts are capped by army size, and a destroyed
-- outpost isn't replaced for a while. All GUESSES to tune.
TAC.OUTPOST_BASE = 3 -- outposts allowed with no army at all (the dropzone's opening three)
TAC.OUTPOSTS_PER_MECH = 0.5 -- plus one more for every two mechs on the field
TAC.OPENING_TIME = 3 * 60 * 30 -- the dropzone's first outposts in the opening 3 minutes skip the reserve
TAC.REBUILD_DELAY = 180 * 30 -- wait 3 minutes before re-outposting a point whose outpost was destroyed
TAC.beaconRebuildFrame = {} -- beaconRebuildFrame[beaconID] = frame before which we don't outpost it

-- C-Bills kept back for the next wave: same size of wave Spam saves for, none if there are no mech slots free
TAC.MechReserve = function(teamID)
	local slots = GG.TeamSlotsRemaining(teamID) or 0
	if slots <= 0 then return 0 end
	local side = GG.teamSide[teamID]
	local mechs = side and sideMechs[side]
	if not mechs or #mechs == 0 then return 0 end
	local reserve = math.min(slots, LANCE_SIZE) * UnitDefs[mechs[math.ceil(#mechs / 2)]].metalCost
	if difficulty > 1 then reserve = reserve * 0.5 end -- Banker/Veteran get 1500 per mech ordered on top
	return reserve
end

TAC.SpareCBills = function(teamID)
	return GG.GetTeamResource(teamID, "cbills") - TAC.MechReserve(teamID)
end

-- OPENING: no outposts at all until the dropship with our first mechs has been called. Each beacon takes one
-- dropship at a time, so an outpost ordered with the first mechs used to land before them and keep them waiting.
TAC.firstMechsSent = {} -- firstMechsSent[teamID] = true
TAC.AwaitsFirstMechs = function(teamID)
	if TAC.firstMechsSent[teamID] then return false end
	if Spring.GetTeamRulesParam(teamID, "STATUS") == 1 -- outpost_dropZone: the dropship is on its way
	or (teamMechCounts[teamID] or 0) > 0 or (GG.TeamSlotsRemaining(teamID) or 0) <= 0 then
		TAC.firstMechsSent[teamID] = true
		return false
	end
	return true
end

-- outposts we own plus ones ordered and on their way
TAC.OutpostTotal = function(teamID)
	local total = 0
	for _, count in pairs(teamOutpostCounts[teamID] or EMPTY_TABLE) do total = total + count end
	for pointID in pairs(TAC.orderedOutposts) do
		local outpostID = GG.outpostIDs[pointID]
		local name, team = TAC.PointOutpostType(pointID)
		if team == teamID and type(outpostID) ~= "number" then total = total + 1 end
	end
	return total
end

TAC.Bell = function(f, centre, width)
	local d = (f - centre) / width
	return math.max(0, 1 - d * d)
end

TAC.OUTPOST_ROLES = { -- weight = function(f, info) for frontness f and beacon info
	OUTPOST_GARRISON      = function(f, info) return 2.0 * f * f * (info.threatened and 2 or 1) end,
	OUTPOST_TURRETCONTROL = function(f, info) return 1.6 * f * f * (info.threatened and 1.5 or 1) end,
	OUTPOST_MECHBAY       = function(f, info) return 1.5 * TAC.Bell(f, 0.6, 0.4) * (info.typeCounts.OUTPOST_MECHBAY == 0 and 2 or 1) end,
	OUTPOST_SENSOR        = function(f, info) return 1.0 * TAC.Bell(f, 0.7, 0.3) * (info.dEnemy <= TAC.SENSOR_USEFUL and 1 or 0.2) end,
	OUTPOST_EWAR          = function(f, info) return 0.9 * TAC.Bell(f, 0.7, 0.3) * (info.dEnemy <= TAC.SENSOR_USEFUL and 1 or 0.2) end,
	OUTPOST_ARTILLERY     = function(f, info) return info.dEnemyBeacon <= TAC.ARTY_REACH and 1.2 * TAC.Bell(f, 0.6, 0.35) or 0 end,
	OUTPOST_VEHICLEPAD    = function(f, info) return 1.0 * TAC.Bell(f, 0.65, 0.35) end,
	OUTPOST_AIRCON        = function(f, info) return 1.3 * (1 - f) ^ 2 end,
	OUTPOST_UPLINK        = function(f, info) return 1.3 * (1 - f) ^ 2 end,
	OUTPOST_LAUNCHER      = function(f, info) return info.dEnemyBeacon <= TAC.LAUNCHER_REACH and 1.0 * (1 - f) ^ 2 or 0 end,
	OUTPOST_C3ARRAY       = function(f, info)
		-- more mechs than command capacity: C3 is urgent, but still placed as far back as we can
		if info.needC3 then return 4 * (1 - f) + 0.5 end
		return 1.0 * (1 - f) ^ 2
	end,
}
TAC.STACKABLE_OUTPOSTS = {OUTPOST_GARRISON = true, OUTPOST_TURRETCONTROL = true} -- fine to have two at one beacon

-- distance from (x, z) to the nearest enemy beacon, nearest neutral beacon (scaled) and enemy start
TAC.EnemyDistances = function(teamID, targets, x, z)
	local dBeacon, dAny = math.huge, math.huge
	for _, b in ipairs(targets) do
		local d = Dist2D(x, z, b.x, b.z)
		if b.neutral then
			dAny = math.min(dAny, d * TAC.NEUTRAL_DIST_MULT)
		else
			dBeacon = math.min(dBeacon, d)
			dAny = math.min(dAny, d)
		end
	end
	if dBeacon == math.huge then -- no enemy beacon on the map: fall back to enemy start positions
		local gaiaTeam = Spring.GetGaiaTeamID()
		for _, otherTeam in ipairs(Spring.GetTeamList()) do
			if otherTeam ~= gaiaTeam and not Spring.AreTeamsAllied(otherTeam, teamID) then
				local sx, _, sz = Spring.GetTeamStartPosition(otherTeam)
				if sx and sx > 0 then dBeacon = math.min(dBeacon, Dist2D(x, z, sx, sz)) end
			end
		end
		dAny = math.min(dAny, dBeacon)
	end
	return dAny, dBeacon
end

-- frontness 0..1 of one of our beacons, plus the facts the outpost roles need
TAC.BeaconFrontInfo = function(teamID, beaconID)
	local ours, targets, myAlly = GetBeaconsFor(teamID)
	local bx, _, bz = Spring.GetUnitPosition(beaconID)
	if not bx then return nil end
	local dAny, dBeacon = TAC.EnemyDistances(teamID, targets, bx, bz)
	-- absolute: how near the enemy is in elmos
	local far = math.max(TAC.FRONT_FAR_MIN, 0.5 * math.sqrt(Game.mapSizeX ^ 2 + Game.mapSizeZ ^ 2))
	local fAbs = 1
	if dAny < math.huge then
		fAbs = math.max(0, math.min(1, (far - dAny) / (far - TAC.FRONT_NEAR)))
	else
		fAbs = 0.5
	end
	-- relative: share of our other beacons that are further from the enemy than this one
	local f = fAbs
	if #ours > 1 then
		local further = 0
		for _, b in ipairs(ours) do
			if b.id ~= beaconID and TAC.EnemyDistances(teamID, targets, b.x, b.z) > dAny then
				further = further + 1
			end
		end
		f = 0.5 * fAbs + 0.5 * further / (#ours - 1)
	end
	local threatened = #VisibleEnemiesNear(teamID, myAlly, bx, bz, BeaconCapRadius(beaconID) * THREAT_RADIUS_MULT) > 0
	if threatened then f = math.min(1, f + TAC.FRONT_THREAT_BONUS) end
	return {f = f, dEnemy = dAny, dEnemyBeacon = dBeacon, threatened = threatened}
end

-- what we ordered at each point, until the outpost lands: orderedOutposts[pointID] = {name = ..., team = ...}
-- (game_outposts only stores true for an ordered point, so without this three outposts ordered together
-- could all be the same type)
TAC.orderedOutposts = {}

-- the outpost type at a point: landed (from its unitDef) or still on its way (from our order)
TAC.PointOutpostType = function(pointID)
	local outpostID = GG.outpostIDs[pointID]
	if type(outpostID) == "number" and Spring.ValidUnitID(outpostID) then
		TAC.orderedOutposts[pointID] = nil
		return UnitDefs[Spring.GetUnitDefID(outpostID)].name:upper()
	end
	local ordered = TAC.orderedOutposts[pointID]
	if ordered and (outpostID or pendingOutpostPoints[pointID]) then return ordered.name, ordered.team end
	TAC.orderedOutposts[pointID] = nil -- order refused, or the outpost has since died
end

-- outpost types standing or on their way at this beacon
TAC.BeaconOutpostTypes = function(beaconID)
	local types = {}
	for _, pointID in pairs(GG.beaconOutpostPointIDs[beaconID] or EMPTY_TABLE) do
		local name = TAC.PointOutpostType(pointID)
		if name then types[name] = (types[name] or 0) + 1 end
	end
	return types
end

-- A mech bay of our own comes before any other outpost. Those of allies are used (TAC.FindMechbay) but don't count
TAC.NeedsMechbay = function(teamID)
	if (Spring.GetTeamUnitDefCount(teamID, AI_OUTPOST_DEFS["OUTPOST_MECHBAY"]) or 0) > 0 then return false end
	for pointID in pairs(TAC.orderedOutposts) do
		local name, team = TAC.PointOutpostType(pointID)
		if team == teamID and name == "OUTPOST_MECHBAY" then return false end -- on its way
	end
	return true
end

-- the best of our beacons for it, of those that can take an outpost now
TAC.MechbayBeacon = function(teamID)
	local best, bestScore
	for _, beaconID in ipairs(teamBeacons[teamID] or EMPTY_TABLE) do
		local pointID = Spring.GetUnitTeam(beaconID) == teamID and FreeOutpostPoint(beaconID)
		if pointID and Spring.GetUnitRulesParam(pointID, "secure") ~= 0 then
			local info = TAC.BeaconFrontInfo(teamID, beaconID)
			if info then
				info.typeCounts = {OUTPOST_MECHBAY = 0}
				local score = TAC.OUTPOST_ROLES.OUTPOST_MECHBAY(info.f, info) + 0.1 -- anywhere is better than none
				if info.threatened then score = score * 0.3 end
				if (TAC.beaconRebuildFrame[beaconID] or 0) > Spring.GetGameFrame() then score = score * 0.3 end -- lost one here recently
				if not bestScore or score > bestScore then best, bestScore = beaconID, score end
			end
		end
	end
	return best
end

-- best outpost for this beacon, or nil if we can't place one
TAC.ChooseOutpost = function(teamID, beaconID)
	local info = TAC.BeaconFrontInfo(teamID, beaconID)
	if not info then return nil end
	local counts = teamOutpostCounts[teamID]
	info.typeCounts = {}
	for _, name in ipairs(AI_OUTPOST_OPTIONS) do
		info.typeCounts[name] = counts[AI_OUTPOST_DEFS[name]] or 0
	end
	for pointID, ordered in pairs(TAC.orderedOutposts) do -- plus ones still on their way
		local name, team = TAC.PointOutpostType(pointID)
		if team == teamID and info.typeCounts[name] then info.typeCounts[name] = info.typeCounts[name] + 1 end
	end
	info.needC3 = teamMechCounts[teamID] > ((info.typeCounts.OUTPOST_C3ARRAY + 1) * 4)
		or (GG.TeamSlotsRemaining(teamID) or 0) <= 0 -- no mech slots left: command capacity is what we need
	local here = TAC.BeaconOutpostTypes(beaconID)
	local bestName, bestScore = nil, 0
	for _, name in ipairs(AI_OUTPOST_OPTIONS) do
		local role = TAC.OUTPOST_ROLES[name]
		if role and AI_CMDS["CMD_" .. name] then
			local score = role(info.f, info)
			score = score / (1 + 0.5 * info.typeCounts[name]) -- spread out: each one we own makes another less useful
			if here[name] then score = score * (TAC.STACKABLE_OUTPOSTS[name] and 0.6 or 0.15) end
			score = score * (0.85 + 0.3 * math.random()) -- a little variety between games
			if score > bestScore then bestName, bestScore = name, score end
		end
	end
	--if TAC.DEBUG_OUTPOSTS and bestName then
		--Spring.Echo(string.format("SmartBot team %d: beacon %d frontness %.2f (enemy %.0f away%s) -> %s",
			--teamID, beaconID, info.f, info.dEnemy, info.threatened and ", under attack" or "", bestName))
	--end
	return bestName
end

local function Outpost(beaconID, teamID)
	-- no mech bay: that is the next order, at the beacon that suits it best
	local mechbayBeacon = AI_TEAMS[teamID] and dropZoneIDs[teamID] and TAC.NeedsMechbay(teamID) and TAC.MechbayBeacon(teamID)
	beaconID = mechbayBeacon or beaconID
	beaconID = beaconID or GG.dropZoneBeaconIDs[teamID]
	if not beaconID then 
		return false
	end
	local beaconTeam = Spring.GetUnitTeam(beaconID)
	if not AI_TEAMS[teamID] or beaconTeam ~= teamID then
		return false
	end
	if not GG.beaconOutpostPointIDs[beaconID] then return false end -- beacon's not deployed yet
	local outpostPointID = FreeOutpostPoint(beaconID)
	-- a beacon without points (points = 0 in the map profile) can still take the dropzone
	if not outpostPointID and dropZoneIDs[teamID] then -- fully outposted, or every free point already has an order queued
		--Spring.Echo("Outpost 1 (return false, full count) BID:", beaconID, "TID:", teamID, beaconOutpostCounts[beaconID], #(GG.beaconOutpostPointIDs[beaconID]))
		return false 
	end 
	if not dropZoneIDs[teamID] then -- no dropzone left!
		GG.Delay.DelayCall(Spring.GiveOrderToUnit, {beaconID, AI_CMDS["CMD_DROPZONE"].id, {}, {}}, 1)
		--Spring.Echo("Outpost 2 (DROPZONE) BID:", beaconID, "TID:", teamID, beaconOutpostCounts[beaconID], GG.beaconOutpostPointIDs[beaconID])
		return true
	elseif beaconID then -- gonna outpost a point, could still be nil if dropZoneBeaconIDs is behind the times
		if TAC.AwaitsFirstMechs(teamID) then return false end -- mechs on the field before anything that supports them
		--Spring.Echo("Outpost 3", unitID, teamID, beaconOutpostCounts[unitID], GG.beaconOutpostPointIDs[unitID])
		if not mechbayBeacon and (TAC.beaconRebuildFrame[beaconID] or 0) > Spring.GetGameFrame() then return false end -- lost one here recently
		if Spring.GetUnitRulesParam(outpostPointID, "secure") == 0 then return false end -- under attack: game_outposts refuses
		-- mechs first: outposts are capped by army size and only bought with C-Bills to spare after the next wave.
		-- Exceptions: the only mech bay, a C3 when we're out of mech slots, and the dropzone's opening outposts.
		local slotsFull = (GG.TeamSlotsRemaining(teamID) or 0) <= 0
		local total = TAC.OutpostTotal(teamID)
		local overCap = total >= TAC.OUTPOST_BASE + TAC.OUTPOSTS_PER_MECH * (teamMechCounts[teamID] or 0)
		if overCap and not slotsFull and not mechbayBeacon then return false end
		-- the real price: a refused order would let another outpost go first
		if mechbayBeacon and GG.GetTeamResource(teamID, "cbills") < UnitDefs[AI_OUTPOST_DEFS["OUTPOST_MECHBAY"]].metalCost then
			return false
		end
		-- pick the outpost whose role suits where this beacon sits relative to the front
		local choice = mechbayBeacon and "OUTPOST_MECHBAY" or TAC.ChooseOutpost(teamID, beaconID)
		if not choice then return false end
		local cmd = "CMD_" .. choice
		local urgentC3 = slotsFull and choice == "OUTPOST_C3ARRAY"
		if overCap and not (urgentC3 or mechbayBeacon) then return false end
		local opening = Spring.GetGameFrame() < TAC.OPENING_TIME and total < TAC.OUTPOST_BASE
		-- checked before Banker's cheat below, which otherwise makes every outpost free
		if not (urgentC3 or opening or mechbayBeacon) and TAC.SpareCBills(teamID) < (difficulty > 1 and 0 or AI_CMDS[cmd].cost) then
			return false
		end
		--Spring.Echo("AI team", teamID, "has", (teamOutpostCounts[teamID][UnitDefNames["outpost_c3array"].id] + 1) * 4, "slots and", teamMechCounts[teamID], "mechs. Choice is", cmd)
		if difficulty > 1 then -- cheat the required resources in
			GG.ChangeTeamResource(teamID, "cbills", AI_CMDS[cmd].cost)
		end
		if GG.GetTeamResource(teamID, "cbills") > AI_CMDS[cmd].cost then
			-- reserve the point now so other Outpost calls this frame pick a different one;
			-- OrderOutpost counts it only if game_outposts accepts the order
			pendingOutpostPoints[outpostPointID] = true
			TAC.orderedOutposts[outpostPointID] = {name = choice, team = teamID}
			GG.Delay.DelayCall(OrderOutpost, {beaconID, outpostPointID, teamID, AI_CMDS[cmd].id}, 1)
			return true
		end
		--Spring.Echo("Outpost 6 (return false not enough c-bill) BID:", beaconID, "TID:", teamID, beaconOutpostCounts[beaconID], #(GG.beaconOutpostPointIDs[beaconID]))
		return false
	end
	--Spring.Echo("Outpost 7 (nothing happened) BID:", beaconID, "TID:", teamID, beaconOutpostCounts[beaconID], #(GG.beaconOutpostPointIDs[beaconID]))
end

-- Press "Submit Order" on a dropzone or aircon only when its queue holds something and no
-- order is already out; otherwise outpost_dropZone rejects it and spams "Cannot submit order".
-- Returns false while an earlier order is still pending, so the caller can try again later.
local function SubmitOrder(unitID)
	if not Spring.ValidUnitID(unitID) then return true end
	if (GG.orderStatus[unitID] or 0) > 0 then return false end
	if GG.orderSizes and (GG.orderSizes[unitID] or 0) == 0 then return true end -- every buy was refused
	Spring.GiveOrderToUnit(unitID, AI_CMDS["CMD_SEND_ORDER"].id, EMPTY_TABLE, EMPTY_TABLE)
	return true
end

local function SendOrder(teamID)
	local unitID = dropZoneIDs[teamID]
	local readyFrame = GG.dropZoneCoolDowns[teamID] or 0 --Spring.GetTeamRulesParam(teamID, "DROPSHIP_COOLDOWN") or 0
	local frameDelay = math.max(readyFrame - Spring.GetGameFrame(), 0)
	if frameDelay == 0 and Spring.ValidUnitID(unitID) then
		if SubmitOrder(unitID) then
			orderSizes[teamID] = 0
		else -- last order still on its way: try again in a second
			GG.Delay.DelayCall(SendOrder, {teamID}, 30)
		end
	else
		--Spring.Echo("Can't SEND_ORDER until", readyFrame, "(", frameDelay, ")")
		GG.Delay.DelayCall(SendOrder, {teamID}, frameDelay + 30)
	end
end

local function Spam(teamID)
	--Spring.Echo("Spamming for team", teamID)
	local unitID = dropZoneIDs[teamID]
	if unitID and Spring.ValidUnitID(unitID) then
		if TAC.NeedsMechbay(teamID) and TAC.MechbayBeacon(teamID) then Outpost(nil, teamID) end -- before the C-Bills go to mechs
		local cmdDescs = Spring.GetUnitCmdDescs(unitID)
		local side = GG.teamSide[teamID]
		if not sideMechs[side] or #sideMechs[side] == 0 then return end -- no mechs known for this side
		if not ShouldBuyNow(teamID, side) then return end -- saving up for a full wave
		orderSizes[teamID] = 0
		local pendingRoles = {} -- roles already in this order, for PickMechByRole
		local aeroTons, aeroCBills = TAC.AeroReserve(teamID)
		local tonnage = GG.GetTeamResource(teamID, "tonnage") - aeroTons
		local spent = 0 -- on this order so far: the C-Bills are only taken next frame
		while orderSizes[teamID] < GG.TeamSlotsRemaining(teamID) do
			--Spring.Echo("COMPARING:", orderSizes[teamID], GG.TeamSlotsRemaining(teamID))
			local buildID
			if difficulty > 1 then -- Banker and Veteran
				GG.ChangeTeamResource(teamID, "cbills", 1500)
			end
			buildID = PickMechByRole(teamID, side, GG.GetTeamResource(teamID, "cbills") - aeroCBills - spent, tonnage, pendingRoles)
			if buildID then
				GG.Delay.DelayCall(Spring.GiveOrderToUnit, {unitID, -buildID, EMPTY_TABLE, EMPTY_TABLE}, 1)
				orderSizes[teamID] = orderSizes[teamID] + 1
				tonnage = tonnage - UnitDefs[buildID].energyCost
				spent = spent + UnitDefs[buildID].metalCost
				--Spring.Echo("Adding to order;", orderSizes[teamID], UnitDefs[-buildID] and UnitDefs[-buildID].name or "wtf", GG.TeamSlotsRemaining(teamID))
			elseif orderSizes[teamID] == 0 then 
				-- couldn't find any affordable mechs, try upgrading 
				local beacons = teamBeacons[teamID]
				local beaconID = #beacons > 0 and beacons[math.random(#beacons)] or nil -- nil falls back to the dropzone beacon
				if not Outpost(beaconID, teamID) then

					-- outpost failed, try upgrading dropship
					local nextLevel = (teamDropshipOutposts[teamID] or 1) + 1
					if nextLevel <= 3 then
						local cost = AI_CMDS["CMD_DROPZONE_" .. nextLevel].cost
						if difficulty > 1 then
							GG.ChangeTeamResource(teamID, "cbills", cost)
						end
						if GG.GetTeamResource(teamID, "cbills") > cost and TAC.SpareCBills(teamID) >= (difficulty > 1 and 0 or cost) then
							GG.Delay.DelayCall(Spring.GiveOrderToUnit, {unitID, AI_CMDS["CMD_DROPZONE_" .. nextLevel].id, EMPTY_TABLE, EMPTY_TABLE}, 1)
							teamDropshipOutposts[teamID] = nextLevel
						end
					end
				end
				return
			else -- nothing more fits
				break
			end
		end
		GG.Delay.DelayCall(SendOrder, {teamID}, 2) -- frame after orders
	end
end

-- Perk() reads what is still buyable from the unit's command menu each time instead of keeping its own list,
-- so a purchase that fails (not enough XP or C-Bills yet) is simply tried again later.
local APP_DONE_PATTERNS = {"%(Trained%)", "%(Installed%)", "%(Purchased%)"}

-- Upgrades the AI must never buy, by perk_defs name. Over Clock slowly destroys the C3 it is bought for.
local NEVER_BUY = {c3overclock = true}

local function AppAvailable(cmdDesc)
	local appType = GG.appDefTypes[cmdDesc.id]
	if appType ~= "perks" and appType ~= "upgrades" then return false end
	if NEVER_BUY[GG.appDefs[cmdDesc.id].name] then return false end
	if cmdDesc.disabled then return false end -- unit_perks disables apps that can't be afforded right now
	for _, pattern in ipairs(APP_DONE_PATTERNS) do
		if (cmdDesc.name or ""):find(pattern) then return false end -- every level already bought
	end
	return true
end

local function BuyPerk(unitID, perkID)
	if not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID) then return end
	local index = Spring.FindUnitCmdDesc(unitID, perkID)
	local cmdDesc = index and Spring.GetUnitCmdDescs(unitID, index)[1]
	if cmdDesc and AppAvailable(cmdDesc) then
		-- unit_perks only refreshes the menu twice a second and doesn't check the price itself, so
		-- another outpost may have spent the C-Bills this frame
		local price = GG.appDefTypes[perkID] == "upgrades" and GG.appDefs[perkID].price or 0
		if price > GG.GetTeamResource(Spring.GetUnitTeam(unitID), "cbills") and not Spring.IsNoCostEnabled() then return end
		Spring.GiveOrderToUnit(unitID, perkID, EMPTY_TABLE, EMPTY_TABLE)
	end
end

-- Unlock the uplink's next strike (Naval PPC, then Naval Laser) once there are C-Bills to spare after mechs.
-- Banker/Veteran cheat in the shortfall, as they do for the strikes; Regular has to save the full price.
TAC.UpgradeUplink = function(unitID, teamID)
	if not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID) then return end
	local cmdID = GG.CustomCommands.IDs[TAC.UPLINK_UPGRADES[(GG.uplinkLevels and GG.uplinkLevels[unitID]) or 1]]
	local price = cmdID and GG.appDefs[cmdID] and GG.appDefs[cmdID].price
	if not price or TAC.SpareCBills(teamID) <= 0 then return end -- fully upgraded, or mechs first
	local cBills = GG.GetTeamResource(teamID, "cbills")
	if cBills < price then
		if difficulty == 1 then return end
		GG.ChangeTeamResource(teamID, "cbills", price - cBills)
	end
	Spring.GiveOrderToUnit(unitID, cmdID, EMPTY_TABLE, EMPTY_TABLE)
end

-- perkID is a preferred perk; if the unit can't take it now a random available one is bought instead
local function Perk(unitID, unitDefID, perkID)
	if not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID) then return end
	local cp = UnitDefs[unitDefID].customParams
	if cp.baseclass == "mech" and Spring.GetUnitExperience(unitID) < GG.PERK_XP_COST then
		return
	end -- TODO: check for cost of c-bill outposts, its not in the cmdDesc, it's in the perkDef!
	if cp.baseclass ~= "mech" and TAC.SpareCBills(Spring.GetUnitTeam(unitID)) <= 0 then
		return -- outpost/dropship upgrades cost C-Bills: mechs first
	end
	local options = {}
	local preferredAvailable = false
	for _, cmdDesc in pairs(Spring.GetUnitCmdDescs(unitID) or EMPTY_TABLE) do
		if AppAvailable(cmdDesc) then
			options[#options + 1] = cmdDesc.id
			if cmdDesc.id == perkID then preferredAvailable = true end
		end
	end
	if not preferredAvailable then
		if #options == 0 then return end
		perkID = options[math.random(#options)]
	end
	GG.Delay.DelayCall(BuyPerk, {unitID, perkID}, 1)
end

-- Mods are read from the mechbay menu each time, like perks. A mod is only bought when unit_perks can price it
-- for this mech (fixed price, or applyTo() true with a priceFunction): otherwise its costFunction gets a nil
-- amount and AllowCommand errors in perk_defs deductSalvage. unit_perks does not check the price itself.
local function ModPrice(appDef, mechDefID)
	if appDef.applyTo and not appDef.applyTo(mechDefID) then return nil end -- mod doesn't apply to this mech
	if appDef.price then return appDef.price end
	if appDef.applyTo and appDef.priceFunction then return appDef.priceFunction(mechDefID) end
	return nil -- unit_perks has no cached price for it
end

local function ModAvailable(cmdDesc, mechDefID, salvage)
	if GG.appDefTypes[cmdDesc.id] ~= "mods" or cmdDesc.disabled then return false end
	local name = cmdDesc.name or ""
	-- already applied, mech fully modded, or would remove a conflicting mod
	if name:find("%(Applied%)") or name:find("Fully") or name:find("%(Conflict%)") then return false end
	local appDef = GG.appDefs[cmdDesc.id]
	local price = appDef and ModPrice(appDef, mechDefID)
	return price ~= nil and (Spring.IsNoCostEnabled() or price <= salvage)
end

local function BuyMod(unitID, mechbayID, modID)
	if not Spring.ValidUnitID(mechbayID) or Spring.GetUnitIsDead(mechbayID) then return end
	if (Spring.GetUnitIsTransporting(mechbayID) or EMPTY_TABLE)[1] ~= unitID then return end -- mech left the bay
	local index = Spring.FindUnitCmdDesc(mechbayID, modID)
	local cmdDesc = index and Spring.GetUnitCmdDescs(mechbayID, index)[1]
	local salvage = GG.GetTeamResource(Spring.GetUnitTeam(mechbayID), "salvage")
	if cmdDesc and ModAvailable(cmdDesc, Spring.GetUnitDefID(unitID), salvage) then
		Spring.GiveOrderToUnit(mechbayID, modID, EMPTY_TABLE, EMPTY_TABLE)
	end
end

local function Mod(unitID, mechbayID, salvage)
	if not Spring.ValidUnitID(unitID) or not Spring.ValidUnitID(mechbayID) then return end
	local mechDefID = Spring.GetUnitDefID(unitID)
	local options = {}
	for _, cmdDesc in pairs(Spring.GetUnitCmdDescs(mechbayID) or EMPTY_TABLE) do
		if ModAvailable(cmdDesc, mechDefID, salvage or 0) then
			options[#options + 1] = cmdDesc.id
		end
	end
	if #options == 0 then return end
	GG.Delay.DelayCall(BuyMod, {unitID, mechbayID, options[math.random(#options)]}, 1)
end

local function RunAndJump(unitID, unitDefID, cmdID, spotNum, replace)
	--Spring.Echo(UnitDefs[unitDefID].name .. [[ "Run And Jump!"]])
	if not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID) then return end
	--Spring.Echo(UnitDefs[unitDefID].name .. [[ "Run And Jump is valid and alive!"]])
	cmdID = cmdID or CMD.MOVE
	local jumpDef = GG.jumpDefs[unitDefID]
	local jumpLength = Spring.GetUnitRulesParam(unitID, "jumpRange") or jumpDef.range
	local jumpReload = Spring.GetUnitRulesParam(unitID, "jumpReload") or jumpDef.reload

	local speed = UnitDefs[unitDefID].speed
	local distCovered = speed * jumpReload
	-- find target
	if not spotNum and #flagSpots == 0 then return end -- no beacons known yet
	local spot = flagSpots[spotNum or math.random(1, #flagSpots)]
	if not spot then return end
	local offsetX = math.random(50, 150)
	local offsetZ = math.random(50, 150)
	offsetX = offsetX * (-1) ^ (offsetX % 2)
	offsetZ = offsetZ * (-1) ^ (offsetZ % 2)
	local target = {x = spot.x + offsetX, z = spot.z + offsetZ}
	local cx, _, cz = Spring.GetUnitPosition(unitID)
	local targetVector = {x = target.x - cx, z = target.z - cz}
	local targetVectorLength = math.sqrt(targetVector.x^2 + targetVector.z^2)
	
	local distToTarget = GG.GetUnitDistanceToPoint(unitID, target.x, Spring.GetGroundHeight(target.x,target.z), target.z, true)
	local numSteps = math.floor(distToTarget / (jumpLength + distCovered)) * 2
	targetVector.x = targetVector.x / targetVectorLength
	targetVector.z = targetVector.z / targetVectorLength

	local x = cx
	local z = cz
	local y = Spring.GetGroundHeight(x,z)
	local orderArray = {}
	for i = 1, numSteps, 2 do
		x = x + targetVector.x*distCovered
		z = z + targetVector.z*distCovered
		y = Spring.GetGroundHeight(x,z)
		if y > 0 then
			local order = {cmdID, {x, y, z}, {replace and "" or "shift"}}
			--Spring.Echo("Adding CMD_MOVE")
			table.insert(orderArray, order)
		end
		x = x + targetVector.x*jumpLength
		z = z + targetVector.z*jumpLength
		y = Spring.GetGroundHeight(x,z)
		if y > 0 then
			--Spring.Echo("Adding CMD_JUMP")
			order = {y > 0 and AI_CMDS["CMD_JUMP"].id or cmdID, {x, y, z}, {"shift"}}
			table.insert(orderArray, order)
		end
	end
	-- make sure last command is a jump onto beacon
	order = {AI_CMDS["CMD_JUMP"].id, {target.x, Spring.GetGroundHeight(target.x, target.z), target.z}, {"shift"}}
	table.insert(orderArray, order)
	--GG.Delay.DelayCall(Spring.GiveOrderToUnit, {unitID, AI_CMDS["CMD_JUMP"].id, {target.x, Spring.GetGroundHeight(target.x, target.z), target.z}, {"shift"}}, 1)
	GG.Delay.DelayCall(Spring.GiveOrderArrayToUnitArray, {{unitID}, orderArray}, 1)
end
GG.RunAndJump = RunAndJump


local function GetSpotTarget()
	local spot
	if #flagSpots > 0 then
		-- any flag, ours or theirs
		spot = flagSpots[math.random(1, #flagSpots)]
	end
	if not spot or not spot.x then return nil end -- nothing to target; callers must check
	local offsetX = math.random(50, 150)
	local offsetZ = math.random(50, 150)
	offsetX = offsetX * (-1) ^ (offsetX % 2)
	offsetZ = offsetZ * (-1) ^ (offsetZ % 2)
	return spot.x + offsetX, 0, spot.z + offsetZ
end



local function GetUnitTarget(unitID, teamID, range)
	local focus = TeamFocusTarget(teamID) -- support whatever a lance is shooting
	if focus then return focus end
	local outpost = next(teamTargets[teamID])
	return outpost or Spring.GetUnitNearestEnemy(unitID, range or 9999999, true)
end

local function Wander(unitID, cmd)
	if Spring.ValidUnitID(unitID) then
		--GG.Delay.DelayCall(Spring.GiveOrderToUnit, {unitID, CMD.MOVE_STATE, {2}, {}}, 1)
		if cmd then
			local x, y, z = GetSpotTarget()
			if x then
				GG.Delay.DelayCall(Spring.GiveOrderToUnit, {unitID, cmd, {x, y, z}, EMPTY_TABLE}, 1)
			end
		end
		local x, y, z = GetSpotTarget()
		if x then
			GG.Delay.DelayCall(Spring.GiveOrderToUnit, {unitID, CMD.FIGHT, {x, y, z}, {"shift"}}, 1)
		end
	end
end

local function CleanTeamOutPosts(teamID, outpostName, unitID)
	if unitID then
		teamOutpostIDs[teamID][outpostName][unitID] = nil
	else -- delete all of them, should only be called if team died
		teamOutpostIDs[teamID][outpostName] = nil	
	end
end

local TC_RANGE = UnitDefs[AI_OUTPOST_DEFS["OUTPOST_TURRETCONTROL"]].buildDistance

local function TurretControlCalls(teamID)
	local cBills = TAC.SpareCBills(teamID) -- only what the next wave of mechs doesn't need
	local runningTotal = 0
	for unitID in pairs(teamOutpostIDs[teamID]["OUTPOST_TURRETCONTROL"]) do
		local likeToBuy = {}
		local cmdDescs = Spring.GetUnitCmdDescs(unitID)
		for i, cmdDesc in pairs(cmdDescs) do
			if not cmdDesc.disabled and cmdDesc.id < 0 then
				local unitDef = UnitDefs[-cmdDesc.id]
				-- only consider turrets we can still afford after what earlier turret controls have spent
				if unitDef.metalCost < cBills - runningTotal then
					table.insert(likeToBuy, cmdDesc.id)
				end
			end
		end
		if #likeToBuy > 0 then
			local buildID = likeToBuy[math.random(1, #likeToBuy)]
			runningTotal = runningTotal + UnitDefs[-buildID].metalCost
			local cx, cy, cz = Spring.GetUnitPosition(unitID)
			local params = {cx + math.random(50, TC_RANGE), cy, cz + math.random(50, TC_RANGE)}
			Spring.GiveOrderToUnit(unitID, buildID, params, EMPTY_TABLE)
		else -- nothing to build, try upgrading
			Perk(unitID, AI_OUTPOST_DEFS["OUTPOST_TURRETCONTROL"])
		end
	--GG.turretDefIDs
	--GG.turretBuildLimits
	end
end

local function LauncherCalls(teamID)
	for unitID in pairs(teamOutpostIDs[teamID]["OUTPOST_LAUNCHER"]) do
		--Spring.Echo("ermergerd, found a cruisemissile launcher!")
		local ready, queued = Spring.GetUnitStockpile(unitID)
		if ready > 0 then
			-- attack
			--Spring.Echo("Nuke 'em!")
			local targetID = GetUnitTarget(unitID, teamID)
			if targetID then
				Spring.GiveOrderToUnit(unitID, CMD.ATTACK, {targetID}, EMPTY_TABLE)
			end
		elseif queued == 0 and (difficulty > 1 or TAC.SpareCBills(teamID) > 0) then
			-- stockpile more (Regular only with C-Bills to spare after the next wave of mechs)
			if difficulty > 1 then
				GG.ChangeTeamResource(teamID, "cbills", 10000)
			end
			--Spring.Echo("Try and stockpile bro!")
			Spring.GiveOrderToUnit(unitID, CMD.STOCKPILE, EMPTY_TABLE, EMPTY_TABLE)
		end
	end
end

TAC.AERO_SHARE = 0.25 -- of the tonnage limit, the rest is for mechs
TAC.NO_TOWER_TIME = 45 * 30 -- without a Control Tower for this long, stored aeros are sold
TAC.towerLostFrame = {} -- [teamID] = frame

-- Aeros can't fly without a Control Tower, so make room for mechs. Called every 5s, sells one at a time.
-- Those still on a sortie follow once they are back. Avengers weigh nothing and are kept.
function TAC.SellIdleAeros(teamID, n)
	if GG.HasAirTower(teamID) then
		TAC.towerLostFrame[teamID] = nil
		return
	end
	TAC.towerLostFrame[teamID] = TAC.towerLostFrame[teamID] or n
	if n - TAC.towerLostFrame[teamID] < TAC.NO_TOWER_TIME then return end
	if not GG.SellStoredAero(teamID) then return end
	Spam(teamID) -- spend the tonnage on mechs
end

-- AEROFIGHTERS
-- What each type is for (Aidan, 2026-12-31):
--   Sparrowhawk  intercept:   only launched at enemy aerofighters, ground attackers first. Turns on ground
--                             targets only while no enemy aircraft is known anywhere on the map
--   Corsair      superiority: patrols a contested beacon or a heavy fight. Aircraft first, ground targets nearby
--                             when there are none
--   Lightning    attack:      ground targets only: Mechs, then vehicles, defenses, anything else
--   Stuka        multi:       all of the above, and dropships
--   Avenger      assault:     flies itself, see outpost_airCon.lua. Never more of them than Stukas
-- Everything is chosen from what the team can see or has on radar.
TAC.AERO_ROLES = {sparrowhawk = "intercept", corsair = "superiority", lightning = "attack", stuka = "multi", avenger = "assault"}
TAC.AERO_WANT = {intercept = 1, superiority = 2, attack = 2, multi = 5, assault = 1} -- chance to be bought next, shared by those owned
TAC.AERO_WANT_AIR = {intercept = 1.5, superiority = 0.5} -- on top, for each enemy aero seen lately (up to 3)
TAC.AERO_THREAT = {attack = 3, multi = 3, assault = 2, superiority = 2, intercept = 1} -- who to shoot down first
TAC.AIR_MEMORY = 180 * 30 -- enemy aeros count for buying this long after they were last seen
TAC.ZONE_RADIUS = 1300 -- enemies this close to a beacon or lance make it a contested area
TAC.AREA_RADIUS = 3000 -- ground attackers stay this close to their area while it has targets
TAC.AIR_RADIUS = 4000 -- Corsairs and Stukas go for aircraft this close to them or their area
TAC.STRAFE_RADIUS = 2000 -- Corsairs strafe ground targets this close to them or their area
TAC.SHIP_HEIGHT = 900 -- dropships are only attacked this close to the ground
TAC.AERO_READY, TAC.AERO_DEPLOYING, TAC.AERO_DEPLOYED = 2, 3, 4 -- states in outpost_airCon.lua
TAC.aeroPlan = {} -- [teamID] = {unitDefID, seen = enemy aeros known when it was picked}, what to buy next
TAC.airSeen = {} -- [teamID][unitID] = frame an enemy aero was last seen
TAC.aeroMissions = setmetatable({}, {__mode = "k"}) -- [asset] = {x, z, air = true if sent after aircraft}
TAC.aeroSorties = {} -- [teamID][role] = number of sorties flown
TAC.aeroClasses = {} -- [unitDefID] = {kind, tier or threat}, false for what can't be a target

function TAC.AeroRole(unitDefID)
	local chassis = UnitDefs[unitDefID].name:match("^%w%w_(%a+)")
	return TAC.AERO_ROLES[chassis] or "multi"
end

function TAC.AeroClass(unitDefID)
	local class = TAC.aeroClasses[unitDefID]
	if class == nil then
		local ud = UnitDefs[unitDefID]
		local cp = ud.customParams
		class = false
		if not ud.modCategories.notbeacon or cp.baseclass == "crate" then -- can't be targeted, or not worth it
			class = false
		elseif cp.dropship then
			class = {"ship", cp.dropship == "mech" and 1 or 0}
		elseif cp.baseclass == "aero" then
			class = {"air", TAC.AERO_THREAT[TAC.AeroRole(unitDefID)], aero = true}
		elseif ud.canFly then
			class = {"air", 0.5}
		elseif cp.baseclass == "mech" then
			class = {"ground", 4}
		elseif ud.canMove and not ud.isImmobile then
			class = {"ground", 3}
		elseif ud.modCategories.ground then
			class = {"ground", (cp.baseclass == "turret" or #ud.weapons > 0) and 2 or 1}
		end
		TAC.aeroClasses[unitDefID] = class
	end
	return class
end

-- the known targets: {air = {}, ground = {}, ship = {}} of {id, x, z, tier}
function TAC.LookForAeros(teamID, n)
	local known = {air = {}, ground = {}, ship = {}}
	local myAlly = select(6, Spring.GetTeamInfo(teamID))
	local gaiaTeam = Spring.GetGaiaTeamID()
	TAC.airSeen[teamID] = TAC.airSeen[teamID] or {}
	for _, enemyTeam in ipairs(Spring.GetTeamList()) do
		if enemyTeam ~= gaiaTeam and not Spring.AreTeamsAllied(enemyTeam, teamID) then
			for _, unitID in ipairs(Spring.GetTeamUnits(enemyTeam)) do
				local class = TAC.AeroClass(Spring.GetUnitDefID(unitID))
				if class and (Spring.IsUnitInLos(unitID, myAlly) or Spring.IsUnitInRadar(unitID, myAlly))
				and not Spring.GetUnitIsDead(unitID) and not Spring.GetUnitTransporter(unitID) then
					local x, y, z = Spring.GetUnitPosition(unitID)
					if class[1] ~= "ship" or y - Spring.GetGroundHeight(x, z) < TAC.SHIP_HEIGHT then
						table.insert(known[class[1]], {id = unitID, x = x, z = z, tier = class[2], aero = class.aero})
					end
					if class.aero then TAC.airSeen[teamID][unitID] = n end
				end
			end
		end
	end
	return known
end

function TAC.AerosSeen(teamID)
	local count, n = 0, Spring.GetGameFrame()
	for unitID, frame in pairs(TAC.airSeen[teamID] or EMPTY_TABLE) do
		if n - frame > TAC.AIR_MEMORY then TAC.airSeen[teamID][unitID] = nil else count = count + 1 end
	end
	return math.min(3, count)
end

function TAC.WantsAvenger(teamID, owned)
	if not owned then
		owned = {}
		for _, asset in ipairs(GG.TeamAeros(teamID)) do
			local role = TAC.AeroRole(asset.defID)
			owned[role] = (owned[role] or 0) + 1
		end
	end
	return (owned.multi or 0) > (owned.assault or 0)
end

-- the aero to buy next, true if stored Sparrowhawks have to be sold to make room for it, and
-- true if it is worth saving up for: the first aero of all, or the first Stuka
function TAC.WantedAero(teamID)
	if (GG.teamAvailableSortieSlots[teamID] or 0) <= 0 then return end
	local owned, stored = {}, 0
	for _, asset in ipairs(GG.TeamAeros(teamID)) do
		local role = TAC.AeroRole(asset.defID)
		owned[role] = (owned[role] or 0) + 1
		if role == "intercept" and asset.state == TAC.AERO_READY then stored = stored + UnitDefs[asset.defID].energyCost end
	end
	local seen = TAC.AerosSeen(teamID)
	local left = (Spring.GetTeamRulesParam(teamID, "max_tonnage") or 0) * TAC.AERO_SHARE - GG.AeroTonnage(teamID)
	local plan = TAC.aeroPlan[teamID] -- stay with one until it is bought, or enemy aeros show up
	if plan and plan.seen < seen then plan = nil end
	local options, total = {}, 0
	for _, unitDefID in ipairs(UnitDefs[AI_OUTPOST_DEFS["OUTPOST_AIRCON"]].buildOptions) do
		local role, tons = TAC.AeroRole(unitDefID), UnitDefs[unitDefID].energyCost
		-- the first Stuka is worth selling the small ones for, once the dropship is big enough
		local trade = role == "multi" and not owned.multi and seen == 0 and tons > left and tons <= left + stored
		if (tons <= left or trade) and GG.SellsAero(teamID, unitDefID) and (role ~= "assault" or TAC.WantsAvenger(teamID, owned)) then
			total = total + (TAC.AERO_WANT[role] + (TAC.AERO_WANT_AIR[role] or 0) * seen) / ((owned[role] or 0) + 1)
			local option = {unitDefID, trade, not next(owned) or (role == "multi" and not owned.multi), total}
			if plan and plan[1] == unitDefID then return unpack(option, 1, 3) end
			options[#options + 1] = option
		end
	end
	local roll = math.random() * total
	for _, option in ipairs(options) do
		if roll <= option[4] then
			TAC.aeroPlan[teamID] = {option[1], seen = seen}
			return unpack(option, 1, 3)
		end
	end
end

-- Tonnage and C-Bills that mechs have to leave, or they would take it all before a heavy aero is ever bought
function TAC.AeroReserve(teamID)
	local mechs = teamMechCounts[teamID] or 0
	if not GG.HasAirTower(teamID) or mechs < 2 then return 0, 0 end
	local wanted, trade, save = TAC.WantedAero(teamID)
	if not wanted then return 0, 0 end
	local ud = UnitDefs[wanted]
	return trade and 0 or ud.energyCost, save and mechs >= LANCE_SIZE and ud.metalCost or 0
end

local function AirconCalls(teamID) -- buys one aero at a time, called every 15s
	if not GG.HasAirTower(teamID) then return end
	local unitDefID, trade, save = TAC.WantedAero(teamID)
	if not unitDefID then return end
	local ud = UnitDefs[unitDefID]
	local tonnage = GG.GetTeamResource(teamID, "tonnage")
	local cBills = GG.GetTeamResource(teamID, "cbills")
	local bonus = difficulty > 1 and 2500 or 0 -- Banker and Veteran
	-- mechs first, except for one worth saving for, an air threat, or when there is no tonnage left for mechs anyway
	if not save and tonnage - ud.energyCost >= 25
	and not (TAC.AeroRole(unitDefID) == "intercept" and TAC.AerosSeen(teamID) > 0) then
		cBills = TAC.SpareCBills(teamID)
	end
	if cBills + bonus < ud.metalCost then return end
	if trade then
		local maxTonnage = (Spring.GetTeamRulesParam(teamID, "max_tonnage") or 0) * TAC.AERO_SHARE
		while GG.AeroTonnage(teamID) + ud.energyCost > maxTonnage and GG.SellStoredAero(teamID, "sparrowhawk") do end
		tonnage = GG.GetTeamResource(teamID, "tonnage")
	end
	if ud.energyCost > tonnage then return end
	GG.ChangeTeamResource(teamID, "cbills", bonus)
	if GG.BuyAeros(teamID, {unitDefID}) then TAC.aeroPlan[teamID] = nil end -- outpost_airCon.lua
end

-- the best of a list for a plane at x, z. taken[unitID] = planes already on it, current = its target now
function TAC.BestAeroTarget(list, x, z, taken, current, tierWeight, accept)
	local best, bestScore
	for _, target in ipairs(list) do
		if not accept or accept(target) then
			local score = target.tier * tierWeight - Dist2D(x, z, target.x, target.z) - 1000 * (taken[target.id] or 0)
			if target.id == current then score = score + 1500 end -- don't dither
			if not best or score > bestScore then best, bestScore = target, score end
		end
	end
	return best
end

-- the target of a plane in the air at x, z, or nil to patrol its area
function TAC.PickAeroTarget(role, x, z, mission, known, taken, current)
	local function Near(radius)
		return function(target)
			return Dist2D(x, z, target.x, target.z) < radius or Dist2D(mission.x, mission.z, target.x, target.z) < radius
		end
	end
	local function InArea(target)
		return Dist2D(mission.x, mission.z, target.x, target.z) < TAC.AREA_RADIUS
	end
	local function Best(kind, tierWeight, accept)
		return TAC.BestAeroTarget(known[kind], x, z, taken, current, tierWeight, accept)
	end
	if role == "intercept" then
		return Best("air", 1500) or Best("ground", 500)
	elseif role == "superiority" then
		return Best("air", 1500, Near(TAC.AIR_RADIUS)) or Best("ground", 500, Near(TAC.STRAFE_RADIUS))
	elseif role == "attack" then
		return Best("ground", 100000, InArea) or Best("ground", 100000)
	end
	-- Stuka: the job it was sent on first
	return mission.air and Best("air", 1500)
		or Best("ship", 3000, Near(TAC.AIR_RADIUS))
		or Best("air", 1500, function(target) return target.aero and Near(TAC.AIR_RADIUS)(target) end)
		or Best("ground", 100000, InArea) or Best("ground", 100000) or Best("air", 1500)
end

function TAC.FlyAeros(teamID, known) -- those in the air
	local flying, taken = {}, {}
	for _, asset in ipairs(GG.TeamAeros(teamID)) do
		local unitID = asset.unitID
		if asset.state == TAC.AERO_DEPLOYED and asset.flying and unitID and TAC.AeroRole(asset.defID) ~= "assault"
		and Spring.ValidUnitID(unitID) and not Spring.GetUnitIsDead(unitID) then
			local cmdID, _, _, p1, p2, p3 = Spring.GetUnitCurrentCommand(unitID)
			local plane = {id = unitID, asset = asset, cmdID = cmdID, p1 = p1, p3 = p3}
			plane.current = cmdID == CMD.ATTACK and not p2 and p1 or nil
			if plane.current then taken[plane.current] = (taken[plane.current] or 0) + 1 end
			flying[#flying + 1] = plane
		end
	end
	for _, plane in ipairs(flying) do
		local unitID, current = plane.id, plane.current
		local role = TAC.AeroRole(plane.asset.defID)
		local x, _, z = Spring.GetUnitPosition(unitID)
		local mission = TAC.aeroMissions[plane.asset]
		if not mission then -- after /luarules reload, or a gift
			mission = {x = x, z = z}
			TAC.aeroMissions[plane.asset] = mission
		end
		if current then taken[current] = taken[current] - 1 end
		local target = TAC.PickAeroTarget(role, x, z, mission, known, taken, current)
		if target then
			taken[target.id] = (taken[target.id] or 0) + 1
			if role ~= "superiority" then mission.x, mission.z = target.x, target.z end -- where to look for more
			if target.id ~= current then
				Spring.GiveOrderToUnit(unitID, CMD.ATTACK, {target.id}, EMPTY_TABLE)
			end
		elseif Dist2D(x, z, mission.x, mission.z) > 2000
		and not (plane.cmdID == CMD.MOVE and Dist2D(plane.p1, plane.p3, mission.x, mission.z) < 200) then
			-- back over its area, where it circles once there
			Spring.GiveOrderToUnit(unitID, CMD.MOVE, {mission.x, Spring.GetGroundHeight(mission.x, mission.z), mission.z}, EMPTY_TABLE)
		end
	end
end

-- the most contested beacon or lance: x, z, enemies known there
function TAC.ContestedArea(teamID, known)
	local bestX, bestZ, bestScore, bestCount
	local function Consider(x, z, bonus, weight)
		local count = 0
		for _, target in ipairs(known.ground) do
			if target.tier > 1 and Dist2D(x, z, target.x, target.z) < TAC.ZONE_RADIUS then count = count + 1 end
		end
		local score = (count + bonus) * weight
		if score >= 1 and score > (bestScore or 0) then bestX, bestZ, bestScore, bestCount = x, z, score, count end
	end
	local ours, others = GetBeaconsFor(teamID)
	for _, beacon in ipairs(ours) do Consider(beacon.x, beacon.z, 0, 1.5) end -- defend
	local pushed = {}
	for _, lance in ipairs(teamLances[teamID] or EMPTY_TABLE) do
		local x, z, count = LanceCentre((LanceActiveMembers(lance)))
		if x and count > 0 then
			Consider(x, z, 0, 1)
			for _, beacon in ipairs(others) do
				if lance.target == beacon.id and Dist2D(x, z, beacon.x, beacon.z) < 2500 then pushed[beacon.id] = count end
			end
		end
	end
	for _, beacon in ipairs(others) do -- support an attack
		Consider(beacon.x, beacon.z, pushed[beacon.id] and not beacon.neutral and pushed[beacon.id] / 2 or 0, 1)
	end
	return bestX, bestZ, bestCount
end

-- what a ground attack sortie is sent at: by kind first, then crowds, our lances' targets and threats to our beacons
function TAC.StrikeTarget(teamID, known)
	local focus = {}
	for _, lance in ipairs(teamLances[teamID] or EMPTY_TABLE) do
		if lance.focus then focus[lance.focus] = true end
	end
	local ours = GetBeaconsFor(teamID)
	local best, bestScore
	for _, target in ipairs(known.ground) do
		local score = target.tier * 100 + (focus[target.id] and 5 or 0)
		for _, other in ipairs(known.ground) do
			if Dist2D(target.x, target.z, other.x, other.z) < 600 then score = score + other.tier end
		end
		for _, beacon in ipairs(ours) do
			if Dist2D(target.x, target.z, beacon.x, beacon.z) < TAC.ZONE_RADIUS then score = score + 5 break end
		end
		if not best or score > bestScore then best, bestScore = target, score end
	end
	if best then return best end
	for unitID in pairs(teamTargets[teamID]) do -- nothing in sight: an outpost spotted earlier
		if Spring.ValidUnitID(unitID) and not Spring.GetUnitIsDead(unitID) and not Spring.AreTeamsAllied(Spring.GetUnitTeam(unitID), teamID) then
			local x, _, z = Spring.GetUnitPosition(unitID)
			return {x = x, z = z, tier = 1}
		end
	end
end

function TAC.SendAeros(teamID, assets, target, air)
	local order = target.id and {target.id} or {target.x, Spring.GetGroundHeight(target.x, target.z), target.z}
	if #assets == 0 or not GG.LaunchAeros(teamID, assets, order) then return end
	local sorties = TAC.aeroSorties[teamID] or {}
	TAC.aeroSorties[teamID] = sorties
	for _, asset in ipairs(assets) do
		local role = TAC.AeroRole(asset.defID)
		sorties[role] = (sorties[role] or 0) + 1
		TAC.aeroMissions[asset] = {x = target.x, z = target.z, air = air}
	end
end

function TAC.UpdateAeros(teamID, n) -- every second
	local assets = GG.TeamAeros(teamID)
	if #assets == 0 and n % 150 ~= 25 then return end -- still look out for enemy aeros now and then
	local known = TAC.LookForAeros(teamID, n)
	if #assets == 0 then return end
	TAC.FlyAeros(teamID, known)

	local ready = {intercept = {}, superiority = {}, attack = {}, multi = {}, assault = {}}
	local fighters, over = 0, 0 -- on their way to enemy aircraft, over a contested area
	for _, asset in ipairs(assets) do
		local role = TAC.AeroRole(asset.defID)
		if asset.state == TAC.AERO_READY then
			table.insert(ready[role], asset)
			TAC.aeroMissions[asset] = nil
		elseif asset.state == TAC.AERO_DEPLOYING or asset.state == TAC.AERO_DEPLOYED then
			local mission = TAC.aeroMissions[asset]
			if role == "intercept" or (mission and mission.air) then fighters = fighters + 1 end
			if role == "superiority" then over = over + 1 end
		end
	end

	-- enemy aeros: two planes for each ground attacker, one for others
	local needed, worst = -fighters, nil
	for _, target in ipairs(known.air) do
		if target.aero then
			needed = needed + (target.tier >= 3 and 2 or 1)
			if not worst or target.tier > worst.tier then worst = target end
		end
	end
	if worst then
		local flight = {}
		for _, role in ipairs({"intercept", "superiority", "multi"}) do
			while needed > 0 and ready[role][1] do
				table.insert(flight, table.remove(ready[role]))
				needed = needed - 1
			end
		end
		TAC.SendAeros(teamID, flight, worst, true)
	end
	if n % 90 ~= 25 then return end

	for _, target in ipairs(known.ship) do
		if target.tier > 0 and ready.multi[1] then -- one that carries Mechs, the others are gone in seconds
			TAC.SendAeros(teamID, ready.multi, target)
			ready.multi = {}
		end
	end
	if ready.superiority[1] and over < 2 then
		local x, z, count = TAC.ContestedArea(teamID, known)
		if x then
			TAC.SendAeros(teamID, count >= 4 and ready.superiority or {ready.superiority[1]}, {x = x, z = z})
		end
	end
	if ready.attack[1] or ready.multi[1] or ready.assault[1] then
		local target = TAC.StrikeTarget(teamID, known)
		if target then
			TAC.SendAeros(teamID, ready.attack, target)
			TAC.SendAeros(teamID, ready.multi, target)
			local sorties = TAC.aeroSorties[teamID] or EMPTY_TABLE
			if ready.assault[1] and (sorties.assault or 0) + 1 < (sorties.multi or 0) then TAC.SendAeros(teamID, {ready.assault[1]}, target) end
		end
	end
end

local WAIT_TIME = 3 * 30 -- 3s (was 45s); lance mechs are re-ordered by UpdateTeamLances
local UnitIdleCheck
function UnitIdleCheck(unitID, unitDefID, teamID)
	if Spring.GetUnitIsDead(unitID) or not Spring.ValidUnitID(unitID) then return false end
	local cmdQueueSize = (Spring.GetUnitCommandCount and Spring.GetUnitCommandCount(unitID)) or 0-- or Spring.GetCommandQueue(unitID, 0) or 0
	if cmdQueueSize > 0 then 
		--Spring.Echo(UnitDefs[unitDefID].name .. [[ "I'm so not idle!"]]) 
		return
	end
	local ud = UnitDefs[unitDefID]
	local cp = ud.customParams
	if cp.baseclass == "mech" and LanceUnitIdle(unitID) and (unitLance[unitID] or not teamMechsNeedingBays[unitID]) then
		return -- the lance layer will give it new orders on its next tick, also when it needs repairs
	end
	if cp.baseclass == "mech" then -- vehicles belong to the Bot Buddy, see ai_botBuddy.lua
		if teamMechsNeedingBays[unitID] then -- in need of repair, go to a mechbay or the dropship first
			TAC.SendHome(unitID, teamID)
			GG.Delay.DelayCall(UnitIdleCheck, {unitID, unitDefID, teamID}, WAIT_TIME) -- again if it has to wait there
		elseif cp.jumpjets then
			GG.Delay.DelayCall(RunAndJump, {unitID, unitDefID}, 1)
		else
			GG.Delay.DelayCall(Wander, {unitID, tonumber(cp.tonnage) <= 35 and CMD.MOVE}, 1)
		end
	end
end

	
function gadget:UnitIdle(unitID, unitDefID, teamID)
	if AI_TEAMS[teamID] then
		GG.Delay.DelayCall(UnitIdleCheck, {unitID, unitDefID, teamID}, WAIT_TIME)
	end
end

local OUTPOST_FUNCTION_ALIASES = {
	[AI_OUTPOST_DEFS["OUTPOST_C3ARRAY"]] = Spam,
	[AI_OUTPOST_DEFS["OUTPOST_LAUNCHER"]] = LauncherCalls,
	[AI_OUTPOST_DEFS["OUTPOST_AIRCON"]] = AirconCalls,
	[AI_OUTPOST_DEFS["OUTPOST_TURRETCONTROL"]] = TurretControlCalls,
}

function gadget:UnitLoaded(unitID, unitDefID, unitTeam, transportID, transportTeam)
	--if teamMechbayIDs[transportTeam][transportID] then
	if unitTeam == transportTeam and teamOutpostIDs[transportTeam]["OUTPOST_MECHBAY"][transportID] then -- no mods for allies in our bay
		Mod(unitID, transportID, GG.GetTeamResource(transportTeam, "salvage"))
	end
end

function gadget:UnitCreated(unitID, unitDefID, teamID)
	if unitDefID == BEACON_ID then
		local x,_,z = Spring.GetUnitPosition(unitID)
		table.insert(flagSpots, {x = x, z = z})
		table.insert(teamBeacons[teamID], unitID)
		beaconOutpostCounts[unitID] = 0
		beaconIDs[unitID] = teamID
	end
	if AI_TEAMS[teamID] then
		local unitDef = UnitDefs[unitDefID]
		if unitDef.name:find("dropzone") then
			dropZoneIDs[teamID] = unitID	
			Spam(teamID)
			Outpost(nil, teamID) -- these do nothing at the start of a match, see TAC.AwaitsFirstMechs and GameFrame
			Outpost(nil, teamID)
			Outpost(nil, teamID)
			teamDropshipOutposts[teamID] = 1
			GG.Delay.DelayCall(Outpost, {nil, teamID}, 1)
			if difficulty > 1 then -- loadsa money!
				Perk(unitID, unitDefID, nil, true)
			end
			--table.insert(teamOutpostIDs[teamID], unitID)
		elseif unitDef.customParams.baseclass == "mech" then
			local closeRange = WeaponDefs[unitDef.weapons[1].weaponDef].range * 0.7
			-- set engagement range to weapon 1 range
			Spring.SetUnitMaxRange(unitID, closeRange)
			teamMechCounts[teamID] = teamMechCounts[teamID] + 1
			RoleCountChange(teamID, unitDefID, 1)
		elseif GG.outpostDefs[unitDefID] then
			if AI_OUTPOST_DEFS[unitDef.name:upper()] then
				teamOutpostCounts[teamID][unitDefID] = teamOutpostCounts[teamID][unitDefID] + 1
			end
			--table.insert(teamOutpostIDs[teamID], unitID)
			if difficulty > 1 then -- loadsa money!
				Perk(unitID, unitDefID, nil, true)
			end
		end
	end
end

function gadget:UnitUnloaded(unitID, unitDefID, teamID, transportID, transportTeam)
	if AI_TEAMS[teamID] then
		local ud = UnitDefs[unitDefID]
		local cp = ud.customParams
		local transportDefID = transportID and Spring.GetUnitDefID(transportID)
		if transportDefID and (transportDefID == AI_OUTPOST_DEFS["OUTPOST_MECHBAY"] or GG.dropShipCache[transportDefID] == "mech") then
			teamMechsNeedingBays[unitID] = nil -- repaired and rearmed
		end
		if AI_OUTPOST_DEFS[ud.name:upper()] then
			-- TODO: really this should be updated here, but creates an even worse race condition than having it upon ordering
			--[[local beaconID = Spring.GetUnitRulesParam(unitID, "beaconID")
			if beaconID then
				beaconOutpostCounts[beaconID] = beaconOutpostCounts[beaconID] + 1
			end]]
			local func = OUTPOST_FUNCTION_ALIASES[unitDefID]
			if func then -- the  Outpost should trigger a function
				GG.Delay.DelayCall(func, {teamID}, 10 * 30)
			end
			for _, name in pairs(AI_OUTPOST_OPTIONS) do
				if unitDefID == AI_OUTPOST_DEFS[name] then	
					teamOutpostIDs[teamID][name][unitID] = true	
				end
			end
			Perk(unitID, unitDefID, nil, true)
		elseif cp.jumpjets then
			--Spring.Echo("JUMP MECH!")
			Perk(unitID, unitDefID, PERK_JUMP)
			LanceUnitReady(unitID, unitDefID, teamID) -- was RunAndJump(unitID, unitDefID)
			Spring.SetUnitMaxRange(unitID, ud.customParams.maxrange) -- also undoes the out-of-ammo range cut
		elseif cp.baseclass == "mech" then
			--Spring.Echo("MECH!")
			Perk(unitID, unitDefID, nil, true)
			LanceUnitReady(unitID, unitDefID, teamID) -- was Wander(unitID, tonumber(cp.tonnage) <= 35 and CMD.MOVE)
			Spring.SetUnitMaxRange(unitID, ud.customParams.maxrange)
		end
	end
end

function gadget:UnitDestroyed(unitID, unitDefID, teamID, attackerID, attackerDefID, attackerTeam)
	LanceOnUnitDestroyed(unitID, unitDefID, teamID, attackerTeam)
	TAC.StrikeContactDied(unitID)
	teamMechsNeedingBays[unitID] = nil
	if AI_TEAMS[teamID] then
	
		local beaconID = Spring.GetUnitRulesParam(unitID, "beaconID") -- not cleared until 5 frames later by game_outposts
		if GG.outpostDefs[unitDefID] and beaconID then
			-- An outpost that did not arrive by dropship (/give, map-spawned) has its own unitID as
			-- beaconID (scripts/Outpost.lua), and salvage yards are not in teamOutpostCounts, so
			-- only count down what was counted up.
			local teamCounts = teamOutpostCounts[teamID]
			if teamCounts[unitDefID] then
				teamCounts[unitDefID] = math.max(0, teamCounts[unitDefID] - 1)
			end
			if beaconOutpostCounts[beaconID] then
				beaconOutpostCounts[beaconID] = math.max(0, beaconOutpostCounts[beaconID] - 1)
			end
			--Spring.Echo("UnitDestroyed outpost died BID:", beaconID, "TID:", teamID, UnitDefs[unitDefID].name, "new beacon outpost count", beaconOutpostCounts[beaconID])
			-- Just set all these to nil regardless of which it was
			for _, name in pairs(AI_OUTPOST_OPTIONS) do
				teamOutpostIDs[teamID][name][unitID] = nil
			end
			-- don't replace it straight away: mechs first, and the once-a-minute check rebuilds it later (the only mech bay sooner, see GameFrame)
			TAC.beaconRebuildFrame[beaconID] = Spring.GetGameFrame() + TAC.REBUILD_DELAY
		elseif UnitDefs[unitDefID].name:find("dropzone") then -- TODO: "DROPZONE_IDS[unitDefID] then" should work here
			dropZoneIDs[teamID] = nil
			-- TODO: why doesn't it get auto-switched like it does for player? Presume it is a widget so isn't executed as unsynced?
			local newBaseBeacon = next(teamBeacons[teamID])
			if newBaseBeacon and Spring.ValidUnitID(newBaseBeacon) then
				Spring.GiveOrderToUnit(newBaseBeacon, GG.CustomCommands.GetCmdID("CMD_DROPZONE"), EMPTY_TABLE, EMPTY_TABLE)
			end
		elseif UnitDefs[unitDefID].customParams.baseclass == "mech" then
			teamMechCounts[teamID] = teamMechCounts[teamID] - 1
			RoleCountChange(teamID, unitDefID, -1)
			LanceRemoveUnit(unitID)
			Spam(teamID)
		end
	end
	if attackerTeam and AI_TEAMS[attackerTeam] then
		--Spam(attackerTeam)
		if attackerID and not Spring.GetUnitIsDead(attackerID) and (UnitDefs[attackerDefID].customParams.baseclass == "mech") then 
			Perk(attackerID, attackerDefID) 
		end
	end
	for aiTeamID in pairs(AI_TEAMS) do
		teamTargets[aiTeamID][unitID] = nil
	end
end

function gadget:UnitGiven(unitID, unitDefID, newTeam, oldTeam)
	LanceOnUnitGiven(unitID, unitDefID, newTeam, oldTeam)
	if unitLance[unitID] then
		LanceRemoveUnit(unitID)
		RoleCountChange(oldTeam, unitDefID, -1)
	end
	if unitDefID == BEACON_ID then
		beaconIDs[unitID] = newTeam
		table.insert(teamBeacons[newTeam], unitID)
		beaconOutpostCounts[unitID] = 0
		-- TODO: not sure if I need to be so careful here or can remove during the loop?
		local toRemove = 0
		for i, beaconID in ipairs(teamBeacons[oldTeam]) do
			if beaconID == unitID then
				toRemove = i
			end
		end
		if toRemove > 0 then
			table.remove(teamBeacons[oldTeam], toRemove)
		end
		if AI_TEAMS[newTeam] then
			Outpost(unitID, newTeam)
			Spam(newTeam)
		end
	elseif GG.outpostDefs[unitDefID] then
		gadget:UnitDestroyed(unitID, unitDefID, oldTeam)
		gadget:UnitUnloaded(unitID, unitDefID, newTeam)
	end
end

--[[function gadget:AllowCommand(unitID, unitDefID, teamID, cmdID, cmdParams, cmdOptions)
	if AI_TEAMS[teamID] then
		if UnitDefs[unitDefID].customParams.baseclass == "mech" 
		and not (cmdOptions.shift or cmdOptions.alt)
		and (Spring.GetCommandQueue(unitID, -1, false) or 0) > 0 
		--and not cmdID == CMD.INSERT
		then
			Spring.Echo(UnitDefs[unitDefID].name, "Tried to replace a queue with ", cmdID, CMD[cmdID])
			--return false -- unit has a queue and this is trying to replace it
		end
	end
	return true
end]]

function gadget:UnitDamaged(unitID, unitDefID, unitTeam, damage, paralyzer, weaponDefID, projectileID, attackerID, attackerDefID, attackerTeam)
	if AI_TEAMS[unitTeam] then
		LanceOnUnitDamaged(unitID, unitTeam, attackerID, attackerTeam)
	end
end

function gadget:UnitEnteredLos(unitID, unitTeam, allyTeam, unitDefID)
	-- counter-buying intel: remember enemy mechs our allyteam has seen
	if unitDefID and select(6, Spring.GetTeamInfo(unitTeam)) ~= allyTeam then
		NoteEnemySeen(unitID, unitTeam, allyTeam, unitDefID)
	end
end

function gadget:GameFrame(n)
	TAC.NavStep() -- walkability maps for jump-aware movement, built a slice per frame
	if n % TAC.MICRO_TICK == 7 then -- per-mech range, heat and ammo control
		for teamID in pairs(AI_TEAMS) do
			if not select(3, Spring.GetTeamInfo(teamID)) then
				UpdateTeamMicro(teamID)
			end
		end
	end
	if n % LANCE_TICK == 15 then -- lance orders, offset from the once-a-minute work
		for teamID in pairs(AI_TEAMS) do
			if not select(3, Spring.GetTeamInfo(teamID)) then
				UpdateTeamLances(teamID)
			end
		end
	end
	if n % TAC.STRIKE_TICK == 25 then -- uplink strikes
		for teamID in pairs(AI_TEAMS) do
			if not select(3, Spring.GetTeamInfo(teamID)) then
				TAC.UplinkStrike(teamID, n)
			end
		end
	end
	if n % 300 == 20 then -- without a mech bay: order one as soon as it can be paid for
		for teamID in pairs(AI_TEAMS) do
			if not select(3, Spring.GetTeamInfo(teamID)) then
				if not TAC.firstMechsSent[teamID] and dropZoneIDs[teamID] then
					if not TAC.AwaitsFirstMechs(teamID) then -- first mechs on their way: now the dropzone's opening outposts
						for i = 1, TAC.OUTPOST_BASE do Outpost(nil, teamID) end
					elseif (GG.orderSizes[dropZoneIDs[teamID]] or 0) == 0 then -- couldn't afford any yet
						Spam(teamID)
					end
				elseif TAC.NeedsMechbay(teamID) and TAC.MechbayBeacon(teamID) then
					Outpost(nil, teamID)
				end
			end
		end
	end
	if n % 150 == 40 then
		for teamID in pairs(AI_TEAMS) do
			if not select(3, Spring.GetTeamInfo(teamID)) then
				TAC.SellIdleAeros(teamID, n)
			end
		end
	end
	if n % 30 == 25 then
		for teamID in pairs(AI_TEAMS) do
			if not select(3, Spring.GetTeamInfo(teamID)) then
				TAC.UpdateAeros(teamID, n)
				if n % 450 == 25 then AirconCalls(teamID) end -- buy
			end
		end
	end
	if n % (30 * 60) == 0 then -- once a minute
		for teamID in pairs(AI_TEAMS) do
			if not select(3, Spring.GetTeamInfo(teamID)) then -- not dead
				-- try and buy new mechs
				Spam(teamID)
				-- try and order cruise missile strikes
				LauncherCalls(teamID)
				-- try and order turrets
				TurretControlCalls(teamID)
				-- try and outpost any beacons
				for i, unitID in pairs(teamBeacons[teamID]) do
					Outpost(unitID, teamID)
				end
				-- try and upgrade any existing outposts
				for _, name in pairs(AI_OUTPOST_OPTIONS) do
					for unitID in pairs(teamOutpostIDs[teamID][name]) do
						if name == "OUTPOST_UPLINK" then
							TAC.UpgradeUplink(unitID, teamID)
						elseif name ~= "OUTPOST_AIRCON" or TAC.WantsAvenger(teamID) then
							Perk(unitID, AI_OUTPOST_DEFS[name])
						end
					end
				end
			end
		end
	end
end

else
--	UNSYNCED
return false end