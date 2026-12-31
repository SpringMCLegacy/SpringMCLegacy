local yard = ""
for i = 1, 9 do
	yard = yard .. "o"
end

local BotBuddy_Silo = Building:New{
	name              	= "Militia Silo",
	description         = "Resource Storage",
	objectName			= "BotBuddy/BotBuddy_Silo.s3o",
	maxDamage           = 3000,
	mass                = 3000,

	footprintX			= 3,
	footprintZ 			= 3,
	yardmap				= yard,

	collisionVolumeType = "box",
	collisionVolumeScales = [[36 34 36]],
	collisionVolumeOffsets = [[0 1 0]],

	customparams = {
		price			= 5000,
		normaltex		= "unittextures/normals/BotBuddy_Silo_Normals.dds",
    },
}

return lowerkeys({ ["BotBuddy_Silo"] = BotBuddy_Silo })
