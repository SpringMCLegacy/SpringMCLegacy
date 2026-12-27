-- The foundation only. The gun on top is a unit of its own (its model uses the deployable turrets'
-- textures): unitdefs_post.lua makes one "botbuddy_turret_*" for every standard turret.
local BotBuddy_Turret = Building:New{
	name              	= "Militia Turret",
	description         = "Defensive Emplacement",
	objectName			= "BotBuddy/BotBuddy_Turret.s3o",
	explodeAs          	= "turretexplode",
	iconType			= "building_turret",
	maxDamage           = 3000,
	mass                = 5000,
	footprintX			= 2,
	footprintZ 			= 2,
	yardmap				= "oooo",

	-- stays below the barrels, so the gun can shoot over its own foundation
	collisionVolumeType = "box",
	collisionVolumeScales = [[20 14 20]],
	collisionVolumeOffsets = [[0 -3 0]],

	customparams = {
		price			= 3000,
		foundation		= true, -- gui_mcl_healthbar.lua leaves the icon and the bars to the gun
		normaltex		= "unittextures/normals/BotBuddy_Turret_Normals.dds",
    },
}

return lowerkeys({ ["BotBuddy_Turret"] = BotBuddy_Turret })
