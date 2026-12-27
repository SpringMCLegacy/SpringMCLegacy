local yard = ""
for i = 1, 25 do
	yard = yard .. "o"
end

local BotBuddy_HQ = Building:New{
	name              	= "Militia HQ",
	description         = "Base Headquarters",
	objectName			= "BotBuddy/BotBuddy_HQ.s3o",
	maxDamage           = 15000,
	mass                = 10000,

	footprintX			= 5,
	footprintZ 			= 5,
	yardmap				= yard,

	collisionVolumeType = "box",
	collisionVolumeScales = [[74 48 74]],
	collisionVolumeOffsets = [[0 10 0]],

	customparams = {
		price			= 15000,
		normaltex		= "unittextures/normals/BotBuddy_HQ_Normals.dds",
    },
}

return lowerkeys({ ["BotBuddy_HQ"] = BotBuddy_HQ })
