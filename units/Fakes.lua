local Narc_ECM = Fake:New{
	radarDistanceJam = 150,
	sightDistance = 150,
	
	customParams = {
		ecm = true,
		invincible = true,
	}
}

local Nuke_Icon = Fake:New{
	iconType = "nuke",
	sightDistance = 0,
}

local Nuke_Meltdown = Fake:New{
	sightDistance = 32,
	airSightDistance = 32,
	customParams = {
		invincible = true,
	}
}

local Naval_Laser = Nuke_Meltdown:New{ -- for invincible and minimal sight
	weapons = {	
		[1] = {
			name	= "NL45",
			OnlyTargetCategory = "notarget", -- never picks its own targets: outpost_uplink.lua aims every beam
		},
	}
}

local Noise = Fake:New{
	seismicsignature	= 5,
	sightDistance 		= 0,
	mass				= 5000,
}


return lowerkeys({ 
	["Fake"] = Fake,
	["Noise"] = Noise,
	["Narc_ECM"] = Narc_ECM,
	["Nuke_Icon"] = Nuke_Icon,
	["Nuke_Meltdown"] = Nuke_Meltdown,
	["Naval_Laser"] = Naval_Laser,
})