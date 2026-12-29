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

-- Dust blown along the ground, drawn like the dust of an explosion (entries with a dust table in
-- fx_explosion_fxs.lua). Takes the same arguments as Spring.SpawnCEG, damage being the strength from
-- 0 to 1, and the unit that raises it. Everything else, and spray over water, stays a CEG.
local dustFXs = include("LuaRules/Configs/fx_explosion_fxs.lua")
local lastDust = {} -- unitID -> frame of its last cloud, for those with a pause between them
local function GroundDust(name, x, y, z, dx, dy, dz, radius, strength, unitID)
	local dust = dustFXs[name] and dustFXs[name].dust
	local ground = dust and Spring.GetGroundHeight(x, z)
	if not dust or ground <= 0 then
		spSpawnCEG(name, x, y, z, dx or 0, dy or 1, dz or 0, radius or 0, strength or 0)
		return
	end
	if dust.every and unitID then
		local frame = Spring.GetGameFrame()
		if frame - (lastDust[unitID] or -100) < dust.every then return end
		lastDust[unitID] = frame
	end
	SendToUnsynced("fx_dust", name, x, ground, z, strength or 1, unitID and Spring.GetUnitAllyTeam(unitID) or -1)
end
GG.GroundDust = GroundDust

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

--------------------------------------------------------------------------------
-- Rocket engines (effects with rocket = true). GG.SetJetThrottle lights an engine, runs it
-- up or down over a number of frames, or puts it out at 0. The flame is one GL4 jet that
-- lives from ignition to shutdown. Its smoke is laid here every frame, evenly along the
-- path the end of the flame took since the last frame, so the trail has no gaps at any
-- speed; where the flame reaches the ground it kicks up dust (steam over water) instead.
--------------------------------------------------------------------------------

local engines = {} -- list of {unitID, pieceNum, effect, radius, length, from, to, start, frames, ...}
local spGetUnitPieceMatrix = Spring.GetUnitPieceMatrix
local spGetGroundHeight    = Spring.GetGroundHeight
local TRAIL_THROTTLE = 0.45 -- no smoke trail below this
local MAX_PUFFS = 5         -- per engine and frame
local WASH_FULL = 24        -- radius of a nozzle that raises the most dust

local function EngineThrottle(e, frame)
	return e.from + (e.to - e.from) * math.max(0, math.min(1, (frame - e.start) / e.frames))
end

local function SetJetThrottle(unitID, effectName, pieceNum, throttle, frames, options)
	local o = syncedEffects[effectName].options
	options = options or {}
	frames = math.max(frames or 1, 1)
	local frame = Spring.GetGameFrame()
	local engine
	for i = 1, #engines do
		local e = engines[i]
		if e.unitID == unitID and e.pieceNum == pieceNum then engine = e break end
	end
	if not engine then
		if throttle <= 0 then return end -- already out
		engine = {unitID = unitID, pieceNum = pieceNum, from = 0, to = 0, start = frame, frames = 1, puffs = 0, dust = 0}
		engines[#engines + 1] = engine
	end
	engine.radius = options.width or o.width
	engine.length = (options.length or o.length)
	engine.offset = options.nozzleOffset or o.nozzleOffset or 0
	engine.trail = options.trail ~= false and (options.trail or o.trail)
	engine.trailSize = options.trailSize or 1
	engine.trailGap = 0.45 -- between puffs, in puff sizes
	engine.trailThrottle = TRAIL_THROTTLE
	engine.blown = true
	engine.wash = options.wash or o.wash or 0
	engine.washSize = 1
	engine.from = EngineThrottle(engine, frame)
	engine.to, engine.start, engine.frames = throttle, frame, frames
	bufferSize = bufferSize + 1
	unsyncedBuffer[bufferSize] = {"fx_throttle", unitID, effectName, pieceNum, throttle, frames, options}
end
GG.SetJetThrottle = SetJetThrottle

-- What an exhaust leaves behind: dust where the flame hits the ground, or a trail along the
-- path since the last frame. x, y, z is the nozzle and dx, dy, dz where the flame points.
local function LayExhaust(e, throttle, x, y, z, dx, dy, dz)
	-- The smoke starts at the nozzle: laid at the end of the flame it leaves a gap behind the
	-- engine and swings wide in a turn. The trail CEGs start thin, so the flame shows through.
	local reach = e.offset + e.radius * 1.5
	local ex, ey, ez = x + dx * reach, y + dy * reach, z + dz * reach
	local ground = math.max(spGetGroundHeight(ex, ez), 0)
	local size = e.radius * (0.6 + 0.4 * throttle)
	if e.wash > 0 and dy < -0.25 and throttle > 0.1 then
		-- how hard the flame blows on the ground, from 1.6 flame lengths up
		local blow = throttle * (1 - (y - ground) / -dy / (e.length * 1.6))
		if blow > 0 then
			e.dust = e.dust + math.min(blow, 0.5) * e.wash
			if e.dust >= 1 then
				e.dust = e.dust - 1
				local down = (y - ground) / -dy
				local gx, gz, wash = x + dx * down, z + dz * down, size * e.washSize
				if spGetGroundHeight(gx, gz) <= 0 then
					spSpawnCEG("dropship_main_engine_stage3", gx, ground + 2, gz, 0, 1, 0, 0, wash) -- steam
				else
					GroundDust("dropship_main_engine_stage3", gx, ground, gz, 0, 1, 0, 0, wash / WASH_FULL, e.unitID)
				end
			end
		end
	end
	-- Dropship smoke is blown down the flame (missiles leave theirs hanging), so it needs the
	-- flame clear of the ground; until then the dust above stands in for it.
	local clear = e.blown and e.length * (0.2 + 0.6 * throttle) * dy or 0
	if e.trail and throttle > e.trailThrottle and ey + clear > ground + size then
		local lx, ly, lz = e.lastX or ex, e.lastY or ey, e.lastZ or ez
		local sx, sy, sz = ex - lx, ey - ly, ez - lz
		local dist = math.sqrt(sx * sx + sy * sy + sz * sz)
		local puff = size * e.trailSize
		local jitter = 0
		if e.blown then
			puff = math.max(puff, dist / (MAX_PUFFS * e.trailGap)) -- a fast ship stretches its smoke, not the gaps
			jitter = puff * 0.35 -- evenly laid puffs read as a string of beads
		end
		local new = math.min(math.max(dist / (puff * e.trailGap), 0.4), MAX_PUFFS)
		local first = 1 - e.puffs -- share of a puff still to go before the next one
		e.puffs = e.puffs + new
		while e.puffs >= 1 do
			e.puffs = e.puffs - 1
			local s = math.min(first / new, 1)
			first = first + 1
			local jx, jy, jz = 0, 0, 0
			if jitter > 0 then
				jx, jy, jz = (math.random() * 2 - 1) * jitter, (math.random() * 2 - 1) * jitter, (math.random() * 2 - 1) * jitter
			end
			spSpawnCEG(e.trail, lx + sx * s + jx, ly + sy * s + jy, lz + sz * s + jz, dx, dy, dz, 0, puff)
		end
		e.lastX, e.lastY, e.lastZ = ex, ey, ez
	else
		e.lastX, e.lastY, e.lastZ, e.puffs = nil, nil, nil, 0
	end
end

local function RunEngines(frame)
	local i = 1
	while i <= #engines do
		local e = engines[i]
		local throttle = EngineThrottle(e, frame)
		local x, y, z = spGetUnitPiecePosDir(e.unitID, e.pieceNum)
		if not x or (e.to <= 0 and throttle <= 0) then
			engines[i] = engines[#engines]
			engines[#engines] = nil
		else
			i = i + 1
			-- the flame runs along the piece's z axis (not every exhaust piece's emit direction does)
			local m = {spGetUnitPieceMatrix(e.unitID, e.pieceNum)}
			LayExhaust(e, throttle, x, y, z, ToWorld(e.unitID, {-m[9], m[10], m[11]})) -- model x is minus the unit's right
		end
	end
end

--------------------------------------------------------------------------------
-- Rocket motors on missiles (AirJet effects with rocket = true in fx_projectile_fxs.lua,
-- lit by fx_projectiles.lua). The throttle follows the flight: full while the missile gains
-- speed at the weapon's acceleration, down to the effect's "coast" once it no longer does.
--------------------------------------------------------------------------------

local projectileEffects = include("LuaRules/Configs/fx_projectile_fxs.lua")
local motors = {} -- proID -> motor
local spGetProjectilePosition  = Spring.GetProjectilePosition
local spGetProjectileVelocity  = Spring.GetProjectileVelocity
local spGetProjectileDirection = Spring.GetProjectileDirection

local function AddRocketMotor(proID, ownerID, weaponID, effectName)
	local o = projectileEffects[effectName].options
	motors[proID] = {
		effect = effectName, allyTeam = ownerID and Spring.GetUnitAllyTeam(ownerID) or -1,
		accel = math.max(WeaponDefs[weaponID].weaponAcceleration or 0, 0.01), coast = o.coast or 0.4,
		throttle = 0, radius = o.width, length = o.length, offset = o.nozzleOffset or 0,
		trail = o.trail, trailSize = o.trailSize or 1, trailThrottle = 0, trailGap = 1,
		wash = o.wash or 0, washSize = o.washSize or 1, puffs = 0, dust = 0,
	}
end
GG.AddRocketMotor = AddRocketMotor

local function RunMotors()
	for proID, m in pairs(motors) do
		local x, y, z = spGetProjectilePosition(proID)
		if not x then
			motors[proID] = nil
		else
			local vx, vy, vz = spGetProjectileVelocity(proID)
			local speed = math.sqrt(vx * vx + vy * vy + vz * vz)
			local dx, dy, dz = spGetProjectileDirection(proID)
			if speed > 0.5 then dx, dy, dz = vx / speed, vy / speed, vz / speed end
			local gain = speed - (m.speed or speed)
			m.speed = speed
			local burn = math.max(0, math.min(1, gain / m.accel * 1.25))
			local change = m.coast + (1 - m.coast) * burn - m.throttle
			m.throttle = m.throttle + math.max(-0.05, math.min(0.2, change))
			-- the missile moves on after this gadget (the engine or game_weapons.lua, a later layer)
			x, y, z = x + vx, y + vy, z + vz
			LayExhaust(m, m.throttle, x, y, z, -dx, -dy, -dz)
			SendToUnsynced("fx_motor", proID, m.effect, m.allyTeam, x, y, z, dx, dy, dz, vx, vy, vz, m.throttle)
		end
	end
end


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
	if engines[1] then RunEngines(n) end
	if next(motors) then RunMotors() end
	_G.unsyncedBuffer = unsyncedBuffer
	SendToUnsynced("fx_updatefx")
	_G.unsyncedBuffer = nil
	bufferSize = 0
	unsyncedBuffer = {}
end

else

-- UNSYNCED

-- Everything that used to be LUPS draws through the GL4 renderers in LuaRules/Includes/:
--   fx_jets_gl4.lua       AirJet (aero exhausts) + their heat shimmer, dropship rocket engines,
--                         missile motors (Cruise Missile, Arrow IV)
--   fx_distortion_gl4.lua JitterParticles2 (heat haze, ground wash, vents, overheat), explosion
--                         shockwaves (fx_shockwaves.lua), flamer heat (fx_projectiles.lua); GG.FXDistortion
--   fx_ribbons_gl4.lua    Ribbon (contrails, fin trails, missile / PPC / AMS trails); GG.FXRibbons
--   fx_explosions_gl4.lua fireballs, smoke, sparks and their light (fx_shockwaves.lua, fx_explosion_fxs.lua);
--                         GG.FXExplosions
--   fx_shields_gl4.lua    ShieldSphere + its ShieldJitter warp (ECM bubbles)
-- SimpleParticles2 are CEGs (synced part above), Sound plays here. The script API keeps its
-- old names (GG.EmitLupsSfx, GG.RemoveLupsSfx, GG.EmitLupsSfxArray). GG.SetJetThrottle runs
-- rocket engines, GG.AddRocketMotor lights a missile's.

local effects = include("LuaRules/Configs/fx_emit_fxs.lua")
local projectileEffects = include("LuaRules/Configs/fx_projectile_fxs.lua")
local unitFXDefs = include("LuaRules/Configs/fx_unit_fxs.lua")
local exhaustLights = include("LuaRules/Configs/fx_light_fxs.lua").exhausts -- by effect name
local Jets = VFS.Include("LuaRules/Includes/fx_jets_gl4.lua")
local jetsReady = false
local Distortion = VFS.Include("LuaRules/Includes/fx_distortion_gl4.lua")
local distReady = false
local Ribbons = VFS.Include("LuaRules/Includes/fx_ribbons_gl4.lua")
local ribbonsReady = false
local Shields = VFS.Include("LuaRules/Includes/fx_shields_gl4.lua")
local shieldsReady = false
local Explosions = VFS.Include("LuaRules/Includes/fx_explosions_gl4.lua")
local explosionsReady = false

local namedJets = {} -- unitID -> fx id -> GL4 jet keys
local namedDist = {} -- unitID -> fx id -> GL4 distortion handles
local engineJets = {} -- unitID -> pieceNum -> GL4 jet key of a rocket engine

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

	if jetsReady and (effect.class == "AirJet" or effect.class == "JetLight") and not opts.worldpos then
		opts.light = exhaustLights[effectName]
		local key = (effect.class == "JetLight" and Jets.AddLight or Jets.Add)(unitID, pieceNum, opts)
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

local function SetJetThrottle(unitID, effectName, pieceNum, throttle, frames, options)
	if not jetsReady then return end
	local pieces = engineJets[unitID]
	if not pieces then pieces = {}; engineJets[unitID] = pieces end
	if not (pieces[pieceNum] and Jets.SetThrottle(pieces[pieceNum], throttle, frames)) and throttle > 0 then
		local opts = {throttle = 0}
		if options then scopytable(options, opts) end
		pieces[pieceNum] = EmitLupsSfx(unitID, effectName, pieceNum, opts)
		if pieces[pieceNum] then Jets.SetThrottle(pieces[pieceNum], throttle, frames) end
	end
end

-- a missile's flame, once per game frame; drawn for whoever can see the missile itself
local function SetMotor(_, proID, effectName, allyTeam, x, y, z, ...)
	if not jetsReady then return end
	local opts = projectileEffects[effectName].options
	local _, fullView = Spring.GetSpectatingState()
	local myAllyTeam = Spring.GetLocalAllyTeamID()
	if opts.alwaysVisible or fullView or allyTeam == myAllyTeam
	or Spring.IsPosInLos(x, y, z, myAllyTeam) or Spring.IsPosInAirLos(x, y, z, myAllyTeam) then
		Jets.SetMotor(proID, opts, x, y, z, ...)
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
	engineJets[unitID] = nil
end

--------------------------------------------------------------------------------

-- Seen where the player has sight, their own side's everywhere
local function Dust(_, name, x, y, z, strength, allyTeam)
	if not explosionsReady then return end
	local _, fullView = Spring.GetSpectatingState()
	local ally = Spring.GetLocalAllyTeamID()
	if fullView or allyTeam == ally or Spring.IsPosInLos(x, y, z, ally) then Explosions.Dust(name, x, y, z, strength) end
end

local function UpdateLupsSfx()
	for i, callInfo in pairs(SYNCED.unsyncedBuffer) do
		--for k,v in pairs(callInfo) do Spring.Echo(k,v) end
		if callInfo[1] == "fx_emitsfx" then
			EmitLupsSfx(select(2, sunpack(callInfo)))
		elseif callInfo[1] == "fx_removesfx" then
			RemoveLupsSfx(select(2, sunpack(callInfo)))
		elseif callInfo[1] == "fx_throttle" then
			SetJetThrottle(select(2, sunpack(callInfo)))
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
	if explosionsReady then
		Explosions.Update(frame)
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
	if explosionsReady then Explosions.Draw() end -- first: it lights the scene, not the effects below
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
	if explosionsReady then Explosions.ViewResize() end
end

function gadget:Initialize()
	gadgetHandler:AddSyncAction("fx_updatefx", UpdateLupsSfx)
	gadgetHandler:AddSyncAction("fx_motor", SetMotor)
	gadgetHandler:AddSyncAction("fx_dust", Dust)
	gadgetHandler:AddChatAction("fxdebug", FXDebug, " : toggles the GL4 distortion debug view")
	-- pcall: a GL4 problem must not take the rest of LuaRules down with it
	local function Start(module, label, config)
		local ok, result = pcall(module.Init, config)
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
	explosionsReady = Start(Explosions, "GL4 explosions", include("LuaRules/Configs/fx_explosion_fxs.lua"))
	GG.FXExplosions = explosionsReady and Explosions or nil
	GG.FXJets = jetsReady and Jets or nil -- fx_projectiles.lua gathers their light with that of the weapons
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
	gadgetHandler:RemoveSyncAction("fx_motor")
	gadgetHandler:RemoveSyncAction("fx_dust")
	gadgetHandler:RemoveChatAction("fxdebug")
	if jetsReady then Jets.Shutdown() end
	if distReady then Distortion.Shutdown() end
	if ribbonsReady then Ribbons.Shutdown() end
	if shieldsReady then Shields.Shutdown() end
	if explosionsReady then Explosions.Shutdown() end
	GG.FXExplosions = nil
	GG.FXJets = nil
	GG.FXDistortion = nil
	GG.FXRibbons = nil
end

end
