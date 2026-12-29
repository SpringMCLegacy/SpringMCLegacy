--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
function gadget:GetInfo()
	return {
		name = "Projectile FX",
		desc = "Attaches GL4 FX (trails, heat haze) to projectiles with customparams.projectilelups; light from weapons fire",
		author = "KingRaptor (L.J. Lim)",
		date = "2013-06-28",
		license = "GNU GPL, v2 or later",
		layer = 0,
		enabled = true
	}
end
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
local fxs = include("LuaRules/Configs/fx_projectile_fxs.lua")
local weaponsWithFX = {}

for id, wd in pairs(WeaponDefs) do
	if wd.customParams and wd.customParams.projectilelups then
		local data
		local func, err = loadstring("return " .. (wd.customParams.projectilelups or ""))
		if func then
			effects = func()
		elseif err then
			Spring.Log(gadget:GetInfo().name, LOG.WARNING, "malformed projectile FX definition for weapon " .. wd.name .. "\n" .. err  )
		end
		if effects then
			local fxList = {}
			for i, effect in pairs(effects) do
				fxList[i] = fxs[effect]
				if fxs[effect] then fxs[effect].name = effect end
			end
			weaponsWithFX[id] = fxList
		end
	end
end

-- Light from weapons (values in the config, drawn by fx_explosions_gl4.lua)
local lights = include("LuaRules/Configs/fx_light_fxs.lua")
local flashes = {}  -- weaponDefID -> flash at the muzzle
local flares = {}   -- weaponDefID -> corkscrew of plasma at the muzzle
local falling = {}  -- weaponDefID -> glow of a round from orbit
for id, wd in pairs(WeaponDefs) do
	local cp = wd.customParams or {}
	falling[id] = lights.falling[wd.name]
	flares[id] = lights.flares[wd.name]
	-- bomblets and shotgun pellets replace the round that was fired: that one flashed already
	local split = wd.name:find("_cluster") or wd.name:find("_guided") or cp.weaponclass == "lbx_cluster"
	if cp.cegflare and not split and not falling[id] and wd.name ~= "nl45" then
		flashes[id] = lights.flashes[cp.cegflare:lower()]
	end
end

-- Parts blown off Mechs wear the Mech's wreck texture: <Mech>_1_Team.dds -> <Mech>_1_x.dds or
-- <Mech>_1_Team_x.dds. Mechs without one keep their own texture.
local wreckTextures = {} -- unitDefID -> texture
for id, ud in pairs(UnitDefs) do
	if ud.customParams.baseclass == "mech" and ud.model and ud.model.textures then
		local stem = (ud.model.textures.tex1 or ""):gsub("%.%w+$", "")
		for _, name in ipairs({(stem:gsub("_[Tt][Ee][Aa][Mm]$", "")), stem}) do
			local path = "unittextures/" .. name .. "_x.dds"
			if name ~= "" and VFS.FileExists(path) then
				wreckTextures[id] = path
				break
			end
		end
	end
end

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
if (gadgetHandler:IsSyncedCode()) then

--------------------------------------------------------------------------------
-- SYNCED
--------------------------------------------------------------------------------
local projectiles = {}
local orbital = {}   -- proID -> weaponDefID of a round falling from orbit
local lastShot = {}  -- owner and weapon -> frame of its last shot
local lastFlash = {} -- owner and weapon -> frame of its last flash

local function MuzzleFlash(proID, ownerID, weaponID)
	local flash = flashes[weaponID]
	if not flash then return end
	local frame = Spring.GetGameFrame()
	local key = (ownerID or 0) * 4096 + weaponID
	-- a beam is a new projectile every frame: it flashes only when it starts
	local since = WeaponDefs[weaponID].type == "BeamLaser" and lastShot or lastFlash
	local last = since[key]
	lastShot[key] = frame
	if last and frame - last >= 0 and frame - last < flash.gap then return end
	lastFlash[key] = frame
	local x, y, z = Spring.GetProjectilePosition(proID)
	if x then SendToUnsynced("fxProjectiles_Flash", weaponID, x, y, z, ownerID or -1, Spring.GetProjectileVelocity(proID)) end
end

function gadget:ProjectileCreated(proID, proOwnerID, weaponID)
	if not weaponID or weaponID < 0 then -- a piece blown off a unit
		local unitDefID = proOwnerID and Spring.GetUnitDefID(proOwnerID)
		if wreckTextures[unitDefID or -1] then
			projectiles[proID] = true
			SendToUnsynced("fxProjectiles_WreckPiece", proID, unitDefID)
		end
		return
	end
	MuzzleFlash(proID, proOwnerID, weaponID)
	if falling[weaponID] then orbital[proID] = weaponID end
	--Spring.Echo("PC", proID, proOwnerID, weaponID)
	if weaponsWithFX[weaponID] then
		projectiles[proID] = true
		SendToUnsynced("fxProjectiles_AddProjectile", proID, proOwnerID, weaponID)
		for _, fx in pairs(weaponsWithFX[weaponID]) do
			-- rocket motors (flame, smoke trail and launch dust) are run by fx_emitSfx.lua
			if fx.class == "AirJet" then GG.AddRocketMotor(proID, proOwnerID, weaponID, fx.name) end
		end
	end
end	

-- Rounds from orbit are far above anyone's sight for most of their fall, so their place is sent.
function gadget:GameFrame(frame)
	for proID, weaponID in pairs(orbital) do
		local x, y, z = Spring.GetProjectilePosition(proID)
		if x then
			local vx, vy, vz = Spring.GetProjectileVelocity(proID)
			-- it moves on after this, but the engine draws it on its way from here to there
			SendToUnsynced("fxProjectiles_Falling", proID, weaponID, x, y, z, vx, vy, vz)
		else
			orbital[proID] = nil
		end
	end
	if frame % 900 == 0 then
		for key, last in pairs(lastShot) do
			if frame - last > 60 then lastShot[key], lastFlash[key] = nil, nil end
		end
	end
end

function gadget:ProjectileDestroyed(proID)
	orbital[proID] = nil
	if projectiles[proID] then
		SendToUnsynced("fxProjectiles_RemoveProjectile", proID)
		projectiles[proID] = nil
	end
end

function gadget:Initialize()
	for weaponID in pairs(weaponsWithFX) do -- all cached defs with projectilelups
		Script.SetWatchWeapon(weaponID, true)
	end
	for weaponID in pairs(WeaponDefs) do
		if flashes[weaponID] or falling[weaponID] then Script.SetWatchProjectile(weaponID, true) end
	end
	Script.SetWatchProjectile(-1, true) -- pieces blown off units
end

function gadget:Shutdown()
	for weaponID in pairs(weaponsWithFX) do
		Script.SetWatchWeapon(weaponID, false)
	end
end

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
else
--------------------------------------------------------------------------------
-- unsynced
--------------------------------------------------------------------------------

local SYNCED = SYNCED

local projectiles = {}

local function AddProjectile(_, proID, proOwnerID, weaponID)
  projectiles[proID] = {}
  local def = weaponsWithFX[weaponID]
  for i=1,#def do
    local fxTable = projectiles[proID]
    local fx = def[i]
    local options = {}
	table.copy(fx.options, options)
    -- heat haze (flamers) draws through the GL4 distortion renderer when it runs
    local Distortion = GG.FXDistortion
    -- trails (missiles, PPCs, AMS) draw through the GL4 ribbon renderer when it runs
    local Ribbons = GG.FXRibbons
    if Distortion and fx.class == "JitterParticles2" then
      local handle = Distortion.AddProjectileParticles(proID, options)
      if handle then
        fxTable[#fxTable+1] = {gl4 = handle}
      end
    elseif Ribbons and (fx.class == "ribbon" or fx.class == "Ribbon") then
      local key = Ribbons.AddProjectile(proID, options)
      if key then
        fxTable[#fxTable+1] = {ribbon = key}
      end
    end
  end
end

-- Parts blown off Mechs: the engine draws them with the model's own texture bound, so the wreck
-- texture is put in its place just before each one is drawn.
local wreckPieces = {} -- proID -> texture
local SHADOW_PASS = 2

local function WreckPiece(_, proID, unitDefID)
  wreckPieces[proID] = wreckTextures[unitDefID]
  Spring.UnitRendering.SetProjectileLuaDraw(proID, true)
end

function gadget:DrawProjectile(proID, drawMode)
  -- (shadows are cut out with the model's second texture, which stays)
  if wreckPieces[proID] and drawMode ~= SHADOW_PASS then
    gl.Texture(0, wreckPieces[proID])
  end
  return false -- the engine draws the piece
end

local function RemoveProjectile(_, proID)
  wreckPieces[proID] = nil
  if projectiles[proID] then
    for i=1,#projectiles[proID] do
      local fxID = projectiles[proID][i]
      if fxID.gl4 and GG.FXDistortion then GG.FXDistortion.Remove(fxID.gl4) end
      if fxID.ribbon and GG.FXRibbons then GG.FXRibbons.Remove(fxID.ribbon) end
    end
    projectiles[proID] = nil
  end
end



--------------------------------------------------------------------------------
-- Light from weapons
--------------------------------------------------------------------------------

-- the weapon's colour with the white taken out of it, as a light has it
local function LightColor(wd)
  local v = wd.visuals or {}
  local r, g, b = v.colorR or 1, v.colorG or 1, v.colorB or 1
  local grey = math.min(r, g, b) * 0.6
  r, g, b = r - grey, g - grey, b - grey
  local top = math.max(r, g, b, 0.01)
  return r / top, g / top, b / top
end

local flying = {} -- weaponDefID -> {kind =, r =, g =, b =, radius =, height =, shared =, plasma =} of what glows in flight
for id, wd in pairs(WeaponDefs) do
  local cp = wd.customParams or {}
  local fx, kind
  if wd.type == "BeamLaser" and wd.name ~= "nl45" and wd.name ~= "sight" and wd.name ~= "tag" then -- the orbital laser has its own light
    local v = wd.visuals or {}
    local thick = math.max(0.75, math.min(3, v.thickness or 1))
    kind, fx = "beam", { light = lights.beam.light * (0.5 + 0.5 * thick), radius = lights.beam.radius * (0.6 + 0.5 * thick) }
  elseif wd.type == "MissileLauncher" or wd.type == "StarburstLauncher" then
    kind, fx = "missile", wd.type == "StarburstLauncher" and lights.cruisemissile
      or cp.weaponclass == "arrowiv" and not wd.name:find("_cluster") and lights.arrowiv or lights.missile
  elseif not falling[id] then
    kind, fx = "shot", lights.shots[cp.weaponclass or ""]
  end
  if fx then
    local r, g, b
    if fx.color then r, g, b = fx.color[1], fx.color[2], fx.color[3] else r, g, b = LightColor(wd) end
    local light = fx.light
    local plasma = lights.plasma[wd.name]
    if plasma then light = light * plasma.light end
    if fx.flash then light = light * ((lights.flashes[(cp.cegflare or ""):lower()] or {}).light or 1) end
    flying[id] = { kind = kind, r = r * light, g = g * light, b = b * light, radius = fx.radius,
      height = fx.height, shared = kind == "missile" or fx.shared, plasma = plasma }
  end
end

local shells = {}  -- weaponDefID -> look of an autocannon or artillery shell
local gravity = {} -- weaponDefID -> how much faster that falls each frame
for id, wd in pairs(WeaponDefs) do
  local cp = wd.customParams or {}
  local class = cp.weaponclass
  shells[id] = lights.shells[wd.name] or lights.shells[wd.name:find("^lbx") and class or ""] -- (gauss flechettes are lbx_cluster too)
    or (class == "autocannon" or class == "lbx") and lights.shells[(cp.cegflare or ""):lower()] or nil
  if shells[id] then
    local g = wd.myGravity or 0
    gravity[id] = g > 0 and g or (Game.gravity or 0) / (Game.gameSpeed or 30) ^ 2
  end
end

local function Flash(_, weaponID, x, y, z, ownerID, dx, dy, dz)
  local fx = flashes[weaponID]
  if not (GG.FXExplosions and fx) then return end
  local _, fullView = Spring.GetSpectatingState()
  local allyTeam = Spring.GetLocalAllyTeamID()
  if not (fullView or Spring.IsPosInLos(x, y, z, allyTeam) or Spring.IsPosInAirLos(x, y, z, allyTeam)) then return end
  local r, g, b
  if fx.color then r, g, b = fx.color[1], fx.color[2], fx.color[3] else r, g, b = LightColor(WeaponDefs[weaponID]) end
  GG.FXExplosions.Flash(x, y, z, r * fx.light, g * fx.light, b * fx.light, fx.radius, fx.life)
  if flares[weaponID] and dx then
    local vx, vy, vz
    if ownerID >= 0 then vx, vy, vz = Spring.GetUnitVelocity(ownerID) end
    GG.FXExplosions.Corkscrew(flares[weaponID], x, y, z, dx, dy, dz, vx, vy, vz)
  end
end

local function Falling(_, proID, weaponID, x, y, z, vx, vy, vz)
  if GG.FXExplosions then GG.FXExplosions.Falling(proID, falling[weaponID], x, y, z, vx, vy, vz) end
end

-- The projectiles on screen that the engine draws for this player: those of the player's side
-- anywhere, others where the player's side sees the ground or the air. GetVisibleProjectiles alone
-- leaves out the player's own once they fly out of sight, and most enemy ones above unseen ground.
local function ProjectilesInView(inSight)
  local list, n, known = {}, 0, {}
  for _, proID in ipairs(inSight or {}) do known[proID] = true end
  local _, fullView = Spring.GetSpectatingState()
  local allyTeam = Spring.GetLocalAllyTeamID()
  for _, proID in ipairs(Spring.GetVisibleProjectiles(-1, true, true, false) or {}) do
    local seen = known[proID] or fullView
    if not seen then
      local teamID = Spring.GetProjectileTeamID(proID)
      seen = teamID and teamID >= 0 and Spring.AreTeamsAllied(teamID, Spring.GetLocalTeamID())
      if not seen then
        local x, y, z = Spring.GetProjectilePosition(proID)
        local vx, vy, vz = Spring.GetProjectileVelocity(proID)
        seen = x and (Spring.IsPosInAirLos(x, y, z, allyTeam) or Spring.IsPosInAirLos(x + vx, y + vy, z + vz, allyTeam))
      end
    end
    if seen then
      n = n + 1
      list[n] = proID
    end
  end
  return list
end

-- Once per game frame, after everything has moved: collects the lights of what is in view.
local lastFrame = -1
local firedAt = {} -- proID -> where it was first seen {x, y, z}
local function CollectFlying(inSight)
  local Row = GG.FXExplosions.LightRow
  local rows, low, salvo, beams = {}, {}, {}, {}
  local plasma, rounds, seen = {}, {}, {}
  for _, proID in ipairs(ProjectilesInView(inSight)) do
    local defID = Spring.GetProjectileDefID(proID)
    local fx, shell = defID and flying[defID], defID and shells[defID]
    local x, y, z
    if fx or shell then x, y, z = Spring.GetProjectilePosition(proID) end
    if x then
      local vx, vy, vz = Spring.GetProjectileVelocity(proID)
      local way = 0 -- how far it has come
      if not fx or fx.kind ~= "beam" then
        -- the engine draws a projectile on its way from its last place to this one, so start there
        x, y, z = x - vx, y - vy, z - vz
      end
      if shell or fx.plasma then
        local p = firedAt[proID] or { x, y, z }
        seen[proID] = p
        way = math.sqrt((x - p[1]) ^ 2 + (y - p[2]) ^ 2 + (z - p[3]) ^ 2)
      end
      if shell then
        rounds[#rounds + 1] = GG.FXExplosions.ShellRow(shell, x, y, z, vx, vy, vz, gravity[defID], way, (proID * 0.381) % 1)
      end
      if not fx then -- a shell that casts no light
      elseif fx.kind == "beam" then
        -- the velocity of a beam reaches to its other end. One beam can be two projectiles for a
        -- moment, the last frame's and this one's: light it once
        local key = defID .. ":" .. math.floor(x / 12) .. ":" .. math.floor(y / 12) .. ":" .. math.floor(z / 12)
        if not beams[key] then
          beams[key] = true
          rows[#rows + 1] = Row(x, y, z, fx.r, fx.g, fx.b, fx.radius, 0, vx, vy, vz)
        end
      elseif fx.height then -- missiles and shells: only low over the ground
        local up = y - math.max(Spring.GetGroundHeight(x, z), 0)
        if up < fx.height then
          local group = fx.shared and (Spring.GetProjectileOwnerID(proID) or 0) .. ":" .. defID
          if group then salvo[group] = (salvo[group] or 0) + 1 end
          low[#low + 1] = { fx, group, 1 - math.max(up, 0) / fx.height, x, y, z, vx, vy, vz }
        end
      else
        rows[#rows + 1] = Row(x, y, z, fx.r, fx.g, fx.b, fx.radius, 0, vx, vy, vz, true)
        if fx.plasma then
          -- behind it no longer than the way it has come, so it doesn't stick out behind the gun
          plasma[#plasma + 1] = GG.FXExplosions.PlasmaRow(fx.plasma, x, y, z, vx, vy, vz, way + 10, (proID * 0.381) % 1)
        end
      end
    end
  end
  for i = 1, #low do
    local m = low[i]
    local fx = m[1]
    local k = math.min(1, m[3] * 2) / (m[2] and salvo[m[2]] or 1) ^ 0.6 -- fades in as it comes down
    -- the light sits at the exhaust, a little behind it
    rows[#rows + 1] = Row(m[4] - m[7] * 0.3, m[5] - m[8] * 0.3, m[6] - m[9] * 0.3, fx.r * k, fx.g * k, fx.b * k, fx.radius, 0, m[7], m[8], m[9], true)
  end
  if GG.FXJets then GG.FXJets.CollectLights(rows, Row) end -- engines and jump jets
  firedAt = seen
  GG.FXExplosions.SetLights(rows, plasma, rounds)
end

function gadget:DrawGenesis()
  local frame = Spring.GetGameFrame()
  if frame == lastFrame or not GG.FXExplosions then return end
  lastFrame = frame
  -- with full access, or nothing could be read about what is out of sight; ProjectilesInView picks
  CallAsTeam({ read = Script.ALL_ACCESS_TEAM }, CollectFlying, Spring.GetVisibleProjectiles(-1, true, true, false))
end

function gadget:Initialize()
  gadgetHandler:AddSyncAction("fxProjectiles_AddProjectile", AddProjectile)
  gadgetHandler:AddSyncAction("fxProjectiles_Flash", Flash)
  gadgetHandler:AddSyncAction("fxProjectiles_Falling", Falling)
  gadgetHandler:AddSyncAction("fxProjectiles_RemoveProjectile", RemoveProjectile)
  gadgetHandler:AddSyncAction("fxProjectiles_WreckPiece", WreckPiece)
end


function gadget:Shutdown()
  gadgetHandler:RemoveSyncAction("fxProjectiles_AddProjectile")
  gadgetHandler:RemoveSyncAction("fxProjectiles_RemoveProjectile")
  gadgetHandler:RemoveSyncAction("fxProjectiles_Flash")
  gadgetHandler:RemoveSyncAction("fxProjectiles_Falling")
  gadgetHandler:RemoveSyncAction("fxProjectiles_WreckPiece")
end
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
end
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------