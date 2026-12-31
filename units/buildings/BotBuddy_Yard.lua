local BotBuddy_Yard = Building:New{
	name              	= "Militia Repair Yard",
	description         = "Vehicle Repair Facility",
	objectName			= "BotBuddy/BotBuddy_Yard.s3o",
	maxDamage           = 5000,
	mass                = 5000,

	collisionVolumeType = "box",
	collisionVolumeScales = [[54 24 54]],
	collisionVolumeOffsets = [[0 2 0]],

	customparams = {
		price			= 8000,
		normaltex		= "unittextures/normals/BotBuddy_Yard_Normals.dds",
    },
}

return lowerkeys({ ["BotBuddy_Yard"] = BotBuddy_Yard })
