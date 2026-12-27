-- $Id: unit_jumpjets.lua 4056 2009-03-11 02:59:18Z quantum $
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

function gadget:GetInfo()
  return {
    name      = "Unit - Jumpjets",
    desc      = "Gives units the jump ability",
    author    = "quantum",
    date      = "May 14, 2008",
    license   = "GNU GPL, v2 or later",
    layer     = -2, --load before lusHelper
    enabled   = true  --  loaded by default?
  }
end

if (not gadgetHandler:IsSyncedCode()) then
  return false -- no unsynced code
end

Spring.SetGameRulesParam("jumpJets",1)

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
--
--  Proposed Command ID Ranges:
--
--    all negative:  Engine (build commands)
--       0 -   999:  Engine
--    1000 -  9999:  Group AI
--   10000 - 19999:  LuaUI
--   20000 - 29999:  LuaCob
--   30000 - 39999:  LuaRules
--

local CMD_JUMP = GG.CustomCommands.GetCmdID("CMD_JUMP")
local CMD_TURN = GG.CustomCommands.GetCmdID("CMD_TURN")
-- needed for checks
--local CMD_MORPH = 31210

local Spring      = Spring
local MoveCtrl    = Spring.MoveCtrl
local coroutine   = coroutine
local Sleep       = coroutine.yield
local pairs       = pairs
local assert      = assert
local ipairs      = ipairs

local pi2    = math.pi*2
local random = math.random

local CMD_STOP = CMD.STOP

local AreTeamsAllied 	= Spring.AreTeamsAllied
local spGetHeadingFromVector = Spring.GetHeadingFromVector
local spGetUnitBasePosition  = Spring.GetUnitBasePosition
local spInsertUnitCmdDesc  = Spring.InsertUnitCmdDesc
local spSetUnitRulesParam  = Spring.SetUnitRulesParam
local spSetUnitNoMinimap   = Spring.SetUnitNoMinimap
local spGetCommandQueue    = Spring.GetUnitCommands
local spGiveOrderToUnit    = Spring.GiveOrderToUnit
local spSetUnitNoSelect    = Spring.SetUnitNoSelect
local spSetUnitBlocking    = Spring.SetUnitBlocking
local spSetUnitMoveGoal    = Spring.SetUnitMoveGoal
local spGetGroundHeight    = Spring.GetGroundHeight
local spTestBuildOrder     = Spring.TestBuildOrder
local spGetGameSeconds     = Spring.GetGameSeconds
local spGetUnitHeading     = Spring.GetUnitHeading
local spSetUnitNoDraw      = Spring.SetUnitNoDraw
local spCallCOBScript      = Spring.CallCOBScript
local spSetUnitNoDraw      = Spring.SetUnitNoDraw
local spGetUnitDefID       = Spring.GetUnitDefID
local spGetUnitTeam        = Spring.GetUnitTeam
local spDestroyUnit        = Spring.DestroyUnit
local spCreateUnit         = Spring.CreateUnit
local spSetUnitLeaveTracks = Spring.SetUnitLeaveTracks

-- added for BTL
local spGetUnitRulesParam  = Spring.GetUnitRulesParam

local jumpers = {} -- jumpers[unitDefID] = {range = number, height = number, speed = number}  
GG.jumpers = jumpers
local BASE_RELOAD = 10
local BASE_RANGE = 600
local BASE_HEIGHT = BASE_RANGE / 3
local DFA_ID = WeaponDefNames["dfa"].id

local mcSetRotationVelocity = MoveCtrl.SetRotationVelocity
local mcSetPosition         = MoveCtrl.SetPosition
local mcSetRotation         = MoveCtrl.SetRotation
local mcDisable             = MoveCtrl.Disable
local mcEnable              = MoveCtrl.Enable

local emptyTable = {}

local coroutines  = {}
local lastJump    = {}
local landBoxSize = 60
local LANDING_PAUSE = 30 -- frames a mech stands still after touching down; each Parkour level takes
                         -- a third off (perk_defs.lua). MechGait.lua fits the landing animation to it
local jumps       = {}
local jumping     = {}
local goalSet	  = {}

-- Perk and Mods
local unitJumpDelays = {} -- unitID = delayTime
local unitLandingPauses = {} -- unitID = frames
local unitDFADamages = {} -- unitID = mult
local unitJumpInstant = {} -- unitID = true
local unitMechanicalJumps = {} -- unitID = true
GG.unitMechanicalJumps = unitMechanicalJumps
local unitReinforcedLegs = {} -- unitID = true
local unitImprovedJumpjets = {} -- unitID = true

-- Manual jumps (direct control, Space): the player burns the jets instead of flying a fixed arc.
-- Burning them without a break gives the same height, distance and flight time as a full
-- range CMD_JUMP. KICK, LIFT and GRAVITY are solved for that, in units of jump height and
-- full flight time, so change them together or the two jumps no longer match.
local MANUAL_KICK      = 1.2    -- upward speed on leaving the ground
local MANUAL_LIFT      = 1.970  -- upward acceleration while the jets burn
local MANUAL_GRAVITY   = 15.5   -- downward acceleration while they don't
local MANUAL_BURN      = 0.5    -- full tank, as a fraction of the flight time
local MANUAL_REFILL    = 0.6    -- fastest refill in the air (1 = as fast as burning); normally it's the
                                -- same slow recharge as on the ground
local MANUAL_REIGNITE  = 3      -- frames of fuel an empty tank needs before the jets relight
local MANUAL_CROUCH    = 6      -- longest crouch before leaving the ground (frames)
local MANUAL_BACK      = 0.6    -- backward speed, relative to forward
local MANUAL_TURN_EASE = 15     -- frames to build up to the full turn rate, and to stop turning
local MANUAL_RAMP      = 0.15   -- time to reach full air speed, as a fraction of the flight time
local MANUAL_DRIFT     = 0.99   -- air speed kept per frame while coasting
local MANUAL_STEP      = 12     -- ground this much higher than the feet is a wall (elmos)
local MANUAL_SLIDE     = 5      -- speed of sliding off ground the mech can't stand on (elmos/frame)
local manualJumps = {} -- unitID = {thrust = bool, strafe = -1..1, forward = -1..1}
local jumpRefills = {} -- unitID = token of the running RefillJumpBar; a new jump clears it
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

--local jumpDefNames  = VFS.Include("LuaRules/Configs/jump_defs.lua")

--[[local jumpDefs = {}
for name, data in pairs(jumpDefNames) do
  jumpDefs[UnitDefNames[name].id] = data
end]]
--GG.jumpDefs = jumpDefs

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

local function GetDist3(a, b)
  local x, y, z = (a[1] - b[1]), (a[2] - b[2]), (a[3] - b[3])
  return (x*x + y*y + z*z)^0.5
end


local function GetDist2Sqr(a, b)
  local x, z = (a[1] - b[1]), (a[3] - b[3])
  return (x*x + z*z)
end


local function Approach(unitID, cmdParams, range)
	spSetUnitMoveGoal(unitID, cmdParams[1],cmdParams[2],cmdParams[3], range)
end


local function StartScript(fn)
  local co = coroutine.create(fn)
  coroutines[#coroutines + 1] = co
end


local function ReloadQueue(unitID, queue, cmdTag)
  if (not queue) then
    return
  end

    local re = Spring.GetUnitStates(unitID)["repeat"]
	local storeParams
  --// remove finished command
	local start = 1
	if (queue[1])and(cmdTag == queue[1].tag) then
		start = 2 
		 if re then
			storeParams = queue[1].params
		end
	end

  spGiveOrderToUnit(unitID, CMD_STOP, emptyTable, emptyTable)
  for i=start,#queue do
    local cmd = queue[i]
    local cmdOpt = cmd.options
    local opts = {"shift"} -- appending
    if (cmdOpt.alt)   then opts[#opts+1] = "alt"   end
    if (cmdOpt.ctrl)  then opts[#opts+1] = "ctrl"  end
    if (cmdOpt.right) then opts[#opts+1] = "right" end
    spGiveOrderToUnit(unitID, cmd.id, cmd.params, opts)
  end
  
  if re and start == 2 then
	spGiveOrderToUnit(unitID, CMD_JUMP, {storeParams[1],Spring.GetGroundHeight(storeParams[1],storeParams[3]),storeParams[3]}, {"shift"} )
  end
  
end

-- Perk and Mod functions
local function SetUnitJumpDelay(unitID, delta)
	-- never below 0: Jump() would skip StartJump, so no jets, heat or launch animation
	unitJumpDelays[unitID] = math.max(0, unitJumpDelays[unitID] + delta)
end
GG.SetUnitJumpDelay = SetUnitJumpDelay

local function SetUnitLandingPause(unitID, mult) -- 1 = the full pause, 0 = none
	unitLandingPauses[unitID] = math.floor(LANDING_PAUSE * math.max(0, mult) + 0.5)
end
GG.SetUnitLandingPause = SetUnitLandingPause

local function SetUnitJumpInstant(unitID, tOrF)
	unitJumpInstant[unitID] = tOrF
end
GG.SetUnitJumpInstant = SetUnitJumpInstant

local function SetUnitReinforcedLegs(unitID, tOrF)
	unitReinforcedLegs[unitID] = tOrF
end
GG.SetUnitReinforcedLegs = SetUnitReinforcedLegs

local function SetUnitDFADamage(unitID, mult)
	unitDFADamages[unitID] = unitDFADamages[unitID] * mult
end
GG.SetUnitDFADamage = SetUnitDFADamage

local function SetUnitMechanicalJump(unitID, tOrF)
	local jumpDef = jumpers[Spring.GetUnitDefID(unitID)]
	local range   = spGetUnitRulesParam(unitID, "jumpRange") or jumpDef.range
	local reload  = spGetUnitRulesParam(unitID, "jumpReload") or BASE_RELOAD
	Spring.SetUnitRulesParam(unitID, "jumpRange", tOrF and range/2 or 2*range)
	Spring.SetUnitRulesParam(unitID, "jumpReload", tOrF and 0.1 or BASE_RELOAD)
	unitMechanicalJumps[unitID] = tOrF
end
GG.SetUnitMechanicalJump = SetUnitMechanicalJump

local function SetUnitImprovedJumpjets(unitID, tOrF)
	local jumpDef = jumpers[Spring.GetUnitDefID(unitID)]
	local range   = spGetUnitRulesParam(unitID, "jumpRange") or jumpDef.range
	Spring.SetUnitRulesParam(unitID, "jumpRange", tOrF and 1.5*range or range/1.5)
	Spring.SetUnitRulesParam(unitID, "jumpHeat", tOrF and 1 or 2)
	unitImprovedJumpjets[unitID] = tOrF
end
GG.SetUnitImprovedJumpjets = SetUnitImprovedJumpjets

-- fills the reload bar after a landing, from whatever is left in it; call from a coroutine
local function RefillJumpBar(unitID, reloadTime)
    local token = {}
    jumpRefills[unitID] = token
    local bar = spGetUnitRulesParam(unitID, "jump_reload_bar") or 0
    while bar < 100 do
      bar = math.min(100, bar + 100/reloadTime)
      spSetUnitRulesParam(unitID,"jump_reload_bar",bar)
      Sleep()
      if jumpRefills[unitID] ~= token then return end -- jumped again, or died
    end
end

-- Touchdown of either kind of jump; call from its coroutine. Plays the landing, starts the
-- recharge and holds the mech in place until it can walk. Returns false if it died meanwhile.
local function Land(unitID, env, reloadTime)
  -- fuel left over from a manual jump shortens the wait for the next CMD_JUMP, like the bar shows
  local fuelLeft = (spGetUnitRulesParam(unitID, "jump_reload_bar") or 0) / 100
  lastJump[unitID] = spGetGameSeconds() - fuelLeft * reloadTime / 30
  MoveCtrl.SetVelocity(unitID, 0, 0, 0)
  local pause = unitLandingPauses[unitID] or LANDING_PAUSE
  Spring.UnitScript.CallAsUnit(unitID, env.StopJump, pause)
  spSetUnitLeaveTracks(unitID, true)
  StartScript(function() RefillJumpBar(unitID, reloadTime) end)
  for i=1, pause do
    Sleep()
    if not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID) then return false end
  end
  jumping[unitID] = false
  mcDisable(unitID) -- need to disable ScriptMoveType before calling LandingDone,
  -- so that SetGroundMoveTypeData is called once regular movetype is restored
  if env.LandingDone then Spring.UnitScript.CallAsUnit(unitID, env.LandingDone) end
  return true
end

local function Jump(unitID, goal, cmdTag)
  goal[2]             = spGetGroundHeight(goal[1],goal[3])
  local start         = {spGetUnitBasePosition(unitID)}

  local fakeUnitID
  local unitDefID     = spGetUnitDefID(unitID)
  local jumpDef       = jumpers[unitDefID]
  local speed         = Spring.GetUnitRulesParam(unitID, "jumpSpeed") or 10
  local delay    	  = unitJumpDelays[unitID] --how long unit stays crouched after anim_PreJump
  local height        = jumpDef.height
  local reloadTime    = (Spring.GetUnitRulesParam(unitID, "jumpReload") or (BASE_RELOAD))*30
  local jumpHeat      = Spring.GetUnitRulesParam(unitID, "jumpHeat") or 2
  local teamID        = spGetUnitTeam(unitID)
  
  local rotateMidAir  = unitJumpInstant[unitID] --jumpDef.rotateMidAir Should be true for Perk to remove need to turn and face direction
  local cob 	 	  = false --jumpDef.cobscript
  local env

  local vector        = {goal[1] - start[1],
                         goal[2] - start[2],
                         goal[3] - start[3]}
  
  -- vertex of the parabola
  local vertex        = {start[1] + vector[1]*0.5,
                         start[2] + vector[2]*0.5 + (1-(2*0.5-1)^2)*height,
                         start[3] + vector[3]*0.5}
  
  local lineDist      = GetDist3(start, goal)
  if lineDist == 0 then lineDist = 0.00001 end
  local flightDist    = GetDist3(start, vertex) + GetDist3(vertex, goal)
  
  local speed         = speed * lineDist/flightDist
  local step          = speed/lineDist
  
  -- check if there is no wall in between
  local x,z = start[1],start[3]
  for i=0, 1, step do
    x = x + vector[1]*step
    z = z + vector[3]*step
    if ( (spGetGroundHeight(x,z) - 30) > (start[2] + vector[2]*i + (1-(2*i-1)^2)*height)) then
      return false -- FIXME: should try to use SetMoveGoal instead of jumping!
    end
  end

  -- pick shortest turn direction
  local rotUnit       = 2^16 / (pi2)
  local startHeading  = spGetUnitHeading(unitID) + 2^15
  local goalHeading   = spGetHeadingFromVector(vector[1], vector[3]) + 2^15
  if (goalHeading  >= startHeading + 2^15) then
    startHeading = startHeading + 2^16
  elseif (goalHeading  < startHeading - 2^15)  then
    goalHeading  = goalHeading  + 2^16
  end
  local turn = goalHeading - startHeading
  
  jumping[unitID] = true

  mcEnable(unitID)
  spSetUnitLeaveTracks(unitID, false)

  if not cob then
    env = Spring.UnitScript.GetScriptEnv(unitID)
  end
  
  if (delay == 0) then

	if cob then
		spCallCOBScript( unitID, "StartJump", 0)
      else
	    Spring.UnitScript.CallAsUnit(unitID, env.ChangeHeat, jumpHeat)
	    Spring.UnitScript.CallAsUnit(unitID,env.StartJump)
	  end
	if rotateMidAir then
	  mcSetRotation(unitID, 0, (startHeading - 2^15)/rotUnit, 0) -- keep current heading
      mcSetRotationVelocity(unitID, 0, turn/rotUnit*step, 0)
	end
  else
	if cob then
		spCallCOBScript( unitID, "PreJump", 0)
      else
		Spring.UnitScript.CallAsUnit(unitID,env.PreJump,delay,turn,lineDist)
	  end
  end
  jumpRefills[unitID] = nil
  spSetUnitRulesParam(unitID,"jump_reload_bar",0)
---------------------------------------------------------------
  local function JumpLoop()
  
    if delay > 0 then
      for i=delay, 1, -1 do
	    Sleep()
	  end
	  
	  if cob then
		spCallCOBScript( unitID, "StartJump", 0)
      else
		Spring.UnitScript.CallAsUnit(unitID,env.StartJump)
		Spring.UnitScript.CallAsUnit(unitID, env.ChangeHeat, jumpHeat)
	  end

	  if rotateMidAir then
	    mcSetRotation(unitID, 0, (startHeading - 2^15)/rotUnit, 0) -- keep current heading
        mcSetRotationVelocity(unitID, 0, turn/rotUnit*step, 0)
	  end
	end
  
    local halfJump
    for i=0, 1, step do
      if ((not spGetUnitTeam(unitID)) and fakeUnitID) then
        spDestroyUnit(fakeUnitID, false, true)
        return -- unit died
      end
      local x = start[1] + vector[1]*i
      local y = start[2] + vector[2]*i + (1-(2*i-1)^2)*height -- parabola
      local z = start[3] + vector[3]*i
      mcSetPosition(unitID, x, y, z)
	  
	  if cob then
		spCallCOBScript(unitID, "Jumping", 1, i * 100)
	  else
		Spring.UnitScript.CallAsUnit(unitID,env.Jumping)
	  end
	  
	  if (fakeUnitID) then mcSetPosition(fakeUnitID, x, y, z) end
      if (not halfJump and i > 0.5) then
		  if cob then
			spCallCOBScript( unitID, "HalfJump", 0)
		  else
		    Spring.UnitScript.CallAsUnit(unitID,env.HalfJump)
		  end
        halfJump = true
      end
      Sleep()
    end

    if (fakeUnitID) then spDestroyUnit(fakeUnitID, false, true) end
    if not Land(unitID, env, reloadTime) then return end
		--mcSetPosition(unitID, start[1] + vector[1],start[2] + vector[2]-6,start[3] + vector[3])
    local oldQueue = spGetCommandQueue(unitID, -1)
	
    ReloadQueue(unitID, oldQueue, cmdTag)
  end
---------------------------------------------------------------
  
  StartScript(JumpLoop)
  return true
end


--------------------------------------------------------------------------------
-- Manual jump
--------------------------------------------------------------------------------

-- Terrain the mech can walk on, with no building or feature in the way.
local function CanStandAt(unitID, unitDefID, x, z)
	if not Spring.TestMoveOrder(unitDefID, x, spGetGroundHeight(x, z), z, 0, 0, 0, true, false, true) then
		return false
	end
	local kind, id = Spring.GetGroundBlocked(x, z)
	if kind == "feature" then return false end
	if kind == "unit" and id ~= unitID then
		return (UnitDefs[spGetUnitDefID(id)].speed or 0) > 0 -- mobile units move out of the way
	end
	return true
end

local function FindStandingSpot(unitID, unitDefID, x, z)
	for r = 16, 320, 16 do
		for a = 0, 15 do
			local sx = x + r * math.cos(a * math.pi / 8)
			local sz = z + r * math.sin(a * math.pi / 8)
			if sx > 32 and sz > 32 and sx < Game.mapSizeX - 32 and sz < Game.mapSizeZ - 32
				and CanStandAt(unitID, unitDefID, sx, sz) then
				return sx, sz
			end
		end
	end
end

-- Full flight time of a manual jump and the frames of burning a full tank gives. The flight
-- time is that of a full range CMD_JUMP over flat ground, see Jump().
local function GetManualFlight(unitID, jumpDef)
	local range  = spGetUnitRulesParam(unitID, "jumpRange") or jumpDef.range
	local speed  = spGetUnitRulesParam(unitID, "jumpSpeed") or jumpDef.speed
	local flight = 2 * ((range / 2)^2 + jumpDef.height^2)^0.5 / speed
	return flight, MANUAL_BURN * flight
end

-- Unlike CMD_JUMP this doesn't wait for a full bar: the bar is the fuel the jump starts with.
-- Returns true, or false and a message for the player when waiting won't help.
local function CanManualJump(unitID)
	local jumpDef = jumpers[spGetUnitDefID(unitID)]
	if not jumpDef or jumping[unitID] or Spring.GetUnitTransporter(unitID) then return false end
	if (spGetUnitRulesParam(unitID, "heat") or 0) >= 50 then
		return false, "Can't jump - too hot!"
	end
	if unitMechanicalJumps[unitID] and (spGetUnitRulesParam(unitID, "lostlegs") or 0) > 0 then
		return false, "Can't jump - leg disabled!"
	end
	local _, tank = GetManualFlight(unitID, jumpDef)
	return tank * (spGetUnitRulesParam(unitID, "jump_reload_bar") or 100) / 100 >= MANUAL_REIGNITE
end
GG.CanManualJump = CanManualJump

-- thrust: jets on; strafe/forward: -1..1 like the ground controls, so strafe turns the chassis.
-- Only Mechs with Directional Thrusters can turn or change direction in the air.
local function SetManualJumpInput(unitID, thrust, strafe, forward)
	local state = manualJumps[unitID]
	if state then
		state.thrust, state.strafe, state.forward = thrust, strafe, forward
	end
end
GG.SetManualJumpInput = SetManualJumpInput

local function StartManualJump(unitID, strafe, forward)
	if GG.turning[unitID] or MoveCtrl.IsEnabled(unitID) or not CanManualJump(unitID) then
		return false
	end
	local unitDefID  = spGetUnitDefID(unitID)
	local jumpDef    = jumpers[unitDefID]
	local env        = Spring.UnitScript.GetScriptEnv(unitID)
	local CallAsUnit = Spring.UnitScript.CallAsUnit
	local range      = spGetUnitRulesParam(unitID, "jumpRange") or jumpDef.range
	local height     = jumpDef.height
	local reloadTime = (spGetUnitRulesParam(unitID, "jumpReload") or BASE_RELOAD) * 30
	local jumpHeat   = spGetUnitRulesParam(unitID, "jumpHeat") or 2

	local flight, tank = GetManualFlight(unitID, jumpDef)
	local kick    = MANUAL_KICK * height / flight
	local lift    = MANUAL_LIFT * height / flight^2
	local gravity = MANUAL_GRAVITY * height / flight^2
	local topSpeed = range / (flight * (1 - MANUAL_RAMP / 2))
	local accel    = topSpeed / (flight * MANUAL_RAMP)

	local x, y, z    = spGetUnitBasePosition(unitID)
	local vx, _, vz  = Spring.GetUnitVelocity(unitID) -- a running mech keeps its speed
	local vy         = 0
	local startX, startY, startZ = x, y, z
	local heading    = spGetUnitHeading(unitID) -- 2^16 to a full circle
	local fwdX, fwdZ = math.sin(heading * pi2 / 2^16), math.cos(heading * pi2 / 2^16)
	local turnRate   = GG.GetUnitTurnRate and GG.GetUnitTurnRate(unitID) or UnitDefs[unitDefID].turnRate

	local state = {thrust = true, strafe = strafe or 0, forward = forward or 0}
	manualJumps[unitID] = state
	jumping[unitID] = true
	mcEnable(unitID)
	MoveCtrl.SetVelocity(unitID, 0, 0, 0)
	spSetUnitLeaveTracks(unitID, false)
	jumpRefills[unitID] = nil
	local fuel = tank * (spGetUnitRulesParam(unitID, "jump_reload_bar") or 100) / 100

	local function Alive()
		return manualJumps[unitID] == state and Spring.ValidUnitID(unitID) and not Spring.GetUnitIsDead(unitID)
	end

	-- one frame of sideways movement: stops at walls and the map edge
	local function MoveFlat()
		local nx = math.max(32, math.min(Game.mapSizeX - 32, x + vx))
		local nz = math.max(32, math.min(Game.mapSizeZ - 32, z + vz))
		if spGetGroundHeight(nx, z) > y + MANUAL_STEP then nx = x end
		if spGetGroundHeight(nx, nz) > y + MANUAL_STEP then nz = z end
		vx, vz = nx - x, nz - z
		x, z = nx, nz
	end

	local function Place(speedY)
		mcSetPosition(unitID, x, y, z)
		MoveCtrl.SetVelocity(unitID, vx, speedY, vz) -- lets the engine draw it smoothly between frames
	end

	StartScript(function()
		-- short crouch, still sliding along at the old speed
		local delay = math.min(unitJumpDelays[unitID], MANUAL_CROUCH)
		if delay > 0 then
			CallAsUnit(unitID, env.PreJump, delay, 0, range)
			for i = 1, delay do
				MoveFlat()
				y = spGetGroundHeight(x, z)
				Place(0)
				Sleep()
				if not Alive() then return end
			end
		end
		CallAsUnit(unitID, env.StartJump)
		CallAsUnit(unitID, env.ChangeHeat, jumpHeat)

		vy = kick
		local burning, falling = true, false
		local turn = 0 -- heading units per frame
		local launchForward = state.forward -- without Directional Thrusters the jump keeps to this
		while true do
			-- jets: an empty tank only refills once Space is released
			local wantBurn = state.thrust and fuel >= 1 and (burning or fuel >= MANUAL_REIGNITE)
				and y < math.max(startY, spGetGroundHeight(x, z)) + height
			if wantBurn then
				fuel = fuel - 1
				vy = vy + lift
				CallAsUnit(unitID, env.Jumping)
			else
				vy = vy - gravity
				if not state.thrust then
					fuel = math.min(tank, fuel + math.min(MANUAL_REFILL, tank / reloadTime))
				end
			end
			spSetUnitRulesParam(unitID, "jump_reload_bar", 100 * math.max(0, fuel) / tank)
			if wantBurn ~= burning then
				burning = wantBurn
				CallAsUnit(unitID, env.JumpJets, burning)
			end
			if vy < 0 and not falling then
				falling = true
				CallAsUnit(unitID, env.HalfJump)
			end

			-- A/D turn the mech, W/S push it along its heading. Without Directional Thrusters
			-- the jets only push the way the mech took off, and it coasts once they are off.
			local steerable = unitJumpInstant[unitID]
			local forward = steerable and state.forward or burning and launchForward or 0
			if steerable and (state.strafe ~= 0 or turn ~= 0) then
				local wanted = state.strafe > 0 and -turnRate or state.strafe < 0 and turnRate or 0
				local ease = turnRate / MANUAL_TURN_EASE
				turn = turn + math.max(-ease, math.min(ease, wanted - turn))
				heading = (heading + turn + 2^15) % 2^16 - 2^15
				fwdX, fwdZ = math.sin(heading * pi2 / 2^16), math.cos(heading * pi2 / 2^16)
				MoveCtrl.SetHeading(unitID, heading)
			end

			-- Past the maximum jump range nothing can carry the mech any farther out, but it
			-- keeps its speed and coasts down.
			local outX, outZ = x - startX, z - startZ
			local tooFar = outX*outX + outZ*outZ > range*range and forward * (fwdX*outX + fwdZ*outZ) > 0
			if forward ~= 0 and not tooFar then
				local ahead = forward * topSpeed * (forward < 0 and MANUAL_BACK or 1)
				local ax = fwdX * ahead - vx
				local az = fwdZ * ahead - vz
				local change = (ax*ax + az*az)^0.5
				local scale = change > accel and accel / change or 1
				vx, vz = vx + ax * scale, vz + az * scale
			elseif steerable or tooFar then
				vx, vz = vx * MANUAL_DRIFT, vz * MANUAL_DRIFT
			end

			MoveFlat()
			y = y + vy
			local ground = spGetGroundHeight(x, z)
			if y <= ground then
				y = ground
				if vy <= 0 then break end -- touchdown
			end
			Place(vy)
			Sleep()
			if not Alive() then return end
		end

		if burning then CallAsUnit(unitID, env.JumpJets, false) end

		-- came down on a cliff side or a building: slide to the nearest place to stand
		if not CanStandAt(unitID, unitDefID, x, z) then
			local spotX, spotZ = FindStandingSpot(unitID, unitDefID, x, z)
			while spotX do
				local dx, dz = spotX - x, spotZ - z
				local dist = (dx*dx + dz*dz)^0.5
				if dist < 1 then break end
				local move = math.min(1, MANUAL_SLIDE / dist)
				vx, vz = dx * move, dz * move
				x, z = x + vx, z + vz
				y = spGetGroundHeight(x, z)
				Place(0)
				Sleep()
				if not Alive() then return end
			end
		end

		manualJumps[unitID] = nil
		mcSetPosition(unitID, x, y, z)
		Land(unitID, env, reloadTime)
	end)
	return true
end
GG.StartManualJump = StartManualJump


-- a bit convoluted for this but might be           
-- useful for lua unit scripts
local function UpdateCoroutines()
  local newCoroutines = {} 
  for i=1, #coroutines do 
    local co = coroutines[i] 
    if (coroutine.status(co) ~= "dead") then 
      newCoroutines[#newCoroutines + 1] = co 
    end 
  end 
  coroutines = newCoroutines 
  for i=1, #coroutines do 
    assert(coroutine.resume(coroutines[i]))
  end
end

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

function gadget:UnitPreDamaged(unitID, unitDefID, unitTeam, damage, paralyzer, weaponID, projectileID, attackerID, attackerDefID, attackerTeam)
	-- Don't allow any damage to beacons or dropzones
	if GG.InvincibleUnit(unitDefID) then return 0 end
	-- DFA
	if weaponID == DFA_ID then
		--Spring.Echo("We got DFA", damage)
		if attackerID == unitID or AreTeamsAllied(attackerTeam, unitTeam) then return 0 end -- don't deal self damage via the engine
		local attackerDef = UnitDefs[attackerDefID]
		local applied = damage * attackerDef.health * 0.2 * unitDFADamages[attackerID] -- 20% of max HP
		local self = applied / (unitReinforcedLegs[attackerID] and 4 or 2)
		--Spring.Echo("We got DFA applied", damage, applied, self)
		local env = Spring.UnitScript.GetScriptEnv(attackerID)
		Spring.UnitScript.CallAsUnit(attackerID, env.script.HitByWeapon, 0, 0, DFA_ID, self, "llowerleg")
		Spring.UnitScript.CallAsUnit(attackerID, env.script.HitByWeapon, 0, 0, DFA_ID, self, "rlowerleg")
		return applied
	else
		return damage, 1
	end
end
		
		
function gadget:Initialize()
  Spring.AssignMouseCursor("Jump", "cursorjump", true, false)
  Spring.SetCustomCommandDrawData(CMD_JUMP, "Jump", {0, 1, 0, 1})
  --Spring.SendCommands({"bind j jump"})
  --gadgetHandler:RegisterCMDID(CMD_JUMP) -- auto-registered by GetCmdID()
  for _, unitID in pairs(Spring.GetAllUnits()) do
    gadget:UnitCreated(unitID, Spring.GetUnitDefID(unitID))
  end
  for unitDefID, unitDef in pairs(UnitDefs) do
	local jumpjets = unitDef.customParams.jumpjets
    if jumpjets then
		jumpers[unitDefID] = {range = 150 * jumpjets, height = 33 * jumpjets, speed = 6, reload = BASE_RELOAD}
	end
  end
  GG.jumpDefs = jumpers
end


function gadget:UnitCreated(unitID, unitDefID, unitTeam)
  if (not jumpers[unitDefID]) then
    return
  end 
  local t = spGetGameSeconds()
  lastJump[unitID] = t - BASE_RELOAD
  unitJumpInstant[unitID] = false
  unitJumpDelays[unitID] = 20
  unitLandingPauses[unitID] = LANDING_PAUSE
  unitDFADamages[unitID] = 1

  spSetUnitRulesParam(unitID,"jump_reload_bar",100)
  spSetUnitRulesParam(unitID,"jumpReload", BASE_RELOAD)
  spSetUnitRulesParam(unitID,"jumpSpeed", jumpers[unitDefID].speed)
  spSetUnitRulesParam(unitID,"jumpRange", jumpers[unitDefID].range)
end


function gadget:UnitDestroyed(unitID, unitDefID)
  lastJump[unitID]  = nil
  unitJumpInstant[unitID] = nil
  unitJumpDelays[unitID] = nil
  unitLandingPauses[unitID] = nil
  unitDFADamages[unitID] = nil 
  unitMechanicalJumps[unitID] = nil
  unitReinforcedLegs[unitID] = nil
  unitImprovedJumpjets[unitID] = nil
  manualJumps[unitID] = nil
  jumpRefills[unitID] = nil
  jumping[unitID] = nil
end


function gadget:AllowCommand(unitID, unitDefID, teamID, cmdID, cmdParams, cmdOptions)
  -- don't allow jumping if at/above critical heat
  if (cmdID == CMD_JUMP) then
    if (spGetUnitRulesParam(unitID, "heat") or 0) >= 50 then 
		Spring.SendMessageToTeam(teamID, "Can't jump - too hot!")
		return false 
	end -- can't jump if too hot
	if (unitMechanicalJumps[unitID] and spGetUnitRulesParam(unitID, "lostlegs") or 0) > 0 then 
		Spring.SendMessageToTeam(teamID, "Can't jump - leg disabled!")
		return false 
	end -- can't jump if a leg is disabled if we are using mechanical jump system mod
	
    local test = spTestBuildOrder(unitDefID, cmdParams[1], cmdParams[2], cmdParams[3], 1)
	if test < 1 then 
		Spring.SendMessageToTeam(teamID, "Can't jump - Invalid target destination!", test)
	end
    return test > 0
  else -- any other command
    if not cmdOptions.shift then goalSet[unitID] = false end
    return true
  end
end

--[[local function PrintCommands(unitID)
  for pos, command in pairs(Spring.GetUnitCommands(unitID)) do
     Spring.Echo("Command: " .. pos .. " is ID " .. command.id)
   end
end]]


local function TurnOrder(unitID, x, y, z)
	if (not Spring.ValidUnitID(unitID)) or Spring.GetUnitIsDead(unitID) then return false end -- unit died
   --[[Spring.GiveOrderArrayToUnitArray(
     { unitID },
	 {
	   { CMD_JUMP, {x, y, z}, {"alt", "shift"} },
	   { CMD_TURN, {x, y, z}, {"alt", "shift"} },
	 }
   )]]
   --[[Spring.Echo("TurnOrder before inserting")
   PrintCommands(unitID)
   
   Spring.Echo("Now insert TURN")]]
   Spring.GiveOrderToUnit(unitID, CMD.INSERT, {0, CMD_TURN, CMD.OPT_ALT, x, y, z}, {"alt"})
   
   --Spring.Echo("Now insert JUMP")
   Spring.GiveOrderToUnit(unitID, CMD.INSERT, {1, CMD_JUMP, CMD.OPT_SHIFT, x, y, z}, {"alt"}) --options.ALT     -> treat param0 as a position instead of a tag 
   --[[PrintCommands(unitID)
   
   Spring.Echo("CMD_TURN: " .. CMD_TURN .. " CMD_JUMP: " .. CMD_JUMP)
   PrintCommands(unitID)]]
end


function gadget:CommandFallback(unitID, unitDefID, teamID, cmdID, cmdParams, cmdOptions)
	if (not jumpers[unitDefID]) then
		return false
	end
	if (cmdID ~= CMD_JUMP) then      -- you remove the
		goalSet[unitID] = false
		return false  -- command was not used                     -- order
	end
	if (jumping[unitID]) then
		return true, false -- command was used but don't remove it
	end
	if GG.turning[unitID] then
		return true, false
	end
	if not Spring.ValidUnitID(unitID) or Spring.GetUnitIsDead(unitID) then return false, true end

	local x, y, z = spGetUnitBasePosition(unitID)
	local distSqr = GetDist2Sqr({x, y, z}, cmdParams)
	local jumpDef = jumpers[unitDefID]
	local range   = spGetUnitRulesParam(unitID, "jumpRange") or jumpDef.range
	local reload  = spGetUnitRulesParam(unitID, "jumpReload") or BASE_RELOAD
	local barFull = math.ceil(tonumber(spGetUnitRulesParam(unitID, "jump_reload_bar") or 100)) >= 100
	local t       = spGetGameSeconds()
  
	if (distSqr < (range*range)) then -- we are within jumping range
		-- Extra FLOZi code
		local dx, dz = cmdParams[1] - x, cmdParams[3] - z
		local MINIMUM_TURN = 10 * 182 -- How off-angle can mech be to still initiate a jump, Change to 360 for PERKIFY
		local newHeading = math.deg(math.atan2(dx, dz)) * 182 -- COB_ANGULAR	
		local currHeading = Spring.GetUnitCOBValue(unitID, COB.HEADING)
		local deltaHeading = newHeading - currHeading
		if math.abs(deltaHeading) < MINIMUM_TURN or unitJumpInstant[unitID] then
			-- don't have to turn, continue as normal
			local cmdTag = spGetCommandQueue(unitID,1)[1].tag
			-- reload perk can change reload before bar is full so check both
			if ((t - lastJump[unitID]) >= reload) and barFull then
				local coords = table.concat(cmdParams)
				if (not jumps[coords]) then
					if (not Jump(unitID, cmdParams, cmdTag)) then
						return true, true -- command was used, remove it 
					end
					jumps[coords] = 1
					return true, false -- command was used, remove it 
				else
					local r = landBoxSize*jumps[coords]^0.5/2
					local randpos = {
						cmdParams[1] + random(-r, r),
						cmdParams[2],
						cmdParams[3] + random(-r, r)}
					if (not Jump(unitID, randpos, cmdTag)) then
						return true, true -- command was used, remove it 
					end
					jumps[coords] = jumps[coords] + 1
					return true, false -- command was used, remove it 
				end
			end
		else -- need to turn
			if not GG.turning[unitID] then
				--Spring.Echo("not GG.turning")
				GG.Delay.DelayCall(TurnOrder, {unitID, cmdParams[1], cmdParams[2], cmdParams[3]}, 1)
			end
			return true, true
		end
	else -- out of range
		if not goalSet[unitID] then
			Approach(unitID, cmdParams, range)
			goalSet[unitID] = true
		end
	end
	return true, false -- command was used but don't remove it
end


function gadget:GameFrame(n)
  UpdateCoroutines()
end
