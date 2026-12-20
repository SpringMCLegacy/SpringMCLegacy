function gadget:GetInfo()
  return {
    name      = "Emit FX",
    desc      = "Unit and script effects (GG.EmitLupsSfx etc.): GL4 jets, distortion, ribbons, ECM bubbles, CEG particles, sounds",
    author    = "FLOZi (C. Lawrence)",
    date      = "Feb. 2014",
    license   = "GNU GPL, v2 or later",
    layer     = 0,
    enabled   = true
  }
end


if (gadgetHandler:IsSyncedCode()) then

local unsyncedBuffer = {}
local bufferSize = 0

-- SYNCED

local function BlendJet(time, unitID, piecenum, ID, minWidth, minLength)
	minWidth = minWidth or 20
	minLength = minLength or 60
	for t = 0, (time/3) do
		local i = 1 - t / (time/3)
		if (i == 0) then
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", piecenum, {id = ID, repeatEffect = true, delay = t*3, width = minWidth, length = minLength})
		elseif (i > 0.33) then
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", piecenum, {id = ID, life = 3, delay = t*3, width = minWidth + i * 60, length = minLength + i * 190})
		else
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", piecenum, {id = ID, life = 1, delay = t*3,   width = minWidth + i * 60, length = minLength + i * 190})
			GG.EmitLupsSfx(unitID, "dropship_vertical_exhaust", piecenum, {id = ID, life = 2, delay = t*3+1, width = minWidth + i * 40, length = minLength + i * 90})
		end
	end
end
GG.BlendJet = BlendJet

	
local function ECMBubble(unitID, piecenum, radius)
	--Spring.Echo("Add ECM bubble radius", radius, "to unit", unitID)
	GG.EmitLupsSfx(unitID, "ecmbubble", piecenum, {size = radius or 500})
	GG.EmitLupsSfx(unitID, "ecmjitter", piecenum, {size = (radius or 500) + 6})
end
GG.ECMBubble = ECMBubble

--------------------------------------------------------------------------------
-- LUPS SimpleParticles2 effects (dropship hull heat, plume) are CEGs now:
-- effects/fx_particles.lua defines "fx_<effect name>", spawned here once per
-- LUPS repeat period (life + lifeSpread + delaySpread) at the piece.
--------------------------------------------------------------------------------

local syncedEffects = include("LuaRules/Configs/fx_emit_fxs.lua")
local cegJobs = {} -- list of {unitID, pieceNum, ceg, pos, dir, worldpos, nextFrame, period, left, id}
local spGetUnitPiecePosDir = Spring.GetUnitPiecePosDir
local spGetUnitVectors     = Spring.GetUnitVectors
local spValidUnitID        = Spring.ValidUnitID
local spSpawnCEG           = Spring.SpawnCEG

local function AddCEGJob(unitID, effect, pieceNum, options)
	local o = effect.options
	options = options or {}
	local function Opt(k) if options[k] ~= nil then return options[k] end return o[k] end
	local period = (Opt("life") or 0) + (Opt("lifeSpread") or 0) + (Opt("delaySpread") or 0)
	local rep = Opt("repeatEffect")
	local count = (rep == true) and math.huge or ((type(rep) == "number" and rep > 1) and rep or 1)
	cegJobs[#cegJobs + 1] = {
		unitID = unitID, pieceNum = pieceNum, ceg = "fx_" .. effect.name,
		pos = Opt("pos") or {0, 0, 0}, dir = Opt("emitVector") or {0, 1, 0},
		worldpos = Opt("worldpos"),
		nextFrame = Spring.GetGameFrame() + (Opt("delay") or 0),
		period = math.max(period, 1), left = count, id = Opt("id"),
	}
end

-- piece-space offset or direction -> world, using the unit's axes
local function ToWorld(unitID, v)
	local front, up, right = spGetUnitVectors(unitID)
	return v[1] * right[1] + v[2] * up[1] + v[3] * front[1],
	       v[1] * right[2] + v[2] * up[2] + v[3] * front[2],
	       v[1] * right[3] + v[2] * up[3] + v[3] * front[3]
end

local function RunCEGJobs(frame)
	local i = 1
	while i <= #cegJobs do
		local job = cegJobs[i]
		local alive = spValidUnitID(job.unitID)
		if alive and frame >= job.nextFrame then
			local x, y, z = spGetUnitPiecePosDir(job.unitID, job.pieceNum)
			if x then
				local ox, oy, oz, dx, dy, dz
				if job.worldpos then
					ox, oy, oz = job.pos[1], job.pos[2], job.pos[3]
					dx, dy, dz = job.dir[1], job.dir[2], job.dir[3]
				else
					ox, oy, oz = ToWorld(job.unitID, job.pos)
					dx, dy, dz = ToWorld(job.unitID, job.dir)
				end
				spSpawnCEG(job.ceg, x + ox, y + oy, z + oz, dx, dy, dz)
			end
			job.left = job.left - 1
			job.nextFrame = job.nextFrame + job.period
		end
		if not alive or job.left <= 0 then
			cegJobs[i] = cegJobs[#cegJobs]
			cegJobs[#cegJobs] = nil
		else
			i = i + 1
		end
	end
end

local function RemoveCEGJobs(unitID, id)
	for i = #cegJobs, 1, -1 do
		local job = cegJobs[i]
		if job.unitID == unitID and job.id == id then
			cegJobs[i] = cegJobs[#cegJobs]
			cegJobs[#cegJobs] = nil
		end
	end
end

local function EmitLupsSfx(unitID, effectName, pieceNum, options)
	local effect = syncedEffects[effectName]
	if effect and effect.class == "SimpleParticles2" then
		effect.name = effectName
		AddCEGJob(unitID, effect, pieceNum, options)
		return
	end
	bufferSize = bufferSize + 1
	unsyncedBuffer[bufferSize] = {"fx_emitsfx", unitID, effectName, pieceNum, options}
end
GG.EmitLupsSfx = EmitLupsSfx


local function RemoveLupsSfx(unitID, fxNameID)
	RemoveCEGJobs(unitID, fxNameID)
	bufferSize = bufferSize + 1
	unsyncedBuffer[bufferSize] = {"fx_removesfx", unitID, fxNameID}
end
GG.RemoveLupsSfx = RemoveLupsSfx


local function EmitLupsSfxArray(unitID, effects)
	for i=1,#effects do
		local fx = effects[i]
		local fxPieces = fx[1]
		local fxName = fx[2]
		local fxOpts = fx[3]
		    if type(fxPieces) == "table" then
			for n=1,#fxPieces do
				EmitLupsSfx(unitID, fxName, fxPieces[n], fxOpts)
			end
		elseif type(fxPieces) == "number" then
			EmitLupsSfx(unitID, fxName, fxPieces, fxOpts)
		elseif fxPieces == "remove" then
			RemoveLupsSfx(unitID, fxName)
		end
	end
end
GG.EmitLupsSfxArray = EmitLupsSfxArray


function gadget:GameFrame(n)
	if cegJobs[1] then RunCEGJobs(n) end
	_G.unsyncedBuffer = unsyncedBuffer
	SendToUnsynced("fx_updatefx")
	_G.unsyncedBuffer = nil
	bufferSize = 0
	unsyncedBuffer = {}
end

else

-- UNSYNCED

-- Everything that used to be LUPS draws through the GL4 renderers in LuaRules/Includes/:
--   fx_jets_gl4.lua       AirJet (dropship thrusters, aero exhausts) + their heat shimmer
--   fx_distortion_gl4.lua JitterParticles2 (heat haze, ground wash, vents, overheat), explosion
--                         shockwaves (fx_shockwaves.lua), flamer heat (fx_projectiles.lua); GG.FXDistortion
--   fx_ribbons_gl4.lua    Ribbon (contrails, fin trails, missile / PPC / AMS trails); GG.FXRibbons
--   fx_shields_gl4.lua    ShieldSphere + its ShieldJitter warp (ECM bubbles)
-- SimpleParticles2 are CEGs (synced part above), Sound plays here. The script API keeps its
-- old names (GG.EmitLupsSfx, GG.RemoveLupsSfx, GG.EmitLupsSfxArray, GG.BlendJet).

local effects = include("LuaRules/Configs/fx_emit_fxs.lua")
local unitFXDefs = include("LuaRules/Configs/fx_unit_fxs.lua")
local Jets = VFS.Include("LuaRules/Includes/fx_jets_gl4.lua")
local jetsReady = false
local Distortion = VFS.Include("LuaRules/Includes/fx_distortion_gl4.lua")
local distReady = false
local Ribbons = VFS.Include("LuaRules/Includes/fx_ribbons_gl4.lua")
local ribbonsReady = false
local Shields = VFS.Include("LuaRules/Includes/fx_shields_gl4.lua")
local shieldsReady = false

local namedJets = {} -- unitID -> fx id -> GL4 jet keys
local namedDist = {} -- unitID -> fx id -> GL4 distortion handles

-- unitDefID -> list of {fx = , piece = } from fx_unit_fxs.lua
local unitDefFXs = {}
for name, list in pairs(unitFXDefs) do
	local ud = UnitDefNames[name]
	if ud then unitDefFXs[ud.id] = list end
end

local spGetUnitIsActive    = Spring.GetUnitIsActive
local spGetUnitRulesParam  = Spring.GetUnitRulesParam
local spGetUnitPieceMap    = Spring.GetUnitPieceMap
local spValidUnitID        = Spring.ValidUnitID

local function foo(st, i, n, ...)
	if i == 0 then return ... end
	return foo(st,i-1,n, st[i], ...)
end

local function sunpack(st)
	if #st > 0 then return unpack(st) end
	local n = 1; while st[n] do n=n+1 end; n=n-1
	return foo(st, n, n)
end
GG.sunpack = sunpack

local function scopytable(_in, _out)
	for k,v in pairs(_in) do
		if type(v)=="table" then
			local t = {}
			_out[k] = t
			scopytable(v, t)
		else
			_out[k] = v
		end
	end
end
GG.scopytable = scopytable

local function Remember(store, unitID, id, handle)
	local tu = store[unitID]
	if not tu then tu = {}; store[unitID] = tu; end
	local t = tu[id]
	if not t then t = {}; tu[id] = t; end
	t[#t+1] = handle
end

-- LUPS Sound: plays at the unit if the local player can see it; each file is held
-- back for blockfor frames after playing so a burst of calls doesn't stack it up.
local soundBlockedUntil = {} -- file -> game frame
local function PlayEffectSound(unitID, opts)
	local file = opts.file
	if not file or file == "" then return nil end
	local _, fullView = Spring.GetSpectatingState()
	if not fullView then
		local los = Spring.GetUnitLosState(unitID, Spring.GetLocalAllyTeamID())
		if not (los and los.los) then return nil end
	end
	local frame = Spring.GetGameFrame()
	if frame <= (soundBlockedUntil[file] or -1) then return nil end
	soundBlockedUntil[file] = frame + (opts.blockfor or 55)
	local x, y, z = Spring.GetUnitPosition(unitID)
	if x then
		Spring.PlaySoundFile(file, opts.volume or 1, x, y, z, "sfx")
	end
	return nil
end

local warnedClass = {}

local function EmitLupsSfx(unitID, effectName, pieceNum, options)
	--Spring.Echo("EmitLupsSfx", unitID, effectName, pieceNum, options)

	local effect = effects[effectName]
	local opts = {}
	assert(effect)

	for k,v in pairs(effect.options) do
		opts[k] = v
	end
	if options then
		scopytable(options, opts)
	end

	if jetsReady and effect.class == "AirJet" and not opts.worldpos then
		local key = Jets.Add(unitID, pieceNum, opts)
		if key and opts.id then
			Remember(namedJets, unitID, opts.id, key)
		end
		return key
	end

	if effect.class == "Sound" then
		return PlayEffectSound(unitID, opts)
	end

	if effect.class == "ShieldSphere" then
		return shieldsReady and Shields.AddUnit(unitID, opts) or nil
	end
	if effect.class == "ShieldJitter" then
		return nil -- the GL4 bubble carries its own warp ("jitter" option)
	end

	if ribbonsReady and (effect.class == "Ribbon" or effect.class == "ribbon") and not opts.worldpos then
		return Ribbons.AddUnit(unitID, pieceNum, opts)
	end

	if distReady and effect.class == "JitterParticles2" then
		local handle
		if opts.worldpos then
			local x, y, z = Spring.GetUnitPiecePosDir(unitID, pieceNum)
			handle = Distortion.AddWorldParticles(x, y, z, opts)
		else
			handle = Distortion.AddUnitParticles(unitID, pieceNum, opts)
		end
		if handle and opts.id then
			Remember(namedDist, unitID, opts.id, handle)
		end
		return handle
	end

	-- no renderer for this class / option combination (LUPS used to take these)
	local what = effect.class .. (opts.worldpos and " (worldpos)" or "")
	if not warnedClass[what] then
		warnedClass[what] = true
		Spring.Log(gadget:GetInfo().name, LOG.WARNING, "no GL4 renderer for " .. what .. ", effect " .. effectName .. " skipped")
	end
	return nil
end

local function RemoveLupsSfx(unitID, fxNameID)
	local tj = namedJets[unitID]
	if tj and tj[fxNameID] then
		local t = tj[fxNameID]
		for i=1,#t do
			Jets.Remove(t[i])
		end
		tj[fxNameID] = nil
	end
	local td = namedDist[unitID]
	if td and td[fxNameID] then
		local t = td[fxNameID]
		for i=1,#t do
			Distortion.Remove(t[i])
		end
		td[fxNameID] = nil
	end
end

--------------------------------------------------------------------------------
-- Effects a unit carries for its whole life (fx_unit_fxs.lua): aero exhausts,
-- wingtip contrails, dropship fin trails. With GL4 jets, "onActive" jets are switched
-- on and off here (LUPS checked that itself every frame); everything else is added once.
--------------------------------------------------------------------------------

local unitFXs = {} -- unitID -> {list = , pieces = , on = bool|nil, handles = {}}
local ONACTIVE_CHECK = 8 -- frames between active checks

local function UnitFXActive(unitID)
	local active = spGetUnitIsActive(unitID)
	if active == nil then active = true end
	return active and tonumber(spGetUnitRulesParam(unitID, "FXOFF") or 0) ~= 1
end

-- jets with onActive are switched on and off here; everything else is added once
local function IsToggled(entry)
	local effect = effects[entry.fx]
	return jetsReady and effect.class == "AirJet" and effect.options.onActive
end

local function SetUnitFXOn(unitID, state, on)
	if state.on == on then return end
	state.on = on
	if on then
		for i, entry in ipairs(state.list) do
			local pieceNum = state.pieces[entry.piece]
			if pieceNum and IsToggled(entry) then
				state.handles[i] = EmitLupsSfx(unitID, entry.fx, pieceNum, entry.opts)
			end
		end
	else
		for i, key in pairs(state.handles) do
			Jets.Remove(key)
		end
		state.handles = {}
	end
end

local function AddUnitFXs(unitID, unitDefID)
	local list = unitDefFXs[unitDefID]
	if not list or unitFXs[unitID] then return end
	local pieceMap = spGetUnitPieceMap(unitID) or {}
	local pieces = {}
	for _, entry in ipairs(list) do
		if entry.piece == nil then
			-- whole-unit effect (ECM bubble), no piece
		elseif pieceMap[entry.piece] then
			pieces[entry.piece] = pieceMap[entry.piece]
		else
			Spring.Log(gadget:GetInfo().name, LOG.WARNING, "unit FX: " .. UnitDefs[unitDefID].name .. " has no piece " .. entry.piece)
		end
	end
	local state = {list = list, pieces = pieces, handles = {}}
	unitFXs[unitID] = state
	for _, entry in ipairs(list) do
		local pieceNum = entry.piece and pieces[entry.piece]
		if (pieceNum or entry.piece == nil) and not IsToggled(entry) then
			EmitLupsSfx(unitID, entry.fx, pieceNum, entry.opts)
		end
	end
	if jetsReady then SetUnitFXOn(unitID, state, UnitFXActive(unitID)) end
end

local function RemoveUnitFXs(unitID)
	local state = unitFXs[unitID]
	if not state then return end
	unitFXs[unitID] = nil
	-- GL4 jets and ribbons go with Jets.RemoveUnit / Ribbons.RemoveUnit
end

local function CheckUnitFXs(frame)
	if not jetsReady or frame % ONACTIVE_CHECK ~= 0 then return end
	for unitID, state in pairs(unitFXs) do
		if spValidUnitID(unitID) then
			SetUnitFXOn(unitID, state, UnitFXActive(unitID))
		end
	end
end

function gadget:UnitFinished(unitID, unitDefID)
	AddUnitFXs(unitID, unitDefID)
end

function gadget:UnitDestroyed(unitID)
	RemoveUnitFXs(unitID)
	if jetsReady then Jets.RemoveUnit(unitID) end
	if ribbonsReady then Ribbons.RemoveUnit(unitID) end
	if shieldsReady then Shields.RemoveUnit(unitID) end
	if distReady then Distortion.RemoveUnit(unitID) end
	namedJets[unitID] = nil
	namedDist[unitID] = nil
end

--------------------------------------------------------------------------------

local function UpdateLupsSfx()
	for i, callInfo in pairs(SYNCED.unsyncedBuffer) do
		--for k,v in pairs(callInfo) do Spring.Echo(k,v) end
		if callInfo[1] == "fx_emitsfx" then
			EmitLupsSfx(select(2, sunpack(callInfo)))
		elseif callInfo[1] == "fx_removesfx" then
			RemoveLupsSfx(select(2, sunpack(callInfo)))
		end
	end
	-- runs every game frame (synced sends the buffer each frame, even when empty)
	local frame = Spring.GetGameFrame()
	if jetsReady then
		Jets.Update(frame)
		CheckUnitFXs(frame)
	end
	if ribbonsReady then
		Ribbons.Update(frame)
	end
	if shieldsReady then
		Shields.Update(frame)
	end
	if distReady then
		Distortion.Update(frame)
	end
end

-- extra offsets for the distortion pass: jet heat shimmer and ECM bubble warp
local function DrawExtraDistortion(...)
	if jetsReady and Jets.HasShimmer() then Jets.DrawDistortion(...) end
	if shieldsReady and Shields.HasWarp() then Shields.DrawDistortion() end
end

local function DrawJetShimmer(...)
	Jets.DrawDistortion(...)
end

function gadget:DrawWorld()
	-- jets first, so the distortion pass bends them too (LUPS order); drawn after it,
	-- the plumes covered the exhaust shimmer
	if jetsReady then Jets.Draw() end
	if ribbonsReady then Ribbons.Draw() end
	if shieldsReady then Shields.Draw() end
	if distReady then
		local extra = (jetsReady and Jets.HasShimmer()) or (shieldsReady and Shields.HasWarp())
		Distortion.Draw(extra and DrawExtraDistortion or nil)
	end
end

-- /luarules fxdebug: tint every GL4 distortion sprite, to see where they land
local function FXDebug()
	if not distReady then
		Spring.Echo("fxdebug: GL4 distortion is not running")
		return true
	end
	Spring.Echo("fxdebug: distortion debug view " .. (Distortion.ToggleDebugView() and "on" or "off"))
	return true
end

function gadget:ViewResize()
	if distReady then Distortion.ViewResize() end
end

function gadget:Initialize()
	gadgetHandler:AddSyncAction("fx_updatefx", UpdateLupsSfx)
	gadgetHandler:AddChatAction("fxdebug", FXDebug, " : toggles the GL4 distortion debug view")
	-- pcall: a GL4 problem must not take the rest of LuaRules down with it
	local function Start(module, label)
		local ok, result = pcall(module.Init)
		if not ok then Spring.Log(gadget:GetInfo().name, LOG.ERROR, label .. ": " .. tostring(result)) end
		if not (ok and result) then
			Spring.Log(gadget:GetInfo().name, LOG.WARNING, label .. " unavailable, those effects are off")
		end
		return ok and result or false
	end
	jetsReady    = Start(Jets, "GL4 jets")
	distReady    = Start(Distortion, "GL4 distortion")
	ribbonsReady = Start(Ribbons, "GL4 ribbons")
	shieldsReady = Start(Shields, "GL4 ECM bubbles")
	GG.FXDistortion = distReady and Distortion or nil
	GG.FXRibbons = ribbonsReady and Ribbons or nil
	-- units that already exist (LuaRules reload)
	for _, unitID in ipairs(Spring.GetAllUnits()) do
		local _, _, _, _, buildProgress = Spring.GetUnitHealth(unitID)
		if (buildProgress or 1) >= 1 then
			AddUnitFXs(unitID, Spring.GetUnitDefID(unitID))
		end
	end
end

function gadget:Shutdown()
	gadgetHandler:RemoveSyncAction("fx_updatefx")
	gadgetHandler:RemoveChatAction("fxdebug")
	if jetsReady then Jets.Shutdown() end
	if distReady then Distortion.Shutdown() end
	if ribbonsReady then Ribbons.Shutdown() end
	if shieldsReady then Shields.Shutdown() end
	GG.FXDistortion = nil
	GG.FXRibbons = nil
end

end
