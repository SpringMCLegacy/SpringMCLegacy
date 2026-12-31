-- The big foundation, for the heavy turrets: works like BotBuddy_Turret.lua
local BotBuddy_HeavyTurret = Building:New{
	name              	= "Militia Heavy Turret",
	description         = "Defensive Emplacement",
	objectName			= "BotBuddy/BotBuddy_HeavyTurret.s3o",
	explodeAs          	= "turretexplode_heavy",
	iconType			= "building_turret",
	maxDamage           = 2000,
	mass                = 2000,
	footprintX			= 2,
	footprintZ 			= 2,
	yardmap				= "oooo",

	-- stays below the barrels, so the gun can shoot over its own foundation
	collisionVolumeType = "box",
	collisionVolumeScales = [[32 14 32]],
	collisionVolumeOffsets = [[0 -3 0]],

	customparams = {
		price			= 7000,
		foundation		= true, -- gui_mcl_healthbar.lua leaves the icon and the bars to the gun
		normaltex		= "unittextures/normals/BotBuddy_Turret_Normals.dds",
    },
}

return lowerkeys({ ["BotBuddy_HeavyTurret"] = BotBuddy_HeavyTurret })
