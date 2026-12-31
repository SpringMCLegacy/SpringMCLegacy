local yard = ""
for i = 1, 9 do
	yard = yard .. "o"
end

local BotBuddy_Extractor = Building:New{
	name              	= "Militia Extractor",
	description         = "Resource Extractor",
	objectName			= "BotBuddy/BotBuddy_Extractor.s3o",
	maxDamage           = 2000,
	mass                = 2000,

	footprintX			= 3,
	footprintZ 			= 3,
	yardmap				= yard,

	collisionVolumeType = "box",
	collisionVolumeScales = [[36 24 36]],
	collisionVolumeOffsets = [[0 1 0]],

	customparams = {
		price			= 5000,
		normaltex		= "unittextures/normals/BotBuddy_Extractor_Normals.dds",
    },
}

return lowerkeys({ ["BotBuddy_Extractor"] = BotBuddy_Extractor })
