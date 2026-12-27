local BotBuddy_PowerPlant = Building:New{
	name              	= "Militia Power Plant",
	description         = "Base Power Supply",
	objectName			= "BotBuddy/BotBuddy_PowerPlant.s3o",
	maxDamage           = 8000,
	mass                = 10000,

	collisionVolumeType = "box",
	collisionVolumeScales = [[54 32 54]],
	collisionVolumeOffsets = [[0 6 0]],

	customparams = {
		price			= 10000,
		normaltex		= "unittextures/normals/BotBuddy_PowerPlant_Normals.dds",
    },
}

return lowerkeys({ ["BotBuddy_PowerPlant"] = BotBuddy_PowerPlant })
