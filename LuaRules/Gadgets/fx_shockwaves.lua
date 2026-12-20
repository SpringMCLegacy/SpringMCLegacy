-- based on lups_shockwaves.lua by jK; draws through the GL4 distortion renderer (GG.FXDistortion)

function gadget:GetInfo()
  return {
    name      = "Shockwaves",
    desc      = "",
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
  local function IsShockwave(cp)
    local v = cp and cp.shockwave
    return v ~= nil and v ~= false and v ~= "" and v ~= "0" and v ~= "false"
  end
  for i=1,#WeaponDefs do
    local wd = WeaponDefs[i]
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
	if lrmThunder or arrowThunder then
		--Spring.Echo("Thunder in paradise!")
		if py <= Spring.GetGroundHeight(px, pz) + FUDGE then
			Spring.CreateUnit("mine", px,py,pz, "s", Spring.GetUnitTeam(ownerID))
			return true
		end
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

else
-- UNSYNCED
  local function SpawnShockwave(_,px,py,pz, growth, life, strength, desintergrator)
    -- LUPS drew a SphereDistortion for the disintegrator (DGun) case; the GL4 shockwave
    -- covers both
    if GG.FXDistortion then
      GG.FXDistortion.AddShockwave(px, py, pz, growth, life)
    end
  end

  function gadget:Initialize()
    gadgetHandler:AddSyncAction("fx_shockwave", SpawnShockwave)
  end

  function gadget:Shutdown()
    gadgetHandler:RemoveSyncAction("fx_shockwave")
  end

end