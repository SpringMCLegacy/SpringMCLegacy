-- includes need a comment on first line apparantly?
-- ENGINES is set by Union.lua and Overlord.lua, they fly on MoveCtrl gravity so the throttles are fixed per stage
local function GroundWinds()
	GG.EmitLupsSfx(unitID, "exhaust_ground_winds", 1, {pos = {0,0,0}, repeatEffect = false})
	GG.EmitLupsSfx(unitID, "exhaust_ground_winds", 1, {pos = {0,0,0}, repeatEffect = false, delay = 80})
end

local function FreeFall()
	PlaySound("dropship_entry")
	GG.EmitLupsSfx(unitID, "dropship_hull_heat", 1, {count = 70, pos = {0,0,0}, repeatEffect = 4})
	GG.EmitLupsSfx(unitID, "dropship_hull_heat", 1, {count = 90, pos = {0,0,0}, repeatEffect = 3, delay = 10})
	GG.EmitLupsSfx(unitID, "dropship_hull_heat", 1, {count = 90, pos = {0,0,0}, repeatEffect = 3, delay = 20})
end

local function Landed()
	for _, x in ipairs{1, -1} do
		for _, z in ipairs{1, -1} do
			GG.EmitLupsSfx(unitID, "valve_release", 1, {pos = {x * 80, 100, z * 80}, emitVector = {x, 0, z}})
		end
	end
	GG.EmitLupsSfx(unitID, "valve_sound", 1)
	GG.EmitLupsSfx(unitID, "land_sound", 1)
	GroundWinds()

	local REST = 10
	local RETURN = 6
	local hull = piece("hull")
	Move(hull, y_axis, -REST, 2 * REST)
	for i = 1, info.numGears do
		Move(gears[i].joint, y_axis, REST, 2 * REST)
	end
	WaitForMove(gears[info.numGears].joint, y_axis)
	Move(hull, y_axis, -RETURN, RETURN)
	for i = 1, info.numGears do
		Move(gears[i].joint, y_axis, RETURN, RETURN)
	end
	WaitForMove(gears[info.numGears].joint, y_axis)
	StartThread(UnloadCargo)
end

local function BlastOff()
	PlaySound("dropship_entry")
	PlaySound("dropship_liftoff")
	GroundWinds()
	GG.RemoveGrassCircle(TX, TZ, 230)
	GG.SpawnDecal("decal_drop", TX, TZ)
end

ENGINE_STAGES = {
	[1] = {fx = FreeFall}, -- engines out
	[2] = {main = 1, lift = 0.8}, -- suicide burn, and the climb to orbit
	[3] = {main = 0.3, lift = 0.55}, -- letting down
	[4] = {fx = Landed}, -- engines out
	[5] = {main = 1, lift = 1, fx = BlastOff},
}

function WeaponCanFire(weaponID)
	-- same for both now there is no sniper cannon
	if missileWeaponIDs[weaponID] then return stage == 4
	else return true
	end
end

function DeployWeapons(out)
	-- no-op for both now there is no sniper cannon
end

function TouchDown()
	landed = true
	PlaySound("dropship_stomp")
	if crashing then
		--Spring.Echo("crashing in touchdown")
		crashing = false
		Spring.DestroyUnit(unitID, true)
	else -- safely down
		stage = 4
		for i = 1, info.numDusts do
			local pieceNum = piece("dust" .. i)
			GG.EmitSfxName(unitID, pieceNum, "mech_jump_dust")
			local px, _, pz, dx2, _, dz2 = Spring.GetUnitPiecePosDir(unitID, pieceNum) -- position of dust
			local _, _, _, dx, _, dz = Spring.GetUnitPiecePosDir(unitID, gears[i].joint) -- angle of the joint piece which faces outwards
			local front, up, right = Spring.GetUnitVectors(unitID)
			--GG.SpawnDecal("decal_foot", px, pz, nil, (2*(i+1) +1)*math.pi/4 - math.atan2(front[1], front[3]))
			GG.SpawnDecal("decal_foot", px, pz, nil, gearAngles[i] - math.atan2(front[1], front[3]))
		end
		local victims = Spring.GetUnitsInCylinder(TX, TZ, 180)
		for i, victimID in pairs(victims) do
			-- squash enemies only, never our own side
			if victimID ~= unitID and not Spring.AreTeamsAllied(Spring.GetUnitTeam(unitID), Spring.GetUnitTeam(victimID)) and not GG.InvincibleUnit(Spring.GetUnitDefID(victimID)) and not Spring.GetUnitTransporter(victimID) then
				Spring.DestroyUnit(victimID, true, false)
			end
		end
		StartThread(DeployWeapons, true)
	end
end

-- AEROFIGHTER HANGAR
-- outpost_airCon.lua launches aerofighters from here, in the air too, and sends them back in once the ship
-- is down. Union.lua and Overlord.lua fill in the table:
-- height, radius: where the openings are, on both flanks of the ship. doorTime: frames until they are open
HANGAR = {}
hangarUsers = 0 -- aerofighters on their way in or out, the ship waits for them (DropshipRamps.lua)
leaving = false
local HANGAR_CEILING = 3000 -- nothing is launched above this once the ship is on its way back up

function HangarState()
	if crashing then return end
	if leaving then
		local _, y = Spring.GetUnitPosition(unitID)
		return y - GY < HANGAR_CEILING and "leaving" or nil
	end
	if stage < 2 then return "falling" end
	return BoardingOpen() and "open" or "landing"
end

function HangarUse(use)
	hangarUsers = math.max(0, hangarUsers + (use and 1 or -1))
	HangarDoor()
end

function HangarDoor() -- also open while the ramp is down
	if HANGAR.Door then HANGAR.Door(hangarUsers > 0 or HANGAR.withRamp) end
end

function TakeOff(bugout)
	leaving = true
	GG.PlaySoundForTeam(teamID, "bb_dropship_departing", 1)
	stage = 5 --3
	if landed then Sleep(700) end -- hold down whilst the engines light
	Spring.MoveCtrl.Enable(unitID)
	Spring.MoveCtrl.SetGravity(unitID, -1 * GRAVITY)
	Sleep(2500)
	stage = 2
	PlaySound("dropship_entry")
	StartThread(LandingGearUp)
	local DZID = GG.teamDropZones[teamID]
	env = Spring.UnitScript.GetScriptEnv(DZID)
	if env then env.ClearTheDeck(false) end
	Sleep(10000)
	-- We're out of the atmosphere, bye bye!
	if bugout then
		for i, cargoID in pairs(cargo) do
			GG.ChangeTeamResource(teamID, "cbills", UnitDefs[Spring.GetUnitDefID(cargoID)].metalCost)
			Spring.DestroyUnit(cargoID, false, true)
		end
		GG.PlaySoundForTeam(teamID, "bb_reinforcements_refund", 1)
	end
	Spring.DestroyUnit(unitID, false, true)
end

GRAVITY = 130/Game.gravity -- TODO: this should be in main dropship
function FindA(s, u, v)
	return CONVERSION * GRAVITY * (v^2 - u^2) / (2*s)
end

function Drop()
	Signal(Drop)
	SetSignalMask(Drop)
	Spring.SetTeamRulesParam(Spring.GetUnitTeam(unitID), "DROPSHIP_COOLDOWN", -1)
	PlaySound("dropship_entry")
	GG.PlaySoundForTeam(teamID, "BB_Dropship_Inbound", 1)
	Spring.MoveCtrl.Enable(unitID)
	Spring.MoveCtrl.SetPosition(unitID, TX, GY + DROP_HEIGHT, TZ)
	Spring.MoveCtrl.SetHeading(unitID, HEADING)
	Spring.MoveCtrl.SetVelocity(unitID, 0, V_START, 0)
	Spring.MoveCtrl.SetGravity(unitID, FindA(DROP_HEIGHT - BURN_HEIGHT, V_START, V_BURNSTART))
	--Spring.Echo("1st a", FindA(DROP_HEIGHT - BURN_HEIGHT, V_START, V_BURNSTART))
	local SPEED = 0
	
	stage = 1
	
	-- Wait whilst we fall
	local _, y, _ = Spring.GetUnitPosition(unitID)
	--Spring.Echo("1st Y", y, y - GY)
	local _,vy,_ = Spring.GetUnitVelocity(unitID)
	--Spring.Echo("1st V", vy)
	while y - GY > BURN_HEIGHT do
		Sleep(30)
		_, y, _ = Spring.GetUnitPosition(unitID) -- update
		--[[Spring.Echo("next Y", y, y - GY)
		local vx,vy,vz = Spring.GetUnitVelocity(unitID)
		Spring.Echo("next V", vy)]]
	end
	--Spring.Echo("2nd Y", y, y - GY)
	local _,vy,_ = Spring.GetUnitVelocity(unitID) -- use actual velocity & position rather than desired
	--[[Spring.Echo("2nd V", vy)
	Spring.Echo("ROCKET SUICIDE DESCENT BURN NOW!")--]]
	Spring.MoveCtrl.SetGravity(unitID, FindA(BURN_HEIGHT - APPROACH_HEIGHT, vy, V_BURNEND))
	--Spring.Echo("2nd a", FindA(BURN_HEIGHT - APPROACH_HEIGHT, vy, V_BURNEND))
	
	-- only proceed if the beacon is still ours --and is secure
	if Spring.GetUnitTeam(beaconID) == Spring.GetUnitTeam(unitID) then 
		stage = 2
		StartThread(LandingGearDown) -- this sets main slowdown at end
		_, y, _ = Spring.GetUnitPosition(unitID)
		while y - GY > APPROACH_HEIGHT do
			Sleep(30)
			_, y, _ = Spring.GetUnitPosition(unitID) -- update
			--[[Spring.Echo("next Y", y, y - GY)
			local _,vy,_ = Spring.GetUnitVelocity(unitID)
			Spring.Echo("next V", vy)--]]
		end
		stage = 3
		--[[Spring.Echo("3rd Y", y, y - GY)
		local _,vy,_ = Spring.GetUnitVelocity(unitID)
		Spring.Echo("3rd V", vy)--]]
		Spring.MoveCtrl.SetGravity(unitID, -0.02 * GRAVITY)
		Spring.MoveCtrl.SetCollideStop(unitID, true)
		Spring.MoveCtrl.SetTrackGround(unitID, true)
		local DZID = GG.teamDropZones[teamID]
		env = Spring.UnitScript.GetScriptEnv(DZID)
		if env then env.ClearTheDeck(true) end
	else
		TakeOff(true)
	end
end