-- based on lups_shockwaves.lua by jK; draws through the GL4 distortion renderer (GG.FXDistortion)

function gadget:GetInfo()
  return {
    name      = "Shockwaves",
    desc      = "Passes explosions to the GL4 explosion renderer and shockwaves to the distortion renderer",
    author    = "jK",
    date      = "Jan. 2008",
    license   = "GNU GPL, v2 or later",
    layer     = 0,
    enabled   = true
  }
end


if (gadgetHandler:IsSyncedCode()) then

  --// find weapons which cause a shockwave
  --// customParams reach Lua as strings, so "shockwave = false" in a weapon file
  --// (used by children such as the Mortar to override a parent's true) arrives as a
  --// non-empty string, which Lua treats as true. Cache the real answer per weaponDef.
  local shockwaveWeapons = {}
  local explosionFX = {} -- weaponDefID -> true if fx_explosion_fxs.lua has an entry for its effect
  local mineLayers = {} -- weapons the Thunder rule below applies to
  local fxConfigs = include("LuaRules/Configs/fx_explosion_fxs.lua")
  local function IsShockwave(cp)
    local v = cp and cp.shockwave
    return v ~= nil and v ~= false and v ~= "" and v ~= "0" and v ~= "false"
  end
  for i=1,#WeaponDefs do
    local wd = WeaponDefs[i]
    if fxConfigs[wd.customParams.explosionfx or ""] then -- set in weapondefs_post.lua
        explosionFX[wd.id] = true
        Script.SetWatchExplosion(wd.id, true)
    end
    mineLayers[wd.id] = IsShockwave(wd.customParams) or wd.customParams.projectilelups ~= nil or wd.name == "thunder"
    if IsShockwave(wd.customParams) then
        shockwaveWeapons[wd.id] = true
        Script.SetWatchWeapon(wd.id,true)
	elseif wd.name == "thunder" then
		Script.SetWatchWeapon(wd.id, true)
    end
  end
 
 local FUDGE = 10
 
  function gadget:Explosion(weaponID, px, py, pz, ownerID)
    local wd = WeaponDefs[weaponID]
	local specialAmmo = GG.unitSpecialAmmos[ownerID]
	local lrmThunder = specialAmmo and specialAmmo.lrm and specialAmmo.lrm == "thunder"
	local arrowThunder = wd.name == "thunder"
	if mineLayers[weaponID] and (lrmThunder or arrowThunder) then
		--Spring.Echo("Thunder in paradise!")
		if py <= Spring.GetGroundHeight(px, pz) + FUDGE then
			Spring.CreateUnit("mine", px,py,pz, "s", Spring.GetUnitTeam(ownerID))
			return true
		end
	end
	if explosionFX[weaponID] then
		local ox, oy, oz -- where it came from
		local fx = fxConfigs[wd.customParams.explosionfx]
		if ownerID and (fx.beam or fx.burst) then ox, oy, oz = Spring.GetUnitPosition(ownerID) end
		SendToUnsynced("fx_explosion", wd.customParams.explosionfx, px, py, pz, ownerID or -1, weaponID, ox, oy, oz)
	end
	if not shockwaveWeapons[weaponID] then return false end
    --if (wd.description=="PlasmaImplosionDumpRocket") then --// Liche
    --  SendToUnsynced("fx_shockwave", px, py, pz, 6.4, 30, 0.13, true)
    --  return true
    --else
    if (wd.type == "DGun") then
      SendToUnsynced("fx_shockwave", px, py, pz, 4.0, 18, 0.13, true)
    else
      --local growth = wd.explosionSpeed
      --local life = wd.damageAreaOfEffect / wd.explosionSpeed
      local growth = (wd.damageAreaOfEffect*1.5)/20
      local life = 23
      SendToUnsynced("fx_shockwave", px, py, pz, growth, life)
    end

    return false
  end

  -- an explosion effect with no weapon behind it (a limb blown off)
  function GG.ExplosionFX(name, x, y, z)
    SendToUnsynced("fx_explosion", name, x, y, z)
  end

  -- lightning from a shooter to what it hit; name: an effect with a bolt
  function GG.LightningFX(name, x1, y1, z1, x2, y2, z2)
    SendToUnsynced("fx_lightning", name, x1, y1, z1, x2, y2, z2)
  end

else
-- UNSYNCED
  local function SpawnShockwave(_,px,py,pz, growth, life, strength, desintergrator)
    -- LUPS drew a SphereDistortion for the disintegrator (DGun) case; the GL4 shockwave
    -- covers both
    if GG.FXDistortion then
      GG.FXDistortion.AddShockwave(px, py, pz, growth, life)
    end
  end

  local fxConfigs = include("LuaRules/Configs/fx_explosion_fxs.lua")
  local function Seen(x, y, z)
    local _, fullView = Spring.GetSpectatingState()
    local allyTeam = Spring.GetLocalAllyTeamID()
    return fullView or Spring.IsPosInLos(x, y, z, allyTeam) or Spring.IsPosInAirLos(x, y, z, allyTeam)
  end

  local beams = {} -- weaponDefID -> is a beam, which hits again every frame
  local function SpawnExplosion(_, name, px, py, pz, ownerID, weaponID, ox, oy, oz)
    if not GG.FXExplosions then return end
    if fxConfigs[name] and fxConfigs[name].sight and not Seen(px, py, pz) then return end
    local key
    if weaponID then
      if beams[weaponID] == nil then beams[weaponID] = WeaponDefs[weaponID].type == "BeamLaser" end
      key = beams[weaponID] and (ownerID * 4096 + weaponID) or nil
    end
    if ox and fxConfigs[name].beam then -- a beam from above that burns on
      GG.FXExplosions.Burn(name, key or ownerID * 4096 + weaponID, px, py, pz, ox, oy, oz)
    elseif ox then
      GG.FXExplosions.Add(name, px, py, pz, key, px - ox, py - oy, pz - oz)
    else
      GG.FXExplosions.Add(name, px, py, pz, key)
    end
  end

  -- seen by whoever can see one of its ends
  local function SpawnLightning(_, name, x1, y1, z1, x2, y2, z2)
    if not GG.FXExplosions then return end
    if Seen(x1, y1, z1) or Seen(x2, y2, z2) then GG.FXExplosions.Arc(name, x1, y1, z1, x2, y2, z2) end
  end

  function gadget:Initialize()
    gadgetHandler:AddSyncAction("fx_lightning", SpawnLightning)
    gadgetHandler:AddSyncAction("fx_explosion", SpawnExplosion)
    gadgetHandler:AddSyncAction("fx_shockwave", SpawnShockwave)
  end

  function gadget:Shutdown()
    gadgetHandler:RemoveSyncAction("fx_explosion")
    gadgetHandler:RemoveSyncAction("fx_lightning")
    gadgetHandler:RemoveSyncAction("fx_shockwave")
  end

end