-- Loading and unloading of the ships that carry Mechs (Leopard, Union, Overlord).
-- They bring their delivery down the ramps first. After that, Mechs can walk in (outpost_mechBay.lua gives
-- the order and calls Boarding), are repaired and rearmed inside like in a Mech Bay but faster, and walk out
-- by the same ramp when done. The ship stays while anyone is aboard, Launch sends them all out.
--
-- For the dropship panel (mcl_gui_dropzone.lua) the ship has the unit rules param "ramp_state": 1 open,
-- 2 told to launch, 0 closed. Its passengers have "dropship_bay": 1 on their way in, 2 being repaired,
-- 3 ready to go, 4 on their way out, 0 or none for what it brought from orbit.
--
-- Each ship's file fills in RAMPS, a list of
--   {link, linkAxis, linkOut, pad, padOut, = the two pieces that carry a unit, and how far each moves to the foot
--    slope = angle of the ramp, side = angle of the ramp round the ship,
--    pace = walking speed on the ramp / speed of the unit, pause = ms after a unit walked out,
--    Open = , Close = , both wait until the door is done, vtolPad = where flying cargo leaves (Union)}
RAMPS = {}

-- Tuning
local REPAIR_SPEED = 2			-- times as fast as a Mech Bay
local REPAIR_RATE = 0.05		-- share of its health a Mech gets back per step, as in Outpost_MechBay.lua
local IDLE_TIME = 5000			-- ms a Mech stays when there is nothing left to do, as in Outpost_MechBay.lua
local LINGER = 10000			-- ms on the ground after the last Mech used a ramp
local HOLD_RANGE = 700			-- the ship also waits for Mechs on their way in, from this distance,
local HOLD_TIME = 20 * 30		-- but only this long
local WAIT_DIST = 170			-- where the others wait for their turn, from the foot of the ramp
local CAPACITY = tonumber(unitDef.customParams.mechcapacity) or 0

-- Variables
local patients = {} -- [mechID] = {ramp = , ready = done, time = when it came in, leaving = on its way out}
local boarders = {} -- [mechID] = {ramp = , seen = last frame its order was alive, time = first, near = since when}
local refused = {}  -- [mechID] = frame, its order to board ends
local open = false  -- down, and not about to leave
local lastUse = 0
local launching = false -- told to leave as soon as everybody is out

local GetGameFrame = Spring.GetGameFrame
local GetScriptEnv = Spring.UnitScript.GetScriptEnv
local CallAsUnit = Spring.UnitScript.CallAsUnit

local function Alive(id)
	return id and Spring.ValidUnitID(id) and not Spring.GetUnitIsDead(id)
end

local function DistToFoot(ramp, id, ahead)
	local x, _, z = Spring.GetUnitPosition(id)
	ahead = ahead or 0
	return math.sqrt((x - ramp.x - ramp.dx * ahead)^2 + (z - ramp.z - ramp.dz * ahead)^2)
end

-- the pieces that carry units, at the top or the foot of the ramp, facing out or in
local function SetPad(ramp, atFoot, inwards)
	Move(ramp.link, ramp.linkAxis, atFoot and ramp.linkOut or 0)
	Move(ramp.pad, z_axis, atFoot and ramp.padOut or 0)
	Turn(ramp.pad, y_axis, inwards and math.pi or 0)
	Turn(ramp.pad, x_axis, inwards and ramp.slope or -ramp.slope) -- level
end

local function FindFeet()
	for _, ramp in ipairs(RAMPS) do
		Turn(ramp.link, y_axis, ramp.side)
		Turn(ramp.link, x_axis, ramp.slope)
		SetPad(ramp, true)
		local x, _, z, dx, _, dz = Spring.GetUnitPiecePosDir(unitID, ramp.pad)
		local length = math.sqrt(dx * dx + dz * dz)
		ramp.x, ramp.z, ramp.dx, ramp.dz = x, z, dx / length, dz / length
		local outX, outZ = ramp.x + ramp.dx * 90, ramp.z + ramp.dz * 90
		ramp.offMap = outX < 0 or outZ < 0 or outX > Game.mapSizeX or outZ > Game.mapSizeZ
		SetPad(ramp, false)
	end
end

local function OpenRamp(ramp)
	if not ramp.isOpen then
		ramp.isOpen = true
		PlaySound("dropship_dooropen")
		ramp.Open()
	end
end

local function StartWalking(id)
	local env = GetScriptEnv(id)
	if env and env.script and env.script.StartMoving then
		CallAsUnit(id, env.script.StartMoving, false)
		Spring.SetUnitCOBValue(id, COB.ACTIVATION, 1)
	end
end

local function WalkOut(ramp, id)
	OpenRamp(ramp)
	if not Alive(id) then return end
	local ud = UnitDefs[Spring.GetUnitDefID(id)]
	StartWalking(id)
	if ud.canFly and ramp.vtolPad then
		Move(ramp.vtolPad, x_axis, 0)
		Spring.UnitScript.AttachUnit(ramp.vtolPad, id)
		Move(ramp.vtolPad, x_axis, 128, 64)
		WaitForMove(ramp.vtolPad, x_axis)
		if Alive(id) then Spring.SetUnitVelocity(id, 8, 4, 0) end
	else
		SetPad(ramp, false)
		Spring.UnitScript.AttachUnit(ramp.pad, id)
		local speed = ud.speed * ramp.pace
		Move(ramp.link, ramp.linkAxis, ramp.linkOut, speed)
		WaitForMove(ramp.link, ramp.linkAxis)
		Move(ramp.pad, z_axis, ramp.padOut, speed)
		WaitForMove(ramp.pad, z_axis)
	end
	if Alive(id) then
		Spring.UnitScript.DropUnit(id)
		Spring.SetUnitBlocking(id, true, true, true, true, true, true, true)
		if ud.canFly then
			Spring.GiveOrderToUnit(id, CMD.MOVE, {TX + 256, 0, TZ}, {})
		elseif Spring.GetUnitCommandCount(id) == 0 then -- make room for the next one, unless it has somewhere to go
			local x, z = TX + 350 * ramp.dx + math.random(-100, 100), TZ + 350 * ramp.dz + math.random(-100, 100)
			Spring.SetUnitMoveGoal(id, x, Spring.GetGroundHeight(x, z), z, 25)
		end
		CargoOut(id)
	end
end

---------------------------------------------------------------------
-- Mechs coming in for repairs
---------------------------------------------------------------------
local function Refused(id)
	return refused[id] and GetGameFrame() - refused[id] < 60
end

local function IsBoarding(id) -- its order is still alive
	return boarders[id] and not Refused(id) and Alive(id) and GetGameFrame() - boarders[id].seen < 45
end

-- Mechs aboard, those still to be delivered too, and those on their way up a ramp
local function MechsAboard()
	local count = 0
	for _, id in ipairs(Spring.GetUnitIsTransporting(unitID) or {}) do
		if GG.mechCache[Spring.GetUnitDefID(id)] then count = count + 1 end
	end
	for _, ramp in ipairs(RAMPS) do
		if ramp.called and Alive(ramp.called) and Spring.GetUnitTransporter(ramp.called) ~= unitID then count = count + 1 end
	end
	return count
end

local function CanSell(id, patient) -- not an ally's
	return patient and not patient.leaving and Alive(id) and Spring.GetUnitTeam(id) == Spring.GetUnitTeam(unitID)
end

-- can Mechs come aboard now?
function BoardingOpen()
	return open and not launching
end

-- Called all the time while a Mech has the order to board. Returns where it should go, nothing if it can't board.
function Boarding(id)
	if Refused(id) or not BoardingOpen() then
		refused[id] = nil
		boarders[id] = nil
		return
	end
	local frame = GetGameFrame()
	local me = boarders[id]
	if me and frame - me.seen >= 45 then me = nil end -- an older order
	if not me then
		me = {time = frame}
		boarders[id] = me
		-- the nearest ramp, or another if several Mechs want to use that one
		local best
		for _, ramp in ipairs(RAMPS) do
			local score = DistToFoot(ramp, id) + (ramp.offMap and 10000 or 0)
			for otherID, other in pairs(boarders) do
				if other.ramp == ramp and IsBoarding(otherID) then score = score + 250 end
			end
			for _, other in pairs(patients) do
				if other.ramp == ramp then score = score + 250 end
			end
			if not best or score < best then me.ramp, best = ramp, score end
		end
	end
	me.seen = frame
	local ramp = me.ramp
	if not me.near and DistToFoot(ramp, id) < HOLD_RANGE then me.near = frame end

	-- its turn: line up with the ramp, then go to its foot. Else wait in front, left and right of the way out
	local ahead, aside = 0, 0
	if ramp.called == id then
		me.linedUp = me.linedUp or DistToFoot(ramp, id, 90) < 45
		if not me.linedUp then ahead = 90 end
	else
		local place = 0
		for otherID, other in pairs(boarders) do
			if otherID ~= id and other.ramp == ramp and otherID ~= ramp.called and IsBoarding(otherID)
			and (other.time < me.time or (other.time == me.time and otherID < id)) then
				place = place + 1
			end
		end
		ahead = WAIT_DIST + 70 * math.floor(place / 2)
		aside = (place % 2 == 0 and 1 or -1) * 90
	end
	local goalX = ramp.x + ramp.dx * ahead + ramp.dz * aside
	local goalZ = ramp.z + ramp.dz * ahead - ramp.dx * aside

	-- the hull doesn't block the ground, so walk round it rather than through it
	local x, _, z = Spring.GetUnitPosition(id)
	local wayX, wayZ = goalX - x, goalZ - z
	local length = math.sqrt(wayX * wayX + wayZ * wayZ)
	local footDist = math.sqrt((ramp.x - TX)^2 + (ramp.z - TZ)^2)
	if length > 1 then
		local along = ((TX - x) * wayX + (TZ - z) * wayZ) / length
		local offX, offZ = x + wayX * along / length - TX, z + wayZ * along / length - TZ -- nearest the way comes to the ship
		local off = math.sqrt(offX * offX + offZ * offZ)
		if along > 0 and along < length and off < footDist * 0.6 then
			if off < 1 then offX, offZ, off = ramp.dz, -ramp.dx, 1 end
			goalX, goalZ = TX + offX / off * footDist * 1.25, TZ + offZ / off * footDist * 1.25
		end
	end
	return goalX, goalZ
end

-- Everybody aboard walks out, nobody else gets in, then it takes off
function Launch()
	if not open or launching then return end
	launching = true
	Spring.SetUnitRulesParam(unitID, "ramp_state", 2)
	for _, patient in pairs(patients) do patient.ready = true end
	for id in pairs(boarders) do
		if IsBoarding(id) then refused[id] = GetGameFrame() end
	end
end

-- outpost_mechBay.lua sells these
function TakeForSale(ids)
	local mechs = {}
	for _, id in ipairs(ids) do
		if CanSell(id, patients[id]) then
			mechs[#mechs + 1] = id
			patients[id] = nil
			lastUse = GetGameFrame()
		end
	end
	return mechs
end

local function SetBay(id, value)
	if Alive(id) then Spring.SetUnitRulesParam(id, "dropship_bay", value, {allied = true}) end
end

local function Treat(id)
	SetSignalMask(RAMPS)
	local env = GetScriptEnv(id)
	local mechInfo = GG.lusHelper[Spring.GetUnitDefID(id)]
	local busy = true
	while busy and patients[id] and not patients[id].ready do
		Sleep(1000 / REPAIR_SPEED)
		if not Alive(id) then break end
		busy = false
		local health, maxHealth = Spring.GetUnitHealth(id)
		if health < maxHealth then
			Spring.SetUnitHealth(id, math.min(health + maxHealth * REPAIR_RATE, maxHealth))
			busy = true
		end
		for limb, maxHP in pairs(mechInfo.limbHPs) do
			if (Spring.GetUnitRulesParam(id, "limb_hp_" .. limb) or 100) < 100 then
				CallAsUnit(id, env.limbHPControl, limb, -maxHP * REPAIR_RATE)
				busy = true
			end
		end
		for weaponID, ammoType in pairs(mechInfo.ammoTypes) do
			busy = CallAsUnit(id, env.ChangeAmmo, ammoType, mechInfo.burstLengths[weaponID] or 1) or busy
		end
	end
	SetBay(id, 3)
	local done = GetGameFrame() + IDLE_TIME * 0.03
	while patients[id] and not patients[id].ready and GetGameFrame() < done do Sleep(200) end
	if patients[id] then patients[id].ready = true end
end

local function WalkIn(ramp, id)
	ramp.called = id
	OpenRamp(ramp)
	SetPad(ramp, true, true)
	local giveUp = GetGameFrame() + HOLD_TIME
	while IsBoarding(id) and not (boarders[id].linedUp and DistToFoot(ramp, id) < 18) and GetGameFrame() < giveUp do
		Sleep(66)
	end
	if not IsBoarding(id) or DistToFoot(ramp, id) > 60 or Spring.MoveCtrl.IsEnabled(id) then
		if IsBoarding(id) then -- something keeps it from getting here: to the back of the queue, then give up
			local me = boarders[id]
			if me.tried then
				refused[id] = GetGameFrame()
			else
				me.tried, me.linedUp, me.time = true, nil, GetGameFrame()
			end
		end
		ramp.called = nil
		return
	end
	boarders[id] = nil
	-- it turns to face the ship from however it stands
	local mechX, _, mechZ = Spring.GetUnitDirection(id)
	Turn(ramp.pad, y_axis, math.atan2(mechX, mechZ) - math.atan2(ramp.dx, ramp.dz))
	Turn(ramp.pad, y_axis, math.pi, math.rad(120))
	SetBay(id, 1)
	Spring.UnitScript.AttachUnit(ramp.pad, id)
	Spring.GiveOrderToUnit(id, CMD.REMOVE, {GG.CustomCommands.GetCmdID("CMD_BOARD_DROPSHIP")}, {"alt"})
	StartWalking(id)
	local speed = UnitDefs[Spring.GetUnitDefID(id)].speed * ramp.pace
	Move(ramp.pad, z_axis, 0, speed)
	WaitForMove(ramp.pad, z_axis)
	Move(ramp.link, ramp.linkAxis, 0, speed)
	WaitForMove(ramp.link, ramp.linkAxis)
	ramp.called = nil
	lastUse = GetGameFrame()
	if not Alive(id) then return end
	Spring.UnitScript.AttachUnit(-1, id) -- inside, out of sight and out of reach
	CallAsUnit(id, GetScriptEnv(id).script.StopMoving)
	Spring.SetUnitCOBValue(id, COB.ACTIVATION, 0)
	patients[id] = {ramp = ramp, time = lastUse, ready = launching}
	SetBay(id, 2)
	StartThread(Treat, id)
end

-- first come, first served
local function First(list, ramp, condition)
	local first
	for id, entry in pairs(list) do
		if entry.ramp == ramp and condition(id, entry)
		and (not first or entry.time < list[first].time or (entry.time == list[first].time and id < first)) then
			first = id
		end
	end
	return first
end

local function WorkRamp(index)
	SetSignalMask(RAMPS)
	local ramp = RAMPS[index]
	-- what it brought from orbit, shared out between the ramps
	for i = index, numCargo, #RAMPS do
		if Alive(cargo[i]) then
			WalkOut(ramp, cargo[i])
			Sleep(ramp.pause)
		end
	end
	ramp.delivered = true
	lastUse = GetGameFrame()
	while open do
		local leaver = First(patients, ramp, function(id, patient) return patient.ready end)
		local boarder = not leaver and MechsAboard() < CAPACITY
			and First(boarders, ramp, function(id) return IsBoarding(id) and DistToFoot(ramp, id) < WAIT_DIST * 2.5 end)
		if leaver then
			patients[leaver].leaving = true
			SetBay(leaver, 4)
			WalkOut(ramp, leaver)
			SetBay(leaver, 0) -- no longer aboard
			patients[leaver] = nil
			lastUse = GetGameFrame()
			Sleep(ramp.pause)
		elseif boarder then
			WalkIn(ramp, boarder)
		else
			Sleep(200)
		end
	end
	if ramp.isOpen then
		SetPad(ramp, false)
		PlaySound("dropship_doorclose")
		ramp.Close()
		ramp.isOpen = false
	end
	ramp.done = true
end

local function InUse()
	for _, ramp in ipairs(RAMPS) do
		if not ramp.delivered or ramp.called then return true end
	end
	for id in pairs(patients) do
		if not Alive(id) then
			patients[id] = nil
		end
	end
	if next(patients) then return true end
	if (hangarUsers or 0) > 0 then return true end -- aerofighters, see DropshipSpheroid.lua
	for id, boarder in pairs(boarders) do
		if IsBoarding(id) and boarder.near and GetGameFrame() - boarder.near < HOLD_TIME then return true end
	end
	return false
end

function UnloadCargo()
	SetSignalMask(RAMPS)
	FindFeet()
	open = true
	if #RAMPS == 1 then OpenRamp(RAMPS[1]) end
	lastUse = GetGameFrame()
	Spring.InsertUnitCmdDesc(unitID, GG.launchCmdDesc)
	Spring.InsertUnitCmdDesc(unitID, GG.sellMechCmdDesc)
	Spring.SetUnitRulesParam(unitID, "ramp_state", launching and 2 or 1)
	for i = 1, #RAMPS do StartThread(WorkRamp, i) end
	while InUse() or not launching and GetGameFrame() - lastUse < LINGER * 0.03 do Sleep(200) end
	open = false
	Spring.SetUnitRulesParam(unitID, "ramp_state", 0)
	leaving = true
	for _, ramp in ipairs(RAMPS) do
		while not ramp.done do Sleep(100) end
	end
	TakeOff()
end
