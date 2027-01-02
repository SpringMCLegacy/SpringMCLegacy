local Spider = Light:New{
	name              	= "Spider",
	
	leaveTracks			= true,	
	trackType			= "Spider",
	trackOffset			= 6,
	trackWidth			= 18,
	trackStretch 		= 2,
	
	customparams = {
		cockpitheight	= 12.03,
		tonnage			= 25,
    },
}

local SDR7K = Spider:New{
	description         = "Light Skirmisher",
	weapons = {	
		[1] = {
			name	= "MPL",
		},
		[2] = {
			name	= "MPL",
		},
	},
		
	customparams = {
		variant         = "SDR-7K",
		speed			= 120,
		price			= 7520,
		heatlimit 		= 10,--10 Double
		armor			= 5.5,
		jumpjets		= 8,
		mods 			= {"jumpjets", "ferrofibrousarmour", "doubleheatsinks", "endosteel", "lightengine"},
    },
}

local SDR7M = Spider:New{
	description         = "Light Scout",
	weapons = {	
		[1] = {
			name	= "MPL",
		},
		[2] = {
			name	= "MPL",
		},
	},
		
	customparams = {
		variant         = "SDR-7M",
		speed			= 120,
		price			= 6210,
		heatlimit 		= 10,--10 single
		armor			= 3,
		jumpjets		= 8,
		mods 			= {"jumpjets", "ferrofibrousarmour", "endosteel"},
    },
}

return lowerkeys({
	["DC_Spider_SDR7K"] = SDR7K:New(),
	["FW_Spider_SDR7M"] = SDR7M:New(),
})