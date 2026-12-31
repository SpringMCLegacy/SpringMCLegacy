local BotBuddy_Refinery = Building:New{
	name              	= "Militia Refinery",
	description         = "Resource Processing Plant",
	objectName			= "BotBuddy/BotBuddy_Refinery.s3o",
	maxDamage           = 4000,
	mass                = 4000,

	collisionVolumeType = "box",
	collisionVolumeScales = [[54 32 54]],
	collisionVolumeOffsets = [[0 -2 0]],

	customparams = {
		price			= 10000,
		normaltex		= "unittextures/normals/BotBuddy_Refinery_Normals.dds",
    },
}

return lowerkeys({ ["BotBuddy_Refinery"] = BotBuddy_Refinery })
