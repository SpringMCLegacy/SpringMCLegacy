--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
function gadget:GetInfo()
	return {
		name = "Projectile FX",
		desc = "Attaches GL4 FX (trails, heat haze) to projectiles with customparams.projectilelups",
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

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
if (gadgetHandler:IsSyncedCode()) then

--------------------------------------------------------------------------------
-- SYNCED
--------------------------------------------------------------------------------
local projectiles = {}

function gadget:ProjectileCreated(proID, proOwnerID, weaponID)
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

function gadget:ProjectileDestroyed(proID)
	if projectiles[proID] then
		SendToUnsynced("fxProjectiles_RemoveProjectile", proID)
		projectiles[proID] = nil
	end
end

function gadget:Initialize()
	for weaponID in pairs(weaponsWithFX) do -- all cached defs with projectilelups
		Script.SetWatchWeapon(weaponID, true)
	end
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

local function RemoveProjectile(_, proID)
  if projectiles[proID] then
    for i=1,#projectiles[proID] do
      local fxID = projectiles[proID][i]
      if fxID.gl4 and GG.FXDistortion then GG.FXDistortion.Remove(fxID.gl4) end
      if fxID.ribbon and GG.FXRibbons then GG.FXRibbons.Remove(fxID.ribbon) end
    end
    projectiles[proID] = nil
  end
end



function gadget:Initialize()
  gadgetHandler:AddSyncAction("fxProjectiles_AddProjectile", AddProjectile)
  gadgetHandler:AddSyncAction("fxProjectiles_RemoveProjectile", RemoveProjectile)
end


function gadget:Shutdown()
  gadgetHandler:RemoveSyncAction("fxProjectiles_AddProjectile")
  gadgetHandler:RemoveSyncAction("fxProjectiles_RemoveProjectile")
end
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
end
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------