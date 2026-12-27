local BotBuddy_Factory = Building:New{
	name              	= "Militia Factory",
	description         = "Production Facility",
	objectName			= "BotBuddy/BotBuddy_Factory.s3o",
	maxDamage           = 10000,
	mass                = 10000,

	collisionVolumeType = "box",
	collisionVolumeScales = [[54 44 50]],
	collisionVolumeOffsets = [[0 1 0]],

	customparams = {
		price			= 12000,
		normaltex		= "unittextures/normals/BotBuddy_Factory_Normals.dds",
    },
}

return lowerkeys({ ["BotBuddy_Factory"] = BotBuddy_Factory })
